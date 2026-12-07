// Records, updates, products, constructors and projections of the direct
// backend's function emitter (data and record emission).
namespace squid_direct_function;
import .function;

// `@type.result "member" value`: dispatch on the expected result type.
recursive fn resultAssociated(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    let value, error = expr(g, f, n.a);
    if error != squid_direct_types::Error.none { return value, error; }
    let result, error = typeOf(g, f, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    let identity, has_identity = g.receiverIdentity(result);
    if !has_identity {
        g.failOpen(m, id);
        g.put("result member on a ");
        g.put(squid_direct_types::tagName(tagOf(g, result)));
        return neverVal(), g.failClose();
    }
    let target, has_target = g.dispatchTarget(m, identity, n.b, squid_check_types::Operator.none);
    if !has_target { return neverVal(), g.fail(m, id, "no result member for this type"); }
    let arguments = g.saveVals([value]);
    let callee, error = g.types.function(value.ty, result);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    return callTarget(g, f, target, arguments, callee, result, id);
}

fn canReuseBoxedRoot(g: Generator&, f: Fn&, m: const Module&, info_root: u32, root_binding: u32) -> bool {
    if root_binding == 0 || !isUniqueBoxed(g, f, root_binding) || bindingCaptured(g, f, root_binding) {
        return false;
    }
    let ucnt = uses(g, f, root_binding);
    if ucnt == 1 { return true; }
    if ucnt > 1 && ucnt <= 64 {
        let base = ensureLocalRefs(g, m);
        var cur = g.s.local_refs_head[(base as i64) + (root_binding as i64)];
        while cur != 0 {
            let rnode = g.s.local_refs_node[(cur - 1) as i64];
            cur = g.s.local_refs_next[(cur - 1) as i64];
            if rnode != info_root {
                let _, ok = squid_support_intmap::get(g.s.map_pool, f.unique_boxed_safe_refs, rnode);
                if !ok { return false; }
            }
        }
        return true;
    }
    return false;
}
fn canDeferredReuseBoxed(g: Generator&, f: Fn&, m: const Module&, id: u32, value: Val, at: i64) -> bool {
    if at != 0 || g.runtime_().has_fork || value.len != 1 { return false; }
    let info = m.updateInfo(id);
    let root_binding = localRef(m, info.root);
    if !canReuseBoxedRoot(g, f, m, info.root, root_binding) { return false; }
    let rb_val, rb_ok = bindGet(g, f, root_binding);
    return rb_ok && rb_val.len == 1 && rb_val.ty == value.ty && w(g, rb_val, 0) == w(g, value, 0);
}

// Collect byte offsets of owner/view handle slot words inside the flat layout
// of a non-recursive copied-box value (`copiedBox == true`). Unlike
// `collectFlatPlainOwnerOffsets`, this accepts containers whose element type
// holds memory (e.g. `#[render.Draw]`, `ecs.Pool brush.Stored`) and has no
// 16-slot cap: any store INTO an existing owner already called `noteStoreToSlot`,
// so an in-place boxed write only escapes if a handle slot word itself changes.
recursive fn collectFlatAnyOwnerOffsets(g: Generator&, ty: Ty, base_off: u32, out: u32[>..<]&) -> bool, Error {
    let holds, error = g.contentsHoldMemory(ty);
    if error != squid_direct_types::Error.none { return false, error; }
    if !holds { return true, squid_direct_types::Error.none; }
    let rec, rerr = g.types.isRecursive(ty);
    if rerr != squid_direct_types::Error.none { return false, rerr; }
    if rec { return false, squid_direct_types::Error.none; }
    let n = g.types.node(ty);
    match n.tag {
        array, packed, seq, view, ref, link => {
            out.push(base_off);
            return true, squid_direct_types::Error.none;
        },
        tuple => {
            for index in 0..(n.b as i64) {
                let item = g.types.words[n.a + index];
                let ioff, ierr = g.types.tupleItemByteOffset(ty, index);
                if ierr != squid_direct_types::Error.none { return false, ierr; }
                let ok, oerr = collectFlatAnyOwnerOffsets(g, item, base_off + ioff, out);
                if oerr != squid_direct_types::Error.none { return false, oerr; }
                if !ok { return false, squid_direct_types::Error.none; }
            }
            return true, squid_direct_types::Error.none;
        },
        record => {
            for index in 0..(n.b as i64) {
                let field = g.types.recordField(ty, index).ty;
                let foff, ferr = g.types.recordFieldByteOffset(ty, index);
                if ferr != squid_direct_types::Error.none { return false, ferr; }
                let ok, oerr = collectFlatAnyOwnerOffsets(g, field, base_off + foff, out);
                if oerr != squid_direct_types::Error.none { return false, oerr; }
                if !ok { return false, squid_direct_types::Error.none; }
            }
            return true, squid_direct_types::Error.none;
        },
        nominal => {
            let cases, verr = g.types.variants(ty);
            if verr != squid_direct_types::Error.none { return false, verr; }
            if cases.len != 1 { return false, squid_direct_types::Error.none; }
            let payload = g.types.variant_payloads[cases.payloads];
            return collectFlatAnyOwnerOffsets(g, payload, base_off, out);
        },
        _ => { return false, squid_direct_types::Error.none; },
    }
}

// Collect owner/view handle slot locals inside an unboxed Val, accepting
// containers whose elements hold memory (already tracked by `noteStoreToSlot`).
recursive fn collectRegAnyOwnerSlots(g: Generator&, ty: Ty, words: u32, out: u32[>..<]&) -> bool, Error {
    let holds, error = g.contentsHoldMemory(ty);
    if error != squid_direct_types::Error.none { return false, error; }
    if !holds { return true, squid_direct_types::Error.none; }
    let boxed, berr = g.types.boxed(ty);
    if berr != squid_direct_types::Error.none { return false, berr; }
    if boxed { return false, squid_direct_types::Error.none; }
    let n = g.types.node(ty);
    match n.tag {
        array, packed, seq, view, ref, link => {
            out.push(g.s.words[words]);
            return true, squid_direct_types::Error.none;
        },
        tuple => {
            var at: u32 = 0;
            for index in 0..(n.b as i64) {
                let item = g.types.words[n.a + index];
                let layout, lerr = g.types.layout(item);
                if lerr != squid_direct_types::Error.none { return false, lerr; }
                let width = layout.len as u32;
                let ok, oerr = collectRegAnyOwnerSlots(g, item, words + at, out);
                if oerr != squid_direct_types::Error.none { return false, oerr; }
                if !ok { return false, squid_direct_types::Error.none; }
                at += width;
            }
            return true, squid_direct_types::Error.none;
        },
        record => {
            var at: u32 = 0;
            for index in 0..(n.b as i64) {
                let field = g.types.recordField(ty, index).ty;
                let layout, lerr = g.types.layout(field);
                if lerr != squid_direct_types::Error.none { return false, lerr; }
                let width = layout.len as u32;
                let ok, oerr = collectRegAnyOwnerSlots(g, field, words + at, out);
                if oerr != squid_direct_types::Error.none { return false, oerr; }
                if !ok { return false, squid_direct_types::Error.none; }
                at += width;
            }
            return true, squid_direct_types::Error.none;
        },
        nominal => {
            let cases, verr = g.types.variants(ty);
            if verr != squid_direct_types::Error.none { return false, verr; }
            if cases.len != 1 { return false, squid_direct_types::Error.none; }
            let payload = g.types.variant_payloads[cases.payloads];
            return collectRegAnyOwnerSlots(g, payload, words, out);
        },
        _ => { return false, squid_direct_types::Error.none; },
    }
}

// Records an in-place write of `replacement` over `old` inside an existing
// reused boxed block. Because the reused block's pointer does not change, an
// enclosing loop's `assignCarries` skips its word-by-word scan; if the write
// installs a temporary memory handle that differs from the previous handle,
// clear `rt.escape_min_slot` so `releaseIteration` does not free the
// newly-stored allocation.
fn noteInPlaceBoxedWrite(g: Generator&, f: Fn&, old: Val, replacement: Val) -> Error {
    if replacement.ty == squid_direct_types::never { return squid_direct_types::Error.none; }
    let holds, error = g.contentsHoldMemory(replacement.ty);
    if error != squid_direct_types::Error.none { return error; }
    if !holds { return squid_direct_types::Error.none; }
    let rt = g.runtime_();
    let boxed, berr = g.types.boxed(replacement.ty);
    if berr != squid_direct_types::Error.none { return berr; }
    let rec, rerr = g.types.isRecursive(replacement.ty);
    if rerr != squid_direct_types::Error.none { return rerr; }
    if boxed && !rec {
        if w(g, old, 0) == w(g, replacement, 0) { return squid_direct_types::Error.none; }
        lget(g, w(g, replacement, 0));
        lget(g, w(g, old, 0));
        op(g, OP_i32_ne);
        let diff_ptr = open(g, f, OP_if_);
        var offs: u32[>..<] = [];
        let ok, cerr = collectFlatAnyOwnerOffsets(g, replacement.ty, 0, offs);
        if cerr != squid_direct_types::Error.none { close(g, f); return cerr; }
        if ok {
            if offs.len > 0 {
                let new_slot = local32(g, f);
                for off in offs {
                    lget(g, w(g, replacement, 0));
                    op(g, OP_i32_load); uleb(g, 2); uleb(g, off);
                    ltee(g, new_slot);
                    lget(g, w(g, old, 0));
                    op(g, OP_i32_load); uleb(g, 2); uleb(g, off);
                    op(g, OP_i32_ne);
                    lget(g, new_slot);
                    i32Const(g, rt.layout.persistent_split);
                    op(g, OP_i32_lt_u);
                    op(g, OP_i32_and);
                    let esc_if = open(g, f, OP_if_);
                    i32Const(g, 0);
                    gset(g, rt.escape_min_slot);
                    close(g, f);
                }
            }
        } else {
            i32Const(g, 0);
            gset(g, rt.escape_min_slot);
        }
        close(g, f);
        return squid_direct_types::Error.none;
    } else if !boxed {
        var old_slots: u32[>..<] = [];
        let ok1, cerr1 = collectRegAnyOwnerSlots(g, old.ty, old.start, old_slots);
        if cerr1 != squid_direct_types::Error.none { return cerr1; }
        var new_slots: u32[>..<] = [];
        let ok2, cerr2 = collectRegAnyOwnerSlots(g, replacement.ty, replacement.start, new_slots);
        if cerr2 != squid_direct_types::Error.none { return cerr2; }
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
                i32Const(g, 0);
                gset(g, rt.escape_min_slot);
                close(g, f);
            }
            return squid_direct_types::Error.none;
        }
    }
    if old.len == 1 && replacement.len == 1 {
        if w(g, old, 0) == w(g, replacement, 0) { return squid_direct_types::Error.none; }
        lget(g, w(g, replacement, 0));
        lget(g, w(g, old, 0));
        op(g, OP_i32_ne);
        let diff = open(g, f, OP_if_);
        i32Const(g, 0);
        gset(g, rt.escape_min_slot);
        close(g, f);
        return squid_direct_types::Error.none;
    }
    i32Const(g, 0);
    gset(g, rt.escape_min_slot);
    return squid_direct_types::Error.none;
}

// Emits a stack-clean read-modify-write for `arr[i] := self <op> rhs` on a direct
// primitive integer array without allocating/spilling intermediate `old` or `replacement` locals.
fn tryEmitDirectArrayScalarRmw(g: Generator&, f: Fn&, addr: u32, off: u32, elem_ty: Ty, self_binding: u32, value_id: u32) -> bool {
    if self_binding == 0 || value_id == 0 || uses(g, f, self_binding) != 1 { return false; }
    let is_u8 = elem_ty == squid_direct_types::u8_;
    let is_i8 = elem_ty == squid_direct_types::i8_;
    let is_u16 = elem_ty == squid_direct_types::u16_;
    let is_i16 = elem_ty == squid_direct_types::i16_;
    let is_32 = elem_ty == squid_direct_types::u32_ || elem_ty == squid_direct_types::i32_;
    let is_64 = elem_ty == squid_direct_types::u64_ || elem_ty == squid_direct_types::i64_;
    if !(is_u8 || is_i8 || is_u16 || is_i16 || is_32 || is_64) { return false; }
    let m .= g.units[f.unit - 1];
    let vn = m.node(value_id);
    var op_kind = squid_check_core::Op.none;
    var lhs: u32 = 0;
    var rhs: u32 = 0;
    if vn.tag == squid_check_core::Tag.scalar || vn.tag == squid_check_core::Tag.associated {
        op_kind = vn.op;
        lhs = vn.a;
        rhs = vn.b;
    } else if vn.tag == squid_check_core::Tag.call {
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
                            if inn.tag == squid_check_core::Tag.scalar || inn.tag == squid_check_core::Tag.associated {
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
    let ok_op = op_kind == squid_check_core::Op.add || op_kind == squid_check_core::Op.sub ||
        op_kind == squid_check_core::Op.bit_and || op_kind == squid_check_core::Op.bit_or ||
        op_kind == squid_check_core::Op.bit_xor;
    if !ok_op || lhs == 0 || rhs == 0 { return false; }
    var other: u32 = 0;
    if localRef(m, lhs) == self_binding {
        other = rhs;
    } else if op_kind != squid_check_core::Op.sub && localRef(m, rhs) == self_binding {
        other = lhs;
    } else {
        return false;
    }
    let on = m.node(other);
    var other_const = false;
    var other_loc: u32 = 0;
    if on.tag == squid_check_core::Tag.constant {
        let oty, oerr = typeOf(g, f, other);
        if oerr != squid_direct_types::Error.none || g.types.carrier(oty) != elem_ty { return false; }
        other_const = true;
    } else if on.tag == squid_check_core::Tag.reference {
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
    if is_u8 { op(g, OP_i32_load8_u); uleb(g, 0); uleb(g, off); }
    else if is_i8 { op(g, OP_i32_load8_s); uleb(g, 0); uleb(g, off); }
    else if is_u16 { op(g, OP_i32_load16_u); uleb(g, 1); uleb(g, off); }
    else if is_i16 { op(g, OP_i32_load16_s); uleb(g, 1); uleb(g, off); }
    else if is_32 { op(g, OP_i32_load); uleb(g, 2); uleb(g, off); }
    else { op(g, OP_i64_load); uleb(g, 2); uleb(g, off); }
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
        op(g, OP_i64_store); uleb(g, 2); uleb(g, off);
    } else {
        match op_kind {
            add => { op(g, OP_i32_add); },
            sub => { op(g, OP_i32_sub); },
            bit_and => { op(g, OP_i32_and); },
            bit_or => { op(g, OP_i32_or); },
            _ => { op(g, OP_i32_xor); },
        }
        if is_u8 || is_i8 { op(g, OP_i32_store8); uleb(g, 0); uleb(g, off); }
        else if is_u16 || is_i16 { op(g, OP_i32_store16); uleb(g, 1); uleb(g, off); }
        else { op(g, OP_i32_store); uleb(g, 2); uleb(g, off); }
    }
    return true;
}

// `root` with the field path of an update replaced by its new value.
recursive fn update(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let info = m.updateInfo(id);
    let root_da_idx = findDirectArray(f, localRef(m, info.root));
    if root_da_idx >= 0 {
        let selectors = m.updateSelectors(id);
        if selectors.len == 1 && selectors[0].kind == squid_check_core::UpdateKind.index {
            let da = f.direct_arrays[root_da_idx];
            let pos_val, perr = expr(g, f, selectors[0].index);
            if perr != squid_direct_types::Error.none { return pos_val, perr; }
            let idx_loc, ierr = scalarLocal(g, f, pos_val, id);
            if ierr != squid_direct_types::Error.none { return neverVal(), ierr; }
            if da.scalar_packed {
                if info.self_binding != 0 && uses(g, f, info.self_binding) != 0 {
                    let old, lerr = emitDirectArrayRead(g, f, da, idx_loc, id);
                    if lerr != squid_direct_types::Error.none { return neverVal(), lerr; }
                    bindPut(g, f, info.self_binding, old);
                }
                let replacement, rerr = stmt(g, f, info.value);
                if rerr != squid_direct_types::Error.none { return replacement, rerr; }
                if replacement.ty == squid_direct_types::never { return replacement, squid_direct_types::Error.none; }
                let werr = emitDirectArrayWrite(g, f, da, idx_loc, replacement, id);
                if werr != squid_direct_types::Error.none { return neverVal(), werr; }
            } else {
                let addr, off = directArrayAddrOffset(g, f, da, idx_loc, id);
                if !tryEmitDirectArrayScalarRmw(g, f, addr, off, da.elem_ty, info.self_binding, info.value) {
                    if info.self_binding != 0 && uses(g, f, info.self_binding) != 0 {
                        let old, lerr = loadElement(g, f, addr, off, da.elem_ty, id);
                        if lerr != squid_direct_types::Error.none { return neverVal(), lerr; }
                        bindPut(g, f, info.self_binding, old);
                    }
                    let saved_narrow = f.elide_narrow_mask_node;
                    let can_elide_narrow = da.elem_ty == squid_direct_types::u8_ || da.elem_ty == squid_direct_types::i8_ ||
                        da.elem_ty == squid_direct_types::u16_ || da.elem_ty == squid_direct_types::i16_;
                    if can_elide_narrow { f.elide_narrow_mask_node = info.value; }
                    let replacement, rerr = stmt(g, f, info.value);
                    f.elide_narrow_mask_node = saved_narrow;
                    if rerr != squid_direct_types::Error.none { return replacement, rerr; }
                    if replacement.ty == squid_direct_types::never { return replacement, squid_direct_types::Error.none; }
                    let werr = writeElement(g, f, addr, off, replacement, id);
                    if werr != squid_direct_types::Error.none { return neverVal(), werr; }
                }
            }
            let bound, _ = bindGet(g, f, da.binding);
            return bound, squid_direct_types::Error.none;
        }
    }
    let root, error = expr(g, f, info.root);
    if error != squid_direct_types::Error.none { return root, error; }
    let prev_reuse_nodes = f.reuse_nodes;
    let prev_reuse_nodes_len = f.reuse_nodes_len;
    let prev_reuse_block = f.reuse_block;
    let prev_reuse_ty = f.reuse_ty;
    let prev_reuse_preexisting = f.reuse_preexisting;
    if !(g.s.has_rt && g.s.rt.has_fork) {
        let root_binding = localRef(m, info.root);
        if canReuseBoxedRoot(g, f, m, info.root, root_binding) {
            let boxed, berr = isBoxed(g, f, root.ty, id);
            if berr == squid_direct_types::Error.none && boxed && root.len == 1 {
                f.reuse_nodes = [id, 0, 0, 0];
                f.reuse_nodes_len = 1;
                f.reuse_block = w(g, root, 0);
                f.reuse_ty = root.ty;
                f.reuse_preexisting = isUniqueBoxedPreexisting(g, f, root_binding);
            }
        }
    }
    let result, uerr = updateAt(g, f, id, root, 0);
    f.reuse_nodes = prev_reuse_nodes;
    f.reuse_nodes_len = prev_reuse_nodes_len;
    f.reuse_block = prev_reuse_block;
    f.reuse_ty = prev_reuse_ty;
    f.reuse_preexisting = prev_reuse_preexisting;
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
                if !present || tagOf(g, receiver.ty) != squid_direct_types::Tag.record { return false; }
                let field = m.projection(node.b).field;
                let name, named = g.types.fieldNameOf(m, field, true);
                if !named || g.types.findField(receiver.ty, name) < 0 { return false; }
            }
            return preservesElementWords(g, f, m, node.a, budget);
        },
        scalar, associated => {
            if !isPureSelectOp(node.op) { return false; }
            if node.tag == squid_check_core::Tag.associated {
                let receiver = m.types.node(m.typeOf(node.a)).tag;
                if !squid_check_types::isNumeric(receiver) && receiver != squid_check_types::Tag.boolean { return false; }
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
// `container[index].fields... := value` writes the selected place through the
// owner and leaves the handle unchanged.
recursive fn indexedUpdate(g: Generator&, f: Fn&, id: u32, container: Val, at: i64) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let info = m.updateInfo(id);
    let selectors = m.updateSelectors(id);
    if tagOf(g, container.ty) == squid_direct_types::Tag.view {
        return neverVal(), g.fail(m, id, "Cannot write through a borrowed slice");
    }
    if tagOf(g, container.ty) == squid_direct_types::Tag.seq {
        return emitSeqIndexedUpdate(g, f, id, container, at);
    }
    let position_value, error = expr(g, f, selectors[at].index);
    if error != squid_direct_types::Error.none { return position_value, error; }
    let index, error = scalarLocal(g, f, position_value, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    var container_core_ty = selectors[at].source_type;
    if at == 0 { container_core_ty = m.typeOf(info.root); }
    let index_length = squid_check_storage_types::indexLength(m.types, m.typeOf(selectors[at].index));
    let proven = index_length.present && sameSizedLength(m, coreSizedLength(m, container_core_ty), index_length.value);
    if at + 1 == selectors.len && tagOf(g, container.ty) == squid_direct_types::Tag.array && container.len >= 2 {
        let da_i = findDirectArrayBySlot(f, w(g, container, 0));
        if da_i >= 0 {
            let da = f.direct_arrays[da_i];
            if da.scalar_packed {
                if info.self_binding != 0 && uses(g, f, info.self_binding) != 0 {
                    let old, lerr = emitDirectArrayRead(g, f, da, index, id, proven);
                    if lerr != squid_direct_types::Error.none { return neverVal(), lerr; }
                    bindPut(g, f, info.self_binding, old);
                }
                let replacement, rerr = stmt(g, f, info.value);
                if rerr != squid_direct_types::Error.none { return replacement, rerr; }
                if replacement.ty == squid_direct_types::never { return replacement, squid_direct_types::Error.none; }
                let werr = emitDirectArrayWrite(g, f, da, index, replacement, id);
                if werr != squid_direct_types::Error.none { return neverVal(), werr; }
            } else {
                let addr, off = directArrayAddrOffset(g, f, da, index, id, proven);
                if info.self_binding != 0 && uses(g, f, info.self_binding) != 0 {
                    let old, lerr = loadElement(g, f, addr, off, da.elem_ty, id);
                    if lerr != squid_direct_types::Error.none { return neverVal(), lerr; }
                    bindPut(g, f, info.self_binding, old);
                }
                let saved_narrow = f.elide_narrow_mask_node;
                let can_elide_narrow = da.elem_ty == squid_direct_types::u8_ || da.elem_ty == squid_direct_types::i8_ ||
                    da.elem_ty == squid_direct_types::u16_ || da.elem_ty == squid_direct_types::i16_;
                if can_elide_narrow { f.elide_narrow_mask_node = info.value; }
                let replacement, rerr = stmt(g, f, info.value);
                f.elide_narrow_mask_node = saved_narrow;
                if rerr != squid_direct_types::Error.none { return replacement, rerr; }
                if replacement.ty == squid_direct_types::never { return replacement, squid_direct_types::Error.none; }
                let werr = writeElement(g, f, addr, off, replacement, id);
                if werr != squid_direct_types::Error.none { return neverVal(), werr; }
            }
            return container, squid_direct_types::Error.none;
        }
    }
    let address, error = elementAddress(g, f, container, index, id, container_core_ty, true, proven);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    checkMutableOwner(g, f, container);
    var ty, error = elementOf(g, f, container.ty, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    var offset: u32 = 0;
    for position_ in at + 1..selectors.len {
        let step = selectors[position_];
        if step.kind == squid_check_core::UpdateKind.index {
            // The place holds an owner: the write goes through it, so the
            // handle stored here is unchanged.
            var inner = neverVal();
            if offset == 0 {
                let loaded, error = loadElement(g, f, address, 0, ty, id);
                if error != squid_direct_types::Error.none { return neverVal(), error; }
                inner = loaded;
            } else {
                let loaded, error = loadAt(g, f, address, offset, ty, id);
                if error != squid_direct_types::Error.none { return neverVal(), error; }
                inner = loaded;
            }
            match tagOf(g, ty) {
                array, seq, view => {},
                _ => {
                    g.failOpen(m, id);
                    g.put("indexed update of a ");
                    g.put(squid_direct_types::tagName(tagOf(g, ty)));
                    return neverVal(), g.failClose();
                },
            }
            let ignored, error = indexedUpdate(g, f, id, inner, position_);
            if error != squid_direct_types::Error.none { return ignored, error; }
            return container, squid_direct_types::Error.none;
        }
        if step.kind == squid_check_core::UpdateKind.comptime_field && tagOf(g, ty) == squid_direct_types::Tag.tuple {
            let frame_at = findComptimeFrame(f, step.projection);
            if frame_at < 0 { return neverVal(), g.fail(m, id, "comptime tuple update outside #for"); }
            let frame = f.comptime_frames[frame_at];
            if frame.target_ty != ty || !matchesComptimeFieldType(g, f, m, step.result_type, frame.field_ty) {
                return neverVal(), g.fail(m, id, "comptime update has the wrong tuple field type");
            }
            let item_offset, error = itemOffset(g, f, ty, frame.index as i64, id);
            if error != squid_direct_types::Error.none { return neverVal(), error; }
            offset += item_offset;
            ty = frame.field_ty;
            continue;
        }
        let name, has_name = updateFieldName(g, f, m, step);
        if !has_name { return neverVal(), g.fail(m, id, "updated field without a spelling"); }
        var record = ty;
        if tagOf(g, ty) == squid_direct_types::Tag.nominal {
            let is_pk, _, pk_err = g.types.packedBitfieldCarrier(ty);
            if pk_err != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
            if is_pk {
                let old_pk, lerr = loadAt(g, f, address, offset, ty, id);
                if lerr != squid_direct_types::Error.none { return neverVal(), lerr; }
                let new_pk, uerr = updateAt(g, f, id, old_pk, position_);
                if uerr != squid_direct_types::Error.none { return new_pk, uerr; }
                if new_pk.ty == squid_direct_types::never { return new_pk, squid_direct_types::Error.none; }
                storeAt(g, f, address, offset, new_pk);
                return container, squid_direct_types::Error.none;
            }
            let cases, error = g.types.variants(ty);
            if error != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
            if cases.len != 1 { return neverVal(), g.fail(m, id, "update of a multi-constructor element"); }
            record = g.types.variant_payloads[cases.payloads];
        }
        let position = g.types.findField(record, name);
        if position < 0 { return neverVal(), g.fail(m, id, "updated field missing"); }
        let foff, foff_err = fieldOffset(g, f, record, position, id);
        if foff_err != squid_direct_types::Error.none { return neverVal(), foff_err; }
        offset += foff;
        ty = g.types.recordField(record, position).ty;
        if step.kind == squid_check_core::UpdateKind.comptime_field &&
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
            if error != squid_direct_types::Error.none { return neverVal(), error; }
            old = loaded;
        } else {
            let boxed_sub, berr = copiedBox(g, f, ty, id);
            if berr != squid_direct_types::Error.none { return neverVal(), berr; }
            if boxed_sub {
                var sub_addr = address;
                if offset != 0 {
                    sub_addr = local32(g, f);
                    lget(g, address);
                    i32Const(g, offset);
                    op(g, OP_i32_add);
                    lset(g, sub_addr);
                }
                let loaded, error = loadElement(g, f, sub_addr, 0, ty, id);
                if error != squid_direct_types::Error.none { return neverVal(), error; }
                old = loaded;
            } else {
                let loaded, error = loadAt(g, f, address, offset, ty, id);
                if error != squid_direct_types::Error.none { return neverVal(), error; }
                old = loaded;
            }
        }
        bindPut(g, f, info.self_binding, old);
        if whole_element && old.len > 1 { previous = old; }
    }
    let saved_narrow_u = f.elide_narrow_mask_node;
    if !whole_element && (ty == squid_direct_types::u8_ || ty == squid_direct_types::i8_ ||
        ty == squid_direct_types::u16_ || ty == squid_direct_types::i16_) {
        f.elide_narrow_mask_node = info.value;
    }
    let replacement, error = stmt(g, f, info.value);
    f.elide_narrow_mask_node = saved_narrow_u;
    if error != squid_direct_types::Error.none { return replacement, error; }
    if replacement.ty == squid_direct_types::never { return replacement, squid_direct_types::Error.none; }
    if replacement.ty != ty && reflectiveUpdate(selectors) {
        return neverVal(), g.fail(m, id, "comptime update changes the selected field's type");
    }
    let noted = noteStoreToSlot(g, f, w(g, container, 0), replacement);
    if noted != squid_direct_types::Error.none { return neverVal(), noted; }
    // Only when `info.value` cannot resize storage (compile-time fixed-length
    // `#[N; T]` or proved `noStorageResize` RHS) can we reuse the element
    // address computed before `info.value`.
    var target = address;
    var rhs_budget: i64 = 128;
    let rhs_safe = tagOf(g, container.ty) == squid_direct_types::Tag.array &&
        (coreSizedLength(m, container_core_ty) != 0 || noStorageResize(g, m, info.value, rhs_budget));
    if !rhs_safe {
        let recomputed, error = elementAddress(g, f, container, index, id, container_core_ty, false, proven);
        if error != squid_direct_types::Error.none { return neverVal(), error; }
        target = recomputed;
    }
    if g.runtime_().has_fork {
        let fb, berr = flatBytes(g, f, replacement.ty, id);
        if berr != squid_direct_types::Error.none { return neverVal(), berr; }
        recordBeforeWrite(g, f, w(g, container, 0), target, offset, fb);
    }
    var written = squid_direct_types::Error.none;
    if whole_element {
        var stored = false;
        if !g.runtime_().has_fork && rhs_safe && previous.len == replacement.len &&
            previous.ty == replacement.ty && previous.len > 1 {
            let plain, perr = g.types.isPlainMem(replacement.ty);
            var budget: i64 = 64;
            if perr == squid_direct_types::Error.none && plain && preservesElementWords(g, f, m, info.value, budget) {
                storePlainWords(g, f, target, 0, replacement, previous);
                stored = true;
            }
        }
        if !stored && !g.runtime_().has_fork && tagOf(g, container.ty) == squid_direct_types::Tag.array &&
            tagOf(g, replacement.ty) == squid_direct_types::Tag.nominal && replacement.len > 1 {
            let boxed_r, berr = isBoxed(g, f, replacement.ty, id);
            let plain_r, plerr = g.types.isPlainMem(replacement.ty);
            let cases_r, cerr = g.types.variants(replacement.ty);
            if berr == squid_direct_types::Error.none && !boxed_r && plerr == squid_direct_types::Error.none && plain_r && cerr == squid_direct_types::Error.none && cases_r.len > 1 {
                let elem_step, serr = stride(g, f, replacement.ty, id);
                if serr == squid_direct_types::Error.none {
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
    if written != squid_direct_types::Error.none { return neverVal(), written; }
    // Any element mutation invalidates other cached scalar element values,
    // while retaining the freshly written scalar value for immediate RMW reads.
    f.checked_elems_len = 0;
    if whole_element && tagOf(g, container.ty) == squid_direct_types::Tag.array &&
        replacement.len == 1 && isScalarTag(tagOf(g, replacement.ty)) {
        let elem_step, serr = stride(g, f, replacement.ty, id);
        if serr == squid_direct_types::Error.none {
            recordCheckedElem(f, w(g, container, 0), w(g, container, 1), index, elem_step, target);
            recordCheckedElemVal(f, w(g, container, 0), w(g, container, 1), index, elem_step, w(g, replacement, 0), replacement.ty);
        }
    }
    return container, squid_direct_types::Error.none;
}
// A boxed record (or one-constructor wrapper of one) with field `name`
// replaced: a fresh copy of the block, then the field written.
recursive fn updateBoxed(g: Generator&, f: Fn&, id: u32, value: Val, name: u32, at: i64) -> Val, Error {
    let m .= g.units[f.unit - 1];
    var record_ty = value.ty;
    if tagOf(g, value.ty) == squid_direct_types::Tag.nominal {
        let cases, error = g.types.variants(value.ty);
        if error != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
        if cases.len != 1 { return updateBoxedShared(g, f, id, value, cases, name, at); }
        record_ty = g.types.variant_payloads[cases.payloads];
    }
    if tagOf(g, record_ty) != squid_direct_types::Tag.record {
        g.failOpen(m, id);
        g.put("update of a boxed ");
        g.put(squid_direct_types::tagName(tagOf(g, record_ty)));
        return neverVal(), g.failClose();
    }
    let position = g.types.findField(record_ty, name);
    if position < 0 { return neverVal(), g.fail(m, id, "updated field missing"); }
    // A one-constructor wrapper's payload starts at its block's start.
    let offset, error = fieldOffset(g, f, record_ty, position, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    let field_ty = g.types.recordField(record_ty, position).ty;
    let old, error = readFlat(g, f, w(g, value, 0), offset, field_ty, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    let prev_nested_noop = f.boxed_noop_alias;
    let replacement, error = updateAt(g, f, id, old, at + 1);
    f.boxed_noop_alias = prev_nested_noop;
    if error != squid_direct_types::Error.none { return replacement, error; }
    if replacement.ty == squid_direct_types::never { return replacement, squid_direct_types::Error.none; }
    if replacement.ty != field_ty { return neverVal(), g.fail(m, id, "an update that changes a boxed field's type"); }
    // A write through an owner inside the field leaves the field's words
    // as they were: the record is the same block.
    if replacement.len == old.len {
        var same = true;
        for index in 0..(old.len as i64) { if g.s.words[replacement.start + index] != g.s.words[old.start + index] { same = false; } }
        if same {
            if f.reuse_block == w(g, value, 0) && f.reuse_ty == value.ty && consumeReuseNode(f, id) {
                f.reuse_block = 0;
            } else if !canDeferredReuseBoxed(g, f, m, id, value, at) {
                f.boxed_noop_alias = true;
            }
            return value, squid_direct_types::Error.none;
        }
    }
    let direct_reuse = f.reuse_block == w(g, value, 0) && f.reuse_ty == value.ty && consumeReuseNode(f, id);
    if direct_reuse || canDeferredReuseBoxed(g, f, m, id, value, at) {
        let preexisting = if direct_reuse {
            f.reuse_preexisting
        } else {
            let rb = localRef(m, m.updateInfo(id).root);
            rb != 0 && isUniqueBoxedPreexisting(g, f, rb)
        };
        if f.reuse_block == w(g, value, 0) {
            f.reuse_block = 0;
            f.reuse_preexisting = false;
        }
        if preexisting {
            let nerr = noteInPlaceBoxedWrite(g, f, old, replacement);
            if nerr != squid_direct_types::Error.none { return neverVal(), nerr; }
        }
        let written = writeFlat(g, f, w(g, value, 0), offset, replacement, id);
        f.checked_field_vals_len = 0;
        if written != squid_direct_types::Error.none { return neverVal(), written; }
        return value, squid_direct_types::Error.none;
    }
    let memory_block, error = newBlock(g, f, value.ty, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    let bytes, error = blockBytes(g, f, value.ty, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    memoryCopy(g, memory_block, 0, w(g, value, 0), bytes);
    let written = writeFlat(g, f, memory_block, offset, replacement, id);
    if written != squid_direct_types::Error.none { return neverVal(), written; }
    return valOf1(g, value.ty, memory_block), squid_direct_types::Error.none;
}
// A boxed sum with field `name`, which its constructors share, replaced. The
// block starts with the tag, and the field's offset follows from it.
recursive fn updateBoxedShared(g: Generator&, f: Fn&, id: u32, value: Val, cases: squid_direct_types::Variants, name: u32, at: i64) -> Val, Error {
    let m .= g.units[f.unit - 1];
    for case_at in 0..(cases.len as i64) {
        let is_out, oerr = g.types.variantOutlined(value.ty, case_at);
        if oerr == squid_direct_types::Error.none && is_out {
            return sharedFieldUpdate(g, f, id, value, cases, name, at);
        }
    }
    var has_field = false;
    var field_ty: Ty = 0;
    let offset = local32(g, f);
    i32Const(g, 0);
    lset(g, offset);
    let _, sum_payload_off, spoff_err = g.types.sumTagInfo(value.ty);
    if spoff_err != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    let tag = local32(g, f);
    lget(g, w(g, value, 0));
    let tlerr = emitTagLoad(g, value.ty, 0);
    if tlerr != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    lset(g, tag);
    for case_at in 0..(cases.len as i64) {
        let case_tag = g.types.variant_tags[cases.tags + case_at];
        let payload = g.types.variant_payloads[cases.payloads + case_at];
        if tagOf(g, payload) != squid_direct_types::Tag.record { continue; }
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
        if error != squid_direct_types::Error.none { return neverVal(), error; }
        i32Const(g, sum_payload_off + field_offset);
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
    let old, error = readFlat(g, f, old_address, 0, ty, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    let replacement, error = updateAt(g, f, id, old, at + 1);
    if error != squid_direct_types::Error.none { return replacement, error; }
    if replacement.ty == squid_direct_types::never { return replacement, squid_direct_types::Error.none; }
    if replacement.ty != ty { return neverVal(), g.fail(m, id, "an update that changes a boxed field's type"); }
    let direct_reuse = f.reuse_block == w(g, value, 0) && f.reuse_ty == value.ty && consumeReuseNode(f, id);
    if direct_reuse || canDeferredReuseBoxed(g, f, m, id, value, at) {
        let preexisting = if direct_reuse {
            f.reuse_preexisting
        } else {
            let rb = localRef(m, m.updateInfo(id).root);
            rb != 0 && isUniqueBoxedPreexisting(g, f, rb)
        };
        if f.reuse_block == w(g, value, 0) {
            f.reuse_block = 0;
            f.reuse_preexisting = false;
        }
        if preexisting {
            let nerr = noteInPlaceBoxedWrite(g, f, old, replacement);
            if nerr != squid_direct_types::Error.none { return neverVal(), nerr; }
        }
        let written = writeFlat(g, f, old_address, 0, replacement, id);
        f.checked_field_vals_len = 0;
        if written != squid_direct_types::Error.none { return neverVal(), written; }
        return value, squid_direct_types::Error.none;
    }
    let memory_block, error = newBlock(g, f, value.ty, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    let bytes, error = blockBytes(g, f, value.ty, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    memoryCopy(g, memory_block, 0, w(g, value, 0), bytes);
    let new_address = local32(g, f);
    lget(g, memory_block);
    lget(g, offset);
    op(g, OP_i32_add);
    lset(g, new_address);
    let written = writeFlat(g, f, new_address, 0, replacement, id);
    if written != squid_direct_types::Error.none { return neverVal(), written; }
    return valOf1(g, value.ty, memory_block), squid_direct_types::Error.none;
}
fn reflectiveUpdate(selectors: const squid_check_core::UpdateStep[:]) -> bool {
    for step in selectors { if step.kind == squid_check_core::UpdateKind.comptime_field { return true; } }
    return false;
}

fn updateFieldName(g: Generator&, f: const Fn&, m: const Module&, step: squid_check_core::UpdateStep) -> u32, bool {
    if step.kind == squid_check_core::UpdateKind.comptime_field {
        let index = findComptimeFrame(f, step.projection);
        if index < 0 { return 0, false; }
        return f.comptime_frames[index].name_id, true;
    }
    return g.types.fieldNameOf(m, m.projection(step.projection).field, true);
}

recursive fn updateAt(g: Generator&, f: Fn&, id: u32, value: Val, at: i64) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let info = m.updateInfo(id);
    let selectors = m.updateSelectors(id);
    let path = m.updatePath(id);
    let steps = max(selectors.len, path.len);
    if at == steps {
        bindPut(g, f, info.self_binding, value);
        let da_self_mark = f.direct_arrays_len;
        if info.self_binding != 0 && tagOf(g, value.ty) == squid_direct_types::Tag.array && value.len >= 2 {
            let da_si = findDirectArrayBySlot(f, w(g, value, 0));
            if da_si >= 0 {
                let da = f.direct_arrays[da_si];
                recordDirectArray(f, info.self_binding, da.slot_local, da.base, da.len_local, da.length, da.elem_ty, da.step, da.scalar_packed, da.pack_lo, da.pack_hi, da.static_addr);
            }
        }
        if at == 0 && info.self_binding != 0 && !(g.s.has_rt && g.s.rt.has_fork) && !bindingCaptured(g, f, info.self_binding) {
            if f.reuse_block != 0 && value.len == 1 && f.reuse_block == w(g, value, 0) && f.reuse_ty == value.ty && consumeReuseNode(f, id) {
                let pre_flag: u32 = if f.reuse_preexisting { UNIQUE_BOXED_PREEXISTING } else { 0 };
                f.reuse_block = 0;
                f.reuse_preexisting = false;
                squid_support_intmap::put(g.s.map_pool, f.unique_boxed, info.self_binding, (f.loop_depth + 1) | pre_flag);
            }
            let rb = localRef(m, info.root);
            if rb != 0 && isUniqueOwned(g, f, rb) && ownedTotalUses(g, f, rb) == 1 && !bindingCaptured(g, f, rb) {
                squid_support_intmap::put(g.s.map_pool, f.unique_owned, info.self_binding, f.loop_depth + 1);
            }
        }
        let replacement, error = stmt(g, f, info.value);
        if f.direct_arrays_len > da_self_mark { f.direct_arrays_len = da_self_mark; }
        if error != squid_direct_types::Error.none || replacement.ty == squid_direct_types::never { return replacement, error; }
        if replacement.ty != value.ty && reflectiveUpdate(selectors) {
            return neverVal(), g.fail(m, id, "comptime update changes the selected field's type");
        }
        return replacement, squid_direct_types::Error.none;
    }
    if selectors.len != 0 && selectors[at].kind == squid_check_core::UpdateKind.index { return indexedUpdate(g, f, id, value, at); }
    var step = default<squid_check_core::UpdateStep>();
    if selectors.len != 0 { step = selectors[at]; } else { step.projection = path[at]; }
    let name, has_name = updateFieldName(g, f, m, step);
    if step.kind == squid_check_core::UpdateKind.comptime_field && has_name {
        if isOpaqueOutsideUnit(g, m, value.ty) {
            return neverVal(), g.failCode(m, id, squid_check_diagnostic_code::Code.type_mismatch, "opaque type representation cannot be reflected outside its defining module");
        }
        let frame = f.comptime_frames[findComptimeFrame(f, step.projection)];
        if !matchesComptimeFieldType(g, f, m, step.result_type, frame.field_ty) {
            return neverVal(), g.fail(m, id, "comptime update has the wrong field type");
        }
        if tagOf(g, value.ty) == squid_direct_types::Tag.tuple {
            if frame.target_ty != value.ty {
                return neverVal(), g.fail(m, id, "comptime update has the wrong tuple type");
            }
            let position = frame.index as i64;
            let old, error = tupleItem(g, f, value, position, id);
            if error != squid_direct_types::Error.none { return old, error; }
            let replacement, error = updateAt(g, f, id, old, at + 1);
            if error != squid_direct_types::Error.none || replacement.ty == squid_direct_types::never {
                return replacement, error;
            }
            let values = g.reserveVals(g.types.tupleItems(value.ty).len);
            for item in 0..values.len {
                if item == position {
                    g.s.vals[values.start + item] = replacement;
                } else {
                    let retained, error = tupleItem(g, f, value, item, id);
                    if error != squid_direct_types::Error.none { return retained, error; }
                    g.s.vals[values.start + item] = retained;
                }
            }
            return packProduct(g, f, id, value.ty, values);
        }
    }
    if !has_name { return neverVal(), g.fail(m, id, "updated field without a spelling"); }
    let boxed, error = isBoxed(g, f, value.ty, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    if boxed { return updateBoxed(g, f, id, value, name, at); }
    var record = value;
    var wrapped = false;
    if g.types.node(value.ty).tag == squid_direct_types::Tag.nominal {
        let is_pk, pk_bytes, pk_err = g.types.packedBitfieldCarrier(value.ty);
        if pk_err != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
        if is_pk {
            let cases, cerr = g.types.variants(value.ty);
            if cerr != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
            let payload_ty = g.types.variant_payloads[cases.payloads];
            let pos = g.types.findField(payload_ty, name);
            if pos < 0 { return neverVal(), g.fail(m, id, "updated field missing"); }
            let fty = g.types.recordField(payload_ty, pos).ty;
            let bslot = g.types.packed_bit_slot[value.ty];
            let bf = g.types.packed_bit_fields[(bslot.start as i64) + pos];
            let cwide = pk_bytes == 8;
            let old_val, eerr = emitExtractBitField(g, f, w(g, value, 0), cwide, bf, fty, id);
            if eerr != squid_direct_types::Error.none { return neverVal(), eerr; }
            let repl, rerr = updateAt(g, f, id, old_val, at + 1);
            if rerr != squid_direct_types::Error.none { return repl, rerr; }
            if repl.ty == squid_direct_types::never { return repl, squid_direct_types::Error.none; }
            let out_loc = emitUpdateBitFieldWord(g, f, w(g, value, 0), cwide, bf, repl);
            return valOf1(g, value.ty, out_loc), squid_direct_types::Error.none;
        }
        let cases, error = g.types.variants(value.ty);
        if error != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
        if cases.len != 1 { return sharedFieldUpdate(g, f, id, value, cases, name, at); }
        let unwrapped, error = unwrapVariant(g, f, value, g.types.variant_tags[cases.tags], id);
        if error != squid_direct_types::Error.none { return neverVal(), error; }
        record = unwrapped;
        wrapped = true;
    }
    let updated, error = updateField(g, f, id, record, name, at);
    if error != squid_direct_types::Error.none { return updated, error; }
    if updated.ty == squid_direct_types::never { return updated, squid_direct_types::Error.none; }
    if wrapped { return Val { value.ty, updated.start, updated.len }, squid_direct_types::Error.none; }
    return updated, squid_direct_types::Error.none;
}
// A field several constructors declare, updated in whichever the value holds;
// other constructors trap.
recursive fn sharedFieldUpdate(g: Generator&, f: Fn&, id: u32, value: Val, cases: squid_direct_types::Variants, name: u32, at: i64) -> Val, Error {
    let result, error = fresh(g, f, value.ty, id);
    if error != squid_direct_types::Error.none { return result, error; }
    let vtag = local32(g, f);
    let terr = emitValueTag(g, f, value, id);
    if terr != squid_direct_types::Error.none { return neverVal(), terr; }
    lset(g, vtag);
    let exit = open(g, f, OP_block);
    for case_at in 0..(cases.len as i64) {
        let tag = g.types.variant_tags[cases.tags + case_at];
        let payload_ty = g.types.variant_payloads[cases.payloads + case_at];
        if tagOf(g, payload_ty) != squid_direct_types::Tag.record || g.types.findField(payload_ty, name) < 0 { continue; }
        let next = open(g, f, OP_block);
        lget(g, vtag);
        i32Const(g, tag);
        op(g, OP_i32_ne);
        br(g, f, OP_br_if, next);
        let unwrapped, error = unwrapVariant(g, f, value, tag, id);
        if error != squid_direct_types::Error.none { return neverVal(), error; }
        let pboxed, pberr = isBoxed(g, f, unwrapped.ty, id);
        if pberr != squid_direct_types::Error.none { return neverVal(), pberr; }
        var updated = neverVal();
        if pboxed {
            let u, uerr = updateBoxed(g, f, id, unwrapped, name, at);
            if uerr != squid_direct_types::Error.none { return u, uerr; }
            updated = u;
        } else {
            let u, uerr = updateField(g, f, id, unwrapped, name, at);
            if uerr != squid_direct_types::Error.none { return u, uerr; }
            updated = u;
        }
        if updated.ty != squid_direct_types::never {
            let wrapped, error = wrapVariant(g, f, value.ty, tag, updated, id);
            if error != squid_direct_types::Error.none { return neverVal(), error; }
            let copied = copy(g, f, wrapped, result, id);
            if copied != squid_direct_types::Error.none { return neverVal(), copied; }
            br(g, f, OP_br, exit);
        }
        close(g, f);
    }
    op(g, OP_unreachable_);
    close(g, f);
    return result, squid_direct_types::Error.none;
}
// Record `record` with field `name` replaced by the rest of the update.
recursive fn updateField(g: Generator&, f: Fn&, id: u32, record: Val, name: u32, at: i64) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let position = g.types.findField(record.ty, name);
    if position < 0 { return neverVal(), g.fail(m, id, "updated field missing"); }
    let start, len, error = fieldSlice(g, f, record.ty, position, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    let old = Val { g.types.recordField(record.ty, position).ty, record.start + start, len };
    let replacement, error = updateAt(g, f, id, old, at + 1);
    if error != squid_direct_types::Error.none { return replacement, error; }
    if replacement.ty == squid_direct_types::never { return replacement, squid_direct_types::Error.none; }
    let words_start = g.s.words.len as u32;
    for index in 0..(start as i64) { let word = g.s.words[record.start + index]; g.s.words.push(word); }
    for index in 0..(replacement.len as i64) { let word = g.s.words[replacement.start + index]; g.s.words.push(word); }
    for index in ((start + len) as i64)..(record.len as i64) { let word = g.s.words[record.start + index]; g.s.words.push(word); }
    let count = (g.s.words.len as u32) - words_start;
    var ty = record.ty;
    if replacement.ty != old.ty {
        let shape = g.types.node(record.ty);
        var fields: squid_direct_types::Field[>..<] = [];
        for index in 0..(shape.b as i64) { fields.push(g.types.recordField(record.ty, index)); }
        fields[position].ty = replacement.ty;
        let made, error = g.types.record(fields[..]);
        if error != squid_direct_types::Error.none { return neverVal(), error; }
        ty = made;
    }
    return Val { ty, words_start, count }, squid_direct_types::Error.none;
}

// Word offset and width of record field `index` of `ty`.
fn fieldSlice(g: Generator&, f: const Fn&, ty: Ty, index: i64, id: u32) -> u32, u32, Error {
    let start, width, error = g.types.recordFieldWordSlice(ty, index);
    if error != squid_direct_types::Error.none { return 0, 0, g.typeFailure(g.units[f.unit - 1], id); }
    return start, width, squid_direct_types::Error.none;
}
// A slot of `ordered` in product() that no field has filled.
let absent_ty: Ty = 0xffffffff;

// Keep each field available separately for immediate tuple consumers.
recursive fn emitProductFields(g: Generator&, f: Fn&, id: u32) -> Vals, Error {
    let children = g.units[f.unit - 1].children(id);
    let values = g.reserveVals(children.len);
    for child, at in children {
        let value, error = fieldValue(g, f, child);
        if error != squid_direct_types::Error.none { return Vals {}, error; }
        g.s.vals[values.start + at] = value;
    }
    return values, squid_direct_types::Error.none;
}

fn boxedTupleLiteral(g: Generator&, f: const Fn&, id: u32) -> bool {
    let m .= g.units[f.unit - 1];
    if m.node(id).tag != squid_check_core::Tag.product || m.types.node(m.typeOf(id)).tag != squid_check_types::Tag.product { return false; }
    let ty, known = lowerInEnv(g, m, m.typeOf(id), f.env);
    if !known { return false; }
    let boxed, error = g.types.boxed(ty);
    if error != squid_direct_types::Error.none || !boxed { return false; }
    // Packing normally copies the bytes of boxed fields. Keep that snapshot
    // when the fields themselves have storage rather than register words.
    let count = g.types.tupleItems(ty).len;
    for at in 0..count {
        let field = g.types.tupleItems(ty)[at];
        let field_boxed, error = g.types.boxed(field);
        if error != squid_direct_types::Error.none || field_boxed { return false; }
    }
    return true;
}

recursive fn product(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    let values, emit_error = emitProductFields(g, f, id);
    if emit_error != squid_direct_types::Error.none { return neverVal(), emit_error; }
    // The literal's type, or the one its fields' values give it.
    var ty, error = g.types.lower(m, m.typeOf(id), f.env);
    if error != squid_direct_types::Error.none {
        let derived, error = productType(g, f, id, values);
        if error != squid_direct_types::Error.none { return neverVal(), error; }
        ty = derived;
    }
    let shape = g.types.node(ty);
    if shape.tag == squid_direct_types::Tag.record {
        let ordered = g.reserveVals(shape.b);
        for at in 0..(shape.b as i64) { g.s.vals[ordered.start + at] = Val { ty: absent_ty }; }
        let source = m.types.node(m.typeOf(id));
        if source.tag != squid_check_types::Tag.record { return neverVal(), g.fail(m, id, "record literal without a record type"); }
        for index in 0..(values.len as i64) {
            var destination = index;
            if n.tag == squid_check_core::Tag.record { destination = m.recordDestinations(id)[index]; }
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
fn packProduct(g: Generator&, f: Fn&, id: u32, ty: Ty, values: Vals) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let shape = g.types.node(ty);
    let boxed, error = isBoxed(g, f, ty, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    var memory_block: u32 = 0;
    if boxed {
        let made, error = newBlock(g, f, ty, id);
        if error != squid_direct_types::Error.none { return neverVal(), error; }
        memory_block = made;
    }
    let s .= g.s;
    let mark = s.scratch.len;
    match shape.tag {
        unit => { return unitVal(), squid_direct_types::Error.none; },
        tuple => {
            for index in 0..(values.len as i64) {
                let value = g.s.vals[values.start + index];
                if boxed {
                    let offset, error = itemOffset(g, f, ty, index, id);
                    if error != squid_direct_types::Error.none { s.scratch.resize(mark); return neverVal(), error; }
                    let written = writeFlat(g, f, memory_block, offset, value, id);
                    if written != squid_direct_types::Error.none { s.scratch.resize(mark); return neverVal(), written; }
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
                    if error != squid_direct_types::Error.none { s.scratch.resize(mark); return neverVal(), error; }
                    let written = writeFlat(g, f, memory_block, offset, value, id);
                    if written != squid_direct_types::Error.none { s.scratch.resize(mark); return neverVal(), written; }
                } else {
                    for at in 0..(value.len as i64) { s.scratch.push(g.s.words[value.start + at]); }
                }
            }
        },
        _ => {
            g.failOpen(m, id);
            g.put("product of type ");
            g.put(squid_direct_types::tagName(shape.tag));
            return neverVal(), g.failClose();
        },
    }
    if boxed { s.scratch.resize(mark); return valOf1(g, ty, memory_block), squid_direct_types::Error.none; }
    let start = g.s.words.len as u32;
    let count = (s.scratch.len - mark) as u32;
    for at in mark..s.scratch.len { let word = s.scratch[at]; g.s.words.push(word); }
    s.scratch.resize(mark);
    return Val { ty, start, count }, squid_direct_types::Error.none;
}

// A literal's field value: a reference here may be a trap closure.
recursive fn fieldValue(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let previous = f.field_value;
    f.field_value = g.units[f.unit - 1].node(id).tag == squid_check_core::Tag.reference;
    let value, error = expr(g, f, id);
    f.field_value = previous;
    return value, error;
}
fn productType(g: Generator&, f: Fn&, id: u32, values: Vals) -> Ty, Error {
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    let source = m.types.node(m.typeOf(id));
    if source.tag == squid_check_types::Tag.product {
        var items: Ty[>..<] = [];
        for at in 0..(values.len as i64) { items.push(g.s.vals[values.start + at].ty); }
        return g.types.tuple(items[..]);
    }
    if source.tag != squid_check_types::Tag.record || n.tag != squid_check_core::Tag.record { return 0, g.typeFailure(m, id); }
    var fields: squid_direct_types::Field[>..<] = [];
    let destinations = m.recordDestinations(id);
    for at in 0..(values.len as i64) {
        let fname, has_fname = g.types.fieldNameOf(m, m.types.recordField(source, destinations[at]).name, true);
        if !has_fname { return 0, g.typeFailure(m, id); }
        fields.push(squid_direct_types::Field { fname, g.s.vals[values.start + at].ty });
    }
    let ty, error = g.types.record(fields[..]);
    if error != squid_direct_types::Error.none { return 0, error; }
    refine(g, f, m.typeOf(id), ty);
    return ty, squid_direct_types::Error.none;
}
recursive fn construct(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let flat_here = f.pending_flat_sum_node == id;
    f.pending_flat_sum_node = 0;
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    let constructor = m.constructor(n.a);
    // Direct zero-alloc construction for `@[packed]` record constructors (even with > 16 fields).
    if n.b != 0 && m.node(n.b).tag == squid_check_core::Tag.record {
        let direct_ty, direct_err = g.types.lower(m, m.typeOf(id), f.env);
        if direct_err == squid_direct_types::Error.none {
            let is_pk, pk_bytes, pk_err = g.types.packedBitfieldCarrier(direct_ty);
            if pk_err == squid_direct_types::Error.none && is_pk {
                let cases, cerr = g.types.variants(direct_ty);
                if cerr == squid_direct_types::Error.none && cases.len == 1 {
                    let payload_ty = g.types.variant_payloads[cases.payloads];
                    if g.types.node(payload_ty).tag == squid_direct_types::Tag.record {
                        let cwide = pk_bytes == 8;
                        let bslot = g.types.packed_bit_slot[direct_ty];
                        let source = m.types.node(m.typeOf(n.b));
                        let children = m.children(n.b);
                        let destinations = m.recordDestinations(n.b);
                        let carrier_loc = local(g, f, if cwide { VT_i64 } else { VT_i32 });
                        if cwide { i64Const(g, 0); } else { i32Const(g, 0); }
                        lset(g, carrier_loc);
                        var all_ok = true;
                        for child, at in children {
                            let val, verr = fieldValue(g, f, child);
                            if verr != squid_direct_types::Error.none { return val, verr; }
                            if val.ty == squid_direct_types::never { return neverVal(), squid_direct_types::Error.none; }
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
                        if all_ok { return valOf1(g, direct_ty, carrier_loc), squid_direct_types::Error.none; }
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
    if constructor.payload != 0 && m.types.node(constructor.payload).tag == squid_check_types::Tag.record { declared = constructor.payload; }
    var payload = unitVal();
    if n.b != 0 {
        if declared != 0 && m.types.node(declared).b > 1 && m.node(n.b).tag == squid_check_core::Tag.product {
            let value, error = positionalRecord(g, f, n.b, declared);
            if error != squid_direct_types::Error.none { return value, error; }
            payload = value;
        } else {
            let value, error = expr(g, f, n.b);
            if error != squid_direct_types::Error.none { return value, error; }
            payload = value;
            if declared != 0 && m.types.node(declared).b == 1 {
                let field_sym = m.types.recordField(m.types.node(declared), 0).name;
                let fname, has_fname = g.types.fieldNameOf(m, field_sym, true);
                if has_fname {
                    let already_wrapped = tagOf(g, payload.ty) == squid_direct_types::Tag.record && g.types.node(payload.ty).b == 1 && g.types.findField(payload.ty, fname) == 0;
                    if !already_wrapped {
                        var one_field: squid_direct_types::Field[1] = [squid_direct_types::Field { fname, payload.ty }];
                        let rec_ty, rerr = g.types.record(one_field[..]);
                        if rerr != squid_direct_types::Error.none { return neverVal(), rerr; }
                        payload = Val { rec_ty, payload.start, payload.len };
                    }
                }
            }
        }
    }
    // The node's type, or the one the payload's value gives the nominal.
    var ty, error = g.types.lower(m, m.typeOf(id), f.env);
    if error != squid_direct_types::Error.none {
        let derived, error = constructedType(g, f, constructor, payload, id);
        if error != squid_direct_types::Error.none { return neverVal(), error; }
        ty = derived;
    }
    if flat_here { f.pending_flat_sum_node = id; }
    return wrapVariant(g, f, ty, constructor.tag, payload, id);
}
// A record from positional product node `id`, whose children follow the
// declared record type `declared` (Core, this unit) field by field.
recursive fn positionalRecord(g: Generator&, f: Fn&, id: u32, declared: TId) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let shape = m.types.node(declared);
    let children = m.children(id);
    if children.len != shape.b { return expr(g, f, id); }
    let parts = g.reserveVals(children.len);
    // The field name of each part, in declared order.
    let names = squid_direct_emit::Words { g.s.words.len as u32, children.len as u32 };
    for child in children { g.s.words.push(0); }
    for child, index in children {
        let part, error = expr(g, f, child);
        if error != squid_direct_types::Error.none { return part, error; }
        g.s.vals[parts.start + index] = part;
        let fname, has_fname = g.types.fieldNameOf(m, m.types.recordField(shape, index).name, true);
        if !has_fname { return neverVal(), g.fail(m, id, "record field without a spelling"); }
        g.s.words[names.start + index] = fname;
    }
    var record: Ty = 0;
    {
        // record() sorts the slice it is given; the parts keep declared order.
        var fields: squid_direct_types::Field[>..<] = [];
        for index in 0..children.len { fields.push(squid_direct_types::Field { g.s.words[names.start + index], g.s.vals[parts.start + index].ty }); }
        let made, error = g.types.record(fields[..]);
        if error != squid_direct_types::Error.none { return neverVal(), error; }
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
    return Val { record, start, (g.s.words.len as u32) - start }, squid_direct_types::Error.none;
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
        if error != squid_direct_types::Error.none { return neverVal(), error; }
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
    return Val { record, start, (g.s.words.len as u32) - start }, squid_direct_types::Error.none;
}
fn constructedType(g: Generator&, f: Fn&, constructor: squid_check_core::Constructor, payload: Val, id: u32) -> Ty, Error {
    let m .= g.units[f.unit - 1];
    let shape = m.types.node(m.typeOf(id));
    if shape.tag != squid_check_types::Tag.nominal { return 0, g.typeFailure(m, id); }
    let identity = squid_check_types::NominalIdentity { shape.a, shape.b };
    if !g.hasUnit(identity.unit) { return 0, g.typeFailure(m, id); }
    let owner .= g.units[identity.unit - 1];
    let ordinal, error = g.types.nominalOrdinal(owner, identity);
    if error != squid_direct_types::Error.none { return 0, g.typeFailure(m, id); }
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
    if signature.tag == squid_check_types::Tag.function { result = signature.b; }
    let ty, error = g.types.lowerHoles(owner, result, env);
    if error != squid_direct_types::Error.none { return 0, error; }
    refine(g, f, m.typeOf(id), ty);
    // Parts the payload leaves open and no use can reach take Unit.
    if holesUnused(g, f, m.typeOf(id), 0) {
        defaultUnused(g, f, m.typeOf(id), 0);
        let defaulted, error = g.types.lower(m, m.typeOf(id), f.env);
        if error == squid_direct_types::Error.none { return defaulted, squid_direct_types::Error.none; }
    }
    return ty, squid_direct_types::Error.none;
}
fn variantPosition(g: Generator&, f: const Fn&, cases: squid_direct_types::Variants, tag: u32, id: u32) -> i64, Error {
    for position in 0..(cases.len as i64) { if g.types.variant_tags[cases.tags + position] == tag { return position, squid_direct_types::Error.none; } }
    return 0, g.fail(g.units[f.unit - 1], id, "constructor tag missing from its type");
}
fn emitExtractBitField(
    g: Generator&,
    f: const Fn&,
    carrier_loc: u32,
    cwide: bool,
    bf: squid_direct_types::BitField,
    field_ty: Ty,
    id: u32,
) -> Val, Error {
    let fwords, ferr = g.types.layout(field_ty);
    if ferr != squid_direct_types::Error.none { return neverVal(), g.typeFailure(g.units[f.unit - 1], id); }
    if fwords.len == 0 { return Val { field_ty, 0, 0 }, squid_direct_types::Error.none; }
    if bf.width == 0 {
        pushConstant(g, field_ty, bf.bias_lo, bf.bias_hi);
        return pop(g, f, field_ty, id);
    }
    let fwide = (bf.flags & squid_direct_types::bf_wide_field) != 0;
    lget(g, carrier_loc);
    if bf.offset != 0 {
        if cwide { i64Const(g, bf.offset as i64); op(g, OP_i64_shr_u); }
        else { i32Const(g, bf.offset as u32); op(g, OP_i32_shr_u); }
    }
    if cwide && fwide {
        if bf.width < 64 {
            if (bf.flags & squid_direct_types::bf_signed_ext) != 0 {
                let sh = (64 - (bf.width as i64));
                i64Const(g, sh); op(g, OP_i64_shl);
                i64Const(g, sh); op(g, OP_i64_shr_s);
            } else {
                let mask: u64 = ((1 as u64) << (bf.width as u64)) - 1;
                i64Const(g, mask as! i64); op(g, OP_i64_and);
            }
        }
        if (bf.flags & squid_direct_types::bf_has_bias) != 0 {
            let b64: u64 = (bf.bias_lo as u64) | ((bf.bias_hi as u64) << 32);
            i64Const(g, b64 as! i64); op(g, OP_i64_add);
        }
        if (bf.flags & squid_direct_types::bf_is_f64) != 0 { op(g, OP_f64_reinterpret_i64); }
        return pop(g, f, field_ty, id);
    }
    if cwide { op(g, OP_i32_wrap_i64); }
    if bf.width < 32 {
        if (bf.flags & squid_direct_types::bf_signed_ext) != 0 {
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
    if (bf.flags & squid_direct_types::bf_has_bias) != 0 {
        i32Const(g, bf.bias_lo); op(g, OP_i32_add);
    }
    if (bf.flags & squid_direct_types::bf_is_f32) != 0 { op(g, OP_f32_reinterpret_i32); }
    return pop(g, f, field_ty, id);
}
fn emitInsertBitField(
    g: Generator&,
    cwide: bool,
    bf: squid_direct_types::BitField,
    field_val: Val,
) {
    if bf.width == 0 || field_val.len == 0 {
        if cwide { i64Const(g, 0); } else { i32Const(g, 0); }
        return;
    }
    let fwide = (bf.flags & squid_direct_types::bf_wide_field) != 0;
    lget(g, w(g, field_val, 0));
    if (bf.flags & squid_direct_types::bf_is_f32) != 0 { op(g, OP_i32_reinterpret_f32); }
    if (bf.flags & squid_direct_types::bf_is_f64) != 0 { op(g, OP_i64_reinterpret_f64); }
    if (bf.flags & squid_direct_types::bf_has_bias) != 0 {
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
    bf: squid_direct_types::BitField,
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
    let cwide = g.types.packed_carrier_bytes[ty] == 8;
    let bslot = g.types.packed_bit_slot[ty];
    let pn = g.types.node(payload_ty);
    let pboxed, berr = isBoxed(g, f, payload_ty, id);
    if berr != squid_direct_types::Error.none { return neverVal(), berr; }
    let carrier_loc = local(g, f, if cwide { VT_i64 } else { VT_i32 });
    if cwide { i64Const(g, 0); } else { i32Const(g, 0); }
    lset(g, carrier_loc);
    if pn.tag == squid_direct_types::Tag.record {
        for pos in 0..(pn.b as i64) {
            let bf = g.types.packed_bit_fields[(bslot.start as i64) + pos];
            if bf.width == 0 { continue; }
            let fty = g.types.recordField(payload_ty, pos).ty;
            var fval = neverVal();
            if pboxed {
                let foff, foerr = fieldOffset(g, f, payload_ty, pos, id);
                if foerr != squid_direct_types::Error.none { return neverVal(), foerr; }
                let loaded, lerr = readFlat(g, f, w(g, payload, 0), foff, fty, id);
                if lerr != squid_direct_types::Error.none { return neverVal(), lerr; }
                fval = loaded;
            } else {
                let ws, wl, werr = fieldSlice(g, f, payload_ty, pos, id);
                if werr != squid_direct_types::Error.none { return neverVal(), werr; }
                fval = Val { fty, payload.start + ws, wl };
            }
            lget(g, carrier_loc);
            emitInsertBitField(g, cwide, bf, fval);
            op(g, if cwide { OP_i64_or } else { OP_i32_or });
            lset(g, carrier_loc);
        }
    } else if pn.tag == squid_direct_types::Tag.tuple {
        var ws: u32 = 0;
        for pos in 0..(pn.b as i64) {
            let bf = g.types.packed_bit_fields[(bslot.start as i64) + pos];
            let fty = g.types.words[(pn.a as i64) + pos];
            let wl, werr = layoutLen(g, f, fty, id);
            if werr != squid_direct_types::Error.none { return neverVal(), werr; }
            if bf.width != 0 {
                var fval = neverVal();
                if pboxed {
                    let ioff, ioerr = itemOffset(g, f, payload_ty, pos, id);
                    if ioerr != squid_direct_types::Error.none { return neverVal(), ioerr; }
                    let loaded, lerr = readFlat(g, f, w(g, payload, 0), ioff, fty, id);
                    if lerr != squid_direct_types::Error.none { return neverVal(), lerr; }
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
    return valOf1(g, ty, carrier_loc), squid_direct_types::Error.none;
}
fn emitStoreBitFieldScalar(g: Generator&, f: const Fn&, blk: u32, offset: u32, fval: Val, id: u32) -> Error {
    if fval.len == 0 { return squid_direct_types::Error.none; }
    let bytes, berr = flatBytes(g, f, fval.ty, id);
    if berr != squid_direct_types::Error.none || bytes == 0 { return berr; }
    let kind = localType(g, f, w(g, fval, 0));
    lget(g, blk);
    lget(g, w(g, fval, 0));
    if kind == VT_f32 { op(g, OP_f32_store); uleb(g, 2); uleb(g, offset); }
    else if kind == VT_f64 { op(g, OP_f64_store); uleb(g, 2); uleb(g, offset); }
    else if kind == VT_i64 {
        if bytes == 1 { op(g, OP_i64_store8); uleb(g, 0); uleb(g, offset); }
        else if bytes == 2 { op(g, OP_i64_store16); uleb(g, 1); uleb(g, offset); }
        else if bytes == 4 { op(g, OP_i64_store32); uleb(g, 2); uleb(g, offset); }
        else { op(g, OP_i64_store); uleb(g, 2); uleb(g, offset); }
    } else {
        if bytes == 1 { op(g, OP_i32_store8); uleb(g, 0); uleb(g, offset); }
        else if bytes == 2 { op(g, OP_i32_store16); uleb(g, 1); uleb(g, offset); }
        else { op(g, OP_i32_store); uleb(g, 2); uleb(g, offset); }
    }
    return squid_direct_types::Error.none;
}
fn emitUnpackBitfieldPayload(g: Generator&, f: const Fn&, value: Val, payload_ty: Ty, id: u32) -> Val, Error {
    let cwide = g.types.packed_carrier_bytes[value.ty] == 8;
    let bslot = g.types.packed_bit_slot[value.ty];
    let pn = g.types.node(payload_ty);
    let pboxed, berr = isBoxed(g, f, payload_ty, id);
    if berr != squid_direct_types::Error.none { return neverVal(), berr; }
    if pn.tag == squid_direct_types::Tag.record {
        if pboxed {
            let pbytes, pberr = blockBytes(g, f, payload_ty, id);
            if pberr != squid_direct_types::Error.none { return neverVal(), pberr; }
            let blk = local32(g, f);
            i32Const(g, pbytes);
            opIndex(g, OP_call, g.runtime_().stack);
            lset(g, blk);
            for pos in 0..(pn.b as i64) {
                let fty = g.types.recordField(payload_ty, pos).ty;
                let bf = g.types.packed_bit_fields[(bslot.start as i64) + pos];
                let fval, eerr = emitExtractBitField(g, f, w(g, value, 0), cwide, bf, fty, id);
                if eerr != squid_direct_types::Error.none { return neverVal(), eerr; }
                let foff, foerr = fieldOffset(g, f, payload_ty, pos, id);
                if foerr != squid_direct_types::Error.none { return neverVal(), foerr; }
                let werr = emitStoreBitFieldScalar(g, f, blk, foff, fval, id);
                if werr != squid_direct_types::Error.none { return neverVal(), werr; }
            }
            return valOf1(g, payload_ty, blk), squid_direct_types::Error.none;
        }
        let s .= g.s;
        let mark = s.scratch.len;
        for pos in 0..(pn.b as i64) {
            let fty = g.types.recordField(payload_ty, pos).ty;
            let bf = g.types.packed_bit_fields[(bslot.start as i64) + pos];
            let fval, eerr = emitExtractBitField(g, f, w(g, value, 0), cwide, bf, fty, id);
            if eerr != squid_direct_types::Error.none { s.scratch.resize(mark); return neverVal(), eerr; }
            for wi in 0..(fval.len as i64) { s.scratch.push(g.s.words[fval.start + wi]); }
        }
        let start = g.s.words.len as u32;
        let count = (s.scratch.len - mark) as u32;
        for at in mark..s.scratch.len { let word = s.scratch[at]; g.s.words.push(word); }
        s.scratch.resize(mark);
        return Val { payload_ty, start, count }, squid_direct_types::Error.none;
    }
    if pn.tag == squid_direct_types::Tag.tuple {
        if pboxed {
            let pbytes, pberr = blockBytes(g, f, payload_ty, id);
            if pberr != squid_direct_types::Error.none { return neverVal(), pberr; }
            let blk = local32(g, f);
            i32Const(g, pbytes);
            opIndex(g, OP_call, g.runtime_().stack);
            lset(g, blk);
            for pos in 0..(pn.b as i64) {
                let fty = g.types.words[(pn.a as i64) + pos];
                let bf = g.types.packed_bit_fields[(bslot.start as i64) + pos];
                let fval, eerr = emitExtractBitField(g, f, w(g, value, 0), cwide, bf, fty, id);
                if eerr != squid_direct_types::Error.none { return neverVal(), eerr; }
                let ioff, ioerr = itemOffset(g, f, payload_ty, pos, id);
                if ioerr != squid_direct_types::Error.none { return neverVal(), ioerr; }
                let werr = emitStoreBitFieldScalar(g, f, blk, ioff, fval, id);
                if werr != squid_direct_types::Error.none { return neverVal(), werr; }
            }
            return valOf1(g, payload_ty, blk), squid_direct_types::Error.none;
        }
        let s .= g.s;
        let mark = s.scratch.len;
        for pos in 0..(pn.b as i64) {
            let fty = g.types.words[(pn.a as i64) + pos];
            let bf = g.types.packed_bit_fields[(bslot.start as i64) + pos];
            let fval, eerr = emitExtractBitField(g, f, w(g, value, 0), cwide, bf, fty, id);
            if eerr != squid_direct_types::Error.none { s.scratch.resize(mark); return neverVal(), eerr; }
            for wi in 0..(fval.len as i64) { s.scratch.push(g.s.words[fval.start + wi]); }
        }
        let start = g.s.words.len as u32;
        let count = (s.scratch.len - mark) as u32;
        for at in mark..s.scratch.len { let word = s.scratch[at]; g.s.words.push(word); }
        s.scratch.resize(mark);
        return Val { payload_ty, start, count }, squid_direct_types::Error.none;
    }
    let bf = g.types.packed_bit_fields[bslot.start as i64];
    return emitExtractBitField(g, f, w(g, value, 0), cwide, bf, payload_ty, id);
}
fn wrapVariant(g: Generator&, f: Fn&, ty: Ty, tag: u32, payload: Val, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let cases, error = g.types.variants(ty);
    if error != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    if payload.ty == squid_direct_types::never { return neverVal(), squid_direct_types::Error.none; }
    let is_pk, _, pk_err = g.types.packedBitfieldCarrier(ty);
    if pk_err != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_pk {
        let declared = g.types.variant_payloads[cases.payloads];
        return emitPackBitfieldPayload(g, f, ty, declared, payload, id);
    }
    let is_sn, sn_null_tag, _, _, sn_sent, _, _, sn_err = g.types.scalarNiche(ty);
    if sn_err != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_sn {
        let position, perr = variantPosition(g, f, cases, tag, id);
        if perr != squid_direct_types::Error.none { return neverVal(), perr; }
        let declared = g.types.variant_payloads[cases.payloads + position];
        let declared_words, dwerr = layoutLen(g, f, declared, id);
        if dwerr != squid_direct_types::Error.none { return neverVal(), dwerr; }
        if declared_words != payload.len {
            return neverVal(), g.fail(m, id, "constructor payload does not match its declared type");
        }
        if tag == sn_null_tag {
            return valOf1(g, ty, constLocal(g, f, sn_sent)), squid_direct_types::Error.none;
        }
        return valOf1(g, ty, w(g, payload, 0)), squid_direct_types::Error.none;
    }
    let is_fn, fn_null_tag, _, _, fn_sent, fn_word_idx, fn_err = g.types.fieldNiche(ty);
    if fn_err != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_fn {
        let position, perr = variantPosition(g, f, cases, tag, id);
        if perr != squid_direct_types::Error.none { return neverVal(), perr; }
        let declared = g.types.variant_payloads[cases.payloads + position];
        let declared_words, dwerr = layoutLen(g, f, declared, id);
        if dwerr != squid_direct_types::Error.none { return neverVal(), dwerr; }
        if declared_words != payload.len {
            return neverVal(), g.fail(m, id, "constructor payload does not match its declared type");
        }
        if tag == fn_null_tag {
            let res, ferr = fresh(g, f, ty, id);
            if ferr != squid_direct_types::Error.none { return neverVal(), ferr; }
            let slots, serr = g.types.layout(ty);
            if serr != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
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
            return res, squid_direct_types::Error.none;
        }
        return Val { ty, payload.start, payload.len }, squid_direct_types::Error.none;
    }
    let is_dn, _, _, _, _, _, dn_err = g.types.disjointNiche(ty);
    if dn_err != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_dn {
        let position, perr = variantPosition(g, f, cases, tag, id);
        if perr != squid_direct_types::Error.none { return neverVal(), perr; }
        let declared = g.types.variant_payloads[cases.payloads + position];
        let declared_words, dwerr = layoutLen(g, f, declared, id);
        if dwerr != squid_direct_types::Error.none { return neverVal(), dwerr; }
        if declared_words != payload.len {
            return neverVal(), g.fail(m, id, "constructor payload does not match its declared type");
        }
        return valOf1(g, ty, w(g, payload, 0)), squid_direct_types::Error.none;
    }
    let is_niche, null_tag, some_tag, _, nerr = g.types.nullableNiche(ty);
    if nerr != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_niche {
        let flat_here = f.pending_flat_sum_node == id && f.pending_flat_sum.active &&
            !f.pending_flat_sum.is_flat_nominal && f.pending_flat_sum.sum_ty == ty;
        if f.pending_flat_sum_node == id { f.pending_flat_sum_node = 0; }
        let position, perr = variantPosition(g, f, cases, tag, id);
        if perr != squid_direct_types::Error.none { return neverVal(), perr; }
        let declared = g.types.variant_payloads[cases.payloads + position];
        let declared_words, dwerr = layoutLen(g, f, declared, id);
        if dwerr != squid_direct_types::Error.none { return neverVal(), dwerr; }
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
                if cerr != squid_direct_types::Error.none { return neverVal(), cerr; }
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
            return valOf1(g, ty, dummy_loc), squid_direct_types::Error.none;
        }
        if tag == null_tag {
            return valOf1(g, ty, constLocal(g, f, 0)), squid_direct_types::Error.none;
        }
        let ptr, oerr = emitOutlinePayload(g, f, payload, declared, id);
        if oerr != squid_direct_types::Error.none { return neverVal(), oerr; }
        return valOf1(g, ty, ptr), squid_direct_types::Error.none;
    }
    let boxed, error = isBoxed(g, f, ty, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    if boxed {
        var memory_block: u32 = 0;
        var reused_preexisting = false;
        if f.reuse_block != 0 && f.reuse_ty == ty && consumeReuseNode(f, id) {
            memory_block = f.reuse_block;
            reused_preexisting = f.reuse_preexisting;
        } else {
            let made, error = newBlock(g, f, ty, id);
            if error != squid_direct_types::Error.none { return neverVal(), error; }
            memory_block = made;
        }
        var offset: u32 = 0;
        var is_out = false;
        var declared = payload.ty;
        if cases.len > 1 {
            let position, perr = variantPosition(g, f, cases, tag, id);
            if perr != squid_direct_types::Error.none { return neverVal(), perr; }
            declared = g.types.variant_payloads[cases.payloads + position];
            let vout, voerr = g.types.variantOutlined(ty, position);
            if voerr != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
            is_out = vout;
            let _, payload_off, serr = g.types.sumTagInfo(ty);
            if serr != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
            lget(g, memory_block);
            i32Const(g, tag);
            let tserr = emitTagStore(g, ty, 0);
            if tserr != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
            offset = payload_off;
        }
        if reused_preexisting {
            let p_holds, pherr = g.contentsHoldMemory(payload.ty);
            if pherr != squid_direct_types::Error.none { return neverVal(), pherr; }
            if is_out || p_holds {
                i32Const(g, 0);
                gset(g, g.runtime_().escape_min_slot);
            }
        }
        if is_out {
            let ptr, oerr = emitOutlinePayload(g, f, payload, declared, id);
            if oerr != squid_direct_types::Error.none { return neverVal(), oerr; }
            lget(g, memory_block);
            lget(g, ptr);
            op(g, OP_i32_store); uleb(g, 2); uleb(g, offset);
        } else {
            let written = writeFlat(g, f, memory_block, offset, payload, id);
            if written != squid_direct_types::Error.none { return neverVal(), written; }
        }
        return valOf1(g, ty, memory_block), squid_direct_types::Error.none;
    }
    let position, error = variantPosition(g, f, cases, tag, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    let declared = g.types.variant_payloads[cases.payloads + position];
    let declared_words, error = layoutLen(g, f, declared, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    if declared_words != payload.len {
        g.failOpen(m, id);
        g.put("constructor payload of type ");
        g.put(squid_direct_types::tagName(tagOf(g, payload.ty)));
        g.put(" (");
        g.putNumber(payload.len);
        g.put(" words) does not match its declared ");
        g.put(squid_direct_types::tagName(tagOf(g, declared)));
        g.put(" (");
        g.putNumber(declared_words);
        g.put(" words)");
        return neverVal(), g.failClose();
    }
    if cases.len == 1 { return Val { ty, payload.start, payload.len }, squid_direct_types::Error.none; }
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
            if cerr != squid_direct_types::Error.none { return neverVal(), cerr; }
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
        return valOf1(g, ty, dummy_loc), squid_direct_types::Error.none;
    }
    let result, error = fresh(g, f, ty, id);
    if error != squid_direct_types::Error.none { return result, error; }
    i32Const(g, tag);
    lset(g, w(g, result, 0));
    recordConstTag(f, w(g, result, 0), tag);
    let slots, error = g.types.layout(ty);
    if error != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    let is_out, oerr = g.types.variantOutlined(ty, position);
    if oerr != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_out {
        let ptr, perr = emitOutlinePayload(g, f, payload, declared, id);
        if perr != squid_direct_types::Error.none { return neverVal(), perr; }
        lget(g, ptr);
        if slots[1] == VT_i64 { op(g, OP_i64_extend_i32_u); }
        lset(g, w(g, result, 1));
        return result, squid_direct_types::Error.none;
    }
    let words, error = g.types.layout(declared);
    if error != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    let merr = materializeVal(g, f, payload);
    if merr != squid_direct_types::Error.none { return neverVal(), merr; }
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
    return result, squid_direct_types::Error.none;
}
// The payload of `value` read as constructor `tag` (no tag check).
fn unwrapVariant(g: Generator&, f: const Fn&, value: Val, tag: u32, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let cases, error = g.types.variants(value.ty);
    if error != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    let position, error = variantPosition(g, f, cases, tag, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    let payload_ty = g.types.variant_payloads[cases.payloads + position];
    let is_pk, _, pk_err = g.types.packedBitfieldCarrier(value.ty);
    if pk_err != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_pk {
        return emitUnpackBitfieldPayload(g, f, value, payload_ty, id);
    }
    let is_sn, sn_null_tag, _, _, _, _, _, sn_err = g.types.scalarNiche(value.ty);
    if sn_err != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_sn {
        if tag == sn_null_tag { return Val { payload_ty, 0, 0 }, squid_direct_types::Error.none; }
        return Val { payload_ty, value.start, value.len }, squid_direct_types::Error.none;
    }
    let is_fn, fn_null_tag, _, _, _, _, fn_err = g.types.fieldNiche(value.ty);
    if fn_err != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_fn {
        if tag == fn_null_tag { return Val { payload_ty, 0, 0 }, squid_direct_types::Error.none; }
        return Val { payload_ty, value.start, value.len }, squid_direct_types::Error.none;
    }
    let is_dn, _, _, _, _, _, dn_err = g.types.disjointNiche(value.ty);
    if dn_err != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_dn {
        return Val { payload_ty, value.start, value.len }, squid_direct_types::Error.none;
    }
    let is_niche, null_tag, _, _, nerr = g.types.nullableNiche(value.ty);
    if nerr != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_niche {
        if tag == null_tag { return Val { payload_ty, 0, 0 }, squid_direct_types::Error.none; }
        return readOutlinedPayload(g, f, w(g, value, 0), payload_ty, id);
    }
    let is_out, oerr = g.types.variantOutlined(value.ty, position);
    if oerr != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
    let boxed, error = isBoxed(g, f, value.ty, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    if boxed {
        var offset: u32 = 0;
        if cases.len > 1 {
            let _, payload_off, serr = g.types.sumTagInfo(value.ty);
            if serr != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
            offset = payload_off;
        }
        if is_out {
            let ptr = local32(g, f);
            lget(g, w(g, value, 0));
            op(g, OP_i32_load); uleb(g, 2); uleb(g, offset);
            lset(g, ptr);
            return readOutlinedPayload(g, f, ptr, payload_ty, id);
        }
        return readFlat(g, f, w(g, value, 0), offset, payload_ty, id);
    }
    if cases.len == 1 { return Val { payload_ty, value.start, value.len }, squid_direct_types::Error.none; }
    let slots, error = g.types.layout(value.ty);
    if error != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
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
    if error != squid_direct_types::Error.none { return neverVal(), g.typeFailure(m, id); }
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
    return Val { payload_ty, start, words.len as u32 }, squid_direct_types::Error.none;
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
        squid_direct_types::growFill(g.s.proj_field_vals, m.projections.len);
    }
    return g.s.proj_field_vals[(base as i64) + (proj_idx as i64)];
}
fn cacheProjectionFieldName(g: Generator&, m: const Module&, proj_idx: u32, name: u32) {
    let base = g.s.proj_field_base[(m.unit - 1) as i64];
    g.s.proj_field_vals[(base as i64) + (proj_idx as i64)] = name;
}
recursive fn projectFieldOrMethod(g: Generator&, f: Fn&, id: u32, value: Val) -> Val, BindingRef, bool, Error {
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    let projection = m.projection(n.b);
    let variants = m.projectionVariants(n.b);
    var name_symbol = projection.field;
    if variants.len == 1 && projection.nominal.decl == 0 && g.types.node(value.ty).tag == squid_direct_types::Tag.tuple {
        if variants[0].field >= g.types.tupleItems(value.ty).len { return neverVal(), BindingRef { 0, 0 }, false, g.fail(m, id, "tuple projection out of range"); }
        let field_val, error = tupleItem(g, f, value, variants[0].field, id);
        if error == squid_direct_types::Error.none {
            let ref_b = localRef(m, n.a);
            if ref_b != 0 && isUniqueBoxed(g, f, ref_b) {
                let is_cb, cberr = copiedBox(g, f, field_val.ty, id);
                if cberr == squid_direct_types::Error.none && !is_cb {
                    squid_support_intmap::put(g.s.map_pool, f.unique_boxed_safe_refs, n.a, 1);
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
                    if payload.tag != squid_check_types::Tag.record || variants[0].field >= payload.b { return neverVal(), BindingRef { 0, 0 }, false, g.fail(m, id, "constructor field projection"); }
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
        let field_val, error = sharedField(g, f, value, n.b, name, id);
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
                    if payload.tag != squid_check_types::Tag.record || variants[0].field >= payload.b { return neverVal(), BindingRef { 0, 0 }, false, g.fail(m, id, "constructor field projection"); }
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
    if g.types.node(value.ty).tag == squid_direct_types::Tag.nominal {
        let is_pk, pk_bytes, pk_err = g.types.packedBitfieldCarrier(value.ty);
        if pk_err != squid_direct_types::Error.none { return neverVal(), BindingRef { 0, 0 }, false, g.typeFailure(m, id); }
        if is_pk {
            let cases, cerr = g.types.variants(value.ty);
            if cerr != squid_direct_types::Error.none { return neverVal(), BindingRef { 0, 0 }, false, g.typeFailure(m, id); }
            let payload_ty = g.types.variant_payloads[cases.payloads];
            let pos = g.types.findField(payload_ty, name);
            if pos >= 0 {
                let fty = g.types.recordField(payload_ty, pos).ty;
                let bslot = g.types.packed_bit_slot[value.ty];
                let bf = g.types.packed_bit_fields[(bslot.start as i64) + pos];
                let fval, eerr = emitExtractBitField(g, f, w(g, value, 0), pk_bytes == 8, bf, fty, id);
                return fval, BindingRef { 0, 0 }, false, eerr;
            }
        }
        let cases, error = g.types.variants(value.ty);
        if error != squid_direct_types::Error.none { return neverVal(), BindingRef { 0, 0 }, false, g.typeFailure(m, id); }
        if cases.len == 1 {
            let unwrapped, error = unwrapVariant(g, f, value, g.types.variant_tags[cases.tags], id);
            if error != squid_direct_types::Error.none { return neverVal(), BindingRef { 0, 0 }, false, error; }
            record = unwrapped;
        } else if nominal_field && variants.len == 1 {
            let unwrapped, error = unwrapVariant(g, f, value, variants[0].tag, id);
            if error != squid_direct_types::Error.none { return neverVal(), BindingRef { 0, 0 }, false, error; }
            record = unwrapped;
        }
    }
    let position = g.types.findField(record.ty, name);
    if position >= 0 {
        let fty = g.types.recordField(record.ty, position).ty;
        let ftag = tagOf(g, fty);
        var cached_hit = false;
        var cache_ptr: u32 = 0xffffffff;
        var cache_off: u32 = 0;
        var field_val = neverVal();
        var error = squid_direct_types::Error.none;
        if record.len == 1 && (ftag == squid_direct_types::Tag.array || ftag == squid_direct_types::Tag.view) {
            let rec_boxed, rberr = isBoxed(g, f, record.ty, id);
            if rberr == squid_direct_types::Error.none && rec_boxed {
                let foff, foerr = fieldOffset(g, f, record.ty, position, id);
                if foerr == squid_direct_types::Error.none {
                    cache_ptr = w(g, record, 0);
                    cache_off = foff;
                    let cf = findCheckedFieldVal(f, cache_ptr, cache_off, fty);
                    if cf >= 0 {
                        field_val = f.checked_field_vals[cf].val;
                        cached_hit = true;
                    }
                }
            }
        }
        if !cached_hit {
            let loaded_val, lerr = recordField(g, f, record, position, id);
            field_val = loaded_val;
            error = lerr;
            if error == squid_direct_types::Error.none && cache_ptr != 0xffffffff {
                recordCheckedFieldVal(f, cache_ptr, cache_off, field_val);
            }
        }
        if error == squid_direct_types::Error.none {
            let ref_b = localRef(m, n.a);
            if ref_b != 0 && isUniqueBoxed(g, f, ref_b) {
                let is_cb, cberr = copiedBox(g, f, field_val.ty, id);
                if cberr == squid_direct_types::Error.none && !is_cb {
                    squid_support_intmap::put(g.s.map_pool, f.unique_boxed_safe_refs, n.a, 1);
                }
            }
        }
        return field_val, BindingRef { 0, 0 }, false, error;
    }
    if nominal_field { return neverVal(), BindingRef { 0, 0 }, false, g.fail(m, id, "projected field missing"); }
    if tagOf(g, value.ty) == squid_direct_types::Tag.record { return neverVal(), BindingRef { 0, 0 }, false, g.fail(m, id, "projected field missing"); }
    var target, has_target, has_identity = g.dispatchTargetForReceiver(m, m.typeOf(n.a), value.ty, projection.field, squid_check_types::Operator.none);
    if !has_identity {
        g.failOpen(m, id);
        g.put("member of a ");
        g.put(squid_direct_types::tagName(g.types.node(value.ty).tag));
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
                if lerr != squid_direct_types::Error.none { continue; }
                if !g.types.sameImplType(lowered, value.ty) {
                    continue;
                }
                for member in unit.implementation_members[impl_.members.start..impl_.members.start + impl_.members.len] {
                    if member.kind != squid_reuse_principal_interface::ImplementationMemberKind.value { continue; }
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
    return neverVal(), target, true, squid_direct_types::Error.none;
}
// Direct field projection from a boxed array element (`arr[i].f1.f2`) without
// stack-allocating and `memory.copy`ing the entire outer element block.
fn tryProjectBoxedArrayElement(g: Generator&, f: Fn&, id: u32) -> Val, bool, Error {
    let m .= g.units[f.unit - 1];
    var proj_nodes: u32[8] = [0; 8];
    var proj_len: i64 = 0;
    var cursor = id;
    while m.node(cursor).tag == squid_check_core::Tag.project && proj_len < 8 {
        proj_nodes[proj_len] = cursor;
        proj_len += 1;
        cursor = m.node(cursor).a;
    }
    if proj_len == 0 { return neverVal(), false, squid_direct_types::Error.none; }
    var arr_node: u32 = 0;
    var idx_node: u32 = 0;
    let cn = m.node(cursor);
    if cn.tag == squid_check_core::Tag.array_op && m.arrayOperation(cursor) == squid_backend_collection_ops::Op.get {
        let ch = m.children(cursor);
        if ch.len == 2 { arr_node = ch[0]; idx_node = ch[1]; }
    } else if cn.tag == squid_check_core::Tag.storage {
        let op_k, ok = squid_check_storage_ops::opFromCode(cn.c);
        if ok == squid_error::Error.none && op_k == squid_check_storage_ops::Op.read {
            let ch = m.children(cursor);
            if ch.len == 2 { arr_node = ch[0]; idx_node = ch[1]; }
        }
    }
    if arr_node == 0 { return neverVal(), false, squid_direct_types::Error.none; }
    let arr_ty, aterr = g.types.lower(m, m.typeOf(arr_node), f.env);
    if aterr != squid_direct_types::Error.none { g.dropFailure(); return neverVal(), false, squid_direct_types::Error.none; }
    let arr_tag = tagOf(g, arr_ty);
    if arr_tag != squid_direct_types::Tag.array && arr_tag != squid_direct_types::Tag.view {
        return neverVal(), false, squid_direct_types::Error.none;
    }
    let elem_ty, eerr = g.types.lower(m, m.typeOf(cursor), f.env);
    if eerr != squid_direct_types::Error.none { g.dropFailure(); return neverVal(), false, squid_direct_types::Error.none; }
    let is_cb, cberr = copiedBox(g, f, elem_ty, cursor);
    if cberr != squid_direct_types::Error.none { return neverVal(), false, squid_direct_types::Error.none; }
    if !is_cb {
        let is_bx, bxerr = isBoxed(g, f, elem_ty, cursor);
        if bxerr != squid_direct_types::Error.none || is_bx {
            return neverVal(), false, squid_direct_types::Error.none;
        }
    }
    // Verify the entire projection chain resolves purely to static inline record
    // fields at fixed byte offsets before emitting any code.
    var cur_ty = elem_ty;
    var total_offset: u32 = 0;
    var step = proj_len;
    while step > 0 {
        step -= 1;
        let pid = proj_nodes[step];
        if cur_ty != elem_ty {
            let cur_cb, cur_cberr = copiedBox(g, f, cur_ty, pid);
            if cur_cberr != squid_direct_types::Error.none { return neverVal(), false, squid_direct_types::Error.none; }
            if !cur_cb {
                let cur_bx, cur_bxerr = isBoxed(g, f, cur_ty, pid);
                if cur_bxerr != squid_direct_types::Error.none || cur_bx {
                    return neverVal(), false, squid_direct_types::Error.none;
                }
            }
        }
        let pn = m.node(pid);
        let projection = m.projection(pn.b);
        let variants = m.projectionVariants(pn.b);
        if variants.len > 1 { return neverVal(), false, squid_direct_types::Error.none; }
        if variants.len == 1 && projection.nominal.decl == 0 { return neverVal(), false, squid_direct_types::Error.none; }
        var record_ty = cur_ty;
        if tagOf(g, cur_ty) == squid_direct_types::Tag.nominal {
            let is_pk, _, pk_err = g.types.packedBitfieldCarrier(cur_ty);
            if pk_err != squid_direct_types::Error.none || is_pk { return neverVal(), false, squid_direct_types::Error.none; }
            let cases, cerr = g.types.variants(cur_ty);
            if cerr != squid_direct_types::Error.none || cases.len != 1 { return neverVal(), false, squid_direct_types::Error.none; }
            record_ty = g.types.variant_payloads[cases.payloads];
        }
        if tagOf(g, record_ty) != squid_direct_types::Tag.record { return neverVal(), false, squid_direct_types::Error.none; }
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
                    if payload.tag != squid_check_types::Tag.record || variants[0].field >= payload.b { return neverVal(), false, squid_direct_types::Error.none; }
                    name_sym = om.types.recordField(payload, variants[0].field).name;
                    found = true;
                    break;
                }
                break;
            }
            if !found { return neverVal(), false, squid_direct_types::Error.none; }
            let fn_id, fn_ok = g.types.fieldNameOf(om, name_sym, true);
            field_name = fn_id; has_name = fn_ok;
        } else {
            let fn_id, fn_ok = g.types.fieldNameOf(m, name_sym, true);
            field_name = fn_id; has_name = fn_ok;
        }
        if !has_name { return neverVal(), false, squid_direct_types::Error.none; }
        let pos = g.types.findField(record_ty, field_name);
        if pos < 0 { return neverVal(), false, squid_direct_types::Error.none; }
        let foff, ferr = fieldOffset(g, f, record_ty, pos, pid);
        if ferr != squid_direct_types::Error.none { return neverVal(), false, squid_direct_types::Error.none; }
        total_offset += foff;
        cur_ty = g.types.recordField(record_ty, pos).ty;
    }
    let container, aerr = expr(g, f, arr_node);
    if aerr != squid_direct_types::Error.none { return container, true, aerr; }
    let position, perr = expr(g, f, idx_node);
    if perr != squid_direct_types::Error.none { return position, true, perr; }
    let index, serr = scalarLocal(g, f, position, cursor);
    if serr != squid_direct_types::Error.none { return neverVal(), true, serr; }
    let addr, eaddr_err = elementAddress(g, f, container, index, cursor, m.typeOf(arr_node), true);
    if eaddr_err != squid_direct_types::Error.none { return neverVal(), true, eaddr_err; }
    var target_addr = addr;
    var load_off = total_offset;
    let res_cb, rberr = copiedBox(g, f, cur_ty, id);
    if rberr != squid_direct_types::Error.none { return neverVal(), true, rberr; }
    if res_cb && load_off != 0 {
        target_addr = local32(g, f);
        lget(g, addr);
        i32Const(g, load_off);
        op(g, OP_i32_add);
        lset(g, target_addr);
        load_off = 0;
    }
    let loaded, lerr = loadElement(g, f, target_addr, load_off, cur_ty, id);
    return loaded, true, lerr;
}
fn isSafeNonTrappingOp(op_: squid_check_core::Op) -> bool {
    match op_ {
        add, sub, mul, equal, not_equal, less, less_equal, greater, greater_equal,
        bit_and, bit_or, bit_xor, shift_left, shift_right, shift_right_signed,
        and_, or_, neg, abs, ceil, floor, trunc, sqrt, convert_u32_f32, convert_i32_f32,
        min, max, bit_not, bit_andnot, not_ => { return true; },
        _ => { return false; },
    }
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
            if !isSafeNonTrappingOp(n.op) { return false; }
            budget -= 1;
            if !isPureNonTrappingConst(g, unit, n.a, budget, depth + 1) { return false; }
            return isPureNonTrappingConst(g, unit, n.b, budget, depth + 1);
        },
        logical => {
            budget -= 1;
            if !isPureNonTrappingConst(g, unit, n.a, budget, depth + 1) { return false; }
            return isPureNonTrappingConst(g, unit, n.b, budget, depth + 1);
        },
        reference => {
            let ref = m.reference(id);
            if ref.unit == 0 || ref.unit == m.unit {
                let bk = m.binding(ref.binding).kind;
                if bk == squid_reuse_principal_interface::Kind.local || bk == squid_reuse_principal_interface::Kind.parameter {
                    return false;
                }
            }
            let target = g.resolve(m, ref);
            if target.unit == 0 || !g.hasUnit(target.unit) { return false; }
            let tm .= g.units[target.unit - 1];
            let body .= tm.body(target.binding);
            if !body || body.is_function || body.exported || body.scheme.obligations.len != 0 || body.scheme.variables.len != 0 {
                return false;
            }
            budget -= 1;
            return isPureNonTrappingConst(g, target.unit, body.root, budget, depth + 1);
        },
        _ => { return false; },
    }
}
// Direct field projection from a pure module-level `const` record/constructor
// (e.g. `catalog.meshes.salt_brick`, `materials.rock`, `shader.origin`) without
// calling the giant constant-record builder function or stack-allocating its fields.
fn tryProjectConstRecord(g: Generator&, f: Fn&, id: u32) -> Val, bool, Error {
    if f.inline_depth >= 3 { return neverVal(), false, squid_direct_types::Error.none; }
    if g.s.instances[f.instance_id].key.kind == squid_direct_emit::InstanceKind.partial {
        return neverVal(), false, squid_direct_types::Error.none;
    }
    let m .= g.units[f.unit - 1];
    var proj_nodes: u32[8] = [0; 8];
    var proj_len: i64 = 0;
    var cursor = id;
    while m.node(cursor).tag == squid_check_core::Tag.project && proj_len < 8 {
        proj_nodes[proj_len] = cursor;
        proj_len += 1;
        cursor = m.node(cursor).a;
    }
    if proj_len == 0 || m.node(cursor).tag != squid_check_core::Tag.reference {
        return neverVal(), false, squid_direct_types::Error.none;
    }
    let ref = m.reference(cursor);
    if ref.unit == 0 || ref.unit == m.unit {
        let bk = m.binding(ref.binding).kind;
        if bk == squid_reuse_principal_interface::Kind.local || bk == squid_reuse_principal_interface::Kind.parameter {
            return neverVal(), false, squid_direct_types::Error.none;
        }
    }
    let target = g.resolve(m, ref);
    if target.unit == 0 || !g.hasUnit(target.unit) {
        return neverVal(), false, squid_direct_types::Error.none;
    }
    if evidenceContext(g, f, target, cursor) != 0 {
        return neverVal(), false, squid_direct_types::Error.none;
    }
    var inlined_units: u32[16] = [0; 16];
    var inlined_bindings: u32[16] = [0; 16];
    var inlined_len: i64 = 0;
    var cur_unit = target.unit;
    var cur_node: u32 = 0;
    {
        let tm .= g.units[cur_unit - 1];
        let body .= tm.body(target.binding);
        if !body || body.is_function || body.exported || body.scheme.obligations.len != 0 || body.scheme.variables.len != 0 {
            return neverVal(), false, squid_direct_types::Error.none;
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
            if cn.tag == squid_check_core::Tag.return_ {
                cur_node = cn.a;
                continue;
            }
            if cn.tag == squid_check_core::Tag.reference {
                let cref = ctm.reference(cur_node);
                if cref.unit == 0 || cref.unit == ctm.unit {
                    let cbk = ctm.binding(cref.binding).kind;
                    if cbk == squid_reuse_principal_interface::Kind.local || cbk == squid_reuse_principal_interface::Kind.parameter {
                        return neverVal(), false, squid_direct_types::Error.none;
                    }
                }
                let next_target = g.resolve(ctm, cref);
                if next_target.unit == 0 || !g.hasUnit(next_target.unit) || inlined_len >= 16 {
                    return neverVal(), false, squid_direct_types::Error.none;
                }
                let ntm .= g.units[next_target.unit - 1];
                let nbody .= ntm.body(next_target.binding);
                if !nbody || nbody.is_function || nbody.exported || nbody.scheme.obligations.len != 0 || nbody.scheme.variables.len != 0 {
                    return neverVal(), false, squid_direct_types::Error.none;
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
        if cur_node == 0 { return neverVal(), false, squid_direct_types::Error.none; }
        let pid = proj_nodes[step];
        let pn = m.node(pid);
        let projection = m.projection(pn.b);
        let variants = m.projectionVariants(pn.b);
        if variants.len > 1 { return neverVal(), false, squid_direct_types::Error.none; }
        if variants.len == 1 && projection.nominal.decl == 0 { return neverVal(), false, squid_direct_types::Error.none; }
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
                    if payload.tag != squid_check_types::Tag.record || variants[0].field >= payload.b { return neverVal(), false, squid_direct_types::Error.none; }
                    name_sym = om.types.recordField(payload, variants[0].field).name;
                    found = true;
                    break;
                }
                break;
            }
            if !found { return neverVal(), false, squid_direct_types::Error.none; }
            want_sp = om.fieldSpelling(name_sym);
        } else {
            want_sp = m.fieldSpelling(name_sym);
        }
        if !want_sp.present { return neverVal(), false, squid_direct_types::Error.none; }
        let want_name = want_sp.value;
        let ctm .= g.units[cur_unit - 1];
        if ctm.node(cur_node).tag == squid_check_core::Tag.staging &&
            ctm.node(cur_node).c == squid_check_typed_staging::opCode(squid_check_typed_staging::Op.evaluate) {
            let res_ty, lerr = g.types.lower(m, m.typeOf(id), f.env);
            if lerr != squid_direct_types::Error.none || !g.types.concrete(res_ty, 0) {
                g.dropFailure();
                return neverVal(), false, squid_direct_types::Error.none;
            }
            let ctag = tagOf(g, res_ty);
            if !isScalarTag(ctag) {
                return neverVal(), false, squid_direct_types::Error.none;
            }
            var fnames: u32[8] = [0; 8];
            var fcount: i64 = 0;
            var s_idx = step + 1;
            while s_idx > 0 {
                s_idx -= 1;
                let fid, hok = projectFieldNameId(g, m, proj_nodes[s_idx]);
                if !hok || fcount >= 8 { return neverVal(), false, squid_direct_types::Error.none; }
                fnames[fcount] = fid;
                fcount += 1;
            }
            let low, high, sok = stagedProjectScalar(g, ctm, cur_node, fnames, fcount);
            if !sok { return neverVal(), false, squid_direct_types::Error.none; }
            for k in 0..inlined_len { g.recordInlined(inlined_units[k], inlined_bindings[k]); }
            pushConstant(g, res_ty, low, high);
            let value, perr = pop(g, f, res_ty, id);
            if perr == squid_direct_types::Error.none && ctag == squid_direct_types::Tag.u32_ {
                recordConstU32(f, w(g, value, 0), low);
            } else if perr == squid_direct_types::Error.none && ctag == squid_direct_types::Tag.u64_ {
                recordConstU64(f, w(g, value, 0), (low as u64) | ((high as u64) << 32));
            }
            return value, true, perr;
        }
        if ctm.node(cur_node).tag == squid_check_core::Tag.construct {
            let cn = ctm.node(cur_node);
            if variants.len == 1 && projection.nominal.decl != 0 {
                if ctm.constructor(cn.a).tag != variants[0].tag {
                    return neverVal(), false, squid_direct_types::Error.none;
                }
            }
            cur_node = cn.b;
            if cur_node == 0 { return neverVal(), false, squid_direct_types::Error.none; }
        }
        let rn = ctm.node(cur_node);
        if rn.tag != squid_check_core::Tag.record && rn.tag != squid_check_core::Tag.product {
            return neverVal(), false, squid_direct_types::Error.none;
        }
        let rty_node = ctm.types.node(ctm.typeOf(cur_node));
        if rty_node.tag != squid_check_types::Tag.record {
            return neverVal(), false, squid_direct_types::Error.none;
        }
        let ch = ctm.children(cur_node);
        var match_idx: i64 = -1;
        for ci in 0..ch.len {
            let dest = if rn.tag == squid_check_core::Tag.record { ctm.recordDestinations(cur_node)[ci] as i64 } else { ci };
            if dest < 0 || dest >= (rty_node.b as i64) { return neverVal(), false, squid_direct_types::Error.none; }
            let fsp = ctm.fieldSpelling(ctm.types.recordField(rty_node, dest).name);
            if fsp.present && fsp.value == want_name {
                match_idx = ci;
                break;
            }
        }
        if match_idx < 0 { return neverVal(), false, squid_direct_types::Error.none; }
        // Soundness: every skipped sibling field must be pure and non-trapping.
        for ci in 0..ch.len {
            if ci == match_idx { continue; }
            if !isPureNonTrappingConst(g, cur_unit, ch[ci], purity_budget, 0) {
                return neverVal(), false, squid_direct_types::Error.none;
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
        if cn.tag == squid_check_core::Tag.return_ {
            cur_node = cn.a;
            continue;
        }
        if cn.tag == squid_check_core::Tag.reference {
            let cref = ctm.reference(cur_node);
            if cref.unit == 0 || cref.unit == ctm.unit {
                let cbk = ctm.binding(cref.binding).kind;
                if cbk == squid_reuse_principal_interface::Kind.local || cbk == squid_reuse_principal_interface::Kind.parameter {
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
    if cur_node == 0 { return neverVal(), false, squid_direct_types::Error.none; }
    let res_ty, lerr = g.types.lower(m, m.typeOf(id), f.env);
    if lerr != squid_direct_types::Error.none || !g.types.concrete(res_ty, 0) {
        g.dropFailure();
        return neverVal(), false, squid_direct_types::Error.none;
    }
    let ln = g.units[cur_unit - 1].node(cur_node);
    if ln.tag == squid_check_core::Tag.constant {
        let ctag = tagOf(g, res_ty);
        if isScalarTag(ctag) {
            for k in 0..inlined_len { g.recordInlined(inlined_units[k], inlined_bindings[k]); }
            squid_direct_relocations::operand(cur_unit, cur_node, g.s.code.len);
            pushConstant(g, res_ty, ln.a, ln.b);
            let value, perr = pop(g, f, res_ty, id);
            if perr == squid_direct_types::Error.none && ctag == squid_direct_types::Tag.u32_ {
                recordConstU32(f, w(g, value, 0), ln.a, cur_unit, cur_node);
            } else if perr == squid_direct_types::Error.none && ctag == squid_direct_types::Tag.u64_ {
                recordConstU64(f, w(g, value, 0), (ln.a as u64) | ((ln.b as u64) << 32), cur_unit, cur_node);
            }
            return value, true, perr;
        }
    }
    let res_boxed, berr = g.types.boxed(res_ty);
    if berr != squid_direct_types::Error.none || res_boxed {
        return neverVal(), false, squid_direct_types::Error.none;
    }
    var leaf_budget: i64 = 24;
    if !isPureNonTrappingConst(g, cur_unit, cur_node, leaf_budget, 0) {
        return neverVal(), false, squid_direct_types::Error.none;
    }
    for k in 0..inlined_len { g.recordInlined(inlined_units[k], inlined_bindings[k]); }
    let saved_unit = f.unit;
    let saved_env = f.env;
    f.unit = cur_unit;
    f.env = Env {};
    f.inline_depth += 1;
    let val, verr = expr(g, f, cur_node);
    f.inline_depth -= 1;
    f.env = saved_env;
    f.unit = saved_unit;
    return val, true, verr;
}
recursive fn project(g: Generator&, f: Fn&, id: u32, elide_narrow: bool = false) -> Val, Error {
    let flat_sum_here = f.pending_flat_sum_node == id;
    f.pending_flat_sum_node = 0;
    let dest_here = f.pending_dest_node == id;
    f.pending_dest_node = 0;
    let soa_val, did_soa, soa_err = tryProjectSoaLoopField(g, f, id);
    if soa_err != squid_direct_types::Error.none { return soa_val, soa_err; }
    if did_soa { return soa_val, squid_direct_types::Error.none; }
    let const_val, did_const, const_err = tryProjectConstRecord(g, f, id);
    if const_err != squid_direct_types::Error.none { return const_val, const_err; }
    if did_const { return const_val, squid_direct_types::Error.none; }
    let direct_val, did_direct, direct_err = tryProjectBoxedArrayElement(g, f, id);
    if direct_err != squid_direct_types::Error.none { return direct_val, direct_err; }
    if did_direct { return direct_val, squid_direct_types::Error.none; }
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    if m.node(n.a).tag == squid_check_core::Tag.reference {
        let sp = m.fieldSpelling(m.projection(n.b).field);
        if sp.present && sp.value == "length" {
            let da_idx = findDirectArray(f, localRef(m, n.a));
            if da_idx >= 0 {
                return valOf1(g, squid_direct_types::u32_, f.direct_arrays[da_idx].len_local), squid_direct_types::Error.none;
            }
            let rd, is_rd = tryResolveRodata(g, f, n.a);
            if is_rd {
                let klen = constLocal(g, f, rd.count);
                recordConstU32(f, klen, rd.count);
                return valOf1(g, squid_direct_types::u32_, klen), squid_direct_types::Error.none;
            }
        }
    }
    let value, error = expr(g, f, n.a);
    if error != squid_direct_types::Error.none { return value, error; }
    let field_val, target, is_method, error = projectFieldOrMethod(g, f, id, value);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    if !is_method { return field_val, squid_direct_types::Error.none; }
    let arguments = g.saveVals([value]);
    let callee, error = calleeOf(g, f, target, arguments, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    let rest, error = restType(g, f, callee, 1, id);
    if error != squid_direct_types::Error.none { return neverVal(), error; }
    if flat_sum_here { f.pending_flat_sum_node = id; }
    if dest_here { f.pending_dest_node = id; }
    let res_v, res_err = callTarget(g, f, target, arguments, callee, rest, id, false, elide_narrow);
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
    if terr != squid_direct_types::Error.none { return neverVal(), terr; }
    lset(g, tag);
    var has_result = false;
    var result = neverVal();
    let exit = open(g, f, OP_block);
    for variant in variants {
        let next = open(g, f, OP_block);
        lget(g, tag);
        i32Const(g, variant.tag);
        op(g, OP_i32_ne);
        br(g, f, OP_br_if, next);
        let payload, error = unwrapVariant(g, f, value, variant.tag, id);
        if error != squid_direct_types::Error.none { return neverVal(), error; }
        let position = g.types.findField(payload.ty, name);
        if position < 0 { return neverVal(), g.fail(m, id, "shared field missing from a constructor"); }
        let item, error = recordField(g, f, payload, position, id);
        if error != squid_direct_types::Error.none { return neverVal(), error; }
        if !has_result {
            let made, error = fresh(g, f, item.ty, id);
            if error != squid_direct_types::Error.none { return neverVal(), error; }
            result = made;
            has_result = true;
        }
        let copied = copy(g, f, item, result, id);
        if copied != squid_direct_types::Error.none { return neverVal(), copied; }
        br(g, f, OP_br, exit);
        close(g, f);
    }
    op(g, OP_unreachable_);
    close(g, f);
    return result, squid_direct_types::Error.none;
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
    if value == 0 || m.node(value).tag != squid_check_core::Tag.primitive_function { return 0, false; }
    return value, true;
}
// The result type of a scalar operator on operands of type `operand`.
fn scalarResult(op_: squid_check_core::Op, operand: Ty) -> Ty {
    match op_ {
        equal, not_equal, less, less_equal, greater, greater_equal => { return squid_direct_types::boolean; },
        convert_u32_f32, convert_i32_f32 => { return squid_direct_types::f32_; },
        convert_f32_u32, convert_f32_i32, trailing_zeros, leading_zeros, popcnt => { return squid_direct_types::u32_; },
        _ => { return operand; },
    }
}
fn operatorOf(op_: squid_check_core::Op) -> squid_check_types::Operator, bool {
    match op_ {
        add => { return squid_check_types::Operator.add, true; },
        sub => { return squid_check_types::Operator.sub, true; },
        mul => { return squid_check_types::Operator.mul, true; },
        div => { return squid_check_types::Operator.div, true; },
        rem => { return squid_check_types::Operator.rem, true; },
        equal => { return squid_check_types::Operator.equal, true; },
        not_equal => { return squid_check_types::Operator.not_equal, true; },
        less => { return squid_check_types::Operator.less, true; },
        less_equal => { return squid_check_types::Operator.less_equal, true; },
        greater => { return squid_check_types::Operator.greater, true; },
        greater_equal => { return squid_check_types::Operator.greater_equal, true; },
        bit_and => { return squid_check_types::Operator.bit_and, true; },
        bit_or => { return squid_check_types::Operator.bit_or, true; },
        bit_xor => { return squid_check_types::Operator.bit_xor, true; },
        shift_left => { return squid_check_types::Operator.shift_left, true; },
        shift_right => { return squid_check_types::Operator.shift_right, true; },
        _ => { return squid_check_types::Operator.none, false; },
    }
}
// Whether two catalog identities name the same nominal type.
fn sameNominal(left: squid_check_types::NominalIdentity, right: squid_check_types::NominalIdentity) -> bool {
    return left.unit == right.unit && left.decl == right.decl;
}
fn requirements(tm: const Module&, binding: u32) -> bool {
    if tm.binding(binding).scheme.obligations.len != 0 { return true; }
    let body .= tm.body(binding);
    if !body { return false; }
    return body.scheme.obligations.len != 0;
}
