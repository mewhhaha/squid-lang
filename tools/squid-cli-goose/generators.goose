// Stage 0 generators run in a fresh import-free Goose wtime process. Only
// the compiler sees their output, through the project protocol's sources.
import std;
import os;
import json;
import binary;
import project;
import runtime;
import source;
import wire;

struct Generated {
    path: Text, input: Text, generator: Text, module: Text,
    start: i64, end: i64,
}

fn rule_path(root: Text, name: Text, virtual: bool, path: u8[>..]&) -> bool {
    if trim(name).len == 0 || starts_with(name,"/") || ends_with(name,"/") { return false; }
    for ch in name {
        if ch < 32 || ch == '\\' || ch == ':' || ch == '*' || ch == '?' || ch == '[' || ch == ']' { return false; }
    }
    path.append(root);
    let parts = split(name,'/');
    for part,i in parts {
        let last = i+1 == parts.len;
        if part == ".." || (last && part == ".") { return false; }
        if part.len == 0 || part == "." { continue; }
        format(path,"/",part);
        if last && virtual && !ends_with(path,".sq") { path.append(".sq"); }
        let kind = path_kind(str(path,"\0"));
        if last {
            if virtual { return kind == 0; }
            return kind == 1;
        }
        if kind != 2 && !(virtual && kind == 0) { return false; }
    }
    return false;
}

fn generator_call(wasm: Text, export_name: Text, data: Text, mode: Text, payload: u8[>..]&) -> Text {
    var abi: Export[>..] = [];
    if !exports(wasm,abi) { return "Invalid generator ABI"; }
    var found = false;
    for f in abi {
        if f.constant || f.name != export_name { continue; }
        if f.param != 5 && f.param != 24 { return "Generator must accept Text"; }
        if f.result != 5 { return "Generator must return Text"; }
        found = true;
    }
    if !found { return "Generator export missing"; }
    var values: u8[>..] = [];
    if mode == "text" {
        var encoded: u8[>..] = [];
        each_utf8(data) { cp =>
            binary::write_u32le(values,cp as u32);
            push_utf8(encoded,cp);
        }
        if encoded[..] != data { return "Generator input is not valid UTF-8"; }
    } else {
        for b in data { binary::write_u32le(values,b as u32); }
    }
    let engine = Engine {limited:true,fuel:50000000,..};
    var request = header(wasm,engine);
    call(request,export_name,values);
    let child = spawn_process(str(tool("SQUID_GOOSE_HOST","squid-host-goose"),"\0generator\0",engine.profile,"\0"),request);
    if child == 0 { return no_host; }
    let status = wait_process(child,1);
    var result: u8[>..] = [];
    collect(child,result);
    var r = Cursor {data:result,..};
    let code,words = response(r);
    if code != 0 || status != 0 {
        if code == 3 { write_stderr(str(trap_detail(wasm,words),"\n")); }
        else { write_stderr(str(words,"\n")); }
        return "Generator execution failed";
    }
    if words.len % 4 != 0 { return "Truncated generator output"; }
    for i in words.len/4 {
        let cp = binary::u32le(words,i*4);
        if cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff) { return "Invalid generator Text Unicode scalar"; }
        push_utf8(payload,cp);
        if payload.len > 67108864 { return "Generated sources exceed the compiler frame limit"; }
    }
    return "";
}

fn run_generator(path: Text, input: Text, rule: json::Node&, flags: u8[:][:], payload: u8[>..]&) -> Text {
    let mode = string_field(rule,"inputMode");
    let export_name = string_field(rule,"exportName");
    if json::member(rule,"inputMode") && !one_of(mode,"bytes text") { return "Generator inputMode must be bytes or text"; }
    if json::member(rule,"exportName") && export_name.len == 0 { return "Invalid generator exportName"; }
    var data: u8[>..] = [];
    let length = read_file(input,0,524289,data);
    if length < 0 { return "Cannot read generator input"; }
    if length > 524288 { return "Generator input exceeds 524288 bytes"; }
    var options: u8[:][>..] = [];
    for arg,i in flags {
        if one_of(arg,"--prelude --std-root --alias --input-mode --inference-budget") && i+1 < flags.len {
            options.push(arg); options.push(flags[i+1]);
        }
    }
    let tmp = temporary_path();
    let child = compile_project("build-project",path,tmp,options);
    if child == 0 { return "Could not start generator compiler"; }
    let status = wait_process(child,1);
    var report: u8[>..] = [];
    collect(child,report);
    var wasm: u8[>..] = [];
    let ok = status == 0 && read_file(tmp,wasm);
    let _ = delete_file(tmp);
    if !ok { write_stderr(report); return "Could not compile generator"; }
    if export_name.len == 0 { return generator_call(wasm,"generate",data,mode,payload); }
    return generator_call(wasm,export_name,data,mode,payload);
}

fn generate_sources(root: Text, rules: json::Node&, flags: u8[:][:], paths: u8[>..]&,
                    files: Generated[>..]&, payload: u8[>..]&) -> Text {
    match rules.val {
        Arr => {},
        _ => { return "Generators must be an array"; },
    }
    var rule = rules.first;
    while rule {
        if files.len >= 4096 { return "Too many generator rules"; }
        match rule.val {
            Obj => {},
            _ => { return "Generator rule must be an object"; },
        }
        var field = rule.first;
        while field {
            if !one_of(field.key,"module input generator exportName inputMode") { return "Unsupported generator rule field"; }
            field .= field.next;
        }
        let module = string_field(rule,"module");
        let input = string_field(rule,"input");
        let generator = string_field(rule,"generator");
        var dest: u8[>..] = [];
        var source_path: u8[>..] = [];
        var input_path: u8[>..] = [];
        if !rule_path(root,module,true,dest) { return "Invalid or existing generated source path"; }
        if !rule_path(root,input,false,input_path) { return "Expected a project-relative generator input file"; }
        if !rule_path(root,generator,false,source_path) { return "Expected a project-relative generator source file"; }
        for item in files { if item.path == dest[..] { return "Duplicate generated source"; } }
        let start = payload.len;
        let error = run_generator(source_path,input_path,rule,flags,payload);
        if error.len > 0 { return error; }
        let at = paths.len;
        paths.append(dest);
        files.push(Generated {paths[at..],input,generator,module,start,payload.len});
        rule .= rule.next;
    }
    return "";
}

fn coordinates(s: Text, pos: i64) -> i64,i64 {
    var line = 1;
    var col = 1;
    for ch in s[..max(0,min(s.len,pos))] {
        if ch == '\n' { line++; col = 1; }
        else if (ch & 192) != 128 { col++; }
    }
    return line,col;
}

fn source_diagnostic(issue: json::Node&, files: const Generated[:], payload: Text, out: u8[>..]&, machine: bool) {
    let path = string_field(issue,"filename");
    let start = int_field(issue,"start");
    let end = int_field(issue,"end");
    let code = string_field(issue,"code");
    let msg = string_field(issue,"message");
    var canonical = str(code);
    to_upper(canonical);
    var source_bytes: u8[>..] = [];
    var from: u8[>..] = [];
    var extra: u8[>..] = [];
    for file in files {
        if file.path != path { continue; }
        source_bytes.append(payload[file.start..file.end]);
        format(from,"from ",file.input," via ",file.generator," (stage0 generated_source)");
        format(extra,",\"virtual_source\":",quote(source_bytes),",\"provenance\":{\"stage\":\"stage0\",\"phase\":\"generated_source\",",
               "\"module\":",quote(file.module),",\"input\":",quote(file.input),",\"generator\":",quote(file.generator),"}");
        break;
    }
    if from.len == 0 { let _ = read_file(path,source_bytes); }
    let line,col = coordinates(source_bytes,start);
    let last,stop = coordinates(source_bytes,end);
    if !machine {
        format(out,path,":",line,":",col,": error [",canonical,"] ",msg,"\n");
        if from.len > 0 { format(out,"  ",from,"\n"); }
        return;
    }
    format(out,"{\"kind\":\"diagnostic\",\"filename\":",quote(path),",\"stage\":",quote(string_field(issue,"stage")),
        ",\"code\":",quote(code),",\"message\":",quote(msg),",\"start\":",start,",\"end\":",end,
        ",\"canonicalCode\":",quote(canonical),",\"schemaVersion\":1,\"primarySpan\":{\"filename\":",quote(path),
        ",\"startByte\":",start,",\"endByte\":",end,",\"line\":",line,",\"col\":",col,
        ",\"endLine\":",last,",\"endCol\":",stop,"}",extra,"}\n");
}

// A build commits one revision only on success. A check or failed
// alternative leaves the previous revision live for the next overlay.
struct OverlaySession {
    id: i64, seq: i64 = 1, revision: i64 = 0, success: bool = false, replayed: bool = false,
    cache_miss: bool = false,
    epoch: u8[>..] = [],
}

fn open_overlay(session: OverlaySession&, entry: Text, args: u8[:][:], prepared: Text = "", lint_cache: Text = "") -> bool {
    let id = session.id;
    var frame: u8[>..] = [];
    if !read_frame(id,frame,5000) { return false; }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let hello,_ = json::parse(frame,nodes,decoded);
    if string_field(hello,"protocol") != "squid-project" || int_field(hello,"version") != 1 { return false; }
    var request = if prepared.len > 0 { str(prepared) } else { open_request(entry,args) };
    if lint_cache.len > 0 && request.len > 0 {
        let capabilities = json::member(hello,"capabilities");
        if capabilities {
            var item = capabilities.first;
            while item {
                let name,_ = json::as_string(item);
                if name == "lint-cache-v1" {
                    request.resize(request.len-1);
                    format(request,",\"lintCache\":",quote(lint_cache),"}");
                    break;
                }
                item .= item.next;
            }
        }
    }
    var answer: u8[>..] = [];
    if request.len == 0 || !write_frame(id,request,"") || !read_frame(id,answer,10000) { return false; }
    var tree: json::Node[>..] = [];
    var strings: u8[>..] = [];
    let opened,_ = json::parse(answer,tree,strings);
    if string_field(opened,"kind") != "open" || int_field(opened,"id") != 1 { return false; }
    let rev,valid = json::as_i64(json::member(opened,"revision"));
    session.epoch.resize(0);
    session.epoch.append(string_field(opened,"epoch"));
    return valid && rev == 0 && session.epoch.len > 0;
}

fn project_exchange(session: OverlaySession&, build: bool, files: const Generated[:],
                    payload: Text, response_meta: u8[>..]&, wasm: u8[>..]&) -> bool {
    session.seq++;
    let kind = if build { "build" } else { "check" };
    var req = str("{\"id\":",session.seq,",\"epoch\":",quote(session.epoch),",\"kind\":",quote(kind),
                  ",\"revision\":",session.revision,",\"sources\":[");
    for file,i in files {
        if i > 0 { req.push(','); }
        format(req,"{\"path\":",quote(file.path),",\"start\":",file.start,",\"length\":",file.end-file.start,",\"deleted\":false}");
    }
    req.append("]}");
    if !write_frame(session.id,req,payload) || !read_frame_data(session.id,response_meta,wasm,120000) { return false; }
    var rn: json::Node[>..] = [];
    var rd: u8[>..] = [];
    let res,_ = json::parse(response_meta,rn,rd);
    let success,valid = json::as_bool(json::member(res,"success"));
    let rev,number = json::as_i64(json::member(res,"revision"));
    if !valid || !number || string_field(res,"kind") != kind || int_field(res,"id") != session.seq ||
       string_field(res,"epoch") != session.epoch[..] { return false; }
    if build && success {
        // With native assets enabled the frame contains Wasm followed by
        // asset bytes. The compiler specifies the exact module boundary.
        let module = json::member(res,"wasmBytes");
        if module {
            let n,ok = json::as_i64(module);
            if !ok || n < 8 || n > wasm.len { return false; }
            wasm.resize(n);
        }
        session.revision++;
    }
    let analysis = json::member(json::member(res,"stats"),"analysis");
    session.replayed = success && string_field(analysis,"path") == "replay";
    if build && !success {
        let errors = json::member(res,"diagnostics");
        if errors && errors.first && string_field(errors.first,"code") == "lint_cache_miss" {
            session.cache_miss = true;
        }
    }
    session.success = success;
    return rev == session.revision;
}

// -1 leaves unconfigured projects on the ordinary CLI compiler path.
fn generated_project(action: Text, entry: Text, dest: Text, args: u8[:][:], extra: Text,
                     report: u8[>..]&, machine: bool, log: Text = "") -> i64 {
    if !one_of(action,"check-project build-project") { return -1; }
    var manifest: u8[>..] = [];
    let root = find_manifest(entry,manifest);
    if manifest.len == 0 { return -1; }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let config,_ = json::parse(manifest,nodes,decoded);
    let rules = json::member(config,"generators"); guard rules else { return -1; }
    var files: Generated[>..] = [];
    var paths: u8[>..] = [];
    var payload: u8[>..] = [];
    let error = generate_sources(root,rules,args,paths,files,payload);
    if error.len != 0 { return fail(error); }
    if files.len == 0 { return -1; }
    let build = action == "build-project";
    var cmd = str(tool("SQUIDC_BIN","squidc"),"\0serve-project\0");
    var i = 0;
    while i < args.len {
        let arg = args[i];
        i++;
        if one_of(arg,"--json --stdio --check-only") { continue; }
        if one_of(arg,"--prelude --std-root --alias --dependencies --input-mode") {
            if i == args.len { return fail(str("Missing value for ",arg)); }
            i++;
        } else { format(cmd,arg,"\0"); }
    }
    project_defaults(cmd,entry,args,"serve-project",extra);
    cmd.append(extra);
    let id = open_channel(cmd,(log.len > 0) as i64);
    if id == 0 { return fail("Cannot open compiler session for generated source"); }
    var response_meta: u8[>..] = [];
    var wasm: u8[>..] = [];
    var session = OverlaySession {id,..};
    let ok = open_overlay(session,absolute(entry),args) &&
             project_exchange(session,build,files,payload,response_meta,wasm);
    let _ = wait_process(id,2);
    let saved = save_log(id,log);
    close_process(id);
    if !saved { return fail("Cannot save compiler remarks"); }
    if !ok { return fail("Compiler rejected generated source request"); }
    var tree: json::Node[>..] = [];
    var strings: u8[>..] = [];
    let result,_ = json::parse(response_meta,tree,strings);
    let success = session.success;
    let diagnostics = json::member(result,"diagnostics");
    if diagnostics {
        var issue = diagnostics.first;
        while issue {
            source_diagnostic(issue,files,payload,report,machine);
            issue .= issue.next;
        }
    }
    if machine {
        format(report,"{\"kind\":\"compilation\",\"filename\":",quote(entry),",\"stage\":",quote(action),
               ",\"success\":",success,",\"wasm_bytes\":",wasm.len,"}\n");
    }
    if !success { return 1; }
    if build && (wasm.len == 0 || !write_file_atomic(dest,wasm)) { return fail("Cannot save compiled module"); }
    return 0;
}

fn save_log(child: i64, log: Text) -> bool {
    if log.len == 0 { return true; }
    var remarks: u8[>..] = [];
    drain(child,remarks,1);
    return write_file_atomic(log,remarks);
}

// Keep one replaceable record per entry. The compiler checks all inputs.
fn add_run_cache(flags: u8[>..]&, entry: Text, name: Text) {
    var cache: u8[>..] = [];
    if cache_directory(name,cache) {
        let path = absolute(entry);
        format(flags,"--run-cache\0",cache,"/",hash(path[..]),".bin\0");
    }
}

fn compile_sync(action: Text, entry: Text, dest: Text, flags: u8[:][:], report: u8[>..]&,
                machine: bool, extra: Text = "", log: Text = "", cache_run: bool = false) -> i64 {
    let code = generated_project(action,entry,dest,flags,extra,report,machine,log);
    if code >= 0 { return code; }
    var suffix = str(extra);
    if cache_run { add_run_cache(suffix,entry,"squid-run"); }
    let child = compile_project(action,entry,dest,flags,suffix,(log.len > 0) as i64);
    if child == 0 { return fail("Could not start squidc. Set SQUIDC_BIN."); }
    let status = wait_process(child,1);
    let saved = save_log(child,log);
    collect(child,report);
    if !saved { return fail("Cannot save compiler remarks"); }
    return status;
}
