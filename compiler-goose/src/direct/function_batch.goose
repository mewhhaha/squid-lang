// Deferred independent `use` batches (`<~`, Core `Tag.use_batch`).
//
// Lowers a `Tag.use_batch` through three ordered strategies:
//   1. Parallel multi-core worker dispatch (`"squid:par"."dispatch"`) when
//      all RHS items (after optional 1-arg `do adapt:`/`do try:` unwrapping)
//      are pure, non-allocating, plain-word results with shareable captures.
//   2. Concurrent host `SSYS1` `OP_BATCH` dispatch over `Sys.call` when all
//      items are `Sys.call`, `sys_wire.call`, `with_sys`-handled capability
//      effect operations, or monomorphic 1-effect thin wrappers, with runtime
//      fallback for non-sys handlers (e.g. `MemoryFs`) and mock `Sys` handlers
//      that do not implement `OP_BATCH`.
//   3. Deterministic source-order sequential evaluation fallback.
namespace squid_direct_function;
namespace collections = squid_backend_collection_ops;
namespace core = squid_check_core;
namespace emit = squid_direct_emit;
namespace wasmty = squid_direct_types;
namespace wasm = squid_direct_writer;
import .function;

// Discovers whether any unit contains a `Tag.use_batch` and locates
// `std/sys_wire` (`Sys.call` + batch framing helpers) if loaded.
fn discoverSysWire(g: Generator&) {
    g.s.has_use_batch = false;
    g.s.sys_wire_unit = 0;
    g.s.sys_call_decl = 0;
    g.s.sys_call_op_id = 0xffffffff;
    g.s.sys_wire_call_binding = 0;
    g.s.sys_wire_pack_request = 0;
    g.s.sys_wire_unpack_response_pkt = 0;
    g.s.sys_wire_pack_batch_packets = 0;
    g.s.sys_wire_unpack_batch_packets = 0;

    for m in g.units {
        if !g.s.has_use_batch {
            for node in m.nodes {
                if node.tag == core::Tag.use_batch {
                    g.s.has_use_batch = true;
                    break;
                }
            }
        }
        if g.s.sys_wire_unit != 0 { continue; }
        var sys_decl: u32 = 0;
        var found_op = false;
        for opn in m.operation_names {
            if opn.identity.unit == m.unit && m.name(opn.diagnostic_name) == "Sys.call" {
                sys_decl = opn.identity.decl;
                found_op = true;
                break;
            }
        }
        if !found_op { continue; }
        var b_call: u32 = 0;
        var b_pack_req: u32 = 0;
        var b_unpack_resp: u32 = 0;
        var b_pack_batch: u32 = 0;
        var b_unpack_batch: u32 = 0;
        for body in m.bodies {
            let dname = m.name(body.declaration_name);
            if dname == "call" { b_call = body.binding; }
            else if dname == "pack_request" { b_pack_req = body.binding; }
            else if dname == "unpack_response_pkt" { b_unpack_resp = body.binding; }
            else if dname == "pack_batch_packets" { b_pack_batch = body.binding; }
            else if dname == "unpack_batch_packets" { b_unpack_batch = body.binding; }
        }
        if b_call != 0 && b_pack_req != 0 && b_unpack_resp != 0 && b_pack_batch != 0 && b_unpack_batch != 0 {
            let op_ty, err = g.types.intern(wasmty::Tag.nominal, [m.unit, sys_decl]);
            if err == Error.none {
                g.s.sys_wire_unit = m.unit;
                g.s.sys_call_decl = sys_decl;
                g.s.sys_call_op_id = emit::operationNumber(g.operationSlot(op_ty));
                g.s.sys_wire_call_binding = b_call;
                g.s.sys_wire_pack_request = b_pack_req;
                g.s.sys_wire_unpack_response_pkt = b_unpack_resp;
                g.s.sys_wire_pack_batch_packets = b_pack_batch;
                g.s.sys_wire_unpack_batch_packets = b_unpack_batch;
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Pure / non-allocating analysis for parallel `<~` batches
// ---------------------------------------------------------------------------

fn isScalarCoreType(m: const Module&, tid: TId) -> bool {
    if tid == 0 || tid >= m.types.nodes.len { return false; }
    match m.types.node(tid).tag {
        unit, boolean, unsigned8, signed8, unsigned16, signed16,
        unsigned32, signed32, unsigned64, signed64, floating32, floating64 => { return true; },
        _ => { return false; },
    }
}

fn parBatchInVisited(u: u32, b: u32, vis_u: const u32[32]&, vis_b: const u32[32]&, vis_len: i64) -> bool {
    for i in 0..vis_len {
        if vis_u[i] == u && vis_b[i] == b { return true; }
    }
    return false;
}

fn parBatchInU32List(v: u32, arr: const u32[32]&, len: i64) -> bool {
    for i in 0..len {
        if arr[i] == v { return true; }
    }
    return false;
}

// Conservative pure + non-allocating check for `<~` parallel worker bodies.
// Handles every Core tag accurately (unlike `parNodeAllocates`, checks `n.a`/`n.b`
// for `scalar`/`logical`/`construct`/`project`/`return_`/`bind`), rejects non-scalar
// constants (like `String`), rejects returns targeting outside `blks`, and uses
// call-stack cycle detection (`vis_u`/`vis_b`) so pure recursive functions like `fib`
// are eligible for parallel execution.
recursive fn parBatchNodeAllocates(
    g: const Generator&,
    unit_id: u32,
    id: u32,
    depth: i64,
    vis_u: u32[32]&,
    vis_b: u32[32]&,
    vis_len: i64&,
    blks: u32[32]&,
    blks_len: i64&,
) -> bool {
    if id == 0 { return false; }
    if depth > 48 || !g.hasUnit(unit_id) { return true; }
    let m .= g.units[unit_id - 1];
    if id >= m.nodes.len { return true; }
    let n = m.node(id);
    match n.tag {
        constant => {
            return !isScalarCoreType(m, n.ty);
        },
        reference, panic, type_same => {
            return false;
        },
        break_ => {
            if !parBatchInU32List(n.a, blks, blks_len) { return true; }
            for child in m.breakValues(id) {
                if parBatchNodeAllocates(g, unit_id, child, depth + 1, vis_u, vis_b, vis_len, blks, blks_len) { return true; }
            }
            return false;
        },
        return_ => {
            if n.c != 0 || !parBatchInU32List(n.b, blks, blks_len) { return true; }
            return parBatchNodeAllocates(g, unit_id, n.a, depth + 1, vis_u, vis_b, vis_len, blks, blks_len);
        },
        scalar, logical => {
            return parBatchNodeAllocates(g, unit_id, n.a, depth + 1, vis_u, vis_b, vis_len, blks, blks_len) ||
                parBatchNodeAllocates(g, unit_id, n.b, depth + 1, vis_u, vis_b, vis_len, blks, blks_len);
        },
        associated => {
            if n.op == core::Op.none { return true; }
            return parBatchNodeAllocates(g, unit_id, n.a, depth + 1, vis_u, vis_b, vis_len, blks, blks_len) ||
                parBatchNodeAllocates(g, unit_id, n.b, depth + 1, vis_u, vis_b, vis_len, blks, blks_len);
        },
        construct => {
            return parBatchNodeAllocates(g, unit_id, n.b, depth + 1, vis_u, vis_b, vis_len, blks, blks_len);
        },
        project => {
            if m.projectionVariants(n.b).len == 0 {
                let sp = m.fieldSpelling(m.projection(n.b).field);
                let ok_method = sp.present && (
                    sp.value == "length" || sp.value == "is_empty" ||
                    sp.value == "to_u8" || sp.value == "to_u32" || sp.value == "to_i32" ||
                    sp.value == "to_u64" || sp.value == "to_i64" ||
                    sp.value == "to_f32" || sp.value == "to_f64" || sp.value == "as_nanos"
                );
                if !ok_method { return true; }
            }
            return parBatchNodeAllocates(g, unit_id, n.a, depth + 1, vis_u, vis_b, vis_len, blks, blks_len);
        },
        bind => {
            return parBatchNodeAllocates(g, unit_id, n.b, depth + 1, vis_u, vis_b, vis_len, blks, blks_len);
        },
        pattern_bind => {
            return parBatchNodeAllocates(g, unit_id, n.b, depth + 1, vis_u, vis_b, vis_len, blks, blks_len) ||
                parBatchNodeAllocates(g, unit_id, n.c, depth + 1, vis_u, vis_b, vis_len, blks, blks_len);
        },
        block_ => {
            let saved_blks = blks_len;
            if blks_len < 32 {
                blks[blks_len] = id;
                blks_len += 1;
            }
            for child in m.children(id) {
                if parBatchNodeAllocates(g, unit_id, child, depth + 1, vis_u, vis_b, vis_len, blks, blks_len) {
                    blks_len = saved_blks;
                    return true;
                }
            }
            blks_len = saved_blks;
            return false;
        },
        suite, use_batch, product, record => {
            for child in m.children(id) {
                if parBatchNodeAllocates(g, unit_id, child, depth + 1, vis_u, vis_b, vis_len, blks, blks_len) { return true; }
            }
            return false;
        },
        if_value, if_stmt => {
            return parBatchNodeAllocates(g, unit_id, n.a, depth + 1, vis_u, vis_b, vis_len, blks, blks_len) ||
                parBatchNodeAllocates(g, unit_id, n.b, depth + 1, vis_u, vis_b, vis_len, blks, blks_len) ||
                parBatchNodeAllocates(g, unit_id, n.c, depth + 1, vis_u, vis_b, vis_len, blks, blks_len);
        },
        match_ => {
            for inp in m.matchInputs(id) {
                if parBatchNodeAllocates(g, unit_id, inp, depth + 1, vis_u, vis_b, vis_len, blks, blks_len) { return true; }
            }
            for arm in m.matchArms(id) {
                if parBatchNodeAllocates(g, unit_id, arm.guard_, depth + 1, vis_u, vis_b, vis_len, blks, blks_len) { return true; }
                if parBatchNodeAllocates(g, unit_id, arm.body, depth + 1, vis_u, vis_b, vis_len, blks, blks_len) { return true; }
            }
            return false;
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            if parBatchNodeAllocates(g, unit_id, linfo.first, depth + 1, vis_u, vis_b, vis_len, blks, blks_len) { return true; }
            if parBatchNodeAllocates(g, unit_id, linfo.end, depth + 1, vis_u, vis_b, vis_len, blks, blks_len) { return true; }
            let saved_blks = blks_len;
            if blks_len < 32 {
                blks[blks_len] = id;
                blks_len += 1;
            }
            let res = parBatchNodeAllocates(g, unit_id, linfo.body, depth + 1, vis_u, vis_b, vis_len, blks, blks_len);
            blks_len = saved_blks;
            return res;
        },
        array_op => {
            let aop = m.arrayOperation(id);
            let read_only = aop == collections::Op.length ||
                aop == collections::Op.get ||
                aop == collections::Op.identity ||
                aop == collections::Op.simd_load ||
                aop == collections::Op.simd_load_u8x16 ||
                aop == collections::Op.simd_load_f64x2 ||
                aop == collections::Op.simd_load_u16x8 ||
                aop == collections::Op.simd_load_u64x2 ||
                aop == collections::Op.load_u32_le ||
                aop == collections::Op.load_u64_le;
            if !read_only { return true; }
            for child in m.children(id) {
                if parBatchNodeAllocates(g, unit_id, child, depth + 1, vis_u, vis_b, vis_len, blks, blks_len) { return true; }
            }
            return false;
        },
        storage => {
            let sop = n.c;
            let read_only = sop <= 6 || sop == 26 || sop == 27 || sop == 28 || sop == 29;
            if !read_only { return true; }
            for child in m.children(id) {
                if parBatchNodeAllocates(g, unit_id, child, depth + 1, vis_u, vis_b, vis_len, blks, blks_len) { return true; }
            }
            return false;
        },
        call => {
            let cinfo = m.call(id);
            for arg in cinfo.arguments {
                if parBatchNodeAllocates(g, unit_id, arg, depth + 1, vis_u, vis_b, vis_len, blks, blks_len) { return true; }
            }
            let target = g.resolve(m, cinfo.target);
            if !g.hasUnit(target.unit) { return true; }
            if parBatchInVisited(target.unit, target.binding, vis_u, vis_b, vis_len) { return false; }
            let tm .= g.units[target.unit - 1];
            let body .= tm.body(target.binding);
            if !body {
                let binfo = tm.binding(target.binding);
                if binfo.initializer != 0 && tm.node(binfo.initializer).tag == core::Tag.primitive_function {
                    return tm.primitive(binfo.initializer).kind != core::PrimitiveKind.scalar;
                }
                return true;
            }
            if vis_len >= 32 { return true; }
            let saved_vis = vis_len;
            vis_u[vis_len] = target.unit;
            vis_b[vis_len] = target.binding;
            vis_len += 1;
            var sub_blks: u32[32] = [0; 32];
            var sub_blks_len: i64 = 0;
            // Inside a called function body, `return_` targeting `0` or `body.root` returns from the callee.
            sub_blks[0] = 0;
            sub_blks_len = 1;
            if body.root != 0 && tm.node(body.root).tag == core::Tag.block_ {
                sub_blks[1] = body.root;
                sub_blks_len = 2;
            }
            let res = parBatchNodeAllocates(g, target.unit, body.root, depth + 1, vis_u, vis_b, vis_len, sub_blks, sub_blks_len);
            vis_len = saved_vis;
            return res;
        },
        _ => {
            return true;
        },
    }
}

fn parBatchExprAllocates(g: const Generator&, unit_id: u32, id: u32) -> bool {
    var vis_u: u32[32] = [0; 32];
    var vis_b: u32[32] = [0; 32];
    var vis_len: i64 = 0;
    var blks: u32[32] = [0; 32];
    var blks_len: i64 = 0;
    return parBatchNodeAllocates(g, unit_id, id, 0, vis_u, vis_b, vis_len, blks, blks_len);
}

// Pre-scan called by `direct.goose` before emission: returns true iff `unit`
// has at least one `Tag.use_batch` with >= 2 items eligible for parallel worker dispatch.
fn unitMayParallelBatch(g: const Generator&, unit: const Module&) -> bool {
    for ni in 1..unit.nodes.len {
        let id = ni as u32;
        if unit.node(id).tag != core::Tag.use_batch { continue; }
        let children = unit.children(id);
        if children.len < 2 || children.len > 32 { continue; }
        var all_ok = true;
        for ch in children {
            let cn = unit.node(ch);
            let rhs = if cn.tag == core::Tag.bind { cn.b } else { ch };
            if !parBatchExprAllocates(g, unit.unit, rhs) { continue; }
            let rn = unit.node(rhs);
            if rn.tag == core::Tag.apply && unit.node(rn.a).tag == core::Tag.reference &&
                !parBatchExprAllocates(g, unit.unit, rn.b) {
                continue;
            }
            if rn.tag == core::Tag.call && unit.call(rhs).arguments.len == 1 &&
                !parBatchExprAllocates(g, unit.unit, unit.call(rhs).arguments[0]) {
                continue;
            }
            all_ok = false;
            break;
        }
        if all_ok { return true; }
    }
    return false;
}

// Emit-time check (with `f.env` in scope) that no `construct`/`record` inside
// `id` lowers to a heap-boxed nominal or memory-holding value.
recursive fn parBatchHasBoxedAlloc(g: Generator&, f: const Fn&, m: const Module&, id: u32, depth: i64) -> bool {
    if id == 0 { return false; }
    if depth > 48 { return true; }
    let n = m.node(id);
    match n.tag {
        construct, record => {
            let ty, err = g.types.lower(m, m.typeOf(id), f.env);
            if err != Error.none { g.dropFailure(); return true; }
            let boxed, berr = g.types.boxed(ty);
            if berr != Error.none { g.dropFailure(); return true; }
            if boxed { return true; }
            if n.tag == core::Tag.construct {
                return parBatchHasBoxedAlloc(g, f, m, n.b, depth + 1);
            }
            for ch in m.children(id) {
                if parBatchHasBoxedAlloc(g, f, m, ch, depth + 1) { return true; }
            }
            return false;
        },
        scalar, logical, associated => {
            return parBatchHasBoxedAlloc(g, f, m, n.a, depth + 1) || parBatchHasBoxedAlloc(g, f, m, n.b, depth + 1);
        },
        project, return_ => { return parBatchHasBoxedAlloc(g, f, m, n.a, depth + 1); },
        bind => { return parBatchHasBoxedAlloc(g, f, m, n.b, depth + 1); },
        pattern_bind => {
            return parBatchHasBoxedAlloc(g, f, m, n.b, depth + 1) || parBatchHasBoxedAlloc(g, f, m, n.c, depth + 1);
        },
        block_, suite, use_batch, product, array_op, storage => {
            for ch in m.children(id) {
                if parBatchHasBoxedAlloc(g, f, m, ch, depth + 1) { return true; }
            }
            return false;
        },
        break_ => {
            for ch in m.breakValues(id) {
                if parBatchHasBoxedAlloc(g, f, m, ch, depth + 1) { return true; }
            }
            return false;
        },
        if_value, if_stmt => {
            return parBatchHasBoxedAlloc(g, f, m, n.a, depth + 1) ||
                parBatchHasBoxedAlloc(g, f, m, n.b, depth + 1) ||
                parBatchHasBoxedAlloc(g, f, m, n.c, depth + 1);
        },
        match_ => {
            for inp in m.matchInputs(id) {
                if parBatchHasBoxedAlloc(g, f, m, inp, depth + 1) { return true; }
            }
            for arm in m.matchArms(id) {
                if parBatchHasBoxedAlloc(g, f, m, arm.guard_, depth + 1) || parBatchHasBoxedAlloc(g, f, m, arm.body, depth + 1) { return true; }
            }
            return false;
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            return parBatchHasBoxedAlloc(g, f, m, linfo.first, depth + 1) ||
                parBatchHasBoxedAlloc(g, f, m, linfo.end, depth + 1) ||
                parBatchHasBoxedAlloc(g, f, m, linfo.body, depth + 1);
        },
        call => {
            for arg in m.call(id).arguments {
                if parBatchHasBoxedAlloc(g, f, m, arg, depth + 1) { return true; }
            }
            return false;
        },
        _ => { return false; },
    }
}

// ---------------------------------------------------------------------------
// Free-local & pattern binding collectors
// ---------------------------------------------------------------------------

fn batchBindingPushUnique(v: u32, arr: u32[64]&, len: i64&, overflow: bool&) {
    if v == 0 || overflow { return; }
    for i in 0..len {
        if arr[i] == v { return; }
    }
    if len >= 64 { overflow = true; return; }
    arr[len] = v;
    len += 1;
}

fn batchBindingIn64(v: u32, arr: const u32[64]&, len: i64) -> bool {
    for i in 0..len {
        if arr[i] == v { return true; }
    }
    return false;
}

recursive fn collectCorePatternBindings(m: const Module&, pat_id: u32, defs: u32[64]&, defs_len: i64&, overflow: bool&, depth: i64) {
    if pat_id == 0 || overflow { return; }
    if depth > 48 { overflow = true; return; }
    let pat = m.pattern(pat_id);
    match pat.tag {
        bind => { batchBindingPushUnique(pat.a, defs, defs_len, overflow); },
        constructor, record_payload => { collectCorePatternBindings(m, pat.b, defs, defs_len, overflow, depth + 1); },
        product, collection => {
            for child in m.patternChildren(pat_id) {
                collectCorePatternBindings(m, child, defs, defs_len, overflow, depth + 1);
            }
        },
        _ => {},
    }
}

recursive fn collectCorePatternRefs(
    m: const Module&,
    pat_id: u32,
    defs: u32[64]&,
    defs_len: i64&,
    caps: u32[64]&,
    caps_len: i64&,
    overflow: bool&,
    depth: i64,
) {
    if pat_id == 0 || overflow { return; }
    if depth > 48 { overflow = true; return; }
    let pat = m.pattern(pat_id);
    match pat.tag {
        value => { collectFreeLocals(m, pat.a, defs, defs_len, caps, caps_len, overflow, depth + 1); },
        constructor, record_payload => { collectCorePatternRefs(m, pat.b, defs, defs_len, caps, caps_len, overflow, depth + 1); },
        product, collection => {
            for child in m.patternChildren(pat_id) {
                collectCorePatternRefs(m, child, defs, defs_len, caps, caps_len, overflow, depth + 1);
            }
        },
        _ => {},
    }
}

recursive fn collectFreeLocals(
    m: const Module&,
    id: u32,
    defs: u32[64]&,
    defs_len: i64&,
    caps: u32[64]&,
    caps_len: i64&,
    overflow: bool&,
    depth: i64,
) {
    if id == 0 || overflow { return; }
    if depth > 64 { overflow = true; return; }
    let n = m.node(id);
    match n.tag {
        constant, panic, type_same => {},
        reference => {
            let b = localRef(m, id);
            if b != 0 && !batchBindingIn64(b, defs, defs_len) {
                batchBindingPushUnique(b, caps, caps_len, overflow);
            }
        },
        scalar, logical, associated, apply => {
            collectFreeLocals(m, n.a, defs, defs_len, caps, caps_len, overflow, depth + 1);
            collectFreeLocals(m, n.b, defs, defs_len, caps, caps_len, overflow, depth + 1);
        },
        construct => {
            collectFreeLocals(m, n.b, defs, defs_len, caps, caps_len, overflow, depth + 1);
        },
        project, return_ => {
            collectFreeLocals(m, n.a, defs, defs_len, caps, caps_len, overflow, depth + 1);
        },
        bind => {
            collectFreeLocals(m, n.b, defs, defs_len, caps, caps_len, overflow, depth + 1);
            if n.c >= 2 {
                let prev = n.c - 2;
                if prev != 0 && !batchBindingIn64(prev, defs, defs_len) {
                    batchBindingPushUnique(prev, caps, caps_len, overflow);
                }
            }
            batchBindingPushUnique(n.a, defs, defs_len, overflow);
        },
        pattern_bind => {
            collectFreeLocals(m, n.b, defs, defs_len, caps, caps_len, overflow, depth + 1);
            collectCorePatternRefs(m, n.a, defs, defs_len, caps, caps_len, overflow, depth + 1);
            collectFreeLocals(m, n.c, defs, defs_len, caps, caps_len, overflow, depth + 1);
            collectCorePatternBindings(m, n.a, defs, defs_len, overflow, depth + 1);
        },
        block_, suite, use_batch => {
            let saved_defs = defs_len;
            for child in m.children(id) {
                collectFreeLocals(m, child, defs, defs_len, caps, caps_len, overflow, depth + 1);
            }
            defs_len = saved_defs;
        },
        product, record, array_op, storage => {
            for child in m.children(id) {
                collectFreeLocals(m, child, defs, defs_len, caps, caps_len, overflow, depth + 1);
            }
        },
        call => {
            for arg in m.call(id).arguments {
                collectFreeLocals(m, arg, defs, defs_len, caps, caps_len, overflow, depth + 1);
            }
        },
        break_ => {
            for child in m.breakValues(id) {
                collectFreeLocals(m, child, defs, defs_len, caps, caps_len, overflow, depth + 1);
            }
        },
        if_value, if_stmt => {
            collectFreeLocals(m, n.a, defs, defs_len, caps, caps_len, overflow, depth + 1);
            let saved1 = defs_len;
            collectFreeLocals(m, n.b, defs, defs_len, caps, caps_len, overflow, depth + 1);
            defs_len = saved1;
            collectFreeLocals(m, n.c, defs, defs_len, caps, caps_len, overflow, depth + 1);
            defs_len = saved1;
            for merge in m.branchMerges(id) {
                if merge.then_binding != 0 && !batchBindingIn64(merge.then_binding, defs, defs_len) {
                    batchBindingPushUnique(merge.then_binding, caps, caps_len, overflow);
                }
                if merge.else_binding != 0 && !batchBindingIn64(merge.else_binding, defs, defs_len) {
                    batchBindingPushUnique(merge.else_binding, caps, caps_len, overflow);
                }
                batchBindingPushUnique(merge.result, defs, defs_len, overflow);
            }
        },
        match_ => {
            for inp in m.matchInputs(id) {
                collectFreeLocals(m, inp, defs, defs_len, caps, caps_len, overflow, depth + 1);
            }
            for arm in m.matchArms(id) {
                let saved = defs_len;
                for row in m.armRows(arm) {
                    for pat_id in m.rowPatterns(row) {
                        collectCorePatternRefs(m, pat_id, defs, defs_len, caps, caps_len, overflow, depth + 1);
                        collectCorePatternBindings(m, pat_id, defs, defs_len, overflow, depth + 1);
                    }
                }
                collectFreeLocals(m, arm.guard_, defs, defs_len, caps, caps_len, overflow, depth + 1);
                collectFreeLocals(m, arm.body, defs, defs_len, caps, caps_len, overflow, depth + 1);
                defs_len = saved;
            }
            for merge in m.branchMerges(id) {
                if merge.then_binding != 0 && !batchBindingIn64(merge.then_binding, defs, defs_len) {
                    batchBindingPushUnique(merge.then_binding, caps, caps_len, overflow);
                }
                if merge.else_binding != 0 && !batchBindingIn64(merge.else_binding, defs, defs_len) {
                    batchBindingPushUnique(merge.else_binding, caps, caps_len, overflow);
                }
                batchBindingPushUnique(merge.result, defs, defs_len, overflow);
            }
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            collectFreeLocals(m, linfo.first, defs, defs_len, caps, caps_len, overflow, depth + 1);
            collectFreeLocals(m, linfo.end, defs, defs_len, caps, caps_len, overflow, depth + 1);
            for carry in m.loopCarries(id) {
                if carry.incoming != 0 && !batchBindingIn64(carry.incoming, defs, defs_len) {
                    batchBindingPushUnique(carry.incoming, caps, caps_len, overflow);
                }
            }
            let saved = defs_len;
            if linfo.pattern != 0 {
                collectCorePatternRefs(m, linfo.pattern, defs, defs_len, caps, caps_len, overflow, depth + 1);
                collectCorePatternBindings(m, linfo.pattern, defs, defs_len, overflow, depth + 1);
            }
            for carry in m.loopCarries(id) {
                batchBindingPushUnique(carry.iteration, defs, defs_len, overflow);
            }
            collectFreeLocals(m, linfo.body, defs, defs_len, caps, caps_len, overflow, depth + 1);
            defs_len = saved;
            for carry in m.loopCarries(id) {
                batchBindingPushUnique(carry.outgoing, defs, defs_len, overflow);
            }
        },
        _ => { overflow = true; },
    }
}

fn isShareableParBatchCapture(g: Generator&, ty: Ty) -> bool {
    let tag = tagOf(g, ty);
    if tag == wasmty::Tag.function ||
        tag == wasmty::Tag.cell ||
        tag == wasmty::Tag.seq ||
        tag == wasmty::Tag.ref ||
        tag == wasmty::Tag.link ||
        tag == wasmty::Tag.provider ||
        tag == wasmty::Tag.state_provider ||
        tag == wasmty::Tag.never {
        return false;
    }
    if tag == wasmty::Tag.view || tag == wasmty::Tag.array || tag == wasmty::Tag.packed {
        return true;
    }
    let holds, herr = g.holdsMemory(ty);
    if herr != Error.none { g.dropFailure(); return false; }
    return !holds;
}

// A record is stored in the descriptor as consecutive register words,
// not as a memory-layout record. Only inline, unconditional guest views
// have a statically known range here. Leave boxed values, alternatives,
// indirect elements and dynamic host/guest provenance on the local path.
recursive fn batchViewRanges(
    g: Generator&, f: const Fn&, id: u32, ty: Ty, offset: u32,
    spans: u32[32]&, steps: u32[32]&, count: i64&, depth: i64,
) -> bool {
    if depth > 8 || g.module.has_host_ro || wasm::memory64Enabled() { return false; }
    let held, herr = g.holdsMemory(ty);
    if herr != Error.none { g.dropFailure(); return false; }
    if !held { return true; }
    let boxed, berr = g.types.boxed(ty);
    if berr != Error.none { g.dropFailure(); return false; }
    if boxed { return false; }
    let n = g.types.node(ty);
    if n.tag == wasmty::Tag.view {
        if count >= 32 { return false; }
        let indirect, ierr = g.holdsMemory(n.a);
        if ierr != Error.none { g.dropFailure(); return false; }
        if indirect { return false; }
        let step, serr = stride(g, f, n.a, id);
        if serr != Error.none { g.dropFailure(); return false; }
        spans[count] = offset;
        steps[count] = step | 0x80000000;
        count += 1;
        return true;
    }
    if n.tag == wasmty::Tag.nominal {
        let cases, cerr = g.types.variants(ty);
        if cerr != Error.none { g.dropFailure(); return false; }
        if cases.len != 1 { return false; }
        let payload = g.types.variant_payloads[cases.payloads];
        return batchViewRanges(g, f, id, payload, offset, spans, steps, count, depth + 1);
    }
    if n.tag != wasmty::Tag.record && n.tag != wasmty::Tag.tuple { return false; }
    var at = offset;
    for i in 0..(n.b as i64) {
        let field = if n.tag == wasmty::Tag.record { g.types.recordField(ty, i).ty } else { g.types.words[n.a + i] };
        if !batchViewRanges(g, f, id, field, at, spans, steps, count, depth + 1) { return false; }
        let bytes, err = tyPlainWordBytes(g, field);
        if err != Error.none { g.dropFailure(); return false; }
        at += bytes;
    }
    let total, err = tyPlainWordBytes(g, ty);
    if err != Error.none { g.dropFailure(); return false; }
    return at - offset == total;
}

// ---------------------------------------------------------------------------
// Strategy 1: Parallel multi-core `<~` batch via `"squid:par"."dispatch"`
// ---------------------------------------------------------------------------

fn emitParBatchWorker(g: Generator&, task_index: i64) -> Error {
    let task = g.s.par_batch_workers[task_index];
    var f = newFn(g, task.unit, 0);
    f.env = task.env;
    f.in_par_worker = true;
    f.tco_inhibit = 1;
    let chunk_idx = local32(g, f);
    let _start_loc = local32(g, f);
    let _end_loc = local32(g, f);
    let desc_ptr = local32(g, f);
    f.parameter_words = 4;

    var off: u32 = 16;
    for ci in 0..task.cap_bindings_len {
        let cap_b = g.s.par_cap_bindings[task.cap_bindings_start + ci];
        let cap_ty = g.s.tys[task.captures.start + ci];
        let cap_val, cerr = loadPlainWords(g, f, desc_ptr, off, cap_ty, task.node_id, 0);
        if cerr != Error.none { return cerr; }
        if ci < 32 {
            let bit: u32 = 1 << (ci as u32);
            if (task.host_ro_cap_mask & bit) != 0 {
                recordViewMem(f, w(g, cap_val, 0), 1);
            } else if (task.guest_view_cap_mask & bit) != 0 {
                recordViewMem(f, w(g, cap_val, 0), 0);
            }
        }
        if tagOf(g, cap_ty) == wasmty::Tag.array && f.checked_arrays_len < 14 {
            let _cb, _cl = ensureCheckedArray(g, f, cap_val);
        }
        bindPut(g, f, cap_b, cap_val);
        let cbytes, cberr = tyPlainWordBytes(g, cap_ty);
        if cberr != Error.none { return cberr; }
        off += parAlignUp8(cbytes);
    }

    let done = open(g, f, OP_block);
    for ii in 0..task.items_len {
        let item_node = g.s.par_batch_nodes[task.items_start + ii];
        let res_off = g.s.par_batch_res_offs[task.res_offs_start + ii];
        lget(g, chunk_idx);
        i32Const(g, ii as u32);
        op(g, OP_i32_eq);
        let arm_if = open(g, f, OP_if_);
        let saved_bindings = squid_support_intmap::clone(g.s.map_pool, f.bindings);
        let val, verr = expr(g, f, item_node);
        f.bindings = saved_bindings;
        if verr != Error.none {
            popCheckedArraysAt(f, arm_if);
            close(g, f);
            close(g, f);
            return verr;
        }
        if val.ty != wasmty::never && val.len != 0 {
            let merr = materializeVal(g, f, val);
            if merr != Error.none {
                popCheckedArraysAt(f, arm_if);
                close(g, f);
                close(g, f);
                return merr;
            }
            storePlainWords(g, f, desc_ptr, res_off, val);
        }
        br(g, f, OP_br, done);
        popCheckedArraysAt(f, arm_if);
        close(g, f);
    }
    close(g, f);

    i32Const(g, 0);
    op(g, OP_end);
    finish(g, task.function, f);
    return Error.none;
}

fn declineBatch(g: Generator&, f: const Fn&, id: u32, reason: Chars) -> Val, bool, Error {
    reportDecision(g, f, id, "parallel-batch", "declined", reason);
    return unitVal(), false, Error.none;
}

recursive fn tryEmitParallelUseBatch(g: Generator&, f: Fn&, id: u32) -> Val, bool, Error {
    if f.in_par_worker { return declineBatch(g, f, id, "nested-worker"); }
    if !wasm::parallelDispatchEnabled() { return declineBatch(g, f, id, "dispatch-disabled"); }
    // Import discovery skips allocating batches. When reporting, walk
    // the same eligibility checks to give the actual source reason.
    if g.s.par_dispatch_import == 0xffffffff && !wasm::reportAllocEnabled() {
        return unitVal(), false, Error.none;
    }
    let count = g.units[f.unit - 1].children(id).len;
    if count < 2 || count > 32 {
        return declineBatch(g, f, id, "batch-size");
    }

    var bind_ids: u32[32] = [0; 32];
    var raw_nodes: u32[32] = [0; 32];
    var adapter_fns: u32[32] = [0; 32];
    var adapter_calls: u32[32] = [0; 32];
    var apply_nodes: u32[32] = [0; 32];
    var res_tys: Ty[32] = [0; 32];

    for i in 0..count {
        let ch = g.units[f.unit - 1].children(id)[i];
        let cn = g.units[f.unit - 1].node(ch);
        var b_id: u32 = 0;
        var rhs: u32 = ch;
        if cn.tag == core::Tag.bind {
            if cn.c >= 2 { return declineBatch(g, f, id, "binding-mode"); }
            b_id = cn.a;
            rhs = cn.b;
        }
        var raw = rhs;
        var adapt_fn: u32 = 0;
        var adapt_call: u32 = 0;
        var apply_id: u32 = 0;
        if parBatchExprAllocates(g, f.unit, rhs) {
            let rn = g.units[f.unit - 1].node(rhs);
            if rn.tag == core::Tag.apply &&
                g.units[f.unit - 1].node(rn.a).tag == core::Tag.reference &&
                !parBatchExprAllocates(g, f.unit, rn.b) {
                raw = rn.b;
                adapt_fn = rn.a;
                apply_id = rhs;
            } else if rn.tag == core::Tag.call &&
                g.units[f.unit - 1].call(rhs).arguments.len == 1 &&
                !parBatchExprAllocates(g, f.unit, g.units[f.unit - 1].call(rhs).arguments[0]) {
                raw = g.units[f.unit - 1].call(rhs).arguments[0];
                adapt_call = rhs;
            } else {
                return declineBatch(g, f, id, "may-allocate");
            }
        }
        if parBatchHasBoxedAlloc(g, f, g.units[f.unit - 1], raw, 0) {
            return declineBatch(g, f, id, "boxed-allocation");
        }
        let rty, rerr = g.types.lower(g.units[f.unit - 1], g.units[f.unit - 1].typeOf(raw), f.env);
        if rerr != Error.none {
            g.dropFailure();
            return declineBatch(g, f, id, "result-type");
        }
        if rty == wasmty::never {
            return declineBatch(g, f, id, "never-result");
        }
        let holds, herr = g.contentsHoldMemory(rty);
        if herr != Error.none { g.dropFailure(); return declineBatch(g, f, id, "result-layout"); }
        if holds { return declineBatch(g, f, id, "memory-result"); }
        let boxed, berr = g.types.boxed(rty);
        if berr != Error.none { g.dropFailure(); return declineBatch(g, f, id, "result-layout"); }
        if boxed { return declineBatch(g, f, id, "boxed-result"); }
        let _, tberr = tyPlainWordBytes(g, rty);
        if tberr != Error.none { g.dropFailure(); return declineBatch(g, f, id, "result-layout"); }

        bind_ids[i] = b_id;
        raw_nodes[i] = raw;
        adapter_fns[i] = adapt_fn;
        adapter_calls[i] = adapt_call;
        apply_nodes[i] = apply_id;
        res_tys[i] = rty;
    }

    if g.s.par_dispatch_import == 0xffffffff { return declineBatch(g, f, id, "no-dispatch-import"); }

    // Collect all free local captures across the batch items.
    var cap_bs: u32[64] = [0; 64];
    var cap_len: i64 = 0;
    var overflow = false;
    for i in 0..count {
        var defs: u32[64] = [0; 64];
        var defs_len: i64 = 0;
        collectFreeLocals(g.units[f.unit - 1], raw_nodes[i], defs, defs_len, cap_bs, cap_len, overflow, 0);
        if overflow || cap_len > 32 {
            return declineBatch(g, f, id, "capture-limit");
        }
    }

    // Verify every capture is shareable and bound in `f`.
    var cap_vals: Val[32] = [Val {}; 32];
    var host_ro_cap_mask: u32 = 0;
    var guest_view_cap_mask: u32 = 0;
    // A flat guest array/view can be replicated from its owner and element
    // stride. Indirect storage needs a complete input image.
    var flat_inputs = !wasm::memory64Enabled();
    var spans: u32[32] = [0; 32];
    var steps: u32[32] = [0; 32];
    var span_count: i64 = 0;
    var desc_bytes: u32 = 16;
    for ci in 0..cap_len {
        let cap_b = cap_bs[ci];
        let _, is_cell = withCellType(g, f, cap_b);
        if is_cell || findDirectArray(f, cap_b) >= 0 {
            return declineBatch(g, f, id, "local-storage");
        }
        let cap_val, found = bindGet(g, f, cap_b);
        if !found { return declineBatch(g, f, id, "unbound-capture"); }
        if !isShareableParBatchCapture(g, cap_val.ty) &&
            !batchViewRanges(g, f, id, cap_val.ty, desc_bytes, spans, steps, span_count, 0) {
            return declineBatch(g, f, id, "unshareable-capture");
        }
        let cbytes, cberr = tyPlainWordBytes(g, cap_val.ty);
        if cberr != Error.none { g.dropFailure(); return declineBatch(g, f, id, "capture-layout"); }
        cap_vals[ci] = cap_val;
        let vm = viewMemKind(g, f, cap_val);
        if vm == 1 { host_ro_cap_mask |= (1 << (ci as u32)); }
        else if vm == 0 && tagOf(g, cap_val.ty) == wasmty::Tag.view { guest_view_cap_mask |= (1 << (ci as u32)); }
        let tag = tagOf(g, cap_val.ty);
        if tag == wasmty::Tag.packed { flat_inputs = false; }
        if tag == wasmty::Tag.array || tag == wasmty::Tag.view {
            let elem, eerr = elementOf(g, f, cap_val.ty, id);
            if eerr != Error.none { return neverVal(), true, eerr; }
            let indirect, ierr = g.holdsMemory(elem);
            if ierr != Error.none { return neverVal(), true, ierr; }
            if vm != 0 || indirect {
                flat_inputs = false;
            } else {
                let step, serr = stride(g, f, elem, id);
                if serr != Error.none { return neverVal(), true, serr; }
                if span_count >= 32 { return declineBatch(g, f, id, "span-limit"); }
                spans[span_count] = desc_bytes;
                steps[span_count] = if tag == wasmty::Tag.view { step | 0x80000000 } else { step };
                span_count += 1;
            }
        }
        desc_bytes += parAlignUp8(cbytes);
    }

    reportDecision(g, f, id, "parallel-batch", "known", "worker");
    var res_offs: u32[32] = [0; 32];
    for i in 0..count {
        res_offs[i] = desc_bytes;
        let rbytes, rberr = tyPlainWordBytes(g, res_tys[i]);
        if rberr != Error.none { return neverVal(), true, rberr; }
        let slot_size = parAlignUp8(rbytes);
        desc_bytes += if slot_size < 8 { 8 } else { slot_size };
    }

    // Queue the heterogeneous parallel batch worker.
    let cap_bindings_start = g.s.par_cap_bindings.len;
    let cap_tys_start = g.s.tys.len;
    for ci in 0..cap_len {
        g.s.par_cap_bindings.push(cap_bs[ci]);
        g.s.tys.push(cap_vals[ci].ty);
    }
    let saved_cap_tys = Tys { start: cap_tys_start as u32, len: cap_len as u32 };

    let items_start = g.s.par_batch_nodes.len;
    let res_offs_start = g.s.par_batch_res_offs.len;
    let res_tys_start = g.s.tys.len;
    for i in 0..count {
        g.s.par_batch_nodes.push(raw_nodes[i]);
        g.s.par_batch_res_offs.push(res_offs[i]);
        g.s.tys.push(res_tys[i]);
    }
    let saved_res_tys = Tys { start: res_tys_start as u32, len: count as u32 };

    let worker_sig = g.module.signature([VT_i32, VT_i32, VT_i32, VT_i32], [VT_i32]);
    let worker_fn = g.module.addFunction(worker_sig);
    let worker_slot = g.module.tableSlot(worker_fn);
    g.s.par_batch_workers.push(emit::ParBatchTask {
        unit: f.unit,
        node_id: id,
        function: worker_fn,
        slot: worker_slot,
        env: f.env,
        items_start: items_start,
        items_len: count,
        host_ro_cap_mask: host_ro_cap_mask,
        guest_view_cap_mask: guest_view_cap_mask,
        captures: saved_cap_tys,
        cap_bindings_start: cap_bindings_start,
        cap_bindings_len: cap_len,
        res_tys: saved_res_tys,
        res_offs_start: res_offs_start,
    });

    // Allocate descriptor, pack header + captures, dispatch, unpack results, release descriptor.
    let owner_mark = local32(g, f);
    let stack_mark = local32(g, f);
    markInto(g, g.s.code, owner_mark, stack_mark);
    // ABI 8 optional SQ2 transfer layout. Header word 3 carries the tag
    // and trailer offset. The worker and serial helper ignore this word.
    // The slot in a handle is the place of its table entry in bytes: the
    // directory has the block at `slot >> 12`, and the entry is at
    // `slot & 0xff0` in it. In SQ1 the slot was the number of the entry. A
    // host that only knows SQ1 takes the serial helper.
    // Trailer: owner directory, span count (or all-ones for full input),
    // result offsets in lane order, then (capture offset, tagged stride)
    // pairs. The trailer offset also terminates the last result slot.
    if !flat_inputs { span_count = 0; }
    let has_layout = desc_bytes <= 0xffff;
    let extra = if has_layout { 8 + (count as u32) * 4 + (span_count as u32) * 8 } else { 0 };
    let desc_ptr = allocate(g, f, desc_bytes + parAlignUp8(extra));

    lget(g, desc_ptr); i32Const(g, worker_slot); storeI32(g);
    lget(g, desc_ptr); i32Const(g, count as u32); storeI32(g, 4);
    lget(g, desc_ptr); i32Const(g, count as u32); storeI32(g, 8);
    lget(g, desc_ptr); i32Const(g, if has_layout { 0x53120000 | desc_bytes } else { 0 }); storeI32(g, 12);
    if has_layout {
        lget(g, desc_ptr); i32Const(g, g.runtime_().layout.owner_table); storeI32(g, desc_bytes);
        lget(g, desc_ptr); i32Const(g, if flat_inputs { span_count as u32 } else { 0xffffffff }); storeI32(g, desc_bytes + 4);
        var at = desc_bytes + 8;
        for i in 0..count {
            lget(g, desc_ptr); i32Const(g, res_offs[i]); storeI32(g, at);
            at += 4;
        }
        for i in 0..span_count {
            lget(g, desc_ptr); i32Const(g, spans[i]); storeI32(g, at);
            lget(g, desc_ptr); i32Const(g, steps[i]); storeI32(g, at + 4);
            at += 8;
        }
    }

    var pack_off: u32 = 16;
    for ci in 0..cap_len {
        let merr = materializeVal(g, f, cap_vals[ci]);
        if merr != Error.none { return neverVal(), true, merr; }
        storePlainWords(g, f, desc_ptr, pack_off, cap_vals[ci]);
        let cbytes, _ = tyPlainWordBytes(g, cap_vals[ci].ty);
        pack_off += parAlignUp8(cbytes);
    }

    lget(g, desc_ptr);
    opIndex(g, OP_call, g.s.par_dispatch_import);
    let trap_if = open(g, f, OP_if_);
    op(g, OP_unreachable_);
    close(g, f);

    var raw_vals: Val[32] = [Val {}; 32];
    for i in 0..count {
        let lv, lerr = loadPlainWords(g, f, desc_ptr, res_offs[i], res_tys[i], raw_nodes[i], 0);
        if lerr != Error.none { return neverVal(), true, lerr; }
        raw_vals[i] = lv;
    }
    releaseTo(g, owner_mark, stack_mark);

    // Apply any unwrapped `do try:` / `do adapt:` adapters and bind outputs in source order.
    var last = unitVal();
    for i in 0..count {
        var final_val = raw_vals[i];
        if adapter_fns[i] != 0 {
            let callee_v, cerr = expr(g, f, adapter_fns[i]);
            if cerr != Error.none { return callee_v, true, cerr; }
            if callee_v.ty == wasmty::never { return callee_v, true, Error.none; }
            let applied, aerr = applyEvaluatedChain(g, f, callee_v, g.saveVals([raw_vals[i]]), apply_nodes[i], false);
            if aerr != Error.none { return applied, true, aerr; }
            if applied.ty == wasmty::never { return applied, true, Error.none; }
            final_val = applied;
        } else if adapter_calls[i] != 0 {
            let ac = adapter_calls[i];
            let target = g.resolve(g.units[f.unit - 1], g.units[f.unit - 1].call(ac).target);
            let args_v = g.saveVals([raw_vals[i]]);
            let callee_ty, cerr = calleeOf(g, f, target, args_v, ac);
            if cerr != Error.none { return neverVal(), true, cerr; }
            let rest_ty, rerr = restType(g, f, callee_ty, 1, ac);
            if rerr != Error.none { return neverVal(), true, rerr; }
            let applied, aerr = callTarget(g, f, target, args_v, callee_ty, rest_ty, ac);
            if aerr != Error.none { return applied, true, aerr; }
            if applied.ty == wasmty::never { return applied, true, Error.none; }
            final_val = applied;
        }
        if bind_ids[i] != 0 {
            bindPut(g, f, bind_ids[i], final_val);
        }
        last = final_val;
    }
    if last.ty == wasmty::never { return last, true, Error.none; }
    return unitVal(), true, Error.none;
}

// ---------------------------------------------------------------------------
// Strategy 2: Automatic `with_sys` handler splitting & `SSYS1` `OP_BATCH`
// ---------------------------------------------------------------------------

// Checks whether a Core effect row is statically closed and empty (proved pure).
fn coreRowIsPure(m: const Module&, row_id: u32) -> bool {
    if row_id == 0 { return true; }
    if (row_id as i64) >= m.types.effects.rows.len { return false; }
    let row = m.types.effects.rows[row_id];
    if row.labels.len != 0 { return false; }
    match row.tail {
        closed => { return true; },
        _ => { return false; },
    }
}

// Checks whether calling `callee_ty` with `arity` arguments is proved pure by
// the type checker (every applied arrow has a closed empty effect row).
fn coreCallTypeIsPure(m: const Module&, callee_ty: TId, arity: i64) -> bool {
    var cur = callee_ty;
    for _ in 0..arity {
        if cur == 0 || (cur as i64) >= m.types.nodes.len { return false; }
        var n = m.types.node(cur);
        while n.tag == squid_check_types::Tag.forall || n.tag == squid_check_types::Tag.usage {
            cur = n.a;
            if cur == 0 || (cur as i64) >= m.types.nodes.len { return false; }
            n = m.types.node(cur);
        }
        if n.tag != squid_check_types::Tag.function { return false; }
        if !coreRowIsPure(m, n.c) { return false; }
        cur = n.b;
    }
    return true;
}

// Unwraps outer `block_ [ return_ (block_ / suite) ]` or
// `block_ [ pattern_bind, return_ (block_ / suite) ]` wrappers created for
// function/closure bodies in `core_builder.goose`.
// Returns `(inner_block, optional_lead_pattern_bind)`.
fn unwrapBodyStatementsBlock(m: const Module&, root: u32) -> u32, u32 {
    var cur = root;
    var lead_pat: u32 = 0;
    for _ in 0..4 {
        if cur == 0 { return 0, 0; }
        let n = m.node(cur);
        if n.tag != core::Tag.block_ && n.tag != core::Tag.suite { return 0, 0; }
        let ch = m.children(cur);
        if ch.len == 1 {
            let c0 = m.node(ch[0]);
            if c0.tag == core::Tag.return_ && c0.c == 0 && c0.a != 0 {
                let itag = m.node(c0.a).tag;
                if itag == core::Tag.block_ || itag == core::Tag.suite {
                    cur = c0.a;
                    continue;
                }
            } else if c0.tag == core::Tag.block_ || c0.tag == core::Tag.suite {
                cur = ch[0];
                continue;
            }
        } else if ch.len == 2 && lead_pat == 0 {
            let c0 = m.node(ch[0]);
            let c1 = m.node(ch[1]);
            if (c0.tag == core::Tag.pattern_bind || c0.tag == core::Tag.bind) &&
                c1.tag == core::Tag.return_ && c1.c == 0 && c1.a != 0 {
                let itag = m.node(c1.a).tag;
                if itag == core::Tag.block_ || itag == core::Tag.suite {
                    lead_pat = ch[0];
                    cur = c1.a;
                    continue;
                }
            }
        }
        return cur, lead_pat;
    }
    return cur, lead_pat;
}

// Conservative check that Core subtree `id` performs zero effect operations.
recursive fn batchNodeHasEffects(
    g: const Generator&,
    unit_id: u32,
    id: u32,
    depth: i64,
    vis_u: u32[32]&,
    vis_b: u32[32]&,
    vis_len: i64&,
) -> bool {
    if id == 0 { return false; }
    if depth > 48 || !g.hasUnit(unit_id) { return true; }
    let m .= g.units[unit_id - 1];
    if id >= m.nodes.len { return true; }
    let n = m.node(id);
    match n.tag {
        constant, reference, panic, type_same, constructor_function, primitive_function, type_constructor => {
            return false;
        },
        scalar, logical, associated => {
            return batchNodeHasEffects(g, unit_id, n.a, depth + 1, vis_u, vis_b, vis_len) ||
                batchNodeHasEffects(g, unit_id, n.b, depth + 1, vis_u, vis_b, vis_len);
        },
        construct, bind => {
            return batchNodeHasEffects(g, unit_id, n.b, depth + 1, vis_u, vis_b, vis_len);
        },
        pattern_bind => {
            return batchNodeHasEffects(g, unit_id, n.b, depth + 1, vis_u, vis_b, vis_len) ||
                batchNodeHasEffects(g, unit_id, n.c, depth + 1, vis_u, vis_b, vis_len);
        },
        project => {
            if m.projectionVariants(n.b).len == 0 {
                let sp = m.fieldSpelling(m.projection(n.b).field);
                let ok_method = sp.present && (
                    sp.value == "length" || sp.value == "is_empty" ||
                    sp.value == "copy" || sp.value == "as_bytes" || sp.value == "to_bytes" ||
                    sp.value == "to_u8" || sp.value == "to_u32" || sp.value == "to_i32" ||
                    sp.value == "to_u64" || sp.value == "to_i64" ||
                    sp.value == "to_f32" || sp.value == "to_f64" || sp.value == "as_nanos"
                );
                if !ok_method { return true; }
            }
            return batchNodeHasEffects(g, unit_id, n.a, depth + 1, vis_u, vis_b, vis_len);
        },
        return_ => {
            return batchNodeHasEffects(g, unit_id, n.a, depth + 1, vis_u, vis_b, vis_len);
        },
        block_, suite, use_batch, product, record, array, array_op, storage => {
            for ch in m.children(id) {
                if batchNodeHasEffects(g, unit_id, ch, depth + 1, vis_u, vis_b, vis_len) { return true; }
            }
            return false;
        },
        break_ => {
            for ch in m.breakValues(id) {
                if batchNodeHasEffects(g, unit_id, ch, depth + 1, vis_u, vis_b, vis_len) { return true; }
            }
            return false;
        },
        if_value, if_stmt => {
            return batchNodeHasEffects(g, unit_id, n.a, depth + 1, vis_u, vis_b, vis_len) ||
                batchNodeHasEffects(g, unit_id, n.b, depth + 1, vis_u, vis_b, vis_len) ||
                batchNodeHasEffects(g, unit_id, n.c, depth + 1, vis_u, vis_b, vis_len);
        },
        match_ => {
            for inp in m.matchInputs(id) {
                if batchNodeHasEffects(g, unit_id, inp, depth + 1, vis_u, vis_b, vis_len) { return true; }
            }
            for arm in m.matchArms(id) {
                if batchNodeHasEffects(g, unit_id, arm.guard_, depth + 1, vis_u, vis_b, vis_len) { return true; }
                if batchNodeHasEffects(g, unit_id, arm.body, depth + 1, vis_u, vis_b, vis_len) { return true; }
            }
            return false;
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            return batchNodeHasEffects(g, unit_id, linfo.first, depth + 1, vis_u, vis_b, vis_len) ||
                batchNodeHasEffects(g, unit_id, linfo.end, depth + 1, vis_u, vis_b, vis_len) ||
                batchNodeHasEffects(g, unit_id, linfo.body, depth + 1, vis_u, vis_b, vis_len);
        },
        update => {
            let uinfo = m.updateInfo(id);
            if batchNodeHasEffects(g, unit_id, uinfo.root, depth + 1, vis_u, vis_b, vis_len) { return true; }
            if batchNodeHasEffects(g, unit_id, uinfo.value, depth + 1, vis_u, vis_b, vis_len) { return true; }
            for sel in m.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index {
                    if batchNodeHasEffects(g, unit_id, sel.index, depth + 1, vis_u, vis_b, vis_len) { return true; }
                }
            }
            return false;
        },
        call => {
            let cinfo = m.call(id);
            for arg in cinfo.arguments {
                if batchNodeHasEffects(g, unit_id, arg, depth + 1, vis_u, vis_b, vis_len) { return true; }
            }
            if coreCallTypeIsPure(m, cinfo.callee_type, cinfo.arguments.len) {
                return false;
            }
            let target = g.resolve(m, cinfo.target);
            if !g.hasUnit(target.unit) { return true; }
            if parBatchInVisited(target.unit, target.binding, vis_u, vis_b, vis_len) { return false; }
            let tm .= g.units[target.unit - 1];
            let body .= tm.body(target.binding);
            if !body {
                let binfo = tm.binding(target.binding);
                if binfo.initializer != 0 && tm.node(binfo.initializer).tag == core::Tag.primitive_function {
                    return false;
                }
                return true;
            }
            if vis_len >= 32 { return true; }
            let saved_vis = vis_len;
            vis_u[vis_len] = target.unit;
            vis_b[vis_len] = target.binding;
            vis_len += 1;
            let res = batchNodeHasEffects(g, target.unit, body.root, depth + 1, vis_u, vis_b, vis_len);
            vis_len = saved_vis;
            return res;
        },
        _ => { return true; },
    }
}

fn exprHasEffects(g: const Generator&, unit_id: u32, id: u32) -> bool {
    var vis_u: u32[32] = [0; 32];
    var vis_b: u32[32] = [0; 32];
    var vis_len: i64 = 0;
    return batchNodeHasEffects(g, unit_id, id, 0, vis_u, vis_b, vis_len);
}

// Returns true if `id` contains any `return_` or `break_` escaping `blks` (or any named return).
recursive fn prefixHasEarlyExit(m: const Module&, id: u32, blks: u32[32]&, blks_len: i64&, depth: i64) -> bool {
    if id == 0 { return false; }
    if depth > 48 { return true; }
    let n = m.node(id);
    match n.tag {
        return_ => {
            if n.c != 0 || !parBatchInU32List(n.b, blks, blks_len) { return true; }
            return prefixHasEarlyExit(m, n.a, blks, blks_len, depth + 1);
        },
        break_ => {
            if !parBatchInU32List(n.a, blks, blks_len) { return true; }
            for ch in m.breakValues(id) {
                if prefixHasEarlyExit(m, ch, blks, blks_len, depth + 1) { return true; }
            }
            return false;
        },
        block_ => {
            let saved = blks_len;
            if blks_len < 32 { blks[blks_len] = id; blks_len += 1; }
            for ch in m.children(id) {
                if prefixHasEarlyExit(m, ch, blks, blks_len, depth + 1) { blks_len = saved; return true; }
            }
            blks_len = saved;
            return false;
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            if prefixHasEarlyExit(m, linfo.first, blks, blks_len, depth + 1) ||
                prefixHasEarlyExit(m, linfo.end, blks, blks_len, depth + 1) { return true; }
            let saved = blks_len;
            if blks_len < 32 { blks[blks_len] = id; blks_len += 1; }
            let r = prefixHasEarlyExit(m, linfo.body, blks, blks_len, depth + 1);
            blks_len = saved;
            return r;
        },
        suite, use_batch, product, record, array, array_op, storage => {
            for ch in m.children(id) {
                if prefixHasEarlyExit(m, ch, blks, blks_len, depth + 1) { return true; }
            }
            return false;
        },
        call => {
            for arg in m.call(id).arguments {
                if prefixHasEarlyExit(m, arg, blks, blks_len, depth + 1) { return true; }
            }
            return false;
        },
        if_value, if_stmt => {
            return prefixHasEarlyExit(m, n.a, blks, blks_len, depth + 1) ||
                prefixHasEarlyExit(m, n.b, blks, blks_len, depth + 1) ||
                prefixHasEarlyExit(m, n.c, blks, blks_len, depth + 1);
        },
        match_ => {
            for inp in m.matchInputs(id) {
                if prefixHasEarlyExit(m, inp, blks, blks_len, depth + 1) { return true; }
            }
            for arm in m.matchArms(id) {
                if prefixHasEarlyExit(m, arm.guard_, blks, blks_len, depth + 1) ||
                    prefixHasEarlyExit(m, arm.body, blks, blks_len, depth + 1) { return true; }
            }
            return false;
        },
        bind, construct => { return prefixHasEarlyExit(m, n.b, blks, blks_len, depth + 1); },
        pattern_bind => {
            return prefixHasEarlyExit(m, n.b, blks, blks_len, depth + 1) ||
                prefixHasEarlyExit(m, n.c, blks, blks_len, depth + 1);
        },
        project => { return prefixHasEarlyExit(m, n.a, blks, blks_len, depth + 1); },
        scalar, logical, associated, apply => {
            return prefixHasEarlyExit(m, n.a, blks, blks_len, depth + 1) ||
                prefixHasEarlyExit(m, n.b, blks, blks_len, depth + 1);
        },
        _ => { return false; },
    }
}

recursive fn nodeHasNamedReturn(m: const Module&, id: u32, depth: i64) -> bool {
    if id == 0 { return false; }
    if depth > 48 { return true; }
    let n = m.node(id);
    match n.tag {
        return_ => { return n.c != 0 || nodeHasNamedReturn(m, n.a, depth + 1); },
        block_, suite, use_batch, product, record, array, array_op, storage => {
            for ch in m.children(id) { if nodeHasNamedReturn(m, ch, depth + 1) { return true; } }
            return false;
        },
        call => {
            for arg in m.call(id).arguments { if nodeHasNamedReturn(m, arg, depth + 1) { return true; } }
            return false;
        },
        break_ => {
            for ch in m.breakValues(id) { if nodeHasNamedReturn(m, ch, depth + 1) { return true; } }
            return false;
        },
        if_value, if_stmt => {
            return nodeHasNamedReturn(m, n.a, depth + 1) || nodeHasNamedReturn(m, n.b, depth + 1) || nodeHasNamedReturn(m, n.c, depth + 1);
        },
        match_ => {
            for inp in m.matchInputs(id) { if nodeHasNamedReturn(m, inp, depth + 1) { return true; } }
            for arm in m.matchArms(id) {
                if nodeHasNamedReturn(m, arm.guard_, depth + 1) || nodeHasNamedReturn(m, arm.body, depth + 1) { return true; }
            }
            return false;
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            return nodeHasNamedReturn(m, linfo.first, depth + 1) || nodeHasNamedReturn(m, linfo.end, depth + 1) || nodeHasNamedReturn(m, linfo.body, depth + 1);
        },
        bind, construct => { return nodeHasNamedReturn(m, n.b, depth + 1); },
        pattern_bind => { return nodeHasNamedReturn(m, n.b, depth + 1) || nodeHasNamedReturn(m, n.c, depth + 1); },
        project => { return nodeHasNamedReturn(m, n.a, depth + 1); },
        scalar, logical, associated, apply => { return nodeHasNamedReturn(m, n.a, depth + 1) || nodeHasNamedReturn(m, n.b, depth + 1); },
        _ => { return false; },
    }
}

recursive fn collectStmtDefinedBindings(m: const Module&, id: u32, defs: u32[64]&, defs_len: i64&, overflow: bool&, depth: i64) {
    if id == 0 || overflow { return; }
    if depth > 48 { overflow = true; return; }
    let n = m.node(id);
    match n.tag {
        bind => { batchBindingPushUnique(n.a, defs, defs_len, overflow); },
        pattern_bind => { collectCorePatternBindings(m, n.a, defs, defs_len, overflow, depth + 1); },
        block_, suite, use_batch => {
            for ch in m.children(id) { collectStmtDefinedBindings(m, ch, defs, defs_len, overflow, depth + 1); }
        },
        if_stmt, if_value => {
            for merge in m.branchMerges(id) { batchBindingPushUnique(merge.result, defs, defs_len, overflow); }
        },
        match_ => {
            for merge in m.branchMerges(id) { batchBindingPushUnique(merge.result, defs, defs_len, overflow); }
        },
        loop_ => {
            for carry in m.loopCarries(id) { batchBindingPushUnique(carry.outgoing, defs, defs_len, overflow); }
        },
        _ => {},
    }
}

// Matches `sys_wire.call op payload` (is_sys_wire = true) or `Sys.call req` (is_sys_wire = false).
fn matchSysCallExpr(g: const Generator&, m: const Module&, id: u32) -> bool, bool, u32, u32 {
    if id == 0 || g.s.sys_wire_unit == 0 { return false, false, 0, 0; }
    let n = m.node(id);
    if n.tag == core::Tag.call {
        let cinfo = m.call(id);
        let target = g.resolve(m, cinfo.target);
        if target.unit == g.s.sys_wire_unit &&
            target.binding == g.s.sys_wire_call_binding &&
            cinfo.arguments.len == 2 {
            return true, true, cinfo.arguments[0], cinfo.arguments[1];
        }
        return false, false, 0, 0;
    }
    if n.tag == core::Tag.apply && m.node(n.a).tag == core::Tag.operation_value {
        let opv = m.operationValue(n.a);
        if opv.identity.unit == g.s.sys_wire_unit && opv.identity.decl == g.s.sys_call_decl {
            return true, false, 0, n.b;
        }
    }
    return false, false, 0, 0;
}

// Matches any direct `Effect.op arg` (`Tag.apply(Tag.operation_value, arg)`).
fn matchOpCallExpr(m: const Module&, id: u32) -> bool, u32, u32 {
    if id == 0 { return false, 0, 0; }
    let n = m.node(id);
    if n.tag == core::Tag.apply && m.node(n.a).tag == core::Tag.operation_value {
        return true, n.a, n.b;
    }
    return false, 0, 0;
}

// Calls a monomorphic helper function in `std/sys_wire` by binding id.
fn callSysWireHelper(g: Generator&, f: Fn&, binding: u32, args: Vals, result_ty: Ty, id: u32) -> Val, Error {
    let sys_unit = g.s.sys_wire_unit;
    let callee_ty, err = g.types.lower(g.units[sys_unit - 1], g.units[sys_unit - 1].binding(binding).ty, Env {});
    if err != Error.none { return neverVal(), err; }
    return callTarget(g, f, BindingRef { sys_unit, binding }, args, callee_ty, result_ty, id);
}

// Analyzes a `withHandleNode` handler arm (`impl_node` / `prov`) to see if it
// follows `<pure prefix> -> sys_wire.call / Sys.call -> <pure suffix using only resp>`.
// If so, queues split `(enc_slot, dec_slot)` workers on table 0 and returns them.
fn tryEmitSysHandlerSplit(g: Generator&, f: Fn&, impl_node: u32, prov: Val, op_ty: Ty) -> u32, u32, Error {
    if g.s.sys_wire_unit == 0 || g.s.sys_call_op_id == 0xffffffff || g.s.parallel_readonly {
        return 0, 0, Error.none;
    }
    if emit::operationNumber(g.operationSlot(op_ty)) == g.s.sys_call_op_id {
        return 0, 0, Error.none;
    }

    var c_unit: u32 = 0;
    var c_node: u32 = 0;
    var c_env = Env {};
    if impl_node != 0 && g.units[f.unit - 1].node(impl_node).tag == core::Tag.closure {
        c_unit = f.unit;
        c_node = impl_node;
        c_env = f.env;
    } else if prov.len == 2 {
        let kc_idx = findKnownClosure(f, w(g, prov, 0), w(g, prov, 1));
        if kc_idx >= 0 && f.known_closures[kc_idx].kind == 2 {
            c_unit = f.known_closures[kc_idx].unit;
            c_node = f.known_closures[kc_idx].id;
            c_env = f.known_closures[kc_idx].lambda_env;
        }
    }
    if c_unit == 0 || c_node == 0 {
        return 0, 0, Error.none;
    }

    let cm .= g.units[c_unit - 1];
    let info = cm.closure(c_node);
    let capture_ids = cm.closureCaptures(c_node);
    // Only split arms with zero captures (all stdlib `with_sys` handlers have 0 captures)
    // or plain non-polymorphic, non-cell captures.
    var cap_tys_buf: Ty[8] = [0; 8];
    if capture_ids.len > 8 { return 0, 0, Error.none; }
    for cb, ci in capture_ids {
        if c_unit != f.unit { return 0, 0, Error.none; }
        let cv, found = bindGet(g, f, cb);
        if !found || tagOf(g, cv.ty) == wasmty::Tag.cell {
            return 0, 0, Error.none;
        }
        cap_tys_buf[ci] = cv.ty;
    }

    let block_node, lead_pat = unwrapBodyStatementsBlock(cm, info.body);
    if block_node == 0 {
        return 0, 0, Error.none;
    }
    let stmts = cm.children(block_node);
    if stmts.len == 0 { return 0, 0, Error.none; }

    var call_index: i64 = -1;
    var is_sys_wire = false;
    var resp_binding: u32 = 0;
    var op_arg: u32 = 0;
    var payload_arg: u32 = 0;
    var is_tail_ret = false;

    for si in 0..stmts.len {
        let sn = cm.node(stmts[si]);
        var cand_rhs = stmts[si];
        var cand_bind: u32 = 0;
        var cand_tail = false;
        if sn.tag == core::Tag.bind && sn.c < 2 {
            cand_bind = sn.a;
            cand_rhs = sn.b;
        } else if sn.tag == core::Tag.return_ && sn.c == 0 && (sn.b == block_node || sn.b == info.body || sn.b == 0) {
            cand_rhs = sn.a;
            cand_tail = true;
        }
        let matched, sw, oa, pa = matchSysCallExpr(g, cm, cand_rhs);
        if matched {
            if call_index >= 0 { return 0, 0, Error.none; }
            call_index = si;
            is_sys_wire = sw;
            resp_binding = cand_bind;
            op_arg = oa;
            payload_arg = pa;
            is_tail_ret = cand_tail;
        }
    }
    if call_index < 0 { return 0, 0, Error.none; }
    if is_tail_ret && call_index + 1 != stmts.len {
        return 0, 0, Error.none;
    }

    // Verify prefix statements and call arguments are pure and have no early exits.
    var pblks: u32[32] = [0; 32];
    var pblks_len: i64 = 0;
    var prefix_defs: u32[64] = [0; 64];
    var prefix_defs_len: i64 = 0;
    var def_overflow = false;
    batchBindingPushUnique(info.parameter.binding, prefix_defs, prefix_defs_len, def_overflow);
    if lead_pat != 0 {
        if exprHasEffects(g, c_unit, lead_pat) || prefixHasEarlyExit(cm, lead_pat, pblks, pblks_len, 0) {
            return 0, 0, Error.none;
        }
        collectStmtDefinedBindings(cm, lead_pat, prefix_defs, prefix_defs_len, def_overflow, 0);
        if def_overflow { return 0, 0, Error.none; }
    }
    for si in 0..call_index {
        if exprHasEffects(g, c_unit, stmts[si]) || prefixHasEarlyExit(cm, stmts[si], pblks, pblks_len, 0) {
            return 0, 0, Error.none;
        }
        collectStmtDefinedBindings(cm, stmts[si], prefix_defs, prefix_defs_len, def_overflow, 0);
        if def_overflow { return 0, 0, Error.none; }
    }
    if (op_arg != 0 && (exprHasEffects(g, c_unit, op_arg) || prefixHasEarlyExit(cm, op_arg, pblks, pblks_len, 0))) ||
        exprHasEffects(g, c_unit, payload_arg) || prefixHasEarlyExit(cm, payload_arg, pblks, pblks_len, 0) {
        return 0, 0, Error.none;
    }

    // Verify suffix statements are pure, have no named returns, and read no prefix/param bindings.
    for si in (call_index + 1)..stmts.len {
        if exprHasEffects(g, c_unit, stmts[si]) || nodeHasNamedReturn(cm, stmts[si], 0) {
            return 0, 0, Error.none;
        }
        for di in 0..prefix_defs_len {
            if nodeReadsBinding(cm, stmts[si], prefix_defs[di], 0) {
                return 0, 0, Error.none;
            }
        }
    }

    // Lower closure function type `(param_ty -> result_ty)` and packet type `#[U32]`.
    let fn_ty, fterr = g.types.lower(cm, cm.typeOf(c_node), c_env);
    if fterr != Error.none { g.dropFailure(); return 0, 0, Error.none; }
    let arrow = g.types.node(fn_ty);
    if arrow.tag != wasmty::Tag.function { return 0, 0, Error.none; }
    let param_ty = arrow.a;
    let result_ty = arrow.b;
    let pkt_ty, pkerr = g.types.intern(wasmty::Tag.array, [wasmty::u32_]);
    if pkerr != Error.none { return 0, 0, pkerr; }

    var resp_ty = pkt_ty;
    if is_sys_wire {
        let sys_m .= g.units[g.s.sys_wire_unit - 1];
        let unpack_fn_ty, uerr = g.types.lower(sys_m, sys_m.binding(g.s.sys_wire_unpack_response_pkt).ty, Env {});
        if uerr != Error.none { g.dropFailure(); return 0, 0, Error.none; }
        resp_ty = g.types.node(unpack_fn_ty).b;
    }

    // Cache lookup by (c_unit, c_node, param_ty, result_ty).
    let cache_key = emit::key64((c_unit << 16) ^ c_node, (param_ty << 16) ^ result_ty);
    let cached, hit = g.s.sys_split_cache.get(cache_key);
    if hit && cached > 0 && ((cached - 1) as i64) + 1 < g.s.sys_split_workers.len {
        let e_task = g.s.sys_split_workers[(cached - 1) as i64];
        let d_task = g.s.sys_split_workers[cached as i64];
        if e_task.unit == c_unit && e_task.closure_node == c_node &&
            e_task.param_ty == param_ty && d_task.result_ty == result_ty &&
            e_task.captures.len == (capture_ids.len as u32) {
            return e_task.slot, d_task.slot, Error.none;
        }
    }

    let enc_sig, eserr = g.closureSignature(param_ty, pkt_ty);
    if eserr != Error.none { g.dropFailure(); return 0, 0, Error.none; }
    let dec_sig, dserr = g.closureSignature(pkt_ty, result_ty);
    if dserr != Error.none { g.dropFailure(); return 0, 0, Error.none; }

    let cap_start = g.s.tys.len as u32;
    for ci in 0..capture_ids.len { g.s.tys.push(cap_tys_buf[ci]); }
    let saved_caps = Tys { start: cap_start, len: capture_ids.len as u32 };

    let enc_fn = g.module.addFunction(enc_sig);
    let enc_slot = g.module.tableSlot(enc_fn);
    let dec_fn = g.module.addFunction(dec_sig);
    let dec_slot = g.module.tableSlot(dec_fn);

    let base_idx = g.s.sys_split_workers.len as u32;
    g.s.sys_split_workers.push(emit::SysSplitTask {
        unit: c_unit,
        closure_node: c_node,
        block_node: block_node,
        call_index: call_index as u32,
        is_sys_wire_call: is_sys_wire,
        is_encoder: true,
        function: enc_fn,
        slot: enc_slot,
        env: c_env,
        param_ty: param_ty,
        result_ty: pkt_ty,
        resp_binding: resp_binding,
        resp_ty: resp_ty,
        captures: saved_caps,
    });
    g.s.sys_split_workers.push(emit::SysSplitTask {
        unit: c_unit,
        closure_node: c_node,
        block_node: block_node,
        call_index: call_index as u32,
        is_sys_wire_call: is_sys_wire,
        is_encoder: false,
        function: dec_fn,
        slot: dec_slot,
        env: c_env,
        param_ty: pkt_ty,
        result_ty: result_ty,
        resp_binding: resp_binding,
        resp_ty: resp_ty,
        captures: saved_caps,
    });
    g.s.sys_split_cache.put(cache_key, base_idx + 1);
    return enc_slot, dec_slot, Error.none;
}

fn emitSysSplitWorker(g: Generator&, task_index: i64) -> Error {
    let task = g.s.sys_split_workers[task_index];
    var f = newFn(g, task.unit, 0);
    f.env = task.env;
    f.tco_inhibit = 1;

    // Closure calling convention: param 0 is `env_ptr: i32`, followed by `task.param_ty` words.
    let _env_ptr = local(g, f, VT_i32);
    let in_val, in_err = fresh(g, f, task.param_ty, task.closure_node);
    if in_err != Error.none { return in_err; }
    f.parameter_words = localCount(g, f);

    if task.captures.len != 0 {
        let loaded, cerr = loadCaptures(g, f, task.captures, task.closure_node);
        if cerr != Error.none { return cerr; }
        let cap_ids = g.units[task.unit - 1].closureCaptures(task.closure_node);
        for cb, ci in cap_ids {
            bindPut(g, f, cb, g.s.vals[loaded.start + ci]);
        }
    }

    let info = g.units[task.unit - 1].closure(task.closure_node);
    let _, lead_pat = unwrapBodyStatementsBlock(g.units[task.unit - 1], info.body);
    let call_idx = task.call_index as i64;
    let stmt_count = g.units[task.unit - 1].children(task.block_node).len;

    if task.is_encoder {
        bindPut(g, f, info.parameter.binding, in_val);
        if lead_pat != 0 {
            let _, lerr = stmt(g, f, lead_pat);
            if lerr != Error.none { return lerr; }
        }
        for si in 0..call_idx {
            let child = g.units[task.unit - 1].children(task.block_node)[si];
            let _, serr = stmt(g, f, child);
            if serr != Error.none { return serr; }
        }
        let call_stmt = g.units[task.unit - 1].children(task.block_node)[call_idx];
        let csn = g.units[task.unit - 1].node(call_stmt);
        var call_rhs = call_stmt;
        if csn.tag == core::Tag.bind { call_rhs = csn.b; }
        else if csn.tag == core::Tag.return_ { call_rhs = csn.a; }

        var pkt_val = neverVal();
        if task.is_sys_wire_call {
            let op_node = g.units[task.unit - 1].call(call_rhs).arguments[0];
            let pay_node = g.units[task.unit - 1].call(call_rhs).arguments[1];
            let op_val, oerr = expr(g, f, op_node);
            if oerr != Error.none { return oerr; }
            let pay_val, perr = expr(g, f, pay_node);
            if perr != Error.none { return perr; }
            let packed, pkerr = callSysWireHelper(g, f, g.s.sys_wire_pack_request, g.saveVals([op_val, pay_val]), task.result_ty, call_rhs);
            if pkerr != Error.none { return pkerr; }
            pkt_val = packed;
        } else {
            let req_node = g.units[task.unit - 1].node(call_rhs).b;
            let req_val, rerr = expr(g, f, req_node);
            if rerr != Error.none { return rerr; }
            pkt_val = req_val;
        }
        let merr = materializeVal(g, f, pkt_val);
        if merr != Error.none { return merr; }
        push(g, pkt_val);
        op(g, OP_end);
        finish(g, task.function, f);
        return Error.none;
    }

    // Decoder: receives `resp_pkt: #[U32]`, unpacks if `sys_wire.call`, runs suffix.
    var decoded = in_val;
    if task.is_sys_wire_call {
        let unp, uerr = callSysWireHelper(g, f, g.s.sys_wire_unpack_response_pkt, g.saveVals([in_val]), task.resp_ty, task.block_node);
        if uerr != Error.none { return uerr; }
        decoded = unp;
    }
    if task.resp_binding != 0 {
        bindPut(g, f, task.resp_binding, decoded);
    }

    let call_stmt = g.units[task.unit - 1].children(task.block_node)[call_idx];
    if g.units[task.unit - 1].node(call_stmt).tag == core::Tag.return_ {
        let merr = materializeVal(g, f, decoded);
        if merr != Error.none { return merr; }
        push(g, decoded);
        op(g, OP_end);
        finish(g, task.function, f);
        return Error.none;
    }

    let slot = g.newSlot();
    let made, ferr = fresh(g, f, task.result_ty, task.block_node);
    if ferr != Error.none { return ferr; }
    g.s.slots[slot] = emit::Slot { true, made };

    let fn_exit = open(g, f, OP_block);
    g.s.labels.push(emit::Label { target: 0xffffffff, depth: fn_exit, result: slot, kind: emit::LabelKind.function });
    if info.body != 0 && info.body != task.block_node {
        g.s.labels.push(emit::Label { target: info.body, depth: fn_exit, result: slot, kind: emit::LabelKind.block_ });
    }
    let blk_exit = open(g, f, OP_block);
    g.s.labels.push(emit::Label { target: task.block_node, depth: blk_exit, result: slot, kind: emit::LabelKind.block_ });

    var last = unitVal();
    for si in (call_idx + 1)..stmt_count {
        let child = g.units[task.unit - 1].children(task.block_node)[si];
        let v, serr = stmt(g, f, child);
        if serr != Error.none { return serr; }
        last = v;
    }
    if last.ty != wasmty::never {
        let derr = deliver(g, f, last, slot, task.block_node);
        if derr != Error.none { return derr; }
    }
    close(g, f);
    close(g, f);

    let out_val = g.s.slots[slot].value;
    if out_val.ty != wasmty::never {
        let merr = materializeVal(g, f, out_val);
        if merr != Error.none { return merr; }
        push(g, out_val);
    }
    op(g, OP_end);
    finish(g, task.function, f);
    return Error.none;
}

// The entry of an operation in the scope's providers, or 0 if nothing supplies its effect.
fn emitFindEffectFrame(g: Generator&, f: Fn&, op_id: u32) -> u32 {
    let place = emit::numberedOperation(op_id);
    let frame = local32(g, f);
    gget(g, g.runtime_().effect_context);
    lset(g, frame);
    lget(g, frame);
    let _ = open(g, f, OP_if_);
    lget(g, frame); loadI32(g, place.effect * 4); lset(g, frame);
    if place.index != 0 {
        lget(g, frame);
        let _ = open(g, f, OP_if_);
        lget(g, frame); i32Const(g, frameOffset(g, place.index)); op(g, OP_i32_add); lset(g, frame);
        close(g, f);
    }
    close(g, f);
    return frame;
}

// Invokes `sys_frame` (`Sys.call`) with `effect_context` temporarily restored to `sys_frame.prev`.
fn emitCallSysFrame(g: Generator&, f: Fn&, sys_frame: u32, sys_fn_ty: Ty, req_pkt: Val, id: u32) -> Val, Error {
    let effect_context = g.runtime_().effect_context;
    let noted = noteStore(g, f, req_pkt);
    if noted != Error.none { return neverVal(), noted; }
    let saved_ctx = local32(g, f);
    opIndex(g, OP_global_get, effect_context);
    lset(g, saved_ctx);
    lget(g, sys_frame);
    memoryOp(g, OP_i32_load, 8);
    opIndex(g, OP_global_set, effect_context);
    let fn_slot = local32(g, f);
    let env_ptr = local32(g, f);
    lget(g, sys_frame);
    memoryOp(g, OP_i32_load, 0);
    lset(g, fn_slot);
    lget(g, sys_frame);
    memoryOp(g, OP_i32_load, 4);
    lset(g, env_ptr);
    let res, rerr = applyClosure(g, f, valOf2(g, sys_fn_ty, fn_slot, env_ptr), req_pkt, id);
    if rerr != Error.none { return res, rerr; }
    lget(g, saved_ctx);
    opIndex(g, OP_global_set, effect_context);
    return res, Error.none;
}

// Metadata for one item in a `Sys` `OP_BATCH`.
// kind: 1 = Sys.call, 2 = sys_wire.call, 3 = Effect.op, 4 = thin 1-effect wrapper call.
struct SysBatchItem {
    kind: u8 = 0,
    bind_id: u32 = 0,
    raw_node: u32 = 0,
    adapter_fn: u32 = 0,
    adapter_call: u32 = 0,
    apply_node: u32 = 0,
    res_ty: Ty = 0,
    // For kind 1/2/3:
    op_id: u32 = 0,
    op_param_ty: Ty = 0,
    op_res_ty: Ty = 0,
    arg_a: u32 = 0,
    arg_b: u32 = 0,
    // For kind 4 (monomorphic thin wrapper):
    wrap_unit: u32 = 0,
    wrap_binding: u32 = 0,
    wrap_root: u32 = 0,
    wrap_block: u32 = 0,
    wrap_lead_pat: u32 = 0,
    wrap_call_idx: u32 = 0,
    wrap_inner_kind: u8 = 0, // 1 = Sys.call, 2 = sys_wire.call, 3 = Effect.op
    wrap_resp_bind: u32 = 0,
    wrap_tail_ret: bool = false,
}

// Classifies a single unwrapped `raw` expression for `Sys` `OP_BATCH`.
fn classifySysBatchRaw(g: Generator&, f: Fn&, raw: u32, out: SysBatchItem&) -> bool, Error {
    let m .= g.units[f.unit - 1];
    let rty, rerr = g.types.lower(m, m.typeOf(raw), f.env);
    if rerr != Error.none { g.dropFailure(); return false, Error.none; }
    if rty == wasmty::never { return false, Error.none; }
    out.raw_node = raw;
    out.res_ty = rty;

    // Kind 1 (Sys.call) or Kind 2 (sys_wire.call)
    let is_sys, is_sw, oa, pa = matchSysCallExpr(g, m, raw);
    if is_sys {
        if is_sw {
            if exprHasEffects(g, f.unit, oa) || exprHasEffects(g, f.unit, pa) {
                return false, Error.none;
            }
            out.kind = 2;
            out.arg_a = oa;
            out.arg_b = pa;
            return true, Error.none;
        }
        if exprHasEffects(g, f.unit, pa) {
            return false, Error.none;
        }
        out.kind = 1;
        out.arg_a = pa;
        return true, Error.none;
    }

    // Kind 3 (direct Effect.op arg)
    let is_op, op_node, arg_node = matchOpCallExpr(m, raw);
    if is_op {
        if exprHasEffects(g, f.unit, arg_node) { return false, Error.none; }
        let opinfo = m.operationValue(op_node);
        let op_ty, oerr = operationType(g, f, opinfo.identity, m.operationValueArguments(op_node), op_node);
        if oerr != Error.none { g.dropFailure(); return false, Error.none; }
        let sig_ty, serr = g.types.lower(m, opinfo.signature, f.env);
        if serr != Error.none { g.dropFailure(); return false, Error.none; }
        let arrow = g.types.node(sig_ty);
        if arrow.tag != wasmty::Tag.function { return false, Error.none; }
        out.kind = 3;
        out.op_id = emit::operationNumber(g.operationSlot(op_ty));
        out.op_param_ty = arrow.a;
        out.op_res_ty = arrow.b;
        out.arg_a = arg_node;
        return true, Error.none;
    }

    // Kind 4 (monomorphic thin 1-effect wrapper function like `fs.read_string`, `net.http_get`, `time.now_utc`)
    let rn = m.node(raw);
    if rn.tag == core::Tag.call {
        let cinfo = m.call(raw);
        let target = g.resolve(m, cinfo.target);
        if !g.hasUnit(target.unit) { return false, Error.none; }
        for arg in cinfo.arguments {
            if exprHasEffects(g, f.unit, arg) { return false, Error.none; }
        }
        let tm .= g.units[target.unit - 1];
        let body .= tm.body(target.binding);
        if !body || !body.is_function { return false, Error.none; }
        if body.scheme.variables.len != 0 || body.scheme.obligations.len != 0 { return false, Error.none; }
        if tm.bodyParameters(body).len != cinfo.arguments.len || cinfo.arguments.len > 16 { return false, Error.none; }
        let wblock, wlead = unwrapBodyStatementsBlock(tm, body.root);
        if wblock == 0 { return false, Error.none; }
        let stmts = tm.children(wblock);
        if stmts.len == 0 || stmts.len > 16 { return false, Error.none; }

        var w_idx: i64 = -1;
        var w_kind: u8 = 0;
        var w_bind: u32 = 0;
        var w_tail = false;
        var w_op_node: u32 = 0;
        var w_arg_a: u32 = 0;
        var w_arg_b: u32 = 0;
        for si in 0..stmts.len {
            let sn = tm.node(stmts[si]);
            var crhs = stmts[si];
            var cbind: u32 = 0;
            var ctail = false;
            if sn.tag == core::Tag.bind && sn.c < 2 {
                cbind = sn.a;
                crhs = sn.b;
            } else if sn.tag == core::Tag.return_ && sn.c == 0 && (sn.b == wblock || sn.b == body.root || sn.b == 0) {
                crhs = sn.a;
                ctail = true;
            }
            let ms, msw, moa, mpa = matchSysCallExpr(g, tm, crhs);
            if ms {
                if w_idx >= 0 { return false, Error.none; }
                w_idx = si;
                w_kind = if msw { 2 } else { 1 };
                w_bind = cbind;
                w_tail = ctail;
                w_arg_a = if msw { moa } else { mpa };
                w_arg_b = if msw { mpa } else { 0 };
                continue;
            }
            let mo, mop, marg = matchOpCallExpr(tm, crhs);
            if mo {
                if w_idx >= 0 { return false, Error.none; }
                w_idx = si;
                w_kind = 3;
                w_bind = cbind;
                w_tail = ctail;
                w_op_node = mop;
                w_arg_a = marg;
            }
        }
        if w_idx < 0 || (w_tail && w_idx + 1 != stmts.len) { return false, Error.none; }

        var pblks: u32[32] = [0; 32];
        var pblks_len: i64 = 0;
        if wlead != 0 && (exprHasEffects(g, target.unit, wlead) || prefixHasEarlyExit(tm, wlead, pblks, pblks_len, 0)) {
            return false, Error.none;
        }
        for si in 0..w_idx {
            if exprHasEffects(g, target.unit, stmts[si]) || prefixHasEarlyExit(tm, stmts[si], pblks, pblks_len, 0) {
                return false, Error.none;
            }
        }
        if (w_arg_a != 0 && (exprHasEffects(g, target.unit, w_arg_a) || prefixHasEarlyExit(tm, w_arg_a, pblks, pblks_len, 0))) ||
            (w_arg_b != 0 && (exprHasEffects(g, target.unit, w_arg_b) || prefixHasEarlyExit(tm, w_arg_b, pblks, pblks_len, 0))) {
            return false, Error.none;
        }
        for si in (w_idx + 1)..stmts.len {
            if exprHasEffects(g, target.unit, stmts[si]) || nodeHasNamedReturn(tm, stmts[si], 0) {
                return false, Error.none;
            }
        }

        var w_op_id: u32 = 0;
        var w_op_param_ty: Ty = 0;
        var w_op_res_ty: Ty = 0;
        if w_kind == 3 {
            let saved_unit = f.unit;
            let saved_env = f.env;
            f.unit = target.unit;
            f.env = Env {};
            let opinfo = tm.operationValue(w_op_node);
            let op_ty, oerr = operationType(g, f, opinfo.identity, tm.operationValueArguments(w_op_node), w_op_node);
            let sig_ty, serr = g.types.lower(tm, opinfo.signature, Env {});
            f.unit = saved_unit;
            f.env = saved_env;
            if oerr != Error.none || serr != Error.none {
                g.dropFailure();
                return false, Error.none;
            }
            let arrow = g.types.node(sig_ty);
            if arrow.tag != wasmty::Tag.function { return false, Error.none; }
            w_op_id = emit::operationNumber(g.operationSlot(op_ty));
            w_op_param_ty = arrow.a;
            w_op_res_ty = arrow.b;
        }

        out.kind = 4;
        out.op_id = w_op_id;
        out.op_param_ty = w_op_param_ty;
        out.op_res_ty = w_op_res_ty;
        out.arg_a = w_arg_a;
        out.arg_b = w_arg_b;
        out.wrap_unit = target.unit;
        out.wrap_binding = target.binding;
        out.wrap_root = body.root;
        out.wrap_block = wblock;
        out.wrap_lead_pat = wlead;
        out.wrap_call_idx = w_idx as u32;
        out.wrap_inner_kind = w_kind;
        out.wrap_resp_bind = w_bind;
        out.wrap_tail_ret = w_tail;
        return true, Error.none;
    }

    return false, Error.none;
}

recursive fn tryEmitSysUseBatch(g: Generator&, f: Fn&, id: u32) -> Val, bool, Error {
    if f.in_par_worker || g.s.parallel_readonly || g.s.sys_wire_unit == 0 || g.s.sys_call_op_id == 0xffffffff {
        return unitVal(), false, Error.none;
    }
    let count = g.units[f.unit - 1].children(id).len;
    if count < 2 || count > 32 {
        return unitVal(), false, Error.none;
    }

    var items: SysBatchItem[32] = [SysBatchItem {}; 32];
    for i in 0..count {
        let ch = g.units[f.unit - 1].children(id)[i];
        let cn = g.units[f.unit - 1].node(ch);
        var b_id: u32 = 0;
        var rhs = ch;
        if cn.tag == core::Tag.bind {
            if cn.c >= 2 { return unitVal(), false, Error.none; }
            b_id = cn.a;
            rhs = cn.b;
        }
        var item = SysBatchItem { bind_id: b_id };
        let ok, err = classifySysBatchRaw(g, f, rhs, item);
        if err != Error.none { return neverVal(), true, err; }
        if !ok {
            let rn = g.units[f.unit - 1].node(rhs);
            if rn.tag == core::Tag.apply && g.units[f.unit - 1].node(rn.a).tag == core::Tag.reference {
                item.adapter_fn = rn.a;
                item.apply_node = rhs;
                let ok2, err2 = classifySysBatchRaw(g, f, rn.b, item);
                if err2 != Error.none { return neverVal(), true, err2; }
                if !ok2 { return unitVal(), false, Error.none; }
            } else if rn.tag == core::Tag.call && g.units[f.unit - 1].call(rhs).arguments.len == 1 {
                item.adapter_call = rhs;
                let arg0 = g.units[f.unit - 1].call(rhs).arguments[0];
                let ok2, err2 = classifySysBatchRaw(g, f, arg0, item);
                if err2 != Error.none { return neverVal(), true, err2; }
                if !ok2 { return unitVal(), false, Error.none; }
            } else {
                return unitVal(), false, Error.none;
            }
        }
        items[i] = item;
    }

    let pkt_ty, pkerr = g.types.intern(wasmty::Tag.array, [wasmty::u32_]);
    if pkerr != Error.none { return neverVal(), true, pkerr; }
    let arr_pkt_ty, apkerr = g.types.intern(wasmty::Tag.array, [pkt_ty]);
    if apkerr != Error.none { return neverVal(), true, apkerr; }
    let sys_fn_ty, sferr = g.types.function(pkt_ty, pkt_ty);
    if sferr != Error.none { return neverVal(), true, sferr; }
    let sys_m .= g.units[g.s.sys_wire_unit - 1];
    let unpack_fn_ty, uferr = g.types.lower(sys_m, sys_m.binding(g.s.sys_wire_unpack_response_pkt).ty, Env {});
    if uferr != Error.none { return neverVal(), true, uferr; }
    let sys_wire_res_ty = g.types.node(unpack_fn_ty).b;

    // 1. Pre-allocate result locals (merged across batch vs sequential fallback).
    var res_vals: Val[32] = [Val {}; 32];
    for i in 0..count {
        let rv, rverr = fresh(g, f, items[i].res_ty, items[i].raw_node);
        if rverr != Error.none { return neverVal(), true, rverr; }
        res_vals[i] = rv;
    }

    // 2. Runtime check: find `sys_frame` and every item's `op_frame` (requiring `enc_slot != 0 && dec_slot != 0`).
    let sys_frame = emitFindEffectFrame(g, f, g.s.sys_call_op_id);
    let can_batch = local32(g, f);
    lget(g, sys_frame);
    i32Const(g, 0);
    op(g, OP_i32_ne);
    lset(g, can_batch);

    var op_frames: u32[32] = [0; 32];
    for i in 0..count {
        let needs_frame = items[i].kind == 3 || (items[i].kind == 4 && items[i].wrap_inner_kind == 3);
        if !needs_frame { continue; }
        let fr = emitFindEffectFrame(g, f, items[i].op_id);
        op_frames[i] = fr;
        lget(g, can_batch);
        lget(g, fr);
        i32Const(g, 0);
        op(g, OP_i32_ne);
        op(g, OP_i32_and);
        lset(g, can_batch);
        // Check frame.enc_slot != 0 && frame.dec_slot != 0 (only if fr != 0).
        lget(g, can_batch);
        let chk_if = open(g, f, OP_if_);
        lget(g, fr);
        memoryOp(g, OP_i32_load, 12);
        i32Const(g, 0);
        op(g, OP_i32_ne);
        lget(g, fr);
        memoryOp(g, OP_i32_load, 16);
        i32Const(g, 0);
        op(g, OP_i32_ne);
        op(g, OP_i32_and);
        lset(g, can_batch);
        popCheckedArraysAt(f, chk_if);
        close(g, f);
    }

    // 3. Branch: batched `OP_BATCH` fast path vs sequential fallback.
    lget(g, can_batch);
    let batch_if = open(g, f, OP_if_);

    // 3a. Encode phase: produce `pkt_vals[0..count]` (`#[U32]`) in source order.
    let pkt_vals = g.reserveVals(count);
    var wrap_envs: squid_support_intmap::Map[32] = [squid_support_intmap::Map {}; 32];
    for i in 0..count {
        let it = items[i];
        var pkt = neverVal();
        if it.kind == 1 {
            let pv, perr = expr(g, f, it.arg_a);
            if perr != Error.none { close(g, f); return neverVal(), true, perr; }
            pkt = pv;
        } else if it.kind == 2 {
            let ov, oerr = expr(g, f, it.arg_a);
            if oerr != Error.none { close(g, f); return neverVal(), true, oerr; }
            let payv, perr = expr(g, f, it.arg_b);
            if perr != Error.none { close(g, f); return neverVal(), true, perr; }
            let pv, pkerr2 = callSysWireHelper(g, f, g.s.sys_wire_pack_request, g.saveVals([ov, payv]), pkt_ty, it.raw_node);
            if pkerr2 != Error.none { close(g, f); return neverVal(), true, pkerr2; }
            pkt = pv;
        } else if it.kind == 3 {
            let av, aerr = expr(g, f, it.arg_a);
            if aerr != Error.none { close(g, f); return neverVal(), true, aerr; }
            let noted = noteStore(g, f, av);
            if noted != Error.none { close(g, f); return neverVal(), true, noted; }
            let enc_fn_ty, eferr = g.types.function(it.op_param_ty, pkt_ty);
            if eferr != Error.none { close(g, f); return neverVal(), true, eferr; }
            let enc_slot = local32(g, f);
            let enc_env = local32(g, f);
            lget(g, op_frames[i]); memoryOp(g, OP_i32_load, 12); lset(g, enc_slot);
            lget(g, op_frames[i]); memoryOp(g, OP_i32_load, 4); lset(g, enc_env);
            let pv, cerr = applyClosure(g, f, valOf2(g, enc_fn_ty, enc_slot, enc_env), av, it.raw_node);
            if cerr != Error.none { close(g, f); return neverVal(), true, cerr; }
            pkt = pv;
        } else {
            // Kind 4: evaluate wrapper call arguments in caller scope, then run wrapper prefix in callee unit.
            let cinfo = g.units[f.unit - 1].call(it.raw_node);
            let arg_count = cinfo.arguments.len;
            let eval_args = g.reserveVals(arg_count);
            for ai in 0..arg_count {
                let av, aerr = expr(g, f, g.units[f.unit - 1].call(it.raw_node).arguments[ai]);
                if aerr != Error.none { close(g, f); return neverVal(), true, aerr; }
                g.s.vals[eval_args.start + ai] = av;
            }
            let saved_unit = f.unit;
            let saved_env = f.env;
            let saved_bindings = f.bindings;
            let saved_tco = f.tco_inhibit;
            f.unit = it.wrap_unit;
            f.env = Env {};
            f.bindings = squid_support_intmap::Map {};
            f.tco_inhibit = saved_tco + 1;

            var wparam_bs: u32[16] = [0; 16];
            var wparam_len: i64 = 0;
            {
                let wm .= g.units[it.wrap_unit - 1];
                let wbody .= wm.body(it.wrap_binding);
                assert(wbody);
                let wparams = wm.bodyParameters(wbody);
                wparam_len = wparams.len;
                for wp, pi in wparams {
                    if pi < 16 { wparam_bs[pi] = wp.binding; }
                }
            }
            for pi in 0..wparam_len {
                if pi < 16 { bindPut(g, f, wparam_bs[pi], g.s.vals[eval_args.start + pi]); }
            }
            var enc_err = Error.none;
            if it.wrap_lead_pat != 0 {
                let _, lerr = stmt(g, f, it.wrap_lead_pat);
                if lerr != Error.none { enc_err = lerr; }
            }
            if enc_err == Error.none {
                for si in 0..(it.wrap_call_idx as i64) {
                    let child = g.units[it.wrap_unit - 1].children(it.wrap_block)[si];
                    let _, serr = stmt(g, f, child);
                    if serr != Error.none { enc_err = serr; break; }
                }
            }
            if enc_err == Error.none {
                if it.wrap_inner_kind == 1 {
                    let pv, perr = expr(g, f, it.arg_a);
                    if perr != Error.none { enc_err = perr; } else { pkt = pv; }
                } else if it.wrap_inner_kind == 2 {
                    let ov, oerr = expr(g, f, it.arg_a);
                    if oerr != Error.none { enc_err = oerr; }
                    else {
                        let payv, perr = expr(g, f, it.arg_b);
                        if perr != Error.none { enc_err = perr; }
                        else {
                            let pv, pkerr2 = callSysWireHelper(g, f, g.s.sys_wire_pack_request, g.saveVals([ov, payv]), pkt_ty, it.wrap_block);
                            if pkerr2 != Error.none { enc_err = pkerr2; } else { pkt = pv; }
                        }
                    }
                } else {
                    let av, aerr = expr(g, f, it.arg_a);
                    if aerr != Error.none { enc_err = aerr; }
                    else {
                        let noted = noteStore(g, f, av);
                        if noted != Error.none { enc_err = noted; }
                        else {
                            let enc_fn_ty, eferr = g.types.function(it.op_param_ty, pkt_ty);
                            if eferr != Error.none { enc_err = eferr; }
                            else {
                                let enc_slot = local32(g, f);
                                let enc_env = local32(g, f);
                                lget(g, op_frames[i]); memoryOp(g, OP_i32_load, 12); lset(g, enc_slot);
                                lget(g, op_frames[i]); memoryOp(g, OP_i32_load, 4); lset(g, enc_env);
                                let pv, cerr = applyClosure(g, f, valOf2(g, enc_fn_ty, enc_slot, enc_env), av, it.wrap_block);
                                if cerr != Error.none { enc_err = cerr; } else { pkt = pv; }
                            }
                        }
                    }
                }
            }
            wrap_envs[i] = f.bindings;
            f.unit = saved_unit;
            f.env = saved_env;
            f.bindings = saved_bindings;
            f.tco_inhibit = saved_tco;
            if enc_err != Error.none { close(g, f); return neverVal(), true, enc_err; }
        }
        g.s.vals[pkt_vals.start + i] = pkt;
    }

    // 3b. Pack all `N` packets into one `OP_BATCH` request, invoke `Sys.call` ONCE, and unpack.
    let pkts_arr, arr_err = arrayFromValues(g, f, arr_pkt_ty, pkt_vals, id);
    if arr_err != Error.none { close(g, f); return neverVal(), true, arr_err; }
    let batch_req, br_err = callSysWireHelper(g, f, g.s.sys_wire_pack_batch_packets, g.saveVals([pkts_arr]), pkt_ty, id);
    if br_err != Error.none { close(g, f); return neverVal(), true, br_err; }
    let batch_resp, bcall_err = emitCallSysFrame(g, f, sys_frame, sys_fn_ty, batch_req, id);
    if bcall_err != Error.none { close(g, f); return neverVal(), true, bcall_err; }
    let resp_pkts, unp_err = callSysWireHelper(g, f, g.s.sys_wire_unpack_batch_packets, g.saveVals([batch_resp]), arr_pkt_ty, id);
    if unp_err != Error.none { close(g, f); return neverVal(), true, unp_err; }

    var resp_pkt_vals: Val[32] = [Val {}; 32];
    for i in 0..count {
        let rpv, rpverr = fresh(g, f, pkt_ty, id);
        if rpverr != Error.none { close(g, f); return neverVal(), true, rpverr; }
        resp_pkt_vals[i] = rpv;
    }

    // 3c. If `resp_pkts.length == count`, extract each packet; otherwise fall back to individual `Sys.call`.
    let resp_len, rlen_err = lengthOf(g, f, resp_pkts, id);
    if rlen_err != Error.none { close(g, f); return neverVal(), true, rlen_err; }
    lget(g, resp_len);
    i32Const(g, count as u32);
    op(g, OP_i32_eq);
    let ok_batch_if = open(g, f, OP_if_);
    for i in 0..count {
        let idx_loc = constLocal(g, f, i as u32);
        let elem_pkt, eerr = readElement(g, f, resp_pkts, idx_loc, id, 0, false, true);
        if eerr != Error.none { close(g, f); close(g, f); return neverVal(), true, eerr; }
        let cerr = copy(g, f, elem_pkt, resp_pkt_vals[i], id);
        if cerr != Error.none { close(g, f); close(g, f); return neverVal(), true, cerr; }
    }
    popCheckedArraysAt(f, ok_batch_if);
    op(g, OP_else_);
    for i in 0..count {
        let indiv_resp, ierr = emitCallSysFrame(g, f, sys_frame, sys_fn_ty, g.s.vals[pkt_vals.start + i], items[i].raw_node);
        if ierr != Error.none { close(g, f); close(g, f); return neverVal(), true, ierr; }
        let cerr = copy(g, f, indiv_resp, resp_pkt_vals[i], id);
        if cerr != Error.none { close(g, f); close(g, f); return neverVal(), true, cerr; }
    }
    popCheckedArraysAt(f, ok_batch_if);
    close(g, f);

    // 3d. Decode phase: decode each `resp_pkt_vals[i]` into `res_vals[i]` in source order.
    for i in 0..count {
        let it = items[i];
        var decoded_val = neverVal();
        if it.kind == 1 {
            decoded_val = resp_pkt_vals[i];
        } else if it.kind == 2 {
            let uv, uerr = callSysWireHelper(g, f, g.s.sys_wire_unpack_response_pkt, g.saveVals([resp_pkt_vals[i]]), it.res_ty, it.raw_node);
            if uerr != Error.none { close(g, f); return neverVal(), true, uerr; }
            decoded_val = uv;
        } else if it.kind == 3 {
            let dec_fn_ty, dferr = g.types.function(pkt_ty, it.op_res_ty);
            if dferr != Error.none { close(g, f); return neverVal(), true, dferr; }
            let dec_slot = local32(g, f);
            let dec_env = local32(g, f);
            lget(g, op_frames[i]); memoryOp(g, OP_i32_load, 16); lset(g, dec_slot);
            lget(g, op_frames[i]); memoryOp(g, OP_i32_load, 4); lset(g, dec_env);
            let dv, derr = applyClosure(g, f, valOf2(g, dec_fn_ty, dec_slot, dec_env), resp_pkt_vals[i], it.raw_node);
            if derr != Error.none { close(g, f); return neverVal(), true, derr; }
            decoded_val = dv;
        } else {
            // Kind 4: decode inner response, then run wrapper suffix in callee unit.
            var inner_res = resp_pkt_vals[i];
            if it.wrap_inner_kind == 2 {
                let uv, uerr = callSysWireHelper(g, f, g.s.sys_wire_unpack_response_pkt, g.saveVals([resp_pkt_vals[i]]), sys_wire_res_ty, it.raw_node);
                if uerr != Error.none { close(g, f); return neverVal(), true, uerr; }
                inner_res = uv;
            } else if it.wrap_inner_kind == 3 {
                let dec_fn_ty, dferr = g.types.function(pkt_ty, it.op_res_ty);
                if dferr != Error.none { close(g, f); return neverVal(), true, dferr; }
                let dec_slot = local32(g, f);
                let dec_env = local32(g, f);
                lget(g, op_frames[i]); memoryOp(g, OP_i32_load, 16); lset(g, dec_slot);
                lget(g, op_frames[i]); memoryOp(g, OP_i32_load, 4); lset(g, dec_env);
                let dv, derr = applyClosure(g, f, valOf2(g, dec_fn_ty, dec_slot, dec_env), resp_pkt_vals[i], it.raw_node);
                if derr != Error.none { close(g, f); return neverVal(), true, derr; }
                inner_res = dv;
            }

            if it.wrap_tail_ret {
                decoded_val = inner_res;
            } else {
                let saved_unit = f.unit;
                let saved_env = f.env;
                let saved_bindings = f.bindings;
                let saved_labels_base = f.labels_base;
                let saved_fn_ret = f.fn_return_block;
                let saved_direct_ret = f.direct_returns;
                let saved_tco = f.tco_inhibit;
                let labels_mark = g.s.labels.len;

                let wslot = g.newSlot();
                let wmade, wferr = fresh(g, f, it.res_ty, it.wrap_block);
                if wferr != Error.none { close(g, f); return neverVal(), true, wferr; }
                g.s.slots[wslot] = emit::Slot { true, wmade };

                let wfn_exit = open(g, f, OP_block);
                g.s.labels.push(emit::Label { target: 0xffffffff, depth: wfn_exit, result: wslot, kind: emit::LabelKind.function });
                if it.wrap_root != 0 && it.wrap_root != it.wrap_block {
                    g.s.labels.push(emit::Label { target: it.wrap_root, depth: wfn_exit, result: wslot, kind: emit::LabelKind.block_ });
                }
                let wblk_exit = open(g, f, OP_block);
                g.s.labels.push(emit::Label { target: it.wrap_block, depth: wblk_exit, result: wslot, kind: emit::LabelKind.block_ });

                f.unit = it.wrap_unit;
                f.env = Env {};
                f.bindings = wrap_envs[i];
                f.labels_base = labels_mark;
                f.fn_return_block = 0;
                f.direct_returns = false;
                f.tco_inhibit = saved_tco + 1;

                if it.wrap_resp_bind != 0 {
                    bindPut(g, f, it.wrap_resp_bind, inner_res);
                }

                var dec_err = Error.none;
                var wlast = unitVal();
                let wlen = g.units[it.wrap_unit - 1].children(it.wrap_block).len;
                for si in ((it.wrap_call_idx as i64) + 1)..wlen {
                    let child = g.units[it.wrap_unit - 1].children(it.wrap_block)[si];
                    let v, serr = stmt(g, f, child);
                    if serr != Error.none { dec_err = serr; break; }
                    wlast = v;
                }
                if dec_err == Error.none && wlast.ty != wasmty::never {
                    dec_err = deliver(g, f, wlast, wslot, it.wrap_block);
                }
                close(g, f);
                close(g, f);
                g.s.labels.resize(labels_mark);
                f.unit = saved_unit;
                f.env = saved_env;
                f.bindings = saved_bindings;
                f.labels_base = saved_labels_base;
                f.fn_return_block = saved_fn_ret;
                f.direct_returns = saved_direct_ret;
                f.tco_inhibit = saved_tco;
                if dec_err != Error.none { close(g, f); return neverVal(), true, dec_err; }
                decoded_val = g.s.slots[wslot].value;
            }
        }
        let cerr = copy(g, f, decoded_val, res_vals[i], it.raw_node);
        if cerr != Error.none { close(g, f); return neverVal(), true, cerr; }
    }

    // 3e. Sequential fallback when `can_batch == 0` (e.g. `with_memory_fs` or custom non-sys handler).
    popCheckedArraysAt(f, batch_if);
    op(g, OP_else_);
    for i in 0..count {
        let sv, serr = expr(g, f, items[i].raw_node);
        if serr != Error.none { close(g, f); return neverVal(), true, serr; }
        if sv.ty != wasmty::never {
            let cerr = copy(g, f, sv, res_vals[i], items[i].raw_node);
            if cerr != Error.none { close(g, f); return neverVal(), true, cerr; }
        }
    }
    popCheckedArraysAt(f, batch_if);
    close(g, f);

    // 4. Apply any unwrapped `do try:` / `do adapt:` adapters and bind outputs in source order.
    var last = unitVal();
    for i in 0..count {
        var final_val = res_vals[i];
        if items[i].adapter_fn != 0 {
            let callee_v, cerr = expr(g, f, items[i].adapter_fn);
            if cerr != Error.none { return callee_v, true, cerr; }
            if callee_v.ty == wasmty::never { return callee_v, true, Error.none; }
            let applied, aerr = applyEvaluatedChain(g, f, callee_v, g.saveVals([res_vals[i]]), items[i].apply_node, false);
            if aerr != Error.none { return applied, true, aerr; }
            if applied.ty == wasmty::never { return applied, true, Error.none; }
            final_val = applied;
        } else if items[i].adapter_call != 0 {
            let ac = items[i].adapter_call;
            let target = g.resolve(g.units[f.unit - 1], g.units[f.unit - 1].call(ac).target);
            let args_v = g.saveVals([res_vals[i]]);
            let callee_ty, cerr = calleeOf(g, f, target, args_v, ac);
            if cerr != Error.none { return neverVal(), true, cerr; }
            let rest_ty, rerr = restType(g, f, callee_ty, 1, ac);
            if rerr != Error.none { return neverVal(), true, rerr; }
            let applied, aerr = callTarget(g, f, target, args_v, callee_ty, rest_ty, ac);
            if aerr != Error.none { return applied, true, aerr; }
            if applied.ty == wasmty::never { return applied, true, Error.none; }
            final_val = applied;
        }
        if items[i].bind_id != 0 {
            bindPut(g, f, items[i].bind_id, final_val);
        }
        last = final_val;
    }
    if last.ty == wasmty::never { return last, true, Error.none; }
    return unitVal(), true, Error.none;
}

// ---------------------------------------------------------------------------
// Entry point for Core `Tag.use_batch`
// ---------------------------------------------------------------------------

recursive fn useBatchNode(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let count = g.units[f.unit - 1].children(id).len;
    if count >= 2 {
        // A compiler worker cannot register guest workers or specialize
        // Sys handlers. Retry this body (including inlined batches) in queue
        // order on the coordinator before choosing a lowering strategy.
        if g.s.parallel_readonly {
            g.s.parallel_aborted = true;
            return unitVal(), Error.unsupported;
        }
        let pval, pdid, perr = tryEmitParallelUseBatch(g, f, id);
        if perr != Error.none { return pval, perr; }
        if pdid { return pval, Error.none; }

        let sval, sdid, serr = tryEmitSysUseBatch(g, f, id);
        if serr != Error.none { return sval, serr; }
        if sdid { return sval, Error.none; }
    }

    // Strategy 3: Deterministic source-order sequential evaluation fallback.
    var last = unitVal();
    for i in 0..count {
        let child = g.units[f.unit - 1].children(id)[i];
        let val, err = stmt(g, f, child);
        if err != Error.none { return val, err; }
        last = val;
    }
    if last.ty == wasmty::never { return last, Error.none; }
    return unitVal(), Error.none;
}
