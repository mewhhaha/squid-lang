// One ABI 8 module per process and a fresh store per call. Only Squid imports are linked into the guest.
// The CLI validates the manifest and selects the export. Read its types
// from the actual module, never from a caller-supplied pointer or type.
import std;
import os;
import binary;
import types.error;
import types.features;
import types.types;
import types.parallel;
import decode.reader;
import decode.module;
import validate.validator;
import validate.streaming;
import runtime.store;
import runtime.invoke;
import runtime.inspect;
import runtime.host;
import runtime.exec;

// One length-prefixed reply per request. Diagnostics share this channel
// with results so the guest can stream traces directly to stderr.
fn reply(status: u32, data: const u8[:]) {
    var header: u8[>..] = [];
    binary::write_u32le(header,status);
    binary::write_u64le(header,data.len as u64);
    write_stdout(header);
    write_stdout(data);
    flush_stdout();
}

fn require(ok: bool, why: const u8[:]) {
    if !ok { reply(1,why); exit(1); }
}

fn check(e: wtype::Error) {
    if !wtype::err_is_ok(e) {
        var msg: u8[>..] = [];
        wtype::format_error(msg, e);
        reply(1,msg);
        exit(1);
    }
}

fn width(tag: u8) -> u64 {
    match tag {
        19, 26, 35, 38 => { return 1; },
        36, 37, 39, 40 => { return 2; },
        5, 6, 20, 24, 25, 27 => { return 4; },
        21, 22, 23, 28, 29, 30 => { return 8; },
        _ => { return 0; },
    }
}

fn view(tag: u8) -> bool {
    (tag >= 24 && tag <= 30) || (tag >= 38 && tag <= 40)
}

fn machine(tag: u8) -> wtype::ValKind {
    match tag {
        3 => { return wtype::ValKind.F32; },
        4 => { return wtype::ValKind.Ref; },
        16, 17, 31 => { return wtype::ValKind.I64; },
        18 => { return wtype::ValKind.F64; },
        _ => { return wtype::ValKind.I32; },
    }
}

fn byte(r: wdec::Reader&) -> u8 {
    let v,e = wdec::r_byte(r);
    check(e);
    return v;
}

fn number(r: wdec::Reader&) -> u32 {
    let v,e = wdec::r_u32(r);
    check(e);
    return v;
}

struct Target {
    constant: bool = false,
    param: u8 = 0,
    result: u8 = 0,
}

// Validate all declared signatures before invoking any guest export.
fn manifest(eng: const wrt::Engine&, s: const wrt::Store&, inst: i64,
            data: const u8[:], name: const u8[:], single: bool) -> Target {
    var r = wdec::reader_new(data,eng.config.features);
    require(number(r) == 8,"expected Squid ABI 8");
    var target = Target {};
    var found = false;
    var ty = wrt::ExternalType {};
    for group in 2 {
        let count = number(r);
        for i in count {
            let size = number(r);
            let key,e = wdec::r_take(r,size);
            check(e);
            let h,eh = wrt::store_export_handle(s,inst,key);
            check(eh);
            check(wrt::store_external_type(eng,s,h,ty));
            var param: u8 = 0;
            if group == 0 {
                param = byte(r);
                if param == 4 || param == 31 { let _ = byte(r); let _ = byte(r); }
            }
            let result = byte(r);
            if group == 0 {
                let pair = single && view(param);
                require(ty.kind == wtype::ExternalKind.Func && ty.results.len == 1
                    && ty.results[0].kind == machine(result)
                    && ty.params.len == (if pair { 2 } else { 1 })
                    && ty.params[0].kind == machine(param)
                    && (param != 4 || ty.params[0] == wtype::vt_externref())
                    && (!pair || ty.params[1].kind == wtype::ValKind.I32),
                    "mismatched Wasm function signature");
            } else {
                require(ty.kind == wtype::ExternalKind.Global && ty.global_type.value.kind == machine(result),
                        "mismatched Wasm global type");
            }
            if key == name {
                found = true;
                target = Target { constant: group == 1, param: param, result: result };
            }
        }
    }
    check(wdec::r_finish(r));
    for helper in ["squid:allocate","squid:reset","squid:alloc_raw","squid:par_run","squid:finish_invocation"] {
        let h,e = wrt::store_export_handle(s,inst,helper);
        if !wtype::err_is_ok(e) { continue; }
        check(wrt::store_external_type(eng,s,h,ty));
        let finish = helper == "squid:finish_invocation";
        require(ty.kind == wtype::ExternalKind.Func && ty.results.len == 1
            && ty.results[0].kind == wtype::ValKind.I32
            && ty.params.len == (if finish { 0 } else { 1 })
            && (finish || ty.params[0].kind == wtype::ValKind.I32),
            "mismatched Wasm helper signature");
    }
    require(found,"export missing from squid:abi");
    if single { require(width(target.param) == 0 && width(target.result) == 0,"single-shot packet memory is private"); }
    return target;
}

fn memory(s: const wrt::Store&, inst: i64, name: const u8[:]) -> wrt::HostHandle {
    let h,e = wrt::store_export_handle(s,inst,name);
    check(e);
    require(h.kind == wtype::ExternalKind.Memory,"expected memory export");
    return h;
}

fn word(s: const wrt::Store&, mem: wrt::HostHandle, at: u64) -> u32 {
    var data: u8[>..] = [];
    check(wrt::store_read_memory(s,mem,at,4,data));
    return binary::u32le(data,0);
}

const TRACE: u32 = 1;
const PAR: u32 = 2;
const FOREIGN: u32 = 3;

fn link(eng: wrt::Engine&, s: wrt::Store&, id: i64) -> bool {
    let m = eng.modules[id];
    var parallel = false;
    for imp in eng.pool.imports[m.imports_start..m.imports_start + m.imports_len] {
        if imp.kind != wdec::ImportKindTag.Func && imp.kind != wdec::ImportKindTag.ExactFunc { continue; }
        let ns = wrt::eng_mod_slice(eng,id,imp.module_span);
        let name = wrt::eng_mod_slice(eng,id,imp.name_span);
        if ns == "squid:debug" && name == "trace" {
            check(wrt::store_add_host_func(eng,s,ns,name,TRACE,0,
                [wtype::vt_i32(),wtype::vt_i32()],[]));
        } else if ns == "squid:par" && name == "dispatch" {
            parallel = true;
            check(wrt::store_add_host_func(eng,s,ns,name,PAR,0,[wtype::vt_i32()],[wtype::vt_i32()]));
        } else if ns == "squid:host/1" {
            // An unused callback declaration must not prevent other exports
            // from running. The CLI has no callback to supply on invocation.
            let f,e = wrt::store_create_module_host_func(eng,s,id,imp.type_idx,FOREIGN,0);
            check(e);
            wrt::store_define_link(s,ns,name,wrt::ExternVal { kind: wtype::ExternalKind.Func, addr: f });
        }
    }
    return parallel;
}

// Match the CLI's synchronous dispatch. The guest owns the work packet
// and reads the returned status before reusing its storage.
fn dispatch(eng: wrt::Engine&, s: wrt::Store&, inst: i64) -> wtype::Error {
    let packet = s.stack.pop();
    let f,e = wrt::store_export_func(s,inst,"squid:par_run");
    if !wtype::err_is_ok(e) { s.stack.push(wtype::val_i32(1)); return wtype::err_ok(); }
    let out = wrt::invoke_handle(eng,s,f,[packet]);
    if !wtype::err_is_ok(out.err) { return out.err; }
    if out.kind == wrt::OutcomeKind.Returned && out.results_len == 1 {
        s.stack.push(s.last_results[out.results_start]);
    } else { s.stack.push(wtype::val_i32(1)); }
    return wtype::err_ok();
}

// The trace import receives a borrowed slice of Unicode scalar values.
fn trace(s: wrt::Store&, inst: i64) -> wtype::Error {
    let count = s.stack.pop().lo;
    let base = s.stack.pop().lo;
    let mem,e = wrt::store_export_handle(s,inst,"squid:memory");
    if !wtype::err_is_ok(e) { return e; }
    var data: u8[>..] = [];
    let err = wrt::store_read_memory(s,mem,base,count*4,data);
    if !wtype::err_is_ok(err) { return err; }
    var line: u8[>..] = [];
    for i in data.len/4 {
        let c = binary::u32le(data,i*4) as i64;
        push_utf8(line,if c >= 0xd800 && c <= 0xdfff { 0xfffd } else { c });
    }
    line.push(10);
    write_stderr(line);
    return wtype::err_ok();
}

fn invoke(eng: wrt::Engine&, s: wrt::Store&, inst: i64, name: const u8[:],
          params: const wtype::Value[:], guest: bool) -> wtype::Value, bool {
    let f,e = wrt::store_export_func(s,inst,name);
    check(e);
    let out = wrt::invoke_func_with_host(eng,s,f.addr,params) { kind,id =>
        let _ = id;
        if kind == TRACE { trace(s,inst) }
        else if kind == PAR { dispatch(eng,s,inst) }
        else { wtype::err_new(wtype::ErrorKind.Host,"Foreign invocation has no active callback") }
    };
    if guest && (out.err.kind == wtype::ErrorKind.Trap || out.kind == wrt::OutcomeKind.Exception) {
        var site: u32 = 0;
        var oom: u32 = 0;
        let mem,em = wrt::store_export_handle(s,inst,"squid:memory");
        if wtype::err_is_ok(em) && mem.kind == wtype::ExternalKind.Memory && wrt::mem_byte_length(s,mem.addr) >= 776 {
            site = word(s,mem,772);
            oom = word(s,mem,640);
        }
        var detail: u8[>..] = [];
        binary::write_u32le(detail,site);
        binary::write_u32le(detail,oom);
        if out.kind == wrt::OutcomeKind.Exception { detail.append("uncaught guest exception"); }
        else { format(detail,wtype::error_kind_name(out.err.kind),": ",out.err.msg); }
        reply(3,detail);
        return wtype::Value {},false;
    }
    check(out.err);
    require(out.kind == wrt::OutcomeKind.Returned && out.results_len == 1,"expected one Wasm result");
    return s.last_results[out.results_start],true;
}

fn argument(eng: wrt::Engine&, s: wrt::Store&, inst: i64, tag: u8, data: const u8[:]) -> wtype::Value {
    let size = width(tag);
    if size == 0 {
        require(data.len == 8 && tag != 4 && tag != 31,"expected scalar argument");
        return wtype::Value { kind: machine(tag), lo: binary::u64le(data,0), .. };
    }
    require(data.len % (size as i64) == 0 && data.len <= 0x7ffffff8,"invalid array length");
    let count = (data.len as u64 / size) as u32;
    if view(tag) {
        let mem = memory(s,inst,"squid:host_ro");
        let bytes = wrt::mem_byte_length(s,mem.addr);
        if data.len as u64 > bytes {
            let pages = (data.len as u64 - bytes + 65535) >> 16;
            let _,ok = wrt::mem_grow(s,mem.addr,pages);
            require(ok,"cannot grow squid:host_ro");
        }
        check(wrt::store_write_memory(s,mem,0,data));
        return wtype::val_u32(count);
    }
    var packet: u8[>..] = [];
    binary::write_u32le(packet,count);
    packet.append(data);
    while packet.len % 4 != 0 { packet.push(0); }
    let mem = memory(s,inst,"squid:memory");
    let ptr,_ = invoke(eng,s,inst,"squid:allocate",[wtype::val_i32(packet.len as i32)],false);
    require(ptr.kind == wtype::ValKind.I32 && ptr.lo > 0 && ptr.lo % 4 == 0,"invalid transport allocation");
    check(wrt::store_write_memory(s,mem,ptr.lo,packet));
    return ptr;
}

// Only the engine and compiled module outlive this scope. Never carry
// guest globals, memory, imports, trap state or a fuel balance to another case.
fn run_case(eng: wrt::Engine&, id: i64, name: const u8[:], payload: const u8[:]) {
    var s = wrt::Store {};
    wrt::store_init(s,eng);
    let parallel = link(eng,s,id);
    let inst,ei = wrt::instantiate_module(eng,s,id);
    check(ei);
    let _,has_runner = wrt::store_instance_export(s,inst,"squid:par_run");
    require(!has_runner || parallel,"squid:par_run without a parallel dispatch import");
    let m = eng.modules[id];
    var abi = wtype::Span {};
    var single = false;
    var finish = false;
    for i in m.customs_start..m.customs_start + m.customs_len {
        let c = eng.pool.customs[i];
        let key = wrt::eng_mod_slice(eng,id,c.name);
        if key == "squid:abi" { abi = c.data; }
        if key == "squid:single_shot" { single = true; }
        if key == "squid:invocation" { finish = wrt::eng_mod_slice(eng,id,c.data) == "\x01"; }
    }
    let target = manifest(eng,s,inst,wrt::eng_mod_slice(eng,id,abi),name,single);
    var value = wtype::Value {};
    if target.constant {
        let h,eh = wrt::store_export_handle(s,inst,name);
        check(eh);
        let v,ev = wrt::store_get_global(s,h);
        check(ev);
        value = v;
    } else {
        let mem,em = wrt::store_export_handle(s,inst,"squid:memory");
        if wtype::err_is_ok(em) && mem.kind == wtype::ExternalKind.Memory && wrt::mem_byte_length(s,mem.addr) >= 776 {
            check(wrt::store_write_memory(s,mem,772,[0,0,0,0]));
        }
        let arg = argument(eng,s,inst,target.param,payload);
        let returned,ok = invoke(eng,s,inst,name,[arg],true);
        if !ok { return; }
        value = returned;
    }
    var result: u8[>..] = [];
    let size = width(target.result);
    if size == 0 {
        binary::write_u64le(result,value.lo);
    } else {
        let ptr = value.lo;
        require(ptr > 0 && ptr % 4 == 0,"invalid array result pointer");
        let mem = memory(s,inst,"squid:memory");
        let count = word(s,mem,ptr);
        check(wrt::store_read_memory(s,mem,ptr+4,(count as u64)*size,result));
    }
    if !target.constant {
        if finish { let _,_ = invoke(eng,s,inst,"squid:finish_invocation",[],false); }
        let _,reset = wrt::store_instance_export(s,inst,"squid:reset");
        if reset { let _,_ = invoke(eng,s,inst,"squid:reset",[wtype::val_i32(0)],false); }
    }
    reply(0,result);
}

// Inspect ABI declarations without instantiating the guest or running start.
// Ordinary Wasm has no Squid-specific restrictions on export names.
fn check_dispatch(eng: const wrt::Engine&, id: i64) {
    let m = eng.modules[id];
    var runner = false;
    for ex in eng.pool.exports[m.exports_start..m.exports_start + m.exports_len] {
        if wrt::eng_mod_slice(eng,id,ex.name) == "squid:par_run" { runner = true; break; }
    }
    if !runner { return; }
    for imp in eng.pool.imports[m.imports_start..m.imports_start + m.imports_len] {
        if (imp.kind == wdec::ImportKindTag.Func || imp.kind == wdec::ImportKindTag.ExactFunc)
            && wrt::eng_mod_slice(eng,id,imp.module_span) == "squid:par"
            && wrt::eng_mod_slice(eng,id,imp.name_span) == "dispatch" { return; }
    }
    for section in eng.pool.customs[m.customs_start..m.customs_start + m.customs_len] {
        require(wrt::eng_mod_slice(eng,id,section.name) != "squid:abi",
                "undeclared Wasm export squid:par_run without a parallel dispatch import");
    }
}

fn main() {
    if wtype::dispatch_ordered_worker(wval::validation_worker) { return; }
    let argv = args();
    require(argv.len == 3,"expected MODE PROFILE");
    let mode = argv[1];
    require(mode == "squid-v2" || mode == "check" || mode == "generator","unknown mode");
    let profile = argv[2];
    var cfg = wtype::config_default();
    if profile == "mvp" { cfg.features = wtype::features_mvp(); }
    else if profile == "stable-core" { cfg.features = wtype::features_stable_core(); }
    else if profile == "untrusted-worker" { cfg = wtype::config_untrusted_worker(); }
    else { require(profile == "all-phase3-core","unknown profile"); }
    var input: u8[>..] = [];
    let _ = read_stdin(input,16);
    require(input.len >= 16,"missing module header");
    let end = 16 + (binary::u32le(input,0) as i64);
    let _ = read_stdin(input,end-16);
    require(end == input.len,"truncated module");
    if binary::u32le(input,4) != 0 {
        cfg.limits.has_fuel = true;
        cfg.limits.fuel = binary::u64le(input,8);
    }
    var pool = wdec::Module {};
    var eng = wrt::Engine { pool: pool, .. };
    check(wrt::engine_init(eng,cfg));
    if mode == "check" {
        let id,e = wrt::engine_compile_single(eng,input[16..end]);
        check(e);
        check_dispatch(eng,id);
        reply(0,[]);
        return;
    }
    var id: i64 = -1;
    while true {
        var request: u8[>..] = [];
        if !read_stdin(request,8) { return; }
        require(request.len == 8,"truncated call header");
        let split = 8 + (binary::u32le(request,0) as i64);
        let size = split + (binary::u32le(request,4) as i64);
        let _ = read_stdin(request,size-8);
        require(request.len == size,"truncated call");
        // Consume the first complete request before emitting any diagnostic.
        // The parent can be blocked writing a large array into the pipe.
        if id < 0 {
            let compiled,ec = wrt::engine_compile_single(eng,input[16..end]);
            check(ec);
            id = compiled;
            if mode == "generator" {
                require(eng.modules[id].imports_len == 0,"Stage 0 generators require import-free Wasm");
            }
        }
        run_case(eng,id,request[8..split],request[split..]);
    }
}
