// Frees what a loop no longer needs when its carries hold recursive data.
//
// Such carries point to immutable blocks on the stack, and every pass adds
// new ones, so the storage of a pass can't simply be released. Once enough has
// piled up, a backedge traces the carries, copies the blocks they still reach
// aside, releases everything the loop allocated and puts the copies back.
//
// Tracing changes nothing, so it can give up whenever its tables or the copies
// don't fit in the heap. Blocks are found by address and size, which keeps
// shared blocks shared. No helper recurses.
namespace squid_direct_function;
namespace emit = squid_direct_emit;
namespace rt = squid_direct_runtime;
namespace wasm = squid_direct_writer;
namespace wasmty = squid_direct_types;
import .function;

// Bytes a loop may add before the first trace.
let trace_bytes: u32 = 65536;
// Buckets of the directory that finds the chunk of an address. A chunk is at
// least as long, so one chunk at most starts in a bucket and one covers its start.
let trace_bucket_shift: u32 = 15;

let trace_mode: u32 = 0;         // 0 while tracing, 1 while moving pointers
let trace_blocks: u32 = 4;       // {address, bytes, type index, new address}
let trace_blocks_len: u32 = 8;
let trace_blocks_cap: u32 = 12;
let trace_arrays: u32 = 16;      // see `traced_*`
let trace_arrays_len: u32 = 20;
let trace_arrays_cap: u32 = 24;
let trace_hash: u32 = 28;        // block number + 1 by address and bytes
let trace_hash_cap: u32 = 32;
let trace_dir: u32 = 36;         // {start, end} of both chunks of a bucket
let trace_dir_first: u32 = 40;
let trace_dir_len: u32 = 44;
let trace_owners: u32 = 48;      // array number + 1 by owner slot
let trace_owner_mark: u32 = 52;
let trace_owners_len: u32 = 56;
let trace_live: u32 = 60;
let trace_failed: u32 = 64;
let trace_used: u32 = 68;
let trace_context_bytes: u32 = 128;

let traced_slot: u32 = 0;
let traced_generation: u32 = 4;
let traced_type: u32 = 8;
let traced_step: u32 = 12;
let traced_base: u32 = 16;
let traced_length: u32 = 20;
let traced_capacity: u32 = 24;
let traced_old: u32 = 28;        // generation of the handles to patch
let traced_copied: u32 = 32;
let traced_bytes: u32 = 48;

// What a scan starts from: the contents of a block, or an element in a row.
struct TraceTy { ty: Ty = 0, element: bool = false }
struct TraceTys { items: TraceTy[48] = [TraceTy {}; 48], len: i64 = 0, visits: i64 = 0 }

fn addTraceTy(tys: TraceTys&, ty: Ty, element: bool) -> bool {
    for at in 0..tys.len { if tys.items[at].ty == ty && tys.items[at].element == element { return true; } }
    if tys.len == tys.items.len { return false; }
    tys.items[tys.len] = TraceTy { ty: ty, element: element };
    tys.len += 1;
    return true;
}
fn traceIndex(tys: const TraceTys&, ty: Ty, element: bool) -> u32 {
    for at in 0..tys.len { if tys.items[at].ty == ty && tys.items[at].element == element { return at as u32; } }
    return 0xffffffff;
}

// Collects the scans a value of `ty` needs. Returns false for a type that
// holds memory in a way the trace doesn't follow, such as a view or closure.
recursive fn traceableAt(g: Generator&, ty: Ty, tys: TraceTys&) -> bool, Error {
    let holds, error = g.contentsHoldMemory(ty);
    if error != Error.none { return false, error; }
    if !holds { return true, Error.none; }
    tys.visits += 1;
    if tys.visits > 512 { return false, Error.none; }
    let is_recursive, error = g.types.isRecursive(ty);
    if error != Error.none { return false, error; }
    if is_recursive { return addTraceTy(tys, ty, false), Error.none; }
    return traceableContent(g, ty, tys);
}
recursive fn traceableContent(g: Generator&, ty: Ty, tys: TraceTys&) -> bool, Error {
    let n = g.types.node(ty);
    if n.tag == wasmty::Tag.array {
        let holds, error = g.contentsHoldMemory(n.a);
        if error != Error.none { return false, error; }
        return !holds || addTraceTy(tys, n.a, true), Error.none;
    }
    if n.tag == wasmty::Tag.tuple || n.tag == wasmty::Tag.record {
        for index in 0..(n.b as i64) {
            let item = if n.tag == wasmty::Tag.tuple { g.types.tupleItems(ty)[index] } else { g.types.recordField(ty, index).ty };
            let ok, error = traceableAt(g, item, tys);
            if error != Error.none || !ok { return false, error; }
        }
        return true, Error.none;
    }
    if n.tag != wasmty::Tag.nominal { return false, Error.none; }
    let is_packed, _, error = g.types.packedBitfieldCarrier(ty);
    if error != Error.none || is_packed { return false, error; }
    let cases, error = g.types.variants(ty);
    if error != Error.none { return false, error; }
    if cases.len > 1 {
        let scalar, _, _, _, _, _, _, error = g.types.scalarNiche(ty);
        if error != Error.none || scalar { return false, error; }
        let field, _, _, _, _, _, error = g.types.fieldNiche(ty);
        if error != Error.none || field { return false, error; }
        let disjoint, _, _, _, _, _, error = g.types.disjointNiche(ty);
        if error != Error.none || disjoint { return false, error; }
        let nullable, _, _, payload, error = g.types.nullableNiche(ty);
        if error != Error.none { return false, error; }
        if nullable { return addTraceTy(tys, payload, false), Error.none; }
    }
    for at in 0..(cases.len as i64) {
        let payload = g.types.variant_payloads[cases.payloads + at];
        let outlined, error = g.types.variantOutlined(ty, at);
        if error != Error.none { return false, error; }
        if outlined && cases.len > 1 {
            if !addTraceTy(tys, payload, false) { return false, Error.none; }
            continue;
        }
        let ok, error = traceableAt(g, payload, tys);
        if error != Error.none || !ok { return false, error; }
    }
    return true, Error.none;
}
// Every scan that carries of the types in `tys` lead to.
fn completeTraceTys(g: Generator&, tys: TraceTys&) -> bool, Error {
    var at: i64 = 0;
    while at < tys.len {
        let item = tys.items[at];
        at += 1;
        let ok, error = if item.element { traceableAt(g, item.ty, tys) } else { traceableContent(g, item.ty, tys) };
        if error != Error.none || !ok { return false, error; }
    }
    return true, Error.none;
}

fn traceField(g: Generator&, context: u32, offset: u32) { lget(g, context); loadI32(g, offset); }
fn traceAddConst(g: Generator&, value: u32) { i32Const(g, value); op(g, OP_i32_add); }
fn traceAddTo(g: Generator&, local_id: u32, value: u32) { lget(g, local_id); traceAddConst(g, value); lset(g, local_id); }
// Adds one to a word of the context.
fn traceCountUp(g: Generator&, context: u32, offset: u32) {
    lget(g, context);
    traceField(g, context, offset);
    traceAddConst(g, 1);
    storeI32(g, offset);
}
// `to = field + index * step`.
fn traceEntryAt(g: Generator&, to: u32, context: u32, offset: u32, index: u32, step: u32) {
    traceField(g, context, offset);
    lget(g, index);
    i32Const(g, step);
    op(g, OP_i32_mul);
    op(g, OP_i32_add);
    lset(g, to);
}
fn traceAlignUp(g: Generator&) { traceAddConst(g, 15); i32Const(g, 0xfffffff0); op(g, OP_i32_and); }
// The size `heap_alloc` gives a request of the size on the Wasm stack.
fn traceHeapSize(g: Generator&, f: Fn&) -> u32 {
    let size = local32(g, f);
    lset(g, size);
    i32Const(g, 1);
    i32Const(g, 32);
    lget(g, size);
    i32Const(g, 16);
    lget(g, size);
    i32Const(g, 16);
    op(g, OP_i32_gt_u);
    op(g, OP_select);
    i32Const(g, 1);
    op(g, OP_i32_sub);
    op(g, OP_i32_clz);
    op(g, OP_i32_sub);
    op(g, OP_i32_shl);
    lset(g, size);
    return size;
}


// ----- helpers that all loops share ---------------------------------------

struct TraceFns {
    take: u32 = 0,
    give: u32 = 0,
    find: u32 = 0,
    grow: u32 = 0,
    visit: u32 = 0,
    visit_array: u32 = 0,
    begin: u32 = 0,
    finish: u32 = 0,
    commit: u32 = 0,
}

struct TraceFn { id: u32 = 0, exists: bool = false, mark: SeqScratchMark = SeqScratchMark { 0, 0, 0, 0, 0, 0 } }

fn startTraceFn(g: Generator&, key: u64, parameters: const u8[:], results: const u8[:]) -> TraceFn, Fn, Error {
    let existing, found = g.s.seq_helpers.get(key);
    if found { return TraceFn { id: existing, exists: true, .. }, newFn(g, 1, 0), Error.none; }
    let id = g.module.addFunction(g.module.signature(parameters, results));
    g.s.seq_helpers.put(key, id);
    let mark = markSeqScratch(g.s);
    var f = newFn(g, 1, 0);
    for _ in parameters { let _ = local(g, f, VT_i32); }
    f.parameter_words = parameters.len as u32;
    return TraceFn { id: id, mark: mark, .. }, f, Error.none;
}
fn endTraceFn(g: Generator&, made: TraceFn, f: const Fn&) {
    op(g, OP_end);
    finishWith(g, made.id, f, false, 0, 0, 0);
    rewindSeqScratch(g.s, made.mark);
}
fn traceKey(which: u32) -> u64 { return emit::key64(0xffffffff, 200 + which); }

fn ensureTraceFns(g: Generator&) -> TraceFns, Error {
    var fns = TraceFns {};
    let take, error = ensureTraceTake(g);
    if error != Error.none { return fns, error; }
    fns.take = take;
    let give, error = ensureTraceGive(g);
    if error != Error.none { return fns, error; }
    fns.give = give;
    let find, error = ensureTraceFind(g);
    if error != Error.none { return fns, error; }
    fns.find = find;
    let grow, error = ensureTraceGrow(g, fns);
    if error != Error.none { return fns, error; }
    fns.grow = grow;
    let visit, error = ensureTraceVisit(g, fns);
    if error != Error.none { return fns, error; }
    fns.visit = visit;
    let visit_array, error = ensureTraceVisitArray(g, fns);
    if error != Error.none { return fns, error; }
    fns.visit_array = visit_array;
    let finish, error = ensureTraceFinish(g, fns);
    if error != Error.none { return fns, error; }
    fns.finish = finish;
    let begin, error = ensureTraceBegin(g, fns);
    if error != Error.none { return fns, error; }
    fns.begin = begin;
    let commit, error = ensureTraceCommit(g, fns);
    if error != Error.none { return fns, error; }
    fns.commit = commit;
    return fns, Error.none;
}

// take(bytes) -> address, or 0 when the heap has no room. `heap_alloc` traps.
fn ensureTraceTake(g: Generator&) -> u32, Error {
    let made, start, error = startTraceFn(g, traceKey(0), [VT_i32], [VT_i32]);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    let rt = g.runtime_();
    let budget = rt.layout.heap_end - rt.layout.heap_base;
    let address = local32(g, f);
    i32Const(g, 0); lset(g, address);
    let done = open(g, f, OP_block);
    lget(g, 0); i32Const(g, rt::max_heap_block); op(g, OP_i32_gt_u); br(g, f, OP_br_if, done);
    lget(g, 0);
    let size = traceHeapSize(g, f);
    // size > budget - live, and live is at most the budget.
    lget(g, size);
    i32Const(g, budget); gget(g, rt.heap_live_bytes); op(g, OP_i32_sub);
    op(g, OP_i32_gt_u); br(g, f, OP_br_if, done);
    lget(g, size); op(g, wasm::OP_i32_ctz); i32Const(g, 2); op(g, OP_i32_shl);
    loadI32(g, rt.layout.free_lists);
    op(g, OP_i32_eqz);
    let _ = open(g, f, OP_if_);
    lget(g, size);
    i32Const(g, budget); gget(g, rt.heap_top); op(g, OP_i32_sub);
    op(g, OP_i32_gt_u); br(g, f, OP_br_if, done);
    // The arena has to keep room for the blocks that go back on the stack.
    lget(g, size); op(g, OP_i64_extend_i32_u);
    gget(g, rt.arena_top); op(g, OP_i64_extend_i32_u);
    op(g, OP_i64_add);
    i64Const(g, rt.layout.total as! i64 - 131072);
    op(g, OP_i64_gt_s); br(g, f, OP_br_if, done);
    close(g, f);
    lget(g, 0); callf(g, rt.heap_alloc); op(g, OP_drop); lset(g, address);
    close(g, f);
    lget(g, address);
    endTraceFn(g, made, f);
    return made.id, Error.none;
}

// give(address, bytes): frees what `take` gave for `bytes`.
fn ensureTraceGive(g: Generator&) -> u32, Error {
    let made, start, error = startTraceFn(g, traceKey(1), [VT_i32, VT_i32], []);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    lget(g, 0);
    let _ = open(g, f, OP_if_);
    lget(g, 1);
    let size = traceHeapSize(g, f);
    lget(g, 0); lget(g, size); callf(g, g.runtime_().heap_free);
    close(g, f);
    endTraceFn(g, made, f);
    return made.id, Error.none;
}

// find(context, address, bytes) -> the hash cell that holds the block, or the
// empty cell where it goes.
fn ensureTraceFind(g: Generator&) -> u32, Error {
    let made, start, error = startTraceFn(g, traceKey(2), [VT_i32, VT_i32, VT_i32], [VT_i32]);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    let at = local32(g, f);
    let cell = local32(g, f);
    let number = local32(g, f);
    let entry = local32(g, f);
    lget(g, 1); lget(g, 2); op(g, OP_i32_xor); i32Const(g, 0x9e3779b1); op(g, OP_i32_mul); ltee(g, at);
    lget(g, at); i32Const(g, 15); op(g, OP_i32_shr_u); op(g, OP_i32_xor); lset(g, at);
    let done = open(g, f, OP_block);
    let again = open(g, f, OP_loop);
    traceField(g, 0, trace_hash);
    lget(g, at); traceField(g, 0, trace_hash_cap); i32Const(g, 1); op(g, OP_i32_sub); op(g, OP_i32_and);
    i32Const(g, 2); op(g, OP_i32_shl);
    op(g, OP_i32_add);
    ltee(g, cell);
    loadI32(g);
    ltee(g, number);
    op(g, OP_i32_eqz); br(g, f, OP_br_if, done);
    traceAddTo(g, number, 0xffffffff);
    traceEntryAt(g, entry, 0, trace_blocks, number, 16);
    lget(g, entry); loadI32(g); lget(g, 1); op(g, OP_i32_eq);
    lget(g, entry); loadI32(g, 4); lget(g, 2); op(g, OP_i32_eq);
    op(g, OP_i32_and); br(g, f, OP_br_if, done);
    traceAddTo(g, at, 1);
    br(g, f, OP_br, again);
    close(g, f);
    close(g, f);
    lget(g, cell);
    endTraceFn(g, made, f);
    return made.id, Error.none;
}

// grow(context) -> whether the table of blocks and its hash could double.
fn ensureTraceGrow(g: Generator&, fns: const TraceFns&) -> u32, Error {
    let made, start, error = startTraceFn(g, traceKey(3), [VT_i32], [VT_i32]);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    let cap = local32(g, f);
    let blocks = local32(g, f);
    let hash = local32(g, f);
    let index = local32(g, f);
    let entry = local32(g, f);
    traceField(g, 0, trace_blocks_cap); lset(g, cap);
    // Twice the capacity, 16 bytes a block, and 4 bytes for twice as many cells.
    lget(g, cap); i32Const(g, 32); op(g, OP_i32_mul); callf(g, fns.take); ltee(g, blocks);
    op(g, OP_i32_eqz);
    let _ = open(g, f, OP_if_);
    i32Const(g, 0); op(g, OP_return_);
    close(g, f);
    lget(g, cap); i32Const(g, 16); op(g, OP_i32_mul); callf(g, fns.take); ltee(g, hash);
    op(g, OP_i32_eqz);
    let _ = open(g, f, OP_if_);
    lget(g, blocks); lget(g, cap); i32Const(g, 32); op(g, OP_i32_mul); callf(g, fns.give);
    i32Const(g, 0); op(g, OP_return_);
    close(g, f);
    lget(g, blocks); traceField(g, 0, trace_blocks);
    lget(g, cap); i32Const(g, 16); op(g, OP_i32_mul); memoryCopyOp(g);
    lget(g, hash); i32Const(g, 0);
    lget(g, cap); i32Const(g, 16); op(g, OP_i32_mul); memoryFillOp(g);
    traceField(g, 0, trace_blocks); lget(g, cap); i32Const(g, 16); op(g, OP_i32_mul); callf(g, fns.give);
    traceField(g, 0, trace_hash); traceField(g, 0, trace_hash_cap); i32Const(g, 4); op(g, OP_i32_mul); callf(g, fns.give);
    lget(g, 0); lget(g, blocks); storeI32(g, trace_blocks);
    lget(g, 0); lget(g, hash); storeI32(g, trace_hash);
    lget(g, 0); lget(g, cap); i32Const(g, 2); op(g, OP_i32_mul); storeI32(g, trace_blocks_cap);
    lget(g, 0); lget(g, cap); i32Const(g, 4); op(g, OP_i32_mul); storeI32(g, trace_hash_cap);
    i32Const(g, 0); lset(g, index);
    let done = open(g, f, OP_block);
    let again = open(g, f, OP_loop);
    lget(g, index); traceField(g, 0, trace_blocks_len); op(g, OP_i32_ge_u); br(g, f, OP_br_if, done);
    traceEntryAt(g, entry, 0, trace_blocks, index, 16);
    traceAddTo(g, index, 1);
    lget(g, 0); lget(g, entry); loadI32(g); lget(g, entry); loadI32(g, 4); callf(g, fns.find);
    lget(g, index); storeI32(g);
    br(g, f, OP_br, again);
    close(g, f);
    close(g, f);
    i32Const(g, 1);
    endTraceFn(g, made, f);
    return made.id, Error.none;
}

// visit(context, word, bytes, type index): the word holds a block's address.
// Tracing notes a block of the loop. Moving stores its new address.
fn ensureTraceVisit(g: Generator&, fns: const TraceFns&) -> u32, Error {
    let made, start, error = startTraceFn(g, traceKey(4), [VT_i32, VT_i32, VT_i32, VT_i32], []);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    let address = local32(g, f);
    let cell = local32(g, f);
    let bucket = local32(g, f);
    let entry = local32(g, f);
    let done = open(g, f, OP_block);
    lget(g, 1); loadI32(g); ltee(g, address);
    op(g, OP_i32_eqz); br(g, f, OP_br_if, done);
    // The address has to be in a chunk of the loop.
    lget(g, address); i32Const(g, trace_bucket_shift); op(g, OP_i32_shr_u);
    traceField(g, 0, trace_dir_first); op(g, OP_i32_sub); ltee(g, bucket);
    traceField(g, 0, trace_dir_len); op(g, OP_i32_ge_u); br(g, f, OP_br_if, done);
    traceEntryAt(g, bucket, 0, trace_dir, bucket, 16);
    for part in 0..2 {
        let offset = (part * 8) as u32;
        // address - start < end - start
        lget(g, address); lget(g, bucket); loadI32(g, offset); op(g, OP_i32_sub);
        lget(g, bucket); loadI32(g, offset + 4); lget(g, bucket); loadI32(g, offset); op(g, OP_i32_sub);
        op(g, OP_i32_ge_u);
    }
    op(g, OP_i32_and); br(g, f, OP_br_if, done);
    lget(g, 0); lget(g, address); lget(g, 2); callf(g, fns.find); lset(g, cell);
    traceField(g, 0, trace_mode);
    let _ = open(g, f, OP_if_);
    lget(g, cell); loadI32(g); ltee(g, entry);
    let _ = open(g, f, OP_if_);
    traceAddTo(g, entry, 0xffffffff);
    traceEntryAt(g, entry, 0, trace_blocks, entry, 16);
    lget(g, 1); lget(g, entry); loadI32(g, 12); storeI32(g);
    close(g, f);
    op(g, OP_return_);
    close(g, f);
    lget(g, cell); loadI32(g); br(g, f, OP_br_if, done);
    traceField(g, 0, trace_blocks_len); traceField(g, 0, trace_blocks_cap); op(g, OP_i32_eq);
    let _ = open(g, f, OP_if_);
    traceField(g, 0, trace_failed); br(g, f, OP_br_if, done);
    lget(g, 0); callf(g, fns.grow); op(g, OP_i32_eqz);
    let _ = open(g, f, OP_if_);
    lget(g, 0); i32Const(g, 1); storeI32(g, trace_failed);
    op(g, OP_return_);
    close(g, f);
    lget(g, 0); lget(g, address); lget(g, 2); callf(g, fns.find); lset(g, cell);
    close(g, f);
    traceField(g, 0, trace_blocks_len); lset(g, bucket);
    traceEntryAt(g, entry, 0, trace_blocks, bucket, 16);
    lget(g, entry); lget(g, address); storeI32(g);
    lget(g, entry); lget(g, 2); storeI32(g, 4);
    lget(g, entry); lget(g, 3); storeI32(g, 8);
    traceCountUp(g, 0, trace_blocks_len);
    lget(g, cell); traceField(g, 0, trace_blocks_len); storeI32(g);
    lget(g, 2); traceAlignUp(g); traceField(g, 0, trace_live); op(g, OP_i32_add); lset(g, bucket);
    lget(g, 0); lget(g, bucket); storeI32(g, trace_live);
    close(g, f);
    endTraceFn(g, made, f);
    return made.id, Error.none;
}

// visitArray(context, word, type index, step): the words hold an array's handle.
fn ensureTraceVisitArray(g: Generator&, fns: const TraceFns&) -> u32, Error {
    let made, start, error = startTraceFn(g, traceKey(5), [VT_i32, VT_i32, VT_i32, VT_i32], []);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    let slot = local32(g, f);
    let cell = local32(g, f);
    let entry = local32(g, f);
    let owner = local32(g, f);
    let cap = local32(g, f);
    let rows = local32(g, f);
    let done = open(g, f, OP_block);
    lget(g, 1); loadI32(g); ltee(g, slot);
    traceField(g, 0, trace_owner_mark); op(g, OP_i32_sub); ltee(g, cell);
    traceField(g, 0, trace_owners_len); op(g, OP_i32_ge_u); br(g, f, OP_br_if, done);
    traceField(g, 0, trace_owners); lget(g, cell); i32Const(g, 2); op(g, OP_i32_shl); op(g, OP_i32_add); lset(g, cell);
    lget(g, cell); loadI32(g); ltee(g, entry);
    let _ = open(g, f, OP_if_);
    traceField(g, 0, trace_mode); op(g, OP_i32_eqz); br(g, f, OP_br_if, done);
    traceAddTo(g, entry, 0xffffffff);
    traceEntryAt(g, entry, 0, trace_arrays, entry, traced_bytes);
    // A handle whose array has closed stays closed.
    lget(g, 1); loadI32(g, 4); lget(g, entry); loadI32(g, traced_old); op(g, OP_i32_ne);
    let _ = open(g, f, OP_if_);
    lget(g, 1); i32Const(g, 0); storeI32(g);
    op(g, OP_return_);
    close(g, f);
    lget(g, 1); lget(g, entry); loadI32(g, traced_slot); storeI32(g);
    lget(g, 1); lget(g, entry); loadI32(g, traced_generation); storeI32(g, 4);
    op(g, OP_return_);
    close(g, f);
    traceField(g, 0, trace_mode); br(g, f, OP_br_if, done);
    lget(g, slot);
    lset(g, owner);
    let found = emitPackedSubEntryAddr(g, f, owner);
    lget(g, found); loadI32(g, rt::entry_generation);
    lget(g, 1); loadI32(g, 4); op(g, OP_i32_ne); br(g, f, OP_br_if, done);
    traceField(g, 0, trace_arrays_cap); ltee(g, cap);
    traceField(g, 0, trace_arrays_len); op(g, OP_i32_eq);
    let _ = open(g, f, OP_if_);
    traceField(g, 0, trace_failed); br(g, f, OP_br_if, done);
    lget(g, cap); i32Const(g, traced_bytes * 2); op(g, OP_i32_mul); callf(g, fns.take); ltee(g, rows);
    op(g, OP_i32_eqz);
    let _ = open(g, f, OP_if_);
    lget(g, 0); i32Const(g, 1); storeI32(g, trace_failed);
    op(g, OP_return_);
    close(g, f);
    lget(g, rows); traceField(g, 0, trace_arrays); lget(g, cap); i32Const(g, traced_bytes); op(g, OP_i32_mul); memoryCopyOp(g);
    traceField(g, 0, trace_arrays); lget(g, cap); i32Const(g, traced_bytes); op(g, OP_i32_mul); callf(g, fns.give);
    lget(g, 0); lget(g, rows); storeI32(g, trace_arrays);
    lget(g, 0); lget(g, cap); i32Const(g, 1); op(g, OP_i32_shl); storeI32(g, trace_arrays_cap);
    close(g, f);
    traceField(g, 0, trace_arrays_len); lset(g, entry);
    traceEntryAt(g, entry, 0, trace_arrays, entry, traced_bytes);
    lget(g, entry); i32Const(g, 0); i32Const(g, traced_bytes); memoryFillOp(g);
    lget(g, entry); lget(g, slot); storeI32(g, traced_slot);
    lget(g, entry); lget(g, 1); loadI32(g, 4); storeI32(g, traced_old);
    lget(g, entry); lget(g, 2); storeI32(g, traced_type);
    lget(g, entry); lget(g, 3); storeI32(g, traced_step);
    lget(g, entry); lget(g, found); loadI32(g, rt::entry_base); storeI32(g, traced_base);
    lget(g, entry); lget(g, found); loadI32(g, rt::entry_length); storeI32(g, traced_length);
    lget(g, entry); lget(g, found); loadI32(g, rt::entry_capacity); storeI32(g, traced_capacity);
    traceCountUp(g, 0, trace_arrays_len);
    lget(g, cell); traceField(g, 0, trace_arrays_len); storeI32(g);
    close(g, f);
    endTraceFn(g, made, f);
    return made.id, Error.none;
}

// finish(context): frees the tables.
fn ensureTraceFinish(g: Generator&, fns: const TraceFns&) -> u32, Error {
    let made, start, error = startTraceFn(g, traceKey(6), [VT_i32], []);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    let tables: u32[15] = [
        trace_blocks, trace_blocks_cap, 16,
        trace_hash, trace_hash_cap, 4,
        trace_arrays, trace_arrays_cap, traced_bytes,
        trace_dir, trace_dir_len, 16,
        trace_owners, trace_owners_len, 4];
    for at in 0..5 {
        traceField(g, 0, tables[at * 3]);
        traceField(g, 0, tables[at * 3 + 1]); i32Const(g, tables[at * 3 + 2]); op(g, OP_i32_mul);
        callf(g, fns.give);
    }
    lget(g, 0); i32Const(g, trace_context_bytes); callf(g, fns.give);
    endTraceFn(g, made, f);
    return made.id, Error.none;
}

// Goes through the loop's part of every stack chunk, newest first. `each` runs
// with the locals of the chunk and of the part's start and end.
struct TraceWalk { chunk: u32, start: u32, end: u32, last: u32, done: u32, again: u32 }
fn openTraceWalk(g: Generator&, f: Fn&, stack_mark: u32) -> TraceWalk {
    let rt = g.runtime_();
    var walk = TraceWalk { chunk: local32(g, f), start: local32(g, f), end: local32(g, f), last: local32(g, f), done: 0, again: 0 };
    gget(g, rt.stack_chunk); lset(g, walk.chunk);
    gget(g, rt.stack_pointer); lset(g, walk.end);
    walk.done = open(g, f, OP_block);
    walk.again = open(g, f, OP_loop);
    lget(g, walk.chunk); op(g, OP_i32_eqz); br(g, f, OP_br_if, walk.done);
    lget(g, walk.chunk); traceAddConst(g, rt::stack_header_bytes); lset(g, walk.start);
    // The mark is in this chunk: start <= mark && mark <= end.
    lget(g, stack_mark); lget(g, walk.start); op(g, OP_i32_ge_u);
    lget(g, stack_mark); lget(g, walk.end); op(g, OP_i32_le_u);
    op(g, OP_i32_and);
    ltee(g, walk.last);
    let _ = open(g, f, OP_if_);
    lget(g, stack_mark); lset(g, walk.start);
    close(g, f);
    return walk;
}
fn closeTraceWalk(g: Generator&, f: Fn&, walk: TraceWalk) {
    lget(g, walk.last); br(g, f, OP_br_if, walk.done);
    lget(g, walk.chunk); loadI32(g); ltee(g, walk.chunk);
    let _ = open(g, f, OP_if_);
    lget(g, walk.chunk); loadI32(g, 16); lset(g, walk.end);
    close(g, f);
    br(g, f, OP_br, walk.again);
    close(g, f);
    close(g, f);
}

// begin(owner mark, stack mark) -> context, or 0 when its tables don't fit.
fn ensureTraceBegin(g: Generator&, fns: const TraceFns&) -> u32, Error {
    let made, start, error = startTraceFn(g, traceKey(7), [VT_i32, VT_i32], [VT_i32]);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    let context = local32(g, f);
    let low = local32(g, f);
    let high = local32(g, f);
    let entry = local32(g, f);
    let bucket = local32(g, f);
    let used = local32(g, f);
    i32Const(g, trace_context_bytes); callf(g, fns.take); ltee(g, context);
    op(g, OP_i32_eqz);
    let _ = open(g, f, OP_if_);
    i32Const(g, 0); op(g, OP_return_);
    close(g, f);
    lget(g, context); i32Const(g, 0); i32Const(g, trace_context_bytes); memoryFillOp(g);
    i32Const(g, 0xffffffff); lset(g, low);
    i32Const(g, 0); lset(g, high);
    i32Const(g, 0); lset(g, used);
    let bounds = openTraceWalk(g, f, 1);
    lget(g, bounds.chunk); lget(g, low); lget(g, bounds.chunk); lget(g, low); op(g, OP_i32_lt_u); op(g, OP_select); lset(g, low);
    lget(g, bounds.end); lget(g, high); lget(g, bounds.end); lget(g, high); op(g, OP_i32_gt_u); op(g, OP_select); lset(g, high);
    lget(g, bounds.end); lget(g, bounds.start); op(g, OP_i32_sub); lget(g, used); op(g, OP_i32_add); lset(g, used);
    closeTraceWalk(g, f, bounds);
    lget(g, context); lget(g, used); storeI32(g, trace_used);
    lget(g, context); lget(g, 0); storeI32(g, trace_owner_mark);
    lget(g, context); lget(g, low); i32Const(g, trace_bucket_shift); op(g, OP_i32_shr_u); storeI32(g, trace_dir_first);
    lget(g, high);
    let _ = open(g, f, OP_if_);
    lget(g, context);
    lget(g, high); i32Const(g, trace_bucket_shift); op(g, OP_i32_shr_u); traceField(g, context, trace_dir_first); op(g, OP_i32_sub); traceAddConst(g, 1);
    storeI32(g, trace_dir_len);
    close(g, f);
    lget(g, context); gget(g, g.runtime_().owner_top); lget(g, 0); op(g, OP_i32_sub); storeI32(g, trace_owners_len);
    lget(g, context); i32Const(g, 64); storeI32(g, trace_blocks_cap);
    lget(g, context); i32Const(g, 128); storeI32(g, trace_hash_cap);
    lget(g, context); i32Const(g, 16); storeI32(g, trace_arrays_cap);
    let failed = open(g, f, OP_block);
    let tables: u32[15] = [
        trace_blocks, trace_blocks_cap, 16,
        trace_hash, trace_hash_cap, 4,
        trace_arrays, trace_arrays_cap, traced_bytes,
        trace_dir, trace_dir_len, 16,
        trace_owners, trace_owners_len, 4];
    for at in 0..5 {
        traceField(g, context, tables[at * 3 + 1]); i32Const(g, tables[at * 3 + 2]); op(g, OP_i32_mul); ltee(g, bucket);
        callf(g, fns.take); ltee(g, entry);
        op(g, OP_i32_eqz); br(g, f, OP_br_if, failed);
        lget(g, entry); i32Const(g, 0); lget(g, bucket); memoryFillOp(g);
        lget(g, context); lget(g, entry); storeI32(g, tables[at * 3]);
    }
    let parts = openTraceWalk(g, f, 1);
    lget(g, parts.chunk); i32Const(g, trace_bucket_shift); op(g, OP_i32_shr_u); traceField(g, context, trace_dir_first); op(g, OP_i32_sub); lset(g, bucket);
    traceEntryAt(g, entry, context, trace_dir, bucket, 16);
    lget(g, entry); lget(g, parts.start); storeI32(g);
    lget(g, entry); lget(g, parts.end); storeI32(g, 4);
    lget(g, parts.end); i32Const(g, trace_bucket_shift); op(g, OP_i32_shr_u); traceField(g, context, trace_dir_first); op(g, OP_i32_sub); lset(g, high);
    let filled = open(g, f, OP_block);
    let fill = open(g, f, OP_loop);
    lget(g, bucket); lget(g, high); op(g, OP_i32_ge_u); br(g, f, OP_br_if, filled);
    traceAddTo(g, bucket, 1);
    traceAddTo(g, entry, 16);
    lget(g, entry); lget(g, parts.start); storeI32(g, 8);
    lget(g, entry); lget(g, parts.end); storeI32(g, 12);
    br(g, f, OP_br, fill);
    close(g, f);
    close(g, f);
    closeTraceWalk(g, f, parts);
    lget(g, context); op(g, OP_return_);
    close(g, f);
    lget(g, context); callf(g, fns.finish);
    i32Const(g, 0);
    endTraceFn(g, made, f);
    return made.id, Error.none;
}

// Opens a loop over the `count` rows of a table. The index is raised first.
struct TraceRows { entry: u32, done: u32, again: u32 }
fn openTraceRows(g: Generator&, f: Fn&, context: u32, table: u32, count: u32, step: u32) -> TraceRows {
    let index = local32(g, f);
    let entry = local32(g, f);
    i32Const(g, 0); lset(g, index);
    let done = open(g, f, OP_block);
    let again = open(g, f, OP_loop);
    lget(g, index); traceField(g, context, count); op(g, OP_i32_ge_u); br(g, f, OP_br_if, done);
    traceEntryAt(g, entry, context, table, index, step);
    traceAddTo(g, index, 1);
    return TraceRows { entry: entry, done: done, again: again };
}
fn closeTraceRows(g: Generator&, f: Fn&, rows: TraceRows) {
    br(g, f, OP_br, rows.again);
    close(g, f);
    close(g, f);
}

// commit(context, owner mark, stack mark) -> whether the loop's storage was
// released around the traced blocks and arrays. If not, nothing has changed.
fn ensureTraceCommit(g: Generator&, fns: const TraceFns&) -> u32, Error {
    let made, start, error = startTraceFn(g, traceKey(8), [VT_i32, VT_i32, VT_i32], [VT_i32]);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    let rt = g.runtime_();
    let image = local32(g, f);
    let at = local32(g, f);
    let copy_ = local32(g, f);
    let bytes = local32(g, f);
    // Blocks found at one address with two sizes are copied twice.
    traceField(g, 0, trace_live); traceField(g, 0, trace_used); op(g, OP_i32_gt_u);
    let _ = open(g, f, OP_if_);
    i32Const(g, 0); op(g, OP_return_);
    close(g, f);
    let failed = open(g, f, OP_block);
    traceField(g, 0, trace_live); callf(g, fns.take); ltee(g, image);
    op(g, OP_i32_eqz); br(g, f, OP_br_if, failed);
    // Copy the arrays that live on the stack to the heap.
    let stacked = openTraceRows(g, f, 0, trace_arrays, trace_arrays_len, traced_bytes);
    lget(g, stacked.entry); loadI32(g, traced_capacity); i32Const(g, rt::flag_mask); op(g, OP_i32_and);
    i32Const(g, rt::state_stack); op(g, OP_i32_ne); br(g, f, OP_br_if, stacked.again);
    lget(g, stacked.entry); loadI32(g, traced_length); lget(g, stacked.entry); loadI32(g, traced_step); op(g, OP_i32_mul); ltee(g, bytes);
    op(g, OP_i32_eqz);
    let _ = open(g, f, OP_if_);
    lget(g, stacked.entry); i32Const(g, 16); storeI32(g, traced_base);
    lget(g, stacked.entry); i32Const(g, rt::state_stack); storeI32(g, traced_capacity);
    br(g, f, OP_br, stacked.again);
    close(g, f);
    lget(g, bytes); callf(g, fns.take); ltee(g, copy_);
    op(g, OP_i32_eqz); br(g, f, OP_br_if, failed);
    lget(g, copy_); lget(g, stacked.entry); loadI32(g, traced_base); lget(g, bytes); memoryCopyOp(g);
    lget(g, stacked.entry); lget(g, copy_); storeI32(g, traced_base);
    lget(g, stacked.entry); lget(g, bytes); storeI32(g, traced_copied);
    lget(g, bytes);
    let size = traceHeapSize(g, f);
    lget(g, stacked.entry); lget(g, size); i32Const(g, rt::state_heap); op(g, OP_i32_or); storeI32(g, traced_capacity);
    closeTraceRows(g, f, stacked);
    // Nothing can fail from here on. Heap storage only changes owner.
    let kept = openTraceRows(g, f, 0, trace_arrays, trace_arrays_len, traced_bytes);
    lget(g, kept.entry); loadI32(g, traced_copied); br(g, f, OP_br_if, kept.again);
    lget(g, kept.entry); loadI32(g, traced_slot); lset(g, bytes);
    lget(g, emitPackedSubEntryAddr(g, f, bytes)); i32Const(g, 0); storeI32(g, rt::entry_capacity);
    closeTraceRows(g, f, kept);
    lget(g, image); lset(g, at);
    let out = openTraceRows(g, f, 0, trace_blocks, trace_blocks_len, 16);
    lget(g, at); lget(g, out.entry); loadI32(g); lget(g, out.entry); loadI32(g, 4); memoryCopyOp(g);
    lget(g, out.entry); loadI32(g, 4); traceAlignUp(g); lget(g, at); op(g, OP_i32_add); lset(g, at);
    closeTraceRows(g, f, out);
    releaseTo(g, 1, 2);
    lget(g, image); lset(g, at);
    let back = openTraceRows(g, f, 0, trace_blocks, trace_blocks_len, 16);
    lget(g, back.entry); loadI32(g, 4); callf(g, rt.stack); lset(g, copy_);
    lget(g, back.entry); lget(g, copy_); storeI32(g, 12);
    lget(g, copy_); lget(g, at); lget(g, back.entry); loadI32(g, 4); memoryCopyOp(g);
    lget(g, back.entry); loadI32(g, 4); traceAlignUp(g); lget(g, at); op(g, OP_i32_add); lset(g, at);
    closeTraceRows(g, f, back);
    lget(g, image); traceField(g, 0, trace_live); callf(g, fns.give);
    let opened = openTraceRows(g, f, 0, trace_arrays, trace_arrays_len, traced_bytes);
    lget(g, opened.entry); loadI32(g, traced_base);
    lget(g, opened.entry); loadI32(g, traced_length);
    lget(g, opened.entry); loadI32(g, traced_capacity);
    callf(g, rt.open);
    lset(g, bytes); lset(g, copy_);
    lget(g, opened.entry); lget(g, copy_); storeI32(g, traced_slot);
    lget(g, opened.entry); lget(g, bytes); storeI32(g, traced_generation);
    traceField(g, 0, trace_live);
    lget(g, opened.entry); loadI32(g, traced_length); lget(g, opened.entry); loadI32(g, traced_step); op(g, OP_i32_mul); op(g, OP_i32_add);
    traceAddConst(g, 16);
    lset(g, bytes);
    lget(g, 0); lget(g, bytes); storeI32(g, trace_live);
    closeTraceRows(g, f, opened);
    lget(g, 0); i32Const(g, 1); storeI32(g, trace_mode);
    i32Const(g, 1); op(g, OP_return_);
    close(g, f);
    // Undo the copies made so far.
    let undo = openTraceRows(g, f, 0, trace_arrays, trace_arrays_len, traced_bytes);
    lget(g, undo.entry); loadI32(g, traced_copied);
    let _ = open(g, f, OP_if_);
    lget(g, undo.entry); loadI32(g, traced_base); lget(g, undo.entry); loadI32(g, traced_copied); callf(g, fns.give);
    close(g, f);
    closeTraceRows(g, f, undo);
    lget(g, image); traceField(g, 0, trace_live); callf(g, fns.give);
    i32Const(g, 0);
    endTraceFn(g, made, f);
    return made.id, Error.none;
}

// ----- the scans of one loop ----------------------------------------------

struct TraceScan { fns: TraceFns, context: u32, base: u32 }

// Visits the memory that a value of `ty` in flat form at `base + offset` holds.
recursive fn scanFlat(g: Generator&, f: Fn&, scan: const TraceScan&, tys: const TraceTys&, ty: Ty, offset: u32) -> Error {
    let holds, error = g.contentsHoldMemory(ty);
    if error != Error.none || !holds { return error; }
    let is_recursive, error = g.types.isRecursive(ty);
    if error != Error.none { return error; }
    if is_recursive { return scanPointer(g, scan, tys, ty, offset); }
    return scanContent(g, f, scan, tys, ty, offset);
}
fn scanPointer(g: Generator&, scan: const TraceScan&, tys: const TraceTys&, ty: Ty, offset: u32) -> Error {
    let bytes, error = g.types.blockBytes(ty);
    if error != Error.none || bytes == 0 { return error; }
    lget(g, scan.context);
    lget(g, scan.base); traceAddConst(g, offset);
    i32Const(g, bytes);
    i32Const(g, traceIndex(tys, ty, false));
    callf(g, scan.fns.visit);
    return Error.none;
}
recursive fn scanContent(g: Generator&, f: Fn&, scan: const TraceScan&, tys: const TraceTys&, ty: Ty, offset: u32) -> Error {
    let n = g.types.node(ty);
    if n.tag == wasmty::Tag.array {
        let step, error = stride(g, f, n.a, 0);
        if error != Error.none { return error; }
        lget(g, scan.context);
        lget(g, scan.base); traceAddConst(g, offset);
        i32Const(g, traceIndex(tys, n.a, true));
        i32Const(g, step);
        callf(g, scan.fns.visit_array);
        return Error.none;
    }
    if n.tag == wasmty::Tag.tuple || n.tag == wasmty::Tag.record {
        for index in 0..(n.b as i64) {
            let is_tuple = n.tag == wasmty::Tag.tuple;
            let item = if is_tuple { g.types.tupleItems(ty)[index] } else { g.types.recordField(ty, index).ty };
            var at: u32 = 0;
            if is_tuple {
                let start, error = g.types.tupleItemByteOffset(ty, index);
                if error != Error.none { return error; }
                at = start;
            } else {
                let start, error = g.types.recordFieldByteOffset(ty, index);
                if error != Error.none { return error; }
                at = start;
            }
            let error = scanFlat(g, f, scan, tys, item, offset + at);
            if error != Error.none { return error; }
        }
        return Error.none;
    }
    let cases, error = g.types.variants(ty);
    if error != Error.none { return error; }
    if cases.len == 1 { return scanFlat(g, f, scan, tys, g.types.variant_payloads[cases.payloads], offset); }
    let nullable, _, _, payload, error = g.types.nullableNiche(ty);
    if error != Error.none { return error; }
    if nullable { return scanPointer(g, scan, tys, payload, offset); }
    let _, payload_at, error = g.types.sumTagInfo(ty);
    if error != Error.none { return error; }
    let tag = local32(g, f);
    lget(g, scan.base);
    let loaded = emitTagLoad(g, ty, offset);
    if loaded != Error.none { return loaded; }
    lset(g, tag);
    for at in 0..(cases.len as i64) {
        let payload = g.types.variant_payloads[cases.payloads + at];
        let outlined, error = g.types.variantOutlined(ty, at);
        if error != Error.none { return error; }
        let holds, error = g.contentsHoldMemory(payload);
        if error != Error.none { return error; }
        if !outlined && !holds { continue; }
        lget(g, tag); i32Const(g, g.types.variant_tags[cases.tags + at]); op(g, OP_i32_eq);
        let _ = open(g, f, OP_if_);
        let error = if outlined { scanPointer(g, scan, tys, payload, offset + payload_at) } else { scanFlat(g, f, scan, tys, payload, offset + payload_at) };
        if error != Error.none { return error; }
        close(g, f);
    }
    return Error.none;
}

// scan(context, type index, address). Index `tys.len` is the loop's carries.
fn ensureTraceScan(g: Generator&, fns: const TraceFns&, root: Ty, tys: const TraceTys&) -> u32, Error {
    let made, start, error = startTraceFn(g, emit::key64(root, 210), [VT_i32, VT_i32, VT_i32], []);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    let scan = TraceScan { fns: fns, context: 0, base: 2 };
    for at in 0..tys.len + 1 {
        lget(g, 1); i32Const(g, at as u32); op(g, OP_i32_eq);
        let _ = open(g, f, OP_if_);
        var error = Error.none;
        if at == tys.len { error = scanContent(g, f, scan, tys, root, 0); }
        else if tys.items[at].element { error = scanFlat(g, f, scan, tys, tys.items[at].ty, 0); }
        else { error = scanContent(g, f, scan, tys, tys.items[at].ty, 0); }
        if error != Error.none { return 0, error; }
        op(g, OP_return_);
        close(g, f);
    }
    endTraceFn(g, made, f);
    return made.id, Error.none;
}

// Scans the elements of the array in `entry`, if they hold memory.
fn scanTracedArray(g: Generator&, f: Fn&, context: u32, entry: u32, scan: u32) {
    let index = local32(g, f);
    let ty = local32(g, f);
    let base = local32(g, f);
    let step = local32(g, f);
    let length = local32(g, f);
    lget(g, entry); loadI32(g, traced_type); ltee(g, ty);
    i32Const(g, 0xffffffff); op(g, OP_i32_ne);
    let _ = open(g, f, OP_if_);
    // A visit may move the table that holds `entry`.
    lget(g, entry); loadI32(g, traced_base); lset(g, base);
    lget(g, entry); loadI32(g, traced_step); lset(g, step);
    lget(g, entry); loadI32(g, traced_length); lset(g, length);
    i32Const(g, 0); lset(g, index);
    let done = open(g, f, OP_block);
    let again = open(g, f, OP_loop);
    lget(g, index); lget(g, length); op(g, OP_i32_ge_u); br(g, f, OP_br_if, done);
    lget(g, context); lget(g, ty); lget(g, base); callf(g, scan);
    lget(g, base); lget(g, step); op(g, OP_i32_add); lset(g, base);
    traceAddTo(g, index, 1);
    br(g, f, OP_br, again);
    close(g, f);
    close(g, f);
    close(g, f);
}

// evacuate(carries, owner mark, stack mark) -> how much the loop may add before
// the next call. `carries` holds them in flat form, and gets the new addresses.
fn ensureTraceEvacuate(g: Generator&, root: Ty) -> u32, Error {
    let existing, found = g.s.seq_helpers.get(emit::key64(root, 211));
    if found { return existing, Error.none; }
    var tys = TraceTys {};
    let ok, error = traceableContent(g, root, tys);
    if error != Error.none { return 0, error; }
    let all, error = completeTraceTys(g, tys);
    if error != Error.none { return 0, error; }
    if !ok || !all { return 0, Error.unsupported; }
    let fns, error = ensureTraceFns(g);
    if error != Error.none { return 0, error; }
    let scan, error = ensureTraceScan(g, fns, root, tys);
    if error != Error.none { return 0, error; }
    let made, start, error = startTraceFn(g, emit::key64(root, 211), [VT_i32, VT_i32, VT_i32], [VT_i32]);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    let context = local32(g, f);
    let limit = local32(g, f);
    let next_block = local32(g, f);
    let next_array = local32(g, f);
    let entry = local32(g, f);
    i32Const(g, 1048576); lset(g, limit);
    i32Const(g, 0); lset(g, next_block);
    i32Const(g, 0); lset(g, next_array);
    lget(g, 1); lget(g, 2); callf(g, fns.begin); ltee(g, context);
    let _ = open(g, f, OP_if_);
    lget(g, context); i32Const(g, tys.len as u32); lget(g, 0); callf(g, scan);
    let traced = open(g, f, OP_block);
    let again = open(g, f, OP_loop);
    traceField(g, context, trace_failed); br(g, f, OP_br_if, traced);
    lget(g, next_block); traceField(g, context, trace_blocks_len); op(g, OP_i32_lt_u);
    let _ = open(g, f, OP_if_);
    traceEntryAt(g, entry, context, trace_blocks, next_block, 16);
    traceAddTo(g, next_block, 1);
    lget(g, context); lget(g, entry); loadI32(g, 8); lget(g, entry); loadI32(g); callf(g, scan);
    br(g, f, OP_br, again);
    close(g, f);
    lget(g, next_array); traceField(g, context, trace_arrays_len); op(g, OP_i32_lt_u);
    let _ = open(g, f, OP_if_);
    traceEntryAt(g, entry, context, trace_arrays, next_array, traced_bytes);
    traceAddTo(g, next_array, 1);
    scanTracedArray(g, f, context, entry, scan);
    br(g, f, OP_br, again);
    close(g, f);
    close(g, f);
    close(g, f);
    traceField(g, context, trace_failed); op(g, OP_i32_eqz);
    let _ = open(g, f, OP_if_);
    lget(g, context); lget(g, 1); lget(g, 2); callf(g, fns.commit);
    let _ = open(g, f, OP_if_);
    lget(g, context); i32Const(g, tys.len as u32); lget(g, 0); callf(g, scan);
    let blocks = openTraceRows(g, f, context, trace_blocks, trace_blocks_len, 16);
    lget(g, context); lget(g, blocks.entry); loadI32(g, 8); lget(g, blocks.entry); loadI32(g, 12); callf(g, scan);
    closeTraceRows(g, f, blocks);
    let arrays = openTraceRows(g, f, context, trace_arrays, trace_arrays_len, traced_bytes);
    scanTracedArray(g, f, context, arrays.entry, scan);
    closeTraceRows(g, f, arrays);
    close(g, f);
    close(g, f);
    // Twice what is live, so that the copies cost no more than the loop's own work.
    traceField(g, context, trace_live); i32Const(g, 1); op(g, OP_i32_shl); ltee(g, limit);
    i32Const(g, trace_bytes);
    lget(g, limit); i32Const(g, trace_bytes); op(g, OP_i32_gt_u); op(g, OP_select); lset(g, limit);
    lget(g, context); callf(g, fns.finish);
    close(g, f);
    lget(g, limit);
    endTraceFn(g, made, f);
    return made.id, Error.none;
}

// ----- the loop's side -----------------------------------------------------

// Pushes the bytes and owner entries in use.
fn traceInUse(g: Generator&) {
    let rt = g.runtime_();
    gget(g, rt.stack_live_bytes);
    gget(g, rt.heap_live_bytes);
    op(g, OP_i32_add);
    gget(g, rt.owner_top);
    i32Const(g, 4);
    op(g, OP_i32_shl);
    op(g, OP_i32_add);
}

// Whether a loop whose storage can't be released pass by pass can trace its
// carries instead. `root` is a tuple of the ones that hold memory.
fn planTrace(g: Generator&, f: Fn&, iteration: Vals, count: i64, boxed_carries: bool) -> emit::Trace, Error {
    let none = emit::Trace {};
    let layout = g.runtime_().layout;
    if mayFork(g, f) || layout.stack_end - layout.stack_base < 2 * 32800 { return none, Error.none; }
    if f.worker_spec >= 0 { return none, Error.none; }
    var items: Ty[16] = [0; 16];
    var places: u32[16] = [0; 16];
    var len: i64 = 0;
    var tys = TraceTys {};
    for at in 0..count {
        let value = g.s.vals[iteration.start + at];
        if value.ty == wasmty::never { return none, Error.none; }
        let holds, error = g.contentsHoldMemory(value.ty);
        if error != Error.none { return none, error; }
        if !holds { continue; }
        if len == items.len || isShadowVal(g, value) { return none, Error.none; }
        let ok, error = traceableAt(g, value.ty, tys);
        if error != Error.none || !ok { return none, error; }
        items[len] = value.ty;
        places[len] = at as u32;
        len += 1;
    }
    if len == 0 { return none, Error.none; }
    let ok, error = completeTraceTys(g, tys);
    if error != Error.none || !ok { return none, error; }
    let start = g.s.words.len as u32;
    for at in 0..len { g.s.words.push(items[at]); g.s.words.push(places[at]); }
    return emit::Trace {
        possible: true,
        owner: local32(g, f),
        stack: local32(g, f),
        low: local32(g, f),
        base: local32(g, f),
        limit: local32(g, f),
        fence: if boxed_carries { local32(g, f) } else { 0xffffffff },
        carries: Words { start, len as u32 },
        ..
    }, Error.none;
}

// Runs before the loop.
fn startTrace(g: Generator&, out: u8[>..<]&, plan: emit::Trace) {
    let rt = g.runtime_();
    if plan.fence != 0xffffffff {
        for value in [16, 0, rt::state_stack] { out.push(OP_i32_const); wasm::sleb(out, value as! i32); }
        out.push(OP_call); wasm::uleb(out, rt.open);
        out.push(OP_drop);
        out.push(OP_local_set); wasm::uleb(out, plan.fence);
    }
    markInto(g, out, plan.owner, plan.stack);
    out.push(OP_i32_const); wasm::sleb(out, -1);
    out.push(OP_local_set); wasm::uleb(out, plan.low);
    out.push(OP_i32_const); wasm::sleb(out, trace_bytes as i64);
    out.push(OP_local_set); wasm::uleb(out, plan.limit);
    out.push(OP_global_get); wasm::uleb(out, rt.stack_live_bytes);
    out.push(OP_global_get); wasm::uleb(out, rt.heap_live_bytes);
    out.push(OP_i32_add);
    out.push(OP_global_get); wasm::uleb(out, rt.owner_top);
    out.push(OP_i32_const); wasm::sleb(out, 4);
    out.push(OP_i32_shl);
    out.push(OP_i32_add);
    out.push(OP_local_set); wasm::uleb(out, plan.base);
}

// Records a write of memory into `container`, a block from before the pass.
// Nothing newer may be released, except that a loop can still trace its carries
// when one of them is the block.
fn noteBlockWrite(g: Generator&, f: Fn&, container: u32, id: u32) -> Error {
    let escape = g.runtime_().escape_min_slot;
    var at = g.s.labels.len;
    while at > f.labels_base {
        at -= 1;
        let label = g.s.labels[at];
        if label.kind != emit::LabelKind.loop_ || !label.trace.possible || label.trace.fence == 0xffffffff { continue; }
        let fence = label.trace.fence;
        i32Const(g, 0);
        for index in 0..(label.slots.len as i64) {
            if g.s.words[label.slots.start + index] == 0 { continue; }
            let carry = g.s.vals[label.iteration.start + index];
            let bytes, error = blockBytes(g, f, carry.ty, id);
            if error != Error.none { return error; }
            lget(g, container); lget(g, w(g, carry, 0)); op(g, OP_i32_sub);
            i32Const(g, bytes); op(g, OP_i32_lt_u);
            op(g, OP_i32_or);
        }
        let own = open(g, f, OP_if_);
        // The fence is older than anything the pass opened or stored.
        lget(g, fence);
        gget(g, escape);
        lget(g, fence);
        gget(g, escape);
        op(g, OP_i32_lt_u);
        op(g, OP_select);
        gset(g, escape);
        op(g, OP_else_);
        i32Const(g, 0);
        gset(g, escape);
        close(g, f);
        g.s.labels[at].trace.marked = true;
        return Error.none;
    }
    i32Const(g, 0);
    gset(g, escape);
    return Error.none;
}

// Runs at a backedge, after the carries have their new values.
fn traceCarries(g: Generator&, f: Fn&, at: i64, id: u32) -> Error {
    let plan = g.s.labels[at].trace;
    // A map that overwrites its carry keeps an address in a local.
    if !plan.possible || (f.spark_buffer.base != 0 && f.spark_buffer.serial == f.serial) { return Error.none; }
    g.s.labels[at].trace.used = true;
    if g.s.parallel_readonly { g.s.parallel_aborted = true; return Error.unsupported; }
    var items: Ty[16] = [0; 16];
    let len = plan.carries.len as i64;
    for index in 0..len { items[index] = g.s.words[plan.carries.start + index * 2]; }
    let root, error = g.types.intern(wasmty::Tag.tuple, items[..len]);
    if error != Error.none { return error; }
    let evacuate, error = ensureTraceEvacuate(g, root);
    if error != Error.none { return error; }
    let fns, error = ensureTraceFns(g);
    if error != Error.none { return error; }
    let root_bytes, error = g.types.flatBytes(root);
    if error != Error.none { return error; }
    traceInUse(g); lget(g, plan.base); op(g, OP_i32_sub);
    lget(g, plan.limit); op(g, OP_i32_ge_s);
    let _ = open(g, f, OP_if_);
    // A block that older storage points to has to stay where it is.
    lget(g, plan.low); lget(g, if plan.fence != 0xffffffff { plan.fence } else { plan.owner }); op(g, OP_i32_ge_u);
    let _ = open(g, f, OP_if_);
    let buffer = local32(g, f);
    i32Const(g, root_bytes); callf(g, fns.take); ltee(g, buffer);
    let _ = open(g, f, OP_if_);
    let iteration = g.s.labels[at].iteration;
    for index in 0..len {
        let value = g.s.vals[iteration.start + (g.s.words[plan.carries.start + index * 2 + 1] as i64)];
        let offset, error = g.types.tupleItemByteOffset(root, index);
        if error != Error.none { return error; }
        let written = writeFlat(g, f, buffer, offset, value, id);
        if written != Error.none { return written; }
    }
    lget(g, buffer); lget(g, plan.owner); lget(g, plan.stack); callf(g, evacuate); lset(g, plan.limit);
    for index in 0..len {
        let value = g.s.vals[iteration.start + (g.s.words[plan.carries.start + index * 2 + 1] as i64)];
        let offset, error = g.types.tupleItemByteOffset(root, index);
        if error != Error.none { return error; }
        let copied, error = copiedBox(g, f, value.ty, id);
        if error != Error.none { return error; }
        if copied {
            let bytes, error = blockBytes(g, f, value.ty, id);
            if error != Error.none { return error; }
            lget(g, w(g, value, 0));
            lget(g, buffer); traceAddConst(g, offset);
            i32Const(g, bytes);
            memoryCopyOp(g);
            continue;
        }
        let loaded, error = loadAt(g, f, buffer, offset, value.ty, id);
        if error != Error.none { return error; }
        for word in 0..(value.len as i64) { lget(g, w(g, loaded, word)); lset(g, w(g, value, word)); }
    }
    lget(g, buffer); i32Const(g, root_bytes); callf(g, fns.give);
    close(g, f);
    close(g, f);
    traceInUse(g); lset(g, plan.base);
    close(g, f);
    return Error.none;
}
