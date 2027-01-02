// Records, updates, products, constructors and projections of the direct
// backend's function emitter (data and record emission).
namespace squid_direct_function;
namespace core = squid_check_core;
namespace ops = squid_check_storage_ops;
namespace types = squid_check_types;
namespace wasmty = squid_direct_types;
namespace emit = squid_direct_emit;
namespace iface = squid_reuse_principal_interface;
namespace intmap = squid_support_intmap;
namespace wasm = squid_direct_writer;
import .function;
import check.uniqueness;
namespace uniq = squid_check_uniqueness;

// `@type.result "member" value`: dispatch on the expected result type.
recursive fn resultAssociated(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    let value, error = expr(g, f, n.a);
    if error != Error.none { return value, error; }
    let result, error = typeOf(g, f, id);
    if error != Error.none { return neverVal(), error; }
    let identity, has_identity = g.receiverIdentity(result);
    if !has_identity {
        g.failOpen(m, id);
        g.put("result member on a ");
        g.put(wasmty::tagName(tagOf(g, result)));
        return neverVal(), g.failClose();
    }
    let target, has_target = g.dispatchTarget(m, identity, n.b, types::Operator.none);
    if !has_target { return neverVal(), g.fail(m, id, "no result member for this type"); }
    if m.freshResult(n.borrow) && targetLends(g, target, [value.ty, wasmty::never], result) { return neverVal(), g.failCode(m, id, squid_check_diagnostic_code::Code.own_argument, ""); }
    let arguments = g.saveVals([value]);
    let callee, error = g.types.function(value.ty, result);
    if error != Error.none { return neverVal(), error; }
    return callTarget(g, f, target, arguments, callee, result, id);
}

fn canReuseBoxedRoot(g: Generator&, f: Fn&, m: const Module&, info_root: u32, root_binding: u32) -> bool {
    if root_binding == 0 || !isUniqueBoxed(g, f, root_binding) || bindingCaptured(g, f, root_binding) {
        return false;
    }
    let ucnt = uses(g, f, root_binding);
    if ucnt == 1 { return true; }
    if ucnt > 1 && ucnt <= 512 {
        let base = ensureLocalRefs(g, m);
        var ref_count: u32 = 0;
        var cur = g.s.local_refs_head[(base as i64) + (root_binding as i64)];
        while cur != 0 {
            let rnode = g.s.local_refs_node[(cur - 1) as i64];
            cur = g.s.local_refs_next[(cur - 1) as i64];
            ref_count += 1;
            if rnode != info_root {
                if isDeadOrExclRef(g, f, m, rnode) { continue; }
                let sval, ok = intmap::get(g.s.map_pool, f.unique_boxed_safe_refs, rnode);
                if !ok || sval != 1 { return false; }
            }
        }
        if ucnt <= ref_count + exclMergeUses(f, root_binding) { return true; }
        return exitingArmHasNoOtherNonRefUse(g, f, m, root_binding);
    }
    return false;
}
fn canDeferredReuseBoxed(g: Generator&, f: Fn&, m: const Module&, id: u32, value: Val, at: i64) -> bool {
    if at != 0 || value.len != 1 { return false; }
    let info = m.updateInfo(id);
    let root_binding = localRef(m, info.root);
    if !canReuseBoxedRoot(g, f, m, info.root, root_binding) { return false; }
    let rb_val, rb_ok = bindGet(g, f, root_binding);
    return rb_ok && rb_val.len == 1 && rb_val.ty == value.ty && w(g, rb_val, 0) == w(g, value, 0);
}

enum OwnerLocationMode { flat_handles, flat_plain_handles, flat_arrays, slot_handles, slot_plain_handles, array_words }

struct BoundedOwnerLocations {
    items: u32[:],
    len: i64,
}

fn addOwnerLocation(out: BoundedOwnerLocations&, loc: u32) -> bool {
    if out.len >= out.items.len { return false; }
    out.items[out.len] = loc;
    out.len += 1;
    return true;
}

fn addOwnerLocation(out: u32[>..<]&, loc: u32) -> bool {
    out.push(loc);
    return true;
}

fn ownerWordWidth(g: Generator&, ty: Ty) -> u32, Error {
    let layout, err = g.types.layout(ty);
    if err != Error.none { return 0, err; }
    return layout.len as u32, Error.none;
}

// Walk one value layout in field order. Byte offsets address boxed values,
// word offsets address the persistent layout, and slots name Wasm locals.
recursive fn collectOwnerLocations<O>(
    g: Generator&, ty: Ty, loc: u32, out: O&, mode: OwnerLocationMode,
) -> bool, Error {
    let holds, err = g.contentsHoldMemory(ty);
    if err != Error.none { return false, err; }
    if !holds { return true, Error.none; }

    let flat = mode == OwnerLocationMode.flat_handles || mode == OwnerLocationMode.flat_plain_handles ||
        mode == OwnerLocationMode.flat_arrays;
    let blocked, layout_err = if flat { g.types.isRecursive(ty) } else { g.types.boxed(ty) };
    if layout_err != Error.none { return false, layout_err; }
    if blocked { return false, Error.none; }

    let node = g.types.node(ty);
    match node.tag {
        array, packed, seq, view, ref, link => {
            if (mode == OwnerLocationMode.flat_arrays || mode == OwnerLocationMode.array_words) &&
                node.tag != wasmty::Tag.array { return false, Error.none; }
            if mode != OwnerLocationMode.flat_handles && mode != OwnerLocationMode.slot_handles {
                let elem_holds, elem_err = g.contentsHoldMemory(node.a);
                if elem_err != Error.none { return false, elem_err; }
                if elem_holds { return false, Error.none; }
            }
            let answer = if flat || mode == OwnerLocationMode.array_words { loc } else { g.s.words[loc] };
            return addOwnerLocation(out, answer), Error.none;
        },
        tuple, record => {
            let tuple_layout = node.tag == wasmty::Tag.tuple;
            var word = loc;
            for index in 0..(node.b as i64) {
                let child = if tuple_layout { g.types.words[node.a + index] } else { g.types.recordField(ty, index).ty };
                if flat {
                    let offset, offset_err = if tuple_layout { g.types.tupleItemByteOffset(ty, index) }
                        else { g.types.recordFieldByteOffset(ty, index) };
                    if offset_err != Error.none { return false, offset_err; }
                    let ok, child_err = collectOwnerLocations(g, child, loc + offset, out, mode);
                    if !ok || child_err != Error.none { return ok, child_err; }
                } else {
                    // Persistence discovers unsupported children before asking for their widths.
                    var width: u32 = 0;
                    if mode != OwnerLocationMode.array_words {
                        let count, width_err = ownerWordWidth(g, child);
                        if width_err != Error.none { return false, width_err; }
                        width = count;
                    }
                    let ok, child_err = collectOwnerLocations(g, child, word, out, mode);
                    if !ok || child_err != Error.none { return ok, child_err; }
                    if mode == OwnerLocationMode.array_words {
                        let count, width_err = ownerWordWidth(g, child);
                        if width_err != Error.none { return false, width_err; }
                        width = count;
                    }
                    word += width;
                }
            }
            return true, Error.none;
        },
        nominal => {
            let cases, variant_err = g.types.variants(ty);
            if variant_err != Error.none { return false, variant_err; }
            if cases.len != 1 { return false, Error.none; }
            return collectOwnerLocations(g, g.types.variant_payloads[cases.payloads], loc, out, mode);
        },
        _ => { return false, Error.none; },
    }
}

// Adds the words of `ty` from `word` on where the handle of an array begins that is there in every value.
recursive fn addArrayWords(g: Generator&, ty: Ty, word: u32, arrays: u64&, fixed_arrays: u64&) -> Error {
    let holds, error = g.contentsHoldMemory(ty);
    if error != Error.none || !holds { return error; }
    let boxed, boxed_error = g.types.boxed(ty);
    if boxed_error != Error.none || boxed { return boxed_error; }
    let node = g.types.node(ty);
    if node.tag == wasmty::Tag.array {
        if word < 64 {
            arrays |= (1 as u64) << word;
            if (node.b & 3) != 0 { fixed_arrays |= (1 as u64) << word; }
        }
    } else if node.tag == wasmty::Tag.tuple || node.tag == wasmty::Tag.record {
        var place = word;
        for index in 0..(node.b as i64) {
            let child = if node.tag == wasmty::Tag.tuple { g.types.words[node.a + index] } else { g.types.recordField(ty, index).ty };
            let added = addArrayWords(g, child, place, arrays, fixed_arrays);
            if added != Error.none { return added; }
            let width, width_error = ownerWordWidth(g, child);
            if width_error != Error.none { return width_error; }
            place += width;
        }
    } else if node.tag == wasmty::Tag.nominal {
        let cases, variant_error = g.types.variants(ty);
        if variant_error != Error.none { return variant_error; }
        if cases.len == 1 { return addArrayWords(g, g.types.variant_payloads[cases.payloads], word, arrays, fixed_arrays); }
    }
    return Error.none;
}
// Notes that a parameter is an address. Those after the first 254 stay unknown.
fn addAddress(g: Generator&, param: u32, of: u8) {
    if param >= wasm::address_storage { return; }
    g.module.types.push(param as! u8);
    g.module.types.push(of);
}
// Notes for each function which of its parameters are arrays. `sure` lets the callers show that these exist.
fn findArrayParameters(g: Generator&) {
    for at in 0..g.s.instances.len {
        let instance = g.s.instances[at];
        if instance.key.kind != emit::InstanceKind.named || instance.closure || instance.function < g.module.imports.len { continue; }
        var arrays: u64 = 0;
        var fixed_arrays: u64 = 0;
        var word: u32 = 0;
        for index in 0..(instance.parameters.len as i64) {
            let ty = g.s.tys[instance.parameters.start + index];
            let error = addArrayWords(g, ty, word, arrays, fixed_arrays);
            let width, width_error = ownerWordWidth(g, ty);
            if error != Error.none || width_error != Error.none { arrays = 0; fixed_arrays = 0; break; }
            word += width;
        }
        let function = instance.function as i64 - g.module.imports.len;
        if word as i64 > g.module.signatures[g.module.functions[function].signature].params.len { continue; }
        g.module.functions[function].arrays = arrays;
        g.module.functions[function].fixed_arrays = fixed_arrays;
    }
    // A worker takes the parameters that its mode leaves as they are, and one or two words for each of the others.
    for at in 0..g.s.worker_specs.len {
        let spec = g.s.worker_specs[at];
        let parameters = g.s.instances[spec.scc_insts[0]].parameters;
        var arrays: u64 = 0;
        var fixed_arrays: u64 = 0;
        var word: u32 = 0;
        var words: u32[16] = [0; 16];
        var is_known = true;
        let addresses = g.module.types.len;
        for index in 0..(parameters.len as i64) {
            let ty = g.s.tys[parameters.start + index];
            let mode = spec.param_modes[index];
            let width, width_error = ownerWordWidth(g, ty);
            let error = if mode == 0 { addArrayWords(g, ty, word, arrays, fixed_arrays) } else { Error.none };
            if error != Error.none || width_error != Error.none { arrays = 0; fixed_arrays = 0; is_known = false; break; }
            words[index] = word;
            if mode == 1 || mode == 2 { addAddress(g, word, wasm::address_storage); }
            if mode == 3 { addAddress(g, word, wasm::address_entry); }
            word += if mode == 0 { width } else if mode == 3 { 1 } else if mode == 4 { width / 4 } else { 2 };
        }
        for leaf, index in spec.leaves[..spec.leaves_len] {
            let slot = words[leaf.param_idx] + leaf.word_off;
            if is_known && leaf.kind != 3 && slot < wasm::address_storage { addAddress(g, word + index as! u32, slot as! u8); }
        }
        let count = if is_known { g.module.types.len - addresses } else { 0 };
        let range = wasm::Range { start: addresses, len: count };
        for index in 0..(spec.scc_len as i64) {
            let function = spec.scc_fns[index] as i64 - g.module.imports.len;
            g.module.functions[function].arrays = arrays;
            g.module.functions[function].fixed_arrays = fixed_arrays;
            g.module.functions[function].addresses = range;
        }
    }
}

// Plain and persistent collectors never allocate a temporary buffer.
fn collectBoundedOwnerLocations(
    g: Generator&, ty: Ty, loc: u32, items: u32[:], len: i64&, mode: OwnerLocationMode,
) -> bool, Error {
    var out = BoundedOwnerLocations {items, len};
    let ok, err = collectOwnerLocations(g, ty, loc, out, mode);
    len = out.len;
    return ok, err;
}

// Records a write into the array at `dst_slot`, over what is at `address + offset`.
// An owner that is already there, as in `state[0].items := self.push item`, is
// no new one: what was stored into that owner was recorded with its own slot.
fn noteElementWrite(g: Generator&, f: Fn&, dst_slot: u32, address: u32, offset: u32, value: Val) -> Error {
    if value.ty == wasmty::never { return Error.none; }
    let holds, error = g.contentsHoldMemory(value.ty);
    if error != Error.none { return error; }
    if !holds { return Error.none; }
    let boxed, berr = g.types.boxed(value.ty);
    if berr != Error.none { return berr; }
    let rec, rerr = g.types.isRecursive(value.ty);
    if rerr != Error.none { return rerr; }
    if rec { return noteStoreToSlot(g, f, dst_slot, value); }
    var places: u32[16] = [0; 16];
    var place_count: i64 = 0;
    let found, ferr = collectBoundedOwnerLocations(g, value.ty, 0, places[..], place_count, OwnerLocationMode.flat_handles);
    if ferr != Error.none { return ferr; }
    if !found || place_count == 0 { return noteStoreToSlot(g, f, dst_slot, value); }
    var slots: u32[16] = [0; 16];
    var slot_count: i64 = 0;
    if !boxed {
        let ok, serr = collectBoundedOwnerLocations(g, value.ty, value.start, slots[..], slot_count, OwnerLocationMode.slot_handles);
        if serr != Error.none { return serr; }
        if !ok || slot_count != place_count { return noteStoreToSlot(g, f, dst_slot, value); }
    }
    for i in 0..place_count {
        lget(g, address);
        loadI32(g, offset + places[i]);
        if boxed {
            lget(g, w(g, value, 0));
            loadI32(g, places[i]);
        } else {
            lget(g, slots[i]);
        }
        op(g, OP_i32_ne);
        if i > 0 { op(g, OP_i32_or); }
    }
    if boxed {
        // A block that is the element itself shows nothing of what was there.
        lget(g, w(g, value, 0));
        lget(g, address);
        i32Const(g, offset);
        op(g, OP_i32_add);
        op(g, OP_i32_eq);
        op(g, OP_i32_or);
    }
    let changed = open(g, f, OP_if_);
    let noted = noteStoreToSlot(g, f, dst_slot, value);
    if noted != Error.none { return noted; }
    close(g, f);
    return Error.none;
}

// Records an in-place write of `replacement` over `old` inside an existing
// reused boxed block. Because the reused block's pointer does not change, an
// enclosing loop's `assignCarries` skips its word-by-word scan; if the write
// installs a temporary memory handle that differs from the previous handle,
// clear `rt.escape_min_slot` so `releaseIteration` does not free the
// newly-stored allocation.
fn noteInPlaceBoxedWrite(g: Generator&, f: Fn&, container: u32, old: Val, replacement: Val, id: u32) -> Error {
    if replacement.ty == wasmty::never { return Error.none; }
    let holds, error = g.contentsHoldMemory(replacement.ty);
    if error != Error.none { return error; }
    if !holds { return Error.none; }
    let rt = g.runtime_();
    let boxed, berr = g.types.boxed(replacement.ty);
    if berr != Error.none { return berr; }
    let rec, rerr = g.types.isRecursive(replacement.ty);
    if rerr != Error.none { return rerr; }
    if boxed && !rec {
        if w(g, old, 0) == w(g, replacement, 0) { return Error.none; }
        lget(g, w(g, replacement, 0));
        lget(g, w(g, old, 0));
        op(g, OP_i32_ne);
        let diff_ptr = open(g, f, OP_if_);
        var offs: u32[>..<] = [];
        let ok, cerr = collectOwnerLocations(g, replacement.ty, 0, offs, OwnerLocationMode.flat_handles);
        if cerr != Error.none { close(g, f); return cerr; }
        if ok {
            if offs.len > 0 {
                let new_slot = local32(g, f);
                var idx: i64 = 0;
                while idx < offs.len {
                    var run_end = idx + 1;
                    while run_end < offs.len && offs[run_end] == offs[run_end - 1] + 8 {
                        run_end += 1;
                    }
                    if run_end - idx >= 4 {
                        let off_loc = local32(g, f);
                        let done_blk = open(g, f, OP_block);
                        i32Const(g, offs[idx]);
                        lset(g, off_loc);
                        let lp = open(g, f, OP_loop);
                        lget(g, w(g, replacement, 0));
                        lget(g, off_loc);
                        op(g, OP_i32_add);
                        loadI32(g, 0);
                        ltee(g, new_slot);
                        lget(g, w(g, old, 0));
                        lget(g, off_loc);
                        op(g, OP_i32_add);
                        loadI32(g, 0);
                        op(g, OP_i32_ne);
                        lget(g, new_slot);
                        i32Const(g, rt.layout.persistent_split);
                        op(g, OP_i32_lt_u);
                        op(g, OP_i32_and);
                        let esc_if = open(g, f, OP_if_);
                        let noted = noteBlockWrite(g, f, container, id);
                        if noted != Error.none { return noted; }
                        br(g, f, OP_br, done_blk);
                        close(g, f);
                        lget(g, off_loc);
                        i32Const(g, 8);
                        op(g, OP_i32_add);
                        ltee(g, off_loc);
                        i32Const(g, offs[run_end - 1] + 8);
                        op(g, OP_i32_lt_u);
                        br(g, f, OP_br_if, lp);
                        close(g, f);
                        close(g, f);
                    } else {
                        for ri in idx..run_end {
                            let off = offs[ri];
                            lget(g, w(g, replacement, 0));
                            loadI32(g, off);
                            ltee(g, new_slot);
                            lget(g, w(g, old, 0));
                            loadI32(g, off);
                            op(g, OP_i32_ne);
                            lget(g, new_slot);
                            i32Const(g, rt.layout.persistent_split);
                            op(g, OP_i32_lt_u);
                            op(g, OP_i32_and);
                            let esc_if = open(g, f, OP_if_);
                            let noted = noteBlockWrite(g, f, container, id);
                            if noted != Error.none { return noted; }
                            close(g, f);
                        }
                    }
                    idx = run_end;
                }
            }
        } else {
            let noted = noteBlockWrite(g, f, container, id);
            if noted != Error.none { return noted; }
        }
        close(g, f);
        return Error.none;
    } else if !boxed {
        var old_slots: u32[>..<] = [];
        let ok1, cerr1 = collectOwnerLocations(g, old.ty, old.start, old_slots, OwnerLocationMode.slot_handles);
        if cerr1 != Error.none { return cerr1; }
        var new_slots: u32[>..<] = [];
        let ok2, cerr2 = collectOwnerLocations(g, replacement.ty, replacement.start, new_slots, OwnerLocationMode.slot_handles);
        if cerr2 != Error.none { return cerr2; }
        if ok1 && ok2 && old_slots.len == new_slots.len {
            for i in 0..new_slots.len {
                if old_slots[i] == new_slots[i] { continue; }
                lget(g, new_slots[i]);
                lget(g, old_slots[i]);
                op(g, OP_i32_ne);
                lget(g, new_slots[i]);
                i32Const(g, rt.layout.persistent_split);
                op(g, OP_i32_lt_u);
                op(g, OP_i32_and);
                let esc_if = open(g, f, OP_if_);
                let noted = noteBlockWrite(g, f, container, id);
                if noted != Error.none { return noted; }
                close(g, f);
            }
            return Error.none;
        }
    }
    if old.len == 1 && replacement.len == 1 {
        if w(g, old, 0) == w(g, replacement, 0) { return Error.none; }
        lget(g, w(g, replacement, 0));
        lget(g, w(g, old, 0));
        op(g, OP_i32_ne);
        let diff = open(g, f, OP_if_);
        let noted = noteBlockWrite(g, f, container, id);
        if noted != Error.none { return noted; }
        close(g, f);
        return Error.none;
    }
    let noted = noteBlockWrite(g, f, container, id);
    if noted != Error.none { return noted; }
    return Error.none;
}

// Emits a stack-clean read-modify-write for `arr[i] := self <op> rhs` on a direct
// primitive integer array without allocating/spilling intermediate `old` or `replacement` locals.
fn tryEmitDirectArrayScalarRmw(g: Generator&, f: Fn&, addr: u32, off: u32, elem_ty: Ty, self_binding: u32, value_id: u32) -> bool {
    if self_binding == 0 || value_id == 0 || uses(g, f, self_binding) != 1 { return false; }
    let is_u8 = elem_ty == wasmty::u8_;
    let is_i8 = elem_ty == wasmty::i8_;
    let is_u16 = elem_ty == wasmty::u16_;
    let is_i16 = elem_ty == wasmty::i16_;
    let is_32 = elem_ty == wasmty::u32_ || elem_ty == wasmty::i32_;
    let is_64 = elem_ty == wasmty::u64_ || elem_ty == wasmty::i64_;
    if !(is_u8 || is_i8 || is_u16 || is_i16 || is_32 || is_64) { return false; }
    let m .= g.units[f.unit - 1];
    let vn = m.node(value_id);
    var op_kind = core::Op.none;
    var lhs: u32 = 0;
    var rhs: u32 = 0;
    if vn.tag == core::Tag.scalar || vn.tag == core::Tag.associated {
        op_kind = vn.op;
        lhs = vn.a;
        rhs = vn.b;
    } else if vn.tag == core::Tag.call {
        let ci = m.call(value_id);
        if ci.arguments.len == 2 {
            let target = followAliasTarget(g, g.resolve(m, ci.target));
            if target.unit != 0 && g.hasUnit(target.unit) {
                let tm .= g.units[target.unit - 1];
                let tbody .= tm.body(target.binding);
                if tbody && tbody.is_function {
                    let params = tm.bodyParameters(tbody);
                    if params.len == 2 {
                        let inner = scratchReturned(tm, tbody.root);
                        if inner != 0 {
                            let inn = tm.node(inner);
                            if inn.tag == core::Tag.scalar || inn.tag == core::Tag.associated {
                                let pa = localRef(tm, inn.a);
                                let pb = localRef(tm, inn.b);
                                if pa == params[0].binding && pb == params[1].binding {
                                    op_kind = inn.op;
                                    lhs = ci.arguments[0];
                                    rhs = ci.arguments[1];
                                } else if pa == params[1].binding && pb == params[0].binding {
                                    op_kind = inn.op;
                                    lhs = ci.arguments[1];
                                    rhs = ci.arguments[0];
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    let ok_op = op_kind == core::Op.add || op_kind == core::Op.sub ||
        op_kind == core::Op.bit_and || op_kind == core::Op.bit_or ||
        op_kind == core::Op.bit_xor;
    if !ok_op || lhs == 0 || rhs == 0 { return false; }
    var other: u32 = 0;
    if localRef(m, lhs) == self_binding {
        other = rhs;
    } else if op_kind != core::Op.sub && localRef(m, rhs) == self_binding {
        other = lhs;
    } else {
        return false;
    }
    let on = m.node(other);
    var other_const = false;
    var other_loc: u32 = 0;
    if on.tag == core::Tag.constant {
        let oty, oerr = typeOf(g, f, other);
        if oerr != Error.none || g.types.carrier(oty) != elem_ty { return false; }
        other_const = true;
    } else if on.tag == core::Tag.reference {
        let ob = localRef(m, other);
        if ob == 0 || ob == self_binding { return false; }
        let ov, ok = bindGet(g, f, ob);
        if !ok || ov.len != 1 || isShadowVal(g, ov) || g.types.carrier(ov.ty) != elem_ty { return false; }
        other_loc = w(g, ov, 0);
    } else {
        return false;
    }
    lget(g, addr);
    lget(g, addr);
    if is_u8 { memOp(g, OP_i32_load8_u, 0, off); }
    else if is_i8 { memOp(g, OP_i32_load8_s, 0, off); }
    else if is_u16 { memOp(g, OP_i32_load16_u, 1, off); }
    else if is_i16 { memOp(g, OP_i32_load16_s, 1, off); }
    else if is_32 { loadI32(g, off); }
    else { memOp(g, OP_i64_load, 2, off); }
    if other_const {
        squid_direct_relocations::operand(m.unit, other, g.s.code.len);
        pushConstant(g, elem_ty, on.a, on.b);
    } else {
        lget(g, other_loc);
    }
    if is_64 {
        match op_kind {
            add => { op(g, OP_i64_add); },
            sub => { op(g, OP_i64_sub); },
            bit_and => { op(g, OP_i64_and); },
            bit_or => { op(g, OP_i64_or); },
            _ => { op(g, OP_i64_xor); },
        }
        memOp(g, OP_i64_store, 2, off);
    } else {
        match op_kind {
            add => { op(g, OP_i32_add); },
            sub => { op(g, OP_i32_sub); },
            bit_and => { op(g, OP_i32_and); },
            bit_or => { op(g, OP_i32_or); },
            _ => { op(g, OP_i32_xor); },
        }
        if is_u8 || is_i8 { memOp(g, OP_i32_store8, 0, off); }
        else if is_u16 || is_i16 { memOp(g, OP_i32_store16, 1, off); }
        else { storeI32(g, off); }
    }
    return true;
}

fn emitSoaFieldUpdate(
    g: Generator&,
    f: Fn&,
    da: emit::DirectArray,
    index: u32,
    field_sel: core::UpdateStep,
    info: core::UpdateInfo,
    id: u32,
    proven: bool = false,
) -> bool, Error {
    let m .= g.units[f.unit - 1];
    let soa = f.soa_arrays[da.soa_idx];
    let name, has_name = updateFieldName(g, f, m, field_sel);
    if !has_name { return false, g.fail(m, id, "updated field without a spelling"); }
    let pos = g.types.findField(soa.rec_ty, name);
    if pos < 0 || (pos as u32) >= soa.field_count {
        return false, g.fail(m, id, "updated field missing");
    }
    let col_ty = soa.col_ty[pos];
    if field_sel.kind == core::UpdateKind.comptime_field &&
        !matchesComptimeFieldType(g, f, m, field_sel.result_type, col_ty) {
        return false, g.fail(m, id, "comptime update has the wrong field type");
    }
    emitDirectArrayBoundsCheck(g, f, da, index, id, proven);
    let col_addr = emitOffsetAddress(g, f, soa.col_base[pos], index, soa.col_step[pos]);
    if !tryEmitDirectArrayScalarRmw(g, f, col_addr, 0, col_ty, info.self_binding, info.value) {
        if info.self_binding != 0 && uses(g, f, info.self_binding) != 0 {
            let old, lerr = loadAt(g, f, col_addr, 0, col_ty, id);
            if lerr != Error.none { return false, lerr; }
            bindPut(g, f, info.self_binding, old);
        }
        let saved_narrow = f.elide_narrow_mask_node;
        let can_elide_narrow = col_ty == wasmty::u8_ || col_ty == wasmty::i8_ ||
            col_ty == wasmty::u16_ || col_ty == wasmty::i16_;
        if can_elide_narrow { f.elide_narrow_mask_node = info.value; }
        let replacement, rerr = stmt(g, f, info.value);
        f.elide_narrow_mask_node = saved_narrow;
        if rerr != Error.none { return false, rerr; }
        if replacement.ty == wasmty::never { return true, Error.none; }
        let werr = writeFlat(g, f, col_addr, 0, replacement, id);
        if werr != Error.none { return false, werr; }
    }
    return false, Error.none;
}

// `root` with the field path of an update replaced by its new value.
recursive fn update(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let info = m.updateInfo(id);
    let root_da_idx = findDirectArray(f, localRef(m, info.root));
    if root_da_idx >= 0 {
        let selectors = m.updateSelectors(id);
        let da = f.direct_arrays[root_da_idx];
        if selectors.len == 2 && selectors[0].kind == core::UpdateKind.index &&
            selectors[1].kind == core::UpdateKind.field && da.soa_idx >= 0 {
            let pos_val, perr = expr(g, f, selectors[0].index);
            if perr != Error.none { return pos_val, perr; }
            let idx_loc, ierr = scalarLocal(g, f, pos_val, id);
            if ierr != Error.none { return neverVal(), ierr; }
            let index_length = squid_check_storage_types::indexLength(m.types, m.typeOf(selectors[0].index));
            let proven = index_length.present && sameSizedLength(m, coreSizedLength(m, m.typeOf(info.root)), index_length.value);
            let diverged, uerr = emitSoaFieldUpdate(g, f, da, idx_loc, selectors[1], info, id, proven);
            if uerr != Error.none { return neverVal(), uerr; }
            if diverged { return neverVal(), Error.none; }
            let bound, _ = bindGet(g, f, da.binding);
            return bound, Error.none;
        }
        if selectors.len == 1 && selectors[0].kind == core::UpdateKind.index {
            let pos_val, perr = expr(g, f, selectors[0].index);
            if perr != Error.none { return pos_val, perr; }
            let idx_loc, ierr = scalarLocal(g, f, pos_val, id);
            if ierr != Error.none { return neverVal(), ierr; }
            let index_length = squid_check_storage_types::indexLength(m.types, m.typeOf(selectors[0].index));
            let proven = index_length.present && sameSizedLength(m, coreSizedLength(m, m.typeOf(info.root)), index_length.value);
            if isDirectNonAos(da) {
                emitDirectArrayBoundsCheck(g, f, da, idx_loc, id, proven);
                if info.self_binding != 0 && uses(g, f, info.self_binding) != 0 {
                    let old, lerr = emitDirectArrayRead(g, f, da, idx_loc, id, true);
                    if lerr != Error.none { return neverVal(), lerr; }
                    bindPut(g, f, info.self_binding, old);
                }
                let replacement, rerr = stmt(g, f, info.value);
                if rerr != Error.none { return replacement, rerr; }
                if replacement.ty == wasmty::never { return replacement, Error.none; }
                let werr = emitDirectArrayWrite(g, f, da, idx_loc, replacement, id, true);
                if werr != Error.none { return neverVal(), werr; }
            } else {
                let addr, off = directArrayAddrOffset(g, f, da, idx_loc, id, proven);
                if !tryEmitDirectArrayScalarRmw(g, f, addr, off, da.elem_ty, info.self_binding, info.value) {
                    if info.self_binding != 0 && uses(g, f, info.self_binding) != 0 {
                        let old, lerr = loadElement(g, f, addr, off, da.elem_ty, id);
                        if lerr != Error.none { return neverVal(), lerr; }
                        bindPut(g, f, info.self_binding, old);
                    }
                    let saved_narrow = f.elide_narrow_mask_node;
                    let can_elide_narrow = da.elem_ty == wasmty::u8_ || da.elem_ty == wasmty::i8_ ||
                        da.elem_ty == wasmty::u16_ || da.elem_ty == wasmty::i16_;
                    if can_elide_narrow { f.elide_narrow_mask_node = info.value; }
                    let replacement, rerr = stmt(g, f, info.value);
                    f.elide_narrow_mask_node = saved_narrow;
                    if rerr != Error.none { return replacement, rerr; }
                    if replacement.ty == wasmty::never { return replacement, Error.none; }
                    let werr = writeElement(g, f, addr, off, replacement, id);
                    if werr != Error.none { return neverVal(), werr; }
                }
            }
            let bound, _ = bindGet(g, f, da.binding);
            return bound, Error.none;
        }
    }
    // An update of a field copies the record itself.
    let saved_place_read = f.place_read;
    if m.updateSelectors(id).len > 0 || m.updatePath(id).len > 0 { f.place_read = handlerStateRoot(g, f, m, info.root); }
    let root, error = expr(g, f, info.root);
    f.place_read = saved_place_read;
    if error != Error.none { return root, error; }
    let prev_reuse_nodes = f.reuse_nodes;
    let prev_reuse_nodes_len = f.reuse_nodes_len;
    let prev_reuse_block = f.reuse_block;
    let prev_reuse_ty = f.reuse_ty;
    let prev_reuse_preexisting = f.reuse_preexisting;
    let prev_reuse_check_path = f.reuse_check_path;
    let root_binding = localRef(m, info.root);
    if canReuseBoxedRoot(g, f, m, info.root, root_binding) {
        let boxed, berr = isBoxed(g, f, root.ty, id);
        if berr == Error.none && boxed && root.len == 1 {
            f.reuse_nodes = [id, 0, 0, 0];
            f.reuse_nodes_len = 1;
            f.reuse_block = w(g, root, 0);
            f.reuse_ty = root.ty;
            f.reuse_preexisting = isUniqueBoxedPreexisting(g, f, root_binding);
            f.reuse_check_path = isUniqueBoxedCheckPath(g, f, root_binding);
        }
    }
    let result, uerr = updateAt(g, f, id, root, 0);
    f.reuse_nodes = prev_reuse_nodes;
    f.reuse_nodes_len = prev_reuse_nodes_len;
    f.reuse_block = prev_reuse_block;
    f.reuse_ty = prev_reuse_ty;
    f.reuse_preexisting = prev_reuse_preexisting;
    f.reuse_check_path = prev_reuse_check_path;
    if uerr == Error.none && root_binding != 0 && isUniqueBoxed(g, f, root_binding) {
        intmap::put(g.s.map_pool, f.unique_boxed_safe_refs, info.root, 2);
    }
    return result, uerr;
}
// Pure expressions may carry lanes from `self` into a replacement without
// changing the storage that supplied them. Projecting record fields and
// computing scalar results do not write to the destination.
recursive fn preservesElementWords(g: Generator&, f: const Fn&, m: const Module&, id: u32, budget: i64&) -> bool {
    if id == 0 { return true; }
    if budget <= 0 { return false; }
    budget -= 1;
    let node = m.node(id);
    match node.tag {
        constant => { return true; },
        reference => {
            let binding = localRef(m, id);
            if binding == 0 { return false; }
            let _, cell = withCellType(g, f, binding);
            return !cell;
        },
        project => {
            if !isPureScalarProject(g, m, id) {
                let receiver, present = bindGet(g, f, localRef(m, node.a));
                if !present || tagOf(g, receiver.ty) != wasmty::Tag.record { return false; }
                let field = m.projection(node.b).field;
                let name, named = g.types.fieldNameOf(m, field, true);
                if !named || g.types.findField(receiver.ty, name) < 0 { return false; }
            }
            return preservesElementWords(g, f, m, node.a, budget);
        },
        scalar, associated => {
            if !isPureSelectOp(node.op) { return false; }
            if node.tag == core::Tag.associated {
                let receiver = m.types.node(m.typeOf(node.a)).tag;
                if !types::isNumeric(receiver) && receiver != types::Tag.boolean { return false; }
            }
            return preservesElementWords(g, f, m, node.a, budget) && preservesElementWords(g, f, m, node.b, budget);
        },
        record, product => {
            for child in m.children(id) {
                if !preservesElementWords(g, f, m, child, budget) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}
// The value of type `ty` that lies `offset` bytes into an element.
fn loadInside(g: Generator&, f: Fn&, address: u32, offset: u32, ty: Ty, id: u32) -> Val, Error {
    let boxed, error = copiedBox(g, f, ty, id);
    if error != Error.none { return neverVal(), error; }
    if !boxed { return loadAt(g, f, address, offset, ty, id); }
    var start = address;
    if offset != 0 {
        start = local32(g, f);
        lget(g, address);
        i32Const(g, offset);
        op(g, OP_i32_add);
        lset(g, start);
    }
    return loadElement(g, f, start, 0, ty, id);
}
// `container[index].fields... := value` writes the selected place through the
// owner and leaves the handle unchanged.
recursive fn indexedUpdate(g: Generator&, f: Fn&, id: u32, container: Val, at: i64) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let info = m.updateInfo(id);
    let selectors = m.updateSelectors(id);
    if tagOf(g, container.ty) == wasmty::Tag.view {
        return neverVal(), g.fail(m, id, "Cannot write through a borrowed slice");
    }
    if tagOf(g, container.ty) == wasmty::Tag.seq {
        return emitSeqIndexedUpdate(g, f, id, container, at);
    }
    let position_value, error = expr(g, f, selectors[at].index);
    if error != Error.none { return position_value, error; }
    let index, error = scalarLocal(g, f, position_value, id);
    if error != Error.none { return neverVal(), error; }
    var container_core_ty = selectors[at].source_type;
    if at == 0 { container_core_ty = m.typeOf(info.root); }
    let index_length = squid_check_storage_types::indexLength(m.types, m.typeOf(selectors[at].index));
    let proven = index_length.present && sameSizedLength(m, coreSizedLength(m, container_core_ty), index_length.value);
    if at + 2 == selectors.len && selectors[at + 1].kind == core::UpdateKind.field &&
        tagOf(g, container.ty) == wasmty::Tag.array && container.len >= 2 {
        let da_i = findDirectArrayBySlot(f, w(g, container, 0));
        if da_i >= 0 && f.direct_arrays[da_i].soa_idx >= 0 {
            let diverged, uerr = emitSoaFieldUpdate(g, f, f.direct_arrays[da_i], index, selectors[at + 1], info, id, proven);
            if uerr != Error.none { return neverVal(), uerr; }
            if diverged { return neverVal(), Error.none; }
            return container, Error.none;
        }
    }
    if at + 1 == selectors.len && tagOf(g, container.ty) == wasmty::Tag.array && container.len >= 2 {
        let da_i = findDirectArrayBySlot(f, w(g, container, 0));
        if da_i >= 0 {
            let da = f.direct_arrays[da_i];
            if isDirectNonAos(da) {
                emitDirectArrayBoundsCheck(g, f, da, index, id, proven);
                if info.self_binding != 0 && uses(g, f, info.self_binding) != 0 {
                    let old, lerr = emitDirectArrayRead(g, f, da, index, id, true);
                    if lerr != Error.none { return neverVal(), lerr; }
                    bindPut(g, f, info.self_binding, old);
                }
                let replacement, rerr = stmt(g, f, info.value);
                if rerr != Error.none { return replacement, rerr; }
                if replacement.ty == wasmty::never { return replacement, Error.none; }
                let werr = emitDirectArrayWrite(g, f, da, index, replacement, id, true);
                if werr != Error.none { return neverVal(), werr; }
            } else {
                let addr, off = directArrayAddrOffset(g, f, da, index, id, proven);
                if info.self_binding != 0 && uses(g, f, info.self_binding) != 0 {
                    let old, lerr = loadElement(g, f, addr, off, da.elem_ty, id);
                    if lerr != Error.none { return neverVal(), lerr; }
                    bindPut(g, f, info.self_binding, old);
                }
                let saved_narrow = f.elide_narrow_mask_node;
                let can_elide_narrow = da.elem_ty == wasmty::u8_ || da.elem_ty == wasmty::i8_ ||
                    da.elem_ty == wasmty::u16_ || da.elem_ty == wasmty::i16_;
                if can_elide_narrow { f.elide_narrow_mask_node = info.value; }
                let replacement, rerr = stmt(g, f, info.value);
                f.elide_narrow_mask_node = saved_narrow;
                if rerr != Error.none { return replacement, rerr; }
                if replacement.ty == wasmty::never { return replacement, Error.none; }
                let werr = writeElement(g, f, addr, off, replacement, id);
                if werr != Error.none { return neverVal(), werr; }
            }
            return container, Error.none;
        }
    }
    var has_prior_index = false;
    for pi in 0..at {
        if selectors[pi].kind == core::UpdateKind.index { has_prior_index = true; break; }
    }
    if at > 0 && !has_prior_index && !squid_check_storage_types::isShared(m.types, container_core_ty) {
        recordOwnedField(g, f, m, info.root, container);
    }
    let address, error = elementAddress(g, f, container, index, id, container_core_ty, true, proven);
    if error != Error.none { return neverVal(), error; }
    checkMutableOwner(g, f, container);
    var ty, error = elementOf(g, f, container.ty, id);
    if error != Error.none { return neverVal(), error; }
    var offset: u32 = 0;
    var holder = ty;
    var holder_offset: u32 = 0;
    for position_ in at + 1..selectors.len {
        let step = selectors[position_];
        holder = ty;
        holder_offset = offset;
        if step.kind == core::UpdateKind.index {
            // The place holds an owner: the write goes through it, so the
            // handle stored here is unchanged.
            var inner = neverVal();
            if offset == 0 {
                let loaded, error = loadElement(g, f, address, 0, ty, id);
                if error != Error.none { return neverVal(), error; }
                inner = loaded;
            } else {
                let loaded, error = loadAt(g, f, address, offset, ty, id);
                if error != Error.none { return neverVal(), error; }
                inner = loaded;
            }
            match tagOf(g, ty) {
                array, seq, view => {},
                _ => {
                    g.failOpen(m, id);
                    g.put("indexed update of a ");
                    g.put(wasmty::tagName(tagOf(g, ty)));
                    return neverVal(), g.failClose();
                },
            }
            let ignored, error = indexedUpdate(g, f, id, inner, position_);
            if error != Error.none { return ignored, error; }
            return container, Error.none;
        }
        if step.kind == core::UpdateKind.comptime_field && tagOf(g, ty) == wasmty::Tag.tuple {
            let frame_at = findComptimeFrame(f, step.projection);
            if frame_at < 0 { return neverVal(), g.fail(m, id, "comptime tuple update outside #for"); }
            let frame = f.comptime_frames[frame_at];
            if frame.target_ty != ty || !matchesComptimeFieldType(g, f, m, step.result_type, frame.field_ty) {
                return neverVal(), g.fail(m, id, "comptime update has the wrong tuple field type");
            }
            let item_offset, error = itemOffset(g, f, ty, frame.index as i64, id);
            if error != Error.none { return neverVal(), error; }
            offset += item_offset;
            ty = frame.field_ty;
            continue;
        }
        let name, has_name = updateFieldName(g, f, m, step);
        if !has_name { return neverVal(), g.fail(m, id, "updated field without a spelling"); }
        var record = ty;
        if tagOf(g, ty) == wasmty::Tag.nominal {
            let is_pk, _, pk_err = g.types.packedBitfieldCarrier(ty);
            if pk_err != Error.none { return neverVal(), g.typeFailure(m, id); }
            if is_pk {
                let old_pk, lerr = loadAt(g, f, address, offset, ty, id);
                if lerr != Error.none { return neverVal(), lerr; }
                let new_pk, uerr = updateAt(g, f, id, old_pk, position_);
                if uerr != Error.none { return new_pk, uerr; }
                if new_pk.ty == wasmty::never { return new_pk, Error.none; }
                storeAt(g, f, address, offset, new_pk);
                return container, Error.none;
            }
            let cases, error = g.types.variants(ty);
            if error != Error.none { return neverVal(), g.typeFailure(m, id); }
            if cases.len != 1 { return neverVal(), g.fail(m, id, "update of a multi-constructor element"); }
            record = g.types.variant_payloads[cases.payloads];
        }
        let position = g.types.findField(record, name);
        if position < 0 { return neverVal(), g.fail(m, id, "updated field missing"); }
        let foff, foff_err = fieldOffset(g, f, record, position, id);
        if foff_err != Error.none { return neverVal(), foff_err; }
        offset += foff;
        ty = g.types.recordField(record, position).ty;
        if step.kind == core::UpdateKind.comptime_field &&
            !matchesComptimeFieldType(g, f, m, step.result_type, ty) {
            return neverVal(), g.fail(m, id, "comptime update has the wrong field type");
        }
    }
    let whole_element = selectors.len == at + 1;
    var previous = neverVal();
    if info.self_binding != 0 && uses(g, f, info.self_binding) != 0 {
        var old = neverVal();
        if whole_element {
            let loaded, error = loadElement(g, f, address, 0, ty, id);
            if error != Error.none { return neverVal(), error; }
            old = loaded;
        } else {
            let loaded, error = loadInside(g, f, address, offset, ty, id);
            if error != Error.none { return neverVal(), error; }
            old = loaded;
        }
        bindPut(g, f, info.self_binding, old);
        if whole_element && old.len > 1 { previous = old; }
    }
    let saved_narrow_u = f.elide_narrow_mask_node;
    if !whole_element && (ty == wasmty::u8_ || ty == wasmty::i8_ ||
        ty == wasmty::u16_ || ty == wasmty::i16_) {
        f.elide_narrow_mask_node = info.value;
    }
    let replacement, error = stmt(g, f, info.value);
    f.elide_narrow_mask_node = saved_narrow_u;
    if error != Error.none { return replacement, error; }
    if replacement.ty == wasmty::never { return replacement, Error.none; }
    if replacement.ty != ty && reflectiveUpdate(selectors) {
        return neverVal(), g.fail(m, id, "comptime update changes the selected field's type");
    }
    // Only when `info.value` cannot resize storage (compile-time fixed-length
    // `#[N; T]` or proved `noStorageResize` RHS) can we reuse the element
    // address computed before `info.value`.
    var target = address;
    var rhs_budget: i64 = 128;
    let rhs_safe = tagOf(g, container.ty) == wasmty::Tag.array &&
        (coreSizedLength(m, container_core_ty) != 0 || noStorageResize(g, m, info.value, rhs_budget));
    if !rhs_safe {
        let recomputed, error = elementAddress(g, f, container, index, id, container_core_ty, false, proven);
        if error != Error.none { return neverVal(), error; }
        target = recomputed;
    }
    let noted = noteElementWrite(g, f, w(g, container, 0), target, offset, replacement);
    if noted != Error.none { return neverVal(), noted; }
    if mayFork(g, f) {
        let fb, berr = flatBytes(g, f, replacement.ty, id);
        if berr != Error.none { return neverVal(), berr; }
        recordBeforeWrite(g, f, w(g, container, 0), target, offset, fb);
    }
    var written = Error.none;
    if whole_element {
        var stored = false;
        if !mayFork(g, f) && rhs_safe && previous.len == replacement.len &&
            previous.ty == replacement.ty && previous.len > 1 {
            let plain, perr = g.types.isPlainMem(replacement.ty);
            var budget: i64 = 64;
            if perr == Error.none && plain && preservesElementWords(g, f, m, info.value, budget) {
                storePlainWords(g, f, target, 0, replacement, previous);
                stored = true;
            }
        }
        if !stored && !mayFork(g, f) && tagOf(g, container.ty) == wasmty::Tag.array &&
            tagOf(g, replacement.ty) == wasmty::Tag.nominal && replacement.len > 1 {
            let boxed_r, berr = isBoxed(g, f, replacement.ty, id);
            let plain_r, plerr = g.types.isPlainMem(replacement.ty);
            let cases_r, cerr = g.types.variants(replacement.ty);
            if berr == Error.none && !boxed_r && plerr == Error.none && plain_r && cerr == Error.none && cases_r.len > 1 {
                let elem_step, serr = stride(g, f, replacement.ty, id);
                if serr == Error.none {
                    let ce = findCheckedElem(f, w(g, container, 0), w(g, container, 1), index, elem_step);
                    if ce >= 0 && f.checked_elems[ce].known_tag != 0xffffffff {
                        let new_tag, has_nt = findConstTag(f, w(g, replacement, 0));
                        if has_nt && new_tag == f.checked_elems[ce].known_tag {
                            let payload_val = Val { replacement.ty, replacement.start + 1, replacement.len - 1 };
                            storePlainWords(g, f, target, 4, payload_val);
                            stored = true;
                        }
                    }
                }
            }
        }
        if !stored {
            written = writeElement(g, f, target, 0, replacement, id);
        }
    } else {
        written = writeFlatPack(g, f, target, offset, replacement, id);
    }
    if written != Error.none { return neverVal(), written; }
    if !whole_element && invariantOwner(g, holder).unit != 0 {
        let changed, error = loadInside(g, f, target, holder_offset, holder, id);
        if error != Error.none { return neverVal(), error; }
        let checked = checkUpdatedField(g, f, id, changed, selectors[selectors.len - 1]);
        if checked != Error.none { return neverVal(), checked; }
    }
    // Any element mutation invalidates other cached scalar element values for this owner,
    // while preserving cached elements of unrelated arrays and retaining the written scalar.
    if f.checked_elems_len != 0 {
        if tagOf(g, container.ty) == wasmty::Tag.array {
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
        } else {
            f.checked_elems_len = 0;
        }
    }
    if whole_element && tagOf(g, container.ty) == wasmty::Tag.array &&
        replacement.len == 1 && isScalarTag(tagOf(g, replacement.ty)) {
        let elem_step, serr = stride(g, f, replacement.ty, id);
        if serr == Error.none {
            recordCheckedElem(f, w(g, container, 0), w(g, container, 1), index, elem_step, target);
            recordCheckedElemVal(f, w(g, container, 0), w(g, container, 1), index, elem_step, w(g, replacement, 0), replacement.ty);
        }
    }
    return container, Error.none;
}
// Container length/frozen metadata does not alter flat memory layout.
// Nominal fields are statically checked by the frontend; structural records
// only accept replacements that preserve or strengthen length metadata.
fn compatibleBoxedField(g: const Generator&, nominal_owner: bool, repl_ty: Ty, field_ty: Ty) -> bool {
    if repl_ty == field_ty { return true; }
    let ra = g.types.node(repl_ty);
    let fb = g.types.node(field_ty);
    if ra.tag != fb.tag || (ra.tag != wasmty::Tag.array && ra.tag != wasmty::Tag.view) { return false; }
    if ra.a != fb.a { return false; }
    if nominal_owner { return true; }
    return g.types.containerMinLen(repl_ty) >= g.types.containerMinLen(field_ty) &&
        g.types.arrayFrozen(repl_ty) == g.types.arrayFrozen(field_ty);
}
// Only cache fields whose words identify further storage. In particular a
// copied box is an interior pointer, not a second independently owned block.
// A zero-word cache entry certifies only this field of this box version.
// It follows the same scope, copy, alias and write invalidation as loads.
fn recordWritableField(g: const Generator&, f: Fn&, ptr: u32, offset: u32, ty: Ty) {
    if isMutableOwnerTag(tagOf(g, ty)) && !g.types.arrayFrozen(ty) {
        recordCheckedFieldVal(f, ptr, offset, Val { ty: ty });
    }
}
recursive fn propagateFlatFieldWritable(g: Generator&, f: Fn&, ptr: u32, base_off: u32, value: Val, depth: i64 = 0) {
    if depth > 8 || value.len < 2 || f.checked_field_vals_len == 0 { return; }
    let tag = tagOf(g, value.ty);
    if isMutableOwnerTag(tag) && value.len == 2 {
        if !g.types.arrayFrozen(value.ty) && (hasWholeBoxWritable(f, ptr) || findCheckedFieldVal(f, ptr, base_off, value.ty) >= 0) {
            recordMutableScoped(g, f, value);
        }
        return;
    }
    if tag == wasmty::Tag.nominal {
        let cases, cerr = g.types.variants(value.ty);
        if cerr != Error.none || cases.len != 1 { return; }
        let payload = g.types.variant_payloads[cases.payloads];
        let layout, lerr = g.types.layout(payload);
        if lerr != Error.none || layout.len != value.len { return; }
        propagateFlatFieldWritable(g, f, ptr, base_off, Val { payload, value.start, value.len }, depth + 1);
    } else if tag == wasmty::Tag.record {
        let rn = g.types.node(value.ty);
        var woff: u32 = 0;
        for i in 0..(rn.b as i64) {
            let fty = g.types.recordField(value.ty, i).ty;
            let flay, ferr = g.types.layout(fty);
            if ferr != Error.none { return; }
            let flen = flay.len as u32;
            if woff + flen > value.len { return; }
            if flen >= 2 {
                let foff, oerr = g.types.recordFieldByteOffset(value.ty, i);
                if oerr == Error.none {
                    propagateFlatFieldWritable(g, f, ptr, base_off + foff, Val { fty, value.start + woff, flen }, depth + 1);
                }
            }
            woff += flen;
        }
    } else if tag == wasmty::Tag.tuple {
        let tn = g.types.node(value.ty);
        var woff: u32 = 0;
        for i in 0..(tn.b as i64) {
            let ety = g.types.words[tn.a + i];
            let elay, eerr = g.types.layout(ety);
            if eerr != Error.none { return; }
            let elen = elay.len as u32;
            if woff + elen > value.len { return; }
            if elen >= 2 {
                let eoff, oerr = g.types.tupleItemByteOffset(value.ty, i);
                if oerr == Error.none {
                    propagateFlatFieldWritable(g, f, ptr, base_off + eoff, Val { ety, value.start + woff, elen }, depth + 1);
                }
            }
            woff += elen;
        }
    }
}
fn boxedWritableFields(g: Generator&, f: Fn&, value: Val, restore: bool, mask: u64) -> u64 {
    if !restore && f.checked_field_vals_len == 0 { return 0; }
    var ty = value.ty;
    if tagOf(g, ty) == wasmty::Tag.nominal {
        let cases, err = g.types.variants(ty);
        if err != Error.none || cases.len != 1 { return 0; }
        let outlined, oerr = g.types.variantOutlined(ty, 0);
        if oerr != Error.none || outlined { return 0; }
        ty = g.types.variant_payloads[cases.payloads];
    }
    let shape = g.types.node(ty);
    if shape.tag != wasmty::Tag.record && shape.tag != wasmty::Tag.tuple { return 0; }
    let boxed, err = g.types.boxed(ty);
    if err != Error.none || !boxed { return 0; }
    let ptr = w(g, value, 0);
    let whole_writable = !restore && hasWholeBoxWritable(f, ptr);
    var result: u64 = 0;
    var ordinal: u32 = 0;
    for i in 0..(shape.b as i64) {
        if ordinal >= 64 { break; }
        let field = if shape.tag == wasmty::Tag.record { g.types.recordField(ty, i).ty } else { g.types.words[shape.a + i] };
        if !isMutableOwnerTag(tagOf(g, field)) { continue; }
        let bit = (1 as u64) << ordinal;
        ordinal += 1;
        if (restore && (mask & bit) == 0) || g.types.arrayFrozen(field) { continue; }
        if whole_writable { result |= bit; continue; }
        var offset: u32 = 0;
        if shape.tag == wasmty::Tag.record {
            let off, e = g.types.recordFieldByteOffset(ty, i);
            if e != Error.none { continue; }
            offset = off;
        } else {
            let off, e = g.types.tupleItemByteOffset(ty, i);
            if e != Error.none { continue; }
            offset = off;
        }
        if restore { recordWritableField(g, f, ptr, offset, field); }
        else {
            let at = findCheckedFieldVal(f, ptr, offset, field);
            if at < 0 { continue; }
            let val = f.checked_field_vals[at].val;
            if val.len == 0 || knownMutable(g, f, val) { result |= bit; }
        }
    }
    return result;
}
fn hasCachedFieldInRange(f: const Fn&, ptr: u32, lo: u32, hi: u32) -> bool {
    for i in 0..f.checked_field_vals_len {
        let e = f.checked_field_vals[i];
        if e.ptr == ptr && e.val.len != 0 && e.offset >= lo && e.offset < hi { return true; }
    }
    return false;
}
recursive fn unboxedLeavesKnownMutable(g: Generator&, f: const Fn&, val: Val, depth: i64 = 0) -> bool {
    if depth > 4 || val.len == 0 || val.ty <= wasmty::never { return false; }
    let holds, herr = g.holdsMemory(val.ty);
    if herr == Error.none && !holds { return true; }
    let tag = tagOf(g, val.ty);
    if isMutableOwnerTag(tag) {
        return g.types.arrayFrozen(val.ty) || knownMutable(g, f, val);
    }
    if tag == wasmty::Tag.view { return true; }
    if tag != wasmty::Tag.record && tag != wasmty::Tag.tuple && tag != wasmty::Tag.nominal { return false; }
    let boxed, berr = g.types.boxed(val.ty);
    if berr != Error.none { return false; }
    if boxed { return val.len == 1 && hasWholeBoxWritable(f, w(g, val, 0)); }
    if tag == wasmty::Tag.nominal {
        let is_pk, _, pk_err = g.types.packedBitfieldCarrier(val.ty);
        if pk_err != Error.none || is_pk { return false; }
        let cases, cerr = g.types.variants(val.ty);
        if cerr != Error.none || cases.len != 1 { return false; }
        let outlined, oerr = g.types.variantOutlined(val.ty, 0);
        if oerr != Error.none || outlined { return false; }
        let payload = g.types.variant_payloads[cases.payloads];
        let lay, lerr = g.types.layout(payload);
        if lerr != Error.none || lay.len != (val.len as i64) { return false; }
        return unboxedLeavesKnownMutable(g, f, Val { payload, val.start, val.len }, depth + 1);
    }
    if tag == wasmty::Tag.record {
        let rn = g.types.node(val.ty);
        var woff: u32 = 0;
        for i in 0..(rn.b as i64) {
            let fty = g.types.recordField(val.ty, i).ty;
            let flay, ferr = g.types.layout(fty);
            if ferr != Error.none { return false; }
            let flen = flay.len as u32;
            if woff + flen > val.len { return false; }
            if flen != 0 && !unboxedLeavesKnownMutable(g, f, Val { fty, val.start + woff, flen }, depth + 1) { return false; }
            woff += flen;
        }
        return true;
    }
    let tn = g.types.node(val.ty);
    var woff: u32 = 0;
    for i in 0..(tn.b as i64) {
        let ety = g.types.words[tn.a + i];
        let elay, eerr = g.types.layout(ety);
        if eerr != Error.none { return false; }
        let elen = elay.len as u32;
        if woff + elen > val.len { return false; }
        if elen != 0 && !unboxedLeavesKnownMutable(g, f, Val { ety, val.start + woff, elen }, depth + 1) { return false; }
        woff += elen;
    }
    return true;
}
recursive fn recordUnboxedFieldVals(g: Generator&, f: Fn&, ptr: u32, base_off: u32, val: Val, depth: i64 = 0) {
    if depth > 4 || val.len < 2 || val.ty <= wasmty::never { return; }
    let tag = tagOf(g, val.ty);
    if isMutableOwnerTag(tag) || tag == wasmty::Tag.view {
        recordCheckedFieldVal(f, ptr, base_off, val);
        return;
    }
    if tag != wasmty::Tag.record && tag != wasmty::Tag.tuple && tag != wasmty::Tag.nominal { return; }
    let boxed, berr = g.types.boxed(val.ty);
    if berr != Error.none || boxed { return; }
    if tag == wasmty::Tag.nominal {
        let is_pk, _, pk_err = g.types.packedBitfieldCarrier(val.ty);
        if pk_err != Error.none || is_pk { return; }
        let cases, cerr = g.types.variants(val.ty);
        if cerr != Error.none || cases.len != 1 { return; }
        let outlined, oerr = g.types.variantOutlined(val.ty, 0);
        if oerr != Error.none || outlined { return; }
        let payload = g.types.variant_payloads[cases.payloads];
        let lay, lerr = g.types.layout(payload);
        if lerr != Error.none || lay.len != (val.len as i64) { return; }
        recordUnboxedFieldVals(g, f, ptr, base_off, Val { payload, val.start, val.len }, depth + 1);
        return;
    }
    if tag == wasmty::Tag.record {
        let rn = g.types.node(val.ty);
        var woff: u32 = 0;
        for i in 0..(rn.b as i64) {
            let fty = g.types.recordField(val.ty, i).ty;
            let flay, ferr = g.types.layout(fty);
            if ferr != Error.none { return; }
            let flen = flay.len as u32;
            if woff + flen > val.len { return; }
            if flen >= 2 {
                let foff, oerr = g.types.recordFieldByteOffset(val.ty, i);
                if oerr == Error.none {
                    recordUnboxedFieldVals(g, f, ptr, base_off + foff, Val { fty, val.start + woff, flen }, depth + 1);
                }
            }
            woff += flen;
        }
        return;
    }
    let tn = g.types.node(val.ty);
    var woff: u32 = 0;
    for i in 0..(tn.b as i64) {
        let ety = g.types.words[tn.a + i];
        let elay, eerr = g.types.layout(ety);
        if eerr != Error.none { return; }
        let elen = elay.len as u32;
        if woff + elen > val.len { return; }
        if elen >= 2 {
            let eoff, oerr = g.types.tupleItemByteOffset(val.ty, i);
            if oerr == Error.none {
                recordUnboxedFieldVals(g, f, ptr, base_off + eoff, Val { ety, val.start + woff, elen }, depth + 1);
            }
        }
        woff += elen;
    }
}
fn wireWord(ty: Ty) -> bool { return ty == wasmty::f32_ || ty == wasmty::u32_ || ty == wasmty::i32_; }

fn wireLoad(g: Generator&, f: const Fn&, ptr: u32, offset: u32, ty: Ty, float: bool, mem: u32) -> Val {
    lget(g, ptr);
    simdMemOpMem(g, SIMD_v128_load, 2, offset, mem);
    let reg = local(g, f, VT_v128);
    lset(g, reg);
    return shadowOf(g, f, ty, reg, float, false, f.depth);
}

fn startsWireRun(layout: const ValType[:], i: i64) -> bool {
    return i + 3 < layout.len && (layout[i] == VT_i32 || layout[i] == VT_f32) &&
        layout[i + 1] == layout[i] && layout[i + 2] == layout[i] && layout[i + 3] == layout[i];
}

// Keep each full four-word run of a plain snapshot as a vector. Scalar
// consumers extract lanes from that snapshot, never by rereading memory.
// Only load groups whose four words are demanded. Never widen a partial read.
fn wireRow(g: Generator&, f: const Fn&, ptr: u32, offset: u32, ty: Ty, demand: u32, mem: u32) -> Val, bool {
    let tag = tagOf(g, ty);
    if tag != wasmty::Tag.record && tag != wasmty::Tag.nominal && tag != wasmty::Tag.tuple { return Val {}, false; }
    let words, werr = g.types.layout(ty);
    if werr != Error.none || words.len < 4 { return Val {}, false; }
    let plain, perr = g.types.isPlainMem(ty);
    if perr != Error.none || !plain || !plainRowElement(g, ty) { return Val {}, false; }
    // Type queries above may have grown the layout table.
    let layout, err = g.types.layout(ty);
    if err != Error.none { return Val {}, false; }
    var narrow = true;
    for kind in layout {
        if kind == VT_f64 || kind == VT_i64 { narrow = false; }
        else if kind != VT_f32 && kind != VT_i32 { return Val {}, false; }
    }
    let start = g.s.words.len as u32;
    var off = offset;
    var i: i64 = 0;
    while i < layout.len {
        let kind = layout[i];
        let wanted = demand >> (i as u32);
        if (wanted & 1) == 0 {
            g.s.words.push(local(g, f, kind));
            off += wasm::wordBytes(kind);
            i += 1;
        } else if (wanted & 15) == 15 && startsWireRun(layout, i) {
            let _ = wireLoad(g, f, ptr, off, ty, kind == VT_f32, mem);
            off += 16;
            i += 4;
        } else if narrow && (wanted & 15) == 15 && i + 3 < layout.len && !startsWireRun(layout, i + 1) &&
            !startsWireRun(layout, i + 2) && !startsWireRun(layout, i + 3) {
            // A mixed F32/integer snapshot has no single lane type. Extract
            // each word in its actual type, leaving any conversions to users.
            lget(g, ptr);
            simdMemOpMem(g, SIMD_v128_load, 2, off, mem);
            let reg = local(g, f, VT_v128);
            lset(g, reg);
            for lane in 0..4 {
                let word = local(g, f, layout[i + lane]);
                lget(g, reg);
                if layout[i + lane] == VT_f32 { simdLaneOp(g, SIMD_f32x4_extract_lane, lane as u8); }
                else { simdLaneOp(g, SIMD_i32x4_extract_lane, lane as u8); }
                lset(g, word);
                g.s.words.push(word);
            }
            off += 16;
            i += 4;
        } else {
            lget(g, ptr);
            if kind == VT_f32 { op(g, OP_f32_load); }
            else if kind == VT_f64 { op(g, OP_f64_load); }
            else if kind == VT_i64 { op(g, OP_i64_load); }
            else { op(g, OP_i32_load); }
            emitMemArg(g, 2, off, mem);
            let word = local(g, f, kind);
            lset(g, word);
            g.s.words.push(word);
            off += wasm::wordBytes(kind);
            i += 1;
        }
    }
    return Val { ty, start, layout.len as u32 }, true;
}

fn loadSnapshot(g: Generator&, f: const Fn&, ptr: u32, offset: u32, ty: Ty, id: u32,
    mem: u32, demand: u32) -> Val, Error {
    let row, loaded = wireRow(g, f, ptr, offset, ty, demand, mem);
    if loaded { return row, Error.none; }
    return loadAt(g, f, ptr, offset, ty, id, mem, demand);
}

fn wireElement(g: Generator&, f: Fn&, ptr: u32, offset: u32, ty: Ty, id: u32, mem: u32 = 0, lanes: bool = false) -> Val, Error {
    if lanes {
        let row, loaded = wireRow(g, f, ptr, offset, ty, loadWordDemand(g, f, ty, id), mem);
        if loaded { return row, Error.none; }
        return readElementAt(g, f, ptr, offset, ty, id, mem);
    }
    return loadElement(g, f, ptr, offset, ty, id, mem);
}

recursive fn readFlatCached(g: Generator&, f: Fn&, ptr: u32, offset: u32, ty: Ty, id: u32, depth: i64 = 0) -> Val, Error {
    if depth > 4 || ty == wasmty::unit || ty == wasmty::never {
        return readFlat(g, f, ptr, offset, ty, id);
    }
    let tag = tagOf(g, ty);
    if isMutableOwnerTag(tag) || tag == wasmty::Tag.view {
        return cachedFlatField(g, f, ptr, offset, ty, id);
    }
    let boxed, berr = isBoxed(g, f, ty, id);
    if berr != Error.none { return neverVal(), berr; }
    if boxed {
        return cachedFlatField(g, f, ptr, offset, ty, id);
    }
    let bytes, fberr = g.types.flatBytes(ty);
    if fberr != Error.none || bytes == 0 || !hasCachedFieldInRange(f, ptr, offset, offset + bytes) {
        return loadSnapshot(g, f, ptr, offset, ty, id, 0, loadWordDemand(g, f, ty, id));
    }
    if tag == wasmty::Tag.nominal {
        let is_pk, _, pk_err = g.types.packedBitfieldCarrier(ty);
        if pk_err != Error.none || is_pk { return loadAt(g, f, ptr, offset, ty, id); }
        let cases, cerr = g.types.variants(ty);
        if cerr != Error.none || cases.len != 1 { return loadAt(g, f, ptr, offset, ty, id); }
        let outlined, oerr = g.types.variantOutlined(ty, 0);
        if oerr != Error.none || outlined { return loadAt(g, f, ptr, offset, ty, id); }
        let payload = g.types.variant_payloads[cases.payloads];
        let play, plerr = g.types.layout(payload);
        let tlay, tlerr = g.types.layout(ty);
        if plerr != Error.none || tlerr != Error.none || play.len != tlay.len {
            return loadAt(g, f, ptr, offset, ty, id);
        }
        let pv, perr = readFlatCached(g, f, ptr, offset, payload, id, depth + 1);
        if perr != Error.none { return neverVal(), perr; }
        return Val { ty, pv.start, pv.len }, Error.none;
    }
    if tag == wasmty::Tag.record {
        let s .= g.s;
        let mark = s.scratch.len;
        let rn = g.types.node(ty);
        for idx in 0..(rn.b as i64) {
            let fty = g.types.recordField(ty, idx).ty;
            let foff, ferr = fieldOffset(g, f, ty, idx, id);
            if ferr != Error.none { s.scratch.resize(mark); return neverVal(), ferr; }
            let fv, lerr = readFlatCached(g, f, ptr, offset + foff, fty, id, depth + 1);
            if lerr != Error.none { s.scratch.resize(mark); return neverVal(), lerr; }
            for wi in 0..(fv.len as i64) { s.scratch.push(g.s.words[fv.start + wi]); }
        }
        let start = g.s.words.len as u32;
        let count = (s.scratch.len - mark) as u32;
        for at in mark..s.scratch.len { let word = s.scratch[at]; g.s.words.push(word); }
        s.scratch.resize(mark);
        return Val { ty, start, count }, Error.none;
    }
    if tag == wasmty::Tag.tuple {
        let s .= g.s;
        let mark = s.scratch.len;
        let items = g.types.tupleItems(ty);
        for idx in 0..items.len {
            let ety = items[idx];
            let eoff, eerr = itemOffset(g, f, ty, idx, id);
            if eerr != Error.none { s.scratch.resize(mark); return neverVal(), eerr; }
            let ev, lerr = readFlatCached(g, f, ptr, offset + eoff, ety, id, depth + 1);
            if lerr != Error.none { s.scratch.resize(mark); return neverVal(), lerr; }
            for wi in 0..(ev.len as i64) { s.scratch.push(g.s.words[ev.start + wi]); }
        }
        let start = g.s.words.len as u32;
        let count = (s.scratch.len - mark) as u32;
        for at in mark..s.scratch.len { let word = s.scratch[at]; g.s.words.push(word); }
        s.scratch.resize(mark);
        return Val { ty, start, count }, Error.none;
    }
    return loadAt(g, f, ptr, offset, ty, id);
}
recursive fn cachedFlatField(g: Generator&, f: Fn&, ptr: u32, offset: u32, ty: Ty, id: u32) -> Val, Error {
    let tag = tagOf(g, ty);
    var cache = isMutableOwnerTag(tag) || tag == wasmty::Tag.view;
    var is_boxed_sub = false;
    if tag == wasmty::Tag.nominal || tag == wasmty::Tag.record || tag == wasmty::Tag.tuple {
        let boxed, err = isBoxed(g, f, ty, id);
        if err != Error.none { return neverVal(), err; }
        cache = boxed;
        is_boxed_sub = boxed;
    }
    if !cache {
        if f.checked_field_vals_len != 0 &&
            (tag == wasmty::Tag.record || tag == wasmty::Tag.tuple || tag == wasmty::Tag.nominal) {
            let bytes, berr = g.types.flatBytes(ty);
            if berr == Error.none && bytes != 0 && hasCachedFieldInRange(f, ptr, offset, offset + bytes) {
                let value, err = readFlatCached(g, f, ptr, offset, ty, id, 0);
                if err == Error.none && value.len >= 2 { propagateFlatFieldWritable(g, f, ptr, offset, value, 0); }
                return value, err;
            }
        }
        let value, err = readFlat(g, f, ptr, offset, ty, id);
        if err == Error.none && f.checked_field_vals_len != 0 && value.len >= 2 &&
            (tag == wasmty::Tag.record || tag == wasmty::Tag.tuple || tag == wasmty::Tag.nominal) {
            propagateFlatFieldWritable(g, f, ptr, offset, value, 0);
        }
        return value, err;
    }
    let at = findCheckedFieldVal(f, ptr, offset, ty);
    let whole_writable = hasWholeBoxWritable(f, ptr);
    let imm_box = isImmutableBoxPtr(f, ptr);
    if at >= 0 && f.checked_field_vals[at].val.len != 0 { return f.checked_field_vals[at].val, Error.none; }
    let value, err = readFlat(g, f, ptr, offset, ty, id);
    if err == Error.none {
        if isMutableOwnerTag(tag) && !g.types.arrayFrozen(ty) && (at >= 0 || whole_writable) {
            recordMutableScoped(g, f, value);
        }
        let prior_len = f.checked_field_vals_len;
        recordCheckedFieldVal(f, ptr, offset, value);
        if is_boxed_sub && value.len == 1 && w(g, value, 0) != ptr {
            let sub_ptr = w(g, value, 0);
            if whole_writable || at >= 0 { recordWholeBoxWritable(f, sub_ptr, ty); }
            if imm_box { recordImmutableBoxPtr(f, sub_ptr, ty); }
            if prior_len != 0 {
                let sub_bytes, berr = g.types.flatBytes(ty);
                if berr == Error.none && sub_bytes != 0 {
                    for fi in 0..prior_len {
                        let e = f.checked_field_vals[fi];
                        if e.ptr == ptr && e.offset != whole_box_writable_offset && e.offset != immutable_box_offset &&
                            (!whole_writable || e.val.len != 0) &&
                            e.offset >= offset && e.offset < offset + sub_bytes &&
                            !(e.offset == offset && e.val.ty == ty) {
                            recordCheckedFieldVal(f, sub_ptr, e.offset - offset, e.val);
                        }
                    }
                }
            }
        }
    }
    return value, err;
}
// A mask describes register words, not bytes. Never put a partial value
// in the field cache. Unknown consumers (including implicit loop carries
// and merges) demand every word, as do any captures or writebacks.
fn lowWords(count: u32) -> u32 {
    if count >= 32 { return 0xffffffff; }
    return ((1 as u32) << count) - 1;
}

recursive fn bindingWordDemand(g: Generator&, f: const Fn&, m: const Module&, b: u32, ty: Ty, depth: i64) -> u32 {
    if depth > 8 || b == 0 || bindingCaptured(g, f, b) || update_wb_depth != 0 { return 0xffffffff; }
    let _, cell = withCellType(g, f, b);
    if cell { return 0xffffffff; }
    for spark in m.sparks {
        for cap in m.extra[spark.captures.start..spark.captures.start + spark.captures.len] {
            if cap == b { return 0xffffffff; }
        }
    }
    let parents = ensureNodeParents(g, m);
    let refs = ensureLocalRefs(g, m);
    var link = g.s.local_refs_head[refs + b];
    var count: u32 = 0;
    var mask: u32 = 0;
    while link != 0 {
        let ref = g.s.local_refs_node[link - 1];
        link = g.s.local_refs_next[link - 1];
        count += 1;
        let parent = g.s.node_parent_vals[parents + ref];
        if parent == 0 { return 0xffffffff; }
        let n = m.node(parent);
        if n.tag == core::Tag.project && n.a == ref {
            let at, field, found = unboxedFieldWordOffset(g, m, ty, n.b);
            if !found { return 0xffffffff; }
            let words, err = g.types.layout(field);
            if err != Error.none || at + words.len > 32 { return 0xffffffff; }
            if words.len != 0 { mask |= lowWords(words.len as u32) << at; }
        } else if n.tag == core::Tag.pattern_bind && n.b == ref {
            mask |= patternWordDemand(g, f, m, n.a, ty, depth + 1);
        } else { return 0xffffffff; }
    }
    if count != uses(g, f, b) { return 0xffffffff; }
    return mask;
}

// Mirror test_ and recordPattern. Pattern order is declaration order,
// while the physical record can have a different field order.
recursive fn patternWordDemand(g: Generator&, f: const Fn&, m: const Module&, id: u32, ty: Ty, depth: i64) -> u32 {
    if depth > 8 || id == 0 { return 0xffffffff; }
    let pat = m.pattern(id);
    if pat.tag == core::PatternTag.wildcard { return 0; }
    if pat.tag == core::PatternTag.bind { return bindingWordDemand(g, f, m, pat.a, ty, depth); }
    let tag = tagOf(g, ty);
    if pat.tag == core::PatternTag.constructor && tag == wasmty::Tag.nominal {
        let packed, _, perr = g.types.packedBitfieldCarrier(ty);
        let cases, err = g.types.variants(ty);
        if packed || perr != Error.none || err != Error.none || cases.len != 1 { return 0xffffffff; }
        return patternWordDemand(g, f, m, pat.b, g.types.variant_payloads[cases.payloads], depth + 1);
    }
    var product = id;
    let shape = m.types.node(squid_check_storage_types::unwrapShared(m.types, pat.ty));
    if pat.tag == core::PatternTag.record_payload && tag == wasmty::Tag.record && shape.b > 1 {
        product = pat.b;
    }
    if m.pattern(product).tag != core::PatternTag.product { return 0xffffffff; }
    let children = m.patternChildren(product);
    var mask: u32 = 0;
    var at: u32 = 0;
    for child, i in children {
        var field: Ty = 0;
        if tag == wasmty::Tag.record && shape.tag == types::Tag.record && i < shape.b {
            let name, known = g.types.fieldNameOf(m, m.types.recordField(shape, i).name, true);
            if !known { return 0xffffffff; }
            let pos = g.types.findField(ty, name);
            if pos < 0 { return 0xffffffff; }
            let off, _, err = g.types.recordFieldWordSlice(ty, pos);
            if err != Error.none { return 0xffffffff; }
            at = off;
            field = g.types.recordField(ty, pos).ty;
        } else if tag == wasmty::Tag.tuple && i < g.types.tupleItems(ty).len {
            field = g.types.tupleItems(ty)[i];
        } else { return 0xffffffff; }
        let words, err = g.types.layout(field);
        if err != Error.none || at + words.len > 32 { return 0xffffffff; }
        let width = words.len as u32;
        if width == 0 { continue; }
        let used = patternWordDemand(g, f, m, child, field, depth + 1);
        mask |= (used & lowWords(width)) << at;
        at += width;
    }
    return mask;
}

fn loadWordDemand(g: Generator&, f: const Fn&, ty: Ty, id: u32, pattern: u32 = 0) -> u32 {
    if !g.hasUnit(f.unit) { return 0xffffffff; }
    let m .= g.units[f.unit - 1];
    let tag = tagOf(g, ty);
    var binding: u32 = 0;
    var pat = pattern;
    if pat == 0 {
        if id == 0 || id >= m.nodes.len || (tag != wasmty::Tag.record && tag != wasmty::Tag.tuple && tag != wasmty::Tag.nominal) { return 0xffffffff; }
        let n = m.node(id);
        let get = n.tag == core::Tag.array_op && m.arrayOperation(id) == squid_backend_collection_ops::Op.get;
        let read = n.tag == core::Tag.storage && (n.c == ops::opCode(ops::Op.read) || n.c == ops::opCode(ops::Op.load));
        if n.tag != core::Tag.project && !get && !read { return 0xffffffff; }
        let parents = ensureNodeParents(g, m);
        let pid = g.s.node_parent_vals[parents + id];
        if pid == 0 { return 0xffffffff; }
        let parent = m.node(pid);
        if parent.b != id { return 0xffffffff; }
        if parent.tag == core::Tag.bind && parent.c == 0 { binding = parent.a; }
        else if parent.tag == core::Tag.pattern_bind { pat = parent.a; }
        else { return 0xffffffff; }
        let actual, known = lowerInEnv(g, m, n.ty, f.env);
        if !known || actual != ty { return 0xffffffff; }
    }
    if !plainRowElement(g, ty) { return 0xffffffff; }
    let boxed, err = g.types.boxed(ty);
    if boxed || err != Error.none { return 0xffffffff; }
    if pat != 0 { return patternWordDemand(g, f, m, pat, ty, 0); }
    return bindingWordDemand(g, f, m, binding, ty, 0);
}

fn cachedTupleItem(g: Generator&, f: Fn&, value: Val, position: i64, id: u32, pattern: u32 = 0) -> Val, Error {
    let boxed, err = isBoxed(g, f, value.ty, id);
    if err != Error.none { return neverVal(), err; }
    if !boxed { return tupleItem(g, f, value, position, id); }
    let off, oerr = itemOffset(g, f, value.ty, position, id);
    if oerr != Error.none { return neverVal(), oerr; }
    let ty = g.types.tupleItems(value.ty)[position];
    if pattern != 0 {
        let mask = loadWordDemand(g, f, ty, id, pattern);
        if mask != 0xffffffff { return loadSnapshot(g, f, w(g, value, 0), off, ty, id, 0, mask); }
    }
    return cachedFlatField(g, f, w(g, value, 0), off, ty, id);
}
fn cachedRecordField(g: Generator&, f: Fn&, record: Val, position: i64, id: u32, pattern: u32 = 0) -> Val, Error {
    let boxed, err = isBoxed(g, f, record.ty, id);
    if err != Error.none { return neverVal(), err; }
    if !boxed { return recordField(g, f, record, position, id); }
    let off, oerr = fieldOffset(g, f, record.ty, position, id);
    if oerr != Error.none { return neverVal(), oerr; }
    let ty = g.types.recordField(record.ty, position).ty;
    if pattern != 0 {
        let mask = loadWordDemand(g, f, ty, id, pattern);
        if mask != 0xffffffff { return loadSnapshot(g, f, w(g, record, 0), off, ty, id, 0, mask); }
    }
    return cachedFlatField(g, f, w(g, record, 0), off, ty, id);
}
// [lo, hi] covers every possible start of the write. A different pointer
// local may be an alias, even at a different offset into the same box.
// Only a fresh block created for memory.copy or an immutable borrowed parameter
// box is known disjoint.
fn updateFieldCache(g: Generator&, f: Fn&, src: u32, dst: u32, lo: u32, hi: u32, replacement: Val, copied: bool) {
    let width, err = g.types.flatBytes(replacement.ty);
    if err != Error.none { dropCachedFieldVals(f, false); return; }
    var imm_ptrs: u32[32] = [0; 32];
    var imm_len: i64 = 0;
    if !copied {
        for i in 0..f.checked_field_vals_len {
            let e = f.checked_field_vals[i];
            if e.offset == immutable_box_offset && e.val.len == 0 && e.ptr != src && imm_len < 32 {
                imm_ptrs[imm_len] = e.ptr;
                imm_len += 1;
            }
        }
    }
    var repl_preserves_writable = false;
    let rholds, rherr = g.holdsMemory(replacement.ty);
    if rherr == Error.none && !rholds {
        repl_preserves_writable = true;
    } else if isMutableOwnerTag(tagOf(g, replacement.ty)) && !g.types.arrayFrozen(replacement.ty) {
        repl_preserves_writable = knownMutable(g, f, replacement);
    } else if replacement.len == 1 && hasWholeBoxWritable(f, w(g, replacement, 0)) {
        repl_preserves_writable = true;
    } else if unboxedLeavesKnownMutable(g, f, replacement, 0) {
        repl_preserves_writable = true;
    }
    var kept: i64 = 0;
    let count = f.checked_field_vals_len;
    for i in 0..count {
        let e = f.checked_field_vals[i];
        if e.ptr != src {
            if !copied && imm_len != 0 {
                for k in 0..imm_len {
                    if imm_ptrs[k] == e.ptr {
                        f.checked_field_vals[kept] = e;
                        kept += 1;
                        break;
                    }
                }
            }
            continue;
        }
        if e.offset == immutable_box_offset { continue; }
        if e.offset == whole_box_writable_offset {
            if repl_preserves_writable {
                if copied { recordWholeBoxWritable(f, dst, e.val.ty); }
                else { f.checked_field_vals[kept] = e; kept += 1; }
            }
            continue;
        }
        let bytes, berr = g.types.flatBytes(e.val.ty);
        if berr != Error.none || (e.offset < hi + width && lo < e.offset + bytes) { continue; }
        if copied {
            // Inline sub-box addresses still point into the source block.
            let boxed, boxerr = g.types.boxed(e.val.ty);
            if boxerr == Error.none && !boxed { recordCheckedFieldVal(f, dst, e.offset, e.val); }
        } else {
            f.checked_field_vals[kept] = e;
            kept += 1;
        }
    }
    if !copied { f.checked_field_vals_len = kept; }
    let tag = tagOf(g, replacement.ty);
    if lo == hi {
        if isMutableOwnerTag(tag) || tag == wasmty::Tag.view {
            recordCheckedFieldVal(f, dst, lo, replacement);
        } else if tag == wasmty::Tag.record || tag == wasmty::Tag.tuple || tag == wasmty::Tag.nominal {
            recordUnboxedFieldVals(g, f, dst, lo, replacement, 0);
        }
    }
}
// A boxed record (or one-constructor wrapper of one) with field `name`
// replaced: a fresh copy of the block, then the field written.
recursive fn updateBoxed(g: Generator&, f: Fn&, id: u32, value: Val, name: u32, at: i64) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let nominal_owner = tagOf(g, value.ty) == wasmty::Tag.nominal;
    var record_ty = value.ty;
    if nominal_owner {
        let cases, error = g.types.variants(value.ty);
        if error != Error.none { return neverVal(), g.typeFailure(m, id); }
        if cases.len != 1 { return updateBoxedShared(g, f, id, value, cases, name, at); }
        record_ty = g.types.variant_payloads[cases.payloads];
    }
    if tagOf(g, record_ty) != wasmty::Tag.record {
        g.failOpen(m, id);
        g.put("update of a boxed ");
        g.put(wasmty::tagName(tagOf(g, record_ty)));
        return neverVal(), g.failClose();
    }
    let position = g.types.findField(record_ty, name);
    if position < 0 { return neverVal(), g.fail(m, id, "updated field missing"); }
    // A one-constructor wrapper's payload starts at its block's start.
    var total_offset, error = fieldOffset(g, f, record_ty, position, id);
    if error != Error.none { return neverVal(), error; }
    var leaf_ty = g.types.recordField(record_ty, position).ty;
    var cur_at = at;
    var cur_nominal_owner = nominal_owner;
    let selectors = m.updateSelectors(id);
    let path = m.updatePath(id);
    let steps = max(selectors.len, path.len);
    // Descend through inline sub-records (both unboxed and non-recursive boxed)
    // without intermediate invariants so nested field writes read/write only the
    // leaf bytes and hit leaf entries in `checked_field_vals`.
    var path_safe = true;
    while cur_at + 1 < steps {
        if invariantOwner(g, leaf_ty).unit != 0 { break; }
        let is_rec, rerr = g.types.isRecursive(leaf_ty);
        if rerr != Error.none || is_rec { break; }
        var next_step = default<core::UpdateStep>();
        if selectors.len != 0 {
            next_step = selectors[cur_at + 1];
            if next_step.kind != core::UpdateKind.field { break; }
        } else {
            next_step.projection = path[cur_at + 1];
        }
        if m.projectionVariants(next_step.projection).len > 1 { break; }
        let next_name, next_has_name = updateFieldName(g, f, m, next_step);
        if !next_has_name { break; }
        var next_rec_ty = leaf_ty;
        let next_nom = tagOf(g, leaf_ty) == wasmty::Tag.nominal;
        if next_nom {
            let is_pk, _, pk_err = g.types.packedBitfieldCarrier(leaf_ty);
            if pk_err != Error.none || is_pk { break; }
            let ncases, ncerr = g.types.variants(leaf_ty);
            if ncerr != Error.none || ncases.len != 1 { break; }
            let nout, noerr = g.types.variantOutlined(leaf_ty, 0);
            if noerr != Error.none || nout { break; }
            next_rec_ty = g.types.variant_payloads[ncases.payloads];
        }
        if tagOf(g, next_rec_ty) != wasmty::Tag.record { break; }
        let npos = g.types.findField(next_rec_ty, next_name);
        if npos < 0 { break; }
        let noff, noff_err = fieldOffset(g, f, next_rec_ty, npos, id);
        if noff_err != Error.none { break; }
        if path_safe {
            let step_cb, scberr = copiedBox(g, f, leaf_ty, id);
            if scberr != Error.none || (step_cb && !directCopiedBoxHoldsOwned(g, leaf_ty)) {
                path_safe = false;
            }
        }
        cur_nominal_owner = next_nom;
        total_offset += noff;
        leaf_ty = g.types.recordField(next_rec_ty, npos).ty;
        cur_at += 1;
    }
    var old, read_err = cachedFlatField(g, f, w(g, value, 0), total_offset, leaf_ty, id);
    if read_err != Error.none { return neverVal(), read_err; }
    if cur_at + 1 == steps {
        let uinfo = m.updateInfo(id);
        if uinfo.self_binding != 0 && uses(g, f, uinfo.self_binding) != 0 &&
            directNeedsOwnedExtractSnapshot(g, f, value.ty, leaf_ty, id) {
            var pbud: i64 = 128;
            if f.lexical_len > 0 || bindingCaptured(g, f, uinfo.self_binding) ||
                typeHoldsClosure(g, f, leaf_ty, 0) || !exprHasNoEffectsOrClosures(m, uinfo.value, pbud) {
                let snap, serr = snapshotBox(g, f, old, id);
                if serr != Error.none { return neverVal(), serr; }
                old = snap;
            }
        }
    }
    let prev_nested_noop = f.boxed_noop_alias;
    var replacement, error = updateAt(g, f, id, old, cur_at + 1);
    f.boxed_noop_alias = prev_nested_noop;
    if error != Error.none { return replacement, error; }
    if replacement.ty == wasmty::never { return replacement, Error.none; }
    if !compatibleBoxedField(g, cur_nominal_owner, replacement.ty, leaf_ty) { return neverVal(), g.fail(m, id, "an update that changes a boxed field's type"); }
    replacement.ty = leaf_ty;
    // A write through an owner inside the field leaves the field's words
    // as they were: the record is the same block.
    if replacement.len == old.len {
        var same = true;
        for index in 0..(old.len as i64) { if g.s.words[replacement.start + index] != g.s.words[old.start + index] { same = false; } }
        if same {
            if f.reuse_block == w(g, value, 0) && f.reuse_ty == value.ty && consumeReuseNode(f, id) {
                f.reuse_block = 0;
                f.reuse_preexisting = false;
                f.reuse_check_path = false;
            } else if !canDeferredReuseBoxed(g, f, m, id, value, at) {
                f.boxed_noop_alias = true;
            }
            return value, Error.none;
        }
    }
    let direct_reuse = f.reuse_block == w(g, value, 0) && f.reuse_ty == value.ty && consumeReuseNode(f, id);
    let can_reuse = direct_reuse || canDeferredReuseBoxed(g, f, m, id, value, at);
    var preexisting = false;
    var check_path = false;
    if can_reuse {
        if direct_reuse {
            preexisting = f.reuse_preexisting;
            check_path = f.reuse_check_path;
        } else {
            let rb = localRef(m, m.updateInfo(id).root);
            if rb != 0 {
                preexisting = isUniqueBoxedPreexisting(g, f, rb);
                check_path = isUniqueBoxedCheckPath(g, f, rb);
            }
        }
    }
    if f.reuse_block == w(g, value, 0) {
        f.reuse_block = 0;
        f.reuse_preexisting = false;
        f.reuse_check_path = false;
    }
    if can_reuse && (!check_path || (path_safe && directSubfieldsOwnSafe(g, f, leaf_ty, true, 0))) {
        let rep_cb, rep_cberr = copiedBox(g, f, replacement.ty, id);
        if rep_cberr != Error.none { return neverVal(), rep_cberr; }
        if g.s.has_rt && mayFork(g, f) {
            let out_block = local32(g, f);
            gget(g, g.s.rt.fork_depth);
            op(g, OP_i32_eqz);
            let _ = open(g, f, OP_if_);
            if preexisting {
                let nerr = noteInPlaceBoxedWrite(g, f, w(g, value, 0), old, replacement, id);
                if nerr != Error.none { return neverVal(), nerr; }
            }
            if rep_cb {
                let dst_addr = if total_offset == 0 { w(g, value, 0) } else { local32(g, f) };
                lget(g, w(g, value, 0));
                if total_offset != 0 {
                    i32Const(g, total_offset);
                    op(g, OP_i32_add);
                    ltee(g, dst_addr);
                }
                lget(g, w(g, replacement, 0));
                op(g, OP_i32_ne);
                let _ = open(g, f, OP_if_);
                let written = writeFlat(g, f, dst_addr, 0, replacement, id);
                if written != Error.none { return neverVal(), written; }
                close(g, f);
            } else {
                let written = writeFlat(g, f, w(g, value, 0), total_offset, replacement, id);
                if written != Error.none { return neverVal(), written; }
            }
            lget(g, w(g, value, 0));
            lset(g, out_block);
            op(g, OP_else_);
            let memory_block, error = newBlock(g, f, value.ty, id);
            if error != Error.none { return neverVal(), error; }
            let bytes, error = blockBytes(g, f, value.ty, id);
            if error != Error.none { return neverVal(), error; }
            memoryCopy(g, memory_block, 0, w(g, value, 0), bytes);
            let written = writeFlat(g, f, memory_block, total_offset, replacement, id);
            if written != Error.none { return neverVal(), written; }
            lget(g, memory_block);
            lset(g, out_block);
            close(g, f);
            f.newest_block = 0xffffffff;
            updateFieldCache(g, f, w(g, value, 0), w(g, value, 0), total_offset, total_offset, replacement, false);
            updateFieldCache(g, f, w(g, value, 0), out_block, total_offset, total_offset, replacement, true);
            return valOf1(g, value.ty, out_block), Error.none;
        }
        if preexisting {
            let nerr = noteInPlaceBoxedWrite(g, f, w(g, value, 0), old, replacement, id);
            if nerr != Error.none { return neverVal(), nerr; }
        }
        if rep_cb {
            let dst_addr = if total_offset == 0 { w(g, value, 0) } else { local32(g, f) };
            lget(g, w(g, value, 0));
            if total_offset != 0 {
                i32Const(g, total_offset);
                op(g, OP_i32_add);
                ltee(g, dst_addr);
            }
            lget(g, w(g, replacement, 0));
            op(g, OP_i32_ne);
            let _ = open(g, f, OP_if_);
            let written = writeFlat(g, f, dst_addr, 0, replacement, id);
            if written != Error.none { return neverVal(), written; }
            close(g, f);
        } else {
            let written = writeFlat(g, f, w(g, value, 0), total_offset, replacement, id);
            if written != Error.none { return neverVal(), written; }
        }
        updateFieldCache(g, f, w(g, value, 0), w(g, value, 0), total_offset, total_offset, replacement, false);
        return value, Error.none;
    }
    f.boxed_update_copied = true;
    let memory_block, error = newBlock(g, f, value.ty, id);
    if error != Error.none { return neverVal(), error; }
    let bytes, error = blockBytes(g, f, value.ty, id);
    if error != Error.none { return neverVal(), error; }
    memoryCopy(g, memory_block, 0, w(g, value, 0), bytes);
    let written = writeFlat(g, f, memory_block, total_offset, replacement, id);
    if written != Error.none { return neverVal(), written; }
    updateFieldCache(g, f, w(g, value, 0), memory_block, total_offset, total_offset, replacement, true);
    return valOf1(g, value.ty, memory_block), Error.none;
}
// A boxed sum with field `name`, which its constructors share, replaced. The
// block starts with the tag, and the field's offset follows from it.
recursive fn updateBoxedShared(g: Generator&, f: Fn&, id: u32, value: Val, cases: wasmty::Variants, name: u32, at: i64) -> Val, Error {
    let m .= g.units[f.unit - 1];
    for case_at in 0..(cases.len as i64) {
        let is_out, oerr = g.types.variantOutlined(value.ty, case_at);
        if oerr == Error.none && is_out {
            return sharedFieldUpdate(g, f, id, value, cases, name, at);
        }
    }
    var has_field = false;
    var field_ty: Ty = 0;
    let offset = local32(g, f);
    i32Const(g, 0);
    lset(g, offset);
    let _, sum_payload_off, spoff_err = g.types.sumTagInfo(value.ty);
    if spoff_err != Error.none { return neverVal(), g.typeFailure(m, id); }
    var min_off: u32 = 0xffffffff;
    var max_off: u32 = 0;
    let tag = local32(g, f);
    lget(g, w(g, value, 0));
    let tlerr = emitTagLoad(g, value.ty, 0);
    if tlerr != Error.none { return neverVal(), g.typeFailure(m, id); }
    lset(g, tag);
    for case_at in 0..(cases.len as i64) {
        let case_tag = g.types.variant_tags[cases.tags + case_at];
        let payload = g.types.variant_payloads[cases.payloads + case_at];
        if tagOf(g, payload) != wasmty::Tag.record { continue; }
        let position = g.types.findField(payload, name);
        if position < 0 { continue; }
        let ty = g.types.recordField(payload, position).ty;
        if has_field && field_ty != ty { return neverVal(), g.fail(m, id, "a shared field of different types"); }
        has_field = true;
        field_ty = ty;
        lget(g, tag);
        i32Const(g, case_tag);
        op(g, OP_i32_eq);
        let opened = open(g, f, OP_if_);
        let field_offset, error = fieldOffset(g, f, payload, position, id);
        if error != Error.none { return neverVal(), error; }
        let off = sum_payload_off + field_offset;
        if off < min_off { min_off = off; }
        if off > max_off { max_off = off; }
        i32Const(g, off);
        lset(g, offset);
        close(g, f);
    }
    if !has_field { return neverVal(), g.fail(m, id, "updated field missing"); }
    let ty = field_ty;
    // A constructor without the field leaves the offset at zero.
    lget(g, offset);
    op(g, OP_i32_eqz);
    trap(g, f);
    let old_address = local32(g, f);
    lget(g, w(g, value, 0));
    lget(g, offset);
    op(g, OP_i32_add);
    lset(g, old_address);
    var old, error = readFlat(g, f, old_address, 0, ty, id);
    if error != Error.none { return neverVal(), error; }
    let uinfo_s = m.updateInfo(id);
    if at + 1 == max(m.updateSelectors(id).len, m.updatePath(id).len) &&
        uinfo_s.self_binding != 0 && uses(g, f, uinfo_s.self_binding) != 0 &&
        directNeedsOwnedExtractSnapshot(g, f, value.ty, ty, id) {
        var pbud: i64 = 128;
        if f.lexical_len > 0 || bindingCaptured(g, f, uinfo_s.self_binding) ||
            typeHoldsClosure(g, f, ty, 0) || !exprHasNoEffectsOrClosures(m, uinfo_s.value, pbud) {
            let snap, serr = snapshotBox(g, f, old, id);
            if serr != Error.none { return neverVal(), serr; }
            old = snap;
        }
    }
    var replacement, error = updateAt(g, f, id, old, at + 1);
    if error != Error.none { return replacement, error; }
    if replacement.ty == wasmty::never { return replacement, Error.none; }
    if !compatibleBoxedField(g, true, replacement.ty, ty) { return neverVal(), g.fail(m, id, "an update that changes a boxed field's type"); }
    replacement.ty = ty;
    let direct_reuse = f.reuse_block == w(g, value, 0) && f.reuse_ty == value.ty && consumeReuseNode(f, id);
    let can_reuse = direct_reuse || canDeferredReuseBoxed(g, f, m, id, value, at);
    var preexisting = false;
    var check_path = false;
    if can_reuse {
        if direct_reuse {
            preexisting = f.reuse_preexisting;
            check_path = f.reuse_check_path;
        } else {
            let rb = localRef(m, m.updateInfo(id).root);
            if rb != 0 {
                preexisting = isUniqueBoxedPreexisting(g, f, rb);
                check_path = isUniqueBoxedCheckPath(g, f, rb);
            }
        }
    }
    if f.reuse_block == w(g, value, 0) {
        f.reuse_block = 0;
        f.reuse_preexisting = false;
        f.reuse_check_path = false;
    }
    if can_reuse && (!check_path || directSubfieldsOwnSafe(g, f, ty, true, 0)) {
        if g.s.has_rt && mayFork(g, f) {
            let out_block = local32(g, f);
            gget(g, g.s.rt.fork_depth);
            op(g, OP_i32_eqz);
            let _ = open(g, f, OP_if_);
            if preexisting {
                let nerr = noteInPlaceBoxedWrite(g, f, w(g, value, 0), old, replacement, id);
                if nerr != Error.none { return neverVal(), nerr; }
            }
            let written = writeFlat(g, f, old_address, 0, replacement, id);
            if written != Error.none { return neverVal(), written; }
            lget(g, w(g, value, 0));
            lset(g, out_block);
            op(g, OP_else_);
            let memory_block, error = newBlock(g, f, value.ty, id);
            if error != Error.none { return neverVal(), error; }
            let bytes, error = blockBytes(g, f, value.ty, id);
            if error != Error.none { return neverVal(), error; }
            memoryCopy(g, memory_block, 0, w(g, value, 0), bytes);
            let new_address = local32(g, f);
            lget(g, memory_block);
            lget(g, offset);
            op(g, OP_i32_add);
            lset(g, new_address);
            let written2 = writeFlat(g, f, new_address, 0, replacement, id);
            if written2 != Error.none { return neverVal(), written2; }
            lget(g, memory_block);
            lset(g, out_block);
            close(g, f);
            f.newest_block = 0xffffffff;
            updateFieldCache(g, f, w(g, value, 0), w(g, value, 0), min_off, max_off, replacement, false);
            updateFieldCache(g, f, w(g, value, 0), out_block, min_off, max_off, replacement, true);
            return valOf1(g, value.ty, out_block), Error.none;
        }
        if preexisting {
            let nerr = noteInPlaceBoxedWrite(g, f, w(g, value, 0), old, replacement, id);
            if nerr != Error.none { return neverVal(), nerr; }
        }
        let written = writeFlat(g, f, old_address, 0, replacement, id);
        updateFieldCache(g, f, w(g, value, 0), w(g, value, 0), min_off, max_off, replacement, false);
        if written != Error.none { return neverVal(), written; }
        return value, Error.none;
    }
    f.boxed_update_copied = true;
    let memory_block, error = newBlock(g, f, value.ty, id);
    if error != Error.none { return neverVal(), error; }
    let bytes, error = blockBytes(g, f, value.ty, id);
    if error != Error.none { return neverVal(), error; }
    memoryCopy(g, memory_block, 0, w(g, value, 0), bytes);
    let new_address = local32(g, f);
    lget(g, memory_block);
    lget(g, offset);
    op(g, OP_i32_add);
    lset(g, new_address);
    let written = writeFlat(g, f, new_address, 0, replacement, id);
    if written != Error.none { return neverVal(), written; }
    updateFieldCache(g, f, w(g, value, 0), memory_block, min_off, max_off, replacement, true);
    return valOf1(g, value.ty, memory_block), Error.none;
}
fn reflectiveUpdate(selectors: const core::UpdateStep[:]) -> bool {
    for step in selectors { if step.kind == core::UpdateKind.comptime_field { return true; } }
    return false;
}

fn updateFieldName(g: Generator&, f: const Fn&, m: const Module&, step: core::UpdateStep) -> u32, bool {
    if step.kind == core::UpdateKind.comptime_field {
        let index = findComptimeFrame(f, step.projection);
        if index < 0 { return 0, false; }
        return f.comptime_frames[index].name_id, true;
    }
    return g.types.fieldNameOf(m, m.projection(step.projection).field, true);
}

// The last step of an update names the field that changes. The value that
// holds the field is checked again, wherever in the place it sits.
recursive fn updateAt(g: Generator&, f: Fn&, id: u32, value: Val, at: i64) -> Val, Error {
    let updated, error = updateStep(g, f, id, value, at);
    if error != Error.none || updated.ty == wasmty::never { return updated, error; }
    let m .= g.units[f.unit - 1];
    let selectors = m.updateSelectors(id);
    let path = m.updatePath(id);
    let steps = max(selectors.len, path.len);
    if at >= steps { return updated, Error.none; }
    let found_owner = invariantOwner(g, updated.ty);
    if found_owner.unit == 0 { return updated, Error.none; }
    var step = default<core::UpdateStep>();
    if selectors.len != 0 { step = selectors[at]; } else { step.projection = path[at]; }
    if at + 1 != steps {
        if step.kind == core::UpdateKind.index { return updated, Error.none; }
        let name, named = updateFieldName(g, f, m, step);
        if !named || !readsElements(g, found_owner, every_field, name) { return updated, Error.none; }
    }
    let checked = checkUpdatedField(g, f, id, updated, step, at + 1 != steps);
    if checked != Error.none { return neverVal(), checked; }
    return updated, Error.none;
}
recursive fn updateStep(g: Generator&, f: Fn&, id: u32, value: Val, at: i64) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let info = m.updateInfo(id);
    let selectors = m.updateSelectors(id);
    let path = m.updatePath(id);
    let steps = max(selectors.len, path.len);
    if at == steps {
        bindPut(g, f, info.self_binding, value);
        let da_self_mark = f.direct_arrays_len;
        if info.self_binding != 0 && tagOf(g, value.ty) == wasmty::Tag.array && value.len >= 2 {
            let da_si = findDirectArrayBySlot(f, w(g, value, 0));
            if da_si >= 0 {
                let da = f.direct_arrays[da_si];
                recordDirectArray(f, info.self_binding, da.slot_local, da.base, da.len_local, da.length, da.elem_ty, da.step, da.scalar_packed, da.pack_lo, da.pack_hi, da.static_addr, da.soa_idx);
            }
        }
        if info.self_binding != 0 && !bindingCaptured(g, f, info.self_binding) {
            if !squid_check_storage_types::isShared(m.types, m.binding(info.self_binding).ty) {
                recordOwnedField(g, f, m, info.root, value);
            }
            if at == 0 {
                let rb = localRef(m, info.root);
                if f.reuse_block != 0 && value.len == 1 && f.reuse_block == w(g, value, 0) && f.reuse_ty == value.ty && consumeReuseNode(f, id) {
                    var bflags: u32 = if f.reuse_preexisting { UNIQUE_BOXED_PREEXISTING } else { 0 };
                    if f.reuse_check_path { bflags |= UNIQUE_BOXED_CHECK_PATH; }
                    f.reuse_block = 0;
                    f.reuse_preexisting = false;
                    f.reuse_check_path = false;
                    intmap::put(g.s.map_pool, f.unique_boxed, info.self_binding, (f.loop_depth + 1) | bflags);
                }
                if !(g.s.has_rt && mayFork(g, f)) && rb != 0 && isUniqueOwned(g, f, rb) && ownedTotalUses(g, f, rb) == 1 && !bindingCaptured(g, f, rb) {
                    intmap::put(g.s.map_pool, f.unique_owned, info.self_binding, f.loop_depth + 1);
                }
            }
        }
        let saved_rhs_node = f.boxed_update_rhs_node;
        if info.value != 0 && !typeHoldsClosure(g, f, value.ty, 0) {
            f.boxed_update_rhs_node = info.value;
        } else {
            f.boxed_update_rhs_node = 0;
        }
        let replacement, error = stmt(g, f, info.value);
        f.boxed_update_rhs_node = saved_rhs_node;
        if f.direct_arrays_len > da_self_mark { f.direct_arrays_len = da_self_mark; }
        if error != Error.none || replacement.ty == wasmty::never { return replacement, error; }
        if replacement.ty != value.ty && reflectiveUpdate(selectors) {
            return neverVal(), g.fail(m, id, "comptime update changes the selected field's type");
        }
        return replacement, Error.none;
    }
    if selectors.len != 0 && selectors[at].kind == core::UpdateKind.index { return indexedUpdate(g, f, id, value, at); }
    var step = default<core::UpdateStep>();
    if selectors.len != 0 { step = selectors[at]; } else { step.projection = path[at]; }
    let name, has_name = updateFieldName(g, f, m, step);
    if step.kind == core::UpdateKind.comptime_field && has_name {
        if isOpaqueOutsideUnit(g, m, value.ty) {
            return neverVal(), g.failCode(m, id, squid_check_diagnostic_code::Code.type_mismatch, "opaque type representation cannot be reflected outside its defining module");
        }
        let frame = f.comptime_frames[findComptimeFrame(f, step.projection)];
        if !matchesComptimeFieldType(g, f, m, step.result_type, frame.field_ty) {
            return neverVal(), g.fail(m, id, "comptime update has the wrong field type");
        }
        if tagOf(g, value.ty) == wasmty::Tag.tuple {
            if frame.target_ty != value.ty {
                return neverVal(), g.fail(m, id, "comptime update has the wrong tuple type");
            }
            let position = frame.index as i64;
            let old, error = tupleItem(g, f, value, position, id);
            if error != Error.none { return old, error; }
            let replacement, error = updateAt(g, f, id, old, at + 1);
            if error != Error.none || replacement.ty == wasmty::never {
                return replacement, error;
            }
            let values = g.reserveVals(g.types.tupleItems(value.ty).len);
            for item in 0..values.len {
                if item == position {
                    g.s.vals[values.start + item] = replacement;
                } else {
                    let retained, error = tupleItem(g, f, value, item, id);
                    if error != Error.none { return retained, error; }
                    g.s.vals[values.start + item] = retained;
                }
            }
            return packProduct(g, f, id, value.ty, values);
        }
    }
    if !has_name { return neverVal(), g.fail(m, id, "updated field without a spelling"); }
    let boxed, error = isBoxed(g, f, value.ty, id);
    if error != Error.none { return neverVal(), error; }
    if boxed { return updateBoxed(g, f, id, value, name, at); }
    var record = value;
    var wrapped = false;
    if g.types.node(value.ty).tag == wasmty::Tag.nominal {
        let is_pk, pk_bytes, pk_err = g.types.packedBitfieldCarrier(value.ty);
        if pk_err != Error.none { return neverVal(), g.typeFailure(m, id); }
        if is_pk {
            let cases, cerr = g.types.variants(value.ty);
            if cerr != Error.none { return neverVal(), g.typeFailure(m, id); }
            let payload_ty = g.types.variant_payloads[cases.payloads];
            let pos = g.types.findField(payload_ty, name);
            if pos < 0 { return neverVal(), g.fail(m, id, "updated field missing"); }
            let fty = g.types.recordField(payload_ty, pos).ty;
            let bslot = g.types.meta[value.ty].packed_bit_slot;
            let bf = g.types.packed_bit_fields[(bslot.start as i64) + pos];
            let cwide = pk_bytes == 8;
            let old_val, eerr = emitExtractBitField(g, f, w(g, value, 0), cwide, bf, fty, id);
            if eerr != Error.none { return neverVal(), eerr; }
            let repl, rerr = updateAt(g, f, id, old_val, at + 1);
            if rerr != Error.none { return repl, rerr; }
            if repl.ty == wasmty::never { return repl, Error.none; }
            let out_loc = emitUpdateBitFieldWord(g, f, w(g, value, 0), cwide, bf, repl);
            return valOf1(g, value.ty, out_loc), Error.none;
        }
        let cases, error = g.types.variants(value.ty);
        if error != Error.none { return neverVal(), g.typeFailure(m, id); }
        if cases.len != 1 { return sharedFieldUpdate(g, f, id, value, cases, name, at); }
        let unwrapped, error = unwrapVariant(g, f, value, g.types.variant_tags[cases.tags], id);
        if error != Error.none { return neverVal(), error; }
        record = unwrapped;
        wrapped = true;
    }
    let updated, error = updateField(g, f, id, record, name, at);
    if error != Error.none { return updated, error; }
    if updated.ty == wasmty::never { return updated, Error.none; }
    if wrapped { return Val { value.ty, updated.start, updated.len }, Error.none; }
    return updated, Error.none;
}
// A field several constructors declare, updated in whichever the value holds;
// other constructors trap.
recursive fn sharedFieldUpdate(g: Generator&, f: Fn&, id: u32, value: Val, cases: wasmty::Variants, name: u32, at: i64) -> Val, Error {
    let result, error = fresh(g, f, value.ty, id);
    if error != Error.none { return result, error; }
    let vtag = local32(g, f);
    let terr = emitValueTag(g, f, value, id);
    if terr != Error.none { return neverVal(), terr; }
    lset(g, vtag);
    let exit = open(g, f, OP_block);
    var covered: i64 = 0;
    for case_at in 0..(cases.len as i64) {
        let payload_ty = g.types.variant_payloads[cases.payloads + case_at];
        if tagOf(g, payload_ty) == wasmty::Tag.record && g.types.findField(payload_ty, name) >= 0 { covered += 1; }
    }
    let all_covered = covered == (cases.len as i64) && covered > 0;
    var emitted: i64 = 0;
    for case_at in 0..(cases.len as i64) {
        let tag = g.types.variant_tags[cases.tags + case_at];
        let payload_ty = g.types.variant_payloads[cases.payloads + case_at];
        if tagOf(g, payload_ty) != wasmty::Tag.record || g.types.findField(payload_ty, name) < 0 { continue; }
        emitted += 1;
        let is_final = all_covered && emitted == covered;
        var next: u32 = 0;
        if !is_final {
            next = open(g, f, OP_block);
            lget(g, vtag);
            i32Const(g, tag);
            op(g, OP_i32_ne);
            br(g, f, OP_br_if, next);
        }
        let unwrapped, error = unwrapVariant(g, f, value, tag, id);
        if error != Error.none { return neverVal(), error; }
        let pboxed, pberr = isBoxed(g, f, unwrapped.ty, id);
        if pberr != Error.none { return neverVal(), pberr; }
        var updated = neverVal();
        if pboxed {
            let u, uerr = updateBoxed(g, f, id, unwrapped, name, at);
            if uerr != Error.none { return u, uerr; }
            updated = u;
        } else {
            let u, uerr = updateField(g, f, id, unwrapped, name, at);
            if uerr != Error.none { return u, uerr; }
            updated = u;
        }
        if updated.ty != wasmty::never {
            let wrapped, error = wrapVariant(g, f, value.ty, tag, updated, id);
            if error != Error.none { return neverVal(), error; }
            let copied = copy(g, f, wrapped, result, id);
            if copied != Error.none { return neverVal(), copied; }
            if !is_final { br(g, f, OP_br, exit); }
        }
        if !is_final { close(g, f); }
    }
    if !all_covered { op(g, OP_unreachable_); }
    close(g, f);
    return result, Error.none;
}
// Record `record` with field `name` replaced by the rest of the update.
recursive fn updateField(g: Generator&, f: Fn&, id: u32, record: Val, name: u32, at: i64) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let position = g.types.findField(record.ty, name);
    if position < 0 { return neverVal(), g.fail(m, id, "updated field missing"); }
    let start, len, error = fieldSlice(g, f, record.ty, position, id);
    if error != Error.none { return neverVal(), error; }
    let old = Val { g.types.recordField(record.ty, position).ty, record.start + start, len };
    let replacement, error = updateAt(g, f, id, old, at + 1);
    if error != Error.none { return replacement, error; }
    if replacement.ty == wasmty::never { return replacement, Error.none; }
    let words_start = g.s.words.len as u32;
    for index in 0..(start as i64) { let word = g.s.words[record.start + index]; g.s.words.push(word); }
    for index in 0..(replacement.len as i64) { let word = g.s.words[replacement.start + index]; g.s.words.push(word); }
    for index in ((start + len) as i64)..(record.len as i64) { let word = g.s.words[record.start + index]; g.s.words.push(word); }
    let count = (g.s.words.len as u32) - words_start;
    var ty = record.ty;
    if replacement.ty != old.ty {
        let shape = g.types.node(record.ty);
        var fields: wasmty::Field[>..<] = [];
        for index in 0..(shape.b as i64) { fields.push(g.types.recordField(record.ty, index)); }
        fields[position].ty = replacement.ty;
        let made, error = g.types.record(fields[..]);
        if error != Error.none { return neverVal(), error; }
        ty = made;
    }
    return Val { ty, words_start, count }, Error.none;
}

// Word offset and width of record field `index` of `ty`.
fn fieldSlice(g: Generator&, f: const Fn&, ty: Ty, index: i64, id: u32) -> u32, u32, Error {
    let start, width, error = g.types.recordFieldWordSlice(ty, index);
    if error != Error.none { return 0, 0, g.typeFailure(g.units[f.unit - 1], id); }
    return start, width, Error.none;
}
// A slot of `ordered` in product() that no field has filled.
let absent_ty: Ty = 0xffffffff;

// A field path must resolve entirely inside a bound value. No indexing,
// cells, handler state, variable variants or user-defined methods.
fn wireField(g: Generator&, f: const Fn&, m: const Module&, id: u32) -> u32, Val, u32, Ty {
    var path: u32[8] = [0; 8];
    var depth: i64 = 0;
    var root = id;
    while depth < path.len && m.node(root).tag == core::Tag.project {
        path[depth] = root;
        depth += 1;
        root = m.node(root).a;
    }
    let b = localRef(m, root);
    if depth == 0 || b == 0 || handlerStateRoot(g, f, m, root) != 0 { return 0, Val {}, 0, 0; }
    let _, cell = withCellType(g, f, b);
    let value, known = bindGet(g, f, b);
    if cell || !known { return 0, Val {}, 0, 0; }
    let off, ty, ok = resolveInlineProjectionChain(g, m, value.ty, path, depth);
    if !ok { return 0, Val {}, 0, 0; }
    return b, value, off, ty;
}

fn wireWindow(g: Generator&, f: Fn&, ids: const u32[:], lanes: u32[4]&) -> u32, u32, Ty, bool {
    let m .= g.units[f.unit - 1];
    var base: u32 = 0;
    var owner: u32 = 0;
    var offset: u32 = 0xffffffff;
    var bytes: u32 = 0;
    var elem: Ty = 0;
    if ids.len != 4 { return 0, 0, 0, false; }
    for id, lane in ids {
        let binding, box, off, ty = wireField(g, f, m, id);
        if binding == 0 || box.len != 1 || !wireWord(ty) || isProjectedLoopRow(g, f, binding) { return 0, 0, 0, false; }
        if lane == 0 {
            let boxed, err = g.types.boxed(box.ty);
            if err != Error.none || !boxed { return 0, 0, 0, false; }
            base = w(g, box, 0);
            owner = binding;
            elem = ty;
            let size, err = g.types.blockBytes(box.ty);
            if err != Error.none || size < 16 { return 0, 0, 0, false; }
            bytes = size;
        } else if binding != owner || w(g, box, 0) != base || ty != elem {
            return 0, 0, 0, false;
        }
        offset = min(offset, off);
        lanes[lane] = off;
    }
    // A broadcast near the end of the box can still overrun its allocation.
    if offset > bytes - 16 { return 0, 0, 0, false; }
    for i in 0..4 {
        let delta = lanes[i] - offset;
        if delta > 12 || (delta & 3) != 0 { return 0, 0, 0, false; }
        lanes[i] = delta / 4;
    }
    return base, offset, elem, true;
}

fn wireProjections(g: Generator&, f: Fn&, ids: const u32[:]) -> Val, bool {
    var lanes: u32[4] = [0; 4];
    let base, offset, elem, ok = wireWindow(g, f, ids, lanes);
    if !ok { return Val {}, false; }
    let group = wireLoad(g, f, base, offset, elem, elem == wasmty::f32_, 0);
    // Keep aliases to the captured lanes. ensureV128 emits a single shuffle
    // for a vector consumer, while a scalar consumer can use its lane directly.
    let first = w(g, group, 0);
    for lane, i in lanes { g.s.words[group.start + i] = first + lane; }
    return group, true;
}

// Keep each field available separately for immediate tuple consumers.
recursive fn emitProductFields(g: Generator&, f: Fn&, id: u32, elide_nan: bool = false) -> Vals, Error {
    let children = g.units[f.unit - 1].children(id);
    let values = g.reserveVals(children.len);
    var end: i64 = 0;
    for child, at in children {
        if at < end { continue; }
        if at + 4 <= children.len && g.units[f.unit - 1].node(child).tag == core::Tag.project {
            let group, loaded = wireProjections(g, f, children[at..at + 4]);
            if loaded {
                for lane in 0..4 {
                    g.s.vals[values.start + at + lane] = Val { group.ty, group.start + (lane as u32), 1 };
                }
                end = at + 4;
                continue;
            }
        }
        if elide_nan { f.elide_f32_nan_node = child; }
        let value, error = fieldValue(g, f, child);
        f.elide_f32_nan_node = 0;
        if error != Error.none { return Vals {}, error; }
        g.s.vals[values.start + at] = value;
    }
    return values, Error.none;
}

fn boxedTupleLiteral(g: Generator&, f: const Fn&, id: u32) -> bool {
    let m .= g.units[f.unit - 1];
    if m.node(id).tag != core::Tag.product || m.types.node(m.typeOf(id)).tag != types::Tag.product { return false; }
    let ty, known = lowerInEnv(g, m, m.typeOf(id), f.env);
    if !known { return false; }
    let boxed, error = g.types.boxed(ty);
    if error != Error.none || !boxed { return false; }
    // Packing normally copies the bytes of boxed fields. Keep that snapshot
    // when the fields themselves have storage rather than register words.
    let count = g.types.tupleItems(ty).len;
    for at in 0..count {
        let field = g.types.tupleItems(ty)[at];
        let field_boxed, error = g.types.boxed(field);
        if error != Error.none || field_boxed { return false; }
    }
    return true;
}

recursive fn product(g: Generator&, f: Fn&, id: u32, elide_nan: bool = false) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    let values, emit_error = emitProductFields(g, f, id, elide_nan);
    if emit_error != Error.none { return neverVal(), emit_error; }
    // The literal's type, or the one its fields' values give it.
    var ty, error = g.types.lower(m, m.typeOf(id), f.env);
    if error != Error.none {
        let derived, error = productType(g, f, id, values);
        if error != Error.none { return neverVal(), error; }
        ty = derived;
    }
    let shape = g.types.node(ty);
    if shape.tag == wasmty::Tag.record {
        let ordered = g.reserveVals(shape.b);
        for at in 0..(shape.b as i64) { g.s.vals[ordered.start + at] = Val { ty: absent_ty }; }
        let source = m.types.node(m.typeOf(id));
        if source.tag != types::Tag.record { return neverVal(), g.fail(m, id, "record literal without a record type"); }
        for index in 0..(values.len as i64) {
            var destination = index;
            if n.tag == core::Tag.record { destination = m.recordDestinations(id)[index]; }
            let field = m.types.recordField(source, destination);
            let fname, has_fname = g.types.fieldNameOf(m, field.name, true);
            if !has_fname { return neverVal(), g.fail(m, id, "record field without a spelling"); }
            let position = g.types.findField(ty, fname);
            if position < 0 { return neverVal(), g.fail(m, id, "record field missing from its type"); }
            g.s.vals[ordered.start + position] = g.s.vals[values.start + index];
        }
        return packProduct(g, f, id, ty, ordered);
    }
    return packProduct(g, f, id, ty, values);
}

// `values` follows the canonical field order for records.
recursive fn recordWritableUnboxedFields(g: Generator&, f: Fn&, ptr: u32, base_off: u32, val: Val, depth: i64 = 0) {
    if depth > 4 || val.len == 0 || val.ty <= wasmty::never { return; }
    let tag = tagOf(g, val.ty);
    if isMutableOwnerTag(tag) {
        if knownMutable(g, f, val) { recordWritableField(g, f, ptr, base_off, val.ty); }
        return;
    }
    if tag != wasmty::Tag.record && tag != wasmty::Tag.tuple && tag != wasmty::Tag.nominal { return; }
    let boxed, berr = g.types.boxed(val.ty);
    if berr != Error.none { return; }
    if boxed {
        if val.len == 1 && boxHasWritableFacts(f, w(g, val, 0)) {
            let _ = transferBoxedWritableFacts(f, w(g, val, 0), ptr, val.ty, base_off);
        }
        return;
    }
    if tag == wasmty::Tag.nominal {
        let is_pk, _, pk_err = g.types.packedBitfieldCarrier(val.ty);
        if pk_err != Error.none || is_pk { return; }
        let cases, cerr = g.types.variants(val.ty);
        if cerr != Error.none || cases.len != 1 { return; }
        let outlined, oerr = g.types.variantOutlined(val.ty, 0);
        if oerr != Error.none || outlined { return; }
        let payload = g.types.variant_payloads[cases.payloads];
        let lay, lerr = g.types.layout(payload);
        if lerr != Error.none || lay.len != (val.len as i64) { return; }
        recordWritableUnboxedFields(g, f, ptr, base_off, Val { payload, val.start, val.len }, depth + 1);
        return;
    }
    if tag == wasmty::Tag.record {
        let rn = g.types.node(val.ty);
        var woff: u32 = 0;
        for i in 0..(rn.b as i64) {
            let fty = g.types.recordField(val.ty, i).ty;
            let flay, ferr = g.types.layout(fty);
            if ferr != Error.none { return; }
            let flen = flay.len as u32;
            if woff + flen > val.len { return; }
            if flen != 0 {
                let foff, oerr = g.types.recordFieldByteOffset(val.ty, i);
                if oerr == Error.none {
                    recordWritableUnboxedFields(g, f, ptr, base_off + foff, Val { fty, val.start + woff, flen }, depth + 1);
                }
            }
            woff += flen;
        }
        return;
    }
    let tn = g.types.node(val.ty);
    var woff: u32 = 0;
    for i in 0..(tn.b as i64) {
        let ety = g.types.words[tn.a + i];
        let elay, eerr = g.types.layout(ety);
        if eerr != Error.none { return; }
        let elen = elay.len as u32;
        if woff + elen > val.len { return; }
        if elen != 0 {
            let eoff, oerr = g.types.tupleItemByteOffset(val.ty, i);
            if oerr == Error.none {
                recordWritableUnboxedFields(g, f, ptr, base_off + eoff, Val { ety, val.start + woff, elen }, depth + 1);
            }
        }
        woff += elen;
    }
}
fn packProduct(g: Generator&, f: Fn&, id: u32, ty: Ty, values: Vals) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let shape = g.types.node(ty);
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
    match shape.tag {
        unit => { return unitVal(), Error.none; },
        tuple => {
            for index in 0..(values.len as i64) {
                let value = g.s.vals[values.start + index];
                if boxed {
                    let offset, error = itemOffset(g, f, ty, index, id);
                    if error != Error.none { s.scratch.resize(mark); return neverVal(), error; }
                    let written = writeFlat(g, f, memory_block, offset, value, id);
                    if written != Error.none { s.scratch.resize(mark); return neverVal(), written; }
                    recordWritableUnboxedFields(g, f, memory_block, offset, value, 0);
                } else {
                    for at in 0..(value.len as i64) { s.scratch.push(g.s.words[value.start + at]); }
                }
            }
        },
        record => {
            for index in 0..(values.len as i64) {
                let value = g.s.vals[values.start + index];
                if value.ty == absent_ty { s.scratch.resize(mark); return neverVal(), g.fail(m, id, "record literal misses a field"); }
                if boxed {
                    let offset, error = fieldOffset(g, f, ty, index, id);
                    if error != Error.none { s.scratch.resize(mark); return neverVal(), error; }
                    let written = writeFlat(g, f, memory_block, offset, value, id);
                    if written != Error.none { s.scratch.resize(mark); return neverVal(), written; }
                    recordWritableUnboxedFields(g, f, memory_block, offset, value, 0);
                } else {
                    for at in 0..(value.len as i64) { s.scratch.push(g.s.words[value.start + at]); }
                }
            }
        },
        _ => {
            g.failOpen(m, id);
            g.put("product of type ");
            g.put(wasmty::tagName(shape.tag));
            return neverVal(), g.failClose();
        },
    }
    if boxed { s.scratch.resize(mark); return valOf1(g, ty, memory_block), Error.none; }
    let start = g.s.words.len as u32;
    let count = (s.scratch.len - mark) as u32;
    for at in mark..s.scratch.len { let word = s.scratch[at]; g.s.words.push(word); }
    s.scratch.resize(mark);
    return Val { ty, start, count }, Error.none;
}

// A literal's field value: a reference here may be a trap closure.
recursive fn fieldValue(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let previous = f.field_value;
    f.field_value = g.units[f.unit - 1].node(id).tag == core::Tag.reference;
    let value, error = expr(g, f, id);
    f.field_value = previous;
    return value, error;
}
fn productType(g: Generator&, f: Fn&, id: u32, values: Vals) -> Ty, Error {
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    let source = m.types.node(m.typeOf(id));
    if source.tag == types::Tag.product {
        var items: Ty[>..<] = [];
        for at in 0..(values.len as i64) { items.push(g.s.vals[values.start + at].ty); }
        return g.types.tuple(items[..]);
    }
    if source.tag != types::Tag.record || n.tag != core::Tag.record { return 0, g.typeFailure(m, id); }
    var fields: wasmty::Field[>..<] = [];
    let destinations = m.recordDestinations(id);
    for at in 0..(values.len as i64) {
        let fname, has_fname = g.types.fieldNameOf(m, m.types.recordField(source, destinations[at]).name, true);
        if !has_fname { return 0, g.typeFailure(m, id); }
        fields.push(wasmty::Field { fname, g.s.vals[values.start + at].ty });
    }
    let ty, error = g.types.record(fields[..]);
    if error != Error.none { return 0, error; }
    refine(g, f, m.typeOf(id), ty);
    return ty, Error.none;
}
fn hasConstructorInvariants(g: const Generator&, m: const Module&, core_ty: u32, ctor_tag: u32) -> bool {
    if core_ty == 0 { return false; }
    var tn = m.types.node(core_ty);
    if tn.tag == types::Tag.usage { tn = m.types.node(tn.a); }
    if tn.tag != types::Tag.nominal { return false; }
    let unit = if tn.a == 0 { m.unit } else { tn.a };
    let found = declaredInvariants(g, unit, tn.b);
    if found.unit == 0 { return false; }
    for inv in g.units[found.unit - 1].invariants {
        if inv.nominal_index == found.nominal && inv.ctor_tag == ctor_tag { return true; }
    }
    return false;
}

fn invariantLocal(g: Generator&, f: Fn&, du: const Module&, core_rec: types::Node, payload: Val, slot: u32, is_len: bool, id: u32) -> u32, Error {
    let sym = du.types.recordField(core_rec, slot).name;
    let fname, has_fn = g.types.fieldNameOf(du, sym, true);
    if !has_fn { return 0, g.fail(g.units[f.unit - 1], id, "invariant field spelling missing"); }
    let pos = g.types.findField(payload.ty, fname);
    if pos < 0 { return 0, g.fail(g.units[f.unit - 1], id, "invariant field missing on payload"); }
    let fval, ferr = cachedRecordField(g, f, payload, pos, id);
    if ferr != Error.none { return 0, ferr; }
    if is_len { return lengthOf(g, f, fval, id); }
    return scalarLocal(g, f, fval, id);
}
fn emitInvariantTermI64(g: Generator&, f: Fn&, du: const Module&, core_rec: types::Node, payload: Val, slot: u32, is_len: bool, const_val: u32, id: u32) -> Error {
    if slot == 0xffffffff {
        i64Const(g, const_val as i64);
        return Error.none;
    }
    let loc, err = invariantLocal(g, f, du, core_rec, payload, slot, is_len, id);
    if err != Error.none { return err; }
    lget(g, loc);
    op(g, OP_i64_extend_i32_u);
    return Error.none;
}

// The declaration of a nominal type with checked invariants, or unit 0.
struct InvariantOwner { unit: u32 = 0, nominal: u32 = 0 }
fn invariantOwner(g: const Generator&, ty: Ty) -> InvariantOwner {
    if tagOf(g, ty) != wasmty::Tag.nominal { return InvariantOwner {}; }
    let identity = g.types.nominalIdentity(ty);
    return declaredInvariants(g, identity.unit, identity.decl);
}
fn declaredInvariants(g: const Generator&, unit: u32, decl: u32) -> InvariantOwner {
    if unit == 0 || unit == 0xffffffff || !g.hasUnit(unit) { return InvariantOwner {}; }
    let owner .= g.units[unit - 1];
    if owner.invariants.len == 0 { return InvariantOwner {}; }
    for nominal, at in owner.nominals {
        if at == 0 || nominal.identity.decl != decl || (nominal.identity.unit != 0 && nominal.identity.unit != unit) { continue; }
        for inv in owner.invariants {
            if inv.nominal_index == (at as u32) { return InvariantOwner { unit, at as u32 }; }
        }
        return InvariantOwner {};
    }
    return InvariantOwner {};
}
// Whether `inv` reads the field `name`. A change that keeps an array's length
// cannot break an invariant that only reads the length.
fn readsField(g: Generator&, owner: const Module&, record: types::Node, inv: core::Invariant, name: u32, keeps_length: bool) -> bool {
    return readsSlot(g, owner, record, inv.lhs_slot, inv.lhs_is_len, name, keeps_length) ||
        readsSlot(g, owner, record, inv.rhs1_slot, inv.rhs1_is_len, name, keeps_length) ||
        readsSlot(g, owner, record, inv.rhs2_slot, inv.rhs2_is_len, name, keeps_length);
}
fn readsSlot(g: Generator&, owner: const Module&, record: types::Node, slot: u32, is_len: bool, name: u32, keeps_length: bool) -> bool {
    if slot == 0xffffffff || (is_len && keeps_length) { return false; }
    let field, named = g.types.fieldNameOf(owner, owner.types.recordField(record, slot).name, true);
    return named && field == name;
}
const every_field: u32 = 0xffffffff;
const no_flag: u32 = 0xffffffff;
// Consumes a condition: when it holds, traps or sets the local `failed`.
fn rejectValue(g: Generator&, f: Fn&, id: u32, failed: u32) {
    if failed == no_flag { trapBounds(g, f, id); return; }
    let opened = open(g, f, OP_if_);
    i32Const(g, 1);
    lset(g, failed);
    close(g, f);
}
// Only the constructor emitter supplies a payload expression. Other
// callers (notably flat unpacking) can have unrelated diagnostic IDs.
fn invariantInput(g: Generator&, m: const Module&, payload: u32, declared: u32, name: u32) -> u32 {
    let n = m.node(payload);
    if n.ty == types::f32_type { return payload; }
    if n.tag != core::Tag.record && n.tag != core::Tag.product { return 0; }
    let record = m.types.node(if n.tag == core::Tag.record { n.ty } else { declared });
    if record.tag != types::Tag.record { return 0; }
    for child, at in m.children(payload) {
        let slot = if n.tag == core::Tag.record { m.recordDestinations(payload)[at] } else { at as u32 };
        if slot >= record.b { return 0; }
        let field, named = g.types.fieldNameOf(m, m.types.recordField(record, slot).name, true);
        if named && field == name { return child; }
    }
    return 0;
}
fn emitFloatInvariant(g: Generator&, f: Fn&, inv: core::Invariant, loc: u32, id: u32, failed: u32) {
    lget(g, loc);
    if inv.cmp_op == squid_parse_ast::inv_range {
        f32Const(g, inv.rhs1_const);
        op(g, OP_f32_ge);
        lget(g, loc);
        f32Const(g, inv.rhs2_const);
        op(g, OP_f32_le);
        op(g, OP_i32_and);
    } else {
        op(g, OP_f32_abs);
        f32Const(g, if inv.cmp_op == squid_parse_ast::inv_finite { 0x7f7fffff } else { inv.rhs1_const });
        op(g, OP_f32_le);
    }
    // Negate success so unordered values also fail.
    op(g, OP_i32_eqz);
    rejectValue(g, f, id, failed);
}
// Traps, or sets `failed`, unless `payload` satisfies the invariants of the constructor `tag` of
// `ty`, or only those that read the field `name`.
fn checkInvariants(
    g: Generator&,
    f: Fn&,
    ty: Ty,
    ctor_tag: u32,
    payload: Val,
    id: u32,
    name: u32 = every_field,
    keeps_length: bool = false,
    failed: u32 = no_flag,
    source: u32 = 0,
) -> Error {
    let found = invariantOwner(g, ty);
    if found.unit == 0 { return Error.none; }
    let def_nom = found.nominal;
    let du .= g.units[found.unit - 1];
    let ctors = du.nominalConstructors(def_nom);
    if (ctor_tag as i64) >= ctors.len { return Error.none; }
    let core_rec = du.types.node(du.constructor(ctors[ctor_tag]).payload);
    if core_rec.tag != types::Tag.record { return Error.none; }
    var fields = payload;
    if tagOf(g, fields.ty) != wasmty::Tag.record {
        // A constructor used as a function takes its only field as it is.
        let cases, error = g.types.variants(ty);
        if error != Error.none { return g.typeFailure(g.units[f.unit - 1], id); }
        let position, error = variantPosition(g, f, cases, ctor_tag, id);
        if error != Error.none { return error; }
        fields.ty = g.types.variant_payloads[cases.payloads + position];
        if tagOf(g, fields.ty) != wasmty::Tag.record || g.types.node(fields.ty).b != 1 || g.types.recordField(fields.ty, 0).ty != payload.ty {
            return g.fail(g.units[f.unit - 1], id, "invariant needs the constructor's record");
        }
    }
    for inv in du.invariants {
        if inv.nominal_index != def_nom || inv.ctor_tag != ctor_tag { continue; }
        if name != every_field && !readsField(g, du, core_rec, inv, name, keeps_length) { continue; }
        if core::isFloatInvariant(inv) {
            let m .= g.units[f.unit - 1];
            var input: u32 = 0;
            if source != 0 {
                let sym = du.types.recordField(core_rec, inv.lhs_slot).name;
                let field, named = g.types.fieldNameOf(du, sym, true);
                if named { input = invariantInput(g, m, source, m.constructor(m.node(id).a).payload, field); }
            } else if name != every_field && !keeps_length && m.node(id).tag == core::Tag.update {
                input = m.updateInfo(id).value;
            }
            if input != 0 && m.typeOf(input) == types::f32_type {
                let r = rangeF32(g, f, m, input);
                let limit = invariantRangeF32(inv, true);
                if isBoundedFiniteF32(r) && r.lo >= limit.lo && r.hi <= limit.hi { continue; }
            }
            let loc, error = invariantLocal(g, f, du, core_rec, fields, inv.lhs_slot, false, id);
            if error != Error.none { return error; }
            emitFloatInvariant(g, f, inv, loc, id, failed);
            continue;
        }
        if inv.cmp_op == 7 {
            let e_lhs = emitInvariantTermI64(g, f, du, core_rec, fields, inv.lhs_slot, inv.lhs_is_len, inv.lhs_const, id);
            if e_lhs != Error.none { return e_lhs; }
            let lhs_loc = local(g, f, VT_i64);
            lset(g, lhs_loc);
            lget(g, lhs_loc);
            lget(g, lhs_loc);
            i64Const(g, 1);
            if inv.rhs1_const == 1 { op(g, OP_i64_add); } else { op(g, OP_i64_sub); }
            op(g, OP_i64_and);
            i64Const(g, 0);
            op(g, OP_i64_ne);
            rejectValue(g, f, id, failed);
            continue;
        }
        // Equality of two zero-extended U32s is just equality of their
        // original words. Resolve both first, including owner checks.
        if inv.cmp_op == 1 && inv.rhs_op == 0 && inv.lhs_slot != 0xffffffff && inv.rhs1_slot != 0xffffffff {
            let rhs, re = invariantLocal(g, f, du, core_rec, fields, inv.rhs1_slot, inv.rhs1_is_len, id);
            if re != Error.none { return re; }
            let lhs, le = invariantLocal(g, f, du, core_rec, fields, inv.lhs_slot, inv.lhs_is_len, id);
            if le != Error.none { return le; }
            if lhs != rhs {
                lget(g, lhs);
                lget(g, rhs);
                op(g, OP_i32_ne);
                rejectValue(g, f, id, failed);
            }
            continue;
        }
        let e_r1 = emitInvariantTermI64(g, f, du, core_rec, fields, inv.rhs1_slot, inv.rhs1_is_len, inv.rhs1_const, id);
        if e_r1 != Error.none { return e_r1; }
        let r1_loc = local(g, f, VT_i64);
        lset(g, r1_loc);
        var rhs_loc = r1_loc;
        if inv.rhs_op != 0 {
            let e_r2 = emitInvariantTermI64(g, f, du, core_rec, fields, inv.rhs2_slot, inv.rhs2_is_len, inv.rhs2_const, id);
            if e_r2 != Error.none { return e_r2; }
            let r2_loc = local(g, f, VT_i64);
            lset(g, r2_loc);
            if inv.rhs_op == 2 {
                // Subtraction underflow fails the invariant immediately.
                lget(g, r1_loc);
                lget(g, r2_loc);
                op(g, OP_i64_lt_u);
                rejectValue(g, f, id, failed);
                lget(g, r1_loc);
                lget(g, r2_loc);
                op(g, OP_i64_sub);
            } else if inv.rhs_op == 1 {
                lget(g, r1_loc);
                lget(g, r2_loc);
                op(g, OP_i64_add);
            } else if inv.rhs_op == 3 {
                lget(g, r1_loc);
                lget(g, r2_loc);
                op(g, OP_i64_mul);
            } else {
                lget(g, r1_loc);
                lget(g, r2_loc);
                op(g, OP_i64_add);
                i64Const(g, inv.rhs2_shift as i64);
                op(g, OP_i64_shr_u);
            }
            rhs_loc = local(g, f, VT_i64);
            lset(g, rhs_loc);
        }
        if inv.cmp_op == 8 || inv.cmp_op == 9 {
            let sym = du.types.recordField(core_rec, inv.lhs_slot).name;
            let fname, has_fn = g.types.fieldNameOf(du, sym, true);
            if !has_fn { return g.fail(g.units[f.unit - 1], id, "invariant field spelling missing"); }
            let pos = g.types.findField(fields.ty, fname);
            if pos < 0 { return g.fail(g.units[f.unit - 1], id, "invariant field missing on payload"); }
            let col_val, ferr = recordField(g, f, fields, pos, id);
            if ferr != Error.none { return ferr; }
            let len_loc, lerr = lengthOf(g, f, col_val, id);
            if lerr != Error.none { return lerr; }
            let idx_loc = local32(g, f);
            i32Const(g, 0);
            lset(g, idx_loc);
            let done_b = open(g, f, OP_block);
            let loop_b = open(g, f, OP_loop);
            lget(g, idx_loc);
            lget(g, len_loc);
            op(g, OP_i32_ge_u);
            br(g, f, OP_br_if, done_b);
            let elem_val, rerr = readElement(g, f, col_val, idx_loc, id, 0, false, true);
            if rerr != Error.none { return rerr; }
            let eloc, serr = scalarLocal(g, f, elem_val, id);
            if serr != Error.none { return serr; }
            lget(g, eloc);
            op(g, OP_i64_extend_i32_u);
            lget(g, rhs_loc);
            if inv.cmp_op == 8 { op(g, OP_i64_ge_u); } else { op(g, OP_i64_gt_u); }
            rejectValue(g, f, id, failed);
            lget(g, idx_loc);
            i32Const(g, 1);
            op(g, OP_i32_add);
            lset(g, idx_loc);
            br(g, f, OP_br, loop_b);
            close(g, f);
            close(g, f);
            continue;
        }
        let e_lhs = emitInvariantTermI64(g, f, du, core_rec, fields, inv.lhs_slot, inv.lhs_is_len, inv.lhs_const, id);
        if e_lhs != Error.none { return e_lhs; }
        let lhs_loc = local(g, f, VT_i64);
        lset(g, lhs_loc);
        lget(g, lhs_loc);
        lget(g, rhs_loc);
        if inv.cmp_op == 1 { op(g, OP_i64_eq); }
        else if inv.cmp_op == 2 { op(g, OP_i64_ne); }
        else if inv.cmp_op == 3 { op(g, OP_i64_lt_u); }
        else if inv.cmp_op == 4 { op(g, OP_i64_le_u); }
        else if inv.cmp_op == 5 { op(g, OP_i64_gt_u); }
        else { op(g, OP_i64_ge_u); }
        op(g, OP_i32_eqz);
        rejectValue(g, f, id, failed);
    }
    return Error.none;
}

// Checks `value` again after its field `step` changed.
fn checkUpdatedField(g: Generator&, f: Fn&, id: u32, value: Val, step: core::UpdateStep, nested_element: bool = false) -> Error {
    if step.kind == core::UpdateKind.index || invariantOwner(g, value.ty).unit == 0 { return Error.none; }
    let m .= g.units[f.unit - 1];
    let name, named = updateFieldName(g, f, m, step);
    if !named { return Error.none; }
    let info = m.updateInfo(id);
    let change = m.node(info.value);
    let keeps_length = nested_element || (change.tag == core::Tag.storage && change.c == ops::opCode(ops::Op.swap) &&
        info.self_binding != 0 && localRef(m, m.children(info.value)[0]) == info.self_binding);
    let cases, error = g.types.variants(value.ty);
    if error != Error.none { return g.typeFailure(m, id); }
    if cases.len == 1 {
        let tag = g.types.variant_tags[cases.tags];
        let payload, error = unwrapVariant(g, f, value, tag, id);
        if error != Error.none { return error; }
        return checkInvariants(g, f, value.ty, tag, payload, id, name, keeps_length);
    }
    let held = local32(g, f);
    let error = emitValueTag(g, f, value, id);
    if error != Error.none { return error; }
    lset(g, held);
    for case_at in 0..(cases.len as i64) {
        let tag = g.types.variant_tags[cases.tags + case_at];
        let payload_ty = g.types.variant_payloads[cases.payloads + case_at];
        if tagOf(g, payload_ty) != wasmty::Tag.record || g.types.findField(payload_ty, name) < 0 { continue; }
        lget(g, held);
        i32Const(g, tag);
        op(g, OP_i32_eq);
        let opened = open(g, f, OP_if_);
        let payload, error = unwrapVariant(g, f, value, tag, id);
        if error != Error.none { return error; }
        let checked = checkInvariants(g, f, value.ty, tag, payload, id, name, keeps_length);
        if checked != Error.none { return checked; }
        close(g, f);
    }
    return Error.none;
}
fn refuseResize(g: Generator&, m: const Module&, id: u32) -> Error {
    return g.failCode(m, id, squid_check_diagnostic_code::Code.aliased_update, "This would change the length of a field that an `@[invariant(...)]` reads. Take the value apart, change its fields and build it again");
}
// Whether an invariant of constructor `tag` reads element values (`.all`) of `name`.
fn readsElements(g: Generator&, found: InvariantOwner, tag: u32, name: u32) -> bool {
    let owner .= g.units[found.unit - 1];
    let constructors = owner.nominalConstructors(found.nominal);
    for inv in owner.invariants {
        if inv.nominal_index != found.nominal || (tag != every_field && inv.ctor_tag != tag) { continue; }
        if inv.cmp_op != 8 && inv.cmp_op != 9 { continue; }
        if name == every_field { return true; }
        let record = owner.types.node(owner.constructor(constructors[inv.ctor_tag]).payload);
        if record.tag == types::Tag.record && readsSlot(g, owner, record, inv.lhs_slot, false, name, false) { return true; }
    }
    return false;
}
// Whether an invariant of constructor `tag` reads the length (or elements) of a field, or of
// the field `name`.
fn readsLength(g: Generator&, found: InvariantOwner, tag: u32, name: u32) -> bool {
    let owner .= g.units[found.unit - 1];
    let constructors = owner.nominalConstructors(found.nominal);
    for inv in owner.invariants {
        if inv.nominal_index != found.nominal || (tag != every_field && inv.ctor_tag != tag) { continue; }
        if name == every_field {
            if inv.lhs_is_len || inv.rhs1_is_len || inv.rhs2_is_len || inv.cmp_op == 8 || inv.cmp_op == 9 { return true; }
            continue;
        }
        let record = owner.types.node(owner.constructor(constructors[inv.ctor_tag]).payload);
        if record.tag == types::Tag.record && readsField(g, owner, record, inv, name, false) { return true; }
    }
    return false;
}
// Whether `pattern` binds `binding` below a constructor whose invariants read
// a length.
recursive fn bindsCheckedPart(g: Generator&, m: const Module&, pattern: u32, binding: u32, checked: bool) -> bool {
    if pattern == 0 { return false; }
    let pat = m.pattern(pattern);
    match pat.tag {
        bind => { return checked && pat.a == binding; },
        product => {
            for child in m.patternChildren(pattern) {
                if bindsCheckedPart(g, m, child, binding, checked) { return true; }
            }
            return false;
        },
        constructor => {
            let constructor = m.constructor(pat.a);
            let identity = m.nominal(constructor.nominal).identity;
            let unit = if identity.unit != 0 { identity.unit } else { m.unit };
            let found = declaredInvariants(g, unit, identity.decl);
            return bindsCheckedPart(g, m, pat.b, binding, checked || (found.unit != 0 && readsLength(g, found, constructor.tag, every_field)));
        },
        record_payload => { return bindsCheckedPart(g, m, pat.b, binding, checked); },
        _ => { return false; },
    }
}
// Storage operations change the length of the array they name in place, so
// they cannot reach into a field that an invariant reads.
fn checkResizePlace(g: Generator&, f: Fn&, id: u32, place: u32) -> Error {
    let m .= g.units[f.unit - 1];
    let n = m.node(place);
    if n.tag == core::Tag.reference {
        let binding = localRef(m, place);
        if binding == 0 { return Error.none; }
        // `for $Table { buf, mask } := in tables` binds parts of the row.
        for info in m.loops {
            if info.kind == core::LoopKind.update_ && bindsCheckedPart(g, m, info.pattern, binding, false) { return refuseResize(g, m, id); }
        }
        return Error.none;
    }
    if n.tag != core::Tag.project { return Error.none; }
    let ty, error = typeOf(g, f, n.a);
    if error != Error.none { return error; }
    let found = invariantOwner(g, ty);
    if found.unit == 0 { return Error.none; }
    let name, named = g.types.fieldNameOf(m, m.projection(n.b).field, true);
    if named && readsLength(g, found, every_field, name) { return refuseResize(g, m, id); }
    return Error.none;
}

recursive fn construct(g: Generator&, f: Fn&, id: u32, elide_nan: bool = false) -> Val, Error {
    let flat_here = f.pending_flat_sum_node == id;
    f.pending_flat_sum_node = 0;
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    let constructor = m.constructor(n.a);
    // Direct zero-alloc construction for `@[packed]` record constructors (even with > 16 fields).
    if n.b != 0 && m.node(n.b).tag == core::Tag.record && !hasConstructorInvariants(g, m, m.typeOf(id), constructor.tag) {
        let direct_ty, direct_err = g.types.lower(m, m.typeOf(id), f.env);
        if direct_err == Error.none {
            let is_pk, pk_bytes, pk_err = g.types.packedBitfieldCarrier(direct_ty);
            if pk_err == Error.none && is_pk {
                let cases, cerr = g.types.variants(direct_ty);
                if cerr == Error.none && cases.len == 1 {
                    let payload_ty = g.types.variant_payloads[cases.payloads];
                    if g.types.node(payload_ty).tag == wasmty::Tag.record {
                        let cwide = pk_bytes == 8;
                        let bslot = g.types.meta[direct_ty].packed_bit_slot;
                        let source = m.types.node(m.typeOf(n.b));
                        let children = m.children(n.b);
                        let destinations = m.recordDestinations(n.b);
                        let carrier_loc = local(g, f, if cwide { VT_i64 } else { VT_i32 });
                        if cwide { i64Const(g, 0); } else { i32Const(g, 0); }
                        lset(g, carrier_loc);
                        var all_ok = true;
                        for child, at in children {
                            let val, verr = fieldValue(g, f, child);
                            if verr != Error.none { return val, verr; }
                            if val.ty == wasmty::never { return neverVal(), Error.none; }
                            let fname, has_fn = g.types.fieldNameOf(m, m.types.recordField(source, destinations[at]).name, true);
                            if !has_fn { all_ok = false; break; }
                            let pos = g.types.findField(payload_ty, fname);
                            if pos < 0 { all_ok = false; break; }
                            let bf = g.types.packed_bit_fields[(bslot.start as i64) + pos];
                            if bf.width == 0 { continue; }
                            lget(g, carrier_loc);
                            emitInsertBitField(g, cwide, bf, val);
                            op(g, if cwide { OP_i64_or } else { OP_i32_or });
                            lset(g, carrier_loc);
                        }
                        if all_ok { return valOf1(g, direct_ty, carrier_loc), Error.none; }
                    }
                }
            }
        } else {
            g.dropFailure();
        }
    }
    // Positional arguments of a record-bodied constructor follow its declared
    // field order; the record itself is in canonical order.
    var declared: TId = 0;
    if constructor.payload != 0 && m.types.node(constructor.payload).tag == types::Tag.record { declared = constructor.payload; }
    var payload = unitVal();
    var fresh_payload = false;
    if n.b != 0 {
        if declared != 0 && m.types.node(declared).b > 1 && m.node(n.b).tag == core::Tag.product {
            let value, error = positionalRecord(g, f, n.b, declared, elide_nan);
            if error != Error.none { return value, error; }
            payload = value;
        } else {
            let bn_tag = m.node(n.b).tag;
            if elide_nan { f.elide_f32_nan_node = n.b; }
            let value, error = expr(g, f, n.b);
            f.elide_f32_nan_node = 0;
            if error != Error.none { return value, error; }
            payload = value;
            fresh_payload = bn_tag == core::Tag.record || bn_tag == core::Tag.product;
            if declared != 0 && m.types.node(declared).b == 1 {
                let field_sym = m.types.recordField(m.types.node(declared), 0).name;
                let fname, has_fname = g.types.fieldNameOf(m, field_sym, true);
                if has_fname {
                    let already_wrapped = tagOf(g, payload.ty) == wasmty::Tag.record && g.types.node(payload.ty).b == 1 && g.types.findField(payload.ty, fname) == 0;
                    if !already_wrapped {
                        var one_field: wasmty::Field[1] = [wasmty::Field { fname, payload.ty }];
                        let rec_ty, rerr = g.types.record(one_field[..]);
                        if rerr != Error.none { return neverVal(), rerr; }
                        payload = Val { rec_ty, payload.start, payload.len };
                    }
                }
            }
        }
    }
    // The node's type, or the one the payload's value gives the nominal.
    var ty, error = g.types.lower(m, m.typeOf(id), f.env);
    if error != Error.none {
        let derived, error = constructedType(g, f, constructor, payload, id);
        if error != Error.none { return neverVal(), error; }
        ty = derived;
    }
    if !squid_direct_proven::isInvariantProven(f.unit, id) {
        let checked = checkInvariants(g, f, ty, constructor.tag, payload, id, every_field, false, no_flag, n.b);
        if checked != Error.none { return neverVal(), checked; }
    }
    if flat_here { f.pending_flat_sum_node = id; }
    return wrapVariant(g, f, ty, constructor.tag, payload, id, fresh_payload);
}
// A record from positional product node `id`, whose children follow the
// declared record type `declared` (Core, this unit) field by field.
recursive fn positionalRecord(g: Generator&, f: Fn&, id: u32, declared: TId, elide_nan: bool = false) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let shape = m.types.node(declared);
    let children = m.children(id);
    if children.len != shape.b { return expr(g, f, id); }
    let parts = g.reserveVals(children.len);
    // The field name of each part, in declared order.
    let names = squid_direct_emit::Words { g.s.words.len as u32, children.len as u32 };
    for child in children { g.s.words.push(0); }
    for child, index in children {
        if elide_nan { f.elide_f32_nan_node = child; }
        let part, error = expr(g, f, child);
        f.elide_f32_nan_node = 0;
        if error != Error.none { return part, error; }
        g.s.vals[parts.start + index] = part;
        let fname, has_fname = g.types.fieldNameOf(m, m.types.recordField(shape, index).name, true);
        if !has_fname { return neverVal(), g.fail(m, id, "record field without a spelling"); }
        g.s.words[names.start + index] = fname;
    }
    var record: Ty = 0;
    {
        // record() sorts the slice it is given; the parts keep declared order.
        var fields: wasmty::Field[>..<] = [];
        for index in 0..children.len { fields.push(wasmty::Field { g.s.words[names.start + index], g.s.vals[parts.start + index].ty }); }
        let made, error = g.types.record(fields[..]);
        if error != Error.none { return neverVal(), error; }
        record = made;
    }
    let start = g.s.words.len as u32;
    for position in 0..children.len {
        let name = g.types.recordField(record, position).name;
        for index in 0..children.len {
            if g.s.words[names.start + index] != name { continue; }
            let part = g.s.vals[parts.start + index];
            for at in 0..(part.len as i64) { let word = g.s.words[part.start + at]; g.s.words.push(word); }
        }
    }
    return Val { record, start, (g.s.words.len as u32) - start }, Error.none;
}
// Record `record` from `value`, a tuple whose items follow the fields of
// `declared` (a Core record type of `tm`) in declared order.
fn declaredRecord(g: Generator&, f: const Fn&, tm: const Module&, value: Val, record: Ty, declared: TId) -> Val, Error {
    let shape = tm.types.node(declared);
    let tuple = g.types.node(value.ty);
    if tuple.b != shape.b || g.types.node(record).b != shape.b {
        g.failOpen(tm, 0);
        g.put("constructor tuple of ");
        g.putNumber(tuple.b);
        g.put(" items for ");
        g.putNumber(shape.b);
        g.put(" fields");
        return neverVal(), g.failClose();
    }
    let offsets = squid_direct_emit::Words { g.s.words.len as u32, tuple.b + 1 };
    g.s.words.push(0);
    for index in 0..(tuple.b as i64) {
        let width, error = layoutLen(g, f, g.types.words[tuple.a + index], 0);
        if error != Error.none { return neverVal(), error; }
        let next = g.s.words[offsets.start + index] + width;
        g.s.words.push(next);
    }
    let decl_names = squid_direct_emit::Words { g.s.words.len as u32, shape.b };
    for candidate in 0..(shape.b as i64) {
        let fname, has_fname = g.types.fieldNameOf(tm, tm.types.recordField(shape, candidate).name, true);
        if !has_fname { return neverVal(), g.fail(tm, 0, "record field without a spelling"); }
        g.s.words.push(fname);
    }
    let start = g.s.words.len as u32;
    for position in 0..(shape.b as i64) {
        let name = g.types.recordField(record, position).name;
        var index: i64 = -1;
        for candidate in 0..(shape.b as i64) {
            if g.s.words[decl_names.start + candidate] == name { index = candidate; break; }
        }
        if index < 0 { return neverVal(), g.fail(tm, 0, "constructor field missing from its declaration"); }
        let from = g.s.words[offsets.start + index];
        let to = g.s.words[offsets.start + index + 1];
        for at in (from as i64)..(to as i64) { let word = g.s.words[value.start + at]; g.s.words.push(word); }
    }
    return Val { record, start, (g.s.words.len as u32) - start }, Error.none;
}
fn constructedType(g: Generator&, f: Fn&, constructor: core::Constructor, payload: Val, id: u32) -> Ty, Error {
    let m .= g.units[f.unit - 1];
    let shape = m.types.node(m.typeOf(id));
    if shape.tag != types::Tag.nominal { return 0, g.typeFailure(m, id); }
    let identity = types::NominalIdentity { shape.a, shape.b };
    if !g.hasUnit(identity.unit) { return 0, g.typeFailure(m, id); }
    let owner .= g.units[identity.unit - 1];
    let ordinal, error = g.types.nominalOrdinal(owner, identity);
    if error != Error.none { return 0, g.typeFailure(m, id); }
    // The declaring unit's constructor of the same tag gives the payload in
    // its parameters.
    var found = false;
    var declared = constructor;
    for candidate in owner.nominalConstructors(ordinal) {
        if owner.constructor(candidate).tag == constructor.tag { declared = owner.constructor(candidate); found = true; break; }
    }
    if !found { return 0, g.typeFailure(m, id); }
    // The payload binds the constructor's scheme variables; its result type
    // in them is the nominal type.
    var env = Env {};
    if declared.payload != 0 { g.types.match_(owner, declared.payload, payload.ty, env); }
    let signature = owner.types.node(declared.scheme.root);
    var result = declared.scheme.root;
    if signature.tag == types::Tag.function { result = signature.b; }
    let ty, error = g.types.lowerHoles(owner, result, env);
    if error != Error.none { return 0, error; }
    refine(g, f, m.typeOf(id), ty);
    // Parts the payload leaves open and no use can reach take Unit.
    if holesUnused(g, f, m.typeOf(id), 0) {
        defaultUnused(g, f, m.typeOf(id), 0);
        let defaulted, error = g.types.lower(m, m.typeOf(id), f.env);
        if error == Error.none { return defaulted, Error.none; }
    }
    return ty, Error.none;
}
fn variantPosition(g: Generator&, f: const Fn&, cases: wasmty::Variants, tag: u32, id: u32) -> i64, Error {
    for position in 0..(cases.len as i64) { if g.types.variant_tags[cases.tags + position] == tag { return position, Error.none; } }
    return 0, g.fail(g.units[f.unit - 1], id, "constructor tag missing from its type");
}
fn emitExtractBitField(
    g: Generator&,
    f: const Fn&,
    carrier_loc: u32,
    cwide: bool,
    bf: wasmty::BitField,
    field_ty: Ty,
    id: u32,
) -> Val, Error {
    let fwords, ferr = g.types.layout(field_ty);
    if ferr != Error.none { return neverVal(), g.typeFailure(g.units[f.unit - 1], id); }
    if fwords.len == 0 { return Val { field_ty, 0, 0 }, Error.none; }
    if bf.width == 0 {
        pushConstant(g, field_ty, bf.bias_lo, bf.bias_hi);
        return pop(g, f, field_ty, id);
    }
    let fwide = (bf.flags & wasmty::bf_wide_field) != 0;
    lget(g, carrier_loc);
    if bf.offset != 0 {
        if cwide { i64Const(g, bf.offset as i64); op(g, OP_i64_shr_u); }
        else { i32Const(g, bf.offset as u32); op(g, OP_i32_shr_u); }
    }
    if cwide && fwide {
        if bf.width < 64 {
            if (bf.flags & wasmty::bf_signed_ext) != 0 {
                let sh = (64 - (bf.width as i64));
                i64Const(g, sh); op(g, OP_i64_shl);
                i64Const(g, sh); op(g, OP_i64_shr_s);
            } else {
                let mask: u64 = ((1 as u64) << (bf.width as u64)) - 1;
                i64Const(g, mask as! i64); op(g, OP_i64_and);
            }
        }
        if (bf.flags & wasmty::bf_has_bias) != 0 {
            let b64: u64 = (bf.bias_lo as u64) | ((bf.bias_hi as u64) << 32);
            i64Const(g, b64 as! i64); op(g, OP_i64_add);
        }
        if (bf.flags & wasmty::bf_is_f64) != 0 { op(g, OP_f64_reinterpret_i64); }
        return pop(g, f, field_ty, id);
    }
    if cwide { op(g, OP_i32_wrap_i64); }
    if bf.width < 32 {
        if (bf.flags & wasmty::bf_signed_ext) != 0 {
            if bf.width == 8 { op(g, OP_i32_extend8_s); }
            else if bf.width == 16 { op(g, OP_i32_extend16_s); }
            else {
                let sh = 32 - (bf.width as u32);
                i32Const(g, sh); op(g, OP_i32_shl);
                i32Const(g, sh); op(g, OP_i32_shr_s);
            }
        } else {
            let mask: u32 = ((1 as u32) << (bf.width as u32)) - 1;
            i32Const(g, mask); op(g, OP_i32_and);
        }
    }
    if (bf.flags & wasmty::bf_has_bias) != 0 {
        i32Const(g, bf.bias_lo); op(g, OP_i32_add);
    }
    if (bf.flags & wasmty::bf_is_f32) != 0 { op(g, OP_f32_reinterpret_i32); }
    return pop(g, f, field_ty, id);
}
fn emitInsertBitField(
    g: Generator&,
    cwide: bool,
    bf: wasmty::BitField,
    field_val: Val,
) {
    if bf.width == 0 || field_val.len == 0 {
        if cwide { i64Const(g, 0); } else { i32Const(g, 0); }
        return;
    }
    let fwide = (bf.flags & wasmty::bf_wide_field) != 0;
    lget(g, w(g, field_val, 0));
    if (bf.flags & wasmty::bf_is_f32) != 0 { op(g, OP_i32_reinterpret_f32); }
    if (bf.flags & wasmty::bf_is_f64) != 0 { op(g, OP_i64_reinterpret_f64); }
    if (bf.flags & wasmty::bf_has_bias) != 0 {
        if fwide {
            let b64: u64 = (bf.bias_lo as u64) | ((bf.bias_hi as u64) << 32);
            i64Const(g, b64 as! i64); op(g, OP_i64_sub);
        } else {
            i32Const(g, bf.bias_lo); op(g, OP_i32_sub);
        }
    }
    if cwide {
        if !fwide { op(g, OP_i64_extend_i32_u); }
        if bf.width < 64 {
            let mask: u64 = ((1 as u64) << (bf.width as u64)) - 1;
            i64Const(g, mask as! i64); op(g, OP_i64_and);
        }
        if bf.offset != 0 { i64Const(g, bf.offset as i64); op(g, OP_i64_shl); }
    } else {
        if bf.width < 32 {
            let mask: u32 = ((1 as u32) << (bf.width as u32)) - 1;
            i32Const(g, mask); op(g, OP_i32_and);
        }
        if bf.offset != 0 { i32Const(g, bf.offset as u32); op(g, OP_i32_shl); }
    }
}
fn emitUpdateBitFieldWord(
    g: Generator&,
    f: const Fn&,
    carrier_loc: u32,
    cwide: bool,
    bf: wasmty::BitField,
    repl: Val,
) -> u32 {
    if bf.width == 0 { return carrier_loc; }
    let out_loc = local(g, f, if cwide { VT_i64 } else { VT_i32 });
    if cwide {
        let mask: u64 = if bf.width >= 64 { 0xffffffffffffffff } else { (((1 as u64) << (bf.width as u64)) - 1) << (bf.offset as u64) };
        let keep = ~mask;
        if keep != 0 {
            lget(g, carrier_loc);
            i64Const(g, keep as! i64);
            op(g, OP_i64_and);
            emitInsertBitField(g, true, bf, repl);
            op(g, OP_i64_or);
        } else {
            emitInsertBitField(g, true, bf, repl);
        }
    } else {
        let mask: u32 = if bf.width >= 32 { 0xffffffff } else { (((1 as u32) << (bf.width as u32)) - 1) << (bf.offset as u32) };
        let keep = ~mask;
        if keep != 0 {
            lget(g, carrier_loc);
            i32Const(g, keep);
            op(g, OP_i32_and);
            emitInsertBitField(g, false, bf, repl);
            op(g, OP_i32_or);
        } else {
            emitInsertBitField(g, false, bf, repl);
        }
    }
    lset(g, out_loc);
    return out_loc;
}
fn emitPackBitfieldPayload(g: Generator&, f: Fn&, ty: Ty, payload_ty: Ty, payload: Val, id: u32) -> Val, Error {
    let cwide = g.types.meta[ty].packed_carrier_bytes == 8;
    let bslot = g.types.meta[ty].packed_bit_slot;
    let pn = g.types.node(payload_ty);
    let pboxed, berr = isBoxed(g, f, payload_ty, id);
    if berr != Error.none { return neverVal(), berr; }
    let carrier_loc = local(g, f, if cwide { VT_i64 } else { VT_i32 });
    if cwide { i64Const(g, 0); } else { i32Const(g, 0); }
    lset(g, carrier_loc);
    if pn.tag == wasmty::Tag.record {
        for pos in 0..(pn.b as i64) {
            let bf = g.types.packed_bit_fields[(bslot.start as i64) + pos];
            if bf.width == 0 { continue; }
            let fty = g.types.recordField(payload_ty, pos).ty;
            var fval = neverVal();
            if pboxed {
                let foff, foerr = fieldOffset(g, f, payload_ty, pos, id);
                if foerr != Error.none { return neverVal(), foerr; }
                let loaded, lerr = readFlat(g, f, w(g, payload, 0), foff, fty, id);
                if lerr != Error.none { return neverVal(), lerr; }
                fval = loaded;
            } else {
                let ws, wl, werr = fieldSlice(g, f, payload_ty, pos, id);
                if werr != Error.none { return neverVal(), werr; }
                fval = Val { fty, payload.start + ws, wl };
            }
            lget(g, carrier_loc);
            emitInsertBitField(g, cwide, bf, fval);
            op(g, if cwide { OP_i64_or } else { OP_i32_or });
            lset(g, carrier_loc);
        }
    } else if pn.tag == wasmty::Tag.tuple {
        var ws: u32 = 0;
        for pos in 0..(pn.b as i64) {
            let bf = g.types.packed_bit_fields[(bslot.start as i64) + pos];
            let fty = g.types.words[(pn.a as i64) + pos];
            let wl, werr = layoutLen(g, f, fty, id);
            if werr != Error.none { return neverVal(), werr; }
            if bf.width != 0 {
                var fval = neverVal();
                if pboxed {
                    let ioff, ioerr = itemOffset(g, f, payload_ty, pos, id);
                    if ioerr != Error.none { return neverVal(), ioerr; }
                    let loaded, lerr = readFlat(g, f, w(g, payload, 0), ioff, fty, id);
                    if lerr != Error.none { return neverVal(), lerr; }
                    fval = loaded;
                } else {
                    fval = Val { fty, payload.start + ws, wl };
                }
                lget(g, carrier_loc);
                emitInsertBitField(g, cwide, bf, fval);
                op(g, if cwide { OP_i64_or } else { OP_i32_or });
                lset(g, carrier_loc);
            }
            ws += wl;
        }
    } else {
        let bf = g.types.packed_bit_fields[bslot.start as i64];
        if bf.width != 0 {
            emitInsertBitField(g, cwide, bf, payload);
            lset(g, carrier_loc);
        }
    }
    return valOf1(g, ty, carrier_loc), Error.none;
}
fn emitStoreBitFieldScalar(g: Generator&, f: const Fn&, blk: u32, offset: u32, fval: Val, id: u32) -> Error {
    if fval.len == 0 { return Error.none; }
    let bytes, berr = flatBytes(g, f, fval.ty, id);
    if berr != Error.none || bytes == 0 { return berr; }
    let kind = localType(g, f, w(g, fval, 0));
    lget(g, blk);
    lget(g, w(g, fval, 0));
    if kind == VT_f32 { memOp(g, OP_f32_store, 2, offset); }
    else if kind == VT_f64 { memOp(g, OP_f64_store, 2, offset); }
    else if kind == VT_i64 {
        if bytes == 1 { memOp(g, OP_i64_store8, 0, offset); }
        else if bytes == 2 { memOp(g, OP_i64_store16, 1, offset); }
        else if bytes == 4 { memOp(g, OP_i64_store32, 2, offset); }
        else { memOp(g, OP_i64_store, 2, offset); }
    } else {
        if bytes == 1 { memOp(g, OP_i32_store8, 0, offset); }
        else if bytes == 2 { memOp(g, OP_i32_store16, 1, offset); }
        else { storeI32(g, offset); }
    }
    return Error.none;
}
fn emitUnpackBitfieldPayload(g: Generator&, f: const Fn&, value: Val, payload_ty: Ty, id: u32) -> Val, Error {
    let cwide = g.types.meta[value.ty].packed_carrier_bytes == 8;
    let bslot = g.types.meta[value.ty].packed_bit_slot;
    let pn = g.types.node(payload_ty);
    let pboxed, berr = isBoxed(g, f, payload_ty, id);
    if berr != Error.none { return neverVal(), berr; }
    if pn.tag == wasmty::Tag.record {
        if pboxed {
            let pbytes, pberr = blockBytes(g, f, payload_ty, id);
            if pberr != Error.none { return neverVal(), pberr; }
            let blk = local32(g, f);
            i32Const(g, pbytes);
            opIndex(g, OP_call, g.runtime_().stack);
            lset(g, blk);
            for pos in 0..(pn.b as i64) {
                let fty = g.types.recordField(payload_ty, pos).ty;
                let bf = g.types.packed_bit_fields[(bslot.start as i64) + pos];
                let fval, eerr = emitExtractBitField(g, f, w(g, value, 0), cwide, bf, fty, id);
                if eerr != Error.none { return neverVal(), eerr; }
                let foff, foerr = fieldOffset(g, f, payload_ty, pos, id);
                if foerr != Error.none { return neverVal(), foerr; }
                let werr = emitStoreBitFieldScalar(g, f, blk, foff, fval, id);
                if werr != Error.none { return neverVal(), werr; }
            }
            return valOf1(g, payload_ty, blk), Error.none;
        }
        let s .= g.s;
        let mark = s.scratch.len;
        for pos in 0..(pn.b as i64) {
            let fty = g.types.recordField(payload_ty, pos).ty;
            let bf = g.types.packed_bit_fields[(bslot.start as i64) + pos];
            let fval, eerr = emitExtractBitField(g, f, w(g, value, 0), cwide, bf, fty, id);
            if eerr != Error.none { s.scratch.resize(mark); return neverVal(), eerr; }
            for wi in 0..(fval.len as i64) { s.scratch.push(g.s.words[fval.start + wi]); }
        }
        let start = g.s.words.len as u32;
        let count = (s.scratch.len - mark) as u32;
        for at in mark..s.scratch.len { let word = s.scratch[at]; g.s.words.push(word); }
        s.scratch.resize(mark);
        return Val { payload_ty, start, count }, Error.none;
    }
    if pn.tag == wasmty::Tag.tuple {
        if pboxed {
            let pbytes, pberr = blockBytes(g, f, payload_ty, id);
            if pberr != Error.none { return neverVal(), pberr; }
            let blk = local32(g, f);
            i32Const(g, pbytes);
            opIndex(g, OP_call, g.runtime_().stack);
            lset(g, blk);
            for pos in 0..(pn.b as i64) {
                let fty = g.types.words[(pn.a as i64) + pos];
                let bf = g.types.packed_bit_fields[(bslot.start as i64) + pos];
                let fval, eerr = emitExtractBitField(g, f, w(g, value, 0), cwide, bf, fty, id);
                if eerr != Error.none { return neverVal(), eerr; }
                let ioff, ioerr = itemOffset(g, f, payload_ty, pos, id);
                if ioerr != Error.none { return neverVal(), ioerr; }
                let werr = emitStoreBitFieldScalar(g, f, blk, ioff, fval, id);
                if werr != Error.none { return neverVal(), werr; }
            }
            return valOf1(g, payload_ty, blk), Error.none;
        }
        let s .= g.s;
        let mark = s.scratch.len;
        for pos in 0..(pn.b as i64) {
            let fty = g.types.words[(pn.a as i64) + pos];
            let bf = g.types.packed_bit_fields[(bslot.start as i64) + pos];
            let fval, eerr = emitExtractBitField(g, f, w(g, value, 0), cwide, bf, fty, id);
            if eerr != Error.none { s.scratch.resize(mark); return neverVal(), eerr; }
            for wi in 0..(fval.len as i64) { s.scratch.push(g.s.words[fval.start + wi]); }
        }
        let start = g.s.words.len as u32;
        let count = (s.scratch.len - mark) as u32;
        for at in mark..s.scratch.len { let word = s.scratch[at]; g.s.words.push(word); }
        s.scratch.resize(mark);
        return Val { payload_ty, start, count }, Error.none;
    }
    let bf = g.types.packed_bit_fields[bslot.start as i64];
    return emitExtractBitField(g, f, w(g, value, 0), cwide, bf, payload_ty, id);
}
fn wrapVariant(g: Generator&, f: Fn&, ty: Ty, tag: u32, payload: Val, id: u32, fresh_payload: bool = false) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let cases, error = g.types.variants(ty);
    if error != Error.none { return neverVal(), g.typeFailure(m, id); }
    if payload.ty == wasmty::never { return neverVal(), Error.none; }
    let is_pk, _, pk_err = g.types.packedBitfieldCarrier(ty);
    if pk_err != Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_pk {
        let declared = g.types.variant_payloads[cases.payloads];
        return emitPackBitfieldPayload(g, f, ty, declared, payload, id);
    }
    let is_sn, sn_null_tag, _, _, sn_sent, _, _, sn_err = g.types.scalarNiche(ty);
    if sn_err != Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_sn {
        let position, perr = variantPosition(g, f, cases, tag, id);
        if perr != Error.none { return neverVal(), perr; }
        let declared = g.types.variant_payloads[cases.payloads + position];
        let declared_words, dwerr = layoutLen(g, f, declared, id);
        if dwerr != Error.none { return neverVal(), dwerr; }
        if declared_words != payload.len {
            return neverVal(), g.fail(m, id, "constructor payload does not match its declared type");
        }
        if tag == sn_null_tag {
            return valOf1(g, ty, constLocal(g, f, sn_sent)), Error.none;
        }
        return valOf1(g, ty, w(g, payload, 0)), Error.none;
    }
    let is_fn, fn_null_tag, _, _, fn_sent, fn_word_idx, fn_err = g.types.fieldNiche(ty);
    if fn_err != Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_fn {
        let position, perr = variantPosition(g, f, cases, tag, id);
        if perr != Error.none { return neverVal(), perr; }
        let declared = g.types.variant_payloads[cases.payloads + position];
        let declared_words, dwerr = layoutLen(g, f, declared, id);
        if dwerr != Error.none { return neverVal(), dwerr; }
        if declared_words != payload.len {
            return neverVal(), g.fail(m, id, "constructor payload does not match its declared type");
        }
        if tag == fn_null_tag {
            let res, ferr = fresh(g, f, ty, id);
            if ferr != Error.none { return neverVal(), ferr; }
            let slots, serr = g.types.layout(ty);
            if serr != Error.none { return neverVal(), g.typeFailure(m, id); }
            for wi in 0..(res.len as i64) {
                if (wi as u32) == fn_word_idx {
                    i32Const(g, fn_sent);
                    lset(g, w(g, res, wi));
                    recordConstTag(f, w(g, res, wi), fn_sent);
                } else {
                    pushZero(g, slots[wi]);
                    lset(g, w(g, res, wi));
                }
            }
            return res, Error.none;
        }
        return Val { ty, payload.start, payload.len }, Error.none;
    }
    let is_dn, _, _, _, _, _, dn_err = g.types.disjointNiche(ty);
    if dn_err != Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_dn {
        let position, perr = variantPosition(g, f, cases, tag, id);
        if perr != Error.none { return neverVal(), perr; }
        let declared = g.types.variant_payloads[cases.payloads + position];
        let declared_words, dwerr = layoutLen(g, f, declared, id);
        if dwerr != Error.none { return neverVal(), dwerr; }
        if declared_words != payload.len {
            return neverVal(), g.fail(m, id, "constructor payload does not match its declared type");
        }
        return valOf1(g, ty, w(g, payload, 0)), Error.none;
    }
    let is_niche, null_tag, some_tag, _, nerr = g.types.nullableNiche(ty);
    if nerr != Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_niche {
        let flat_here = f.pending_flat_sum_node == id && f.pending_flat_sum.active &&
            !f.pending_flat_sum.is_flat_nominal && f.pending_flat_sum.sum_ty == ty;
        if f.pending_flat_sum_node == id { f.pending_flat_sum_node = 0; }
        let position, perr = variantPosition(g, f, cases, tag, id);
        if perr != Error.none { return neverVal(), perr; }
        let declared = g.types.variant_payloads[cases.payloads + position];
        let declared_words, dwerr = layoutLen(g, f, declared, id);
        if dwerr != Error.none { return neverVal(), dwerr; }
        if declared_words != payload.len {
            return neverVal(), g.fail(m, id, "constructor payload does not match its declared type");
        }
        if flat_here {
            if tag == null_tag {
                if f.pending_flat_sum.has_fail_branch {
                    f.pending_flat_sum.returned_null = true;
                } else {
                    i32Const(g, null_tag);
                    lset(g, f.pending_flat_sum.tag_local);
                }
            } else {
                let cerr = copyParallel(g, f, payload, f.pending_flat_sum.payload, id);
                if cerr != Error.none { return neverVal(), cerr; }
                mergeViewMemsIntoArray(g, f, payload, f.pending_flat_sum.view_mems, f.pending_flat_sum.some_deliveries == 0);
                f.pending_flat_sum.some_deliveries += 1;
                f.pending_flat_sum.returned_null = false;
                if !f.pending_flat_sum.has_fail_branch {
                    i32Const(g, some_tag);
                    lset(g, f.pending_flat_sum.tag_local);
                }
            }
            f.pending_flat_sum_used = true;
            let dummy_loc = if f.pending_flat_sum.has_fail_branch { w(g, f.pending_flat_sum.payload, 0) } else { f.pending_flat_sum.tag_local };
            return valOf1(g, ty, dummy_loc), Error.none;
        }
        if tag == null_tag {
            return valOf1(g, ty, constLocal(g, f, 0)), Error.none;
        }
        let ptr, oerr = emitOutlinePayload(g, f, payload, declared, id);
        if oerr != Error.none { return neverVal(), oerr; }
        return valOf1(g, ty, ptr), Error.none;
    }
    let boxed, error = isBoxed(g, f, ty, id);
    if error != Error.none { return neverVal(), error; }
    if boxed {
        var memory_block: u32 = 0;
        var reused_preexisting = false;
        let reuse_here = f.reuse_block != 0 && f.reuse_ty == ty && consumeReuseNode(f, id);
        if !reuse_here && fresh_payload && cases.len == 1 && payload.len == 1 {
            let p_copied, pc_err = copiedBox(g, f, payload.ty, id);
            if pc_err != Error.none { return neverVal(), pc_err; }
            if p_copied {
                let ty_bytes, tb_err = blockBytes(g, f, ty, id);
                if tb_err != Error.none { return neverVal(), tb_err; }
                let p_bytes, pb_err = blockBytes(g, f, payload.ty, id);
                if pb_err != Error.none { return neverVal(), pb_err; }
                if ty_bytes == p_bytes {
                    return valOf1(g, ty, w(g, payload, 0)), Error.none;
                }
            }
        }
        if reuse_here {
            memory_block = f.reuse_block;
            dropCachedFieldVals(f, false);
            reused_preexisting = f.reuse_preexisting;
        } else {
            let made, error = newBlock(g, f, ty, id);
            if error != Error.none { return neverVal(), error; }
            memory_block = made;
        }
        var offset: u32 = 0;
        var is_out = false;
        var declared = payload.ty;
        if cases.len > 1 {
            let position, perr = variantPosition(g, f, cases, tag, id);
            if perr != Error.none { return neverVal(), perr; }
            declared = g.types.variant_payloads[cases.payloads + position];
            let vout, voerr = g.types.variantOutlined(ty, position);
            if voerr != Error.none { return neverVal(), g.typeFailure(m, id); }
            is_out = vout;
            let _, payload_off, serr = g.types.sumTagInfo(ty);
            if serr != Error.none { return neverVal(), g.typeFailure(m, id); }
            lget(g, memory_block);
            i32Const(g, tag);
            let tserr = emitTagStore(g, ty, 0);
            if tserr != Error.none { return neverVal(), g.typeFailure(m, id); }
            offset = payload_off;
        }
        if reused_preexisting {
            let p_holds, pherr = g.contentsHoldMemory(payload.ty);
            if pherr != Error.none { return neverVal(), pherr; }
            if is_out || p_holds {
                let noted = noteBlockWrite(g, f, memory_block, id);
                if noted != Error.none { return neverVal(), noted; }
            }
        }
        if is_out {
            let ptr, oerr = emitOutlinePayload(g, f, payload, declared, id);
            if oerr != Error.none { return neverVal(), oerr; }
            lget(g, memory_block);
            lget(g, ptr);
            storeI32(g, offset);
        } else {
            let written = writeFlat(g, f, memory_block, offset, payload, id);
            if written != Error.none { return neverVal(), written; }
        }
        return valOf1(g, ty, memory_block), Error.none;
    }
    let position, error = variantPosition(g, f, cases, tag, id);
    if error != Error.none { return neverVal(), error; }
    let declared = g.types.variant_payloads[cases.payloads + position];
    let declared_words, error = layoutLen(g, f, declared, id);
    if error != Error.none { return neverVal(), error; }
    if declared_words != payload.len {
        g.failOpen(m, id);
        g.put("constructor payload of type ");
        g.put(wasmty::tagName(tagOf(g, payload.ty)));
        g.put(" (");
        g.putNumber(payload.len);
        g.put(" words) does not match its declared ");
        g.put(wasmty::tagName(tagOf(g, declared)));
        g.put(" (");
        g.putNumber(declared_words);
        g.put(" words)");
        return neverVal(), g.failClose();
    }
    if cases.len == 1 { return Val { ty, payload.start, payload.len }, Error.none; }
    let flat_here = f.pending_flat_sum_node == id && f.pending_flat_sum.active &&
        f.pending_flat_sum.is_flat_nominal && f.pending_flat_sum.sum_ty == ty;
    if f.pending_flat_sum_node == id { f.pending_flat_sum_node = 0; }
    if flat_here {
        if tag == f.pending_flat_sum.null_tag {
            if f.pending_flat_sum.has_fail_branch {
                f.pending_flat_sum.returned_null = true;
            } else {
                i32Const(g, tag);
                lset(g, f.pending_flat_sum.tag_local);
            }
        } else {
            let cerr = copyParallel(g, f, payload, f.pending_flat_sum.payload, id);
            if cerr != Error.none { return neverVal(), cerr; }
            mergeViewMemsIntoArray(g, f, payload, f.pending_flat_sum.view_mems, f.pending_flat_sum.some_deliveries == 0);
            f.pending_flat_sum.some_deliveries += 1;
            f.pending_flat_sum.returned_null = false;
            if !f.pending_flat_sum.has_fail_branch {
                i32Const(g, tag);
                lset(g, f.pending_flat_sum.tag_local);
            }
        }
        f.pending_flat_sum_used = true;
        let dummy_loc = if f.pending_flat_sum.has_fail_branch { w(g, f.pending_flat_sum.payload, 0) } else { f.pending_flat_sum.tag_local };
        return valOf1(g, ty, dummy_loc), Error.none;
    }
    let result, error = fresh(g, f, ty, id);
    if error != Error.none { return result, error; }
    i32Const(g, tag);
    lset(g, w(g, result, 0));
    recordConstTag(f, w(g, result, 0), tag);
    let slots, error = g.types.layout(ty);
    if error != Error.none { return neverVal(), g.typeFailure(m, id); }
    let is_out, oerr = g.types.variantOutlined(ty, position);
    if oerr != Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_out {
        let ptr, perr = emitOutlinePayload(g, f, payload, declared, id);
        if perr != Error.none { return neverVal(), perr; }
        lget(g, ptr);
        if slots[1] == VT_i64 { op(g, OP_i64_extend_i32_u); }
        lset(g, w(g, result, 1));
        return result, Error.none;
    }
    let words, error = g.types.layout(declared);
    if error != Error.none { return neverVal(), g.typeFailure(m, id); }
    let merr = materializeVal(g, f, payload);
    if merr != Error.none { return neverVal(), merr; }
    for index in 0..(payload.len as i64) {
        lget(g, w(g, payload, index));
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
    if g.module.has_host_ro && payload.len > 0 {
        var offs: u32[8] = [0; 8];
        var olen: i64 = 0;
        var ovf = false;
        collectViewWordOffsets(g, declared, 0, offs, olen, ovf, 0);
        if !ovf {
            for k in 0..olen {
                let oi = offs[k] as i64;
                if oi < (payload.len as i64) && words[oi] == slots[oi + 1] {
                    recordViewMem(f, w(g, result, oi + 1), viewMemKindAt(f, w(g, payload, oi)));
                }
            }
        }
    }
    return result, Error.none;
}
// The payload of `value` read as constructor `tag` (no tag check).
fn unwrapVariant(g: Generator&, f: const Fn&, value: Val, tag: u32, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let cases, error = g.types.variants(value.ty);
    if error != Error.none { return neverVal(), g.typeFailure(m, id); }
    let position, error = variantPosition(g, f, cases, tag, id);
    if error != Error.none { return neverVal(), error; }
    let payload_ty = g.types.variant_payloads[cases.payloads + position];
    let is_pk, _, pk_err = g.types.packedBitfieldCarrier(value.ty);
    if pk_err != Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_pk {
        return emitUnpackBitfieldPayload(g, f, value, payload_ty, id);
    }
    let is_sn, sn_null_tag, _, _, _, _, _, sn_err = g.types.scalarNiche(value.ty);
    if sn_err != Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_sn {
        if tag == sn_null_tag { return Val { payload_ty, 0, 0 }, Error.none; }
        return Val { payload_ty, value.start, value.len }, Error.none;
    }
    let is_fn, fn_null_tag, _, _, _, _, fn_err = g.types.fieldNiche(value.ty);
    if fn_err != Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_fn {
        if tag == fn_null_tag { return Val { payload_ty, 0, 0 }, Error.none; }
        return Val { payload_ty, value.start, value.len }, Error.none;
    }
    let is_dn, _, _, _, _, _, dn_err = g.types.disjointNiche(value.ty);
    if dn_err != Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_dn {
        return Val { payload_ty, value.start, value.len }, Error.none;
    }
    let is_niche, null_tag, _, _, nerr = g.types.nullableNiche(value.ty);
    if nerr != Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_niche {
        if tag == null_tag { return Val { payload_ty, 0, 0 }, Error.none; }
        return readOutlinedPayload(g, f, w(g, value, 0), payload_ty, id);
    }
    let is_out, oerr = g.types.variantOutlined(value.ty, position);
    if oerr != Error.none { return neverVal(), g.typeFailure(m, id); }
    let boxed, error = isBoxed(g, f, value.ty, id);
    if error != Error.none { return neverVal(), error; }
    if boxed {
        var offset: u32 = 0;
        if cases.len > 1 {
            let _, payload_off, serr = g.types.sumTagInfo(value.ty);
            if serr != Error.none { return neverVal(), g.typeFailure(m, id); }
            offset = payload_off;
        }
        if is_out {
            let ptr = local32(g, f);
            lget(g, w(g, value, 0));
            loadI32(g, offset);
            lset(g, ptr);
            return readOutlinedPayload(g, f, ptr, payload_ty, id);
        }
        if offset == 0 {
            let copied, cerr = copiedBox(g, f, payload_ty, id);
            if cerr == Error.none && copied {
                return Val { payload_ty, value.start, value.len }, Error.none;
            }
        }
        return readFlat(g, f, w(g, value, 0), offset, payload_ty, id);
    }
    if cases.len == 1 { return Val { payload_ty, value.start, value.len }, Error.none; }
    let slots, error = g.types.layout(value.ty);
    if error != Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_out {
        var ptr = w(g, value, 1);
        if slots[1] == VT_i64 {
            ptr = local32(g, f);
            lget(g, w(g, value, 1));
            op(g, OP_i32_wrap_i64);
            lset(g, ptr);
        }
        return readOutlinedPayload(g, f, ptr, payload_ty, id);
    }
    let words, error = g.types.layout(payload_ty);
    if error != Error.none { return neverVal(), g.typeFailure(m, id); }
    let start = g.s.words.len as u32;
    for kind, index in words {
        let slot_kind = slots[index + 1];
        if kind == slot_kind {
            let shared = w(g, value, index + 1);
            g.s.words.push(shared);
            continue;
        }
        let made = local(g, f, kind);
        g.s.words.push(made);
        lget(g, w(g, value, index + 1));
        if slot_kind == VT_i32 {
            op(g, OP_f32_reinterpret_i32);
        } else if slot_kind == VT_i64 {
            if kind == VT_f64 { op(g, OP_f64_reinterpret_i64); }
            else if kind == VT_i32 { op(g, OP_i32_wrap_i64); }
            else if kind == VT_f32 { op(g, OP_i32_wrap_i64); op(g, OP_f32_reinterpret_i32); }
        }
        lset(g, made);
    }
    return Val { payload_ty, start, words.len as u32 }, Error.none;
}

// Resolves `project` node `id` on an already-evaluated `value`: either returns
// a data field value (`is_method = false`) or the associated method target
// (`is_method = true`) so callers like `apply` can emit a direct call without
// allocating a partial-application closure.
fn cachedProjectionFieldName(g: Generator&, m: const Module&, proj_idx: u32) -> u32 {
    let uid = (m.unit - 1) as i64;
    while g.s.proj_field_base.len < g.units.len { g.s.proj_field_base.push(0xffffffff); }
    var base = g.s.proj_field_base[uid];
    if base == 0xffffffff {
        base = g.s.proj_field_vals.len as u32;
        g.s.proj_field_base[uid] = base;
        wasmty::growFill(g.s.proj_field_vals, m.projections.len);
    }
    return g.s.proj_field_vals[(base as i64) + (proj_idx as i64)];
}
fn cacheProjectionFieldName(g: Generator&, m: const Module&, proj_idx: u32, name: u32) {
    let base = g.s.proj_field_base[(m.unit - 1) as i64];
    g.s.proj_field_vals[(base as i64) + (proj_idx as i64)] = name;
}
// A fork journals writes independently of the owner's mutable bit.
// This proof grants no permission to reuse a box, entry or payload address.
fn recordOwnedField(g: Generator&, f: Fn&, m: const Module&, id: u32, field: Val) {
    if f.exported || !isMutableOwnerTag(tagOf(g, field.ty)) || g.types.arrayFrozen(field.ty) { return; }
    var root = id;
    while m.node(root).tag == core::Tag.project {
        if squid_check_storage_types::isShared(m.types, m.typeOf(root)) { return; }
        root = m.node(root).a;
    }
    let b = localRef(m, root);
    if b != 0 && hasWritableFieldsAt(g, f, b, f.loop_depth) && !squid_check_storage_types::isShared(m.types, m.binding(b).ty) {
        recordMutableScoped(g, f, field);
    }
}
recursive fn projectFieldOrMethod(g: Generator&, f: Fn&, id: u32, value: Val) -> Val, BindingRef, bool, Error {
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    let projection = m.projection(n.b);
    let variants = m.projectionVariants(n.b);
    var name_symbol = projection.field;
    if variants.len == 1 && projection.nominal.decl == 0 && g.types.node(value.ty).tag == wasmty::Tag.tuple {
        if variants[0].field >= g.types.tupleItems(value.ty).len { return neverVal(), BindingRef { 0, 0 }, false, g.fail(m, id, "tuple projection out of range"); }
        var field_val, error = cachedTupleItem(g, f, value, variants[0].field, id);
        if error == Error.none {
            let ref_b = localRef(m, n.a);
            recordOwnedField(g, f, m, id, field_val);
            if g.types.isDomain(field_val.ty) {
                recordDomainMask(g, f, field_val);
            }
            var snapped = false;
            if id != f.non_escaping_project_node && exprMayAliasLiveOwnedRoot(g, f, m, n.a, 0) &&
                directNeedsOwnedExtractSnapshot(g, f, value.ty, field_val.ty, id) {
                let snap, serr = snapshotBox(g, f, field_val, id);
                if serr != Error.none { return neverVal(), BindingRef { 0, 0 }, false, serr; }
                field_val = snap;
                f.last_snapshot_box_node = id;
                snapped = true;
            }
            if ref_b != 0 && isUniqueBoxedAnyDepth(g, f, ref_b) {
                let is_cb, cberr = copiedBox(g, f, field_val.ty, id);
                if cberr == Error.none {
                    if !snapped && is_cb && id != f.non_escaping_project_node && !directCopiedBoxHoldsOwned(g, field_val.ty) {
                        markUniqueBoxedCheckPath(g, f, ref_b);
                    }
                    intmap::put(g.s.map_pool, f.unique_boxed_safe_refs, n.a, 1);
                }
            }
        }
        return field_val, BindingRef { 0, 0 }, false, error;
    }
    let nominal_field = variants.len != 0 && projection.nominal.decl != 0;
    let cached = cachedProjectionFieldName(g, m, n.b);
    if nominal_field && variants.len > 1 {
        var name = cached;
        if name == 0xffffffff {
            var found = false;
            var sym: u32 = 0;
            let om_unit = if projection.nominal.unit != 0 && g.hasUnit(projection.nominal.unit) { projection.nominal.unit } else { m.unit };
            let om .= g.units[om_unit - 1];
            for nom, ni in om.nominals {
                if !sameNominal(nom.identity, projection.nominal) { continue; }
                for ci in om.nominalConstructors(ni as u32) {
                    let constructor = om.constructors[ci];
                    if constructor.tag != variants[0].tag { continue; }
                    let payload = om.types.node(constructor.payload);
                    if payload.tag != types::Tag.record || variants[0].field >= payload.b { return neverVal(), BindingRef { 0, 0 }, false, g.fail(m, id, "constructor field projection"); }
                    sym = om.types.recordField(payload, variants[0].field).name;
                    found = true;
                    break;
                }
                break;
            }
            if !found { return neverVal(), BindingRef { 0, 0 }, false, g.fail(m, id, "projected constructor missing from the catalog"); }
            let resolved_name, has_name = g.types.fieldNameOf(om, sym, true);
            if !has_name { return neverVal(), BindingRef { 0, 0 }, false, g.fail(m, id, "projected field without a spelling"); }
            name = resolved_name;
            cacheProjectionFieldName(g, m, n.b, name);
        }
        var field_val, error = sharedField(g, f, value, n.b, name, id);
        if error == Error.none && id != f.non_escaping_project_node && exprMayAliasLiveOwnedRoot(g, f, m, n.a, 0) &&
            directNeedsOwnedExtractSnapshot(g, f, value.ty, field_val.ty, id) {
            let snap, serr = snapshotBox(g, f, field_val, id);
            if serr != Error.none { return neverVal(), BindingRef { 0, 0 }, false, serr; }
            field_val = snap;
            f.last_snapshot_box_node = id;
        }
        return field_val, BindingRef { 0, 0 }, false, error;
    }
    var name: u32 = cached;
    if name == 0xffffffff {
        if nominal_field {
            var found = false;
            let om_unit = if projection.nominal.unit != 0 && g.hasUnit(projection.nominal.unit) { projection.nominal.unit } else { m.unit };
            let om .= g.units[om_unit - 1];
            for nom, ni in om.nominals {
                if !sameNominal(nom.identity, projection.nominal) { continue; }
                for ci in om.nominalConstructors(ni as u32) {
                    let constructor = om.constructors[ci];
                    if constructor.tag != variants[0].tag { continue; }
                    let payload = om.types.node(constructor.payload);
                    if payload.tag != types::Tag.record || variants[0].field >= payload.b { return neverVal(), BindingRef { 0, 0 }, false, g.fail(m, id, "constructor field projection"); }
                    name_symbol = om.types.recordField(payload, variants[0].field).name;
                    found = true;
                    break;
                }
                break;
            }
            if !found { return neverVal(), BindingRef { 0, 0 }, false, g.fail(m, id, "projected constructor missing from the catalog"); }
            let resolved_name, has_name = g.types.fieldNameOf(om, name_symbol, true);
            if !has_name { return neverVal(), BindingRef { 0, 0 }, false, g.fail(m, id, "projected field without a spelling"); }
            name = resolved_name;
        } else {
            let resolved_name, has_name = g.types.fieldNameOf(m, name_symbol, true);
            if !has_name { return neverVal(), BindingRef { 0, 0 }, false, g.fail(m, id, "projected field without a spelling"); }
            name = resolved_name;
        }
        cacheProjectionFieldName(g, m, n.b, name);
    }
    var record = value;
    if g.types.node(value.ty).tag == wasmty::Tag.nominal {
        let is_pk, pk_bytes, pk_err = g.types.packedBitfieldCarrier(value.ty);
        if pk_err != Error.none { return neverVal(), BindingRef { 0, 0 }, false, g.typeFailure(m, id); }
        if is_pk {
            let cases, cerr = g.types.variants(value.ty);
            if cerr != Error.none { return neverVal(), BindingRef { 0, 0 }, false, g.typeFailure(m, id); }
            let payload_ty = g.types.variant_payloads[cases.payloads];
            let pos = g.types.findField(payload_ty, name);
            if pos >= 0 {
                let fty = g.types.recordField(payload_ty, pos).ty;
                let bslot = g.types.meta[value.ty].packed_bit_slot;
                let bf = g.types.packed_bit_fields[(bslot.start as i64) + pos];
                let fval, eerr = emitExtractBitField(g, f, w(g, value, 0), pk_bytes == 8, bf, fty, id);
                return fval, BindingRef { 0, 0 }, false, eerr;
            }
        }
        let cases, error = g.types.variants(value.ty);
        if error != Error.none { return neverVal(), BindingRef { 0, 0 }, false, g.typeFailure(m, id); }
        if cases.len == 1 {
            let unwrapped, error = unwrapVariant(g, f, value, g.types.variant_tags[cases.tags], id);
            if error != Error.none { return neverVal(), BindingRef { 0, 0 }, false, error; }
            record = unwrapped;
        } else if nominal_field && variants.len == 1 {
            let unwrapped, error = unwrapVariant(g, f, value, variants[0].tag, id);
            if error != Error.none { return neverVal(), BindingRef { 0, 0 }, false, error; }
            record = unwrapped;
        }
    }
    let position = g.types.findField(record.ty, name);
    if position >= 0 {
        var field_val, error = cachedRecordField(g, f, record, position, id);
        if error == Error.none {
            let ref_b = localRef(m, n.a);
            recordOwnedField(g, f, m, id, field_val);
            if g.types.isDomain(field_val.ty) {
                recordDomainMask(g, f, field_val);
            }
            var snapped = false;
            if id != f.non_escaping_project_node && exprMayAliasLiveOwnedRoot(g, f, m, n.a, 0) &&
                directNeedsOwnedExtractSnapshot(g, f, value.ty, field_val.ty, id) {
                let snap, serr = snapshotBox(g, f, field_val, id);
                if serr != Error.none { return neverVal(), BindingRef { 0, 0 }, false, serr; }
                field_val = snap;
                f.last_snapshot_box_node = id;
                snapped = true;
            }
            if ref_b != 0 && isUniqueBoxedAnyDepth(g, f, ref_b) {
                let is_cb, cberr = copiedBox(g, f, field_val.ty, id);
                if cberr == Error.none {
                    if !snapped && is_cb && id != f.non_escaping_project_node && !directCopiedBoxHoldsOwned(g, field_val.ty) {
                        markUniqueBoxedCheckPath(g, f, ref_b);
                    }
                    intmap::put(g.s.map_pool, f.unique_boxed_safe_refs, n.a, 1);
                }
            }
        }
        return field_val, BindingRef { 0, 0 }, false, error;
    }
    if nominal_field { return neverVal(), BindingRef { 0, 0 }, false, g.fail(m, id, "projected field missing"); }
    if tagOf(g, value.ty) == wasmty::Tag.record { return neverVal(), BindingRef { 0, 0 }, false, g.fail(m, id, "projected field missing"); }
    var target, has_target, has_identity = g.dispatchTargetForReceiver(m, m.typeOf(n.a), value.ty, projection.field, types::Operator.none);
    if !has_identity {
        g.failOpen(m, id);
        g.put("member of a ");
        g.put(wasmty::tagName(g.types.node(value.ty).tag));
        return neverVal(), BindingRef { 0, 0 }, false, g.failClose();
    }
    if !has_target {
        let spelling = m.fieldSpelling(name_symbol);
        if !spelling.present { return neverVal(), BindingRef { 0, 0 }, false, g.fail(m, id, "projected field without a spelling"); }
        let want_spell = spelling.value;
        var found_trait = BindingRef { 0, 0 };
        for unit in g.units {
            for impl_ in unit.implementations {
                let head_list = unit.types.list(impl_.head);
                if head_list.len == 0 { continue; }
                var match_env = Env {};
                g.types.match_(unit, head_list[0], value.ty, match_env);
                let lowered, lerr = g.types.lower(unit, head_list[0], match_env);
                if lerr != Error.none { continue; }
                if !g.types.sameImplType(lowered, value.ty) {
                    continue;
                }
                for member in unit.implementation_members[impl_.members.start..impl_.members.start + impl_.members.len] {
                    if member.kind != iface::ImplementationMemberKind.value { continue; }
                    let msp = unit.fieldSpelling(member.name);
                    if !msp.present || msp.value != want_spell { continue; }
                    let cand = g.resolve(unit, BindingRef { member.target.unit, member.target.binding });
                    if found_trait.binding != 0 && found_trait != cand { return neverVal(), BindingRef { 0, 0 }, false, g.fail(m, id, "ambiguous trait member on comptime field"); }
                    found_trait = cand;
                }
            }
        }
        if found_trait.binding != 0 {
            target = found_trait;
            has_target = true;
        }
    }
    if !has_target {
        let spelling = m.fieldSpelling(name_symbol);
        g.failOpen(m, id);
        g.put("no member ");
        if spelling.present { g.put(spelling.value); }
        g.put(" for this receiver");
        return neverVal(), BindingRef { 0, 0 }, false, g.failClose();
    }
    if n.borrow != core::not_borrowed && borrowsReceiver(g, f, m, id, target, value.ty) {
        return neverVal(), BindingRef { 0, 0 }, false, g.failCode(m, id, squid_check_diagnostic_code::Code.own_argument, "");
    }
    return neverVal(), target, true, Error.none;
}
// Whether member `id` of a value of type `ty` calls a method that takes its
// receiver over, on a value that the function only borrows.
fn borrowsReceiver(g: Generator&, f: Fn&, m: const Module&, id: u32, target: BindingRef, ty: Ty) -> bool {
    if !g.hasUnit(target.unit) { return false; }
    let tm .= g.units[target.unit - 1];
    let method = tm.binding(target.binding);
    let arrow = tm.types.node(method.scheme.root);
    var takes = (method.capability_parameters.own & 1) != 0;
    if !takes && arrow.tag == types::Tag.function {
        let first = tm.types.node(arrow.a);
        takes = first.tag == types::Tag.usage && first.b == types::usageCode(squid_parse_ast::usagekind_own);
    }
    if !takes { return false; }
    var walked: Ty[>..<] = [];
    if !ownsArray(g, ty, walked) { return false; }
    if m.node(id).borrow < core::conditional_borrow { return true; }
    return borrowedInput(g, f, m, m.node(id).borrow, id) != 0;
}
fn returnsLoan(g: Generator&, f: Fn&, m: const Module&, id: u32) -> bool {
    let target = g.resolve(m, m.reference(id));
    if !g.hasUnit(target.unit) { return false; }
    let ty = m.typeOf(id);
    // An unused polymorphic function in a discarded value has no
    // concrete result. Only a specialization can give an array away.
    let result, error = g.types.lower(m, uniq::finalType(m, ty), f.env);
    if error != Error.none { g.dropFailure(); return false; }
    var walked: Ty[>..<] = [];
    if !ownsArray(g, result, walked) { return false; }
    let owner .= g.units[target.unit - 1];
    g.recordInlined(target.unit, target.binding);
    var signature = m.types.node(ty);
    var inputs: Ty[>..<] = [];
    var budget: i64 = 64;
    while signature.tag == types::Tag.function {
        let receiver, error = g.types.lower(m, signature.a, f.env);
        if error != Error.none { g.dropFailure(); return true; }
        inputs.push(receiver);
        signature = m.types.node(signature.b);
    }
    for _, pos in inputs { if uniq::callArgumentLoan(g, owner, target.binding, pos, inputs[..], budget) != 0 { return true; } }
    return false;
}
fn borrowedInput(g: Generator&, f: Fn&, m: const Module&, mark: u32, receiver: u32) -> u32 {
    var input = receiver;
    var borrowed = true;
    let words = m.borrowedIf(mark);
    var at: i64 = if m.freshResult(mark) { 1 } else { 0 };
    while at < words.len {
        let part = words[at];
        at += 1;
        if part == 0 {
            if borrowed { return input; }
            input = receiver;
            borrowed = true;
        } else if input == 0 {
            input = part;
            let ty, error = g.types.lower(m, m.typeOf(input), f.env);
            if error != Error.none { g.dropFailure(); continue; }
            borrowed = holdsArray(g, ty);
        } else {
            if at >= words.len { return input; }
            let argument = words[at];
            at += 1;
            if borrowed { borrowed = preservesBorrow(g, f, m, part, argument); }
        }
    }
    return 0;
}
// Whether a value of `ty` holds an array a caller can write. String
// keeps its bytes private, as in Part.writable of check/uniqueness.goose.
recursive fn ownsArray(g: Generator&, ty: Ty, walked: Ty[>..<]&) -> bool {
    let n = g.types.node(ty);
    match n.tag {
        array => { return n.b != 1; },
        packed, seq => { return true; },
        tuple => {
            for at in 0..(n.b as i64) { if ownsArray(g, g.types.words[n.a + at], walked) { return true; } }
            return false;
        },
        record => {
            for index in 0..(n.b as i64) { if ownsArray(g, g.types.recordField(ty, index).ty, walked) { return true; } }
            return false;
        },
        nominal => {
            if isPreludeStringDirect(g, ty) { return false; }
            for earlier in walked { if earlier == ty { return false; } }
            walked.push(ty);
            let cases, error = g.types.variants(ty);
            if error != Error.none { g.dropFailure(); return true; }
            for at in 0..(cases.len as i64) { if ownsArray(g, g.types.variant_payloads[cases.payloads + at], walked) { return true; } }
            return false;
        },
        _ => { return false; },
    }
}
// Values of a function's own that get into its result by way of `calls`.
struct GivenReads {
    calls: u32[64] = [0; 64],
    values: u32[64] = [0; 64],
    count: i64 = 0
}
// Finds a part of a member's result that can hold a part of an input at these
// types, or 0. A function counts as what it returns in the end.
fn lentPart(g: Generator&, f: Fn&, m: const Module&, mark: u32) -> u32 {
    let words = m.borrowedIf(mark);
    var given = GivenReads {};
    var at: i64 = 0;
    while at < words.len {
        let part = words[at];
        let edges = words[at + 2..at + 2 + (words[at + 1] as i64) * 4];
        at += 2 + edges.len;
        let ty, error = g.types.lower(m, m.typeOf(part), f.env);
        if error != Error.none { g.dropFailure(); } else if !holdsArray(g, finalResult(g, ty)) { continue; }
        let found = reachesInput(g, f, m, edges, false, given);
        if found != 0 { return if found == not_a_read { part } else { found }; }
    }
    return 0;
}
// Whether an input gets into the result by these edges. With `twice`, a read
// of a value that gets into it by another read as well. 0 if there is none.
let not_a_read: u32 = 0xffffffff;
fn reachesInput(g: Generator&, f: Fn&, m: const Module&, edges: const u32[:], twice: bool, given: GivenReads&) -> u32 {
    var states: i64 = 2;
    for index in 0..edges.len { if index % 4 < 2 { states = max(states, edges[index] as i64 + 1); } }
    // The edges of each state, as a list. 0 ends it.
    var first: u32[>..<] = [];
    first.resize(states, 0);
    var next: u32[>..<] = [];
    for index in 0..edges.len / 4 {
        let from = edges[index * 4];
        next.push(first[from]);
        first[from] = (index as! u32) + 1;
    }
    var seen: bool[>..<] = [];
    seen.resize(states, false);
    var open: u32[>..<] = [];
    open.push(0);
    seen[0] = true;
    while open.len != 0 {
        let state = open[open.len - 1];
        open.pop();
        var edge = first[state];
        while edge != 0 {
            let at = (edge as i64 - 1) * 4;
            edge = next[edge - 1];
            let to = edges[at + 1];
            if seen[to] || (edges[at + 2] == 0 && edges[at + 3] != 0) { continue; }
            if edges[at + 2] != 0 && (!canHold(g, f, m, edges[at + 2]) || !preservesBorrow(g, f, m, edges[at + 2], edges[at + 3])) { continue; }
            if to == 1 && !twice { return not_a_read; }
            seen[to] = true;
            open.push(to);
        }
    }
    if !twice { return 0; }
    for index in 0..edges.len / 4 {
        let at = index * 4;
        let test = edges[at + 2];
        if edges[at + 3] == 0 || !seen[edges[at]] || !seen[edges[at + 1]] || !canHold(g, f, m, edges[at + 3]) { continue; }
        if test == 0 { return edges[at + 3]; }
        if edges[at] != edges[at + 1] { continue; }
        // Too many to look into: any of the calls can give it back.
        if given.count == given.calls.len { return edges[at + 3]; }
        given.calls[given.count] = test;
        given.values[given.count] = edges[at + 3];
        given.count += 1;
    }
    return 0;
}
// Whether call `id` can give a part of what it is lent. The types say so,
// except for a function that takes over another input, such as `func add
// (own rows) -> row => rows.push row.copy`: its body does.
fn givesLent(g: Generator&, f: Fn&, m: const Module&, id: u32) -> bool {
    var head = id;
    while m.node(head).tag == core::Tag.apply { head = m.node(head).a; }
    let n = m.node(head);
    var target = BindingRef { 0, 0 };
    var ty: u32 = 0;
    var receiver: Ty = 0;
    if n.tag == core::Tag.call {
        target = g.resolve(m, m.call(head).target);
        ty = m.call(head).callee_type;
    } else if n.tag == core::Tag.reference {
        target = g.resolve(m, m.reference(head));
        ty = m.typeOf(head);
    } else if n.tag == core::Tag.project {
        let source, error = g.types.lower(m, m.typeOf(n.a), f.env);
        if error != Error.none { g.dropFailure(); return true; }
        let found, known, _ = g.dispatchTargetForReceiver(m, m.typeOf(n.a), source, m.projection(n.b).field, types::Operator.none);
        if !known { return true; }
        target = found;
        ty = m.typeOf(head);
        receiver = source;
    } else { return true; }
    if !g.hasUnit(target.unit) { return true; }
    let owner .= g.units[target.unit - 1];
    let body .= owner.body(target.binding);
    if !body || !body.is_function { return true; }
    // A stream takes over the state of its reader, which is not an input.
    var inputs: u32 = 0;
    while inputs < 31 && (inputs as i64) < owner.bodyParameters(body).len && !uniq::isProducer(owner, uniq::typeAfter(owner, body.scheme.root, inputs as i64)) { inputs += 1; }
    if uniq::readerOwnMask(owner, target.binding) & (((1 as u32) << inputs) - 1) == 0 { return true; }
    g.recordInlined(target.unit, target.binding);
    if body.lent_result == core::not_borrowed { return false; }
    var signature, error = g.types.lower(m, ty, f.env);
    if error != Error.none { g.dropFailure(); return true; }
    if receiver != 0 {
        let whole, error = g.types.function(receiver, signature);
        if error != Error.none { g.dropFailure(); return true; }
        signature = whole;
    }
    var env = Env {};
    g.types.match_(owner, owner.binding(target.binding).ty, signature, env);
    if g.solveObligationsPublic(owner, body.scheme.obligations, env) != Error.none { g.dropFailure(); }
    let outer = f.env;
    f.env = env;
    let part = lentPart(g, f, owner, body.lent_result);
    f.env = outer;
    return part != 0;
}
// Whether call `call` can give a part of its input `input` at these types.
fn lendsInput(g: Generator&, f: Fn&, m: const Module&, call: u32, input: u32) -> bool {
    var head = call;
    while m.node(head).tag == core::Tag.apply { head = m.node(head).a; }
    // 0 is the receiver of a method.
    let argument = if m.node(head).tag == core::Tag.project && m.node(head).a == input { 0 } else { input };
    return leadsToArray(g, f, m, input) && preservesBorrow(g, f, m, call, argument) && givesLent(g, f, m, call);
}
// The read or the call that puts one array into two places of a result, or 0.
fn heldTwice(g: Generator&, f: Fn&, m: const Module&, mark: u32) -> u32 {
    let words = m.borrowedIf(mark);
    var given = GivenReads {};
    var at: i64 = 0;
    while at < words.len {
        let part = words[at];
        let edges = words[at + 2..at + 2 + (words[at + 1] as i64) * 4];
        at += 2 + edges.len;
        let ty, error = g.types.lower(m, m.typeOf(part), f.env);
        if error != Error.none { g.dropFailure(); } else if !holdsArray(g, finalResult(g, ty)) { continue; }
        // Something else holds this part of what a handler gets, or the input of
        // a call that can give it. See `judgeKept`.
        if edges.len >= 8 && edges[0] == 1 && edges[1] == 1 {
            var lent = if edges[2] == 0 { leadsToArray(g, f, m, edges[3]) } else { lendsInput(g, f, m, edges[2], edges[3]) };
            // `clone (first rows)` gives nothing of `rows`.
            for index in 2..edges.len / 4 { lent = lent && lendsInput(g, f, m, edges[index * 4 + 2], edges[index * 4 + 3]); }
            if lent { return if edges[2] == 0 { part } else { edges[3] }; }
            continue;
        }
        let found = reachesInput(g, f, m, edges, true, given);
        if found != 0 { return if found == not_a_read { part } else { found }; }
    }
    for index in 0..given.count { if givesLent(g, f, m, given.calls[index]) { return given.values[index]; } }
    return 0;
}
// Whether `f x` gives a function that took over an array for all its calls.
// The checker refuses this where the types say so. In `func hold (f: own s
// -> r) -> (s: own s) => { run: f s }` only the instance does.
fn keepsInput(g: Generator&, f: Fn&, m: const Module&, id: u32) -> bool {
    let n = m.node(id);
    if uniq::typeTaking(m, m.typeOf(n.a)) & 1 == 0 || !uniq::functionLater(m, n.ty) || uniq::typeTaking(m, n.ty) != 0 { return false; }
    let result, error = g.types.lower(m, n.ty, f.env);
    if error != Error.none { g.dropFailure(); return false; }
    return tagOf(g, result) == wasmty::Tag.function && canHold(g, f, m, n.b);
}
// Whether the value of node `id` can hold an array at these types.
fn canHold(g: Generator&, f: Fn&, m: const Module&, id: u32) -> bool {
    let ty, error = g.types.lower(m, m.typeOf(id), f.env);
    if error != Error.none { g.dropFailure(); return true; }
    // A view of rows gives the rows.
    let tag = tagOf(g, ty);
    if tag == wasmty::Tag.view || tag == wasmty::Tag.ref { return holdsArray(g, g.types.node(ty).a); }
    return tag == wasmty::Tag.function || holdsArray(g, ty);
}
fn holdsArray(g: Generator&, ty: Ty) -> bool {
    var walked: Ty[>..<] = [];
    return ownsArray(g, ty, walked);
}
// Whether a collection whose own storage was given away still holds arrays.
fn holdsRows(g: Generator&, ty: Ty) -> bool {
    let n = g.types.node(ty);
    if n.tag == wasmty::Tag.array || n.tag == wasmty::Tag.packed || n.tag == wasmty::Tag.seq { return holdsArray(g, n.a); }
    return holdsArray(g, ty);
}
fn finalResult(g: const Generator&, ty: Ty) -> Ty {
    var result = ty;
    while tagOf(g, result) == wasmty::Tag.function { result = g.types.node(result).b; }
    return result;
}
// Whether an array can be reached from the value of node `id`, also by a view, a
// link or a function somewhere inside it.
fn leadsToArray(g: Generator&, f: Fn&, m: const Module&, id: u32) -> bool {
    let ty, error = g.types.lower(m, m.typeOf(id), f.env);
    if error != Error.none { g.dropFailure(); return true; }
    if holdsArray(g, ty) { return true; }
    var parts: Ty[>..<] = [];
    partTypes(g, ty, parts);
    for part in parts {
        match tagOf(g, part) {
            array, packed, seq, ref, view, link, cell, function, provider, state_provider, domain => { return true; },
            _ => {},
        }
    }
    return false;
}
// Lists the types that `ty` is made of.
fn partTypes(g: Generator&, ty: Ty, parts: Ty[>..<]&) {
    parts.push(ty);
    var at: i64 = 0;
    while at < parts.len {
        let part = parts[at];
        at += 1;
        let n = g.types.node(part);
        var next: Ty[>..<] = [];
        match n.tag {
            array, packed, seq => { next.push(n.a); },
            tuple => { for index in 0..(n.b as i64) { next.push(g.types.words[n.a + index]); } },
            record => { for index in 0..(n.b as i64) { next.push(g.types.recordField(part, index).ty); } },
            nominal => {
                if isPreludeStringDirect(g, part) { continue; }
                let cases, error = g.types.variants(part);
                if error != Error.none { g.dropFailure(); continue; }
                for index in 0..(cases.len as i64) { next.push(g.types.variant_payloads[cases.payloads + index]); }
            },
            _ => {},
        }
        for child in next {
            var known = false;
            for earlier in parts { if earlier == child { known = true; break; } }
            if !known { parts.push(child); }
        }
    }
}
// Whether an array in a value of type `result` can be one in an `input`.
fn sharesArray(g: Generator&, input: Ty, result: Ty) -> bool {
    var given: Ty[>..<] = [];
    partTypes(g, input, given);
    var made: Ty[>..<] = [];
    partTypes(g, result, made);
    for part in made {
        let tag = tagOf(g, part);
        if tag != wasmty::Tag.array && tag != wasmty::Tag.packed && tag != wasmty::Tag.seq { continue; }
        for other in given { if other == part { return true; } }
    }
    return false;
}
// Whether `target` is a trait's member. `lentMember` holds every
// implementation to a result of its own.
fn isTraitMember(g: const Generator&, target: BindingRef) -> bool {
    let owner .= g.units[target.unit - 1];
    let body .= owner.body(target.binding);
    if body && owner.node(body.root).tag == core::Tag.contract_method { return true; }
    for member in owner.implementation_members {
        if member.target.binding == target.binding && (member.target.unit == 0 || member.target.unit == owner.unit) { return true; }
    }
    return false;
}
// Whether member call `id`, whose result the function relies on being its
// own, gives a part of its receiver or of an argument instead.
fn borrowsResult(g: Generator&, f: Fn&, m: const Module&, id: u32) -> bool {
    // A part of the result that nothing reads can have no type.
    let ty, error = g.types.lower(m, m.typeOf(id), f.env);
    var walked: Ty[>..<] = [];
    if error != Error.none { g.dropFailure(); } else if !ownsArray(g, ty, walked) { return false; }
    if m.node(id).tag == core::Tag.call {
        for child in m.call(id).arguments { if lendsPart(g, f, m, id, child) { return true; } }
        return false;
    }
    if preservesBorrow(g, f, m, id, 0) { return true; }
    var at = id;
    while m.node(at).tag == core::Tag.apply {
        let child = m.node(at).b;
        at = m.node(at).a;
        if lendsPart(g, f, m, id, child) { return true; }
    }
    return false;
}
// Whether `id`, a member or a named function that lacks arguments, may give a part of what it is lent.
fn memberLends(g: Generator&, f: Fn&, m: const Module&, id: u32) -> bool {
    // The caller's type decides whether this is a function. Nothing calls one
    // that has no type here.
    var ty, error = g.types.lower(m, m.typeOf(id), f.env);
    if error != Error.none { g.dropFailure(); return false; }
    if tagOf(g, ty) != wasmty::Tag.function { return false; }
    var head = id;
    var inputs: Ty[>..<] = [];
    while m.node(head).tag == core::Tag.apply {
        let given, error = g.types.lower(m, m.typeOf(m.node(head).b), f.env);
        if error != Error.none { g.dropFailure(); return true; }
        inputs.push(given);
        head = m.node(head).a;
    }
    let member = m.node(head);
    if member.tag != core::Tag.project && member.tag != core::Tag.reference { return false; }
    for left in 0..inputs.len / 2 {
        let right = inputs.len - 1 - left;
        let given = inputs[left];
        inputs[left] = inputs[right];
        inputs[right] = given;
    }
    let named = member.tag == core::Tag.reference;
    var raw: u32 = 0;
    var field: u32 = 0;
    var receiver: Ty = 0;
    var target = BindingRef { 0, 0 };
    var found = true;
    if named { target = g.resolve(m, m.reference(head)); } else {
        raw = m.typeOf(member.a);
        let lowered, failed = g.types.lower(m, raw, f.env);
        if failed != Error.none { g.dropFailure(); return true; }
        receiver = lowered;
        field = m.projection(member.b).field;
        let selected, known, _ = g.dispatchTargetForReceiver(m, raw, receiver, field, types::Operator.none);
        target = selected;
        found = known;
    }
    // A function that the member returned was checked where it was made.
    var missing: i64 = 0;
    if found && g.hasUnit(target.unit) {
        let owner .= g.units[target.unit - 1];
        g.recordInlined(target.unit, target.binding);
        var signature = owner.types.node(owner.binding(target.binding).scheme.root);
        while signature.tag == types::Tag.function { missing += 1; signature = owner.types.node(signature.b); }
        missing -= inputs.len;
        if !named { missing -= 1; }
    }
    if missing <= 0 { return false; }
    while missing > 0 && tagOf(g, ty) == wasmty::Tag.function {
        missing -= 1;
        let arrow = g.types.node(ty);
        inputs.push(arrow.a);
        ty = arrow.b;
    }
    var walked: Ty[>..<] = [];
    if !ownsArray(g, ty, walked) { return false; }
    var budget: i64 = 64;
    if !named && g.borrowedMember(m, receiver, field, raw, true, budget) != 0 { return true; }
    for given, at in inputs {
        walked.clear();
        budget = 64;
        if !ownsArray(g, given, walked) { continue; }
        if named {
            if uniq::callArgumentLoan(g, g.units[target.unit - 1], target.binding, at, inputs[..], budget) != 0 { return true; }
        } else if g.borrowedMember(m, receiver, field, raw, true, budget, uniq::MemberArgument { position: at + 1, source: given }) != 0 { return true; }
    }
    return false;
}
// Whether method `target`, which an operator or a contract selected, may give
// a part of one of its arguments as its `result`.
fn targetLends(g: Generator&, target: BindingRef, given: const Ty[:], result: Ty) -> bool {
    var walked: Ty[>..<] = [];
    if !g.hasUnit(target.unit) || !ownsArray(g, result, walked) { return false; }
    g.recordInlined(target.unit, target.binding);
    let owner .= g.units[target.unit - 1];
    for ty, position in given {
        if ty == wasmty::never { break; }
        walked.clear();
        var budget: i64 = 64;
        if ownsArray(g, ty, walked) && uniq::callArgumentLoan(g, owner, target.binding, position, given, budget) != 0 { return true; }
    }
    return false;
}
fn lendsPart(g: Generator&, f: Fn&, m: const Module&, id: u32, child: u32) -> bool {
    let given, error = g.types.lower(m, m.typeOf(child), f.env);
    if error != Error.none { g.dropFailure(); return false; }
    var walked: Ty[>..<] = [];
    return ownsArray(g, given, walked) && preservesBorrow(g, f, m, id, child);
}
// The type of node `id`, or 0.
fn knownType(g: Generator&, f: Fn&, m: const Module&, id: u32) -> Ty {
    let ty, error = g.types.lower(m, m.typeOf(id), f.env);
    if error != Error.none { g.dropFailure(); return 0; }
    return ty;
}
fn preservesBorrow(g: Generator&, f: Fn&, m: const Module&, id: u32, argument: u32) -> bool {
    match m.node(id).tag {
        // `argument` is a part of the value that `id` makes. An operation on
        // a collection makes a new one that shares the elements.
        array, record, product, storage, array_op, update => {
            let part, error = g.types.lower(m, m.typeOf(argument), f.env);
            if error != Error.none { g.dropFailure(); return true; }
            let made, problem = g.types.lower(m, m.typeOf(id), f.env);
            if problem != Error.none { g.dropFailure(); return true; }
            if m.node(id).tag == core::Tag.storage && m.node(id).c == squid_check_storage_ops::opCode(squid_check_storage_ops::Op.copy) {
                return holdsBorrow(g, made);
            }
            let tag = m.node(id).tag;
            if (tag == core::Tag.storage || tag == core::Tag.array_op) && (part == made || m.children(id)[0] == argument) { return holdsRows(g, part); }
            return holdsArray(g, part);
        },
        _ => {},
    }
    var head = id;
    var count: i64 = 0;
    var position: i64 = -1;
    var budget: i64 = 64;
    while m.node(head).tag == core::Tag.apply {
        if m.node(head).b == argument { position = count; }
        head = m.node(head).a;
        count += 1;
    }
    let member = m.node(head);
    // A named call taking a generic receiver can select a copy of
    // the item. Resolve that path below even if the caller supplied a
    // stream. An explicit producer parameter lends what it yields.
    if argument != 0 && member.tag != core::Tag.project &&
        (member.tag != core::Tag.call || !uniq::borrowVariable(m, m.typeOf(argument))) {
        let source, error = g.types.lower(m, m.typeOf(argument), f.env);
        if error != Error.none { g.dropFailure(); return true; }
        if tagOf(g, source) == wasmty::Tag.function {
            let step = g.types.node(g.types.node(source).a);
            if step.tag == wasmty::Tag.function && tagOf(g, step.b) == wasmty::Tag.function { return holdsArray(g, g.types.node(step.b).a); }
        }
    }
    // The step of a producer passes its item on.
    if member.tag == core::Tag.reference && argument != 0 && m.localBinding(head) != 0 && m.binding(m.localBinding(head)).kind == iface::Kind.parameter {
        let item, error = g.types.lower(m, m.typeOf(argument), f.env);
        if error != Error.none { g.dropFailure(); return true; }
        return holdsArray(g, item);
    }
    if member.tag == core::Tag.project {
        if argument == 0 {
            let result, err = g.types.lower(m, m.typeOf(id), f.env);
            if err != Error.none { g.dropFailure(); return true; }
            if result <= wasmty::never { return false; }
            if holdsBorrow(g, result) { return true; }
        }
        let receiver, error = g.types.lower(m, m.typeOf(member.a), f.env);
        if error != Error.none { g.dropFailure(); return true; }
        let field = m.projection(member.b).field;
        if argument == 0 { return g.borrowedMember(m, receiver, field, m.typeOf(member.a), head != id, budget) != 0; }
        // A receiver is an argument only where the member takes it over.
        if argument == member.a { return holdsArray(g, receiver); }
        let value, problem = g.types.lower(m, m.typeOf(argument), f.env);
        if problem != Error.none { g.dropFailure(); return true; }
        // The member can put an input that it takes over into its result.
        var call = id;
        while m.node(call).tag == core::Tag.apply && m.node(call).b != argument { call = m.node(call).a; }
        if m.node(call).tag == core::Tag.apply && uniq::typeTaking(m, m.typeOf(m.node(call).a)) & 1 != 0 { return holdsArray(g, value); }
        let selected, found, _ = g.dispatchTargetForReceiver(m, m.typeOf(member.a), receiver, field, types::Operator.none);
        if found && count - position < 32 && g.hasUnit(selected.unit) && (uniq::readerOwnMask(g.units[selected.unit - 1], selected.binding) >> ((count - position) as! u32)) & 1 != 0 { return holdsArray(g, value); }
        return g.borrowedMember(m, receiver, field, m.typeOf(member.a), true, budget, uniq::MemberArgument { position: count - position, source: value }) != 0;
    }
    var target = BindingRef { 0, 0 };
    if member.tag == core::Tag.associated {
        let left, error = g.types.lower(m, m.typeOf(member.a), f.env);
        if error != Error.none { g.dropFailure(); return true; }
        var right = wasmty::never;
        if member.b != 0 {
            let other, problem = g.types.lower(m, m.typeOf(member.b), f.env);
            if problem != Error.none { g.dropFailure(); return true; }
            right = other;
        }
        if isScalarTag(tagOf(g, left)) && (member.b == 0 || isScalarTag(tagOf(g, right))) { return false; }
        let selected, found, _ = operatorTarget(g, m, member, left, right, member.b != 0);
        if !found { return true; }
        target = selected;
        position = if argument == member.a { 0 } else { 1 };
    } else if member.tag == core::Tag.call {
        let call = m.call(head);
        target = g.resolve(m, call.target);
        // `(nth rows) 0`
        if position >= 0 { position = call.arguments.len + count - 1 - position; }
        for child, i in call.arguments { if child == argument { position = i; break; } }
    } else if member.tag == core::Tag.reference && position >= 0 {
        target = g.resolve(m, m.reference(head));
        position = count - 1 - position;
    }
    if position < 0 || !g.hasUnit(target.unit) { return true; }
    g.recordInlined(target.unit, target.binding);
    let owner .= g.units[target.unit - 1];
    let receiver, error = g.types.lower(m, m.typeOf(argument), f.env);
    if error != Error.none { g.dropFailure(); return true; }
    // The callee can put an input that it takes over into its result.
    if position < 32 && (uniq::readerOwnMask(owner, target.binding) >> (position as! u32)) & 1 != 0 { return holdsArray(g, receiver); }
    if isTraitMember(g, target) { return false; }
    if member.tag == core::Tag.call && owner.binding(target.binding).scheme.obligations.len != 0 {
        let arguments = m.call(head).arguments;
        if arguments.len > 1 {
            // Some arguments are still generic during inference. Leave
            // those slots unknown. Only a path that needs one of them
            // should keep a loan alive.
            var known: u32[16] = [0;16];
            var formal = owner.binding(target.binding).scheme.root;
            for child in arguments {
                let arrow = owner.types.node(formal);
                if arrow.tag != types::Tag.function { break; }
                let ty, problem = g.types.lower(m, m.typeOf(child), f.env);
                if problem != Error.none { g.dropFailure(); }
                else { uniq::rememberInput(g, owner, target.binding, uniq::unwrapUsage(owner, arrow.a), ty, known); }
                formal = arrow.b;
            }
            if uniq::borrowVariable(owner, formal) {
                let result, problem = g.types.lower(m, m.typeOf(head), f.env);
                if problem != Error.none { g.dropFailure(); }
                else { uniq::rememberInput(g, owner, target.binding, formal, result, known); }
            }
            return uniq::argumentLoan(g, owner, target.binding, position, receiver, budget, known[..]) != 0;
        }
    }
    var given: Ty[>..<] = [];
    if member.tag == core::Tag.call {
        for child in m.call(head).arguments { given.push(knownType(g, f, m, child)); }
    } else if member.tag == core::Tag.associated {
        given.push(knownType(g, f, m, member.a));
        given.push(if member.b != 0 { knownType(g, f, m, member.b) } else { 0 });
    } else {
        given.resize(max(count, position + 1), 0);
        var at = id;
        while m.node(at).tag == core::Tag.apply { count -= 1; given[count] = knownType(g, f, m, m.node(at).b); at = m.node(at).a; }
    }
    if position >= given.len { given.resize(position + 1, 0); }
    given[position] = receiver;
    return uniq::callArgumentLoan(g, owner, target.binding, position, given[..], budget) != 0;
}
// Direct field projection from a boxed array element (`arr[i].f1.f2`) without
// stack-allocating and `memory.copy`ing the entire outer element block.
fn tryProjectBoxedArrayElement(g: Generator&, f: Fn&, id: u32) -> Val, bool, Error {
    let m .= g.units[f.unit - 1];
    var proj_nodes: u32[8] = [0; 8];
    var proj_len: i64 = 0;
    var cursor = id;
    while m.node(cursor).tag == core::Tag.project && proj_len < 8 {
        proj_nodes[proj_len] = cursor;
        proj_len += 1;
        cursor = m.node(cursor).a;
    }
    if proj_len == 0 { return neverVal(), false, Error.none; }
    var arr_node: u32 = 0;
    var idx_node: u32 = 0;
    let cn = m.node(cursor);
    if cn.tag == core::Tag.array_op && m.arrayOperation(cursor) == squid_backend_collection_ops::Op.get {
        let ch = m.children(cursor);
        if ch.len == 2 { arr_node = ch[0]; idx_node = ch[1]; }
    } else if cn.tag == core::Tag.storage {
        let op_k, ok = squid_check_storage_ops::opFromCode(cn.c);
        if ok == squid_error::Error.none && op_k == squid_check_storage_ops::Op.read {
            let ch = m.children(cursor);
            if ch.len == 2 { arr_node = ch[0]; idx_node = ch[1]; }
        }
    }
    if arr_node == 0 { return neverVal(), false, Error.none; }
    let arr_ty, aterr = g.types.lower(m, m.typeOf(arr_node), f.env);
    if aterr != Error.none { g.dropFailure(); return neverVal(), false, Error.none; }
    let arr_tag = tagOf(g, arr_ty);
    if arr_tag != wasmty::Tag.array && arr_tag != wasmty::Tag.view {
        return neverVal(), false, Error.none;
    }
    let elem_ty, eerr = g.types.lower(m, m.typeOf(cursor), f.env);
    if eerr != Error.none { g.dropFailure(); return neverVal(), false, Error.none; }
    let is_cb, cberr = copiedBox(g, f, elem_ty, cursor);
    if cberr != Error.none { return neverVal(), false, Error.none; }
    if !is_cb {
        let is_bx, bxerr = isBoxed(g, f, elem_ty, cursor);
        if bxerr != Error.none || is_bx {
            return neverVal(), false, Error.none;
        }
    }
    // Verify the entire projection chain resolves purely to static inline record
    // fields at fixed byte offsets before emitting any code.
    var cur_ty = elem_ty;
    var total_offset: u32 = 0;
    var first_pos: i64 = -1;
    var step = proj_len;
    while step > 0 {
        step -= 1;
        let pid = proj_nodes[step];
        if cur_ty != elem_ty {
            let cur_cb, cur_cberr = copiedBox(g, f, cur_ty, pid);
            if cur_cberr != Error.none { return neverVal(), false, Error.none; }
            if !cur_cb {
                let cur_bx, cur_bxerr = isBoxed(g, f, cur_ty, pid);
                if cur_bxerr != Error.none || cur_bx {
                    return neverVal(), false, Error.none;
                }
            }
        }
        let pn = m.node(pid);
        let projection = m.projection(pn.b);
        let variants = m.projectionVariants(pn.b);
        if variants.len > 1 { return neverVal(), false, Error.none; }
        if variants.len == 1 && projection.nominal.decl == 0 { return neverVal(), false, Error.none; }
        var record_ty = cur_ty;
        if tagOf(g, cur_ty) == wasmty::Tag.nominal {
            let is_pk, _, pk_err = g.types.packedBitfieldCarrier(cur_ty);
            if pk_err != Error.none || is_pk { return neverVal(), false, Error.none; }
            let cases, cerr = g.types.variants(cur_ty);
            if cerr != Error.none || cases.len != 1 { return neverVal(), false, Error.none; }
            record_ty = g.types.variant_payloads[cases.payloads];
        }
        if tagOf(g, record_ty) != wasmty::Tag.record { return neverVal(), false, Error.none; }
        var name_sym = projection.field;
        var field_name: u32 = 0;
        var has_name = false;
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
                    if payload.tag != types::Tag.record || variants[0].field >= payload.b { return neverVal(), false, Error.none; }
                    name_sym = om.types.recordField(payload, variants[0].field).name;
                    found = true;
                    break;
                }
                break;
            }
            if !found { return neverVal(), false, Error.none; }
            let fn_id, fn_ok = g.types.fieldNameOf(om, name_sym, true);
            field_name = fn_id; has_name = fn_ok;
        } else {
            let fn_id, fn_ok = g.types.fieldNameOf(m, name_sym, true);
            field_name = fn_id; has_name = fn_ok;
        }
        if !has_name { return neverVal(), false, Error.none; }
        let pos = g.types.findField(record_ty, field_name);
        if pos < 0 { return neverVal(), false, Error.none; }
        if step == proj_len - 1 { first_pos = pos; }
        let foff, ferr = fieldOffset(g, f, record_ty, pos, pid);
        if ferr != Error.none { return neverVal(), false, Error.none; }
        total_offset += foff;
        cur_ty = g.types.recordField(record_ty, pos).ty;
    }
    var proven_storage_idx = false;
    if cn.tag == core::Tag.storage {
        let index_length = squid_check_storage_types::indexLength(m.types, m.typeOf(idx_node));
        if index_length.present {
            if !sameSizedLength(m, collectionProofLength(m, m.typeOf(arr_node)), index_length.value) {
                return neverVal(), false, Error.none;
            }
            proven_storage_idx = true;
        }
    }
    let container, aerr = expr(g, f, arr_node);
    if aerr != Error.none { return container, true, aerr; }
    let position, perr = expr(g, f, idx_node);
    if perr != Error.none { return position, true, perr; }
    let index, serr = scalarLocal(g, f, position, cursor);
    if serr != Error.none { return neverVal(), true, serr; }
    if arr_tag == wasmty::Tag.array && container.len >= 2 {
        let da_i = findDirectArrayBySlot(f, w(g, container, 0));
        if da_i >= 0 && f.direct_arrays[da_i].soa_idx >= 0 {
            let da = f.direct_arrays[da_i];
            let soa = f.soa_arrays[da.soa_idx];
            if proj_len == 1 && first_pos >= 0 && (first_pos as u32) < soa.field_count {
                emitDirectArrayBoundsCheck(g, f, da, index, cursor, proven_storage_idx);
                let col_addr = emitOffsetAddress(g, f, soa.col_base[first_pos], index, soa.col_step[first_pos]);
                let loaded, lerr = loadAt(g, f, col_addr, 0, soa.col_ty[first_pos], id);
                return loaded, true, lerr;
            }
            return neverVal(), false, Error.none;
        }
    }
    let addr, eaddr_err = elementAddress(g, f, container, index, cursor, m.typeOf(arr_node), true, proven_storage_idx);
    if eaddr_err != Error.none { return neverVal(), true, eaddr_err; }
    let loaded, lerr = loadElementAtOffset(g, f, addr, total_offset, cur_ty, id);
    return loaded, true, lerr;
}
fn loadElementAtOffset(g: Generator&, f: Fn&, addr: u32, offset: u32, ty: Ty, id: u32) -> Val, Error {
    let copied, err = copiedBox(g, f, ty, id);
    if err != Error.none { return neverVal(), err; }
    if copied && offset != 0 {
        let target = local32(g, f);
        lget(g, addr);
        i32Const(g, offset);
        op(g, OP_i32_add);
        lset(g, target);
        return loadElement(g, f, target, 0, ty, id);
    }
    return wireElement(g, f, addr, offset, ty, id);
}
recursive fn isPureNonTrappingConst(g: const Generator&, unit: u32, id: u32, budget: i64&, depth: i64) -> bool {
    if id == 0 { return true; }
    if depth > 12 || budget <= 0 { return false; }
    let m .= g.units[unit - 1];
    let n = m.node(id);
    match n.tag {
        constant => { return true; },
        return_ => {
            budget -= 1;
            return isPureNonTrappingConst(g, unit, n.a, budget, depth + 1);
        },
        construct => {
            if n.b == 0 { return true; }
            if hasConstructorInvariants(g, m, n.ty, m.constructor(n.a).tag) { return false; }
            budget -= 1;
            return isPureNonTrappingConst(g, unit, n.b, budget, depth + 1);
        },
        record, product => {
            budget -= 1;
            for child in m.children(id) {
                if !isPureNonTrappingConst(g, unit, child, budget, depth + 1) { return false; }
            }
            return true;
        },
        scalar => {
            if !core::isSafeNonTrappingOp(n.op) { return false; }
            budget -= 1;
            if !isPureNonTrappingConst(g, unit, n.a, budget, depth + 1) { return false; }
            return isPureNonTrappingConst(g, unit, n.b, budget, depth + 1);
        },
        logical => {
            budget -= 1;
            if !isPureNonTrappingConst(g, unit, n.a, budget, depth + 1) { return false; }
            return isPureNonTrappingConst(g, unit, n.b, budget, depth + 1);
        },
        closure => {
            return m.closureCaptures(id).len == 0;
        },
        constructor_function, primitive_function => {
            return true;
        },
        reference => {
            let ref = m.reference(id);
            if ref.unit == 0 || ref.unit == m.unit {
                let bk = m.binding(ref.binding).kind;
                if bk == iface::Kind.local || bk == iface::Kind.parameter {
                    return false;
                }
            }
            let target = g.resolve(m, ref);
            if target.unit == 0 || !g.hasUnit(target.unit) { return false; }
            let tm .= g.units[target.unit - 1];
            let body .= tm.body(target.binding);
            if !body { return false; }
            if body.is_function { return true; }
            if body.exported || body.scheme.obligations.len != 0 || body.scheme.variables.len != 0 {
                return false;
            }
            budget -= 1;
            return isPureNonTrappingConst(g, target.unit, body.root, budget, depth + 1);
        },
        _ => { return false; },
    }
}
fn constRecordObligationsPure(m: const Module&, obs: types::List) -> bool {
    for at in 0..(obs.len as i64) {
        let kind = m.obligations[obs.start + at].kind;
        if kind == types::ObligationKind.contract || kind == types::ObligationKind.effect_operation ||
            kind == types::ObligationKind.effect_handler || kind == types::ObligationKind.effect_rep {
            return false;
        }
    }
    return true;
}
fn constRecordHoldsFunctions(g: const Generator&, unit: u32, root: u32) -> bool {
    if unit == 0 || !g.hasUnit(unit) || root == 0 { return false; }
    let m .= g.units[unit - 1];
    var cur = root;
    var hops: i64 = 0;
    while hops < 8 && cur != 0 {
        hops += 1;
        let cn = m.node(cur);
        if cn.tag == core::Tag.return_ { cur = cn.a; continue; }
        if cn.tag == core::Tag.construct {
            if hasConstructorInvariants(g, m, cn.ty, m.constructor(cn.a).tag) { return false; }
            cur = cn.b;
            continue;
        }
        break;
    }
    if cur == 0 { return false; }
    let rn = m.node(cur);
    if rn.tag != core::Tag.record && rn.tag != core::Tag.product { return false; }
    if m.types.node(m.typeOf(cur)).tag != types::Tag.record { return false; }
    let ch = m.children(cur);
    if ch.len == 0 { return false; }
    var has_fn = false;
    var budget: i64 = 1024;
    for child in ch {
        if !isPureNonTrappingConst(g, unit, child, budget, 0) { return false; }
        let cn = m.node(child);
        if cn.tag == core::Tag.closure || cn.tag == core::Tag.constructor_function || cn.tag == core::Tag.primitive_function {
            has_fn = true;
        } else if cn.tag == core::Tag.reference {
            let ct = g.resolve(m, m.reference(child));
            if ct.unit != 0 && g.hasUnit(ct.unit) {
                let cbody .= g.units[ct.unit - 1].body(ct.binding);
                if cbody && cbody.is_function { has_fn = true; }
            }
        }
    }
    return has_fn;
}
// Direct field projection from a pure module-level `const` record/constructor
// (e.g. `catalog.meshes.salt_brick`, `materials.rock`, `shader.origin`) without
// calling the giant constant-record builder function or stack-allocating its fields.
fn tryProjectConstRecord(g: Generator&, f: Fn&, id: u32) -> Val, bool, Error {
    if f.inline_depth >= 12 { return neverVal(), false, Error.none; }
    if g.s.instances[f.instance_id].key.kind == squid_direct_emit::InstanceKind.partial {
        return neverVal(), false, Error.none;
    }
    let m .= g.units[f.unit - 1];
    var proj_nodes: u32[8] = [0; 8];
    var proj_len: i64 = 0;
    var cursor = id;
    while m.node(cursor).tag == core::Tag.project && proj_len < 8 {
        proj_nodes[proj_len] = cursor;
        proj_len += 1;
        cursor = m.node(cursor).a;
    }
    if proj_len == 0 || m.node(cursor).tag != core::Tag.reference {
        return neverVal(), false, Error.none;
    }
    let ref = m.reference(cursor);
    var target = BindingRef { 0, 0 };
    var from_spec_param = false;
    if ref.unit == 0 || ref.unit == m.unit {
        let bk = m.binding(ref.binding).kind;
        if bk == iface::Kind.local || bk == iface::Kind.parameter {
            for ri in 0..f.const_rec_len {
                if f.const_rec_bindings[ri] == ref.binding {
                    target = BindingRef { f.const_rec_units[ri], f.const_rec_targets[ri] };
                    from_spec_param = true;
                    break;
                }
            }
            if !from_spec_param { return neverVal(), false, Error.none; }
        }
    }
    if !from_spec_param {
        target = g.resolve(m, ref);
    }
    if target.unit == 0 || !g.hasUnit(target.unit) {
        return neverVal(), false, Error.none;
    }
    if !from_spec_param && evidenceContext(g, f, target, cursor) != 0 {
        return neverVal(), false, Error.none;
    }
    var inlined_units: u32[16] = [0; 16];
    var inlined_bindings: u32[16] = [0; 16];
    var inlined_len: i64 = 0;
    var cur_unit = target.unit;
    var cur_node: u32 = 0;
    var is_poly_fn_rec = false;
    {
        let tm .= g.units[cur_unit - 1];
        let body .= tm.body(target.binding);
        if !body || body.is_function || body.exported {
            return neverVal(), false, Error.none;
        }
        if body.scheme.obligations.len != 0 || body.scheme.variables.len != 0 {
            if !constRecordObligationsPure(tm, body.scheme.obligations) || !constRecordHoldsFunctions(g, cur_unit, body.root) {
                return neverVal(), false, Error.none;
            }
            is_poly_fn_rec = true;
        }
        inlined_units[0] = cur_unit;
        inlined_bindings[0] = target.binding;
        inlined_len = 1;
        cur_node = body.root;
    }
    var step = proj_len;
    var purity_budget: i64 = 1024;
    while step > 0 {
        step -= 1;
        // Follow return_ wrappers and pure monomorphic const aliases.
        var hops: i64 = 0;
        while hops < 8 && cur_node != 0 {
            hops += 1;
            let ctm .= g.units[cur_unit - 1];
            let cn = ctm.node(cur_node);
            if cn.tag == core::Tag.return_ {
                cur_node = cn.a;
                continue;
            }
            if cn.tag == core::Tag.reference {
                let cref = ctm.reference(cur_node);
                if cref.unit == 0 || cref.unit == ctm.unit {
                    let cbk = ctm.binding(cref.binding).kind;
                    if cbk == iface::Kind.local || cbk == iface::Kind.parameter {
                        return neverVal(), false, Error.none;
                    }
                }
                let next_target = g.resolve(ctm, cref);
                if next_target.unit == 0 || !g.hasUnit(next_target.unit) || inlined_len >= 16 {
                    return neverVal(), false, Error.none;
                }
                let ntm .= g.units[next_target.unit - 1];
                let nbody .= ntm.body(next_target.binding);
                if !nbody || nbody.is_function || nbody.exported || nbody.scheme.obligations.len != 0 || nbody.scheme.variables.len != 0 {
                    return neverVal(), false, Error.none;
                }
                inlined_units[inlined_len] = next_target.unit;
                inlined_bindings[inlined_len] = next_target.binding;
                inlined_len += 1;
                cur_unit = next_target.unit;
                cur_node = nbody.root;
                continue;
            }
            break;
        }
        if cur_node == 0 { return neverVal(), false, Error.none; }
        let pid = proj_nodes[step];
        let pn = m.node(pid);
        let projection = m.projection(pn.b);
        let variants = m.projectionVariants(pn.b);
        if variants.len > 1 { return neverVal(), false, Error.none; }
        if variants.len == 1 && projection.nominal.decl == 0 { return neverVal(), false, Error.none; }
        var name_sym = projection.field;
        var want_sp = squid_support::none<const u8[:]>();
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
                    if payload.tag != types::Tag.record || variants[0].field >= payload.b { return neverVal(), false, Error.none; }
                    name_sym = om.types.recordField(payload, variants[0].field).name;
                    found = true;
                    break;
                }
                break;
            }
            if !found { return neverVal(), false, Error.none; }
            want_sp = om.fieldSpelling(name_sym);
        } else {
            want_sp = m.fieldSpelling(name_sym);
        }
        if !want_sp.present { return neverVal(), false, Error.none; }
        let want_name = want_sp.value;
        let ctm .= g.units[cur_unit - 1];
        if ctm.node(cur_node).tag == core::Tag.staging &&
            ctm.node(cur_node).c == squid_check_typed_staging::opCode(squid_check_typed_staging::Op.evaluate) {
            let res_ty, lerr = g.types.lower(m, m.typeOf(id), f.env);
            if lerr != Error.none || !g.types.concrete(res_ty, 0) {
                g.dropFailure();
                return neverVal(), false, Error.none;
            }
            let ctag = tagOf(g, res_ty);
            if !isScalarTag(ctag) {
                return neverVal(), false, Error.none;
            }
            var fnames: u32[8] = [0; 8];
            var fcount: i64 = 0;
            var s_idx = step + 1;
            while s_idx > 0 {
                s_idx -= 1;
                let fid, hok = projectFieldNameId(g, m, proj_nodes[s_idx]);
                if !hok || fcount >= 8 { return neverVal(), false, Error.none; }
                fnames[fcount] = fid;
                fcount += 1;
            }
            let low, high, sok = stagedProjectScalar(g, ctm, cur_node, fnames, fcount);
            if !sok { return neverVal(), false, Error.none; }
            for k in 0..inlined_len { g.recordInlined(inlined_units[k], inlined_bindings[k]); }
            pushConstant(g, res_ty, low, high);
            let value, perr = pop(g, f, res_ty, id);
            if perr == Error.none && ctag == wasmty::Tag.u32_ {
                recordConstU32(f, w(g, value, 0), low);
            } else if perr == Error.none && ctag == wasmty::Tag.u64_ {
                recordConstU64(f, w(g, value, 0), (low as u64) | ((high as u64) << 32));
            }
            return value, true, perr;
        }
        if ctm.node(cur_node).tag == core::Tag.construct {
            let cn = ctm.node(cur_node);
            if hasConstructorInvariants(g, ctm, cn.ty, ctm.constructor(cn.a).tag) { return neverVal(), false, Error.none; }
            if variants.len == 1 && projection.nominal.decl != 0 {
                if ctm.constructor(cn.a).tag != variants[0].tag {
                    return neverVal(), false, Error.none;
                }
            }
            cur_node = cn.b;
            if cur_node == 0 { return neverVal(), false, Error.none; }
        }
        let rn = ctm.node(cur_node);
        if rn.tag != core::Tag.record && rn.tag != core::Tag.product {
            return neverVal(), false, Error.none;
        }
        let rty_node = ctm.types.node(ctm.typeOf(cur_node));
        if rty_node.tag != types::Tag.record {
            return neverVal(), false, Error.none;
        }
        let ch = ctm.children(cur_node);
        var match_idx: i64 = -1;
        for ci in 0..ch.len {
            let dest = if rn.tag == core::Tag.record { ctm.recordDestinations(cur_node)[ci] as i64 } else { ci };
            if dest < 0 || dest >= (rty_node.b as i64) { return neverVal(), false, Error.none; }
            let fsp = ctm.fieldSpelling(ctm.types.recordField(rty_node, dest).name);
            if fsp.present && fsp.value == want_name {
                match_idx = ci;
                break;
            }
        }
        if match_idx < 0 { return neverVal(), false, Error.none; }
        // Soundness: every skipped sibling field must be pure and non-trapping.
        for ci in 0..ch.len {
            if ci == match_idx { continue; }
            if !isPureNonTrappingConst(g, cur_unit, ch[ci], purity_budget, 0) {
                return neverVal(), false, Error.none;
            }
        }
        cur_node = ch[match_idx];
    }
    // Unwrap final return_ / pure alias chain on the selected field leaf.
    var tail_hops: i64 = 0;
    while tail_hops < 8 && cur_node != 0 {
        tail_hops += 1;
        let ctm .= g.units[cur_unit - 1];
        let cn = ctm.node(cur_node);
        if cn.tag == core::Tag.return_ {
            cur_node = cn.a;
            continue;
        }
        if cn.tag == core::Tag.reference {
            let cref = ctm.reference(cur_node);
            if cref.unit == 0 || cref.unit == ctm.unit {
                let cbk = ctm.binding(cref.binding).kind;
                if cbk == iface::Kind.local || cbk == iface::Kind.parameter {
                    break;
                }
            }
            let next_target = g.resolve(ctm, cref);
            if next_target.unit == 0 || !g.hasUnit(next_target.unit) || inlined_len >= 16 { break; }
            let ntm .= g.units[next_target.unit - 1];
            let nbody .= ntm.body(next_target.binding);
            if !nbody || nbody.is_function || nbody.exported || nbody.scheme.obligations.len != 0 || nbody.scheme.variables.len != 0 { break; }
            inlined_units[inlined_len] = next_target.unit;
            inlined_bindings[inlined_len] = next_target.binding;
            inlined_len += 1;
            cur_unit = next_target.unit;
            cur_node = nbody.root;
            continue;
        }
        break;
    }
    if cur_node == 0 { return neverVal(), false, Error.none; }
    let res_ty, lerr = g.types.lower(m, m.typeOf(id), f.env);
    if lerr != Error.none || !g.types.concrete(res_ty, 0) {
        g.dropFailure();
        return neverVal(), false, Error.none;
    }
    let ln = g.units[cur_unit - 1].node(cur_node);
    if ln.tag == core::Tag.constant {
        let ctag = tagOf(g, res_ty);
        if isScalarTag(ctag) {
            for k in 0..inlined_len { g.recordInlined(inlined_units[k], inlined_bindings[k]); }
            squid_direct_relocations::operand(cur_unit, cur_node, g.s.code.len);
            pushConstant(g, res_ty, ln.a, ln.b);
            let value, perr = pop(g, f, res_ty, id);
            if perr == Error.none && ctag == wasmty::Tag.u32_ {
                recordConstU32(f, w(g, value, 0), ln.a, cur_unit, cur_node);
            } else if perr == Error.none && ctag == wasmty::Tag.u64_ {
                recordConstU64(f, w(g, value, 0), (ln.a as u64) | ((ln.b as u64) << 32), cur_unit, cur_node);
            }
            return value, true, perr;
        }
    }
    let res_boxed, berr = g.types.boxed(res_ty);
    if berr != Error.none || res_boxed {
        return neverVal(), false, Error.none;
    }
    if is_poly_fn_rec && tagOf(g, res_ty) != wasmty::Tag.function {
        return neverVal(), false, Error.none;
    }
    var leaf_budget: i64 = 24;
    if !isPureNonTrappingConst(g, cur_unit, cur_node, leaf_budget, 0) {
        return neverVal(), false, Error.none;
    }
    var leaf_env = Env {};
    if tagOf(g, res_ty) == wasmty::Tag.function {
        let ctm .= g.units[cur_unit - 1];
        if ln.tag == core::Tag.closure && ctm.closureCaptures(cur_node).len != 0 {
            return neverVal(), false, Error.none;
        }
        g.types.match_(ctm, ctm.typeOf(cur_node), res_ty, leaf_env);
        let lowered_leaf, ll_err = g.types.lower(ctm, ctm.typeOf(cur_node), leaf_env);
        if ll_err != Error.none || lowered_leaf != res_ty {
            g.dropFailure();
            return neverVal(), false, Error.none;
        }
        if ln.tag == core::Tag.reference {
            let fn_t = g.resolve(ctm, ctm.reference(cur_node));
            let saved_u0 = f.unit;
            let saved_e0 = f.env;
            f.unit = cur_unit;
            f.env = leaf_env;
            let ev_ctx = evidenceContext(g, f, fn_t, cur_node);
            f.unit = saved_u0;
            f.env = saved_e0;
            if ev_ctx != 0 { return neverVal(), false, Error.none; }
        }
    }
    for k in 0..inlined_len { g.recordInlined(inlined_units[k], inlined_bindings[k]); }
    let saved_unit = f.unit;
    let saved_env = f.env;
    let saved_bindings = f.bindings;
    let saved_with_cells = f.with_cells;
    let saved_cr_bindings = f.const_rec_bindings;
    let saved_cr_units = f.const_rec_units;
    let saved_cr_targets = f.const_rec_targets;
    let saved_cr_len = f.const_rec_len;
    f.unit = cur_unit;
    f.env = leaf_env;
    f.bindings = intmap::Map {};
    f.with_cells = intmap::Map {};
    f.const_rec_len = 0;
    f.inline_depth += 1;
    let val, verr = expr(g, f, cur_node);
    f.inline_depth -= 1;
    f.const_rec_bindings = saved_cr_bindings;
    f.const_rec_units = saved_cr_units;
    f.const_rec_targets = saved_cr_targets;
    f.const_rec_len = saved_cr_len;
    f.with_cells = saved_with_cells;
    f.bindings = saved_bindings;
    f.env = saved_env;
    f.unit = saved_unit;
    return val, true, verr;
}
// The reference to handler state that the projections at `id` start from, or 0.
fn handlerStateRoot(g: const Generator&, f: const Fn&, m: const Module&, id: u32) -> u32 {
    var root = id;
    while m.node(root).tag == core::Tag.project { root = m.node(root).a; }
    if m.node(root).tag != core::Tag.reference { return 0; }
    let binding = localRef(m, root);
    if binding == 0 { return 0; }
    let _, is_cell = withCellType(g, f, binding);
    return if is_cell { root } else { 0 };
}
// Resolve a multi-step physical projection chain through inline records, tuples,
// and single-constructor non-outlined nominals starting at boxed `base_ty`.
fn resolveInlineProjectionChain(
    g: Generator&,
    m: const Module&,
    base_ty: Ty,
    proj_nodes: const u32[8]&,
    proj_len: i64,
) -> u32, Ty, bool {
    var cur_ty = base_ty;
    var total_offset: u32 = 0;
    var step = proj_len;
    while step > 0 {
        step -= 1;
        let pid = proj_nodes[step];
        if step < proj_len - 1 {
            let is_rec, rec_err = g.types.isRecursive(cur_ty);
            if rec_err != Error.none || is_rec { return 0, wasmty::never, false; }
        }
        let pn = m.node(pid);
        let projection = m.projection(pn.b);
        let variants = m.projectionVariants(pn.b);
        if variants.len > 1 { return 0, wasmty::never, false; }
        if variants.len == 1 && projection.nominal.decl == 0 && tagOf(g, cur_ty) == wasmty::Tag.tuple {
            let tidx = variants[0].field as i64;
            if tidx >= g.types.tupleItems(cur_ty).len { return 0, wasmty::never, false; }
            let toff, toerr = g.types.tupleItemByteOffset(cur_ty, tidx);
            if toerr != Error.none { return 0, wasmty::never, false; }
            total_offset += toff;
            cur_ty = g.types.tupleItems(cur_ty)[tidx];
            continue;
        }
        var record_ty = cur_ty;
        if tagOf(g, cur_ty) == wasmty::Tag.nominal {
            let is_pk, _, pk_err = g.types.packedBitfieldCarrier(cur_ty);
            if pk_err != Error.none || is_pk { return 0, wasmty::never, false; }
            let cases, cerr = g.types.variants(cur_ty);
            if cerr != Error.none || cases.len != 1 { return 0, wasmty::never, false; }
            let outlined, oerr = g.types.variantOutlined(cur_ty, 0);
            if oerr != Error.none || outlined { return 0, wasmty::never, false; }
            record_ty = g.types.variant_payloads[cases.payloads];
        }
        if tagOf(g, record_ty) != wasmty::Tag.record { return 0, wasmty::never, false; }
        let field_name, has_name = projectionFieldName(g, m, pn.b);
        if !has_name { return 0, wasmty::never, false; }
        let pos = g.types.findField(record_ty, field_name);
        if pos < 0 { return 0, wasmty::never, false; }
        let foff, foerr = g.types.recordFieldByteOffset(record_ty, pos);
        if foerr != Error.none { return 0, wasmty::never, false; }
        total_offset += foff;
        cur_ty = g.types.recordField(record_ty, pos).ty;
    }
    return total_offset, cur_ty, true;
}
fn isProjectedLoopRow(g: const Generator&, f: const Fn&, binding: u32) -> bool {
    if binding == 0 { return false; }
    var d = g.s.projected_rows.len;
    while d > 0 {
        d -= 1;
        let row = g.s.projected_rows[d];
        if row.serial == f.serial && row.binding == binding { return true; }
    }
    return false;
}
// Direct leaf projection from a boxed record/nominal through inline sub-records
// (`access.cannon_smoke.shoves`) without loading unused sibling fields into locals
// and hitting `checked_field_vals` directly at `(box_ptr, total_offset)`.
fn tryProjectNestedBoxedField(g: Generator&, f: Fn&, id: u32) -> Val, bool, Error {
    let m .= g.units[f.unit - 1];
    var proj_nodes: u32[8] = [0; 8];
    var proj_len: i64 = 0;
    var cursor = id;
    while m.node(cursor).tag == core::Tag.project && proj_len < 8 {
        if isProjectedLoopRow(g, f, localRef(m, m.node(cursor).a)) { break; }
        proj_nodes[proj_len] = cursor;
        proj_len += 1;
        cursor = m.node(cursor).a;
    }
    if proj_len < 2 { return neverVal(), false, Error.none; }
    if handlerStateRoot(g, f, m, m.node(id).a) != 0 { return neverVal(), false, Error.none; }
    let root_ty, rterr = g.types.lower(m, m.typeOf(cursor), f.env);
    if rterr != Error.none { g.dropFailure(); return neverVal(), false, Error.none; }
    let root_boxed, rberr = g.types.boxed(root_ty);
    if rberr != Error.none || !root_boxed { return neverVal(), false, Error.none; }
    var total_offset, leaf_ty, ok = resolveInlineProjectionChain(g, m, root_ty, proj_nodes, proj_len);
    if !ok { return neverVal(), false, Error.none; }
    let root_val, rerr = expr(g, f, cursor);
    if rerr != Error.none { return root_val, true, rerr; }
    var use_direct = root_val.len == 1;
    if use_direct && root_val.ty != root_ty {
        let rvb, rvberr = g.types.boxed(root_val.ty);
        if rvberr == Error.none && rvb {
            let noff, nleaf, nok = resolveInlineProjectionChain(g, m, root_val.ty, proj_nodes, proj_len);
            if nok { total_offset = noff; leaf_ty = nleaf; } else { use_direct = false; }
        } else {
            use_direct = false;
        }
    }
    if !use_direct {
        var cur = root_val;
        var step = proj_len;
        while step > 0 {
            step -= 1;
            let fval, _, is_method, perr = projectFieldOrMethod(g, f, proj_nodes[step], cur);
            if perr != Error.none { return neverVal(), true, perr; }
            if is_method { return neverVal(), true, g.fail(m, proj_nodes[step], "nested projection fell back to a method"); }
            cur = fval;
        }
        return cur, true, Error.none;
    }
    var field_val, ferr = cachedFlatField(g, f, w(g, root_val, 0), total_offset, leaf_ty, id);
    if ferr != Error.none { return neverVal(), true, ferr; }
    recordOwnedField(g, f, m, id, field_val);
    if g.types.isDomain(field_val.ty) {
        recordDomainMask(g, f, field_val);
    }
    var snapped = false;
    if id != f.non_escaping_project_node && exprMayAliasLiveOwnedRoot(g, f, m, cursor, 0) &&
        directNeedsOwnedExtractSnapshot(g, f, root_val.ty, field_val.ty, id) {
        let snap, serr = snapshotBox(g, f, field_val, id);
        if serr != Error.none { return neverVal(), true, serr; }
        field_val = snap;
        f.last_snapshot_box_node = id;
        snapped = true;
    }
    let root_b = localRef(m, cursor);
    if root_b != 0 && isUniqueBoxedAnyDepth(g, f, root_b) {
        let is_cb, cberr = copiedBox(g, f, field_val.ty, id);
        if cberr == Error.none {
            if !snapped && is_cb && id != f.non_escaping_project_node && !directCopiedBoxHoldsOwned(g, field_val.ty) {
                markUniqueBoxedCheckPath(g, f, root_b);
            }
            intmap::put(g.s.map_pool, f.unique_boxed_safe_refs, cursor, 1);
        }
    }
    return field_val, true, Error.none;
}
recursive fn project(g: Generator&, f: Fn&, id: u32, elide_narrow: bool = false, elide_nan: bool = false) -> Val, Error {
    let flat_sum_here = f.pending_flat_sum_node == id;
    f.pending_flat_sum_node = 0;
    let dest_here = f.pending_dest_node == id;
    f.pending_dest_node = 0;
    let non_esc_here = f.non_escaping_project_node == id;
    f.non_escaping_project_node = 0;
    let row_val, did_row, row_err = tryProjectLoopField(g, f, id);
    if row_err != Error.none { return row_val, row_err; }
    if did_row { return row_val, Error.none; }
    let const_val, did_const, const_err = tryProjectConstRecord(g, f, id);
    if const_err != Error.none { return const_val, const_err; }
    if did_const { return const_val, Error.none; }
    let direct_val, did_direct, direct_err = tryProjectBoxedArrayElement(g, f, id);
    if direct_err != Error.none { return direct_val, direct_err; }
    if did_direct { return direct_val, Error.none; }
    if non_esc_here { f.non_escaping_project_node = id; }
    let nested_val, did_nested, nested_err = tryProjectNestedBoxedField(g, f, id);
    f.non_escaping_project_node = 0;
    if nested_err != Error.none { return nested_val, nested_err; }
    if did_nested { return nested_val, Error.none; }
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    if m.node(n.a).tag == core::Tag.reference {
        let sp = m.fieldSpelling(m.projection(n.b).field);
        if sp.present && sp.value == "length" {
            let da_idx = findDirectArray(f, localRef(m, n.a));
            if da_idx >= 0 {
                return valOf1(g, wasmty::u32_, f.direct_arrays[da_idx].len_local), Error.none;
            }
            let rd, is_rd = tryResolveRodata(g, f, n.a);
            if is_rd {
                let klen = constLocal(g, f, rd.count);
                recordConstU32(f, klen, rd.count);
                return valOf1(g, wasmty::u32_, klen), Error.none;
            }
        }
    }
    // Fields of handler state are read in place. The outermost read of a
    // chain copies its result.
    let state_root = handlerStateRoot(g, f, m, n.a);
    let outermost = state_root != 0 && f.place_read != state_root;
    let saved_place_read = f.place_read;
    f.place_read = state_root;
    if g.s.float_bits_observable && state_root == 0 {
        let proj_always, proj_ret_safe = nanProjectReceiverMasks(g, f, m, id, true);
        let proj_mask = if elide_nan || f.defer_f32_nan { proj_always | proj_ret_safe } else { proj_always };
        if (proj_mask & 1) != 0 { f.elide_f32_nan_node = n.a; }
    }
    if state_root == 0 && m.node(n.a).tag == core::Tag.project {
        var child_non_esc = non_esc_here;
        if !child_non_esc {
            let out_ty, ok_ty = lowerInEnv(g, m, m.typeOf(id), f.env);
            if ok_ty {
                let out_cb, ocb_err = copiedBox(g, f, out_ty, id);
                if ocb_err == Error.none && !out_cb && !typeMayHoldBoxPtr(g, f, out_ty, 0, false) {
                    child_non_esc = true;
                }
            }
        }
        if child_non_esc { f.non_escaping_project_node = n.a; }
    }
    var value, error = expr(g, f, n.a);
    f.non_escaping_project_node = 0;
    f.elide_f32_nan_node = 0;
    f.place_read = saved_place_read;
    if error != Error.none { return value, error; }
    if non_esc_here { f.non_escaping_project_node = id; }
    let field_val, target, is_method, error = projectFieldOrMethod(g, f, id, value);
    f.non_escaping_project_node = 0;
    if error != Error.none { return neverVal(), error; }
    if !is_method {
        if !outermost { return field_val, Error.none; }
        let kept, kept_error = snapshotBox(g, f, field_val, id);
        return kept, kept_error;
    }
    if state_root != 0 {
        let kept, kept_error = snapshotBox(g, f, value, id);
        if kept_error != Error.none { return neverVal(), kept_error; }
        value = kept;
    }
    let arguments = g.saveVals([value]);
    let callee, error = methodCallee(g, f, target, arguments, id);
    if error != Error.none { return neverVal(), error; }
    let rest, error = restType(g, f, callee, 1, id);
    if error != Error.none { return neverVal(), error; }
    // A push function already is its own driver. Avoid building a
    // partial application and another inlined return block per adapter.
    if value.ty == rest && tagOf(g, rest) == wasmty::Tag.function && forwardsStreamDriver(g, target) {
        g.recordInlined(target.unit, target.binding);
        return value, Error.none;
    }
    if flat_sum_here { f.pending_flat_sum_node = id; }
    if dest_here { f.pending_dest_node = id; }
    let res_v, res_err = callTarget(g, f, target, arguments, callee, rest, id, elide_nan, elide_narrow);
    f.pending_flat_sum_node = 0;
    f.pending_dest_node = 0;
    return res_v, res_err;
}

// A field several constructors declare: select the variant by its tag and
// read the field from its payload. Other constructors trap.
fn sharedField(g: Generator&, f: Fn&, value: Val, projection: u32, name: u32, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let variants = m.projectionVariants(projection);
    let tag = local32(g, f);
    let terr = emitValueTag(g, f, value, id);
    if terr != Error.none { return neverVal(), terr; }
    lset(g, tag);
    var has_result = false;
    var result = neverVal();
    var all_covered = false;
    let scases, scerr = g.types.variants(value.ty);
    if scerr == Error.none && variants.len == (scases.len as i64) && variants.len > 0 {
        all_covered = true;
    }
    let exit = open(g, f, OP_block);
    for variant, vi in variants {
        let is_final = all_covered && vi == variants.len - 1;
        var next: u32 = 0;
        if !is_final {
            next = open(g, f, OP_block);
            lget(g, tag);
            i32Const(g, variant.tag);
            op(g, OP_i32_ne);
            br(g, f, OP_br_if, next);
        }
        let payload, error = unwrapVariant(g, f, value, variant.tag, id);
        if error != Error.none { return neverVal(), error; }
        let position = g.types.findField(payload.ty, name);
        if position < 0 { return neverVal(), g.fail(m, id, "shared field missing from a constructor"); }
        let item, error = recordField(g, f, payload, position, id);
        if error != Error.none { return neverVal(), error; }
        if !has_result {
            let made, error = fresh(g, f, item.ty, id);
            if error != Error.none { return neverVal(), error; }
            result = made;
            has_result = true;
        }
        let copied = copy(g, f, item, result, id);
        if copied != Error.none { return neverVal(), copied; }
        if !is_final {
            br(g, f, OP_br, exit);
            close(g, f);
        }
    }
    if !all_covered { op(g, OP_unreachable_); }
    close(g, f);
    return result, Error.none;
}

// The primitive a constant such as `const U32.add = @u32.add` names.
fn primitiveAlias(m: const Module&, binding_id: u32) -> u32, bool {
    let binding = m.binding(binding_id);
    var value = binding.initializer;
    let body .= m.body(binding_id);
    if body {
        if body.is_function { return 0, false; }
        value = body.root;
    }
    if value == 0 || m.node(value).tag != core::Tag.primitive_function { return 0, false; }
    return value, true;
}
// The result type of a scalar operator on operands of type `operand`.
fn scalarResult(op_: core::Op, operand: Ty) -> Ty {
    match op_ {
        equal, not_equal, less, less_equal, greater, greater_equal => { return wasmty::boolean; },
        convert_u32_f32, convert_i32_f32 => { return wasmty::f32_; },
        convert_f32_u32, convert_f32_i32, trailing_zeros, leading_zeros, popcnt => { return wasmty::u32_; },
        _ => { return operand; },
    }
}
fn operatorOf(op_: core::Op) -> types::Operator, bool {
    match op_ {
        add => { return types::Operator.add, true; },
        sub => { return types::Operator.sub, true; },
        mul => { return types::Operator.mul, true; },
        div => { return types::Operator.div, true; },
        rem => { return types::Operator.rem, true; },
        equal => { return types::Operator.equal, true; },
        not_equal => { return types::Operator.not_equal, true; },
        less => { return types::Operator.less, true; },
        less_equal => { return types::Operator.less_equal, true; },
        greater => { return types::Operator.greater, true; },
        greater_equal => { return types::Operator.greater_equal, true; },
        bit_and => { return types::Operator.bit_and, true; },
        bit_or => { return types::Operator.bit_or, true; },
        bit_xor => { return types::Operator.bit_xor, true; },
        shift_left => { return types::Operator.shift_left, true; },
        shift_right => { return types::Operator.shift_right, true; },
        _ => { return types::Operator.none, false; },
    }
}
// Whether two catalog identities name the same nominal type.
fn sameNominal(left: types::NominalIdentity, right: types::NominalIdentity) -> bool {
    return left.unit == right.unit && left.decl == right.decl;
}
fn requirements(tm: const Module&, binding: u32) -> bool {
    if tm.binding(binding).scheme.obligations.len != 0 { return true; }
    let body .= tm.body(binding);
    if !body { return false; }
    return body.scheme.obligations.len != 0;
}
