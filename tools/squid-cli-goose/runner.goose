import aot;
import version;
import generators;
import std;
import os;
import json;
import source;
import runtime;
import project;

extern fn output_size(id: i64) -> i64 = "squid_output_size";

struct TestCase { name: Text, label: Text, line: i64, trap: bool }
struct Totals {
    modules: i64 = 0, broken: i64 = 0, native: i64 = 0,
    passed: i64 = 0, failed: i64 = 0,
    assertions: i64 = 0, errors: i64 = 0,
}
struct Suite {
    counts: Totals&, failures: u8[>..]&, engine: Engine,
    machine: bool, filter: Text, deadline: f64, native: bool,
}

fn failed(suite: Suite, msg: Text) {
    suite.counts.failed++;
    if suite.machine {
        if suite.failures.len != 0 { suite.failures.push(','); }
        suite.failures.append(quote(msg));
    } else { write_stderr(str(msg,"\n")); }
}

fn cases(wasm: Text, abi: const Export[:], out: TestCase[>..]&, traps: bool) -> bool {
    let section_data = section(wasm,"squid:tests");
    if section_data.len > 0 {
        var r = Cursor {data:section_data,..};
        if byte(r) != 1 { return false; }
        let count = leb(r);
        for i in count {
            let kind = byte(r);
            let name = string(r);
            let label = string(r);
            let _ = string(r);
            let line = leb(r);
            if !r.ok || kind > 1 { return false; }
            out.push(TestCase {name,label,line,kind == 1});
        }
        if !r.ok || r.pos != r.data.len { return false; }
    }
    if out.len == 0 {
        for f in abi {
            let trap = traps || starts_with(f.name,"trap_");
            if !f.constant && (trap || starts_with(f.name,"test_")) {
                out.push(TestCase {f.name,f.name,0,trap});
            }
        }
    }
    return true;
}

fn report_counts(data: Text, detail: u8[>..]&) -> i64,i64 {
    var r = Cursor {data,..};
    if word(r) != 0x42545354 || word(r) != 1 { detail.append("Invalid BTST header"); return 0,1; }
    let passed = word(r);
    let errors = word(r);
    for i in errors {
        for j in 5 {
            let len = word(r);
            if len > 0 { detail.push(' '); }
            for k in len {
                let cp = word(r);
                if !r.ok || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff) { return 0,1; }
                push_utf8(detail,cp);
            }
            if !r.ok { return 0,1; }
        }
    }
    if !r.ok || r.pos != data.len { detail.append("Invalid BTST length"); return 0,1; }
    return passed,errors;
}

fn case_result(suite: Suite, path: Text, wasm: Text, test: TestCase, result: u8, status: i64, data: Text) {
    var label = str(path);
    if test.line > 0 { format(label,":",test.line); }
    format(label," :: ",test.label);
    var passed = 0;
    var errors = 1;
    var detail: u8[>..] = [];
    if status == 3 && test.trap { passed = 1; errors = 0; }
    else if status == 3 { detail.append(trap_detail(wasm,data)); }
    else if status != 0 { detail.append(data); }
    else if test.trap { detail.append("expected trap"); }
    else if result == 5 {
        let good,bad = report_counts(data,detail);
        passed = good;
        errors = bad;
    } else if data.len == 8 && (result == 0 || (result == 2 && data[0] == 1)) {
        passed = 1;
        errors = 0;
    } else { detail.append("false or unsupported test result"); }
    suite.counts.assertions += passed;
    suite.counts.errors += errors;
    if errors > 0 { failed(suite,str("FAIL ",label,": ",detail)); }
    else {
        suite.counts.passed++;
        if !suite.machine {
            if test.trap { label.append(" (trapped as expected)"); }
            else if result == 5 { format(label," (",passed," assertions)"); }
            print(str("ok   ",label));
        }
    }
}

// Native execution consumes the same binary assertion report. Keep scalar and
// trap tests on the host, along with any explicit interpreter constraints.
fn native_cases(suite: Suite, path: Text, wasm: Text, tmp: Text, selected: const TestCase[:], results: Text) -> bool {
    if !suite.native || selected.len == 0 { return false; }
    for t,i in selected {
        if t.trap || results[i] != 5 { return false; }
    }
    var lib: u8[>..] = [];
    var target = Aot {backend:native_backend,..};
    if native_backend == "c" { target.c_opt = "O0"; }
    let status = build_native(target,tmp,lib,true);
    if status != 0 { return false; }
    suite.counts.native++;
    let runner = tool("SQUID_AOT_RUNNER","squid-aot-runner");
    for t in selected {
        let cmd = str(runner,"\0",lib,"\0",t.name,"\0u64\0test_report\0","0\0");
        var data: u8[>..] = [];
        let child = spawn_process(cmd,"",1);
        if child == 0 { failed(suite,"Could not start squid-aot-runner"); return true; }
        let code = wait_process(child,1);
        if code != 0 {
            drain(child,data,1);
            if data.len == 0 { data.append("Native test process exited"); }
            case_result(suite,path,wasm,t,5,1,data);
        } else {
            drain(child,data,0);
            case_result(suite,path,wasm,t,5,0,data);
        }
        close_process(child);
    }
    return true;
}

// Send a batch of calls to one host. Each response advances the deadline.
// After a timeout, resume the unstarted suffix in a fresh process.
fn run_cases(suite: Suite, path: Text, wasm: Text, tmp: Text) {
    var abi: Export[>..] = [];
    var list: TestCase[>..] = [];
    if !exports(wasm,abi) || !cases(wasm,abi,list,find(path,"/traps/") >= 0) {
        failed(suite,str("Invalid module metadata: ",path));
        return;
    }
    var selected: TestCase[>..] = [];
    var results: u8[>..] = [];
    for t in list {
        if suite.filter.len > 0 && find(path,suite.filter) < 0 && find(t.label,suite.filter) < 0 && find(t.name,suite.filter) < 0 { continue; }
        var found = false;
        for f in abi {
            if f.name == t.name && f.param == 0 && !f.constant {
                selected.push(t);
                results.push(f.result);
                found = true;
                break;
            }
        }
        if !found { failed(suite,str("Invalid test export ",t.name)); }
    }
    if native_cases(suite,path,wasm,tmp,selected,results) { return; }
    var next = 0;
    while next < selected.len {
        var input = header(wasm,suite.engine);
        for t in selected[next..] { call(input,t.name,"\0\0\0\0\0\0\0\0"); }
        let child = host(input,suite.engine);
        if child == 0 { failed(suite,no_host); return; }
        var timeout = false;
        if suite.deadline > 0.0 {
            var progress = 0;
            var until = clock()+suite.deadline;
            while wait_process(child,0) < 0 {
                let size = output_size(child);
                if size > progress { progress = size; until = clock()+suite.deadline; }
                if clock() >= until {
                    let _ = wait_process(child,2);
                    timeout = true;
                    break;
                }
                sleep_ms(2);
            }
        } else { let _ = wait_process(child,1); }
        var output: u8[>..] = [];
        collect(child,output);
        var r = Cursor {data:output,..};
        while next < selected.len {
            if !r.ok || r.pos == output.len {
                let reason = if timeout { "Timeout" } else { "Goose host exited" };
                case_result(suite,path,wasm,selected[next],results[next],1,reason);
                next++;
                break;
            }
            let status,data = response(r);
            case_result(suite,path,wasm,selected[next],results[next],status,data);
            next++;
            if status == 1 { break; }
        }
    }
}

fn directives(s: Text, extra: u8[>..]&, codes: Text[>..]&, messages: Text[>..]&) -> bool {
    extra.append("--test\0");
    for line in split(s,'\n') {
        let text = trim(line);
        if text.len == 0 { continue; }
        if !starts_with(text,"//") { break; }
        let name,value = test_directive(text);
        if name == "prelude" {
            if value != "none" { return false; }
            extra.append("--prelude\0none\0");
        } else if name == "flags" {
            for flag in split(value,' ') {
                if flag.len == 0 { continue; }
                if !one_of(flag,"--runtime-index-checks --wasm3 --relaxed-simd --tail-calls --memory64 --single-shot --require-index-proofs --squid-four --squid-three --squid-three-only --squid-three-bits") { return false; }
                format(extra,flag,"\0");
            }
        } else if name == "rejects" {
            for code in split(value,'|') { codes.push(trim(code)); }
        } else if name == "rejects-message" {
            if value.len == 0 { return false; }
            messages.push(value);
        }
    }
    return true;
}

fn expected(report: Text, codes: const Text[:], messages: const Text[:]) -> bool {
    for line in split(report,'\n') {
        var nodes: json::Node[>..] = [];
        var decoded: u8[>..] = [];
        let d,_ = json::parse(line,nodes,decoded);
        if string_field(d,"kind") != "diagnostic" { continue; }
        let msg = string_field(d,"message");
        var ok = codes.len == 0;
        for code in codes {
            if find(string_field(d,"code"),code) >= 0 || find(msg,code) >= 0 { ok = true; }
        }
        for part in messages { if find(msg,part) < 0 { ok = false; } }
        if ok { return true; }
    }
    return false;
}

struct Build { child: i64, source: Text, path: Text, tmp: Text }

fn finish_build(suite: Suite, build: Build, aborting: bool) {
    let status = wait_process(build.child,if aborting { 2 } else { 1 });
    var report: u8[>..] = [];
    collect(build.child,report);
    if aborting { let _ = delete_file(build.tmp); return; }
    check_build(suite,build,status,report);
}

fn check_build(suite: Suite, build: Build, status: i64, report: Text) {
    var wasm: u8[>..] = [];
    if status == 0 { let _ = read_file(build.tmp,wasm); }
    let path = build.path;
    var codes: Text[>..] = [];
    var messages: Text[>..] = [];
    var flags: u8[>..] = [];
    let _ = directives(build.source,flags,codes,messages);
    let before = suite.counts.failed;
    let passed = suite.counts.passed;
    if codes.len+messages.len > 0 || find(path,"/rejected/") >= 0 {
        if status != 0 && expected(report,codes,messages) {
            suite.counts.passed++;
            suite.counts.assertions++;
            if !suite.machine { print(str("ok   ",path," (rejected as expected)")); }
        } else { failed(suite,str(path,": expected rejection ",report)); }
    } else if status != 0 { failed(suite,str(path,": compile failed ",report)); }
    else { run_cases(suite,path,wasm,build.tmp); }
    let _ = delete_file(build.tmp);
    if suite.counts.failed > before { suite.counts.broken++; }
    else if suite.counts.passed > passed { suite.counts.modules++; }
}

// The source check is only a prefilter. Keep the common spellings cheap,
// but let the compiler lexer recognize comments, spacing and io bindings.
// The compiled test metadata and ABI decide which cases actually run.
fn may_have_tests(s: Text) -> bool {
    if find(s,"test") < 0 && find(s,"trap_") < 0 { return false; }
    if starts_with(s,"test \"") || find(s,"\ntest \"") >= 0 { return true; }
    var words: Word[>..] = [];
    var layout: u32[>..] = [];
    if !scan(s,words,layout) { return true; }
    for word,i in words {
        if word.text == "test" {
            let next = next_code_word(words,i+1);
            let label = if at(words,next) == "expect_trap" { next_code_word(words,next+1) } else { next };
            if starts_with(at(words,label),"\"") { return true; }
        } else if word.text == "io" {
            let next = next_code_word(words,i+1);
            let name = if one_of(at(words,next),"let const") { at(words,next_code_word(words,next+1)) } else { at(words,next) };
            if starts_with(name,"test_") || starts_with(name,"trap_") { return true; }
        }
    }
    return false;
}

fn test_command(argv: u8[:][:]) -> i32 {
    let started = clock();
    var engine = Engine {..};
    var machine = false;
    var jobs = 1;
    var deadline = 0.0;
    var bail = false;
    var cache = true;
    var interpreter = false;
    var filter: u8[>..] = [];
    var paths: Text[>..] = [];
    var options: u8[:][>..] = [];
    var i = 2;
    while i < argv.len {
        let a = argv[i];
        i++;
        if a == "--" {
            for path in argv[i..] { paths.push(path); }
            break;
        }
        if one_of(a,"--help -h") {
            print("Usage: squid test [PATH ...] [--jobs N] [--filter TEXT] [--deadline SECONDS] [--bail] [--json] [--no-cache] [--interpreter] [--profile NAME] [--fuel N] [--inference-budget N] [project options]");
            return 0;
        }
        if a == "--no-cache" { cache = false; }
        else if a == "--interpreter" { interpreter = true; }
        else if a == "--json" { machine = true; }
        else if a == "--bail" { bail = true; }
        else if one_of(a,"--jobs --deadline --filter --profile --fuel") {
            if i == argv.len { return fail(str("Expected value for ",a),2); }
            let value = argv[i];
            i++;
            if a == "--jobs" {
                let v,ok = parse_int(value);
                if !ok || v <= 0 || v > 256 { return fail("Invalid --jobs",2); }
                jobs = v;
            } else if a == "--deadline" {
                let v,ok = parse_flt(value);
                if !ok || !(v > 0.0 && v < 1e99) { return fail("Invalid --deadline",2); }
                deadline = v;
            } else if a == "--filter" { filter.append(value); }
            else if a == "--profile" {
                if !one_of(value,"mvp stable-core untrusted-worker all-phase3-core") { return fail("unknown wtime profile",2); }
                interpreter = true;
                engine.profile = value;
            } else {
                let v,ok = parse_uint(value);
                if !ok { return fail("Invalid --fuel",2); }
                engine.fuel = v;
                engine.limited = true;
            }
        } else if starts_with(a,"-") {
            if a == "--dependencies" { cache = false; }
            if !project_value(a) && !one_of(a,"--runtime-index-checks --require-index-proofs --single-shot --report-alloc --relaxed-simd --tail-calls --memory64 --wasm3 --test --squid-four --squid-three --squid-three-only --squid-three-bits") {
                return fail(str("Unknown option for squid test: ",a),2);
            }
            options.push(a);
            if project_value(a) {
                if i == argv.len || starts_with(argv[i],"--") { return fail(str("Expected value for ",a),2); }
                if a == "--inference-budget" {
                    let budget,ok = parse_uint(argv[i]);
                    if !ok || budget == 0 { return fail("Invalid --inference-budget",2); }
                }
                options.push(argv[i]);
                i++;
            }
        } else { paths.push(a); }
    }
    if !file_exists(tool("SQUID_GOOSE_HOST","squid-host-goose")) { return fail(no_host,2); }
    if paths.len == 0 { paths.push("tests"); }
    var names: u8[>..] = [];
    if !discover(paths,names) { return fail("Cannot list test files",2); }
    var counts = Totals {..};
    var failures: u8[>..] = [];
    let native = !interpreter && !engine.limited && deadline == 0.0
        && file_exists(tool("WTIME_AOT_BIN","wtime-aot")) && file_exists(tool("SQUID_AOT_RUNNER","squid-aot-runner"));
    let suite = Suite {counts,failures,engine,machine,filter,deadline,native};
    var pending: Build[>..] = [];
    var data: u8[>..] = [];
    var front = 0;
    for path in paths {
        let pos = data.len;
        if !read_file(path,data) { failed(suite,str("Cannot read ",path)); break; }
        let s = data[pos..];
        var codes: Text[>..] = [];
        var messages: Text[>..] = [];
        var flags: u8[>..] = [];
        if !directives(s,flags,codes,messages) { failed(suite,str("Invalid directives in ",path)); break; }
        let rejected = codes.len+messages.len > 0 || find(path,"/rejected/") >= 0;
        if !rejected && !may_have_tests(s) { continue; }
        if filter.len > 0 && find(path,filter) < 0 && (rejected || find(s,filter) < 0) { continue; }
        let mark = data.len;
        data.append(temporary_path());
        let tmp = data[mark..];
        var report: u8[>..] = [];
        let code = generated_project("build-project",path,tmp,options,flags,report,true);
        if code >= 0 {
            check_build(suite,Build {0,s,path,tmp},code,report);
            if bail && counts.failed > 0 { break; }
            continue;
        }
        if cache && !rejected { add_run_cache(flags,path,"squid-test"); }
        let child = compile_project("build-project",path,tmp,options,flags);
        if child == 0 { failed(suite,"Could not start squidc"); break; }
        pending.push(Build {child,s,path,tmp});
        if pending.len-front >= jobs {
            finish_build(suite,pending[front],false);
            front++;
            if bail && counts.failed > 0 { break; }
        }
    }
    for j in front..pending.len { finish_build(suite,pending[j],bail && counts.failed > 0); }
    if counts.passed+counts.failed == 0 { failed(suite,"No tests found"); }
    let ms = (clock()-started)*1000.0;
    if machine {
        var out = str("{\"success\":",counts.failed == 0,",\"modulesPassed\":",counts.modules,",\"modulesFailed\":",counts.broken);
        format(out,",\"testsPassed\":",counts.passed,",\"testsFailed\":",counts.failed,",\"assertionsPassed\":",counts.assertions,",\"assertionsFailed\":",counts.errors);
        format(out,",\"nativeModules\":",counts.native,",\"jobs\":",jobs,",\"elapsedMs\":",ms,",\"failures\":[",failures,"]}");
        print(out);
    } else {
        let result = if counts.failed == 0 { "PASS" } else { "FAIL" };
        print(str(result," | ",counts.passed," tests passed, ",counts.failed," failed | ",counts.assertions," assertions passed, ",counts.errors," failed | ",ms," ms (",jobs," jobs, Goose wtime)"));
    }
    if counts.failed > 0 { return 1; }
    return 0;
}
