// Frees what a loop no longer needs when its carries hold recursive data.
//
// Such carries point to immutable blocks on the stack, and every pass adds
// new ones, so the storage of a pass can't simply be released. Once enough has
// piled up, a backedge traces the carries, copies the blocks they still reach
// aside, releases everything the loop allocated and puts the copies back. A
// block with a chunk of its own stays in place, and only its chunk is linked
// again. The rest never takes more chunks than before, so the stack can't grow.
//
// The tables and the copies lie past the end of the arena and are gone when the
// trace ends, so a program has as much memory as without it. Tracing changes
// nothing, so it can give up at any time before the release. Blocks are found
// by address and size, which keeps shared blocks shared. No helper recurses.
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
let trace_top: u32 = 72;         // end of the tables and copies
let trace_room: u32 = 76;        // left in the mark's chunk after a release
let trace_chunks: u32 = 80;      // standard chunks that a release frees
let trace_home: u32 = 84;        // the mark's chunk
let trace_order: u32 = 88;       // {entry address + 1 for arrays, place} of what is copied
let trace_order_len: u32 = 92;
let trace_context_bytes: u32 = 128;

let traced_slot: u32 = 0;
let traced_generation: u32 = 4;
let traced_type: u32 = 8;
let traced_step: u32 = 12;
let traced_base: u32 = 16;
let traced_length: u32 = 20;
let traced_capacity: u32 = 24;
let traced_old: u32 = 28;        // generation of the handles to patch
let traced_bytes: u32 = 32;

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
fn loadI64(g: Generator&, offset: u32 = 0) { memOp(g, OP_i64_load, 3, offset); }
fn storeI64(g: Generator&) { memOp(g, OP_i64_store, 3, 0); }
fn traceAlignUp(g: Generator&) { traceAddConst(g, 15); i32Const(g, 0xfffffff0); op(g, OP_i32_and); }
// ----- helpers that all loops share ---------------------------------------

struct TraceFns {
    reach: u32 = 0,
    enter: u32 = 0,
    take: u32 = 0,
    find: u32 = 0,
    grow: u32 = 0,
    visit: u32 = 0,
    visit_array: u32 = 0,
    begin: u32 = 0,
    sort: u32 = 0,
    unlink: u32 = 0,
    link: u32 = 0,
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
    for ty in parameters { let _ = local(g, f, ty); }
    f.parameter_words = parameters.len as u32;
    return TraceFn { id: id, mark: mark, .. }, f, Error.none;
}
fn endTraceFn(g: Generator&, made: TraceFn, f: const Fn&) {
    op(g, OP_end);
    finishWith(g, made.id, f, false, 0, 0, 0);
    rewindSeqScratch(g.s, made.mark);
}
fn traceKey(which: u32) -> u64 { return emit::key64(0xffffffff, 200 + which); }
fn traceFnAt(g: const Generator&, which: u32) -> u32 {
    let function, _ = g.s.seq_helpers.get(traceKey(which));
    return function;
}

fn ensureTraceFns(g: Generator&) -> TraceFns, Error {
    var fns = TraceFns {};
    // The last one is there once all of them are. Asking for each again would
    // set up a large `Fn` every time.
    let commit, complete = g.s.seq_helpers.get(traceKey(8));
    if complete {
        fns.commit = commit;
        fns.reach = traceFnAt(g, 0);
        fns.enter = traceFnAt(g, 1);
        fns.take = traceFnAt(g, 2);
        fns.grow = traceFnAt(g, 3);
        fns.visit = traceFnAt(g, 4);
        fns.visit_array = traceFnAt(g, 5);
        fns.sort = traceFnAt(g, 6);
        fns.begin = traceFnAt(g, 7);
        fns.find = traceFnAt(g, 9);
        fns.unlink = traceFnAt(g, 10);
        fns.link = traceFnAt(g, 11);
        return fns, Error.none;
    }
    let reach, error = ensureTraceReach(g);
    if error != Error.none { return fns, error; }
    fns.reach = reach;
    let enter, error = ensureTraceEnter(g, fns);
    if error != Error.none { return fns, error; }
    fns.enter = enter;
    let take, error = ensureTraceTake(g, fns);
    if error != Error.none { return fns, error; }
    fns.take = take;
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
    let sort, error = ensureTraceSort(g);
    if error != Error.none { return fns, error; }
    fns.sort = sort;
    let unlink, error = ensureTraceUnlink(g);
    if error != Error.none { return fns, error; }
    fns.unlink = unlink;
    let link, error = ensureTraceLink(g);
    if error != Error.none { return fns, error; }
    fns.link = link;
    let begin, error = ensureTraceBegin(g, fns);
    if error != Error.none { return fns, error; }
    fns.begin = begin;
    let commit, error = ensureTraceCommit(g, fns);
    if error != Error.none { return fns, error; }
    fns.commit = commit;
    return fns, Error.none;
}

// reach(end) -> whether linear memory goes that far, or could grow to.
fn ensureTraceReach(g: Generator&) -> u32, Error {
    let made, start, error = startTraceFn(g, traceKey(0), [VT_i64], [VT_i32]);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    let rt = g.runtime_();
    let pages = local32(g, f);
    lget(g, 0);
    if rt.parallel {
        // A worker's memory ends where the next worker's begins.
        gget(g, rt.arena_end); op(g, OP_i64_extend_i32_u); i64Const(g, 65536); op(g, OP_i64_sub);
    } else {
        i64Const(g, rt.layout.total as! i64 - 65536);
    }
    op(g, OP_i64_gt_s);
    let _ = open(g, f, OP_if_);
    i32Const(g, 0); op(g, OP_return_);
    close(g, f);
    lget(g, 0); op(g, OP_i32_wrap_i64); gget(g, rt.page_top); op(g, OP_i32_gt_u);
    let _ = open(g, f, OP_if_);
    lget(g, 0); op(g, OP_i32_wrap_i64); gget(g, rt.page_top); op(g, OP_i32_sub);
    traceAddConst(g, 65535); i32Const(g, 16); op(g, OP_i32_shr_u); ltee(g, pages);
    op(g, wasm::OP_memory_grow); op(g, 0);
    i32Const(g, 0xffffffff); op(g, OP_i32_eq);
    let _ = open(g, f, OP_if_);
    i32Const(g, 0); op(g, OP_return_);
    close(g, f);
    gget(g, rt.page_top); lget(g, pages); i32Const(g, 16); op(g, OP_i32_shl); op(g, OP_i32_add); gset(g, rt.page_top);
    close(g, f);
    i32Const(g, 1);
    endTraceFn(g, made, f);
    return made.id, Error.none;
}

// enter(bytes) -> a context with room for the carries behind it, or 0. Nothing
// else may take memory from the arena until the trace ends.
fn ensureTraceEnter(g: Generator&, fns: const TraceFns&) -> u32, Error {
    let made, start, error = startTraceFn(g, traceKey(1), [VT_i32], [VT_i32]);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    let context = local32(g, f);
    let rt = g.runtime_();
    gget(g, rt.arena_top); traceAlignUp(g); lset(g, context);
    if rt.answer != 0 {
        // What the trace leaves behind is not zero, see `emitAnswerBlock`.
        lget(g, context); gget(g, rt.answer_clean_end);
        lget(g, context); gget(g, rt.answer_clean_end); op(g, OP_i32_lt_u); op(g, OP_select);
        gset(g, rt.answer_clean_end);
    }
    lget(g, context); op(g, OP_i64_extend_i32_u);
    lget(g, 0); traceAddConst(g, trace_context_bytes); traceAlignUp(g); ltee(g, 0); op(g, OP_i64_extend_i32_u);
    op(g, OP_i64_add); callf(g, fns.reach); op(g, OP_i32_eqz);
    let _ = open(g, f, OP_if_);
    i32Const(g, 0); op(g, OP_return_);
    close(g, f);
    lget(g, context); i32Const(g, 0); i32Const(g, trace_context_bytes); memoryFillOp(g);
    lget(g, context); lget(g, context); lget(g, 0); op(g, OP_i32_add); storeI32(g, trace_top);
    lget(g, context);
    endTraceFn(g, made, f);
    return made.id, Error.none;
}

// take(context, bytes) -> address of that much scratch memory, or 0.
fn ensureTraceTake(g: Generator&, fns: const TraceFns&) -> u32, Error {
    let made, start, error = startTraceFn(g, traceKey(2), [VT_i32, VT_i32], [VT_i32]);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    let address = local32(g, f);
    traceField(g, 0, trace_top); ltee(g, address); op(g, OP_i64_extend_i32_u);
    lget(g, 1); op(g, OP_i64_extend_i32_u); op(g, OP_i64_add);
    i64Const(g, 15); op(g, OP_i64_add);
    callf(g, fns.reach); op(g, OP_i32_eqz);
    let _ = open(g, f, OP_if_);
    i32Const(g, 0); op(g, OP_return_);
    close(g, f);
    lget(g, 0); lget(g, address); lget(g, 1); op(g, OP_i32_add); traceAlignUp(g); storeI32(g, trace_top);
    lget(g, address);
    endTraceFn(g, made, f);
    return made.id, Error.none;
}

// find(context, address, bytes) -> the hash cell that holds the block, or the
// empty cell where it goes.
fn ensureTraceFind(g: Generator&) -> u32, Error {
    let made, start, error = startTraceFn(g, traceKey(9), [VT_i32, VT_i32, VT_i32], [VT_i32]);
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
    lget(g, 0); lget(g, cap); i32Const(g, 32); op(g, OP_i32_mul); callf(g, fns.take); ltee(g, blocks);
    op(g, OP_i32_eqz);
    let _ = open(g, f, OP_if_);
    i32Const(g, 0); op(g, OP_return_);
    close(g, f);
    lget(g, 0); lget(g, cap); i32Const(g, 16); op(g, OP_i32_mul); callf(g, fns.take); ltee(g, hash);
    op(g, OP_i32_eqz);
    let _ = open(g, f, OP_if_);
    i32Const(g, 0); op(g, OP_return_);
    close(g, f);
    lget(g, blocks); traceField(g, 0, trace_blocks);
    lget(g, cap); i32Const(g, 16); op(g, OP_i32_mul); memoryCopyOp(g);
    lget(g, hash); i32Const(g, 0);
    lget(g, cap); i32Const(g, 16); op(g, OP_i32_mul); memoryFillOp(g);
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
    traceField(g, 0, trace_owner_mark); op(g, OP_i32_sub); i32Const(g, rt::entry_bytes); op(g, OP_i32_div_u); ltee(g, cell);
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
    if wasm::trustOwners() {
        lget(g, found); loadI32(g, rt::entry_capacity);
        op(g, OP_i32_eqz); br(g, f, OP_br_if, done);
    } else {
        lget(g, found); loadI32(g, rt::entry_generation);
        lget(g, 1); loadI32(g, 4); op(g, OP_i32_ne); br(g, f, OP_br_if, done);
    }
    traceField(g, 0, trace_arrays_cap); ltee(g, cap);
    traceField(g, 0, trace_arrays_len); op(g, OP_i32_eq);
    let _ = open(g, f, OP_if_);
    traceField(g, 0, trace_failed); br(g, f, OP_br_if, done);
    lget(g, 0); lget(g, cap); i32Const(g, traced_bytes * 2); op(g, OP_i32_mul); callf(g, fns.take); ltee(g, rows);
    op(g, OP_i32_eqz);
    let _ = open(g, f, OP_if_);
    lget(g, 0); i32Const(g, 1); storeI32(g, trace_failed);
    op(g, OP_return_);
    close(g, f);
    lget(g, rows); traceField(g, 0, trace_arrays); lget(g, cap); i32Const(g, traced_bytes); op(g, OP_i32_mul); memoryCopyOp(g);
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

// begin(context, owner mark, stack mark) -> whether the tables fit.
fn ensureTraceBegin(g: Generator&, fns: const TraceFns&) -> u32, Error {
    let made, start, error = startTraceFn(g, traceKey(7), [VT_i32, VT_i32, VT_i32], [VT_i32]);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    let low = local32(g, f);
    let high = local32(g, f);
    let entry = local32(g, f);
    let bucket = local32(g, f);
    let used = local32(g, f);
    i32Const(g, 0xffffffff); lset(g, low);
    i32Const(g, 0); lset(g, high);
    i32Const(g, 0); lset(g, used);
    let bounds = openTraceWalk(g, f, 2);
    lget(g, bounds.chunk); lget(g, low); lget(g, bounds.chunk); lget(g, low); op(g, OP_i32_lt_u); op(g, OP_select); lset(g, low);
    lget(g, bounds.end); lget(g, high); lget(g, bounds.end); lget(g, high); op(g, OP_i32_gt_u); op(g, OP_select); lset(g, high);
    lget(g, bounds.end); lget(g, bounds.start); op(g, OP_i32_sub); lget(g, used); op(g, OP_i32_add); lset(g, used);
    lget(g, bounds.last);
    let _ = open(g, f, OP_if_);
    lget(g, 0); lget(g, bounds.chunk); loadI32(g, 8); lget(g, 2); op(g, OP_i32_sub); storeI32(g, trace_room);
    lget(g, 0); lget(g, bounds.chunk); storeI32(g, trace_home);
    op(g, OP_else_);
    lget(g, bounds.chunk); loadI32(g, 12); i32Const(g, rt::stack_chunk_std); op(g, OP_i32_eq);
    let _ = open(g, f, OP_if_);
    traceCountUp(g, 0, trace_chunks);
    close(g, f);
    close(g, f);
    closeTraceWalk(g, f, bounds);
    lget(g, 0); lget(g, used); storeI32(g, trace_used);
    lget(g, 0); lget(g, 1); storeI32(g, trace_owner_mark);
    lget(g, 0); lget(g, low); i32Const(g, trace_bucket_shift); op(g, OP_i32_shr_u); storeI32(g, trace_dir_first);
    lget(g, high);
    let _ = open(g, f, OP_if_);
    lget(g, 0);
    lget(g, high); i32Const(g, trace_bucket_shift); op(g, OP_i32_shr_u); traceField(g, 0, trace_dir_first); op(g, OP_i32_sub); traceAddConst(g, 1);
    storeI32(g, trace_dir_len);
    close(g, f);
    lget(g, 0); gget(g, g.runtime_().owner_top); lget(g, 1); op(g, OP_i32_sub); i32Const(g, rt::entry_bytes); op(g, OP_i32_div_u); storeI32(g, trace_owners_len);
    lget(g, 0); i32Const(g, 64); storeI32(g, trace_blocks_cap);
    lget(g, 0); i32Const(g, 128); storeI32(g, trace_hash_cap);
    lget(g, 0); i32Const(g, 16); storeI32(g, trace_arrays_cap);
    // A table, its capacity, the bytes of an entry and whether it starts at zero.
    let tables: u32[20] = [
        trace_blocks, trace_blocks_cap, 16, 0,
        trace_hash, trace_hash_cap, 4, 1,
        trace_arrays, trace_arrays_cap, traced_bytes, 0,
        trace_dir, trace_dir_len, 16, 1,
        trace_owners, trace_owners_len, 4, 1];
    for at in 0..5 {
        traceField(g, 0, tables[at * 4 + 1]); i32Const(g, tables[at * 4 + 2]); op(g, OP_i32_mul); lset(g, bucket);
        lget(g, 0); lget(g, bucket); callf(g, fns.take); ltee(g, entry);
        op(g, OP_i32_eqz);
        let _ = open(g, f, OP_if_);
        i32Const(g, 0); op(g, OP_return_);
        close(g, f);
        if tables[at * 4 + 3] != 0 { lget(g, entry); i32Const(g, 0); lget(g, bucket); memoryFillOp(g); }
        lget(g, 0); lget(g, entry); storeI32(g, tables[at * 4]);
    }
    let parts = openTraceWalk(g, f, 2);
    lget(g, parts.chunk); i32Const(g, trace_bucket_shift); op(g, OP_i32_shr_u); traceField(g, 0, trace_dir_first); op(g, OP_i32_sub); lset(g, bucket);
    traceEntryAt(g, entry, 0, trace_dir, bucket, 16);
    lget(g, entry); lget(g, parts.start); storeI32(g);
    lget(g, entry); lget(g, parts.end); storeI32(g, 4);
    lget(g, parts.end); i32Const(g, trace_bucket_shift); op(g, OP_i32_shr_u); traceField(g, 0, trace_dir_first); op(g, OP_i32_sub); lset(g, high);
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
    i32Const(g, 1);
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

// Pushes whether the array in `entry` has its elements on the stack.
fn tracedOnStack(g: Generator&, entry: u32) {
    lget(g, entry); loadI32(g, traced_capacity); i32Const(g, rt::flag_mask); op(g, OP_i32_and);
    i32Const(g, rt::state_stack); op(g, OP_i32_eq);
}
fn tracedLengthBytes(g: Generator&, entry: u32) {
    lget(g, entry); loadI32(g, traced_length); lget(g, entry); loadI32(g, traced_step); op(g, OP_i32_mul);
}
fn tracedCapacity(g: Generator&, entry: u32) {
    lget(g, entry); loadI32(g, traced_capacity); i32Const(g, rt::capacity_mask); op(g, OP_i32_and);
}

// sort(address, count): sorts 64-bit words in place, on the heap plan.
fn ensureTraceSort(g: Generator&) -> u32, Error {
    let made, start, error = startTraceFn(g, traceKey(6), [VT_i32, VT_i32], []);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    let first = local32(g, f);
    let root = local32(g, f);
    let child = local32(g, f);
    let value = local(g, f, VT_i64);
    lget(g, 1); i32Const(g, 1); op(g, OP_i32_shr_u); lset(g, first);
    let again = open(g, f, OP_loop);
    lget(g, first);
    let _ = open(g, f, OP_if_);
    traceAddTo(g, first, 0xffffffff);
    traceWordAt(g, first); loadI64(g); lset(g, value);
    op(g, OP_else_);
    traceAddTo(g, 1, 0xffffffff);
    lget(g, 1); i32Const(g, 0); op(g, OP_i32_le_s);
    let _ = open(g, f, OP_if_);
    op(g, OP_return_);
    close(g, f);
    traceWordAt(g, 1); loadI64(g); lset(g, value);
    traceWordAt(g, 1); lget(g, 0); loadI64(g); storeI64(g);
    close(g, f);
    lget(g, first); lset(g, root);
    let settled = open(g, f, OP_block);
    let sift = open(g, f, OP_loop);
    lget(g, root); i32Const(g, 1); op(g, OP_i32_shl); traceAddConst(g, 1); ltee(g, child);
    lget(g, 1); op(g, OP_i32_ge_u); br(g, f, OP_br_if, settled);
    lget(g, child); traceAddConst(g, 1); lget(g, 1); op(g, OP_i32_lt_u);
    let _ = open(g, f, OP_if_);
    lget(g, child);
    traceWordAt(g, child); loadI64(g); traceWordAt(g, child); loadI64(g, 8); op(g, OP_i64_lt_u);
    op(g, OP_i32_add); lset(g, child);
    close(g, f);
    traceWordAt(g, child); loadI64(g); lget(g, value); op(g, OP_i64_le_u); br(g, f, OP_br_if, settled);
    traceWordAt(g, root); traceWordAt(g, child); loadI64(g); storeI64(g);
    lget(g, child); lset(g, root);
    br(g, f, OP_br, sift);
    close(g, f);
    close(g, f);
    traceWordAt(g, root); lget(g, value); storeI64(g);
    br(g, f, OP_br, again);
    close(g, f);
    endTraceFn(g, made, f);
    return made.id, Error.none;
}
// The address of 64-bit word `index` after the first parameter.
fn traceWordAt(g: Generator&, index: u32) {
    lget(g, 0); lget(g, index); i32Const(g, 3); op(g, OP_i32_shl); op(g, OP_i32_add);
}

// A chunk that is out of the stack for a while has an odd capacity.
// unlink(address, bytes): takes the chunk that starts with the block out.
fn ensureTraceUnlink(g: Generator&) -> u32, Error {
    let made, start, error = startTraceFn(g, traceKey(10), [VT_i32, VT_i32], []);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    let rt = g.runtime_();
    let chunk = local32(g, f);
    let older = local32(g, f);
    let newer = local32(g, f);
    lget(g, 0); i32Const(g, rt::stack_header_bytes); op(g, OP_i32_sub); lset(g, chunk);
    lget(g, 0); lget(g, 1); op(g, OP_i32_add); traceAlignUp(g); lset(g, 1);
    lget(g, chunk); loadI32(g, 12); i32Const(g, 1); op(g, OP_i32_and);
    let _ = open(g, f, OP_if_);
    // The same block with another size.
    lget(g, chunk);
    lget(g, 1); lget(g, chunk); loadI32(g, 16);
    lget(g, 1); lget(g, chunk); loadI32(g, 16); op(g, OP_i32_gt_u); op(g, OP_select);
    storeI32(g, 16);
    op(g, OP_return_);
    close(g, f);
    lget(g, chunk); lget(g, chunk); loadI32(g, 12); i32Const(g, 1); op(g, OP_i32_or); storeI32(g, 12);
    lget(g, chunk); loadI32(g); lset(g, older);
    lget(g, chunk); loadI32(g, 4); lset(g, newer);
    gget(g, rt.stack_live_bytes);
    lget(g, chunk); loadI32(g, 16); gget(g, rt.stack_pointer);
    lget(g, newer); op(g, OP_select);
    lget(g, 0); op(g, OP_i32_sub); op(g, OP_i32_sub);
    gset(g, rt.stack_live_bytes);
    lget(g, newer);
    let _ = open(g, f, OP_if_);
    lget(g, newer); lget(g, older); storeI32(g);
    op(g, OP_else_);
    lget(g, older); gset(g, rt.stack_chunk);
    i32Const(g, 0); gset(g, rt.stack_pointer);
    i32Const(g, 0); gset(g, rt.stack_limit);
    lget(g, older);
    let _ = open(g, f, OP_if_);
    lget(g, older); loadI32(g, 16); gset(g, rt.stack_pointer);
    lget(g, older); loadI32(g, 8); gset(g, rt.stack_limit);
    close(g, f);
    close(g, f);
    lget(g, older);
    let _ = open(g, f, OP_if_);
    lget(g, older); lget(g, newer); storeI32(g, 4);
    op(g, OP_else_);
    lget(g, newer); gset(g, rt.stack_head);
    close(g, f);
    lget(g, chunk); lget(g, 1); storeI32(g, 16);
    endTraceFn(g, made, f);
    return made.id, Error.none;
}
// link(address, home): puts the chunk back, below the one in use, so that this
// one can still fill up. `home` is the mark's chunk, and nothing may go below it.
fn ensureTraceLink(g: Generator&) -> u32, Error {
    let made, start, error = startTraceFn(g, traceKey(11), [VT_i32, VT_i32], []);
    if error != Error.none || made.exists { return made.id, error; }
    var f = start;
    let rt = g.runtime_();
    let chunk = local32(g, f);
    let older = local32(g, f);
    let newer = local32(g, f);
    lget(g, 0); i32Const(g, rt::stack_header_bytes); op(g, OP_i32_sub); ltee(g, chunk);
    loadI32(g, 12); i32Const(g, 1); op(g, OP_i32_and); op(g, OP_i32_eqz);
    let _ = open(g, f, OP_if_);
    op(g, OP_return_);
    close(g, f);
    lget(g, chunk); lget(g, chunk); loadI32(g, 12); i32Const(g, 0xfffffffe); op(g, OP_i32_and); storeI32(g, 12);
    i32Const(g, 0); lset(g, newer);
    gget(g, rt.stack_chunk); ltee(g, older); lget(g, 1); op(g, OP_i32_ne);
    let _ = open(g, f, OP_if_);
    lget(g, older); lset(g, newer);
    lget(g, newer); loadI32(g); lset(g, older);
    lget(g, newer); lget(g, chunk); storeI32(g);
    op(g, OP_else_);
    lget(g, older);
    let _ = open(g, f, OP_if_);
    lget(g, older); gget(g, rt.stack_pointer); storeI32(g, 16);
    close(g, f);
    lget(g, chunk); gset(g, rt.stack_chunk);
    lget(g, chunk); loadI32(g, 16); gset(g, rt.stack_pointer);
    lget(g, chunk); loadI32(g, 8); gset(g, rt.stack_limit);
    close(g, f);
    lget(g, older);
    let _ = open(g, f, OP_if_);
    lget(g, older); lget(g, chunk); storeI32(g, 4);
    op(g, OP_else_);
    lget(g, chunk); gset(g, rt.stack_head);
    close(g, f);
    lget(g, chunk); lget(g, older); storeI32(g);
    lget(g, chunk); lget(g, newer); storeI32(g, 4);
    gget(g, rt.stack_live_bytes);
    lget(g, chunk); loadI32(g, 16); lget(g, 0); op(g, OP_i32_sub); op(g, OP_i32_add);
    gset(g, rt.stack_live_bytes);
    endTraceFn(g, made, f);
    return made.id, Error.none;
}

// Pushes the size of a table's entry on the stack. Arrays elsewhere have none.
fn tracedStackBytes(g: Generator&, f: Fn&, entry: u32, is_array: bool) {
    if !is_array { lget(g, entry); loadI32(g, 4); return; }
    tracedCapacity(g, entry); i32Const(g, 0); tracedOnStack(g, entry); op(g, OP_select);
}
// Runs `callee(address, second)` for every block and array with its own chunk.
fn eachTracedChunk(g: Generator&, f: Fn&, callee: u32, home: u32) {
    let bytes = local32(g, f);
    for part in 0..2 {
        let is_array = part == 1;
        let rows = if is_array { openTraceRows(g, f, 0, trace_arrays, trace_arrays_len, traced_bytes) } else { openTraceRows(g, f, 0, trace_blocks, trace_blocks_len, 16) };
        tracedStackBytes(g, f, rows.entry, is_array); ltee(g, bytes);
        i32Const(g, rt::stack_chunk_std); op(g, OP_i32_le_u); br(g, f, OP_br_if, rows.again);
        lget(g, rows.entry); loadI32(g, if is_array { traced_base } else { 0 });
        lget(g, if home != 0xffffffff { home } else { bytes });
        callf(g, callee);
        closeTraceRows(g, f, rows);
    }
}
// Goes through what is copied. `entry` is in one of both tables.
struct TraceOrder { row: TraceRows, entry: u32, is_array: u32 }
fn openTraceOrder(g: Generator&, f: Fn&) -> TraceOrder {
    let row = openTraceRows(g, f, 0, trace_order, trace_order_len, 8);
    let entry = local32(g, f);
    let is_array = local32(g, f);
    lget(g, row.entry); loadI32(g); ltee(g, entry); i32Const(g, 1); op(g, OP_i32_and); lset(g, is_array);
    lget(g, entry); i32Const(g, 0xfffffffe); op(g, OP_i32_and); lset(g, entry);
    return TraceOrder { row: row, entry: entry, is_array: is_array };
}
// Pushes the size of the block or array of an order.
fn traceOrderBytes(g: Generator&, item: TraceOrder) {
    tracedCapacity(g, item.entry); lget(g, item.entry); loadI32(g, 4); lget(g, item.is_array); op(g, OP_select); traceAlignUp(g);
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
    let bytes = local32(g, f);
    let address = local32(g, f);
    let total = local32(g, f);
    let copied = local32(g, f);
    let room = local32(g, f);
    let chunks = local32(g, f);
    let sorted = local32(g, f);
    let home = local32(g, f);
    for zero in [total, copied, sorted] { i32Const(g, 0); lset(g, zero); }
    // List what is copied, by its place. The mark's chunk comes first.
    lget(g, 0);
    lget(g, 0); traceField(g, 0, trace_blocks_len); traceField(g, 0, trace_arrays_len); op(g, OP_i32_add);
    i32Const(g, 3); op(g, OP_i32_shl); callf(g, fns.take); ltee(g, at);
    storeI32(g, trace_order);
    lget(g, at); op(g, OP_i32_eqz);
    let _ = open(g, f, OP_if_);
    i32Const(g, 0); op(g, OP_return_);
    close(g, f);
    for part in 0..2 {
        let is_array = part == 1;
        let rows = if is_array { openTraceRows(g, f, 0, trace_arrays, trace_arrays_len, traced_bytes) } else { openTraceRows(g, f, 0, trace_blocks, trace_blocks_len, 16) };
        tracedStackBytes(g, f, rows.entry, is_array); ltee(g, bytes); op(g, OP_i32_eqz); br(g, f, OP_br_if, rows.again);
        lget(g, bytes); traceAlignUp(g); lget(g, total); op(g, OP_i32_add); lset(g, total);
        lget(g, rows.entry); loadI32(g, if is_array { traced_base } else { 0 }); lset(g, address);
        lget(g, bytes); i32Const(g, rt::stack_chunk_std); op(g, OP_i32_gt_u);
        let _ = open(g, f, OP_if_);
        // It has to be the first in a chunk that the loop added.
        lget(g, address); i32Const(g, trace_bucket_shift); op(g, OP_i32_shr_u);
        traceField(g, 0, trace_dir_first); op(g, OP_i32_sub); ltee(g, room);
        traceField(g, 0, trace_dir_len); op(g, OP_i32_ge_u);
        let _ = open(g, f, OP_if_);
        i32Const(g, 0); op(g, OP_return_);
        close(g, f);
        traceEntryAt(g, room, 0, trace_dir, room, 16);
        lget(g, room); loadI32(g); lget(g, address); op(g, OP_i32_ne);
        lget(g, room); loadI32(g, 8); lget(g, address); op(g, OP_i32_ne);
        op(g, OP_i32_and);
        lget(g, address); i32Const(g, rt::stack_header_bytes); op(g, OP_i32_sub); traceField(g, 0, trace_home); op(g, OP_i32_eq);
        op(g, OP_i32_or);
        let _ = open(g, f, OP_if_);
        i32Const(g, 0); op(g, OP_return_);
        close(g, f);
        br(g, f, OP_br, rows.again);
        close(g, f);
        lget(g, bytes); traceAlignUp(g); lget(g, copied); op(g, OP_i32_add); lset(g, copied);
        lget(g, at); lget(g, rows.entry); if is_array { traceAddConst(g, 1); } storeI32(g);
        lget(g, at); lget(g, address); traceField(g, 0, trace_home); op(g, OP_i32_sub); storeI32(g, 4);
        traceAddTo(g, at, 8);
        traceCountUp(g, 0, trace_order_len);
        closeTraceRows(g, f, rows);
    }
    // Blocks found at one address with two sizes are copied twice.
    lget(g, total); traceField(g, 0, trace_used); op(g, OP_i32_gt_u);
    let _ = open(g, f, OP_if_);
    i32Const(g, 0); op(g, OP_return_);
    close(g, f);
    // Count the chunks that the copies need. Should they be more than the loop
    // had, then every chunk's part goes back in one piece and in its order.
    let enough = open(g, f, OP_block);
    let count = open(g, f, OP_loop);
    i32Const(g, 0); lset(g, chunks);
    traceField(g, 0, trace_room); lset(g, room);
    let needed = openTraceOrder(g, f);
    traceOrderBytes(g, needed); ltee(g, bytes);
    lget(g, room); op(g, OP_i32_gt_u);
    let _ = open(g, f, OP_if_);
    traceAddTo(g, chunks, 1);
    i32Const(g, rt::stack_chunk_std); lset(g, room);
    close(g, f);
    lget(g, room); lget(g, bytes); op(g, OP_i32_sub); lset(g, room);
    closeTraceRows(g, f, needed.row);
    lget(g, chunks); traceField(g, 0, trace_chunks); op(g, OP_i32_le_u); br(g, f, OP_br_if, enough);
    lget(g, sorted);
    let _ = open(g, f, OP_if_);
    i32Const(g, 0); op(g, OP_return_);
    close(g, f);
    i32Const(g, 1); lset(g, sorted);
    traceField(g, 0, trace_order); traceField(g, 0, trace_order_len); callf(g, fns.sort);
    br(g, f, OP_br, count);
    close(g, f);
    close(g, f);
    lget(g, 0); lget(g, copied); callf(g, fns.take); ltee(g, image);
    op(g, OP_i32_eqz);
    let _ = open(g, f, OP_if_);
    i32Const(g, 0); op(g, OP_return_);
    close(g, f);
    // Nothing can fail from here on. Storage in the heap only changes owner.
    lget(g, image); lset(g, at);
    let out = openTraceOrder(g, f);
    lget(g, at);
    lget(g, out.entry); loadI32(g, traced_base); lget(g, out.entry); loadI32(g); lget(g, out.is_array); op(g, OP_select);
    tracedLengthBytes(g, out.entry); lget(g, out.entry); loadI32(g, 4); lget(g, out.is_array); op(g, OP_select);
    memoryCopyOp(g);
    traceOrderBytes(g, out); lget(g, at); op(g, OP_i32_add); lset(g, at);
    closeTraceRows(g, f, out.row);
    let stored = openTraceRows(g, f, 0, trace_arrays, trace_arrays_len, traced_bytes);
    tracedOnStack(g, stored.entry); br(g, f, OP_br_if, stored.again);
    lget(g, stored.entry); loadI32(g, traced_slot); lset(g, bytes);
    lget(g, emitPackedSubEntryAddr(g, f, bytes)); i32Const(g, 0); storeI32(g, rt::entry_capacity);
    closeTraceRows(g, f, stored);
    eachTracedChunk(g, f, fns.unlink, 0xffffffff);
    releaseTo(g, 1, 2);
    gget(g, rt.stack_chunk); lset(g, home);
    lget(g, image); lset(g, at);
    let back = openTraceOrder(g, f);
    traceOrderBytes(g, back); ltee(g, bytes); callf(g, rt.stack); lset(g, address);
    lget(g, address); lget(g, at);
    tracedLengthBytes(g, back.entry); lget(g, back.entry); loadI32(g, 4); lget(g, back.is_array); op(g, OP_select);
    memoryCopyOp(g);
    lget(g, back.is_array);
    let _ = open(g, f, OP_if_);
    lget(g, back.entry); lget(g, address); storeI32(g, traced_base);
    op(g, OP_else_);
    lget(g, back.entry); lget(g, address); storeI32(g, 12);
    close(g, f);
    lget(g, at); lget(g, bytes); op(g, OP_i32_add); lset(g, at);
    closeTraceRows(g, f, back.row);
    eachTracedChunk(g, f, fns.link, home);
    let stayed = openTraceRows(g, f, 0, trace_blocks, trace_blocks_len, 16);
    lget(g, stayed.entry); loadI32(g, 4); i32Const(g, rt::stack_chunk_std); op(g, OP_i32_le_u); br(g, f, OP_br_if, stayed.again);
    lget(g, stayed.entry); lget(g, stayed.entry); loadI32(g); storeI32(g, 12);
    closeTraceRows(g, f, stayed);
    let opened = openTraceRows(g, f, 0, trace_arrays, trace_arrays_len, traced_bytes);
    lget(g, opened.entry); loadI32(g, traced_base);
    lget(g, opened.entry); loadI32(g, traced_length);
    lget(g, opened.entry); loadI32(g, traced_capacity);
    callf(g, rt.open);
    lset(g, bytes); lset(g, address);
    lget(g, opened.entry); lget(g, address); storeI32(g, traced_slot);
    lget(g, opened.entry); lget(g, bytes); storeI32(g, traced_generation);
    traceAddTo(g, total, 16);
    tracedOnStack(g, opened.entry); br(g, f, OP_br_if, opened.again);
    tracedCapacity(g, opened.entry); lget(g, total); op(g, OP_i32_add); lset(g, total);
    closeTraceRows(g, f, opened);
    lget(g, 0); lget(g, total); storeI32(g, trace_live);
    lget(g, 0); i32Const(g, 1); storeI32(g, trace_mode);
    i32Const(g, 1);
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

// evacuate(context, owner mark, stack mark) -> how much the loop may add before
// the next call. The carries lie behind the context in flat form, and get the
// new addresses.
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
    g.module.functions[made.id - g.module.imports.len].traces = true;
    var f = start;
    let context: u32 = 0;
    let carries = local32(g, f);
    let limit = local32(g, f);
    let next_block = local32(g, f);
    let next_array = local32(g, f);
    let entry = local32(g, f);
    i32Const(g, 1048576); lset(g, limit);
    i32Const(g, 0); lset(g, next_block);
    i32Const(g, 0); lset(g, next_array);
    lget(g, context); traceAddConst(g, trace_context_bytes); lset(g, carries);
    lget(g, context); lget(g, 1); lget(g, 2); callf(g, fns.begin);
    let _ = open(g, f, OP_if_);
    lget(g, context); i32Const(g, tys.len as u32); lget(g, carries); callf(g, scan);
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
    lget(g, context); i32Const(g, tys.len as u32); lget(g, carries); callf(g, scan);
    let blocks = openTraceRows(g, f, context, trace_blocks, trace_blocks_len, 16);
    lget(g, context); lget(g, blocks.entry); loadI32(g, 8); lget(g, blocks.entry); loadI32(g, 12); callf(g, scan);
    closeTraceRows(g, f, blocks);
    let arrays = openTraceRows(g, f, context, trace_arrays, trace_arrays_len, traced_bytes);
    scanTracedArray(g, f, context, arrays.entry, scan);
    closeTraceRows(g, f, arrays);
    close(g, f);
    close(g, f);
    // Twice what is live, so that the copies cost no more than the loop's own work.
    traceField(g, context, trace_live); i32Const(g, 0x3fffffff);
    traceField(g, context, trace_live); i32Const(g, 0x3fffffff); op(g, OP_i32_lt_u); op(g, OP_select);
    i32Const(g, 1); op(g, OP_i32_shl); ltee(g, limit);
    i32Const(g, trace_bytes);
    lget(g, limit); i32Const(g, trace_bytes); op(g, OP_i32_gt_u); op(g, OP_select); lset(g, limit);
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

// The two functions a loop calls to trace its carries.
fn traceEntryPoint(g: Generator&, root: Ty, evacuate: bool) -> u32, Error {
    if g.s.parallel_readonly { return emit::requestTraceFn(g, root, evacuate), Error.none; }
    if evacuate {
        let function, error = ensureTraceEvacuate(g, root);
        return function, error;
    }
    let fns, error = ensureTraceFns(g);
    return fns.enter, error;
}

// Runs at a backedge, after the carries have their new values.
fn traceCarries(g: Generator&, f: Fn&, at: i64, id: u32) -> Error {
    let plan = g.s.labels[at].trace;
    // A map that overwrites its carry keeps an address in a local.
    if !plan.possible || (f.spark_buffer.base != 0 && f.spark_buffer.serial == f.serial) { return Error.none; }
    g.s.labels[at].trace.used = true;
    var items: Ty[16] = [0; 16];
    let len = plan.carries.len as i64;
    for index in 0..len { items[index] = g.s.words[plan.carries.start + index * 2]; }
    let root, error = g.types.intern(wasmty::Tag.tuple, items[..len]);
    if error != Error.none { return error; }
    let evacuate, error = traceEntryPoint(g, root, true);
    if error != Error.none { return error; }
    let enter, error = traceEntryPoint(g, root, false);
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
    let context = local32(g, f);
    i32Const(g, root_bytes); callf(g, enter); ltee(g, context);
    let _ = open(g, f, OP_if_);
    lget(g, context); traceAddConst(g, trace_context_bytes); lset(g, buffer);
    let iteration = g.s.labels[at].iteration;
    for index in 0..len {
        let value = g.s.vals[iteration.start + (g.s.words[plan.carries.start + index * 2 + 1] as i64)];
        let offset, error = g.types.tupleItemByteOffset(root, index);
        if error != Error.none { return error; }
        let written = writeFlat(g, f, buffer, offset, value, id);
        if written != Error.none { return written; }
    }
    lget(g, context); lget(g, plan.owner); lget(g, plan.stack); callf(g, evacuate); lset(g, plan.limit);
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
    close(g, f);
    if plan.fence == 0xffffffff {
        // What older storage points to stays for good. The loop starts anew
        // after it, so that later passes can still be released.
        op(g, OP_else_);
        gget(g, g.runtime_().owner_top); lset(g, plan.owner);
        gget(g, g.runtime_().stack_pointer); lset(g, plan.stack);
        i32Const(g, 0xffffffff); lset(g, plan.low);
    }
    close(g, f);
    traceInUse(g); lset(g, plan.base);
    close(g, f);
    return Error.none;
}
