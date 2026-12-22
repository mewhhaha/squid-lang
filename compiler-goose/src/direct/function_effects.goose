// Effect operations, providers and handlers of the direct backend's function
// emitter (effect handler emission).
namespace squid_direct_function;
namespace core = squid_check_core;
namespace emit = squid_direct_emit;
namespace wasmty = squid_direct_types;
namespace intmap = squid_support_intmap;
import .function;

// The trampoline body: run the newest frame for this operation in the context
// it was installed in.
recursive fn operationBody(g: Generator&, f: Fn&, instance_id: u32, argument: Val) -> Val, Error {
    let key = g.s.instances[instance_id].key;
    let effect_context = g.runtime_().effect_context;
    let frame = local32(g, f);
    opIndex(g, OP_global_get, effect_context);
    opIndex(g, OP_local_set, frame);
    let found = open(g, f, OP_block);
    let search = open(g, f, OP_loop);
    // An unhandled operation: the checker rejects these in exports.
    opIndex(g, OP_local_get, frame);
    op(g, OP_i32_eqz);
    op(g, OP_if_);
    op(g, 0x40);
    op(g, OP_unreachable_);
    op(g, OP_end);
    opIndex(g, OP_local_get, frame);
    memoryOp(g, OP_i32_load, 0);
    i32Const(g, key.id);
    op(g, OP_i32_eq);
    br(g, f, OP_br_if, found);
    opIndex(g, OP_local_get, frame);
    memoryOp(g, OP_i32_load, 12);
    opIndex(g, OP_local_set, frame);
    br(g, f, OP_br, search);
    close(g, f);
    close(g, f);
    let saved = local32(g, f);
    opIndex(g, OP_global_get, effect_context);
    opIndex(g, OP_local_set, saved);
    opIndex(g, OP_local_get, frame);
    memoryOp(g, OP_i32_load, 12);
    opIndex(g, OP_global_set, effect_context);
    let slot = local32(g, f);
    let env = local32(g, f);
    opIndex(g, OP_local_get, frame);
    memoryOp(g, OP_i32_load, 4);
    opIndex(g, OP_local_set, slot);
    opIndex(g, OP_local_get, frame);
    memoryOp(g, OP_i32_load, 8);
    opIndex(g, OP_local_set, env);
    let signature = key.ty;
    let result, error = applyClosure(g, f, valOf2(g, signature, slot, env), argument, 0);
    if error != Error.none { return result, error; }
    opIndex(g, OP_local_get, saved);
    opIndex(g, OP_global_set, effect_context);
    return result, Error.none;
}
// A literal arm may capture a mutable cell. Its adapter is still fixed
// even when general closure specialization cannot propagate its captures.
recursive fn providerImplementation(g: Generator&, f: Fn&, id: u32, target: u32&) -> Val, Error {
    let m .= g.units[f.unit - 1];
    if m.node(id).tag != squid_check_core::Tag.closure { return expr(g, f, id); }
    let value, error = closureNode(g, f, id, target);
    if error == Error.none { refine(g, f, m.typeOf(id), value.ty); }
    return value, error;
}

// `@effect.provider Operation implementation`: the implementation closure.
recursive fn effectProvider(g: Generator&, f: Fn&, id: u32, target: u32&) -> Val, Error {
    let n = g.units[f.unit - 1].node(id);
    let ty, error = typeOf(g, f, id);
    if error != Error.none { return neverVal(), error; }
    let implementation, error = providerImplementation(g, f, n.b, target);
    if error != Error.none { return implementation, error; }
    if implementation.ty == wasmty::never { return implementation, Error.none; }
    let merr = materializeVal(g, f, implementation);
    if merr != Error.none { return neverVal(), merr; }
    return Val { ty, implementation.start, implementation.len }, Error.none;
}
// `@effect.state Read Write initial`: the initial state.
recursive fn stateProvider(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let n = g.units[f.unit - 1].node(id);
    let ty, error = typeOf(g, f, id);
    if error != Error.none { return neverVal(), error; }
    let initial, error = expr(g, f, n.c);
    if error != Error.none { return initial, error; }
    if initial.ty == wasmty::never { return initial, Error.none; }
    let merr = materializeVal(g, f, initial);
    if merr != Error.none { return neverVal(), merr; }
    return Val { ty, initial.start, initial.len }, Error.none;
}

// Use the actual target chosen by lexical dispatch or lambda specialization.
// The Wasm signature erases effects. In particular an operation's signature
// is not evidence about the closure installed for it.
fn nonAbortingClosure(g: const Generator&, instance: u32) -> bool {
    let key = g.s.instances[instance].key;
    match key.kind {
        state_get, state_set => { return true; },
        lambda => {
            let m .= g.units[key.unit - 1];
            return coreCallTypeIsPure(m, m.typeOf(key.id), 1);
        },
        _ => { return false; },
    }
}

// A closed row can also be safe when every operation resolves to a
// non-aborting implementation at this call site. Match the nearest frame
// exactly as lexicalOperation does. Do not equate different instantiations
// by declaration alone or use an outer frame past a dynamic shadow.
fn nonAbortingCall(g: const Generator&, f: const Fn&, m: const Module&, body: const squid_check_core::Body&) -> bool {
    let parameters = m.bodyParameters(body);
    var ty = body.scheme.root;
    if coreCallTypeIsPure(m, ty, parameters.len) { return true; }
    if f.lexical_len == 0 || f.lexical_len > 16 { return false; }
    for _ in parameters {
        if ty == 0 || (ty as i64) >= m.types.nodes.len { return false; }
        let arrow, err = m.types.withoutForall(ty);
        if err != squid_error::Error.none { return false; }
        let n = m.types.node(arrow);
        if n.tag != squid_check_types::Tag.function { return false; }
        ty = n.b;
        if n.c == 0 { continue; }
        if (n.c as i64) >= m.types.effects.rows.len { return false; }
        let row = m.types.row(n.c);
        match row.tail {
            closed => {},
            _ => { return false; },
        }
        for label in m.types.rowLabels(n.c) {
            let op = m.types.operation(label);
            if op.arguments.len != 0 || op.instance.unit != 0 || op.instance.decl != 0 { return false; }
            var at = f.lexical_len;
            var target: u32 = 0;
            while at > 0 {
                at -= 1;
                let frame = f.lexical[at];
                if g.types.nominalIdentity(frame.operation) != op.identity { continue; }
                if g.types.nominalArguments(frame.operation).len != 0 { return false; }
                target = frame.instance;
                break;
            }
            if target == 0 || !nonAbortingClosure(g, target) { return false; }
        }
    }
    return true;
}

// The receiver already owns the typed error. Only a pending bit travels
// across calls. Leave through the current scope so cells are written back
// and the old effect context is restored before cleanup or recovery.
fn abortTarget(g: const Generator&, f: const Fn&) -> u32 {
    var depth = f.abort_depth;
    if depth == 0 {
        var i = g.s.labels.len;
        while i > f.physical_labels_base {
            i -= 1;
            let label = g.s.labels[i];
            if label.kind == emit::LabelKind.function { depth = label.depth; break; }
        }
    }
    return depth;
}

fn abortExit(g: Generator&, f: Fn&, conditional: bool) {
    let depth = abortTarget(g, f);
    if depth == 0 {
        if !conditional { op(g, OP_unreachable_); }
        return;
    }
    if conditional {
        gget(g, g.s.rt.abort_pending);
        br(g, f, OP_br_if, depth);
    } else {
        br(g, f, OP_br, depth);
    }
}

recursive fn protectedBlock(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let children = m.children(id);
    let cleanup = m.node(id).c == squid_check_core::ensure_block;
    let saved = f.abort_depth;
    let before = f.abort_sources;
    f.abort_depth = open(g, f, OP_block);
    f.tco_inhibit += 1;
    let value, err = stmt(g, f, children[0]);
    f.tco_inhibit -= 1;
    f.abort_depth = saved;
    close(g, f);
    if err != Error.none { return value, err; }

    let pending = g.s.rt.abort_pending;
    let can_abort = f.abort_sources != before;
    var signal: u32 = 0;
    if can_abort {
        if cleanup {
            signal = local32(g, f);
            gget(g, pending);
            lset(g, signal);
        } else {
            // The catch body is outside this capture. A rethrow will
            // register a fresh source in the surrounding scope.
            f.abort_sources = before;
        }
        i32Const(g, 0);
        gset(g, pending);
    }
    if cleanup {
        let ignored, cerr = stmt(g, f, children[1]);
        if cerr != Error.none { return ignored, cerr; }
        if can_abort {
            lget(g, signal);
            gset(g, pending);
            abortExit(g, f, true);
        }
    }
    return value, Error.none;
}

fn pushHandleCells(g: Generator&, f: Fn&, saved: u32, depth: u32, cells_start: u32, cells_len: u32) {
    let at = f.handles_base + f.handles_len;
    if at < g.s.handles.len { g.s.handles[at] = emit::Handle { saved, depth, cells_start, cells_len }; }
    else { g.s.handles.push(emit::Handle { saved, depth, cells_start, cells_len }); }
    f.handles_len += 1;
}
fn pushHandle(g: Generator&, f: Fn&, saved: u32, depth: u32) {
    pushHandleCells(g, f, saved, depth, 0, 0);
}
// A literal installation only copies already-bound values into cells,
// environments and frames. Dynamic providers and polymorphic captures
// may run arbitrary code, so leave those allocations alone.
fn literalSetup(g: const Generator&, f: const Fn&, id: u32) -> bool {
    let m .= g.units[f.unit - 1];
    if g.s.has_use_batch && g.s.sys_wire_unit != 0 { return false; }
    for child in m.children(id) {
        let n = m.node(child);
        if n.tag == squid_check_core::Tag.bind { continue; }
        if n.tag != squid_check_core::Tag.effect_provider || m.node(n.b).tag != squid_check_core::Tag.closure { return false; }
        for binding in m.closureCaptures(n.b) {
            let _, bound = bindGet(g, f, binding);
            if !bound { return false; }
        }
    }
    return true;
}

// The generated abort receiver wraps the user's installation in plain
// blocks. Only share its reservation if nothing else has executed, in
// particular no branches, loops, region marks or calls.
fn adjacentSetup(g: const Generator&, start: i64) -> bool {
    if start == 0 || start > g.s.code.len { return false; }
    var at = start;
    while at < g.s.code.len {
        if at + 2 > g.s.code.len || g.s.code[at] != OP_block || g.s.code[at + 1] != 0x40 { return false; }
        at += 2;
    }
    return true;
}

// Grow the first stack request as the actual layouts become known. A
// fixed two-byte signed LEB keeps all recorded code positions stable.
// 8176 is the largest multiple of 16 that fits a positive 14-bit integer.
fn handlerAddress(g: Generator&, f: Fn&, bytes: u32) -> u32 {
    let address = local32(g, f);
    let offset = f.handler_storage.bytes;
    if offset == 0 {
        f.handler_storage.base = address;
        op(g, OP_i32_const);
        f.handler_storage.size_at = g.s.code.len;
        g.s.code.push(0x80);
        g.s.code.push(0);
        callf(g, g.runtime_().stack);
    } else {
        lget(g, f.handler_storage.base);
        i32Const(g, offset);
        op(g, OP_i32_add);
    }
    lset(g, address);
    let size = offset + ((bytes + 15) & 0xfffffff0);
    f.handler_storage.bytes = size;
    let at = f.handler_storage.size_at;
    g.s.code[at] = ((size & 127) | 128) as u8;
    g.s.code[at + 1] = (size >> 7) as u8;
    return address;
}

// `with Effect = { ... }: suite`: allocates stack cells for linearly shadowed
// outer locals, pushes provider frames, runs `suite`, and reads final cell
// values into the post-`with` bindings.
recursive fn withHandleNode(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let mark = f.lexical_len;
    if !adjacentSetup(g, f.handler_storage.body_at) { f.handler_storage = HandlerStorage {}; }
    f.handler_storage.active = literalSetup(g, f, id);
    let value, error = withHandleNodeBody(g, f, id);
    f.handler_storage = HandlerStorage {};
    f.lexical_len = mark;
    return value, error;
}

recursive fn withHandleNodeBody(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let n = g.units[f.unit - 1].node(id);
    let effect_context = g.runtime_().effect_context;
    let saved = local32(g, f);
    opIndex(g, OP_global_get, effect_context);
    opIndex(g, OP_local_set, saved);
    var outer_bs: u32[16] = [0; 16];
    var after_bs: u32[16] = [0; 16];
    var cell_locals: u32[16] = [0; 16];
    var cell_tys: Ty[16] = [0; 16];
    var prev_vals: Val[16] = [Val {}; 16];
    var prev_cells: Ty[16] = [0; 16];
    var cell_count: i64 = 0;
    let extra_start = n.b as i64;
    let extra_end = (n.b + n.c) as i64;
    for ei in extra_start..extra_end {
        let child = g.units[f.unit - 1].extra[ei];
        let cn = g.units[f.unit - 1].node(child);
        if cn.tag == squid_check_core::Tag.bind && cn.c == 1 && g.units[f.unit - 1].node(cn.b).tag == squid_check_core::Tag.reference {
            if cell_count >= 16 { return neverVal(), g.fail(g.units[f.unit - 1], child, "too many shadowed locals in one with handler"); }
            let outer_b = g.units[f.unit - 1].reference(cn.b).binding;
            let raw_prev, raw_ok = bindGet(g, f, outer_b);
            if !raw_ok { return neverVal(), g.fail(g.units[f.unit - 1], child, "with handler shadowed unbound local"); }
            let prev_cell_ty, had_cell = withCellType(g, f, outer_b);
            let outer_val, ok, rerr = readBindingVal(g, f, outer_b, child);
            if rerr != Error.none { return neverVal(), rerr; }
            if !ok { return neverVal(), g.fail(g.units[f.unit - 1], child, "with handler shadowed unbound local"); }
            let noted = noteStore(g, f, outer_val);
            if noted != Error.none { return neverVal(), noted; }
            let bytes, berr = g.types.flatBytes(outer_val.ty);
            if berr != Error.none { return neverVal(), berr; }
            let cell = allocate(g, f, bytes);
            if bytes != 0 {
                let werr = writeFlat(g, f, cell, 0, outer_val, child);
                if werr != Error.none { return neverVal(), werr; }
            }
            let cell_ty, cty_err = g.types.cell(outer_val.ty);
            if cty_err != Error.none { return neverVal(), cty_err; }
            outer_bs[cell_count] = outer_b;
            after_bs[cell_count] = cn.a;
            cell_locals[cell_count] = cell;
            cell_tys[cell_count] = outer_val.ty;
            prev_vals[cell_count] = raw_prev;
            if had_cell { prev_cells[cell_count] = prev_cell_ty; } else { prev_cells[cell_count] = 0; }
            cell_count += 1;
            bindPut(g, f, outer_b, valOf1(g, cell_ty, cell));
            intmap::put(g.s.map_pool, f.with_cells, outer_b, outer_val.ty);
        }
    }
    var prev_frame = saved;
    for ei in extra_start..extra_end {
        let child = g.units[f.unit - 1].extra[ei];
        let cn = g.units[f.unit - 1].node(child);
        if cn.tag == squid_check_core::Tag.effect_provider {
            var target: u32 = 0;
            let prov, perr = effectProvider(g, f, child, target);
            if perr != Error.none {
                for ci in 0..cell_count {
                    bindPut(g, f, outer_bs[ci], prev_vals[ci]);
                    intmap::put(g.s.map_pool, f.with_cells, outer_bs[ci], prev_cells[ci]);
                }
                return prov, perr;
            }
            if prov.ty == wasmty::never {
                for ci in 0..cell_count {
                    bindPut(g, f, outer_bs[ci], prev_vals[ci]);
                    intmap::put(g.s.map_pool, f.with_cells, outer_bs[ci], prev_cells[ci]);
                }
                return prov, Error.none;
            }
            let shape = g.types.node(prov.ty);
            if shape.tag != wasmty::Tag.provider {
                for ci in 0..cell_count {
                    bindPut(g, f, outer_bs[ci], prev_vals[ci]);
                    intmap::put(g.s.map_pool, f.with_cells, outer_bs[ci], prev_cells[ci]);
                }
                return neverVal(), g.fail(g.units[f.unit - 1], child, "with handler provider has non-provider type");
            }
            let pmerr = materializeVal(g, f, prov);
            if pmerr != Error.none {
                for ci in 0..cell_count {
                    bindPut(g, f, outer_bs[ci], prev_vals[ci]);
                    intmap::put(g.s.map_pool, f.with_cells, outer_bs[ci], prev_cells[ci]);
                }
                return neverVal(), pmerr;
            }
            var enc_slot: u32 = 0;
            var dec_slot: u32 = 0;
            if cell_count == 0 && g.s.has_use_batch && g.s.sys_wire_unit != 0 {
                let es, ds, serr = tryEmitSysHandlerSplit(g, f, cn.b, prov, shape.a);
                if serr != Error.none { return neverVal(), serr; }
                enc_slot = es;
                dec_slot = ds;
            }
            prev_frame = pushFrameWithBatch(g, f, shape.a, w(g, prov, 0), w(g, prov, 1), prev_frame, enc_slot, dec_slot, target);
        }
    }
    for ci in 0..cell_count {
        bindPut(g, f, outer_bs[ci], prev_vals[ci]);
        intmap::put(g.s.map_pool, f.with_cells, outer_bs[ci], prev_cells[ci]);
    }
    let cells_mark = g.s.handle_cells_len;
    for ci in 0..cell_count {
        let entry = emit::HandleCell { cell: cell_locals[ci], outer: prev_vals[ci], ty: cell_tys[ci], outer_is_cell: prev_cells[ci] != 0 };
        if g.s.handle_cells_len < g.s.handle_cells.len { g.s.handle_cells[g.s.handle_cells_len] = entry; }
        else { g.s.handle_cells.push(entry); }
        g.s.handle_cells_len += 1;
    }
    pushHandleCells(g, f, saved, f.depth, cells_mark as u32, cell_count as u32);
    let saved_depth=f.abort_depth;
    if g.s.rt.abort_pending!=0 {f.abort_depth=open(g,f,OP_block);}
    if f.handler_storage.active && f.handler_storage.bytes != 0 {
        f.handler_storage.active = false;
        f.handler_storage.body_at = g.s.code.len;
    } else {
        f.handler_storage = HandlerStorage {};
    }
    var inner, error = stmt(g, f, n.a);
    if g.s.rt.abort_pending!=0 {
        close(g,f);
        f.abort_depth=saved_depth;
        // A body that always aborts has no success value. The receiver
        // still needs its writeback. Its failure path skips these locals.
        if error==Error.none && inner.ty==wasmty::never {
            let ty,terr=typeOf(g,f,id);
            if terr!=Error.none {return inner,terr;}
            let unused,uerr=fresh(g,f,ty,id);
            if uerr!=Error.none {return inner,uerr;}
            inner=unused;
        }
    } else if inner.ty==wasmty::never && error==Error.none {
        error=Error.diverged;
    }
    if error != Error.none {
        f.handles_len -= 1;
        g.s.handle_cells_len = cells_mark;
        return inner, error;
    }
    f.handles_len -= 1;
    g.s.handle_cells_len = cells_mark;
    if inner.ty == wasmty::never { return inner, Error.none; }
    opIndex(g, OP_local_get, saved);
    opIndex(g, OP_global_set, effect_context);
    for ci in 0..cell_count {
        let final, ferr = readFlat(g, f, cell_locals[ci], 0, cell_tys[ci], id);
        if ferr != Error.none { return neverVal(), ferr; }
        if prev_cells[ci] != 0 {
            let werr = writeWithCell(g, f, w(g, prev_vals[ci], 0), prev_cells[ci], final, id);
            if werr != Error.none { return neverVal(), werr; }
            bindPut(g, f, after_bs[ci], prev_vals[ci]);
            intmap::put(g.s.map_pool, f.with_cells, after_bs[ci], prev_cells[ci]);
        } else {
            bindPut(g, f, after_bs[ci], final);
        }
    }
    return inner, Error.none;
}
// `do provider: inner`: installs the provider's frames around `inner`. A
// state provider's block yields (final state, inner result).
recursive fn handleNode(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let mark = f.lexical_len;
    let value, error = handleNodeBody(g, f, id);
    f.lexical_len = mark;
    return value, error;
}

recursive fn handleNodeBody(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    let provider, error = expr(g, f, n.a);
    if error != Error.none { return provider, error; }
    if provider.ty == wasmty::never { return provider, Error.none; }
    let effect_context = g.runtime_().effect_context;
    let saved = local32(g, f);
    opIndex(g, OP_global_get, effect_context);
    opIndex(g, OP_local_set, saved);
    let shape = g.types.node(provider.ty);
    var has_cell = false;
    var cell: u32 = 0;
    var state: Ty = wasmty::unit;
    match shape.tag {
        provider => {
            let pmerr = materializeVal(g, f, provider);
            if pmerr != Error.none { return neverVal(), pmerr; }
            pushFrame(g, f, shape.a, w(g, provider, 0), w(g, provider, 1), saved);
        },
        state_provider => {
            let get_operation = g.types.words[shape.a];
            let set_operation = g.types.words[shape.a + 1];
            state = g.types.words[shape.a + 2];
            let bytes, error = g.types.flatBytes(state);
            if error != Error.none { return neverVal(), error; }
            let address = allocate(g, f, bytes);
            let written = writeFlat(g, f, address, 0, Val { state, provider.start, provider.len }, id);
            if written != Error.none { return neverVal(), written; }
            has_cell = true;
            cell = address;
            let get, get_target, error = stateAccessor(g, f, emit::InstanceKind.state_get, state, id);
            if error != Error.none { return neverVal(), error; }
            let set, set_target, error = stateAccessor(g, f, emit::InstanceKind.state_set, state, id);
            if error != Error.none { return neverVal(), error; }
            let frame = local32(g, f);
            pushFrame(g, f, get_operation, get, address, saved, get_target);
            opIndex(g, OP_global_get, effect_context);
            opIndex(g, OP_local_set, frame);
            pushFrame(g, f, set_operation, set, address, frame, set_target);
        },
        _ => {
            g.failOpen(m, id);
            g.put("handling a value of type ");
            g.put(wasmty::tagName(shape.tag));
            return neverVal(), g.failClose();
        },
    }
    pushHandle(g, f, saved, f.depth);
    let inner, error = expr(g, f, n.b);
    // Pop only after a successful operand.
    if error != Error.none { return inner, error; }
    f.handles_len -= 1;
    if inner.ty == wasmty::never { return inner, Error.none; }
    opIndex(g, OP_local_get, saved);
    opIndex(g, OP_global_set, effect_context);
    if !has_cell { return inner, Error.none; }
    let final, error = readFlat(g, f, cell, 0, state, id);
    if error != Error.none { return neverVal(), error; }
    let start = g.s.words.len as u32;
    for at in 0..(final.len as i64) { let word = g.s.words[final.start + at]; g.s.words.push(word); }
    for at in 0..(inner.len as i64) { let word = g.s.words[inner.start + at]; g.s.words.push(word); }
    let ty, error = g.types.tuple([state, inner.ty]);
    if error != Error.none { return neverVal(), error; }
    refine(g, f, m.typeOf(id), ty);
    return Val { ty, start, final.len + inner.len }, Error.none;
}
// A 4-byte-aligned load or store at constant `offset`.
fn memoryOp(g: Generator&, code: u8, offset: u32) {
    op(g, code);
    uleb(g, 2);
    uleb(g, offset);
}
// Find the outermost frame named in the effect rows. An open row
// alone says nothing about which operations the callee uses.
// Match the declaration here, then check all type arguments at the use site.
fn firstHandler(g: const Generator&, f: const Fn&, m: const Module&, body: const squid_check_core::Body&) -> i64 {
    var ty = m.binding(body.binding).ty;
    var start = f.lexical_len;
    for _ in m.bodyParameters(body) {
        let arrow, err = m.types.withoutForall(ty);
        if err != squid_error::Error.none { return f.lexical_len; }
        let n = m.types.node(arrow);
        if n.tag != squid_check_types::Tag.function { return f.lexical_len; }
        for label in m.types.rowLabels(n.c) {
            let identity = m.types.operation(label).identity;
            for i in 0..start {
                if g.types.nominalIdentity(f.lexical[i].operation) == identity {
                    start = i;
                    break;
                }
            }
        }
        ty = n.b;
    }
    return start;
}
// Keep intervening frames so their addresses can be recovered from the head.
fn specializeHandlers(g: const Generator&, f: const Fn&, m: const Module&, body: const squid_check_core::Body&, spec: emit::CallSpec&) {
    let start = firstHandler(g, f, m, body);
    if start == f.lexical_len { return; }
    // A first-class use may also require the shared body. Bound the cost
    // of emitting a second copy, especially for large orchestration code.
    var nodes: i64 = 0;
    countAstNodesBounded(m, body.root, nodes, 257);
    if nodes > 256 { return; }
    spec.handlers_len = (f.lexical_len - start) as u8;
    spec.depth = f.call_spec_depth + 1;
    for i in start..f.lexical_len {
        let frame = f.lexical[i];
        spec.handlers[i - start] = emit::HandlerTarget { frame.operation, frame.instance };
    }
}

// A closed handler returning a constant, argument or projected field
// needs no environment or outer effect context.
fn simpleHandler(g: Generator&, target: u32) -> bool {
    if target == 0 { return false; }
    let key = g.s.instances[target].key;
    if key.kind != emit::InstanceKind.lambda || g.s.instances[target].captures.len != 0 { return false; }
    let arrow = g.types.node(key.ty);
    if arrow.tag != wasmty::Tag.function || !isScalarTag(g.types.node(arrow.b).tag) { return false; }
    let holds, err = g.holdsMemory(arrow.a);
    if err != Error.none || holds { return false; }
    let m .= g.units[key.unit - 1];
    let arm = m.closure(key.id);
    var root = forwardingRoot(m, arm.body);
    if m.node(root).tag == squid_check_core::Tag.constant { return true; }
    while m.node(root).tag == squid_check_core::Tag.project {
        let field = m.node(root);
        // An unresolved projection could invoke a method.
        if m.projectionVariants(field.b).len == 0 { return false; }
        root = field.a;
    }
    return arm.parameter.binding != 0 && localRef(m, root) == arm.parameter.binding;
}

// Keep duplication bounded and exclude closures, new frames, loops and
// forwarding. Only the signal immediately before an abort transfer can
// invoke the installing context. Its argument must also be scalar.
recursive fn smallHandlerBody(m: const Module&, id: u32, budget: i64&, promote: bool&) -> bool {
    if id == 0 { return true; }
    if budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        constant, reference => { return isScalarCoreType(m, n.ty); },
        panic => { return n.c == core::abort_transfer; },
        scalar, logical => { return smallHandlerBody(m, n.a, budget, promote) && smallHandlerBody(m, n.b, budget, promote); },
        bind => { return m.binding(n.a).scheme.variables.len == 0 && smallHandlerBody(m, n.b, budget, promote); },
        return_ => { return smallHandlerBody(m, n.a, budget, promote); },
        if_value, if_stmt => {
            return smallHandlerBody(m, n.a, budget, promote) && smallHandlerBody(m, n.b, budget, promote) && smallHandlerBody(m, n.c, budget, promote);
        },
        block_, suite => {
            if n.c != 0 { return false; }
            let children = m.children(id);
            for child, i in children {
                if m.node(child).tag == core::Tag.call && i + 1 < children.len {
                    let next = m.node(children[i + 1]);
                    if next.tag != core::Tag.return_ || next.a == 0 { return false; }
                    let stop = m.node(next.a);
                    if stop.tag != core::Tag.panic || stop.c != core::abort_transfer { return false; }
                    let args = m.call(child).arguments;
                    // Flush before the signal. A complex payload could still
                    // change the cell during argument evaluation.
                    if args.len != 1 { return false; }
                    let payload = m.node(args[0]);
                    if payload.tag != core::Tag.constant && payload.tag != core::Tag.reference { promote = false; }
                    budget -= 1;
                    if !smallHandlerBody(m, args[0], budget, promote) { return false; }
                } else if !smallHandlerBody(m, child, budget, promote) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}

fn enterOperation(g: Generator&, f: Fn&, frame: u32) -> u32 {
    let ctx = g.runtime_().effect_context;
    let saved = local32(g, f);
    gget(g, ctx); lset(g, saved);
    lget(g, frame); loadI32(g, 12); gset(g, ctx);
    return saved;
}

// One unconditional operation and a trivial argument leave no opportunity
// for an alias to observe the cell between iterations. A fork needs the
// undo log for individual writes. More complex loops keep per-call loads.
fn loopOperation(g: const Generator&, f: const Fn&, m: const Module&, body: u32) -> u32 {
    if f.lexical_len == 0 || f.lexical_len > 16 || g.s.rt_has_fork { return 0; }
    var site = body;
    while site != 0 {
        let wrapper = m.node(site);
        if wrapper.tag != core::Tag.suite && wrapper.tag != core::Tag.block_ { break; }
        if wrapper.b != 1 || wrapper.c != 0 { return 0; }
        site = m.children(site)[0];
    }
    if site == 0 { return 0; }
    let n = m.node(site);
    if n.tag != core::Tag.apply || m.node(n.a).tag != core::Tag.operation_value { return 0; }
    if m.node(n.b).tag == core::Tag.constant { return site; }
    let binding = localRef(m, n.b);
    if binding == 0 { return 0; }
    let _, cell = withCellType(g, f, binding);
    if cell { return 0; }
    return site;
}

// Narrow cells rely on the truncation and extension of a memory round trip.
fn isWideLoopCell(tag: wasmty::Tag) -> bool {
    match tag {
        u32_, i32_, u64_, i64_, f32_, f64_ => { return true; },
        _ => { return false; },
    }
}

fn flushLoopCell(g: Generator&, f: const Fn&, cell: LoopCell) {
    if cell.address != 0xffffffff { storeAt(g, f, cell.address, 0, cell.value); }
}

// Look for a runtime loop in this emitted function. The ownership
// loop_depth also counts compile-time iterations and resets in inlined
// helpers. A loop in a separately emitted caller does not qualify.
fn inHandlerLoop(g: const Generator&, f: const Fn&) -> bool {
    for i in f.physical_labels_base..g.s.labels.len {
        if g.s.labels[i].kind == emit::LabelKind.loop_ { return true; }
    }
    return false;
}

recursive fn inlineHandler(g: Generator&, f: Fn&, known: LexicalFrame, signature: Ty, argument: Val, id: u32, abort_checked: bool&) -> Val, bool, Error {
    let target = known.instance;
    let inst .= g.s.instances[target];
    let key = inst.key;
    if key.ty != signature { return neverVal(), false, Error.none; }
    var closure = KnownClosure {
        kind: 2, unit: key.unit, id: key.id, instance_id: target,
        full_ty: signature, lambda_env: inst.env,
        depth: f.depth, evidence_context: key.evidence_context,
    };
    var frame: u32 = 0xffffffff;
    if !simpleHandler(g, target) {
        if update_wb_depth != 0 || !directCellEnvironment(g, target) || !inHandlerLoop(g, f) {
            return neverVal(), false, Error.none;
        }
        let arrow = g.types.node(signature);
        let cell = g.s.tys[inst.captures.start];
        if arrow.tag != wasmty::Tag.function || argument.ty != arrow.a ||
            !isScalarTag(tagOf(g, g.types.node(cell).a)) ||
            (arrow.a != wasmty::unit && !isScalarTag(tagOf(g, arrow.a))) ||
            (arrow.b != wasmty::unit && !isScalarTag(tagOf(g, arrow.b))) {
            return neverVal(), false, Error.none;
        }
        let bindings = g.units[key.unit - 1].closureCaptures(key.id);
        if bindings.len != 1 { return neverVal(), false, Error.none; }
        closure.cap_count = 1;
        closure.cap_bindings[0] = bindings[0];
        closure.cap_tys[0] = cell;
        frame = known.address;
    }
    let args = g.saveVals([argument]);
    let chain: u32[8] = [0; 8];
    if frame == 0xffffffff {
        return tryInlineKnownLambda(g, f, closure, args, chain, 0, id, false);
    }
    // A scalar operation has no intervening handler or cleanup scope.
    // Branch to the caller's abort target before entering its inline
    // function label. The signal call restores the context first.
    let saved = f.abort_depth;
    let depth = abortTarget(g, f);
    if depth == 0 { return neverVal(), false, Error.none; }
    f.abort_depth = depth;
    let value, used, err = tryInlineKnownLambda(g, f, closure, args, chain, 0, id, false, frame);
    f.abort_depth = saved;
    abort_checked = used;
    return value, used, err;
}

// Only calls syntactically applying an operation may use this evidence.
// First-class operation values keep their invocation-time lookup.
recursive fn lexicalOperation(g: Generator&, f: Fn&, head: u32, arg: u32, id: u32, abort_checked: bool&) -> Val, bool, Error {
    if f.lexical_len == 0 || f.lexical_len > 16 {
        reportDecision(g, f, id, "handler", "declined", if f.lexical_len > 16 { "budget" } else { "dynamic-context" });
        return neverVal(), false, Error.none;
    }
    let m .= g.units[f.unit - 1];
    let info = m.operationValue(head);
    let operation, err = operationType(g, f, info.identity, m.operationValueArguments(head), head);
    if err != Error.none { return neverVal(), true, err; }
    var at = f.lexical_len;
    while at > 0 {
        at -= 1;
        let known = f.lexical[at];
        if known.operation != operation { continue; }
        let signature, serr = lower(g, f, info.signature, head);
        if serr != Error.none { return neverVal(), true, serr; }
        let argument, aerr = expr(g, f, arg);
        if aerr != Error.none || argument.ty == wasmty::never { return argument, true, aerr; }
        let noted = noteStore(g, f, argument);
        if noted != Error.none { return neverVal(), true, noted; }
        if known.instance != 0 {
            reportDecision(g, f, id, "handler", "known", "lexical-target");
            g.recordDep(known.instance);
            let result, used, error = inlineHandler(g, f, known, signature, argument, id, abort_checked);
            if used || error != Error.none { return result, true, error; }
        }
        // As in the trampoline, the handler sees its defining outer
        // context. Evaluate the argument before switching, and never tail
        // call across the restore.
        let ctx = g.runtime_().effect_context;
        let saved = enterOperation(g, f, known.address);
        let env = local32(g, f);
        lget(g, known.address); loadI32(g, 8); lset(g, env);
        if known.instance != 0 {
            let result, error = callClosureInstanceDirect(g, f, known.instance, env, signature, argument, id, false);
            lget(g, saved); gset(g, ctx);
            return result, true, error;
        }
        reportDecision(g, f, id, "handler", "known", "lexical-frame");
        let slot = local32(g, f);
        lget(g, known.address); loadI32(g, 4); lset(g, slot);
        let result, error = applyClosure(g, f, valOf2(g, signature, slot, env), argument, id);
        lget(g, saved); gset(g, ctx);
        return result, true, error;
    }
    reportDecision(g, f, id, "handler", "declined", "no-matching-frame");
    return neverVal(), false, Error.none;
}

// Pushes a frame {operation, slot, environment, previous[, enc_slot, dec_slot]}
// and makes it the effect context. `slot` and `environment` are locals.
// Uses 24 bytes only when `std/sys_wire` is loaded (preserving 16-byte layout
// for all non-sys programs).
fn pushFrameWithBatch(g: Generator&, f: Fn&, operation: Ty, slot: u32, environment: u32, previous: u32, enc_slot: u32, dec_slot: u32, target: u32 = 0) -> u32 {
    let operation_id = g.operationId(operation);
    let effect_context = g.runtime_().effect_context;
    let has_batch = g.s.has_use_batch && g.s.sys_wire_unit != 0;
    let frame = allocate(g, f, if has_batch { 24 } else { 16 });
    let sources: u32[4] = [0, slot, environment, previous];
    for index in 0..4 {
        opIndex(g, OP_local_get, frame);
        if index == 0 { i32Const(g, operation_id); } else { opIndex(g, OP_local_get, sources[index]); }
        memoryOp(g, OP_i32_store, (index * 4) as u32);
    }
    if has_batch {
        opIndex(g, OP_local_get, frame);
        i32Const(g, enc_slot);
        memoryOp(g, OP_i32_store, 16);
        opIndex(g, OP_local_get, frame);
        i32Const(g, dec_slot);
        memoryOp(g, OP_i32_store, 20);
    }
    opIndex(g, OP_local_get, frame);
    opIndex(g, OP_global_set, effect_context);
    if f.lexical_len < 16 {
        var instance = target;
        if instance == 0 {
            let index = findKnownClosure(f, slot, environment);
            if index >= 0 { instance = f.known_closures[index].instance_id; }
        }
        f.lexical[f.lexical_len] = LexicalFrame { operation, frame, instance };
    }
    f.lexical_len += 1;
    return frame;
}
fn pushFrame(g: Generator&, f: Fn&, operation: Ty, slot: u32, environment: u32, previous: u32, target: u32 = 0) {
    let _ = pushFrameWithBatch(g, f, operation, slot, environment, previous, 0, 0, target);
}
// A local holding the table slot of a state cell accessor closure.
fn stateAccessor(g: Generator&, f: Fn&, kind: InstanceKind, state: Ty, id: u32) -> u32, u32, Error {
    let key = InstanceKey { kind, 0, 0, state, 0, 0 };
    var parameter = state;
    var result = wasmty::unit;
    if kind == emit::InstanceKind.state_get { parameter = wasmty::unit; result = state; }
    var instance, present = g.find(key);
    if !present {
        let made, error = g.addInstanceWith(key, Env {}, g.saveTys([parameter]), result, true, Tys {}, g.units[f.unit - 1], id);
        if error != Error.none { return 0, 0, error; }
        instance = made;
    }
    let slot = local32(g, f);
    i32Const(g, g.s.instances[instance].slot);
    opIndex(g, OP_local_set, slot);
    return slot, instance, Error.none;
}
// Restores the effect context (and writes back any `with` handler cells)
// when control leaves installed providers for a block at `depth` or outside.
fn leaveHandles(g: Generator&, f: Fn&, depth: u32) -> Error {
    var has_restore = false;
    var restore_saved: u32 = 0;
    var at = f.handles_len as i64;
    while at != 0 {
        at -= 1;
        let installed = g.s.handles[f.handles_base + at];
        if installed.depth < depth { break; }
        for ci in 0..(installed.cells_len as i64) {
            let hc = g.s.handle_cells[installed.cells_start + ci];
            let final, rerr = readFlat(g, f, hc.cell, 0, hc.ty, 0);
            if rerr != Error.none { return rerr; }
            if hc.outer_is_cell {
                let werr = writeWithCell(g, f, w(g, hc.outer, 0), hc.ty, final, 0);
                if werr != Error.none { return werr; }
            } else {
                let cerr = copy(g, f, final, hc.outer, 0);
                if cerr != Error.none { return cerr; }
                invalidateCheckedArrayVal(g, f, hc.outer);
            }
        }
        has_restore = true;
        restore_saved = installed.saved;
    }
    if has_restore {
        let effect_context = g.runtime_().effect_context;
        opIndex(g, OP_local_get, restore_saved);
        opIndex(g, OP_global_set, effect_context);
    }
    return Error.none;
}
