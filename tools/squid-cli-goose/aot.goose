import std;
import os;
import binary;
import source;
import version;
import project;
import runtime;
import aot_trace;
import wasm_build;

struct Aot {
    enabled: bool = false, backend: Text = "", output: Text = "", pages: bool = false,
    cpu: Text = "", c_opt: Text = "", generate: Text = "", use_profile: Text = "",
}

fn aot_options(argv: u8[:][:], args: u8[:][>..]&, a: Aot&) -> i32 {
    args.append(argv[..2]);
    var i = 2;
    var peak = false;
    while i < argv.len {
        let flag = argv[i];
        i++;
        var tier: u8[>..] = [];
        if flag == "--aot" { a.enabled = true; }
        else if flag == "--guard-pages" { a.pages = true; a.enabled = true; }
        else if starts_with(flag,"--opt=") { tier.append(flag[6..]); }
        else if one_of(flag,"--backend --opt --c-opt --target-cpu --pgo-gen --pgo-use") || (flag == "-o" && argv[1] == "build") {
            if i == argv.len { return fail(str("Missing value for ",flag),2); }
            let v = argv[i];
            i++;
            a.enabled = true;
            if flag == "--backend" { a.backend = v; }
            else if flag == "--opt" { tier.append(v); }
            else if flag == "--c-opt" { a.c_opt = v; }
            else if flag == "--target-cpu" { a.cpu = v; }
            else if flag == "--pgo-gen" { a.generate = v; }
            else if flag == "--pgo-use" { a.use_profile = v; }
            else { a.output = v; }
        } else { args.push(flag); }
        if flag == "--opt" || starts_with(flag,"--opt=") {
            if !one_of(tier,"fast peak") { return fail("Expected --opt=fast or --opt=peak",2); }
            peak = tier[..] == "peak";
            a.enabled = true;
        }
    }
    if !a.enabled { return 0; }
    if a.backend.len == 0 {
        a.backend = native_backend;
        if peak { a.backend = "c"; }
    }
    if a.generate.len > 0 && a.use_profile.len > 0 { return fail("Cannot combine --pgo-gen and --pgo-use",2); }
    if a.backend == "c" {
        if a.generate.len+a.use_profile.len > 0 { return fail("Profile-guided optimization requires a native backend",2); }
        if a.c_opt.len == 0 { a.c_opt = "O2"; }
    } else if a.c_opt.len > 0 { return fail("--c-opt requires the C backend",2); }
    return 0;
}

fn build_native(a: Aot, wasm: Text, library: u8[>..]&, optional: bool = false) -> i32 {
    var cache: u8[>..] = [];
    if !cache_directory("squid-aot",cache) {
        if optional { return 1; }
        return fail("Cannot create AOT cache. Set XDG_CACHE_HOME.");
    }
    var cmd = str(tool("WTIME_AOT_BIN","wtime-aot"),"\0build\0",wasm,"\0--cache\0",cache,"\0--cdylib\0--backend\0",a.backend,"\0");
    if a.pages || one_of(a.backend,"x64 aarch64") { cmd.append("--guard-pages\0"); }
    if a.c_opt.len > 0 { format(cmd,"--c-opt\0",a.c_opt,"\0"); }
    if a.cpu.len > 0 { format(cmd,"--target-cpu\0",a.cpu,"\0"); }
    if a.generate.len > 0 { format(cmd,"--pgo-gen\0",a.generate,"\0"); }
    if a.use_profile.len > 0 { format(cmd,"--pgo-use\0",a.use_profile,"\0"); }
    var output: u8[>..] = [];
    // A C compiler warns about some machines that --target-cpu native names.
    let status = command(cmd,output,optional,true);
    if optional && status != 0 { return status; }
    if status != 0 { return fail(str("wtime-aot build failed: ",output),status); }
    let report = trim(output);
    let path = report[rfind(report,"\n")+1..];
    if path.len == 0 || !file_exists(path) {
        if optional { return 1; }
        return fail("wtime-aot did not return a library");
    }
    library.append(path);
    return 0;
}

fn save_native(a: Aot, entry: Text, wasm: Text) -> i32 {
    var lib: u8[>..] = [];
    let status = build_native(a,wasm,lib);
    if status != 0 { return status; }
    var dest = str(a.output);
    if dest.len == 0 {
        var stem = wasm.len;
        if ends_with(wasm,".wasm") { stem -= 5; }
        format(dest,wasm[..stem],lib[rfind(lib,".")..]);
    }
    if dest[..] == entry || dest[..] == wasm { return fail("Expected a separate native output path",2); }
    var data: u8[>..] = [];
    if !read_file(lib,data) || !write_file_atomic(dest,data) { return fail(str("Cannot save library to ",dest)); }
    print(dest);
    return 0;
}

fn run_native(a: Aot, wasm: Text, f: Export, data: Text) -> i32 {
    let param = type_name(f.param);
    let result = type_name(f.result);
    let runner = tool("SQUID_AOT_RUNNER","squid-aot-runner");
    if !file_exists(runner) { return fail("squid run --aot requires squid-aot-runner",2); }
    // Return the same bytes as the interpreter so both paths use display_result.
    var kind: Text = "";
    if one_of(result,"Unit Bool U8 U32 I32") { kind = "raw_i32"; }
    else if one_of(result,"U64 I64") { kind = "raw_i64"; }
    else if result == "F32" { kind = "raw_f32"; }
    else if result == "F64" { kind = "raw_f64"; }
    else if !f.constant && result == "#[U8]" { kind = "raw_u8_arr"; }
    else if !f.constant && result == "#[U32]" { kind = "raw_u32_arr"; }
    else { return fail(str("Unsupported AOT result ",result),2); }
    // Validate before adapting the import. Leave public Wasm and saved
    // libraries alone: only this runner understands the packed callback.
    var adapted: u8[>..] = [];
    if section(wasm,"squid:debug") == "\x01" {
        if !valid_module(wasm) || !link_aot_trace(wasm,adapted) { return fail("Invalid AOT trace module",2); }
    }
    let tmp = temporary_path();
    if !write_file_atomic(tmp,if adapted.len == 0 { wasm } else { adapted[..] }) {
        return fail("Cannot stage Wasm module");
    }
    var lib: u8[>..] = [];
    let status = build_native(a,tmp,lib);
    let _ = delete_file(tmp);
    if status != 0 { return status; }
    var cmd = str(runner,"\0",lib,"\0",f.name,"\0");
    if f.constant {
        format(cmd,"global\0",kind,"\0","0\0");
    } else if ends_with(param,"]") {
        if starts_with(param,"&") { cmd.append("view_hex\0"); }
        else { cmd.append("arr_hex\0"); }
        format(cmd,kind,"\0");
        let count = data.len/width_of(param[2..param.len-1]);
        let digits = "0123456789abcdef";
        for b in data { cmd.push(digits[b >> 4]); cmd.push(digits[b & 15]); }
        format(cmd,"\0",count,"\0");
    } else {
        format(cmd,"u64\0",kind,"\0",binary::u64le(data,0),"\0");
    }
    var raw: u8[>..] = [];
    let code = command(cmd,raw);
    if code != 0 { return code; }
    return display_result(f.result,raw);
}
