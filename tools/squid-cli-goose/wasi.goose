import std;
import os;
import json;
import source;
import runtime;
import project;
import wasi_io;
import wasi_link;

struct Wasi {
    enabled: bool = false, buffered: bool = false, requested: Text = "",
    level: Text = "Os",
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

fn wasi_options(argv: u8[:][:], args: u8[:][>..]&, opts: Wasi&) -> i32 {
    var i = 0;
    var machine = false;
    for arg in argv { if arg == "--wasi" { opts.enabled = true; } }
    while i < argv.len {
        let arg = argv[i];
        i++;
        if arg == "--wasi" { continue; }
        if arg == "--json" { machine = true; continue; }
        if arg == "--export" || arg == "--wasi-buffered-stdin" {
            if !opts.enabled { return fail(str(arg," requires --wasi"),2); }
            if arg == "--export" {
                if i == argv.len || argv[i].len == 0 || starts_with(argv[i],"-") { return fail("Expected --export NAME",2); }
                opts.requested = argv[i];
                i++;
            } else { opts.buffered = true; }
        } else if opts.enabled && arg == "--wasm-opt" { opts.level = "O4"; }
        else if opts.enabled && starts_with(arg,"--wasm-opt=") {
            opts.level = opt_level(arg[11..]);
            if opts.level.len == 0 { return fail("Expected --wasm-opt=O2, O3, O4, Os, Oz or none",2); }
        } else if opts.enabled && arg == "--memory64" { return fail("WASI requires wasm32 memory",2); }
        else { args.push(arg); }
    }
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
fn valid_module(bytes: Text) -> bool {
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
    if !memory || !start || !done(rmod) { return false; }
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

fn optimize_wasi(bytes: Code&, level: Text, cold: const i64[:], args: u8[:][:]) -> Code {
    if level == "none" { return str("{\"status\":\"skipped\"}"); }
    var cmd = str("wasm-opt\0--enable-bulk-memory\0--enable-reference-types\0--enable-simd\0--enable-multivalue\0",
                  "--enable-sign-ext\0--enable-nontrapping-float-to-int\0--enable-mutable-globals\0");
    for flag in args {
        if one_of(flag,"--tail-calls --wasm3") { cmd.append("--enable-tail-call\0"); }
        if one_of(flag,"--relaxed-simd --wasm3") { cmd.append("--enable-relaxed-simd\0"); }
    }
    let before = bytes.len;
    if cold.len > 0 {
        var names: Code = [];
        uleb(names,cold.len);
        for idx in cold { uleb(names,idx); blob(names,str("__squid_cold_",idx)); }
        var meta = str("\x04name\x01");
        blob(meta,names);
        emit_section(bytes,0,meta);
        cmd.append("--no-inline=__squid_cold_*\0");
    }
    format(cmd,"-",level,"\0");
    let smaller = one_of(level,"Os Oz");
    if smaller { cmd.append("--converge\0"); }
    cmd.append("--strip-debug\0--strip-producers\0--strip-target-features\0-\0-o\0-\0");
    let child = spawn_process(cmd,bytes);
    bytes.resize(before);
    if child == 0 {
        write_stderr("note: wasm-opt not found on PATH. Keeping validated WASI output.\n");
        return str("{\"status\":\"not_found\"}");
    }
    let status = wait_process(child,1);
    var optimized: Code = [];
    collect(child,optimized);
    if status != 0 || !valid_module(optimized) {
        var error = str("Invalid optimizer output");
        if status != 0 { error = str("wasm-opt exited with status ",status); }
        write_stderr(str("warning: wasm-opt failed. Keeping validated WASI output. ",error,"\n"));
        return str("{\"status\":\"failed\",\"error\":",quote(error),"}");
    }
    if smaller && optimized.len >= before { return str("{\"status\":\"not_smaller\"}"); }
    bytes.resize(0); bytes.append(optimized);
    return str("{\"status\":\"applied\",\"before\":",before,",\"after\":",bytes.len,"}");
}

fn build_wasi(entry: Text, dest: Text, args: u8[:][:], opts: Wasi, machine: bool) -> i32 {
    let tmp = temporary_wasm();
    let child = compile_project("build-project",entry,tmp,args,"--single-shot\0");
    if child == 0 { return fail("Could not start squidc. Set SQUIDC_BIN."); }
    let status = wait_process(child,1);
    var report: Code = [];
    collect(child,report);
    var wasm: Code = [];
    let read = status == 0 && read_file(tmp,wasm);
    let _ = delete_file(tmp);
    if status != 0 {
        if machine { write_stdout(report); } else { write_stderr(report); }
        return status as i32;
    }
    var output: Code = [];
    var name: Code = [];
    var cold: i64[>..] = [];
    var error: Code = [];
    if !read { error.append("Cannot read compiler output"); }
    else { error.append(link_wasi(wasm,opts.requested,opts.buffered,output,name,cold)); }
    if error.len > 0 && name.len > 0 { format(error," for export `",name,"`"); }
    if error.len == 0 && !valid_module(output) { error.append("Generated WASI module failed validation in squid-host-goose"); }
    var opt: Code = [];
    if error.len == 0 {
        opt = optimize_wasi(output,opts.level,cold,args);
        if !write_file_atomic(dest,output) { error.append("Cannot save WASI module"); }
    }
    if error.len > 0 {
        if machine { print(str("{\"success\":false,\"wasi\":true,\"compiler\":",reports_json(report),",\"error\":",quote(error),"}")); }
        return fail(str("Failed to emit WASI module: ",error));
    }
    if machine {
        print(str("{\"success\":true,\"compiler\":",reports_json(report),",\"wasi\":true,\"export\":",quote(name),
                  ",\"bytes\":",output.len,",\"wasm_opt\":",opt,"}"));
    } else { print(str(dest,": ",output.len," bytes (wasi preview1, export `",name,"`)")); }
    return 0;
}
