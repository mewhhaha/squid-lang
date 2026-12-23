import policy;
import generators;
import std;
import os;
import json;
import source;
import runtime;
import project;
import wasi_io;
import wasi_link;

struct WasmBuild {
    cache: bool = true,
    wasi: bool = false, buffered: bool = false, requested: Text = "",
    level: Text = "", policy_args: Text = "", remarks: bool = false,
}

fn opt_level(option: Text) -> Text {
    var v = str(trim(option));
    to_lower(v);
    if one_of(v,"os s size") { return "Os"; }
    if one_of(v,"oz z") { return "Oz"; }
    if one_of(v,"o2 2") { return "O2"; }
    if one_of(v,"o3 3") { return "O3"; }
    if one_of(v,"o4 4") { return "O4"; }
    if one_of(v,"none o0 0 off") { return "none"; }
    return "";
}

fn build_options(argv: u8[:][:], args: u8[:][>..]&, opts: WasmBuild&, checks: Code&, native: bool) -> i32 {
    var roots = 0;
    var deps = false;
    var i = 0;
    var machine = false;
    for arg in argv { if arg == "--wasi" { opts.wasi = true; opts.level = "Os"; } }
    while i < argv.len {
        let arg = argv[i];
        i++;
        if one_of(arg,"--function --require --max-scratch --max-journal --max-payload") {
            if i == argv.len || argv[i].len == 0 || starts_with(argv[i],"--") { return fail(str("Expected value for ",arg),2); }
            if arg == "--function" { roots++; }
            format(checks,arg,"=",argv[i],"\0");
            i++;
            continue;
        }
        if arg == "--no-cache" { opts.cache = false; continue; }
        if arg == "--report-alloc" { opts.remarks = true; }
        if arg == "--dependencies" { deps = true; }
        if arg == "--wasi" { continue; }
        if arg == "--json" { machine = true; continue; }
        if arg == "--export" || arg == "--wasi-buffered-stdin" {
            if !opts.wasi { return fail(str(arg," requires --wasi"),2); }
            if arg == "--export" {
                if i == argv.len || argv[i].len == 0 || starts_with(argv[i],"-") { return fail("Expected --export NAME",2); }
                opts.requested = argv[i];
                i++;
            } else { opts.buffered = true; }
        } else if arg == "--wasm-opt" { opts.level = if opts.wasi { "O4" } else { "O2" }; }
        else if starts_with(arg,"--wasm-opt=") {
            opts.level = opt_level(arg[11..]);
            if opts.level.len == 0 { return fail("Expected --wasm-opt=O2, O3, O4, Os, Oz or none",2); }
        } else if opts.wasi && arg == "--memory64" { return fail("WASI requires wasm32 memory",2); }
        else { args.push(arg); }
    }
    if checks.len > 0 {
        if roots != 1 || opts.level.len > 0 || native || deps {
            return fail("Optimization checks require one --function and a plain Wasm project build",2);
        }
        if !opts.remarks { args.push("--report-alloc"); }
    }
    // Machine output and allocation reports describe this compilation.
    if machine || deps || opts.remarks { opts.cache = false; }
    if machine { args.push("--json"); }
    return 0;
}

fn reports_json(report: Text) -> Code {
    var nodes: json::Node[>..] = [];
    var decoded: Code = [];
    let _,err = json::parse(trim(report),nodes,decoded);
    if err.len == 0 { return str(trim(report)); }
    var out = str("[");
    for line in split(report,'\n') {
        if trim(line).len == 0 { continue; }
        if out.len > 1 { out.push(','); }
        var rows: json::Node[>..] = []; var data: Code = [];
        let _,error = json::parse(line,rows,data);
        if error.len == 0 { out.append(line); } else { out.append(quote(line)); }
    }
    out.push(']');
    return out;
}

// An optimizer may produce a valid Wasm module that no longer has the
// command interface. Require both exports before accepting its output.
fn command_exports(bytes: Text) -> bool {
    if !starts_with(bytes,"\0asm\x01\0\0\0") { return false; }
    var rmod = Cursor {data:bytes,pos:8,..};
    var start = false;
    var memory = false;
    while rmod.ok && rmod.pos < bytes.len {
        let kind = byte(rmod);
        let payload = string(rmod);
        if kind != 7 { continue; }
        var entries = Cursor {data:payload,..};
        if leb(entries) != 2 { return false; }
        for i in 2 {
            let name = string(entries);
            let tag = byte(entries);
            let index = leb(entries);
            if name == "memory" && tag == 2 && index == 0 { memory = true; }
            if name == "_start" && tag == 0 { start = true; }
        }
        if !done(entries) { return false; }
    }
    return memory && start && done(rmod);
}

fn valid_module(bytes: Text) -> bool {
    if !starts_with(bytes,"\0asm\x01\0\0\0") { return false; }
    let engine = Engine {..};
    let child = host(header(bytes,engine),engine,true);
    if child == 0 { return false; }
    let status = wait_process(child,1);
    var out: Code = [];
    collect(child,out);
    var r = Cursor {data:out,..};
    let code,_ = response(r);
    return status == 0 && code == 0;
}

// The optimizer may renumber functions and reorder sections. Compare
// complete Squid records and exported names and kinds, ignoring indices.
fn guest_contract(bytes: Text, items: Text[>..]&) -> bool {
    var abi: Export[>..] = [];
    if !exports(bytes,abi) { return false; }
    var r = Cursor {data:bytes,pos:8,..};
    while r.ok && r.pos < bytes.len {
        let kind = byte(r);
        let payload = string(r);
        var p = Cursor {data:payload,..};
        if kind == 0 {
            if starts_with(string(p),"squid:") { items.push(payload); }
            if !p.ok { return false; }
        } else if kind == 7 {
            let n = count(p);
            for i in n {
                let from = p.pos;
                let _ = string(p); let _ = byte(p);
                if !p.ok { return false; }
                items.push(payload[from..p.pos]);
                let _ = leb(p);
            }
            if !done(p) { return false; }
        }
    }
    return done(r);
}

fn same_contract(original: Text, optimized: Text) -> bool {
    var before: Text[>..] = [];
    var after: Text[>..] = [];
    if !guest_contract(original,before) || !guest_contract(optimized,after) || before.len != after.len { return false; }
    for item in before {
        var i = 0;
        while i < after.len && after[i] != item { i++; }
        if i == after.len { return false; }
        after[i] = after[after.len-1];
        after.resize(after.len-1);
    }
    return true;
}

// Replace debug names with temporary no-inline annotations only for the
// optimizer input. Function indices in squid:cold refer to this input.
fn optimizer_input(bytes: Text, cold: const i64[:]) -> Code {
    var input = str(bytes[..8]);
    var r = Cursor {data:bytes,pos:8,..};
    while r.ok && r.pos < bytes.len {
        let pos = r.pos;
        let kind = byte(r);
        let payload = string(r);
        var p = Cursor {data:payload,..};
        if kind != 0 || string(p) != "name" { input.append(bytes[pos..r.pos]); }
    }
    var names: Code = [];
    uleb(names,cold.len);
    for idx in cold { uleb(names,idx); blob(names,str("__squid_cold_",idx)); }
    var meta = str("\x04name\x01");
    blob(meta,names);
    emit_section(input,0,meta);
    return input;
}

fn optimize(bytes: Code&, opts: WasmBuild, cold: const i64[:], args: u8[:][:], error: Code&) -> Code {
    let level = opts.level;
    if level == "none" { return str("{\"status\":\"skipped\"}"); }
    var cmd = str("wasm-opt\0--enable-bulk-memory\0--enable-reference-types\0--enable-simd\0--enable-multivalue\0",
                  "--enable-sign-ext\0--enable-nontrapping-float-to-int\0--enable-mutable-globals\0");
    for flag in args {
        if flag == "--memory64" { cmd.append("--enable-memory64\0"); }
        if one_of(flag,"--tail-calls --wasm3") { cmd.append("--enable-tail-call\0"); }
        if one_of(flag,"--relaxed-simd --wasm3") { cmd.append("--enable-relaxed-simd\0"); }
    }
    if !opts.wasi { cmd.append("--enable-multimemory\0"); }
    let before = bytes.len;
    if cold.len > 0 { cmd.append("--no-inline=__squid_cold_*\0"); }
    if level == "O4" && !opts.wasi {
        // Bound single-use kernels, but give small, call-free, loop-free
        // helpers more room to inline into the remaining hot loops.
        cmd.append("--one-caller-inline-max-function-size=384\0");
        cmd.append("--flexible-inline-max-function-size=32\0");
    }
    format(cmd,"-",level,"\0");
    let smaller = one_of(level,"Os Oz");
    if smaller { cmd.append("--converge\0"); }
    if opts.wasi { cmd.append("--strip-debug\0--strip-producers\0--strip-target-features\0"); }
    cmd.append("-\0-o\0-\0");
    var child: i64 = 0;
    if cold.len > 0 { child = spawn_process(cmd,optimizer_input(bytes,cold)); }
    else { child = spawn_process(cmd,bytes); }
    if child == 0 {
        if opts.wasi { write_stderr("note: wasm-opt not found on PATH. Keeping validated WASI output.\n"); }
        else { error.append("wasm-opt not found on PATH"); }
        return str("{\"status\":\"not_found\"}");
    }
    let status = wait_process(child,1);
    var optimized: Code = [];
    collect(child,optimized);
    if status != 0 { format(error,"wasm-opt exited with status ",status); }
    else if !valid_module(optimized) || (opts.wasi && !command_exports(optimized)) { error.append("Invalid optimizer output"); }
    else if !opts.wasi && !same_contract(bytes,optimized) { error.append("wasm-opt changed Squid guest metadata or exports"); }
    if error.len > 0 {
        if !opts.wasi { return str(""); }
        write_stderr(str("warning: wasm-opt failed. Keeping validated WASI output. ",error,"\n"));
        let failed = str("{\"status\":\"failed\",\"error\":",quote(error),"}");
        error.resize(0);
        return failed;
    }
    if opts.wasi && smaller && optimized.len >= before { return str("{\"status\":\"not_smaller\"}"); }
    bytes.resize(0); bytes.append(optimized);
    return str("{\"status\":\"applied\",\"before\":",before,",\"after\":",bytes.len,"}");
}

// Check the exact module being delivered. Keep the compiler's diagnostics
// separate from the checker's JSON receipt, including for virtual sources.
fn checked_build(entry: Text, dest: Text, args: u8[:][:], opts: WasmBuild, machine: bool) -> i32 {
    let tmp = temporary_path();
    let log = str(tmp,".log");
    var report: Code = [];
    let status = compile_sync("build-project",entry,tmp,args,report,machine,"",log);
    if opts.remarks || status != 0 {
        var remarks: Code = [];
        if read_file(log,remarks) { write_stderr(remarks); }
    }
    var result = status as i32;
    var module: Code = [];
    var receipt: Code = [];
    if status != 0 {
        if machine { write_stdout(report); } else { write_stderr(report); }
    } else if !read_file(tmp,module) { result = fail("Cannot read staged module"); }
    else {
        let cmd = str("python3\0-I\0-c\0",checker,"\0",tmp,"\0--report\0",log,"\0--entry\0",entry,"\0",opts.policy_args);
        result = command(cmd,receipt);
        if result == 0 && !write_file_atomic(dest,module) { result = fail("Cannot save checked Wasm module"); }
        else if machine { write_stdout(receipt); }
        else if result == 0 { print(str(dest,": ",module.len," bytes, optimization checks passed")); }
    }
    let _ = delete_file(log);
    let _ = delete_file(tmp);
    return result;
}

fn staged_build(entry: Text, dest: Text, args: u8[:][:], opts: WasmBuild, machine: bool) -> i32 {
    let tmp = temporary_path();
    let extra = if opts.wasi { "--single-shot\0" } else { "" };
    var report: Code = [];
    let status = compile_sync("build-project",entry,tmp,args,report,machine,extra,"",opts.cache);
    var wasm: Code = [];
    var output: Code = [];
    var read = false;
    if status == 0 {
        if opts.wasi { read = read_file(tmp,wasm); }
        else { read = read_file(tmp,output); }
    }
    let _ = delete_file(tmp);
    if status != 0 {
        if machine { write_stdout(report); } else { write_stderr(report); }
        return status as i32;
    }
    var name: Code = [];
    var cold: i64[>..] = [];
    var error: Code = [];
    if !read { error.append("Cannot read compiler output"); }
    else if opts.wasi {
        error.append(link_wasi(wasm,opts.requested,opts.buffered,output,name,cold));
        if error.len > 0 && name.len > 0 { format(error," for export `",name,"`"); }
        if error.len == 0 && (!command_exports(output) || !valid_module(output)) {
            error.append("Generated WASI module failed validation in squid-host-goose");
        }
    } else {
        var meta = Cursor {data:section(output,"squid:cold"),..};
        if byte(meta) == 1 {
            let n = count(meta);
            for i in n {
                let idx = leb(meta);
                if meta.ok { cold.push(idx); }
            }
        }
    }
    var opt: Code = [];
    if error.len == 0 {
        opt = optimize(output,opts,cold,args,error);
        if error.len == 0 && !write_file_atomic(dest,output) { error.append("Cannot save Wasm module"); }
    }
    if error.len > 0 {
        if machine {
            if opts.wasi { print(str("{\"success\":false,\"wasi\":true,\"compiler\":",reports_json(report),",\"error\":",quote(error),"}")); }
            else { print(str("{\"success\":false,\"compiler\":",reports_json(report),",\"wasm_opt\":{\"status\":\"failed\",\"error\":",quote(error),"}}")); }
        }
        if opts.wasi { return fail(str("Failed to emit WASI module: ",error)); }
        return fail(str("Failed to optimize Wasm: ",error));
    }
    if machine {
        var summary = str("{\"success\":true,\"compiler\":",reports_json(report));
        if opts.wasi { format(summary,",\"wasi\":true,\"export\":",quote(name)); }
        print(str(summary,",\"bytes\":",output.len,",\"wasm_opt\":",opt,"}"));
    } else if opts.wasi { print(str(dest,": ",output.len," bytes (wasi preview1, export `",name,"`)")); }
    else { print(str(dest,": ",output.len," bytes")); }
    return 0;
}
