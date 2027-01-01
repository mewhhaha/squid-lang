import std;
import binary;
import source;
import runtime;
import wasi_io;

fn blob(out: Code&, bytes: Text) { uleb(out,bytes.len); out.append(bytes); }
fn emit_section(out: Code&, id: u8, data: Text) {
    if data.len > 0 { out.push(id); blob(out,data); }
}

fn count(r: Cursor&) -> i64 {
    let n = leb(r);
    if !r.ok || n > r.data.len-r.pos { r.ok = false; return 0; }
    return n;
}
fn done(r: Cursor) -> bool { return r.ok && r.pos == r.data.len; }
fn skip_signed(r: Cursor&) {
    for i in 10 { if byte(r) < 128 { return; } }
    r.ok = false;
}
fn memarg(r: Cursor&) {
    let flags = leb(r);
    if (flags & 64) != 0 { let _ = leb(r); }
    let _ = leb(r);
}

enum RefKind { Function, Global, Signature, BlockType, Table, Direct }
struct Fix { kind: RefKind, index: i64, start: i64, end: i64 }
struct Body { data: Text, sig: i64, first: i64, last: i64 }
fn reference(r: Cursor&, fixes: Fix[>..]&, kind: RefKind) {
    let pos = r.pos;
    let idx = leb(r);
    fixes.push(Fix {kind,idx,pos,r.pos});
}

// Record direct calls and bulk transfers at decoded instruction boundaries.
// Resolve compiler-specific names and costs only in the performance linter.
struct CallSite { index: i64, in_loop: bool }
struct BodyCost {
    signature: Text = "", index: i64 = -1, array_sites: i64 = 0,
    worker: bool = false,
    open_array: i64 = -1, release: i64 = -1, rewind: i64 = -1,
    allocations: i64 = 0, copies: i64 = 0, fills: i64 = 0,
    loop_allocations: i64 = 0, loop_copies: i64 = 0, loop_fills: i64 = 0,
    loops: i64 = 0, nested_loops: i64 = 0, loads: i64 = 0, nested_loads: i64 = 0,
    loop_simd: bool = false, helper_calls: i64 = 0, result: u8 = 0, calls: CallSite[>..] = [],
}

// The compiler runs a loop in vectors before a scalar loop that does the rest.
// Count them once, as the loop in the source: a loop with vectors and no inner
// loop belongs to the next scalar loop beside it, if there is one.
struct OpenLoop { depth: i64, vectors: bool = false, inner: bool = false, loads: i64 = 0, waiting: bool = false, waiting_loads: i64 = 0 }
fn add_loop(cost: BodyCost&, loads: i64, nested: bool) {
    cost.loops++;
    cost.loads += loads;
    if nested { cost.nested_loops++; cost.nested_loads += loads; }
}
fn close_loop(cost: BodyCost&, loops: OpenLoop[>..]&) {
    let last = loops[loops.len-1];
    loops.resize(loops.len-1);
    let at = loops.len-1;
    // The first entry stands for the body of the function.
    if last.waiting { add_loop(cost,last.waiting_loads,true); }
    if last.vectors && !last.inner {
        loops[at].waiting = true;
        loops[at].waiting_loads = last.loads;
    } else {
        loops[at].waiting = false;
        add_loop(cost,last.loads,at > 0);
    }
    loops[at].inner = true;
}

// Record index operands at instruction boundaries. The same records drive
// reachability and rewriting, so an immediate can never be mistaken for a call.
fn scan_body(data: Text, fixes: Fix[>..]&, direct: i64, adapter: i64, cost: BodyCost? = null) -> bool {
    var r = Cursor {data,..};
    var depth = 0;
    var loops: OpenLoop[>..] = [];
    loops.push(OpenLoop {-1,..});
    let groups = count(r);
    for i in groups { let _ = leb(r); let _ = byte(r); }
    while r.ok && r.pos < data.len {
        let op = byte(r);
        if cost {
            if op >= 2 && op <= 4 {
                depth++;
                if op == 3 { loops.push(OpenLoop {depth,..}); }
            } else if op == 11 {
                if loops.len > 1 && loops[loops.len-1].depth == depth { close_loop(cost,loops); }
                depth--;
            } else if op >= 0x28 && op <= 0x35 { loops[loops.len-1].loads++; }
        }
        if op == 0x10 || op == 0x12 || op == 0xd2 {
            reference(r,fixes,RefKind.Function);
            if cost && op == 0x10 {
                cost.calls.push(CallSite {fixes[fixes.len-1].index,loops.len > 1});
            }
        }
        else if op == 0x23 || op == 0x24 { reference(r,fixes,RefKind.Global); }
        else if op == 0x11 || op == 0x13 {
            let at = r.pos;
            let sig = leb(r);
            let stop = r.pos;
            let table = leb(r);
            if sig == direct && table == 0 { fixes.push(Fix {RefKind.Direct,adapter,at-1,r.pos}); }
            else {
                fixes.push(Fix {RefKind.Signature,sig,at,stop});
                fixes.push(Fix {RefKind.Table,table,stop,r.pos});
            }
        } else if op == 0x14 || op == 0x15 { reference(r,fixes,RefKind.Signature); }
        else if op == 0x25 || op == 0x26 { reference(r,fixes,RefKind.Table); }
        else if (op >= 2 && op <= 4) || op == 6 {
            if r.pos >= data.len { return false; }
            if (data[r.pos] & 0xc0) == 0x40 { let _ = byte(r); }
            else { reference(r,fixes,RefKind.BlockType); }
        } else if op == 0x0e {
            let n = count(r);
            for j in n+1 { let _ = leb(r); }
        } else if op == 0x1c { let _ = string(r); }
        else if (op >= 0x20 && op <= 0x22) || op == 0x0c || op == 0x0d || op == 0x3f || op == 0x40 ||
                (op >= 7 && op <= 9) || op == 0x18 || op == 0xd5 || op == 0xd6 { let _ = leb(r); }
        else if op >= 0x28 && op <= 0x3e { memarg(r); }
        else if op == 0x41 || op == 0x42 || op == 0xd0 { skip_signed(r); }
        else if op == 0x43 { let _ = take(r,4); }
        else if op == 0x44 { let _ = take(r,8); }
        else if op == 0xfc {
            let sub = leb(r);
            if sub > 17 { return false; }
            if cost && sub == 10 {
                cost.copies++;
                if loops.len > 1 { cost.loop_copies++; }
            }
            if cost && sub == 11 {
                cost.fills++;
                if loops.len > 1 { cost.loop_fills++; }
            }
            if sub >= 12 { fixes.push(Fix {RefKind.Table,0,r.pos,r.pos}); }
            if sub >= 8 { let _ = leb(r); }
            if sub == 8 || sub == 10 || sub == 12 || sub == 14 { let _ = leb(r); }
        } else if op == 0xfd {
            let sub = leb(r);
            if cost && loops.len > 1 { cost.loop_simd = true; }
            loops[loops.len-1].vectors = true;
            if sub <= 10 || sub == 92 || sub == 93 { loops[loops.len-1].loads++; }
            if sub <= 11 || sub == 92 || sub == 93 { memarg(r); }
            else if sub == 12 || sub == 13 { let _ = take(r,16); }
            else if sub >= 21 && sub <= 34 { let _ = byte(r); }
            else if sub >= 84 && sub <= 91 { memarg(r); let _ = byte(r); }
        } else if !(op <= 1 || op == 5 || op == 10 || op == 11 || op == 15 ||
                     (op >= 0x19 && op <= 0x1b) || (op >= 0x45 && op <= 0xc4) ||
                     op == 0xd1 || op == 0xd3 || op == 0xd4) { return false; }
    }
    if cost && loops[0].waiting { add_loop(cost,loops[0].waiting_loads,false); }
    return done(r);
}

fn elements(data: Text, refs: Fix[>..]&) -> bool {
    if data.len == 0 { return true; }
    var r = Cursor {data,..};
    let n = count(r);
    for i in n {
        let mode = leb(r);
        if mode > 3 { return false; }
        if mode == 2 { let _ = leb(r); }
        if mode == 0 || mode == 2 {
            if byte(r) != 0x41 { return false; }
            skip_signed(r);
            if byte(r) != 0x0b { return false; }
        }
        if mode != 0 && byte(r) != 0 { return false; }
        let entries = count(r);
        for j in entries { reference(r,refs,RefKind.Function); }
    }
    return done(r);
}

fn patch_indices(data: Text, refs: const Fix[:], funcs: const i64[:], types: const i64[:]) -> Code {
    var out: Code = [];
    var from = 0;
    for fix in refs {
        if fix.kind == RefKind.Global || fix.kind == RefKind.Table { continue; }
        out.append(data[from..fix.start]);
        from = fix.end;
        if fix.kind == RefKind.Direct {
            out.push(0x1a); // discard the constant table index
            out.push(data[fix.start]-1);
            uleb(out,funcs[fix.index]);
        } else if fix.kind == RefKind.Function { uleb(out,funcs[fix.index]); }
        else if fix.kind == RefKind.BlockType { sleb(out,types[fix.index]); }
        else { uleb(out,types[fix.index]); }
    }
    out.append(data[from..]);
    return out;
}

fn select_function(abi: const Export[:], requested: Text) -> i64 {
    var selected = -1;
    var n = 0;
    for f,i in abi {
        if f.constant { continue; }
        if requested.len > 0 {
            if f.name == requested { return i; }
            continue;
        }
        if f.name == "main" { return i; }
        if f.name == "solve" { selected = i; }
        n++;
    }
    if requested.len == 0 && n == 1 { return 0; }
    return selected;
}

fn enqueue(index: i64, imported: i64, funcs: i64[>..]&, queue: i64[>..]&) -> bool {
    if index < imported || index >= funcs.len { return false; }
    if funcs[index] < 0 { funcs[index] = 0; queue.push(index); }
    return true;
}

fn import_io(out: Code&, name: Text, sig: i64) {
    blob(out,"wasi_snapshot_preview1"); blob(out,name); out.push(0); uleb(out,sig);
}

fn link_wasi(wasm: Text, requested: Text, buffered: bool, out: Code&, name: Code&, cold: i64[>..]&) -> Text {
    var abi: Export[>..] = [];
    if !exports(wasm,abi) { return "Missing or invalid squid:abi v8"; }
    let selected = select_function(abi,requested);
    if selected < 0 {
        if requested.len > 0 { return "Requested export not found"; }
        return "Select a function with --export NAME";
    }
    let f = abi[selected];
    name.append(f.name);
    let input = type_name(f.param);
    let output = type_name(f.result);
    if !f.stream && !one_of(input,"Unit #[U8] #[U32] &[U8] &[U32]") { return "Unsupported WASI parameter type"; }
    if !one_of(output,"Unit Bool U8 U32 I32 U64 I64 #[U8] #[U32]") { return "Unsupported WASI return type"; }
    let shot = section(wasm,"squid:single_shot");
    var base = 0;
    if shot.len >= 5 && shot[0] == 1 { base = binary::u32le(shot,1) as i64; }
    if input != "Unit" && base < 1024 { return "WASI input requires single-shot memory"; }

    var sec: Text[13] = ["";13];
    var r = Cursor {data:wasm,pos:8,..};
    while r.ok && r.pos < wasm.len {
        let kind = byte(r);
        let payload = string(r);
        if kind == 0 { continue; }
        if kind >= sec.len || sec[kind].len > 0 { return "Unsupported or repeated Wasm section"; }
        sec[kind] = payload;
    }
    if !done(r) { return "Truncated Wasm section"; }
    if sec[5].len > 0 {
        var mem = Cursor {data:sec[5],..};
        if leb(mem) != 1 || leb(mem) > 1 || leb(mem) == 0 || !mem.ok { return "WASI requires one private wasm32 memory"; }
    }
    var imported = 0;
    if sec[2].len > 0 {
        var imp = Cursor {data:sec[2],..};
        imported = leb(imp);
        if imported > 0 {
            if !f.stream || imported != 1 || string(imp) != "squid:host/1" ||
               string(imp) != "call_u32_view_u8" || byte(imp) != 0 { return "Cannot wrap host imports as standalone WASI"; }
            let _ = leb(imp);
        }
        if !done(imp) { return "Invalid Wasm imports"; }
    }
    if f.stream && imported == 0 { return "Missing stream callback import"; }
    var target = -1;
    var alloc = -1;
    var ex = Cursor {data:sec[7],..};
    let ne = count(ex);
    for i in ne {
        let key = string(ex);
        let kind = byte(ex);
        let idx = leb(ex);
        if key == "_start" { return "Module already exports _start"; }
        if kind == 0 && key == f.name { target = idx; }
        if kind == 0 && key == "squid:alloc_raw" { alloc = idx; }
    }
    if !done(ex) || target < imported { return "Missing exported Wasm function"; }
    var types: Text[>..] = [];
    var type_map: i64[>..] = [];
    var ts = Cursor {data:sec[1],..};
    let nt = count(ts);
    for i in nt {
        let pos = ts.pos;
        if byte(ts) != 0x60 { return "Expected Wasm function type"; }
        let _ = string(ts); let _ = string(ts);
        if !ts.ok { return "Invalid Wasm signature"; }
        types.push(sec[1][pos..ts.pos]); type_map.push(-1);
    }
    if !done(ts) { return "Invalid Wasm type section"; }
    var fs = Cursor {data:sec[3],..};
    var code = Cursor {data:sec[10],..};
    let nf = count(fs);
    if nf != count(code) || target >= nf+imported || alloc >= nf+imported { return "Invalid Wasm function index"; }
    var bodies: Body[>..] = [];
    var funcs: i64[>..] = [];
    var fixes: Fix[>..] = [];
    var elems: Fix[>..] = [];
    if !elements(sec[9],elems) { return "Unsupported element segment"; }
    for i in imported { funcs.push(-1); }
    for i in nf {
        let sig = leb(fs);
        let data = string(code);
        if sig >= nt || !code.ok { return "Invalid function body"; }
        bodies.push(Body {data,sig,0,0}); funcs.push(-1);
    }
    if !done(fs) || !done(code) { return "Invalid function section"; }

    // Find the actual callback by its import use. Other closures can occupy
    // earlier slots in the same table. A sole callback needs no indirect call.
    var adapter = -1;
    var direct = -1;
    var use_wrapper = false;
    if f.stream {
        for elem in elems {
            let idx = elem.index;
            if idx < imported || idx >= funcs.len { return "Invalid stream callback index"; }
            let candidate = bodies[idx-imported];
            if types[candidate.sig] != "\x60\x02\x7f\x7f\x04\x7f\x7f\x7f\x7f" { continue; }
            var calls: Fix[>..] = [];
            if !scan_body(candidate.data,calls,-1,-1) { return "Invalid stream callback"; }
            for ref in calls {
                if ref.kind != RefKind.Function || ref.index != 0 { continue; }
                if adapter >= 0 && adapter != idx { return "Multiple stream callback adapters"; }
                adapter = idx;
            }
        }
        if adapter < 0 { return "Missing stream callback adapter"; }
        if elems.len == 1 && starts_with(sec[9],"\x01\0\x41\0\x0b\x01") {
            direct = bodies[adapter-imported].sig;
        }
        // Array returns need the public wrapper to convert the internal owner
        // into a length-prefixed result. It also supplies nonzero table slots.
        use_wrapper = direct < 0 || starts_with(output,"#");
        if !use_wrapper {
            var calls: Fix[>..] = [];
            if !scan_body(bodies[target-imported].data,calls,-1,-1) { return "Invalid stream wrapper"; }
            target = -1;
            for ref in calls { if ref.kind == RefKind.Function { target = ref.index; } }
            if target < imported || target >= funcs.len { return "Missing stream entry point"; }
        }
    }

    var queue: i64[>..] = [];
    if !enqueue(target,imported,funcs,queue) { return "Invalid WASI target"; }
    var start = -1;
    if sec[8].len > 0 {
        var init = Cursor {data:sec[8],..};
        start = leb(init);
        if !done(init) || !enqueue(start,imported,funcs,queue) { return "Invalid Wasm start function"; }
    }
    if starts_with(input,"#") && !enqueue(alloc,imported,funcs,queue) { return "Missing squid:alloc_raw"; }
    var tables = false;
    var globals = false;
    var q = 0;
    while q < queue.len {
        let index = queue[q];
        q++;
        let i = index-imported;
        type_map[bodies[i].sig] = 0;
        if index == adapter { continue; }
        let first = fixes.len;
        if !scan_body(bodies[i].data,fixes,direct,adapter) { return "Unsupported or malformed Wasm instruction"; }
        bodies[i].first = first;
        bodies[i].last = fixes.len;
        for fix in fixes[first..] {
            if fix.kind == RefKind.Function || fix.kind == RefKind.Direct {
                if !enqueue(fix.index,imported,funcs,queue) { return "Invalid call target"; }
            } else if fix.kind == RefKind.Signature || fix.kind == RefKind.BlockType {
                if fix.index >= nt { return "Invalid type index"; }
                type_map[fix.index] = 0;
            } else if fix.kind == RefKind.Global { globals = true; }
            else if !tables {
                tables = true;
                for elem in elems {
                    if !enqueue(elem.index,imported,funcs,queue) { return "Invalid table entry"; }
                }
            }
        }
    }

    var imports: Code = [];
    var signatures: Code = [];
    var num_types = 0;
    for t,i in types {
        if type_map[i] < 0 { continue; }
        type_map[i] = num_types; num_types++; signatures.append(t);
    }
    var readers = 0;
    var writers = 0;
    if input != "Unit" { readers = 1; }
    if output != "Unit" { writers = 1; }
    let io = readers+writers;
    if io > 0 {
        uleb(imports,io);
        if readers > 0 { import_io(imports,"fd_read",num_types); }
        if writers > 0 { import_io(imports,"fd_write",num_types); }
        signatures.append("\x60\x04\x7f\x7f\x7f\x7f\x01\x7f");
        num_types++;
    }
    var tsec: Code = [];
    uleb(tsec,num_types+1); tsec.append(signatures); tsec.append("\x60\0\0");
    var fsec: Code = [];
    uleb(fsec,queue.len+1);
    var next = io;
    for b,i in bodies {
        if funcs[i+imported] < 0 { continue; }
        funcs[i+imported] = next; next++;
        uleb(fsec,type_map[b.sig]);
    }
    uleb(fsec,num_types);
    var esec = str("\x02\x06memory\x02\0\x06_start\0");
    uleb(esec,next);
    var csec: Code = [];
    uleb(csec,queue.len+1);
    for b,i in bodies {
        if funcs[i+imported] < 0 { continue; }
        if i+imported == adapter { blob(csec,stream_body(buffered)); }
        else { blob(csec,patch_indices(b.data,fixes[b.first..b.last],funcs,type_map)); }
    }
    if alloc >= 0 { alloc = funcs[alloc]; }
    blob(csec,start_body(Entry {input,output,funcs[target],base,alloc,readers,buffered,use_wrapper}));
    out.append(wasm[..8]);
    emit_section(out,1,tsec); emit_section(out,2,imports); emit_section(out,3,fsec);
    if tables { emit_section(out,4,sec[4]); }
    if sec[5].len == 0 { emit_section(out,5,"\x01\0\x01"); }
    else { emit_section(out,5,sec[5]); }
    if globals { emit_section(out,6,sec[6]); }
    emit_section(out,7,esec);
    if start >= 0 { var init: Code = []; uleb(init,funcs[start]); emit_section(out,8,init); }
    if tables { emit_section(out,9,patch_indices(sec[9],elems,funcs,type_map)); }
    emit_section(out,12,sec[12]); emit_section(out,10,csec); emit_section(out,11,sec[11]);
    var meta = Cursor {data:section(wasm,"squid:cold"),..};
    if byte(meta) == 1 {
        let n = count(meta);
        for i in n {
            let idx = leb(meta);
            if meta.ok && idx < funcs.len && funcs[idx] >= 0 { cold.push(funcs[idx]); }
        }
    }
    return "";
}
