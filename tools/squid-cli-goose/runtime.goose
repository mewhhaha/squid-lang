import generators;
import aot;
import std;
import os;
import binary;
import source;
import project;

struct Cursor { data: Text, pos: i64 = 0, ok: bool = true }
fn take(r: Cursor&, n: i64) -> Text {
    if !r.ok || n < 0 || n > r.data.len-r.pos { r.ok = false; return ""; }
    r.pos += n;
    return r.data[r.pos-n..r.pos];
}
fn byte(r: Cursor&) -> u8 {
    if r.pos >= r.data.len { r.ok = false; return 0; }
    r.pos++;
    return r.data[r.pos-1];
}
fn word(r: Cursor&) -> i64 {
    let v = take(r,4);
    if !r.ok { return 0; }
    return binary::u32le(v,0) as i64;
}
fn leb(r: Cursor&) -> i64 {
    var value = 0;
    for i in 5 {
        let b = byte(r);
        value |= ((b as i64) & 127) << (7*i);
        if b < 128 && value <= 0xffffffff { return value; }
    }
    r.ok = false;
    return 0;
}
fn string(r: Cursor&) -> Text {
    let n = leb(r);
    return take(r,n);
}

fn section(wasm: Text, key: Text) -> Text {
    if wasm.len < 8 || wasm[..8] != "\0asm\x01\0\0\0" { return ""; }
    var r = Cursor {data:wasm,pos:8,..};
    var start = -1;
    var end = -1;
    while r.ok && r.pos < wasm.len {
        let kind = byte(r);
        let len = leb(r);
        let payload = take(r,len);
        if kind != 0 { continue; }
        var c = Cursor {data:payload,..};
        if string(c) == key && c.ok {
            if start >= 0 { return ""; }
            end = r.pos;
            start = end-len+c.pos;
        }
    }
    if !r.ok || start < 0 { return ""; }
    return wasm[start..end];
}

struct Export { name: Text, param: u8, result: u8, constant: bool, stream: bool }
fn type_name(tag: u8) -> Text {
    let types: Text[41] = ["Unit","U32","Bool","F32","Foreign","#[U32]","#[F32]",
        "","","","","","","","U8","I32","U64","I64","F64","#[U8]","#[I32]","#[U64]","#[I64]","#[F64]",
        "&[U32]","&[F32]","&[U8]","&[I32]","&[U64]","&[I64]","&[F64]","HostPair","I8","U16","I16",
        "#[I8]","#[U16]","#[I16]","&[I8]","&[U16]","&[I16]"];
    if tag >= types.len { return ""; }
    return types[tag];
}

fn exports(wasm: Text, out: Export[>..]&) -> bool {
    var r = Cursor {data:section(wasm,"squid:abi"),..};
    if leb(r) != 8 { return false; }
    for group in 2 {
        let n = leb(r);
        if n > r.data.len { return false; }
        for i in n {
            let name = string(r);
            var param: u8 = 0;
            var stream = false;
            if group == 0 {
                param = byte(r);
                if param == 4 || param == 31 { stream = take(r,2) == "\x01\x1a" && param == 4; }
            }
            let result = byte(r);
            if !r.ok || name.len == 0 || type_name(param).len == 0 || type_name(result).len == 0 { return false; }
            out.push(Export {name,param,result,group == 1,stream});
        }
    }
    return r.ok && r.pos == r.data.len;
}

struct Engine { profile: Text = "all-phase3-core", fuel: u64 = 0, limited: bool = false }
fn header(wasm: Text, engine: Engine) -> u8[>..] {
    var input: u8[>..] = [];
    binary::write_u32le(input,wasm.len as u32);
    binary::write_u32le(input,if engine.limited { 1 } else { 0 });
    binary::write_u64le(input,engine.fuel);
    input.append(wasm);
    return input;
}

fn call(input: u8[>..]&, name: Text, payload: Text) {
    binary::write_u32le(input,name.len as u32);
    binary::write_u32le(input,payload.len as u32);
    input.append(name);
    input.append(payload);
}

fn host(input: Text, engine: Engine, check: bool = false) -> i64 {
    let mode = if check { "check" } else { "squid-v2" };
    let cmd = str(tool("SQUID_GOOSE_HOST","squid-host-goose"),"\0",mode,"\0",engine.profile,"\0");
    return spawn_process(cmd,input);
}

fn response(r: Cursor&) -> i64,Text {
    let code = word(r);
    let len = take(r,8);
    if !r.ok { return 1,"Missing Goose host response"; }
    let size = binary::u64le(len,0);
    if size > (r.data.len-r.pos) as u64 { r.ok = false; return 1,"Truncated Goose host response"; }
    return code,take(r,size as i64);
}

fn trap_detail(wasm: Text, data: Text) -> u8[>..] {
    if data.len < 8 { return str("Guest trapped"); }
    let site = binary::u32le(data,0);
    var r = Cursor {data:section(wasm,"squid:traps"),..};
    if byte(r) == 1 {
        let count = word(r);
        for i in count {
            let _ = take(r,13);
            let len = word(r);
            let msg = take(r,len);
            if !r.ok { break; }
            if i+1 == site && msg.len > 0 { return str(data[8..],": ",msg); }
        }
    }
    return str(data[8..]);
}

fn width_of(t: Text) -> i64 {
    if one_of(t,"U8 I8") { return 1; }
    if one_of(t,"U16 I16") { return 2; }
    if one_of(t,"U32 I32 F32") { return 4; }
    return 8;
}

fn encode_scalar(out: u8[>..]&, t: Text, s: Text, size: i64) -> bool {
    var bits: u64 = 0;
    let width = width_of(t);
    if t == "Unit" {
        if s.len > 0 && s != "()" { return false; }
    } else if t == "Bool" {
        if s == "true" { bits = 1; } else if s != "false" { return false; }
    } else if t == "F32" || t == "F64" {
        let v,ok = parse_flt(s);
        if !ok { return false; }
        if t == "F32" { bits = binary::bits_of_f32(v as! f32); }
        else { bits = binary::bits_of_f64(v); }
    } else if starts_with(t,"U") {
        let v,ok = parse_uint(s);
        if !ok || (width < 8 && v >= (1 as u64 << (width*8))) { return false; }
        bits = v;
    } else if starts_with(t,"I") {
        let v,ok = parse_int(s);
        if !ok { return false; }
        if width < 8 {
            let limit = 1 << (width*8-1);
            if v < -limit || v >= limit { return false; }
        }
        bits = v as! u64;
    } else { return false; }
    for i in size { out.push((bits >> (8*i)) as! u8); }
    return true;
}

fn argument(out: u8[>..]&, tag: u8, s: Text) -> bool {
    let name = type_name(tag);
    if !ends_with(name,"]") { return encode_scalar(out,name,s,8); }
    let t = name[2..name.len-1];
    let begin = if starts_with(s,"#[") { 2 } else { 1 };
    if (!starts_with(s,"[") && begin == 1) || !ends_with(s,"]") { return false; }
    let items = trim(s[begin..s.len-1]);
    if items.len == 0 { return true; }
    for item in split(items,',') {
        if !encode_scalar(out,t,trim(item),width_of(t)) { return false; }
    }
    return true;
}

fn show_scalar(out: u8[>..]&, t: Text, data: Text) {
    var bits: u64 = 0;
    for c,i in data { bits |= (c as u64) << (8*i); }
    if t == "Unit" { out.append("()"); }
    else if t == "Bool" { format(out,bits != 0); }
    else if t == "F32" { format(out,binary::f32_of_bits(bits as! u32)); }
    else if t == "F64" { format(out,binary::f64_of_bits(bits)); }
    else if t == "I8" { format(out,bits as! i8); }
    else if t == "I16" { format(out,bits as! i16); }
    else if t == "I32" { format(out,bits as! i32); }
    else if t == "I64" { format(out,bits as! i64); }
    else if t == "U32" { format(out,bits as! u32); }
    else { format(out,bits); }
}

fn display_result(tag: u8, data: Text) -> i32 {
    let name = type_name(tag);
    var out: u8[>..] = [];
    if ends_with(name,"]") {
        let t = name[2..name.len-1];
        let width = width_of(t);
        if data.len % width != 0 { return fail("Truncated result"); }
        out.append("#[");
        for i in data.len/width {
            if i != 0 { out.append(", "); }
            show_scalar(out,t,data[i*width..(i+1)*width]);
        }
        out.push(']');
    } else {
        if data.len != 8 { return fail("Truncated scalar"); }
        show_scalar(out,name,data);
    }
    print(out);
    return 0;
}

fn temporary_path(suffix: Text = ".wasm") -> u8[>..] {
    var tmp: u8[>..] = [];
    if !env("TMPDIR",tmp) && !env("TEMP",tmp) { tmp.append("/tmp"); }
    return str(tmp,"/squid-",random_seed(),suffix);
}

let no_host = "Could not start squid-host-goose. Set SQUID_GOOSE_HOST.";
fn runtime_command(argv: u8[:][:], aot: Aot) -> i32 {
    if argv.len < 3 { return fail("Expected an input module",2); }
    let action = argv[1];
    if !aot.enabled && !file_exists(tool("SQUID_GOOSE_HOST","squid-host-goose")) { return fail(no_host,2); }
    var engine = Engine {..};
    var cache_run = true;
    var opts: u8[:][>..] = [];
    var values: Text[>..] = [];
    var i = 2;
    while i < argv.len {
        let a = argv[i];
        i++;
        if action == "run" && a == "--no-cache" { cache_run = false; continue; }
        if a == "--dependencies" { cache_run = false; }
        if aot.enabled && one_of(a,"--profile --fuel") { return fail(str(a," requires interpreter execution"),2); }
        if a == "--profile" && i < argv.len {
            if !one_of(argv[i],"mvp stable-core untrusted-worker all-phase3-core") { return fail("unknown wtime profile",2); }
            engine.profile = argv[i];
            i++;
        } else if a == "--fuel" && i < argv.len {
            let v,ok = parse_uint(argv[i]);
            if !ok { return fail("Invalid --fuel",2); }
            engine.limited = true;
            engine.fuel = v;
            i++;
        } else if starts_with(a,"--") {
            opts.push(a);
            if one_of(a,"--prelude --std-root --alias --dependencies --input-mode --stack-mb --heap-mb --transport-mb --frontend-workers --semantic-workers") && i < argv.len {
                opts.push(argv[i]);
                i++;
            }
        } else { values.push(a); }
    }
    if values.len == 0 { return fail("Expected an input module",2); }
    let path = values[0];
    let positional = values[1..];
    if positional.len > 2 || (action != "run" && positional.len > 0) { return fail("Unexpected argument",2); }
    if opts.len > 0 && (action != "run" || !ends_with(path,".sq")) { return fail(str("Unexpected option ",opts[0]),2); }
    var wasm: u8[>..] = [];
    if action == "run" && ends_with(path,".sq") {
        let tmp = temporary_path();
        var report: u8[>..] = [];
        let status = compile_sync("build-project",path,tmp,opts,report,false,"","",cache_run);
        let ok = read_file(tmp,wasm);
        let _ = delete_file(tmp);
        if status != 0 || !ok { return fail(report); }
    } else if !read_file(path,wasm) { return fail(str("Cannot read ",path)); }
    var abi: Export[>..] = [];
    let valid = exports(wasm,abi);
    var input = header(wasm,engine);
    var result: u8 = 0;
    if action == "run" {
        if !valid { return fail("Missing or invalid squid:abi"); }
        var selected = -1;
        for f,j in abi {
            if positional.len > 0 && positional[0] == f.name { selected = j; }
            else if positional.len == 0 && (f.name == "main" || abi.len == 1) { selected = j; }
        }
        if selected < 0 { return fail("Specify a valid export name",2); }
        let f = abi[selected];
        let value = if positional.len == 2 { positional[1] } else { "" };
        var data: u8[>..] = [];
        if !argument(data,f.param,value) { return fail(str("Expected ",type_name(f.param)," argument"),2); }
        if aot.enabled {
            let param = type_name(f.param);
            var count = 0;
            if ends_with(param,"]") { count = data.len/width_of(param[2..param.len-1]); }
            return run_native(aot,wasm,temporary_path(),f.name,param,type_name(f.result),data,count);
        }
        call(input,f.name,data);
        result = f.result;
    }
    let child = host(input,engine,action != "run");
    if child == 0 { return fail(no_host,2); }
    let status = wait_process(child,1);
    var output: u8[>..] = [];
    collect(child,output);
    var r = Cursor {data:output,..};
    let code,data = response(r);
    if code == 3 { return fail(trap_detail(wasm,data),3); }
    if code != 0 || status != 0 { return fail(str("Goose validation or execution failed: ",data),2); }
    if action == "run" { return display_result(result,data); }
    if action == "validate" { print(str(path,": valid")); return 0; }
    if !valid { return fail("Missing or invalid squid:abi"); }
    print("squid:abi v8");
    for f in abi {
        if f.constant { print(str("  const ",f.name,": ",type_name(f.result))); }
        else { print(str("  func ",f.name," (",type_name(f.param),") -> ",type_name(f.result))); }
    }
    return 0;
}
