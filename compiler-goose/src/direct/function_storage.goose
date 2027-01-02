// Storage: flat memory forms, containers and array operations of the direct
// backend's function emitter (array and storage emission).
namespace squid_direct_function;
namespace collections = squid_backend_collection_ops;
namespace core = squid_check_core;
namespace ops = squid_check_storage_ops;
namespace storage = squid_check_storage_types;
namespace types = squid_check_types;
namespace emit = squid_direct_emit;
namespace reloc = squid_direct_relocations;
namespace rt = squid_direct_runtime;
namespace wasmty = squid_direct_types;
namespace wasm = squid_direct_writer;
import .function;
import .proven;
import check.typed_staging;
type ArrayOp = collections::Op;

fn isBoxed(g: Generator&, f: const Fn&, ty: Ty, id: u32) -> bool, Error {
    let boxed, error = g.types.boxed(ty);
    if error != Error.none { return false, g.typeFailure(g.units[f.unit - 1], id); }
    return boxed, Error.none;
}
fn flatBytes(g: Generator&, f: const Fn&, ty: Ty, id: u32) -> u32, Error {
    let bytes, error = g.types.flatBytes(ty);
    if error != Error.none { return 0, g.typeFailure(g.units[f.unit - 1], id); }
    return bytes, Error.none;
}
// A fresh scope block holding one boxed value of `ty`.
fn newBlock(g: Generator&, f: Fn&, ty: Ty, id: u32) -> u32, Error {
    let bytes, error = blockBytes(g, f, ty, id);
    if error != Error.none { return 0, error; }
    f.newest_block = allocate(g, f, bytes);
    return f.newest_block, Error.none;
}
// Bytes of a boxed value's block.
fn blockBytes(g: Generator&, f: const Fn&, ty: Ty, id: u32) -> u32, Error {
    let bytes, error = g.types.blockBytes(ty);
    if error != Error.none { return 0, g.typeFailure(g.units[f.unit - 1], id); }
    return bytes, Error.none;
}
// Whether `ty` is boxed and copied by contents (recursive types are held by
// their pointer, which is their flat form).
fn copiedBox(g: Generator&, f: const Fn&, ty: Ty, id: u32) -> bool, Error {
    let boxed, error = isBoxed(g, f, ty, id);
    if error != Error.none { return false, error; }
    if !boxed { return false, Error.none; }
    let is_recursive, error = g.types.isRecursive(ty);
    if error != Error.none { return false, g.typeFailure(g.units[f.unit - 1], id); }
    return !is_recursive, Error.none;
}
fn memoryCopyOp(g: Generator&) {
    op(g, OP_prefix_fc);
    uleb(g, 10);
    op(g, 0);
    op(g, 0);
}
fn memoryCopy(g: Generator&, to: u32, to_offset: u32, from: u32, bytes: u32) {
    if to == from && to_offset == 0 { return; }
    lget(g, to);
    if to_offset != 0 {
        i32Const(g, to_offset);
        op(g, OP_i32_add);
    }
    lget(g, from);
    i32Const(g, bytes);
    memoryCopyOp(g);
}
// Writes `value` in flat form at `base + offset`.
fn writeFlat(g: Generator&, f: Fn&, base: u32, offset: u32, value: Val, id: u32) -> Error {
    if value.ty == wasmty::never { return Error.none; }
    let merr = materializeVal(g, f, value);
    if merr != Error.none { return merr; }
    let copied, error = copiedBox(g, f, value.ty, id);
    if error != Error.none { return error; }
    if copied {
        let bytes, error = blockBytes(g, f, value.ty, id);
        if error != Error.none { return error; }
        memoryCopy(g, base, offset, w(g, value, 0), bytes);
        return Error.none;
    }
    storeAt(g, f, base, offset, value);
    return Error.none;
}
// Emits a tag load for multi-constructor nominal `ty` at `offset` (address already on stack).
fn emitTagLoad(g: Generator&, ty: Ty, offset: u32) -> Error {
    let tag_bytes, _, err = g.types.sumTagInfo(ty);
    if err != Error.none { return err; }
    if tag_bytes == 1 {
        memOp(g, OP_i32_load8_u, 0, offset);
    } else if tag_bytes == 2 {
        memOp(g, OP_i32_load16_u, 1, offset);
    } else {
        loadI32(g, offset);
    }
    return Error.none;
}
// Emits a tag store for multi-constructor nominal `ty` at `offset` (address and tag on stack).
fn emitTagStore(g: Generator&, ty: Ty, offset: u32) -> Error {
    let tag_bytes, _, err = g.types.sumTagInfo(ty);
    if err != Error.none { return err; }
    if tag_bytes == 1 {
        memOp(g, OP_i32_store8, 0, offset);
    } else if tag_bytes == 2 {
        memOp(g, OP_i32_store16, 1, offset);
    } else {
        storeI32(g, offset);
    }
    return Error.none;
}
// Pushes the constructor tag of multi-constructor nominal `value` onto the Wasm stack,
// handling boxed sums, 2-variant nullable-pointer niches, and unboxed sums uniformly.
fn emitValueTag(g: Generator&, f: const Fn&, value: Val, id: u32) -> Error {
    let is_sn, sn_null_tag, sn_some_tag, _, sn_sent, _, _, sn_err = g.types.scalarNiche(value.ty);
    if sn_err != Error.none { return g.typeFailure(g.units[f.unit - 1], id); }
    if is_sn {
        i32Const(g, sn_null_tag);
        i32Const(g, sn_some_tag);
        lget(g, w(g, value, 0));
        i32Const(g, sn_sent);
        op(g, OP_i32_eq);
        op(g, OP_select);
        return Error.none;
    }
    let is_fn, fn_null_tag, fn_some_tag, _, fn_sent, fn_word_idx, fn_err = g.types.fieldNiche(value.ty);
    if fn_err != Error.none { return g.typeFailure(g.units[f.unit - 1], id); }
    if is_fn {
        i32Const(g, fn_null_tag);
        i32Const(g, fn_some_tag);
        lget(g, w(g, value, fn_word_idx as i64));
        i32Const(g, fn_sent);
        op(g, OP_i32_eq);
        op(g, OP_select);
        return Error.none;
    }
    let is_dn, dn_low_tag, dn_high_tag, dn_split, _, dn_signed, dn_err = g.types.disjointNiche(value.ty);
    if dn_err != Error.none { return g.typeFailure(g.units[f.unit - 1], id); }
    if is_dn {
        i32Const(g, dn_low_tag);
        i32Const(g, dn_high_tag);
        lget(g, w(g, value, 0));
        i32Const(g, dn_split);
        op(g, if dn_signed { OP_i32_lt_s } else { OP_i32_lt_u });
        op(g, OP_select);
        return Error.none;
    }
    let is_niche, null_tag, some_tag, _, nerr = g.types.nullableNiche(value.ty);
    if nerr != Error.none { return g.typeFailure(g.units[f.unit - 1], id); }
    if is_niche {
        i32Const(g, null_tag);
        i32Const(g, some_tag);
        lget(g, w(g, value, 0));
        op(g, OP_i32_eqz);
        op(g, OP_select);
        return Error.none;
    }
    lget(g, w(g, value, 0));
    let boxed, berr = isBoxed(g, f, value.ty, id);
    if berr != Error.none { return berr; }
    if boxed {
        let tlerr = emitTagLoad(g, value.ty, 0);
        if tlerr != Error.none { return g.typeFailure(g.units[f.unit - 1], id); }
    }
    return Error.none;
}
// Whether this function sees blocks that others write: a boxed parameter can
// be a slot of the caller's loop, and handler state lives in a shared cell.
fn seesSharedBlocks(g: Generator&, f: Fn&) -> bool, Error {
    if f.shared_blocks == SHARED_BLOCKS_UNKNOWN {
        // A compiler-made helper has no recorded parameters.
        var shared = f.instance_id == 0;
        if !shared {
            let parameters = g.s.instances[f.instance_id].parameters;
            for at in 0..(parameters.len as i64) {
                let boxed, error = g.types.boxed(g.s.tys[parameters.start + at]);
                if error != Error.none { return false, g.typeFailure(g.units[f.unit - 1], 0); }
                if boxed { shared = true; break; }
            }
        }
        f.shared_blocks = if shared { SHARED_BLOCKS_SOME } else { SHARED_BLOCKS_NONE };
    }
    return f.shared_blocks == SHARED_BLOCKS_SOME, Error.none;
}
// A pointer to the contents of `value`, a copiedBox, that nothing writes
// later. The newest block, as a literal is, can be shared. So can any block
// outside the slots of the loops around this point. The rest is copied.
fn settledBlock(g: Generator&, f: Fn&, value: Val, id: u32) -> u32, Error {
    let block_ = w(g, value, 0);
    if block_ == f.newest_block { return block_, Error.none; }
    let bytes, berr = blockBytes(g, f, value.ty, id);
    if berr != Error.none { return 0, berr; }
    let shared, serr = seesSharedBlocks(g, f);
    if serr != Error.none { return 0, serr; }
    let settled = local32(g, f);
    if shared {
        lget(g, allocate(g, f, bytes));
        lset(g, settled);
        memoryCopy(g, settled, 0, block_, bytes);
        return settled, Error.none;
    }
    var checks: i64 = 0;
    for at in f.physical_labels_base..g.s.labels.len {
        let label = g.s.labels[at];
        for ci in 0..(label.slots.len as i64) {
            if g.s.words[label.slots.start + ci] == 0 { continue; }
            let carry = g.s.vals[label.iteration.start + ci];
            let slot_bytes, error = blockBytes(g, f, carry.ty, id);
            if error != Error.none { return 0, error; }
            lget(g, block_);
            lget(g, w(g, carry, 0));
            op(g, OP_i32_sub);
            i32Const(g, slot_bytes);
            op(g, OP_i32_lt_u);
            if checks > 0 { op(g, OP_i32_or); }
            checks += 1;
        }
    }
    if checks == 0 { return block_, Error.none; }
    let inside = local32(g, f);
    lset(g, inside);
    lget(g, block_);
    lset(g, settled);
    lget(g, inside);
    let opened = open(g, f, OP_if_);
    let copy_ = allocate(g, f, bytes);
    memoryCopy(g, copy_, 0, block_, bytes);
    lget(g, copy_);
    lset(g, settled);
    close(g, f);
    return settled, Error.none;
}
// Outlines a cold variant payload into a 4-byte pointer local. A payload that
// already has a block nothing writes later is shared.
fn emitOutlinePayload(g: Generator&, f: Fn&, payload: Val, declared: Ty, id: u32) -> u32, Error {
    let is_cb, cberr = copiedBox(g, f, declared, id);
    if cberr != Error.none { return 0, cberr; }
    if is_cb {
        let settled, error = settledBlock(g, f, payload, id);
        return settled, error;
    }
    let bytes, berr = flatBytes(g, f, declared, id);
    if berr != Error.none { return 0, berr; }
    let ptr = allocate(g, f, bytes);
    let werr = writeFlat(g, f, ptr, 0, payload, id);
    if werr != Error.none { return 0, werr; }
    return ptr, Error.none;
}
// Reads an outlined variant payload from its 4-byte pointer local `ptr_local`.
fn readOutlinedPayload(g: Generator&, f: const Fn&, ptr_local: u32, payload_ty: Ty, id: u32) -> Val, Error {
    let is_cb, cberr = copiedBox(g, f, payload_ty, id);
    if cberr != Error.none { return neverVal(), cberr; }
    if is_cb {
        return valOf1(g, payload_ty, ptr_local), Error.none;
    }
    return loadAt(g, f, ptr_local, 0, payload_ty, id);
}
// Writes an element `value` into a container at `base + offset`.
fn writeElement(g: Generator&, f: Fn&, base: u32, offset: u32, value: Val, id: u32) -> Error {
    return writeFlat(g, f, base, offset, value, id);
}
// Reads a value of `ty` at `base + offset` of an immutable block: a boxed
// value shares the block, others load into locals.
fn readFlat(g: Generator&, f: const Fn&, base: u32, offset: u32, ty: Ty, id: u32) -> Val, Error {
    let copied, error = copiedBox(g, f, ty, id);
    if error != Error.none { return neverVal(), error; }
    if copied {
        if offset == 0 { return valOf1(g, ty, base), Error.none; }
        let pointer = local32(g, f);
        lget(g, base);
        i32Const(g, offset);
        op(g, OP_i32_add);
        lset(g, pointer);
        return valOf1(g, ty, pointer), Error.none;
    }
    return loadSnapshot(g, f, base, offset, ty, id, 0, loadWordDemand(g, f, ty, id));
}
// `value` in a block of its own if it is a copiedBox.
fn snapshotBox(g: Generator&, f: Fn&, value: Val, id: u32) -> Val, Error {
    let copied, error = copiedBox(g, f, value.ty, id);
    if error != Error.none { return neverVal(), error; }
    if !copied { return value, Error.none; }
    let made, error = loadElement(g, f, w(g, value, 0), 0, value.ty, id);
    return made, error;
}
// Element reads copy: storage elements change through their owner.
fn loadElement(g: Generator&, f: Fn&, address: u32, offset: u32, ty: Ty, id: u32, mem_idx: u32 = 0) -> Val, Error {
    let copied, error = copiedBox(g, f, ty, id);
    if error != Error.none { return neverVal(), error; }
    if copied {
        let memory_block, error = newBlock(g, f, ty, id);
        if error != Error.none { return neverVal(), error; }
        let bytes, error = blockBytes(g, f, ty, id);
        if error != Error.none { return neverVal(), error; }
        memoryCopy(g, memory_block, 0, address, bytes);
        if offset != 0 { return neverVal(), g.fail(g.units[f.unit - 1], id, "offset boxed element read"); }
        return valOf1(g, ty, memory_block), Error.none;
    }
    let loaded, lerr = loadSnapshot(g, f, address, offset, ty, id, mem_idx, loadWordDemand(g, f, ty, id));
    if lerr == Error.none { recordDomainMask(g, f, loaded); }
    return loaded, lerr;
}
// An element that an expression reads. In a body that works on lanes, a group
// of lanes in the element loads as one vector.
fn readElementAt(g: Generator&, f: Fn&, address: u32, offset: u32, ty: Ty, id: u32, mem_idx: u32 = 0) -> Val, Error {
    if holdsLanes(g, ty, 0) {
        let boxed, error = isBoxed(g, f, ty, id);
        if error != Error.none { return neverVal(), error; }
        let plain, error = g.types.isPlainMem(ty);
        if error != Error.none { return neverVal(), g.typeFailure(g.units[f.unit - 1], id); }
        if !boxed && plain && bodyUsesLanes(g, f) {
            let start = g.s.words.len as u32;
            var at = offset;
            let error = loadLaneWords(g, f, address, at, ty, id, mem_idx);
            if error != Error.none { return neverVal(), error; }
            return Val { ty, start, (g.s.words.len as u32) - start }, Error.none;
        }
    }
    return loadElement(g, f, address, offset, ty, id, mem_idx);
}
recursive fn holdsLanes(g: const Generator&, ty: Ty, depth: i64) -> bool {
    if isSimdTupleType(g, ty) { return true; }
    let n = g.types.node(ty);
    if depth == 4 || (n.tag != wasmty::Tag.tuple && n.tag != wasmty::Tag.record) { return false; }
    for index in 0..(n.b as i64) {
        let item = if n.tag == wasmty::Tag.tuple { g.types.words[n.a + index] } else { g.types.recordField(ty, index).ty };
        if holdsLanes(g, item, depth + 1) { return true; }
    }
    return false;
}
// `loadPlainWords`, with groups of lanes left in vectors. Pushes the words.
recursive fn loadLaneWords(g: Generator&, f: Fn&, address: u32, at: u32&, ty: Ty, id: u32, mem_idx: u32) -> Error {
    if isSimdTupleType(g, ty) {
        // Like the locals of a plain load, the vector may be read after the
        // block of a pattern test closes.
        let value = freshV128Shadow(g, f, ty, 0);
        lget(g, address);
        simdMemOpMem(g, SIMD_v128_load, 2, at, mem_idx);
        lset(g, g.s.v128_shadows[shadowIndex(w(g, value, 0))].vloc);
        at += 16;
        return Error.none;
    }
    let n = g.types.node(ty);
    if holdsLanes(g, ty, 0) {
        for index in 0..(n.b as i64) {
            let item = if n.tag == wasmty::Tag.tuple { g.types.words[n.a + index] } else { g.types.recordField(ty, index).ty };
            let error = loadLaneWords(g, f, address, at, item, id, mem_idx);
            if error != Error.none { return error; }
        }
        return Error.none;
    }
    let value, error = loadPlainWords(g, f, address, at, ty, id, mem_idx);
    if error != Error.none { return error; }
    for index in 0..(value.len as i64) { at += wasm::wordBytes(localType(g, f, w(g, value, index))); }
    return Error.none;
}
fn isProvenAccess(f: const Fn&, id: u32) -> bool {
    return f.inlined_proven_all || squid_direct_proven::isProven(f.unit, id);
}
// Byte offset of record field `index` in flat form.
fn fieldOffset(g: Generator&, f: const Fn&, ty: Ty, index: i64, id: u32) -> u32, Error {
    let off, error = g.types.recordFieldByteOffset(ty, index);
    if error != Error.none { return 0, g.typeFailure(g.units[f.unit - 1], id); }
    return off, Error.none;
}
fn itemOffset(g: Generator&, f: const Fn&, ty: Ty, index: i64, id: u32) -> u32, Error {
    let off, error = g.types.tupleItemByteOffset(ty, index);
    if error != Error.none { return 0, g.typeFailure(g.units[f.unit - 1], id); }
    return off, Error.none;
}
// Field `position` of a record value, boxed or not.
fn recordField(g: Generator&, f: const Fn&, record: Val, position: i64, id: u32) -> Val, Error {
    let field_ty = g.types.recordField(record.ty, position).ty;
    let boxed, error = isBoxed(g, f, record.ty, id);
    if error != Error.none { return neverVal(), error; }
    if boxed {
        let offset, error = fieldOffset(g, f, record.ty, position, id);
        if error != Error.none { return neverVal(), error; }
        return readFlat(g, f, w(g, record, 0), offset, field_ty, id);
    }
    let start, len, error = fieldSlice(g, f, record.ty, position, id);
    if error != Error.none { return neverVal(), error; }
    return Val { field_ty, record.start + start, len }, Error.none;
}
fn tupleItem(g: Generator&, f: const Fn&, tuple: Val, index: i64, id: u32) -> Val, Error {
    let n = g.types.node(tuple.ty);
    let item_ty = g.types.words[n.a + index];
    let boxed, error = isBoxed(g, f, tuple.ty, id);
    if error != Error.none { return neverVal(), error; }
    if boxed {
        let offset, error = itemOffset(g, f, tuple.ty, index, id);
        if error != Error.none { return neverVal(), error; }
        return readFlat(g, f, w(g, tuple, 0), offset, item_ty, id);
    }
    var start: u32 = 0;
    for before in 0..index {
        let width, error = layoutLen(g, f, g.types.words[n.a + before], id);
        if error != Error.none { return neverVal(), error; }
        start += width;
    }
    let width, error = layoutLen(g, f, item_ty, id);
    if error != Error.none { return neverVal(), error; }
    return Val { item_ty, tuple.start + start, width }, Error.none;
}
// Bytes per element of a container holding `element`.
fn stride(g: Generator&, f: const Fn&, element: Ty, id: u32) -> u32, Error {
    let bytes, error = flatBytes(g, f, element, id);
    if error != Error.none { return 0, error; }
    if bytes == 0 { return 4, Error.none; }
    return bytes, Error.none;
}
// How many words from `index` on are the lanes of one vector, or 0.
fn shadowLanes(g: const Generator&, f: const Fn&, value: Val, index: i64) -> i64 {
    for width in [4, 2] {
        if index + width > (value.len as i64) { continue; }
        let word = g.s.words[value.start + index];
        if !liveShadow(g, f, word) || g.s.v128_shadows[shadowIndex(word)].is_wide != (width == 2) { continue; }
        if isShadowVal(g, Val { value.ty, value.start + (index as u32), width as u32 }) { return width; }
    }
    return 0;
}
fn storePlainWords(g: Generator&, f: const Fn&, address: u32, offset: u32, value: Val, previous: Val = neverVal()) {
    var at = offset;
    var vector_end: i64 = 0;
    for index in 0..(value.len as i64) {
        if index < vector_end { continue; }
        let word = g.s.words[value.start + index];
        let kind = localType(g, f, word);
        if index < previous.len && word == w(g, previous, index) {
            at += wasm::wordBytes(kind);
            continue;
        }
        let lanes = shadowLanes(g, f, value, index);
        if lanes != 0 {
            // The lanes are still together in one vector.
            lget(g, address);
            lget(g, g.s.v128_shadows[shadowIndex(word)].vloc);
            simdMemOp(g, SIMD_v128_store, 2, at);
            at += 16;
            vector_end = index + lanes;
            continue;
        }
        lget(g, address);
        lget(g, word);
        if kind == VT_f32 { op(g, OP_f32_store); }
        else if kind == VT_i64 { op(g, OP_i64_store); }
        else if kind == VT_f64 { op(g, OP_f64_store); }
        else if kind == VT_v128 { op(g, OP_prefix_fd); uleb(g, 11); }
        else { op(g, OP_i32_store); }
        if kind == VT_v128 { uleb(g, 4); } else { uleb(g, 2); }
        uleb(g, at);
        at += wasm::wordBytes(kind);
    }
}
recursive fn storeAt(g: Generator&, f: const Fn&, address: u32, offset: u32, value: Val) {
    if value.len == 0 || value.ty == wasmty::never || value.ty == wasmty::unit { return; }
    let boxed, berr = g.types.boxed(value.ty);
    if berr == Error.none && boxed {
        storePlainWords(g, f, address, offset, value);
        return;
    }
    let plain, perr = g.types.isPlainMem(value.ty);
    if perr == Error.none && plain {
        storePlainWords(g, f, address, offset, value);
        return;
    }
    let n = g.types.node(value.ty);
    match n.tag {
        boolean, u8_, i8_ => {
            lget(g, address);
            lget(g, w(g, value, 0));
            memOp(g, OP_i32_store8, 0, offset);
        },
        u16_, i16_ => {
            lget(g, address);
            lget(g, w(g, value, 0));
            memOp(g, OP_i32_store16, 1, offset);
        },
        domain => {
            let mbytes = g.types.domainMemBytes(value.ty);
            if mbytes == 0 { return; }
            let cty = g.types.carrier(value.ty);
            let wide = cty == wasmty::u64_ || cty == wasmty::i64_;
            lget(g, address);
            lget(g, w(g, value, 0));
            if mbytes == 1 {
                op(g, if wide { OP_i64_store8 } else { OP_i32_store8 }); uleb(g, 0); uleb(g, offset);
            } else if mbytes == 2 {
                op(g, if wide { OP_i64_store16 } else { OP_i32_store16 }); uleb(g, 1); uleb(g, offset);
            } else if mbytes == 4 {
                op(g, if wide { OP_i64_store32 } else { OP_i32_store }); uleb(g, 2); uleb(g, offset);
            } else {
                memOp(g, OP_i64_store, 2, offset);
            }
        },
        record => {
            for idx in 0..(n.b as i64) {
                let fty = g.types.recordField(value.ty, idx).ty;
                let foff, ferr = g.types.recordFieldByteOffset(value.ty, idx);
                let wstart, wlen, werr = g.types.recordFieldWordSlice(value.ty, idx);
                if ferr == Error.none && werr == Error.none && wlen != 0 {
                    storeAt(g, f, address, offset + foff, Val { fty, value.start + wstart, wlen });
                }
            }
        },
        tuple => {
            var wstart: u32 = 0;
            for idx in 0..(n.b as i64) {
                let ity = g.types.words[n.a + idx];
                let ioff, ierr = g.types.tupleItemByteOffset(value.ty, idx);
                let ilay, lerr = g.types.layout(ity);
                if ierr == Error.none && lerr == Error.none {
                    let wlen = ilay.len as u32;
                    if wlen != 0 {
                        storeAt(g, f, address, offset + ioff, Val { ity, value.start + wstart, wlen });
                    }
                    wstart += wlen;
                }
            }
        },
        nominal => {
            let is_pk, pk_bytes, pk_err = g.types.packedBitfieldCarrier(value.ty);
            if pk_err == Error.none && is_pk {
                lget(g, address);
                lget(g, w(g, value, 0));
                if pk_bytes == 1 { memOp(g, OP_i32_store8, 0, offset); }
                else if pk_bytes == 2 { memOp(g, OP_i32_store16, 1, offset); }
                else if pk_bytes == 4 { storeI32(g, offset); }
                else { memOp(g, OP_i64_store, 2, offset); }
                return;
            }
            let cases, cerr = g.types.variants(value.ty);
            if cerr != Error.none || cases.len == 0 { return; }
            if cases.len == 1 {
                let pty = g.types.variant_payloads[cases.payloads];
                storeAt(g, f, address, offset, Val { pty, value.start, value.len });
                return;
            }
            let is_sn, _, _, _, _, sn_bytes, _, sn_err = g.types.scalarNiche(value.ty);
            if sn_err == Error.none && is_sn {
                lget(g, address);
                lget(g, w(g, value, 0));
                if sn_bytes == 1 { memOp(g, OP_i32_store8, 0, offset); }
                else if sn_bytes == 2 { memOp(g, OP_i32_store16, 1, offset); }
                else { storeI32(g, offset); }
                return;
            }
            let is_fn, _, _, fn_some_pty, _, _, fn_err = g.types.fieldNiche(value.ty);
            if fn_err == Error.none && is_fn {
                storeAt(g, f, address, offset, Val { fn_some_pty, value.start, value.len });
                return;
            }
            let is_dn, _, _, _, dn_bytes, _, dn_err = g.types.disjointNiche(value.ty);
            if dn_err == Error.none && is_dn {
                lget(g, address);
                lget(g, w(g, value, 0));
                if dn_bytes == 1 { memOp(g, OP_i32_store8, 0, offset); }
                else if dn_bytes == 2 { memOp(g, OP_i32_store16, 1, offset); }
                else { storeI32(g, offset); }
                return;
            }
            let _, payload_off, serr = g.types.sumTagInfo(value.ty);
            if serr != Error.none { return; }
            lget(g, address);
            lget(g, w(g, value, 0));
            let _ = emitTagStore(g, value.ty, offset);
            var non_empty: i64 = 0;
            var single_ci: i64 = 0;
            var single_tag: u32 = 0;
            for ci in 0..(cases.len as i64) {
                let pty = g.types.variant_payloads[cases.payloads + ci];
                let is_out, oerr = g.types.variantOutlined(value.ty, ci);
                let pb, pberr = g.types.flatBytes(pty);
                if (oerr == Error.none && is_out) || (pberr == Error.none && pb > 0) {
                    non_empty += 1;
                    single_ci = ci;
                    single_tag = g.types.variant_tags[cases.tags + ci];
                }
            }
            if non_empty == 0 { return; }
            if non_empty == 1 {
                let is_out, oerr = g.types.variantOutlined(value.ty, single_ci);
                if oerr == Error.none && is_out {
                    let slots, slerr = g.types.layout(value.ty);
                    if slerr == Error.none {
                        lget(g, address);
                        lget(g, w(g, value, 1));
                        if slots[1] == VT_i64 { op(g, OP_i32_wrap_i64); }
                        storeI32(g, offset + payload_off);
                    }
                    return;
                }
                let unwrapped, uerr = unwrapVariant(g, f, value, single_tag, 0);
                if uerr == Error.none {
                    storeAt(g, f, address, offset + payload_off, unwrapped);
                }
                return;
            }
            for ci in 0..(cases.len as i64) {
                let pty = g.types.variant_payloads[cases.payloads + ci];
                let is_out, oerr = g.types.variantOutlined(value.ty, ci);
                let pb, pberr = g.types.flatBytes(pty);
                if !(oerr == Error.none && is_out) && (pberr != Error.none || pb == 0) { continue; }
                let ctag = g.types.variant_tags[cases.tags + ci];
                lget(g, w(g, value, 0));
                i32Const(g, ctag);
                op(g, OP_i32_eq);
                op(g, OP_if_); op(g, 0x40);
                if oerr == Error.none && is_out {
                    let slots, slerr = g.types.layout(value.ty);
                    if slerr == Error.none {
                        lget(g, address);
                        lget(g, w(g, value, 1));
                        if slots[1] == VT_i64 { op(g, OP_i32_wrap_i64); }
                        storeI32(g, offset + payload_off);
                    }
                } else {
                    let unwrapped, uerr = unwrapVariant(g, f, value, ctag, 0);
                    if uerr == Error.none {
                        storeAt(g, f, address, offset + payload_off, unwrapped);
                    }
                }
                op(g, OP_end);
            }
        },
        _ => {
            storePlainWords(g, f, address, offset, value);
        },
    }
}
// Like `storeAt`, but packs contiguous 4x F32 runs in wide aggregates into
// cached `v128` locals so both memory stores and subsequent wide-worker calls
// share the exact same XMM registers.
fn storeAtPack(g: Generator&, f: Fn&, address: u32, offset: u32, value: Val) {
    let boxed, berr = g.types.boxed(value.ty);
    let plain, perr = g.types.isPlainMem(value.ty);
    if berr != Error.none || boxed || perr != Error.none || !plain {
        storeAt(g, f, address, offset, value);
        return;
    }
    var at = offset;
    var index: i64 = 0;
    let total = value.len as i64;
    while index < total {
        if total >= 8 && index + 3 < total {
            let w0 = g.s.words[value.start + index];
            let w1 = g.s.words[value.start + index + 1];
            let w2 = g.s.words[value.start + index + 2];
            let w3 = g.s.words[value.start + index + 3];
            if localType(g, f, w0) == VT_f32 && localType(g, f, w1) == VT_f32 &&
                localType(g, f, w2) == VT_f32 && localType(g, f, w3) == VT_f32 {
                let vloc = packF32x4Cached(g, f, w0, w1, w2, w3);
                lget(g, address);
                lget(g, vloc);
                op(g, OP_prefix_fd);
                uleb(g, 11);
                uleb(g, 2);
                uleb(g, at);
                at += 16;
                index += 4;
                continue;
            }
        }
        let word = g.s.words[value.start + index];
        let kind = localType(g, f, word);
        lget(g, address);
        lget(g, word);
        if kind == VT_f32 { op(g, OP_f32_store); }
        else if kind == VT_i64 { op(g, OP_i64_store); }
        else if kind == VT_f64 { op(g, OP_f64_store); }
        else if kind == VT_v128 { op(g, OP_prefix_fd); uleb(g, 11); }
        else { op(g, OP_i32_store); }
        if kind == VT_v128 { uleb(g, 4); } else { uleb(g, 2); }
        uleb(g, at);
        at += wasm::wordBytes(kind);
        index += 1;
    }
}
fn writeFlatPack(g: Generator&, f: Fn&, base: u32, offset: u32, value: Val, id: u32) -> Error {
    if value.ty == wasmty::never { return Error.none; }
    let merr = materializeVal(g, f, value);
    if merr != Error.none { return merr; }
    let copied, error = copiedBox(g, f, value.ty, id);
    if error != Error.none { return error; }
    if copied {
        let bytes, error = blockBytes(g, f, value.ty, id);
        if error != Error.none { return error; }
        memoryCopy(g, base, offset, w(g, value, 0), bytes);
        return Error.none;
    }
    storeAtPack(g, f, base, offset, value);
    return Error.none;
}
fn loadPlainWords(g: Generator&, f: const Fn&, address: u32, offset: u32, ty: Ty, id: u32, mem_idx: u32 = 0, demand: u32 = 0xffffffff) -> Val, Error {
    let value, error = fresh(g, f, ty, id);
    if error != Error.none { return value, error; }
    var at = offset;
    for index in 0..(value.len as i64) {
        let word = g.s.words[value.start + index];
        let kind = localType(g, f, word);
        if demand != 0xffffffff && (demand & ((1 as u32) << (index as u32))) == 0 {
            at += wasm::wordBytes(kind);
            continue;
        }
        lget(g, address);
        if kind == VT_f32 { op(g, OP_f32_load); }
        else if kind == VT_i64 { op(g, OP_i64_load); }
        else if kind == VT_f64 { op(g, OP_f64_load); }
        else if kind == VT_v128 { op(g, OP_prefix_fd); uleb(g, 0); }
        else { op(g, OP_i32_load); }
        emitMemArg(g, if kind == VT_v128 { 4 } else { 2 }, at, mem_idx);
        lset(g, word);
        at += wasm::wordBytes(kind);
    }
    return value, Error.none;
}
fn packVariantPayloadInto(g: Generator&, f: const Fn&, sum_ty: Ty, payload_ty: Ty, loaded: Val, result: Val) -> Error {
    let slots, serr = g.types.layout(sum_ty);
    if serr != Error.none { return serr; }
    let words, werr = g.types.layout(payload_ty);
    if werr != Error.none { return werr; }
    for index in 0..(loaded.len as i64) {
        lget(g, w(g, loaded, index));
        let src = words[index];
        let dst = slots[index + 1];
        if src != dst {
            if dst == VT_i32 {
                if src == VT_f32 { op(g, OP_i32_reinterpret_f32); }
            } else if dst == VT_i64 {
                if src == VT_f64 { op(g, OP_i64_reinterpret_f64); }
                else if src == VT_i32 { op(g, OP_i64_extend_i32_u); }
                else if src == VT_f32 { op(g, OP_i32_reinterpret_f32); op(g, OP_i64_extend_i32_u); }
            }
        }
        lset(g, w(g, result, index + 1));
    }
    return Error.none;
}
// More words than this are read only for the constructor that has them.
let max_common_words: i64 = 6;
// How many words of 32 bits the payload of a constructor has, if it is nothing else, or -1.
fn payloadWords(g: Generator&, f: const Fn&, ty: Ty, cases: wasmty::Variants, at: i64, id: u32) -> i64, Error {
    let slots, error = g.types.layout(ty);
    if error != Error.none { return -1, g.typeFailure(g.units[f.unit - 1], id); }
    let is_out, error = g.types.variantOutlined(ty, at);
    if error != Error.none { return -1, g.typeFailure(g.units[f.unit - 1], id); }
    if is_out { return if slots[1] == VT_i32 { 1 } else { -1 }, Error.none; }
    let payload = g.types.variant_payloads[cases.payloads + at];
    let bytes, error = flatBytes(g, f, payload, id);
    if error != Error.none { return -1, error; }
    if bytes == 0 { return 0, Error.none; }
    let boxed, error = isBoxed(g, f, payload, id);
    if error != Error.none { return -1, error; }
    let plain, error = g.types.isPlainMem(payload);
    if error != Error.none { return -1, g.typeFailure(g.units[f.unit - 1], id); }
    let words, error = g.types.layout(payload);
    if error != Error.none { return -1, g.typeFailure(g.units[f.unit - 1], id); }
    if boxed || !plain || words.len > max_common_words || (bytes as i64) != words.len * 4 { return -1, Error.none; }
    for word, index in words { if word != VT_i32 || slots[index + 1] != VT_i32 { return -1, Error.none; } }
    return words.len, Error.none;
}
recursive fn loadAt(g: Generator&, f: const Fn&, address: u32, offset: u32, ty: Ty, id: u32, mem_idx: u32 = 0, demand: u32 = 0xffffffff) -> Val, Error {
    if demand == 0 || ty == wasmty::unit || ty == wasmty::never {
        return fresh(g, f, ty, id);
    }
    let boxed, berr = isBoxed(g, f, ty, id);
    if berr != Error.none { return neverVal(), berr; }
    if boxed {
        return loadPlainWords(g, f, address, offset, ty, id, mem_idx, demand);
    }
    let plain, perr = g.types.isPlainMem(ty);
    if perr != Error.none { return neverVal(), g.typeFailure(g.units[f.unit - 1], id); }
    if plain {
        return loadPlainWords(g, f, address, offset, ty, id, mem_idx, demand);
    }
    let n = g.types.node(ty);
    match n.tag {
        boolean, u8_ => {
            let value, error = fresh(g, f, ty, id);
            if error != Error.none { return value, error; }
            lget(g, address);
            op(g, OP_i32_load8_u);
            emitMemArg(g, 0, offset, mem_idx);
            lset(g, w(g, value, 0));
            return value, Error.none;
        },
        i8_ => {
            let value, error = fresh(g, f, ty, id);
            if error != Error.none { return value, error; }
            lget(g, address);
            op(g, OP_i32_load8_s);
            emitMemArg(g, 0, offset, mem_idx);
            lset(g, w(g, value, 0));
            return value, Error.none;
        },
        u16_ => {
            let value, error = fresh(g, f, ty, id);
            if error != Error.none { return value, error; }
            lget(g, address);
            op(g, OP_i32_load16_u);
            emitMemArg(g, 1, offset, mem_idx);
            lset(g, w(g, value, 0));
            return value, Error.none;
        },
        i16_ => {
            let value, error = fresh(g, f, ty, id);
            if error != Error.none { return value, error; }
            lget(g, address);
            op(g, OP_i32_load16_s);
            emitMemArg(g, 1, offset, mem_idx);
            lset(g, w(g, value, 0));
            return value, Error.none;
        },
        domain => {
            let value, error = fresh(g, f, ty, id);
            if error != Error.none { return value, error; }
            let mbytes = g.types.domainMemBytes(ty);
            let cty = g.types.carrier(ty);
            let wide = cty == wasmty::u64_ || cty == wasmty::i64_;
            if mbytes == 0 {
                let _, clo, chi = g.types.domainIsConst(ty);
                if wide {
                    i64Const(g, ((clo as u64) | ((chi as u64) << 32)) as! i64);
                } else {
                    i32Const(g, clo);
                }
                lset(g, w(g, value, 0));
                return value, Error.none;
            }
            let msigned = g.types.domainMemSigned(ty);
            lget(g, address);
            if mbytes == 1 {
                op(g, if wide { if msigned { OP_i64_load8_s } else { OP_i64_load8_u } } else { if msigned { OP_i32_load8_s } else { OP_i32_load8_u } });
                emitMemArg(g, 0, offset, mem_idx);
            } else if mbytes == 2 {
                op(g, if wide { if msigned { OP_i64_load16_s } else { OP_i64_load16_u } } else { if msigned { OP_i32_load16_s } else { OP_i32_load16_u } });
                emitMemArg(g, 1, offset, mem_idx);
            } else if mbytes == 4 {
                op(g, if wide { if msigned { OP_i64_load32_s } else { OP_i64_load32_u } } else { OP_i32_load });
                emitMemArg(g, 2, offset, mem_idx);
            } else {
                op(g, OP_i64_load);
                emitMemArg(g, 2, offset, mem_idx);
            }
            lset(g, w(g, value, 0));
            return value, Error.none;
        },
        record, tuple => {
            let s .= g.s;
            let mark = s.scratch.len;
            for idx in 0..(n.b as i64) {
                var fty: Ty = 0;
                var foff: u32 = 0;
                var ferr = Error.none;
                if n.tag == wasmty::Tag.record {
                    fty = g.types.recordField(ty, idx).ty;
                    foff, ferr = fieldOffset(g, f, ty, idx, id);
                } else {
                    fty = g.types.words[n.a + idx];
                    foff, ferr = itemOffset(g, f, ty, idx, id);
                }
                if ferr != Error.none { s.scratch.resize(mark); return neverVal(), ferr; }
                var part = demand;
                if demand != 0xffffffff {
                    let width, err = layoutLen(g, f, fty, id);
                    if err != Error.none { s.scratch.resize(mark); return neverVal(), err; }
                    part = 0;
                    if width != 0 { part = (demand >> ((s.scratch.len - mark) as u32)) & lowWords(width); }
                }
                let fv, lerr = loadAt(g, f, address, offset + foff, fty, id, mem_idx, part);
                if lerr != Error.none { s.scratch.resize(mark); return neverVal(), lerr; }
                for wi in 0..(fv.len as i64) { s.scratch.push(g.s.words[fv.start + wi]); }
            }
            let start = g.s.words.len as u32;
            let count = (s.scratch.len - mark) as u32;
            for at in mark..s.scratch.len { let word = s.scratch[at]; g.s.words.push(word); }
            s.scratch.resize(mark);
            return Val { ty, start, count }, Error.none;
        },
        nominal => {
            let is_pk, pk_bytes, pk_err = g.types.packedBitfieldCarrier(ty);
            if pk_err == Error.none && is_pk {
                let value, error = fresh(g, f, ty, id);
                if error != Error.none { return value, error; }
                lget(g, address);
                if pk_bytes == 1 { op(g, OP_i32_load8_u); emitMemArg(g, 0, offset, mem_idx); }
                else if pk_bytes == 2 { op(g, OP_i32_load16_u); emitMemArg(g, 1, offset, mem_idx); }
                else if pk_bytes == 4 { op(g, OP_i32_load); emitMemArg(g, 2, offset, mem_idx); }
                else { op(g, OP_i64_load); emitMemArg(g, 2, offset, mem_idx); }
                lset(g, w(g, value, 0));
                return value, Error.none;
            }
            let cases, cerr = g.types.variants(ty);
            if cerr != Error.none { return neverVal(), g.typeFailure(g.units[f.unit - 1], id); }
            if cases.len == 0 { return fresh(g, f, ty, id); }
            if cases.len == 1 {
                let pty = g.types.variant_payloads[cases.payloads];
                let loaded, lerr = loadAt(g, f, address, offset, pty, id, mem_idx, demand);
                if lerr != Error.none { return neverVal(), lerr; }
                return Val { ty, loaded.start, loaded.len }, Error.none;
            }
            let is_sn, _, _, _, _, sn_bytes, sn_signed, sn_err = g.types.scalarNiche(ty);
            if sn_err == Error.none && is_sn {
                let value, error = fresh(g, f, ty, id);
                if error != Error.none { return value, error; }
                lget(g, address);
                if sn_bytes == 1 {
                    op(g, if sn_signed { OP_i32_load8_s } else { OP_i32_load8_u });
                    emitMemArg(g, 0, offset, mem_idx);
                } else if sn_bytes == 2 {
                    op(g, if sn_signed { OP_i32_load16_s } else { OP_i32_load16_u });
                    emitMemArg(g, 1, offset, mem_idx);
                } else {
                    op(g, OP_i32_load);
                    emitMemArg(g, 2, offset, mem_idx);
                }
                lset(g, w(g, value, 0));
                return value, Error.none;
            }
            let is_fn, _, _, fn_some_pty, _, _, fn_err = g.types.fieldNiche(ty);
            if fn_err == Error.none && is_fn {
                let loaded, lerr = loadAt(g, f, address, offset, fn_some_pty, id, mem_idx);
                if lerr != Error.none { return neverVal(), lerr; }
                return Val { ty, loaded.start, loaded.len }, Error.none;
            }
            let is_dn, _, _, _, dn_bytes, dn_signed, dn_err = g.types.disjointNiche(ty);
            if dn_err == Error.none && is_dn {
                let value, error = fresh(g, f, ty, id);
                if error != Error.none { return value, error; }
                lget(g, address);
                if dn_bytes == 1 {
                    op(g, if dn_signed { OP_i32_load8_s } else { OP_i32_load8_u });
                    emitMemArg(g, 0, offset, mem_idx);
                } else if dn_bytes == 2 {
                    op(g, if dn_signed { OP_i32_load16_s } else { OP_i32_load16_u });
                    emitMemArg(g, 1, offset, mem_idx);
                } else {
                    op(g, OP_i32_load);
                    emitMemArg(g, 2, offset, mem_idx);
                }
                lset(g, w(g, value, 0));
                return value, Error.none;
            }
            let _, payload_off, serr = g.types.sumTagInfo(ty);
            if serr != Error.none { return neverVal(), g.typeFailure(g.units[f.unit - 1], id); }
            let tag_loc = local32(g, f);
            lget(g, address);
            let tlerr = emitTagLoad(g, ty, offset);
            if tlerr != Error.none { return neverVal(), g.typeFailure(g.units[f.unit - 1], id); }
            lset(g, tag_loc);
            var non_empty: i64 = 0;
            var single_ci: i64 = 0;
            var single_pty: Ty = 0;
            for ci in 0..(cases.len as i64) {
                let pty = g.types.variant_payloads[cases.payloads + ci];
                let is_out, oerr = g.types.variantOutlined(ty, ci);
                let pb, pberr = flatBytes(g, f, pty, id);
                if pberr != Error.none { return neverVal(), pberr; }
                if (oerr == Error.none && is_out) || pb > 0 {
                    non_empty += 1;
                    single_ci = ci;
                    single_pty = pty;
                }
            }
            if non_empty == 0 {
                return valOf1(g, ty, tag_loc), Error.none;
            }
            let result, ferr = fresh(g, f, ty, id);
            if ferr != Error.none { return result, ferr; }
            lget(g, tag_loc);
            lset(g, w(g, result, 0));
            if non_empty == 1 {
                let is_out, oerr = g.types.variantOutlined(ty, single_ci);
                if oerr == Error.none && is_out {
                    let slots, slerr = g.types.layout(ty);
                    if slerr != Error.none { return neverVal(), g.typeFailure(g.units[f.unit - 1], id); }
                    lget(g, address);
                    loadI32(g, offset + payload_off);
                    if slots[1] == VT_i64 { op(g, OP_i64_extend_i32_u); }
                    lset(g, w(g, result, 1));
                    return result, Error.none;
                }
                let loaded, lerr = loadAt(g, f, address, offset + payload_off, single_pty, id);
                if lerr != Error.none { return neverVal(), lerr; }
                let perr2 = packVariantPayloadInto(g, f, ty, single_pty, loaded, result);
                if perr2 != Error.none { return neverVal(), g.typeFailure(g.units[f.unit - 1], id); }
                return result, Error.none;
            }
            // Payloads of nothing but whole words are at the same places for all constructors that have them, so that no
            // test is needed. What a smaller payload does not have is never looked at.
            var common: i64 = 0;
            for ci in 0..(cases.len as i64) {
                let words, error = payloadWords(g, f, ty, cases, ci, id);
                if error != Error.none { return neverVal(), error; }
                common = max(common, words);
            }
            for index in 0..common {
                lget(g, address);
                op(g, OP_i32_load);
                emitMemArg(g, 2, offset + payload_off + (index as u32) * 4, mem_idx);
                lset(g, w(g, result, index + 1));
            }
            for ci in 0..(cases.len as i64) {
                let pty = g.types.variant_payloads[cases.payloads + ci];
                let is_out, oerr = g.types.variantOutlined(ty, ci);
                let pb, pberr = flatBytes(g, f, pty, id);
                if pberr != Error.none { return neverVal(), pberr; }
                if !(oerr == Error.none && is_out) && pb == 0 { continue; }
                let words, werr = payloadWords(g, f, ty, cases, ci, id);
                if werr != Error.none { return neverVal(), werr; }
                if words >= 0 { continue; }
                let ctag = g.types.variant_tags[cases.tags + ci];
                lget(g, tag_loc);
                i32Const(g, ctag);
                op(g, OP_i32_eq);
                op(g, OP_if_); op(g, 0x40);
                if oerr == Error.none && is_out {
                    let slots, slerr = g.types.layout(ty);
                    if slerr != Error.none { return neverVal(), g.typeFailure(g.units[f.unit - 1], id); }
                    lget(g, address);
                    loadI32(g, offset + payload_off);
                    if slots[1] == VT_i64 { op(g, OP_i64_extend_i32_u); }
                    lset(g, w(g, result, 1));
                } else {
                    let loaded, lerr = loadAt(g, f, address, offset + payload_off, pty, id);
                    if lerr != Error.none { return neverVal(), lerr; }
                    let perr2 = packVariantPayloadInto(g, f, ty, pty, loaded, result);
                    if perr2 != Error.none { return neverVal(), g.typeFailure(g.units[f.unit - 1], id); }
                }
                op(g, OP_end);
            }
            return result, Error.none;
        },
        _ => {
            return loadPlainWords(g, f, address, offset, ty, id, mem_idx);
        },
    }
}
fn elementOf(g: Generator&, f: const Fn&, ty: Ty, id: u32) -> Ty, Error {
    match tagOf(g, ty) {
        array, packed, seq, view, ref, link => { return g.types.node(ty).a, Error.none; },
        _ => {
            g.failOpen(g.units[f.unit - 1], id);
            g.put("storage operation on a ");
            g.put(wasmty::tagName(tagOf(g, ty)));
            return 0, g.failClose();
        },
    }
}
fn memoryFillOp(g: Generator&) {
    op(g, OP_prefix_fc);
    uleb(g, 11);
    op(g, 0);
}
fn emitOffsetAddress(g: Generator&, f: const Fn&, base: u32, index: u32, step: u32) -> u32 {
    let idx_c, idx_k = constU32(f, index);
    if idx_k && idx_c.value == 0 {
        useConstU32(idx_c);
        let address = local32(g, f);
        lget(g, base);
        lset(g, address);
        return address;
    }
    let address = local32(g, f);
    lget(g, base);
    lget(g, index);
    if step == 2 {
        i32Const(g, 1);
        op(g, OP_i32_shl);
    } else if step == 4 {
        i32Const(g, 2);
        op(g, OP_i32_shl);
    } else if step == 8 {
        i32Const(g, 3);
        op(g, OP_i32_shl);
    } else if step == 16 {
        i32Const(g, 4);
        op(g, OP_i32_shl);
    } else if step != 1 {
        i32Const(g, step);
        op(g, OP_i32_mul);
    }
    op(g, OP_i32_add);
    lset(g, address);
    return address;
}
fn emitScaledBytes(g: Generator&, f: const Fn&, count: u32, step: u32) -> u32 {
    let bytes = local32(g, f);
    lget(g, count);
    if step == 2 {
        i32Const(g, 1);
        op(g, OP_i32_shl);
    } else if step == 4 {
        i32Const(g, 2);
        op(g, OP_i32_shl);
    } else if step == 8 {
        i32Const(g, 3);
        op(g, OP_i32_shl);
    } else if step == 16 {
        i32Const(g, 4);
        op(g, OP_i32_shl);
    } else if step != 1 {
        i32Const(g, step);
        op(g, OP_i32_mul);
    }
    lset(g, bytes);
    return bytes;
}
// A live slot has a stable entry address even when its backing store moves.
fn emitOwnerEntryUnchecked(g: Generator&, slot: u32) {
    let rt = g.runtime_();
    if rt.layout.flat_owners != 0 {
        lget(g, slot);
        i32Const(g, rt.layout.flat_owners);
    } else {
        lget(g, slot);
        i32Const(g, rt::owner_directory_shift);
        op(g, OP_i32_shr_u);
        i32Const(g, rt::ownerDirectoryMask());
        op(g, OP_i32_and);
        loadI32(g, rt.layout.owner_table);
        lget(g, slot);
        i32Const(g, rt::owner_block_mask);
        op(g, OP_i32_and);
    }
    op(g, OP_i32_add);
}
// Save the validated entry and optionally leave it on the stack for a load.
fn emitOwnerEntry(g: Generator&, f: Fn&, slot: u32, generation: u32, entry: u32, keep: bool = true) {
    if f.loop_depth == 0 {
        lget(g, slot);
        lget(g, generation);
        callf(g, g.runtime_().check);
        if keep { ltee(g, entry); } else { lset(g, entry); }
        return;
    }
    emitOwnerEntryUnchecked(g, slot);
    if wasm::trustOwners() {
        if keep { ltee(g, entry); } else { lset(g, entry); }
        return;
    }
    ltee(g, entry);
    loadI32(g, rt::entry_generation);
    lget(g, generation);
    op(g, OP_i32_ne);
    trap(g, f);
    if keep { lget(g, entry); }
}
// Checks an array and reads where its elements are. The start of the first owner block is part of each load, so that no
// address of the table entry has to be computed. checkedEntry does that for an array that changes.
fn checkFlatArray(g: Generator&, f: Fn&, slot: u32, generation: u32) -> u32, u32 {
    let first = g.runtime_().layout.flat_owners;
    let base = local32(g, f);
    let length = local32(g, f);
    if !wasm::trustOwners() {
        lget(g, slot);
        loadI32(g, first + rt::entry_generation);
        lget(g, generation);
        op(g, OP_i32_ne);
        trap(g, f);
    }
    lget(g, slot);
    loadI32(g, first + rt::entry_base);
    lset(g, base);
    lget(g, slot);
    loadI32(g, first + rt::entry_length);
    lset(g, length);
    recordCheckedGrow(f, slot, generation, 0xffffffff);
    return base, length;
}
// Different entry temporaries may meet at a join. Reconstruct the address
// lazily, without re-reading a generation already validated on every path.
fn checkedEntry(g: Generator&, f: Fn&, index: i64) -> u32 {
    let fact = f.checked_grows[index];
    if fact.entry != 0xffffffff { return fact.entry; }
    let entry = local32(g, f);
    emitOwnerEntryUnchecked(g, fact.slot);
    lset(g, entry);
    recordCheckedGrow(f, fact.slot, fact.generation, entry);
    return entry;
}
// An ordinary entry has at most capacity_mask bytes, even after pushes
// beyond max_elements. Guest slices are made within that storage. Neither
// a host descriptor nor single-shot transport supplies this guarantee.
fn recordStorageLengthLimit(g: Generator&, f: Fn&, container: Val, length: u32, step: u32 = 0) -> u32 {
    if wasm::singleShotEnabled() || findDirectArrayBySlot(f, w(g, container, 0)) >= 0 { return 0xffffffff; }
    let tag = tagOf(g, container.ty);
    var limit = rt::capacity_mask;
    if tag == wasmty::Tag.array {
        var width = step;
        if width == 0 {
            let bytes, err = g.types.flatBytes(g.types.node(container.ty).a);
            if err != Error.none { return 0xffffffff; }
            width = if bytes == 0 { 4 } else { bytes };
        }
        limit = rt::capacity_mask / width;
    } else if tag != wasmty::Tag.view || viewMemKind(g, f, container) != 0 {
        return 0xffffffff;
    }
    recordTighterConstMask(f, length, limit);
    return limit;
}
// Use the representation bound directly too. The scalar fact table is
// bounded and may already be full in a large inlined function.
fn storageLengthUpper(g: Generator&, f: Fn&, container: Val, length: u32, step: u32) -> u32 {
    let limit = recordStorageLengthLimit(g, f, container, length, step);
    let upper = peekScalarUpper(f, length);
    if upper < limit { return upper; }
    return limit;
}
fn ensureCheckedArray(g: Generator&, f: Fn&, container: Val) -> u32, u32 {
    let slot = w(g, container, 0);
    let da_idx = findDirectArrayBySlot(f, slot);
    if da_idx >= 0 && !isDirectNonAos(f.direct_arrays[da_idx]) {
        return f.direct_arrays[da_idx].base, f.direct_arrays[da_idx].len_local;
    }
    let generation = w(g, container, 1);
    if f.append_slot != 0xffffffff && f.append_limit == 0xffffffff &&
        tagOf(g, container.ty) == wasmty::Tag.array &&
        slot == f.append_slot && generation == f.append_generation {
        let len_snap = local32(g, f);
        lget(g, f.append_length);
        lset(g, len_snap);
        let _ = recordStorageLengthLimit(g, f, container, len_snap);
        return f.append_base, len_snap;
    }
    let view = findWorkerV(g, f, slot, generation);
    if view >= 0 { return g.s.worker_facts[view].base, g.s.worker_facts[view].length; }
    let wr = findWorkerR(g, f, slot, generation);
    if wr >= 0 {
        return g.s.worker_facts[wr].base, g.s.worker_facts[wr].length;
    }
    let cp_idx = findCheckedPoolByHandle(f, slot, generation);
    if cp_idx >= 0 && f.checked_pools[cp_idx].base != 0xffffffff {
        let cp = f.checked_pools[cp_idx];
        if cp.exact_length != 0xffffffff && !isAnyConstU32(f, cp.length) { recordConstU32(f, cp.length, cp.exact_length); }
        return cp.base, cp.length;
    }
    let cached = findCheckedArray(f, slot, generation);
    if cached >= 0 {
        let entry = f.checked_arrays[cached];
        return entry.base, entry.length;
    }
    let wm = findWorkerM(g, f, slot, generation);
    let cg = if wm >= 0 { -1 } else { findCheckedGrow(f, slot, generation) };
    var entry: u32 = 0;
    if wm < 0 && cg < 0 && cp_idx < 0 && g.runtime_().layout.flat_owners != 0 {
        let base, length = checkFlatArray(g, f, slot, generation);
        recordCheckedArray(f, slot, generation, base, length);
        if tagOf(g, container.ty) == wasmty::Tag.array {
            let _ = recordStorageLengthLimit(g, f, container, length);
        }
        return base, length;
    }
    if wm >= 0 {
        entry = g.s.worker_facts[wm].entry;
        lget(g, entry);
    } else if cg >= 0 {
        entry = checkedEntry(g, f, cg);
        lget(g, entry);
    } else if cp_idx >= 0 {
        entry = local32(g, f);
        emitOwnerEntryUnchecked(g, slot);
        ltee(g, entry);
        recordCheckedGrow(f, slot, generation, entry);
    } else {
        entry = local32(g, f);
        emitOwnerEntry(g, f, slot, generation, entry);
        recordCheckedGrow(f, slot, generation, entry);
    }
    let base = local32(g, f);
    let length = local32(g, f);
    loadI32(g, rt::entry_base);
    lset(g, base);
    lget(g, entry);
    loadI32(g, rt::entry_length);
    lset(g, length);
    recordCheckedArray(f, slot, generation, base, length);
    if tagOf(g, container.ty) == wasmty::Tag.array {
        let _ = recordStorageLengthLimit(g, f, container, length);
    }
    if cp_idx >= 0 && f.checked_pools[cp_idx].exact_length != 0xffffffff {
        recordConstU32(f, length, f.checked_pools[cp_idx].exact_length);
    }
    if cp_idx >= 0 && f.checked_pools[cp_idx].depth == f.depth {
        f.checked_pools[cp_idx].base = base;
        f.checked_pools[cp_idx].length = length;
    }
    return base, length;
}
// Use unused transport backing for a top-level result candidate. Retain the
// original stack reservation, so future allocations see the original budget.
fn emitResponseAllocation(g: Generator&, f: Fn&, bytes: u32, base: u32) {
    let rt = g.runtime_();
    lget(g, bytes);
    callf(g, rt.stack);
    lset(g, base);
    let done = open(g, f, OP_block);
    gget(g, rt.response_packet);
    br(g, f, OP_br_if, done);
    lget(g, bytes);
    i32Const(g, 256);
    op(g, OP_i32_lt_u);
    br(g, f, OP_br_if, done);
    lget(g, bytes);
    i32Const(g, rt.layout.transport_end - rt.layout.transport_base - 7);
    op(g, OP_i32_gt_u);
    br(g, f, OP_br_if, done);
    let size = local32(g, f);
    lget(g, bytes);
    i32Const(g, 7);
    op(g, OP_i32_add);
    i32Const(g, 0xfffffffc);
    op(g, OP_i32_and);
    lset(g, size);
    lget(g, size);
    gget(g, rt.transport_top);
    gget(g, rt.transport_base);
    op(g, OP_i32_sub);
    op(g, OP_i32_add);
    let tail_end = local32(g, f);
    ltee(g, tail_end);
    gget(g, rt.transport_cap);
    op(g, OP_i32_le_u);
    lget(g, tail_end);
    i32Const(g, rt.layout.transport_end - rt.layout.transport_base);
    op(g, OP_i32_le_u);
    op(g, OP_i32_and);
    let tail = open(g, f, OP_if_);
    gget(g, rt.transport_top);
    gset(g, rt.response_packet);
    gget(g, rt.response_packet);
    i32Const(g, 4);
    op(g, OP_i32_add);
    lset(g, base);
    br(g, f, OP_br, done);
    close(g, f);
    // Look in the cached pool for one exact or larger reusable class first.
    let cls = local32(g, f);
    let head = local32(g, f);
    let cached_base = local32(g, f);
    i32Const(g, 32);
    lget(g, size);
    i32Const(g, 1);
    op(g, OP_i32_sub);
    op(g, OP_i32_clz);
    op(g, OP_i32_sub);
    lset(g, cls);
    let uncached = open(g, f, OP_block);
    let search = open(g, f, OP_loop);
    lget(g, cls);
    i32Const(g, 31);
    op(g, OP_i32_ge_u);
    br(g, f, OP_br_if, uncached);
    lget(g, cls);
    i32Const(g, 2);
    op(g, OP_i32_shl);
    i32Const(g, rt.layout.transport_free_lists);
    op(g, OP_i32_add);
    ltee(g, head);
    loadI32(g);
    ltee(g, cached_base);
    let have = open(g, f, OP_if_);
    lget(g, head);
    lget(g, cached_base);
    loadI32(g);
    storeI32(g);
    lget(g, cached_base);
    gset(g, rt.response_packet);
    i32Const(g, 1);
    lget(g, cls);
    op(g, OP_i32_shl);
    gset(g, rt.response_bank_cap);
    lget(g, cached_base);
    i32Const(g, 4);
    op(g, OP_i32_add);
    lset(g, base);
    br(g, f, OP_br, done);
    close(g, f);
    lget(g, cls);
    i32Const(g, 1);
    op(g, OP_i32_add);
    lset(g, cls);
    br(g, f, OP_br, search);
    close(g, f);
    close(g, f);
    // At the start of a stack chunk, the last header word is available
    // for the packet length. Keep the stack alive when publishing it.
    lget(g, base);
    gget(g, rt.stack_chunk);
    i32Const(g, rt::stack_header_bytes);
    op(g, OP_i32_add);
    op(g, OP_i32_ne);
    br(g, f, OP_br_if, done);
    lget(g, base);
    i32Const(g, 4);
    op(g, OP_i32_sub);
    gset(g, rt.response_packet);
    close(g, f);
}
fn emitResponseArrayBase(g: Generator&, bytes: u32, base: u32) {
    lget(g, bytes);
    callf(g, g.runtime_().response_allocate);
    lset(g, base);
}
fn guardAllocationCount(g: Generator&, f: Fn&, length: u32, step: u32) {
    let max_count = if step > 0 && rt::capacity_mask / step < rt::max_elements { rt::capacity_mask / step } else { rt::max_elements };
    if !scalarAtMost(f, length, max_count) {
        lget(g, length);
        i32Const(g, max_count);
        op(g, OP_i32_gt_u);
        trap(g, f);
        recordTighterConstMask(f, length, max_count);
    }
}

// A fresh fixed array without zero-filling: caller overwrites all `length` elements.
fn createUninit(g: Generator&, f: Fn&, ty: Ty, length: u32, id: u32, proven_len: bool = false) -> Val, u32, Error {
    if tagOf(g, ty) != wasmty::Tag.array {
        let handle, error = create(g, f, ty, length, id);
        if error != Error.none { return handle, 0, error; }
        let base = baseOf(g, f, handle);
        return handle, base, Error.none;
    }
    let rt = g.runtime_();
    noteAllocation(f);
    let element, error = elementOf(g, f, ty, id);
    if error != Error.none { return neverVal(), 0, error; }
    let step, error = stride(g, f, element, id);
    if error != Error.none { return neverVal(), 0, error; }
    if !proven_len { guardAllocationCount(g, f, length, step); }
    let bytes = emitScaledBytes(g, f, length, step);
    let base = local32(g, f);
    var handle = neverVal();
    if f.response_allocation == id && id != 0 && f.inline_depth == 0 {
        emitResponseArrayBase(g, bytes, base);
        lget(g, base);
        lget(g, length);
        lget(g, bytes);
        callf(g, rt.open);
        let h, perr = pop(g, f, ty, id);
        if perr != Error.none { return h, 0, perr; }
        handle = h;
    } else {
        lget(g, bytes);
        lget(g, length);
        callf(g, rt.open_array);
        lset(g, base);
        let h, perr = pop(g, f, ty, id);
        if perr != Error.none { return h, 0, perr; }
        handle = h;
    }
    recordAllocatedOwner(g, f, handle);
    recordCheckedArray(f, w(g, handle, 0), w(g, handle, 1), base, length);
    return handle, base, Error.none;
}
// open_array, open_heap and create_empty all install the returned
// generation, even for zero elements. Materialize the entry only on use.
fn recordAllocatedOwner(g: const Generator&, f: Fn&, handle: Val) {
    recordMutable(g, f, handle);
    recordCheckedGrow(f, w(g, handle, 0), w(g, handle, 1), 0xffffffff);
}
fn ensureCheckedGrow(g: Generator&, f: Fn&, container: Val) -> u32 {
    let slot = w(g, container, 0);
    let generation = w(g, container, 1);
    let wm = findWorkerM(g, f, slot, generation);
    if wm >= 0 { return g.s.worker_facts[wm].entry; }
    let cached = findCheckedGrow(f, slot, generation);
    if cached >= 0 { return checkedEntry(g, f, cached); }
    let entry = local32(g, f);
    if findCheckedPoolByHandle(f, slot, generation) >= 0 {
        emitOwnerEntryUnchecked(g, slot);
        lset(g, entry);
    } else {
        emitOwnerEntry(g, f, slot, generation, entry, false);
    }
    recordCheckedGrow(f, slot, generation, entry);
    return entry;
}
// A fresh owner of `ty` (a container) with `length` zeroed elements.
fn create(g: Generator&, f: Fn&, ty: Ty, length: u32, id: u32) -> Val, Error {
    let rt = g.runtime_();
    if tagOf(g, ty) == wasmty::Tag.array && scalarAtMost(f, length, 0) {
        return createEmpty(g, f, ty, id);
    }
    noteAllocation(f);
    let element, error = elementOf(g, f, ty, id);
    if error != Error.none { return neverVal(), error; }
    lget(g, length);
    let step, error = stride(g, f, element, id);
    if error != Error.none { return neverVal(), error; }
    i32Const(g, step);
    i32Const(g, 0);
    callf(g, rt.create);
    let handle, error = pop(g, f, ty, id);
    if error != Error.none { return handle, error; }
    recordAllocatedOwner(g, f, handle);
    return handle, Error.none;
}
// A fresh owner of `ty` (a container) without elements. It gets its storage when it grows.
fn createEmpty(g: Generator&, f: Fn&, ty: Ty, id: u32) -> Val, Error {
    noteAllocation(f);
    callf(g, g.runtime_().create_empty);
    let handle, error = pop(g, f, ty, id);
    if error != Error.none { return handle, error; }
    recordAllocatedOwner(g, f, handle);
    // runtime.create_empty installs the aligned empty base and length zero.
    // Keep both in CheckedArray so all resize invalidations apply together.
    let length = constLocal(g, f, 0);
    recordConstU32(f, length, 0);
    recordCheckedArray(f, w(g, handle, 0), w(g, handle, 1), constLocal(g, f, 16), length);
    return handle, Error.none;
}
// The address of element 0 of an owner handle.
fn baseOf(g: Generator&, f: Fn&, handle: Val) -> u32 {
    let htag = tagOf(g, handle.ty);
    if htag == wasmty::Tag.array || htag == wasmty::Tag.packed || htag == wasmty::Tag.seq || htag == wasmty::Tag.view {
        let base, _ = ensureCheckedArray(g, f, handle);
        return base;
    }
    let check = g.runtime_().check;
    let base = local32(g, f);
    lget(g, w(g, handle, 0));
    lget(g, w(g, handle, 1));
    callf(g, check);
    loadI32(g, rt::entry_base);
    lset(g, base);
    return base;
}
fn lengthOf(g: Generator&, f: Fn&, container: Val, id: u32) -> u32, Error {
    if tagOf(g, container.ty) == wasmty::Tag.view {
        let length = w(g, container, 3);
        let _ = recordStorageLengthLimit(g, f, container, length);
        return length, Error.none;
    }
    if tagOf(g, container.ty) == wasmty::Tag.array {
        let da_idx = findDirectArrayBySlot(f, w(g, container, 0));
        if da_idx >= 0 {
            let length = f.direct_arrays[da_idx].len_local;
            let _ = recordStorageLengthLimit(g, f, container, length);
            return length, Error.none;
        }
    }
    if tagOf(g, container.ty) == wasmty::Tag.array || tagOf(g, container.ty) == wasmty::Tag.packed || tagOf(g, container.ty) == wasmty::Tag.seq {
        let _, length = ensureCheckedArray(g, f, container);
        // Also cover cached lengths and the checked read-worker ABI.
        let _ = recordStorageLengthLimit(g, f, container, length);
        return length, Error.none;
    }
    let length_function = g.runtime_().length;
    let element, error = elementOf(g, f, container.ty, id);
    if error != Error.none { return 0, error; }
    let length = local32(g, f);
    lget(g, w(g, container, 0));
    lget(g, w(g, container, 1));
    callf(g, length_function);
    lset(g, length);
    return length, Error.none;
}
// When the module uses `fork`, journals `[address + offset .. + bytes]`
// before mutating an owner opened before the active `fork` or a persistent owner.
fn recordBeforeWrite(g: Generator&, f: Fn&, slot_local: u32, address: u32, offset: u32, bytes: u32) {
    if !g.s.has_rt || !mayFork(g, f) || bytes == 0 { return; }
    let rt = g.runtime_();
    gget(g, rt.fork_depth);
    i32Const(g, 0);
    op(g, OP_i32_ne);
    lget(g, slot_local);
    gget(g, rt.fork_owner_mark);
    op(g, OP_i32_lt_u);
    lget(g, slot_local);
    i32Const(g, rt.layout.persistent_split);
    op(g, OP_i32_ge_u);
    op(g, OP_i32_or);
    op(g, OP_i32_and);
    let opened = open(g, f, OP_if_);
    lget(g, address);
    if offset != 0 {
        i32Const(g, offset);
        op(g, OP_i32_add);
    }
    i32Const(g, bytes);
    callf(g, rt.undo_record);
    close(g, f);
}
fn recordBeforeWriteBytes(g: Generator&, f: Fn&, slot_local: u32, address: u32, bytes_local: u32) {
    if !g.s.has_rt || !mayFork(g, f) { return; }
    let rt = g.runtime_();
    gget(g, rt.fork_depth);
    i32Const(g, 0);
    op(g, OP_i32_ne);
    lget(g, slot_local);
    gget(g, rt.fork_owner_mark);
    op(g, OP_i32_lt_u);
    lget(g, slot_local);
    i32Const(g, rt.layout.persistent_split);
    op(g, OP_i32_ge_u);
    op(g, OP_i32_or);
    op(g, OP_i32_and);
    let opened = open(g, f, OP_if_);
    lget(g, address);
    lget(g, bytes_local);
    callf(g, rt.undo_record);
    close(g, f);
}
fn checkViewExtent(g: Generator&, f: Fn&, start: u32, length: u32, backing_length: u32, id: u32) {
    lget(g, start);
    lget(g, backing_length);
    op(g, OP_i32_gt_u);
    lget(g, length);
    lget(g, backing_length);
    lget(g, start);
    op(g, OP_i32_sub);
    op(g, OP_i32_gt_u);
    op(g, OP_i32_or);
    trapBounds(g, f, id);
}
fn ensureViewExtent(g: Generator&, f: Fn&, slot: u32, generation: u32, start: u32, length: u32, backing_length: u32, id: u32, nonempty: bool = false) {
    if findProvenView(f, slot, generation, start, length, nonempty) >= 0 { return; }
    if findCheckedAffine(f, start, length, 0, backing_length) >= 0 {
        recordProvenView(f, slot, generation, start, length);
        return;
    }
    let cs, ks = constU32(f, start);
    if ks && cs.value == 0 {
        if length == backing_length || provesUnsignedLe(f, length, backing_length) {
            useConstU32(cs);
            recordProvenView(f, slot, generation, start, length);
            return;
        }
        let cvl, kvl = constU32(f, length);
        let cal, kal = constU32(f, backing_length);
        if kvl && kal && cvl.value <= cal.value {
            useConstU32(cs);
            useConstU32(cvl);
            useConstU32(cal);
            recordProvenView(f, slot, generation, start, length);
            return;
        }
    }
    checkViewExtent(g, f, start, length, backing_length, id);
    recordProvenView(f, slot, generation, start, length);
}

// Only after a successful index/window check or inside a vlen != 0 arm.
// The parameter precheck validated the generation there too. Its base may
// have moved, so rebuild the entry and reload the current metadata.
fn nonemptyViewBacking(g: Generator&, f: Fn&, view: Val) -> u32, u32 {
    let slot = w(g, view, 0);
    let gen = w(g, view, 1);
    let pv = findProvenView(f, slot, gen, w(g, view, 2), w(g, view, 3), true);
    if pv >= 0 && !mayFork(g, f) && slot != gen {
        recordCheckedGrow(f, slot, gen, 0xffffffff);
    }
    return ensureCheckedArray(g, f, view);
}
fn ensureCheckedGuestView(g: Generator&, f: Fn&, view: Val, step: u32, id: u32) -> u32 {
    let slot = w(g, view, 0);
    let gen = w(g, view, 1);
    let worker = findWorkerV(g, f, slot, gen);
    if worker >= 0 { return g.s.worker_facts[worker].base; }
    let cv = findCheckedView(f, slot, gen, w(g, view, 2), w(g, view, 3));
    if cv >= 0 { return f.checked_views[cv].base; }
    return precheckGuestView(g, f, view, step, id);
}
fn precheckGuestView(g: Generator&, f: Fn&, view: Val, step: u32, id: u32, borrowed_param: bool = false) -> u32 {
    let slot = w(g, view, 0);
    let gen = w(g, view, 1);
    let start = w(g, view, 2);
    let length = w(g, view, 3);
    let array = findCheckedArray(f, slot, gen);
    let proven = array >= 0 && findProvenView(f, slot, gen, start, length, true) >= 0;
    let base = constLocal(g, f, 0);
    lget(g, length);
    let filled = open(g, f, OP_if_);
    var arr_base: u32 = 0;
    if proven {
        arr_base = f.checked_arrays[array].base;
    } else {
        var arr_len: u32 = 0;
        arr_base, arr_len = nonemptyViewBacking(g, f, view);
        ensureViewExtent(g, f, slot, gen, start, length, arr_len, id, true);
    }
    lget(g, emitOffsetAddress(g, f, arr_base, start, step));
    lset(g, base);
    close(g, f);
    recordCheckedView(f, slot, gen, start, length, base);
    recordProvenView(f, slot, gen, start, length, true, borrowed_param);
    return base;
}

// The checked address of element `index` (a local) of a container or view;
// views check their own range first.
fn elementAddress(g: Generator&, f: Fn&, container: Val, index: u32, id: u32, container_core_ty: TId = 0, cache_elem: bool = false, proven_index: bool = false) -> u32, Error {
    let element, error = elementOf(g, f, container.ty, id);
    if error != Error.none { return 0, error; }
    let step, error = stride(g, f, element, id);
    if error != Error.none { return 0, error; }
    let range = f.checked_range;
    if tagOf(g, container.ty) == wasmty::Tag.array {
        let slot = w(g, container, 0);
        let gen = w(g, container, 1);
        if cache_elem {
            let cached_elem = findCheckedElem(f, slot, gen, index, step);
            if cached_elem >= 0 {
                return f.checked_elems[cached_elem].address, Error.none;
            }
        }
        let base, len = ensureCheckedArray(g, f, container);
        var arr_len_ty: TId = 0;
        var known_min_len: u32 = g.types.containerMinLen(container.ty);
        if container_core_ty != 0 {
            let cm .= g.units[f.unit - 1];
            arr_len_ty = coreSizedLength(cm, container_core_ty);
            let slen, has_slen = coreSizedLengthConst(cm, container_core_ty);
            if has_slen {
                if slen > known_min_len { known_min_len = slen; }
            } else {
                let min_opt = storage::minLengthOf(cm.types, container_core_ty);
                if min_opt.present && min_opt.value > known_min_len { known_min_len = min_opt.value; }
            }
        }
        var in_bounds = proven_index || isProvenAccess(f, id);
        if !in_bounds && known_min_len >= 1 {
            let position, known_position = constU32(f, index);
            if known_position && position.value < known_min_len {
                useConstU32(position);
                in_bounds = true;
            } else {
                let cm = findCheckedMask(f, index);
                if cm >= 0 && f.checked_masks[cm].has_const && f.checked_masks[cm].max_const < known_min_len {
                    in_bounds = true;
                } else {
                    let ca = findCheckedAdd(f, index);
                    if ca >= 0 {
                        let add_e = f.checked_adds[ca];
                        if add_e.neg && add_e.base == 0xffffffff && add_e.idx == len && add_e.c >= 1 && add_e.c <= known_min_len {
                            in_bounds = true;
                        }
                    }
                }
            }
        }
        if index == range.index && !range.is_view {
            if range.slot != 0xffffffff && slot == range.slot && gen == range.generation {
                in_bounds = true;
            } else if range.end_local != 0xffffffff && provesUnsignedLe(f, range.end_local, len) {
                in_bounds = true;
            } else if range.length_ty != 0 && arr_len_ty != 0 {
                let m .= g.units[f.unit - 1];
                if sameSizedLength(m, range.length_ty, arr_len_ty) {
                    in_bounds = true;
                }
            }
        }
        if !in_bounds {
            let length, known_length = constU32(f, len);
            if known_length {
                let position, known_position = constU32(f, index);
                if known_position && position.value < length.value {
                    useConstU32(position);
                    in_bounds = true;
                } else if index == range.index && !range.is_view && range.end_local != 0xffffffff {
                    let end, known_end = constU32(f, range.end_local);
                    if known_end && end.value <= length.value {
                        useConstU32(end);
                        in_bounds = true;
                    }
                }
                if in_bounds { useConstU32(length); }
            }
        }
        if !in_bounds && findCheckedBound(f, index, len) >= 0 {
            in_bounds = true;
        }
        if !in_bounds {
            // If `index` is constant `0` and ANY `x < b <= len` is already known, then `len >= 1` (`0 < len`).
            let pos0, known_pos0 = constU32(f, index);
            if known_pos0 && pos0.value != 0xffffffff && findCheckedGeConst(f, len, pos0.value + 1) {
                useConstU32(pos0);
                in_bounds = true;
            } else if known_pos0 && pos0.value == 0 {
                var bi = f.checked_bounds_len;
                while bi > 0 {
                    bi -= 1;
                    let be = f.checked_bounds[bi];
                    if be.bound != 0xffffffff && provesUnsignedLe(f, be.bound, len) {
                        useConstU32(pos0);
                        in_bounds = true;
                        break;
                    }
                }
            }
        }
        if !in_bounds && arr_len_ty != 0 && findCheckedSizedBound(g.units[f.unit - 1], f, index, arr_len_ty) {
            in_bounds = true;
        }
        if !in_bounds {
            let cm = findCheckedMask(f, index);
            if cm >= 0 {
                let entry = f.checked_masks[cm];
                if entry.max_local != 0xffffffff && findCheckedBound(f, entry.max_local, len) >= 0 {
                    in_bounds = true;
                } else if entry.has_const {
                    let clen, known_len = constU32(f, len);
                    if known_len && entry.max_const < clen.value {
                        useConstU32(clen);
                        in_bounds = true;
                    }
                }
            }
        }
        if !in_bounds {
            let ca = findCheckedAdd(f, index);
            if ca >= 0 {
                let add_e = f.checked_adds[ca];
                if !add_e.neg {
                    if !range.is_view && range.end_local != 0xffffffff && add_e.idx == range.index {
                        if add_e.base == 0xffffffff && add_e.c == 1 && findCheckedBound(f, range.end_local, len) >= 0 {
                            in_bounds = true;
                        } else if findCheckedAffine(f, add_e.base, range.end_local, add_e.c, len) >= 0 {
                            in_bounds = true;
                        } else if add_e.base == 0xffffffff {
                            let clen, klen = constU32(f, len);
                            let cend, kend = constU32(f, range.end_local);
                            if klen && kend && (cend.value as u64) + (add_e.c as u64) <= (clen.value as u64) {
                                useConstU32(clen);
                                useConstU32(cend);
                                in_bounds = true;
                            }
                        }
                    }
                    // General `idx + 1 < len` whenever `idx < b` and `b < len` (no overflow possible).
                    if !in_bounds && add_e.base == 0xffffffff && add_e.c == 1 {
                        var bi = f.checked_bounds_len;
                        while bi > 0 {
                            bi -= 1;
                            let be = f.checked_bounds[bi];
                            if be.index == add_e.idx && be.bound != 0xffffffff && findCheckedBound(f, be.bound, len) >= 0 {
                                in_bounds = true;
                                break;
                            }
                        }
                        if !in_bounds {
                            let cm = findCheckedMask(f, add_e.idx);
                            if cm >= 0 && f.checked_masks[cm].max_local != 0xffffffff {
                                let mloc = f.checked_masks[cm].max_local;
                                var si = f.checked_sub1_len;
                                while si > 0 {
                                    si -= 1;
                                    let se = f.checked_sub1[si];
                                    if se.res == mloc && findCheckedBound(f, se.res, se.src) >= 0 && findCheckedBound(f, se.src, len) >= 0 {
                                        in_bounds = true;
                                        break;
                                    }
                                }
                            }
                        }
                    }
                    // General `base + idx + c < len` whenever `idx < b` and `CheckedAffineBound(base, b, c, len)` holds.
                    if !in_bounds && add_e.base != 0xffffffff {
                        var bi = f.checked_bounds_len;
                        while bi > 0 {
                            bi -= 1;
                            let be = f.checked_bounds[bi];
                            if be.index == add_e.idx && be.bound != 0xffffffff &&
                                findCheckedAffine(f, add_e.base, be.bound, add_e.c, len) >= 0 {
                                in_bounds = true;
                                break;
                            }
                        }
                    }
                } else if add_e.base == 0xffffffff && add_e.c == 1 && findCheckedBound(f, 0xfffffffe, add_e.idx) >= 0 {
                    // `idx - 1 < len` when `idx >= 1` and `idx < len` (no underflow).
                    if findCheckedBound(f, add_e.idx, len) >= 0 {
                        in_bounds = true;
                    } else if !range.is_view && range.end_local != 0xffffffff && add_e.idx == range.index &&
                        (len == range.end_local || provesUnsignedLe(f, range.end_local, len)) {
                        in_bounds = true;
                    }
                } else if add_e.base != 0xffffffff && add_e.c == 1 && findCheckedBound(f, 0xfffffffe, add_e.idx) >= 0 {
                    // `(base + idx) - 1 < len` when `idx >= 1` and `base + idx < len` (no underflow or overflow).
                    if !range.is_view && range.end_local != 0xffffffff && add_e.idx == range.index &&
                        findCheckedAffine(f, add_e.base, range.end_local, 0, len) >= 0 {
                        in_bounds = true;
                    } else {
                        var bi = f.checked_bounds_len;
                        while bi > 0 {
                            bi -= 1;
                            let be = f.checked_bounds[bi];
                            if be.index == add_e.idx && be.bound != 0xffffffff &&
                                findCheckedAffine(f, add_e.base, be.bound, 0, len) >= 0 {
                                in_bounds = true;
                                break;
                            }
                        }
                    }
                }
            }
        }
        reportDecision(g, f, id, "array-index", if in_bounds { "proven" } else { "dynamic" },
            if in_bounds { "validated-bound" } else { "unknown-index-or-length" });
        if !in_bounds {
            lget(g, index);
            lget(g, len);
            op(g, OP_i32_ge_u);
            trapBounds(g, f, id);
            recordCheckedBoundSized(f, index, len, arr_len_ty);
            // Only normal fallthrough validates a minimum for this exact
            // length local. It expires with the guard or owner version.
            let pos, known = constU32(f, index);
            if known && pos.value != 0xffffffff {
                recordCheckedGeConst(f, len, pos.value + 1, pos.unit, pos.node);
            }
        }
        let addr = emitOffsetAddress(g, f, base, index, step);
        if cache_elem { recordCheckedElem(f, slot, gen, index, step, addr); }
        return addr, Error.none;
    }
    if tagOf(g, container.ty) == wasmty::Tag.view &&
        range.is_view && range.slot != 0xffffffff && index == range.index &&
        w(g, container, 0) == range.slot && w(g, container, 1) == range.generation &&
        w(g, container, 2) == range.view_start && w(g, container, 3) == range.end_local {
        if range.trusted_view {
            return emitOffsetAddress(g, f, range.base, index, step), Error.none;
        }
        let address = local32(g, f);
        lget(g, range.base);
        let fast = open(g, f, OP_if_);
        let fast_addr = emitOffsetAddress(g, f, range.base, index, step);
        lget(g, fast_addr);
        lset(g, address);
        popCheckedArraysAt(f, fast);
        op(g, OP_else_);
        // The loop header already guaranteed `index < range.end_local == w(container, 3)`.
        // Still resolve slot, generation, and live backing bounds via runtime.address.
        let position = local32(g, f);
        lget(g, w(g, container, 2));
        lget(g, index);
        op(g, OP_i32_add);
        lset(g, position);
        lget(g, w(g, container, 0));
        lget(g, w(g, container, 1));
        lget(g, position);
        i32Const(g, step);
        callf(g, g.runtime_().address);
        lset(g, address);
        close(g, f);
        return address, Error.none;
    }
    var position = index;
    if tagOf(g, container.ty) == wasmty::Tag.view {
        let slot = w(g, container, 0);
        let gen = w(g, container, 1);
        let vstart = w(g, container, 2);
        let vlen = w(g, container, 3);
        var in_bounds = proven_index || isProvenAccess(f, id);
        if !in_bounds {
            var known_min_v: u32 = g.types.containerMinLen(container.ty);
            if container_core_ty != 0 {
                let cm_v .= g.units[f.unit - 1];
                let slen_v, has_slen_v = coreSizedLengthConst(cm_v, container_core_ty);
                if has_slen_v && slen_v > known_min_v { known_min_v = slen_v; }
                let min_opt = storage::minLengthOf(cm_v.types, container_core_ty);
                if min_opt.present && min_opt.value > known_min_v { known_min_v = min_opt.value; }
            }
            if known_min_v >= 1 {
                let pos_c, known_pos = constU32(f, index);
                if known_pos && pos_c.value < known_min_v {
                    useConstU32(pos_c);
                    in_bounds = true;
                } else {
                    let cm_idx = findCheckedMask(f, index);
                    if cm_idx >= 0 && f.checked_masks[cm_idx].has_const && f.checked_masks[cm_idx].max_const < known_min_v {
                        in_bounds = true;
                    } else {
                        let ca = findCheckedAdd(f, index);
                        if ca >= 0 {
                            let add_e = f.checked_adds[ca];
                            if add_e.neg && add_e.base == 0xffffffff && add_e.idx == vlen && add_e.c >= 1 && add_e.c <= known_min_v {
                                in_bounds = true;
                            }
                        }
                    }
                }
            }
        }
        if index == range.index && range.end_local != 0xffffffff {
            if vlen == range.end_local || findCheckedLe(f, range.end_local, vlen) >= 0 || findCheckedBound(f, range.end_local, vlen) >= 0 {
                in_bounds = true;
            } else {
                var si = f.checked_sub1_len;
                while si > 0 {
                    si -= 1;
                    let se = f.checked_sub1[si];
                    if se.res == range.end_local && findCheckedBound(f, se.res, se.src) >= 0 &&
                        (se.src == vlen || findCheckedLe(f, se.src, vlen) >= 0 || findCheckedBound(f, se.src, vlen) >= 0) {
                        in_bounds = true;
                        break;
                    }
                }
            }
        }
        if !in_bounds && findCheckedBound(f, index, vlen) >= 0 {
            in_bounds = true;
        }
        if !in_bounds {
            let ca = findCheckedAdd(f, index);
            if ca >= 0 {
                let add_e = f.checked_adds[ca];
                if !add_e.neg && add_e.base == 0xffffffff && add_e.c == 1 {
                    if range.end_local != 0xffffffff && add_e.idx == range.index &&
                        (findCheckedBound(f, range.end_local, vlen) >= 0 ||
                            (findCheckedSub1(f, range.end_local, vlen) >= 0 && findCheckedBound(f, range.end_local, vlen) >= 0)) {
                        in_bounds = true;
                    }
                    if !in_bounds && range.end_local != 0xffffffff && add_e.idx == range.index {
                        var si = f.checked_sub1_len;
                        while si > 0 {
                            si -= 1;
                            let se = f.checked_sub1[si];
                            if se.res == range.end_local && findCheckedBound(f, se.res, se.src) >= 0 &&
                                (se.src == vlen || findCheckedLe(f, se.src, vlen) >= 0 || findCheckedBound(f, se.src, vlen) >= 0) {
                                in_bounds = true;
                                break;
                            }
                        }
                    }
                } else if add_e.neg && add_e.base == 0xffffffff && add_e.c == 1 &&
                    findCheckedBound(f, 0xfffffffe, add_e.idx) >= 0 {
                    if findCheckedBound(f, add_e.idx, vlen) >= 0 {
                        in_bounds = true;
                    } else if range.end_local != 0xffffffff && add_e.idx == range.index {
                        if vlen == range.end_local || findCheckedLe(f, range.end_local, vlen) >= 0 || findCheckedBound(f, range.end_local, vlen) >= 0 {
                            in_bounds = true;
                        } else {
                            var si = f.checked_sub1_len;
                            while si > 0 {
                                si -= 1;
                                let se = f.checked_sub1[si];
                                if se.res == range.end_local && findCheckedBound(f, se.res, se.src) >= 0 &&
                                    (se.src == vlen || findCheckedLe(f, se.src, vlen) >= 0 || findCheckedBound(f, se.src, vlen) >= 0) {
                                    in_bounds = true;
                                    break;
                                }
                            }
                        }
                    }
                }
            }
        }
        if !in_bounds {
            let clen, klen = constU32(f, vlen);
            if klen {
                let cpos, kpos = constU32(f, index);
                if kpos && cpos.value < clen.value {
                    useConstU32(cpos);
                    useConstU32(clen);
                    in_bounds = true;
                } else {
                    let cm = findCheckedMask(f, index);
                    if cm >= 0 && f.checked_masks[cm].has_const && f.checked_masks[cm].max_const < clen.value {
                        useConstU32(clen);
                        in_bounds = true;
                    }
                }
            }
        }
        if !in_bounds {
            lget(g, index);
            lget(g, vlen);
            op(g, OP_i32_ge_u);
            trapBounds(g, f, id);
            recordCheckedBound(f, index, vlen);
        }
        let worker = findWorkerV(g, f, slot, gen);
        if worker >= 0 { return emitOffsetAddress(g, f, g.s.worker_facts[worker].base, index, step), Error.none; }
        let cv = findCheckedView(f, slot, gen, vstart, vlen);
        if cv >= 0 {
            return emitOffsetAddress(g, f, f.checked_views[cv].base, index, step), Error.none;
        }
        let arr_base, arr_len = nonemptyViewBacking(g, f, container);
        if !proven_index {
            ensureViewExtent(g, f, slot, gen, vstart, vlen, arr_len, id, true);
        } else {
            recordProvenView(f, slot, gen, vstart, vlen);
        }
        let view_base = emitOffsetAddress(g, f, arr_base, vstart, step);
        recordCheckedView(f, slot, gen, vstart, vlen, view_base);
        return emitOffsetAddress(g, f, view_base, index, step), Error.none;
    }
    let address = local32(g, f);
    lget(g, w(g, container, 0));
    lget(g, w(g, container, 1));
    lget(g, position);
    i32Const(g, step);
    callf(g, g.runtime_().address);
    lset(g, address);
    return address, Error.none;
}
// Traps when the i32 on the stack is nonzero.
fn trap(g: Generator&, f: Fn&) {
    let opened = open(g, f, OP_if_);
    op(g, OP_unreachable_);
    close(g, f);
}
// Bounds trap: identical to `trap` outside `--test`, records `squid:traps` kind=2 in `--test` mode.
fn trapBounds(g: Generator&, f: Fn&, id: u32, source_unit: u32 = 0) {
    let opened = open(g, f, OP_if_);
    if wasm::testModeEnabled() {
        emitTrapSite(g, f, 2, id, "index out of bounds", source_unit);
    }
    op(g, OP_unreachable_);
    close(g, f);
}
// Fuse the generation check only when the address still needs computing.
// Synthetic direct-array and read-worker words are not owner handles.
fn checkMutableForAddress(g: Generator&, f: Fn&, container: Val, address_ready: bool = false) {
    if address_ready { checkMutableOwner(g, f, container); return; }
    if tagOf(g, container.ty) != wasmty::Tag.array || knownMutable(g, f, container) { return; }
    let slot = w(g, container, 0);
    if findDirectArrayBySlot(f, slot) >= 0 { return; }
    let generation = w(g, container, 1);
    if findWorkerR(g, f, slot, generation) >= 0 || findCheckedArray(f, slot, generation) >= 0 {
        checkMutableOwner(g, f, container);
        return;
    }
    let entry = ensureCheckedGrow(g, f, container);
    checkMutableOwner(g, f, container, entry);
}
// Runtime guard against mutating immutable static const pools (`slot >= persistent_split && static_pool_flag != 0`).
// Matches runtime.push/pop/truncate while leaving temporary transport pins (`slot < persistent_split`) untouched.
fn checkMutableOwner(g: Generator&, f: Fn&, container: Val, validated_entry: u32 = 0xffffffff) {
    if tagOf(g, container.ty) != wasmty::Tag.array || knownMutable(g, f, container) || findDirectArrayBySlot(f, w(g, container, 0)) >= 0 { return; }
    let slot = w(g, container, 0);
    let gen = w(g, container, 1);
    if findWorkerM(g, f, slot, gen) >= 0 { return; }
    let rt = g.runtime_();
    let cg = findCheckedGrow(f, slot, gen);
    lget(g, slot);
    i32Const(g, rt.layout.persistent_split);
    op(g, OP_i32_ge_u);
    let opened = open(g, f, OP_if_);
    if validated_entry != 0xffffffff {
        lget(g, validated_entry);
    } else if cg >= 0 {
        lget(g, checkedEntry(g, f, cg));
    } else {
        let entry = local32(g, f);
        emitOwnerEntry(g, f, slot, gen, entry);
        recordCheckedGrow(f, slot, gen, entry);
    }
    loadI32(g, rt::entry_capacity);
    i32Const(g, rt::mutable_flag);
    op(g, OP_i32_and);
    op(g, OP_i32_eqz);
    trap(g, f);
    close(g, f);
    recordMutableScoped(g, f, container);
}
fn scalarLocal(g: Generator&, f: const Fn&, value: Val, id: u32) -> u32, Error {
    if value.len != 1 { return 0, g.fail(g.units[f.unit - 1], id, "expected a scalar"); }
    return w(g, value, 0), Error.none;
}
fn simdWindowIdentity(g: const Generator&, container: Val) -> u32, u32 {
    if tagOf(g, container.ty) == wasmty::Tag.view {
        return w(g, container, 2), w(g, container, 3);
    }
    return w(g, container, 0), w(g, container, 1);
}
fn hostRoViewBaseBytes(g: Generator&, f: Fn&, vstart: u32, step: u32) -> u32, bool {
    let cs, ks = constU32(f, vstart);
    if ks && cs.value == 0 {
        useConstU32(cs);
        return 0, true;
    }
    return emitScaledBytes(g, f, vstart, step), false;
}
fn hostRoViewAddress(g: Generator&, f: Fn&, container: Val, index: u32, step: u32, id: u32, proven_index: bool = false) -> u32 {
    let range = f.checked_range;
    let vstart = w(g, container, 2);
    let vlen = w(g, container, 3);
    if range.is_view && range.host_ro_mem == 1 && index == range.index &&
        vstart == range.view_start && vlen == range.end_local {
        return emitOffsetAddress(g, f, range.base, index, step);
    }
    var in_bounds = proven_index || isProvenAccess(f, id);
    if index == range.index && range.end_local != 0xffffffff {
        if vlen == range.end_local || findCheckedLe(f, range.end_local, vlen) >= 0 || findCheckedBound(f, range.end_local, vlen) >= 0 {
            in_bounds = true;
        }
    }
    if !in_bounds && findCheckedBound(f, index, vlen) >= 0 { in_bounds = true; }
    if !in_bounds {
        let ca = findCheckedAdd(f, index);
        if ca >= 0 {
            let add_e = f.checked_adds[ca];
            if !add_e.neg && add_e.base == 0xffffffff && add_e.c == 1 &&
                range.end_local != 0xffffffff && add_e.idx == range.index &&
                findCheckedBound(f, range.end_local, vlen) >= 0 {
                in_bounds = true;
            } else if !add_e.neg && add_e.base != 0xffffffff && add_e.c == 0 &&
                range.end_local != 0xffffffff && add_e.idx == range.index &&
                findCheckedAffine(f, add_e.base, range.end_local, 0, vlen) >= 0 {
                in_bounds = true;
            } else if add_e.neg && add_e.base == 0xffffffff && add_e.c == 1 &&
                findCheckedBound(f, 0xfffffffe, add_e.idx) >= 0 {
                if findCheckedBound(f, add_e.idx, vlen) >= 0 {
                    in_bounds = true;
                } else if range.end_local != 0xffffffff && add_e.idx == range.index &&
                    (vlen == range.end_local || provesUnsignedLe(f, range.end_local, vlen) || findCheckedBound(f, range.end_local, vlen) >= 0) {
                    in_bounds = true;
                }
            }
        }
    }
    if !in_bounds {
        let clen, klen = constU32(f, vlen);
        if klen {
            let cpos, kpos = constU32(f, index);
            if kpos && cpos.value < clen.value {
                useConstU32(cpos);
                useConstU32(clen);
                in_bounds = true;
            } else {
                let cm = findCheckedMask(f, index);
                if cm >= 0 && f.checked_masks[cm].has_const && f.checked_masks[cm].max_const < clen.value {
                    useConstU32(clen);
                    in_bounds = true;
                }
            }
        }
    }
    if !in_bounds {
        lget(g, index);
        lget(g, vlen);
        op(g, OP_i32_ge_u);
        trapBounds(g, f, id);
        recordCheckedBound(f, index, vlen);
    }
    let base_bytes, is_zero = hostRoViewBaseBytes(g, f, vstart, step);
    if is_zero { return emitScaledBytes(g, f, index, step); }
    return emitOffsetAddress(g, f, base_bytes, index, step);
}
fn hostRoSimdAddress(g: Generator&, f: Fn&, container: Val, index: u32, step: u32, id: u32, lane_count: u32) -> u32 {
    let vstart = w(g, container, 2);
    let vlen = w(g, container, 3);
    var in_window = isProvenAccess(f, id);
    if !in_window && f.checked_simd_len > 0 {
        if findCheckedSimdWindow(f, vstart, vlen, 0xffffffff, index, 0, lane_count as i32) >= 0 ||
            findCheckedSimdWindow(f, 0xffffffff, vlen, 0xffffffff, index, 0, lane_count as i32) >= 0 {
            in_window = true;
        } else {
            let ca = findCheckedAdd(f, index);
            if ca >= 0 {
                let ae = f.checked_adds[ca];
                let delta: i32 = if ae.neg { 0 - (ae.c as i32) } else { ae.c as i32 };
                if findCheckedSimdWindow(f, vstart, vlen, ae.base, ae.idx, delta, delta + (lane_count as i32)) >= 0 ||
                    findCheckedSimdWindow(f, 0xffffffff, vlen, ae.base, ae.idx, delta, delta + (lane_count as i32)) >= 0 {
                    in_window = true;
                } else if !ae.neg && ae.base != 0xffffffff {
                    let bcm = findCheckedMask(f, ae.base);
                    if bcm >= 0 && f.checked_masks[bcm].has_const && f.checked_masks[bcm].max_const <= simd_window_max_delta {
                        let hi_delta = delta + (f.checked_masks[bcm].max_const as i32);
                        if hi_delta >= delta &&
                            (findCheckedSimdWindow(f, vstart, vlen, 0xffffffff, ae.idx, delta, hi_delta + (lane_count as i32)) >= 0 ||
                             findCheckedSimdWindow(f, 0xffffffff, vlen, 0xffffffff, ae.idx, delta, hi_delta + (lane_count as i32)) >= 0) {
                            in_window = true;
                        }
                    }
                }
            }
        }
    }
    if !in_window {
        lget(g, vlen);
        i32Const(g, lane_count);
        op(g, OP_i32_lt_u);
        lget(g, index);
        lget(g, vlen);
        i32Const(g, lane_count);
        op(g, OP_i32_sub);
        op(g, OP_i32_gt_u);
        op(g, OP_i32_or);
        trapBounds(g, f, id);
        recordCheckedSimdWindow(f, vstart, vlen, 0xffffffff, index, 0, lane_count as i32);
    }
    let base_bytes, is_zero = hostRoViewBaseBytes(g, f, vstart, step);
    if is_zero { return emitScaledBytes(g, f, index, step); }
    return emitOffsetAddress(g, f, base_bytes, index, step);
}
fn readElement(g: Generator&, f: Fn&, container: Val, index: u32, id: u32, container_core_ty: TId = 0, cache_elem: bool = true, proven_index: bool = false) -> Val, Error {
    if tagOf(g, container.ty) == wasmty::Tag.seq {
        return emitSeqReadVal(g, f, container, index, id);
    }
    let element, error = elementOf(g, f, container.ty, id);
    if error != Error.none { return neverVal(), error; }
    let step, error = stride(g, f, element, id);
    if error != Error.none { return neverVal(), error; }
    let vm = viewMemKind(g, f, container);
    if vm == 1 {
        let addr = hostRoViewAddress(g, f, container, index, step, id, proven_index);
        return loadElement(g, f, addr, 0, element, id, 1);
    }
    if vm == 2 {
        let out_val, oerr = fresh(g, f, element, id);
        if oerr != Error.none { return neverVal(), oerr; }
        lget(g, w(g, container, 0));
        i32Const(g, host_ro_view_slot);
        op(g, OP_i32_eq);
        let branch = open(g, f, OP_if_);
        let ro_addr = hostRoViewAddress(g, f, container, index, step, id, proven_index);
        let ro_val, rerr = loadElement(g, f, ro_addr, 0, element, id, 1);
        if rerr != Error.none { return neverVal(), rerr; }
        let c1 = copy(g, f, ro_val, out_val, id);
        if c1 != Error.none { return neverVal(), c1; }
        popCheckedArraysAt(f, branch);
        op(g, OP_else_);
        let g_addr, gerr = elementAddress(g, f, container, index, id, container_core_ty, false, proven_index);
        if gerr != Error.none { return neverVal(), gerr; }
        let g_val, glerr = loadElement(g, f, g_addr, 0, element, id, 0);
        if glerr != Error.none { return neverVal(), glerr; }
        let c2 = copy(g, f, g_val, out_val, id);
        if c2 != Error.none { return neverVal(), c2; }
        close(g, f);
        return out_val, Error.none;
    }
    if cache_elem && tagOf(g, container.ty) == wasmty::Tag.array && isScalarTag(tagOf(g, element)) {
        let cached_elem = findCheckedElem(f, w(g, container, 0), w(g, container, 1), index, step);
        if cached_elem >= 0 && f.checked_elems[cached_elem].val_local != 0xffffffff && f.checked_elems[cached_elem].val_ty == element {
            return valOf1(g, element, f.checked_elems[cached_elem].val_local), Error.none;
        }
    }
    let address, error = elementAddress(g, f, container, index, id, container_core_ty, cache_elem, proven_index);
    if error != Error.none { return neverVal(), error; }
    let loaded, lerr = readElementAt(g, f, address, 0, element, id);
    if lerr != Error.none { return neverVal(), lerr; }
    if g.types.isDomain(loaded.ty) { recordDomainMask(g, f, loaded); }
    if cache_elem && tagOf(g, container.ty) == wasmty::Tag.array && isScalarTag(tagOf(g, element)) && loaded.len == 1 {
        recordCheckedElemVal(f, w(g, container, 0), w(g, container, 1), index, step, w(g, loaded, 0), element);
    }
    return loaded, Error.none;
}
fn zipInputs(g: Generator&, f: Fn&, zipped: Val, id: u32) -> Vals, u32, Error {
    var sources = zipped;
    if g.types.isZipped(zipped.ty) { sources.ty = g.types.nominalArguments(zipped.ty)[0]; }
    let count = g.types.tupleItems(sources.ty).len;
    let views = g.reserveVals(count);
    let shortest = local32(g, f);
    for at in 0..count {
        let view, err = tupleItem(g, f, sources, at, id);
        if err != Error.none { return Vals {}, 0, err; }
        g.s.vals[views.start + at] = view;
        let length, lerr = lengthOf(g, f, view, id);
        if lerr != Error.none { return Vals {}, 0, lerr; }
        lget(g, length);
        if at != 0 {
            lget(g, shortest);
            lget(g, length);
            lget(g, shortest);
            op(g, OP_i32_lt_u);
            op(g, OP_select);
        }
        lset(g, shortest);
    }

    return views, shortest, Error.none;
}

fn prepareZipLoop(g: Generator&, f: Fn&, views: Vals, shortest: u32, id: u32,
    body_no_resize: bool, columns: u32) -> Error {
    // Defer all preparation until we know the loop will read an item.
    var nonempty: u32 = 0xffffffff;
    for at in 0..(views.len as i64) {
        let view = g.s.vals[views.start + at];
        g.s.zip_columns.push(emit::ZipColumn {});
        let kind = tagOf(g, view.ty);
        if kind != wasmty::Tag.packed && kind != wasmty::Tag.seq &&
            (!body_no_resize || (kind == wasmty::Tag.view && viewMemKind(g, f, view) != 0)) { continue; }
        if nonempty == 0xffffffff {
            lget(g, shortest);
            nonempty = open(g, f, OP_if_);
        }
        if kind == wasmty::Tag.seq {
            let err = zippedSeqStart(g, f, view, id, g.s.zip_columns[columns + at].seq);
            if err != Error.none { return err; }
        } else if kind == wasmty::Tag.packed {
            let err = zippedPackedStart(g, f, view, id, g.s.zip_columns[columns + at].packed);
            if err != Error.none { return err; }
        } else {
            let base, err = elementAddress(g, f, view, constLocal(g, f, 0), id, 0, false, true);
            if err != Error.none { return err; }
            g.s.zip_columns[columns + at].base = base;
        }
    }
    if nonempty != 0xffffffff { popCheckedArraysAt(f, nonempty); close(g, f); }
    return Error.none;
}

fn readZippedField(g: Generator&, f: Fn&, views: Vals, columns: u32, at: i64, index: u32, id: u32) -> Val, Error {
    let view = g.s.vals[views.start + at];
    let base = g.s.zip_columns[columns + at].base;
    if base != 0xffffffff { return readZippedElement(g, f, view, base, index, id); }
    if tagOf(g, view.ty) == wasmty::Tag.seq { return readZippedSeq(g, f, view, g.s.zip_columns[columns + at].seq, index, id); }
    if tagOf(g, view.ty) == wasmty::Tag.packed { return readZippedPacked(g, f, view, g.s.zip_columns[columns + at].packed[..], index, id); }
    return readElement(g, f, view, index, id, 0, false, true);
}

fn readZippedFields(g: Generator&, f: Fn&, views: Vals, columns: u32, index: u32, id: u32) -> Vals, Error {
    let values = g.reserveVals(views.len as i64);
    for at in 0..(views.len as i64) {
        let item, error = readZippedField(g, f, views, columns, at, index, id);
        if error != Error.none { return Vals {}, error; }
        g.s.vals[values.start + at] = item;
    }
    return values, Error.none;
}

fn readZippedItem(g: Generator&, f: Fn&, views: Vals, columns: u32, index: u32, id: u32, item_ty: Ty) -> Val, Error {
    let values, error = readZippedFields(g, f, views, columns, index, id);
    if error != Error.none { return neverVal(), error; }
    return packProduct(g, f, id, item_ty, values);
}

fn readZippedElement(g: Generator&, f: Fn&, view: Val, base: u32, index: u32, id: u32) -> Val, Error {
    let element, err = elementOf(g, f, view.ty, id);
    if err != Error.none { return neverVal(), err; }
    let step, err = stride(g, f, element, id);
    if err != Error.none { return neverVal(), err; }
    let address = emitOffsetAddress(g, f, base, index, step);
    return readElementAt(g, f, address, 0, element, id);
}

// A manual cursor is an immutable tuple of the inputs, the row number
// and per-variant positions for packed payloads. Normal loops keep their
// current addresses directly in locals instead.
fn emitZipCursor(g: Generator&, f: Fn&, source: Val, ty: Ty, id: u32, first: bool) -> Val, Error {
    var state_ty = source.ty;
    if first { state_ty = ty; }
    let cases, err = g.types.variants(state_ty);
    if err != Error.none { return neverVal(), g.typeFailure(g.units[f.unit - 1], id); }
    let tuple = g.types.variantPayloads(cases)[0];
    let fields = g.reserveVals(g.types.tupleItems(tuple).len);
    var item = neverVal();
    if first {
        let inputs = g.types.nominalArguments(source.ty)[0];
        g.s.vals[fields.start] = Val { inputs, source.start, source.len };
        let zero = valOf1(g, wasmty::u32_, constLocal(g, f, 0));
        for at in 1..(fields.len as i64) { g.s.vals[fields.start + at] = zero; }
    } else {
        let payload = Val { tuple, source.start, source.len };
        for at in 0..(fields.len as i64) {
            let field, err = tupleItem(g, f, payload, at, id);
            if err != Error.none { return neverVal(), err; }
            g.s.vals[fields.start + at] = field;
        }
        let inputs = g.s.vals[fields.start];
        let index = w(g, g.s.vals[fields.start + 1], 0);
        let views, length, err = zipInputs(g, f, inputs, id);
        if err != Error.none { return neverVal(), err; }
        lget(g, index); lget(g, length); op(g, OP_i32_ge_u); trapBounds(g, f, id);
        let next = local32(g, f);
        lget(g, index); i32Const(g, 1); op(g, OP_i32_add); lset(g, next);
        g.s.vals[fields.start + 1] = valOf1(g, wasmty::u32_, next);
        var position = fields.start + 2;
        let values = g.reserveVals(views.len as i64);
        for at in 0..(views.len as i64) {
            let input = g.s.vals[views.start + at];
            if tagOf(g, input.ty) == wasmty::Tag.packed {
                let n, err = g.types.zipPayloadSlots(input.ty);
                if err != Error.none { return neverVal(), err; }
                let offsets = Vals { position, n as u32 };
                let value, err = readZippedPacked(g, f, input, [], index, id, offsets);
                if err != Error.none { return neverVal(), err; }
                g.s.vals[values.start + at] = value;
                position += n as u32;
            } else {
                let value, err = readElement(g, f, input, index, id, 0, false);
                if err != Error.none { return neverVal(), err; }
                g.s.vals[values.start + at] = value;
            }
        }
        let row, err = packProduct(g, f, id, g.types.nominalArguments(state_ty)[1], values);
        if err != Error.none { return neverVal(), err; }
        item = row;
    }
    let packed, err = packProduct(g, f, id, tuple, fields);
    if err != Error.none { return neverVal(), err; }
    let rest = Val { state_ty, packed.start, packed.len };
    if first { return rest, Error.none; }
    let result = g.saveVals([item, rest]);
    return packProduct(g, f, id, ty, result);
}

fn constLocal(g: Generator&, f: const Fn&, value: u32) -> u32 {
    let made = local32(g, f);
    i32Const(g, value);
    lset(g, made);
    return made;
}

// Dynamic descriptors carry the actual length only in len_local.
const dynamic_array_length: u32 = 0xffffffff;

fn directArrayLength(g: Generator&, f: Fn&, da: emit::DirectArray) -> u32 {
    if da.length == dynamic_array_length { return da.len_local; }
    let length = constLocal(g, f, da.length);
    recordConstU32(f, length, da.length);
    return length;
}

fn emitDirectArrayBoundsCheck(g: Generator&, f: Fn&, da: emit::DirectArray, index: u32, id: u32, proven: bool = false) {
    var skip_bounds = proven || isProvenAccess(f, id);
    let range = f.checked_range;
    let in_range = !range.is_view && range.end_local != 0xffffffff && index == range.index;
    if !skip_bounds && in_range && provesUnsignedLe(f, range.end_local, da.len_local) {
        skip_bounds = true;
    }
    if !skip_bounds && da.length != dynamic_array_length {
        let cf, known = constU32(f, index);
        if known && cf.value < da.length {
            useConstU32(cf);
            skip_bounds = true;
        }
        let cm = findCheckedMask(f, index);
        if cm >= 0 && f.checked_masks[cm].has_const && f.checked_masks[cm].max_const < da.length {
            skip_bounds = true;
        }
        if !skip_bounds && in_range {
            let ce, ek = constU32(f, range.end_local);
            if ek && ce.value <= da.length {
                useConstU32(ce);
                skip_bounds = true;
            }
        }
    }
    if !skip_bounds && findCheckedBound(f, index, da.len_local) >= 0 {
        skip_bounds = true;
    }
    reportDecision(g, f, id, "array-index", if skip_bounds { "proven" } else { "dynamic" },
        if skip_bounds { "direct-array-bound" } else { "unknown-index" });
    if !skip_bounds {
        lget(g, index);
        lget(g, da.len_local);
        op(g, OP_i32_ge_u);
        trapBounds(g, f, id);
        recordCheckedBound(f, index, da.len_local);
    }
}

fn directArrayAddrOffset(g: Generator&, f: Fn&, da: emit::DirectArray, index: u32, id: u32, proven: bool = false) -> u32, u32 {
    emitDirectArrayBoundsCheck(g, f, da, index, id, proven);
    if !wasm::memory64Enabled() && da.length <= 65536 && da.length * da.step <= 65536 {
        var const_base: u32 = 0;
        var has_base = false;
        if da.static_addr != 0 && da.static_addr < 0x40000000 {
            const_base = da.static_addr;
            has_base = true;
        } else {
            let cb, kb = constU32(f, da.base);
            if kb && cb.value < 0x40000000 {
                useConstU32(cb);
                const_base = cb.value;
                has_base = true;
            }
        }
        // Boxed snapshots copy from a complete address, never a Wasm offset.
        if has_base {
            let boxed, err = g.types.boxed(da.elem_ty);
            if boxed || err != Error.none { return emitOffsetAddress(g, f, da.base, index, da.step), 0; }
            let ci, ki = constU32(f, index);
            if ki && ci.value < da.length {
                useConstU32(ci);
                return constLocal(g, f, 0), const_base + ci.value * da.step;
            }
            if da.step == 1 { return index, const_base; }
            return emitScaledBytes(g, f, index, da.step), const_base;
        }
    }
    return emitOffsetAddress(g, f, da.base, index, da.step), 0;
}

fn isDirectArraySimdLoadOp(op: collections::Op) -> bool {
    match op {
        simd_load, simd_load_u8x16, simd_load_f64x2, simd_load_u16x8, simd_load_u64x2, load_u32_le, load_u64_le => { return true; },
        _ => { return false; },
    }
}

fn isDirectArraySimdStoreOp(op: collections::Op) -> bool {
    match op {
        simd_store, simd_store_u8x16, simd_store_f64x2, simd_store_u16x8, simd_store_u64x2, store_u32_le, store_u64_le => { return true; },
        _ => { return false; },
    }
}

// A caller's loop bound can outlive the current checked_range when
// entering an inlined helper. Match the same Wasm local and a strict
// upper bound that still dominates this access.
fn hasConstantBound(f: const Fn&, index: u32, limit: u32) -> bool {
    var bi = f.checked_bounds_len;
    while bi > 0 {
        bi -= 1;
        let be = f.checked_bounds[bi];
        if be.index != index || be.bound == 0xffffffff { continue; }
        let bound, known = constU32(f, be.bound);
        if known && bound.value <= limit {
            useConstU32(bound);
            return true;
        }
    }
    return false;
}

fn emitDirectArraySimdBoundsCheck(g: Generator&, f: Fn&, da: emit::DirectArray, index: u32, lane_count: u32, id: u32) {
    var skip_bounds = isProvenAccess(f, id);
    if da.length == dynamic_array_length {
        if !skip_bounds { emitSimdBoundsCheck(g, f, da.len_local, index, lane_count, id); }
        return;
    }
    if !skip_bounds && da.length >= lane_count {
        let max_idx = da.length - lane_count;
        let cf, known = constU32(f, index);
        if known && cf.value <= max_idx {
            useConstU32(cf);
            skip_bounds = true;
        }
        if !skip_bounds {
            let cm = findCheckedMask(f, index);
            if cm >= 0 && f.checked_masks[cm].has_const && f.checked_masks[cm].max_const <= max_idx {
                skip_bounds = true;
            }
        }
        if !skip_bounds {
            let ca = findCheckedAdd(f, index);
            if ca >= 0 {
                let ae = f.checked_adds[ca];
                if ae.base == 0xffffffff && !ae.neg && ae.c <= max_idx {
                    let cm = findCheckedMask(f, ae.idx);
                    if cm >= 0 && f.checked_masks[cm].has_const && f.checked_masks[cm].max_const <= max_idx - ae.c {
                        skip_bounds = true;
                    }
                }
            }
        }
        if !skip_bounds && f.checked_simd_len > 0 {
            if findCheckedSimdWindow(f, da.slot_local, da.slot_local, 0xffffffff, index, 0, lane_count as i32) >= 0 ||
                findCheckedSimdWindow(f, 0xffffffff, da.len_local, 0xffffffff, index, 0, lane_count as i32) >= 0 {
                skip_bounds = true;
            } else {
                let ca = findCheckedAdd(f, index);
                if ca >= 0 {
                    let ae = f.checked_adds[ca];
                    let delta: i32 = if ae.neg { 0 - (ae.c as i32) } else { ae.c as i32 };
                    if findCheckedSimdWindow(f, da.slot_local, da.slot_local, ae.base, ae.idx, delta, delta + (lane_count as i32)) >= 0 ||
                        findCheckedSimdWindow(f, 0xffffffff, da.len_local, ae.base, ae.idx, delta, delta + (lane_count as i32)) >= 0 {
                        skip_bounds = true;
                    }
                }
            }
        }
        if !skip_bounds && !f.checked_range.is_view && f.checked_range.end_local != 0xffffffff && index == f.checked_range.index {
            let ce, ek = constU32(f, f.checked_range.end_local);
            if ek && ce.value <= max_idx + 1 {
                useConstU32(ce);
                skip_bounds = true;
            }
        }
        if !skip_bounds { skip_bounds = hasConstantBound(f, index, max_idx + 1); }
    }
    if !skip_bounds {
        if da.length < lane_count {
            i32Const(g, 1);
        } else {
            lget(g, index);
            i32Const(g, da.length - lane_count);
            op(g, OP_i32_gt_u);
        }
        trapBounds(g, f, id);
    }
}

fn directArraySimdAddrOffset(g: Generator&, f: Fn&, da: emit::DirectArray, index: u32, lane_count: u32, id: u32) -> u32, u32 {
    emitDirectArraySimdBoundsCheck(g, f, da, index, lane_count, id);
    if !wasm::memory64Enabled() && da.length <= 65536 && da.length * da.step <= 65536 {
        var const_base: u32 = 0;
        var has_base = false;
        if da.static_addr != 0 && da.static_addr < 0x40000000 {
            const_base = da.static_addr;
            has_base = true;
        } else {
            let cb, kb = constU32(f, da.base);
            if kb && cb.value < 0x40000000 {
                useConstU32(cb);
                const_base = cb.value;
                has_base = true;
            }
        }
        if has_base {
            let ci, ki = constU32(f, index);
            if ki && ci.value <= da.length {
                useConstU32(ci);
                return constLocal(g, f, 0), const_base + ci.value * da.step;
            }
            if da.step == 1 { return index, const_base; }
            return emitScaledBytes(g, f, index, da.step), const_base;
        }
    }
    return emitOffsetAddress(g, f, da.base, index, da.step), 0;
}

fn emitDirectArraySimdLoad(
    g: Generator&,
    f: Fn&,
    da: emit::DirectArray,
    operation: collections::Op,
    index: u32,
    lane_count: u32,
    id: u32,
) -> Val, Error {
    let addr, off = directArraySimdAddrOffset(g, f, da, index, lane_count, id);
    if operation == collections::Op.load_u32_le || operation == collections::Op.load_u64_le {
        return scalarUnalignedLoadAt(g, f, addr, operation == collections::Op.load_u64_le, id, 0, off);
    }
    if operation == collections::Op.simd_load {
        return simdLoadAt(g, f, addr, da.elem_ty, da.step, id, 0, off);
    }
    let align_log2: u32 = if operation == collections::Op.simd_load_f64x2 || operation == collections::Op.simd_load_u64x2 { 3 } else if operation == collections::Op.simd_load_u16x8 { 1 } else { 0 };
    return simdLoadWideAt(g, f, addr, operation == collections::Op.simd_load_f64x2, id, 0, align_log2, off);
}

fn emitDirectArraySimdStore(
    g: Generator&,
    f: Fn&,
    da: emit::DirectArray,
    container: Val,
    operation: collections::Op,
    index: u32,
    lane_count: u32,
    lanes_value: Val,
    id: u32,
) -> Val, Error {
    let addr, off = directArraySimdAddrOffset(g, f, da, index, lane_count, id);
    if operation == collections::Op.store_u32_le || operation == collections::Op.store_u64_le {
        let is_u64 = operation == collections::Op.store_u64_le;
        lget(g, addr);
        push(g, lanes_value);
        op(g, if is_u64 { OP_i64_store } else { OP_i32_store });
        emitMemArg(g, 0, off, 0);
        f.checked_elems_len = 0;
        return container, Error.none;
    }
    if operation == collections::Op.simd_store {
        if hasV128Elements(da.elem_ty) {
            let vector = ensureV128(g, f, lanes_value);
            lget(g, addr);
            lget(g, vector);
            simdMemOp(g, SIMD_v128_store, 2, off);
        } else {
            for lane in 0..4 {
                let value, error = tupleItem(g, f, lanes_value, lane, id);
                if error != Error.none { return neverVal(), error; }
                let written = writeElement(g, f, addr, off + (lane as u32) * da.step, value, id);
                if written != Error.none { return neverVal(), written; }
            }
        }
        f.checked_elems_len = 0;
        return container, Error.none;
    }
    let align_log2: u32 = if operation == collections::Op.simd_store_f64x2 || operation == collections::Op.simd_store_u64x2 { 3 } else if operation == collections::Op.simd_store_u16x8 { 1 } else { 0 };
    let vector = ensureV128(g, f, lanes_value);
    lget(g, addr);
    lget(g, vector);
    simdMemOp(g, SIMD_v128_store, align_log2, off);
    f.checked_elems_len = 0;
    return container, Error.none;
}

fn emitDirectArrayRead(g: Generator&, f: Fn&, da: emit::DirectArray, index: u32, id: u32, proven: bool = false) -> Val, Error {
    if da.soa_idx >= 0 {
        let soa = f.soa_arrays[da.soa_idx];
        emitDirectArrayBoundsCheck(g, f, da, index, id, proven);
        let s .= g.s;
        let mark = s.scratch.len;
        for fi in 0..(soa.field_count as i64) {
            let col_addr = emitOffsetAddress(g, f, soa.col_base[fi], index, soa.col_step[fi]);
            let fv, lerr = loadAt(g, f, col_addr, 0, soa.col_ty[fi], id);
            if lerr != Error.none { s.scratch.resize(mark); return neverVal(), lerr; }
            for wi in 0..(fv.len as i64) { s.scratch.push(g.s.words[fv.start + wi]); }
        }
        let start = g.s.words.len as u32;
        let count = (s.scratch.len - mark) as u32;
        for at in mark..s.scratch.len { let word = s.scratch[at]; g.s.words.push(word); }
        s.scratch.resize(mark);
        return Val { da.elem_ty, start, count }, Error.none;
    }
    if !da.scalar_packed {
        let addr, off = directArrayAddrOffset(g, f, da, index, id, proven);
        return readElementAt(g, f, addr, off, da.elem_ty, id);
    }
    emitDirectArrayBoundsCheck(g, f, da, index, id, proven);
    let out_loc = local32(g, f);
    let cf, known = constU32(f, index);
    if known && cf.value < da.length {
        useConstU32(cf);
        let src_word = if cf.value < 8 { da.pack_lo } else { da.pack_hi };
        let sh = ((cf.value & 7) * 8) as i64;
        lget(g, src_word);
        if sh != 0 {
            i64Const(g, sh);
            op(g, OP_i64_shr_u);
        }
        op(g, OP_i32_wrap_i64);
        i32Const(g, 0xff);
        op(g, OP_i32_and);
        lset(g, out_loc);
        let rv = valOf1(g, da.elem_ty, out_loc);
        recordDomainMask(g, f, rv);
        return rv, Error.none;
    }
    if da.pack_hi == 0xffffffff {
        lget(g, da.pack_lo);
        lget(g, index);
        i32Const(g, 3);
        op(g, OP_i32_shl);
        op(g, OP_i64_extend_i32_u);
    } else {
        lget(g, da.pack_hi);
        lget(g, da.pack_lo);
        lget(g, index);
        i32Const(g, 8);
        op(g, OP_i32_ge_u);
        op(g, OP_select);
        lget(g, index);
        i32Const(g, 7);
        op(g, OP_i32_and);
        i32Const(g, 3);
        op(g, OP_i32_shl);
        op(g, OP_i64_extend_i32_u);
    }
    op(g, OP_i64_shr_u);
    op(g, OP_i32_wrap_i64);
    i32Const(g, 0xff);
    op(g, OP_i32_and);
    lset(g, out_loc);
    let rv = valOf1(g, da.elem_ty, out_loc);
    recordDomainMask(g, f, rv);
    return rv, Error.none;
}

fn emitDirectArrayWrite(g: Generator&, f: Fn&, da: emit::DirectArray, index: u32, replacement: Val, id: u32, proven: bool = false) -> Error {
    if da.soa_idx >= 0 {
        let soa = f.soa_arrays[da.soa_idx];
        emitDirectArrayBoundsCheck(g, f, da, index, id, proven);
        let merr = materializeVal(g, f, replacement);
        if merr != Error.none { return merr; }
        for fi in 0..(soa.field_count as i64) {
            let col_addr = emitOffsetAddress(g, f, soa.col_base[fi], index, soa.col_step[fi]);
            let fv = valOf1(g, soa.col_ty[fi], w(g, replacement, fi));
            let werr = writeFlat(g, f, col_addr, 0, fv, id);
            if werr != Error.none { return werr; }
        }
        return Error.none;
    }
    if !da.scalar_packed {
        let addr, off = directArrayAddrOffset(g, f, da, index, id, proven);
        return writeElement(g, f, addr, off, replacement, id);
    }
    emitDirectArrayBoundsCheck(g, f, da, index, id, proven);
    let cf, known = constU32(f, index);
    if known && cf.value < da.length {
        useConstU32(cf);
        let target_word = if cf.value < 8 { da.pack_lo } else { da.pack_hi };
        let sh = ((cf.value & 7) * 8) as u64;
        let clear_mask: u64 = ((0xff as u64) << sh) ^ 0xffffffffffffffff;
        lget(g, target_word);
        i64Const(g, clear_mask as! i64);
        op(g, OP_i64_and);
        lget(g, w(g, replacement, 0));
        i32Const(g, 0xff);
        op(g, OP_i32_and);
        op(g, OP_i64_extend_i32_u);
        if sh != 0 {
            i64Const(g, sh as i64);
            op(g, OP_i64_shl);
        }
        op(g, OP_i64_or);
        lset(g, target_word);
        return Error.none;
    }
    let sh64 = local(g, f, VT_i64);
    lget(g, index);
    if da.pack_hi != 0xffffffff {
        i32Const(g, 7);
        op(g, OP_i32_and);
    }
    i32Const(g, 3);
    op(g, OP_i32_shl);
    op(g, OP_i64_extend_i32_u);
    lset(g, sh64);
    let keep_mask = local(g, f, VT_i64);
    i64Const(g, 0xff);
    lget(g, sh64);
    op(g, OP_i64_shl);
    i64Const(g, -1);
    op(g, OP_i64_xor);
    lset(g, keep_mask);
    let ins_bits = local(g, f, VT_i64);
    lget(g, w(g, replacement, 0));
    i32Const(g, 0xff);
    op(g, OP_i32_and);
    op(g, OP_i64_extend_i32_u);
    lget(g, sh64);
    op(g, OP_i64_shl);
    lset(g, ins_bits);
    if da.pack_hi == 0xffffffff {
        lget(g, da.pack_lo);
        lget(g, keep_mask);
        op(g, OP_i64_and);
        lget(g, ins_bits);
        op(g, OP_i64_or);
        lset(g, da.pack_lo);
    } else {
        lget(g, index);
        i32Const(g, 8);
        op(g, OP_i32_lt_u);
        let _ = open(g, f, OP_if_);
        lget(g, da.pack_lo);
        lget(g, keep_mask);
        op(g, OP_i64_and);
        lget(g, ins_bits);
        op(g, OP_i64_or);
        lset(g, da.pack_lo);
        op(g, OP_else_);
        lget(g, da.pack_hi);
        lget(g, keep_mask);
        op(g, OP_i64_and);
        lget(g, ins_bits);
        op(g, OP_i64_or);
        lset(g, da.pack_hi);
        close(g, f);
    }
    return Error.none;
}

fn extractConstScalar(tm: const Module&, id: u32, elem_tag: wasmty::Tag) -> u32, u32, bool {
    if id == 0 { return 0, 0, false; }
    let n = tm.node(id);
    if n.tag == core::Tag.constant {
        match elem_tag {
            boolean => {
                if n.a > 1 { return 0, 0, false; }
                return n.a, 0, true;
            },
            u8_ => {
                if n.a > 255 { return 0, 0, false; }
                return n.a, 0, true;
            },
            i8_ => { return n.a & 0xff, 0, true; },
            u16_ => {
                if n.a > 65535 { return 0, 0, false; }
                return n.a, 0, true;
            },
            i16_ => { return n.a & 0xffff, 0, true; },
            u32_, i32_, f32_ => { return n.a, 0, true; },
            u64_, i64_, f64_ => { return n.a, n.b, true; },
            _ => { return 0, 0, false; },
        }
    }
    if n.tag == core::Tag.scalar && n.op == core::Op.neg && n.b == 0 {
        let cn = tm.node(n.a);
        if cn.tag != core::Tag.constant { return 0, 0, false; }
        match elem_tag {
            i8_ => { return ((0 as u32) - cn.a) & 0xff, 0, true; },
            i16_ => { return ((0 as u32) - cn.a) & 0xffff, 0, true; },
            i32_ => { return (0 as u32) - cn.a, 0, true; },
            i64_ => {
                let v: u64 = (0 as u64) - ((cn.a as u64) | ((cn.b as u64) << 32));
                return v as! u32, (v >> 32) as! u32, true;
            },
            f32_ => {
                if (cn.a & 0x7fffffff) <= 0x7f800000 { return cn.a ^ 0x80000000, 0, true; }
                return 0, 0, false;
            },
            f64_ => {
                let hi = cn.b & 0x7fffffff;
                if hi < 0x7ff00000 || (hi == 0x7ff00000 && cn.a == 0) {
                    return cn.a, cn.b ^ 0x80000000, true;
                }
                return 0, 0, false;
            },
            _ => { return 0, 0, false; },
        }
    }
    return 0, 0, false;
}

fn rodataFits(g: const Generator&, count: u32, step: u32) -> bool {
    return count <= 65536 && emit::tableFits(g.module.data.len, count * step);
}

fn appendU32Dec(buf: u8[>..]&, val: u32) {
    if val == 0 { buf.push('0'); return; }
    var digits: u8[10] = [0; 10];
    var n: i64 = 0;
    var v = val;
    while v > 0 {
        digits[n] = ('0' as u8) + ((v % 10) as u8);
        v /= 10;
        n += 1;
    }
    while n > 0 {
        n -= 1;
        buf.push(digits[n]);
    }
}

// Opt-in records describe lowering decisions, including attempts during
// speculative emission. Count final checks in the resulting Wasm separately.
fn reportDecision(g: Generator&, f: const Fn&, id: u32, kind: const u8[:], outcome: const u8[:], reason: const u8[:]) {
    if !wasm::reportAllocEnabled() || g.s.parallel_readonly { return; }
    var line: u8[>..] = [];
    if outcome == "proven" { g.s.reported_proven += 1; }
    else if outcome == "dynamic" && kind == "array-index" { g.s.reported_dynamic += 1; }
    else if outcome == "known" || outcome == "stable-length" { g.s.reported_known += 1; }
    else { g.s.reported_declined += 1; }
    if reason == "budget" { g.s.reported_budget += 1; }
    line.append("opt: ");
    line.append(kind);
    line.append(" unit=");
    appendU32Dec(line, f.unit);
    line.append(" offset=");
    appendU32Dec(line, if id == 0 { 0 } else { g.units[f.unit - 1].span(id).start });
    line.append(" instance=");
    appendU32Dec(line, f.instance_id);
    line.append(" outcome=");
    line.append(outcome);
    line.append(" reason=");
    line.append(reason);
    line.push('\n');
    wasm::emitAllocReport(line[..]);
}

fn reportDecisionTotals(g: const Generator&) {
    if !wasm::reportAllocEnabled() { return; }
    var line: u8[>..] = [];
    line.append("opt-totals: index_proven=");
    appendU32Dec(line, g.s.reported_proven);
    line.append(" index_dynamic=");
    appendU32Dec(line, g.s.reported_dynamic);
    line.append(" specialization_known=");
    appendU32Dec(line, g.s.reported_known);
    line.append(" specialization_declined=");
    appendU32Dec(line, g.s.reported_declined);
    line.append(" budget_exhausted=");
    appendU32Dec(line, g.s.reported_budget);
    line.push('\n');
    wasm::emitAllocReport(line[..]);
}

fn reportAllocNote(g: const Generator&, f: const Fn&, binding: u32, tier: const u8[:], bytes: u32, detail: const u8[:]) {
    if !wasm::reportAllocEnabled() || g.s.parallel_readonly { return; }
    var line: u8[>..] = [];
    line.append("alloc: ");
    let inst = g.s.instances[f.instance_id];
    if inst.key.kind == emit::InstanceKind.named && g.hasUnit(inst.key.unit) {
        let im .= g.units[inst.key.unit - 1];
        let ibody .= im.body(inst.key.id);
        if ibody {
            let fn_name = im.name(ibody.declaration_name);
            if fn_name.len != 0 {
                line.append(fn_name);
            }
        }
    }
    let m .= g.units[f.unit - 1];
    if binding != 0 && binding < m.bindings.len {
        line.push('@');
        appendU32Dec(line, m.binding(binding).span.start);
    } else {
        line.append(".<expr>");
    }
    line.append(" (");
    appendU32Dec(line, bytes);
    line.append(" B) -> ");
    line.append(tier);
    if detail.len != 0 {
        line.append(" (");
        line.append(detail);
        line.push(')');
    }
    line.push('\n');
    wasm::emitAllocReport(line[..]);
}

fn beginRodata(g: Generator&, elem_ty: Ty, step: u32, count: u32) -> emit::RodataEntry {
    if !g.module.has_memory {
        g.module.has_memory = true;
        g.module.memory_pages = 1;
        g.module.memory_max_pages = if wasm::singleShotEnabled() { 4096 } else { 1 };
    }
    let byte_len = count * step;
    let aligned_cursor = emit::tableAddress(g.s.ss_static_cursor);
    var extend_last = false;
    let seg_count = g.module.data_segments.len;
    if byte_len > 0 && seg_count > 0 {
        let last = g.module.data_segments[seg_count - 1];
        if last.mem_offset + last.len <= aligned_cursor &&
            aligned_cursor - (last.mem_offset + last.len) < 8 &&
            (last.start + last.len) as i64 == g.module.data.len {
            let gap = aligned_cursor - (last.mem_offset + last.len);
            for _ in 0..(gap as i64) { g.module.data.push(0); }
            g.module.data_segments[seg_count - 1].len += gap + byte_len;
            extend_last = true;
        }
    }
    let data_start = g.module.data.len as u32;
    if byte_len > 0 && !extend_last {
        g.module.data_segments.push(wasm::DataSegment {
            mem_offset: aligned_cursor,
            start: data_start,
            len: byte_len,
        });
    }
    g.s.rodata_started = true;
    if g.s.rodata_base == 0 { g.s.rodata_base = aligned_cursor; }
    g.s.ss_static_cursor = aligned_cursor + byte_len;
    return emit::RodataEntry {
        addr: aligned_cursor,
        data_start: data_start,
        count: count,
        byte_len: byte_len,
        elem_ty: elem_ty,
        step: step,
    };
}

fn makeRodataViewVal(g: Generator&, f: Fn&, view_ty: Ty, rd: emit::RodataEntry) -> Val {
    let slot_loc = constLocal(g, f, host_ro_view_slot);
    let gen_loc = constLocal(g, f, 1);
    let start_elem = rd.addr / rd.step;
    let start_loc = constLocal(g, f, start_elem);
    recordConstU32(f, start_loc, start_elem);
    let len_loc = constLocal(g, f, rd.count);
    recordConstU32(f, len_loc, rd.count);
    recordViewMem(f, slot_loc, 1);
    return valOf4(g, view_ty, slot_loc, gen_loc, start_loc, len_loc);
}

fn appendRodataScalar(g: Generator&, step: u32, low: u32, high: u32) {
    let writer = squid_bytes::Writer {data:g.module.data};
    match step {
        1 => { g.module.data.push(low as! u8); },
        2 => { squid_bytes::write_u16(writer, low as! u16); },
        4 => { squid_bytes::write_u32(writer, low); },
        _ => { squid_bytes::write_u64(writer, (low as u64) | ((high as u64) << 32)); },
    }
}

fn projectFieldNameId(g: Generator&, m: const Module&, proj_node_id: u32) -> u32, bool {
    let pn = m.node(proj_node_id);
    if pn.tag != core::Tag.project { return 0, false; }
    let projection = m.projection(pn.b);
    let variants = m.projectionVariants(pn.b);
    if variants.len > 1 { return 0, false; }
    if variants.len == 1 && projection.nominal.decl == 0 { return 0, false; }
    var name_sym = projection.field;
    if variants.len == 1 && projection.nominal.decl != 0 {
        var found = false;
        let om_unit = if projection.nominal.unit != 0 && g.hasUnit(projection.nominal.unit) { projection.nominal.unit } else { m.unit };
        let om .= g.units[om_unit - 1];
        for nom, ni in om.nominals {
            if !sameNominal(nom.identity, projection.nominal) { continue; }
            for ci in om.nominalConstructors(ni as u32) {
                let ctor = om.constructors[ci];
                if ctor.tag != variants[0].tag { continue; }
                let payload = om.types.node(ctor.payload);
                if payload.tag != types::Tag.record || variants[0].field >= payload.b { return 0, false; }
                name_sym = om.types.recordField(payload, variants[0].field).name;
                found = true;
                break;
            }
            break;
        }
        if !found { return 0, false; }
        let want_sp = om.fieldSpelling(name_sym);
        if !want_sp.present { return 0, false; }
        return g.types.fieldName(want_sp.value), true;
    }
    let want_sp = m.fieldSpelling(name_sym);
    if !want_sp.present { return 0, false; }
    return g.types.fieldName(want_sp.value), true;
}

fn tryResolveRodataField(g: Generator&, f: const Fn&, base_node: u32, field_name: u32, field_arr_ty: Ty) -> emit::RodataEntry, bool {
    if base_node == 0 || field_name == 0 { return emit::RodataEntry {}, false; }
    let m .= g.units[f.unit - 1];
    if m.node(base_node).tag != core::Tag.reference { return emit::RodataEntry {}, false; }
    let ref = m.reference(base_node);
    if ref.unit == 0 || ref.unit == m.unit {
        let _, bound_here = bindGet(g, f, ref.binding);
        if bound_here { return emit::RodataEntry {}, false; }
        let _, is_poly = g.s.polymorphic.get(polyKey(f, ref.binding));
        if is_poly { return emit::RodataEntry {}, false; }
    }
    let target = g.resolve(m, ref);
    if !g.hasUnit(target.unit) { return emit::RodataEntry {}, false; }
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body || body.is_function || body.scheme.variables.len != 0 { return emit::RodataEntry {}, false; }
    let root = unwrapSingleBody(tm, body.root);
    if root == 0 { return emit::RodataEntry {}, false; }
    let node = tm.node(root);
    let staged = node.tag == core::Tag.staging && node.c == squid_check_typed_staging::opCode(squid_check_typed_staging::Op.evaluate);
    if !staged { return emit::RodataEntry {}, false; }
    for fe in g.s.rodata_fields {
        if fe.unit == target.unit && fe.binding == target.binding && fe.field_name == field_name {
            g.recordInlined(target.unit, target.binding);
            reloc::unpatchableOperand(target.unit, root);
            return g.s.rodata_entries[fe.entry_idx as i64], true;
        }
    }
    if tagOf(g, field_arr_ty) != wasmty::Tag.array { return emit::RodataEntry {}, false; }
    let elem_ty = g.types.node(field_arr_ty).a;
    if g.types.isDomain(elem_ty) { return emit::RodataEntry {}, false; }
    let elem_tag = tagOf(g, elem_ty);
    var step: u32 = 0;
    match elem_tag {
        boolean, u8_, i8_ => { step = 1; },
        u16_, i16_ => { step = 2; },
        u32_, i32_, f32_ => { step = 4; },
        u64_, i64_, f64_ => { step = 8; },
        _ => { return emit::RodataEntry {}, false; },
    }
    if g.s.parallel_readonly {
        emit::abortParallel(g, 5);
        return emit::RodataEntry {}, false;
    }
    let entry, ready = stagedRodataField(g, tm, root, field_name, elem_ty, step);
    if !ready { return entry, false; }
    let idx = g.s.rodata_entries.len as u32;
    g.s.rodata_entries.push(entry);
    g.s.rodata_fields.push(emit::RodataFieldEntry { target.unit, target.binding, field_name, idx });
    g.recordInlined(target.unit, target.binding);
    reloc::unpatchableOperand(target.unit, root);
    return entry, true;
}

fn tryResolveRodata(g: Generator&, f: const Fn&, ref_node: u32) -> emit::RodataEntry, bool {
    if ref_node == 0 { return emit::RodataEntry {}, false; }
    let m .= g.units[f.unit - 1];
    if m.node(ref_node).tag == core::Tag.project {
        let field_name, has_name = projectFieldNameId(g, m, ref_node);
        if !has_name { return emit::RodataEntry {}, false; }
        let arr_ty, aerr = g.types.lower(m, m.typeOf(ref_node), f.env);
        if aerr != Error.none {
            g.dropFailure();
            return emit::RodataEntry {}, false;
        }
        return tryResolveRodataField(g, f, m.node(ref_node).a, field_name, arr_ty);
    }
    if m.node(ref_node).tag != core::Tag.reference { return emit::RodataEntry {}, false; }
    let ref = m.reference(ref_node);
    if ref.unit == 0 || ref.unit == m.unit {
        let _, bound_here = bindGet(g, f, ref.binding);
        if bound_here { return emit::RodataEntry {}, false; }
        let _, is_poly = g.s.polymorphic.get(polyKey(f, ref.binding));
        if is_poly { return emit::RodataEntry {}, false; }
    }
    return resolveDirectTable(g, g.resolve(m, ref), false);
}

fn resolveDirectTable(g: Generator&, target: BindingRef, replay: bool) -> emit::RodataEntry, bool {
    if !g.hasUnit(target.unit) { return emit::RodataEntry {}, false; }
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body || body.is_function || body.scheme.variables.len != 0 { return emit::RodataEntry {}, false; }
    let root = unwrapSingleBody(tm, body.root);
    if root == 0 { return emit::RodataEntry {}, false; }
    let node = tm.node(root);
    let staged = node.tag == core::Tag.staging && node.c == squid_check_typed_staging::opCode(squid_check_typed_staging::Op.evaluate);
    if !staged && node.tag != core::Tag.array { return emit::RodataEntry {}, false; }
    let entry, ready = resolveTableData(g, tm, target, root, staged);
    // Replayed bodies already carry their own inline edges and operand sites.
    if ready && !replay {
        g.recordInlined(target.unit, target.binding);
        reloc::unpatchableOperand(target.unit, root);
    }
    return entry, ready;
}

fn primitiveRodataStep(tag: wasmty::Tag) -> u32 {
    match tag {
        boolean, u8_, i8_ => { return 1; },
        u16_, i16_ => { return 2; },
        u32_, i32_, f32_ => { return 4; },
        u64_, i64_, f64_ => { return 8; },
        _ => { return 0; },
    }
}

// Classifies constant-array elements eligible for direct .rodata storage:
//   kind 0 = primitive scalar (1/2/4/8 bytes)
//   kind 1 = single-constructor unboxed scalar newtype (1/2/4/8 bytes)
//   kind 2 = multi-constructor fieldless enum (1/2/4-byte tag only)
//   kind 3 = unboxed flat tuple of primitive scalars (2/4/8 bytes)
fn rodataElemKind(g: Generator&, elem_ty: Ty, allow_extra: bool) -> u32, u32, wasmty::Tag, bool {
    if g.types.isDomain(elem_ty) { return 0, 0, wasmty::Tag.unit, false; }
    let elem_tag = tagOf(g, elem_ty);
    let prim_step = primitiveRodataStep(elem_tag);
    if prim_step != 0 { return prim_step, 0, elem_tag, true; }
    if !allow_extra { return 0, 0, wasmty::Tag.unit, false; }
    if elem_tag != wasmty::Tag.nominal && elem_tag != wasmty::Tag.tuple {
        return 0, 0, wasmty::Tag.unit, false;
    }
    let boxed, berr = g.types.boxed(elem_ty);
    if berr != Error.none || boxed { return 0, 0, wasmty::Tag.unit, false; }
    let fb, fberr = g.types.flatBytes(elem_ty);
    if fberr != Error.none || (fb != 1 && fb != 2 && fb != 4 && fb != 8) {
        return 0, 0, wasmty::Tag.unit, false;
    }
    if elem_tag == wasmty::Tag.tuple {
        if fb < 2 { return 0, 0, wasmty::Tag.unit, false; }
        let items = g.types.tupleItems(elem_ty);
        if items.len == 0 || items.len > 8 { return 0, 0, wasmty::Tag.unit, false; }
        for idx in 0..items.len {
            let it = items[idx];
            if g.types.isDomain(it) { return 0, 0, wasmty::Tag.unit, false; }
            let istep = primitiveRodataStep(tagOf(g, it));
            if istep == 0 { return 0, 0, wasmty::Tag.unit, false; }
            let ioff, oerr = g.types.tupleItemByteOffset(elem_ty, idx);
            if oerr != Error.none || ioff + istep > fb { return 0, 0, wasmty::Tag.unit, false; }
        }
        return fb, 3, wasmty::Tag.u64_, true;
    }
    let is_pk, _, pk_err = g.types.packedBitfieldCarrier(elem_ty);
    if pk_err != Error.none || is_pk { return 0, 0, wasmty::Tag.unit, false; }
    let cases, cerr = g.types.variants(elem_ty);
    if cerr != Error.none || cases.len == 0 { return 0, 0, wasmty::Tag.unit, false; }
    if cases.len == 1 {
        let outlined, oerr = g.types.variantOutlined(elem_ty, 0);
        if oerr != Error.none || outlined { return 0, 0, wasmty::Tag.unit, false; }
        let pty = g.types.variant_payloads[cases.payloads];
        if g.types.isDomain(pty) { return 0, 0, wasmty::Tag.unit, false; }
        let ptag = tagOf(g, pty);
        let pstep = primitiveRodataStep(ptag);
        if pstep == 0 || pstep != fb { return 0, 0, wasmty::Tag.unit, false; }
        return pstep, 1, ptag, true;
    }
    let is_sn, _, _, _, _, _, _, sn_err = g.types.scalarNiche(elem_ty);
    if sn_err != Error.none || is_sn { return 0, 0, wasmty::Tag.unit, false; }
    let is_fn, _, _, _, _, _, fn_err = g.types.fieldNiche(elem_ty);
    if fn_err != Error.none || is_fn { return 0, 0, wasmty::Tag.unit, false; }
    let is_dn, _, _, _, _, _, dn_err = g.types.disjointNiche(elem_ty);
    if dn_err != Error.none || is_dn { return 0, 0, wasmty::Tag.unit, false; }
    for ci in 0..(cases.len as i64) {
        let outlined, oerr = g.types.variantOutlined(elem_ty, ci);
        if oerr != Error.none || outlined { return 0, 0, wasmty::Tag.unit, false; }
        let pty = g.types.variant_payloads[cases.payloads + ci];
        let pb, pberr = g.types.flatBytes(pty);
        if pberr != Error.none || pb != 0 { return 0, 0, wasmty::Tag.unit, false; }
    }
    let tag_bytes, _, serr = g.types.sumTagInfo(elem_ty);
    if serr != Error.none || tag_bytes != fb { return 0, 0, wasmty::Tag.unit, false; }
    return tag_bytes, 2, wasmty::Tag.u32_, true;
}

fn extractConstRodataElem(g: Generator&, tm: const Module&, id: u32, elem_ty: Ty, kind: u32, inner_tag: wasmty::Tag) -> u32, u32, bool {
    if id == 0 { return 0, 0, false; }
    if kind == 0 { return extractConstScalar(tm, id, inner_tag); }
    let n = tm.node(id);
    if kind == 1 {
        if n.tag != core::Tag.construct || n.b == 0 { return 0, 0, false; }
        if hasConstructorInvariants(g, tm, tm.typeOf(id), tm.constructor(n.a).tag) { return 0, 0, false; }
        return extractConstScalar(tm, n.b, inner_tag);
    }
    if kind == 2 {
        if n.tag != core::Tag.construct || n.b != 0 { return 0, 0, false; }
        let tag = tm.constructor(n.a).tag;
        if hasConstructorInvariants(g, tm, tm.typeOf(id), tag) { return 0, 0, false; }
        return tag, 0, true;
    }
    if n.tag != core::Tag.product { return 0, 0, false; }
    let items = g.types.tupleItems(elem_ty);
    let parts = tm.children(id);
    if parts.len != items.len { return 0, 0, false; }
    var bits: u64 = 0;
    for idx in 0..items.len {
        let it = items[idx];
        let itag = tagOf(g, it);
        let istep = primitiveRodataStep(itag);
        let ioff, oerr = g.types.tupleItemByteOffset(elem_ty, idx);
        if oerr != Error.none || istep == 0 || ioff + istep > 8 { return 0, 0, false; }
        let ilo, ihi, ok = extractConstScalar(tm, parts[idx], itag);
        if !ok { return 0, 0, false; }
        var val: u64 = (ilo as u64) | ((ihi as u64) << 32);
        if istep == 1 { val &= 0xff; }
        else if istep == 2 { val &= 0xffff; }
        else if istep == 4 { val &= 0xffffffff; }
        bits |= val << ((ioff * 8) as u64);
    }
    return bits as! u32, (bits >> 32) as! u32, true;
}

fn resolveTableData(g: Generator&, tm: const Module&, target: BindingRef, root: u32, staged: bool) -> emit::RodataEntry, bool {
    let key = emit::key64(target.unit, target.binding);
    let cached, found = g.s.rodata_map.get(key);
    if found && cached != 0 && ((cached - 1) as i64) < g.s.rodata_entries.len {
        return g.s.rodata_entries[(cached - 1) as i64], true;
    }
    if g.s.parallel_readonly {
        for i in emit::par_table_base..emit::par_table_keys.len {
            if emit::par_table_keys[i] == key {
                return emit::par_tables[i], true;
            }
        }
    }
    let arr_ty, aerr = g.types.lower(tm, tm.binding(target.binding).ty, Env {});
    if aerr != Error.none {
        g.dropFailure();
        return emit::RodataEntry {}, false;
    }
    if tagOf(g, arr_ty) != wasmty::Tag.array { return emit::RodataEntry {}, false; }
    let elem_ty = g.types.node(arr_ty).a;
    let step, elem_kind, inner_tag, elem_ok = rodataElemKind(g, elem_ty, !staged);
    if !elem_ok { return emit::RodataEntry {}, false; }
    let children = tm.children(root);
    if !staged {
        if !rodataFits(g, children.len as u32, step) { return emit::RodataEntry {}, false; }
        for child in children {
            let _, _, ok = extractConstRodataElem(g, tm, child, elem_ty, elem_kind, inner_tag);
            if !ok { return emit::RodataEntry {}, false; }
        }
    }
    if g.s.parallel_readonly {
        var count = children.len as u32;
        if staged {
            emit::par_table_probe = true;
            let table, ready = stagedRodata(g, tm, root, elem_ty, step);
            emit::par_table_probe = false;
            if !ready {
                emit::abortParallel(g, 6);
                return emit::RodataEntry {}, false;
            }
            return emit::proposeTableAt(g, key, elem_ty, step, table.count, table.data_start), true;
        } else if count * step <= 16 {
            var small_bytes: u8[16] = [0; 16];
            var sb_len: i64 = 0;
            for child in children {
                let low, high, _ = extractConstRodataElem(g, tm, child, elem_ty, elem_kind, inner_tag);
                if step >= 1 { small_bytes[sb_len] = low as! u8; sb_len += 1; }
                if step >= 2 { small_bytes[sb_len] = (low >> 8) as! u8; sb_len += 1; }
                if step >= 4 {
                    small_bytes[sb_len] = (low >> 16) as! u8; sb_len += 1;
                    small_bytes[sb_len] = (low >> 24) as! u8; sb_len += 1;
                }
                if step >= 8 {
                    small_bytes[sb_len] = high as! u8; sb_len += 1;
                    small_bytes[sb_len] = (high >> 8) as! u8; sb_len += 1;
                    small_bytes[sb_len] = (high >> 16) as! u8; sb_len += 1;
                    small_bytes[sb_len] = (high >> 24) as! u8; sb_len += 1;
                }
            }
            return emit::proposeTableSmall(g, key, elem_ty, step, count, small_bytes[..sb_len]), true;
        }
        return emit::proposeTable(g, key, elem_ty, step, count), true;
    }
    var entry = emit::RodataEntry {};
    if staged {
        let table, ready = stagedRodata(g, tm, root, elem_ty, step);
        if !ready { return entry, false; }
        entry = table;
    } else {
        entry = beginRodata(g, elem_ty, step, children.len as u32);
        for child in children {
            let low, high, _ = extractConstRodataElem(g, tm, child, elem_ty, elem_kind, inner_tag);
            appendRodataScalar(g, step, low, high);
        }
    }
    g.s.rodata_entries.push(entry);
    let ro_val = g.s.rodata_entries.len as u32;
    g.s.rodata_map.put(key, ro_val);
    emit::recordParentRodataMap(key, ro_val);
    return entry, true;
}

fn emitRodataRead(g: Generator&, f: Fn&, rd: emit::RodataEntry, idx_node: u32, id: u32) -> Val, Error {
    let position, perr = expr(g, f, idx_node);
    if perr != Error.none { return position, perr; }
    if position.ty == wasmty::never { return neverVal(), Error.none; }
    let index, ierr = scalarLocal(g, f, position, id);
    if ierr != Error.none { return neverVal(), ierr; }
    let cf, known = constU32(f, index);
    if known && cf.value < rd.count {
        useConstU32(cf);
        let zero = constLocal(g, f, 0);
        return loadElement(g, f, zero, rd.addr + cf.value * rd.step, rd.elem_ty, id);
    }
    var skip_bounds = isProvenAccess(f, id);
    if (position.ty == wasmty::u8_ && rd.count >= 256) ||
        (position.ty == wasmty::u16_ && rd.count >= 65536) {
        skip_bounds = true;
    }
    let cm = findCheckedMask(f, index);
    if cm >= 0 && f.checked_masks[cm].has_const && f.checked_masks[cm].max_const < rd.count {
        skip_bounds = true;
    }
    if !skip_bounds && !f.checked_range.is_view && f.checked_range.end_local != 0xffffffff && index == f.checked_range.index {
        let ce, ek = constU32(f, f.checked_range.end_local);
        if ek && ce.value <= rd.count {
            useConstU32(ce);
            skip_bounds = true;
        }
    }
    if !skip_bounds { skip_bounds = hasConstantBound(f, index, rd.count); }
    if !skip_bounds {
        lget(g, index);
        i32Const(g, rd.count);
        op(g, OP_i32_ge_u);
        trapBounds(g, f, id);
    }
    let scaled = if rd.step == 1 { index } else { emitScaledBytes(g, f, index, rd.step) };
    return readElementAt(g, f, scaled, rd.addr, rd.elem_ty, id);
}

fn emitRodataCheckedGet(
    g: Generator&,
    f: Fn&,
    rd: emit::RodataEntry,
    idx_node: u32,
    result_ty: Ty,
    just_tag: u32,
    nothing_tag: u32,
    id: u32,
) -> Val, Error {
    let position, perr = expr(g, f, idx_node);
    if perr != Error.none { return position, perr; }
    if position.ty == wasmty::never { return neverVal(), Error.none; }
    let index, ierr = scalarLocal(g, f, position, id);
    if ierr != Error.none { return neverVal(), ierr; }
    if rd.count == 0 {
        return wrapVariant(g, f, result_ty, nothing_tag, unitVal(), id, false);
    }
    let cf, known = constU32(f, index);
    if known {
        useConstU32(cf);
        if cf.value < rd.count {
            let zero = constLocal(g, f, 0);
            let elem, eerr = loadElement(g, f, zero, rd.addr + cf.value * rd.step, rd.elem_ty, id);
            if eerr != Error.none { return neverVal(), eerr; }
            return wrapVariant(g, f, result_ty, just_tag, elem, id, false);
        }
        return wrapVariant(g, f, result_ty, nothing_tag, unitVal(), id, false);
    }
    var always_in = false;
    if (position.ty == wasmty::u8_ && rd.count >= 256) ||
        (position.ty == wasmty::u16_ && rd.count >= 65536) {
        always_in = true;
    }
    let cm = findCheckedMask(f, index);
    if cm >= 0 && f.checked_masks[cm].has_const && f.checked_masks[cm].max_const < rd.count {
        always_in = true;
    }
    if !always_in && !f.checked_range.is_view && f.checked_range.end_local != 0xffffffff && index == f.checked_range.index {
        let ce, ek = constU32(f, f.checked_range.end_local);
        if ek && ce.value <= rd.count {
            useConstU32(ce);
            always_in = true;
        }
    }
    if !always_in { always_in = hasConstantBound(f, index, rd.count); }
    if always_in {
        let scaled = if rd.step == 1 { index } else { emitScaledBytes(g, f, index, rd.step) };
        let elem, eerr = readElementAt(g, f, scaled, rd.addr, rd.elem_ty, id);
        if eerr != Error.none { return neverVal(), eerr; }
        return wrapVariant(g, f, result_ty, just_tag, elem, id, false);
    }
    let out_val, oerr = fresh(g, f, result_ty, id);
    if oerr != Error.none { return neverVal(), oerr; }
    lget(g, index);
    i32Const(g, rd.count);
    op(g, OP_i32_lt_u);
    let branch = open(g, f, OP_if_);
    let scaled = if rd.step == 1 { index } else { emitScaledBytes(g, f, index, rd.step) };
    let elem, eerr = readElementAt(g, f, scaled, rd.addr, rd.elem_ty, id);
    if eerr != Error.none { return neverVal(), eerr; }
    let jv, jerr = wrapVariant(g, f, result_ty, just_tag, elem, id, false);
    if jerr != Error.none { return neverVal(), jerr; }
    let c1 = copy(g, f, jv, out_val, id);
    if c1 != Error.none { return neverVal(), c1; }
    popCheckedArraysAt(f, branch);
    op(g, OP_else_);
    let nv, nerr = wrapVariant(g, f, result_ty, nothing_tag, unitVal(), id, false);
    if nerr != Error.none { return neverVal(), nerr; }
    let c2 = copy(g, f, nv, out_val, id);
    if c2 != Error.none { return neverVal(), c2; }
    popCheckedArraysAt(f, branch);
    close(g, f);
    return out_val, Error.none;
}

// Calls the runtime to grow an array to `next_len` elements. A mutable worker
// has the array's entry where others have a slot and a generation.
fn growArray(g: Generator&, f: Fn&, dst: Val, entry: u32, length: u32, next_len: u32, need: u32, cap: u32, step: u32) {
    let rt = g.runtime_();
    if findWorkerM(g, f, w(g, dst, 0), w(g, dst, 1)) >= 0 {
        // Only fork-free code can use a worker. push_grow never
        // consults the slot for that runtime.
        i32Const(g, 0);
        lget(g, entry);
        lget(g, need);
        lget(g, length);
        i32Const(g, step);
        lget(g, cap);
        callf(g, rt.push_grow);
    } else {
        lget(g, w(g, dst, 0));
        lget(g, w(g, dst, 1));
        lget(g, next_len);
        i32Const(g, step);
        callf(g, rt.reserve);
    }
}
// The capacity check below is only meaningful for a non-wrapping sum.
fn checkedLengthSum(g: Generator&, f: Fn&, length: u32, extra: u32, length_max: u32, extra_max: u32) -> u32 {
    let next = local32(g, f);
    lget(g, length);
    lget(g, extra);
    op(g, OP_i32_add);
    if extra_max <= 0xffffffff - length_max {
        useScalarUpper(f, length, length_max);
        useScalarUpper(f, extra, extra_max);
        lset(g, next);
        recordTighterConstMask(f, next, length_max + extra_max);
    } else {
        ltee(g, next);
        lget(g, length);
        op(g, OP_i32_lt_u);
        trap(g, f);
    }
    return next;
}
// Growth can relocate the payload. Keep only the entry across the
// call, then reload the base before storing. A mutable worker receives
// the checked entry instead of a (slot, generation) pair.
fn reserveArray(g: Generator&, f: Fn&, dst: Val, entry: u32, length: u32, next_len: u32, step: u32) {
    let fast = entry != 0xffffffff;
    let worker = fast && findWorkerM(g, f, w(g, dst, 0), w(g, dst, 1)) >= 0;
    var need: u32 = 0;
    var cap: u32 = 0;
    var grow: u32 = 0;
    if fast {
        let max_elems = if rt::capacity_mask / step < rt::max_elements { rt::capacity_mask / step } else { rt::max_elements };
        let bounded = scalarAtMost(f, next_len, max_elems);
        need = emitScaledBytes(g, f, next_len, step);
        cap = local32(g, f);
        lget(g, entry);
        loadI32(g, rt::entry_capacity);
        if worker || knownMutable(g, f, dst) {
            if worker { ltee(g, cap); }
            i32Const(g, rt::capacity_mask);
            op(g, OP_i32_and);
            lget(g, need);
            op(g, OP_i32_lt_u);
            if !bounded {
                lget(g, next_len);
                i32Const(g, max_elems);
                op(g, OP_i32_gt_u);
                if worker { trap(g, f); } else { op(g, OP_i32_or); }
            }
        } else {
            ltee(g, cap);
            i32Const(g, 0);
            op(g, OP_i32_lt_s);
            if !bounded {
                lget(g, next_len);
                i32Const(g, max_elems);
                op(g, OP_i32_le_u);
                op(g, OP_i32_and);
            }
            lget(g, need);
            lget(g, cap);
            i32Const(g, rt::capacity_mask);
            op(g, OP_i32_and);
            op(g, OP_i32_le_u);
            op(g, OP_i32_and);
            op(g, OP_i32_eqz);
        }
        grow = open(g, f, OP_if_);
    }
    growArray(g, f, dst, entry, length, next_len, need, cap, step);
    if fast {
        popCheckedArraysAt(f, grow);
        close(g, f);
    }
    recordMutableScoped(g, f, dst);
}

// Room for `length` elements, not zero, in an array that never had any.
fn fillFreshArray(g: Generator&, f: Fn&, entry: u32, length: u32, step: u32) {
    lget(g, length);
    i32Const(g, if rt::capacity_mask / step < rt::max_elements { rt::capacity_mask / step } else { rt::max_elements });
    op(g, OP_i32_gt_u);
    trap(g, f);
    let need = emitScaledBytes(g, f, length, step);
    let size = local32(g, f);
    let base = local32(g, f);
    if !wasm::singleShotEnabled() && !wasm::memory64Enabled() && !g.runtime_().has_fork {
        let rt = g.runtime_();
        let aligned = local32(g, f);
        lget(g, need);
        i32Const(g, 4096);
        op(g, OP_i32_le_u);
        lget(g, need);
        gget(g, rt.stack_limit);
        gget(g, rt.stack_pointer);
        ltee(g, base);
        op(g, OP_i32_sub);
        op(g, OP_i32_le_u);
        op(g, OP_i32_and);
        let on_stack = open(g, f, OP_if_);
        lget(g, entry);
        lget(g, base);
        storeI32(g, rt::entry_base);
        lget(g, entry);
        lget(g, need);
        i32Const(g, rt::state_stack);
        op(g, OP_i32_or);
        storeI32(g, rt::entry_capacity);
        lget(g, need);
        i32Const(g, 15);
        op(g, OP_i32_add);
        i32Const(g, 0xfffffff0);
        op(g, OP_i32_and);
        ltee(g, aligned);
        lget(g, base);
        op(g, OP_i32_add);
        gset(g, rt.stack_pointer);
        gget(g, rt.stack_live_bytes);
        lget(g, aligned);
        op(g, OP_i32_add);
        gset(g, rt.stack_live_bytes);
        popCheckedArraysAt(f, on_stack);
        op(g, OP_else_);
        lget(g, need);
        callf(g, rt.heap_alloc);
        lset(g, size);
        lset(g, base);
        lget(g, entry);
        lget(g, base);
        storeI32(g, rt::entry_base);
        lget(g, entry);
        lget(g, size);
        i32Const(g, rt::state_heap);
        op(g, OP_i32_or);
        storeI32(g, rt::entry_capacity);
        close(g, f);
        return;
    }
    lget(g, need);
    callf(g, g.runtime_().heap_alloc);
    lset(g, size);
    lset(g, base);
    lget(g, entry);
    lget(g, base);
    storeI32(g, rt::entry_base);
    lget(g, entry);
    lget(g, size);
    i32Const(g, rt::state_heap);
    op(g, OP_i32_or);
    storeI32(g, rt::entry_capacity);
}

fn isStringAsBytesTarget(g: Generator&, target: BindingRef) -> bool {
    let resolved = followAliasTarget(g, target);
    if !g.hasUnit(resolved.unit) { return false; }
    let tm .= g.units[resolved.unit - 1];
    let body .= tm.body(resolved.binding);
    if !body || !body.is_function || body.runtime || body.scheme.variables.len != 0 ||
        squid_parse_ast::isNoInlineHint(tm.binding(resolved.binding).capability_parameters.inline_hint) { return false; }
    let params = tm.bodyParameters(body);
    if params.len != 1 || params[0].binding == 0 { return false; }
    let pty, pok = lowerInEnv(g, tm, params[0].ty, Env {});
    if !pok || !isPreludeStringDirect(g, pty) { return false; }
    let body_id = unwrapSingleBody(tm, scratchReturned(tm, unwrapSingleBody(tm, body.root)));
    if body_id == 0 { return false; }
    let root = tm.node(body_id);
    if root.tag != core::Tag.suite && root.tag != core::Tag.block_ { return false; }
    let ch = tm.children(body_id);
    if ch.len != 2 { return false; }
    let bind = tm.node(unwrapSingleBody(tm, ch[0]));
    if bind.tag != core::Tag.pattern_bind || bind.c != 0 { return false; }
    let bpat = tm.pattern(bind.a);
    if bpat.tag != core::PatternTag.constructor || bpat.b == 0 || localRef(tm, bind.b) != params[0].binding { return false; }
    let inner_pat = tm.pattern(bpat.b);
    if inner_pat.tag != core::PatternTag.bind || inner_pat.a == 0 { return false; }
    let inner_b = inner_pat.a;
    let view_id = scratchReturned(tm, unwrapSingleBody(tm, ch[1]));
    if view_id == 0 { return false; }
    let vn = tm.node(view_id);
    if vn.tag != core::Tag.storage { return false; }
    let vop, vok = ops::opFromCode(vn.c);
    if vok != squid_error::Error.none { return false; }
    let vch = tm.children(view_id);
    if vop == ops::Op.full_view && vch.len == 1 && localRef(tm, vch[0]) == inner_b { return true; }
    if vop == ops::Op.view && vch.len == 3 && localRef(tm, vch[0]) == inner_b &&
        isConstIntVal(tm, vch[1], 0) {
        if lengthReceiver(tm, vch[2]) == inner_b { return true; }
        let ln = tm.node(vch[2]);
        if ln.tag == core::Tag.project && localRef(tm, ln.a) == inner_b {
            let lsp = tm.fieldSpelling(tm.projection(ln.b).field);
            if lsp.present && lsp.value == "length" { return true; }
        }
    }
    return false;
}

// Unwrap view / `String.as_bytes` wrappers around a fixed array/string literal or `.rodata` constant.
// When `record` is false, performs read-only inspection (no inline/alias recording).
fn unwrapFixedExtendSource(g: Generator&, f: const Fn&, m: const Module&, source: u32, record: bool = true) -> u32, bool {
    var cur = source;
    var is_str_bytes = false;
    for _ in 0..4 {
        let n = m.node(cur);
        if n.tag == core::Tag.storage {
            let sop, sok = ops::opFromCode(n.c);
            if sok == squid_error::Error.none {
                let sch = m.children(cur);
                if sop == ops::Op.full_view && sch.len == 1 {
                    cur = sch[0];
                    continue;
                }
                if sop == ops::Op.view && sch.len == 3 && isConstIntVal(m, sch[1], 0) {
                    let lr = lengthReceiver(m, sch[2]);
                    if lr != 0 && lr == localRef(m, sch[0]) {
                        cur = sch[0];
                        continue;
                    }
                }
            }
        } else if n.tag == core::Tag.call {
            let ci = m.call(cur);
            if ci.arguments.len == 1 {
                let target = g.resolve(m, ci.target);
                let resolved = followAliasTarget(g, target);
                if g.hasUnit(resolved.unit) {
                    let tm .= g.units[resolved.unit - 1];
                    let body .= tm.body(resolved.binding);
                    if body && forwardsStorageOp(tm, body, ops::Op.full_view, 1) {
                        if record {
                            if resolved != target { let _ = recordAliasChain(g, target); }
                            g.recordInlined(resolved.unit, resolved.binding);
                        }
                        cur = ci.arguments[0];
                        continue;
                    }
                    if isStringAsBytesTarget(g, target) {
                        if record {
                            if resolved != target { let _ = recordAliasChain(g, target); }
                            g.recordInlined(resolved.unit, resolved.binding);
                        }
                        cur = ci.arguments[0];
                        is_str_bytes = true;
                        continue;
                    }
                }
            }
        } else if n.tag == core::Tag.project {
            let sty, ok_s = lowerInEnv(g, m, m.typeOf(n.a), f.env);
            if ok_s {
                let identity, has_id = g.receiverIdentity(sty);
                if has_id {
                    let target, found = g.dispatchTarget(m, identity, m.projection(n.b).field, types::Operator.none);
                    if found {
                        let resolved = followAliasTarget(g, target);
                        if g.hasUnit(resolved.unit) {
                            let tm .= g.units[resolved.unit - 1];
                            let body .= tm.body(resolved.binding);
                            if body && forwardsStorageOp(tm, body, ops::Op.full_view, 1) {
                                if record {
                                    if resolved != target { let _ = recordAliasChain(g, target); }
                                    g.recordInlined(resolved.unit, resolved.binding);
                                }
                                cur = n.a;
                                continue;
                            }
                            if isStringAsBytesTarget(g, target) {
                                if record {
                                    if resolved != target { let _ = recordAliasChain(g, target); }
                                    g.recordInlined(resolved.unit, resolved.binding);
                                }
                                cur = n.a;
                                is_str_bytes = true;
                                continue;
                            }
                        }
                    }
                }
            }
        }
        break;
    }
    return cur, is_str_bytes;
}

// A plain array can consume a literal's scalar values without ever giving
// the source a handle. Decide before emitting either argument. In particular
// a rejected wrapper must still evaluate both arguments exactly once.
recursive fn tryFixedExtend(g: Generator&, f: Fn&, receiver: u32, source: u32, id: u32, prepared: Val) -> Val, bool, Error {
    let m .= g.units[f.unit - 1];
    let src_inner, is_str_bytes = unwrapFixedExtendSource(g, f, m, source, false);
    let literal = m.node(src_inner).tag == core::Tag.array;
    let empty_lit = literal && m.children(src_inner).len == 0;
    if literal && !empty_lit && mayFork(g, f) { return neverVal(), false, Error.none; }
    var rd = emit::RodataEntry {};
    var constant = false;
    if !is_str_bytes { rd, constant = tryResolveRodata(g, f, src_inner); }
    if !literal && !constant { return neverVal(), false, Error.none; }
    let ty, ok = lowerInEnv(g, m, m.typeOf(receiver), f.env);
    if !ok || tagOf(g, ty) != wasmty::Tag.array || g.types.arrayFrozen(ty) { return neverVal(), false, Error.none; }
    let element = g.types.node(ty).a;
    if literal {
        // Only primitive scalars. A nested owner requires a deep copy,
        // and a packed or sequence literal has its own representation.
        if element <= wasmty::unit || element >= wasmty::never { return neverVal(), false, Error.none; }
        let src_ty, known = lowerInEnv(g, m, m.typeOf(src_inner), f.env);
        if !known { return neverVal(), false, Error.none; }
        if is_str_bytes {
            if element != wasmty::u8_ || !isPreludeStringDirect(g, src_ty) { return neverVal(), false, Error.none; }
        } else if src_ty != ty {
            return neverVal(), false, Error.none;
        }
    } else if element != rd.elem_ty { return neverVal(), false, Error.none; }
    let _, _ = unwrapFixedExtendSource(g, f, m, source, true);
    let direct = localRef(m, receiver) != 0;
    var dst = prepared;
    if dst.ty == wasmty::never {
        let value, derr = expr(g, f, receiver);
        if derr != Error.none { return value, true, derr; }
        dst = value;
    }
    if empty_lit { return dst, true, Error.none; }
    var items = Vals {};
    if literal {
        // Run every expression before growing the destination. They can
        // read its old length or contents, trap, or exit the enclosing body.
        let values, err = literalValues(g, f, src_inner);
        if err != Error.none { return neverVal(), true, err; }
        items = values;
    }
    let result, err = emitFixedExtend(g, f, dst, direct, rd, items, id);
    return result, true, err;
}

// Both sources have a known count. Reserve once and reload the base after
// possible relocation. Publish the new length only after all stores.
fn emitFixedExtend(g: Generator&, f: Fn&, dst: Val, is_direct: bool, rd: emit::RodataEntry, items: Vals, id: u32) -> Val, Error {
    let count = if items.len != 0 { items.len } else { rd.count };
    let element, eerr = elementOf(g, f, dst.ty, id);
    if eerr != Error.none { return neverVal(), eerr; }
    let step, sterr = stride(g, f, element, id);
    if sterr != Error.none { return neverVal(), sterr; }
    let fast_eligible = !mayFork(g, f) && step > 0 && step <= 65536 && tagOf(g, dst.ty) == wasmty::Tag.array;
    var dst_entry: u32 = 0xffffffff;
    var dst_len: u32 = 0;
    if fast_eligible {
        dst_entry = ensureCheckedGrow(g, f, dst);
        dst_len = local32(g, f);
        lget(g, dst_entry);
        loadI32(g, rt::entry_length);
        lset(g, dst_len);
    } else {
        let dl, dlerr = lengthOf(g, f, dst, id);
        if dlerr != Error.none { return neverVal(), dlerr; }
        dst_len = dl;
    }
    var next_len = dst_len;
    if count > 0 {
        next_len = local32(g, f);
        lget(g, dst_len);
        i32Const(g, count);
        op(g, OP_i32_add);
        let dst_max = storageLengthUpper(g, f, dst, dst_len, step);
        if count <= 0xffffffff - dst_max {
            useScalarUpper(f, dst_len, dst_max);
            lset(g, next_len);
            recordTighterConstMask(f, next_len, dst_max + count);
        } else {
            ltee(g, next_len);
            lget(g, dst_len);
            op(g, OP_i32_lt_u);
            trap(g, f);
        }
    }
    reserveArray(g, f, dst, dst_entry, dst_len, next_len, step);
    if count > 0 {
        if !fast_eligible {
            dst_entry = ensureCheckedGrow(g, f, dst);
        }
        let dst_base = local32(g, f);
        lget(g, dst_entry);
        loadI32(g, rt::entry_base);
        lset(g, dst_base);
        let dst_ptr = emitOffsetAddress(g, f, dst_base, dst_len, step);
        if mayFork(g, f) {
            recordBeforeWrite(g, f, w(g, dst, 0), dst_entry, rt::entry_length, 4);
            let copy_bytes = if items.len != 0 { count * step } else { rd.byte_len };
            if copy_bytes != 0 {
                recordBeforeWrite(g, f, w(g, dst, 0), dst_ptr, 0, copy_bytes);
            }
        }
        if items.len != 0 {
            let error = storeLiteralValues(g, f, dst_ptr, step, items, id);
            if error != Error.none { return neverVal(), error; }
        } else {
            storeRodata(g, dst_ptr, rd);
        }
        lget(g, dst_entry);
        lget(g, next_len);
        storeI32(g, rt::entry_length);
    }
    if is_direct && tagOf(g, dst.ty) == wasmty::Tag.array {
        invalidateCheckedOwner(g, f, dst, true);
    } else {
        invalidateCheckedArrayState(f, true);
    }
    return dst, Error.none;
}

fn storeRodata(g: Generator&, dst_ptr: u32, rd: emit::RodataEntry) {
    // The small-copy path embeds actual bytes. Workers can emit it directly
    // whenever the entry's bytes are present in their data segment or local small buffer.
    let use_par_small = rd.data_start != 0xffffffff && (rd.data_start & 0x80000000) != 0;
    let small_off = if use_par_small { (rd.data_start & 0x7fffffff) as i64 } else { rd.data_start as i64 };
    let small_avail = if use_par_small {
        small_off + (rd.byte_len as i64) <= emit::par_small_rodata.len
    } else {
        rd.data_start != 0xffffffff && small_off + (rd.byte_len as i64) <= g.module.data.len
    };
    if rd.byte_len <= 16 && g.s.parallel_readonly && !small_avail {
        emit::abortParallel(g, 6);
    }
    if rd.byte_len <= 16 && small_avail {
        let src_bytes = if use_par_small {
            emit::par_small_rodata[small_off..small_off + (rd.byte_len as i64)]
        } else {
            g.module.data[small_off..small_off + (rd.byte_len as i64)]
        };
        var off: u32 = 0;
        while off < rd.byte_len {
            let rem = rd.byte_len - off;
            let di = off as i64;
            if rem >= 8 {
                let v64: u64 =
                    (src_bytes[di] as u64) |
                    ((src_bytes[di + 1] as u64) << 8) |
                    ((src_bytes[di + 2] as u64) << 16) |
                    ((src_bytes[di + 3] as u64) << 24) |
                    ((src_bytes[di + 4] as u64) << 32) |
                    ((src_bytes[di + 5] as u64) << 40) |
                    ((src_bytes[di + 6] as u64) << 48) |
                    ((src_bytes[di + 7] as u64) << 56);
                lget(g, dst_ptr);
                i64Const(g, v64 as! i64);
                memOp(g, OP_i64_store, 0, off);
                off += 8;
            } else if rem >= 4 {
                let v32: u32 =
                    (src_bytes[di] as u32) |
                    ((src_bytes[di + 1] as u32) << 8) |
                    ((src_bytes[di + 2] as u32) << 16) |
                    ((src_bytes[di + 3] as u32) << 24);
                lget(g, dst_ptr);
                i32Const(g, v32);
                memOp(g, OP_i32_store, 0, off);
                off += 4;
            } else if rem >= 2 {
                let v16: u32 = (src_bytes[di] as u32) | ((src_bytes[di + 1] as u32) << 8);
                lget(g, dst_ptr);
                i32Const(g, v16);
                memOp(g, OP_i32_store16, 0, off);
                off += 2;
            } else {
                lget(g, dst_ptr);
                i32Const(g, src_bytes[di] as u32);
                memOp(g, OP_i32_store8, 0, off);
                off += 1;
            }
        }
    } else {
        lget(g, dst_ptr);
        i32Const(g, rd.addr);
        i32Const(g, rd.byte_len);
        memoryCopyOp(g);
    }
}

fn coreSizedLengthConst(m: const Module&, ty: TId) -> u32, bool {
    let len_ty = collectionProofLength(m, ty);
    if len_ty == 0 { return 0, false; }
    let ln = m.types.node(len_ty);
    if ln.tag == types::Tag.nominal && storage::isLengthLiteral(ln.a, ln.b) {
        return storage::lengthLiteralValue(ln.b), true;
    }
    return 0, false;
}
// A zero count node means this is neither fill nor generate. Recognize
// wrappers only if both operands are forwarded unchanged and in order.
fn matchArrayInit(g: const Generator&, m: const Module&, id: u32) -> u32, u32, bool {
    let n = m.node(id);
    if n.tag == core::Tag.array_op {
        let kind = m.arrayOperation(id);
        let args = m.children(id);
        if args.len == 2 && (kind == collections::Op.fill || kind == collections::Op.generate) {
            return args[0], args[1], kind == collections::Op.generate;
        }
    }
    if n.tag != core::Tag.call { return 0, 0, false; }
    let call = m.call(id);
    let unit = if call.target.unit == 0 { m.unit } else { call.target.unit };
    if call.arguments.len != 2 || !g.hasUnit(unit) { return 0, 0, false; }
    let tm .= g.units[unit - 1];
    if call.target.binding >= tm.bindings.len { return 0, 0, false; }
    let body .= tm.body(call.target.binding);
    if !body || !body.is_function { return 0, 0, false; }
    let params = tm.bodyParameters(body);
    let root = forwardingRoot(tm, body.root);
    if params.len != 2 || root == 0 || tm.node(root).tag != core::Tag.array_op { return 0, 0, false; }
    let kind = tm.arrayOperation(root);
    if kind != collections::Op.fill && kind != collections::Op.generate { return 0, 0, false; }
    let args = tm.children(root);
    if args.len != 2 || localRef(tm, args[0]) != params[0].binding ||
        localRef(tm, args[1]) != params[1].binding { return 0, 0, false; }
    return call.arguments[0], call.arguments[1], kind == collections::Op.generate;
}

fn lookupAssociatedTarget(g: const Generator&, m: const Module&, identity: types::NominalIdentity, member: u32) -> BindingRef, bool {
    var owner_unit = m.unit;
    if identity.unit != 0 && identity.unit != 0xffffffff && g.hasUnit(identity.unit) { owner_unit = identity.unit; }
    for idx in 0..2 {
        if idx == 1 && owner_unit == m.unit { continue; }
        let catalog_unit = if idx == 1 { owner_unit } else { m.unit };
        let catalog .= g.units[catalog_unit - 1];
        for method in catalog.associated {
            if method.identity.unit != identity.unit || method.identity.decl != identity.decl { continue; }
            if method.member != member { continue; }
            var target = method.target;
            if target.unit == 0 { target.unit = catalog.unit; }
            if !g.hasUnit(target.unit) { continue; }
            let defining .= g.units[target.unit - 1];
            if defining.unit != m.unit && defining.binding(target.binding).private { continue; }
            return g.resolve(catalog, target), true;
        }
    }
    return BindingRef { 0, 0 }, false;
}

fn coreMethodDispatchTarget(g: const Generator&, m: const Module&, core_ty_in: u32, member: u32) -> BindingRef, bool {
    if core_ty_in == 0 || core_ty_in >= m.types.nodes.len || member == 0 {
        return BindingRef { 0, 0 }, false;
    }
    var ty = m.types.head(core_ty_in, 0);
    if m.types.node(ty).tag == types::Tag.usage { ty = m.types.node(ty).a; }
    ty = storage::unwrapShared(m.types, ty);
    let si = storage::info(m.types, ty);
    if si.present {
        if storage::isMinArray(si.value.kind) {
            let t, ok = lookupAssociatedTarget(g, m, types::NominalIdentity { 0xffffffff, storage::min_length_array }, member);
            if ok { return t, true; }
            return lookupAssociatedTarget(g, m, types::NominalIdentity { 0, 0xffffffff }, member);
        }
        if storage::isFixedOrShaped(si.value.kind) {
            let t, ok = lookupAssociatedTarget(g, m, types::NominalIdentity { 0xffffffff, storage::sized_array }, member);
            if ok { return t, true; }
            return lookupAssociatedTarget(g, m, types::NominalIdentity { 0, 0xffffffff }, member);
        }
        if si.value.kind == storage::sized_view {
            let t, ok = lookupAssociatedTarget(g, m, types::NominalIdentity { 0xffffffff, storage::sized_view }, member);
            if ok { return t, true; }
            return lookupAssociatedTarget(g, m, types::NominalIdentity { 0xffffffff, storage::view }, member);
        }
        if si.value.kind == storage::view || si.value.kind == storage::seq ||
            si.value.kind == storage::ref || si.value.kind == storage::link ||
            si.value.kind == storage::packed {
            return lookupAssociatedTarget(g, m, types::NominalIdentity { 0xffffffff, si.value.kind }, member);
        }
    }
    let tn = m.types.node(ty);
    if tn.tag == types::Tag.array || storage::arrayElement(m.types, ty).present {
        return lookupAssociatedTarget(g, m, types::NominalIdentity { 0, 0xffffffff }, member);
    }
    if tn.tag == types::Tag.nominal {
        return lookupAssociatedTarget(g, m, types::NominalIdentity { tn.a, tn.b }, member);
    }
    return lookupAssociatedTarget(g, m, types::NominalIdentity { 0, ty }, member);
}

recursive fn bodyCallsTarget(g: const Generator&, m: const Module&, id: u32, target: BindingRef, budget: i64&, depth: i64, visited: u32[64]&, visited_len: i64&, host_view_param: u32 = 0) -> bool {
    if id == 0 { return false; }
    if budget <= 0 || depth > 8 { return true; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        call => {
            let cinfo = m.call(id);
            let resolved = followAliasTarget(g, g.resolve(m, cinfo.target));
            if resolved == target { return true; }
            for arg in cinfo.arguments { if bodyCallsTarget(g, m, arg, target, budget, depth, visited, visited_len, host_view_param) { return true; } }
            // Primitives (unit == 0) and imported modules (acyclic DAG) cannot call back into `target`.
            if resolved.unit != target.unit || !g.hasUnit(resolved.unit) { return false; }
            for vi in 0..visited_len {
                if visited[vi] == resolved.binding { return false; }
            }
            let tm .= g.units[resolved.unit - 1];
            let tbody .= tm.body(resolved.binding);
            if !tbody || !tbody.is_function { return false; }
            if visited_len < 64 {
                visited[visited_len] = resolved.binding;
                visited_len += 1;
            }
            return bodyCallsTarget(g, tm, tbody.root, target, budget, depth + 1, visited, visited_len, 0);
        },
        suite, block_, product, record, array, array_op, storage, break_ => {
            for ch in m.children(id) { if bodyCallsTarget(g, m, ch, target, budget, depth, visited, visited_len, host_view_param) { return true; } }
            return false;
        },
        bind, construct => { return bodyCallsTarget(g, m, n.b, target, budget, depth, visited, visited_len, host_view_param); },
        return_, project, result_associated => { return bodyCallsTarget(g, m, n.a, target, budget, depth, visited, visited_len, host_view_param); },
        scalar, associated, logical => {
            return bodyCallsTarget(g, m, n.a, target, budget, depth, visited, visited_len, host_view_param) || bodyCallsTarget(g, m, n.b, target, budget, depth, visited, visited_len, host_view_param);
        },
        if_value, if_stmt => {
            return bodyCallsTarget(g, m, n.a, target, budget, depth, visited, visited_len, host_view_param) || bodyCallsTarget(g, m, n.b, target, budget, depth, visited, visited_len, host_view_param) || bodyCallsTarget(g, m, n.c, target, budget, depth, visited, visited_len, host_view_param);
        },
        pattern_bind => {
            return bodyCallsTarget(g, m, n.b, target, budget, depth, visited, visited_len, host_view_param) || bodyCallsTarget(g, m, n.c, target, budget, depth, visited, visited_len, host_view_param);
        },
        match_ => {
            for inp in m.matchInputs(id) { if bodyCallsTarget(g, m, inp, target, budget, depth, visited, visited_len, host_view_param) { return true; } }
            for arm in m.matchArms(id) {
                if bodyCallsTarget(g, m, arm.guard_, target, budget, depth, visited, visited_len, host_view_param) || bodyCallsTarget(g, m, arm.body, target, budget, depth, visited, visited_len, host_view_param) { return true; }
            }
            return false;
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            return bodyCallsTarget(g, m, linfo.first, target, budget, depth, visited, visited_len, host_view_param) || bodyCallsTarget(g, m, linfo.end, target, budget, depth, visited, visited_len, host_view_param) || bodyCallsTarget(g, m, linfo.body, target, budget, depth, visited, visited_len, host_view_param);
        },
        update => {
            let ui = m.updateInfo(id);
            if bodyCallsTarget(g, m, ui.root, target, budget, depth, visited, visited_len, host_view_param) || bodyCallsTarget(g, m, ui.value, target, budget, depth, visited, visited_len, host_view_param) { return true; }
            for sel in m.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index && bodyCallsTarget(g, m, sel.index, target, budget, depth, visited, visited_len, host_view_param) { return true; }
            }
            return false;
        },
        apply => {
            // A streaming host-view callback parameter (WASI fd_read adapter) cannot re-enter `target`.
            if host_view_param != 0 && m.unit == target.unit && localRef(m, n.a) == host_view_param {
                return bodyCallsTarget(g, m, n.b, target, budget, depth, visited, visited_len, host_view_param);
            }
            // Unwind direct curried/method applications (`f a1 ...`, `recv.method a1 ...`) so
            // non-recursive helpers like `View.has_slice` / `Array.has_slice` don't disable .bss scratch.
            var chain_args: u32[8] = [0; 8];
            var chain_len: i64 = 0;
            var cursor = id;
            while cursor != 0 && m.node(cursor).tag == core::Tag.apply {
                if chain_len >= 8 { return true; }
                chain_args[chain_len] = m.node(cursor).b;
                chain_len += 1;
                cursor = m.node(cursor).a;
            }
            if cursor == 0 { return true; }
            for ci in 0..chain_len {
                if bodyCallsTarget(g, m, chain_args[ci], target, budget, depth, visited, visited_len, host_view_param) { return true; }
            }
            var resolved = BindingRef { 0, 0 };
            let hn = m.node(cursor);
            if hn.tag == core::Tag.project {
                if bodyCallsTarget(g, m, hn.a, target, budget, depth, visited, visited_len, host_view_param) { return true; }
                let proj = m.projection(hn.b);
                if proj.variants.len != 0 || proj.field == 0 { return true; }
                let dt, found = coreMethodDispatchTarget(g, m, m.typeOf(hn.a), proj.field);
                if !found { return true; }
                resolved = followAliasTarget(g, dt);
            } else if hn.tag == core::Tag.reference {
                let ref = m.reference(cursor);
                if ref.unit == 0 && (m.binding(ref.binding).kind == squid_reuse_principal_interface::Kind.local ||
                    m.binding(ref.binding).kind == squid_reuse_principal_interface::Kind.parameter) {
                    return true;
                }
                resolved = followAliasTarget(g, g.resolve(m, ref));
            } else if hn.tag == core::Tag.call {
                let cinfo = m.call(cursor);
                for arg in cinfo.arguments {
                    if bodyCallsTarget(g, m, arg, target, budget, depth, visited, visited_len, host_view_param) { return true; }
                }
                resolved = followAliasTarget(g, g.resolve(m, cinfo.target));
            } else {
                return true;
            }
            if resolved.binding == 0 { return true; }
            if resolved == target { return true; }
            if resolved.unit != target.unit || !g.hasUnit(resolved.unit) { return false; }
            for vi in 0..visited_len {
                if visited[vi] == resolved.binding { return false; }
            }
            let tm .= g.units[resolved.unit - 1];
            let tbody .= tm.body(resolved.binding);
            if !tbody || !tbody.is_function { return false; }
            if visited_len < 64 {
                visited[visited_len] = resolved.binding;
                visited_len += 1;
            }
            return bodyCallsTarget(g, tm, tbody.root, target, budget, depth + 1, visited, visited_len, 0);
        },
        closure => { return true; },
        _ => { return false; },
    }
}

// Reserves static .bss linear memory in --single-shot mode for a top-level,
// non-escaping, fixed-size direct array inside a non-recursive exported entry,
// eliminating runtime.alloc_raw / runtime.stack and letting WASI use DirectMemory stdin.
fn tryAllocSingleShotStaticScratch(g: Generator&, f: Fn&, bytes: u32) -> u32, u32, bool {
    if !wasm::singleShotEnabled() || g.s.parallel_readonly {
        return 0, 0, false;
    }
    if f.loop_depth != 0 || f.inline_depth != 0 || f.self_tco_loop != 0xffffffff {
        return 0, 0, false;
    }
    if bytes == 0 || bytes > 65536 || g.s.ss_bss_bytes + bytes > 262144 {
        return 0, 0, false;
    }
    let inst = g.s.instances[f.instance_id];
    if inst.key.kind != emit::InstanceKind.named { return 0, 0, false; }
    let m .= g.units[f.unit - 1];
    let body .= m.body(inst.key.id);
    if !body || !body.exported { return 0, 0, false; }
    var host_view_param: u32 = 0;
    if inst.key.parent != 0 && ((inst.key.parent - 1) as i64) < g.s.call_specs.len {
        let spec = g.s.call_specs[(inst.key.parent - 1) as i64];
        let params = m.bodyParameters(body);
        if spec.len == 1 && spec.slots[0].kind == known_closure_host_view && params.len >= 1 {
            host_view_param = params[0].binding;
        }
    }
    var bud: i64 = 32768;
    var visited: u32[64] = [0; 64];
    var visited_len: i64 = 0;
    if bodyCallsTarget(g, m, body.root, BindingRef { f.unit, inst.key.id }, bud, 0, visited, visited_len, host_view_param) {
        return 0, 0, false;
    }
    if g.s.ss_static_cursor < rt::arenaStart() {
        g.s.ss_static_cursor = rt::arenaStart();
    }
    let addr = (g.s.ss_static_cursor + 15) & 0xfffffff0;
    let aligned_bytes = (bytes + 15) & 0xfffffff0;
    g.s.ss_static_cursor = addr + aligned_bytes;
    g.s.ss_bss_bytes += aligned_bytes;
    if !g.module.has_memory {
        g.module.has_memory = true;
        g.module.memory_pages = 1;
        g.module.memory_max_pages = 4096;
    }
    let base_loc = constLocal(g, f, addr);
    recordConstU32(f, base_loc, addr);
    return base_loc, addr, true;
}

// Pure aggregate construction may allocate boxes even though the stored
// bytes contain no pointers. Reclaim those boxes after each element copy.
recursive fn directGeneratorBody(g: Generator&, f: Fn&, m: const Module&, id: u32, left: i64&) -> bool {
    if id == 0 { return true; }
    if left <= 0 { return false; }
    left -= 1;
    let n = m.node(id);
    match n.tag {
        return_, construct => {
            let child = if n.tag == core::Tag.construct { n.b } else { n.a };
            return directGeneratorBody(g, f, m, child, left);
        },
        block_, suite, product, record => {
            for child in m.children(id) {
                if !directGeneratorBody(g, f, m, child, left) { return false; }
            }
            return true;
        },
        _ => { return bodyNoAlloc(g, f, m, id, left); },
    }
}

fn soaScalarStep(tag: wasmty::Tag) -> u32 {
    match tag {
        u8_, i8_, boolean => { return 1; },
        u16_, i16_ => { return 2; },
        u32_, i32_, f32_ => { return 4; },
        u64_, i64_, f64_ => { return 8; },
        _ => { return 0; },
    }
}

fn canPromoteSoaRecord(g: Generator&, f: const Fn&, elem_ty: Ty, id: u32) -> emit::SoaArray, bool {
    var soa = emit::SoaArray {};
    let boxed, berr = g.types.boxed(elem_ty);
    if berr != Error.none || boxed { return soa, false; }
    let cb, cberr = copiedBox(g, f, elem_ty, id);
    if cberr != Error.none || cb { return soa, false; }
    if invariantOwner(g, elem_ty).unit != 0 { return soa, false; }
    var rec_ty = elem_ty;
    var is_nom = false;
    if tagOf(g, elem_ty) == wasmty::Tag.nominal {
        let is_pk, _, pk_err = g.types.packedBitfieldCarrier(elem_ty);
        if pk_err != Error.none || is_pk { return soa, false; }
        let cases, cerr = g.types.variants(elem_ty);
        if cerr != Error.none || cases.len != 1 { return soa, false; }
        rec_ty = g.types.variant_payloads[cases.payloads];
        is_nom = true;
        if invariantOwner(g, rec_ty).unit != 0 { return soa, false; }
    }
    let rn = g.types.node(rec_ty);
    if rn.tag != wasmty::Tag.record || rn.b < 2 || rn.b > 8 { return soa, false; }
    let words, werr = g.types.layout(elem_ty);
    if werr != Error.none || words.len != (rn.b as i64) { return soa, false; }
    var total: u32 = 0;
    for fi in 0..(rn.b as i64) {
        let rf = g.types.recordField(rec_ty, fi);
        let fstep = soaScalarStep(tagOf(g, rf.ty));
        if fstep == 0 { return soa, false; }
        soa.col_ty[fi] = rf.ty;
        soa.col_step[fi] = fstep;
        soa.col_name[fi] = rf.name;
        total += fstep;
    }
    soa.rec_ty = rec_ty;
    soa.is_nominal = is_nom;
    soa.field_count = rn.b;
    soa.total_step = total;
    return soa, true;
}

fn guardSoaAllocationCount(g: Generator&, f: Fn&, length: u32, sum_step: u32, field_count: u32) {
    let slack = field_count * 15;
    let cap_rem = if rt::capacity_mask > slack { rt::capacity_mask - slack } else { 0 };
    let max_count = if sum_step > 0 && cap_rem / sum_step < rt::max_elements { cap_rem / sum_step } else { rt::max_elements };
    if !scalarAtMost(f, length, max_count) {
        lget(g, length);
        i32Const(g, max_count);
        op(g, OP_i32_gt_u);
        trap(g, f);
        recordTighterConstMask(f, length, max_count);
    }
}

recursive fn emitSoaGenerateInto(g: Generator&, f: Fn&, soa: const emit::SoaArray&, count: u32, closure_node: u32, elem_ty: Ty, id: u32, release_item: bool) -> Error {
    let info = g.units[f.unit - 1].closure(closure_node);
    let param_binding = info.parameter.binding;
    let body_node = info.body;
    let index = constLocal(g, f, 0);
    var col_ptrs: u32[8] = [0; 8];
    for fi in 0..(soa.field_count as i64) {
        col_ptrs[fi] = local32(g, f);
        lget(g, soa.col_base[fi]);
        lset(g, col_ptrs[fi]);
    }
    let exit = open(g, f, OP_block);
    let top = open(g, f, OP_loop);
    f.checked_elems_len = 0;
    lget(g, index);
    lget(g, count);
    op(g, OP_i32_ge_u);
    br(g, f, OP_br_if, exit);
    recordCheckedBound(f, index, count);

    var owner_mark: u32 = 0;
    var stack_mark: u32 = 0;
    if release_item {
        owner_mark = local32(g, f);
        stack_mark = local32(g, f);
        markInto(g, g.s.code, owner_mark, stack_mark);
    }
    let saved_bindings = squid_support_intmap::clone(g.s.map_pool, f.bindings);
    let saved_labels_base = f.labels_base;
    let s .= g.s;
    let labels_mark = s.labels.len;
    let body_slot = g.newSlot();
    let made, merr = fresh(g, f, elem_ty, id);
    if merr != Error.none {
        f.bindings = saved_bindings;
        return merr;
    }
    s.slots[body_slot] = emit::Slot { true, made };
    let body_exit = open(g, f, OP_block);
    f.labels_base = labels_mark;
    s.labels.push(emit::Label { target: closure_node, depth: body_exit, result: body_slot, kind: emit::LabelKind.function });
    bindPut(g, f, param_binding, valOf1(g, wasmty::u32_, index));

    f.loop_depth += 1;
    let body_val, berr = stmt(g, f, body_node);
    f.loop_depth -= 1;
    s.labels.resize(labels_mark);
    f.labels_base = saved_labels_base;
    f.bindings = saved_bindings;
    if berr != Error.none { return berr; }
    if body_val.ty != wasmty::never {
        let delivered = deliver(g, f, body_val, body_slot, id);
        if delivered != Error.none { return delivered; }
    }
    close(g, f);

    let elem_val = g.s.slots[body_slot].value;
    let mat_err = materializeVal(g, f, elem_val);
    if mat_err != Error.none { return mat_err; }
    for fi in 0..(soa.field_count as i64) {
        let fv = valOf1(g, soa.col_ty[fi], w(g, elem_val, fi));
        let written = writeFlat(g, f, col_ptrs[fi], 0, fv, id);
        if written != Error.none { return written; }
        lget(g, col_ptrs[fi]);
        i32Const(g, soa.col_step[fi]);
        op(g, OP_i32_add);
        lset(g, col_ptrs[fi]);
    }
    if release_item { releaseTo(g, owner_mark, stack_mark); }
    lget(g, index);
    i32Const(g, 1);
    op(g, OP_i32_add);
    lset(g, index);
    br(g, f, OP_br, top);
    close(g, f);
    close(g, f);
    return Error.none;
}

recursive fn tryEmitDirectLocalArray(g: Generator&, f: Fn&, binding: u32, init_id: u32, id: u32, skip_escape_check: bool = false, explicit_core_ty: u32 = 0) -> Val, bool, Error {
    let m .= g.units[f.unit - 1];
    let core_ty = if explicit_core_ty != 0 { explicit_core_ty } else { m.binding(binding).ty };
    let init_n = m.node(init_id);
    let is_lit = init_n.tag == core::Tag.array;
    let count_node, fill_val_node, generate = matchArrayInit(g, m, init_id);
    var count_val = dynamic_array_length;
    var release_item = false;
    if is_lit {
        let ch = m.children(init_id);
        if ch.len < 1 || ch.len > 32 { return neverVal(), false, Error.none; }
        count_val = ch.len as u32;
    } else {
        if count_node == 0 { return neverVal(), false, Error.none; }
        let cn = m.node(count_node);
        if cn.tag == core::Tag.constant {
            if cn.a >= 1 && cn.a <= 65536 { count_val = cn.a; }
        } else {
            let size, known = coreSizedLengthConst(m, core_ty);
            if known && size >= 1 && size <= 65536 { count_val = size; }
        }
        if generate {
            if m.node(fill_val_node).tag != core::Tag.closure { return neverVal(), false, Error.none; }
            let info = m.closure(fill_val_node);
            if info.parameter.binding == 0 { return neverVal(), false, Error.none; }
            var budget: i64 = 256;
            if !bodyNoAlloc(g, f, m, info.body, budget) {
                budget = 256;
                if !directGeneratorBody(g, f, m, info.body, budget) {
                    reportAllocNote(g, f, binding, "runtime-heap", 0, "generator-body");
                    return neverVal(), false, Error.none;
                }
                release_item = true;
            }
        }
    }
    let arr_ty, ty_err = g.types.lower(m, core_ty, f.env);
    if ty_err != Error.none {
        g.dropFailure();
        return neverVal(), false, Error.none;
    }
    if tagOf(g, arr_ty) != wasmty::Tag.array { return neverVal(), false, Error.none; }
    let elem_ty, eerr = elementOf(g, f, arr_ty, id);
    if eerr != Error.none {
        return neverVal(), false, Error.none;
    }
    let held, herr = g.contentsHoldMemory(elem_ty);
    if herr != Error.none || held { return neverVal(), false, Error.none; }
    let step, serr = stride(g, f, elem_ty, id);
    if serr != Error.none { return neverVal(), false, serr; }
    if step == 0 || step > 256 { return neverVal(), false, Error.none; }
    let dynamic = count_val == dynamic_array_length;
    let total_bytes = if dynamic { 0 } else { count_val * step };
    var needs_addr = skip_escape_check;
    var needs_aos = skip_escape_check;
    var saw_field_access = false;
    if !skip_escape_check {
        let root = currentBodyRoot(g, f);
        var b_count: i64 = 0;
        if root == 0 || !isDirectLocalArrayBinding(g, f, m, root, binding, needs_addr, b_count, needs_aos, saw_field_access) || f.direct_arrays_len + b_count > 192 {
            reportAllocNote(g, f, binding, "runtime-heap", total_bytes, "escapes-or-non-inline-use");
            return neverVal(), false, Error.none;
        }
    }
    var pack_scalar = false;
    if !dynamic && !generate && !needs_addr && step == 1 && count_val <= 16 {
        let sn, _, _, _, _, sn_bytes, sn_signed, sn_err = g.types.scalarNiche(elem_ty);
        let dn, _, _, _, dn_bytes, dn_signed, dn_err = g.types.disjointNiche(elem_ty);
        let words, layout_err = g.types.layout(elem_ty);
        pack_scalar = layout_err == Error.none && words.len == 1 && words[0] == VT_i32 &&
            (tagOf(g, elem_ty) == wasmty::Tag.u8_ || tagOf(g, elem_ty) == wasmty::Tag.boolean ||
             (g.types.isDomain(elem_ty) && g.types.domainMemBytes(elem_ty) == 1 && !g.types.domainMemSigned(elem_ty)) ||
             (sn_err == Error.none && sn && sn_bytes == 1 && !sn_signed) ||
             (dn_err == Error.none && dn && dn_bytes == 1 && !dn_signed));
    }
    // Inlining resets loop_depth. Neither an enclosing loop nor a tail
    // backedge is guaranteed to rewind the scope on every iteration.
    let repeated = f.loop_depth != 0 || f.enclosing_loop || f.self_tco_loop != 0xffffffff;
    if repeated && !pack_scalar { return neverVal(), false, Error.none; }
    let rec_binding = if binding != 0 { binding } else { 0xffffffff };
    let slot_local = constLocal(g, f, 0);
    var len_local: u32 = 0;
    if init_n.tag == core::Tag.call {
        let target = g.resolve(m, m.call(init_id).target);
        g.recordInlined(target.unit, target.binding);
    }
    if dynamic || (count_node != 0 && m.node(count_node).tag != core::Tag.constant) {
        // A sized result proves the value, but its count expression may trap.
        let counted, cerr = expr(g, f, count_node);
        if cerr != Error.none { return counted, false, cerr; }
        let count, lerr = scalarLocal(g, f, counted, init_id);
        if lerr != Error.none { return neverVal(), false, lerr; }
        len_local = count;
    } else if count_node != 0 {
        reloc::unpatchableOperand(m.unit, count_node);
    }
    if !dynamic {
        len_local = constLocal(g, f, count_val);
        recordConstU32(f, len_local, count_val);
    }
    if pack_scalar {
        let pack_lo = local(g, f, VT_i64);
        let pack_hi = if count_val > 8 { local(g, f, VT_i64) } else { 0xffffffff };
        if is_lit {
            let ch = m.children(init_id);
            for child, at in ch {
                let v, verr = expr(g, f, child);
                if verr != Error.none { return v, false, verr; }
                let target_w = if at < 8 { pack_lo } else { pack_hi };
                let sh = ((at & 7) * 8) as i64;
                if at != 0 && at != 8 { lget(g, target_w); }
                lget(g, w(g, v, 0));
                i32Const(g, 0xff);
                op(g, OP_i32_and);
                op(g, OP_i64_extend_i32_u);
                if sh != 0 {
                    i64Const(g, sh);
                    op(g, OP_i64_shl);
                }
                if at != 0 && at != 8 { op(g, OP_i64_or); }
                lset(g, target_w);
            }
        } else {
            let val, verr = expr(g, f, fill_val_node);
            if verr != Error.none { return val, false, verr; }
            let skip_fill = consumeDeadFill(g, f, init_id);
            let vf, vknown = constU32(f, w(g, val, 0));
            let is_zero_fill = vknown && (vf.value & 0xff) == 0;
            if is_zero_fill { useConstU32(vf); }
            if !skip_fill && is_zero_fill && repeated {
                i64Const(g, 0);
                lset(g, pack_lo);
                if pack_hi != 0xffffffff { i64Const(g, 0); lset(g, pack_hi); }
            } else if !skip_fill && !is_zero_fill {
                lget(g, w(g, val, 0));
                i32Const(g, 0xff);
                op(g, OP_i32_and);
                op(g, OP_i64_extend_i32_u);
                i64Const(g, 0x0101010101010101);
                op(g, OP_i64_mul);
                if pack_hi != 0xffffffff {
                    ltee(g, pack_lo);
                    lset(g, pack_hi);
                } else {
                    lset(g, pack_lo);
                }
            }
        }
        recordDirectArray(f, binding, slot_local, 0, len_local, count_val, elem_ty, step, true, pack_lo, pack_hi);
        reportAllocNote(g, f, binding, "scalar-packed", total_bytes, "i64-register");
        let dummy = valOf2(g, arr_ty, slot_local, slot_local);
        recordMutable(g, f, dummy);
        return dummy, true, Error.none;
    }
    // Evaluate arguments before capacity checks. A closure literal only
    // captures already-bound values. Its body runs after allocation.
    var values = Vals {};
    var val = neverVal();
    if is_lit {
        let ch = m.children(init_id);
        values = g.reserveVals(ch.len);
        for child, at in ch {
            let v, verr = expr(g, f, child);
            if verr != Error.none { return v, false, verr; }
            g.s.vals[values.start + at] = v;
        }
    } else if !generate {
        let v, verr = expr(g, f, fill_val_node);
        if verr != Error.none { return v, false, verr; }
        val = v;
    }
    var soa = emit::SoaArray {};
    var promote_soa = false;
    if !needs_aos && f.soa_arrays_len < 32 {
        let cand, ok_soa = canPromoteSoaRecord(g, f, elem_ty, id);
        if ok_soa && (step > cand.total_step || saw_field_access) {
            soa = cand;
            promote_soa = true;
        }
    }
    if promote_soa {
        var base: u32 = 0;
        var static_addr: u32 = 0;
        var col_off: u32[8] = [0; 8];
        var total_soa_bytes: u32 = 0;
        var is_static = false;
        if !dynamic {
            for fi in 0..(soa.field_count as i64) {
                col_off[fi] = total_soa_bytes;
                let pbytes = (count_val * soa.col_step[fi] + 15) & 0xfffffff0;
                total_soa_bytes += pbytes;
            }
            if total_soa_bytes <= 65536 {
                let sb, addr, ok_static = tryAllocSingleShotStaticScratch(g, f, total_soa_bytes);
                if ok_static {
                    base = sb;
                    static_addr = addr;
                    is_static = true;
                    for fi in 0..(soa.field_count as i64) {
                        let caddr = addr + col_off[fi];
                        soa.col_base[fi] = constLocal(g, f, caddr);
                        recordConstU32(f, soa.col_base[fi], caddr);
                    }
                    reportAllocNote(g, f, binding, "direct", total_soa_bytes, "soa-static-bss");
                }
            }
            if !is_static {
                let bytes_loc = constLocal(g, f, total_soa_bytes);
                recordConstU32(f, bytes_loc, total_soa_bytes);
                noteAllocation(f);
                base = local32(g, f);
                lget(g, bytes_loc);
                lget(g, len_local);
                callf(g, g.runtime_().open_array);
                lset(g, base);
                op(g, OP_drop);
                op(g, OP_drop);
                soa.col_base[0] = base;
                for fi in 1..(soa.field_count as i64) {
                    let cb = local32(g, f);
                    lget(g, base);
                    i32Const(g, col_off[fi]);
                    op(g, OP_i32_add);
                    lset(g, cb);
                    soa.col_base[fi] = cb;
                }
                reportAllocNote(g, f, binding, "direct", total_soa_bytes, "soa-spill-safe");
            }
        } else {
            guardSoaAllocationCount(g, f, len_local, soa.total_step, soa.field_count);
            var plane_locs: u32[8] = [0; 8];
            let total_loc = local32(g, f);
            for fi in 0..(soa.field_count as i64) {
                let raw = emitScaledBytes(g, f, len_local, soa.col_step[fi]);
                let pl = local32(g, f);
                lget(g, raw);
                i32Const(g, 15);
                op(g, OP_i32_add);
                i32Const(g, 0xfffffff0);
                op(g, OP_i32_and);
                lset(g, pl);
                plane_locs[fi] = pl;
                if fi == 0 {
                    lget(g, pl);
                    lset(g, total_loc);
                } else {
                    lget(g, total_loc);
                    lget(g, pl);
                    op(g, OP_i32_add);
                    lset(g, total_loc);
                }
            }
            noteAllocation(f);
            base = local32(g, f);
            lget(g, total_loc);
            lget(g, len_local);
            callf(g, g.runtime_().open_array);
            lset(g, base);
            op(g, OP_drop);
            op(g, OP_drop);
            soa.col_base[0] = base;
            for fi in 1..(soa.field_count as i64) {
                let cb = local32(g, f);
                lget(g, soa.col_base[fi - 1]);
                lget(g, plane_locs[fi - 1]);
                op(g, OP_i32_add);
                lset(g, cb);
                soa.col_base[fi] = cb;
            }
            reportAllocNote(g, f, binding, "direct", 0, "soa-runtime-size");
        }
        let soa_idx = f.soa_arrays_len as i32;
        f.soa_arrays[soa_idx] = soa;
        f.soa_arrays_len += 1;
        if is_lit {
            for i in 0..(count_val as i64) {
                let ev = g.s.vals[values.start + i];
                let merr = materializeVal(g, f, ev);
                if merr != Error.none { return neverVal(), false, merr; }
                for fi in 0..(soa.field_count as i64) {
                    let fv = valOf1(g, soa.col_ty[fi], w(g, ev, fi));
                    let werr = writeFlat(g, f, soa.col_base[fi], (i as u32) * soa.col_step[fi], fv, id);
                    if werr != Error.none { return neverVal(), false, werr; }
                }
            }
        } else if generate {
            let info = m.closure(fill_val_node);
            refine(g, f, info.parameter.ty, wasmty::u32_);
            let error = emitSoaGenerateInto(g, f, soa, len_local, fill_val_node, elem_ty, init_id, release_item);
            if error != Error.none { return neverVal(), false, error; }
        } else if !consumeDeadFill(g, f, init_id) {
            let merr = materializeVal(g, f, val);
            if merr != Error.none { return neverVal(), false, merr; }
            for fi in 0..(soa.field_count as i64) {
                let fv = valOf1(g, soa.col_ty[fi], w(g, val, fi));
                let col_static = if static_addr != 0 { static_addr + col_off[fi] } else { 0 };
                let error = emitArrayFill(g, f, soa.col_base[fi], len_local, soa.col_ty[fi], soa.col_step[fi], fv, id, 0xffffffff, col_static, 0);
                if error != Error.none { return neverVal(), false, error; }
            }
        }
        recordDirectArray(f, rec_binding, slot_local, base, len_local, count_val, elem_ty, step, false, 0xffffffff, 0xffffffff, static_addr, soa_idx);
        let dummy = valOf2(g, arr_ty, slot_local, slot_local);
        recordMutable(g, f, dummy);
        return dummy, true, Error.none;
    }
    var base: u32 = 0;
    var static_addr: u32 = 0;
    var bytes: u32 = 0xffffffff;
    let elem_is_sn, _, _, _, _, _, _, elem_sn_err = g.types.scalarNiche(elem_ty);
    let elem_is_dn, _, _, _, _, _, elem_dn_err = g.types.disjointNiche(elem_ty);
    let is_scalar_elem = isScalarTag(tagOf(g, elem_ty)) ||
        (elem_sn_err == Error.none && elem_is_sn) ||
        (elem_dn_err == Error.none && elem_is_dn);
    var is_static = false;
    var static_base: u32 = 0;
    if !dynamic && total_bytes <= 65536 {
        let sb, addr, ok_static = tryAllocSingleShotStaticScratch(g, f, total_bytes);
        if ok_static {
            static_base = sb;
            static_addr = addr;
            is_static = true;
        }
    }
    if is_static {
        base = static_base;
        reportAllocNote(g, f, binding, "static-bss", total_bytes, "zero-init");
    } else if !dynamic && total_bytes <= 65536 && is_scalar_elem {
        base = allocate(g, f, total_bytes);
        reportAllocNote(g, f, binding, "stack-direct", total_bytes, "stack-frame");
    } else {
        if dynamic || total_bytes > 65536 {
            guardAllocationCount(g, f, len_local, step);
            bytes = emitScaledBytes(g, f, len_local, step);
        } else {
            bytes = constLocal(g, f, total_bytes);
            recordConstU32(f, bytes, total_bytes);
        }
        // open_array uses the remaining stack budget before spilling to the
        // heap. The scope keeps the slot for cleanup. Accesses only need base.
        noteAllocation(f);
        base = local32(g, f);
        lget(g, bytes);
        lget(g, len_local);
        callf(g, g.runtime_().open_array);
        lset(g, base);
        op(g, OP_drop); // generation
        op(g, OP_drop); // slot
        reportAllocNote(g, f, binding, "direct", total_bytes, if dynamic { "runtime-size" } else { "spill-safe" });
    }
    if is_lit {
        for i in 0..(count_val as i64) {
            let werr = writeElement(g, f, base, (i as u32) * step, g.s.vals[values.start + i], id);
            if werr != Error.none { return neverVal(), false, werr; }
        }
    } else if generate {
        let info = m.closure(fill_val_node);
        refine(g, f, info.parameter.ty, wasmty::u32_);
        let error = emitGenerateInto(g, f, base, len_local, fill_val_node, elem_ty, step, init_id, release_item);
        if error != Error.none { return neverVal(), false, error; }
    } else if !consumeDeadFill(g, f, init_id) {
        let error = emitArrayFill(g, f, base, len_local, elem_ty, step, val, id, bytes, static_addr, fill_val_node);
        if error != Error.none { return neverVal(), false, error; }
    }
    recordDirectArray(f, rec_binding, slot_local, base, len_local, count_val, elem_ty, step, false, 0xffffffff, 0xffffffff, static_addr);
    let dummy = valOf2(g, arr_ty, slot_local, slot_local);
    recordMutable(g, f, dummy);
    return dummy, true, Error.none;
}

recursive fn tryEmitDirectRecordBind(g: Generator&, f: Fn&, binding: u32, rhs_id: u32, id: u32) -> Val, bool, Error {
    let m .= g.units[f.unit - 1];
    let root = currentBodyRoot(g, f);
    if root == 0 { return neverVal(), false, Error.none; }
    let rn = m.node(rhs_id);
    var rec_node: u32 = 0;
    var is_ctor = false;
    if rn.tag == core::Tag.record {
        rec_node = rhs_id;
    } else if rn.tag == core::Tag.construct && rn.b != 0 && m.node(rn.b).tag == core::Tag.record {
        if !squid_direct_proven::isInvariantProven(f.unit, rhs_id) &&
            hasConstructorInvariants(g, m, m.typeOf(rhs_id), m.constructor(rn.a).tag) {
            return neverVal(), false, Error.none;
        }
        rec_node = rn.b;
        is_ctor = true;
    } else {
        return neverVal(), false, Error.none;
    }
    let outer_ty, oerr = g.types.lower(m, m.typeOf(rhs_id), f.env);
    if oerr != Error.none { g.dropFailure(); return neverVal(), false, Error.none; }
    let boxed, berr = g.types.boxed(outer_ty);
    if berr != Error.none || boxed { return neverVal(), false, Error.none; }
    var rec_ty = outer_ty;
    if is_ctor {
        let is_pk, _, pk_err = g.types.packedBitfieldCarrier(outer_ty);
        if pk_err != Error.none || is_pk { return neverVal(), false, Error.none; }
        let cases, cerr = g.types.variants(outer_ty);
        if cerr != Error.none || cases.len != 1 { return neverVal(), false, Error.none; }
        rec_ty = g.types.variant_payloads[cases.payloads];
    }
    let shape = g.types.node(rec_ty);
    if shape.tag != wasmty::Tag.record || shape.b == 0 || shape.b > 16 { return neverVal(), false, Error.none; }
    let source = m.types.node(m.typeOf(rec_node));
    if source.tag != types::Tag.record { return neverVal(), false, Error.none; }
    let ch = m.children(rec_node);
    let dests = m.recordDestinations(rec_node);
    var field_is_da: bool[16] = [false; 16];
    var any_da = false;
    var total_b_need: i64 = 0;
    for child, ci in ch {
        if ci >= 16 { break; }
        let cn = m.node(child);
        if cn.tag == core::Tag.array {
            let count = m.children(child).len;
            if count < 1 || count > 32 { continue; }
        } else {
            let count, _, _ = matchArrayInit(g, m, child);
            if count == 0 { continue; }
        }
        let fsym = m.types.recordField(source, dests[ci]).name;
        var f_needs_addr = true;
        var f_b_count: i64 = 0;
        if isDirectRecordFieldArrayBinding(g, f, m, root, binding, fsym, f_needs_addr, f_b_count) {
            if f.direct_arrays_len + total_b_need + f_b_count + 1 <= 192 {
                field_is_da[ci] = true;
                any_da = true;
                total_b_need += f_b_count + 1;
            }
        } else {
            reportAllocNote(g, f, binding, "runtime-heap", 0, "escaping-record-field");
        }
    }
    if !any_da { return neverVal(), false, Error.none; }
    let elide_nan = g.s.float_bits_observable && bindingIgnoresNanPayload(g, f, binding);
    let ordered = g.reserveVals(shape.b);
    for at in 0..(shape.b as i64) { g.s.vals[ordered.start + at] = Val { ty: absent_ty }; }
    for child, ci in ch {
        let field = m.types.recordField(source, dests[ci]);
        let fname, has_fname = g.types.fieldNameOf(m, field.name, true);
        if !has_fname { return neverVal(), false, g.fail(m, id, "record field without a spelling"); }
        let position = g.types.findField(rec_ty, fname);
        if position < 0 { return neverVal(), false, g.fail(m, id, "record field missing from its type"); }
        var fv = neverVal();
        if ci < 16 && field_is_da[ci] {
            let dv, ok_d, derr = tryEmitDirectLocalArray(g, f, 0, child, id, true, field.ty);
            if derr != Error.none { return dv, false, derr; }
            if ok_d {
                fv = dv;
            } else {
                if elide_nan { f.elide_f32_nan_node = child; }
                let norm, nerr = fieldValue(g, f, child);
                f.elide_f32_nan_node = 0;
                if nerr != Error.none { return norm, false, nerr; }
                fv = norm;
            }
        } else {
            if elide_nan { f.elide_f32_nan_node = child; }
            let norm, nerr = fieldValue(g, f, child);
            f.elide_f32_nan_node = 0;
            if nerr != Error.none { return norm, false, nerr; }
            fv = norm;
        }
        g.s.vals[ordered.start + position] = fv;
    }
    let packed, perr = packProduct(g, f, rec_node, rec_ty, ordered);
    if perr != Error.none { return packed, false, perr; }
    return Val { ty: outer_ty, start: packed.start, len: packed.len }, true, Error.none;
}

fn internStaticString(g: Generator&, f: Fn&, m: const Module&, id: u32, ty: Ty) -> Val, bool, Error {
    if !isPreludeStringDirect(g, ty) { return neverVal(), false, Error.none; }
    if f.response_allocation == id && id != 0 && f.inline_depth == 0 { return neverVal(), false, Error.none; }
    let children = m.children(id);
    if children.len > 4096 { return neverVal(), false, Error.none; }
    var raw: u8[>..] = [];
    var h: u64 = 14695981039346656037;
    for child in children {
        let cn = m.node(child);
        if cn.tag != core::Tag.constant { return neverVal(), false, Error.none; }
        let b = (cn.a & 0xff) as! u8;
        raw.push(b);
        h = (h ^ (b as u64)) * 1099511628211;
    }
    let blen = raw.len as u32;
    let head, found_head = g.s.static_string_map.get(h);
    var cur = if found_head { head } else { 0 };
    var entry = emit::StaticStringEntry {};
    var matched = false;
    while cur != 0 {
        let e = g.s.static_strings[(cur - 1) as i64];
        if e.byte_len == blen {
            if blen == 0 {
                entry = e;
                matched = true;
                break;
            }
            let ds = e.data_start as i64;
            if ds + (blen as i64) <= g.module.data.len &&
                g.module.data[ds..ds + (blen as i64)] == raw[..] {
                entry = e;
                matched = true;
                break;
            }
        }
        cur = e.next;
    }
    if !matched {
        if g.s.parallel_readonly {
            emit::abortParallel(g, 10);
            return neverVal(), true, Error.unsupported;
        }
        let rt_layout = g.runtime_().layout;
        let persistent_slots = (rt_layout.owner_capacity - rt_layout.persistent_split) / rt::entry_bytes;
        let max_static: i64 = if (persistent_slots / 4) < 16384 { (persistent_slots / 4) as i64 } else { 16384 };
        let desc_reserve = ((g.s.static_strings.len as u32) + 1) * 8 + 16;
        if g.s.static_strings.len >= max_static || !rodataFits(g, blen + desc_reserve, 1) {
            return neverVal(), false, Error.none;
        }
        var addr: u32 = 16;
        var data_start: u32 = 0;
        if blen > 0 {
            let rd = beginRodata(g, wasmty::u8_, 1, blen);
            g.module.data.append(raw[..]);
            addr = rd.addr;
            data_start = rd.data_start;
        }
        let slot = rt_layout.persistent_split + (g.s.static_strings.len as u32) * rt::entry_bytes;
        let prev_idx = if found_head { head } else { 0 };
        entry = emit::StaticStringEntry {
            slot: slot,
            addr: addr,
            data_start: data_start,
            byte_len: blen,
            next: prev_idx,
        };
        let new_idx = (g.s.static_strings.len + 1) as u32;
        g.s.static_strings.push(entry);
        g.s.static_string_map.put(h, new_idx);
    }
    reloc::unpatchableOperand(m.unit, id);
    for child in children { reloc::unpatchableOperand(m.unit, child); }
    let slot_loc = constLocal(g, f, entry.slot);
    recordConstU32(f, slot_loc, entry.slot);
    let gen_loc = constLocal(g, f, 1);
    recordConstU32(f, gen_loc, 1);
    let base_loc = constLocal(g, f, entry.addr);
    recordConstU32(f, base_loc, entry.addr);
    let len_loc = constLocal(g, f, entry.byte_len);
    recordConstU32(f, len_loc, entry.byte_len);
    recordCheckedArray(f, slot_loc, gen_loc, base_loc, len_loc);
    return valOf2(g, ty, slot_loc, gen_loc), true, Error.none;
}

fn findStaticStringForVal(g: const Generator&, f: const Fn&, src: Val) -> emit::StaticStringEntry, bool {
    if !g.s.has_rt || g.s.static_strings.len == 0 || src.len < 2 { return emit::StaticStringEntry {}, false; }
    let cs, ks = constU32(f, w(g, src, 0), true);
    let cg, kg = constU32(f, w(g, src, 1), true);
    if !ks || !kg || cg.value != 1 { return emit::StaticStringEntry {}, false; }
    let split = g.s.rt.layout.persistent_split;
    if cs.value < split || ((cs.value - split) % rt::entry_bytes) != 0 { return emit::StaticStringEntry {}, false; }
    let idx = ((cs.value - split) / rt::entry_bytes) as i64;
    if idx < 0 || idx >= g.s.static_strings.len { return emit::StaticStringEntry {}, false; }
    let entry = g.s.static_strings[idx];
    if entry.slot != cs.value { return emit::StaticStringEntry {}, false; }
    if tagOf(g, src.ty) == wasmty::Tag.view {
        if src.len < 4 { return emit::StaticStringEntry {}, false; }
        let c0, k0 = constU32(f, w(g, src, 2), true);
        let c1, k1 = constU32(f, w(g, src, 3), true);
        if !k0 || !k1 || c0.value != 0 || c1.value != entry.byte_len { return emit::StaticStringEntry {}, false; }
        useConstU32(c0);
        useConstU32(c1);
    } else if tagOf(g, src.ty) != wasmty::Tag.array {
        return emit::StaticStringEntry {}, false;
    }
    useConstU32(cs);
    useConstU32(cg);
    return entry, true;
}

recursive fn arrayLiteral(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    // An empty literal whose element type no use can fix holds no element:
    // its unused variables are Unit.
    var ty, error = g.types.lower(m, m.typeOf(id), f.env);
    if error != Error.none {
        if !holesUnused(g, f, m.typeOf(id), 0) { return neverVal(), g.typeFailure(m, id); }
        defaultUnused(g, f, m.typeOf(id), 0);
        let defaulted, error = lower(g, f, m.typeOf(id), id);
        if error != Error.none { return neverVal(), error; }
        ty = defaulted;
    }
    let interned, did_intern, ierr = internStaticString(g, f, m, id, ty);
    if did_intern { return interned, ierr; }
    let values, verr = literalValues(g, f, id);
    if verr != Error.none { return neverVal(), verr; }
    return arrayFromValues(g, f, ty, values, id);
}

recursive fn literalValues(g: Generator&, f: Fn&, id: u32) -> Vals, Error {
    let children = g.units[f.unit - 1].children(id);
    let values = g.reserveVals(children.len);
    for child, at in children {
        let value, error = expr(g, f, child);
        if error != Error.none { return Vals {}, error; }
        g.s.vals[values.start + at] = value;
    }
    if f.scratch_cut.target == id {
        releaseTo(g, f.scratch_cut.owner, f.scratch_cut.stack);
        invalidateOwnerLifetime(f);
        f.scratch_cut = ScratchCut {};
    }
    return values, Error.none;
}

recursive fn arrayFromValues(g: Generator&, f: Fn&, ty: Ty, values: Vals, id: u32) -> Val, Error {
    if tagOf(g, ty) == wasmty::Tag.nominal {
        let cases, cerr = g.types.variants(ty);
        if cerr == Error.none && cases.len == 1 {
            let inner_ty = g.types.variant_payloads[cases.payloads];
            if tagOf(g, inner_ty) == wasmty::Tag.array {
                let inner_val, ierr = arrayFromValues(g, f, inner_ty, values, id);
                if ierr != Error.none { return neverVal(), ierr; }
                return Val { ty, inner_val.start, inner_val.len }, Error.none;
            }
        }
    }
    if tagOf(g, ty) == wasmty::Tag.packed {
        return emitPackedFromValues(g, f, ty, values, id);
    }
    if tagOf(g, ty) == wasmty::Tag.seq {
        return emitSeqFromValues(g, f, ty, values, id);
    }
    if values.len == 0 { return createEmpty(g, f, ty, id); }
    let count = constLocal(g, f, values.len);
    recordConstU32(f, count, values.len);
    let handle, base, error = createUninit(g, f, ty, count, id);
    if error != Error.none { return handle, error; }
    let element, error = elementOf(g, f, ty, id);
    if error != Error.none { return neverVal(), error; }
    let step, error = stride(g, f, element, id);
    if error != Error.none { return neverVal(), error; }
    let written = storeLiteralValues(g, f, base, step, values, id);
    if written != Error.none { return neverVal(), written; }
    return handle, Error.none;
}

fn storeLiteralValues(g: Generator&, f: Fn&, base: u32, step: u32, values: Vals, id: u32) -> Error {
    var index: i64 = 0;
    let total = values.len as i64;
    while index < total {
        if step == 1 && index + 1 < total {
            var run: i64 = 0;
            var packed: u8[8] = [0; 8];
            var facts: ConstU32[8] = [ConstU32 {}; 8];
            while run < 8 && index + run < total {
                let ev = g.s.vals[values.start + index + run];
                if ev.len != 1 { break; }
                let cf, ok = constU32(f, w(g, ev, 0), true);
                if !ok { break; }
                packed[run] = (cf.value & 0xff) as! u8;
                facts[run] = cf;
                run += 1;
            }
            if run == 8 {
                for k in 0..8 { useConstU32(facts[k]); }
                let v64: u64 =
                    (packed[0] as u64) |
                    ((packed[1] as u64) << 8) |
                    ((packed[2] as u64) << 16) |
                    ((packed[3] as u64) << 24) |
                    ((packed[4] as u64) << 32) |
                    ((packed[5] as u64) << 40) |
                    ((packed[6] as u64) << 48) |
                    ((packed[7] as u64) << 56);
                lget(g, base);
                i64Const(g, v64 as! i64);
                memOp(g, OP_i64_store, 0, index as u32);
                index += 8;
                continue;
            }
            if run >= 4 {
                for k in 0..4 { useConstU32(facts[k]); }
                let v32: u32 =
                    (packed[0] as u32) |
                    ((packed[1] as u32) << 8) |
                    ((packed[2] as u32) << 16) |
                    ((packed[3] as u32) << 24);
                lget(g, base);
                i32Const(g, v32);
                memOp(g, OP_i32_store, 0, index as u32);
                index += 4;
                continue;
            }
            if run >= 2 {
                useConstU32(facts[0]);
                useConstU32(facts[1]);
                let v16: u32 = (packed[0] as u32) | ((packed[1] as u32) << 8);
                lget(g, base);
                i32Const(g, v16);
                memOp(g, OP_i32_store16, 0, index as u32);
                index += 2;
                continue;
            }
        }
        let written = writeElement(g, f, base, (index as u32) * step, g.s.vals[values.start + index], id);
        if written != Error.none { return written; }
        index += 1;
    }
    return Error.none;
}

recursive fn arrayOp(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let operation = m.arrayOperation(id);
    let children = m.children(id);
    // Operations whose operands decide the result type look at them when the
    // node's own type is still open.
    let declared, declared_error = g.types.lower(m, m.typeOf(id), f.env);
    let has_declared = declared_error == Error.none;
    match operation {
        length, get, fill, generate => {},
        _ => { if !has_declared { return neverVal(), g.typeFailure(m, id); } },
    }
    var ty = wasmty::never;
    if has_declared { ty = declared; }
    match operation {
        length => {
            let da_idx = findDirectArray(f, localRef(m, children[0]));
            if da_idx >= 0 {
                let klen = directArrayLength(g, f, f.direct_arrays[da_idx]);
                return valOf1(g, wasmty::u32_, klen), Error.none;
            }
            let slen, has_slen = coreSizedLengthConst(m, m.typeOf(children[0]));
            if has_slen {
                if localRef(m, children[0]) == 0 {
                    let _, cerr = expr(g, f, children[0]);
                    if cerr != Error.none { return neverVal(), cerr; }
                }
                let klen = constLocal(g, f, slen);
                recordConstU32(f, klen, slen);
                return valOf1(g, wasmty::u32_, klen), Error.none;
            }
            let rd, is_rd = tryResolveRodata(g, f, children[0]);
            if is_rd {
                let klen = constLocal(g, f, rd.count);
                recordConstU32(f, klen, rd.count);
                return valOf1(g, wasmty::u32_, klen), Error.none;
            }
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let length, error = lengthOf(g, f, container, id);
            if error != Error.none { return neverVal(), error; }
            return valOf1(g, wasmty::u32_, length), Error.none;
        },
        get => {
            let da_idx = findDirectArray(f, localRef(m, children[0]));
            if da_idx >= 0 {
                let da = f.direct_arrays[da_idx];
                let position, perr = expr(g, f, children[1]);
                if perr != Error.none { return position, perr; }
                let index, ierr = scalarLocal(g, f, position, id);
                if ierr != Error.none { return neverVal(), ierr; }
                return emitDirectArrayRead(g, f, da, index, id);
            }
            let rd, is_rd = tryResolveRodata(g, f, children[0]);
            if is_rd {
                return emitRodataRead(g, f, rd, children[1], id);
            }
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            if tagOf(g, container.ty) == wasmty::Tag.array && container.len >= 2 {
                let da_slot = findDirectArrayBySlot(f, w(g, container, 0));
                if da_slot >= 0 {
                    let da = f.direct_arrays[da_slot];
                    let position, perr = expr(g, f, children[1]);
                    if perr != Error.none { return position, perr; }
                    let index, ierr = scalarLocal(g, f, position, id);
                    if ierr != Error.none { return neverVal(), ierr; }
                    return emitDirectArrayRead(g, f, da, index, id);
                }
            }
            let position, error = expr(g, f, children[1]);
            if error != Error.none { return position, error; }
            let index, error = scalarLocal(g, f, position, id);
            if error != Error.none { return neverVal(), error; }
            return readElement(g, f, container, index, id, m.typeOf(children[0]));
        },
        identity => {
            let value, error = expr(g, f, children[0]);
            if error != Error.none { return value, error; }
            return Val { ty, value.start, value.len }, Error.none;
        },
        set => {
            // A new array with one element replaced; the input is unchanged.
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let position, error = expr(g, f, children[1]);
            if error != Error.none { return position, error; }
            let index, error = scalarLocal(g, f, position, id);
            if error != Error.none { return neverVal(), error; }
            let value, error = expr(g, f, children[2]);
            if error != Error.none { return value, error; }
            let replaced, error = copyContainer(g, f, container, ty, id);
            if error != Error.none { return replaced, error; }
            let address, error = elementAddress(g, f, replaced, index, id);
            if error != Error.none { return neverVal(), error; }
            let written = writeElement(g, f, address, 0, value, id);
            if written != Error.none { return neverVal(), written; }
            return replaced, Error.none;
        },
        fill, generate => {
            let gen_arg0 = children[0];
            let gen_arg1 = children[1];
            let counted, error = expr(g, f, gen_arg0);
            if error != Error.none { return counted, error; }
            let count, error = scalarLocal(g, f, counted, id);
            if error != Error.none { return neverVal(), error; }
            if operation == collections::Op.generate && m.node(gen_arg1).tag == core::Tag.closure && has_declared {
                let inlined, did_inline, ierr = tryEmitGenerateInlineClosure(g, f, gen_arg0, count, gen_arg1, declared, id);
                if ierr != Error.none { return inlined, ierr; }
                if did_inline { return inlined, Error.none; }
            }
            let source, error = expr(g, f, gen_arg1);
            if error != Error.none { return source, error; }
            var ty_ = declared;
            if !has_declared {
                var element = source.ty;
                if operation != collections::Op.fill { element = g.types.node(source.ty).b; }
                if operation == collections::Op.generate && tagOf(g, source.ty) != wasmty::Tag.function { return neverVal(), g.typeFailure(m, id); }
                let container, error = g.types.lowerHoles(m, m.typeOf(id), f.env);
                if error != Error.none { return neverVal(), error; }
                let built, error = g.types.intern(tagOf(g, container), [element]);
                if error != Error.none { return neverVal(), error; }
                refine(g, f, m.typeOf(id), built);
                ty_ = built;
            }
            return emitFillOrGenerate(g, f, operation == collections::Op.fill, count, source, ty_, id, if operation == collections::Op.fill { gen_arg1 } else { 0 });
        },
        append, prepend, concat => {
            let first, error = expr(g, f, children[0]);
            if error != Error.none { return first, error; }
            let second, error = expr(g, f, children[1]);
            if error != Error.none { return second, error; }
            let element, error = elementOf(g, f, ty, id);
            if error != Error.none { return neverVal(), error; }
            let parts = g.reserveVals(2);
            if operation == collections::Op.prepend {
                g.s.vals[parts.start] = second;
                g.s.vals[parts.start + 1] = first;
            } else {
                g.s.vals[parts.start] = first;
                g.s.vals[parts.start + 1] = second;
            }
            return joined(g, f, ty, element, parts, operation == collections::Op.concat, id);
        },
        slice => {
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let started, error = expr(g, f, children[1]);
            if error != Error.none { return started, error; }
            let start, error = scalarLocal(g, f, started, id);
            if error != Error.none { return neverVal(), error; }
            let counted, error = expr(g, f, children[2]);
            if error != Error.none { return counted, error; }
            let count, error = scalarLocal(g, f, counted, id);
            if error != Error.none { return neverVal(), error; }
            let length, error = lengthOf(g, f, container, id);
            if error != Error.none { return neverVal(), error; }
            // start + count <= length, without overflow.
            if !isProvenAccess(f, id) && findCheckedAffine(f, start, count, 0, length) < 0 {
                lget(g, start);
                lget(g, length);
                op(g, OP_i32_gt_u);
                lget(g, count);
                lget(g, length);
                lget(g, start);
                op(g, OP_i32_sub);
                op(g, OP_i32_gt_u);
                op(g, OP_i32_or);
                trapBounds(g, f, id);
                recordCheckedAffine(f, start, count, 0, length);
            }
            let handle, _, error = createUninit(g, f, ty, count, id, true);
            if error != Error.none { return handle, error; }
            let zero = constLocal(g, f, 0);
            let copied = copyElements(g, f, container, start, handle, zero, count, id, true);
            if copied != Error.none { return neverVal(), copied; }
            return handle, Error.none;
        },
        simd_load, simd_store, simd_load_u8x16, simd_store_u8x16, simd_load_f64x2, simd_store_f64x2, simd_load_u16x8, simd_store_u16x8, simd_load_u64x2, simd_store_u64x2, load_u32_le, load_u64_le, store_u32_le, store_u64_le => {
            if rodataSimdLaneCount(operation) != 0 {
                let rd, found = tryResolveRodata(g, f, children[0]);
                if found { return emitRodataSimdRead(g, f, rd, operation, children[1], id); }
            }
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let position, error = expr(g, f, children[1]);
            if error != Error.none { return position, error; }
            let index, error = scalarLocal(g, f, position, id);
            if error != Error.none { return neverVal(), error; }
            let element, error = elementOf(g, f, container.ty, id);
            if error != Error.none { return neverVal(), error; }
            let step, error = stride(g, f, element, id);
            if error != Error.none { return neverVal(), error; }
            let core_ty = m.typeOf(children[0]);
            let is_u8x16 = operation == collections::Op.simd_load_u8x16 || operation == collections::Op.simd_store_u8x16;
            let is_u16x8 = operation == collections::Op.simd_load_u16x8 || operation == collections::Op.simd_store_u16x8;
            let is_u64x2 = operation == collections::Op.simd_load_u64x2 || operation == collections::Op.simd_store_u64x2;
            let is_f64x2 = operation == collections::Op.simd_load_f64x2 || operation == collections::Op.simd_store_f64x2;
            let is_load_u32_le = operation == collections::Op.load_u32_le;
            let is_load_u64_le = operation == collections::Op.load_u64_le;
            let is_store_u32_le = operation == collections::Op.store_u32_le;
            let is_store_u64_le = operation == collections::Op.store_u64_le;
            var lane_count: u32 = 4;
            if is_u8x16 { lane_count = 16; } else if is_u16x8 || is_load_u64_le || is_store_u64_le { lane_count = 8; } else if is_f64x2 || is_u64x2 { lane_count = 2; }
            if operation == collections::Op.simd_load ||
                operation == collections::Op.simd_load_u8x16 ||
                operation == collections::Op.simd_load_u16x8 ||
                operation == collections::Op.simd_load_u64x2 ||
                operation == collections::Op.simd_load_f64x2 ||
                is_load_u32_le || is_load_u64_le {
                return emitSimdLoadOp(g, f, operation, container, index, element, step, id, core_ty, lane_count);
            }
            if tagOf(g, container.ty) == wasmty::Tag.array {
                let da_idx = findDirectArrayBySlot(f, w(g, container, 0));
                if da_idx >= 0 && !isDirectNonAos(f.direct_arrays[da_idx]) {
                    let da = f.direct_arrays[da_idx];
                    let lanes_value, lerr = expr(g, f, children[2]);
                    if lerr != Error.none { return lanes_value, lerr; }
                    return emitDirectArraySimdStore(g, f, da, container, operation, index, lane_count, lanes_value, id);
                }
            }
            let address, error = simdAddress(g, f, container, index, step, id, core_ty, lane_count);
            if error != Error.none { return neverVal(), error; }
            let lanes_value, error = expr(g, f, children[2]);
            if error != Error.none { return lanes_value, error; }
            var rhs_budget: i64 = 128;
            let rhs_safe = tagOf(g, container.ty) == wasmty::Tag.array &&
                (coreSizedLength(m, core_ty) != 0 || noStorageResize(g, m, children[2], rhs_budget));
            if is_store_u32_le || is_store_u64_le {
                return scalarUnalignedStoreAt(g, f, container, index, address, step, lane_count, is_store_u64_le, lanes_value, rhs_safe, id, core_ty);
            }
            if is_u8x16 || is_u16x8 || is_u64x2 || is_f64x2 {
                let align_log2: u32 = if is_f64x2 || is_u64x2 { 3 } else if is_u16x8 { 1 } else { 0 };
                return simdStoreWideAt(g, f, container, index, address, step, lane_count, align_log2, lanes_value, rhs_safe, id, core_ty);
            }
            return simdStoreAt(g, f, container, index, address, element, step, lanes_value, rhs_safe, id, core_ty);
        },
        flatten => {
            // Sum the inner lengths, then copy each inner array in turn.
            let outer, error = expr(g, f, children[0]);
            if error != Error.none { return outer, error; }
            let inner_ty, error = elementOf(g, f, outer.ty, id);
            if error != Error.none { return neverVal(), error; }
            let count, error = lengthOf(g, f, outer, id);
            if error != Error.none { return neverVal(), error; }
            let total = constLocal(g, f, 0);
            let index = local32(g, f);
            var result = neverVal();
            for pass in 0..2 {
                if pass == 1 {
                    let made, error = create(g, f, ty, total, id);
                    if error != Error.none { return made, error; }
                    result = made;
                }
                let at = constLocal(g, f, 0);
                i32Const(g, 0);
                lset(g, index);
                let exit = open(g, f, OP_block);
                let top = open(g, f, OP_loop);
                lget(g, index);
                lget(g, count);
                op(g, OP_i32_ge_u);
                br(g, f, OP_br_if, exit);
                let address, error = elementAddress(g, f, outer, index, id);
                if error != Error.none { return neverVal(), error; }
                let inner, error = loadElement(g, f, address, 0, inner_ty, id);
                if error != Error.none { return neverVal(), error; }
                let length, error = lengthOf(g, f, inner, id);
                if error != Error.none { return neverVal(), error; }
                var counter = total;
                if pass == 1 {
                    let zero = constLocal(g, f, 0);
                    let copied = copyElements(g, f, inner, zero, result, at, length, id);
                    if copied != Error.none { return neverVal(), copied; }
                    counter = at;
                }
                lget(g, counter);
                lget(g, length);
                op(g, OP_i32_add);
                lset(g, counter);
                lget(g, index);
                i32Const(g, 1);
                op(g, OP_i32_add);
                lset(g, index);
                br(g, f, OP_br, top);
                close(g, f);
                close(g, f);
            }
            return result, Error.none;
        },
    }
}
// One logical bounds trap for the whole vector interval. Testing
// length before subtracting lane_count keeps even a maximally large U32 index safe.
fn emitSimdBoundsCheck(g: Generator&, f: Fn&, len: u32, index: u32, lane_count: u32, id: u32) {
    lget(g, len);
    i32Const(g, lane_count);
    op(g, OP_i32_lt_u);
    lget(g, index);
    lget(g, len);
    i32Const(g, lane_count);
    op(g, OP_i32_sub);
    op(g, OP_i32_gt_u);
    op(g, OP_i32_or);
    trapBounds(g, f, id);
}

fn simdAddress(g: Generator&, f: Fn&, container: Val, index: u32, step: u32, id: u32, core_ty: TId = 0, lane_count: u32 = 4) -> u32, Error {
    if tagOf(g, container.ty) == wasmty::Tag.array {
        let base, len = ensureCheckedArray(g, f, container);
        var in_window = isProvenAccess(f, id);
        if !in_window && f.checked_simd_len > 0 {
            let slot = w(g, container, 0);
            let gen = w(g, container, 1);
            if findCheckedSimdWindow(f, slot, gen, 0xffffffff, index, 0, lane_count as i32) >= 0 ||
                findCheckedSimdWindow(f, 0xffffffff, len, 0xffffffff, index, 0, lane_count as i32) >= 0 {
                in_window = true;
            } else {
                let ca = findCheckedAdd(f, index);
                if ca >= 0 {
                    let ae = f.checked_adds[ca];
                    let delta: i32 = if ae.neg { 0 - (ae.c as i32) } else { ae.c as i32 };
                    if findCheckedSimdWindow(f, slot, gen, ae.base, ae.idx, delta, delta + (lane_count as i32)) >= 0 ||
                        findCheckedSimdWindow(f, 0xffffffff, len, ae.base, ae.idx, delta, delta + (lane_count as i32)) >= 0 {
                        in_window = true;
                    } else if !ae.neg && ae.base != 0xffffffff {
                        let bcm = findCheckedMask(f, ae.base);
                        if bcm >= 0 && f.checked_masks[bcm].has_const && f.checked_masks[bcm].max_const <= simd_window_max_delta {
                            let hi_delta = delta + (f.checked_masks[bcm].max_const as i32);
                            if hi_delta >= delta &&
                                (findCheckedSimdWindow(f, slot, gen, 0xffffffff, ae.idx, delta, hi_delta + (lane_count as i32)) >= 0 ||
                                 findCheckedSimdWindow(f, 0xffffffff, len, 0xffffffff, ae.idx, delta, hi_delta + (lane_count as i32)) >= 0) {
                                in_window = true;
                            }
                        }
                    }
                }
            }
        }
        if !in_window {
            var known_min_len: u32 = g.types.containerMinLen(container.ty);
            if core_ty != 0 {
                let cm_u .= g.units[f.unit - 1];
                let slen, has_slen = coreSizedLengthConst(cm_u, core_ty);
                if has_slen {
                    if slen > known_min_len { known_min_len = slen; }
                } else {
                    let min_opt = storage::minLengthOf(cm_u.types, core_ty);
                    if min_opt.present && min_opt.value > known_min_len { known_min_len = min_opt.value; }
                }
            }
            if known_min_len >= lane_count {
                let cpos, kpos = constU32(f, index);
                if kpos && cpos.value <= known_min_len - lane_count {
                    useConstU32(cpos);
                    in_window = true;
                } else {
                    let cm = findCheckedMask(f, index);
                    if cm >= 0 && f.checked_masks[cm].has_const && f.checked_masks[cm].max_const <= known_min_len - lane_count {
                        in_window = true;
                    }
                }
            }
        }
        if !in_window {
            let cm = findCheckedMask(f, index);
            if cm >= 0 && f.checked_masks[cm].has_const {
                let clen, klen = constU32(f, len);
                if klen && clen.value >= lane_count && f.checked_masks[cm].max_const <= clen.value - lane_count {
                    useConstU32(clen);
                    in_window = true;
                }
            }
        }
        if !in_window {
            emitSimdBoundsCheck(g, f, len, index, lane_count, id);
            recordCheckedSimdWindow(f, w(g, container, 0), w(g, container, 1), 0xffffffff, index, 0, lane_count as i32);
        }
        return emitOffsetAddress(g, f, base, index, step), Error.none;
    }
    // Views retain their existing handle and subrange checks (with single-check range test & window caching).
    if tagOf(g, container.ty) == wasmty::Tag.view {
        let vstart = w(g, container, 2);
        let vlen = w(g, container, 3);
        var in_window = isProvenAccess(f, id);
        if !in_window && f.checked_simd_len > 0 {
            if findCheckedSimdWindow(f, vstart, vlen, 0xffffffff, index, 0, lane_count as i32) >= 0 ||
                findCheckedSimdWindow(f, 0xffffffff, vlen, 0xffffffff, index, 0, lane_count as i32) >= 0 {
                in_window = true;
            } else {
                let ca = findCheckedAdd(f, index);
                if ca >= 0 {
                    let ae = f.checked_adds[ca];
                    let delta: i32 = if ae.neg { 0 - (ae.c as i32) } else { ae.c as i32 };
                    if findCheckedSimdWindow(f, vstart, vlen, ae.base, ae.idx, delta, delta + (lane_count as i32)) >= 0 ||
                        findCheckedSimdWindow(f, 0xffffffff, vlen, ae.base, ae.idx, delta, delta + (lane_count as i32)) >= 0 {
                        in_window = true;
                    } else if !ae.neg && ae.base != 0xffffffff {
                        let bcm = findCheckedMask(f, ae.base);
                        if bcm >= 0 && f.checked_masks[bcm].has_const && f.checked_masks[bcm].max_const <= simd_window_max_delta {
                            let hi_delta = delta + (f.checked_masks[bcm].max_const as i32);
                            if hi_delta >= delta &&
                                (findCheckedSimdWindow(f, vstart, vlen, 0xffffffff, ae.idx, delta, hi_delta + (lane_count as i32)) >= 0 ||
                                 findCheckedSimdWindow(f, 0xffffffff, vlen, 0xffffffff, ae.idx, delta, hi_delta + (lane_count as i32)) >= 0) {
                                in_window = true;
                            }
                        }
                    }
                }
            }
        }
        if !in_window {
            let cm = findCheckedMask(f, index);
            if cm >= 0 && f.checked_masks[cm].has_const {
                let clen, klen = constU32(f, vlen);
                if klen && clen.value >= lane_count && f.checked_masks[cm].max_const <= clen.value - lane_count {
                    useConstU32(clen);
                    in_window = true;
                }
            }
        }
        if !in_window {
            emitSimdBoundsCheck(g, f, vlen, index, lane_count, id);
            recordCheckedSimdWindow(f, vstart, vlen, 0xffffffff, index, 0, lane_count as i32);
        }
        let worker = findWorkerV(g, f, w(g, container, 0), w(g, container, 1));
        if worker >= 0 { return emitOffsetAddress(g, f, g.s.worker_facts[worker].base, index, step), Error.none; }
        let cv = findCheckedView(f, w(g, container, 0), w(g, container, 1), vstart, vlen);
        if cv >= 0 {
            return emitOffsetAddress(g, f, f.checked_views[cv].base, index, step), Error.none;
        }
        let arr_base, arr_len = nonemptyViewBacking(g, f, container);
        ensureViewExtent(g, f, w(g, container, 0), w(g, container, 1), vstart, vlen, arr_len, id, true);
        let view_base = emitOffsetAddress(g, f, arr_base, vstart, step);
        recordCheckedView(f, w(g, container, 0), w(g, container, 1), vstart, vlen, view_base);
        return emitOffsetAddress(g, f, view_base, index, step), Error.none;
    }
    let last = local32(g, f);
    lget(g, index);
    i32Const(g, lane_count - 1);
    op(g, OP_i32_add);
    ltee(g, last);
    lget(g, index);
    op(g, OP_i32_lt_u);
    trapBounds(g, f, id);
    let _, error = elementAddress(g, f, container, last, id, core_ty);
    if error != Error.none { return 0, error; }
    return elementAddress(g, f, container, index, id, core_ty);
}
fn scalarUnalignedLoadAt(g: Generator&, f: Fn&, address: u32, is_u64: bool, id: u32, mem_idx: u32 = 0, offset: u32 = 0) -> Val, Error {
    let ty = if is_u64 { wasmty::u64_ } else { wasmty::u32_ };
    let value, error = fresh(g, f, ty, id);
    if error != Error.none { return value, error; }
    lget(g, address);
    op(g, if is_u64 { OP_i64_load } else { OP_i32_load });
    emitMemArg(g, 0, offset, mem_idx);
    lset(g, w(g, value, 0));
    return value, Error.none;
}
fn emitSimdLoadOp(
    g: Generator&,
    f: Fn&,
    operation: collections::Op,
    container: Val,
    index: u32,
    element: Ty,
    step: u32,
    id: u32,
    core_ty: TId,
    lane_count: u32,
) -> Val, Error {
    let ctag = tagOf(g, container.ty);
    if ctag == wasmty::Tag.array || ctag == wasmty::Tag.view {
        let da_idx = findDirectArrayBySlot(f, w(g, container, 0));
        if da_idx >= 0 && !isDirectNonAos(f.direct_arrays[da_idx]) {
            let da = f.direct_arrays[da_idx];
            if ctag == wasmty::Tag.array {
                return emitDirectArraySimdLoad(g, f, da, operation, index, lane_count, id);
            }
            let vstart = w(g, container, 2);
            let vlen = w(g, container, 3);
            let cs, ks = constU32(f, vstart);
            if ks && cs.value == 0 {
                var full = vlen == da.len_local;
                if !full {
                    let cvl, kvl = constU32(f, vlen);
                    if da.length != dynamic_array_length && kvl && cvl.value == da.length {
                        useConstU32(cvl);
                        full = true;
                    }
                }
                if full {
                    useConstU32(cs);
                    return emitDirectArraySimdLoad(g, f, da, operation, index, lane_count, id);
                }
            }
        }
    }
    let vm = viewMemKind(g, f, container);
    let is_scalar_le = operation == collections::Op.load_u32_le || operation == collections::Op.load_u64_le;
    let is_u64_le = operation == collections::Op.load_u64_le;
    let align_log2: u32 = if operation == collections::Op.simd_load_f64x2 || operation == collections::Op.simd_load_u64x2 { 3 } else if operation == collections::Op.simd_load_u16x8 { 1 } else { 0 };
    if vm == 1 {
        let addr = hostRoSimdAddress(g, f, container, index, step, id, lane_count);
        if is_scalar_le {
            return scalarUnalignedLoadAt(g, f, addr, is_u64_le, id, 1);
        }
        if operation == collections::Op.simd_load {
            return simdLoadAt(g, f, addr, element, step, id, 1);
        }
        return simdLoadWideAt(g, f, addr, operation == collections::Op.simd_load_f64x2, id, 1, align_log2);
    }
    if vm == 2 {
        var res_ty: Ty = 0;
        var is_v128 = false;
        if is_scalar_le {
            res_ty = if is_u64_le { wasmty::u64_ } else { wasmty::u32_ };
            is_v128 = false;
        } else if operation == collections::Op.simd_load {
            let lt, lerr = g.types.tuple([element, element, element, element]);
            if lerr != Error.none { return neverVal(), lerr; }
            res_ty = lt;
            is_v128 = hasV128Elements(element);
        } else {
            let elem = if operation == collections::Op.simd_load_f64x2 { wasmty::f64_ } else { wasmty::u64_ };
            let lt, lerr = g.types.tuple([elem, elem]);
            if lerr != Error.none { return neverVal(), lerr; }
            res_ty = lt;
            is_v128 = true;
        }
        var out_val = neverVal();
        if is_v128 {
            out_val = freshV128Shadow(g, f, res_ty);
        } else {
            let made, merr = fresh(g, f, res_ty, id);
            if merr != Error.none { return neverVal(), merr; }
            out_val = made;
        }
        lget(g, w(g, container, 0));
        i32Const(g, host_ro_view_slot);
        op(g, OP_i32_eq);
        let branch = open(g, f, OP_if_);
        let ro_addr = hostRoSimdAddress(g, f, container, index, step, id, lane_count);
        var ro_val = neverVal();
        if is_scalar_le {
            let v, e = scalarUnalignedLoadAt(g, f, ro_addr, is_u64_le, id, 1);
            if e != Error.none { return neverVal(), e; }
            ro_val = v;
        } else if operation == collections::Op.simd_load {
            let v, e = simdLoadAt(g, f, ro_addr, element, step, id, 1);
            if e != Error.none { return neverVal(), e; }
            ro_val = v;
        } else {
            let v, e = simdLoadWideAt(g, f, ro_addr, operation == collections::Op.simd_load_f64x2, id, 1, align_log2);
            if e != Error.none { return neverVal(), e; }
            ro_val = v;
        }
        let c1 = copy(g, f, ro_val, out_val, id);
        if c1 != Error.none { return neverVal(), c1; }
        popCheckedArraysAt(f, branch);
        op(g, OP_else_);
        let g_addr, gerr = simdAddress(g, f, container, index, step, id, core_ty, lane_count);
        if gerr != Error.none { return neverVal(), gerr; }
        var g_val = neverVal();
        if is_scalar_le {
            let v, e = scalarUnalignedLoadAt(g, f, g_addr, is_u64_le, id, 0);
            if e != Error.none { return neverVal(), e; }
            g_val = v;
        } else if operation == collections::Op.simd_load {
            let v, e = simdLoadAt(g, f, g_addr, element, step, id, 0);
            if e != Error.none { return neverVal(), e; }
            g_val = v;
        } else {
            let v, e = simdLoadWideAt(g, f, g_addr, operation == collections::Op.simd_load_f64x2, id, 0, align_log2);
            if e != Error.none { return neverVal(), e; }
            g_val = v;
        }
        let c2 = copy(g, f, g_val, out_val, id);
        if c2 != Error.none { return neverVal(), c2; }
        close(g, f);
        return out_val, Error.none;
    }
    let address, error = simdAddress(g, f, container, index, step, id, core_ty, lane_count);
    if error != Error.none { return neverVal(), error; }
    if is_scalar_le {
        return scalarUnalignedLoadAt(g, f, address, is_u64_le, id, 0);
    }
    if operation == collections::Op.simd_load {
        return simdLoadAt(g, f, address, element, step, id, 0);
    }
    return simdLoadWideAt(g, f, address, operation == collections::Op.simd_load_f64x2, id, 0, align_log2);
}
fn rodataSimdLaneCount(operation: collections::Op) -> u32 {
    match operation {
        simd_load => { return 4; },
        simd_load_u8x16 => { return 16; },
        simd_load_u16x8 => { return 8; },
        simd_load_u64x2 => { return 2; },
        simd_load_f64x2 => { return 2; },
        load_u32_le => { return 4; },
        load_u64_le => { return 8; },
        _ => { return 0; },
    }
}

fn emitRodataSimdRead(g: Generator&, f: Fn&, rd: emit::RodataEntry,
    operation: collections::Op, idx_node: u32, id: u32) -> Val, Error {
    let position, perr = expr(g, f, idx_node);
    if perr != Error.none { return neverVal(), perr; }
    let index, ierr = scalarLocal(g, f, position, id);
    if ierr != Error.none { return neverVal(), ierr; }
    let lanes = rodataSimdLaneCount(operation);
    if !isProvenAccess(f, id) {
        if rd.count < lanes {
            i32Const(g, 1);
        } else {
            lget(g, index);
            i32Const(g, rd.count - lanes);
            op(g, OP_i32_gt_u);
        }
        trapBounds(g, f, id);
    }
    let base = constLocal(g, f, rd.addr);
    let address = emitOffsetAddress(g, f, base, index, rd.step);
    if operation == collections::Op.load_u32_le || operation == collections::Op.load_u64_le {
        return scalarUnalignedLoadAt(g, f, address, operation == collections::Op.load_u64_le, id, 0);
    }
    if operation == collections::Op.simd_load {
        return simdLoadAt(g, f, address, rd.elem_ty, rd.step, id);
    }
    let align_log2: u32 = if operation == collections::Op.simd_load_f64x2 || operation == collections::Op.simd_load_u64x2 { 3 } else if operation == collections::Op.simd_load_u16x8 { 1 } else { 0 };
    return simdLoadWideAt(g, f, address, operation == collections::Op.simd_load_f64x2, id, 0, align_log2);
}

fn simdLoadWideAt(g: Generator&, f: Fn&, address: u32, is_float: bool, id: u32, mem_idx: u32 = 0, align_log2: u32 = 0, offset: u32 = 0) -> Val, Error {
    let elem = if is_float { wasmty::f64_ } else { wasmty::u64_ };
    let lane_ty, error = g.types.tuple([elem, elem]);
    if error != Error.none { return neverVal(), error; }
    lget(g, address);
    simdMemOpMem(g, SIMD_v128_load, align_log2, offset, mem_idx);
    return popV128(g, f, lane_ty), Error.none;
}
fn scalarUnalignedStoreAt(g: Generator&, f: Fn&, container: Val, index: u32, address: u32, step: u32, lane_count: u32, is_u64: bool, value: Val, rhs_safe: bool, id: u32, core_ty: TId = 0) -> Val, Error {
    checkMutableForAddress(g, f, container, rhs_safe);
    var target = address;
    if !rhs_safe {
        let recomputed, error = simdAddress(g, f, container, index, step, id, core_ty, lane_count);
        if error != Error.none { return neverVal(), error; }
        target = recomputed;
    }
    recordBeforeWrite(g, f, w(g, container, 0), target, 0, if is_u64 { 8 } else { 4 });
    lget(g, target);
    push(g, value);
    op(g, if is_u64 { OP_i64_store } else { OP_i32_store });
    emitMemArg(g, 0, 0, 0);
    f.checked_elems_len = 0;
    return container, Error.none;
}
fn simdStoreWideAt(g: Generator&, f: Fn&, container: Val, index: u32, address: u32, step: u32, lane_count: u32, align_log2: u32, lanes_value: Val, rhs_safe: bool, id: u32, core_ty: TId = 0) -> Val, Error {
    checkMutableForAddress(g, f, container, rhs_safe);
    var target = address;
    if !rhs_safe {
        let recomputed, error = simdAddress(g, f, container, index, step, id, core_ty, lane_count);
        if error != Error.none { return neverVal(), error; }
        target = recomputed;
    }
    recordBeforeWrite(g, f, w(g, container, 0), target, 0, 16);
    let vector = ensureV128(g, f, lanes_value);
    lget(g, target);
    lget(g, vector);
    simdMemOp(g, SIMD_v128_store, align_log2, 0);
    f.checked_elems_len = 0;
    return container, Error.none;
}
fn hasV128Elements(element: Ty) -> bool {
    return element == wasmty::f32_ || element == wasmty::u32_;
}
fn simdLoadAt(g: Generator&, f: Fn&, address: u32, element: Ty, step: u32, id: u32, mem_idx: u32 = 0, offset: u32 = 0) -> Val, Error {
    let lane_ty, error = g.types.tuple([element, element, element, element]);
    if error != Error.none { return neverVal(), error; }
    if hasV128Elements(element) {
        lget(g, address);
        simdMemOpMem(g, SIMD_v128_load, 2, offset, mem_idx);
        return popV128(g, f, lane_ty), Error.none;
    }
    let lanes_vals = g.reserveVals(4);
    for lane in 0..4 {
        var addr = address;
        var lane_off = offset + (lane as u32) * step;
        // Boxed element reads copy a block from their base address.
        if lane_off != 0 && element != wasmty::boolean {
            addr = local32(g, f);
            lget(g, address);
            i32Const(g, lane_off);
            op(g, OP_i32_add);
            lset(g, addr);
            lane_off = 0;
        }
        let value, error = loadElement(g, f, addr, lane_off, element, id, mem_idx);
        if error != Error.none { return neverVal(), error; }
        g.s.vals[lanes_vals.start + lane] = value;
    }
    return packProduct(g, f, id, lane_ty, lanes_vals);
}
fn simdStoreAt(g: Generator&, f: Fn&, container: Val, index: u32, address: u32, element: Ty, step: u32, lanes_value: Val, rhs_safe: bool, id: u32, core_ty: TId = 0) -> Val, Error {
    checkMutableForAddress(g, f, container, rhs_safe);
    let noted = noteStoreToSlot(g, f, w(g, container, 0), lanes_value);
    if noted != Error.none { return neverVal(), noted; }
    var target = address;
    if !rhs_safe {
        let recomputed, error = simdAddress(g, f, container, index, step, id, core_ty);
        if error != Error.none { return neverVal(), error; }
        target = recomputed;
    }
    recordBeforeWrite(g, f, w(g, container, 0), target, 0, step * 4);
    if hasV128Elements(element) {
        let vector = ensureV128(g, f, lanes_value);
        lget(g, target);
        lget(g, vector);
        simdMemOp(g, SIMD_v128_store, 2, 0);
    } else {
        for lane in 0..4 {
            let value, error = tupleItem(g, f, lanes_value, lane, id);
            if error != Error.none { return neverVal(), error; }
            let written = writeElement(g, f, target, (lane as u32) * step, value, id);
            if written != Error.none { return neverVal(), written; }
        }
    }
    f.checked_elems_len = 0;
    return container, Error.none;
}

// Copies `count` elements from `source[from..]` to `target[to..]`.
fn copyElements(g: Generator&, f: Fn&, source: Val, from: u32, target: Val, to: u32, count: u32, id: u32, proven_bounds: bool = false) -> Error {
    let element, error = elementOf(g, f, target.ty, id);
    if error != Error.none { return error; }
    let step, error = stride(g, f, element, id);
    if error != Error.none { return error; }
    let opened = open(g, f, OP_block);
    lget(g, count);
    op(g, OP_i32_eqz);
    opIndex(g, OP_br_if, 0);
    let destination, error = elementAddress(g, f, target, to, id, 0, false, proven_bounds);
    if error != Error.none { return error; }
    var end_source: u32 = 0;
    if !proven_bounds {
        // Both ranges end inside their owners: check the last elements too.
        let last = local32(g, f);
        lget(g, count);
        i32Const(g, 1);
        op(g, OP_i32_sub);
        lset(g, last);
        let end_target = local32(g, f);
        lget(g, to);
        lget(g, last);
        op(g, OP_i32_add);
        lset(g, end_target);
        let checked_target, error = elementAddress(g, f, target, end_target, id);
        if error != Error.none { return error; }
        end_source = local32(g, f);
        lget(g, from);
        lget(g, last);
        op(g, OP_i32_add);
        lset(g, end_source);
    }
    let svm = viewMemKind(g, f, source);
    if svm == 1 {
        let ro_origin = hostRoViewAddress(g, f, source, from, step, id, proven_bounds);
        if !proven_bounds { let _ = hostRoViewAddress(g, f, source, end_source, step, id); }
        lget(g, destination);
        lget(g, ro_origin);
        lget(g, count);
        i32Const(g, step);
        op(g, OP_i32_mul);
        memoryCopyMemOp(g, 0, 1);
        close(g, f);
        return Error.none;
    }
    if svm == 2 {
        lget(g, w(g, source, 0));
        i32Const(g, host_ro_view_slot);
        op(g, OP_i32_eq);
        let branch = open(g, f, OP_if_);
        let ro_origin = hostRoViewAddress(g, f, source, from, step, id, proven_bounds);
        if !proven_bounds { let _ = hostRoViewAddress(g, f, source, end_source, step, id); }
        lget(g, destination);
        lget(g, ro_origin);
        lget(g, count);
        i32Const(g, step);
        op(g, OP_i32_mul);
        memoryCopyMemOp(g, 0, 1);
        popCheckedArraysAt(f, branch);
        op(g, OP_else_);
        let origin, gerr = elementAddress(g, f, source, from, id, 0, false, proven_bounds);
        if gerr != Error.none { return gerr; }
        if !proven_bounds {
            let checked_source, gerr2 = elementAddress(g, f, source, end_source, id);
            if gerr2 != Error.none { return gerr2; }
        }
        lget(g, destination);
        lget(g, origin);
        lget(g, count);
        i32Const(g, step);
        op(g, OP_i32_mul);
        memoryCopyOp(g);
        close(g, f);
        close(g, f);
        return Error.none;
    }
    let origin, error = elementAddress(g, f, source, from, id, 0, false, proven_bounds);
    if error != Error.none { return error; }
    if !proven_bounds {
        let checked_source, error = elementAddress(g, f, source, end_source, id);
        if error != Error.none { return error; }
    }
    lget(g, destination);
    lget(g, origin);
    lget(g, count);
    i32Const(g, step);
    op(g, OP_i32_mul);
    memoryCopyOp(g);
    close(g, f);
    return Error.none;
}
// Unwritten rows must never be traced as live handles.
fn plainRowElement(g: Generator&, ty: Ty) -> bool {
    let tag = tagOf(g, ty);
    if isScalarTag(tag) { return true; }
    if tag == wasmty::Tag.nominal {
        let cases, err = g.types.variants(ty);
        if err != Error.none || cases.len != 1 { return false; }
    } else if tag != wasmty::Tag.record && tag != wasmty::Tag.tuple { return false; }
    let held, err = g.contentsHoldMemory(ty);
    return err == Error.none && !held;
}

fn consumeDeadFill(g: Generator&, f: Fn&, id: u32) -> bool {
    if f.skip_fill_len == 0 || id == 0 || mayFork(g, f) { return false; }
    return consumeSkipFillNode(f, ensureNodeParents(g, g.units[f.unit - 1]) + id);
}

// Direct and owner-backed arrays have the same flat element representation.
// Only scalar bits can establish a byte pattern from a single local.
fn emitArrayFill(g: Generator&, f: Fn&, base: u32, count: u32, element: Ty, step: u32,
    source: Val, id: u32, scaled: u32 = 0xffffffff, static_addr: u32 = 0, literal: u32 = 0) -> Error {
    let size, fixed = constU32(f, count, true);
    if fixed && size.value == 0 { useConstU32(size); return Error.none; }
    let tag = tagOf(g, element);
    let scalar = isScalarTag(tag) && source.len == 1;
    // Narrow integer domains can use fewer bytes in memory than in locals.
    let wide = scalar && localType(g, f, w(g, source, 0)) == VT_i64;
    var byte: u32 = 0xffffffff;
    var known = false;
    if scalar && literal != 0 && g.units[f.unit - 1].node(literal).tag == core::Tag.constant {
        let n = g.units[f.unit - 1].node(literal);
        if n.a == 0 && n.b == 0 {
            reloc::unpatchableOperand(f.unit, literal);
            byte = 0;
            known = true;
        }
    }
    if !known && scalar && step == 8 && tag != wasmty::Tag.f64_ {
        let fact, ok = u64OperandConstant(g, f, id, source, true);
        known = ok;
        if ok && (fact.value & 255) * 0x0101010101010101 == fact.value {
            useConstU64(fact);
            byte = (fact.value & 255) as u32;
        }
    } else if !known && scalar && !wide && step <= 4 && tag != wasmty::Tag.f32_ {
        let fact, ok = u32OperandConstant(g, f, id, source, true);
        known = ok;
        let mask: u32 = if step == 1 { 0xff } else if step == 2 { 0xffff } else { 0xffffffff };
        let b = fact.value & 255;
        if ok && ((b * 0x01010101) & mask) == (fact.value & mask) {
            useConstU32(fact);
            byte = b;
        }
    }
    if byte == 0 && static_addr != 0 { return Error.none; }
    if step == 1 && scalar {
        lget(g, base);
        lget(g, w(g, source, 0));
        if wide { op(g, OP_i32_wrap_i64); }
        lget(g, count);
        memoryFillOp(g);
        return Error.none;
    }
    if byte == 0xffffffff && fixed && size.value <= 8 && (literal != 0 || source.len == 1) {
        useConstU32(size);
        for i in 0..(size.value as i64) {
            let err = writeElement(g, f, base, (i as u32) * step, source, id);
            if err != Error.none { return err; }
        }
        return Error.none;
    }
    var bytes = scaled;
    if bytes == 0xffffffff {
        if fixed && size.value <= 65536 && step <= 256 {
            useConstU32(size);
            bytes = constLocal(g, f, size.value * step);
        } else {
            bytes = emitScaledBytes(g, f, count, step);
        }
    }
    if byte != 0xffffffff {
        lget(g, base);
        i32Const(g, byte);
        lget(g, bytes);
        memoryFillOp(g);
        return Error.none;
    }
    // Compare the entire bit pattern, including the sign bit of floating zero.
    let test_byte = scalar && !known && (step == 2 || step == 4 || step == 8);
    if test_byte {
        let low = local32(g, f);
        lget(g, w(g, source, 0));
        if tag == wasmty::Tag.f32_ { op(g, OP_i32_reinterpret_f32); }
        if tag == wasmty::Tag.f64_ { op(g, OP_i64_reinterpret_f64); }
        if wide || step == 8 { op(g, OP_i32_wrap_i64); }
        i32Const(g, 255);
        op(g, OP_i32_and);
        ltee(g, low);
        if step == 8 {
            op(g, OP_i64_extend_i32_u);
            i64Const(g, 0x0101010101010101);
            op(g, OP_i64_mul);
            lget(g, w(g, source, 0));
            if tag == wasmty::Tag.f64_ { op(g, OP_i64_reinterpret_f64); }
            op(g, OP_i64_eq);
        } else {
            i32Const(g, if step == 2 { 0x0101 } else { 0x01010101 });
            op(g, OP_i32_mul);
            lget(g, w(g, source, 0));
            if wide { op(g, OP_i32_wrap_i64); }
            if tag == wasmty::Tag.f32_ { op(g, OP_i32_reinterpret_f32); }
            if step == 2 { i32Const(g, 0xffff); op(g, OP_i32_and); }
            op(g, OP_i32_eq);
        }
        let opened = open(g, f, OP_if_);
        lget(g, base);
        lget(g, low);
        lget(g, bytes);
        memoryFillOp(g);
        popCheckedArraysAt(f, opened);
        op(g, OP_else_);
    }
    let ptr = local32(g, f);
    let end_ptr = local32(g, f);
    lget(g, base);
    ltee(g, ptr);
    lget(g, bytes);
    op(g, OP_i32_add);
    lset(g, end_ptr);
    let exit = open(g, f, OP_block);
    let top = open(g, f, OP_loop);
    lget(g, ptr);
    lget(g, end_ptr);
    op(g, OP_i32_ge_u);
    br(g, f, OP_br_if, exit);
    let written = writeElement(g, f, ptr, 0, source, id);
    if written != Error.none { return written; }
    lget(g, ptr);
    i32Const(g, step);
    op(g, OP_i32_add);
    lset(g, ptr);
    br(g, f, OP_br, top);
    close(g, f);
    close(g, f);
    if test_byte { close(g, f); }
    return Error.none;
}

fn emitFillOrGenerate(g: Generator&, f: Fn&, is_fill: bool, count: u32, source: Val, ty_: Ty, id: u32, literal: u32 = 0) -> Val, Error {
    let element, error = elementOf(g, f, ty_, id);
    if error != Error.none { return neverVal(), error; }
    let step, error = stride(g, f, element, id);
    if error != Error.none { return neverVal(), error; }
    let handle, base, error = createUninit(g, f, ty_, count, id);
    if error != Error.none { return handle, error; }
    if is_fill {
        if consumeDeadFill(g, f, id) && plainRowElement(g, element) { return handle, Error.none; }
        let err = emitArrayFill(g, f, base, count, element, step, source, id, 0xffffffff, 0, literal);
        return handle, err;
    }
    let index = constLocal(g, f, 0);
    if tagOf(g, ty_) == wasmty::Tag.array {
        let v_err = tryEmitKnownVectorGenerate(g, f, source, count, element, step, index, base);
        if v_err != Error.none { return neverVal(), v_err; }
    }
    let exit = open(g, f, OP_block);
    let top = open(g, f, OP_loop);
    lget(g, index);
    lget(g, count);
    op(g, OP_i32_ge_u);
    br(g, f, OP_br_if, exit);
    recordCheckedBound(f, index, count);
    // The destination and closure outlive each call. Once a plain result
    // has been flattened into the array, reclaim any boxed return or inlined
    // per-iteration scratch without adding marks to non-allocating callbacks.
    let held, herr = g.contentsHoldMemory(element);
    if herr != Error.none { return neverVal(), herr; }
    let boxed, berr = g.types.boxed(element);
    if berr != Error.none { return neverVal(), berr; }
    let may_release = !held && !mayFork(g, f) && !wasm::singleShotEnabled();
    let mark_at = g.s.code.len;
    let pre_allocs = f.allocations;
    let args = g.saveVals([valOf1(g, wasmty::u32_, index)]);
    let applied, error = applyEvaluatedChain(g, f, source, args, id, false);
    if error != Error.none { return applied, error; }
    let address = emitOffsetAddress(g, f, base, index, step);
    let written = writeElement(g, f, address, 0, applied, id);
    if written != Error.none { return neverVal(), written; }
    if may_release && (boxed || f.allocations != pre_allocs) {
        let owner_mark = local32(g, f);
        let stack_mark = local32(g, f);
        let saved_esc = local32(g, f);
        var marks: u8[>..<] = [];
        recordMarks(g, marks, owner_mark, stack_mark, saved_esc);
        insertLoopPrefix(g, f, mark_at, marks[..]);
        let cur_esc = local32(g, f);
        gget(g, g.runtime_().escape_min_slot);
        lset(g, cur_esc);
        releaseUnescaped(g, f, owner_mark, stack_mark, cur_esc);
        emitMergeEscapeMin(g, f, cur_esc, saved_esc);
    }
    lget(g, index);
    i32Const(g, 1);
    op(g, OP_i32_add);
    lset(g, index);
    br(g, f, OP_br, top);
    close(g, f);
    close(g, f);
    return handle, Error.none;
}
// A known mapper is an identity only when it returns its sole parameter
// without executing any other statement.
fn identityMapper(g: Generator&, f: const Fn&, binding: u32) -> bool {
    let index = streamClosure(g, f, binding);
    if index < 0 { return false; }
    let kc .= f.known_closures[index];
    if !g.hasUnit(kc.unit) || kc.cap_count != 0 { return false; }
    let m .= g.units[kc.unit - 1];
    let param, result, _ = unaryClosureBody(m, kc);
    if param == 0 || localRef(m, result) != param { return false; }
    if kc.kind == 1 { g.recordInlined(kc.unit, kc.id); }
    return true;
}

// Check both ends of a full traversal: the length must belong to the
// very same local as the read, and the index must be unmodified.
fn fullTraversal(g: Generator&, f: const Fn&, m: const Module&, size: u32, index: u32, item: u32) -> u32, Val {
    let values = matchLengthReceiverNode(g, f, m, size);
    if values == 0 { return 0, neverVal(); }
    var read = item;
    let n = m.node(item);
    if n.tag == core::Tag.apply && localRef(m, n.a) != 0 && identityMapper(g, f, localRef(m, n.a)) { read = n.b; }
    let ok, receiver, position = matchArrayGetOrAt(g, m, read, f.env);
    if !ok || localRef(m, receiver) != values || localRef(m, position) != index { return 0, neverVal(); }
    let value, found = bindGet(g, f, values);
    if !found { return 0, neverVal(); }
    return receiver, value;
}

// A generator can directly forward a non-allocating argument to a captured
// function. The ordinary generator loop already permits that function call.
// Avoid allocating and invoking a second closure just to prepare its input.
fn generateMapper(g: Generator&, f: Fn&, m: const Module&, body: u32) -> bool {
    if body == 0 { return false; }
    let apply = m.node(body);
    if apply.tag != core::Tag.apply || localRef(m, apply.a) == 0 { return false; }
    var budget: i64 = 256;
    return coreTypeUnboxed(g, f.env, m, m.typeOf(body)) && bodyNoAlloc(g, f, m, apply.b, budget);
}

recursive fn tryEmitGenerateInlineClosure(g: Generator&, f: Fn&, count_node: u32, count: u32, closure_node: u32, out_ty: Ty, id: u32) -> Val, bool, Error {
    if tagOf(g, out_ty) != wasmty::Tag.array { return neverVal(), false, Error.none; }
    {
        let m .= g.units[f.unit - 1];
        if m.node(closure_node).tag != core::Tag.closure { return neverVal(), false, Error.none; }
        let cinfo = m.closure(closure_node);
        if cinfo.parameter.binding == 0 { return neverVal(), false, Error.none; }
        refine(g, f, cinfo.parameter.ty, wasmty::u32_);
        let result = peelStreamExpr(m, cinfo.body);
        let element = g.types.node(out_ty).a;
        if result != 0 && !mayFork(g, f) && isScalarTag(tagOf(g, element)) {
            let receiver, value = fullTraversal(g, f, m, count_node, cinfo.parameter.binding, result);
            if receiver != 0 && (tagOf(g, value.ty) == wasmty::Tag.array || tagOf(g, value.ty) == wasmty::Tag.view) &&
                g.types.node(value.ty).a == element && findDirectArrayBySlot(f, w(g, value, 0)) < 0 {
                reportDecision(g, f, id, "generate", "proven", "copy_source");
                let copied, error = copyContainer(g, f, value, out_ty, id);
                return copied, true, error;
            }
        }
        var no_alloc_budget: i64 = 256;
        if !bodyNoAlloc(g, f, m, cinfo.body, no_alloc_budget) && !generateMapper(g, f, m, result) {
            return neverVal(), false, Error.none;
        }
    }
    let elem_ty, eerr = elementOf(g, f, out_ty, id);
    if eerr != Error.none || tagOf(g, elem_ty) == wasmty::Tag.never {
        return neverVal(), false, Error.none;
    }
    let step, serr = stride(g, f, elem_ty, id);
    if serr != Error.none { return neverVal(), false, serr; }
    let handle, base, herr = createUninit(g, f, out_ty, count, id);
    if herr != Error.none { return handle, false, herr; }

    let error = emitGenerateInto(g, f, base, count, closure_node, elem_ty, step, id, false);
    return handle, true, error;
}

recursive fn emitGenerateInto(g: Generator&, f: Fn&, base: u32, count: u32, closure_node: u32, elem_ty: Ty, step: u32, id: u32, release_item: bool) -> Error {
    let info = g.units[f.unit - 1].closure(closure_node);
    let param_binding = info.parameter.binding;
    let body_node = info.body;
    let index = constLocal(g, f, 0);
    let ptr = local32(g, f);
    lget(g, base);
    lset(g, ptr);
    let stage = StreamStage { unit: f.unit, param: param_binding, expr: body_node, env: f.env };
    let none = KnownClosure {};
    let vg_err = tryEmitVectorGenerateLoop(g, f, count, stage, tagOf(g, elem_ty), step, index, ptr, none);
    if vg_err != Error.none { return vg_err; }
    let exit = open(g, f, OP_block);
    let top = open(g, f, OP_loop);
    f.checked_elems_len = 0;
    lget(g, index);
    lget(g, count);
    op(g, OP_i32_ge_u);
    br(g, f, OP_br_if, exit);
    recordCheckedBound(f, index, count);

    var owner_mark: u32 = 0;
    var stack_mark: u32 = 0;
    if release_item {
        owner_mark = local32(g, f);
        stack_mark = local32(g, f);
        markInto(g, g.s.code, owner_mark, stack_mark);
    }
    let saved_bindings = squid_support_intmap::clone(g.s.map_pool, f.bindings);
    let saved_labels_base = f.labels_base;
    let s .= g.s;
    let labels_mark = s.labels.len;
    let body_slot = g.newSlot();
    let made, merr = fresh(g, f, elem_ty, id);
    if merr != Error.none {
        f.bindings = saved_bindings;
        return merr;
    }
    s.slots[body_slot] = emit::Slot { true, made };
    let body_exit = open(g, f, OP_block);
    f.labels_base = labels_mark;
    s.labels.push(emit::Label { target: closure_node, depth: body_exit, result: body_slot, kind: emit::LabelKind.function });
    bindPut(g, f, param_binding, valOf1(g, wasmty::u32_, index));

    f.loop_depth += 1;
    let body_val, berr = stmt(g, f, body_node);
    f.loop_depth -= 1;
    s.labels.resize(labels_mark);
    f.labels_base = saved_labels_base;
    f.bindings = saved_bindings;
    if berr != Error.none { return berr; }
    if body_val.ty != wasmty::never {
        let delivered = deliver(g, f, body_val, body_slot, id);
        if delivered != Error.none { return delivered; }
    }
    close(g, f);

    let written = writeElement(g, f, ptr, 0, g.s.slots[body_slot].value, id);
    if written != Error.none { return written; }
    if release_item { releaseTo(g, owner_mark, stack_mark); }
    lget(g, ptr);
    i32Const(g, step);
    op(g, OP_i32_add);
    lset(g, ptr);
    lget(g, index);
    i32Const(g, 1);
    op(g, OP_i32_add);
    lset(g, index);
    br(g, f, OP_br, top);
    close(g, f);
    close(g, f);
    return Error.none;
}
// A variable-size memory.copy can cost more than the original loop on
// small spans. Inline up to three elements when appending in a loop.
fn emitAppendCopy(g: Generator&, f: Fn&, dst: u32, src: u32, mem: u32, len: u32, bytes: u32, step: u32, in_loop: bool) {
    var load = OP_i32_load;
    var store = OP_i32_store;
    if step == 1 { load = OP_i32_load8_u; store = OP_i32_store8; }
    if step == 2 { load = OP_i32_load16_u; store = OP_i32_store16; }
    if step == 8 { load = OP_i64_load; store = OP_i64_store; }
    let small = in_loop && (step == 1 || step == 2 || step == 4 || step == 8);
    if small {
        let done = open(g, f, OP_block);
        lget(g, len); i32Const(g, 3); op(g, OP_i32_le_u);
        let short = open(g, f, OP_if_);
        for i in 0..3 {
            if i != 0 {
                lget(g, len); i32Const(g, i as u32); op(g, OP_i32_eq);
                br(g, f, OP_br_if, done);
            }
            lget(g, dst); lget(g, src);
            op(g, load); emitMemArg(g, 0, (i as u32) * step, mem);
            memOp(g, store, 0, (i as u32) * step);
        }
        popCheckedArraysAt(f, short);
        op(g, OP_else_);
    }
    lget(g, dst); lget(g, src); lget(g, bytes);
    memoryCopyMemOp(g, 0, mem);
    if small { close(g, f); close(g, f); }
}

// Both extend and an unconditional push loop reserve once. The loop
// checks for empty input before touching the destination. Nested owners
// in an explicit extend still need element-wise copies.
fn emitArrayExtend(g: Generator&, f: Fn&, dst: Val, src: Val, src_ty: TId, id: u32,
    is_direct: bool, src_len: u32, nonempty: bool, fresh: bool = false) -> Val, Error {
    let element, eerr = elementOf(g, f, dst.ty, id);
    if eerr != Error.none { return neverVal(), eerr; }
    let step, sterr = stride(g, f, element, id);
    if sterr != Error.none { return neverVal(), sterr; }
    let fast_eligible = !mayFork(g, f) && step > 0 && step <= 65536 && tagOf(g, dst.ty) == wasmty::Tag.array;
    var dst_entry: u32 = 0xffffffff;
    var dst_len: u32 = 0;
    if fast_eligible {
        dst_entry = ensureCheckedGrow(g, f, dst);
        dst_len = local32(g, f);
        lget(g, dst_entry);
        loadI32(g, rt::entry_length);
        lset(g, dst_len);
    } else {
        let dl, dlerr = lengthOf(g, f, dst, id);
        if dlerr != Error.none { return neverVal(), dlerr; }
        dst_len = dl;
    }
    let dst_max = storageLengthUpper(g, f, dst, dst_len, step);
    let src_max = storageLengthUpper(g, f, src, src_len, step);
    let next_len = checkedLengthSum(g, f, dst_len, src_len, dst_max, src_max);
    if fresh && fast_eligible { fillFreshArray(g, f, dst_entry, next_len, step); } else { reserveArray(g, f, dst, dst_entry, dst_len, next_len, step); }
    // Growth can relocate `dst` (and an aliased view/array `src` such as
    // `xs := @storage.extend self &xs[..]`). Evict cached bases before reading `src`.
    if is_direct && tagOf(g, dst.ty) == wasmty::Tag.array {
        invalidateCheckedOwner(g, f, dst, true);
        if src.len >= 2 { invalidateCheckedSlot(f, w(g, src, 0), w(g, src, 1), true); }
    } else {
        invalidateCheckedArrayState(f, true);
    }
    if !holdsContainer(g, element, 0) {
        var ss_entry = emit::StaticStringEntry {};
        var is_ss = false;
        if step == 1 { ss_entry, is_ss = findStaticStringForVal(g, f, src); }
        if is_ss && ss_entry.byte_len == 0 {
            return dst, Error.none;
        }
        let known_nonempty = nonempty || (is_ss && ss_entry.byte_len > 0);
        if !known_nonempty {
            let _ = open(g, f, OP_block);
            lget(g, src_len);
            op(g, OP_i32_eqz);
            opIndex(g, OP_br_if, 0);
        }
        if !fast_eligible {
            dst_entry = ensureCheckedGrow(g, f, dst);
        }
        let dst_base = local32(g, f);
        lget(g, dst_entry);
        loadI32(g, rt::entry_base);
        lset(g, dst_base);
        let dst_ptr = emitOffsetAddress(g, f, dst_base, dst_len, step);
        let copy_bytes = emitScaledBytes(g, f, src_len, step);
        if mayFork(g, f) {
            recordBeforeWrite(g, f, w(g, dst, 0), dst_entry, rt::entry_length, 4);
            if step != 0 {
                recordBeforeWriteBytes(g, f, w(g, dst, 0), dst_ptr, copy_bytes);
            }
        }
        if is_ss {
            storeRodata(g, dst_ptr, emit::RodataEntry {
                addr: ss_entry.addr,
                data_start: ss_entry.data_start,
                count: ss_entry.byte_len,
                byte_len: ss_entry.byte_len,
                elem_ty: wasmty::u8_,
                step: 1,
            });
        } else {
            // A prelude wrapper resets the local loop depth when inlined.
            // Its caller may still be extending the array on every iteration.
            var in_loop = nonempty || (f.loop_depth > 0 && !mayFork(g, f));
            if !in_loop && !mayFork(g, f) {
                for i in f.physical_labels_base..g.s.labels.len {
                    if g.s.labels[i].kind == emit::LabelKind.loop_ { in_loop = true; break; }
                }
            }
            // Direct views always refer to guest memory. baseOf resolves their
            // backing pointer directly and lengthOf already supplied the slice length.
            let source_da = findDirectArrayBySlot(f, w(g, src, 0));
            let svm = if source_da >= 0 { 0 } else { viewMemKind(g, f, src) };
            if svm == 1 {
                let ro_ptr = emitScaledBytes(g, f, w(g, src, 2), step);
                emitAppendCopy(g, f, dst_ptr, ro_ptr, 1, src_len, copy_bytes, step, in_loop);
            } else if svm == 2 {
                lget(g, w(g, src, 0));
                i32Const(g, host_ro_view_slot);
                op(g, OP_i32_eq);
                let branch = open(g, f, OP_if_);
                let ro_ptr = emitScaledBytes(g, f, w(g, src, 2), step);
                emitAppendCopy(g, f, dst_ptr, ro_ptr, 1, src_len, copy_bytes, step, in_loop);
                popCheckedArraysAt(f, branch);
                op(g, OP_else_);
                let g_ptr = emitOffsetAddress(g, f, baseOf(g, f, src), w(g, src, 2), step);
                emitAppendCopy(g, f, dst_ptr, g_ptr, 0, src_len, copy_bytes, step, in_loop);
                close(g, f);
            } else {
                var src_ptr: u32 = 0;
                if tagOf(g, src.ty) == wasmty::Tag.view {
                    let cv = findCheckedView(f, w(g, src, 0), w(g, src, 1), w(g, src, 2), w(g, src, 3));
                    if cv >= 0 {
                        src_ptr = f.checked_views[cv].base;
                    } else {
                        src_ptr = emitOffsetAddress(g, f, baseOf(g, f, src), w(g, src, 2), step);
                    }
                } else {
                    src_ptr = baseOf(g, f, src);
                }
                emitAppendCopy(g, f, dst_ptr, src_ptr, 0, src_len, copy_bytes, step, in_loop);
            }
        }
        lget(g, dst_entry);
        lget(g, next_len);
        storeI32(g, rt::entry_length);
        if !known_nonempty { close(g, f); }
    } else {
        let idx = constLocal(g, f, 0);
        let exit = open(g, f, OP_block);
        let top = open(g, f, OP_loop);
        lget(g, idx);
        lget(g, src_len);
        op(g, OP_i32_ge_u);
        br(g, f, OP_br_if, exit);
        let elem_val, rerr = readElement(g, f, src, idx, id, src_ty, false, true);
        if rerr != Error.none { return neverVal(), rerr; }
        let copied_elem, cerr = deepCopyValue(g, f, elem_val, element, id, 0);
        if cerr != Error.none { return neverVal(), cerr; }
        let _, perr = emitStoragePushVal(g, f, dst, copied_elem, id, is_direct);
        if perr != Error.none { return neverVal(), perr; }
        lget(g, idx);
        i32Const(g, 1);
        op(g, OP_i32_add);
        lset(g, idx);
        br(g, f, OP_br, top);
        close(g, f);
        close(g, f);
    }
    if is_direct && tagOf(g, dst.ty) == wasmty::Tag.array {
        invalidateCheckedOwner(g, f, dst, true);
        if src.len >= 2 { invalidateCheckedSlot(f, w(g, src, 0), w(g, src, 1), true); }
    } else {
        invalidateCheckedArrayState(f, true);
    }
    return dst, Error.none;
}

fn emitStoragePushVal(g: Generator&, f: Fn&, container: Val, value: Val, id: u32, selective: bool = false) -> Val, Error {
    let append = f.append_slot != 0xffffffff &&
        (tagOf(g, container.ty) == wasmty::Tag.array || tagOf(g, container.ty) == wasmty::Tag.packed) &&
        w(g, container, 0) == f.append_slot && w(g, container, 1) == f.append_generation;
    let fast_append = append && f.append_limit == 0xffffffff;
    reportDecision(g, f, id, "capacity", if fast_append { "proven" } else { "checked" }, "push");
    if tagOf(g, container.ty) == wasmty::Tag.packed {
        return emitPackedPushVal(g, f, container, value, id, selective);
    }
    if tagOf(g, container.ty) == wasmty::Tag.seq {
        return emitSeqPushVal(g, f, container, value, id, selective);
    }
    let element, error = elementOf(g, f, container.ty, id);
    if error != Error.none { return neverVal(), error; }
    let step, error = stride(g, f, element, id);
    if error != Error.none { return neverVal(), error; }
    let address = local32(g, f);
    let ctag = tagOf(g, container.ty);
    if append {
        var ready: u32 = 0;
        if !fast_append {
            lget(g, f.append_length); lget(g, f.append_limit);
            op(g, OP_i32_lt_u);
            ready = open(g, f, OP_if_);
        }
        let fast_addr = emitOffsetAddress(g, f, f.append_base, f.append_length, step);
        lget(g, fast_addr);
        lset(g, address);
        lget(g, f.append_entry);
        lget(g, f.append_length);
        i32Const(g, 1);
        op(g, OP_i32_add);
        ltee(g, f.append_length);
        storeI32(g, rt::entry_length);
        if !fast_append {
            popCheckedArraysAt(f, ready);
            op(g, OP_else_);
            // The first push and each grow validate the handle and
            // mutability. Reload the base after a possible relocation.
            lget(g, f.append_slot); lget(g, f.append_generation);
            i32Const(g, step); callf(g, g.runtime_().push); lset(g, address);
            lget(g, f.append_slot); lget(g, f.append_generation);
            callf(g, g.runtime_().check); ltee(g, f.append_entry);
            loadI32(g, rt::entry_base); lset(g, f.append_base);
            lget(g, f.append_entry); loadI32(g, rt::entry_length); lset(g, f.append_length);
            lget(g, f.append_entry); loadI32(g, rt::entry_capacity);
            i32Const(g, rt::capacity_mask); op(g, OP_i32_and);
            i32Const(g, step); op(g, OP_i32_div_u); lset(g, f.append_limit);
            close(g, f);
        }
    } else if !mayFork(g, f) && step > 0 && step <= 65536 && ctag == wasmty::Tag.array {
        let wm = findWorkerM(g, f, w(g, container, 0), w(g, container, 1));
        let entry = ensureCheckedGrow(g, f, container);
        let len = local32(g, f);
        let next_len = local32(g, f);
        lget(g, entry);
        loadI32(g, rt::entry_length);
        ltee(g, len);
        i32Const(g, 1);
        op(g, OP_i32_add);
        lset(g, next_len);
        let need = emitScaledBytes(g, f, next_len, step);
        let cap = local32(g, f);
        lget(g, entry);
        loadI32(g, rt::entry_capacity);
        let is_mut = wm >= 0 || knownMutable(g, f, container);
        if is_mut {
            ltee(g, cap);
            i32Const(g, rt::capacity_mask);
            op(g, OP_i32_and);
            lget(g, need);
            op(g, OP_i32_lt_u);
            let grow_if = open(g, f, OP_if_);
            if wm >= 0 { i32Const(g, 0); } else { lget(g, w(g, container, 0)); }
            lget(g, entry);
            lget(g, need);
            lget(g, len);
            i32Const(g, step);
            lget(g, cap);
            callf(g, g.runtime_().push_grow);
            popCheckedArraysAt(f, grow_if);
            close(g, f);
            lget(g, entry);
            lget(g, next_len);
            storeI32(g, rt::entry_length);
            let elem_base = local32(g, f);
            lget(g, entry);
            loadI32(g, rt::entry_base);
            lset(g, elem_base);
            let fast_addr = emitOffsetAddress(g, f, elem_base, len, step);
            lget(g, fast_addr);
            lset(g, address);
        } else {
            // One comparison for both questions: the array is mutable, and has room.
            // Without the flag on the right, the left side is always more.
            i32Const(g, rt::mutable_flag | rt::capacity_mask);
            op(g, OP_i32_and);
            lget(g, need);
            i32Const(g, rt::mutable_flag);
            op(g, OP_i32_or);
            op(g, OP_i32_ge_u);
            let fast = open(g, f, OP_if_);
            lget(g, entry);
            lget(g, next_len);
            storeI32(g, rt::entry_length);
            let elem_base = local32(g, f);
            lget(g, entry);
            loadI32(g, rt::entry_base);
            lset(g, elem_base);
            let fast_addr = emitOffsetAddress(g, f, elem_base, len, step);
            lget(g, fast_addr);
            lset(g, address);
            popCheckedArraysAt(f, fast);
            op(g, OP_else_);
            lget(g, w(g, container, 0));
            lget(g, w(g, container, 1));
            i32Const(g, step);
            callf(g, g.runtime_().push);
            lset(g, address);
            close(g, f);
        }
    } else {
        lget(g, w(g, container, 0));
        lget(g, w(g, container, 1));
        i32Const(g, step);
        callf(g, g.runtime_().push);
        lset(g, address);
    }
    recordMutableScoped(g, f, container);
    let noted = noteStoreToSlot(g, f, w(g, container, 0), value);
    if noted != Error.none { return neverVal(), noted; }
    if mayFork(g, f) {
        recordBeforeWrite(g, f, w(g, container, 0), address, 0, step);
    }
    let written = writeElement(g, f, address, 0, value, id);
    if written != Error.none { return neverVal(), written; }
    if selective && tagOf(g, container.ty) == wasmty::Tag.array {
        invalidateCheckedOwner(g, f, container, true);
    } else {
        invalidateCheckedArrayState(f, true);
    }
    return container, Error.none;
}
fn emitStorageTruncateVal(g: Generator&, f: Fn&, container: Val, count: u32, is_direct: bool) -> Val {
    if !mayFork(g, f) && tagOf(g, container.ty) == wasmty::Tag.array &&
        findDirectArrayBySlot(f, w(g, container, 0)) < 0 {
        let entry = ensureCheckedGrow(g, f, container);
        checkMutableOwner(g, f, container, entry);
        let cc, kc = constU32(f, count);
        var count_in_bounds = false;
        if kc && cc.value == 0 {
            useConstU32(cc);
            count_in_bounds = true;
        } else {
            let ca = findCheckedArray(f, w(g, container, 0), w(g, container, 1));
            if ca >= 0 {
                let alen = f.checked_arrays[ca].length;
                if count == alen || provesUnsignedLe(f, count, alen) || findCheckedBound(f, count, alen) >= 0 {
                    count_in_bounds = true;
                }
            }
        }
        if !count_in_bounds {
            lget(g, count);
            lget(g, entry);
            loadI32(g, rt::entry_length);
            op(g, OP_i32_gt_u);
            trap(g, f);
        }
        lget(g, entry);
        lget(g, count);
        storeI32(g, rt::entry_length);
    } else {
        lget(g, w(g, container, 0));
        lget(g, w(g, container, 1));
        lget(g, count);
        callf(g, g.runtime_().truncate);
    }
    if is_direct && tagOf(g, container.ty) == wasmty::Tag.array {
        invalidateCheckedOwner(g, f, container);
    } else {
        invalidateCheckedArrayState(f);
    }
    return container;
}
fn emitStorageViewVal(g: Generator&, f: Fn&, container: Val, start: u32, end: u32, ty: Ty, id: u32) -> Val, Error {
    let proven_view = squid_direct_proven::isProven(f.unit, id);
    let cs, ks = constU32(f, start, true);
    let ce, ke = constU32(f, end, true);
    var length: u32 = 0xffffffff;
    if !proven_view {
        let l, error = lengthOf(g, f, container, id);
        if error != Error.none { return neverVal(), error; }
        length = l;
        var start_le_end = start == end || provesUnsignedLe(f, start, end) || findCheckedBound(f, start, end) >= 0;
        var end_le_len = end == length || provesUnsignedLe(f, end, length) || findCheckedBound(f, end, length) >= 0;
        let cl, kl = constU32(f, length, true);
        if !start_le_end && ks {
            if cs.value == 0 {
                useConstU32(cs);
                start_le_end = true;
            } else if ke && cs.value <= ce.value {
                useConstU32(cs);
                useConstU32(ce);
                start_le_end = true;
            }
        }
        if !end_le_len && ke && kl && ce.value <= cl.value {
            useConstU32(ce);
            useConstU32(cl);
            end_le_len = true;
        }
        if !start_le_end && !end_le_len {
            lget(g, start);
            lget(g, end);
            op(g, OP_i32_gt_u);
            lget(g, end);
            lget(g, length);
            op(g, OP_i32_gt_u);
            op(g, OP_i32_or);
            trapBounds(g, f, id);
        } else if !start_le_end {
            lget(g, start);
            lget(g, end);
            op(g, OP_i32_gt_u);
            trapBounds(g, f, id);
        } else if !end_le_len {
            lget(g, end);
            lget(g, length);
            op(g, OP_i32_gt_u);
            trapBounds(g, f, id);
        }
        recordCheckedLe(f, start, end);
        recordCheckedLe(f, end, length);
    } else {
        recordCheckedLe(f, start, end);
    }
    let ctag_v = tagOf(g, container.ty);
    if ctag_v == wasmty::Tag.view {
        let worker = findWorkerV(g, f, w(g, container, 0), w(g, container, 1));
        if worker >= 0 {
            let element, ee = elementOf(g, f, ty, id);
            if ee != Error.none { return neverVal(), ee; }
            let step, se = stride(g, f, element, id);
            if se != Error.none { return neverVal(), se; }
            let size = local32(g, f);
            lget(g, end); lget(g, start); op(g, OP_i32_sub); lset(g, size);
            let base = emitOffsetAddress(g, f, g.s.worker_facts[worker].base, start, step);
            lget(g, base); i32Const(g, 0); lget(g, size); op(g, OP_select); lset(g, base);
            let sub = valOf4(g, ty, base, base, w(g, container, 2), size);
            recordWorkerV(g, f, sub, base, size);
            return sub, Error.none;
        }
    }
    let da_view_idx = if ctag_v == wasmty::Tag.array || ctag_v == wasmty::Tag.view {
        findDirectArrayBySlot(f, w(g, container, 0))
    } else { -1 };
    var result = neverVal();
    if da_view_idx >= 0 && !isDirectNonAos(f.direct_arrays[da_view_idx]) {
        let da = f.direct_arrays[da_view_idx];
        var vstart_loc = start;
        var vlen_loc: u32 = 0;
        if ctag_v == wasmty::Tag.view {
            vstart_loc = local32(g, f);
            lget(g, w(g, container, 2));
            lget(g, start);
            op(g, OP_i32_add);
            lset(g, vstart_loc);
        }
        if ks && cs.value == 0 && (end == length || end == da.len_local) {
            useConstU32(cs);
            vlen_loc = end;
        } else {
            vlen_loc = local32(g, f);
            lget(g, end);
            lget(g, start);
            op(g, OP_i32_sub);
            lset(g, vlen_loc);
            if ke && ks && ce.value >= cs.value {
                useConstU32(ce);
                useConstU32(cs);
                recordConstU32(f, vlen_loc, ce.value - cs.value);
            }
        }
        result = valOf4(g, ty, da.slot_local, da.slot_local, vstart_loc, vlen_loc);
    } else {
        let made, merr = fresh(g, f, ty, id);
        if merr != Error.none { return made, merr; }
        result = made;
        let copied = copyHandle(g, f, container, result, id);
        if copied != Error.none { return neverVal(), copied; }
        if ctag_v == wasmty::Tag.view {
            lget(g, w(g, container, 2));
            lget(g, start);
            op(g, OP_i32_add);
        } else { lget(g, start); }
        lset(g, w(g, result, 2));
        if ks && cs.value == 0 && ctag_v == wasmty::Tag.array {
            useConstU32(cs);
            recordConstU32(f, w(g, result, 2), 0);
        }
        lget(g, end);
        lget(g, start);
        op(g, OP_i32_sub);
        lset(g, w(g, result, 3));
        if ks && ke && cs.value <= ce.value {
            useConstU32(cs);
            useConstU32(ce);
            recordConstU32(f, w(g, result, 3), ce.value - cs.value);
        }
    }
    if tagOf(g, container.ty) == wasmty::Tag.array {
        if !proven_view && da_view_idx < 0 && !(ks && ke) {
            let upper = peekScalarUpper(f, length);
            let dst = w(g, result, 3);
            if f.checked_masks_len < max_scalar_masks && upper < maskUpper(f, dst) {
                useScalarUpper(f, length, upper);
                recordCheckedMask(f, dst, 0xffffffff, upper, true);
            }
        }
        if g.module.has_host_ro { recordViewMem(f, w(g, result, 0), 0); }
        let cslot = w(g, container, 0);
        let cgen = w(g, container, 1);
        let rslot = w(g, result, 0);
        let rgen = w(g, result, 1);
        let cs_slot, ks_slot = constU32(f, cslot, true);
        if ks_slot { useConstU32(cs_slot); recordConstU32(f, rslot, cs_slot.value); }
        let cs_gen, ks_gen = constU32(f, cgen, true);
        if ks_gen { useConstU32(cs_gen); recordConstU32(f, rgen, cs_gen.value); }
        let ca = findCheckedArray(f, cslot, cgen);
        if ca >= 0 { recordCheckedArray(f, rslot, rgen, f.checked_arrays[ca].base, f.checked_arrays[ca].length); }
        let cg = findCheckedGrow(f, cslot, cgen);
        if cg >= 0 { recordCheckedGrow(f, rslot, rgen, f.checked_grows[cg].entry); }
        let wr = findWorkerR(g, f, cslot, cgen);
        if wr >= 0 { recordWorkerR(g, f, rslot, rgen, g.s.worker_facts[wr].base, g.s.worker_facts[wr].length); }
        let wm = findWorkerM(g, f, cslot, cgen);
        if wm >= 0 { recordWorkerM(g, f, rslot, rgen, g.s.worker_facts[wm].entry); }
        let cp = findCheckedPoolByHandle(f, cslot, cgen);
        let is_full_pool = end == length ||
            (ca >= 0 && end == f.checked_arrays[ca].length) ||
            (cp >= 0 && f.checked_pools[cp].length != 0xffffffff && end == f.checked_pools[cp].length);
        if ks && is_full_pool && cp >= 0 && findCheckedPoolByHandle(f, rslot, rgen) < 0 && f.checked_pools_len < 32 {
            if cs.value == 0 {
                useConstU32(cs);
                let e = f.checked_pools[cp];
                f.checked_pools[f.checked_pools_len] = CheckedPool {
                    unit: e.unit, binding: e.binding, ty: e.ty, slot: rslot, generation: rgen,
                    base: e.base, length: e.length, exact_length: e.exact_length, depth: f.depth,
                };
                f.checked_pools_len += 1;
            } else {
                useConstU32(cs);
            }
        }
        let already_checked = findDirectArrayBySlot(f, cslot) >= 0 || wr >= 0 || ca >= 0;
        if already_checked {
            let base, _ = ensureCheckedArray(g, f, container);
            let element, elem_err = elementOf(g, f, ty, id);
            if elem_err == Error.none {
                let step, step_err = stride(g, f, element, id);
                if step_err == Error.none {
                    let view_base = if ks && cs.value == 0 { useConstU32(cs); base } else { emitOffsetAddress(g, f, base, start, step) };
                    recordCheckedView(f, rslot, rgen, w(g, result, 2), w(g, result, 3), view_base);
                }
            }
        }
        recordProvenView(f, rslot, rgen, w(g, result, 2), w(g, result, 3));
    } else if tagOf(g, container.ty) == wasmty::Tag.view {
        let vm = viewMemKind(g, f, container);
        if g.module.has_host_ro { recordViewMem(f, w(g, result, 0), vm); }
        if vm == 0 {
            let cslot = w(g, container, 0);
            let cgen = w(g, container, 1);
            let rslot = w(g, result, 0);
            let rgen = w(g, result, 1);
            let ca = findCheckedArray(f, cslot, cgen);
            if ca >= 0 { recordCheckedArray(f, rslot, rgen, f.checked_arrays[ca].base, f.checked_arrays[ca].length); }
            let cg = findCheckedGrow(f, cslot, cgen);
            if cg >= 0 { recordCheckedGrow(f, rslot, rgen, f.checked_grows[cg].entry); }
            let cv = findCheckedView(f, cslot, cgen, w(g, container, 2), w(g, container, 3));
            if cv >= 0 {
                let base = f.checked_views[cv].base;
                let element, elem_err = elementOf(g, f, ty, id);
                if elem_err == Error.none {
                    let step, step_err = stride(g, f, element, id);
                    if step_err == Error.none {
                        let view_base = emitOffsetAddress(g, f, base, start, step);
                        recordCheckedView(f, rslot, rgen, w(g, result, 2), w(g, result, 3), view_base);
                    }
                }
                recordProvenView(f, rslot, rgen, w(g, result, 2), w(g, result, 3), true);
            } else if findProvenView(f, cslot, cgen, w(g, container, 2), w(g, container, 3)) >= 0 {
                recordProvenView(f, rslot, rgen, w(g, result, 2), w(g, result, 3));
            }
        }
    } else if g.module.has_host_ro {
        recordViewMem(f, w(g, result, 0), 0);
    }
    return result, Error.none;
}
// A fresh fixed array: the elements of each part in order (a part is either a
// container or, unless `containers`, one element).
fn joined(g: Generator&, f: Fn&, ty: Ty, element: Ty, parts: Vals, containers: bool, id: u32) -> Val, Error {
    // Per part: whether it is a container, and its length local.
    let lengths = emit::Words { g.s.words.len as u32, parts.len * 2 };
    for at in 0..(parts.len as i64) * 2 { g.s.words.push(0); }
    let total = constLocal(g, f, 0);
    var upper: u32 = 0;
    for at in 0..(parts.len as i64) {
        let part = g.s.vals[parts.start + at];
        let is_container = containers || part.ty != element;
        if is_container {
            let length, error = lengthOf(g, f, part, id);
            if error != Error.none { return neverVal(), error; }
            g.s.words[lengths.start + at * 2] = 1;
            g.s.words[lengths.start + at * 2 + 1] = length;
        }
        lget(g, total);
        if is_container { lget(g, g.s.words[lengths.start + at * 2 + 1]); } else { i32Const(g, 1); }
        op(g, OP_i32_add);
        let part_max = if is_container { peekScalarUpper(f, g.s.words[lengths.start + at * 2 + 1]) } else { 1 };
        if part_max > 0xffffffff - upper {
            // The bound is exhausted. Check the actual sum before using it
            // as an allocation size, even if a later part is small.
            let sum = local32(g, f);
            ltee(g, sum);
            lget(g, total);
            op(g, OP_i32_lt_u);
            trap(g, f);
            lget(g, sum);
            upper = 0xffffffff;
        } else {
            if is_container { useScalarUpper(f, g.s.words[lengths.start + at * 2 + 1], part_max); }
            upper += part_max;
        }
        lset(g, total);
    }
    if upper < 0xffffffff { recordTighterConstMask(f, total, upper); }
    let jstep, jserr = stride(g, f, element, id);
    let join_proven = jserr == Error.none && jstep > 0 && parts.len <= 15 && tagOf(g, ty) == wasmty::Tag.array;
    var handle = neverVal();
    if join_proven {
        let made, _, cerr = createUninit(g, f, ty, total, id);
        if cerr != Error.none { return made, cerr; }
        handle = made;
    } else {
        let made, cerr = create(g, f, ty, total, id);
        if cerr != Error.none { return made, cerr; }
        handle = made;
    }
    let at = constLocal(g, f, 0);
    for index in 0..(parts.len as i64) {
        let part = g.s.vals[parts.start + index];
        if g.s.words[lengths.start + index * 2] != 0 {
            let count = g.s.words[lengths.start + index * 2 + 1];
            let zero = constLocal(g, f, 0);
            let copied = copyElements(g, f, part, zero, handle, at, count, id, join_proven);
            if copied != Error.none { return neverVal(), copied; }
            lget(g, at);
            lget(g, count);
        } else {
            let address, error = elementAddress(g, f, handle, at, id, 0, false, join_proven);
            if error != Error.none { return neverVal(), error; }
            let written = writeElement(g, f, address, 0, part, id);
            if written != Error.none { return neverVal(), written; }
            lget(g, at);
            i32Const(g, 1);
        }
        op(g, OP_i32_add);
        lset(g, at);
    }
    return handle, Error.none;
}
// An independent owner of type `ty` with `value`'s elements.
fn copyContainer(g: Generator&, f: Fn&, value: Val, ty: Ty, id: u32) -> Val, Error {
    let length, error = lengthOf(g, f, value, id);
    if error != Error.none { return neverVal(), error; }
    let handle, _, error = createUninit(g, f, ty, length, id, true);
    if error != Error.none { return handle, error; }
    let from = constLocal(g, f, 0);
    let to = constLocal(g, f, 0);
    let copied = copyElements(g, f, value, from, handle, to, length, id, true);
    if copied != Error.none { return neverVal(), copied; }
    return handle, Error.none;
}
// The two handle words of `container` copied into the first two of `result`.
fn copyHandle(g: Generator&, f: Fn&, container: Val, result: Val, id: u32) -> Error {
    let u32_ty = wasmty::u32_;
    let copied = copy(g, f, Val { u32_ty, container.start, 1 }, Val { u32_ty, result.start, 1 }, id);
    if copied != Error.none { return copied; }
    return copy(g, f, Val { u32_ty, container.start + 1, 1 }, Val { u32_ty, result.start + 1, 1 }, id);
}

fn emitTupleMap(g: Generator&, f: Fn&, functions: Val, inputs: Val, ty: Ty, id: u32) -> Val, Error {
    let results = g.reserveVals(g.types.tupleItems(ty).len);
    for index in 0..(results.len as i64) {
        let mapper, error = tupleItem(g, f, functions, index, id);
        if error != Error.none { return neverVal(), error; }
        let input, error = tupleItem(g, f, inputs, index, id);
        if error != Error.none { return neverVal(), error; }
        let output, error = applyClosure(g, f, mapper, input, id);
        if error != Error.none { return neverVal(), error; }
        g.s.vals[results.start + index] = output;
    }
    return packProduct(g, f, id, ty, results);
}

fn emitUnzip(g: Generator&, f: Fn&, source: Val, ty: Ty, id: u32) -> Val, Error {
    let length, error = lengthOf(g, f, source, id);
    if error != Error.none { return neverVal(), error; }
    let count = g.types.tupleItems(ty).len;
    let columns = g.reserveVals(count);
    var bases: u32[>..<] = [];
    var steps: u32[>..<] = [];
    for index in 0..count {
        let column_ty = g.types.tupleItems(ty)[index];
        let column, base, error = createUninit(g, f, column_ty, length, id);
        if error != Error.none { return neverVal(), error; }
        let step, error = stride(g, f, g.types.node(column_ty).a, id);
        if error != Error.none { return neverVal(), error; }
        g.s.vals[columns.start + index] = column;
        bases.push(base);
        steps.push(step);
    }

    let index = constLocal(g, f, 0);
    let done = open(g, f, OP_block);
    let next = open(g, f, OP_loop);
    lget(g, index);
    lget(g, length);
    op(g, OP_i32_ge_u);
    br(g, f, OP_br_if, done);
    let row, error = readElement(g, f, source, index, id, 0, false, true);
    if error != Error.none { return row, error; }
    for column in 0..count {
        let cell, error = tupleItem(g, f, row, column, id);
        if error != Error.none { return neverVal(), error; }
        let address = emitOffsetAddress(g, f, bases[column], index, steps[column]);
        let error = writeElement(g, f, address, 0, cell, id);
        if error != Error.none { return neverVal(), error; }
    }
    lget(g, index);
    i32Const(g, 1);
    op(g, OP_i32_add);
    lset(g, index);
    br(g, f, OP_br, next);
    close(g, f);
    close(g, f);
    return packProduct(g, f, id, ty, columns);
}

fn emitTupleSequence(g: Generator&, f: Fn&, source: Val, ty: Ty, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let variants, error = g.types.variants(ty);
    if error != Error.none || variants.len != 2 {
        return neverVal(), g.fail(m, id, "sequence expects Maybe or Result");
    }
    let success = g.types.variant_tags[variants.tags];
    let failure = g.types.variant_tags[variants.tags + 1];
    let item_ty = g.types.variant_payloads[variants.payloads];
    let values = g.reserveVals(g.types.tupleItems(item_ty).len);
    let result, error = fresh(g, f, ty, id);
    if error != Error.none { return result, error; }
    let exit = open(g, f, OP_block);
    for index in 0..(values.len as i64) {
        let member, error = tupleItem(g, f, source, index, id);
        if error != Error.none { return member, error; }
        let error = emitValueTag(g, f, member, id);
        if error != Error.none { return neverVal(), error; }
        i32Const(g, success);
        op(g, OP_i32_ne);
        let invalid = open(g, f, OP_if_);
        let reason, error = unwrapVariant(g, f, member, failure, id);
        if error != Error.none { return reason, error; }
        let failed, error = wrapVariant(g, f, ty, failure, reason, id);
        if error != Error.none { return failed, error; }
        let error = copy(g, f, failed, result, id);
        if error != Error.none { return neverVal(), error; }
        br(g, f, OP_br, exit);
        close(g, f);
        let item, error = unwrapVariant(g, f, member, success, id);
        if error != Error.none { return item, error; }
        g.s.vals[values.start + index] = item;
    }
    let tuple, error = packProduct(g, f, id, item_ty, values);
    if error != Error.none { return tuple, error; }
    let succeeded, error = wrapVariant(g, f, ty, success, tuple, id);
    if error != Error.none { return succeeded, error; }
    let error = copy(g, f, succeeded, result, id);
    if error != Error.none { return neverVal(), error; }
    close(g, f);
    return result, Error.none;
}

recursive fn seqSliceInputs(g: Generator&, f: Fn&, id: u32, receiver: u32, lo: u32, hi: u32) -> Val, u32, u32, Error {
    let container, error = expr(g, f, receiver);
    if error != Error.none { return neverVal(), 0, 0, error; }
    let s_val, serr = expr(g, f, lo);
    if serr != Error.none { return neverVal(), 0, 0, serr; }
    let start_i, sierr = scalarLocal(g, f, s_val, id);
    if sierr != Error.none { return neverVal(), 0, 0, sierr; }
    let e_val, eerr = expr(g, f, hi);
    if eerr != Error.none { return neverVal(), 0, 0, eerr; }
    let end_i, eierr = scalarLocal(g, f, e_val, id);
    if eierr != Error.none { return neverVal(), 0, 0, eierr; }
    return container, start_i, end_i, Error.none;
}

recursive fn storageOp(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    let operation, decoded = ops::opFromCode(n.c);
    assert(decoded == squid_error::Error.none);
    let children = m.children(id);
    match operation {
        pop, pop_sized, pop_front, remove, truncate, push, push_sized, push_front, extend, insert, split, concat => {
            let error = checkResizePlace(g, f, id, children[0]);
            if error != Error.none { return neverVal(), error; }
        },
        _ => {},
    }
    var ty: Ty = wasmty::never;
    if operation == ops::Op.with_capacity {
        var lowered_ty, lerr = g.types.lower(m, m.typeOf(id), f.env);
        if lerr != Error.none {
            if !holesUnused(g, f, m.typeOf(id), 0) { return neverVal(), g.typeFailure(m, id); }
            defaultUnused(g, f, m.typeOf(id), 0);
            let defaulted, derr = lower(g, f, m.typeOf(id), id);
            if derr != Error.none { return neverVal(), derr; }
            lowered_ty = defaulted;
        }
        ty = lowered_ty;
    } else {
        let lowered_ty, error = typeOf(g, f, id);
        if error != Error.none { return neverVal(), error; }
        ty = lowered_ty;
    }
    match operation {
        zip => {
            let sources, error = expr(g, f, children[0]);
            if error != Error.none { return sources, error; }
            return Val { ty, sources.start, sources.len }, Error.none;
        },
        unzip, map_tuple, sequence => {
            let first, error = expr(g, f, children[0]);
            if error != Error.none { return first, error; }
            if operation == ops::Op.unzip { return emitUnzip(g, f, first, ty, id); }
            if operation == ops::Op.sequence { return emitTupleSequence(g, f, first, ty, id); }
            let second, error = expr(g, f, children[1]);
            if error != Error.none { return second, error; }
            return emitTupleMap(g, f, first, second, ty, id);
        },
        zip_start, zip_step, zip_length => {
            let source, error = expr(g, f, children[0]);
            if error != Error.none { return source, error; }
            if operation == ops::Op.zip_length {
                let _, length, err = zipInputs(g, f, source, id);
                if err != Error.none { return neverVal(), err; }
                return valOf1(g, wasmty::u32_, length), Error.none;
            }
            return emitZipCursor(g, f, source, ty, id, operation == ops::Op.zip_start);
        },
        length => {
            let da_idx = findDirectArray(f, localRef(m, children[0]));
            if da_idx >= 0 {
                let klen = directArrayLength(g, f, f.direct_arrays[da_idx]);
                return valOf1(g, wasmty::u32_, klen), Error.none;
            }
            let slen, has_slen = coreSizedLengthConst(m, m.typeOf(children[0]));
            if has_slen {
                if localRef(m, children[0]) == 0 {
                    let _, cerr = expr(g, f, children[0]);
                    if cerr != Error.none { return neverVal(), cerr; }
                }
                let klen = constLocal(g, f, slen);
                recordConstU32(f, klen, slen);
                return valOf1(g, wasmty::u32_, klen), Error.none;
            }
            let rd, is_rd = tryResolveRodata(g, f, children[0]);
            if is_rd {
                let klen = constLocal(g, f, rd.count);
                recordConstU32(f, klen, rd.count);
                return valOf1(g, wasmty::u32_, klen), Error.none;
            }
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let length, error = lengthOf(g, f, container, id);
            if error != Error.none { return neverVal(), error; }
            return valOf1(g, wasmty::u32_, length), Error.none;
        },
        with_indices => {
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            if tagOf(g, container.ty) == wasmty::Tag.view {
                let vm = viewMemKind(g, f, container);
                let vslot = w(g, container, 0);
                let vgen = w(g, container, 1);
                let vstart = w(g, container, 2);
                let vlen = w(g, container, 3);
                if vm != 1 && findCheckedView(f, vslot, vgen, vstart, vlen) < 0 {
                    lget(g, vlen);
                    if vm == 2 {
                        i32Const(g, 0);
                        op(g, OP_i32_ne);
                        lget(g, vslot);
                        i32Const(g, host_ro_view_slot);
                        op(g, OP_i32_ne);
                        op(g, OP_i32_and);
                    }
                    let filled = open(g, f, OP_if_);
                    let _, backing_length = nonemptyViewBacking(g, f, container);
                    ensureViewExtent(g, f, vslot, vgen, vstart, vlen, backing_length, id, true);
                    close(g, f);
                    if vm == 0 { recordProvenView(f, vslot, vgen, vstart, vlen, true); }
                }
            }
            let closure_node = children[1];
            if g.units[f.unit - 1].node(closure_node).tag == core::Tag.closure &&
                g.units[f.unit - 1].closure(closure_node).parameter.binding != 0 {
                let cinfo = g.units[f.unit - 1].closure(closure_node);
                let param_binding = cinfo.parameter.binding;
                let body_node = cinfo.body;
                let saved_bindings = squid_support_intmap::clone(g.s.map_pool, f.bindings);
                let saved_labels_base = f.labels_base;
                let saved_fn_return_block = f.fn_return_block;
                let saved_direct_returns = f.direct_returns;
                let saved_tco_inhibit = f.tco_inhibit;
                let saved_checked_range = f.checked_range;
                let s .= g.s;
                let labels_mark = s.labels.len;
                let body_slot = g.newSlot();
                var made = neverVal();
                if tagOf(g, ty) != wasmty::Tag.never {
                    let mval, merr = fresh(g, f, ty, id);
                    if merr != Error.none {
                        f.bindings = saved_bindings;
                        return neverVal(), merr;
                    }
                    made = mval;
                    s.slots[body_slot] = emit::Slot { true, made };
                }
                let body_exit = open(g, f, OP_block);
                f.labels_base = labels_mark;
                f.fn_return_block = 0;
                f.direct_returns = false;
                f.tco_inhibit = saved_tco_inhibit + 1;
                f.checked_range = CheckedRange {};
                s.labels.push(emit::Label { target: closure_node, depth: body_exit, result: body_slot, kind: emit::LabelKind.function });
                bindPut(g, f, param_binding, container);
                let body_val, berr = stmt(g, f, body_node);
                s.labels.resize(labels_mark);
                f.labels_base = saved_labels_base;
                f.fn_return_block = saved_fn_return_block;
                f.direct_returns = saved_direct_returns;
                f.tco_inhibit = saved_tco_inhibit;
                f.checked_range = saved_checked_range;
                f.bindings = saved_bindings;
                if berr != Error.none { return neverVal(), berr; }
                if body_val.ty != wasmty::never && tagOf(g, ty) != wasmty::Tag.never {
                    let delivered = deliver(g, f, body_val, body_slot, id);
                    if delivered != Error.none { return neverVal(), delivered; }
                }
                close(g, f);
                if tagOf(g, ty) == wasmty::Tag.never { return neverVal(), Error.none; }
                return g.s.slots[body_slot].value, Error.none;
            }
            let callback, error = expr(g, f, children[1]);
            if error != Error.none { return callback, error; }
            return applyEvaluatedChain(g, f, callback, g.saveVals([container]), id, false);
        },
        indices => {
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let count, error = lengthOf(g, f, container, id);
            if error != Error.none { return neverVal(), error; }
            let result, base, error = createUninit(g, f, ty, count, id);
            if error != Error.none { return result, error; }
            let index_local = constLocal(g, f, 0);
            let exit = open(g, f, OP_block);
            let loop_ = open(g, f, OP_loop);
            lget(g, index_local);
            lget(g, count);
            op(g, OP_i32_ge_u);
            br(g, f, OP_br_if, exit);
            let address = emitOffsetAddress(g, f, base, index_local, 4);
            lget(g, address);
            lget(g, index_local);
            storeI32(g);
            lget(g, index_local);
            i32Const(g, 1);
            op(g, OP_i32_add);
            lset(g, index_local);
            br(g, f, OP_br, loop_);
            close(g, f);
            close(g, f);
            return result, Error.none;
        },
        index => {
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let position, error = expr(g, f, children[1]);
            if error != Error.none { return position, error; }
            let index_local, error = scalarLocal(g, f, position, id);
            if error != Error.none { return neverVal(), error; }
            let length, error = lengthOf(g, f, container, id);
            if error != Error.none { return neverVal(), error; }
            if !isProvenAccess(f, id) && findCheckedBound(f,index_local,length) < 0 {
                let known_index, has_index = constU32(f,index_local);
                let known_length, has_length = constU32(f,length);
                if has_index && has_length && known_index.value < known_length.value {
                    useConstU32(known_index);
                    useConstU32(known_length);
                } else {
                    lget(g, index_local);
                    lget(g, length);
                    op(g, OP_i32_ge_u);
                    trapBounds(g, f, id);
                    recordCheckedBoundSized(f, index_local, length, collectionProofLength(m, m.typeOf(children[0])));
                }
            }
            return Val { ty, position.start, position.len }, Error.none;
        },
        index_value => {
            let position, error = expr(g, f, children[0]);
            if error != Error.none { return position, error; }
            return Val { ty, position.start, position.len }, Error.none;
        },
        read => {
            let index_length = storage::indexLength(m.types, m.typeOf(children[1]));
            let owner_length = collectionProofLength(m, m.typeOf(children[0]));
            if index_length.present && !sameSizedLength(m, owner_length, index_length.value) {
                return neverVal(), g.fail(m, id, "Index requires the same fixed length");
            }
            let da_idx = findDirectArray(f, localRef(m, children[0]));
            if da_idx >= 0 && !index_length.present {
                let da = f.direct_arrays[da_idx];
                let position, perr = expr(g, f, children[1]);
                if perr != Error.none { return position, perr; }
                let index, ierr = scalarLocal(g, f, position, id);
                if ierr != Error.none { return neverVal(), ierr; }
                return emitDirectArrayRead(g, f, da, index, id);
            }
            if !index_length.present {
                let rd, is_rd = tryResolveRodata(g, f, children[0]);
                if is_rd { return emitRodataRead(g, f, rd, children[1], id); }
            }
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            if tagOf(g, container.ty) == wasmty::Tag.array && container.len >= 2 {
                let da_slot = findDirectArrayBySlot(f, w(g, container, 0));
                if da_slot >= 0 {
                    let da = f.direct_arrays[da_slot];
                    let position, perr = expr(g, f, children[1]);
                    if perr != Error.none { return position, perr; }
                    let index, ierr = scalarLocal(g, f, position, id);
                    if ierr != Error.none { return neverVal(), ierr; }
                    return emitDirectArrayRead(g, f, da, index, id, index_length.present);
                }
            }
            let position, error = expr(g, f, children[1]);
            if error != Error.none { return position, error; }
            let index, error = scalarLocal(g, f, position, id);
            if error != Error.none { return neverVal(), error; }
            return readElement(g, f, container, index, id, m.typeOf(children[0]), true, index_length.present);
        },
        push, push_sized => {
            let is_direct = localRef(m, children[0]) != 0;
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let value, error = expr(g, f, children[1]);
            if error != Error.none { return value, error; }
            return emitStoragePushVal(g, f, container, value, id, is_direct);
        },
        pop_sized => {
            let is_direct = localRef(m, children[0]) != 0;
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let address = local32(g, f);
            lget(g, w(g, container, 0));
            lget(g, w(g, container, 1));
            let element, error = elementOf(g, f, container.ty, id);
            if error != Error.none { return neverVal(), error; }
            let step, error = stride(g, f, element, id);
            if error != Error.none { return neverVal(), error; }
            i32Const(g, step);
            callf(g, g.runtime_().pop);
            lset(g, address);
            recordMutableScoped(g, f, container);
            if is_direct && tagOf(g, container.ty) == wasmty::Tag.array {
                invalidateCheckedOwner(g, f, container);
            } else {
                invalidateCheckedArrayState(f);
            }
            let popped, perr = loadElement(g, f, address, 0, element, id);
            if perr != Error.none { return neverVal(), perr; }
            let pair = g.reserveVals(2);
            g.s.vals[pair.start] = container;
            g.s.vals[pair.start + 1] = popped;
            return packProduct(g, f, id, ty, pair);
        },
        pop => {
            let is_direct = localRef(m, children[0]) != 0;
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            if tagOf(g, container.ty) == wasmty::Tag.packed {
                return emitPackedPopVal(g, f, container, ty, id, is_direct);
            }
            if tagOf(g, container.ty) == wasmty::Tag.seq {
                return emitSeqPopVal(g, f, container, ty, id, is_direct);
            }
            let address = local32(g, f);
            lget(g, w(g, container, 0));
            lget(g, w(g, container, 1));
            let element, error = elementOf(g, f, container.ty, id);
            if error != Error.none { return neverVal(), error; }
            let step, error = stride(g, f, element, id);
            if error != Error.none { return neverVal(), error; }
            i32Const(g, step);
            callf(g, g.runtime_().pop);
            lset(g, address);
            recordMutableScoped(g, f, container);
            if is_direct && tagOf(g, container.ty) == wasmty::Tag.array {
                invalidateCheckedOwner(g, f, container);
            } else {
                invalidateCheckedArrayState(f);
            }
            return loadElement(g, f, address, 0, ty, id);
        },
        truncate => {
            let is_direct = localRef(m, children[0]) != 0;
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let counted, error = expr(g, f, children[1]);
            if error != Error.none { return counted, error; }
            let count, error = scalarLocal(g, f, counted, id);
            if error != Error.none { return neverVal(), error; }
            return emitStorageTruncateVal(g, f, container, count, is_direct), Error.none;
        },
        share => {
            let value, error = expr(g, f, children[0]);
            if error != Error.none { return value, error; }
            var source = m.types.node(m.typeOf(children[0]));
            if source.tag == types::Tag.usage { source = m.types.node(source.a); }
            if source.tag == types::Tag.array && tagOf(g, value.ty) == wasmty::Tag.array {
                let elem = m.types.node(source.a);
                if elem.tag == types::Tag.variable || elem.tag == types::Tag.rigid || elem.tag == types::Tag.bound {
                    let element_ty = g.types.node(value.ty).a;
                    let holds, err = g.contentsHoldMemory(element_ty);
                    if err != Error.none { return neverVal(), err; }
                    if holds { return neverVal(), g.fail(m, id, "@freeze of a generic array requires a flat element without borrows, storage or callables"); }
                }
            }
            if tagOf(g, value.ty) == wasmty::Tag.seq {
                let shdr = local32(g, f);
                lget(g, ensureCheckedGrow(g, f, value));
                loadI32(g, rt::entry_base);
                ltee(g, shdr);
                loadI32(g, SEQ_HDR_EPOCH);
                lget(g, shdr); loadI32(g, SEQ_HDR_FAST_APPEND_EP); op(g, OP_i32_or);
                lget(g, shdr); loadI32(g, SEQ_HDR_FAST_PREPEND_EP); op(g, OP_i32_or);
                let _ = open(g, f, OP_if_);
                if mayFork(g, f) {
                    recordBeforeWrite(g, f, w(g, value, 0), shdr, SEQ_HDR_EPOCH, 4);
                    recordBeforeWrite(g, f, w(g, value, 0), shdr, SEQ_HDR_FAST_APPEND_EP, 8);
                }
                lget(g, shdr); i32Const(g, 0); storeI32(g, SEQ_HDR_EPOCH);
                lget(g, shdr); i32Const(g, 0); storeI32(g, SEQ_HDR_FAST_APPEND_EP);
                lget(g, shdr); i32Const(g, 0); storeI32(g, SEQ_HDR_FAST_PREPEND_EP);
                close(g, f);
            }
            return Val { ty, value.start, value.len }, Error.none;
        },
        zeroize => {
            let is_direct = localRef(m, children[0]) != 0;
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let rt = g.runtime_();
            let entry = local32(g, f);
            let cap = local32(g, f);
            let base = local32(g, f);
            let wipe_bytes = local32(g, f);
            lget(g, w(g, container, 0));
            let has_slot = open(g, f, OP_if_);
            lget(g, w(g, container, 0));
            lget(g, w(g, container, 1));
            callf(g, rt.check);
            ltee(g, entry);
            loadI32(g, rt::entry_capacity);
            ltee(g, cap);
            i32Const(g, rt::mutable_flag);
            op(g, OP_i32_and);
            let is_mut = open(g, f, OP_if_);
            lget(g, cap);
            i32Const(g, rt::capacity_mask);
            op(g, OP_i32_and);
            ltee(g, wipe_bytes);
            let has_bytes = open(g, f, OP_if_);
            lget(g, entry);
            loadI32(g, rt::entry_base);
            ltee(g, base);
            i32Const(g, 0);
            memOp(g, OP_i32_load8_u, 0, 776);
            lget(g, wipe_bytes);
            memoryFillOp(g);
            i32Const(g, 0);
            lget(g, base);
            memOp(g, OP_i32_load8_u, 0, 0);
            memOp(g, OP_i32_store8, 0, 784);
            close(g, f);
            lget(g, entry);
            i32Const(g, 0);
            storeI32(g, rt::entry_length);
            close(g, f);
            close(g, f);
            if is_direct && tagOf(g, container.ty) == wasmty::Tag.array {
                invalidateCheckedOwner(g, f, container);
            } else {
                invalidateCheckedArrayState(f);
            }
            return unitVal(), Error.none;
        },
        copy => {
            let value, error = expr(g, f, children[0]);
            if error != Error.none { return value, error; }
            let moved, done, error = moveCopied(g, f, children[0], value, ty, id);
            if done || error != Error.none { return moved, error; }
            return deepCopyValue(g, f, value, ty, id, 0);
        },
        with_capacity => {
            let cap_val, error = expr(g, f, children[0]);
            if error != Error.none { return cap_val, error; }
            let cap, cerr = scalarLocal(g, f, cap_val, id);
            if cerr != Error.none { return neverVal(), cerr; }
            if tagOf(g, ty) == wasmty::Tag.packed {
                return emitPackedWithCapacity(g, f, ty, cap, true, id);
            }
            if tagOf(g, ty) == wasmty::Tag.seq {
                return emitSeqEmpty(g, f, ty, id);
            }
            let element, eerr = elementOf(g, f, ty, id);
            if eerr != Error.none { return neverVal(), eerr; }
            let step, serr = stride(g, f, element, id);
            if serr != Error.none { return neverVal(), serr; }
            let rt = g.runtime_();
            noteAllocation(f);
            guardAllocationCount(g, f, cap, step);
            let bytes = emitScaledBytes(g, f, cap, step);
            let result, rerr = fresh(g, f, ty, id);
            if rerr != Error.none { return result, rerr; }
            lget(g, bytes);
            let nonzero = open(g, f, OP_if_);
            // Top-level (non-loop, non-inlined) pre-sized arrays and large
            // (> 4 MiB) arrays try exact-size stack backing first and spill
            // transparently onto the heap via rt.open_array if stack is full.
            if f.inline_depth == 0 && f.loop_depth == 0 {
                if f.response_allocation == id && id != 0 {
                    let base = local32(g, f);
                    emitResponseArrayBase(g, bytes, base);
                    lget(g, base);
                    i32Const(g, 0);
                    lget(g, bytes);
                    callf(g, rt.open);
                    lset(g, w(g, result, 1));
                    lset(g, w(g, result, 0));
                } else {
                    lget(g, bytes);
                    i32Const(g, 0);
                    callf(g, rt.open_array);
                    op(g, OP_drop);
                    lset(g, w(g, result, 1));
                    lset(g, w(g, result, 0));
                }
            } else {
                lget(g, bytes);
                i32Const(g, 4194304);
                op(g, OP_i32_gt_u);
                let large_stack = open(g, f, OP_if_);
                lget(g, bytes);
                i32Const(g, 0);
                callf(g, rt.open_array);
                op(g, OP_drop);
                lset(g, w(g, result, 1));
                lset(g, w(g, result, 0));
                popCheckedArraysAt(f, large_stack);
                op(g, OP_else_);
                lget(g, bytes);
                if f.exact_fill {
                    callf(g, rt.open_filled);
                } else {
                    i32Const(g, 0);
                    callf(g, rt.open_heap);
                    op(g, OP_drop);
                    op(g, OP_drop);
                }
                lset(g, w(g, result, 1));
                lset(g, w(g, result, 0));
                close(g, f);
            }
            popCheckedArraysAt(f, nonzero);
            op(g, OP_else_);
            callf(g, rt.create_empty);
            lset(g, w(g, result, 1));
            lset(g, w(g, result, 0));
            close(g, f);
            recordAllocatedOwner(g, f, result);
            return result, Error.none;
        },
        reserve => {
            let is_direct = localRef(m, children[0]) != 0;
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let add_val, aerr = expr(g, f, children[1]);
            if aerr != Error.none { return add_val, aerr; }
            let additional, serr = scalarLocal(g, f, add_val, id);
            if serr != Error.none { return neverVal(), serr; }
            if tagOf(g, container.ty) == wasmty::Tag.packed {
                return emitPackedReserve(g, f, container, additional, id, is_direct);
            }
            if tagOf(g, container.ty) == wasmty::Tag.seq {
                return container, Error.none;
            }
            let element, eerr = elementOf(g, f, container.ty, id);
            if eerr != Error.none { return neverVal(), eerr; }
            let step, sterr = stride(g, f, element, id);
            if sterr != Error.none { return neverVal(), sterr; }
            let cur_len, lerr = lengthOf(g, f, container, id);
            if lerr != Error.none { return neverVal(), lerr; }
            let cur_max = storageLengthUpper(g, f, container, cur_len, step);
            let need_elems = checkedLengthSum(g, f, cur_len, additional, cur_max, peekScalarUpper(f, additional));
            var entry: u32 = 0xffffffff;
            if !mayFork(g, f) && step > 0 && step <= 65536 && tagOf(g, container.ty) == wasmty::Tag.array {
                entry = ensureCheckedGrow(g, f, container);
            }
            reserveArray(g, f, container, entry, cur_len, need_elems, step);
            if is_direct && tagOf(g, container.ty) == wasmty::Tag.array {
                invalidateCheckedOwner(g, f, container, true);
            } else {
                invalidateCheckedArrayState(f, true);
            }
            return container, Error.none;
        },
        extend => {
            let result, handled, err = tryFixedExtend(g, f, children[0], children[1], id, neverVal());
            if handled { return result, err; }
            let is_direct = localRef(m, children[0]) != 0;
            let dst, error = expr(g, f, children[0]);
            if error != Error.none { return dst, error; }
            let src, serr = expr(g, f, children[1]);
            if serr != Error.none { return src, serr; }
            if tagOf(g, dst.ty) == wasmty::Tag.seq || tagOf(g, src.ty) == wasmty::Tag.seq {
                return emitSeqExtend(g, f, dst, src, m.typeOf(children[1]), id, is_direct);
            }
            if tagOf(g, dst.ty) == wasmty::Tag.packed || tagOf(g, src.ty) == wasmty::Tag.packed {
                return emitPackedExtend(g, f, dst, src, m.typeOf(children[1]), id, is_direct);
            }
            let length, err = lengthOf(g, f, src, id);
            if err != Error.none { return neverVal(), err; }
            return emitArrayExtend(g, f, dst, src, m.typeOf(children[1]), id, is_direct, length, false);
        },
        full_view, suffix_view, view => {
            var container = neverVal();
            if wasm::singleShotEnabled() && g.module.has_host_ro {
                let rd, is_rd = tryResolveRodata(g, f, children[0]);
                if is_rd && rd.step > 0 && (rd.addr % rd.step) == 0 {
                    container = makeRodataViewVal(g, f, ty, rd);
                    if operation == ops::Op.full_view {
                        reportAllocNote(g, f, 0, "rodata-view", rd.byte_len, "zero-copy");
                        return container, Error.none;
                    }
                    reportAllocNote(g, f, 0, "rodata-view", rd.byte_len, "zero-copy-slice");
                }
            }
            if container.ty == wasmty::never {
                let value, error = expr(g, f, children[0]);
                if error != Error.none { return value, error; }
                container = value;
            }
            var end: u32 = 0;
            if operation != ops::Op.view {
                let length, error = lengthOf(g, f, container, id);
                if error != Error.none { return neverVal(), error; }
                end = length;
                if operation == ops::Op.full_view {
                    let start = constLocal(g, f, 0);
                    recordConstU32(f, start, 0);
                    return emitStorageViewVal(g, f, container, start, end, ty, id);
                }
            }
            let started, error = expr(g, f, children[1]);
            if error != Error.none { return started, error; }
            let start, error = scalarLocal(g, f, started, id);
            if error != Error.none { return neverVal(), error; }
            if operation == ops::Op.view {
                let ended, error = expr(g, f, children[2]);
                if error != Error.none { return ended, error; }
                let limit, error = scalarLocal(g, f, ended, id);
                if error != Error.none { return neverVal(), error; }
                end = limit;
            }
            return emitStorageViewVal(g, f, container, start, end, ty, id);
        },
        at, link => {
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let position, error = expr(g, f, children[1]);
            if error != Error.none { return position, error; }
            let index, error = scalarLocal(g, f, position, id);
            if error != Error.none { return neverVal(), error; }
            // Check now, so a reference never names a missing element.
            let cvm = viewMemKind(g, f, container);
            if cvm == 1 {
                let elem_c, ec_err = elementOf(g, f, container.ty, id);
                if ec_err != Error.none { return neverVal(), ec_err; }
                let step_c, sc_err = stride(g, f, elem_c, id);
                if sc_err != Error.none { return neverVal(), sc_err; }
                let _ = hostRoViewAddress(g, f, container, index, step_c, id);
            } else if cvm == 2 {
                let elem_c, ec_err = elementOf(g, f, container.ty, id);
                if ec_err != Error.none { return neverVal(), ec_err; }
                let step_c, sc_err = stride(g, f, elem_c, id);
                if sc_err != Error.none { return neverVal(), sc_err; }
                lget(g, w(g, container, 0));
                i32Const(g, host_ro_view_slot);
                op(g, OP_i32_eq);
                let branch = open(g, f, OP_if_);
                let _ = hostRoViewAddress(g, f, container, index, step_c, id);
                popCheckedArraysAt(f, branch);
                op(g, OP_else_);
                let checked, error = elementAddress(g, f, container, index, id, m.typeOf(children[0]));
                if error != Error.none { return neverVal(), error; }
                close(g, f);
            } else {
                let checked, error = elementAddress(g, f, container, index, id, m.typeOf(children[0]));
                if error != Error.none { return neverVal(), error; }
            }
            let result, error = fresh(g, f, ty, id);
            if error != Error.none { return result, error; }
            let copied = copyHandle(g, f, container, result, id);
            if copied != Error.none { return neverVal(), copied; }
            if tagOf(g, container.ty) == wasmty::Tag.view {
                lget(g, w(g, container, 2));
                lget(g, index);
                op(g, OP_i32_add);
            } else { lget(g, index); }
            lset(g, w(g, result, 2));
            return result, Error.none;
        },
        load => {
            let reference_, error = expr(g, f, children[0]);
            if error != Error.none { return reference_, error; }
            let element, error = elementOf(g, f, reference_.ty, id);
            if error != Error.none { return neverVal(), error; }
            let step, error = stride(g, f, element, id);
            if error != Error.none { return neverVal(), error; }
            if g.module.has_host_ro {
                let out_val, oerr = fresh(g, f, element, id);
                if oerr != Error.none { return neverVal(), oerr; }
                lget(g, w(g, reference_, 0));
                i32Const(g, host_ro_view_slot);
                op(g, OP_i32_eq);
                let branch = open(g, f, OP_if_);
                let ro_addr = emitScaledBytes(g, f, w(g, reference_, 2), step);
                let ro_val, rerr = loadElement(g, f, ro_addr, 0, element, id, 1);
                if rerr != Error.none { return neverVal(), rerr; }
                let c1 = copy(g, f, ro_val, out_val, id);
                if c1 != Error.none { return neverVal(), c1; }
                popCheckedArraysAt(f, branch);
                op(g, OP_else_);
                let address = local32(g, f);
                lget(g, w(g, reference_, 0));
                lget(g, w(g, reference_, 1));
                lget(g, w(g, reference_, 2));
                i32Const(g, step);
                callf(g, g.runtime_().address);
                lset(g, address);
                let g_val, gerr = loadElement(g, f, address, 0, element, id, 0);
                if gerr != Error.none { return neverVal(), gerr; }
                let c2 = copy(g, f, g_val, out_val, id);
                if c2 != Error.none { return neverVal(), c2; }
                close(g, f);
                return out_val, Error.none;
            }
            let address = local32(g, f);
            lget(g, w(g, reference_, 0));
            lget(g, w(g, reference_, 1));
            lget(g, w(g, reference_, 2));
            i32Const(g, step);
            callf(g, g.runtime_().address);
            lset(g, address);
            return readElementAt(g, f, address, 0, element, id);
        },
        ref => {
            let value, error = expr(g, f, children[0]);
            if error != Error.none { return value, error; }
            if value.ty == wasmty::never { return neverVal(), Error.none; }
            let element, error = elementOf(g, f, ty, id);
            if error != Error.none { return neverVal(), error; }
            let step, error = stride(g, f, element, id);
            if error != Error.none { return neverVal(), error; }
            let rt = g.runtime_();
            noteAllocation(f);
            let base = local32(g, f);
            i32Const(g, step);
            callf(g, rt.stack);
            lset(g, base);
            lget(g, base);
            i32Const(g, 1);
            i32Const(g, step);
            callf(g, rt.open);
            let result, error = fresh(g, f, ty, id);
            if error != Error.none { return result, error; }
            lset(g, w(g, result, 1));
            lset(g, w(g, result, 0));
            i32Const(g, 0);
            lset(g, w(g, result, 2));
            let noted = noteStoreToSlot(g, f, w(g, result, 0), value);
            if noted != Error.none { return neverVal(), noted; }
            let written = writeElement(g, f, base, 0, value, id);
            if written != Error.none { return neverVal(), written; }
            return result, Error.none;
        },
        push_front => {
            let is_direct = localRef(m, children[0]) != 0;
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let value, error = expr(g, f, children[1]);
            if error != Error.none { return value, error; }
            return emitSeqPushFrontVal(g, f, container, value, id, is_direct);
        },
        pop_front => {
            let is_direct = localRef(m, children[0]) != 0;
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            return emitSeqPopFrontVal(g, f, container, ty, id, is_direct);
        },
        insert => {
            let is_direct = localRef(m, children[0]) != 0;
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let pos, perr = expr(g, f, children[1]);
            if perr != Error.none { return pos, perr; }
            let index, ierr = scalarLocal(g, f, pos, id);
            if ierr != Error.none { return neverVal(), ierr; }
            let value, verr = expr(g, f, children[2]);
            if verr != Error.none { return value, verr; }
            return emitSeqInsertVal(g, f, container, index, value, id, is_direct);
        },
        remove => {
            let is_direct = localRef(m, children[0]) != 0;
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let pos, perr = expr(g, f, children[1]);
            if perr != Error.none { return pos, perr; }
            let index, ierr = scalarLocal(g, f, pos, id);
            if ierr != Error.none { return neverVal(), ierr; }
            return emitSeqRemoveVal(g, f, container, index, ty, id, is_direct);
        },
        reverse => {
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            return emitSeqReverseVal(g, f, container, ty, id);
        },
        split => {
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let pos, perr = expr(g, f, children[1]);
            if perr != Error.none { return pos, perr; }
            let index, ierr = scalarLocal(g, f, pos, id);
            if ierr != Error.none { return neverVal(), ierr; }
            return emitSeqSplitVal(g, f, container, index, ty, id);
        },
        concat => {
            let left, lerr = expr(g, f, children[0]);
            if lerr != Error.none { return left, lerr; }
            let right, rerr = expr(g, f, children[1]);
            if rerr != Error.none { return right, rerr; }
            if tagOf(g, left.ty) == wasmty::Tag.array {
                let element, eerr = elementOf(g, f, ty, id);
                if eerr != Error.none { return neverVal(), eerr; }
                let parts = g.reserveVals(2);
                g.s.vals[parts.start] = left;
                g.s.vals[parts.start + 1] = right;
                return joined(g, f, ty, element, parts, true, id);
            }
            return emitSeqConcatVal(g, f, left, right, ty, id);
        },
        slice => {
            let container, start_i, end_i, error = seqSliceInputs(g, f, id, children[0], children[1], children[2]);
            if error != Error.none { return neverVal(), error; }
            return emitSeqSliceVal(g, f, container, start_i, end_i, ty, id);
        },
        repeat => {
            let cnt_val, cerr = expr(g, f, children[0]);
            if cerr != Error.none { return cnt_val, cerr; }
            let count, cierr = scalarLocal(g, f, cnt_val, id);
            if cierr != Error.none { return neverVal(), cierr; }
            let val, verr = expr(g, f, children[1]);
            if verr != Error.none { return val, verr; }
            return emitSeqRepeatVal(g, f, count, val, ty, id);
        },
        ramp => {
            let s_val, serr = expr(g, f, children[0]);
            if serr != Error.none { return s_val, serr; }
            let start_v, sierr = scalarLocal(g, f, s_val, id);
            if sierr != Error.none { return neverVal(), sierr; }
            let st_val, sterr = expr(g, f, children[1]);
            if sterr != Error.none { return st_val, sterr; }
            let step_v, stierr = scalarLocal(g, f, st_val, id);
            if stierr != Error.none { return neverVal(), stierr; }
            let c_val, cerr = expr(g, f, children[2]);
            if cerr != Error.none { return c_val, cerr; }
            let count_v, cierr = scalarLocal(g, f, c_val, id);
            if cierr != Error.none { return neverVal(), cierr; }
            return emitSeqRampVal(g, f, start_v, step_v, count_v, ty, id);
        },
        from_frozen => {
            let arr, aerr = expr(g, f, children[0]);
            if aerr != Error.none { return arr, aerr; }
            return emitSeqFromFrozenVal(g, f, arr, ty, id);
        },
        swap => {
            let owner_core_ty = m.typeOf(children[0]);
            let owner_length = collectionProofLength(m, owner_core_ty);
            let ilen = storage::indexLength(m.types, m.typeOf(children[1]));
            let jlen = storage::indexLength(m.types, m.typeOf(children[2]));
            if (ilen.present && !sameSizedLength(m, owner_length, ilen.value)) ||
               (jlen.present && !sameSizedLength(m, owner_length, jlen.value)) {
                return neverVal(), g.fail(m, id, "Index requires the same fixed length");
            }
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let pos_i, ierr = expr(g, f, children[1]);
            if ierr != Error.none { return pos_i, ierr; }
            let idx_i, iserr = scalarLocal(g, f, pos_i, id);
            if iserr != Error.none { return neverVal(), iserr; }
            let pos_j, jerr = expr(g, f, children[2]);
            if jerr != Error.none { return pos_j, jerr; }
            let idx_j, jserr = scalarLocal(g, f, pos_j, id);
            if jserr != Error.none { return neverVal(), jserr; }
            checkMutableForAddress(g, f, container);
            let element, eerr = elementOf(g, f, container.ty, id);
            if eerr != Error.none { return neverVal(), eerr; }
            let proven_all = isProvenAccess(f, id);
            let addr_i, aierr = elementAddress(g, f, container, idx_i, id, owner_core_ty, false, proven_all || ilen.present);
            if aierr != Error.none { return neverVal(), aierr; }
            let addr_j, ajerr = elementAddress(g, f, container, idx_j, id, owner_core_ty, false, proven_all || jlen.present);
            if ajerr != Error.none { return neverVal(), ajerr; }
            if mayFork(g, f) {
                let fb, berr = flatBytes(g, f, element, id);
                if berr != Error.none { return neverVal(), berr; }
                recordBeforeWrite(g, f, w(g, container, 0), addr_i, 0, fb);
                recordBeforeWrite(g, f, w(g, container, 0), addr_j, 0, fb);
            }
            let val_i, vierr = loadElement(g, f, addr_i, 0, element, id, 0);
            if vierr != Error.none { return neverVal(), vierr; }
            let val_j, vjerr = loadElement(g, f, addr_j, 0, element, id, 0);
            if vjerr != Error.none { return neverVal(), vjerr; }
            let w1 = writeElement(g, f, addr_i, 0, val_j, id);
            if w1 != Error.none { return neverVal(), w1; }
            let w2 = writeElement(g, f, addr_j, 0, val_i, id);
            if w2 != Error.none { return neverVal(), w2; }
            if f.checked_elems_len != 0 {
                let mslot = w(g, container, 0);
                let mgen = w(g, container, 1);
                var eout: i64 = 0;
                for ei in 0..f.checked_elems_len {
                    let ee = f.checked_elems[ei];
                    if !(ee.slot == mslot && ee.generation == mgen) {
                        f.checked_elems[eout] = ee;
                        eout += 1;
                    }
                }
                f.checked_elems_len = eout;
            }
            return container, Error.none;
        },
        replace_at => {
            let owner_core_ty = m.typeOf(children[0]);
            let owner_length = collectionProofLength(m, owner_core_ty);
            let ilen = storage::indexLength(m.types, m.typeOf(children[1]));
            if ilen.present && !sameSizedLength(m, owner_length, ilen.value) {
                return neverVal(), g.fail(m, id, "Index requires the same fixed length");
            }
            let container, error = expr(g, f, children[0]);
            if error != Error.none { return container, error; }
            let pos_i, ierr = expr(g, f, children[1]);
            if ierr != Error.none { return pos_i, ierr; }
            let idx_i, iserr = scalarLocal(g, f, pos_i, id);
            if iserr != Error.none { return neverVal(), iserr; }
            let replacement, verr = expr(g, f, children[2]);
            if verr != Error.none { return replacement, verr; }
            checkMutableForAddress(g, f, container);
            let noted = noteStoreToSlot(g, f, w(g, container, 0), replacement);
            if noted != Error.none { return neverVal(), noted; }
            let element, eerr = elementOf(g, f, container.ty, id);
            if eerr != Error.none { return neverVal(), eerr; }
            let addr, aerr = elementAddress(g, f, container, idx_i, id, owner_core_ty, false, isProvenAccess(f, id) || ilen.present);
            if aerr != Error.none { return neverVal(), aerr; }
            if mayFork(g, f) {
                let fb, berr = flatBytes(g, f, element, id);
                if berr != Error.none { return neverVal(), berr; }
                recordBeforeWrite(g, f, w(g, container, 0), addr, 0, fb);
            }
            let old_val, oerr = loadElement(g, f, addr, 0, element, id, 0);
            if oerr != Error.none { return neverVal(), oerr; }
            let written = writeElement(g, f, addr, 0, replacement, id);
            if written != Error.none { return neverVal(), written; }
            if f.checked_elems_len != 0 {
                let mslot = w(g, container, 0);
                let mgen = w(g, container, 1);
                var eout: i64 = 0;
                for ei in 0..f.checked_elems_len {
                    let ee = f.checked_elems[ei];
                    if !(ee.slot == mslot && ee.generation == mgen) {
                        f.checked_elems[eout] = ee;
                        eout += 1;
                    }
                }
                f.checked_elems_len = eout;
            }
            let pair = g.reserveVals(2);
            g.s.vals[pair.start] = container;
            g.s.vals[pair.start + 1] = old_val;
            return packProduct(g, f, id, ty, pair);
        },
        _ => { abort("storage operation without a direct lowering"); },
    }
}

recursive fn containsStorage(g: Generator&, ty: Ty, loans: bool, visited: Ty[>..<]&) -> bool {
    let n = g.types.node(ty);
    match n.tag {
        array, packed, seq => {
            if !loans { return true; }
            return containsStorage(g, n.a, loans, visited);
        },
        function, provider, state_provider, ref, view, link, cell => { return loans; },
        tuple => {
            for at in 0..(n.b as i64) { if containsStorage(g, g.types.words[n.a + at], loans, visited) { return true; } }
            return false;
        },
        record => {
            for index in 0..(n.b as i64) { if containsStorage(g, g.types.recordField(ty, index).ty, loans, visited) { return true; } }
            return false;
        },
        nominal => {
            for v in visited { if v == ty { return false; } }
            if visited.len >= 4096 { return true; }
            visited.push(ty);
            let cases, error = g.types.variants(ty);
            if error != Error.none { return false; }
            for at in 0..(cases.len as i64) {
                let payload = g.types.variant_payloads[cases.payloads + at];
                if containsStorage(g, payload, loans, visited) { return true; }
            }
            return false;
        },
        _ => { return false; },
    }
}
fn holdsContainer(g: Generator&, ty: Ty, depth: i64) -> bool {
    var visited: Ty[>..<] = [];
    return containsStorage(g, ty, false, visited);
}

fn holdsBorrow(g: Generator&, ty: Ty) -> bool {
    var visited: Ty[>..<] = [];
    return containsStorage(g, ty, true, visited);
}

// Emit a memoized recursive Wasm helper `deep_copy_nom(old_ptr: i32) -> new_ptr: i32`
// for recursive nominal types so deep copying arbitrary-depth recursive ADTs never
// truncates at a compile-time recursion cutoff or blows up code size. For values
// out of a worker, inner arrays have one as well.
recursive fn ensureDeepCopyNomHelper(g: Generator&, unit: u32, ty: Ty) -> u32, Error {
    let key = emit::key64(ty, if g.s.copies_from_worker { 2 } else { 1 });
    let existing, found = g.s.deep_copy_helpers.get(key);
    if found { return existing, Error.none; }
    if g.s.parallel_readonly { g.s.parallel_aborted = true; return 0, Error.unsupported; }
    let is_array = tagOf(g, ty) == wasmty::Tag.array;
    let signature = if is_array { g.module.signature([VT_i32, VT_i32], [VT_i32, VT_i32]) } else { g.module.signature([VT_i32], [VT_i32]) };
    let fn_id = g.module.addFunction(signature);
    g.s.deep_copy_helpers.put(key, fn_id);
    emit::recordParentAux(if g.s.copies_from_worker { 4 } else { 2 }, ty, fn_id);
    let s .= g.s;
    let code_mark = s.code.len;
    let sites_mark = reloc::mark();
    let locals_mark = s.locals.len;
    let labels_mark = s.labels.len;
    let handles_mark = s.handles.len;
    let handle_cells_mark = s.handle_cells_len;
    var nf = newFn(g, unit, 0);
    let old_ptr = local(g, nf, VT_i32);
    nf.parameter_words = 1;
    if is_array {
        let _ = local32(g, nf);
        nf.parameter_words = 2;
    } else {
        lget(g, old_ptr);
        op(g, OP_i32_eqz);
        let z_if = open(g, nf, OP_if_);
        i32Const(g, 0);
        op(g, OP_return_);
        close(g, nf);
    }
    let old_val = if is_array { valOf2(g, ty, old_ptr, old_ptr + 1) } else { valOf1(g, ty, old_ptr) };
    // The caller has looked whether a frozen array stays shared.
    if is_array { g.s.copies_frozen = g.types.arrayFrozen(ty); }
    let copied, cerr = if is_array { deepCopyValue(g, nf, old_val, ty, 0, 0) } else { deepCopyNominalInline(g, nf, old_val, ty, 0, 0) };
    if cerr != Error.none {
        reloc::rewind(sites_mark);
        s.code.resize(code_mark); s.locals.resize(locals_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
        return 0, cerr;
    }
    lget(g, w(g, copied, 0));
    if is_array { lget(g, w(g, copied, 1)); }
    op(g, OP_end);
    finishWith(g, fn_id, nf, false, 0, 0, 0);
    reloc::rewind(sites_mark);
    s.code.resize(code_mark);
    s.locals.resize(locals_mark);
    s.labels.resize(labels_mark);
    s.handles.resize(handles_mark);
    s.handle_cells_len = handle_cells_mark;
    return fn_id, Error.none;
}

recursive fn deepCopyNominalInline(g: Generator&, f: Fn&, value: Val, ty: Ty, id: u32, depth: i64) -> Val, Error {
    let is_pk, _, pk_err = g.types.packedBitfieldCarrier(ty);
    if pk_err == Error.none && is_pk { return value, Error.none; }
    let cases, error = g.types.variants(ty);
    if error != Error.none { return neverVal(), g.typeFailure(g.units[f.unit - 1], id); }
    if cases.len == 1 {
        let vtag = g.types.variant_tags[cases.tags];
        let payload_ty = g.types.variant_payloads[cases.payloads];
        let unwrapped, error = unwrapVariant(g, f, value, vtag, id);
        if error != Error.none { return neverVal(), error; }
        let copied, error = deepCopyValue(g, f, unwrapped, payload_ty, id, depth + 1);
        if error != Error.none { return neverVal(), error; }
        return wrapVariant(g, f, ty, vtag, copied, id);
    }
    let result, error = fresh(g, f, ty, id);
    if error != Error.none { return result, error; }
    let vtag_local = local32(g, f);
    let terr = emitValueTag(g, f, value, id);
    if terr != Error.none { return neverVal(), terr; }
    lset(g, vtag_local);
    let exit = open(g, f, OP_block);
    for pos in 0..(cases.len as i64) {
        let vtag = g.types.variant_tags[cases.tags + pos];
        let payload_ty = g.types.variant_payloads[cases.payloads + pos];
        let is_final = pos == (cases.len as i64) - 1;
        var next: u32 = 0;
        if !is_final {
            next = open(g, f, OP_block);
            lget(g, vtag_local);
            i32Const(g, vtag);
            op(g, OP_i32_ne);
            br(g, f, OP_br_if, next);
        }
        let unwrapped, error = unwrapVariant(g, f, value, vtag, id);
        if error != Error.none { return neverVal(), error; }
        let copied, error = deepCopyValue(g, f, unwrapped, payload_ty, id, depth + 1);
        if error != Error.none { return neverVal(), error; }
        let wrapped, error = wrapVariant(g, f, ty, vtag, copied, id);
        if error != Error.none { return neverVal(), error; }
        let stored = copy(g, f, wrapped, result, id);
        if stored != Error.none { return neverVal(), stored; }
        if !is_final {
            br(g, f, OP_br, exit);
            close(g, f);
        }
    }
    close(g, f);
    return result, Error.none;
}

// Copying a plain array that nothing else holds, at the last read of its name,
// hands the array over. Storage that is not writable, such as a constant,
// still needs the copy.
fn moveCopied(g: Generator&, f: Fn&, source: u32, value: Val, ty: Ty, id: u32) -> Val, bool, Error {
    if mayFork(g, f) || !g.types.sameImplType(value.ty, ty) || value.len != 2 || tagOf(g, ty) != wasmty::Tag.array || isShadowVal(g, value) {
        return neverVal(), false, Error.none;
    }
    if (g.types.node(value.ty).b & 2) != 0 && (g.types.node(ty).b & 2) == 0 {
        return neverVal(), false, Error.none;
    }
    let holds, error = g.contentsHoldMemory(g.types.node(ty).a);
    if error != Error.none { return neverVal(), false, error; }
    if holds { return neverVal(), false, Error.none; }
    let binding = localRef(g.units[f.unit - 1], source);
    if binding == 0 || !isUniqueOwned(g, f, binding) || bindingCaptured(g, f, binding) || !lastOwnedRead(g, f, binding, source) {
        return neverVal(), false, Error.none;
    }
    let _, is_cell = withCellType(g, f, binding);
    if is_cell { return neverVal(), false, Error.none; }
    if knownMutable(g, f, value) { return Val { ty, value.start, value.len }, true, Error.none; }
    let result, error = fresh(g, f, ty, id);
    if error != Error.none { return neverVal(), false, error; }
    lget(g, ensureCheckedGrow(g, f, value));
    loadI32(g, rt::entry_capacity);
    i32Const(g, 0);
    op(g, OP_i32_lt_s);
    let writable = open(g, f, OP_if_);
    let kept = copy(g, f, value, result, id);
    if kept != Error.none { return neverVal(), false, kept; }
    popCheckedArraysAt(f, writable);
    op(g, OP_else_);
    let copied, error = deepCopyValue(g, f, value, ty, id, 0);
    if error != Error.none { return neverVal(), false, error; }
    let stored = copy(g, f, copied, result, id);
    if stored != Error.none { return neverVal(), false, stored; }
    popCheckedArraysAt(f, writable);
    close(g, f);
    recordAllocatedOwner(g, f, result);
    return result, true, Error.none;
}
// Whether a deep copy has something to copy in a value. What a worker made has to be copied whole: the blocks of a
// recursive type are in its memory too.
fn isCopiedDeep(g: Generator&, ty: Ty) -> bool {
    if !g.s.copies_from_worker { return holdsContainer(g, ty, 0); }
    let holds, error = g.contentsHoldMemory(ty);
    return error != Error.none || holds;
}
// A frozen array that a worker made goes with the memory of the worker. An older one, or a constant, stays shared.
recursive fn copyFrozenOfWorker(g: Generator&, f: Fn&, value: Val, ty: Ty, id: u32, depth: i64) -> Val, Error {
    let result, error = fresh(g, f, ty, id);
    if error != Error.none { return result, error; }
    let first = local32(g, f);
    i32Const(g, 0);
    loadI32(g, rt::par_slots);
    lset(g, first);
    lget(g, w(g, value, 0));
    lget(g, first);
    op(g, OP_i32_sub);
    i32Const(g, g.runtime_().layout.persistent_split);
    lget(g, first);
    op(g, OP_i32_sub);
    op(g, OP_i32_lt_u);
    let made = open(g, f, OP_if_);
    g.s.copies_frozen = true;
    let copied, error = deepCopyValue(g, f, value, ty, id, depth);
    g.s.copies_frozen = false;
    if error != Error.none { return neverVal(), error; }
    let stored = copy(g, f, copied, result, id);
    if stored != Error.none { return neverVal(), stored; }
    popCheckedArraysAt(f, made);
    op(g, OP_else_);
    let kept = copy(g, f, value, result, id);
    if kept != Error.none { return neverVal(), kept; }
    popCheckedArraysAt(f, made);
    close(g, f);
    return result, Error.none;
}
recursive fn deepCopyValue(g: Generator&, f: Fn&, value: Val, ty: Ty, id: u32, depth: i64) -> Val, Error {
    if value.ty == wasmty::never { return Val { ty, value.start, value.len }, Error.none; }
    if depth > 256 { return neverVal(), g.fail(g.units[f.unit - 1], id, "deep copy type nesting exceeds 256"); }
    let tag = tagOf(g, ty);
    // Nothing can write to a frozen array, so the copied slot names the same one.
    if tag == wasmty::Tag.array && g.types.arrayFrozen(ty) && g.s.copies_from_worker && !g.s.copies_frozen {
        return copyFrozenOfWorker(g, f, value, ty, id, depth);
    }
    if depth > 0 && tag == wasmty::Tag.array && g.types.arrayFrozen(ty) && !g.s.copies_frozen { return Val { ty, value.start, value.len }, Error.none; }
    if tag == wasmty::Tag.packed {
        return emitPackedDeepCopy(g, f, value, ty, id, depth);
    }
    if tag == wasmty::Tag.seq {
        let elem_ty, error = elementOf(g, f, ty, id);
        if error != Error.none { return neverVal(), error; }
        // Header CoW isolates sequence edits. An immutable array element
        // has no writable payload to detach, including through Seq.copy.
        if g.types.arrayFrozen(elem_ty) || !holdsContainer(g, elem_ty, 0) {
            return emitSeqCopyVal(g, f, value, ty, id);
        }
        let length, lerr = lengthOf(g, f, value, id);
        if lerr != Error.none { return neverVal(), lerr; }
        let out_h, oerr = emitSeqEmpty(g, f, ty, id);
        if oerr != Error.none { return out_h, oerr; }
        let idx = constLocal(g, f, 0);
        let exit = open(g, f, OP_block);
        let top = open(g, f, OP_loop);
        lget(g, idx); lget(g, length); op(g, OP_i32_ge_u); br(g, f, OP_br_if, exit);
        let ev, rerr = emitSeqReadVal(g, f, value, idx, id);
        if rerr != Error.none { return neverVal(), rerr; }
        let cp, cerr = deepCopyValue(g, f, ev, elem_ty, id, depth + 1);
        if cerr != Error.none { return neverVal(), cerr; }
        let _, perr = emitSeqPushVal(g, f, out_h, cp, id, true);
        if perr != Error.none { return neverVal(), perr; }
        lget(g, idx); i32Const(g, 1); op(g, OP_i32_add); lset(g, idx);
        br(g, f, OP_br, top);
        close(g, f); close(g, f);
        return out_h, Error.none;
    }
    if tag == wasmty::Tag.array {
        let elem_ty, error = elementOf(g, f, ty, id);
        if error != Error.none { return neverVal(), error; }
        g.s.copies_frozen = false;
        if !isCopiedDeep(g, elem_ty) {
            return copyContainer(g, f, value, ty, id);
        }
        // A type can contain itself through an array, so that inner arrays have a function of their own.
        if g.s.copies_from_worker && depth > 0 {
            let copier, error = ensureDeepCopyNomHelper(g, f.unit, ty);
            if error != Error.none { return neverVal(), error; }
            lget(g, w(g, value, 0));
            lget(g, w(g, value, 1));
            callf(g, copier);
            noteAllocation(f);
            return pop(g, f, ty, id);
        }
        let length, error = lengthOf(g, f, value, id);
        if error != Error.none { return neverVal(), error; }
        let handle, dst_base, error = createUninit(g, f, ty, length, id);
        if error != Error.none { return handle, error; }
        let step, error = stride(g, f, elem_ty, id);
        if error != Error.none { return neverVal(), error; }
        let src_base, _ = ensureCheckedArray(g, f, value);
        let idx = constLocal(g, f, 0);
        let exit = open(g, f, OP_block);
        let top = open(g, f, OP_loop);
        lget(g, idx);
        lget(g, length);
        op(g, OP_i32_ge_u);
        br(g, f, OP_br_if, exit);
        let src_addr = emitOffsetAddress(g, f, src_base, idx, step);
        let elem_val, error = loadElement(g, f, src_addr, 0, elem_ty, id);
        if error != Error.none { return neverVal(), error; }
        let copied_elem, error = deepCopyValue(g, f, elem_val, elem_ty, id, depth + 1);
        if error != Error.none { return neverVal(), error; }
        let dst_addr = emitOffsetAddress(g, f, dst_base, idx, step);
        let noted = noteStoreToSlot(g, f, w(g, handle, 0), copied_elem);
        if noted != Error.none { return neverVal(), noted; }
        let written = writeElement(g, f, dst_addr, 0, copied_elem, id);
        if written != Error.none { return neverVal(), written; }
        lget(g, idx);
        i32Const(g, 1);
        op(g, OP_i32_add);
        lset(g, idx);
        br(g, f, OP_br, top);
        close(g, f);
        close(g, f);
        return handle, Error.none;
    }
    if !isCopiedDeep(g, ty) { return Val { ty, value.start, value.len }, Error.none; }
    if tag == wasmty::Tag.record {
        let count = g.types.node(ty).b as i64;
        let boxed, error = isBoxed(g, f, ty, id);
        if error != Error.none { return neverVal(), error; }
        var memory_block: u32 = 0;
        if boxed {
            let made, error = newBlock(g, f, ty, id);
            if error != Error.none { return neverVal(), error; }
            memory_block = made;
        }
        let s .= g.s;
        let mark = s.scratch.len;
        for index in 0..count {
            let field_ty = g.types.recordField(ty, index).ty;
            let field, error = recordField(g, f, value, index, id);
            if error != Error.none { s.scratch.resize(mark); return neverVal(), error; }
            let copied, error = deepCopyValue(g, f, field, field_ty, id, depth + 1);
            if error != Error.none { s.scratch.resize(mark); return neverVal(), error; }
            if boxed {
                let offset, error = fieldOffset(g, f, ty, index, id);
                if error != Error.none { s.scratch.resize(mark); return neverVal(), error; }
                let written = writeFlat(g, f, memory_block, offset, copied, id);
                if written != Error.none { s.scratch.resize(mark); return neverVal(), written; }
            } else {
                for at in 0..(copied.len as i64) { s.scratch.push(g.s.words[copied.start + at]); }
            }
        }
        if boxed { s.scratch.resize(mark); return valOf1(g, ty, memory_block), Error.none; }
        let start = g.s.words.len as u32;
        let words_count = (s.scratch.len - mark) as u32;
        for at in mark..s.scratch.len { let word = s.scratch[at]; g.s.words.push(word); }
        s.scratch.resize(mark);
        return Val { ty, start, words_count }, Error.none;
    }
    if tag == wasmty::Tag.tuple {
        let n = g.types.node(ty);
        let boxed, error = isBoxed(g, f, ty, id);
        if error != Error.none { return neverVal(), error; }
        var memory_block: u32 = 0;
        if boxed {
            let made, error = newBlock(g, f, ty, id);
            if error != Error.none { return neverVal(), error; }
            memory_block = made;
        }
        let s .= g.s;
        let mark = s.scratch.len;
        for index in 0..(n.b as i64) {
            let item_ty = g.types.words[n.a + index];
            let item, error = tupleItem(g, f, value, index, id);
            if error != Error.none { s.scratch.resize(mark); return neverVal(), error; }
            let copied, error = deepCopyValue(g, f, item, item_ty, id, depth + 1);
            if error != Error.none { s.scratch.resize(mark); return neverVal(), error; }
            if boxed {
                let offset, error = itemOffset(g, f, ty, index, id);
                if error != Error.none { s.scratch.resize(mark); return neverVal(), error; }
                let written = writeFlat(g, f, memory_block, offset, copied, id);
                if written != Error.none { s.scratch.resize(mark); return neverVal(), written; }
            } else {
                for at in 0..(copied.len as i64) { s.scratch.push(g.s.words[copied.start + at]); }
            }
        }
        if boxed { s.scratch.resize(mark); return valOf1(g, ty, memory_block), Error.none; }
        let start = g.s.words.len as u32;
        let words_count = (s.scratch.len - mark) as u32;
        for at in mark..s.scratch.len { let word = s.scratch[at]; g.s.words.push(word); }
        s.scratch.resize(mark);
        return Val { ty, start, words_count }, Error.none;
    }
    if tag == wasmty::Tag.nominal {
        let is_rec, rerr = g.types.isRecursive(ty);
        if rerr != Error.none { return neverVal(), g.typeFailure(g.units[f.unit - 1], id); }
        if is_rec {
            let fn_id, herr = ensureDeepCopyNomHelper(g, f.unit, ty);
            if herr != Error.none { return neverVal(), herr; }
            lget(g, w(g, value, 0));
            callf(g, fn_id);
            f.allocates = true;
            f.allocations += 1;
            return pop(g, f, ty, id);
        }
        return deepCopyNominalInline(g, f, value, ty, id, depth);
    }
    return Val { ty, value.start, value.len }, Error.none;
}
