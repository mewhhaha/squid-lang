// Instance bodies, exported entries and the host boundary of the direct
// backend's function emitter (function entry and ABI emission).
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
namespace err = squid_error;
namespace iface = squid_reuse_principal_interface;
namespace intmap = squid_support_intmap;
import .function;

// A body that begins at the top of the generator's stacks.
// Whether code emitted into `f` has to cope with an open fork journal.
inline fn mayFork(g: Generator&, f: const Fn&) -> bool { return g.runtime_().has_fork && f.may_fork; }
// Drops the fork handling from an instance that no fork can affect.
fn isBodyForkFree(g: const Generator&, unit: u32, binding: u32) -> bool {
    return squid_direct_map::contains(g.s.fork_free, squid_direct_fork_reach::key(unit, binding));
}
fn scopeFork(g: const Generator&, f: Fn&, key: const InstanceKey&) {
    if key.kind == emit::InstanceKind.named { f.may_fork = !isBodyForkFree(g, key.unit, key.id); }
    else if key.kind == emit::InstanceKind.lambda { f.may_fork = !squid_direct_map::contains(g.s.fork_free, squid_direct_fork_reach::closureKey(key.unit, key.id)); }
}

// `Fn {..}` clears its fact tables one temporary at a time. A copy is far cheaper.
var blank_fn: Fn[>..] = [];

fn unitFn(unit: u32) -> Fn {
    if blank_fn.len == 0 { blank_fn.push(Fn { unit: 0, .. }); }
    var f = blank_fn[0];
    f.unit = unit;
    return f;
}

fn newFn(g: Generator&, unit: u32, instance_id: u32) -> Fn {
    g.s.serial += 1;
    var f = unitFn(unit);
    f.sites_base = reloc::mark();
    f.instance_id = instance_id;
    f.serial = g.s.serial;
    f.handles_base = g.s.handles.len;
    f.handle_cells_base = g.s.handle_cells_len;
    f.code_base = g.s.code.len;
    f.locals_base = g.s.locals.len;
    f.shadows_base = g.s.v128_shadows.len;
    f.labels_base = g.s.labels.len;
    f.physical_labels_base = g.s.labels.len;
    return f;
}

// ----- host boundary -----------------------------------------------------

fn packetElemStep(tag: wasmty::Tag) -> u32 {
    match tag {
        u8_, i8_ => { return 1; },
        u16_, i16_ => { return 2; },
        u64_, i64_, f64_ => { return 8; },
        _ => { return 4; },
    }
}
// Reads and validates a host packet's element count against `transport_top` for
// `elem_step` bytes per element (1, 4, or 8). Uses `rt.packet_length` for 4B.
fn emitPacketLength(g: Generator&, f: Fn&, packet: u32, elem_step: u32) -> u32 {
    let rt = g.runtime_();
    let length = local32(g, f);
    if elem_step == 4 {
        lget(g, packet);
        callf(g, rt.packet_length);
        lset(g, length);
        return length;
    }
    gget(g, rt.transport_cap);
    op(g, OP_i32_eqz);
    trap(g, f);
    let end = local32(g, f);
    gget(g, rt.transport_top);
    lset(g, end);
    lget(g, end);
    i32Const(g, 4);
    op(g, OP_i32_lt_u);
    lget(g, packet);
    gget(g, rt.transport_base);
    op(g, OP_i32_lt_u);
    op(g, OP_i32_or);
    lget(g, packet);
    i32Const(g, 3);
    op(g, OP_i32_and);
    op(g, OP_i32_or);
    lget(g, packet);
    lget(g, end);
    i32Const(g, 4);
    op(g, OP_i32_sub);
    op(g, OP_i32_gt_u);
    op(g, OP_i32_or);
    trap(g, f);
    lget(g, packet);
    loadI32(g);
    ltee(g, length);
    lget(g, end);
    lget(g, packet);
    op(g, OP_i32_sub);
    i32Const(g, 4);
    op(g, OP_i32_sub);
    if elem_step == 8 {
        i32Const(g, 3);
        op(g, OP_i32_shr_u);
    } else if elem_step == 2 {
        i32Const(g, 1);
        op(g, OP_i32_shr_u);
    }
    op(g, OP_i32_gt_u);
    trap(g, f);
    return length;
}
// A fresh fixed array from the host packet at `packet` (a local). When
// `zero_copy` is true (pure non-callback entry parameter), open the transport
// slice in place; `toPacket` copies with overlap-safe `memory.copy` and skips
// zeroing so returning or aliasing the input remains sound.
fn fromPacket(g: Generator&, f: Fn&, ty: Ty, packet: u32, zero_copy: bool = false) -> Val, Error {
    let rt = g.runtime_();
    let elem_ty = g.types.node(ty).a;
    let elem_tag = tagOf(g, elem_ty);
    let is_bool_arr = elem_tag == wasmty::Tag.boolean;
    let elem_step = packetElemStep(elem_tag);
    let single_shot = wasm::singleShotEnabled();
    var length: u32 = 0;
    if zero_copy && single_shot {
        length = local32(g, f);
        lget(g, packet);
        loadI32(g);
        lset(g, length);
    } else {
        length = emitPacketLength(g, f, packet, elem_step);
    }
    let array_ty, error = g.types.intern(wasmty::Tag.array, [elem_ty]);
    if error != Error.none { return neverVal(), error; }
    if is_bool_arr {
        let handle, base, error = createUninit(g, f, array_ty, length, 0);
        if error != Error.none { return neverVal(), error; }
        let idx = constLocal(g, f, 0);
        let src_ptr = local32(g, f);
        lget(g, packet);
        i32Const(g, 4);
        op(g, OP_i32_add);
        lset(g, src_ptr);
        let dst_ptr = local32(g, f);
        lget(g, base);
        lset(g, dst_ptr);
        let exit = open(g, f, OP_block);
        let top = open(g, f, OP_loop);
        lget(g, idx);
        lget(g, length);
        op(g, OP_i32_ge_u);
        br(g, f, OP_br_if, exit);
        lget(g, dst_ptr);
        lget(g, src_ptr);
        loadI32(g);
        memOp(g, OP_i32_store8, 0, 0);
        lget(g, src_ptr); i32Const(g, 4); op(g, OP_i32_add); lset(g, src_ptr);
        lget(g, dst_ptr); i32Const(g, 1); op(g, OP_i32_add); lset(g, dst_ptr);
        lget(g, idx); i32Const(g, 1); op(g, OP_i32_add); lset(g, idx);
        br(g, f, OP_br, top);
        close(g, f);
        close(g, f);
        return Val { ty, handle.start, handle.len }, Error.none;
    }
    if zero_copy {
        let base = local32(g, f);
        lget(g, packet);
        i32Const(g, 4);
        op(g, OP_i32_add);
        lset(g, base);
        let bytes = emitScaledBytes(g, f, length, elem_step);
        if !single_shot {
            lget(g, bytes);
            gget(g, rt.transport_top);
            lget(g, base);
            op(g, OP_i32_sub);
            op(g, OP_i32_gt_u);
            trap(g, f);
        }
        lget(g, base);
        lget(g, length);
        lget(g, bytes);
        callf(g, rt.open);
        let handle, error = pop(g, f, array_ty, 0);
        if error != Error.none { return handle, error; }
        recordCheckedArray(f, w(g, handle, 0), w(g, handle, 1), base, length);
        return Val { ty, handle.start, handle.len }, Error.none;
    }
    let handle, base, error = createUninit(g, f, array_ty, length, 0);
    if error != Error.none { return neverVal(), error; }
    lget(g, base);
    lget(g, packet);
    i32Const(g, 4);
    op(g, OP_i32_add);
    lget(g, length);
    if elem_step != 1 {
        i32Const(g, elem_step);
        op(g, OP_i32_mul);
    }
    op(g, OP_prefix_fc);
    uleb(g, 10);
    op(g, 0);
    op(g, 0);
    return Val { ty, handle.start, handle.len }, Error.none;
}
// The array at `packet`, which the host returned. `allocate` may have put it where it can stay.
fn takeAnswer(g: Generator&, f: Fn&, ty: Ty, packet: u32) -> Val, Error {
    let rt = g.runtime_();
    let elem_step = packetElemStep(tagOf(g, g.types.node(ty).a));
    let slot = local32(g, f);
    let gen = local32(g, f);
    lget(g, packet);
    i32Const(g, 4);
    op(g, OP_i32_add);
    gget(g, rt.answer);
    op(g, OP_i32_eq);
    let branch = open(g, f, OP_if_);
    let length = local32(g, f);
    lget(g, packet);
    loadI32(g);
    ltee(g, length);
    gget(g, rt.answer_cap);
    i32Const(g, elem_step);
    op(g, OP_i32_div_u);
    op(g, OP_i32_gt_u);
    trap(g, f);
    gget(g, rt.answer);
    lget(g, length);
    gget(g, rt.answer_cap);
    i32Const(g, rt::state_heap);
    op(g, OP_i32_or);
    callf(g, rt.open);
    lset(g, gen);
    lset(g, slot);
    i32Const(g, 0);
    gset(g, rt.answer);
    popCheckedArraysAt(f, branch);
    op(g, OP_else_);
    callf(g, rt.drop_answer);
    let copied, error = fromPacket(g, f, ty, packet);
    if error != Error.none { return neverVal(), error; }
    lget(g, w(g, copied, 0));
    lset(g, slot);
    lget(g, w(g, copied, 1));
    lset(g, gen);
    close(g, f);
    return valOf2(g, ty, slot, gen), Error.none;
}
fn emitCopyArrayToPacket(g: Generator&, f: Fn&, dst_packet: u32, src_base: u32, length: u32, bytes: u32, is_bool_arr: bool) {
    if !is_bool_arr {
        lget(g, dst_packet);
        i32Const(g, 4);
        op(g, OP_i32_add);
        lget(g, src_base);
        lget(g, bytes);
        op(g, OP_prefix_fc);
        uleb(g, 10);
        op(g, 0);
        op(g, 0);
        return;
    }
    let idx = constLocal(g, f, 0);
    let dst_ptr = local32(g, f);
    lget(g, dst_packet);
    i32Const(g, 4);
    op(g, OP_i32_add);
    lset(g, dst_ptr);
    let src_ptr = local32(g, f);
    lget(g, src_base);
    lset(g, src_ptr);
    let exit = open(g, f, OP_block);
    let top = open(g, f, OP_loop);
    lget(g, idx);
    lget(g, length);
    op(g, OP_i32_ge_u);
    br(g, f, OP_br_if, exit);
    lget(g, dst_ptr);
    lget(g, src_ptr);
    memOp(g, OP_i32_load8_u, 0, 0);
    storeI32(g);
    lget(g, dst_ptr); i32Const(g, 4); op(g, OP_i32_add); lset(g, dst_ptr);
    lget(g, src_ptr); i32Const(g, 1); op(g, OP_i32_add); lset(g, src_ptr);
    lget(g, idx); i32Const(g, 1); op(g, OP_i32_add); lset(g, idx);
    br(g, f, OP_br, top);
    close(g, f);
    close(g, f);
}
// Publishes an array as a host packet and returns its address local.
fn toPacket(g: Generator&, f: Fn&, value: Val, id: u32, try_response: bool = false, stack_packet: u32 = 0, reuse_packet: u32 = 0xffffffff) -> u32, Error {
    let rt = g.runtime_();
    let elem_ty, eerr = elementOf(g, f, value.ty, id);
    if eerr != Error.none { return 0, eerr; }
    let elem_tag = tagOf(g, elem_ty);
    let is_bool_arr = elem_tag == wasmty::Tag.boolean;
    let elem_step = packetElemStep(elem_tag);
    let length, error = lengthOf(g, f, value, id);
    if error != Error.none { return 0, error; }
    let single_shot = wasm::singleShotEnabled();
    if !single_shot {
        let max_elems = (rt.layout.transport_end - rt.layout.transport_base - 4) / elem_step;
        lget(g, length);
        i32Const(g, max_elems);
        op(g, OP_i32_gt_u);
        trap(g, f);
    }
    let bytes = emitScaledBytes(g, f, length, elem_step);
    let total = local32(g, f);
    lget(g, bytes);
    if elem_step < 4 {
        i32Const(g, 7);
        op(g, OP_i32_add);
        i32Const(g, 0xfffffffc);
        op(g, OP_i32_and);
    } else {
        i32Const(g, 4);
        op(g, OP_i32_add);
    }
    lset(g, total);
    let packet = local32(g, f);
    if single_shot {
        lget(g, total);
        callf(g, rt.alloc_raw);
        lset(g, packet);
        let non_empty = open(g, f, OP_block);
        lget(g, length);
        op(g, OP_i32_eqz);
        opIndex(g, OP_br_if, 0);
        let base = baseOf(g, f, value);
        emitCopyArrayToPacket(g, f, packet, base, length, bytes, is_bool_arr);
        close(g, f);
        lget(g, packet);
        lget(g, length);
        storeI32(g);
        return packet, Error.none;
    }
    let has_fast_block = try_response || (reuse_packet != 0xffffffff && !is_bool_arr);
    var done: u32 = 0;
    if has_fast_block {
        let source = baseOf(g, f, value);
        done = open(g, f, OP_block);
        if reuse_packet != 0xffffffff && !is_bool_arr {
            // Pre-allocated host output buffer mutated in place: publish without copy!
            lget(g, source);
            lget(g, reuse_packet);
            i32Const(g, 4);
            op(g, OP_i32_add);
            op(g, OP_i32_eq);
            let reused = open(g, f, OP_if_);
            lget(g, reuse_packet);
            lset(g, packet);
            br(g, f, OP_br, done);
            close(g, f);
        }
        if try_response {
            // The owner may have grown or the entry may have chosen a different
            // result. Only the exact staged backing can be published in place.
            lget(g, source);
            gget(g, rt.response_packet);
            i32Const(g, 4);
            op(g, OP_i32_add);
            op(g, OP_i32_eq);
            let prepared = open(g, f, OP_if_);
            gget(g, rt.response_packet);
            lset(g, packet);
            gget(g, rt.response_bank_cap);
            let replace_bank = open(g, f, OP_if_);
            gget(g, rt.transport_cap);
            let old = open(g, f, OP_if_);
            gget(g, rt.transport_base);
            gget(g, rt.transport_cap);
            callf(g, rt.free_transport);
            close(g, f);
            lget(g, packet);
            gset(g, rt.transport_base);
            gget(g, rt.response_bank_cap);
            gset(g, rt.transport_cap);
            i32Const(g, 0);
            gset(g, rt.response_bank_cap);
            op(g, OP_else_);
            // A stack-backed packet leaves the active transport bank alone.
            lget(g, packet);
            gget(g, rt.transport_top);
            op(g, OP_i32_ne);
            ltee(g, stack_packet);
            br(g, f, OP_br_if, done);
            close(g, f);
            lget(g, packet);
            lget(g, total);
            op(g, OP_i32_add);
            gset(g, rt.transport_top);
            br(g, f, OP_br, done);
            close(g, f);
        }
    }
    if try_response { discardResponse(g, f); }
    lget(g, total);
    gget(g, rt.transport_cap);
    op(g, OP_i32_le_u);
    let fast = open(g, f, OP_if_);
    gget(g, rt.transport_base);
    ltee(g, packet);
    lget(g, total);
    op(g, OP_i32_add);
    gset(g, rt.transport_top);
    let non_empty = open(g, f, OP_block);
    lget(g, length);
    op(g, OP_i32_eqz);
    opIndex(g, OP_br_if, 0);
    let base = baseOf(g, f, value);
    emitCopyArrayToPacket(g, f, packet, base, length, bytes, is_bool_arr);
    close(g, f);
    popCheckedArraysAt(f, fast);
    op(g, OP_else_);
    let pin_slot = local32(g, f);
    let pin_gen = local32(g, f);
    let new_base = local32(g, f);
    let new_cap = local32(g, f);
    lget(g, total);
    callf(g, rt.open_transport_pin);
    lset(g, new_cap);
    lset(g, new_base);
    lset(g, pin_gen);
    lset(g, pin_slot);
    let non_empty2 = open(g, f, OP_block);
    lget(g, length);
    op(g, OP_i32_eqz);
    opIndex(g, OP_br_if, 0);
    let base2 = baseOf(g, f, value);
    emitCopyArrayToPacket(g, f, new_base, base2, length, bytes, is_bool_arr);
    close(g, f);
    lget(g, pin_slot);
    callf(g, rt.detach_temp_slot);
    gget(g, rt.transport_cap);
    let had_old = open(g, f, OP_if_);
    gget(g, rt.transport_base);
    gget(g, rt.transport_cap);
    callf(g, rt.free_transport);
    close(g, f);
    lget(g, new_base);
    gset(g, rt.transport_base);
    lget(g, new_cap);
    gset(g, rt.transport_cap);
    lget(g, new_base);
    lget(g, total);
    op(g, OP_i32_add);
    gset(g, rt.transport_top);
    lget(g, new_base);
    lset(g, packet);
    close(g, f);
    if has_fast_block { close(g, f); }
    lget(g, packet);
    lget(g, length);
    storeI32(g);
    return packet, Error.none;
}
// A closure calling host callback `slot` of table 1.
fn hostClosure(g: Generator&, f: Fn&, ty: Ty, first: Abi, second: Abi, slot: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let import_id = hostImport(g, first, second);
    let key = InstanceKey { kind: emit::InstanceKind.host, unit: f.unit, id: import_id, ty: ty };
    let arrow = g.types.node(ty);
    var instance, found = g.find(key);
    if !found {
        let parameters = g.saveTys([arrow.a]);
        let captures = g.saveTys([wasmty::u32_]);
        let made, error = g.addInstanceWith(key, Env {}, parameters, arrow.b, true, captures, m, 0);
        if error != Error.none { return neverVal(), error; }
        instance = made;
    }
    let captured = constLocal(g, f, slot);
    let capture = valOf1(g, wasmty::u32_, captured);
    return makeClosure(g, f, instance, ty, g.saveVals([capture]), 0);
}
// The host adapter body: converts the argument, calls the import with the
// callback's externref and converts the result.
fn hostBody(g: Generator&, f: Fn&, instance_id: u32, captures: Vals, argument: Val) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let key = g.s.instances[instance_id].key;
    let arrow = g.types.node(key.ty);
    let first, second, known = callbackAbi(g, key.ty);
    if !known { return neverVal(), g.fail(m, 0, "host callback shape"); }
    var has_packet = false;
    var packet: u32 = 0;
    var has_view_arg = false;
    var view_packed: u32 = 0;
    if isArray(first) {
        let address, error = toPacket(g, f, argument, 0);
        if error != Error.none { return neverVal(), error; }
        has_packet = true;
        packet = address;
    } else if isView(first) {
        // Pack `(guest_mem0_byte_ptr: u32) | ((elem_len: u32) << 32)` into i64.
        // Guest views pass zero-copy directly from memory 0 at `base + vstart * step`;
        // host-ro views stage onto the invocation stack via `memory.copy 0 1` so the
        // host callback reads uniformly from memory 0.
        let elem_ty, eerr = elementOf(g, f, argument.ty, 0);
        if eerr != Error.none { return neverVal(), eerr; }
        let step, serr = stride(g, f, elem_ty, 0);
        if serr != Error.none { return neverVal(), serr; }
        let vstart = w(g, argument, 2);
        let vlen = w(g, argument, 3);
        let ptr_loc = local32(g, f);
        let vm = viewMemKind(g, f, argument);
        if vm == 0 {
            let base, arr_len = ensureCheckedArray(g, f, argument);
            ensureViewExtent(g, f, w(g, argument, 0), w(g, argument, 1), vstart, vlen, arr_len, 0);
            let p = emitOffsetAddress(g, f, base, vstart, step);
            lget(g, p);
            lset(g, ptr_loc);
        } else {
            let rt = g.runtime_();
            lget(g, w(g, argument, 0));
            i32Const(g, host_ro_view_slot);
            op(g, OP_i32_eq);
            let branch = open(g, f, OP_if_);
            i32Const(g, 0);
            lset(g, ptr_loc);
            lget(g, vlen);
            let non_empty_ro = open(g, f, OP_if_);
            let copy_bytes = emitScaledBytes(g, f, vlen, step);
            let src_bytes = emitScaledBytes(g, f, vstart, step);
            lget(g, copy_bytes);
            callf(g, rt.stack);
            ltee(g, ptr_loc);
            lget(g, src_bytes);
            lget(g, copy_bytes);
            memoryCopyMemOp(g, 0, 1);
            noteAllocation(f);
            close(g, f);
            popCheckedArraysAt(f, branch);
            op(g, OP_else_);
            let base, arr_len = ensureCheckedArray(g, f, argument);
            ensureViewExtent(g, f, w(g, argument, 0), w(g, argument, 1), vstart, vlen, arr_len, 0);
            let p = emitOffsetAddress(g, f, base, vstart, step);
            lget(g, p);
            lset(g, ptr_loc);
            close(g, f);
        }
        view_packed = local(g, f, VT_i64);
        lget(g, ptr_loc);
        op(g, OP_i64_extend_i32_u);
        lget(g, vlen);
        op(g, OP_i64_extend_i32_u);
        i64Const(g, 32);
        op(g, OP_i64_shl);
        op(g, OP_i64_or);
        lset(g, view_packed);
        has_view_arg = true;
    }
    var invocation: u32 = 0;
    if wasm::trustOwners() {
        invocation = local32(g, f);
        gget(g, g.runtime_().invocations);
        lset(g, invocation);
    }
    lget(g, w(g, g.s.vals[captures.start], 0));
    opIndex(g, OP_table_get, 1);
    if has_packet { lget(g, packet); }
    else if has_view_arg { lget(g, view_packed); }
    else if first == Abi.unit { i32Const(g, 0); }
    else { push(g, argument); }
    let has_answer = isArray(second) && !wasm::singleShotEnabled();
    if has_answer {
        let rt = g.runtime_();
        // Before there is a block, the only packet that matches the answer lies outside the memory.
        i32Const(g, 1);
        gset(g, rt.answer);
        i32Const(g, 0);
        gset(g, rt.answer_cap);
    }
    callf(g, key.id);
    if wasm::trustOwners() {
        // A host that called the program meanwhile, or ended the invocation, gave back the arrays of this one. Nothing else
        // would notice.
        gget(g, g.runtime_().invocations);
        lget(g, invocation);
        op(g, OP_i32_ne);
        trap(g, f);
    }
    if isArray(second) {
        let address = local32(g, f);
        lset(g, address);
        noteAllocation(f);
        if has_answer { return takeAnswer(g, f, arrow.b, address); }
        return fromPacket(g, f, arrow.b, address);
    }
    if isView(second) {
        let vlen = local32(g, f);
        lset(g, vlen);
        return makeHostRoViewVal(g, f, arrow.b, vlen), Error.none;
    }
    if second == Abi.unit {
        op(g, OP_drop);
        return unitVal(), Error.none;
    }
    normalizeNarrow(g, tagOf(g, arrow.b));
    return pop(g, f, arrow.b, 0);
}

// ----- instances ---------------------------------------------------------

// Emits the body of instance `id`. Bodies nest (an instance emitted to learn
// its result type), so this one owns the generator's stacks from here up and
// gives them back when it ends, whether or not it succeeds.
recursive fn emitInstance(g: Generator&, id: u32) -> Error {
    let s .= g.s;
    let code_mark = s.code.len;
    let sites_mark = reloc::mark();
    let locals_mark = s.locals.len;
    let shadows_mark = s.v128_shadows.len;
    let labels_mark = s.labels.len;
    let handles_mark = s.handles.len;
    let handle_cells_mark = s.handle_cells_len;
    let prev_active = s.active_instance;
    let prev_dep_mark = s.dep_frame_mark;
    let prev_dep_epoch = s.dep_epoch;
    let dep_mark = s.dep_scratch.len;
    s.active_instance = id;
    s.dep_frame_mark = dep_mark;
    s.dep_epoch_next += 1;
    s.dep_epoch = s.dep_epoch_next;
    let error = emitInstanceBody(g, id);
    if error == Error.none && s.track_deps {
        let count = s.dep_scratch.len - dep_mark;
        if !s.replaying {
            let start = s.dep_list.len as u32;
            for di in 0..count { s.dep_list.push(s.dep_scratch[dep_mark + di].id); }
            s.instances[id].deps_start = start;
            s.instances[id].deps_len = count as u32;
        } else {
            let inst = s.instances[id];
            if count != (inst.deps_len as i64) {
                s.dep_match = false;
            } else {
                for di in 0..count {
                    if s.dep_list[(inst.deps_start as i64) + di] != s.dep_scratch[dep_mark + di].id {
                        s.dep_match = false;
                        break;
                    }
                }
            }
        }
    }
    s.dep_scratch.resize(dep_mark);
    s.dep_frame_mark = prev_dep_mark;
    s.dep_epoch = prev_dep_epoch;
    if prev_dep_mark < dep_mark {
        for at in prev_dep_mark..dep_mark {
            let did = s.dep_scratch[at].id as i64;
            if did < s.dep_seen_epoch.len { s.dep_seen_epoch[did] = prev_dep_epoch; }
        }
    }
    s.active_instance = prev_active;
    reloc::rewind(sites_mark);
    s.code.resize(code_mark);
    s.locals.resize(locals_mark);
    s.v128_shadows.resize(shadows_mark);
    s.shadow_epoch += 1;
    s.labels.resize(labels_mark);
    s.handles.resize(handles_mark);
    s.handle_cells_len = handle_cells_mark;
    return error;
}
// True when `id` contains at least one function-level tail call targeting `target`
// with exact arity `param_count` outside `fork`/`handle`/`closure` scopes.
recursive fn hasSelfTailCall(
    g: const Generator&,
    m: const Module&,
    id: u32,
    target: BindingRef,
    param_count: i64,
    fn_ret_block: u32,
    depth: i64,
) -> bool {
    if id == 0 || depth >= 128 { return false; }
    let n = m.node(id);
    match n.tag {
        return_ => {
            if n.a == 0 { return false; }
            if (n.b == 0 || n.b == fn_ret_block) && m.node(n.a).tag == core::Tag.call {
                let info = m.call(n.a);
                if g.resolve(m, info.target) == target && info.arguments.len == param_count { return true; }
            }
            return hasSelfTailCall(g, m, n.a, target, param_count, fn_ret_block, depth + 1);
        },
        suite, block_ => {
            for child in m.children(id) {
                if hasSelfTailCall(g, m, child, target, param_count, fn_ret_block, depth + 1) { return true; }
            }
            return false;
        },
        if_stmt, if_value => {
            return hasSelfTailCall(g, m, n.b, target, param_count, fn_ret_block, depth + 1) ||
                hasSelfTailCall(g, m, n.c, target, param_count, fn_ret_block, depth + 1);
        },
        match_ => {
            for arm in m.matchArms(id) {
                if hasSelfTailCall(g, m, arm.body, target, param_count, fn_ret_block, depth + 1) { return true; }
            }
            return false;
        },
        loop_ => {
            return hasSelfTailCall(g, m, m.loopInfo(id).body, target, param_count, fn_ret_block, depth + 1);
        },
        _ => { return false; },
    }
}


fn associativeIntOpcode(op_: Op, ty: Ty) -> u8 {
    if ty == wasmty::u32_ || ty == wasmty::i32_ {
        match op_ {
            add => { return OP_i32_add; },
            bit_xor => { return OP_i32_xor; },
            mul => { return OP_i32_mul; },
            _ => { return 0; },
        }
    }
    if ty == wasmty::u64_ || ty == wasmty::i64_ {
        match op_ {
            add => { return OP_i64_add; },
            bit_xor => { return OP_i64_xor; },
            mul => { return OP_i64_mul; },
            _ => { return 0; },
        }
    }
    return 0;
}
fn isExactSelfCall(g: const Generator&, m: const Module&, id: u32, target: BindingRef, param_count: i64) -> bool {
    if id == 0 || m.node(id).tag != core::Tag.call { return false; }
    let info = m.call(id);
    return info.arguments.len == param_count && g.resolve(m, info.target) == target;
}

// Whitelist the whole body so advancing one recursive call in the current
// frame can't move an effect, access captures or bypass allocation cleanup.
// Extended to support read-only invariant array params and U32/I32/U64/I64
// wrapping integer accumulation (right-spine associative TCO).
recursive fn scanScalarRecursion(g: Generator&, f: const Fn&, m: const Module&, id: u32,
    target: BindingRef, param_count: i64, arr_mask: u32, param_bindings: const u32[8]&,
    ret_block: u32, res_ty: Ty, opcode: u8&, budget: i64&, depth: i64 = 0) -> bool {
    if id == 0 { return true; }
    if budget <= 0 || depth >= 128 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        constant => { return isCoreScalar(m, id); },
        panic => { return true; },
        reference => {
            let binding = localRef(m, id);
            if binding != 0 {
                let kind = m.binding(binding).kind;
                if kind == iface::Kind.local || kind == iface::Kind.parameter {
                    if isCoreScalar(m, id) { return true; }
                    if m.types.node(m.typeOf(id)).tag == types::Tag.array {
                        for pi in 0..param_count {
                            if pi < 8 && ((arr_mask >> (pi as u32)) & 1) != 0 && param_bindings[pi] == binding { return true; }
                        }
                        return false;
                    }
                    return coreTypeUnboxed(g, f.env, m, m.typeOf(id));
                }
            }
            if isCoreScalar(m, id) {
                let target_ref = g.resolve(m, m.reference(id));
                if g.hasUnit(target_ref.unit) {
                    let tm .= g.units[target_ref.unit - 1];
                    let cb .= tm.body(target_ref.binding);
                    if cb && !cb.is_function && tm.node(cb.root).tag == core::Tag.constant {
                        return true;
                    }
                }
            }
            return false;
        },
        scalar, logical, associated => {
            if n.tag == core::Tag.associated && n.op == core::Op.none { return false; }
            return isCoreScalar(m, n.a) && (n.b == 0 || isCoreScalar(m, n.b)) &&
                scanScalarRecursion(g, f, m, n.a, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1) &&
                scanScalarRecursion(g, f, m, n.b, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1);
        },
        project => {
            if isPureScalarProject(g, m, id) {
                return scanScalarRecursion(g, f, m, n.a, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1);
            }
            let variants = m.projectionVariants(n.b);
            let recv_tag = m.types.node(m.typeOf(n.a)).tag;
            if variants.len != 0 || recv_tag == types::Tag.record || recv_tag == types::Tag.product {
                return coreTypeUnboxed(g, f.env, m, m.typeOf(id)) &&
                    scanScalarRecursion(g, f, m, n.a, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1);
            }
            let sp = m.fieldSpelling(m.projection(n.b).field);
            if sp.present && sp.value == "length" {
                return scanScalarRecursion(g, f, m, n.a, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1);
            }
            return false;
        },
        array_op => {
            let aop = m.arrayOperation(id);
            if aop != collections::Op.get && aop != collections::Op.length { return false; }
            if aop == collections::Op.get && !coreTypeUnboxed(g, f.env, m, m.typeOf(id)) { return false; }
            for ch in m.children(id) {
                if !scanScalarRecursion(g, f, m, ch, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1) { return false; }
            }
            return true;
        },
        storage => {
            let op_k, ok = ops::opFromCode(n.c);
            if ok != err::Error.none || (op_k != ops::Op.read && op_k != ops::Op.length) { return false; }
            if op_k == ops::Op.read && !coreTypeUnboxed(g, f.env, m, m.typeOf(id)) { return false; }
            for ch in m.children(id) {
                if !scanScalarRecursion(g, f, m, ch, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1) { return false; }
            }
            return true;
        },
        apply => {
            let ok_read, arr_n, idx_n = resolveLazyVariantArrayRead(g, f, m, id);
            if !ok_read || !coreTypeUnboxed(g, f.env, m, m.typeOf(id)) { return false; }
            return scanScalarRecursion(g, f, m, arr_n, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1) &&
                scanScalarRecursion(g, f, m, idx_n, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1);
        },
        call => {
            let info = m.call(id);
            if scratchScalarCallee(g, m, info) {
                for arg in info.arguments {
                    if !scanScalarRecursion(g, f, m, arg, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1) { return false; }
                }
                return true;
            }
            if !isExactSelfCall(g, m, id, target, param_count) { return false; }
            for arg, ai in info.arguments {
                if ai < 8 && ((arr_mask >> (ai as u32)) & 1) != 0 {
                    if localRef(m, arg) != param_bindings[ai] { return false; }
                } else if !scanScalarRecursion(g, f, m, arg, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1) { return false; }
            }
            return true;
        },
        suite, block_ => {
            for child in m.children(id) {
                if !scanScalarRecursion(g, f, m, child, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1) { return false; }
            }
            return true;
        },
        bind => {
            return n.c < 2 && scanScalarRecursion(g, f, m, n.b, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1);
        },
        pattern_bind => {
            return scanScalarRecursion(g, f, m, n.b, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1) &&
                scanScalarRecursion(g, f, m, n.c, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1);
        },
        if_stmt, if_value => {
            return scanScalarRecursion(g, f, m, n.a, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1) &&
                scanScalarRecursion(g, f, m, n.b, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1) &&
                scanScalarRecursion(g, f, m, n.c, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1);
        },
        match_ => {
            for inp in m.matchInputs(id) {
                if !scanScalarRecursion(g, f, m, inp, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1) { return false; }
            }
            for arm in m.matchArms(id) {
                if !scanScalarRecursion(g, f, m, arm.guard_, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1) ||
                    !scanScalarRecursion(g, f, m, arm.body, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1) { return false; }
            }
            return true;
        },
        return_ => {
            if n.a == 0 { return false; }
            let value = m.node(n.a);
            if opcode == 0 && (n.b == ret_block || n.b == 0) && value.tag == core::Tag.scalar &&
                isExactSelfCall(g, m, value.b, target, param_count) {
                opcode = associativeIntOpcode(value.op, res_ty);
            }
            return scanScalarRecursion(g, f, m, n.a, target, param_count, arr_mask, param_bindings, ret_block, res_ty, opcode, budget, depth + 1);
        },
        _ => { return false; },
    }
}


// Conservative call-graph-aware check: true when evaluating `id` cannot bump
// `owner_top` or `stack_pointer` (allows `storage.push`/`reserve`/indexed
// `update` on existing owners, unboxed aggregates, and recursive calls within
// Whole-program proof: returns true if any float NaN payload or NaN sign bit
// might be observable via `.bits`, `@flat.*`, float-bearing export/host/kernel
// boundaries, or dynamically dispatched/untracked calls.
recursive fn loweredTypeMentionsFloat(g: Generator&, ty: Ty, depth: i64) -> bool {
    if depth >= 16 { return true; }
    let n = g.types.node(ty);
    match n.tag {
        f32_, f64_ => { return true; },
        unit, boolean, u8_, i8_, u16_, i16_, u32_, i32_, u64_, i64_, never => { return false; },
        array, view, ref, link => { return loweredTypeMentionsFloat(g, n.a, depth + 1); },
        tuple => {
            for ci in 0..(n.b as i64) {
                if loweredTypeMentionsFloat(g, g.types.words[n.a + ci], depth + 1) { return true; }
            }
            return false;
        },
        record => {
            for fi in 0..(n.b as i64) {
                if loweredTypeMentionsFloat(g, g.types.recordField(ty, fi).ty, depth + 1) { return true; }
            }
            return false;
        },
        nominal => {
            let cases, cerr = g.types.variants(ty);
            if cerr != Error.none { g.dropFailure(); return true; }
            for ci in 0..cases.len {
                if loweredTypeMentionsFloat(g, g.types.variant_payloads[cases.payloads + ci], depth + 1) { return true; }
            }
            return false;
        },
        _ => { return true; },
    }
}
fn enqueueFloatCheckTarget(
    g: const Generator&,
    target: BindingRef,
    queue: BindingRef[>..<]&,
    visited: squid_direct_map::U64Map&,
) -> bool {
    if target.unit == 0 || !g.hasUnit(target.unit) { return false; }
    let key = emit::key64(target.unit, target.binding);
    let _, seen = visited.get(key);
    if seen { return true; }
    if queue.len >= 2048 { return false; }
    visited.put(key, 1);
    queue.push(target);
    return true;
}
// Queue every implementation of a member, for code that may be used at any
// type: associated ones, private ones too, and those inside trait constants.
recursive fn enqueueMember(
    g: Generator&,
    name: Chars,
    queue: BindingRef[>..<]&,
    visited: squid_direct_map::U64Map&,
) -> bool {
    // The index gives the names their numbers.
    emit::ensureAssociatedIndex(g);
    let key_part, known = g.types.findName(name);
    if known && !enqueueAssociated(g, key_part, true, queue, visited) { return false; }
    // Traversal falls back to `drive_suffix` for a type with only `stream_from`.
    if name == "drive_steps" && !enqueueMember(g, "drive_suffix", queue, visited) { return false; }
    for unit in g.units {
        for member in unit.implementation_members {
            let spelling = unit.fieldSpelling(member.name);
            if spelling.present && spelling.value != name { continue; }
            let target = g.resolve(unit, BindingRef { member.target.unit, member.target.binding });
            if !enqueueFloatCheckTarget(g, target, queue, visited) { return false; }
        }
    }
    return true;
}
fn enqueueAssociated(
    g: Generator&,
    key_part: u32,
    has_member: bool,
    queue: BindingRef[>..<]&,
    visited: squid_direct_map::U64Map&,
) -> bool {
    emit::ensureAssociatedIndex(g);
    for method in g.s.assoc_global_entries {
        if method.has_member == has_member && method.key_part == key_part &&
            !enqueueFloatCheckTarget(g, method.target, queue, visited) { return false; }
    }
    for method in g.s.assoc_unit_entries {
        if method.has_member == has_member && method.key_part == key_part &&
            !enqueueFloatCheckTarget(g, method.target, queue, visited) { return false; }
    }
    return true;
}
// As above for an operator. The type on its right can supply it, `!=` can stand
// on `eq`, and an ordering on `cmp`.
fn enqueueOperator(
    g: Generator&,
    op_: core::Op,
    queue: BindingRef[>..<]&,
    visited: squid_direct_map::U64Map&,
) -> bool {
    if op_ == core::Op.neg { return enqueueMember(g, "neg", queue, visited); }
    let operator, known = operatorOf(op_);
    if !known || !enqueueAssociated(g, 0x80000000 | emit::operatorCode(operator), false, queue, visited) { return false; }
    let names: const Chars[2] = match op_ {
        add => ["add", "radd"],
        sub => ["sub", "rsub"],
        mul => ["mul", "rmul"],
        div => ["div", "rdiv"],
        rem => ["rem", "rrem"],
        equal => ["eq", "eq"],
        not_equal => ["ne", "eq"],
        less => ["lt", "cmp"],
        less_equal => ["le", "cmp"],
        greater => ["gt", "cmp"],
        greater_equal => ["ge", "cmp"],
        bit_and => ["bit_and", "bit_and"],
        bit_or => ["bit_or", "bit_or"],
        bit_xor => ["bit_xor", "bit_xor"],
        shift_left => ["shl", "shl"],
        shift_right => ["shr", "shr"],
        _ => { return false; },
    };
    for name in names {
        if !enqueueMember(g, name, queue, visited) { return false; }
    }
    return true;
}
fn isSafeBuiltinFloatProject(name: Chars) -> bool {
    return name == "length" || name == "push" || name == "pop" || name == "truncate" ||
        name == "reserve" || name == "with_capacity" || name == "extend" || name == "extend_view" ||
        name == "view" || name == "copy" || name == "to_u8" || name == "to_u32" || name == "to_i32" ||
        name == "to_u64" || name == "to_i64" || name == "to_f32" || name == "to_f64" || name == "to_bool" ||
        name == "abs" || name == "neg" || name == "sqrt" || name == "floor" || name == "ceil" ||
        name == "trunc" || name == "min" || name == "max";
}
// A zero test cannot distinguish NaN payloads, including through bitwise
// OR. Only bypass wrappers consisting entirely of the forwarded operation.
fn forwardedLaneOp(g: const Generator&, m: const Module&, id: u32) -> core::Op {
    if id == 0 || m.node(id).tag != core::Tag.call { return core::Op.none; }
    let call = m.call(id);
    let target = g.resolve(m, call.target);
    if !g.hasUnit(target.unit) { return core::Op.none; }
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body || !body.is_function || body.runtime || tm.bodyParameters(body).len != call.arguments.len { return core::Op.none; }
    let n = tm.node(forwardingRoot(tm, body.root));
    if n.tag != core::Tag.scalar || n.c != 0 || !simdForwardingOperands(tm, body, n.a, n.b) { return core::Op.none; }
    return n.op;
}

fn soleZeroTest(g: Generator&, m: const Module&, binding: u32, next: u32) -> bool {
    var test = next;
    if m.node(test).tag == core::Tag.if_stmt || m.node(test).tag == core::Tag.if_value { test = m.node(test).a; }
    if forwardedLaneOp(g, m, test) != core::Op.any_true { return false; }
    let args = m.call(test).arguments;
    if args.len != 1 || localRef(m, args[0]) != binding || bindingUses(g, m, binding) != 1 { return false; }
    // bindingUses omits explicit loop exits.
    for n, at in m.nodes {
        if n.tag != core::Tag.break_ { continue; }
        for arg in m.children(at as u32) { if localRef(m, arg) == binding { return false; } }
    }
    return true;
}

recursive fn scanBodyObservesFloatBits(
    g: Generator&,
    m: const Module&,
    id: u32,
    queue: BindingRef[>..<]&,
    visited: squid_direct_map::U64Map&,
    budget: i64&,
    saw_scalar_bits: bool&,
    saw_non_canon_risk: bool&,
    zero_only: bool = false,
) -> bool {
    if id == 0 { return false; }
    if budget <= 0 { saw_non_canon_risk = true; return true; }
    budget -= 1;
    let n = m.node(id);
    if n.op == core::Op.from_bits { saw_non_canon_risk = true; return true; }
    if n.op == core::Op.bits {
        let aty_tag = if n.a != 0 { m.types.node(m.typeOf(n.a)).tag } else { types::Tag.never };
        if aty_tag == types::Tag.floating32 || aty_tag == types::Tag.floating64 {
            saw_scalar_bits = true;
        } else {
            saw_non_canon_risk = true;
            return true;
        }
    }
    if (n.op == core::Op.neg || n.op == core::Op.abs) && n.a != 0 {
        let aty_tag = m.types.node(m.typeOf(n.a)).tag;
        if (aty_tag == types::Tag.floating32 || aty_tag == types::Tag.floating64 || aty_tag == types::Tag.product) &&
            m.node(n.a).tag != core::Tag.constant {
            saw_non_canon_risk = true;
        }
    }
    match n.tag {
        constant, panic, type_same, type_constructor, comptime_meta => { return false; },
        primitive_function => {
            let pop = m.primitive(id).op;
            if pop == core::Op.bits || pop == core::Op.from_bits {
                saw_non_canon_risk = true;
                return true;
            }
            if pop == core::Op.neg || pop == core::Op.abs { saw_non_canon_risk = true; }
            return false;
        },
        reference => {
            let ref = m.reference(id);
            if ref.unit != 0 || (m.binding(ref.binding).kind != iface::Kind.local &&
                m.binding(ref.binding).kind != iface::Kind.parameter) {
                let target = g.resolve(m, ref);
                if !enqueueFloatCheckTarget(g, target, queue, visited) { saw_non_canon_risk = true; return true; }
            }
            return false;
        },
        suite, block_, use_batch, product, record, array, array_op, storage, break_ => {
            let children = m.children(id);
            for ch, at in children {
                let child = m.node(ch);
                if child.tag == core::Tag.bind && child.c == 0 && at + 1 < children.len &&
                    soleZeroTest(g, m, child.a, children[at + 1]) {
                    if scanBodyObservesFloatBits(g, m, child.b, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk, true) { return true; }
                    continue;
                }
                if scanBodyObservesFloatBits(g, m, ch, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) { return true; }
            }
            return false;
        },
        bind, construct => {
            return scanBodyObservesFloatBits(g, m, n.b, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk);
        },
        return_ => {
            return scanBodyObservesFloatBits(g, m, n.a, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk);
        },
        scalar, logical, apply => {
            return scanBodyObservesFloatBits(g, m, n.a, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) ||
                scanBodyObservesFloatBits(g, m, n.b, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk);
        },
        associated => {
            if n.op == core::Op.none { saw_non_canon_risk = true; return true; }
            if !(isCoreScalar(m, n.a) && (n.b == 0 || isCoreScalar(m, n.b))) &&
                !enqueueOperator(g, n.op, queue, visited) { saw_non_canon_risk = true; return true; }
            return scanBodyObservesFloatBits(g, m, n.a, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) ||
                scanBodyObservesFloatBits(g, m, n.b, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk);
        },
        pattern_bind => {
            return scanBodyObservesFloatBits(g, m, n.b, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) ||
                scanBodyObservesFloatBits(g, m, n.c, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk);
        },
        flat_op => {
            if n.c != core::flat_op_scalar { return true; }
            return scanBodyObservesFloatBits(g, m, n.a, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk);
        },
        comptime_if, if_stmt, if_value => {
            return scanBodyObservesFloatBits(g, m, n.a, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) ||
                scanBodyObservesFloatBits(g, m, n.b, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) ||
                scanBodyObservesFloatBits(g, m, n.c, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk);
        },
        match_ => {
            for inp in m.matchInputs(id) {
                if scanBodyObservesFloatBits(g, m, inp, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) { return true; }
            }
            for arm in m.matchArms(id) {
                if scanBodyObservesFloatBits(g, m, arm.guard_, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) ||
                    scanBodyObservesFloatBits(g, m, arm.body, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) { return true; }
            }
            return false;
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            return scanBodyObservesFloatBits(g, m, linfo.first, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) ||
                scanBodyObservesFloatBits(g, m, linfo.end, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) ||
                scanBodyObservesFloatBits(g, m, linfo.body, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk);
        },
        spark => {
            let sinfo = m.sparkInfo(id);
            if scanBodyObservesFloatBits(g, m, sinfo.source, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) ||
                scanBodyObservesFloatBits(g, m, sinfo.end, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) ||
                scanBodyObservesFloatBits(g, m, sinfo.init, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) ||
                scanBodyObservesFloatBits(g, m, sinfo.combine, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) ||
                scanBodyObservesFloatBits(g, m, sinfo.body, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) { return true; }
            let edims = m.sparkExtraDimCount(id);
            for dim in 0..edims {
                if scanBodyObservesFloatBits(g, m, m.sparkExtraDimStart(id, dim), queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) ||
                    scanBodyObservesFloatBits(g, m, m.sparkExtraDimEnd(id, dim), queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) { return true; }
            }
            return false;
        },
        update => {
            let uinfo = m.updateInfo(id);
            if scanBodyObservesFloatBits(g, m, uinfo.root, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) ||
                scanBodyObservesFloatBits(g, m, uinfo.value, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) { return true; }
            for sel in m.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index &&
                    scanBodyObservesFloatBits(g, m, sel.index, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) { return true; }
            }
            return false;
        },
        closure => {
            return scanBodyObservesFloatBits(g, m, m.closure(id).body, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk);
        },
        call => {
            let info = m.call(id);
            let op = forwardedLaneOp(g, m, id);
            let test = op == core::Op.any_true || (zero_only && op == core::Op.bit_or);
            for arg in info.arguments {
                if scanBodyObservesFloatBits(g, m, arg, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk, test) { return true; }
            }
            if test || (zero_only && op == core::Op.bits) { return false; }
            let target = g.resolve(m, info.target);
            if !enqueueFloatCheckTarget(g, target, queue, visited) { saw_non_canon_risk = true; return true; }
            return false;
        },
        project => {
            if scanBodyObservesFloatBits(g, m, n.a, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) { return true; }
            if m.projectionVariants(n.b).len != 0 { return false; }
            let rty_id = m.typeOf(n.a);
            let rtag = m.types.node(rty_id).tag;
            if rtag == types::Tag.record || rtag == types::Tag.product { return false; }
            if rtag == types::Tag.unsigned32 || rtag == types::Tag.signed32 ||
                rtag == types::Tag.unsigned8 || rtag == types::Tag.signed8 ||
                rtag == types::Tag.unsigned16 || rtag == types::Tag.signed16 ||
                rtag == types::Tag.unsigned64 ||
                rtag == types::Tag.signed64 || rtag == types::Tag.floating32 ||
                rtag == types::Tag.floating64 || rtag == types::Tag.boolean ||
                rtag == types::Tag.array {
                let sp = m.fieldSpelling(m.projection(n.b).field);
                if sp.present {
                    if sp.value == "to_bits" && (rtag == types::Tag.floating32 || rtag == types::Tag.floating64) {
                        saw_scalar_bits = true;
                        return false;
                    }
                    if (sp.value == "abs" || sp.value == "neg") && (rtag == types::Tag.floating32 || rtag == types::Tag.floating64) &&
                        m.node(n.a).tag != core::Tag.constant {
                        saw_non_canon_risk = true;
                        return false;
                    }
                    if isSafeBuiltinFloatProject(sp.value) { return false; }
                }
            }
            // Try resolving concrete nominal field or associated method.
            let lowered, lerr = g.types.lower(m, rty_id, Env {});
            if lerr != Error.none {
                // In generic code the receiver can still be a type variable.
                // Visit every possible implementation, including private ones.
                g.dropFailure();
                let spelling = m.fieldSpelling(m.projection(n.b).field);
                if !spelling.present || spelling.value == "to_bits" || spelling.value == "from_bits" { return true; }
                if !enqueueMember(g, spelling.value, queue, visited) { return true; }
                return false;
            }
            let proj = m.projection(n.b);
            if tagOf(g, lowered) == wasmty::Tag.nominal {
                let cases, cerr = g.types.variants(lowered);
                if cerr == Error.none && cases.len == 1 {
                    let payload = g.types.variant_payloads[cases.payloads];
                    let fname, has_fn = g.types.fieldNameOf(m, proj.field, true);
                    if has_fn && tagOf(g, payload) == wasmty::Tag.record && g.types.findField(payload, fname) >= 0 {
                        return false;
                    }
                } else if cerr != Error.none {
                    g.dropFailure();
                }
            }
            let identity, has_id = g.receiverIdentity(lowered);
            if has_id {
                let target, has_t = g.dispatchTarget(m, identity, proj.field, types::Operator.none);
                if has_t {
                    if !enqueueFloatCheckTarget(g, target, queue, visited) { saw_non_canon_risk = true; return true; }
                    return false;
                }
            }
            saw_non_canon_risk = true;
            return true;
        },
        _ => { saw_non_canon_risk = true; return true; },
    }
}
fn analyzeFloatBitsObservable(g: Generator&, entry: u32, pinfo: const squid_check_wire_schema::ProgramInfo&) -> bool, bool {
    if pinfo.kernels.len != 0 || pinfo.has_fork { return true, false; }
    if !g.hasUnit(entry) { return true, false; }
    let m .= g.units[entry - 1];
    if m.processes.len != pinfo.processes.len { return true, false; }
    var queue: BindingRef[>..<] = [];
    var visited = squid_direct_map::U64Map {};
    // A process shows its host the packets it trades. Its state stays inside.
    for decl in m.processes {
        for wire in [decl.config_type, decl.cmd_type, decl.reply_type] {
            let lowered, lerr = g.types.lower(m, wire, Env {});
            if lerr != Error.none { g.dropFailure(); return true, false; }
            if loweredTypeMentionsFloat(g, lowered, 0) { return true, false; }
        }
        if !enqueueFloatCheckTarget(g, g.resolve(m, decl.init_target), queue, visited) ||
            !enqueueFloatCheckTarget(g, g.resolve(m, decl.step_target), queue, visited) { return true, false; }
    }
    for at in 0..m.bodies.len {
        let body .= m.bodies[at];
        if !(body.exported || (wasm::testModeEnabled() && body.test_kind != 0)) { continue; }
        let lowered, lerr = g.types.lower(m, m.binding(body.binding).ty, Env {});
        if lerr != Error.none { g.dropFailure(); return true, false; }
        var cur = lowered;
        if body.is_function {
            if tagOf(g, cur) != wasmty::Tag.function { return true, false; }
            let fn_node = g.types.node(cur);
            if loweredTypeMentionsFloat(g, fn_node.a, 0) || loweredTypeMentionsFloat(g, fn_node.b, 0) { return true, false; }
        } else if tagOf(g, cur) == wasmty::Tag.function {
            let fn_node = g.types.node(cur);
            if loweredTypeMentionsFloat(g, fn_node.a, 0) || loweredTypeMentionsFloat(g, fn_node.b, 0) { return true, false; }
        } else {
            if loweredTypeMentionsFloat(g, cur, 0) { return true, false; }
        }
        if !enqueueFloatCheckTarget(g, BindingRef { entry, body.binding }, queue, visited) { return true, false; }
    }
    var saw_scalar_bits = false;
    var saw_non_canon_risk = false;
    var head: i64 = 0;
    while head < queue.len {
        let cur = queue[head];
        head += 1;
        let um .= g.units[cur.unit - 1];
        let pnode, has_p = primitiveAlias(um, cur.binding);
        if has_p {
            let pop = um.primitive(pnode).op;
            if pop == core::Op.bits || pop == core::Op.from_bits { return true, false; }
            // Negation keeps the payload and flips the sign of a NaN.
            if pop == core::Op.neg || pop == core::Op.abs { saw_non_canon_risk = true; }
            continue;
        }
        let body .= um.body(cur.binding);
        if !body { continue; }
        var budget: i64 = 4096;
        if scanBodyObservesFloatBits(g, um, body.root, queue, visited, budget, saw_scalar_bits, saw_non_canon_risk) { return true, false; }
    }
    if saw_scalar_bits && saw_non_canon_risk { return true, false; }
    if saw_scalar_bits { return false, true; }
    return false, false;
}

// Conservative check that a function body performs no scope memory allocations
// (all constructed/loaded values are unboxed, no array/closure creation, no
// external allocating calls; calls inside `visited` are assumed proven along with
// the visited SCC).
fn isSmallScalarPackedFillExpr(m: const Module&, id: u32) -> bool {
    if id == 0 { return false; }
    let n = m.node(id);
    if n.tag != core::Tag.array_op || m.arrayOperation(id) != collections::Op.fill { return false; }
    let ch = m.children(id);
    if ch.len != 2 { return false; }
    let cn = m.node(ch[0]);
    var ok_cnt = cn.tag == core::Tag.constant && cn.a > 0 && cn.a <= 16;
    if cn.tag != core::Tag.constant {
        let slen, has_slen = coreSizedLengthConst(m, m.typeOf(id));
        ok_cnt = has_slen && slen > 0 && slen <= 16;
    }
    if !ok_cnt { return false; }
    let elem_opt = storage::arrayElement(m.types, m.typeOf(id));
    if !elem_opt.present { return false; }
    let elem_tid = elem_opt.value;
    let etag = m.types.node(elem_tid).tag;
    if etag == types::Tag.unsigned8 || etag == types::Tag.boolean { return true; }
    if storage::isIntDomain(m.types, elem_tid) {
        let ok_b, _, lo, hi, signed = storage::intDomainBounds(m.types, elem_tid);
        if ok_b && (!signed || (lo as! i64) >= 0) && hi <= 255 && !(lo == hi) { return true; }
    }
    if storage::isStrDomain(m.types, elem_tid) {
        let rec = storage::strDomainRecord(m.types, elem_tid);
        if rec != 0 && m.types.node(rec).b >= 2 && m.types.node(rec).b <= 256 { return true; }
    }
    return false;
}
recursive fn isNoScopeAllocExtendArg(
    g: Generator&,
    f: const Fn&,
    m: const Module&,
    dty: Ty,
    elem: Ty,
    arg: u32,
    visited: BindingRef[16]&,
    visited_len: i64&,
    left: i64&,
    body_root: u32,
) -> bool {
    let saved_left = left;
    let saved_vlen = visited_len;
    if bodyNoScopeAlloc(g, f, m, arg, visited, visited_len, left, body_root) { return true; }
    left = saved_left;
    visited_len = saved_vlen;
    let inner, is_str_bytes = unwrapFixedExtendSource(g, f, m, arg, false);
    if m.node(inner).tag != core::Tag.array { return false; }
    let ch = m.children(inner);
    if ch.len != 0 && mayFork(g, f) { return false; }
    let src_ty, known = lowerInEnv(g, m, m.typeOf(inner), f.env);
    if !known { return false; }
    if is_str_bytes {
        if elem != wasmty::u8_ || !isPreludeStringDirect(g, src_ty) { return false; }
    } else if src_ty != dty {
        return false;
    }
    for c in ch {
        if !bodyNoScopeAlloc(g, f, m, c, visited, visited_len, left, body_root) { return false; }
    }
    return true;
}

// The body of a function that `bodyNoScopeAlloc` reaches. An `Fn` takes up tens
// of kilobytes, and that function calls itself for each expression, so the
// `Fn` of a callee must not be in its frame.
recursive fn calleeNoScopeAlloc(
    g: Generator&,
    target: BindingRef,
    root: u32,
    visited: BindingRef[16]&,
    visited_len: i64&,
    left: i64&,
) -> bool {
    var f = unitFn(target.unit);
    f.may_fork = !isBodyForkFree(g, target.unit, target.binding);
    return bodyNoScopeAlloc(g, f, g.units[target.unit - 1], root, visited, visited_len, left, root);
}

recursive fn bodyNoScopeAlloc(
    g: Generator&,
    f: const Fn&,
    m: const Module&,
    id: u32,
    visited: BindingRef[16]&,
    visited_len: i64&,
    left: i64&,
    body_root: u32 = 0,
) -> bool {
    if id == 0 { return true; }
    if left <= 0 { return false; }
    left -= 1;
    let n = m.node(id);
    match n.tag {
        constant, panic => { return true; },
        reference => {
            let ref = m.reference(id);
            if ref.unit == 0 || ref.unit == m.unit {
                let kind = m.binding(ref.binding).kind;
                if kind == iface::Kind.local || kind == iface::Kind.parameter { return true; }
            }
            return isCoreScalar(m, id);
        },
        suite, block_ => {
            for child in m.children(id) {
                if !bodyNoScopeAlloc(g, f, m, child, visited, visited_len, left, body_root) { return false; }
            }
            return true;
        },
        bind => {
            if n.c >= 2 { return false; }
            if body_root != 0 && isSmallScalarPackedFillExpr(m, n.b) {
                var da_addr = false;
                var da_aos = false;
                var da_field = false;
                var da_cnt: i64 = 0;
                if isDirectLocalArrayBinding(g, f, m, body_root, n.a, da_addr, da_cnt, da_aos, da_field) && !da_addr {
                    let ch = m.children(n.b);
                    return bodyNoScopeAlloc(g, f, m, ch[0], visited, visited_len, left, body_root) &&
                        bodyNoScopeAlloc(g, f, m, ch[1], visited, visited_len, left, body_root);
                }
            }
            return bodyNoScopeAlloc(g, f, m, n.b, visited, visited_len, left, body_root);
        },
        return_ => { return bodyNoScopeAlloc(g, f, m, n.a, visited, visited_len, left, body_root); },
        break_ => {
            for child in m.children(id) {
                if !bodyNoScopeAlloc(g, f, m, child, visited, visited_len, left, body_root) { return false; }
            }
            return true;
        },
        if_value, if_stmt => {
            return bodyNoScopeAlloc(g, f, m, n.a, visited, visited_len, left, body_root) &&
                bodyNoScopeAlloc(g, f, m, n.b, visited, visited_len, left, body_root) &&
                bodyNoScopeAlloc(g, f, m, n.c, visited, visited_len, left, body_root);
        },
        match_ => {
            for inp in m.matchInputs(id) {
                if !bodyNoScopeAlloc(g, f, m, inp, visited, visited_len, left, body_root) { return false; }
            }
            for arm in m.matchArms(id) {
                if !bodyNoScopeAlloc(g, f, m, arm.guard_, visited, visited_len, left, body_root) ||
                    !bodyNoScopeAlloc(g, f, m, arm.body, visited, visited_len, left, body_root) { return false; }
            }
            return true;
        },
        pattern_bind => {
            return bodyNoScopeAlloc(g, f, m, n.b, visited, visited_len, left, body_root) &&
                bodyNoScopeAlloc(g, f, m, n.c, visited, visited_len, left, body_root);
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            if linfo.kind == core::LoopKind.array {
                let src_ty_id = m.typeOf(linfo.first);
                if src_ty_id == 0 { return false; }
                let src_ty, serr = g.types.lower(m, src_ty_id, f.env);
                if serr != Error.none { g.dropFailure(); return false; }
                match tagOf(g, src_ty) {
                    array, view => {
                        let elem_boxed, eberr = g.types.boxed(g.types.node(src_ty).a);
                        if eberr != Error.none || elem_boxed { return false; }
                    },
                    _ => { return false; },
                }
            }
            for carry in m.loopCarries(id) {
                if !coreTypeUnboxed(g, f.env, m, m.binding(carry.incoming).ty) { return false; }
            }
            return bodyNoScopeAlloc(g, f, m, linfo.first, visited, visited_len, left, body_root) &&
                bodyNoScopeAlloc(g, f, m, linfo.end, visited, visited_len, left, body_root) &&
                bodyNoScopeAlloc(g, f, m, linfo.body, visited, visited_len, left, body_root);
        },
        construct => {
            return coreTypeUnboxed(g, f.env, m, m.typeOf(id)) && bodyNoScopeAlloc(g, f, m, n.b, visited, visited_len, left, body_root);
        },
        product, record => {
            if !coreTypeUnboxed(g, f.env, m, m.typeOf(id)) { return false; }
            for child in m.children(id) {
                if !bodyNoScopeAlloc(g, f, m, child, visited, visited_len, left, body_root) { return false; }
            }
            return true;
        },
        update => {
            let change = m.updateInfo(id);
            let sels = m.updateSelectors(id);
            if sels.len == 0 { return false; }
            if sels[0].kind == core::UpdateKind.index {
                if !coreTypeUnboxed(g, f.env, m, m.typeOf(change.value)) { return false; }
            } else if sels[0].kind == core::UpdateKind.field {
                if !coreTypeUnboxed(g, f.env, m, m.typeOf(change.root)) ||
                    !coreTypeUnboxed(g, f.env, m, m.typeOf(change.value)) { return false; }
            } else {
                return false;
            }
            if !bodyNoScopeAlloc(g, f, m, change.root, visited, visited_len, left, body_root) ||
                !bodyNoScopeAlloc(g, f, m, change.value, visited, visited_len, left, body_root) { return false; }
            for sel in sels {
                if (sel.source_type != 0 && !coreTypeUnboxed(g, f.env, m, sel.source_type)) ||
                    (sel.result_type != 0 && !coreTypeUnboxed(g, f.env, m, sel.result_type)) { return false; }
                if sel.kind == core::UpdateKind.index && !bodyNoScopeAlloc(g, f, m, sel.index, visited, visited_len, left, body_root) { return false; }
            }
            return true;
        },
        project => {
            if isPureScalarProject(g, m, id) { return bodyNoScopeAlloc(g, f, m, n.a, visited, visited_len, left, body_root); }
            let proj = m.projection(n.b);
            let variants = m.projectionVariants(n.b);
            let recv_node = m.types.node(m.typeOf(n.a));
            let recv_tag = recv_node.tag;
            if variants.len != 0 || recv_tag == types::Tag.record || recv_tag == types::Tag.product {
                if !coreTypeUnboxed(g, f.env, m, m.typeOf(id)) { return false; }
                // Direct field projection out of a boxed array element (`pool[idx].local`)
                // is emitted in-place by `tryProjectBoxedArrayElement` without boxing the element.
                let inner = m.node(n.a);
                if inner.tag == core::Tag.array_op && m.arrayOperation(n.a) == collections::Op.get {
                    for ch, ci in m.children(n.a) {
                        if ci == 0 && isConstScalarArrayRef(g, m, ch) { continue; }
                        if !bodyNoScopeAlloc(g, f, m, ch, visited, visited_len, left, body_root) { return false; }
                    }
                    return true;
                }
                if inner.tag == core::Tag.storage {
                    let op_k, ok = ops::opFromCode(inner.c);
                    if ok == err::Error.none && op_k == ops::Op.read {
                        for ch in m.children(n.a) {
                            if !bodyNoScopeAlloc(g, f, m, ch, visited, visited_len, left, body_root) { return false; }
                        }
                        return true;
                    }
                }
                return bodyNoScopeAlloc(g, f, m, n.a, visited, visited_len, left, body_root);
            }
            if types::isNumeric(recv_tag) || recv_tag == types::Tag.boolean || recv_tag == types::Tag.nominal {
                let ident = types::receiverIdentity(recv_node);
                if ident.present {
                    let target, has_target = g.dispatchTarget(m, ident.value, proj.field, types::Operator.none);
                    if has_target && g.hasUnit(target.unit) {
                        var already = false;
                        for vi in 0..visited_len {
                            if visited[vi] == target { already = true; break; }
                        }
                        if already {
                            return bodyNoScopeAlloc(g, f, m, n.a, visited, visited_len, left, body_root);
                        }
                        if visited_len < 16 {
                            let tm .= g.units[target.unit - 1];
                            let tbody .= tm.body(target.binding);
                            if tbody && tbody.is_function && !tbody.runtime && !tbody.exported &&
                                tbody.root != 0 && tbody.scheme.variables.len == 0 &&
                                tbody.scheme.obligations.len == 0 &&
                                tm.bodyParameters(tbody).len == 1 {
                                visited[visited_len] = target;
                                visited_len += 1;
                                if calleeNoScopeAlloc(g, target, tbody.root, visited, visited_len, left) {
                                    return bodyNoScopeAlloc(g, f, m, n.a, visited, visited_len, left, body_root);
                                }
                            }
                        }
                    }
                }
            }
            let sp = m.fieldSpelling(proj.field);
            if sp.present && sp.value == "length" {
                return bodyNoScopeAlloc(g, f, m, n.a, visited, visited_len, left, body_root);
            }
            return false;
        },
        scalar, associated, logical => {
            if n.tag == core::Tag.associated && n.op == core::Op.none { return false; }
            return bodyNoScopeAlloc(g, f, m, n.a, visited, visited_len, left, body_root) &&
                bodyNoScopeAlloc(g, f, m, n.b, visited, visited_len, left, body_root);
        },
        array_op => {
            match m.arrayOperation(id) {
                length => {
                    for child, ci in m.children(id) {
                        if ci == 0 && isConstScalarArrayRef(g, m, child) { continue; }
                        if !bodyNoScopeAlloc(g, f, m, child, visited, visited_len, left, body_root) { return false; }
                    }
                    return true;
                },
                get => {
                    if !coreTypeUnboxed(g, f.env, m, m.typeOf(id)) { return false; }
                    for child, ci in m.children(id) {
                        if ci == 0 && isConstScalarArrayRef(g, m, child) { continue; }
                        if !bodyNoScopeAlloc(g, f, m, child, visited, visited_len, left, body_root) { return false; }
                    }
                    return true;
                },
                simd_load, simd_store, simd_load_u8x16, simd_store_u8x16, simd_load_f64x2, simd_store_f64x2, simd_load_u16x8, simd_store_u16x8, simd_load_u64x2, simd_store_u64x2, load_u32_le, load_u64_le, store_u32_le, store_u64_le => {
                    for child in m.children(id) {
                        if !bodyNoScopeAlloc(g, f, m, child, visited, visited_len, left, body_root) { return false; }
                    }
                    return true;
                },
                _ => { return false; },
            }
        },
        storage => {
            let op_k, ok = ops::opFromCode(n.c);
            if ok != err::Error.none { return false; }
            match op_k {
                length, view, full_view, truncate, reserve => {
                    for child in m.children(id) {
                        if !bodyNoScopeAlloc(g, f, m, child, visited, visited_len, left, body_root) { return false; }
                    }
                    return true;
                },
                read, pop => {
                    if !coreTypeUnboxed(g, f.env, m, m.typeOf(id)) { return false; }
                    for child in m.children(id) {
                        if !bodyNoScopeAlloc(g, f, m, child, visited, visited_len, left, body_root) { return false; }
                    }
                    return true;
                },
                push => {
                    let ch = m.children(id);
                    if ch.len != 2 || !coreTypeUnboxed(g, f.env, m, m.typeOf(ch[1])) { return false; }
                    return bodyNoScopeAlloc(g, f, m, ch[0], visited, visited_len, left, body_root) &&
                        bodyNoScopeAlloc(g, f, m, ch[1], visited, visited_len, left, body_root);
                },
                extend => {
                    let ch = m.children(id);
                    if ch.len != 2 { return false; }
                    let dty, dok = lowerInEnv(g, m, m.typeOf(ch[0]), f.env);
                    if !dok || tagOf(g, dty) != wasmty::Tag.array || g.types.arrayFrozen(dty) { return false; }
                    let elem = g.types.node(dty).a;
                    if elem <= wasmty::unit || elem >= wasmty::never { return false; }
                    return bodyNoScopeAlloc(g, f, m, ch[0], visited, visited_len, left, body_root) &&
                        isNoScopeAllocExtendArg(g, f, m, dty, elem, ch[1], visited, visited_len, left, body_root);
                },
                _ => { return false; },
            }
        },
        apply => {
            if m.node(n.a).tag == core::Tag.project {
                let pn = m.node(n.a);
                let sp = m.fieldSpelling(m.projection(pn.b).field);
                let rnode = m.types.node(m.typeOf(pn.a));
                if sp.present && rnode.tag == types::Tag.array {
                    if sp.value == "push" {
                        return coreTypeUnboxed(g, f.env, m, m.typeOf(n.b)) &&
                            bodyNoScopeAlloc(g, f, m, pn.a, visited, visited_len, left, body_root) &&
                            bodyNoScopeAlloc(g, f, m, n.b, visited, visited_len, left, body_root);
                    }
                    if sp.value == "extend" || sp.value == "extend_view" {
                        let dty, dok = lowerInEnv(g, m, m.typeOf(pn.a), f.env);
                        if dok && tagOf(g, dty) == wasmty::Tag.array && !g.types.arrayFrozen(dty) {
                            let elem = g.types.node(dty).a;
                            if elem > wasmty::unit && elem < wasmty::never {
                                return bodyNoScopeAlloc(g, f, m, pn.a, visited, visited_len, left, body_root) &&
                                    isNoScopeAllocExtendArg(g, f, m, dty, elem, n.b, visited, visited_len, left, body_root);
                            }
                        }
                    }
                    if readsElementMethod(g, m, n.a, f.env) {
                        return coreTypeUnboxed(g, f.env, m, m.typeOf(id)) &&
                            bodyNoScopeAlloc(g, f, m, pn.a, visited, visited_len, left, body_root) &&
                            bodyNoScopeAlloc(g, f, m, n.b, visited, visited_len, left, body_root);
                    }
                } else if rnode.tag == types::Tag.nominal {
                    let ident = types::receiverIdentity(rnode);
                    if ident.present {
                        let target, has_target = g.dispatchTarget(m, ident.value, m.projection(pn.b).field, types::Operator.none);
                        if has_target && g.hasUnit(target.unit) {
                            if !bodyNoScopeAlloc(g, f, m, pn.a, visited, visited_len, left, body_root) ||
                                !bodyNoScopeAlloc(g, f, m, n.b, visited, visited_len, left, body_root) { return false; }
                            for vi in 0..visited_len {
                                if visited[vi] == target { return true; }
                            }
                            if visited_len < 16 {
                                let tm .= g.units[target.unit - 1];
                                let tbody .= tm.body(target.binding);
                                if tbody && tbody.is_function && !tbody.runtime && !tbody.exported &&
                                    tbody.root != 0 && tbody.scheme.variables.len == 0 &&
                                    tbody.scheme.obligations.len == 0 &&
                                    tm.bodyParameters(tbody).len == 2 {
                                    visited[visited_len] = target;
                                    visited_len += 1;
                                    return calleeNoScopeAlloc(g, target, tbody.root, visited, visited_len, left);
                                }
                            }
                        }
                    }
                }
            }
            if m.node(n.a).tag == core::Tag.call {
                let uci = m.call(n.a);
                if uci.arguments.len == 1 {
                    let utgt = g.resolve(m, uci.target);
                    let umatched, _, _ = matchUnwrapOrTarget(g, utgt);
                    if umatched && coreTypeUnboxed(g, f.env, m, m.typeOf(id)) {
                        return bodyNoScopeAlloc(g, f, m, uci.arguments[0], visited, visited_len, left, body_root) &&
                            bodyNoScopeAlloc(g, f, m, n.b, visited, visited_len, left, body_root);
                    }
                }
            }
            if m.node(n.a).tag == core::Tag.apply && m.node(m.node(n.a).a).tag == core::Tag.reference {
                let utgt = g.resolve(m, m.reference(m.node(n.a).a));
                let umatched, _, _ = matchUnwrapOrTarget(g, utgt);
                if umatched && coreTypeUnboxed(g, f.env, m, m.typeOf(id)) {
                    return bodyNoScopeAlloc(g, f, m, m.node(n.a).b, visited, visited_len, left, body_root) &&
                        bodyNoScopeAlloc(g, f, m, n.b, visited, visited_len, left, body_root);
                }
            }
            return false;
        },
        call => {
            let info = m.call(id);
            let target = g.resolve(m, info.target);
            if info.arguments.len == 2 {
                let resolved_ext = followAliasTarget(g, target);
                if g.hasUnit(resolved_ext.unit) {
                    let etm .= g.units[resolved_ext.unit - 1];
                    let ebody .= etm.body(resolved_ext.binding);
                    if ebody && forwardsStorageOp(etm, ebody, ops::Op.extend, 2) {
                        let dty, dok = lowerInEnv(g, m, m.typeOf(info.arguments[0]), f.env);
                        if dok && tagOf(g, dty) == wasmty::Tag.array && !g.types.arrayFrozen(dty) {
                            let elem = g.types.node(dty).a;
                            if elem > wasmty::unit && elem < wasmty::never {
                                return bodyNoScopeAlloc(g, f, m, info.arguments[0], visited, visited_len, left, body_root) &&
                                    isNoScopeAllocExtendArg(g, f, m, dty, elem, info.arguments[1], visited, visited_len, left, body_root);
                            }
                        }
                    }
                    if ebody && forwardsStorageOp(etm, ebody, ops::Op.reserve, 2) {
                        return bodyNoScopeAlloc(g, f, m, info.arguments[0], visited, visited_len, left, body_root) &&
                            bodyNoScopeAlloc(g, f, m, info.arguments[1], visited, visited_len, left, body_root);
                    }
                }
                let umatched, _, _ = matchUnwrapOrTarget(g, target);
                if umatched && coreTypeUnboxed(g, f.env, m, m.typeOf(id)) {
                    return bodyNoScopeAlloc(g, f, m, info.arguments[0], visited, visited_len, left, body_root) &&
                        bodyNoScopeAlloc(g, f, m, info.arguments[1], visited, visited_len, left, body_root);
                }
            }
            for arg in info.arguments {
                if !bodyNoScopeAlloc(g, f, m, arg, visited, visited_len, left, body_root) { return false; }
            }
            if scratchScalarCallee(g, m, info) { return true; }
            for vi in 0..visited_len {
                if visited[vi] == target { return true; }
            }
            if visited_len >= 16 || !g.hasUnit(target.unit) { return false; }
            let tm .= g.units[target.unit - 1];
            let tbody .= tm.body(target.binding);
            if !tbody || !tbody.is_function || tbody.runtime || tbody.exported || tbody.root == 0 { return false; }
            if tm.bodyParameters(tbody).len != info.arguments.len { return false; }
            if tbody.scheme.variables.len != 0 {
                let inner = scratchReturned(tm, unwrapSingleBody(tm, tbody.root));
                if inner != 0 && tm.node(inner).tag == core::Tag.array_op {
                    match tm.arrayOperation(inner) {
                        simd_load, simd_store, simd_load_u8x16, simd_store_u8x16, simd_load_f64x2, simd_store_f64x2, simd_load_u16x8, simd_store_u16x8, simd_load_u64x2, simd_store_u64x2, load_u32_le, load_u64_le, store_u32_le, store_u64_le => {
                            return true;
                        },
                        _ => {},
                    }
                }
                return false;
            }
            visited[visited_len] = target;
            visited_len += 1;
            return calleeNoScopeAlloc(g, target, tbody.root, visited, visited_len, left);
        },
        _ => { return false; },
    }
}


fn pushWorkerResult(g: Generator&, f: Fn&, value: Val) {
    let spec = g.s.worker_specs[f.worker_spec];
    if spec.drop_param == 0xff {
        push(g, value);
        if spec.checked_return {
            let s0 = w(g, value, 0);
            let s1 = w(g, value, 1);
            let wm = findWorkerM(g, f, s0, s1);
            let cg = if wm >= 0 { -1 } else { findCheckedGrow(f, s0, s1) };
            if wm >= 0 {
                lget(g, g.s.worker_facts[wm].entry);
            } else if cg >= 0 {
                lget(g, checkedEntry(g, f, cg));
            } else if !mayFork(g, f) {
                emitOwnerEntryUnchecked(g, s0);
            } else {
                lget(g, ensureCheckedGrow(g, f, value));
            }
        }
        return;
    }
    let dstart = spec.drop_word_start as i64;
    for at in 0..(value.len as i64) {
        if at == dstart || at == dstart + 1 { continue; }
        lget(g, w(g, value, at));
    }
}

fn popWorkerResult(g: Generator&, f: Fn&, full_ty: Ty, drop_word_start: u32, drop_handle: Val, id: u32) -> Val, Error {
    let kinds, err = g.types.layout(full_ty);
    if err != Error.none { return neverVal(), g.typeFailure(g.units[f.unit - 1], id); }
    let dstart = drop_word_start as i64;
    let start = g.s.words.len as u32;
    for kind, at in kinds {
        if at == dstart {
            g.s.words.push(w(g, drop_handle, 0));
        } else if at == dstart + 1 {
            g.s.words.push(w(g, drop_handle, 1));
        } else {
            let loc = local(g, f, kind);
            g.s.words.push(loc);
        }
    }
    var at = kinds.len;
    while at > 0 {
        at -= 1;
        if at == dstart || at == dstart + 1 { continue; }
        lset(g, g.s.words[start + at]);
    }
    return Val { full_ty, start, kinds.len as u32 }, Error.none;
}

recursive fn collectSameSigCalls(
    g: const Generator&,
    m: const Module&,
    id: u32,
    param_count: i64,
    out: u32[8]&,
    out_len: i64&,
    budget: i64&,
) {
    if id == 0 || (id as i64) >= m.nodes.len || budget <= 0 { return; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        suite, block_, product, record, array, array_op, storage, break_ => {
            for ch in m.children(id) { collectSameSigCalls(g, m, ch, param_count, out, out_len, budget); }
        },
        bind, construct => { collectSameSigCalls(g, m, n.b, param_count, out, out_len, budget); },
        return_, project, result_associated => { collectSameSigCalls(g, m, n.a, param_count, out, out_len, budget); },
        scalar, logical, associated, apply => {
            collectSameSigCalls(g, m, n.a, param_count, out, out_len, budget);
            collectSameSigCalls(g, m, n.b, param_count, out, out_len, budget);
        },
        pattern_bind => {
            collectSameSigCalls(g, m, n.b, param_count, out, out_len, budget);
            collectSameSigCalls(g, m, n.c, param_count, out, out_len, budget);
        },
        if_stmt, if_value => {
            collectSameSigCalls(g, m, n.a, param_count, out, out_len, budget);
            collectSameSigCalls(g, m, n.b, param_count, out, out_len, budget);
            collectSameSigCalls(g, m, n.c, param_count, out, out_len, budget);
        },
        match_ => {
            for inp in m.matchInputs(id) { collectSameSigCalls(g, m, inp, param_count, out, out_len, budget); }
            for arm in m.matchArms(id) {
                collectSameSigCalls(g, m, arm.guard_, param_count, out, out_len, budget);
                collectSameSigCalls(g, m, arm.body, param_count, out, out_len, budget);
            }
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            collectSameSigCalls(g, m, linfo.first, param_count, out, out_len, budget);
            collectSameSigCalls(g, m, linfo.end, param_count, out, out_len, budget);
            collectSameSigCalls(g, m, linfo.body, param_count, out, out_len, budget);
        },
        update => {
            let uinfo = m.updateInfo(id);
            collectSameSigCalls(g, m, uinfo.root, param_count, out, out_len, budget);
            collectSameSigCalls(g, m, uinfo.value, param_count, out, out_len, budget);
            for sel in m.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index { collectSameSigCalls(g, m, sel.index, param_count, out, out_len, budget); }
            }
        },
        call => {
            let info = m.call(id);
            for arg in info.arguments { collectSameSigCalls(g, m, arg, param_count, out, out_len, budget); }
            let resolved = g.resolve(m, info.target);
            if resolved.unit == m.unit && info.arguments.len == param_count {
                let b .= m.body(resolved.binding);
                if b && b.is_function && !b.exported && b.scheme.variables.len == 0 && m.bodyParameters(b).len == param_count {
                    var exists = false;
                    for i in 0..out_len { if out[i] == resolved.binding { exists = true; break; } }
                    if !exists && out_len < 8 {
                        out[out_len] = resolved.binding;
                        out_len += 1;
                    }
                }
            }
        },
        _ => {},
    }
}

fn sccMemberIndex(spec: const emit::WorkerSpec&, target: BindingRef) -> i64 {
    if target.unit != spec.unit { return -1; }
    for si in 0..(spec.scc_len as i64) {
        if spec.scc_bindings[si] == target.binding { return si; }
    }
    return -1;
}

// True when an inlined helper body only performs operations compatible with
// Mode-3 `WorkerM` (`entry_ptr` instead of `(slot, gen)`): scalar/control/update
// ops plus `read`/`length`/`push` (NOT `reserve`/`extend`/`pop`/`truncate`/`copy`).
recursive fn bodyOnlyUsesWorkerMOps(g: Generator&, m: const Module&, id: u32, budget: i64&) -> bool {
    if id == 0 { return true; }
    if budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        constant, reference, panic, break_ => { return true; },
        suite, block_, product, record, array => {
            for ch in m.children(id) { if !bodyOnlyUsesWorkerMOps(g, m, ch, budget) { return false; } }
            return true;
        },
        bind, construct => { return bodyOnlyUsesWorkerMOps(g, m, n.b, budget); },
        pattern_bind => {
            return bodyOnlyUsesWorkerMOps(g, m, n.b, budget) && bodyOnlyUsesWorkerMOps(g, m, n.c, budget);
        },
        return_, project, result_associated => { return bodyOnlyUsesWorkerMOps(g, m, n.a, budget); },
        scalar, logical, associated => {
            return bodyOnlyUsesWorkerMOps(g, m, n.a, budget) && bodyOnlyUsesWorkerMOps(g, m, n.b, budget);
        },
        call => {
            let info = m.call(id);
            for arg in info.arguments {
                match m.types.node(m.typeOf(arg)).tag {
                    unit, boolean, unsigned8, signed8, unsigned16, signed16, unsigned32, signed32, unsigned64, signed64, floating32, floating64 => {},
                    _ => { return false; },
                }
                if !bodyOnlyUsesWorkerMOps(g, m, arg, budget) { return false; }
            }
            return true;
        },
        apply => {
            if m.node(n.a).tag == core::Tag.project {
                let sp = m.fieldSpelling(m.projection(m.node(n.a).b).field);
                if sp.present && (sp.value == "push" || readsElementMethod(g, m, n.a) || sp.value == "length") {
                    return bodyOnlyUsesWorkerMOps(g, m, n.a, budget) && bodyOnlyUsesWorkerMOps(g, m, n.b, budget);
                }
            }
            return false;
        },
        storage => {
            let op_k, ok = ops::opFromCode(n.c);
            if ok != err::Error.none { return false; }
            if op_k != ops::Op.read &&
                op_k != ops::Op.length &&
                op_k != ops::Op.push &&
                op_k != ops::Op.index &&
                op_k != ops::Op.index_value {
                return false;
            }
            for ch in m.children(id) { if !bodyOnlyUsesWorkerMOps(g, m, ch, budget) { return false; } }
            return true;
        },
        array_op => {
            let aop = m.arrayOperation(id);
            let ch = m.children(id);
            match aop {
                get, length, simd_load, simd_store, simd_load_u8x16, simd_store_u8x16, simd_load_f64x2, simd_store_f64x2, simd_load_u16x8, simd_store_u16x8, simd_load_u64x2, simd_store_u64x2, load_u32_le, load_u64_le, store_u32_le, store_u64_le => {},
                fill => {
                    if ch.len != 2 { return false; }
                    match m.types.node(m.typeOf(ch[1])).tag {
                        unit, boolean, unsigned8, signed8, unsigned16, signed16, unsigned32, signed32, unsigned64, signed64, floating32, floating64 => {},
                        _ => { return false; },
                    }
                },
                _ => { return false; },
            }
            for c in ch { if !bodyOnlyUsesWorkerMOps(g, m, c, budget) { return false; } }
            return true;
        },
        update => {
            let uinfo = m.updateInfo(id);
            if !bodyOnlyUsesWorkerMOps(g, m, uinfo.root, budget) || !bodyOnlyUsesWorkerMOps(g, m, uinfo.value, budget) { return false; }
            for sel in m.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index && !bodyOnlyUsesWorkerMOps(g, m, sel.index, budget) { return false; }
            }
            return true;
        },
        if_stmt, if_value => {
            return bodyOnlyUsesWorkerMOps(g, m, n.a, budget) &&
                bodyOnlyUsesWorkerMOps(g, m, n.b, budget) &&
                bodyOnlyUsesWorkerMOps(g, m, n.c, budget);
        },
        match_ => {
            for inp in m.matchInputs(id) { if !bodyOnlyUsesWorkerMOps(g, m, inp, budget) { return false; } }
            for arm in m.matchArms(id) {
                if !bodyOnlyUsesWorkerMOps(g, m, arm.guard_, budget) || !bodyOnlyUsesWorkerMOps(g, m, arm.body, budget) { return false; }
            }
            return true;
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            return bodyOnlyUsesWorkerMOps(g, m, linfo.first, budget) &&
                bodyOnlyUsesWorkerMOps(g, m, linfo.end, budget) &&
                bodyOnlyUsesWorkerMOps(g, m, linfo.body, budget);
        },
        _ => { return false; },
    }
}

// True when `target` is guaranteed to be inlined by `inlineSmall` at worker
// body depth 0 (including under `--tail-calls`), is monomorphic with zero
// obligations, returns an unboxed non-function concrete type, and only
// performs WorkerR/WorkerM-compatible array operations.
fn canInlineWorkerHelper(g: Generator&, target: BindingRef, arg_count: i64) -> bool {
    if !g.hasUnit(target.unit) || arg_count > 16 { return false; }
    if requiresEvidence(g, target) { return false; }
    if !canInlineTarget(g, target, 0) { return false; }
    let tm .= g.units[target.unit - 1];
    let tbody .= tm.body(target.binding);
    if !tbody || !tbody.is_function || tbody.exported || tbody.runtime { return false; }
    if tm.bodyParameters(tbody).len != arg_count { return false; }
    if tbody.scheme.variables.len != 0 || tbody.scheme.obligations.len != 0 { return false; }
    if wasm::tailCallsEnabled() {
        var cbud: i64 = 64;
        if bodyContainsCall(tm, tbody.root, cbud) { return false; }
    }
    let fn_ty, ferr = g.types.lower(tm, tm.binding(target.binding).ty, Env {});
    if ferr != Error.none { g.dropFailure(); return false; }
    var ret_ty = fn_ty;
    for _ in 0..arg_count {
        if tagOf(g, ret_ty) != wasmty::Tag.function { return false; }
        ret_ty = g.types.node(ret_ty).b;
    }
    if !g.types.concrete(fn_ty, 0) || !g.types.concrete(ret_ty, 0) { return false; }
    let rtag = tagOf(g, ret_ty);
    if rtag == wasmty::Tag.never || rtag == wasmty::Tag.function { return false; }
    let boxed_ret, berr = g.types.boxed(ret_ty);
    if berr != Error.none { g.dropFailure(); return false; }
    if boxed_ret && !canInlineTarget(g, target, 2) { return false; }
    var wbud: i64 = 320;
    return bodyOnlyUsesWorkerMOps(g, tm, tbody.root, wbud);
}

// Check whether non-inlined `target` (e.g. `@[cold]` or `@[noinline]`) qualifies for an
// external Mode-1 (read-only borrow, `want_mode == 1`) or Mode-2 (mutable non-resizing own
// pass-through, `want_mode == 2`, returning the array at `want_ret_pos`: -1 sole / >=0 tuple)
// worker on parameter `matched_arg`.
recursive fn analyzeExternalWorkerCallArg(
    g: Generator&,
    spec: const emit::WorkerSpec&,
    target: BindingRef,
    arg_count: i64,
    matched_arg: i64,
    want_mode: u8,
    want_ret_pos: i64,
) -> bool {
    if spec.param_count == 0xff { return false; }
    if (g.s.rt_has_fork || (g.s.has_rt && g.s.rt.has_fork)) && !isBodyForkFree(g, target.unit, target.binding) { return false; }
    if !g.hasUnit(target.unit) || sccMemberIndex(spec, target) >= 0 { return false; }
    if arg_count <= 0 || arg_count > 16 || matched_arg < 0 || matched_arg >= arg_count { return false; }
    if requiresEvidence(g, target) { return false; }
    if canInlineTarget(g, target, 0) { return false; }
    let tm .= g.units[target.unit - 1];
    let tbody .= tm.body(target.binding);
    if !tbody || !tbody.is_function || tbody.exported || tbody.runtime { return false; }
    if tm.bodyParameters(tbody).len != arg_count { return false; }
    if tbody.scheme.variables.len != 0 || tbody.scheme.obligations.len != 0 { return false; }
    // Ensure `target` is non-recursive (single-member SCC, compatible with view-only specializations).
    if !g.s.ls_ready || g.s.recursive_globals.contains(emit::key64(target.unit, target.binding)) {
        var calls: u32[8] = [0; 8];
        var calls_len: i64 = 0;
        var cbud: i64 = 512;
        collectSameSigCalls(g, tm, tbody.root, arg_count, calls, calls_len, cbud);
        if cbud <= 0 || calls_len > 0 { return false; }
    }
    let fn_ty, ferr = g.types.lower(tm, tm.binding(target.binding).ty, Env {});
    if ferr != Error.none { g.dropFailure(); return false; }
    var param_tys: Ty[16] = [0; 16];
    var cur_ty = fn_ty;
    for pi in 0..arg_count {
        if tagOf(g, cur_ty) != wasmty::Tag.function { return false; }
        param_tys[pi] = g.types.node(cur_ty).a;
        cur_ty = g.types.node(cur_ty).b;
    }
    let res_ty = cur_ty;
    if !g.types.concrete(fn_ty, 0) || !g.types.concrete(res_ty, 0) { return false; }
    if tagOf(g, res_ty) == wasmty::Tag.never { return false; }
    let pty = param_tys[matched_arg];
    if tagOf(g, pty) != wasmty::Tag.array { return false; }
    let elem_holds, herr = g.contentsHoldMemory(g.types.node(pty).a);
    if herr != Error.none || elem_holds { return false; }

    let own_mask = tm.binding(target.binding).capability_parameters.own;
    let is_own = ((own_mask >> (matched_arg as u64)) & 1) != 0;
    if want_mode == 1 && is_own { return false; }
    if want_mode == 2 {
        if !is_own || g.types.arrayFrozen(pty) ||
            storage::isShared(tm.types, tm.binding(tm.bodyParameters(tbody)[matched_arg].binding).ty) { return false; }
        // Must be the first `own` plain-element array param so `chosen_drop` picks `matched_arg`.
        for prev in 0..matched_arg {
            if ((own_mask >> (prev as u64)) & 1) != 0 && tagOf(g, param_tys[prev]) == wasmty::Tag.array {
                let ph, pherr = g.contentsHoldMemory(g.types.node(param_tys[prev]).a);
                if pherr == Error.none && !ph { return false; }
            }
        }
        // Verify result layout puts `pty` at `want_ret_pos` (same check as `analyzeWorkerSCC`).
        var ret_ok = false;
        if want_ret_pos == -1 {
            ret_ok = res_ty == pty;
        } else if want_ret_pos >= 0 && tagOf(g, res_ty) == wasmty::Tag.tuple {
            let res_boxed, rberr = g.types.boxed(res_ty);
            if rberr != Error.none { g.dropFailure(); }
            else if !res_boxed {
                let tn = g.types.node(res_ty);
                if want_ret_pos < (tn.b as i64) && g.types.words[tn.a + want_ret_pos] == pty {
                    ret_ok = true;
                }
            }
        }
        if !ret_ok { return false; }
    }

    // If an unspecialized instance was already emitted, confirm it registered a matching worker.
    let probe_key = emit::InstanceKey { emit::InstanceKind.named, target.unit, target.binding, fn_ty, 0, 0 };
    let probe_inst, probe_found = g.find(probe_key);
    if probe_found && g.s.instances[probe_inst].emitted {
        let ew, has_w = g.s.worker_map.get(probe_inst as u64);
        if !has_w || ew == 0 { return false; }
        let tsp = g.s.worker_specs[(ew - 1) as i64];
        if tsp.param_modes[matched_arg] != want_mode { return false; }
        if want_mode == 2 && (tsp.drop_param != (matched_arg as u8) || (tsp.drop_ret_pos as i64) != want_ret_pos) { return false; }
        return true;
    }

    // Scan `tbody.root` with `param_count = 0xff` sentinel to forbid nested external-callee recursion.
    var tmp_spec = emit::WorkerSpec { unit: target.unit, scc_len: 1, param_count: 0xff, .. };
    tmp_spec.scc_bindings[0] = target.binding;
    let footprint = parameterFootprint(g, tm, tmp_spec, matched_arg, pty, is_own, tbody, -2);
    if footprint.unknown { return false; }
    let written = footprint.writes;
    let resized = footprint.resizes;
    let ret_pos = footprint.return_slot;
    if want_mode == 1 {
        return !written && !resized && (ret_pos == -2 || ret_pos == -4) &&
            requiredByConsumer(g, tm, tbody, matched_arg, pty, res_ty);
    }
    return !resized && ret_pos == want_ret_pos;
}

// Shared by cross-component borrow checks and SCC worker selection.
// A stable alias set is required even if no write has been seen yet.
struct ParameterFootprint {
    unknown: bool = true,
    writes: bool = false,
    resizes: bool = false,
    return_slot: i64 = -2,
}

recursive fn parameterFootprint(g: Generator&, m: const Module&, spec: const emit::WorkerSpec&,
        pi: i64, pty: Ty, own: bool, body: const core::Body&, previous: i64) -> ParameterFootprint {
    var result = ParameterFootprint {};
    var same: u32[64] = [0; 64];
    var count: i64 = 0;
    addBindingSet(same, count, m.bodyParameters(body)[pi].binding);
    var exhausted = true;
    for iter in 0..6 {
        var changed = false;
        var left: i64 = 2048;
        var escapes = false;
        result.return_slot = previous;
        scanSccParamAliases(g, m, spec, pi, pty, own, body.root, same, count, changed,
            result.writes, result.resizes, escapes, result.return_slot, left);
        if left <= 0 || count >= 64 { break; }
        if changed { continue; }
        exhausted = false;
        if escapes { break; }
        var verify: i64 = 1024;
        result.unknown = !verifySccParamLoopCarries(m, body.root, same, count, verify);
        exhausted = verify <= 0;
        if exhausted { result.unknown = true; }
        break;
    }
    if wasm::reportAllocEnabled() && !g.s.parallel_readonly {
        var line: u8[>..] = [];
        line.append("footprint: unit="); appendU32Dec(line, m.unit);
        line.append(" offset="); appendU32Dec(line, m.span(body.root).start);
        line.append(" parameter="); appendU32Dec(line, pi as u32);
        line.append(" aliases="); appendU32Dec(line, count as u32);
        line.append(" members="); appendU32Dec(line, spec.scc_len);
        if result.unknown { line.append(if exhausted { " outcome=budget" } else { " outcome=escape-or-unsupported" }); }
        else {
            line.append(" outcome=bounded");
            line.append(if result.writes { " write=possible" } else { " write=absent" });
            line.append(if result.resizes { " resize=possible" } else { " resize=absent" });
            if result.return_slot == -1 { line.append(" result=owner"); }
            else if result.return_slot >= 0 { line.append(" result_field="); appendU32Dec(line, result.return_slot as u32); }
            else { line.append(" result=unconfirmed"); }
        }
        line.push('\n'); wasm::emitAllocReport(line[..]);
    }
    return result;
}

// All recursive edges must carry this parameter or a tracked alias.
// In particular a tail jump rebinds worker locals directly. An arbitrary
// owner handle cannot replace a worker's base/length or checked entry.
// Track aliases and classify every use of array parameter `pi` across one SCC member.
// `ret_pos`: -2 = unknown yet, -1 = sole return, 0..7 = tuple element index, -3 = conflict/not returned.
recursive fn scanSccParamAliases(
    g: Generator&,
    m: const Module&,
    spec: const emit::WorkerSpec&,
    pi: i64,
    pty: Ty,
    own_param: bool,
    id: u32,
    same: u32[64]&,
    same_len: i64&,
    changed: bool&,
    written: bool&,
    resized: bool&,
    escaped: bool&,
    ret_pos: i64&,
    budget: i64&,
) {
    if id == 0 || escaped { return; }
    if budget <= 0 { escaped = true; return; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        constant, panic => {},
        reference => {
            // Bare reference in value position escapes unless handled by parent!
            let b = localRef(m, id);
            if b != 0 && inBindingSet(same, same_len, b) { escaped = true; }
        },
        suite, block_ => {
            for ch in m.children(id) {
                scanSccParamAliases(g, m, spec, pi, pty, own_param, ch, same, same_len, changed, written, resized, escaped, ret_pos, budget);
            }
        },
        bind => {
            if n.c >= 2 {
                scanSccParamAliases(g, m, spec, pi, pty, own_param, n.b, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                return;
            }
            let rhs = n.b;
            let rn = m.node(rhs);
            // Direct alias copy `let x = p`
            if rn.tag == core::Tag.reference {
                let rb = localRef(m, rhs);
                if rb != 0 && inBindingSet(same, same_len, rb) {
                    if !inBindingSet(same, same_len, n.a) { addBindingSet(same, same_len, n.a); changed = true; }
                    return;
                }
            }
            // Indexed update `p[i] := v`
            if rn.tag == core::Tag.update {
                let uinfo = m.updateInfo(rhs);
                let sels = m.updateSelectors(rhs);
                let rb = localRef(m, uinfo.root);
                if rb != 0 && inBindingSet(same, same_len, rb) {
                    if sels.len > 0 && sels[0].kind == core::UpdateKind.index {
                        written = true;
                        for sel in sels {
                            if sel.kind == core::UpdateKind.index {
                                scanSccParamAliases(g, m, spec, pi, pty, own_param, sel.index, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                            }
                        }
                        scanSccParamAliases(g, m, spec, pi, pty, own_param, uinfo.value, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                        if !inBindingSet(same, same_len, n.a) { addBindingSet(same, same_len, n.a); changed = true; }
                        return;
                    }
                    escaped = true;
                    return;
                }
            }
            // `@storage.push p val`
            if rn.tag == core::Tag.storage {
                let op_k, ok = ops::opFromCode(rn.c);
                if ok == err::Error.none && op_k == ops::Op.push {
                    let ch = m.children(rhs);
                    if ch.len == 2 && inBindingSet(same, same_len, localRef(m, ch[0])) {
                        written = true;
                        resized = true;
                        scanSccParamAliases(g, m, spec, pi, pty, own_param, ch[1], same, same_len, changed, written, resized, escaped, ret_pos, budget);
                        if !inBindingSet(same, same_len, n.a) { addBindingSet(same, same_len, n.a); changed = true; }
                        return;
                    }
                }
            }
            // `p.push val`
            if rn.tag == core::Tag.apply && m.node(rn.a).tag == core::Tag.project {
                let pn = m.node(rn.a);
                let sp = m.fieldSpelling(m.projection(pn.b).field);
                if sp.present && sp.value == "push" && inBindingSet(same, same_len, localRef(m, pn.a)) {
                    written = true;
                    resized = true;
                    scanSccParamAliases(g, m, spec, pi, pty, own_param, rn.b, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                    if !inBindingSet(same, same_len, n.a) { addBindingSet(same, same_len, n.a); changed = true; }
                    return;
                }
            }
            // Direct `@simd.store* p idx vec`
            if rn.tag == core::Tag.array_op {
                let aop = m.arrayOperation(rhs);
                let is_sstore = aop == collections::Op.simd_store ||
                    aop == collections::Op.simd_store_u8x16 ||
                    aop == collections::Op.simd_store_f64x2 ||
                    aop == collections::Op.simd_store_u16x8 ||
                    aop == collections::Op.simd_store_u64x2 ||
                    aop == collections::Op.store_u32_le ||
                    aop == collections::Op.store_u64_le;
                let ch = m.children(rhs);
                if is_sstore && ch.len >= 3 && inBindingSet(same, same_len, localRef(m, ch[0])) {
                    written = true;
                    for ci in 1..ch.len {
                        scanSccParamAliases(g, m, spec, pi, pty, own_param, ch[ci], same, same_len, changed, written, resized, escaped, ret_pos, budget);
                    }
                    if !inBindingSet(same, same_len, n.a) { addBindingSet(same, same_len, n.a); changed = true; }
                    return;
                }
            }
            // Sole-return SCC call `p := self_or_peer ... p ...`, or sole-return inlined helper (`p := emit_uint self v`),
            // or 1-op std/simd store wrapper (`p := simd.store_u8x16 idx vec self`).
            if rn.tag == core::Tag.call {
                let is_simd_w, arr_arg, _, _ = extractSimdOpArgs(g, m, rhs);
                if is_simd_w && own_param && m.types.node(m.typeOf(rhs)).tag == types::Tag.array &&
                    inBindingSet(same, same_len, localRef(m, arr_arg)) {
                    written = true;
                    let info_s = m.call(rhs);
                    for arg in info_s.arguments {
                        if arg == arr_arg { continue; }
                        scanSccParamAliases(g, m, spec, pi, pty, own_param, arg, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                    }
                    if !inBindingSet(same, same_len, n.a) { addBindingSet(same, same_len, n.a); changed = true; }
                    return;
                }
                let info = m.call(rhs);
                let target = g.resolve(m, info.target);
                if sccMemberIndex(spec, target) >= 0 {
                    if pi >= info.arguments.len || !inBindingSet(same, same_len, localRef(m, info.arguments[pi])) {
                        escaped = true;
                        return;
                    }
                    for arg, ai in info.arguments {
                        if ai == pi { continue; }
                        scanSccParamAliases(g, m, spec, pi, pty, own_param, arg, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                    }
                    if m.types.node(m.typeOf(rhs)).tag == types::Tag.array {
                        if !inBindingSet(same, same_len, n.a) { addBindingSet(same, same_len, n.a); changed = true; }
                        return;
                    }
                    // Otherwise handled via pattern_bind or non-returning Mode R!
                    return;
                }
                if own_param && m.types.node(m.typeOf(rhs)).tag == types::Tag.array {
                    var matched_arg: i64 = -1;
                    var multi_match = false;
                    for arg, ai in info.arguments {
                        if inBindingSet(same, same_len, localRef(m, arg)) {
                            if matched_arg >= 0 { multi_match = true; break; }
                            matched_arg = ai;
                        }
                    }
                    if multi_match { escaped = true; return; }
                    if matched_arg >= 0 && canInlineWorkerHelper(g, target, info.arguments.len) {
                        for arg, ai in info.arguments {
                            if ai == matched_arg { continue; }
                            scanSccParamAliases(g, m, spec, pi, pty, own_param, arg, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                        }
                        let tm .= g.units[target.unit - 1];
                        let tbody .= tm.body(target.binding);
                        if tbody {
                            let tparams = tm.bodyParameters(tbody);
                            if calleeReturnsParamHandle(g, tm, tbody.root, tparams[matched_arg].binding, 0) {
                                var hbud: i64 = 256;
                                if !noStorageResize(g, tm, tbody.root, hbud) { written = true; resized = true; }
                                else { written = true; }
                                if !inBindingSet(same, same_len, n.a) { addBindingSet(same, same_len, n.a); changed = true; }
                                return;
                            }
                            escaped = true;
                            return;
                        }
                    } else if matched_arg >= 0 && analyzeExternalWorkerCallArg(g, spec, target, info.arguments.len, matched_arg, 2, -1) {
                        for arg, ai in info.arguments {
                            if ai == matched_arg { continue; }
                            scanSccParamAliases(g, m, spec, pi, pty, own_param, arg, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                        }
                        written = true;
                        if !inBindingSet(same, same_len, n.a) { addBindingSet(same, same_len, n.a); changed = true; }
                        return;
                    }
                }
            }
            // Value-level `if` returning `same` or `same.push(...)` on both arms (e.g. `let p3 = if c then p2.push a else p2.push b`).
            if rn.tag == core::Tag.if_value && m.types.node(m.typeOf(rhs)).tag == types::Tag.array {
                var arm_ok = true;
                var arm_hit = false;
                var arm_written = false;
                var arm_resized = false;
                let arms: u32[2] = [rn.b, rn.c];
                for ai in 0..2 {
                    var cur_arm = arms[ai];
                    for step in 0..4 {
                        let an = m.node(cur_arm);
                        if (an.tag == core::Tag.block_ || an.tag == core::Tag.suite) && an.b == 1 {
                            cur_arm = m.children(cur_arm)[0];
                        } else { break; }
                    }
                    let an = m.node(cur_arm);
                    if an.tag == core::Tag.reference && inBindingSet(same, same_len, localRef(m, cur_arm)) {
                        arm_hit = true;
                    } else if an.tag == core::Tag.storage {
                        let op_k, ok = ops::opFromCode(an.c);
                        let ch = m.children(cur_arm);
                        if ok == err::Error.none && op_k == ops::Op.push && ch.len == 2 &&
                            inBindingSet(same, same_len, localRef(m, ch[0])) {
                            arm_hit = true;
                            arm_written = true;
                            arm_resized = true;
                        } else { arm_ok = false; break; }
                    } else if an.tag == core::Tag.apply && m.node(an.a).tag == core::Tag.project {
                        let pn = m.node(an.a);
                        let sp = m.fieldSpelling(m.projection(pn.b).field);
                        if sp.present && sp.value == "push" && inBindingSet(same, same_len, localRef(m, pn.a)) {
                            arm_hit = true;
                            arm_written = true;
                            arm_resized = true;
                        } else { arm_ok = false; break; }
                    } else {
                        arm_ok = false;
                        break;
                    }
                }
                if arm_ok && arm_hit {
                    scanSccParamAliases(g, m, spec, pi, pty, own_param, rn.a, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                    for ai in 0..2 {
                        var cur_arm = arms[ai];
                        for step in 0..4 {
                            let an = m.node(cur_arm);
                            if (an.tag == core::Tag.block_ || an.tag == core::Tag.suite) && an.b == 1 {
                                cur_arm = m.children(cur_arm)[0];
                            } else { break; }
                        }
                        let an = m.node(cur_arm);
                        if an.tag == core::Tag.storage {
                            let ch = m.children(cur_arm);
                            scanSccParamAliases(g, m, spec, pi, pty, own_param, ch[1], same, same_len, changed, written, resized, escaped, ret_pos, budget);
                        } else if an.tag == core::Tag.apply {
                            scanSccParamAliases(g, m, spec, pi, pty, own_param, an.b, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                        }
                    }
                    if arm_written { written = true; }
                    if arm_resized { resized = true; }
                    if !inBindingSet(same, same_len, n.a) { addBindingSet(same, same_len, n.a); changed = true; }
                    return;
                }
            }
            scanSccParamAliases(g, m, spec, pi, pty, own_param, rhs, same, same_len, changed, written, resized, escaped, ret_pos, budget);
        },
        pattern_bind => {
            let rhs = n.b;
            let rn = m.node(rhs);
            let pat = m.pattern(n.a);
            if pat.tag == core::PatternTag.product && rn.tag == core::Tag.call {
                let info = m.call(rhs);
                let target = g.resolve(m, info.target);
                let pchildren = m.patternChildren(n.a);
                // Tuple destructuring of an SCC call: `let (p1, l) = build_tree p (d - 1)`
                if sccMemberIndex(spec, target) >= 0 {
                    if pi >= info.arguments.len || !inBindingSet(same, same_len, localRef(m, info.arguments[pi])) {
                        escaped = true;
                        return;
                    }
                    for arg, ai in info.arguments {
                        if ai == pi { continue; }
                        scanSccParamAliases(g, m, spec, pi, pty, own_param, arg, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                    }
                    // If return element `ei` has array type matching param `pi`, track it as alias (ret_pos verified at return_ sites).
                    if own_param {
                        if ret_pos >= 0 && ret_pos < pchildren.len && m.pattern(pchildren[ret_pos]).tag == core::PatternTag.bind {
                            let nb = m.pattern(pchildren[ret_pos]).a;
                            if !inBindingSet(same, same_len, nb) { addBindingSet(same, same_len, nb); changed = true; }
                        } else if ret_pos == -2 {
                            for pc, pci in pchildren {
                                if m.pattern(pc).tag == core::PatternTag.bind {
                                    let nb = m.pattern(pc).a;
                                    let nb_ty, nb_err = g.types.lower(m, m.binding(nb).ty, Env {});
                                    if nb_err == Error.none && nb_ty == pty {
                                        if !inBindingSet(same, same_len, nb) { addBindingSet(same, same_len, nb); changed = true; }
                                        break;
                                    } else if nb_err != Error.none {
                                        g.dropFailure();
                                    }
                                }
                            }
                        }
                    }
                    scanSccParamAliases(g, m, spec, pi, pty, own_param, n.c, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                    return;
                }
                // Tuple destructuring of an inlined helper or non-inlined Mode-2 worker
                // (e.g. `let (t1, l1) = push_ch text tlen ch` or `@[cold]` pass-through).
                if m.types.node(m.typeOf(rhs)).tag != types::Tag.never {
                    var matched_arg: i64 = -1;
                    var multi_match = false;
                    for arg, ai in info.arguments {
                        if inBindingSet(same, same_len, localRef(m, arg)) {
                            if matched_arg >= 0 { multi_match = true; break; }
                            matched_arg = ai;
                        }
                    }
                    if multi_match { escaped = true; return; }
                    if matched_arg >= 0 && canInlineWorkerHelper(g, target, info.arguments.len) {
                        for arg, ai in info.arguments {
                            if ai == matched_arg { continue; }
                            scanSccParamAliases(g, m, spec, pi, pty, own_param, arg, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                        }
                        let tm .= g.units[target.unit - 1];
                        let tbody .= tm.body(target.binding);
                        if tbody {
                            let tparams = tm.bodyParameters(tbody);
                            var found_ret: i64 = -1;
                            for pc, pci in pchildren {
                                if m.pattern(pc).tag == core::PatternTag.bind &&
                                    calleeReturnsParamAt(g, tm, tbody.root, tparams[matched_arg].binding, pci, 0) {
                                    found_ret = pci;
                                    let nb = m.pattern(pc).a;
                                    if !inBindingSet(same, same_len, nb) { addBindingSet(same, same_len, nb); changed = true; }
                                    break;
                                }
                            }
                            if found_ret < 0 { escaped = true; return; }
                            var hbud: i64 = 256;
                            if !noStorageResize(g, tm, tbody.root, hbud) { written = true; resized = true; }
                            else { written = true; }
                            scanSccParamAliases(g, m, spec, pi, pty, own_param, n.c, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                            return;
                        }
                    } else if matched_arg >= 0 && own_param {
                        var ext_ret: i64 = -1;
                        for pc, pci in pchildren {
                            if m.pattern(pc).tag == core::PatternTag.bind &&
                                analyzeExternalWorkerCallArg(g, spec, target, info.arguments.len, matched_arg, 2, pci) {
                                ext_ret = pci;
                                let nb = m.pattern(pc).a;
                                if !inBindingSet(same, same_len, nb) { addBindingSet(same, same_len, nb); changed = true; }
                                break;
                            }
                        }
                        if ext_ret >= 0 {
                            for arg, ai in info.arguments {
                                if ai == matched_arg { continue; }
                                scanSccParamAliases(g, m, spec, pi, pty, own_param, arg, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                            }
                            written = true;
                            scanSccParamAliases(g, m, spec, pi, pty, own_param, n.c, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                            return;
                        }
                    }
                }
            }
            scanSccParamAliases(g, m, spec, pi, pty, own_param, n.b, same, same_len, changed, written, resized, escaped, ret_pos, budget);
            scanSccParamAliases(g, m, spec, pi, pty, own_param, n.c, same, same_len, changed, written, resized, escaped, ret_pos, budget);
        },
        if_stmt, if_value => {
            scanSccParamAliases(g, m, spec, pi, pty, own_param, n.a, same, same_len, changed, written, resized, escaped, ret_pos, budget);
            scanSccParamAliases(g, m, spec, pi, pty, own_param, n.b, same, same_len, changed, written, resized, escaped, ret_pos, budget);
            scanSccParamAliases(g, m, spec, pi, pty, own_param, n.c, same, same_len, changed, written, resized, escaped, ret_pos, budget);
            for merge in m.branchMerges(id) {
                let in_t = inBindingSet(same, same_len, merge.then_binding);
                let in_e = inBindingSet(same, same_len, merge.else_binding);
                if in_t && in_e {
                    if !inBindingSet(same, same_len, merge.result) { addBindingSet(same, same_len, merge.result); changed = true; }
                } else if in_t || in_e {
                    escaped = true;
                }
            }
        },
        match_ => {
            for inp in m.matchInputs(id) {
                scanSccParamAliases(g, m, spec, pi, pty, own_param, inp, same, same_len, changed, written, resized, escaped, ret_pos, budget);
            }
            for arm in m.matchArms(id) {
                scanSccParamAliases(g, m, spec, pi, pty, own_param, arm.guard_, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                scanSccParamAliases(g, m, spec, pi, pty, own_param, arm.body, same, same_len, changed, written, resized, escaped, ret_pos, budget);
            }
            for merge in m.branchMerges(id) {
                let in_t = inBindingSet(same, same_len, merge.then_binding);
                let in_e = inBindingSet(same, same_len, merge.else_binding);
                if in_t && in_e {
                    if !inBindingSet(same, same_len, merge.result) { addBindingSet(same, same_len, merge.result); changed = true; }
                } else if in_t || in_e {
                    escaped = true;
                }
            }
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            scanSccParamAliases(g, m, spec, pi, pty, own_param, linfo.first, same, same_len, changed, written, resized, escaped, ret_pos, budget);
            scanSccParamAliases(g, m, spec, pi, pty, own_param, linfo.end, same, same_len, changed, written, resized, escaped, ret_pos, budget);
            for carry in m.loopCarries(id) {
                if inBindingSet(same, same_len, carry.incoming) {
                    if !inBindingSet(same, same_len, carry.iteration) { addBindingSet(same, same_len, carry.iteration); changed = true; }
                    if carry.backedge == 0 || inBindingSet(same, same_len, carry.backedge) {
                        if carry.outgoing != 0 && !inBindingSet(same, same_len, carry.outgoing) {
                            addBindingSet(same, same_len, carry.outgoing);
                            changed = true;
                        }
                    }
                }
            }
            scanSccParamAliases(g, m, spec, pi, pty, own_param, linfo.body, same, same_len, changed, written, resized, escaped, ret_pos, budget);
            for carry in m.loopCarries(id) {
                if inBindingSet(same, same_len, carry.incoming) && (carry.backedge == 0 || inBindingSet(same, same_len, carry.backedge)) {
                    if carry.outgoing != 0 && !inBindingSet(same, same_len, carry.outgoing) {
                        addBindingSet(same, same_len, carry.outgoing);
                        changed = true;
                    }
                }
            }
        },
        break_ => {
            for ch in m.children(id) {
                if inBindingSet(same, same_len, localRef(m, ch)) { continue; }
                scanSccParamAliases(g, m, spec, pi, pty, own_param, ch, same, same_len, changed, written, resized, escaped, ret_pos, budget);
            }
        },
        return_ => {
            if n.a == 0 {
                if ret_pos == -2 { ret_pos = -4; }
                else if ret_pos != -4 { ret_pos = -3; escaped = true; }
                return;
            }
            let rn = m.node(n.a);
            if rn.tag == core::Tag.suite || rn.tag == core::Tag.block_ {
                scanSccParamAliases(g, m, spec, pi, pty, own_param, n.a, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                return;
            }
            if rn.tag == core::Tag.reference && inBindingSet(same, same_len, localRef(m, n.a)) {
                if ret_pos == -2 { ret_pos = -1; }
                else if ret_pos != -1 { ret_pos = -3; escaped = true; }
                return;
            }
            if rn.tag == core::Tag.product {
                let ch = m.children(n.a);
                var hit: i64 = -1;
                for c, ci in ch {
                    if inBindingSet(same, same_len, localRef(m, c)) {
                        if hit >= 0 { ret_pos = -3; escaped = true; return; }
                        hit = ci;
                    } else {
                        scanSccParamAliases(g, m, spec, pi, pty, own_param, c, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                    }
                }
                if hit >= 0 {
                    if ret_pos == -2 { ret_pos = hit; }
                    else if ret_pos != hit { ret_pos = -3; escaped = true; }
                    return;
                }
                if ret_pos == -2 { ret_pos = -4; }
                else if ret_pos != -4 { ret_pos = -3; escaped = true; }
                return;
            }
            // Tail call to an SCC member preserves ret_pos!
            if rn.tag == core::Tag.call {
                let info = m.call(n.a);
                let target = g.resolve(m, info.target);
                if sccMemberIndex(spec, target) >= 0 {
                    if pi >= info.arguments.len || !inBindingSet(same, same_len, localRef(m, info.arguments[pi])) {
                        escaped = true;
                        return;
                    }
                    for arg, ai in info.arguments {
                        if ai == pi { continue; }
                        scanSccParamAliases(g, m, spec, pi, pty, own_param, arg, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                    }
                    return;
                }
            }
            if m.types.node(m.typeOf(n.a)).tag != types::Tag.never {
                if ret_pos == -2 { ret_pos = -4; }
                else if ret_pos != -4 { ret_pos = -3; escaped = true; }
            }
            scanSccParamAliases(g, m, spec, pi, pty, own_param, n.a, same, same_len, changed, written, resized, escaped, ret_pos, budget);
        },
        array_op => {
            let aop = m.arrayOperation(id);
            let ch = m.children(id);
            let is_ro = aop == collections::Op.get || aop == collections::Op.length ||
                aop == collections::Op.simd_load || aop == collections::Op.simd_load_u8x16 ||
                aop == collections::Op.simd_load_f64x2 || aop == collections::Op.simd_load_u16x8 ||
                aop == collections::Op.simd_load_u64x2 || aop == collections::Op.load_u32_le ||
                aop == collections::Op.load_u64_le;
            if is_ro && ch.len > 0 && inBindingSet(same, same_len, localRef(m, ch[0])) {
                for ci in 1..ch.len {
                    scanSccParamAliases(g, m, spec, pi, pty, own_param, ch[ci], same, same_len, changed, written, resized, escaped, ret_pos, budget);
                }
                return;
            }
            for c in ch { scanSccParamAliases(g, m, spec, pi, pty, own_param, c, same, same_len, changed, written, resized, escaped, ret_pos, budget); }
        },
        storage => {
            let op_k, ok = ops::opFromCode(n.c);
            let ch = m.children(id);
            if ok == err::Error.none && (op_k == ops::Op.read || op_k == ops::Op.length) &&
                ch.len > 0 && inBindingSet(same, same_len, localRef(m, ch[0])) {
                for ci in 1..ch.len {
                    scanSccParamAliases(g, m, spec, pi, pty, own_param, ch[ci], same, same_len, changed, written, resized, escaped, ret_pos, budget);
                }
                return;
            }
            for c in ch { scanSccParamAliases(g, m, spec, pi, pty, own_param, c, same, same_len, changed, written, resized, escaped, ret_pos, budget); }
        },
        project => {
            let sp = m.fieldSpelling(m.projection(n.b).field);
            if sp.present && sp.value == "length" && inBindingSet(same, same_len, localRef(m, n.a)) { return; }
            scanSccParamAliases(g, m, spec, pi, pty, own_param, n.a, same, same_len, changed, written, resized, escaped, ret_pos, budget);
        },
        call => {
            let info = m.call(id);
            let target = g.resolve(m, info.target);
            if sccMemberIndex(spec, target) >= 0 {
                if pi >= info.arguments.len || !inBindingSet(same, same_len, localRef(m, info.arguments[pi])) {
                    escaped = true;
                    return;
                }
                for arg, ai in info.arguments {
                    if ai == pi { continue; }
                    scanSccParamAliases(g, m, spec, pi, pty, own_param, arg, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                }
                return;
            }
            // 1-op std/simd load wrapper (read-only non-escaping, e.g. `simd.load_u8x16 idx src`).
            let is_simd_r, arr_arg_r, _, _ = extractSimdOpArgs(g, m, id);
            if is_simd_r && m.types.node(m.typeOf(id)).tag != types::Tag.array &&
                inBindingSet(same, same_len, localRef(m, arr_arg_r)) {
                for arg in info.arguments {
                    if arg == arr_arg_r { continue; }
                    scanSccParamAliases(g, m, spec, pi, pty, own_param, arg, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                }
                return;
            }
            // Read-only non-escaping helper call (inlined or external `@[cold]`/`@[noinline]` Mode-1 worker)
            if m.types.node(m.typeOf(id)).tag != types::Tag.never &&
                m.types.node(m.typeOf(id)).tag != types::Tag.array {
                if canInlineWorkerHelper(g, target, info.arguments.len) {
                    let tm .= g.units[target.unit - 1];
                    let tbody .= tm.body(target.binding);
                    if tbody && tm.binding(tbody.binding).capability_parameters.own == 0 {
                        var nrb: i64 = 256;
                        if noStorageResize(g, tm, tbody.root, nrb) {
                            var has_alias_arg = false;
                            for arg in info.arguments {
                                if inBindingSet(same, same_len, localRef(m, arg)) { has_alias_arg = true; }
                                else { scanSccParamAliases(g, m, spec, pi, pty, own_param, arg, same, same_len, changed, written, resized, escaped, ret_pos, budget); }
                            }
                            if has_alias_arg { return; }
                        }
                    }
                } else {
                    var matched_ro: i64 = -1;
                    var multi_ro = false;
                    for arg, ai in info.arguments {
                        if inBindingSet(same, same_len, localRef(m, arg)) {
                            if matched_ro >= 0 { multi_ro = true; break; }
                            matched_ro = ai;
                        }
                    }
                    if !multi_ro && matched_ro >= 0 &&
                        analyzeExternalWorkerCallArg(g, spec, target, info.arguments.len, matched_ro, 1, -2) {
                        for arg, ai in info.arguments {
                            if ai == matched_ro { continue; }
                            scanSccParamAliases(g, m, spec, pi, pty, own_param, arg, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                        }
                        return;
                    }
                }
            }
            for arg in info.arguments {
                scanSccParamAliases(g, m, spec, pi, pty, own_param, arg, same, same_len, changed, written, resized, escaped, ret_pos, budget);
            }
        },
        apply => {
            if m.node(n.a).tag == core::Tag.project {
                let pn = m.node(n.a);
                if readsElementMethod(g, m, n.a) && inBindingSet(same, same_len, localRef(m, pn.a)) {
                    scanSccParamAliases(g, m, spec, pi, pty, own_param, n.b, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                    return;
                }
            }
            scanSccParamAliases(g, m, spec, pi, pty, own_param, n.a, same, same_len, changed, written, resized, escaped, ret_pos, budget);
            scanSccParamAliases(g, m, spec, pi, pty, own_param, n.b, same, same_len, changed, written, resized, escaped, ret_pos, budget);
        },
        scalar, logical, associated => {
            scanSccParamAliases(g, m, spec, pi, pty, own_param, n.a, same, same_len, changed, written, resized, escaped, ret_pos, budget);
            scanSccParamAliases(g, m, spec, pi, pty, own_param, n.b, same, same_len, changed, written, resized, escaped, ret_pos, budget);
        },
        product, record, array => {
            for c in m.children(id) { scanSccParamAliases(g, m, spec, pi, pty, own_param, c, same, same_len, changed, written, resized, escaped, ret_pos, budget); }
        },
        construct => { scanSccParamAliases(g, m, spec, pi, pty, own_param, n.b, same, same_len, changed, written, resized, escaped, ret_pos, budget); },
        update => {
            let uinfo = m.updateInfo(id);
            scanSccParamAliases(g, m, spec, pi, pty, own_param, uinfo.root, same, same_len, changed, written, resized, escaped, ret_pos, budget);
            scanSccParamAliases(g, m, spec, pi, pty, own_param, uinfo.value, same, same_len, changed, written, resized, escaped, ret_pos, budget);
            for sel in m.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index {
                    scanSccParamAliases(g, m, spec, pi, pty, own_param, sel.index, same, same_len, changed, written, resized, escaped, ret_pos, budget);
                }
            }
        },
        _ => { escaped = true; },
    }
}

recursive fn verifySccLoopBreaks(m: const Module&, loop_id: u32, carry_at: i64, id: u32, same: const u32[64]&, same_len: i64, budget: i64&) -> bool {
    if id == 0 { return true; }
    if budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        suite, block_, product, record, array, array_op, storage => {
            for c in m.children(id) { if !verifySccLoopBreaks(m, loop_id, carry_at, c, same, same_len, budget) { return false; } }
            return true;
        },
        bind, construct => { return verifySccLoopBreaks(m, loop_id, carry_at, n.b, same, same_len, budget); },
        return_, project => { return verifySccLoopBreaks(m, loop_id, carry_at, n.a, same, same_len, budget); },
        pattern_bind => { return verifySccLoopBreaks(m, loop_id, carry_at, n.b, same, same_len, budget) && verifySccLoopBreaks(m, loop_id, carry_at, n.c, same, same_len, budget); },
        if_stmt, if_value => {
            return verifySccLoopBreaks(m, loop_id, carry_at, n.a, same, same_len, budget) &&
                verifySccLoopBreaks(m, loop_id, carry_at, n.b, same, same_len, budget) &&
                verifySccLoopBreaks(m, loop_id, carry_at, n.c, same, same_len, budget);
        },
        match_ => {
            for arm in m.matchArms(id) { if !verifySccLoopBreaks(m, loop_id, carry_at, arm.body, same, same_len, budget) { return false; } }
            return true;
        },
        loop_ => { return verifySccLoopBreaks(m, loop_id, carry_at, m.loopInfo(id).body, same, same_len, budget); },
        break_ => {
            if n.a == loop_id {
                let vals = m.breakValues(id);
                if carry_at >= vals.len || !inBindingSet(same, same_len, localRef(m, vals[carry_at])) { return false; }
            }
            return true;
        },
        _ => { return true; },
    }
}

recursive fn verifySccParamLoopCarries(m: const Module&, id: u32, same: const u32[64]&, same_len: i64, budget: i64&) -> bool {
    if id == 0 { return true; }
    if budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        suite, block_, product, record, array, array_op, storage, break_ => {
            for c in m.children(id) { if !verifySccParamLoopCarries(m, c, same, same_len, budget) { return false; } }
            return true;
        },
        bind, construct => { return verifySccParamLoopCarries(m, n.b, same, same_len, budget); },
        return_, project => { return verifySccParamLoopCarries(m, n.a, same, same_len, budget); },
        pattern_bind => { return verifySccParamLoopCarries(m, n.b, same, same_len, budget) && verifySccParamLoopCarries(m, n.c, same, same_len, budget); },
        if_stmt, if_value => {
            return verifySccParamLoopCarries(m, n.a, same, same_len, budget) &&
                verifySccParamLoopCarries(m, n.b, same, same_len, budget) &&
                verifySccParamLoopCarries(m, n.c, same, same_len, budget);
        },
        match_ => {
            for arm in m.matchArms(id) { if !verifySccParamLoopCarries(m, arm.body, same, same_len, budget) { return false; } }
            return true;
        },
        loop_ => {
            for carry, ci in m.loopCarries(id) {
                if inBindingSet(same, same_len, carry.incoming) {
                    if carry.backedge != 0 && !inBindingSet(same, same_len, carry.backedge) { return false; }
                    var bbud: i64 = 512;
                    if !verifySccLoopBreaks(m, id, ci, m.loopInfo(id).body, same, same_len, bbud) { return false; }
                }
            }
            return verifySccParamLoopCarries(m, m.loopInfo(id).body, same, same_len, budget);
        },
        _ => { return true; },
    }
}

fn analyzeWorkerSCC(g: Generator&, id: u32) -> emit::WorkerSpec, bool {
    var spec = emit::WorkerSpec {};
    let inst = g.s.instances[id];
    let key = inst.key;
    if key.kind != emit::InstanceKind.named || inst.closure || inst.inferring || key.evidence_context != 0 {
        return spec, false;
    }
    if !g.hasUnit(key.unit) || inst.parameters.len > 16 { return spec, false; }
    if (g.s.rt_has_fork || (g.s.has_rt && g.s.rt.has_fork)) && !isBodyForkFree(g, key.unit, key.id) { return spec, false; }
    let m .= g.units[key.unit - 1];
    let body .= m.body(key.id);
    if !body || !body.is_function || body.exported || body.runtime || body.root == 0 || m.bodyParameters(body).len != inst.parameters.len {
        return spec, false;
    }
    if !g.types.concrete(key.ty, 0) || !g.types.concrete(inst.result, 0) { return spec, false; }
    var candidate = tagOf(g, inst.result) == wasmty::Tag.array;
    for pi in 0..(inst.parameters.len as i64) {
        let pty = g.s.tys[inst.parameters.start + pi];
        if !g.types.concrete(pty, 0) { return spec, false; }
        let tag = tagOf(g, pty);
        if tag == wasmty::Tag.array || tag == wasmty::Tag.view || tag == wasmty::Tag.record ||
            tag == wasmty::Tag.tuple || tag == wasmty::Tag.nominal { candidate = true; }
    }
    if !candidate { return spec, false; }
    return recursiveWorker(g, id);
}

recursive fn bodyContainsInlinedLoop(g: Generator&, m: const Module&, id: u32, depth: i64, budget: i64&) -> bool {
    if id == 0 || depth > 2 || budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        loop_, comptime_for => { return true; },
        suite, block_, use_batch, product, record, array, array_op, storage, break_ => {
            for c in m.children(id) {
                if bodyContainsInlinedLoop(g, m, c, depth, budget) { return true; }
            }
            return false;
        },
        bind, construct => { return bodyContainsInlinedLoop(g, m, n.b, depth, budget); },
        pattern_bind => {
            return bodyContainsInlinedLoop(g, m, n.b, depth, budget) ||
                bodyContainsInlinedLoop(g, m, n.c, depth, budget);
        },
        if_stmt, if_value, comptime_if => {
            return bodyContainsInlinedLoop(g, m, n.a, depth, budget) ||
                bodyContainsInlinedLoop(g, m, n.b, depth, budget) ||
                bodyContainsInlinedLoop(g, m, n.c, depth, budget);
        },
        match_ => {
            for inp in m.matchInputs(id) {
                if bodyContainsInlinedLoop(g, m, inp, depth, budget) { return true; }
            }
            for arm in m.matchArms(id) {
                if bodyContainsInlinedLoop(g, m, arm.guard_, depth, budget) ||
                    bodyContainsInlinedLoop(g, m, arm.body, depth, budget) { return true; }
            }
            return false;
        },
        return_, project => { return bodyContainsInlinedLoop(g, m, n.a, depth, budget); },
        scalar, associated, logical => {
            return bodyContainsInlinedLoop(g, m, n.a, depth, budget) ||
                bodyContainsInlinedLoop(g, m, n.b, depth, budget);
        },
        apply => {
            return bodyContainsInlinedLoop(g, m, n.a, depth, budget) ||
                bodyContainsInlinedLoop(g, m, n.b, depth, budget);
        },
        call => {
            let ci = m.call(id);
            for arg in ci.arguments {
                if bodyContainsInlinedLoop(g, m, arg, depth, budget) { return true; }
            }
            if depth < 2 && ci.target.binding != 0 {
                let target = g.resolve(m, ci.target);
                if g.hasUnit(target.unit) && target.binding != 0 && canInlineTarget(g, target, depth as u32) {
                    let tm .= g.units[target.unit - 1];
                    let tbody .= tm.body(target.binding);
                    if tbody && tbody.is_function && !tbody.runtime && !tbody.exported {
                        return bodyContainsInlinedLoop(g, tm, tbody.root, depth + 1, budget);
                    }
                }
            }
            return false;
        },
        _ => { return false; },
    }
}

// Most instances stop above. This part has a whole `Fn` in its frame.
fn recursiveWorker(g: Generator&, id: u32) -> emit::WorkerSpec, bool {
    var spec = emit::WorkerSpec {};
    let inst = g.s.instances[id];
    let key = inst.key;
    let m .= g.units[key.unit - 1];
    let body .= m.body(key.id);
    if !body { return spec, false; }
    let param_count = inst.parameters.len as i64;

    // Build same-unit candidate graph of functions with matching lowered signature.
    // Skip the call-graph scan when lambda_sets already proved this global is non-recursive.
    var cands: u32[8] = [0; 8];
    cands[0] = key.id;
    var cands_len: i64 = 1;
    var reach: u8[64] = [0; 64];
    var is_recursive = false;
    if !g.s.ls_ready || g.s.recursive_globals.contains(emit::key64(key.unit, key.id)) {
        var adj: u8[64] = [0; 64]; // adj[a * 8 + b] == 1 iff cands[a] calls cands[b]
        var head: i64 = 0;
        while head < cands_len {
            let cur_b = cands[head];
            let cur_body .= m.body(cur_b);
            if cur_body {
                var calls: u32[8] = [0; 8];
                var calls_len: i64 = 0;
                var cbud: i64 = 512;
                collectSameSigCalls(g, m, cur_body.root, param_count, calls, calls_len, cbud);
                for ci in 0..calls_len {
                    let nb = calls[ci];
                    // Verify exact same lowered function type.
                    let nb_ty, nerr = g.types.lower(m, m.binding(nb).ty, Env {});
                    if nerr != Error.none { g.dropFailure(); continue; }
                    if nb_ty != key.ty { continue; }
                    var idx: i64 = -1;
                    for ki in 0..cands_len { if cands[ki] == nb { idx = ki; break; } }
                    if idx < 0 {
                        if cands_len >= 8 { continue; }
                        idx = cands_len;
                        cands[cands_len] = nb;
                        cands_len += 1;
                    }
                    adj[head * 8 + idx] = 1;
                }
            }
            head += 1;
        }
        // Transitive closure of `adj` (8x8 Warshall).
        reach = adj;
        for k in 0..cands_len {
            for i in 0..cands_len {
                if reach[i * 8 + k] == 0 { continue; }
                for j in 0..cands_len {
                    if reach[k * 8 + j] != 0 { reach[i * 8 + j] = 1; }
                }
            }
        }
        is_recursive = reach[0] != 0;
    }
    // Collect SCC of node 0 (capped at 4 members).
    // Non-recursive helpers (`!is_recursive`) are also eligible for validated
    // Mode 1/2/3 array-descriptor workers when they are not inlined leaf functions
    // (looping over a `#[T]` param or non-inlined `@[cold]`/`@[noinline]` helpers).
    var allow_params = true;
    var small_nonloop = false;
    var body_ast_cnt: i64 = 0;
    let is_cold_fn = isColdBindingTarget(g, BindingRef { key.unit, key.id });
    if !is_recursive {
        var has_lp = false;
        countAstNodesAndLoops(m, body.root, body_ast_cnt, has_lp);
        if !has_lp && !is_cold_fn && body_ast_cnt <= 80 {
            var il_bud: i64 = 128;
            has_lp = bodyContainsInlinedLoop(g, m, body.root, 0, il_bud);
        }
        if !has_lp && canInlineTarget(g, BindingRef { key.unit, key.id }, 0) {
            if !is_cold_fn && body_ast_cnt <= 120 {
                // Small non-loop helpers that fall back to out-of-line calls in large
                // callers can still expose checked workers for loop callers without
                // replacing their ordinary body (gated on expanded scan size).
                small_nonloop = true;
            } else {
                // Inline budgets can still leave calls to a small constructor.
                if tagOf(g, inst.result) != wasmty::Tag.array { return spec, false; }
                allow_params = false;
            }
        }
    }
    spec.is_recursive = is_recursive;
    spec.unit = key.unit;
    spec.param_count = param_count as u32;
    spec.scc_bindings[0] = key.id;
    spec.scc_len = 1;
    if is_recursive {
        for i in 1..cands_len {
            if reach[i] != 0 && reach[i * 8] != 0 {
                if spec.scc_len >= 4 { return spec, false; }
                spec.scc_bindings[spec.scc_len] = cands[i];
                spec.scc_len += 1;
            }
        }
    }

    for si in 0..(spec.scc_len as i64) {
        let peer = spec.scc_bindings[si];
        let member .= m.body(peer);
        if !member || member.exported || member.runtime || (spec.scc_len > 1 && member.scheme.variables.len != 0) ||
            ((g.s.rt_has_fork || (g.s.has_rt && g.s.rt.has_fork)) && !isBodyForkFree(g, key.unit, peer)) { return spec, false; }
    }
    // Classify each plain-element Tag.array parameter across the entire SCC.
    var any_mode = false;
    var chosen_drop: u8 = 0xff;
    var chosen_ret_pos: i64 = -2;
    for pi in 0..param_count {
        if !allow_params || small_nonloop { break; }
        let pty = g.s.tys[inst.parameters.start + pi];
        if tagOf(g, pty) != wasmty::Tag.array { continue; }
        let elem_holds, herr = g.contentsHoldMemory(g.types.node(pty).a);
        if herr != Error.none || elem_holds { continue; }
        var own_all = true;
        var written = false;
        var resized = false;
        var escaped = false;
        var ret_pos: i64 = -2;
        for si in 0..(spec.scc_len as i64) {
            let sb = spec.scc_bindings[si];
            let sb_body .= m.body(sb);
            if !sb_body { escaped = true; break; }
            let own_mask = m.binding(sb).capability_parameters.own;
            let own_param = ((own_mask >> (pi as u64)) & 1) != 0;
            if !own_param || g.types.arrayFrozen(pty) ||
                storage::isShared(m.types, m.binding(m.bodyParameters(sb_body)[pi].binding).ty) { own_all = false; }
            let footprint = parameterFootprint(g, m, spec, pi, pty, own_param, sb_body, ret_pos);
            written = written || footprint.writes;
            resized = resized || footprint.resizes;
            ret_pos = footprint.return_slot;
            escaped = footprint.unknown;
            if escaped { break; }
        }
        if escaped { continue; }
        if !written && !resized && (ret_pos == -2 || ret_pos == -4) {
            spec.param_modes[pi] = 1; // Mode R read-only
            any_mode = true;
        } else if own_all && (ret_pos == -1 || ret_pos >= 0) && chosen_drop == 0xff {
            // Verify result layout has this exact array type at `ret_pos`.
            let res_ty = inst.result;
            var wstart: u32 = 0;
            var ret_ok = false;
            if ret_pos == -1 {
                ret_ok = res_ty == pty;
                wstart = 0;
            } else if tagOf(g, res_ty) == wasmty::Tag.tuple {
                let res_boxed, rberr = g.types.boxed(res_ty);
                if rberr != Error.none { g.dropFailure(); }
                else if !res_boxed {
                    let tn = g.types.node(res_ty);
                    if ret_pos < (tn.b as i64) && g.types.words[tn.a + ret_pos] == pty {
                        ret_ok = true;
                        for ei in 0..ret_pos {
                            let el, lerr = g.types.layout(g.types.words[tn.a + ei]);
                            if lerr != Error.none { ret_ok = false; break; }
                            wstart += el.len as u32;
                        }
                    }
                }
            }
            if ret_ok {
                spec.param_modes[pi] = if resized { 3 } else { 2 };
                chosen_drop = pi as u8;
                chosen_ret_pos = ret_pos;
                spec.drop_param = chosen_drop;
                spec.drop_ret_pos = chosen_ret_pos as! i8;
                spec.drop_word_start = wstart;
                any_mode = true;
            }
        }
    }
    if spec.scc_len == 1 {
        // Preserve the tail loop. Its backedge rebinds ordinary parameter
        // words without also assigning extra entry or view-base arguments.
        var return_block = body.root;
        if m.node(return_block).tag == core::Tag.return_ { return_block = m.node(return_block).a; }
        if return_block == 0 || m.node(return_block).tag != core::Tag.block_ { return_block = 0; }
        if !hasSelfTailCall(g, m, body.root, BindingRef { key.unit, key.id }, param_count, return_block, 0) {
            if allow_params {
                let allow_dual = !is_cold_fn && body_ast_cnt <= 120;
                collectCheckedParams(g, id, spec, allow_dual, small_nonloop);
                any_mode = spec.leaves_len != 0;
                for mode in spec.param_modes { if mode != 0 { any_mode = true; } }
                if small_nonloop && any_mode { spec.keep_ordinary_body = true; }
            }
            if spec.drop_param == 0xff && tagOf(g, inst.result) == wasmty::Tag.array && !g.types.arrayFrozen(inst.result) {
                let origin = summarizeOwnerReturn(g, BindingRef { key.unit, key.id }, param_count);
                // Only add checked_return for fresh owners when a worker is already
                // being emitted for checked params; applyOwnerReturn already records
                // lazy CheckedGrow on ordinary fresh-returning calls with no bloat.
                if any_mode && origin == owner_fresh { spec.checked_return = true; }
                for leaf in spec.leaves[..spec.leaves_len] {
                    if leaf.param_idx == origin && leaf.word_off == 0 && leaf.kind != 3 &&
                        g.s.tys[inst.parameters.start + leaf.param_idx] == inst.result { spec.checked_return = true; }
                }
                if spec.checked_return { any_mode = true; }
            }
        }
    }
    if !any_mode { return spec, false; }

    // Mode 4: pack wide flat all-F32 value parameters (>= 8 and <= 32 F32s,
    // multiple of 4, e.g. 12-field 3x3+vec3 transforms) into v128 lanes so
    // recursive worker calls stay in XMM registers instead of spilling args.
    for pi in 0..param_count {
        if !allow_params || small_nonloop { break; }
        if spec.param_modes[pi] != 0 { continue; }
        let pty = g.s.tys[inst.parameters.start + pi];
        let kinds, kerr = g.types.layout(pty);
        if kerr != Error.none { g.dropFailure(); continue; }
        if kinds.len >= 8 && kinds.len <= 32 && (kinds.len % 4) == 0 {
            var all_f32 = true;
            for k in kinds {
                if k != VT_f32 { all_f32 = false; break; }
            }
            if all_f32 { spec.param_modes[pi] = 4; }
        }
    }

    // Check `no_scope_alloc` across the entire SCC.
    var visited: BindingRef[16] = [BindingRef { 0, 0 }; 16];
    var visited_len: i64 = 0;
    for si in 0..(spec.scc_len as i64) {
        visited[visited_len] = BindingRef { key.unit, spec.scc_bindings[si] };
        visited_len += 1;
    }
    var nsa = true;
    for si in 0..(spec.scc_len as i64) {
        let sb_body .= m.body(spec.scc_bindings[si]);
        if !sb_body { nsa = false; break; }
        var nf_chk = unitFn(key.unit);
        nf_chk.env = inst.env;
        nf_chk.may_fork = !isBodyForkFree(g, key.unit, spec.scc_bindings[si]);
        var nbud: i64 = 1024;
        if !bodyNoScopeAlloc(g, nf_chk, m, sb_body.root, visited, visited_len, nbud, sb_body.root) {
            nsa = false;
            break;
        }
    }
    spec.no_scope_alloc = nsa;
    return spec, true;
}

recursive fn countAstNodesBounded(m: const Module&, id: u32, count: i64&, limit: i64) {
    if id == 0 || count >= limit { return; }
    count += 1;
    let n = m.node(id);
    match n.tag {
        suite, block_, product, record, array, array_op, storage, break_ => {
            for c in m.children(id) { countAstNodesBounded(m, c, count, limit); }
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            countAstNodesBounded(m, linfo.first, count, limit);
            countAstNodesBounded(m, linfo.end, count, limit);
            countAstNodesBounded(m, linfo.body, count, limit);
        },
        bind, construct => { countAstNodesBounded(m, n.b, count, limit); },
        return_, project => { countAstNodesBounded(m, n.a, count, limit); },
        scalar, logical, associated, apply => {
            countAstNodesBounded(m, n.a, count, limit);
            countAstNodesBounded(m, n.b, count, limit);
        },
        pattern_bind => {
            countAstNodesBounded(m, n.b, count, limit);
            countAstNodesBounded(m, n.c, count, limit);
        },
        if_stmt, if_value => {
            countAstNodesBounded(m, n.a, count, limit);
            countAstNodesBounded(m, n.b, count, limit);
            countAstNodesBounded(m, n.c, count, limit);
        },
        match_ => {
            for inp in m.matchInputs(id) { countAstNodesBounded(m, inp, count, limit); }
            for arm in m.matchArms(id) {
                countAstNodesBounded(m, arm.guard_, count, limit);
                countAstNodesBounded(m, arm.body, count, limit);
            }
        },
        call => {
            for arg in m.call(id).arguments { countAstNodesBounded(m, arg, count, limit); }
        },
        update => {
            let u = m.updateInfo(id);
            countAstNodesBounded(m, u.root, count, limit);
            countAstNodesBounded(m, u.value, count, limit);
            for sel in m.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index { countAstNodesBounded(m, sel.index, count, limit); }
            }
        },
        _ => {},
    }
}

recursive fn countAstNodesAndLoops(m: const Module&, id: u32, count: i64&, has_loop: bool&) {
    if id == 0 || count > 96 { return; }
    count += 1;
    let n = m.node(id);
    match n.tag {
        loop_, spark => { has_loop = true; },
        suite, block_, product, record, array, array_op, storage, break_ => {
            for c in m.children(id) { countAstNodesAndLoops(m, c, count, has_loop); }
        },
        bind, construct => { countAstNodesAndLoops(m, n.b, count, has_loop); },
        return_, project => { countAstNodesAndLoops(m, n.a, count, has_loop); },
        scalar, logical, associated, apply => {
            countAstNodesAndLoops(m, n.a, count, has_loop);
            countAstNodesAndLoops(m, n.b, count, has_loop);
        },
        pattern_bind => {
            countAstNodesAndLoops(m, n.b, count, has_loop);
            countAstNodesAndLoops(m, n.c, count, has_loop);
        },
        if_stmt, if_value => {
            countAstNodesAndLoops(m, n.a, count, has_loop);
            countAstNodesAndLoops(m, n.b, count, has_loop);
            countAstNodesAndLoops(m, n.c, count, has_loop);
        },
        match_ => {
            for inp in m.matchInputs(id) { countAstNodesAndLoops(m, inp, count, has_loop); }
            for arm in m.matchArms(id) {
                countAstNodesAndLoops(m, arm.guard_, count, has_loop);
                countAstNodesAndLoops(m, arm.body, count, has_loop);
            }
        },
        call => {
            for arg in m.call(id).arguments { countAstNodesAndLoops(m, arg, count, has_loop); }
        },
        update => {
            let u = m.updateInfo(id);
            countAstNodesAndLoops(m, u.root, count, has_loop);
            countAstNodesAndLoops(m, u.value, count, has_loop);
            for sel in m.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index { countAstNodesAndLoops(m, sel.index, count, has_loop); }
            }
        },
        _ => {},
    }
}

recursive fn checkPeelCalls(
    g: const Generator&,
    m: const Module&,
    id: u32,
    target: BindingRef,
    param_count: i64,
    d_binding: u32,
    d_idx: i64,
    allow_self: bool,
    self_count: i64&,
    ok: bool&,
) {
    if id == 0 || !ok { return; }
    let n = m.node(id);
    match n.tag {
        suite, block_, product, record, array, array_op, storage, break_ => {
            for c in m.children(id) { checkPeelCalls(g, m, c, target, param_count, d_binding, d_idx, allow_self, self_count, ok); }
        },
        bind, construct => { checkPeelCalls(g, m, n.b, target, param_count, d_binding, d_idx, allow_self, self_count, ok); },
        return_, project => { checkPeelCalls(g, m, n.a, target, param_count, d_binding, d_idx, allow_self, self_count, ok); },
        scalar, logical, associated, apply => {
            checkPeelCalls(g, m, n.a, target, param_count, d_binding, d_idx, allow_self, self_count, ok);
            checkPeelCalls(g, m, n.b, target, param_count, d_binding, d_idx, allow_self, self_count, ok);
        },
        pattern_bind => {
            checkPeelCalls(g, m, n.b, target, param_count, d_binding, d_idx, allow_self, self_count, ok);
            checkPeelCalls(g, m, n.c, target, param_count, d_binding, d_idx, allow_self, self_count, ok);
        },
        if_stmt, if_value => {
            checkPeelCalls(g, m, n.a, target, param_count, d_binding, d_idx, allow_self, self_count, ok);
            checkPeelCalls(g, m, n.b, target, param_count, d_binding, d_idx, allow_self, self_count, ok);
            checkPeelCalls(g, m, n.c, target, param_count, d_binding, d_idx, allow_self, self_count, ok);
        },
        call => {
            let info = m.call(id);
            for arg in info.arguments { checkPeelCalls(g, m, arg, target, param_count, d_binding, d_idx, allow_self, self_count, ok); }
            if g.resolve(m, info.target) == target {
                if !allow_self || info.arguments.len != param_count || d_idx >= info.arguments.len { ok = false; return; }
                let d_arg = m.node(info.arguments[d_idx]);
                if d_arg.tag != core::Tag.scalar || d_arg.op != core::Op.sub ||
                    localRef(m, d_arg.a) != d_binding || d_arg.b == 0 ||
                    m.node(d_arg.b).tag != core::Tag.constant || m.node(d_arg.b).a != 1 {
                    ok = false;
                    return;
                }
                self_count += 1;
            }
        },
        _ => {},
    }
}

fn tryDetectLeafPeel(
    g: const Generator&,
    m: const Module&,
    root: u32,
    target: BindingRef,
    param_bindings: const u32[8]&,
    param_tys: const Ty[8]&,
    param_count: i64,
    out_d_idx: i64&,
    out_suite: u32&,
    out_if_pos: i64&,
) -> bool {
    var cur = root;
    for step in 0..6 {
        let n = m.node(cur);
        if n.tag == core::Tag.return_ && n.a != 0 { cur = n.a; }
        else if (n.tag == core::Tag.block_ || n.tag == core::Tag.suite) && n.b == 1 { cur = m.children(cur)[0]; }
        else { break; }
    }
    let cur_tag = m.node(cur).tag;
    if cur_tag != core::Tag.suite && cur_tag != core::Tag.block_ { return false; }
    let ch = m.children(cur);
    if ch.len < 2 { return false; }
    var total_nodes: i64 = 0;
    var has_loop = false;
    countAstNodesAndLoops(m, cur, total_nodes, has_loop);
    if has_loop || total_nodes > 72 { return false; }
    var if_pos: i64 = -1;
    let max_prefix = if ch.len - 1 < 6 { ch.len - 1 } else { 6 };
    for ci in 0..max_prefix {
        let cn = m.node(ch[ci]);
        if cn.tag == core::Tag.if_stmt {
            if_pos = ci;
            break;
        }
        if cn.tag != core::Tag.bind || cn.c >= 2 { return false; }
    }
    if if_pos < 0 { return false; }
    let if_id = ch[if_pos];
    let if_n = m.node(if_id);
    if if_n.c != 0 { return false; }
    let cond_n = m.node(if_n.a);
    if cond_n.tag != core::Tag.scalar || cond_n.op != core::Op.equal { return false; }
    var d_b: u32 = 0;
    if localRef(m, cond_n.a) != 0 && cond_n.b != 0 && m.node(cond_n.b).tag == core::Tag.constant && m.node(cond_n.b).a == 0 {
        d_b = localRef(m, cond_n.a);
    } else if localRef(m, cond_n.b) != 0 && cond_n.a != 0 && m.node(cond_n.a).tag == core::Tag.constant && m.node(cond_n.a).a == 0 {
        d_b = localRef(m, cond_n.b);
    } else {
        return false;
    }
    var d_idx: i64 = -1;
    for pi in 0..param_count {
        if pi < 8 && param_bindings[pi] == d_b && param_tys[pi] == wasmty::u32_ { d_idx = pi; break; }
    }
    if d_idx < 0 { return false; }
    var leaf_nodes: i64 = 0;
    var leaf_loop = false;
    countAstNodesAndLoops(m, if_n.b, leaf_nodes, leaf_loop);
    if leaf_loop || leaf_nodes > 32 { return false; }
    // Verify prefix and leaf have zero self-calls, and leaf always returns.
    if !nodeAlwaysReturns(m, if_n.b, 0) { return false; }
    var ok = true;
    var dummy_cnt: i64 = 0;
    for ci in 0..if_pos {
        checkPeelCalls(g, m, ch[ci], target, param_count, d_b, d_idx, false, dummy_cnt, ok);
    }
    checkPeelCalls(g, m, if_n.b, target, param_count, d_b, d_idx, false, dummy_cnt, ok);
    if !ok { return false; }
    var self_cnt: i64 = 0;
    for ci in (if_pos + 1)..ch.len {
        checkPeelCalls(g, m, ch[ci], target, param_count, d_b, d_idx, true, self_cnt, ok);
    }
    if !ok || self_cnt == 0 || self_cnt > 4 { return false; }
    out_d_idx = d_idx;
    out_suite = cur;
    out_if_pos = if_pos;
    return true;
}

recursive fn emitPeelLeafCall(g: Generator&, f: Fn&, direct: Vals, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let key = g.s.instances[f.instance_id].key;
    let body .= m.body(key.id);
    if !body { return neverVal(), g.fail(m, id, "peel leaf without body"); }
    let params = m.bodyParameters(body);
    let res_ty = g.s.instances[f.instance_id].result;

    let saved_bindings = f.bindings;
    let saved_labels_base = f.labels_base;
    let saved_fn_ret_block = f.fn_return_block;
    let saved_direct_returns = f.direct_returns;
    let saved_peel_force = f.peel_force_leaf;
    let saved_tco_inhibit = f.tco_inhibit;

    let slot = g.newSlot();
    let made, merr = fresh(g, f, res_ty, id);
    if merr != Error.none { return neverVal(), merr; }
    g.s.slots[slot] = emit::Slot { true, made };

    let exit = open(g, f, OP_block);
    let s .= g.s;
    let labels_mark = s.labels.len;
    s.labels.push(emit::Label { target: 0xffffffff, depth: exit, result: slot, kind: emit::LabelKind.function });

    f.bindings = intmap::Map {};
    f.labels_base = labels_mark;
    f.fn_return_block = 0;
    f.direct_returns = false;
    f.peel_force_leaf = false;
    f.tco_inhibit = saved_tco_inhibit + 1;

    for param, at in params {
        if at == f.peel_d_idx {
            let zero = constLocal(g, f, 0);
            recordConstU32(f, zero, 0);
            bindPut(g, f, param.binding, valOf1(g, wasmty::u32_, zero));
        } else {
            bindPut(g, f, param.binding, g.s.vals[direct.start + at]);
        }
    }

    var final_err = Error.none;
    let ch = m.children(f.peel_prefix_parent);
    for ci in 0..f.peel_if_pos {
        let _, err = stmt(g, f, ch[ci]);
        if err != Error.none { final_err = err; break; }
    }
    if final_err == Error.none {
        let leaf_body = m.node(ch[f.peel_if_pos]).b;
        let leaf_val, lerr = stmt(g, f, leaf_body);
        if lerr != Error.none { final_err = lerr; }
        else if leaf_val.ty != wasmty::never {
            final_err = deliver(g, f, leaf_val, slot, id);
        }
    }
    close(g, f);
    s.labels.resize(labels_mark);
    f.bindings = saved_bindings;
    f.labels_base = saved_labels_base;
    f.fn_return_block = saved_fn_ret_block;
    f.direct_returns = saved_direct_returns;
    f.peel_force_leaf = saved_peel_force;
    f.tco_inhibit = saved_tco_inhibit;
    if final_err != Error.none { return neverVal(), final_err; }

    let ret_val = g.s.slots[slot].value;
    let spec = g.s.worker_specs[f.worker_spec];
    if spec.drop_param != 0xff {
        let src_arg = g.s.vals[direct.start + (spec.drop_param as i64)];
        if spec.drop_ret_pos == -1 {
            propagateArrayFacts(g, f, src_arg, ret_val);
        } else if spec.drop_ret_pos >= 0 && tagOf(g, ret_val.ty) == wasmty::Tag.tuple && spec.drop_word_start + 2 <= ret_val.len {
            let elem_val = Val { src_arg.ty, ret_val.start + spec.drop_word_start, 2 };
            propagateArrayFacts(g, f, src_arg, elem_val);
        }
    }
    return ret_val, Error.none;
}

recursive fn checkTagPeelArm(
    g: const Generator&,
    m: const Module&,
    id: u32,
    target: BindingRef,
    param_count: i64,
    is_leaf_arm: bool,
    self_count: i64&,
    ok: bool&,
) {
    if id == 0 || !ok { return; }
    let n = m.node(id);
    match n.tag {
        suite, block_, product, record, break_ => {
            for c in m.children(id) { checkTagPeelArm(g, m, c, target, param_count, is_leaf_arm, self_count, ok); }
        },
        array, array_op, storage, loop_, handle, with_handle, fork_, spark, effect_provider, state_provider, panic => {
            if is_leaf_arm { ok = false; return; }
            for c in m.children(id) { checkTagPeelArm(g, m, c, target, param_count, is_leaf_arm, self_count, ok); }
        },
        bind, construct => { checkTagPeelArm(g, m, n.b, target, param_count, is_leaf_arm, self_count, ok); },
        return_, project => { checkTagPeelArm(g, m, n.a, target, param_count, is_leaf_arm, self_count, ok); },
        scalar, logical, associated => {
            checkTagPeelArm(g, m, n.a, target, param_count, is_leaf_arm, self_count, ok);
            checkTagPeelArm(g, m, n.b, target, param_count, is_leaf_arm, self_count, ok);
        },
        apply => {
            if is_leaf_arm { ok = false; return; }
            checkTagPeelArm(g, m, n.a, target, param_count, is_leaf_arm, self_count, ok);
            checkTagPeelArm(g, m, n.b, target, param_count, is_leaf_arm, self_count, ok);
        },
        pattern_bind => {
            checkTagPeelArm(g, m, n.b, target, param_count, is_leaf_arm, self_count, ok);
            checkTagPeelArm(g, m, n.c, target, param_count, is_leaf_arm, self_count, ok);
        },
        if_stmt, if_value => {
            checkTagPeelArm(g, m, n.a, target, param_count, is_leaf_arm, self_count, ok);
            checkTagPeelArm(g, m, n.b, target, param_count, is_leaf_arm, self_count, ok);
            checkTagPeelArm(g, m, n.c, target, param_count, is_leaf_arm, self_count, ok);
        },
        match_ => {
            for inp in m.matchInputs(id) { checkTagPeelArm(g, m, inp, target, param_count, is_leaf_arm, self_count, ok); }
            for arm in m.matchArms(id) {
                checkTagPeelArm(g, m, arm.guard_, target, param_count, is_leaf_arm, self_count, ok);
                checkTagPeelArm(g, m, arm.body, target, param_count, is_leaf_arm, self_count, ok);
            }
        },
        call => {
            let info = m.call(id);
            if is_leaf_arm { ok = false; return; }
            for arg in info.arguments { checkTagPeelArm(g, m, arg, target, param_count, is_leaf_arm, self_count, ok); }
            if g.resolve(m, info.target) == target && info.arguments.len == param_count {
                self_count += 1;
            }
        },
        reference, constant => {},
        _ => { if is_leaf_arm { ok = false; } },
    }
}

// A recursive reduction over an immutable array can return a terminal row in
// its caller. Only replay the entry test when all preceding work is pure.
recursive fn pureLeafOperand(g: const Generator&, m: const Module&, id: u32, budget: i64&) -> bool {
    if id == 0 { return true; }
    if budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        // scanScalarRecursion has already verified the scalar operations, global
        // constants and immutable reads. Bound the duplicated expression and
        // exclude recursion or control transfers in the prefix itself.
        constant, reference => { return true; },
        scalar, associated => { return pureLeafOperand(g, m, n.a, budget) && pureLeafOperand(g, m, n.b, budget); },
        project => { return pureLeafOperand(g, m, n.a, budget); },
        call => {
            let call = m.call(id);
            if !scratchScalarCallee(g, m, call) { return false; }
            for arg in call.arguments { if !pureLeafOperand(g, m, arg, budget) { return false; } }
            return true;
        },
        _ => { return false; },
    }
}

recursive fn openRecordLeafReturn(g: Generator&, f: Fn&, spec: const emit::WorkerSpec&, direct: Vals, id: u32) -> u32, Val, Error {
    let m .= g.units[f.unit - 1];
    let inst = g.s.instances[f.instance_id];
    let body .= m.body(inst.key.id);
    if !body { return 0, neverVal(), Error.none; }
    let root = forwardingRoot(m, body.root);
    let rn = m.node(root);
    if rn.tag != core::Tag.suite && rn.tag != core::Tag.block_ { return 0, neverVal(), Error.none; }
    let ch = m.children(root);
    if ch.len < 3 || ch.len > 8 { return 0, neverVal(), Error.none; }
    let row = m.node(ch[0]);
    if row.tag != core::Tag.bind || row.c >= 2 { return 0, neverVal(), Error.none; }
    let read, arr, idx = resolveLazyVariantArrayRead(g, f, m, row.b);
    if !read || localRef(m, idx) == 0 { return 0, neverVal(), Error.none; }
    let params = m.bodyParameters(body);
    var has_pool = false;
    var has_index = false;
    for param, pi in params {
        if param.binding == localRef(m, arr) && spec.param_modes[pi] == 1 { has_pool = true; }
        else if !isScalarTag(tagOf(g, g.s.vals[direct.start + pi].ty)) { return 0, neverVal(), Error.none; }
        if param.binding == localRef(m, idx) { has_index = true; }
    }
    if !has_pool || !has_index || !coreTypeUnboxed(g, f.env, m, m.typeOf(row.b)) { return 0, neverVal(), Error.none; }
    var pos: i64 = 1;
    var budget: i64 = 24;
    while pos < ch.len - 1 && m.node(ch[pos]).tag == core::Tag.bind {
        let b = m.node(ch[pos]);
        if b.c >= 2 || !pureLeafOperand(g, m, b.b, budget) { return 0, neverVal(), Error.none; }
        pos += 1;
    }
    let branch = m.node(ch[pos]);
    if branch.tag != core::Tag.if_stmt || branch.c != 0 || !pureLeafOperand(g, m, branch.a, budget) { return 0, neverVal(), Error.none; }
    let leaf = m.node(unwrapSingleBody(m, branch.b));
    if leaf.tag != core::Tag.return_ || (leaf.b != 0 && leaf.b != f.fn_return_block) || !pureLeafOperand(g, m, leaf.a, budget) { return 0, neverVal(), Error.none; }

    let out, err = fresh(g, f, inst.result, id);
    if err != Error.none { return 0, neverVal(), err; }
    let done = open(g, f, OP_block);
    let saved = f.bindings;
    f.bindings = intmap::Map {};
    for param, pi in params { bindPut(g, f, param.binding, g.s.vals[direct.start + pi]); }
    for ci in 0..pos {
        let b = m.node(ch[ci]);
        let v, err = expr(g, f, b.b);
        if err != Error.none { f.bindings = saved; return 0, neverVal(), err; }
        bindPut(g, f, b.a, v);
    }
    let condition, cerr = expr(g, f, branch.a);
    if cerr != Error.none { f.bindings = saved; return 0, neverVal(), cerr; }
    lget(g, w(g, condition, 0));
    let _ = open(g, f, OP_if_);
    let v, verr = expr(g, f, leaf.a);
    f.bindings = saved;
    if verr != Error.none { return 0, neverVal(), verr; }
    lget(g, w(g, v, 0)); lset(g, w(g, out, 0));
    br(g, f, OP_br, done);
    close(g, f);
    return done, out, Error.none;
}

fn tryDetectTagLeafPeel(
    g: Generator&,
    f: Fn&,
    m: const Module&,
    root: u32,
    target: BindingRef,
    spec: const emit::WorkerSpec&,
    param_bindings: const u32[8]&,
    param_tys: const Ty[8]&,
    param_count: i64,
) -> bool {
    if spec.drop_param != 0xff || param_count < 2 || param_count > 8 { return false; }
    var cur = root;
    for _ in 0..6 {
        let n = m.node(cur);
        if n.tag == core::Tag.return_ && n.a != 0 { cur = n.a; }
        else if (n.tag == core::Tag.block_ || n.tag == core::Tag.suite) && n.b == 1 { cur = m.children(cur)[0]; }
        else { break; }
    }
    if m.node(cur).tag != core::Tag.match_ { return false; }
    if m.branchMerges(cur).len != 0 { return false; }
    let inputs = m.matchInputs(cur);
    if inputs.len != 1 { return false; }
    let ok_read, arr_n, idx_n = resolveLazyVariantArrayRead(g, f, m, inputs[0]);
    if !ok_read { return false; }
    let arr_b = localRef(m, arr_n);
    let idx_b = localRef(m, idx_n);
    if arr_b == 0 || idx_b == 0 { return false; }
    var pool_idx: i64 = -1;
    var idx_param: i64 = -1;
    for pi in 0..param_count {
        if param_bindings[pi] == arr_b && spec.param_modes[pi] == 1 { pool_idx = pi; }
        if param_bindings[pi] == idx_b && param_tys[pi] == wasmty::u32_ { idx_param = pi; }
    }
    if pool_idx < 0 || idx_param < 0 { return false; }
    for pi in 0..param_count {
        if pi != pool_idx && !isScalarTag(tagOf(g, param_tys[pi])) { return false; }
    }
    let elem_ty, eerr = g.types.lower(m, m.typeOf(inputs[0]), f.env);
    if eerr != Error.none { g.dropFailure(); return false; }
    if tagOf(g, elem_ty) != wasmty::Tag.nominal { return false; }
    let boxed, berr = isBoxed(g, f, elem_ty, cur);
    let is_niche, nerr = g.types.anyNiche(elem_ty);
    let cases, cerr = g.types.variants(elem_ty);
    if berr != Error.none || boxed || nerr != Error.none || is_niche || cerr != Error.none || cases.len < 2 {
        return false;
    }
    let elem_step, sterr = stride(g, f, elem_ty, cur);
    if sterr != Error.none || elem_step == 0 { return false; }
    let _, payload_off, poerr = g.types.sumTagInfo(elem_ty);
    if poerr != Error.none { return false; }
    var total_nodes: i64 = 0;
    var has_loop = false;
    countAstNodesAndLoops(m, cur, total_nodes, has_loop);
    if has_loop || total_nodes > 96 { return false; }
    let arms = m.matchArms(cur);
    if arms.len < 2 { return false; }
    var leaf_arm: i64 = -1;
    var leaf_ctor_tag: u32 = 0;
    var total_self: i64 = 0;
    for arm, ai in arms {
        // An earlier guarded or refutable arm has priority even for the same tag.
        if ai == 0 && arm.guard_ == 0 {
            let rows = m.armRows(arm);
            if rows.len == 1 {
                let pats = m.rowPatterns(rows[0]);
                if pats.len == 1 {
                    let pat = m.pattern(pats[0]);
                    if pat.tag == core::PatternTag.constructor && isIrrefutableSubpat(m, pat.b) {
                        let ctag = m.constructor(pat.a).tag;
                        let vpos, vperr = variantPosition(g, f, cases, ctag, cur);
                        if vperr == Error.none {
                            let is_out, voerr = g.types.variantOutlined(elem_ty, vpos);
                            if voerr == Error.none && !is_out {
                                var an: i64 = 0;
                                var al = false;
                                countAstNodesAndLoops(m, arm.body, an, al);
                                var arm_ok = !al && an <= 40;
                                var dummy_self: i64 = 0;
                                if arm_ok {
                                    checkTagPeelArm(g, m, arm.body, target, param_count, true, dummy_self, arm_ok);
                                }
                                if arm_ok {
                                    leaf_arm = ai;
                                    leaf_ctor_tag = ctag;
                                    continue;
                                }
                            }
                        }
                    }
                }
            }
        }
        var nonleaf_ok = true;
        checkTagPeelArm(g, m, arm.body, target, param_count, false, total_self, nonleaf_ok);
    }
    if leaf_arm < 0 || total_self < 1 || total_self > 6 { return false; }
    f.tag_peel_active = true;
    f.tag_peel_pool_idx = pool_idx;
    f.tag_peel_idx_param = idx_param;
    f.tag_peel_match_node = cur;
    f.tag_peel_arm_idx = leaf_arm;
    f.tag_peel_ctor_tag = leaf_ctor_tag;
    f.tag_peel_elem_ty = elem_ty;
    f.tag_peel_elem_step = elem_step;
    f.tag_peel_payload_off = payload_off;
    return true;
}

recursive fn emitTagPeelCall(
    g: Generator&,
    f: Fn&,
    spec: const emit::WorkerSpec&,
    direct: Vals,
    id: u32,
) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let key = g.s.instances[f.instance_id].key;
    let body .= m.body(key.id);
    if !body { return neverVal(), g.fail(m, id, "tag peel without body"); }
    let params = m.bodyParameters(body);
    let res_ty = g.s.instances[f.instance_id].result;

    let pool_val = g.s.vals[direct.start + f.tag_peel_pool_idx];
    let idx_val = g.s.vals[direct.start + f.tag_peel_idx_param];
    let base_loc, len_loc = ensureCheckedArray(g, f, pool_val);
    let child_idx = w(g, idx_val, 0);
    if findCheckedBound(f, child_idx, len_loc) < 0 {
        lget(g, child_idx);
        lget(g, len_loc);
        op(g, OP_i32_ge_u);
        trapBounds(g, f, id);
        recordCheckedBound(f, child_idx, len_loc);
    }
    let elem_addr = emitOffsetAddress(g, f, base_loc, child_idx, f.tag_peel_elem_step);
    let tag_local = local32(g, f);
    lget(g, elem_addr);
    let tlerr = emitTagLoad(g, f.tag_peel_elem_ty, 0);
    if tlerr != Error.none { return neverVal(), g.typeFailure(m, id); }
    lset(g, tag_local);

    let slot = g.newSlot();
    let made, merr = fresh(g, f, res_ty, id);
    if merr != Error.none { return neverVal(), merr; }
    g.s.slots[slot] = emit::Slot { true, made };

    lget(g, tag_local);
    i32Const(g, f.tag_peel_ctor_tag);
    op(g, OP_i32_eq);
    let peel_if = open(g, f, OP_if_);

    let saved_bindings = f.bindings;
    let saved_labels_base = f.labels_base;
    let saved_fn_ret_block = f.fn_return_block;
    let saved_direct_returns = f.direct_returns;
    let saved_tco_inhibit = f.tco_inhibit;
    let saved_in_prog = f.tag_peel_in_progress;

    let exit = open(g, f, OP_block);
    let s .= g.s;
    let labels_mark = s.labels.len;
    s.labels.push(emit::Label { target: 0xffffffff, depth: exit, result: slot, kind: emit::LabelKind.function });

    f.bindings = intmap::Map {};
    f.labels_base = labels_mark;
    f.fn_return_block = 0;
    f.direct_returns = false;
    f.tco_inhibit = saved_tco_inhibit + 1;
    f.tag_peel_in_progress = true;

    for param, at in params {
        bindPut(g, f, param.binding, g.s.vals[direct.start + at]);
    }
    var subpat: u32 = 0;
    var subpat_is_wild = true;
    var body_id: u32 = 0;
    {
        let pm .= g.units[f.unit - 1];
        let arm = pm.matchArms(f.tag_peel_match_node)[f.tag_peel_arm_idx];
        body_id = arm.body;
        let pat = pm.pattern(pm.rowPatterns(pm.armRows(arm)[0])[0]);
        subpat = pat.b;
        if subpat != 0 && pm.pattern(subpat).tag != core::PatternTag.wildcard {
            subpat_is_wild = false;
        }
    }
    var final_err = Error.none;
    if !subpat_is_wild {
        let cases, verr = g.types.variants(f.tag_peel_elem_ty);
        if verr != Error.none { final_err = g.typeFailure(g.units[f.unit - 1], id); }
        else {
            let vpos, vperr = variantPosition(g, f, cases, f.tag_peel_ctor_tag, id);
            if vperr != Error.none { final_err = vperr; }
            else {
                let payload_ty = g.types.variant_payloads[cases.payloads + vpos];
                let loaded, lerr = loadAt(g, f, elem_addr, f.tag_peel_payload_off, payload_ty, id);
                if lerr != Error.none { final_err = lerr; }
                else {
                    final_err = test_(g, f, subpat, loaded, false, 0, id);
                }
            }
        }
    }
    if final_err == Error.none {
        let leaf_val, lerr = stmt(g, f, body_id);
        if lerr != Error.none { final_err = lerr; }
        else if leaf_val.ty != wasmty::never {
            final_err = deliver(g, f, leaf_val, slot, id);
        }
    }
    close(g, f);
    s.labels.resize(labels_mark);
    f.bindings = saved_bindings;
    f.labels_base = saved_labels_base;
    f.fn_return_block = saved_fn_ret_block;
    f.direct_returns = saved_direct_returns;
    f.tco_inhibit = saved_tco_inhibit;
    f.tag_peel_in_progress = saved_in_prog;
    if final_err != Error.none {
        close(g, f);
        return neverVal(), final_err;
    }

    popCheckedArraysAt(f, peel_if);
    op(g, OP_else_);
    for at in 0..(direct.len as i64) {
        let arg_v = g.s.vals[direct.start + at];
        if at == f.tag_peel_pool_idx {
            let b_loc, l_loc = ensureCheckedArray(g, f, arg_v);
            lget(g, b_loc);
            lget(g, l_loc);
        } else {
            push(g, arg_v);
        }
    }
    callf(g, spec.scc_fns[0]);
    let popped, perr = pop(g, f, res_ty, id);
    if perr != Error.none { close(g, f); return neverVal(), perr; }
    let derr = deliver(g, f, popped, slot, id);
    if derr != Error.none { close(g, f); return neverVal(), derr; }
    close(g, f);
    f.checked_elems_len = 0;
    return g.s.slots[slot].value, Error.none;
}

// Collects the slots of the outer containers in a function result, when the
// result contains no boxed pointers, closures, or memory-holding sums.
// If every collected slot predates `owner_mark` (or is persistent) and no store
// escaped past `owner_mark`, the function can safely reclaim its local scratch.
// That goes for a container of containers too: a newer one can only be inside
// after a store, and `rt.escape_min_slot` has seen that.
// Arrays of plain elements go to `moves` instead: a release can move a newer one.
recursive fn fnResultOwnerSlots(g: Generator&, f: Fn&, ty: Ty, words: u32, out: u32[8]&, out_len: i64&, moves: ArrayMoves&) -> bool, Error {
    let holds, error = g.holdsMemory(ty);
    if error != Error.none { return false, error; }
    if !holds { return true, Error.none; }
    let boxed, berr = g.types.boxed(ty);
    if berr != Error.none { return false, berr; }
    if boxed { return false, Error.none; }
    let n = g.types.node(ty);
    match n.tag {
        array, view, ref, link => {
            if out_len + moves.len >= 8 { return false, Error.none; }
            // A parameter is older, unless it got another value.
            if n.tag == wasmty::Tag.array && g.s.words[words] >= f.parameter_words {
                let nested, nerr = g.holdsMemory(n.a);
                if nerr != Error.none { return false, nerr; }
                if !nested {
                    let step, serr = stride(g, f, n.a, 0);
                    if serr != Error.none { return false, serr; }
                    addMove(moves, g.s.words[words], g.s.words[words + 1], step);
                    return true, Error.none;
                }
            }
            out[out_len] = g.s.words[words];
            out_len += 1;
            return true, Error.none;
        },
        tuple => {
            var at: u32 = 0;
            for index in 0..(n.b as i64) {
                let item = g.types.tupleItems(ty)[index];
                let layout, lerr = g.types.layout(item);
                if lerr != Error.none { return false, lerr; }
                let safe, serr = fnResultOwnerSlots(g, f, item, words + at, out, out_len, moves);
                if serr != Error.none || !safe { return false, serr; }
                at += layout.len as u32;
            }
            return true, Error.none;
        },
        record => {
            var at: u32 = 0;
            for index in 0..(n.b as i64) {
                let field = g.types.recordField(ty, index).ty;
                let layout, lerr = g.types.layout(field);
                if lerr != Error.none { return false, lerr; }
                let safe, serr = fnResultOwnerSlots(g, f, field, words + at, out, out_len, moves);
                if serr != Error.none || !safe { return false, serr; }
                at += layout.len as u32;
            }
            return true, Error.none;
        },
        nominal => {
            let cases, cerr = g.types.variants(ty);
            if cerr != Error.none || cases.len != 1 { return false, cerr; }
            let payload = g.types.variant_payloads[cases.payloads];
            return fnResultOwnerSlots(g, f, payload, words, out, out_len, moves);
        },
        _ => { return false, Error.none; },
    }
}

// True when every mutable owner leaf inside a boxed closed record, tuple, or
// single-constructor nominal is unshared and non-frozen, allowing a single
// whole-box writable sentinel instead of one entry per field.
recursive fn allCoreFieldsUnsharedWritable(g: Generator&, m: const Module&, tid: TId, direct_ty: Ty, depth: i64 = 0, allow_type_param: bool = false) -> bool {
    if depth > 12 || tid == 0 || storage::isShared(m.types, tid) { return false; }
    let n = m.types.node(tid);
    if n.tag == types::Tag.usage || n.tag == types::Tag.forall {
        return allCoreFieldsUnsharedWritable(g, m, n.a, direct_ty, depth + 1, allow_type_param);
    }
    let dtag = tagOf(g, direct_ty);
    if allow_type_param && (n.tag == types::Tag.bound || n.tag == types::Tag.variable || n.tag == types::Tag.rigid) {
        if isMutableOwnerTag(dtag) { return !g.types.arrayFrozen(direct_ty); }
        return true;
    }
    if isMutableOwnerTag(dtag) {
        return !g.types.arrayFrozen(direct_ty) && (n.tag == types::Tag.array ||
            (n.tag == types::Tag.nominal && coreTypeHoldsOwnedUnshared(g, m, tid, 0)));
    }
    let holds, herr = g.holdsMemory(direct_ty);
    if herr != Error.none { return false; }
    if !holds { return true; }
    if dtag == wasmty::Tag.view || dtag == wasmty::Tag.function { return true; }
    if dtag == wasmty::Tag.nominal && n.tag == types::Tag.nominal && g.hasUnit(n.a) {
        let is_pk, _, pk_err = g.types.packedBitfieldCarrier(direct_ty);
        if pk_err != Error.none || is_pk { return false; }
        let cases, cerr = g.types.variants(direct_ty);
        if cerr != Error.none || cases.len != 1 { return false; }
        let boxed, berr = g.types.boxed(direct_ty);
        if berr != Error.none { return false; }
        if boxed {
            let outlined, oerr = g.types.variantOutlined(direct_ty, 0);
            if oerr != Error.none || outlined { return false; }
        }
        let owner .= g.units[n.a - 1];
        let ordinal, oerr2 = g.types.nominalOrdinal(owner, types::NominalIdentity { n.a, n.b });
        if oerr2 != Error.none || owner.nominal(ordinal).is_opaque { return false; }
        let ctors = owner.nominalConstructors(ordinal);
        if ctors.len != 1 { return false; }
        let cargs = m.types.nominalArguments(n);
        let dargs = g.types.nominalArguments(direct_ty);
        var next_allow_param = allow_type_param;
        if cargs.len != 0 {
            if cargs.len != dargs.len { return false; }
            for carg, ai in cargs {
                if !allCoreFieldsUnsharedWritable(g, m, carg, dargs[ai], depth + 1, allow_type_param) { return false; }
            }
            next_allow_param = true;
        }
        let payload = g.types.variant_payloads[cases.payloads];
        return allCoreFieldsUnsharedWritable(g, owner, owner.constructor(ctors[0]).payload, payload, depth + 1, next_allow_param);
    }
    if dtag == wasmty::Tag.record && n.tag == types::Tag.record && n.b == g.types.node(direct_ty).b {
        for i in 0..(n.b as i64) {
            let field = m.types.recordField(n, i);
            let name, ok = g.types.fieldNameOf(m, field.name, false);
            if !ok { return false; }
            let pos = g.types.findField(direct_ty, name);
            if pos < 0 { return false; }
            if !allCoreFieldsUnsharedWritable(g, m, field.ty, g.types.recordField(direct_ty, pos).ty, depth + 1, allow_type_param) { return false; }
        }
        return true;
    }
    if dtag == wasmty::Tag.tuple && n.tag == types::Tag.product && n.b == g.types.node(direct_ty).b {
        for ty, i in m.types.list(types::List { n.a, n.b }) {
            if !allCoreFieldsUnsharedWritable(g, m, ty, g.types.tupleItems(direct_ty)[i], depth + 1, allow_type_param) { return false; }
        }
        return true;
    }
    return false;
}

// Follow the declared ownership boundary inside a boxed block's flat byte layout,
// descending through nested inline records, tuples and single-constructor nominals.
recursive fn seedBoxedWritableLeaves(g: Generator&, f: Fn&, m: const Module&, tid: TId, ptr: u32, base_off: u32, direct_ty: Ty, depth: i64, via_writable: bool = false, allow_open_obligations: bool = true) {
    if depth > 12 || tid == 0 || storage::isShared(m.types, tid) { return; }
    if depth == 0 && base_off == 0 && allCoreFieldsUnsharedWritable(g, m, tid, direct_ty, 0) {
        recordWholeBoxWritable(f, ptr, direct_ty);
        return;
    }
    let n = m.types.node(tid);
    if n.tag == types::Tag.usage || n.tag == types::Tag.forall {
        seedBoxedWritableLeaves(g, f, m, n.a, ptr, base_off, direct_ty, depth + 1, via_writable, allow_open_obligations);
        return;
    }
    let dtag = tagOf(g, direct_ty);
    if isMutableOwnerTag(dtag) {
        if !g.types.arrayFrozen(direct_ty) && (n.tag == types::Tag.array ||
            (n.tag == types::Tag.nominal && coreTypeHoldsOwnedUnshared(g, m, tid, 0)) ||
            (via_writable && (n.tag == types::Tag.bound || n.tag == types::Tag.variable || n.tag == types::Tag.rigid))) {
            recordWritableField(g, f, ptr, base_off, direct_ty);
        }
        return;
    }
    if dtag == wasmty::Tag.nominal && n.tag == types::Tag.nominal && g.hasUnit(n.a) {
        let is_pk, _, pk_err = g.types.packedBitfieldCarrier(direct_ty);
        if pk_err != Error.none || is_pk { return; }
        let cases, cerr = g.types.variants(direct_ty);
        if cerr != Error.none || cases.len != 1 { return; }
        let boxed, berr = g.types.boxed(direct_ty);
        if berr != Error.none { return; }
        if boxed {
            let outlined, oerr = g.types.variantOutlined(direct_ty, 0);
            if oerr != Error.none || outlined { return; }
        }
        let owner .= g.units[n.a - 1];
        let ordinal, oerr2 = g.types.nominalOrdinal(owner, types::NominalIdentity { n.a, n.b });
        if oerr2 != Error.none || owner.nominal(ordinal).is_opaque { return; }
        let ctors = owner.nominalConstructors(ordinal);
        if ctors.len != 1 { return; }
        let payload = g.types.variant_payloads[cases.payloads];
        seedBoxedWritableLeaves(g, f, owner, owner.constructor(ctors[0]).payload, ptr, base_off, payload, depth + 1, via_writable, allow_open_obligations);
    } else if dtag == wasmty::Tag.record && n.tag == types::Tag.record {
        for i in 0..(n.b as i64) {
            let field = m.types.recordField(n, i);
            let name, ok = g.types.fieldNameOf(m, field.name, false);
            if !ok { continue; }
            let pos = g.types.findField(direct_ty, name);
            if pos < 0 { continue; }
            let off, oerr = g.types.recordFieldByteOffset(direct_ty, pos);
            if oerr != Error.none { continue; }
            seedBoxedWritableLeaves(g, f, m, field.ty, ptr, base_off + off, g.types.recordField(direct_ty, pos).ty, depth + 1, via_writable, allow_open_obligations);
        }
    } else if dtag == wasmty::Tag.tuple && n.tag == types::Tag.product && n.b == g.types.node(direct_ty).b {
        for ty, i in m.types.list(types::List { n.a, n.b }) {
            let off, oerr = g.types.tupleItemByteOffset(direct_ty, i);
            if oerr != Error.none { continue; }
            seedBoxedWritableLeaves(g, f, m, ty, ptr, base_off + off, g.types.tupleItems(direct_ty)[i], depth + 1, via_writable, allow_open_obligations);
        }
    } else if allow_open_obligations && (n.tag == types::Tag.bound || n.tag == types::Tag.variable || n.tag == types::Tag.rigid) && m.unit == f.unit {
        // Polymorphic open-record `own` parameter: seed concrete unshared fields
        // proven by the active function's field obligations.
        let obody .= enclosingBody(g, f);
        if !obody { return; }
        var rec_ty = direct_ty;
        if dtag == wasmty::Tag.nominal {
            let is_pk, _, pk_err = g.types.packedBitfieldCarrier(rec_ty);
            if pk_err != Error.none || is_pk { return; }
            let cases, cerr = g.types.variants(rec_ty);
            if cerr != Error.none || cases.len != 1 { return; }
            let boxed, berr = g.types.boxed(rec_ty);
            if berr != Error.none { return; }
            if boxed {
                let outlined, oerr = g.types.variantOutlined(rec_ty, 0);
                if oerr != Error.none || outlined { return; }
            }
            rec_ty = g.types.variant_payloads[cases.payloads];
        }
        if tagOf(g, rec_ty) != wasmty::Tag.record { return; }
        let obs = obody.scheme.obligations;
        var row_vars: u32[16] = [0; 16];
        var row_len: i64 = 1;
        row_vars[0] = tid;
        var updated_names: u32[16] = [0; 16];
        var updated_len: i64 = 0;
        for _ in 0..16 {
            var grew = false;
            for at in 0..(obs.len as i64) {
                let goal = m.obligations[obs.start + at];
                if goal.kind != types::ObligationKind.update || goal.ty == 0 || goal.result == 0 { continue; }
                var gty = goal.ty;
                while gty > types::never && (m.types.node(gty).tag == types::Tag.usage || m.types.node(gty).tag == types::Tag.forall) {
                    gty = m.types.node(gty).a;
                }
                let gn = m.types.node(gty);
                var matched = false;
                for ri in 0..row_len {
                    let rn = m.types.node(row_vars[ri]);
                    if gty == row_vars[ri] || (gn.tag == rn.tag && gn.a == rn.a && gn.b == rn.b) { matched = true; break; }
                }
                if !matched { continue; }
                var gr = goal.result;
                while gr > types::never && (m.types.node(gr).tag == types::Tag.usage || m.types.node(gr).tag == types::Tag.forall) {
                    gr = m.types.node(gr).a;
                }
                let grn = m.types.node(gr);
                if grn.tag != types::Tag.bound && grn.tag != types::Tag.variable && grn.tag != types::Tag.rigid { continue; }
                var seen = false;
                for ri in 0..row_len {
                    let rn = m.types.node(row_vars[ri]);
                    if gr == row_vars[ri] || (grn.tag == rn.tag && grn.a == rn.a && grn.b == rn.b) { seen = true; break; }
                }
                if !seen && row_len < 16 {
                    row_vars[row_len] = gr;
                    row_len += 1;
                    grew = true;
                }
                let un, uok = g.types.fieldNameOf(m, goal.name, false);
                if uok && updated_len < 16 {
                    var useen = false;
                    for ui in 0..updated_len { if updated_names[ui] == un { useen = true; break; } }
                    if !useen { updated_names[updated_len] = un; updated_len += 1; }
                }
            }
            if !grew { break; }
        }
        for at in 0..(obs.len as i64) {
            let goal = m.obligations[obs.start + at];
            if (goal.kind != types::ObligationKind.field && goal.kind != types::ObligationKind.writable_field) ||
                goal.ty == 0 || goal.result == 0 { continue; }
            var gty = goal.ty;
            while gty > types::never && (m.types.node(gty).tag == types::Tag.usage || m.types.node(gty).tag == types::Tag.forall) {
                gty = m.types.node(gty).a;
            }
            let gn = m.types.node(gty);
            let is_base = gty == tid || (gn.tag == n.tag && gn.a == n.a && gn.b == n.b);
            var is_chain = is_base;
            if !is_chain {
                for ri in 1..row_len {
                    let rn = m.types.node(row_vars[ri]);
                    if gty == row_vars[ri] || (gn.tag == rn.tag && gn.a == rn.a && gn.b == rn.b) { is_chain = true; break; }
                }
            }
            if !is_chain { continue; }
            let name, ok = g.types.fieldNameOf(m, goal.name, false);
            if !ok { continue; }
            if !is_base {
                var overwritten = false;
                for ui in 0..updated_len { if updated_names[ui] == name { overwritten = true; break; } }
                if overwritten { continue; }
            }
            let pos = g.types.findField(rec_ty, name);
            if pos < 0 { continue; }
            let off, oerr = g.types.recordFieldByteOffset(rec_ty, pos);
            if oerr != Error.none { continue; }
            let next_w = via_writable || goal.kind == types::ObligationKind.writable_field;
            seedBoxedWritableLeaves(g, f, m, goal.result, ptr, base_off + off, g.types.recordField(rec_ty, pos).ty, depth + 1, next_w);
        }
    }
}

// Follow the declared ownership boundary as well as the concrete flattened
// layout. Shared wrappers around records are erased during type lowering.
recursive fn seedWritableLeaves(g: Generator&, f: Fn&, m: const Module&, tid: TId, value: Val, depth: i64 = 0, via_writable: bool = false, allow_open_obligations: bool = true) {
    if depth > 12 || tid == 0 || value.len == 0 || storage::isShared(m.types, tid) { return; }
    let n = m.types.node(tid);
    if n.tag == types::Tag.usage || n.tag == types::Tag.forall {
        seedWritableLeaves(g, f, m, n.a, value, depth + 1, via_writable, allow_open_obligations);
        return;
    }
    let tag = tagOf(g, value.ty);
    if isMutableOwnerTag(tag) {
        if value.len == 2 && !g.types.arrayFrozen(value.ty) && (n.tag == types::Tag.array ||
            (n.tag == types::Tag.nominal && coreTypeHoldsOwnedUnshared(g, m, tid, 0)) ||
            (via_writable && (n.tag == types::Tag.bound || n.tag == types::Tag.variable || n.tag == types::Tag.rigid))) {
            recordMutableScoped(g, f, value);
        }
        return;
    }
    let boxed, err = g.types.boxed(value.ty);
    if err != Error.none || (boxed && value.len != 1) { return; }
    if boxed {
        seedBoxedWritableLeaves(g, f, m, tid, w(g, value, 0), 0, value.ty, depth, via_writable, allow_open_obligations);
        return;
    }
    if tag == wasmty::Tag.nominal && n.tag == types::Tag.nominal && g.hasUnit(n.a) {
        let cases, cerr = g.types.variants(value.ty);
        if cerr != Error.none || cases.len != 1 { return; }
        let owner .= g.units[n.a - 1];
        let ordinal, oerr = g.types.nominalOrdinal(owner, types::NominalIdentity { n.a, n.b });
        if oerr != Error.none || owner.nominal(ordinal).is_opaque { return; }
        let ctors = owner.nominalConstructors(ordinal);
        if ctors.len != 1 { return; }
        let payload = g.types.variant_payloads[cases.payloads];
        let layout, lerr = g.types.layout(payload);
        if lerr != Error.none || layout.len != value.len { return; }
        let inner = Val { payload, value.start, value.len };
        seedWritableLeaves(g, f, owner, owner.constructor(ctors[0]).payload, inner, depth + 1, via_writable, allow_open_obligations);
    } else if tag == wasmty::Tag.record && n.tag == types::Tag.record {
        for i in 0..(n.b as i64) {
            let field = m.types.recordField(n, i);
            let name, ok = g.types.fieldNameOf(m, field.name, false);
            if !ok { continue; }
            let pos = g.types.findField(value.ty, name);
            if pos < 0 { continue; }
            let part, perr = recordField(g, f, value, pos, 0);
            if perr == Error.none { seedWritableLeaves(g, f, m, field.ty, part, depth + 1, via_writable, allow_open_obligations); }
        }
    } else if tag == wasmty::Tag.tuple && n.tag == types::Tag.product && n.b == g.types.node(value.ty).b {
        for ty, i in m.types.list(types::List { n.a, n.b }) {
            let part, perr = tupleItem(g, f, value, i, 0);
            if perr == Error.none { seedWritableLeaves(g, f, m, ty, part, depth + 1, via_writable, allow_open_obligations); }
        }
    } else if allow_open_obligations && (n.tag == types::Tag.bound || n.tag == types::Tag.variable || n.tag == types::Tag.rigid) && m.unit == f.unit {
        let obody .= enclosingBody(g, f);
        if !obody { return; }
        var inner = value;
        if tag == wasmty::Tag.nominal {
            let cases, cerr = g.types.variants(value.ty);
            if cerr != Error.none || cases.len != 1 { return; }
            let payload = g.types.variant_payloads[cases.payloads];
            let layout, lerr = g.types.layout(payload);
            if lerr != Error.none || layout.len != value.len { return; }
            inner = Val { payload, value.start, value.len };
        }
        if tagOf(g, inner.ty) != wasmty::Tag.record { return; }
        let obs = obody.scheme.obligations;
        for at in 0..(obs.len as i64) {
            let goal = m.obligations[obs.start + at];
            if (goal.kind != types::ObligationKind.field && goal.kind != types::ObligationKind.writable_field) ||
                goal.ty == 0 || goal.result == 0 { continue; }
            var gty = goal.ty;
            while gty > types::never && (m.types.node(gty).tag == types::Tag.usage || m.types.node(gty).tag == types::Tag.forall) {
                gty = m.types.node(gty).a;
            }
            let gn = m.types.node(gty);
            if gty != tid && !(gn.tag == n.tag && gn.a == n.a && gn.b == n.b) { continue; }
            let name, ok = g.types.fieldNameOf(m, goal.name, false);
            if !ok { continue; }
            let pos = g.types.findField(inner.ty, name);
            if pos < 0 { continue; }
            let part, perr = recordField(g, f, inner, pos, 0);
            let next_w = via_writable || goal.kind == types::ObligationKind.writable_field;
            if perr == Error.none { seedWritableLeaves(g, f, m, goal.result, part, depth + 1, next_w); }
        }
    }
}
fn lambdaParamTakesOver(m: const Module&, ty: u32) -> bool {
    if ty == 0 || ty >= m.types.nodes.len { return false; }
    let shape = m.types.node(ty);
    if shape.tag != types::Tag.function { return false; }
    let first = m.types.node(shape.a);
    return first.tag == types::Tag.usage && first.b == types::usageCode(squid_parse_ast::usagekind_own);
}

// Whether Core type `tid` in `m` provably holds an unshared owned storage container
// (`#[T]`, `#[n; T]`, `%[T]`, or `~[T]`), matching `uniqueness.holds` without
// letting `*T` (`shared`, erased in Direct) masquerade as owned storage.
recursive fn coreTypeHoldsOwnedUnshared(g: Generator&, m: const Module&, tid: TId, depth: i64) -> bool {
    if tid <= types::never || depth > 16 { return false; }
    let n = m.types.node(tid);
    match n.tag {
        usage, forall => { return coreTypeHoldsOwnedUnshared(g, m, n.a, depth + 1); },
        array => { return true; },
        product => {
            for item in m.types.list(types::List { n.a, n.b }) {
                if coreTypeHoldsOwnedUnshared(g, m, item, depth + 1) { return true; }
            }
            return false;
        },
        record => {
            for idx in 0..(n.b as i64) {
                if coreTypeHoldsOwnedUnshared(g, m, m.types.recordField(n, idx).ty, depth + 1) { return true; }
            }
            return false;
        },
        nominal => {
            let skind = storage::identity(n.a, n.b);
            if skind.present {
                return skind.value == storage::sized_array ||
                    skind.value == storage::min_length_array ||
                    skind.value == storage::packed ||
                    skind.value == storage::seq;
            }
            if !g.hasUnit(n.a) { return false; }
            let owner .= g.units[n.a - 1];
            let ordinal, err = g.types.nominalOrdinal(owner, types::NominalIdentity { n.a, n.b });
            if err != Error.none { return false; }
            let nom = owner.nominal(ordinal);
            if nom.is_opaque && owner.name(nom.diagnostic_name) != "String" { return false; }
            let ctors = owner.nominalConstructors(ordinal);
            if ctors.len != 1 { return false; }
            let payload = owner.constructor(ctors[0]).payload;
            if payload == 0 { return false; }
            return coreTypeHoldsOwnedUnshared(g, owner, payload, depth + 1);
        },
        _ => { return false; },
    }
}

// Whether Direct `copiedBox` type `ty` is a single-constructor nominal holding
// unshared owned storage (so `uniqueness` prevents a caller from holding a live
// interior `readFlat` pointer across an `own` spend of an enclosing record).
fn directCopiedBoxHoldsOwned(g: Generator&, ty: Ty) -> bool {
    let n = g.types.node(ty);
    if n.tag != wasmty::Tag.nominal { return false; }
    let nom_id = g.types.nominalIdentity(ty);
    if !g.hasUnit(nom_id.unit) { return false; }
    let owner .= g.units[nom_id.unit - 1];
    let ordinal, oerr = g.types.nominalOrdinal(owner, nom_id);
    if oerr != Error.none { return false; }
    let ctors = owner.nominalConstructors(ordinal);
    if ctors.len != 1 { return false; }
    let payload = owner.constructor(ctors[0]).payload;
    return payload != 0 && coreTypeHoldsOwnedUnshared(g, owner, payload, 0);
}

// Whether no strict descendant (`check_self == true`) of Direct type `ty` is a
// `copiedBox` that could be read via an interior `readFlat` pointer without holding
// unshared owned storage (which `uniqueness` tracks as a loan preventing `own` spend).
recursive fn directSubfieldsOwnSafe(g: Generator&, f: const Fn&, ty: Ty, check_self: bool, depth: i64) -> bool {
    if depth > 16 { return false; }
    let n = g.types.node(ty);
    if check_self {
        let cb, cberr = copiedBox(g, f, ty, 0);
        if cberr != Error.none { return false; }
        if cb && !directCopiedBoxHoldsOwned(g, ty) { return false; }
    }
    match n.tag {
        tuple => {
            for at in 0..(n.b as i64) {
                if !directSubfieldsOwnSafe(g, f, g.types.words[n.a + at], true, depth + 1) { return false; }
            }
            return true;
        },
        record => {
            for idx in 0..(n.b as i64) {
                if !directSubfieldsOwnSafe(g, f, g.types.recordField(ty, idx).ty, true, depth + 1) { return false; }
            }
            return true;
        },
        nominal => {
            let cases, cerr = g.types.variants(ty);
            if cerr != Error.none { return false; }
            if cases.len == 1 {
                return directSubfieldsOwnSafe(g, f, g.types.variant_payloads[cases.payloads], false, depth + 1);
            }
            for ci in 0..(cases.len as i64) {
                if !directSubfieldsOwnSafe(g, f, g.types.variant_payloads[cases.payloads + ci], true, depth + 1) { return false; }
            }
            return true;
        },
        _ => { return true; },
    }
}
// Over-approximation of whether Direct type `ty` may hold owned storage
// (`#[T]`, `%[T]`, `~[T]`, ref, link). Used to decide when extracting a
// pure-data `copiedBox` field must snapshot to forbid escaping interior pointers.
recursive fn directTypeMayHoldOwned(g: Generator&, ty: Ty, depth: i64) -> bool {
    if depth > 16 { return true; }
    let n = g.types.node(ty);
    match n.tag {
        array, packed, seq, ref, link => { return true; },
        tuple => {
            for at in 0..(n.b as i64) {
                if directTypeMayHoldOwned(g, g.types.words[n.a + at], depth + 1) { return true; }
            }
            return false;
        },
        record => {
            for idx in 0..(n.b as i64) {
                if directTypeMayHoldOwned(g, g.types.recordField(ty, idx).ty, depth + 1) { return true; }
            }
            return false;
        },
        nominal => {
            let is_rec, rerr = g.types.isRecursive(ty);
            if rerr != Error.none || is_rec { return true; }
            let cases, cerr = g.types.variants(ty);
            if cerr != Error.none { return true; }
            for ci in 0..(cases.len as i64) {
                if directTypeMayHoldOwned(g, g.types.variant_payloads[cases.payloads + ci], depth + 1) { return true; }
            }
            return false;
        },
        _ => { return false; },
    }
}

// Finds the RHS expression of a local `bind` for `binding` by walking enclosing
// `suite`/`block_` nodes via the cached parent table.
fn findLocalBindRhs(g: Generator&, m: const Module&, from_node: u32, binding: u32) -> u32 {
    if from_node == 0 || binding == 0 { return 0; }
    let pbase = ensureNodeParents(g, m) as i64;
    var cur = from_node;
    var depth: i64 = 0;
    while cur != 0 && depth < 12 {
        let p = g.s.node_parent_vals[pbase + (cur as i64)];
        if p == 0 { break; }
        let pn = m.node(p);
        if pn.tag == core::Tag.suite || pn.tag == core::Tag.block_ || pn.tag == core::Tag.use_batch {
            let ch = m.children(p);
            var scanned: i64 = 0;
            for child in ch {
                if child == cur { break; }
                scanned += 1;
                if scanned > 128 { break; }
                let cn = m.node(child);
                if cn.tag == core::Tag.bind && cn.a == binding && cn.c < 2 && cn.b != 0 {
                    return cn.b;
                }
            }
        }
        cur = p;
        depth += 1;
    }
    return 0;
}

// Whether every use of `binding` is a read-only `project` (so the container
// itself is never mutated in place or passed `own` to any callee).
fn bindingOnlyProjected(g: Generator&, f: const Fn&, m: const Module&, binding: u32) -> bool {
    let pbase = ensureNodeParents(g, m) as i64;
    let base_r = ensureLocalRefs(g, m);
    var ref_c: u32 = 0;
    var cur_r = g.s.local_refs_head[(base_r as i64) + (binding as i64)];
    while cur_r != 0 {
        let rn = g.s.local_refs_node[(cur_r - 1) as i64];
        cur_r = g.s.local_refs_next[(cur_r - 1) as i64];
        ref_c += 1;
        let p = g.s.node_parent_vals[pbase + (rn as i64)];
        if p == 0 { return false; }
        let pn = m.node(p);
        if pn.tag != core::Tag.project || pn.a != rn { return false; }
    }
    return uses(g, f, binding) == ref_c;
}

// Whether an expression may alias a live mutable owned-storage container after
// extracting or destructuring a field. Fresh rvalues (`call`, `product`,
// `record`, `construct`, etc.) cannot be mutated through a separate root after
// extraction, and any inner projections already upheld Rule X when constructed.
recursive fn exprMayAliasLiveOwnedRoot(g: Generator&, f: const Fn&, m: const Module&, id: u32, depth: i64) -> bool {
    if id == 0 || depth > 16 { return true; }
    let n = m.node(id);
    match n.tag {
        call, apply, product, record, construct, array, constant, scalar => { return false; },
        reference => {
            let rb = localRef(m, id);
            if rb != 0 && m.binding(rb).kind != iface::Kind.parameter && !bindingCaptured(g, f, rb) &&
                (uses(g, f, rb) == 1 || bindingOnlyProjected(g, f, m, rb)) {
                var init = m.binding(rb).initializer;
                if init == 0 { init = findLocalBindRhs(g, m, id, rb); }
                if init != 0 {
                    return exprMayAliasLiveOwnedRoot(g, f, m, init, depth + 1);
                }
            }
            return true;
        },
        suite, use_batch => {
            let ch = m.children(id);
            if ch.len == 0 { return false; }
            return exprMayAliasLiveOwnedRoot(g, f, m, ch[ch.len - 1], depth + 1);
        },
        block_ => {
            let ch = m.children(id);
            if ch.len == 0 { return false; }
            for i in 0..(ch.len - 1) {
                let ct = m.node(ch[i]).tag;
                if ct != core::Tag.bind && ct != core::Tag.pattern_bind && ct != core::Tag.update { return true; }
            }
            let last = m.node(ch[ch.len - 1]);
            if last.tag == core::Tag.return_ && last.b == id && last.a != 0 {
                return exprMayAliasLiveOwnedRoot(g, f, m, last.a, depth + 1);
            }
            return true;
        },
        if_value => {
            return exprMayAliasLiveOwnedRoot(g, f, m, n.b, depth + 1) ||
                exprMayAliasLiveOwnedRoot(g, f, m, n.c, depth + 1);
        },
        _ => { return true; },
    }
}

// Whether extracting a `copiedBox` field `field_ty` from a boxed container of
// type `container_ty` must snapshot into a fresh stack block so no interior
// pointer into an owned-storage container can escape across an `own` spend.
fn directNeedsOwnedExtractSnapshot(g: Generator&, f: const Fn&, container_ty: Ty, field_ty: Ty, id: u32) -> bool {
    let fcb, fcberr = copiedBox(g, f, field_ty, id);
    if fcberr != Error.none || !fcb { return false; }
    if directCopiedBoxHoldsOwned(g, field_ty) { return false; }
    return directTypeMayHoldOwned(g, container_ty, 0);
}

fn ownBoxedParamFlags(g: Generator&, f: const Fn&, m: const Module&, obligations: types::List, param_core_ty: TId, param_ty: Ty) -> u32, bool {
    let cb, cberr = copiedBox(g, f, param_ty, 0);
    if cberr != Error.none || !cb { return 0, false; }
    var holds = coreTypeHoldsOwnedUnshared(g, m, param_core_ty, 0);
    if !holds {
        var formal = param_core_ty;
        while formal > types::never &&
            (m.types.node(formal).tag == types::Tag.usage || m.types.node(formal).tag == types::Tag.forall) {
            formal = m.types.node(formal).a;
        }
        for at in 0..(obligations.len as i64) {
            let goal = m.obligations[obligations.start + at];
            if (goal.kind != types::ObligationKind.field && goal.kind != types::ObligationKind.writable_field) ||
                goal.ty != formal || goal.result == 0 { continue; }
            if coreTypeHoldsOwnedUnshared(g, m, goal.result, 0) { holds = true; break; }
        }
    }
    if !holds && !storage::isShared(m.types, param_core_ty) {
        holds = directCopiedBoxHoldsOwned(g, param_ty);
    }
    if !holds { return 0, false; }
    // Escaping pure-data `copiedBox` extractions from owned-storage containers
    // are snapshotted at the extraction site, so no live interior pointer into
    // `param_ty` can survive into this `own` parameter.
    return UNIQUE_BOXED_PREEXISTING, true;
}

// At this many owners keep the general, multi-result compaction policy.
let frame_compaction_owners: u32 = 8;

// Gives back what a function opened, unless something older or one of the `kept` owners of its result is part of it.
// Newer arrays of the result, which are in `moves`, stay if there is enough else to give back.
// Most calls open nothing, so that this is tested first.
fn releaseFrame(g: Generator&, f: Fn&, owner_mark: u32, stack_mark: u32, escaped: u32, kept: const u32[:], moves: ArrayMoves&) {
    let rt = g.runtime_();
    // Most calls open nothing that is still there.
    gget(g, rt.owner_top);
    lget(g, owner_mark);
    op(g, OP_i32_xor);
    gget(g, rt.stack_pointer);
    lget(g, stack_mark);
    op(g, OP_i32_xor);
    op(g, OP_i32_or);
    let _ = open(g, f, OP_if_);
    lget(g, escaped);
    lget(g, owner_mark);
    op(g, OP_i32_ge_u);
    for slot in kept {
        openedSince(g, owner_mark, slot);
        op(g, OP_i32_eqz);
        op(g, OP_i32_and);
    }
    let _ = open(g, f, OP_if_);
    if moves.len != 0 {
        for index in 0..moves.len {
            openedSince(g, owner_mark, moves.items[index].slot);
            if index != 0 { op(g, OP_i32_or); }
        }
        let _ = open(g, f, OP_if_);
        gget(g, rt.owner_top);
        lget(g, owner_mark);
        op(g, OP_i32_sub);
        i32Const(g, frame_compaction_owners * rt::entry_bytes);
        op(g, OP_i32_ge_u);
        let _ = open(g, f, OP_if_);
        for index in 0..moves.len {
            let base = local32(g, f);
            let length = local32(g, f);
            let cap = local32(g, f);
            moves.items[index].base = base;
            moves.items[index].length = length;
            moves.items[index].cap = cap;
            if moves.len > 1 {
                let before = local32(g, f);
                moves.items[index].twin = before;
                lget(g, moves.items[index].slot);
                lset(g, before);
            }
            lget(g, moves.items[index].slot);
            lget(g, owner_mark);
            i32Const(g, moves.items[index].step);
            callf(g, rt.take_array);
            lset(g, cap);
            lset(g, length);
            lset(g, base);
        }
        releaseTo(g, owner_mark, stack_mark);
        for index in 0..moves.len {
            let moved = moves.items[index];
            lget(g, moved.cap);
            let _ = open(g, f, OP_if_);
            lget(g, moved.base);
            lget(g, moved.length);
            lget(g, moved.cap);
            callf(g, rt.open);
            lset(g, moved.generation);
            lset(g, moved.slot);
            close(g, f);
        }
        // The same array can be in the result more than once. Only the first one has been taken out.
        for index in 1..moves.len {
            for earlier in 0..index {
                lget(g, moves.items[index].twin);
                lget(g, moves.items[earlier].twin);
                op(g, OP_i32_eq);
                let _ = open(g, f, OP_if_);
                lget(g, moves.items[earlier].slot);
                lset(g, moves.items[index].slot);
                lget(g, moves.items[earlier].generation);
                lset(g, moves.items[index].generation);
                close(g, f);
            }
        }
        if moves.len == 1 && kept.len == 0 {
            // The outer guards prove a fresh plain result with no escaping store.
            // Below the count threshold only try an allocation-free move.
            op(g, OP_else_);
            let moved = moves.items[0];
            lget(g, moved.slot);
            lget(g, moved.generation);
            lget(g, owner_mark);
            lget(g, stack_mark);
            callf(g, rt.compact_small_array);
            lset(g, moved.generation);
            lset(g, moved.slot);
        }
        close(g, f);
        op(g, OP_else_);
    }
    releaseTo(g, owner_mark, stack_mark);
    if moves.len != 0 { close(g, f); }
    close(g, f);
    close(g, f);
}

// Resolve only actual projections, never the unused siblings of a record.
// Val slices use the original parameter words. No boxes are opened here.
struct ParamScan {
    bindings: u32[96] = [0; 96],
    values: Val[96] = [Val {}; 96],
    count: i64 = 0,
    base: i64 = 0,
    leaves: Val[64] = [Val {}; 64],
    first_branch: u32[64] = [0; 64],
    repeated: bool[64] = [false; 64],
    // Bit i names leaves[i]. Required reads intersect at branch joins.
    required: u64 = 0,
    exits: u64 = 0xffffffffffffffff,
    accessed: u64 = 0,
    forwarded: u64 = 0,
    has_loop: bool = false,
    wide_result: bool = false,
    used: i64 = 0,
    budget: i64 = 4096,
}
fn addParamAlias(scan: ParamScan&, binding: u32, value: Val) {
    if binding == 0 || value.len < 2 || scan.count >= 96 { return; }
    scan.bindings[scan.count] = binding;
    scan.values[scan.count] = value;
    scan.count += 1;
}
fn flatParamPayload(g: Generator&, value: Val) -> Val {
    if value.len < 2 { return neverVal(); }
    let boxed, err = g.types.boxed(value.ty);
    if err != Error.none || boxed { return neverVal(); }
    if tagOf(g, value.ty) != wasmty::Tag.nominal { return value; }
    let cases, cerr = g.types.variants(value.ty);
    if cerr != Error.none || cases.len != 1 { return neverVal(); }
    let ty = g.types.variant_payloads[cases.payloads];
    let layout, lerr = g.types.layout(ty);
    if lerr != Error.none || layout.len != value.len { return neverVal(); }
    return Val { ty, value.start, value.len };
}
recursive fn paramValue(g: Generator&, f: const Fn&, m: const Module&, scan: const ParamScan&, id: u32, depth: i64 = 0) -> Val {
    if id == 0 || depth > 12 { return neverVal(); }
    let n = m.node(id);
    if n.tag == core::Tag.reference {
        let binding = localRef(m, id);
        for i in scan.base..scan.count {
            if scan.bindings[i] == binding { return scan.values[i]; }
        }
    } else if n.tag == core::Tag.storage {
        let op, e = ops::opFromCode(n.c);
        if e == err::Error.none && ops::formsView(op) {
            let parent = paramValue(g, f, m, scan, m.children(id)[0], depth + 1);
            if parent.len == 4 && tagOf(g, parent.ty) == wasmty::Tag.view { return parent; }
        }
    } else if n.tag == core::Tag.project {
        let parent = paramValue(g, f, m, scan, n.a, depth + 1);
        let rec = flatParamPayload(g, parent);
        if rec.len == 0 { return neverVal(); }
        if tagOf(g, rec.ty) == wasmty::Tag.record {
            let name, ok = projectionFieldId(g, m, n.b);
            if !ok { return neverVal(); }
            let pos = g.types.findField(rec.ty, name);
            if pos < 0 { return neverVal(); }
            let field, err = recordField(g, f, rec, pos, 0);
            if err == Error.none { return field; }
        } else if tagOf(g, rec.ty) == wasmty::Tag.tuple {
            let vs = m.projectionVariants(n.b);
            if vs.len != 1 || vs[0].field >= g.types.tupleItems(rec.ty).len { return neverVal(); }
            let part, err = tupleItem(g, f, rec, vs[0].field, 0);
            if err == Error.none { return part; }
        }
    }
    return neverVal();
}
recursive fn paramPattern(g: Generator&, f: const Fn&, m: const Module&, scan: ParamScan&, pattern: u32, value: Val, depth: i64 = 0) {
    if pattern == 0 || value.len < 2 || depth > 12 { return; }
    let pat = m.pattern(pattern);
    if pat.tag == core::PatternTag.bind { addParamAlias(scan, pat.a, value); return; }
    let inner = flatParamPayload(g, value);
    if inner.len == 0 { return; }
    if pat.tag == core::PatternTag.constructor && tagOf(g, value.ty) == wasmty::Tag.nominal {
        paramPattern(g, f, m, scan, pat.b, inner, depth + 1);
    } else if pat.tag == core::PatternTag.product && tagOf(g, inner.ty) == wasmty::Tag.tuple {
        let children = m.patternChildren(pattern);
        if children.len != g.types.tupleItems(inner.ty).len { return; }
        for child, i in children {
            let part, err = tupleItem(g, f, inner, i, 0);
            if err == Error.none { paramPattern(g, f, m, scan, child, part, depth + 1); }
        }
    } else if (pat.tag == core::PatternTag.product || pat.tag == core::PatternTag.record_payload) &&
        tagOf(g, inner.ty) == wasmty::Tag.record && pat.b != 0 {
        // Named record patterns are products. Positional constructor
        // patterns have a record_payload around their children.
        let rec = m.types.node(storage::unwrapShared(m.types, pat.ty));
        if rec.tag != types::Tag.record { return; }
        let single = pat.tag == core::PatternTag.record_payload && rec.b == 1;
        let children = if pat.tag == core::PatternTag.product { pattern } else { pat.b };
        if !single && (m.pattern(children).tag != core::PatternTag.product || m.patternChildren(children).len != rec.b) { return; }
        for i in 0..(rec.b as i64) {
            let name, ok = g.types.fieldNameOf(m, m.types.recordField(rec, i).name, false);
            if !ok { continue; }
            let pos = g.types.findField(inner.ty, name);
            if pos < 0 { continue; }
            let field, err = recordField(g, f, inner, pos, 0);
            let child = if single { pat.b } else { m.patternChildren(children)[i] };
            if err == Error.none { paramPattern(g, f, m, scan, child, field, depth + 1); }
        }
    }
}
fn countParamUse(g: const Generator&, f: const Fn&, scan: ParamScan&, value: Val, branch: u32, looped: bool,
    forwarded: bool = false, length_only: bool = false) {
    if value.len < 2 { return; }
    let tag = tagOf(g, value.ty);
    if tag != wasmty::Tag.array && tag != wasmty::Tag.view { return; }
    var i: i64 = 0;
    while i < scan.used && scan.leaves[i].start != value.start { i += 1; }
    if i == 64 { return; }
    if i == scan.used { scan.leaves[i] = value; scan.used += 1; }
    let bit = (1 as u64) << (i as u32);
    // Keep checks inside inline expansions when only part of a wide
    // result might be demanded. An outer unconditional read still wins.
    if !scan.wide_result || (scan.base == 0 && !forwarded) { scan.required |= bit; }
    if length_only { return; }
    if forwarded {
        if (scan.forwarded & bit) != 0 { scan.repeated[i] = true; }
        scan.forwarded |= bit;
    } else { scan.accessed |= bit; }
    if looped && !f.exported { scan.repeated[i] = true; }
    if branch != 0 {
        if scan.first_branch[i] != 0 && scan.first_branch[i] != branch { scan.repeated[i] = true; }
        scan.first_branch[i] = branch;
    }
}
// A push source is a curried function of a step and a seed. Only follow
// its captured reads if the consumer actually drives it in this body.
recursive fn drivesParam(m: const Module&, id: u32, binding: u32, depth: u32 = 0) -> bool {
    if id == 0 || binding == 0 || depth >= 8 { return false; }
    let n = m.node(id);
    match n.tag {
        suite, block_, use_batch => {
            var driver = binding;
            for child in m.children(id) {
                let stmt = m.node(child);
                // Lowering a stream parameter binds a forwarding closure.
                // Its construction alone does not read the source.
                if stmt.tag == core::Tag.bind && stmt.c == 0 && capturedDriver(m, stmt.b, driver) != 0 {
                    driver = stmt.a;
                } else if drivesParam(m, child, driver, depth + 1) { return true; }
            }
        },
        bind, pattern_bind => { return drivesParam(m, n.b, binding, depth + 1); },
        return_, project => { return drivesParam(m, n.a, binding, depth + 1); },
        call => {
            let ci = m.call(id);
            return (ci.target.unit == 0 || ci.target.unit == m.unit) && ci.target.binding == binding && ci.arguments.len == 2;
        },
        apply => {
            let driven, driver, _, _ = matchCurriedApply2(m, id);
            return driven && driver == binding;
        },
        _ => {},
    }
    return false;
}
fn isLengthAccessor(m: const Module&, body: const core::Body&) -> bool {
    if body.runtime || body.root == 0 { return false; }
    let params = m.bodyParameters(body);
    return params.len == 1 && params[0].binding != 0 &&
        lengthReceiver(m, scratchReturned(m, body.root)) == params[0].binding;
}

recursive fn countParamAggregateUses(g: Generator&, f: const Fn&, s: ParamScan&, value: Val, branch: u32, looped: bool, depth: i64 = 0) {
    if value.len < 2 || depth > 4 { return; }
    let tag = tagOf(g, value.ty);
    if tag == wasmty::Tag.array || tag == wasmty::Tag.view {
        countParamUse(g, f, s, value, branch, looped, true);
        return;
    }
    if !looped { return; }
    let inner = flatParamPayload(g, value);
    if inner.len < 2 { return; }
    let itag = tagOf(g, inner.ty);
    if itag == wasmty::Tag.record {
        let count = g.types.node(inner.ty).b as i64;
        for fi in 0..count {
            let part, err = recordField(g, f, inner, fi, 0);
            if err == Error.none { countParamAggregateUses(g, f, s, part, branch, looped, depth + 1); }
        }
    } else if itag == wasmty::Tag.tuple {
        let count = g.types.tupleItems(inner.ty).len;
        for ti in 0..count {
            let part, err = tupleItem(g, f, inner, ti, 0);
            if err == Error.none { countParamAggregateUses(g, f, s, part, branch, looped, depth + 1); }
        }
    }
}

// A forwarded leaf needs a local check only when repeated or in a loop.
// Inline calls contribute the reads in their bodies instead.
recursive fn scanInlineParamUses(g: Generator&, f: const Fn&, m: const Module&, target: BindingRef,
    args: const u32[:], s: ParamScan&, branch: u32, looped: bool, depth: u32, consumed: bool) {
    if depth >= 6 || s.budget <= 0 || target.binding == 0 || !g.hasUnit(target.unit) { return; }
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body || !body.is_function || body.exported { return; }
    let params = tm.bodyParameters(body);
    if params.len != args.len { return; }
    // A direct length accessor reads the receiver in the caller's
    // current arm, even if the accessor itself gets inlined.
    if isLengthAccessor(tm, body) {
        let value = paramValue(g, f, m, s, args[0]);
        if value.len >= 2 {
            g.recordInlined(target.unit, target.binding);
            countParamUse(g, f, s, value, branch, looped, false, tagOf(g, value.ty) == wasmty::Tag.view);
        }
        return;
    }
    var root = body.root;
    var stream = false;
    if !canInlineTarget(g, target, depth) {
        // A producer factory handed directly to an inline helper's
        // consumer is inlined via returnedClosureRoot, not inlineSmall's
        // ordinary budget. Do not follow a closure merely being returned.
        var producer: u32 = 0;
        if depth > 0 && consumed && !isColdBindingTarget(g, target) {
            let result, _ = closureFactoryResult(tm, forwardingRoot(tm, root));
            if result != 0 {
                let _, _, found_prod = binaryStreamBody(tm, result);
                producer = found_prod;
            }
        }
        if producer == 0 {
            let cold = isColdBindingTarget(g, target);
            for arg in args {
                let av = paramValue(g, f, m, s, arg);
                if cold { countParamUse(g, f, s, av, branch, looped, true); }
                else { countParamAggregateUses(g, f, s, av, branch, looped); }
            }
            return;
        }
        root = producer;
        stream = true;
    }
    let mark = s.count;
    for arg, i in args {
        let end = s.count;
        s.count = mark;
        let value = paramValue(g, f, m, s, arg);
        s.count = end;
        addParamAlias(s, params[i].binding, value);
    }
    if s.count == mark { return; }
    g.recordInlined(target.unit, target.binding);
    let saved = s.base;
    s.base = mark;
    // Each inline expansion has its own control scope, even when two
    // calls visit the same callee nodes in the same straight-line block.
    let scope = if branch == 0 { s.budget as u32 } else { branch };
    scanParamContainerUses(g, f, tm, root, s, scope, looped, depth + 1, false, stream);
    s.base = saved;
    s.count = mark;
}
// Keep a single traversal context per function. In the native Goose runtime
// a capturing local visitor can allocate a process-lifetime closure per edge.
struct ParamTraversal {
    g: Generator&, m: const Module&, scan: ParamScan&, depth: u32, stream: bool
}
recursive fn scanParamContainerUses(g: Generator&, f: const Fn&, m: const Module&, id: u32, s: ParamScan&, branch: u32, looped: bool,
    depth: u32 = 0, consumed: bool = false, stream: bool = false) {
    var ctx = ParamTraversal { g, m, s, depth, stream };
    visitParam(ctx, f, id, branch, looped, consumed);
}
recursive fn visitParam(ctx: ParamTraversal&, f: const Fn&, id: u32, branch: u32, looped: bool, consumed: bool = false) {
    let g .= ctx.g;
    let m .= ctx.m;
    let s .= ctx.scan;
    let depth = ctx.depth;
    let stream = ctx.stream;
    if id == 0 || s.budget <= 0 { return; }
    s.budget -= 1;
    let n = m.node(id);
    match n.tag {
        if_stmt, if_value, comptime_if, logical => {
            visitParam(ctx, f, n.a, branch, looped);
            let before = s.required;
            visitParam(ctx, f, n.b, s.budget as u32, looped);
            let yes = s.required;
            s.required = before;
            if n.tag != core::Tag.logical { visitParam(ctx, f, n.c, s.budget as u32, looped); }
            s.required &= yes;
        },
        match_ => {
            for inp in m.matchInputs(id) { visitParam(ctx, f, inp, branch, looped); }
            let before = s.required;
            var common: u64 = 0xffffffffffffffff;
            for arm in m.matchArms(id) {
                s.required = before;
                let rows = m.armRows(arm);
                if rows.len == 1 && m.rowPatterns(rows[0]).len == m.matchInputs(id).len {
                    for pat, i in m.rowPatterns(rows[0]) {
                        let value = paramValue(g, f, m, s, m.matchInputs(id)[i]);
                        paramPattern(g, f, m, s, pat, value);
                    }
                }
                let scope = s.budget as u32;
                visitParam(ctx, f, arm.guard_, scope, looped);
                visitParam(ctx, f, arm.body, scope, looped);
                common &= s.required;
            }
            if m.matchArms(id).len != 0 { s.required = common; }
        },
        loop_ => {
            s.has_loop = true;
            let info = m.loopInfo(id);
            visitParam(ctx, f, info.first, branch, looped);
            visitParam(ctx, f, info.end, branch, looped);
            if info.kind == core::LoopKind.array {
                countParamUse(g, f, s, paramValue(g, f, m, s, info.first), branch, true);
            }
            for carry in m.loopCarries(id) {
                for i in s.base..s.count {
                    if s.bindings[i] != carry.incoming { continue; }
                    addParamAlias(s, carry.iteration, s.values[i]);
                    break;
                }
            }
            visitParam(ctx, f, info.body, info.body, true);
        },
        comptime_for => { visitParam(ctx, f, n.b, n.b, true); },
        storage, array_op => {
            let ch = m.children(id);
            if ch.len == 0 { return; }
            let value = paramValue(g, f, m, s, ch[0]);
            let array = value.len >= 2 && tagOf(g, value.ty) == wasmty::Tag.array;
            // Taking a subview or reading a view length does not touch
            // the backing owner. Array length does require validation.
            var read = false;
            var length_only = false;
            if n.tag == core::Tag.storage {
                let op, e = ops::opFromCode(n.c);
                length_only = !array && e == err::Error.none && op == ops::Op.length;
                read = e == err::Error.none && (op == ops::Op.read || op == ops::Op.index || op == ops::Op.index_value ||
                    (array && (op == ops::Op.length || ops::formsView(op) || ops::writes(op))));
            } else {
                let op = m.arrayOperation(id);
                length_only = !array && op == collections::Op.length;
                read = op == collections::Op.get || isDirectArraySimdLoadOp(op) || (array && (op == collections::Op.length || isDirectArraySimdStoreOp(op)));
            }
            if read || length_only { countParamUse(g, f, s, value, branch, looped, false, length_only); }
            for child in ch { visitParam(ctx, f, child, branch, looped); }
        },
        update => {
            let info = m.updateInfo(id);
            var value = paramValue(g, f, m, s, info.root);
            for step in m.updateSelectors(id) {
                if step.kind == core::UpdateKind.index {
                    countParamUse(g, f, s, value, branch, looped);
                    visitParam(ctx, f, step.index, branch, looped);
                    value = neverVal();
                } else if value.len != 0 {
                    let rec = flatParamPayload(g, value);
                    value = neverVal();
                    if rec.len == 0 || tagOf(g, rec.ty) != wasmty::Tag.record || step.kind == core::UpdateKind.comptime_field { continue; }
                    let name, ok = projectionFieldId(g, m, step.projection);
                    if !ok { continue; }
                    let pos = g.types.findField(rec.ty, name);
                    if pos < 0 { continue; }
                    let part, e = recordField(g, f, rec, pos, 0);
                    if e == Error.none { value = part; }
                }
            }
            visitParam(ctx, f, info.root, branch, looped);
            visitParam(ctx, f, info.value, branch, looped);
        },
        bind, pattern_bind => {
            visitParam(ctx, f, n.b, branch, looped);
            let value = paramValue(g, f, m, s, n.b);
            if n.tag == core::Tag.pattern_bind {
                paramPattern(g, f, m, s, n.a, value);
                visitParam(ctx, f, n.c, s.budget as u32, looped);
            } else if n.c < 2 { addParamAlias(s, n.a, value); }
        },
        project => {
            visitParam(ctx, f, n.a, branch, looped);
            let value = paramValue(g, f, m, s, n.a);
            if value.len >= 2 && tagOf(g, value.ty) == wasmty::Tag.array &&
                readsLength(g, m, n.a, m.projection(n.b).field, f.env) {
                countParamUse(g, f, s, value, branch, looped);
            }
        },
        return_ => {
            visitParam(ctx, f, n.a, branch, looped);
            if depth == 0 && n.c == 0 { s.exits &= s.required; }
        },
        construct => { visitParam(ctx, f, n.b, branch, looped); },
        scalar, associated => {
            visitParam(ctx, f, n.a, branch, looped);
            visitParam(ctx, f, n.b, branch, looped);
        },
        call, apply => {
            var args: u32[8] = [0; 8];
            var count: i64 = 0;
            let callee, named = unwrapSparkCallTarget(g, m, id, args, count);
            if named && callee.binding != 0 && g.hasUnit(callee.unit) {
                let tm .= g.units[callee.unit - 1];
                let body .= tm.body(callee.binding);
                if depth != 0 && body && body.is_function && !body.exported &&
                    tm.binding(callee.binding).capability_parameters.inline_hint == squid_parse_ast::compiler_hint_inline &&
                    tm.bodyParameters(body).len == count {
                    g.recordInlined(callee.unit, callee.binding);
                    let params = tm.bodyParameters(body);
                    for child, i in args[..count] {
                        visitParam(ctx, f, child, branch, looped, drivesParam(tm, body.root, params[i].binding));
                    }
                } else {
                    for child in args[..count] { visitParam(ctx, f, child, branch, looped); }
                }
                scanInlineParamUses(g, f, m, callee, args[..count], s, branch, looped, depth, consumed);
                return;
            }
            if n.tag == core::Tag.call {
                let info = m.call(id);
                for arg in info.arguments { visitParam(ctx, f, arg, branch, looped); }
                if info.target.binding != 0 {
                    scanInlineParamUses(g, f, m, g.resolve(m, info.target), info.arguments, s, branch, looped, depth, consumed);
                }
                return;
            }
            // Iterating a push source inside a producer lowers the loop
            // body to a curried step callback supplied to the driver.
            if stream && m.node(n.a).tag == core::Tag.apply {
                let _, _, callback = binaryStreamBody(m, m.node(n.a).b);
                if callback != 0 { visitParam(ctx, f, callback, branch, true); }
            }
            visitParam(ctx, f, n.a, branch, looped);
            visitParam(ctx, f, n.b, branch, looped);
            let project = m.node(n.a);
            if project.tag != core::Tag.project { return; }
            let value = paramValue(g, f, m, s, project.a);
            if value.len < 2 { return; }
            let tag = tagOf(g, value.ty);
            if tag != wasmty::Tag.array && tag != wasmty::Tag.view { return; }
            let target, ok, _ = g.dispatchTargetForReceiver(m, m.typeOf(project.a), value.ty,
                m.projection(project.b).field, types::Operator.none);
            if ok {
                scanInlineParamUses(g, f, m, target, [project.a, n.b], s, branch, looped, depth, false);
            }
        },
        block_ => {
            // A block exit discards facts even when the next block is
            // syntactically in the same arm.
            let scope = s.budget as u32;
            for ch in m.children(id) { visitParam(ctx, f, ch, scope, looped); }
        },
        contract_method, suite, use_batch, product, record, array => {
            for ch in m.children(id) { visitParam(ctx, f, ch, branch, looped); }
        },
        break_ => { for ch in m.breakValues(id) { visitParam(ctx, f, ch, branch, looped); } },
        _ => {},
    }
}

struct ViewTraversal {
    g: Generator&, m: const Module&, aliases: u32[64] = [0; 64], count: i64 = 1,
    budget: i64&, used: bool = false, env: Env, calls: i64
}
fn isViewAlias(ctx: ViewTraversal&, node: u32) -> bool {
    let m .= ctx.m;
    var current = node;
    while current != 0 && m.node(current).tag == core::Tag.storage {
        let op, e = ops::opFromCode(m.node(current).c);
        if e != err::Error.none || !ops::formsView(op) { return false; }
        current = m.children(current)[0];
    }
    return inBindingSet(ctx.aliases, ctx.count, localRef(m, current));
}

// Only a consumer of a view may see its private (base, length) form.
// Bare references in result, aggregate, capture and unknown positions fail
// closed. A slice retains the same restriction until its last use.
recursive fn checkedViewUses(g: Generator&, m: const Module&, id: u32, binding: u32,
    budget: i64&, env: Env, calls: i64 = 0) -> bool {
    var ctx = ViewTraversal { g: g, m: m, budget: budget, env: env, calls: calls, .. };
    ctx.aliases[0] = binding;
    return visitViewUse(ctx, id) && ctx.used;
}
recursive fn visitViewUse(ctx: ViewTraversal&, id: u32, consumer: bool = false) -> bool {
    if id == 0 { return true; }
    if ctx.budget <= 0 { return false; }
    ctx.budget -= 1;
    let g .= ctx.g;
    let m .= ctx.m;
    let aliases .= ctx.aliases;
    let count .= ctx.count;
    let n = m.node(id);
    match n.tag {
        constant, panic => {},
        reference => {
            if isViewAlias(ctx, id) { ctx.used = true; return consumer; }
        },
        bind => {
            if isViewAlias(ctx, n.b) {
                if n.c >= 2 || count >= 64 || !visitViewUse(ctx, n.b, true) { return false; }
                addBindingSet(aliases, count, n.a);
            } else if !visitViewUse(ctx, n.b) { return false; }
        },
        storage, array_op => {
            var read = false;
            if n.tag == core::Tag.storage {
                let op, e = ops::opFromCode(n.c);
                read = e == err::Error.none && (op == ops::Op.read || op == ops::Op.index ||
                    op == ops::Op.index_value || op == ops::Op.length || (consumer && ops::formsView(op)));
            } else {
                let op = m.arrayOperation(id);
                read = op == collections::Op.get || op == collections::Op.length || isDirectArraySimdLoadOp(op);
            }
            for child, i in m.children(id) { if !visitViewUse(ctx, child, read && i == 0) { return false; } }
        },
        call => {
            let info = m.call(id);
            if (info.target.unit == 0 || info.target.unit == m.unit) && inBindingSet(aliases, count, info.target.binding) { return false; }
            for arg, i in info.arguments {
                if !isViewAlias(ctx, arg) {
                    if !visitViewUse(ctx, arg) { return false; }
                    continue;
                }
                if !visitViewUse(ctx, arg, true) { return false; }
                if info.arguments.len == 1 && info.target.binding != 0 {
                    let accessor = g.resolve(m, info.target);
                    if g.hasUnit(accessor.unit) {
                        let unit .= g.units[accessor.unit - 1];
                        let reader .= unit.body(accessor.binding);
                        if reader && !reader.exported && isLengthAccessor(unit, reader) && canInlineTarget(g, accessor, 0) {
                            g.recordInlined(accessor.unit, accessor.binding);
                            continue;
                        }
                    }
                }
                // Follow only closed, non-recursive, non-inlined consumers.
                // No raw wrapper is permitted for a private descriptor.
                if ctx.calls >= 4 || g.module.has_host_ro || info.target.binding == 0 || info.arguments.len > 16 { return false; }
                let target = g.resolve(m, info.target);
                if !g.hasUnit(target.unit) || !g.s.ls_ready || g.s.recursive_globals.contains(emit::key64(target.unit, target.binding)) ||
                    requiresEvidence(g, target) || (g.s.rt_has_fork && !isBodyForkFree(g, target.unit, target.binding)) { return false; }
                let tm .= g.units[target.unit - 1];
                let body .= tm.body(target.binding);
                if !body || !body.is_function || body.exported || body.runtime || body.scheme.variables.len != 0 ||
                    body.scheme.obligations.len != 0 || tm.bodyParameters(body).len != info.arguments.len ||
                    !squid_parse_ast::isNoInlineHint(tm.binding(target.binding).capability_parameters.inline_hint) ||
                    tm.binding(target.binding).capability_parameters.own != 0 { return false; }
                let signature, e = g.types.lower(tm, tm.binding(target.binding).ty, Env {});
                if e != Error.none { g.dropFailure(); return false; }
                if !g.types.concrete(signature, 0) { return false; }
                var result = signature;
                var view_ty: Ty = 0;
                for _arg, pi in info.arguments {
                    if tagOf(g, result) != wasmty::Tag.function { return false; }
                    if pi == i { view_ty = g.types.node(result).a; }
                    result = g.types.node(result).b;
                }
                if tagOf(g, view_ty) != wasmty::Tag.view || !requiredByConsumer(g, tm, body, i, view_ty, result) { return false; }
                if !checkedViewUses(g, tm, body.root, tm.bodyParameters(body)[i].binding, ctx.budget, Env {}, ctx.calls + 1) { return false; }
                g.recordInlined(target.unit, target.binding);
                ctx.used = true;
            }
        },
        if_stmt, if_value => {
            if !visitViewUse(ctx, n.a) || !visitViewUse(ctx, n.b) || !visitViewUse(ctx, n.c) { return false; }
            for merge in m.branchMerges(id) {
                if inBindingSet(aliases, count, merge.then_binding) || inBindingSet(aliases, count, merge.else_binding) { return false; }
            }
        },
        loop_ => {
            let info = m.loopInfo(id);
            if !visitViewUse(ctx, info.first, info.kind == core::LoopKind.array) || !visitViewUse(ctx, info.end) || !visitViewUse(ctx, info.body) { return false; }
            for carry in m.loopCarries(id) {
                if inBindingSet(aliases, count, carry.incoming) || inBindingSet(aliases, count, carry.backedge) { return false; }
            }
        },
        suite, block_, product, record, array, break_ => {
            for child in m.children(id) { if !visitViewUse(ctx, child) { return false; } }
        },
        return_ => { return visitViewUse(ctx, n.a); },
        project => {
            let length = isViewAlias(ctx, n.a) && readsLength(g, m, n.a, m.projection(n.b).field, ctx.env);
            return visitViewUse(ctx, n.a, length);
        },
        construct => { return visitViewUse(ctx, n.b); },
        scalar, logical, associated, apply => { return visitViewUse(ctx, n.a) && visitViewUse(ctx, n.b); },
        _ => { return false; },
    }
    return true;
}

fn guestWorkerParam(g: const Generator&, key: InstanceKey, pi: i64, root: Val) -> bool {
    if !g.module.has_host_ro { return true; }
    return key.parent != 0 && tagOf(g, root.ty) == wasmty::Tag.view &&
        (g.s.call_specs[key.parent - 1].guest_view_mask & (1 << (pi as u32))) != 0;
}

fn requiresParamRead(scan: const ParamScan&, start: u32) -> bool {
    if !scan.wide_result || scan.has_loop { return true; }
    for value, i in scan.leaves[..scan.used] {
        if value.start == start { return (scan.required & scan.exits & ((1 as u64) << (i as u32))) != 0; }
    }
    return false;
}

// A private argument cannot fall back to an ordinary wrapper. Apply the
// consumer's branch test before selecting a private descriptor upstream.
fn requiredByConsumer(g: Generator&, m: const Module&, body: const core::Body&, pi: i64, ty: Ty, result: Ty) -> bool {
    let probe = unitFn(m.unit);
    let width, e = layoutLen(g, probe, ty, 0);
    if e != Error.none { return false; }
    let results, re = layoutLen(g, probe, result, 0);
    if re != Error.none { return false; }
    if results <= 2 { return true; }
    var scan = ParamScan { wide_result: true };
    addParamAlias(scan, m.bodyParameters(body)[pi].binding, Val { ty, 0, width });
    scanParamContainerUses(g, probe, m, body.root, scan, 0, false);
    return requiresParamRead(scan, 0);
}

// A flat projection needs only its type and a distinct word range. No
// local numbers or code are allocated while inspecting the parameter.
fn collectCheckedParams(g: Generator&, id: u32, spec: emit::WorkerSpec&, allow_dual: bool = false, small_nonloop: bool = false) {
    let inst = g.s.instances[id];
    let key = inst.key;
    let m .= g.units[key.unit - 1];
    let body .= m.body(key.id);
    if !body { return; }
    let params = m.bodyParameters(body);
    let own = m.binding(key.id).capability_parameters.own;
    var roots: Val[16] = [Val {}; 16];
    var probe = unitFn(key.unit);
    probe.env = inst.env;
    let results, re = layoutLen(g, probe, inst.result, 0);
    var scan = ParamScan { wide_result: re != Error.none || results > 2 };
    var start: u32 = 0;
    for param, pi in params {
        if spec.param_modes[pi] > 1 { continue; }
        let ty = g.s.tys[inst.parameters.start + pi];
        let tag = tagOf(g, ty);
        if tag != wasmty::Tag.array && tag != wasmty::Tag.view && tag != wasmty::Tag.record &&
            tag != wasmty::Tag.tuple && tag != wasmty::Tag.nominal { continue; }
        let width, e = layoutLen(g, probe, ty, 0);
        if e != Error.none || width < 2 { continue; }
        let value = Val { ty, start, width };
        start += width;
        roots[pi] = value;
        addParamAlias(scan, param.binding, value);
    }
    if scan.count == 0 {
        if params.len == 1 && !small_nonloop && !spec.is_recursive && spec.param_modes[0] == 0 &&
            inst.result == g.s.tys[inst.parameters.start] && (own & 1) != 0 {
            let boxed, err = g.types.boxed(inst.result);
            if err == Error.none && boxed { collectReturnLeaves(g, id, spec, true, 1); }
        }
        return;
    }
    scanParamContainerUses(g, probe, m, body.root, scan, 0, false);
    // Expanded AST budget check: avoid emitting dual ordinary+worker bodies for
    // small wrappers whose inlined callees expand into large functions.
    let expanded_small = scan.budget >= 4096 - 160;
    if small_nonloop && !expanded_small { return; }
    for param, pi in params {
        if small_nonloop { break; }
        let value = roots[pi];
        if value.len == 0 { continue; }
        if !spec.is_recursive && !requiresParamRead(scan, value.start) {
            if spec.param_modes[pi] == 1 { spec.param_modes[pi] = 0; }
            continue;
        }
        if tagOf(g, value.ty) != wasmty::Tag.view || (own & (1 << (pi as u32))) != 0 ||
            !guestWorkerParam(g, key, pi, value) { continue; }
        var budget: i64 = 4096;
        if checkedViewUses(g, m, body.root, param.binding, budget, inst.env) { spec.param_modes[pi] = 5; }
    }
    for value, i in scan.leaves[..scan.used] {
        if spec.leaves_len == 24 { break; }
        let bit = (1 as u64) << (i as u32);
        if (scan.accessed & bit) == 0 { continue; }
        if small_nonloop && !scan.repeated[i] { continue; }
        var conditional_wide = false;
        if scan.wide_result && !spec.is_recursive && !scan.has_loop && (scan.required & scan.exits & bit) == 0 {
            if !allow_dual || !expanded_small || !scan.repeated[i] { continue; }
            conditional_wide = true;
        }
        for root, pi in roots {
            if spec.param_modes[pi] != 0 || root.len == 0 || value.start < root.start || value.start + value.len > root.start + root.len { continue; }
            let offset = value.start - root.start;
            if offset > 65535 { break; }
            var leaf = emit::CheckedLeaf { param_idx: pi as u8, word_off: offset as u16, kind: 1 };
            if tagOf(g, value.ty) == wasmty::Tag.view {
                if !guestWorkerParam(g, key, pi, root) { break; }
                let elem, ee = elementOf(g, probe, value.ty, 0);
                if ee != Error.none { break; }
                let step, se = stride(g, probe, elem, 0);
                if se != Error.none { break; }
                leaf.kind = 3;
                leaf.step = step;
            }
            if conditional_wide { spec.keep_ordinary_body = true; }
            spec.leaves[spec.leaves_len] = leaf;
            spec.leaf_tys[spec.leaves_len] = value.ty;
            spec.leaves_len += 1;
            break;
        }
    }
    // A field update binds a new `self`, which the parameter read scan
    // cannot identify. Pass its entry only on already checked edges. The
    // ordinary body keeps the original first-use checks and trap order.
    if !expanded_small || spec.is_recursive || spec.leaves_len == 0 || params.len != 1 ||
        spec.param_modes[0] != 0 || roots[0].len < 2 || roots[0].len > 64 || roots[0].ty != inst.result { return; }
    collectReturnLeaves(g, id, spec, false, roots[0].len);
}

fn collectReturnLeaves(g: Generator&, id: u32, spec: emit::WorkerSpec&, boxed: bool, width: u32) {
    let inst = g.s.instances[id];
    let key = inst.key;
    let m .= g.units[key.unit - 1];
    let summary_id, found = g.s.field_summaries.get(emit::key64(key.unit, key.id));
    if !found || summary_id == 0 || !fieldProduct(g, inst.result) { return; }
    let summary = g.s.field_returns[summary_id - 1];
    if summary.parameter != 0 || (boxed && summary.len > 8) { return; }
    for effect in g.s.field_effects[summary.start..summary.start + summary.len] {
        if spec.leaves_len == 24 { break; }
        if effect.unit != key.unit || effect.update == 0 { continue; }
        let n = m.node(effect.update);
        var offset: u32 = 0;
        var ty: Ty = 0;
        var ok = false;
        if n.tag == core::Tag.project {
            if !boxed || effect.preserved != field_stable { continue; }
            offset, ty, ok = boxedRecordFieldOffset(g, m, inst.result, n.b);
        } else {
            if (fieldPreservation(g, m, effect) & same_handle_gen) == 0 { continue; }
            offset, ty, ok = fieldEffectOffset(g, m, effect.update, inst.result, boxed);
        }
        if !ok || offset > 65535 || (!boxed && offset + 1 >= width) ||
            tagOf(g, ty) != wasmty::Tag.array || g.types.arrayFrozen(ty) { continue; }
        var seen = false;
        for leaf in spec.leaves[..spec.leaves_len] {
            if leaf.word_off == offset { seen = true; break; }
        }
        if seen { continue; }
        spec.leaves[spec.leaves_len] = emit::CheckedLeaf { word_off: offset as u16, kind: 2 };
        if boxed { spec.leaves[spec.leaves_len].kind = 4; }
        spec.leaf_tys[spec.leaves_len] = ty;
        spec.leaves_len += 1;
        spec.keep_ordinary_body = true;
    }
}

fn workerLeaf(g: const Generator&, inputs: Vals, spec: const emit::WorkerSpec&, i: i64) -> Val {
    let leaf = spec.leaves[i];
    let root = g.s.vals[inputs.start + leaf.param_idx];
    return Val { spec.leaf_tys[i], root.start + leaf.word_off, if leaf.kind == 3 { 4 } else { 2 } };
}

// A boxed worker receives the exact previously loaded pair. Never materialize
// a missing field or touch the box on a path that has not read it.
fn checkedInputLeaf(g: const Generator&, f: const Fn&, inputs: Vals, spec: const emit::WorkerSpec&, i: i64) -> Val {
    let leaf = spec.leaves[i];
    if leaf.kind != 4 { return workerLeaf(g, inputs, spec, i); }
    let ptr = w(g, g.s.vals[inputs.start + leaf.param_idx], 0);
    if isImmutableBoxPtr(f, ptr) { return neverVal(); }
    let at = findCheckedFieldVal(f, ptr, leaf.word_off, spec.leaf_tys[i]);
    if at < 0 { return neverVal(); }
    return f.checked_field_vals[at].val;
}

fn pushCheckedLeaves(g: Generator&, f: Fn&, inputs: Vals, spec: const emit::WorkerSpec&, id: u32) {
    for leaf, i in spec.leaves[..spec.leaves_len] {
        let v = checkedInputLeaf(g, f, inputs, spec, i);
        if leaf.kind == 4 { push(g, v); }
        if leaf.kind == 3 {
            lget(g, ensureCheckedGuestView(g, f, v, leaf.step, id));
        } else {
            // The original owner words are intact. The ordinary parameter
            // walk in the worker establishes writable leaves.
            lget(g, ensureCheckedGrow(g, f, v));
        }
    }
}

fn pushWorkerView(g: Generator&, f: Fn&, view: Val, id: u32) -> Error {
    let elem, ee = elementOf(g, f, view.ty, id);
    if ee != Error.none { return ee; }
    let step, se = stride(g, f, elem, id);
    if se != Error.none { return se; }
    lget(g, ensureCheckedGuestView(g, f, view, step, id));
    lget(g, w(g, view, 3));
    return Error.none;
}

fn precheckScannedLeaves(
    g: Generator&,
    f: Fn&,
    scan: const ParamScan&,
    owning_roots: const Val[:],
    owning_flags: const bool[:],
) {
    for at in 0..scan.used {
        if !scan.repeated[at] { continue; }
        let pval = scan.leaves[at];
        if findDirectArrayBySlot(f, w(g, pval, 0)) >= 0 { continue; }
        if tagOf(g, pval.ty) == wasmty::Tag.array {
            if findCheckedGrow(f, w(g, pval, 0), w(g, pval, 1)) >= 0 { continue; }
            // An owning value may resize between reads. Never hoist its
            // base or length unless known non-resizing.
            var owning = knownMutable(g, f, pval);
            for root_val, i in owning_roots {
                if owning { break; }
                if owning_flags[i] && pval.start >= root_val.start && pval.start + pval.len <= root_val.start + root_val.len {
                    owning = true;
                }
            }
            if owning {
                let _ = ensureCheckedGrow(g, f, pval);
            } else {
                let _, _ = ensureCheckedArray(g, f, pval);
            }
        } else if viewMemKind(g, f, pval) == 0 {
            let vslot = w(g, pval, 0);
            let vgen = w(g, pval, 1);
            let vstart = w(g, pval, 2);
            let vlen = w(g, pval, 3);
            if findCheckedView(f, vslot, vgen, vstart, vlen) >= 0 { continue; }
            let elem_ty, eerr = elementOf(g, f, pval.ty, 0);
            if eerr != Error.none { continue; }
            let step, serr = stride(g, f, elem_ty, 0);
            if serr != Error.none { continue; }
            let _ = precheckGuestView(g, f, pval, step, 0, !f.exported && !mayFork(g, f));
        }
    }
}

fn precheckContainerParams(
    g: Generator&,
    f: Fn&,
    m: const Module&,
    root: u32,
    body_parameters: const core::Parameter[:],
    inputs: Vals,
) {
    if root == 0 || body_parameters.len == 0 { return; }
    var scan = ParamScan {};
    var roots: Val[64] = [Val {}; 64];
    var owning: bool[64] = [false; 64];
    var rcount: i64 = 0;
    for param, at in body_parameters {
        if scan.count == scan.bindings.len { break; }
        if f.worker_spec >= 0 && g.s.worker_specs[f.worker_spec].param_modes[at] != 0 { continue; }
        let value = g.s.vals[inputs.start + at];
        let tag = tagOf(g, value.ty);
        if tag == wasmty::Tag.array || tag == wasmty::Tag.view || tag == wasmty::Tag.record ||
            tag == wasmty::Tag.tuple || tag == wasmty::Tag.nominal {
            addParamAlias(scan, param.binding, value);
            if rcount < 64 {
                roots[rcount] = value;
                owning[rcount] = at >= 32 || isUniqueOwned(g, f, param.binding);
                rcount += 1;
            }
        }
    }
    if scan.count == 0 { return; }
    scanParamContainerUses(g, f, m, root, scan, 0, false);
    precheckScannedLeaves(g, f, scan, roots[..rcount], owning[..rcount]);
}

fn precheckLambdaContainers(
    g: Generator&,
    f: Fn&,
    m: const Module&,
    id: u32,
    closure_id: u32,
    root: u32,
    captures: Vals,
    param_val: Val,
) {
    if root == 0 { return; }
    let info = m.closure(closure_id);
    let captured = m.closureCaptures(closure_id);
    var scan = ParamScan {};
    var roots: Val[64] = [Val {}; 64];
    var owning: bool[64] = [false; 64];
    var rcount: i64 = 0;
    var rbudget: i64 = 2048;
    let body_no_resize = noStorageResizeInFn(g, f, m, root, rbudget);
    for binding, at in captured {
        if scan.count == scan.bindings.len || at >= (captures.len as i64) { break; }
        let _, is_poly = g.s.polymorphic.get(polyCaptureKey(id, binding));
        if is_poly { continue; }
        let cap_val = g.s.vals[captures.start + at];
        let tag = tagOf(g, cap_val.ty);
        if tag == wasmty::Tag.cell { continue; }
        if tag == wasmty::Tag.array || tag == wasmty::Tag.view || tag == wasmty::Tag.record ||
            tag == wasmty::Tag.tuple || tag == wasmty::Tag.nominal {
            addParamAlias(scan, binding, cap_val);
            if rcount < 64 {
                roots[rcount] = cap_val;
                owning[rcount] = !body_no_resize || hasWritableFieldsAt(g, f, binding, 0);
                rcount += 1;
            }
        }
    }
    if info.parameter.binding != 0 && scan.count < scan.bindings.len {
        let ptag = tagOf(g, param_val.ty);
        if ptag == wasmty::Tag.array || ptag == wasmty::Tag.view || ptag == wasmty::Tag.record ||
            ptag == wasmty::Tag.tuple || ptag == wasmty::Tag.nominal {
            addParamAlias(scan, info.parameter.binding, param_val);
            if rcount < 64 {
                roots[rcount] = param_val;
                owning[rcount] = hasWritableFieldsAt(g, f, info.parameter.binding, 0) ||
                    lambdaParamTakesOver(m, info.function_type) || lambdaParamTakesOver(m, m.node(closure_id).ty);
                rcount += 1;
            }
        }
    }
    if scan.count == 0 { return; }
    scanParamContainerUses(g, f, m, root, scan, 0, false);
    precheckScannedLeaves(g, f, scan, roots[..rcount], owning[..rcount]);
}

recursive fn emitWorkerFunction(g: Generator&, id: u32, spec_idx: i64, scc_idx: i64) -> Error {
    let s .= g.s;
    let code_mark = s.code.len;
    let sites_mark = reloc::mark();
    let locals_mark = s.locals.len;
    let shadows_mark = s.v128_shadows.len;
    let labels_mark = s.labels.len;
    let handles_mark = s.handles.len;
    let handle_cells_mark = s.handle_cells_len;

    let key = g.s.instances[id].key;
    let unit = key.unit;
    var f = newFn(g, unit, id);
    scopeFork(g, f, key);
    f.env = g.s.instances[id].env;
    f.evidence_context = key.evidence_context;
    f.worker_spec = spec_idx;
    f.worker_scc_idx = scc_idx;
    let spec = g.s.worker_specs[spec_idx];
    let parameters = g.s.instances[id].parameters;
    let m .= g.units[unit - 1];
    let body .= m.body(key.id);
    if !body {
        reloc::rewind(sites_mark);
        s.code.resize(code_mark); s.locals.resize(locals_mark); s.v128_shadows.resize(shadows_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
        return g.fail(m, 0, "worker instance without a body");
    }
    let body_parameters = m.bodyParameters(body);
    let own_mask = m.binding(body.binding).capability_parameters.own;
    let inputs = g.reserveVals(parameters.len);
    var param_bindings: u32[8] = [0; 8];
    var param_tys: Ty[8] = [0; 8];
    var pack_vstart: u32[16] = [0; 16];
    var pack_vcount: i64[16] = [0; 16];
    var arr_mask: u32 = 0;
    for at in 0..(parameters.len as i64) {
        let pty = g.s.tys[parameters.start + at];
        let pmode = spec.param_modes[at];
        if at < 8 {
            param_bindings[at] = body_parameters[at].binding;
            param_tys[at] = pty;
        }
        if pmode == 5 {
            let base = local32(g, f);
            let length = local32(g, f);
            g.s.vals[inputs.start + at] = valOf2(g, pty, base, length);
        } else if pmode == 3 {
            let entry_loc = local(g, f, VT_i32);
            let pval = valOf2(g, pty, entry_loc, entry_loc);
            g.s.vals[inputs.start + at] = pval;
            recordWorkerM(g, f, entry_loc, entry_loc, entry_loc);
            recordCheckedGrow(f, entry_loc, entry_loc, entry_loc);
            recordMutable(g, f, pval);
        } else if pmode == 1 || pmode == 2 {
            let base_loc = local(g, f, VT_i32);
            let len_loc = local(g, f, VT_i32);
            let pval = valOf2(g, pty, base_loc, len_loc);
            g.s.vals[inputs.start + at] = pval;
            recordWorkerR(g, f, base_loc, len_loc, base_loc, len_loc);
            recordCheckedArray(f, base_loc, len_loc, base_loc, len_loc);
            if pmode == 2 { recordMutable(g, f, pval); }
            if at < 8 { arr_mask |= ((1 as u32) << (at as u32)); }
        } else if pmode == 4 {
            let kinds, kerr = g.types.layout(pty);
            if kerr != Error.none {
                reloc::rewind(sites_mark);
                s.code.resize(code_mark); s.locals.resize(locals_mark); s.v128_shadows.resize(shadows_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
                return g.typeFailure(m, 0);
            }
            let nvecs = kinds.len / 4;
            pack_vstart[at] = localCount(g, f);
            pack_vcount[at] = nvecs;
            for _ in 0..nvecs { let _ = local(g, f, VT_v128); }
            g.s.vals[inputs.start + at] = neverVal();
        } else {
            let value, error = fresh(g, f, pty, 0);
            if error != Error.none {
                reloc::rewind(sites_mark);
                s.code.resize(code_mark); s.locals.resize(locals_mark); s.v128_shadows.resize(shadows_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
                return error;
            }
            g.s.vals[inputs.start + at] = value;
        }
    }
    for leaf, i in spec.leaves[..spec.leaves_len] {
        if leaf.kind == 4 {
            let ptr = w(g, g.s.vals[inputs.start + leaf.param_idx], 0);
            let slot = local32(g, f);
            let gen = local32(g, f);
            let entry = local32(g, f);
            let value = valOf2(g, spec.leaf_tys[i], slot, gen);
            recordCheckedFieldVal(f, ptr, leaf.word_off, value);
            recordCheckedGrow(f, slot, gen, entry);
            // Only preferCheckedWorker can select this private entry, and
            // it requires the caller's existing writable fact for the pair.
            recordMutable(g, f, value);
            continue;
        }
        let v = workerLeaf(g, inputs, spec, i);
        let slot = w(g, v, 0);
        let gen = w(g, v, 1);
        let extra = local32(g, f);
        if leaf.kind == 3 {
            recordViewMem(f, slot, 0);
            recordCheckedView(f, slot, gen, w(g, v, 2), w(g, v, 3), extra);
            recordProvenView(f, slot, gen, w(g, v, 2), w(g, v, 3), true, true);
        } else {
            recordCheckedGrow(f, slot, gen, extra);
        }
    }
    f.parameter_words = localCount(g, f);
    // Unpack any Mode-4 v128-packed wide F32 parameter into body scalar locals
    // after `f.parameter_words` is frozen, and seed the packed-v128 cache.
    for at in 0..(parameters.len as i64) {
        if spec.param_modes[at] == 5 {
            let pair = g.s.vals[inputs.start + at];
            let base = w(g, pair, 0);
            let length = w(g, pair, 1);
            let zero = constLocal(g, f, 0);
            recordConstU32(f, zero, 0);
            let view = valOf4(g, pair.ty, base, base, zero, length);
            g.s.vals[inputs.start + at] = view;
            recordWorkerV(g, f, view, base, length);
        } else if spec.param_modes[at] == 4 {
            let pty = g.s.tys[parameters.start + at];
            let unpacked, uerr = fresh(g, f, pty, 0);
            if uerr != Error.none {
                reloc::rewind(sites_mark);
                s.code.resize(code_mark); s.locals.resize(locals_mark); s.v128_shadows.resize(shadows_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
                return uerr;
            }
            for vi in 0..pack_vcount[at] {
                let vloc = pack_vstart[at] + (vi as u32);
                let w0 = w(g, unpacked, vi * 4);
                let w1 = w(g, unpacked, vi * 4 + 1);
                let w2 = w(g, unpacked, vi * 4 + 2);
                let w3 = w(g, unpacked, vi * 4 + 3);
                lget(g, vloc); simdLaneOp(g, SIMD_f32x4_extract_lane, 0); lset(g, w0);
                lget(g, vloc); simdLaneOp(g, SIMD_f32x4_extract_lane, 1); lset(g, w1);
                lget(g, vloc); simdLaneOp(g, SIMD_f32x4_extract_lane, 2); lset(g, w2);
                lget(g, vloc); simdLaneOp(g, SIMD_f32x4_extract_lane, 3); lset(g, w3);
                recordPackedF32x4(f, w0, w1, w2, w3, vloc);
            }
            g.s.vals[inputs.start + at] = unpacked;
        }
    }
    let owner_mark = local(g, f, VT_i32);
    let stack_mark = local(g, f, VT_i32);
    let saved_esc = local(g, f, VT_i32);
    f.exported = body.exported;
    for parameter, at in body_parameters {
        let pval = g.s.vals[inputs.start + at];
        bindPut(g, f, parameter.binding, pval);
        recordDomainMask(g, f, pval);
        if at < 32 && ((own_mask >> (at as u32)) & 1) != 0 {
            intmap::put(g.s.map_pool, f.unique_owned, parameter.binding, 1);
            let param_core_ty = m.binding(parameter.binding).ty;
            if !body.exported && !storage::isShared(m.types, param_core_ty) {
                if isMutableOwnerTag(tagOf(g, pval.ty)) { recordMutable(g, f, pval); }
                else { seedWritableLeaves(g, f, m, param_core_ty, pval); }
            }
            if !body.exported {
                let uflags, uok = ownBoxedParamFlags(g, f, m, body.scheme.obligations, param_core_ty, pval.ty);
                if uok {
                    intmap::put(g.s.map_pool, f.unique_boxed, parameter.binding, 1 | uflags);
                }
            }
        } else if !body.exported && !mayFork(g, f) && f.evidence_context == 0 && pval.len == 1 {
            let ptag = tagOf(g, pval.ty);
            if ptag == wasmty::Tag.record || ptag == wasmty::Tag.tuple || ptag == wasmty::Tag.nominal {
                let is_b, berr = g.types.boxed(pval.ty);
                if berr == Error.none && is_b { recordImmutableBoxPtr(f, w(g, pval, 0), pval.ty); }
            }
        }
    }
    if key.parent != 0 && ((key.parent - 1) as i64) < g.s.call_specs.len {
        let call_spec = g.s.call_specs[(key.parent - 1) as i64];
        f.call_spec_depth = call_spec.depth;
        if call_spec.const_recs_len != 0 {
            for ri in 0..(call_spec.const_recs_len as i64) {
                let cr = call_spec.const_recs[ri];
                if (cr.param_idx as i64) < body_parameters.len && f.const_rec_len < 4 {
                    f.const_rec_bindings[f.const_rec_len] = body_parameters[cr.param_idx as i64].binding;
                    f.const_rec_units[f.const_rec_len] = cr.unit;
                    f.const_rec_targets[f.const_rec_len] = cr.binding;
                    f.const_rec_len += 1;
                    if (cr.param_idx as i64) < (inputs.len as i64) {
                        recordConstRecLocal(g, f, g.s.vals[inputs.start + (cr.param_idx as i64)], cr.unit, cr.binding);
                    }
                }
            }
        }
        if call_spec.host_ro_mask != 0 || call_spec.guest_view_mask != 0 {
            for pi in 0..(inputs.len as i64) {
                if pi >= 32 { break; }
                let bit = (1 as u32) << (pi as u32);
                let pval = g.s.vals[inputs.start + pi];
                if (call_spec.host_ro_mask & bit) != 0 {
                    if tagOf(g, pval.ty) == wasmty::Tag.view {
                        recordViewMem(f, w(g, pval, 0), 1);
                    } else if tagOf(g, pval.ty) == wasmty::Tag.tuple {
                        let items = g.types.tupleItems(pval.ty);
                        if items.len == 2 && tagOf(g, items[1]) == wasmty::Tag.view {
                            let off0, oerr = layoutLen(g, f, items[0], 0);
                            if oerr == Error.none && off0 < pval.len {
                                recordViewMem(f, w(g, pval, off0 as i64), 1);
                            }
                        }
                    }
                } else if (call_spec.guest_view_mask & bit) != 0 && tagOf(g, pval.ty) == wasmty::Tag.view {
                    recordViewMem(f, w(g, pval, 0), 0);
                }
            }
        }
    }
    let root = body.root;
    let slot = g.newSlot();
    let made, merr = fresh(g, f, g.s.instances[id].result, root);
    if merr != Error.none {
        reloc::rewind(sites_mark);
        s.code.resize(code_mark); s.locals.resize(locals_mark); s.v128_shadows.resize(shadows_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
        return merr;
    }
    g.s.slots[slot] = emit::Slot { true, made };
    let exit = open(g, f, OP_block);
    g.s.labels.push(emit::Label { target: 0xffffffff, depth: exit, result: slot, kind: emit::LabelKind.function,
        named_unit: unit, named_declaration: body.declaration_name, named_result: g.s.instances[id].result,
        release_owner: owner_mark, release_stack: stack_mark });
    if root != 0 && m.node(root).tag == core::Tag.block_ && m.node(root).c == 0 {
        f.fn_return_block = root;
    } else if root != 0 && m.node(root).tag == core::Tag.return_ && m.node(root).a != 0 && m.node(m.node(root).a).tag == core::Tag.block_ && m.node(m.node(root).a).c == 0 {
        f.fn_return_block = m.node(root).a;
    }
    let target = BindingRef { unit, key.id };
    f.direct_returns = spec.no_scope_alloc;
    var has_tco_loop = false;
    // Rebinding a parameter would also have to rebind its proof locals.
    var can_rebind = spec.scc_len == 1 && spec.leaves_len == 0 && !spec.checked_return;
    for mode in spec.param_modes { if mode == 5 { can_rebind = false; } }
    if can_rebind {
        let res_ty = g.s.instances[id].result;
        var int_res = res_ty == wasmty::u32_ || res_ty == wasmty::i32_ ||
            res_ty == wasmty::u64_ || res_ty == wasmty::i64_;
        var tco_params_ok = int_res && parameters.len <= 8;
        for at in 0..(parameters.len as i64) {
            let pty = g.s.tys[parameters.start + at];
            let pmode = spec.param_modes[at];
            if pmode == 1 { continue; }
            if pty != wasmty::u32_ && pty != wasmty::i32_ &&
                pty != wasmty::u64_ && pty != wasmty::i64_ &&
                pty != wasmty::u8_ && pty != wasmty::i8_ &&
                pty != wasmty::u16_ && pty != wasmty::i16_ &&
                pty != wasmty::boolean {
                tco_params_ok = false;
            }
        }
        if tco_params_ok {
            var opcode: u8 = 0;
            var rbud: i64 = 256;
            if scanScalarRecursion(g, f, m, root, target, parameters.len as i64, arr_mask, param_bindings, f.fn_return_block, res_ty, opcode, rbud) && opcode != 0 {
                f.assoc_tco_opcode = opcode;
                f.assoc_tco_ty = res_ty;
                let is_i64 = res_ty == wasmty::u64_ || res_ty == wasmty::i64_;
                f.assoc_tco_local = local(g, f, if is_i64 { VT_i64 } else { VT_i32 });
                if opcode == OP_i32_mul {
                    i32Const(g, 1);
                    lset(g, f.assoc_tco_local);
                } else if opcode == OP_i64_mul {
                    i64Const(g, 1);
                    lset(g, f.assoc_tco_local);
                }
                f.direct_returns = true;
            }
        }
        if f.assoc_tco_local != 0xffffffff ||
            hasSelfTailCall(g, m, root, target, parameters.len as i64, f.fn_return_block, 0) {
            f.self_tco_loop = open(g, f, OP_loop);
            f.self_tco_inputs = inputs;
            has_tco_loop = true;
        }
    }
    // 1-level small-leaf peeling for non-TCO self-recursive no-scope-alloc workers.
    if can_rebind && parameters.len <= 8 && !has_tco_loop && spec.no_scope_alloc && f.direct_returns {
        var d_idx: i64 = -1;
        var p_suite: u32 = 0;
        var p_if_pos: i64 = -1;
        if tryDetectLeafPeel(g, m, root, target, param_bindings, param_tys, parameters.len as i64, d_idx, p_suite, p_if_pos) {
            f.peel_active = true;
            f.peel_d_idx = d_idx;
            f.peel_prefix_parent = p_suite;
            f.peel_if_pos = p_if_pos;
            let d_local = w(g, g.s.vals[inputs.start + d_idx], 0);
            lget(g, d_local);
            i32Const(g, 1);
            op(g, OP_i32_eq);
            let peel_if = open(g, f, OP_if_);
            let saved_b = intmap::clone(g.s.map_pool, f.bindings);
            f.peel_force_leaf = true;
            let pch = m.children(p_suite);
            var perr = Error.none;
            for ci in 0..pch.len {
                if ci == p_if_pos {
                    for merge in m.branchMerges(pch[ci]) {
                        let ev, eok = bindGet(g, f, merge.else_binding);
                        if eok { bindPut(g, f, merge.result, ev); }
                    }
                    continue;
                }
                let _, serr = stmt(g, f, pch[ci]);
                if serr != Error.none { perr = serr; break; }
            }
            f.peel_force_leaf = false;
            f.bindings = saved_b;
            close(g, f);
            if perr != Error.none {
                reloc::rewind(sites_mark);
                s.code.resize(code_mark); s.locals.resize(locals_mark); s.v128_shadows.resize(shadows_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
                return perr;
            }
        } else {
            let _ = tryDetectTagLeafPeel(g, f, m, root, target, spec, param_bindings, param_tys, parameters.len as i64);
        }
    }
    if !body.exported && !has_tco_loop && !f.peel_active {
        precheckContainerParams(g, f, m, root, body_parameters, inputs);
    }
    f.scratch_body = scratchBody(m, root);
    let eligible = !spec.is_recursive && !has_tco_loop && !f.peel_active && spec.drop_param == 0xff;
    let value, err = lowerCheckedBody(g, f, m, root, eligible);
    if err != Error.none {
        reloc::rewind(sites_mark);
        s.code.resize(code_mark); s.locals.resize(locals_mark); s.v128_shadows.resize(shadows_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
        return err;
    }
    let delivered = deliver(g, f, value, slot, root);
    if delivered == Error.unsupported { g.recordFailure(m, root); }
    else if delivered != Error.none {
        reloc::rewind(sites_mark);
        s.code.resize(code_mark); s.locals.resize(locals_mark); s.v128_shadows.resize(shadows_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
        return delivered;
    }
    if has_tco_loop { close(g, f); }
    close(g, f);
    var result = neverVal();
    if g.s.slots[slot].present { result = g.s.slots[slot].value; }
    if result.ty != wasmty::never {
        let rmerr = materializeVal(g, f, result);
        if rmerr != Error.none { return rmerr; }
    }
    var release = false;
    var res_slots: u32[8] = [0; 8];
    var res_slots_len: i64 = 0;
    var moves = ArrayMoves {};
    var nothing_budget: i64 = 512;
    if f.allocations != f.handed_on && !f.emitted_return_call && f.memory_stores == 0 && !wasm::singleShotEnabled() &&
        !spec.no_scope_alloc && !bodyNoAlloc(g, f, m, root, nothing_budget) {
        let res_ty = g.s.instances[id].result;
        if spec.drop_param != 0xff && spec.drop_ret_pos == -1 {
            // Worker returns void (the sole array owner lives in the wrapper's frame).
            release = true;
        } else {
            let holds, herr = g.holdsMemory(res_ty);
            if herr != Error.none {
                reloc::rewind(sites_mark);
                s.code.resize(code_mark); s.locals.resize(locals_mark); s.v128_shadows.resize(shadows_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
                return herr;
            }
            if !holds {
                release = true;
            } else if result.ty != wasmty::never && result.ty == res_ty {
                let safe, serr = fnResultOwnerSlots(g, f, res_ty, result.start, res_slots, res_slots_len, moves);
                if serr != Error.none {
                    reloc::rewind(sites_mark);
                    s.code.resize(code_mark); s.locals.resize(locals_mark); s.v128_shadows.resize(shadows_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
                    return serr;
                }
                if safe {
                    // Exclude the dropped worker handle slot (which holds entry/base, not a slot id).
                    if spec.drop_param != 0xff {
                        let dslot = w(g, result, spec.drop_word_start as i64);
                        var out_sl: i64 = 0;
                        for si in 0..res_slots_len {
                            if res_slots[si] != dslot { res_slots[out_sl] = res_slots[si]; out_sl += 1; }
                        }
                        res_slots_len = out_sl;
                        var kept_moves: i64 = 0;
                        for index in 0..moves.len {
                            let moved = moves.items[index];
                            if moved.slot != dslot { moves.items[kept_moves] = moved; kept_moves += 1; }
                        }
                        moves.len = kept_moves;
                    }
                    release = true;
                }
            }
        }
    }
    if release {
        let rt = g.runtime_();
        let fn_esc = local32(g, f);
        gget(g, rt.escape_min_slot);
        lset(g, fn_esc);
        releaseFrame(g, f, owner_mark, stack_mark, fn_esc, res_slots[..res_slots_len], moves);
        emitMergeEscapeMin(g, f, fn_esc, saved_esc);
    }
    if result.ty == wasmty::never { op(g, OP_unreachable_); }
    else {
        // Compaction can reopen the result under a different slot. Restore
        // only the generation proof, then derive the entry from the final slot.
        if spec.checked_return { restoreSlotOwners(g, f, slot); }
        pushWorkerResult(g, f, result);
    }
    op(g, OP_end);
    finishWith(g, spec.scc_fns[scc_idx], f, release, owner_mark, stack_mark, saved_esc);
    reloc::rewind(sites_mark);
    s.code.resize(code_mark);
    s.locals.resize(locals_mark);
    s.v128_shadows.resize(shadows_mark);
    s.labels.resize(labels_mark);
    s.handles.resize(handles_mark);
    s.handle_cells_len = handle_cells_mark;
    return Error.none;
}

// Finds the registered worker of `id` and its position there, or -1.
fn findWorkerSpec(g: const Generator&, id: u32) -> i64, i64 {
    let index, known = g.s.worker_map.get(id as u64);
    if !known || index == 0 { return -1, -1; }
    let spec_idx = (index - 1) as i64;
    let spec .= g.s.worker_specs[spec_idx];
    for si in 0..(spec.scc_len as i64) {
        if spec.scc_insts[si] == id { return spec_idx, si; }
    }
    return -1, -1;
}

// Whether `resolveWorkerSpec` could find a worker for a caller of `id`.
// Registers nothing.
fn mayHaveWorkerSpec(g: Generator&, id: u32) -> bool {
    let key = g.s.instances[id].key;
    if key.kind != emit::InstanceKind.named || key.parent != 0 || g.s.instances[id].closure || g.s.instances[id].inferring { return false; }
    if emit::hasWorkerSpec(g, id) { return true; }
    if g.s.instances[id].emitted { return false; }
    let _, found = analyzeWorkerSCC(g, id);
    return found;
}

// Looks up or lazily registers a specialized recursive worker SCC for named instance `id`.
fn resolveWorkerSpec(g: Generator&, id: u32, from_external: bool) -> i64, i64 {
    let key = g.s.instances[id].key;
    if key.kind != emit::InstanceKind.named || g.s.instances[id].closure || g.s.instances[id].inferring {
        return -1, -1;
    }
    var view_only_parent = false;
    if from_external && g.s.parallel_readonly && (key.parent & 0x80000000) != 0 {
        // The coordinator has yet to number this call specialization. Callers
        // only ask about those that record where views live.
        view_only_parent = true;
    } else if key.parent != 0 {
        if ((key.parent - 1) as i64) >= g.s.call_specs.len { return -1, -1; }
        let cs = g.s.call_specs[(key.parent - 1) as i64];
        if cs.len != 0 || cs.constants_len != 0 || cs.effect_vars_len != 0 || cs.handlers_len != 0 ||
            (cs.host_ro_mask == 0 && cs.guest_view_mask == 0 && cs.const_recs_len == 0) {
            return -1, -1;
        }
        view_only_parent = true;
    }
    if emit::hasWorkerSpec(g, id) { return findWorkerSpec(g, id); }
    if from_external && g.s.instances[id].emitted {
        return -1, -1;
    }
    let new_spec, ok_spec = analyzeWorkerSCC(g, id);
    if !ok_spec { return -1, -1; }
    if view_only_parent && new_spec.scc_len != 1 { return -1, -1; }
    var spec = new_spec;
    let m .= g.units[key.unit - 1];
    var all_ok = true;
    for si in 0..(spec.scc_len as i64) {
        if si == 0 {
            spec.scc_insts[0] = id;
        } else {
            let peer_inst, perr = g.namedWith(BindingRef { key.unit, spec.scc_bindings[si] }, key.ty, false, m, 0, 0);
            if perr != Error.none || g.s.instances[peer_inst].inferring ||
                g.s.instances[peer_inst].emitted || g.s.instances[peer_inst].key.parent != 0 {
                all_ok = false;
                break;
            }
            spec.scc_insts[si] = peer_inst;
        }
    }
    if !all_ok { return -1, -1; }
    return registerWorkerSpec(g, id, spec, from_external);
}

// `spec` already names all of its instances. A compiler worker only leaves a
// request for the coordinator.
fn registerWorkerSpec(g: Generator&, id: u32, from: emit::WorkerSpec, from_external: bool) -> i64, i64 {
    var spec = from;
    var all_ok = true;
    let m .= g.units[g.s.instances[id].key.unit - 1];
    let parameters = g.s.instances[id].parameters;
    var wparams: ValType[>..<] = [];
    var wresults: ValType[>..<] = [];
    for pi in 0..(parameters.len as i64) {
        let pmode = spec.param_modes[pi];
        if pmode == 3 {
            wparams.push(VT_i32);
        } else if pmode == 1 || pmode == 2 || pmode == 5 {
            wparams.push(VT_i32);
            wparams.push(VT_i32);
        } else if pmode == 4 {
            let pl, plerr = g.types.layout(g.s.tys[parameters.start + pi]);
            if plerr != Error.none || (pl.len % 4) != 0 { all_ok = false; break; }
            for _ in 0..(pl.len / 4) { wparams.push(VT_v128); }
        } else {
            let pl, plerr = g.types.layout(g.s.tys[parameters.start + pi]);
            if plerr != Error.none { all_ok = false; break; }
            for vt in pl { wparams.push(vt); }
        }
    }
    let res_ty = g.s.instances[id].result;
    let rl, rlerr = g.types.layout(res_ty);
    if rlerr != Error.none { all_ok = false; }
    else {
        let dstart = spec.drop_word_start as i64;
        for vt, ri in rl {
            if spec.drop_param != 0xff && (ri == dstart || ri == dstart + 1) { continue; }
            wresults.push(vt);
        }
    }
    if !all_ok { return -1, -1; }
    for leaf in spec.leaves[..spec.leaves_len] {
        if leaf.kind == 4 { wparams.push(VT_i32); wparams.push(VT_i32); }
        wparams.push(VT_i32);
    }
    if spec.checked_return { wresults.push(VT_i32); }
    if g.s.parallel_readonly { return emit::addParallelWorkerSpec(g, id, spec, from_external), 0; }
    let wsig = g.module.signature(wparams[..], wresults[..]);
    for si in 0..(spec.scc_len as i64) {
        let wfn = g.module.addFunction(wsig);
        let binding = spec.scc_bindings[si];
        var name: u8[>..<] = [];
        name.append("worker");
        let member .= m.body(binding);
        if member && m.name(member.declaration_name).len != 0 {
            name.push('.');
            name.append(m.name(member.declaration_name));
        }
        wasm::setName(g.module, wfn, name[..]);
        spec.scc_fns[si] = wfn;
    }
    let spec_idx = g.s.worker_specs.len;
    g.s.worker_specs.push(spec);
    for si in 0..(spec.scc_len as i64) {
        g.s.worker_map.put(spec.scc_insts[si] as u64, (spec_idx + 1) as u32);
    }
    return spec_idx, 0;
}

fn emitWorkerWrapper(g: Generator&, id: u32, spec_idx: i64, scc_idx: i64) -> Error {
    let s .= g.s;
    let code_mark = s.code.len;
    let sites_mark = reloc::mark();
    let locals_mark = s.locals.len;
    let shadows_mark = s.v128_shadows.len;
    let labels_mark = s.labels.len;
    let handles_mark = s.handles.len;
    let handle_cells_mark = s.handle_cells_len;
    let key = g.s.instances[id].key;
    let spec = g.s.worker_specs[spec_idx];
    var wf = newFn(g, key.unit, id);
    scopeFork(g, wf, key);
    let parameters = g.s.instances[id].parameters;
    let inputs = g.reserveVals(parameters.len);
    for at in 0..(parameters.len as i64) {
        let value, error = fresh(g, wf, g.s.tys[parameters.start + at], 0);
        if error != Error.none {
            reloc::rewind(sites_mark);
            s.code.resize(code_mark);
            s.locals.resize(locals_mark);
            s.v128_shadows.resize(shadows_mark);
            s.labels.resize(labels_mark);
            s.handles.resize(handles_mark);
            s.handle_cells_len = handle_cells_mark;
            return error;
        }
        g.s.vals[inputs.start + at] = value;
    }
    wf.parameter_words = localCount(g, wf);
    let rt = g.runtime_();
    var checks = spec.leaves_len != 0;
    for at in 0..(parameters.len as i64) {
        let pval = g.s.vals[inputs.start + at];
        let pmode = spec.param_modes[at];
        if pmode == 5 {
            checks = true;
            let e = pushWorkerView(g, wf, pval, 0);
            if e != Error.none { return e; }
        } else if pmode == 1 || pmode == 2 || pmode == 3 {
            // Modes 2 and 3 have the same ownership proof as ordinary internal own parameters.
            checks = true;
            push(g, pval);
            callf(g, rt.check);
            if pmode != 3 {
                let entry_loc = local32(g, wf);
                ltee(g, entry_loc);
                loadI32(g, rt::entry_base);
                lget(g, entry_loc);
                loadI32(g, rt::entry_length);
            }
        } else if pmode == 4 {
            for vi in 0..((pval.len as i64) / 4) {
                let vloc = packF32x4Cached(g, wf, w(g, pval, vi * 4), w(g, pval, vi * 4 + 1), w(g, pval, vi * 4 + 2), w(g, pval, vi * 4 + 3));
                lget(g, vloc);
            }
        } else {
            push(g, pval);
        }
    }
    pushCheckedLeaves(g, wf, inputs, spec, 0);
    callf(g, spec.scc_fns[scc_idx]);
    if spec.checked_return { op(g, OP_drop); }
    let res_ty = g.s.instances[id].result;
    if spec.drop_param != 0xff {
        let drop_in = g.s.vals[inputs.start + (spec.drop_param as i64)];
        let full_res, perr = popWorkerResult(g, wf, res_ty, spec.drop_word_start, drop_in, 0);
        if perr != Error.none {
            reloc::rewind(sites_mark);
            s.code.resize(code_mark);
            s.locals.resize(locals_mark);
            s.v128_shadows.resize(shadows_mark);
            s.labels.resize(labels_mark);
            s.handles.resize(handles_mark);
            s.handle_cells_len = handle_cells_mark;
            return perr;
        }
        push(g, full_res);
    }
    op(g, OP_end);
    // Keep a single copy of the checks even when the wrapper itself is tiny.
    let wrapper = g.s.instances[id].function;
    if checks { g.module.functions[wrapper - g.module.imports.len].separate = true; }
    finishWith(g, wrapper, wf, false, 0, 0, 0);
    reloc::rewind(sites_mark);
    s.code.resize(code_mark);
    s.locals.resize(locals_mark);
    s.v128_shadows.resize(shadows_mark);
    s.labels.resize(labels_mark);
    s.handles.resize(handles_mark);
    s.handle_cells_len = handle_cells_mark;
    return Error.none;
}

recursive fn emitOrdinaryWrapper(g: Generator&, id: u32) -> Error {
    let s .= g.s;
    let code_mark = s.code.len;
    let sites_mark = reloc::mark();
    let locals_mark = s.locals.len;
    let shadows_mark = s.v128_shadows.len;
    let labels_mark = s.labels.len;
    let handles_mark = s.handles.len;
    let handle_cells_mark = s.handle_cells_len;
    let err = emitOrdinaryInstanceBody(g, id);
    reloc::rewind(sites_mark);
    s.code.resize(code_mark);
    s.locals.resize(locals_mark);
    s.v128_shadows.resize(shadows_mark);
    s.shadow_epoch += 1;
    s.labels.resize(labels_mark);
    s.handles.resize(handles_mark);
    s.handle_cells_len = handle_cells_mark;
    return err;
}

recursive fn emitInstanceBody(g: Generator&, id: u32) -> Error {
    let key = g.s.instances[id].key;
    // Check if this named instance belongs to a specialized recursive worker SCC.
    if key.kind == emit::InstanceKind.named && !g.s.instances[id].closure && !g.s.instances[id].inferring {
        let spec_idx, scc_idx = resolveWorkerSpec(g, id, false);
        if g.s.parallel_aborted { return Error.unsupported; }
        if spec_idx >= 0 && scc_idx >= 0 {
            let keep_ord = g.s.worker_specs[spec_idx].keep_ordinary_body;
            if g.s.parallel_readonly && keep_ord {
                emit::abortParallel(g, 2);
                return Error.unsupported;
            }
            let wrapped = g.s.retry_wrapped && g.s.retry_trap_owner == id;
            if !g.s.parallel_readonly && !wrapped {
                let werr = if keep_ord {
                    emitOrdinaryWrapper(g, id)
                } else {
                    emitWorkerWrapper(g, id, spec_idx, scc_idx)
                };
                if werr != Error.none { return werr; }
            }
            return emitWorkerFunction(g, id, spec_idx, scc_idx);
        }
    }
    return emitOrdinaryInstanceBody(g, id);
}

// A worker can expose a checked base/length pair instead of an owner
// handle. Its ordinary wrapper is still responsible for checking the ABI.
recursive fn lowerCheckedBody(g: Generator&, f: Fn&, m: const Module&, root: u32, eligible: bool) -> Val, Error {
    let value, ok, err = tryThree(g, f, m, root, true, eligible);
    if ok || err != Error.none { return value, err; }
    if f.worker_spec < 0 {
        let reduced, fused, err = tryCollectionReduction(g, f, m, root);
        if fused || err != Error.none { return reduced, err; }
    }
    return stmt(g, f, root);
}

recursive fn emitOrdinaryInstanceBody(g: Generator&, id: u32) -> Error {
    let key = g.s.instances[id].key;
    var unit = key.unit;
    if !g.hasUnit(unit) { unit = g.s.instances[id].site; }
    var f = newFn(g, unit, id);
    scopeFork(g, f, key);
    f.env = g.s.instances[id].env;
    f.evidence_context = key.evidence_context;
    let m .= g.units[unit - 1];
    let closure = g.s.instances[id].closure;
    let parameters = g.s.instances[id].parameters;
    var root: u32 = 0;
    if closure { let environment = local(g, f, VT_i32); }
    let inputs = g.reserveVals(parameters.len);
    for at in 0..(parameters.len as i64) {
        let value, error = fresh(g, f, g.s.tys[parameters.start + at], 0);
        if error != Error.none { return error; }
        g.s.vals[inputs.start + at] = value;
    }
    var threaded = emit::StateCall {};
    if key.kind == emit::InstanceKind.named && key.parent != 0 {
        threaded = g.s.call_specs[key.parent - 1].threaded;
        if threaded.unit != 0 {
            let state, err = fresh(g, f, threaded.state, 0);
            if err != Error.none { return err; }
            f.handler_state = state;
        }
    }
    f.parameter_words = localCount(g, f);
    if threaded.payload != 0 {
        let payload, err = fresh(g, f, threaded.payload, 0);
        if err != Error.none { return err; }
        f.handler_payload = payload;
    }
    let owner_mark = local(g, f, VT_i32);
    let stack_mark = local(g, f, VT_i32);
    let saved_esc = local(g, f, VT_i32);
    var captures = Vals {};
    if closure && directCellEnvironment(g, id) {
        let ty = g.s.tys[g.s.instances[id].captures.start];
        captures = g.saveVals([valOf1(g, ty, 0)]);
    } else if closure {
        let loaded, error = loadCaptures(g, f, g.s.instances[id].captures, 0);
        if error != Error.none { return error; }
        captures = loaded;
    }
    var is_exported_body = false;
    if key.kind == emit::InstanceKind.named {
        let body .= m.body(key.id);
        if !body { return g.fail(m, 0, "instance without a body"); }
        is_exported_body = body.exported;
        f.exported = body.exported;
        let body_parameters = m.bodyParameters(body);
        let own_mask = m.binding(body.binding).capability_parameters.own;
        for parameter, at in body_parameters {
            let pval = g.s.vals[inputs.start + at];
            bindPut(g, f, parameter.binding, pval);
            recordDomainMask(g, f, pval);
            if at < 32 && ((own_mask >> (at as u32)) & 1) != 0 {
                intmap::put(g.s.map_pool, f.unique_owned, parameter.binding, 1);
                let param_core_ty = m.binding(parameter.binding).ty;
                if !body.exported && !storage::isShared(m.types, param_core_ty) {
                    if isMutableOwnerTag(tagOf(g, pval.ty)) { recordMutable(g, f, pval); }
                    else { seedWritableLeaves(g, f, m, param_core_ty, pval); }
                }
                if !body.exported {
                    let uflags, uok = ownBoxedParamFlags(g, f, m, body.scheme.obligations, param_core_ty, pval.ty);
                    if uok {
                        intmap::put(g.s.map_pool, f.unique_boxed, parameter.binding, 1 | uflags);
                    }
                }
            } else if !body.exported && !mayFork(g, f) && f.evidence_context == 0 && pval.len == 1 {
                let ptag = tagOf(g, pval.ty);
                if ptag == wasmty::Tag.record || ptag == wasmty::Tag.tuple || ptag == wasmty::Tag.nominal {
                    let is_b, berr = g.types.boxed(pval.ty);
                    if berr == Error.none && is_b { recordImmutableBoxPtr(f, w(g, pval, 0), pval.ty); }
                }
            }
        }
        if key.parent != 0 && ((key.parent - 1) as i64) < g.s.call_specs.len {
            let call_spec = g.s.call_specs[(key.parent - 1) as i64];
            f.call_spec_depth = call_spec.depth;
            // Bind addresses from this invocation, never from the caller's
            // locals. The frame layout and callback ABI stay unchanged.
            if call_spec.handlers_len != 0 {
                f.lexical_len = call_spec.handlers_len as i64;
                var effects: u32[16] = [0; 16];
                for at in 0..f.lexical_len {
                    let target = call_spec.handlers[at];
                    let place = g.operationSlot(target.operation);
                    effects[at] = place.effect;
                    var address: u32 = 0xffffffff;
                    for before in 0..at {
                        if effects[before] == place.effect { address = f.lexical[before].address; break; }
                    }
                    if address == 0xffffffff { address = effectFrame(g, f, place.effect); }
                    f.lexical[at] = LexicalFrame { target.operation, address, frameOffset(g, place.index), target.instance };
                }
            }
            if call_spec.const_recs_len != 0 {
            for ri in 0..(call_spec.const_recs_len as i64) {
                let cr = call_spec.const_recs[ri];
                if (cr.param_idx as i64) < body_parameters.len && f.const_rec_len < 4 {
                    f.const_rec_bindings[f.const_rec_len] = body_parameters[cr.param_idx as i64].binding;
                    f.const_rec_units[f.const_rec_len] = cr.unit;
                    f.const_rec_targets[f.const_rec_len] = cr.binding;
                    f.const_rec_len += 1;
                    if (cr.param_idx as i64) < (inputs.len as i64) {
                        recordConstRecLocal(g, f, g.s.vals[inputs.start + (cr.param_idx as i64)], cr.unit, cr.binding);
                    }
                }
            }
        }
        if call_spec.host_ro_mask != 0 || call_spec.guest_view_mask != 0 {
                for pi in 0..(inputs.len as i64) {
                    if pi >= 32 { break; }
                    let bit = (1 as u32) << (pi as u32);
                    let pval = g.s.vals[inputs.start + pi];
                    if (call_spec.host_ro_mask & bit) != 0 {
                        if tagOf(g, pval.ty) == wasmty::Tag.view {
                            recordViewMem(f, w(g, pval, 0), 1);
                        } else if tagOf(g, pval.ty) == wasmty::Tag.tuple {
                            let items = g.types.tupleItems(pval.ty);
                            if items.len == 2 && tagOf(g, items[1]) == wasmty::Tag.view {
                                let off0, oerr = layoutLen(g, f, items[0], 0);
                                if oerr == Error.none && off0 < pval.len {
                                    recordViewMem(f, w(g, pval, off0 as i64), 1);
                                }
                            }
                        }
                    } else if (call_spec.guest_view_mask & bit) != 0 && tagOf(g, pval.ty) == wasmty::Tag.view {
                        recordViewMem(f, w(g, pval, 0), 0);
                    }
                }
            }
            // Keep the call ABI and bind each proven constant to a fresh local.
            // The caller has already evaluated its arguments in source order.
            for ci in 0..(call_spec.constants_len as i64) {
                let argument = call_spec.constants[ci];
                let loc = constLocal(g, f, argument.value);
                recordConstU32(f, loc, argument.value);
                bindPut(g, f, body_parameters[argument.param_idx as i64].binding,
                    valOf1(g, wasmty::u32_, loc));
            }
            for si in 0..(call_spec.len as i64) {
                let sl = call_spec.slots[si];
                if (sl.param_idx as i64) >= (inputs.len as i64) { continue; }
                let pval = g.s.vals[inputs.start + (sl.param_idx as i64)];
                if ((sl.word_off as u32) + 1) >= pval.len { continue; }
                var kc = KnownClosure {
                    fn_local: w(g, pval, sl.word_off as i64),
                    env_local: w(g, pval, (sl.word_off as i64) + 1),
                    kind: sl.kind,
                    unit: sl.unit,
                    id: sl.id,
                    instance_id: 0,
                    full_ty: sl.full_ty,
                    cap_count: sl.cap_count,
                    cap_bindings: sl.cap_bindings,
                    lambda_env: sl.lambda_env,
                    depth: 0,
                };
                if sl.cap_count > 0 {
                    let env_loc = kc.env_local;
                    var off: u32 = 0;
                    for ci in 0..(sl.cap_count as i64) {
                        let cap_val, cerr = fresh(g, f, sl.cap_tys[ci], 0);
                        if cerr != Error.none { return cerr; }
                        for wi in 0..(cap_val.len as i64) {
                            let word = g.s.words[cap_val.start + wi];
                            opIndex(g, OP_local_get, env_loc);
                            op(g, loadOp(g, f, word));
                            uleb(g, 2);
                            uleb(g, off);
                            opIndex(g, OP_local_set, word);
                            off += wasm::wordBytes(localType(g, f, word));
                        }
                        kc.caps[ci] = cap_val;
                    }
                }
                recordKnownClosure(f, kc);
            }
        }
        root = body.root;
        if g.s.rt.response_unit == unit && key.parent == 0 && !closure {
            f.response_allocation = responseAllocationSite(m, body);
        }
    } else if key.kind == emit::InstanceKind.lambda {
        let info = m.closure(key.id);
        let captured = m.closureCaptures(key.id);
        for binding, at in captured {
            let cap_val = g.s.vals[captures.start + at];
            let init_node, is_poly = g.s.polymorphic.get(polyCaptureKey(id, binding));
            if is_poly {
                let rerr = restorePolyCapture(g, f, id, binding, init_node, cap_val, 0);
                if rerr != Error.none { return rerr; }
            } else {
                bindPut(g, f, binding, cap_val);
                if tagOf(g, cap_val.ty) == wasmty::Tag.cell {
                    intmap::put(g.s.map_pool, f.with_cells, binding, g.types.node(cap_val.ty).a);
                }
            }
        }
        let pval = g.s.vals[inputs.start];
        bindPut(g, f, info.parameter.binding, pval);
        recordDomainMask(g, f, pval);
        if info.parameter.binding != 0 &&
            (lambdaParamTakesOver(m, info.function_type) || lambdaParamTakesOver(m, m.node(key.id).ty)) &&
            !storage::isShared(m.types, info.parameter.ty) {
            intmap::put(g.s.map_pool, f.unique_owned, info.parameter.binding, WRITABLE_ONLY | 1);
            if isMutableOwnerTag(tagOf(g, pval.ty)) { recordMutable(g, f, pval); }
            else { seedWritableLeaves(g, f, m, info.parameter.ty, pval); }
        } else if !f.exported && !mayFork(g, f) && f.evidence_context == 0 && pval.len == 1 {
            let pt = tagOf(g, pval.ty);
            if pt == wasmty::Tag.record || pt == wasmty::Tag.tuple || pt == wasmty::Tag.nominal {
                let is_b, berr = g.types.boxed(pval.ty);
                if berr == Error.none && is_b { recordImmutableBoxPtr(f, w(g, pval, 0), pval.ty); }
            }
        }
        root = info.body;
    }
    let slot = g.newSlot();
    if !g.s.instances[id].inferring {
        let made, error = fresh(g, f, g.s.instances[id].result, root);
        if error != Error.none { return error; }
        g.s.slots[slot] = emit::Slot { true, made };
    }
    let exit = open(g, f, OP_block);
    var active_label = emit::Label { target: 0xffffffff, depth: exit, result: slot, kind: emit::LabelKind.function,
        release_owner: owner_mark, release_stack: stack_mark };
    if key.kind == emit::InstanceKind.named {
        active_label.named_unit=unit;
        active_label.named_declaration=namedReturnDeclaration(g, BindingRef { unit, key.id });
        active_label.named_result=g.s.instances[id].result;
    }
    g.s.labels.push(active_label);
    // Then there is nothing to release at the end either.
    var makes_nothing = false;
    var has_tco_loop = false;
    if key.kind == emit::InstanceKind.named && !closure {
        if root != 0 && m.node(root).tag == core::Tag.block_ && m.node(root).c == 0 {
            f.fn_return_block = root;
        } else if root != 0 && m.node(root).tag == core::Tag.return_ && m.node(root).a != 0 && m.node(m.node(root).a).tag == core::Tag.block_ && m.node(m.node(root).a).c == 0 {
            f.fn_return_block = m.node(root).a;
        }
        // All exits of a state-passing function must use the epilogue.
        if !g.s.instances[id].inferring && threaded.unit == 0 {
            let target = BindingRef { unit, key.id };
            var budget: i64 = 512;
            makes_nothing = bodyNoAlloc(g, f, m, root, budget);
            f.direct_returns = makes_nothing;
            let res_ty = g.s.instances[id].result;
            var scalar_parameters = res_ty == wasmty::u32_ || res_ty == wasmty::i32_ ||
                res_ty == wasmty::u64_ || res_ty == wasmty::i64_;
            for at in 0..(parameters.len as i64) {
                let pt = g.s.tys[parameters.start + at];
                if pt != wasmty::u32_ && pt != wasmty::i32_ &&
                    pt != wasmty::u64_ && pt != wasmty::i64_ { scalar_parameters = false; }
            }
            if scalar_parameters {
                var opcode: u8 = 0;
                var recursion_budget: i64 = 256;
                var dummy_pbs: u32[8] = [0; 8];
                if scanScalarRecursion(g, f, m, root, target, parameters.len as i64, 0, dummy_pbs, f.fn_return_block, res_ty, opcode, recursion_budget) && opcode != 0 {
                    f.assoc_tco_opcode = opcode;
                    f.assoc_tco_ty = res_ty;
                    let is_i64 = res_ty == wasmty::u64_ || res_ty == wasmty::i64_;
                    f.assoc_tco_local = local(g, f, if is_i64 { VT_i64 } else { VT_i32 });
                    if opcode == OP_i32_mul {
                        i32Const(g, 1);
                        lset(g, f.assoc_tco_local);
                    } else if opcode == OP_i64_mul {
                        i64Const(g, 1);
                        lset(g, f.assoc_tco_local);
                    }
                    f.direct_returns = true;
                }
            }
            if f.assoc_tco_local != 0xffffffff ||
                hasSelfTailCall(g, m, root, target, parameters.len as i64, f.fn_return_block, 0) {
                f.self_tco_loop = open(g, f, OP_loop);
                f.self_tco_inputs = inputs;
                has_tco_loop = true;
            }
        }
    }
    var value = neverVal();
    match key.kind {
        named, lambda => {
            if !is_exported_body && !has_tco_loop && !g.s.instances[id].inferring {
                if key.kind == emit::InstanceKind.named {
                    let nb .= m.body(key.id);
                    if nb {
                        precheckContainerParams(g, f, m, root, m.bodyParameters(nb), inputs);
                    }
                } else {
                    precheckLambdaContainers(g, f, m, id, key.id, root, captures, g.s.vals[inputs.start]);
                }
            }
            f.scratch_body = scratchBody(m, root);
            if key.kind == emit::InstanceKind.named && !closure && !g.s.instances[id].inferring && threaded.unit == 0 &&
                !has_tco_loop && !f.direct_returns && !f.allocates && !wasm::singleShotEnabled() {
                f.lead = Lead { is_on: true, at: g.s.code.len, saved_esc: saved_esc };
                f.direct_returns = true;
                leadInto(f, m, root);
            }
            let eligible = !has_tco_loop && !g.s.instances[id].inferring && threaded.unit == 0;
            let made, error = lowerCheckedBody(g, f, m, root, eligible);
            if error != Error.none { return error; }
            value = made;
        },
        partial, primitive, constructor => {
            let made, error = adapterBody(g, f, id, captures, g.s.vals[inputs.start]);
            if error != Error.none { return error; }
            value = made;
        },
        host => {
            let made, error = hostBody(g, f, id, captures, g.s.vals[inputs.start]);
            if error != Error.none { return error; }
            value = made;
        },
        pool => {
            let made, error = poolBody(g, f, id);
            if error != Error.none { return error; }
            value = made;
        },
        operation => {
            let made, error = operationBody(g, f, id, g.s.vals[inputs.start]);
            if error != Error.none { return error; }
            value = made;
        },
        state_get => {
            let state = g.s.instances[id].result;
            let held, herr = readFlat(g, f, 0, 0, state, root);
            if herr != Error.none { return herr; }
            let made, error = snapshotBox(g, f, held, root);
            if error != Error.none { return error; }
            value = made;
        },
        state_set => {
            let arg = g.s.vals[inputs.start];
            let rt = g.runtime_();
            if rt.has_fork {
                let bytes, berr = flatBytes(g, f, arg.ty, root);
                if berr != Error.none { return berr; }
                if bytes != 0 {
                    gget(g, rt.fork_depth);
                    let _ = open(g, f, OP_if_);
                    lget(g, 0);
                    i32Const(g, bytes);
                    callf(g, rt.undo_record);
                    close(g, f);
                }
            }
            let noted = noteCellWrite(g, f, 0, arg);
            if noted != Error.none { return noted; }
            let written = writeFlat(g, f, 0, 0, arg, root);
            if written != Error.none { return written; }
            value = unitVal();
        },
        trap => { op(g, OP_unreachable_); },
    }
    let delivered = deliver(g, f, value, slot, root);
    if delivered == Error.unsupported { g.recordFailure(m, root); }
    else if delivered != Error.none { return delivered; }
    if has_tco_loop { close(g, f); }
    close(g, f);
    // An inferred result is the type of the first value the body delivers.
    var result = neverVal();
    if g.s.slots[slot].present { result = g.s.slots[slot].value; }
    if result.ty != wasmty::never {
        let rmerr = materializeVal(g, f, result);
        if rmerr != Error.none { return rmerr; }
    }
    if g.s.instances[id].inferring { g.s.instances[id].result = result.ty; }
    // Stored memory-holding values may now be reachable from older storage.
    var release = false;
    var res_slots: u32[8] = [0; 8];
    var res_slots_len: i64 = 0;
    var moves = ArrayMoves {};
    if !makes_nothing && f.allocations != f.handed_on && !f.emitted_return_call && f.memory_stores == 0 && !wasm::singleShotEnabled() {
        let res_ty = g.s.instances[id].result;
        let holds, error = g.holdsMemory(res_ty);
        if error != Error.none { return error; }
        if !holds {
            release = true;
        } else if result.ty != wasmty::never && result.ty == res_ty {
            let safe, serr = fnResultOwnerSlots(g, f, res_ty, result.start, res_slots, res_slots_len, moves);
            if serr != Error.none { return serr; }
            if safe { release = true; }
            else { res_slots_len = 0; moves.len = 0; }
        }
    }
    finishLead(g, f, release);
    if release {
        let rt = g.runtime_();
        let fn_esc = local32(g, f);
        gget(g, rt.escape_min_slot);
        lset(g, fn_esc);
        releaseFrame(g, f, owner_mark, stack_mark, fn_esc, res_slots[..res_slots_len], moves);
        emitMergeEscapeMin(g, f, fn_esc, saved_esc);
        if f.lead.is_on {
            var marks: u8[>..<] = [];
            recordMarks(g, marks, owner_mark, stack_mark, saved_esc);
            insertLoopPrefix(g, f, f.lead.at, marks[..]);
            release = false;
        }
    }
    if result.ty == wasmty::never { op(g, OP_unreachable_); } else { push(g, result); }
    if threaded.unit != 0 {
        push(g, f.handler_state);
        if threaded.payload != 0 { push(g, f.handler_payload); }
    }
    op(g, OP_end);
    finishWith(g, g.s.instances[id].function, f, release, owner_mark, stack_mark, saved_esc);
    return Error.none;
}

// Encodes the body and gives the generator's stacks back. Only for bodies
// that are not nested in another one (exports and start functions).
fn finish(g: Generator&, function: u32, f: const Fn&) {
    finishWith(g, function, f, false, 0, 0, 0);
    g.s.code.resize(f.code_base);
    g.s.locals.resize(f.locals_base);
    g.s.v128_shadows.resize(f.shadows_base);
    g.s.labels.resize(f.labels_base);
    g.s.handles.resize(f.handles_base);
    g.s.handle_cells_len = f.handle_cells_base;
}

var finish_body_scratch: u8[>..<] = [];
var fwd_reads: u32[>..] = [];
var fwd_epoch: u32 = 0;
let overwritten_before_read: u32 = 0xffffffff;
struct LocalCandidate {
    start: i64,
    end: i64,
    index: u32,
    expected_reads: u32,
}
var fwd_candidates: LocalCandidate[>..] = [];
fn addLocalCandidate(count: i64&, candidate: LocalCandidate) {
    if count < fwd_candidates.len { fwd_candidates[count] = candidate; }
    else { fwd_candidates.push(candidate); }
    count += 1;
}
var fwd_ends: i64[>..] = [];
var fwd_removed: i64[>..] = [];

// 0 = 0-operand, 1 = 1-leb, 2 = memarg (2 lebs), 3 = f32 (4B), 4 = f64 (8B), 5 = local.get/set, 6 = slow skipCodeOperand, 7 = local.tee
let fwd_op_kind: u8[256] = [
    // 0x00..0x0f: 00=0, 01=0, 02..04=1, 05=0, 06..0a=6, 0b=0, 0c..0d=1, 0e=6, 0f=0
    0, 0, 1, 1, 1, 0, 6, 6, 6, 6, 6, 0, 1, 1, 6, 0,
    // 0x10..0x1f: 10=1, 11=6, 12=1, 13..19=6, 1a..1b=0, 1c..1f=6
    1, 6, 1, 6, 6, 6, 6, 6, 6, 6, 0, 0, 6, 6, 6, 6,
    // 0x20..0x2f: 20..21=5, 22=7, 23..26=1, 27=6, 28..2f=2
    5, 5, 7, 1, 1, 1, 1, 6, 2, 2, 2, 2, 2, 2, 2, 2,
    // 0x30..0x3f: 30..3e=2, 3f=1
    2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1,
    // 0x40..0x4f: 40..42=1, 43=3, 44=4, 45..4f=0
    1, 1, 1, 3, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    // 0x50..0xbf: all 0-operand
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    // 0xc0..0xcf: c0..c4=0, c5..cf=6
    0, 0, 0, 0, 0, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
    // 0xd0..0xdf: d0=1, d1=0, d2=1, d3..df=6
    1, 0, 1, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
    // 0xe0..0xff: slow
    6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
    6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6,
];

// Decode the memory-zero snapshots emitted by loadPlainWords and wireRow.
// Zero means unrecognized. Widen before adding the access width because a
// Wasm effective address does not wrap at the end of the 32-bit memory.
fn floatLoadEnd(code: const u8[:], at: i64&) -> u64 {
    if at >= code.len { return 0; }
    let opcode = code[at];
    at += 1;
    var width: u64 = 4;
    if opcode == OP_prefix_fd {
        let sub, ok = wasm::codeU32(code, at);
        if !ok || sub != SIMD_v128_load { return 0; }
        width = 16;
    } else if opcode != OP_f32_load { return 0; }
    // Both producers use alignment 2. This also excludes explicit memories.
    if at >= code.len || code[at] != 2 { return 0; }
    at += 1;
    let offset, valid = wasm::codeU32(code, at);
    if !valid { return 0; }
    return width + offset;
}

// Keep the final access and all address computation. An adjacent load on
// the same base covers the first trap only if it reaches at least as far.
// Also report whether its store kills the first value before any possible read.
fn coveredFloatLoad(code: const u8[:], get: i64, next: i64, index: u32) -> bool, bool {
    if next >= code.len || code[next] != OP_local_get { return false, false; }
    var p = get + 1;
    var q = next + 1;
    let base, ok = wasm::codeU32(code, p);
    let other, valid = wasm::codeU32(code, q);
    if !ok || !valid || base != other || base == index { return false, false; }
    let first = floatLoadEnd(code, p);
    if first == 0 || first > floatLoadEnd(code, q) { return false, false; }
    if q >= code.len || code[q] != OP_local_set { return true, false; }
    q += 1;
    let dest, decoded = wasm::codeU32(code, q);
    return true, decoded && dest == index;
}

// A set immediately followed by the only read of that local can leave the
// value on the operand stack. Count reads across the whole function, including
// unreachable blocks and loop backedges, before deleting either instruction.
// When `collect_locals` is true and no instructions are removed, also returns
// the local use counts and operand sites for `compactLocals` in the same pass.
fn forwardSingleUseLocals(g: Generator&, f: const Fn&, collect_locals: bool) -> bool, bool {
    let code = g.s.code[..];
    let end = code.len;
    if end - f.code_base < 4 { return false, false; }
    let local_count = localCount(g, f) as i64;
    let params = f.parameter_words as i64;
    if fwd_reads.len < local_count {
        emit::growZerosU32(fwd_reads, local_count - fwd_reads.len);
    }
    if collect_locals {
        local_uses.clear();
        local_uses.resize(local_count, 0);
        local_sites.clear();
        local_site_olds.clear();
        local_marks.clear();
    }
    var non_minimal = false;
    fwd_epoch += 1;
    let ep_base = fwd_epoch << 2;
    var cand_len: i64 = 0;
    var at = f.code_base;
    var const_start: i64 = -1;
    var const_end: i64 = -1;
    var get_start: i64 = -1;
    var get_end: i64 = -1;
    var float_end: i64 = -1;
    var prev_set: i64 = -1;
    var prev_local: u32 = 0;
    while at < end {
        let start = at;
        let opcode = code[at];
        at += 1;
        let kind = fwd_op_kind[opcode as i64];
        if kind == 0 {
            if collect_locals { addMark(opcode, start); }
            prev_set = -1;
            continue;
        }
        if kind == 5 {
            let op_start = at;
            var index: u32 = 0;
            if at < end && code[at] < 128 {
                index = code[at] as u32;
                at += 1;
            } else {
                let decoded, valid = wasm::codeU32(code, at);
                if !valid { return false, false; }
                index = decoded;
                if at - op_start != wasm::ulebLen(index) { non_minimal = true; }
            }
            if (index as i64) >= local_count { return false, false; }
            if collect_locals && (index as i64) >= params {
                local_sites.push(op_start);
                local_site_olds.push(index);
                local_uses[index] += 1;
            }
            if opcode == OP_local_set {
                // A constant selector can become a shuffle immediate. Remove
                // its original pure producer only if no path reads the local.
                if start == const_end {
                    addLocalCandidate(cand_len, LocalCandidate { const_start, at, index, 0 });
                } else if start == float_end {
                    let covered, overwritten = coveredFloatLoad(code, get_start, at, index);
                    if covered {
                        var reads: u32 = 0;
                        if overwritten { reads = overwritten_before_read; }
                        addLocalCandidate(cand_len, LocalCandidate { get_start, at, index, reads });
                    }
                }
                prev_set = start;
                prev_local = index;
                continue;
            }
            get_start = start;
            get_end = at;
            let cur = fwd_reads[index];
            let cnt = if (cur & 0xfffffffc) == ep_base { cur & 3 } else { 0 };
            if cnt < 2 { fwd_reads[index] = ep_base | (cnt + 1); }
            if prev_set >= 0 && prev_local == index {
                addLocalCandidate(cand_len, LocalCandidate { prev_set, at, index, 1 });
            }
            prev_set = -1;
            continue;
        }
        if kind == 7 {
            let op_start = at;
            var index: u32 = 0;
            if at < end && code[at] < 128 {
                index = code[at] as u32;
                at += 1;
            } else {
                let decoded, valid = wasm::codeU32(code, at);
                if !valid { return false, false; }
                index = decoded;
                if at - op_start != wasm::ulebLen(index) { non_minimal = true; }
            }
            if (index as i64) >= local_count { return false, false; }
            if collect_locals && (index as i64) >= params {
                local_sites.push(op_start);
                local_site_olds.push(index);
                local_uses[index] += 1;
            }
            prev_set = -1;
            continue;
        }
        if collect_locals { addMark(opcode, start); }
        if kind == 1 {
            if at < end && code[at] < 128 {
                at += 1;
            } else if !wasm::skipCodeLeb(code, at) {
                return false, false;
            }
        } else if kind == 2 {
            if at + 1 < end && code[at] < 64 && code[at + 1] < 128 {
                at += 2;
            } else if !wasm::skipCodeMemarg(code, at) {
                return false, false;
            }
            if opcode == OP_f32_load && start == get_end { float_end = at; }
        } else if kind == 3 {
            at += 4;
            if at > end { return false, false; }
        } else if kind == 4 {
            at += 8;
            if at > end { return false, false; }
        } else if !wasm::skipCodeOperand(code, at, opcode) {
            return false, false;
        } else if opcode == OP_prefix_fd && code[start + 1] == SIMD_v128_const {
            const_start = start;
            const_end = at;
        } else if opcode == OP_prefix_fd && start == get_end && code[start + 1] == SIMD_v128_load {
            float_end = at;
        }
        prev_set = -1;
    }

    if cand_len == 0 { return collect_locals, non_minimal; }
    var rem_len: i64 = 0;
    var read = f.code_base;
    var write = read;
    for ci in 0..cand_len {
        let candidate = fwd_candidates[ci];
        let reads = fwd_reads[candidate.index];
        let count = if (reads & 0xfffffffc) == ep_base { reads & 3 } else { 0 };
        if candidate.expected_reads != overwritten_before_read && count != candidate.expected_reads { continue; }
        let kept = candidate.start - read;
        if read != write && kept != 0 {
            code[write..write + kept].move_from(code[read..candidate.start]);
        }
        write += kept;
        read = candidate.end;
        if rem_len < fwd_ends.len {
            fwd_ends[rem_len] = read;
            fwd_removed[rem_len] = read - write;
        } else {
            fwd_ends.push(read);
            fwd_removed.push(read - write);
        }
        rem_len += 1;
    }
    if rem_len == 0 { return collect_locals, non_minimal; }
    let tail = end - read;
    if tail != 0 { code[write..write + tail].move_from(code[read..end]); }
    g.s.code.resize(write + tail);
    reloc::compactPending(f.sites_base, fwd_ends[..rem_len], fwd_removed[..rem_len]);
    if g.s.parallel_readonly {
        emit::compactParallelPatches(fwd_ends[..rem_len], fwd_removed[..rem_len]);
    }
    return false, false;
}

// Final local numbering is private to the finished body. Count the surviving
// instructions (including stores and tees), plus the release prologue that
// finishWith will prepend. Parameters always keep their ABI positions.
var local_uses: u32[>..<] = [];
var local_ids: u32[>..<] = [];
var local_sites: i64[>..<] = [];
var local_site_olds: u32[>..<] = [];
var local_types: u8[>..<] = [];
var local_code: u8[>..<] = [];

fn localDeclBytes(types_: const u8[:]) -> i64 {
    var runs: u64 = 0;
    var size: i64 = 0;
    var at: i64 = 0;
    while at < types_.len {
        let start = at;
        at++;
        while at < types_.len && types_[start] == types_[at] { at++; }
        size += wasm::ulebLen((at - start) as u64) + 1;
        runs++;
    }
    return size + wasm::ulebLen(runs);
}

// Locals of one type share a slot when no part of the code needs both of them.
// The emitter gives each intermediate value a local of its own, thousands in a
// large function. An engine clears all of them on each call and keeps a place
// on the stack for each that it can't keep in a register.
struct ControlMark { at: i64, sites: i64 }
// A block, a loop, or one arm of an `if`. `begin` and `end` count events: uses of locals and control marks.
struct Construct { parent: u32 = 0, begin: i64 = 0, end: i64 = 0, is_loop: bool = false, open: bool = true }
// The part of the code in which a local holds a value that is still read.
struct LocalRange {
    // At its first use, or where the outermost loop around that begins if later uses are outside of the loop.
    begin: i64 = -1,
    // The same for all kinds of constructs. The code there runs before any of its uses.
    outer_begin: i64 = -1,
    last: i64 = 0,
    // The innermost construct with all of its uses, and the one of its last use.
    construct: u32 = 0,
    last_construct: u32 = 0,
    // Whether it may be read before it is written. Then it has to start at 0.
    starts_at_zero: bool = false
}
struct Label {
    // The count of `assigned_locals` where it begins.
    assigned: i64 = 0,
    is_loop: bool = false,
    is_if: bool = false,
    dead: bool = false,
    // The locals that all jumps to the end so far have written, in `joined_locals`.
    reached: bool = false,
    joined: i64 = 0,
    joined_count: i64 = 0
}
var local_marks: ControlMark[>..<] = [];
var local_constructs: Construct[>..<] = [];
var local_ranges: LocalRange[>..<] = [];
var local_labels: Label[>..<] = [];
var local_assigned: bool[>..<] = [];
var assigned_locals: u32[>..<] = [];
var joined_locals: u32[>..<] = [];
// The first local of the slot that a local is in, and the uses of all locals of a slot at its first local.
var local_slots: u32[>..<] = [];
// Where a local that has to start at 0 begins, when its slot had another value before.
struct ZeroedLocal { at: i64, local: u32 }
var zeroed_locals: ZeroedLocal[>..<] = [];
// A function with fewer of such locals keeps a slot for each.
let shared_zeros: i64 = 16;
// So does a function with no more locals than one byte can name. The native backend of wtime proves most about
// locals that are written once, for example that an index was checked before.
let shared_locals: i64 = 128;
var slot_uses: u32[>..<] = [];
// Lists of locals plus one, by the event where their range begins or ends.
var range_begins: u32[>..<] = [];
var range_ends: u32[>..<] = [];
var next_begin: u32[>..<] = [];
var next_end: u32[>..<] = [];

// Only instructions that change the flow of control matter.
inline fn addMark(opcode: u8, at: i64) {
    if opcode <= OP_return_call_indirect && opcode != OP_nop && opcode != OP_call && opcode != OP_call_indirect {
        local_marks.push(ControlMark { at: at, sites: local_sites.len });
    }
}

fn joinLabel(depth: u32) {
    let index = local_labels.len - 1 - depth;
    let label = local_labels[index];
    if label.is_loop { return; }
    if !label.reached {
        local_labels[index].reached = true;
        local_labels[index].joined = joined_locals.len;
        local_labels[index].joined_count = assigned_locals.len - label.assigned;
        joined_locals.append(assigned_locals[label.assigned..]);
        return;
    }
    var kept = label.joined;
    for i in label.joined..label.joined + label.joined_count {
        let local = joined_locals[i];
        if local_assigned[local] { joined_locals[kept] = local; kept++; }
    }
    local_labels[index].joined_count = kept - label.joined;
}

fn forgetAssigned(count: i64) {
    for local in assigned_locals[count..] { local_assigned[local] = false; }
    assigned_locals.resize(count);
}

fn findRanges(code: const u8[:]) {
    local_constructs.clear();
    local_constructs.push(Construct {});
    local_labels.clear();
    local_labels.push(Label {});
    assigned_locals.clear();
    joined_locals.clear();
    var current: u32 = 0;
    var dead = false;
    var site: i64 = 0;
    for mark_index in 0..local_marks.len + 1 {
        let sites = if mark_index == local_marks.len { local_sites.len } else { local_marks[mark_index].sites };
        while site < sites {
            let local = local_site_olds[site];
            let event = site + mark_index;
            var range = local_ranges[local];
            if range.begin < 0 {
                range.begin = event;
                range.outer_begin = event;
                range.construct = current;
            }
            while !local_constructs[range.construct].open {
                let closed = local_constructs[range.construct];
                if closed.is_loop { range.begin = closed.begin; }
                range.outer_begin = closed.begin;
                range.construct = closed.parent;
            }
            range.last = event;
            range.last_construct = current;
            if !dead && !local_assigned[local] {
                if code[local_sites[site] - 1] == OP_local_get {
                    range.starts_at_zero = true;
                } else {
                    local_assigned[local] = true;
                    assigned_locals.push(local);
                }
            }
            local_ranges[local] = range;
            site++;
        }
        if mark_index == local_marks.len { return; }
        let event = site + mark_index;
        var at = local_marks[mark_index].at;
        let opcode = code[at];
        at++;
        if opcode == OP_block || opcode == OP_loop || opcode == OP_if_ {
            local_constructs.push(Construct { parent: current, begin: event, is_loop: opcode == OP_loop, .. });
            current = (local_constructs.len - 1) as u32;
            local_labels.push(Label { assigned: assigned_locals.len, is_loop: opcode == OP_loop, is_if: opcode == OP_if_, dead: dead, .. });
        } else if opcode == OP_else_ {
            local_constructs[current].open = false;
            local_constructs[current].end = event;
            // It begins where the `if` does, so that a value can be written there.
            local_constructs.push(Construct { parent: local_constructs[current].parent, begin: local_constructs[current].begin, .. });
            current = (local_constructs.len - 1) as u32;
            if !dead { joinLabel(0); }
            let index = local_labels.len - 1;
            forgetAssigned(local_labels[index].assigned);
            dead = local_labels[index].dead;
            local_labels[index].is_if = false;
        } else if opcode == OP_end {
            // The last `end` of the body.
            if current == 0 { return; }
            local_constructs[current].open = false;
            local_constructs[current].end = event;
            current = local_constructs[current].parent;
            if !dead { joinLabel(0); }
            let index = local_labels.len - 1;
            if !local_labels[index].is_loop {
                forgetAssigned(local_labels[index].assigned);
                if local_labels[index].is_if {
                    // Without an `else` the condition can skip it all.
                    dead = local_labels[index].dead;
                    if !dead { joinLabel(0); }
                }
                let label = local_labels[index];
                dead = !label.reached;
                for i in label.joined..label.joined + label.joined_count {
                    let local = joined_locals[i];
                    local_assigned[local] = true;
                    assigned_locals.push(local);
                }
            }
            local_labels.pop();
        } else if opcode == OP_br || opcode == OP_br_if {
            let depth, _ = wasm::codeU32(code, at);
            if !dead { joinLabel(depth); }
            if opcode == OP_br { dead = true; }
        } else if opcode == OP_br_table {
            let targets, _ = wasm::codeU32(code, at);
            for _ in 0..(targets as i64) + 1 {
                let depth, _ = wasm::codeU32(code, at);
                if !dead { joinLabel(depth); }
            }
            dead = true;
        } else {
            // `unreachable`, `return` and calls in place of a return.
            dead = true;
        }
    }
}

fn shareLocals(code: const u8[:], types_: const u8[:], params: i64, count: i64, release: bool, owner: u32, stack: u32, saved: u32) {
    local_slots.resize(count, 0);
    slot_uses.clear();
    zeroed_locals.clear();
    if count <= shared_locals {
        for i in params..count { local_slots[i] = i as u32; }
        slot_uses.append(local_uses[..count]);
        return;
    }
    slot_uses.resize(count, 0);
    local_ranges.clear();
    local_ranges.resize(count, LocalRange {});
    local_assigned.clear();
    local_assigned.resize(count, false);
    findRanges(code);
    let events = local_sites.len + local_marks.len;
    range_begins.clear();
    range_begins.resize(events, 0);
    range_ends.clear();
    range_ends.resize(events, 0);
    next_begin.resize(count, 0);
    next_end.resize(count, 0);
    var zeros: i64 = 0;
    for range in local_ranges[params..] { if range.starts_at_zero { zeros++; } }
    for i in params..count {
        local_slots[i] = i as u32;
        var range = local_ranges[i];
        if range.begin < 0 || (range.starts_at_zero && (zeros < shared_zeros || types_[i] < VT_v128)) ||
            (release && (i == owner || i == stack || i == saved)) { continue; }
        // A loop that runs again reads the value again.
        var end = range.last;
        var construct = range.last_construct;
        while construct != range.construct {
            if local_constructs[construct].is_loop { end = local_constructs[construct].end; }
            construct = local_constructs[construct].parent;
        }
        // It starts at 0 once, and not each time that a loop runs.
        if range.starts_at_zero { range.begin = range.outer_begin; }
        while range.starts_at_zero && construct != 0 {
            if local_constructs[construct].is_loop {
                range.begin = local_constructs[construct].begin;
                end = local_constructs[construct].end;
            }
            construct = local_constructs[construct].parent;
        }
        next_begin[i] = range_begins[range.begin];
        range_begins[range.begin] = (i + 1) as u32;
        next_end[i] = range_ends[end];
        range_ends[end] = (i + 1) as u32;
    }
    // Free slots plus one for each type, linked through `next_begin`, which a slot no longer needs.
    var free: u32[256] = [0; 256];
    var marks: i64 = 0;
    for event in 0..events {
        let is_mark = marks < local_marks.len && local_marks[marks].sites + marks == event;
        let at = if is_mark { local_marks[marks].at } else { local_sites[event - marks] - 1 };
        if is_mark { marks++; }
        var local = range_begins[event];
        while local != 0 {
            let index = local - 1;
            local = next_begin[index];
            let ty = types_[index];
            if free[ty] == 0 { continue; }
            let slot = free[ty] - 1;
            local_slots[index] = slot;
            if local_ranges[index].starts_at_zero { zeroed_locals.push(ZeroedLocal { at: at, local: index }); }
            free[ty] = next_begin[slot];
        }
        local = range_ends[event];
        while local != 0 {
            let index = local - 1;
            local = next_end[index];
            let slot = local_slots[index];
            next_begin[slot] = free[types_[index]];
            free[types_[index]] = slot + 1;
        }
    }
    for i in params..count { slot_uses[local_slots[i]] += local_uses[i]; }
}

fn zeroLocal(ty: u8, local: u32) {
    if ty == VT_i32 || ty == VT_i64 {
        local_code.push(if ty == VT_i32 { OP_i32_const } else { OP_i64_const });
        local_code.push(0);
    } else if ty == VT_f32 || ty == VT_f64 {
        local_code.push(if ty == VT_f32 { OP_f32_const } else { OP_f64_const });
        for _ in 0..(if ty == VT_f32 { 4 } else { 8 }) { local_code.push(0); }
    } else {
        local_code.push(OP_prefix_fd);
        wasm::uleb(local_code, SIMD_v128_const);
        for _ in 0..16 { local_code.push(0); }
    }
    local_code.push(OP_local_set);
    wasm::uleb(local_code, local);
}

// Operands from `end` on are `removed` closer to the start of the body than they were.
fn addShift(count: i64&, end: i64, removed: i64) {
    if count < fwd_ends.len {
        fwd_ends[count] = end;
        fwd_removed[count] = removed;
    } else {
        fwd_ends.push(end);
        fwd_removed.push(removed);
    }
    count++;
}

// Whether a use reads a local, only for the next instruction to write it back to the same slot.
fn isSelfCopy(code: const u8[:], site: i64) -> bool {
    if site + 1 >= local_sites.len || local_ids[local_site_olds[site]] != local_ids[local_site_olds[site + 1]] { return false; }
    let next = local_sites[site + 1] - 1;
    var end = local_sites[site];
    if next > end + 5 || code[end - 1] != OP_local_get || code[next] != OP_local_set { return false; }
    let _, valid = wasm::codeU32(code, end);
    return valid && end == next;
}

fn compactLocals(g: Generator&, f: const Fn&, release: bool, owner: u32, stack: u32, saved: u32, pre_scanned: bool, pre_non_minimal: bool) -> bool {
    let count = localCount(g, f) as i64;
    let params = f.parameter_words as i64;
    if count <= params { return false; }
    var non_minimal = pre_non_minimal;
    let code = g.s.code[..];
    if !pre_scanned {
        local_uses.clear();
        local_uses.resize(count, 0);
        local_sites.clear();
        local_site_olds.clear();
        local_marks.clear();
        let end = code.len;
        var at = f.code_base;
        while at < end {
            let opcode = code[at];
            at += 1;
            let kind = fwd_op_kind[opcode as i64];
            if kind != 5 && kind != 7 { addMark(opcode, at - 1); }
            if kind == 0 { continue; }
            if kind == 5 || kind == 7 {
                let start = at;
                var index: u32 = 0;
                if at < end && code[at] < 128 {
                    index = code[at] as u32;
                    at += 1;
                } else {
                    let decoded, valid = wasm::codeU32(code, at);
                    if !valid { return false; }
                    index = decoded;
                    if at - start != wasm::ulebLen(index) { non_minimal = true; }
                }
                if (index as i64) >= count { return false; }
                if (index as i64) >= params {
                    local_sites.push(start);
                    local_site_olds.push(index);
                    local_uses[index] += 1;
                }
            } else if kind == 1 {
                if at < end && code[at] < 128 {
                    at += 1;
                } else if !wasm::skipCodeLeb(code, at) {
                    return false;
                }
            } else if kind == 2 {
                if at + 1 < end && code[at] < 64 && code[at + 1] < 128 {
                    at += 2;
                } else if !wasm::skipCodeMemarg(code, at) {
                    return false;
                }
            } else if kind == 3 {
                at += 4;
                if at > end { return false; }
            } else if kind == 4 {
                at += 8;
                if at > end { return false; }
            } else if !wasm::skipCodeOperand(code, at, opcode) {
                return false;
            }
        }
    }
    if release {
        if saved >= count || owner >= count || stack >= count { return false; }
        local_uses[saved]++;
        if !wasm::singleShotEnabled() {
            local_uses[owner]++;
            local_uses[stack]++;
        }
    }

    let types_ = g.s.locals[f.locals_base..];
    shareLocals(code, types_, params, count, release, owner, stack, saved);

    // Find the use-count cut for single-byte indices. Ties take the
    // original index order. Group types independently on each side.
    var live: i64 = 0;
    var high: u32 = 0;
    for uses in slot_uses[params..] {
        if uses != 0 { live++; high = max(high, uses); }
    }
    let slots = min(live, max(0, 128 - params));
    var cut: u32 = 1;
    if slots < live {
        while cut < high {
            let mid = cut + (high - cut + 1) / 2;
            var above: i64 = 0;
            for uses in slot_uses[params..] { if uses >= mid { above++; } }
            if above >= slots { cut = mid; } else { high = mid - 1; }
        }
    }
    var ties = slots;
    for uses in slot_uses[params..] { if uses > cut { ties--; } }
    var offsets: u32[34] = [0; 34];
    local_ids.resize(count, 0);
    for i in 0..params { local_ids[i] = i as u32; }
    for i in params..count {
        let uses = slot_uses[i];
        if uses == 0 { continue; }
        let ty = types_[i];
        if ty < 0x6f || ty > 0x7f { return false; }
        var bucket = (ty - 0x6f) as u32;
        if uses < cut || (uses == cut && ties == 0) { bucket += 17; }
        else if uses == cut { ties--; }
        local_ids[i] = bucket;
        offsets[bucket]++;
    }
    var next = f.parameter_words;
    for i in 0..34 {
        let n = offsets[i];
        offsets[i] = next;
        next += n;
    }
    local_types.resize(live, 0);
    var delta: i64 = 0;
    var any_remapped = false;
    var width_changed = false;
    for i in params..count {
        if slot_uses[i] == 0 { continue; }
        let bucket = local_ids[i];
        let index = offsets[bucket];
        offsets[bucket]++;
        local_types[index - params] = types_[i];
        local_ids[i] = index;
    }
    for i in params..count {
        let uses = local_uses[i];
        if uses == 0 { continue; }
        let index = local_ids[local_slots[i]];
        local_ids[i] = index;
        if index != (i as u32) {
            any_remapped = true;
            let diff = wasm::ulebLen(index) - wasm::ulebLen(i as u64);
            if diff != 0 {
                width_changed = true;
                delta += (uses as i64) * diff;
            }
        }
    }
    if delta + localDeclBytes(local_types[..]) > localDeclBytes(types_[params..]) { return false; }
    if !any_remapped { return true; }
    var copies_itself = false;
    for si in 0..local_sites.len {
        if isSelfCopy(code, si) { copies_itself = true; break; }
    }
    if zeroed_locals.len == 0 && !copies_itself && !width_changed && !non_minimal {
        for si in 0..local_sites.len {
            let old = local_site_olds[si];
            let index = local_ids[old];
            if index == old { continue; }
            var p = local_sites[si];
            if index < 128 {
                code[p] = index as u8;
            } else {
                var v = index;
                while v >= 128 {
                    code[p] = ((v & 127) | 128) as u8;
                    v >>= 7;
                    p += 1;
                }
                code[p] = v as u8;
            }
        }
        return true;
    }

    // Stage before publishing. Individual operands can grow even when
    // the whole body shrinks. Offset deltas therefore have a sign.
    local_code.clear();
    var read = f.code_base;
    var changes: i64 = 0;
    var zeroed: i64 = 0;
    var si: i64 = -1;
    while si < local_sites.len {
        si++;
        let site = if si == local_sites.len { code.len } else { local_sites[si] };
        while zeroed < zeroed_locals.len && zeroed_locals[zeroed].at < site {
            let zero = zeroed_locals[zeroed];
            zeroed++;
            local_code.append(code[read..zero.at]);
            zeroLocal(types_[zero.local], local_ids[zero.local]);
            read = zero.at;
            addShift(changes, read, read - f.code_base - local_code.len);
        }
        if si == local_sites.len { break; }
        if isSelfCopy(code, si) {
            local_code.append(code[read..site - 1]);
            si++;
            read = local_sites[si];
            let _, valid = wasm::codeU32(code, read);
            if !valid { return false; }
            addShift(changes, read, read - f.code_base - local_code.len);
            continue;
        }
        let old = local_site_olds[si];
        let index = local_ids[old];
        if index == old { continue; }
        var end = site;
        if !non_minimal {
            end += wasm::ulebLen(old);
        } else {
            let _, valid = wasm::codeU32(code, end);
            if !valid { return false; }
        }
        local_code.append(code[read..site]);
        wasm::uleb(local_code, index);
        read = end;
        if end - site == wasm::ulebLen(index) { continue; }
        addShift(changes, end, end - f.code_base - local_code.len);
    }
    if read != f.code_base {
        local_code.append(code[read..]);
        g.s.code.resize(f.code_base);
        g.s.code.append(local_code[..]);
    }
    if changes != 0 {
        reloc::compactPending(f.sites_base, fwd_ends[..changes], fwd_removed[..changes]);
        if g.s.parallel_readonly {
            emit::compactParallelPatches(fwd_ends[..changes], fwd_removed[..changes]);
        }
    }
    return true;
}

// What a body that releases its storage at the end does before it opens any.
fn recordMarks(g: Generator&, out: u8[>..<]&, owner_mark: u32, stack_mark: u32, saved_esc: u32) {
    markInto(g, out, owner_mark, stack_mark);
    let esc_global = g.runtime_().escape_min_slot;
    out.push(OP_global_get);
    wasm::uleb(out, esc_global);
    out.push(OP_local_set);
    wasm::uleb(out, saved_esc);
    out.push(OP_i32_const);
    wasm::sleb(out, -1);
    out.push(OP_global_set);
    wasm::uleb(out, esc_global);
}

// Encodes the body: local declarations (in runs of one type), the marks a
// releasing body records on entry, then code.
fn finishWith(g: Generator&, function: u32, f: const Fn&, release: bool, owner_mark: u32, stack_mark: u32, saved_esc: u32) {
    let pre_scanned, pre_non_minimal = forwardSingleUseLocals(g, f, (localCount(g, f) as i64) > (f.parameter_words as i64));
    let mark = finish_body_scratch.len;
    let first = f.locals_base + f.parameter_words;
    // A tail backedge can release scratch even when the final result escapes
    // and the epilogue keeps its storage. Pin the mark locals in either case.
    let backedge = f.self_tco_loop != 0xffffffff && g.s.labels[f.physical_labels_base].has_release;
    let compact = compactLocals(g, f, release || backedge, owner_mark, stack_mark, saved_esc, pre_scanned, pre_non_minimal);
    let locs = if compact { local_types[..] } else { g.s.locals[first..] };
    let count = locs.len;
    var runs: u64 = 0;
    var at: i64 = 0;
    while at < count {
        let ty = locs[at];
        var end = at + 1;
        while end < count && locs[end] == ty { end += 1; }
        at = end;
        runs += 1;
    }
    wasm::uleb(finish_body_scratch, runs);
    at = 0;
    while at < count {
        let ty = locs[at];
        var end = at + 1;
        while end < count && locs[end] == ty { end += 1; }
        wasm::uleb(finish_body_scratch, (end - at) as! u64);
        finish_body_scratch.push(ty);
        at = end;
    }
    if release {
        recordMarks(g, finish_body_scratch, if compact { local_ids[owner_mark] } else { owner_mark },
            if compact { local_ids[stack_mark] } else { stack_mark }, if compact { local_ids[saved_esc] } else { saved_esc });
    } else if backedge {
        // No epilogue to merge a saved escape minimum. Keep the caller's
        // minimum live and conservatively honor it at each backedge.
        markInto(g, finish_body_scratch, if compact { local_ids[owner_mark] } else { owner_mark },
            if compact { local_ids[stack_mark] } else { stack_mark });
    }
    if g.s.parallel_readonly {
        let header_len = finish_body_scratch.len - mark;
        emit::setParallelBody(finish_body_scratch[mark..], g.s.code[f.code_base..g.s.code.len], f.code_base);
        reloc::finishBody(f.sites_base, header_len - f.code_base, 0, 0);
        finish_body_scratch.resize(mark);
        return;
    }
    let body_start = g.module.text.len;
    g.module.text.append(finish_body_scratch[mark..]);
    let header_len = g.module.text.len - body_start;
    reloc::finishBody(f.sites_base, header_len - f.code_base, (function - g.module.imports.len) as u32, body_start);
    g.module.text.append(g.s.code[f.code_base..g.s.code.len]);
    g.module.functions[function - g.module.imports.len].body = wasm::Range { start: body_start, len: g.module.text.len - body_start };
    finish_body_scratch.resize(mark);
}

// ----- ABI ---------------------------------------------------------------

// ABI 8 value kinds (runtime_ir.Scalar + extended tags 14..40), and callback import names.
enum Abi { unit, u32_, bool_, f32_, array_u32, array_f32, u8_, i32_, u64_, i64_, f64_, array_u8, array_i32, array_u64, array_i64, array_f64, view_u32, view_f32, view_u8, view_i32, view_u64, view_i64, view_f64, i8_, u16_, i16_, array_i8, array_u16, array_i16, view_i8, view_u16, view_i16 }
fn abiCode(kind: Abi) -> u8 {
    match kind {
        unit => { return 0; },
        u32_ => { return 1; },
        bool_ => { return 2; },
        f32_ => { return 3; },
        array_u32 => { return 5; },
        array_f32 => { return 6; },
        u8_ => { return 14; },
        i32_ => { return 15; },
        u64_ => { return 16; },
        i64_ => { return 17; },
        f64_ => { return 18; },
        array_u8 => { return 19; },
        array_i32 => { return 20; },
        array_u64 => { return 21; },
        array_i64 => { return 22; },
        array_f64 => { return 23; },
        view_u32 => { return 24; },
        view_f32 => { return 25; },
        view_u8 => { return 26; },
        view_i32 => { return 27; },
        view_u64 => { return 28; },
        view_i64 => { return 29; },
        view_f64 => { return 30; },
        i8_ => { return 32; },
        u16_ => { return 33; },
        i16_ => { return 34; },
        array_i8 => { return 35; },
        array_u16 => { return 36; },
        array_i16 => { return 37; },
        view_i8 => { return 38; },
        view_u16 => { return 39; },
        view_i16 => { return 40; },
    }
}
fn abiName(kind: Abi) -> Chars {
    match kind {
        unit => { return "unit"; },
        u32_ => { return "u32"; },
        bool_ => { return "bool"; },
        f32_ => { return "f32"; },
        array_u32 => { return "array_u32"; },
        array_f32 => { return "array_f32"; },
        u8_ => { return "u8"; },
        i32_ => { return "i32"; },
        u64_ => { return "u64"; },
        i64_ => { return "i64"; },
        f64_ => { return "f64"; },
        array_u8 => { return "array_u8"; },
        array_i32 => { return "array_i32"; },
        array_u64 => { return "array_u64"; },
        array_i64 => { return "array_i64"; },
        array_f64 => { return "array_f64"; },
        view_u32 => { return "view_u32"; },
        view_f32 => { return "view_f32"; },
        view_u8 => { return "view_u8"; },
        view_i32 => { return "view_i32"; },
        view_u64 => { return "view_u64"; },
        view_i64 => { return "view_i64"; },
        view_f64 => { return "view_f64"; },
        i8_ => { return "i8"; },
        u16_ => { return "u16"; },
        i16_ => { return "i16"; },
        array_i8 => { return "array_i8"; },
        array_u16 => { return "array_u16"; },
        array_i16 => { return "array_i16"; },
        view_i8 => { return "view_i8"; },
        view_u16 => { return "view_u16"; },
        view_i16 => { return "view_i16"; },
    }
}
fn abiKind(g: const Generator&, ty: Ty) -> Abi, bool {
    let n = g.types.node(g.types.carrier(ty));
    match n.tag {
        unit => { return Abi.unit, true; },
        u32_ => { return Abi.u32_, true; },
        boolean => { return Abi.bool_, true; },
        f32_ => { return Abi.f32_, true; },
        u8_ => { return Abi.u8_, true; },
        i8_ => { return Abi.i8_, true; },
        u16_ => { return Abi.u16_, true; },
        i16_ => { return Abi.i16_, true; },
        i32_ => { return Abi.i32_, true; },
        u64_ => { return Abi.u64_, true; },
        i64_ => { return Abi.i64_, true; },
        f64_ => { return Abi.f64_, true; },
        array => {
            let element = g.types.node(n.a).tag;
            match element {
                u32_ => { return Abi.array_u32, true; },
                f32_ => { return Abi.array_f32, true; },
                u8_ => { return Abi.array_u8, true; },
                i8_ => { return Abi.array_i8, true; },
                u16_ => { return Abi.array_u16, true; },
                i16_ => { return Abi.array_i16, true; },
                i32_ => { return Abi.array_i32, true; },
                u64_ => { return Abi.array_u64, true; },
                i64_ => { return Abi.array_i64, true; },
                f64_ => { return Abi.array_f64, true; },
                _ => { return Abi.unit, false; },
            }
        },
        view => {
            let element = g.types.node(n.a).tag;
            match element {
                u32_ => { return Abi.view_u32, true; },
                f32_ => { return Abi.view_f32, true; },
                u8_ => { return Abi.view_u8, true; },
                i8_ => { return Abi.view_i8, true; },
                u16_ => { return Abi.view_u16, true; },
                i16_ => { return Abi.view_i16, true; },
                i32_ => { return Abi.view_i32, true; },
                u64_ => { return Abi.view_u64, true; },
                i64_ => { return Abi.view_i64, true; },
                f64_ => { return Abi.view_f64, true; },
                _ => { return Abi.unit, false; },
            }
        },
        _ => { return Abi.unit, false; },
    }
}
fn abiMachine(kind: Abi) -> ValType {
    match kind {
        f32_ => { return VT_f32; },
        u64_, i64_ => { return VT_i64; },
        f64_ => { return VT_f64; },
        _ => { return VT_i32; },
    }
}
fn abiCallbackParamMachine(kind: Abi) -> ValType {
    if isView(kind) { return VT_i64; }
    return abiMachine(kind);
}
fn isArray(kind: Abi) -> bool {
    match kind {
        array_u32, array_f32, array_u8, array_i8, array_u16, array_i16, array_i32, array_u64, array_i64, array_f64 => { return true; },
        _ => { return false; },
    }
}
fn isView(kind: Abi) -> bool {
    match kind {
        view_u32, view_f32, view_u8, view_i8, view_u16, view_i16, view_i32, view_u64, view_i64, view_f64 => { return true; },
        _ => { return false; },
    }
}
fn isLow32Meta(kind: Abi) -> bool {
    if isView(kind) { return false; }
    match kind {
        u64_, i64_, f64_ => { return false; },
        _ => { return true; },
    }
}
// Matches a 2-tuple `(meta, view)` entry parameter: `meta` fits in low32 of i64
// (scalar or memory-0 packet ptr) and `view` is a read-only `&[T]` in memory 1.
fn hostPairAbi(g: const Generator&, ty: Ty) -> Abi, Abi, bool {
    let n = g.types.node(ty);
    if n.tag != wasmty::Tag.tuple { return Abi.unit, Abi.unit, false; }
    let items = g.types.tupleItems(ty);
    if items.len != 2 { return Abi.unit, Abi.unit, false; }
    let meta, has_meta = abiKind(g, items[0]);
    let view, has_view = abiKind(g, items[1]);
    if !has_meta || !has_view || !isLow32Meta(meta) || !isView(view) { return Abi.unit, Abi.unit, false; }
    return meta, view, true;
}
fn ensureHostRoExport(g: Generator&) {
    g.module.has_host_ro = true;
    if !wasm::singleShotEnabled() && !g.s.exported_host_ro {
        g.s.exported_host_ro = true;
        g.module.exportItem("squid:host_ro", wasm::EXPORT_memory, 1);
    }
}
fn makeHostRoViewVal(g: Generator&, f: Fn&, view_ty: Ty, len_loc: u32, start_param: u32 = 0xffffffff) -> Val {
    let slot_loc = constLocal(g, f, host_ro_view_slot);
    let gen_loc = constLocal(g, f, 1);
    var start_loc: u32 = start_param;
    if start_param == 0xffffffff {
        start_loc = constLocal(g, f, 0);
        recordConstU32(f, start_loc, 0);
    }
    recordViewMem(f, slot_loc, 1);
    let start = g.s.words.len as u32;
    g.s.words.push(slot_loc);
    g.s.words.push(gen_loc);
    g.s.words.push(start_loc);
    g.s.words.push(len_loc);
    return Val { view_ty, start, 4 };
}

// A Foreign host callback parameter: its argument and result kinds.
fn callbackAbi(g: const Generator&, ty: Ty) -> Abi, Abi, bool {
    let n = g.types.node(ty);
    if n.tag != wasmty::Tag.function { return Abi.unit, Abi.unit, false; }
    let first, has_first = abiKind(g, n.a);
    if !has_first { return Abi.unit, Abi.unit, false; }
    let second, has_second = abiKind(g, n.b);
    if !has_second { return Abi.unit, Abi.unit, false; }
    return first, second, true;
}
// Declares the host import for a callback shape; imports precede functions.
fn hostImport(g: Generator&, first: Abi, second: Abi) -> u32 {
    let key = emit::key64(abiCode(first), abiCode(second));
    let found, present = g.s.host_imports.get(key);
    if present { return found; }
    var name: u8[>..<] = [];
    name.append("call_");
    name.append(abiName(first));
    name.append("_");
    name.append(abiName(second));
    if isArray(second) { g.s.rt_has_answers = true; }
    let signature = g.module.signature([VT_externref, abiCallbackParamMachine(first)], [abiMachine(second)]);
    let import_id = g.module.importFunction("squid:host/1", name[..], signature);
    let stored = g.s.host_imports.put(key, import_id);
    return import_id;
}

// ----- exports -----------------------------------------------------------

// Zero allows one staging attempt inside the active export. Other named calls
// may share the same compiled body but start with staging disabled.
let response_inactive: u32 = 0xffffffff;

fn enableResponseStaging(g: Generator&, unit: u32) {
    g.runtime_();
    let packet = g.module.addGlobal(VT_i32, true, response_inactive);
    let cap = g.module.addGlobal(VT_i32, true, 0);
    g.s.rt.response_unit = unit;
    g.s.rt.response_packet = packet;
    g.s.rt.response_bank_cap = cap;
    let allocator = g.module.addFunction(g.module.signature([VT_i32], [VT_i32]));
    g.s.rt.response_allocate = allocator;
    var f = newFn(g, unit, 0);
    let bytes = local32(g, f);
    f.parameter_words = 1;
    let base = local32(g, f);
    emitResponseAllocation(g, f, bytes, base);
    lget(g, base);
    op(g, OP_end);
    finish(g, allocator, f);
    wasm::setName(g.module, allocator, "runtime.allocate_response");
}

// Find a pre-sized flat array created once by the outer function. The
// packet and the owner share backing only for this invocation. The wrapper
// still checks backing identity before publishing, so alternate returns or
// a grow that moves the array fall back to the ordinary copy.
fn responseAllocationSite(m: const Module&, body: const core::Body&) -> u32 {
    if !body.exported || !body.is_function { return 0; }
    let signature = m.types.node(m.binding(body.binding).ty);
    if signature.tag != types::Tag.function { return 0; }
    let result = m.types.node(signature.b);
    if result.tag != types::Tag.array || result.a < types::u32_type ||
        result.a >= types::never { return 0; }
    let scope = scratchBody(m, body.root);
    if scope == 0 { return 0; }
    for statement in m.children(scope) {
        let bound = m.node(statement);
        if bound.tag != core::Tag.bind || bound.c >= 2 { continue; }
        let initializer = m.node(bound.b);
        if initializer.tag == core::Tag.storage {
            let operation, error = ops::opFromCode(initializer.c);
            if error != err::Error.none || operation != ops::Op.with_capacity { continue; }
        } else if initializer.tag != core::Tag.array_op ||
            m.arrayOperation(bound.b) != collections::Op.fill { continue; }
        let array = m.types.node(m.typeOf(bound.b));
        if array.tag == types::Tag.array && array.a == result.a { return bound.b; }
    }
    return 0;
}

// Recovers temporaries, speculative fork state, and providers a trapped earlier call left behind.
// Rewinds fork journal BEFORE releasing owners so realloc sentinels free cleanly and pre-fork entries restore.
fn countInvocation(g: Generator&) {
    if !wasm::trustOwners() { return; }
    let rt = g.runtime_();
    gget(g, rt.invocations);
    i32Const(g, 1);
    op(g, OP_i32_add);
    gset(g, rt.invocations);
}
fn resetEntry(g: Generator&, f: Fn&) {
    let rt = g.runtime_();
    countInvocation(g);
    if rt.has_fork {
        i32Const(g, 0);
        callf(g, rt.undo_rewind);
        i32Const(g, 0);
        gset(g, rt.fork_depth);
        i32Const(g, 0);
        gset(g, rt.fork_owner_mark);
    }
    if rt.parallel {
        i32Const(g, 0);
        gset(g, rt.par_active);
        callf(g, rt.par_end);
    }
    i32Const(g, rt::first_slot);
    callf(g, rt.release);
    emitSeqReleaseCall(g);
    i32Const(g, 0);
    callf(g, rt.rewind_stack);
    i32Const(g, 0);
    gset(g, rt.effect_context);
    i32Const(g, 0xffffffff);
    gset(g, rt.escape_min_slot);
    discardResponse(g, f);
}
fn discardResponse(g: Generator&, f: Fn&) {
    let rt = g.runtime_();
    if rt.response_unit == 0 { return; }
    gget(g, rt.response_bank_cap);
    let pending = open(g, f, OP_if_);
    gget(g, rt.response_packet);
    gget(g, rt.response_bank_cap);
    callf(g, rt.free_transport);
    i32Const(g, 0);
    gset(g, rt.response_bank_cap);
    close(g, f);
    i32Const(g, response_inactive);
    gset(g, rt.response_packet);
}
fn releaseEntry(g: Generator&, rewind_stack: bool = true) {
    let rt = g.runtime_();
    countInvocation(g);
    i32Const(g, rt::first_slot);
    callf(g, rt.release);
    emitSeqReleaseCall(g);
    if rewind_stack {
        i32Const(g, 0);
        callf(g, rt.rewind_stack);
    }
}

// Called by the host after the final result has been copied, or after a trap.
fn emitInvocationFinish(g: Generator&, m: const Module&) {
    let function = g.module.addFunction(g.module.signature([], [VT_i32]));
    var f = newFn(g, m.unit, 0);
    let owner_top = g.runtime_().owner_top;
    let before = local(g, f, VT_i32);
    gget(g, owner_top);
    lset(g, before);
    resetEntry(g, f);
    for slot in 0..g.module.host_slots {
        i32Const(g, slot);
        op(g, wasm::OP_ref_null);
        op(g, VT_externref);
        opIndex(g, OP_table_set, 1);
    }
    lget(g, before);
    gget(g, owner_top);
    op(g, OP_i32_sub);
    i32Const(g, rt::entry_bytes);
    op(g, OP_i32_div_u);
    op(g, OP_end);
    finish(g, function, f);
    g.module.exportItem("squid:finish_invocation", wasm::EXPORT_function, function);
    g.module.custom("squid:invocation", [1]);
}

// An exported scalar constant: a global its init function sets from the
// constant's instance. Returns the init function; the caller writes the ABI.
fn emitConstantExport(g: Generator&, m: const Module&, body: const core::Body&, abi: u8[>..<]&) -> u32, Error {
    let ty, error = g.types.lower(m, m.binding(body.binding).ty, Env {});
    if error != Error.none { return 0, g.failCode(m, body.root, squid_check_diagnostic_code::Code.entry_type, "an exported binding needs a concrete type"); }
    let kind, supported = abiKind(g, ty);
    if !supported {
        g.failOpenCode(m, body.root, squid_check_diagnostic_code::Code.entry_type);
        g.put("exported constants of type ");
        g.put(wasmty::tagName(g.types.node(ty).tag));
        g.put(" are not supported");
        return 0, g.failClose();
    }
    if isArray(kind) || isView(kind) { return 0, g.failCode(m, body.root, squid_check_diagnostic_code::Code.entry_type, "exported constants must be scalars"); }
    let instance_id, error = g.named(BindingRef { unit: m.unit, binding: body.binding }, ty, m, body.root);
    if error != Error.none { return 0, error; }
    let machine = abiMachine(kind);
    let global = g.module.addGlobal(machine, true, 0);
    let function = g.module.addFunction(g.module.signature([], []));
    var f = newFn(g, m.unit, 0);
    resetEntry(g, f);
    callf(g, g.s.instances[instance_id].function);
    let value, error = pop(g, f, ty, body.root);
    if error != Error.none { return 0, error; }
    if ty == wasmty::unit { i32Const(g, 0); } else { push(g, value); }
    gset(g, global);
    releaseEntry(g);
    op(g, OP_end);
    finish(g, function, f);
    var export_name = body.export_name;
    if export_name.len == 0 { export_name = body.declaration_name; }
    let name = m.name(export_name);
    g.module.exportItem(name, wasm::EXPORT_global, global);
    wasm::name(abi, name);
    abi.push(abiCode(kind));
    return function, Error.none;
}

// Initializes every array constant the program reads, in declaration order,
// so their initializers run at instantiation rather than at a first read.
fn staticStringInits(g: Generator&, m: const Module&) -> u32 {
    let count = g.s.static_strings.len as u32;
    let desc = beginRodata(g, wasmty::u32_, 4, count * 2);
    for entry in g.s.static_strings[..] {
        appendRodataScalar(g, 4, entry.addr, 0);
        appendRodataScalar(g, 4, entry.byte_len, 0);
    }
    let function = g.module.addFunction(g.module.signature([], []));
    var f = newFn(g, m.unit, 0);
    let rt = g.runtime_();
    let ptr = constLocal(g, f, desc.addr);
    let end_ptr = constLocal(g, f, desc.addr + count * 8);
    let len_loc = local32(g, f);
    let loop_lbl = open(g, f, OP_loop);
    lget(g, ptr);
    loadI32(g, 0);
    lget(g, ptr);
    loadI32(g, 4);
    ltee(g, len_loc);
    lget(g, len_loc);
    i32Const(g, rt::state_static);
    op(g, OP_i32_or);
    callf(g, rt.open_persistent);
    op(g, OP_drop);
    op(g, OP_drop);
    lget(g, ptr);
    i32Const(g, 8);
    op(g, OP_i32_add);
    ltee(g, ptr);
    lget(g, end_ptr);
    op(g, OP_i32_lt_u);
    br(g, f, OP_br_if, loop_lbl);
    close(g, f);
    op(g, OP_end);
    finish(g, function, f);
    g.module.functions[function - g.module.imports.len].prepares = true;
    return function;
}

fn poolInits(g: Generator&, m: const Module&, pools: const u32[:]) -> u32, Error {
    let function = g.module.addFunction(g.module.signature([], []));
    var f = newFn(g, m.unit, 0);
    resetEntry(g, f);
    for pool_id in pools {
        callf(g, g.s.instances[pool_id].function);
        let words, error = g.types.layout(g.s.instances[pool_id].result);
        if error != Error.none { return 0, error; }
        for word in words { op(g, OP_drop); }
    }
    releaseEntry(g);
    op(g, OP_end);
    finish(g, function, f);
    g.module.functions[function - g.module.imports.len].prepares = true;
    return function, Error.none;
}

// The start function: computes every exported constant in order.
fn startFunction(g: Generator&, m: const Module&, inits: const u32[:]) -> u32 {
    let function = g.module.addFunction(g.module.signature([], []));
    var f = newFn(g, m.unit, 0);
    for init_function in inits { callf(g, init_function); }
    op(g, OP_end);
    finish(g, function, f);
    // The function that makes the array constants can end up in this one.
    g.module.functions[function - g.module.imports.len].prepares = true;
    return function;
}

fn isPreludeStringDirect(g: Generator&, ty: Ty) -> bool {
    let c = g.types.carrier(ty);
    if g.types.node(c).tag != wasmty::Tag.nominal { return false; }
    let nom_id = g.types.nominalIdentity(c);
    if !g.hasUnit(nom_id.unit) { return false; }
    let owner .= g.units[nom_id.unit - 1];
    let ordinal, err = g.types.nominalOrdinal(owner, nom_id);
    if err != Error.none { return false; }
    let nom = owner.nominal(ordinal);
    if !nom.is_opaque || nom.packed_width != 0 ||
        nom.variables.len != 0 || nom.parameters.len != 0 ||
        owner.name(nom.diagnostic_name) != "String" {
        return false;
    }
    if invariantOwner(g, c).unit != 0 { return false; }
    let ctors = owner.nominalConstructors(ordinal);
    if ctors.len != 1 { return false; }
    let p_id = owner.constructor(ctors[0]).payload;
    if p_id == 0 { return false; }
    let p_node = owner.types.node(p_id);
    return p_node.tag == types::Tag.array && owner.types.node(p_node.a).tag == types::Tag.unsigned8;
}

// An exported entry: resets temporaries, converts its one ABI argument, calls
// the instance, converts the result and releases temporaries.
fn emitExport(g: Generator&, m: const Module&, body: const core::Body&, abi: u8[>..<]&) -> Error {
    let ty, error = g.types.lower(m, m.binding(body.binding).ty, Env {});
    if error != Error.none { return g.failCode(m, body.root, squid_check_diagnostic_code::Code.entry_type, "an exported binding needs a concrete type"); }
    // An exported constant whose value is a function: its instance builds
    // the closure, which the export then applies.
    let via_closure = !body.is_function;
    let arrow = g.types.node(ty);
    if via_closure && arrow.tag != wasmty::Tag.function { return g.fail(m, body.root, "exported constant of a non-function type"); }
    var probe_param = arrow.a;
    let probe_meta, probe_view, is_host_pair = hostPairAbi(g, probe_param);
    let probe_kind, probe_ok = abiKind(g, probe_param);
    let is_single_host_view = !is_host_pair && probe_ok && isView(probe_kind);
    var entry_spec_id: u32 = 0;
    if !via_closure && (is_host_pair || is_single_host_view) {
        ensureHostRoExport(g);
        entry_spec_id = g.internCallSpec(emit::CallSpec { host_ro_mask: 1 });
    } else if !via_closure {
        let _, callback_result, has_callback = callbackAbi(g, probe_param);
        if has_callback && isView(callback_result) {
            var spec = emit::CallSpec { len: 1 };
            spec.slots[0] = emit::ClosureSpecSlot {
                kind: known_closure_host_view, full_ty: probe_param,
            };
            entry_spec_id = g.internCallSpec(spec);
        }
    }
    let instance_id, error = g.namedWithSpec(BindingRef { unit: m.unit, binding: body.binding }, ty, entry_spec_id, false, m, body.root, 0);
    if error != Error.none { return error; }
    let instance_function = g.s.instances[instance_id].function;
    let instance_result = g.s.instances[instance_id].result;
    var parameter = arrow.a;
    if !via_closure { parameter = g.s.tys[g.s.instances[instance_id].parameters.start]; }
    // The declared result: a body that always diverges has result never.
    var result_ty = instance_result;
    if via_closure || instance_result == wasmty::never { result_ty = arrow.b; }
    let first, second, has_callback = callbackAbi(g, parameter);
    let pair_meta, pair_view, has_host_pair = hostPairAbi(g, parameter);
    var parameter_abi = Abi.unit;
    if !has_callback && !has_host_pair {
        let kind, supported = abiKind(g, parameter);
        if !supported {
            g.failOpenCode(m, body.root, squid_check_diagnostic_code::Code.entry_type);
            g.put("io entry parameters of type ");
            g.put(wasmty::tagName(g.types.node(parameter).tag));
            g.put(" are not supported");
            return g.failClose();
        }
        parameter_abi = kind;
    }
    if isView(parameter_abi) || has_host_pair || (has_callback && isView(second)) {
        ensureHostRoExport(g);
    }
    var result_abi, supported = abiKind(g, result_ty);
    if !supported && isPreludeStringDirect(g, result_ty) {
        result_abi = Abi.array_u8;
        supported = true;
    }
    if !supported || isView(result_abi) {
        g.failOpenCode(m, body.root, squid_check_diagnostic_code::Code.entry_type);
        if isView(result_abi) {
            g.put("io entry results cannot return borrowed views (&[T])");
        } else {
            g.put("io entry results of type ");
            g.put(wasmty::tagName(g.types.node(result_ty).tag));
            g.put(" are not supported");
        }
        return g.failClose();
    }
    let single_shot = wasm::singleShotEnabled();
    let single_shot_view = single_shot && !has_callback && !has_host_pair && isView(parameter_abi);
    var machine = abiMachine(parameter_abi);
    if has_callback { machine = VT_externref; }
    else if has_host_pair { machine = VT_i64; }
    var signature: u32 = 0;
    if single_shot_view {
        signature = g.module.signature([VT_i32, VT_i32], [abiMachine(result_abi)]);
    } else {
        signature = g.module.signature([machine], [abiMachine(result_abi)]);
    }
    let function = g.module.addFunction(signature);
    var f = newFn(g, m.unit, 0);
    if single_shot_view {
        let _start_param = local(g, f, VT_i32);
        let _len_param = local(g, f, VT_i32);
        f.parameter_words = 2;
    } else {
        let entry_parameter = local(g, f, machine);
        f.parameter_words = 1;
    }
    // The host requires the storage exports when packets or view callbacks cross.
    let packets = isArray(parameter_abi) || isArray(result_abi) ||
        (has_host_pair && isArray(pair_meta)) ||
        (has_callback && (isArray(first) || isArray(second) || isView(first)));
    if !single_shot { resetEntry(g, f); }
    let try_response = !single_shot && g.s.rt.response_unit == m.unit && responseAllocationSite(m, body) != 0;
    if try_response {
        i32Const(g, 0);
        gset(g, g.s.rt.response_packet);
    }
    var argument = unitVal();
    var reuse_packet_loc: u32 = 0xffffffff;
    if has_callback {
        let slot = g.module.host_slots;
        g.module.host_slots += 1;
        i32Const(g, slot);
        lget(g, 0);
        opIndex(g, OP_table_set, 1);
        let made, error = hostClosure(g, f, parameter, first, second, slot);
        if error != Error.none { return error; }
        argument = made;
    } else if has_host_pair {
        let items = g.types.tupleItems(parameter);
        let low = local32(g, f);
        lget(g, 0);
        op(g, OP_i32_wrap_i64);
        lset(g, low);
        var meta_val = unitVal();
        if isArray(pair_meta) {
            let made, merr = fromPacket(g, f, items[0], low, true);
            if merr != Error.none { return merr; }
            meta_val = made;
            if isArray(result_abi) && pair_meta == result_abi { reuse_packet_loc = low; }
        } else if pair_meta == Abi.f32_ {
            let fv = local(g, f, VT_f32);
            lget(g, low);
            op(g, OP_f32_reinterpret_i32);
            lset(g, fv);
            meta_val = valOf1(g, items[0], fv);
        } else if pair_meta != Abi.unit {
            if pair_meta == Abi.u8_ || pair_meta == Abi.i8_ || pair_meta == Abi.u16_ || pair_meta == Abi.i16_ {
                lget(g, low);
                normalizeNarrow(g, tagOf(g, items[0]));
                lset(g, low);
            }
            meta_val = valOf1(g, items[0], low);
        }
        let vlen = local32(g, f);
        lget(g, 0);
        i64Const(g, 32);
        op(g, OP_i64_shr_u);
        op(g, OP_i32_wrap_i64);
        lset(g, vlen);
        let view_val = makeHostRoViewVal(g, f, items[1], vlen);
        let parts = g.reserveVals(2);
        g.s.vals[parts.start] = meta_val;
        g.s.vals[parts.start + 1] = view_val;
        let product, perr = packProduct(g, f, body.root, parameter, parts);
        if perr != Error.none { return perr; }
        argument = product;
    } else if isView(parameter_abi) {
        if single_shot_view {
            argument = makeHostRoViewVal(g, f, parameter, 1, 0);
        } else {
            argument = makeHostRoViewVal(g, f, parameter, 0);
        }
    } else if isArray(parameter_abi) {
        let made, error = fromPacket(g, f, parameter, 0, true);
        if error != Error.none { return error; }
        argument = made;
    } else if parameter != wasmty::unit {
        let pcar = g.types.carrier(parameter);
        if pcar == wasmty::u8_ || pcar == wasmty::i8_ || pcar == wasmty::u16_ || pcar == wasmty::i16_ {
            lget(g, 0);
            normalizeNarrow(g, tagOf(g, pcar));
            lset(g, 0);
        }
        argument = valOf1(g, parameter, 0);
    }
    var result = neverVal();
    if via_closure {
        callf(g, instance_function);
        let closure, error = pop(g, f, ty, body.root);
        if error != Error.none { return error; }
        let applied, error = applyClosure(g, f, closure, argument, body.root);
        if error != Error.none { return error; }
        result = applied;
    } else {
        push(g, argument);
        callf(g, instance_function);
        let returned, error = pop(g, f, instance_result, body.root);
        if error != Error.none { return error; }
        result = returned;
    }
    if result.ty == wasmty::never || (result.ty != result_ty && g.types.node(result.ty).tag == wasmty::Tag.never) {
        // The body always diverges: the export traps with it.
        op(g, OP_unreachable_);
        op(g, OP_end);
        finish(g, function, f);
        exportEntry(g, m, body, abi, function, has_callback, first, second, has_host_pair, pair_meta, pair_view, parameter_abi, result_abi, packets);
        return Error.none;
    }
    if isArray(result_abi) {
        var packet_val = result;
        if isPreludeStringDirect(g, packet_val.ty) {
            let u8_arr, aerr = g.types.intern(wasmty::Tag.array, [wasmty::u8_]);
            if aerr != Error.none { return aerr; }
            packet_val.ty = u8_arr;
        }
        var stack_packet: u32 = 0;
        if try_response { stack_packet = local32(g, f); }
        let packet, error = toPacket(g, f, packet_val, body.root, try_response, stack_packet, reuse_packet_loc);
        if error != Error.none { return error; }
        if !single_shot {
            if try_response {
                discardResponse(g, f);
                releaseEntry(g, false);
                lget(g, stack_packet);
                op(g, OP_i32_eqz);
                let rewind = open(g, f, OP_if_);
                i32Const(g, 0);
                callf(g, g.s.rt.rewind_stack);
                close(g, f);
            } else {
                releaseEntry(g);
            }
        }
        lget(g, packet);
    } else {
        if !single_shot { releaseEntry(g); }
        if result_ty == wasmty::unit { i32Const(g, 0); } else { push(g, result); }
    }
    op(g, OP_end);
    finish(g, function, f);
    exportEntry(g, m, body, abi, function, has_callback, first, second, has_host_pair, pair_meta, pair_view, parameter_abi, result_abi, packets);
    return Error.none;
}
// Exports `function` under the body's name and writes its ABI entry.
fn exportEntry(g: Generator&, m: const Module&, body: const core::Body&, abi: u8[>..<]&, function: u32, has_callback: bool, first: Abi, second: Abi, has_host_pair: bool, pair_meta: Abi, pair_view: Abi, parameter_abi: Abi, result_abi: Abi, packets: bool) {
    var export_name = body.export_name;
    if export_name.len == 0 { export_name = body.declaration_name; }
    let name = m.name(export_name);
    g.module.exportItem(name, wasm::EXPORT_function, function);
    wasm::name(abi, name);
    if has_callback {
        abi.push(4);
        abi.push(abiCode(first));
        abi.push(abiCode(second));
    } else if has_host_pair {
        abi.push(31);
        abi.push(abiCode(pair_meta));
        abi.push(abiCode(pair_view));
    } else { abi.push(abiCode(parameter_abi)); }
    abi.push(abiCode(result_abi));
    if packets && !g.s.exported_storage && !wasm::singleShotEnabled() {
        let allocate_function = g.runtime_().allocate;
        let reset = g.runtime_().reset;
        g.s.exported_storage = true;
        g.module.exportItem("squid:memory", wasm::EXPORT_memory, 0);
        g.module.exportItem("squid:allocate", wasm::EXPORT_function, allocate_function);
        g.module.exportItem("squid:reset", wasm::EXPORT_function, reset);
    }
}
