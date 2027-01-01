// Effect operations, providers and handlers of the direct backend's function
// emitter (effect handler emission).
namespace squid_direct_function;
namespace core = squid_check_core;
namespace emit = squid_direct_emit;
namespace operations = squid_direct_operations;
namespace reloc = squid_direct_relocations;
namespace rt = squid_direct_runtime;
namespace wasmty = squid_direct_types;
namespace wasm = squid_direct_writer;
namespace intmap = squid_support_intmap;
import .function;
import direct.operations;

// Frames of installed providers. `effect_context` holds the address of a table
// with the newest frame of each effect, so that a program finds an operation in
// one step, whatever else is installed. Every installation makes a new table.
fn frameBytes(g: const Generator&) -> u32 { return if g.s.has_use_batch && g.s.sys_wire_unit != 0 { 20 } else { 12 }; }
fn frameOffset(g: const Generator&, index: u32) -> u32 { return index * frameBytes(g); }
fn effectFrame(g: Generator&, f: Fn&, effect: u32) -> u32 {
    let frame = local32(g, f);
    gget(g, g.runtime_().effect_context);
    loadI32(g, effect * 4);
    lset(g, frame);
    return frame;
}

// The trampoline body: run the newest entry for this operation in the context
// it was installed in. `finishOperations` replaces it if it can.
recursive fn operationBody(g: Generator&, f: Fn&, instance_id: u32, argument: Val) -> Val, Error {
    let key = g.s.instances[instance_id].key;
    let place = emit::numberedOperation(key.id);
    let frame = effectFrame(g, f, place.effect);
    let offset = frameOffset(g, place.index);
    // An unhandled operation: the checker rejects these in exports.
    lget(g, frame);
    op(g, OP_i32_eqz);
    let _ = open(g, f, OP_if_);
    op(g, OP_unreachable_);
    close(g, f);
    let slot = local32(g, f);
    let env = local32(g, f);
    lget(g, frame); loadI32(g, offset); lset(g, slot);
    lget(g, frame); loadI32(g, offset + 4); lset(g, env);
    let saved = enterOperation(g, f, frame, offset);
    let result, error = applyClosure(g, f, valOf2(g, key.ty, slot, env), argument, 0);
    if error != Error.none { return result, error; }
    lget(g, saved); gset(g, g.runtime_().effect_context);
    return result, Error.none;
}

// Whether two instances run the same code. A handler in a generic function has
// one instance of its operations for each type of the function.
fn sameCode(g: const Generator&, left: u32, right: u32) -> bool {
    if left == right { return true; }
    let base = g.module.imports.len;
    let a = g.module.functions[g.s.instances[left].function - base];
    let b = g.module.functions[g.s.instances[right].function - base];
    return a.signature == b.signature && wasm::text(g.module, a.body) == wasm::text(g.module, b.body);
}
// Once everything is emitted, all closures that a program installs for an
// operation are known. A program usually has one handler for an effect. Then
// the operation is a direct call, also where its handler is not in sight: in
// recursive functions and in functions that are values.
fn finishOperations(g: Generator&, plan: operations::SyncPlan&) {
    if !g.s.has_rt || g.s.rt.effect_open == 0 { return; }
    rt::emitEffectOpen(g.module, g.s.rt, g.s.effect_ids.count as u32);
    // A later build replays single bodies, and they may install another closure.
    if g.module.memory64 || reloc::isRecording() { return; }
    var known = emit::U64Map {};
    var unknown = emit::U64Map {};
    for provider in g.s.operation_providers {
        let before, found = known.get(provider.operation);
        if provider.instance == 0 || (found && !sameCode(g, before, provider.instance)) { unknown.put(provider.operation, 1); }
        if !found { known.put(provider.operation, provider.instance); }
    }
    var targets: operations::Target[>..<] = [];
    for item in g.s.instances {
        if item.key.kind != emit::InstanceKind.operation || unknown.contains(item.key.id) { continue; }
        let target, found = known.get(item.key.id);
        if !found || g.s.instances[target].key.ty != item.key.ty && !stateAccess(g, target) { continue; }
        let function = g.module.functions[item.function - g.module.imports.len];
        let called = g.s.instances[target].function;
        if g.module.functions[called - g.module.imports.len].signature != function.signature { continue; }
        let place = emit::numberedOperation(item.key.id);
        targets.push(operations::Target { operation: item.function, called: called, table: place.effect * 4, entry: frameOffset(g, place.index) });
    }
    var uniform: bool[>..<] = [];
    for kind in g.s.effect_env_kind { uniform.push(kind == 1); }
    operations::run(g.module, g.s.rt.effect_context, targets[..], uniform[..], plan);
}
fn stateAccess(g: const Generator&, instance: u32) -> bool {
    let kind = g.s.instances[instance].key.kind;
    return kind == emit::InstanceKind.state_get || kind == emit::InstanceKind.state_set;
}

// A literal arm may capture a mutable cell. Its adapter is still fixed
// even when general closure specialization cannot propagate its captures.
recursive fn providerImplementation(g: Generator&, f: Fn&, id: u32, target: u32&, env_origin: u32&) -> Val, Error {
    let m .= g.units[f.unit - 1];
    if m.node(id).tag != squid_check_core::Tag.closure { return expr(g, f, id); }
    let value, error = closureNode(g, f, id, target, env_origin);
    if error == Error.none { refine(g, f, m.typeOf(id), value.ty); }
    return value, error;
}

// `@effect.provider Operation implementation`: the implementation closure.
recursive fn effectProvider(g: Generator&, f: Fn&, id: u32, target: u32&, env_origin: u32&) -> Val, Error {
    let n = g.units[f.unit - 1].node(id);
    let ty, error = typeOf(g, f, id);
    if error != Error.none { return neverVal(), error; }
    let implementation, error = providerImplementation(g, f, n.b, target, env_origin);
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
    // The loops on the way out hold the escape mark from before their pass.
    // They can be loops of a caller that this function was inlined into.
    var releases = false;
    for at in f.physical_labels_base..g.s.labels.len { releases = releases || leavesLoop(g, at, depth); }
    if conditional {
        gget(g, g.s.rt.abort_pending);
        if !releases {
            br(g, f, OP_br_if, depth);
            return;
        }
        let _ = open(g, f, OP_if_);
    }
    var at = g.s.labels.len;
    while at > f.physical_labels_base {
        at -= 1;
        if leavesLoop(g, at, depth) { mergeLoopExit(g, f, at); }
    }
    br(g, f, OP_br, depth);
    if conditional { close(g, f); }
}
// Whether a branch to `depth` leaves the releasing loop at label `at`.
fn leavesLoop(g: const Generator&, at: i64, depth: u32) -> bool {
    let label .= g.s.labels[at];
    return label.kind == emit::LabelKind.loop_ && label.has_release && label.depth > depth;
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

fn stateLocal(m: const Module&, id: u32) -> bool {
    let binding = localRef(m, id);
    if binding == 0 { return false; }
    let kind = m.binding(binding).kind;
    return kind == squid_reuse_principal_interface::Kind.local || kind == squid_reuse_principal_interface::Kind.parameter;
}

fn plainOperation(m: const Module&, id: u32) -> bool {
    if m.node(id).tag != core::Tag.operation_value { return false; }
    let info = m.operationValue(id);
    return info.witness == 0 && info.witness_result == 0 && info.capability == 0 &&
        info.instance.unit == 0 && info.instance.decl == 0;
}

fn localArm(m: const Module&, id: u32) -> u32 {
    if m.node(id).tag != core::Tag.with_handle { return 0; }
    let parts = m.children(id);
    if parts.len != 2 { return 0; }
    let binding = m.node(parts[0]);
    let provider = m.node(parts[1]);
    if binding.tag != core::Tag.bind || binding.c != 1 || provider.tag != core::Tag.effect_provider ||
        !plainOperation(m, provider.a) || m.node(provider.b).tag != core::Tag.closure { return 0; }
    let captures = m.closureCaptures(provider.b);
    if captures.len != 1 || !stateLocal(m, binding.b) || captures[0] != localRef(m, binding.b) { return 0; }
    return provider.b;
}

// Peel only an ordinary function body with its own final return.
fn localSuite(m: const Module&, root: u32) -> u32 {
    let n = m.node(root);
    if n.tag != core::Tag.block_ || n.c != 0 || n.b != 1 { return 0; }
    let ret = m.node(m.children(root)[0]);
    if ret.tag != core::Tag.return_ || ret.b != root { return 0; }
    let scope_node = m.node(ret.a);
    if scope_node.tag != core::Tag.block_ || scope_node.c != 0 { return 0; }
    return ret.a;
}

// An ordinary helper can forward exactly one operation. Read the
// selected body, including in an imported unit, and require the
// argument, operation identity and result to be unchanged.
fn forwardsOperation(g: Generator&, m: const Module&, id: u32, identity: squid_check_types::NominalIdentity, aborting: bool = false) -> bool {
    if m.node(id).tag != core::Tag.call || m.children(id).len != 1 { return false; }
    let ref = g.resolve(m, m.call(id).target);
    if !g.hasUnit(ref.unit) { return false; }
    let sm .= g.units[ref.unit - 1];
    let body .= sm.body(ref.binding);
    if !body || !body.is_function || body.runtime || sm.bodyParameters(body).len != 1 ||
        squid_parse_ast::isNoInlineHint(sm.binding(ref.binding).capability_parameters.inline_hint) { return false; }
    let sequence = localSuite(sm, body.root);
    if sequence == 0 { return false; }
    let parts = sm.children(sequence);
    if parts.len != 2 { return false; }
    let take = sm.node(parts[0]);
    let ret = sm.node(parts[1]);
    if take.tag != core::Tag.bind || take.c != 0 || ret.tag != core::Tag.return_ ||
        ret.b != body.root || localRef(sm, ret.a) != take.a { return false; }
    let send = sm.node(take.b);
    g.recordInlined(ref.unit, ref.binding);
    return send.tag == core::Tag.apply && plainOperation(sm, send.a) &&
        sm.operationValue(send.a).identity == identity && (aborting || sm.operationValueArguments(send.a).len == 0) &&
        localRef(sm, send.b) == sm.bodyParameters(body)[0].binding;
}

// Prove that every effect in this consumer is a direct use of this one
// operation. A first-class operation, other call or nested handler can
// observe the dynamic context even when no closure escapes the call.
recursive fn closedOperations(g: Generator&, m: const Module&, id: u32, op_id: squid_check_types::NominalIdentity, budget: i64&, sites: u32&) -> bool {
    if id == 0 { return true; }
    if budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        constant => { return isScalarCoreType(m, n.ty); },
        reference => { return stateLocal(m, id) && isScalarCoreType(m, n.ty); },
        scalar, logical => {
            return closedOperations(g, m, n.a, op_id, budget, sites) && closedOperations(g, m, n.b, op_id, budget, sites);
        },
        bind => { return m.binding(n.a).scheme.variables.len == 0 && closedOperations(g, m, n.b, op_id, budget, sites); },
        return_ => { return closedOperations(g, m, n.a, op_id, budget, sites); },
        if_value, if_stmt => {
            return closedOperations(g, m, n.a, op_id, budget, sites) && closedOperations(g, m, n.b, op_id, budget, sites) &&
                closedOperations(g, m, n.c, op_id, budget, sites);
        },
        block_, suite => {
            if n.c != 0 { return false; }
            for child in m.children(id) {
                if !closedOperations(g, m, child, op_id, budget, sites) { return false; }
            }
            return true;
        },
        loop_ => {
            let range_info = m.loopInfo(id);
            if range_info.kind != core::LoopKind.range { return false; }
            return closedOperations(g, m, range_info.first, op_id, budget, sites) && closedOperations(g, m, range_info.end, op_id, budget, sites) &&
                closedOperations(g, m, range_info.body, op_id, budget, sites);
        },
        call => {
            sites += 1;
            return sites <= 8 && isScalarCoreType(m, n.ty) && forwardsOperation(g, m, id, op_id) &&
                closedOperations(g, m, m.call(id).arguments[0], op_id, budget, sites);
        },
        apply => {
            sites += 1;
            return sites <= 8 && plainOperation(m, n.a) && m.operationValueArguments(n.a).len == 0 &&
                m.operationValue(n.a).identity == op_id && isScalarCoreType(m, n.ty) && closedOperations(g, m, n.b, op_id, budget, sites);
        },
        _ => { return false; },
    }
}

// The scalar arm uses the ordinary inline lambda emitter. Its only possible
// call is the proven abort forwarder. The enclosing function label receives
// both normal returns and abort transfers before pushing the hidden results.
recursive fn threadedOperation(g: Generator&, f: Fn&, id: u32, abort_checked: bool&) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    let spec = g.s.instances[f.instance_id].key.parent;
    let plan = g.s.call_specs[spec - 1].threaded;
    var raw: u32 = 0;
    var input = n.b;
    if n.tag == core::Tag.call {
        let call = m.call(id);
        raw = call.callee_type;
        input = call.arguments[0];
    } else {
        raw = m.operationValue(n.a).signature;
    }
    let signature, serr = lower(g, f, raw, id);
    if serr != Error.none { return neverVal(), serr; }
    let argument, aerr = expr(g, f, input);
    if aerr != Error.none || argument.ty == wasmty::never { return argument, aerr; }
    let cell, cerr = g.types.cell(plan.state);
    if cerr != Error.none { return neverVal(), cerr; }
    var closure = KnownClosure { kind: 2, unit: plan.unit, id: plan.arm, full_ty: signature, depth: f.depth, cap_count: 1 };
    closure.cap_bindings[0] = g.units[plan.unit - 1].closureCaptures(plan.arm)[0];
    closure.cap_tys[0] = cell;
    let args = g.saveVals([argument]);
    let chain: u32[8] = [0; 8];
    let saved = f.abort_depth;
    f.abort_depth = abortTarget(g, f);
    let value, used, err = tryInlineKnownLambda(g, f, closure, args, chain, 0, id, false, w(g, f.handler_state, 0));
    f.abort_depth = saved;
    if err != Error.none { return neverVal(), err; }
    if !used { return neverVal(), g.fail(m, id, "invalid state-passing handler specialization"); }
    abort_checked = true;
    return value, Error.none;
}

// A direct application, or the compiler-generated thunk used by 'run'.
// Arguments and the initial state are already evaluated by the caller.
fn stateConsumer(g: const Generator&, f: const Fn&, invoke: u32) -> BindingRef, Val {
    let m .= g.units[f.unit - 1];
    let call = m.node(invoke);
    let no = BindingRef { 0, 0 };
    if call.tag != core::Tag.apply || m.node(call.a).tag != core::Tag.reference { return no, Val {}; }
    if !stateLocal(m, call.a) {
        if !stateLocal(m, call.b) { return no, Val {}; }
        let arg, ok = bindGet(g, f, localRef(m, call.b));
        let _, cell = withCellType(g, f, localRef(m, call.b));
        if !ok || cell { return no, Val {}; }
        return g.resolve(m, m.reference(call.a)), arg;
    }
    if m.node(call.b).tag != core::Tag.constant || m.typeOf(call.b) != squid_check_types::unit { return no, Val {}; }
    let thunk, ok = bindGet(g, f, localRef(m, call.a));
    if !ok || thunk.len != 2 { return no, Val {}; }
    let idx = findKnownClosure(f, w(g, thunk, 0), w(g, thunk, 1));
    if idx < 0 { return no, Val {}; }
    let kc = f.known_closures[idx];
    if kc.kind != 2 || kc.cap_count != 1 || kc.caps_from_env || kc.evidence_context != 0 { return no, Val {}; }
    let cm .= g.units[kc.unit - 1];
    let body = cm.node(cm.closure(kc.id).body);
    if body.tag != core::Tag.apply || cm.node(body.a).tag != core::Tag.reference ||
        stateLocal(cm, body.a) || !stateLocal(cm, body.b) || localRef(cm, body.b) != kc.cap_bindings[0] { return no, Val {}; }
    return g.resolve(cm, cm.reference(body.a)), kc.caps[0];
}

recursive fn tryStateCall(g: Generator&, f: Fn&, id: u32) -> Val, bool, Error {
    if f.lexical_len != 0 || f.handles_len != 0 || g.s.rt_has_fork || g.s.has_use_batch || g.s.replaying ||
        g.s.instances[f.instance_id].inferring || update_wb_depth != 0 || f.call_spec_depth >= 4 {
        return neverVal(), false, Error.none;
    }
    let m .= g.units[f.unit - 1];
    var arm = localArm(m, id);
    if arm == 0 { return neverVal(), false, Error.none; }
    var inner = id;
    var receiver: u32 = 0;
    var receipt: u32 = 0;
    var success: u32 = 0;
    var empty = Val {};
    var tag: u32 = 0;
    var payload: Ty = 0;
    // Typed recovery wraps the stateful installation in a second handler.
    // Prove the receiver saves exactly the forwarded payload and that the
    // success expression cannot observe the removed receiver.
    let scope = m.node(id).a;
    let scope_node = m.node(scope);
    if scope_node.tag == core::Tag.block_ && scope_node.c == 2 && scope_node.b == 3 {
        if f.abort_depth == 0 || g.s.rt.abort_pending == 0 { return neverVal(), false, Error.none; }
        let catcher = m.closure(arm);
        let save_site = m.node(catcher.body);
        if save_site.tag != core::Tag.block_ || save_site.b != 1 || save_site.c != 0 { return neverVal(), false, Error.none; }
        let save = m.node(m.children(catcher.body)[0]);
        let failure = m.closureCaptures(arm)[0];
        if save.tag != core::Tag.bind || save.c != failure + 2 || m.node(save.b).tag != core::Tag.construct ||
            localRef(m, m.node(save.b).b) != catcher.parameter.binding { return neverVal(), false, Error.none; }
        let slot, present = bindGet(g, f, failure);
        let _, nested = withCellType(g, f, failure);
        if !present || nested || slot.len != 2 || tagOf(g, slot.ty) != wasmty::Tag.nominal { return neverVal(), false, Error.none; }
        let args = g.types.nominalArguments(slot.ty);
        if args.len != 1 || !isWideLoopCell(tagOf(g, args[0])) { return neverVal(), false, Error.none; }
        let owns, own_err = g.holdsMemory(slot.ty);
        if owns || own_err != Error.none { return neverVal(), false, Error.none; }
        payload = args[0];
        empty = slot;
        tag = m.constructor(m.node(save.b).a).tag;
        receiver = m.node(m.children(id)[1]).a;
        let steps = m.children(scope);
        let take = m.node(steps[1]);
        let ret = m.node(steps[2]);
        if m.node(steps[0]).tag != core::Tag.constant || take.tag != core::Tag.bind || take.c != 0 ||
            ret.tag != core::Tag.return_ || ret.b != scope { return neverVal(), false, Error.none; }
        receipt = take.a;
        success = ret.a;
        inner = take.b;
        arm = localArm(m, inner);
        if arm == 0 { return neverVal(), false, Error.none; }
        let result = m.node(success);
        if localRef(m, success) != receipt && ((result.tag != core::Tag.associated && result.tag != core::Tag.scalar) ||
            !isPureU32Op(result.op) || localRef(m, result.a) != receipt ||
            localRef(m, result.b) != m.node(m.children(inner)[0]).a) { return neverVal(), false, Error.none; }
    }
    if !isScalarCoreType(m, m.closure(arm).parameter.ty) { return neverVal(), false, Error.none; }
    let state = m.closureCaptures(arm)[0];
    let initial, found = bindGet(g, f, state);
    let _, shared = withCellType(g, f, state);
    if !found || shared || initial.len != 1 || !isWideLoopCell(tagOf(g, initial.ty)) { return neverVal(), false, Error.none; }
    let operation = m.node(m.children(inner)[1]).a;
    if m.operationValueArguments(operation).len != 0 { return neverVal(), false, Error.none; }
    var budget: i64 = 32;
    var promote = true;
    if !smallHandlerBody(m, m.closure(arm).body, budget, promote, g, receiver) { return neverVal(), false, Error.none; }
    let target, argument = stateConsumer(g, f, m.node(inner).a);
    if !g.hasUnit(target.unit) || !isScalarTag(tagOf(g, argument.ty)) { return neverVal(), false, Error.none; }
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body || body.exported || !body.is_function || tm.bodyParameters(body).len != 1 ||
        body.scheme.variables.len != 0 || body.scheme.obligations.len != 0 { return neverVal(), false, Error.none; }
    // Specializing a widely shared consumer for a few arms leaves all
    // other sites paying for the general implementation as well.
    let limit: u8 = 8;
    if bindingUses(g, tm, target.binding) > limit { return neverVal(), false, Error.none; }
    var sites: u32 = 0;
    budget = 256;
    if !closedOperations(g, tm, body.root, m.operationValue(operation).identity, budget, sites) || sites == 0 {
        return neverVal(), false, Error.none;
    }
    let callee, terr = g.types.lower(tm, tm.binding(body.binding).ty, Env {});
    if terr != Error.none || tagOf(g, callee) != wasmty::Tag.function { return neverVal(), false, Error.none; }
    let arrow = g.types.node(callee);
    if success != 0 && m.node(success).tag == core::Tag.associated &&
        (arrow.b != wasmty::u32_ || initial.ty != wasmty::u32_) { return neverVal(), false, Error.none; }
    if arrow.a != argument.ty || (arrow.b != wasmty::unit && !isScalarTag(tagOf(g, arrow.b))) { return neverVal(), false, Error.none; }
    let plan = emit::StateCall { m.unit, arm, initial.ty, payload };
    let spec = emit::CallSpec { threaded: plan, depth: f.call_spec_depth + 1 };
    let spec_id = g.findCallSpec(spec);
    var instance: u32 = 0;
    var exists = false;
    if spec_id != 0 {
        let key = emit::InstanceKey { emit::InstanceKind.named, target.unit, target.binding, callee, spec_id, 0 };
        instance, exists = g.find(key);
    }
    if exists {
        g.recordDep(instance);
    } else if g.s.parallel_readonly && emit::expectRefusedSpec(g, target, spec, limit) {
        emit::recordRefusedSpec(g, target, callee, spec, limit, 0);
        return neverVal(), false, Error.none;
    } else if g.s.parallel_readonly {
        let provisional, err = g.namedWithParallelSpec(target, callee, spec, limit, false, m, id, 0);
        if err != Error.none { return neverVal(), true, err; }
        instance = provisional;
    } else {
        let chosen, accepted = g.allocateCallSpec(target, spec, limit);
        if !accepted { return neverVal(), false, Error.none; }
        let made, err = g.namedWithSpec(target, callee, chosen, false, m, id, 0);
        if err != Error.none { return neverVal(), true, err; }
        instance = made;
    }
    push(g, argument);
    push(g, initial);
    callf(g, g.s.instances[instance].function);
    let rejected, perr = pop(g, f, payload, id);
    if perr != Error.none { return neverVal(), true, perr; }
    let final, ferr = pop(g, f, initial.ty, id);
    if ferr != Error.none { return neverVal(), true, ferr; }
    let value, verr = pop(g, f, arrow.b, id);
    if verr != Error.none { return neverVal(), true, verr; }
    bindPut(g, f, m.node(m.children(inner)[0]).a, final);
    if receiver == 0 { return value, true, Error.none; }
    bindPut(g, f, receipt, value);
    refine(g, f, m.binding(receipt).ty, value.ty);
    let slot, serr = fresh(g, f, empty.ty, id);
    if serr != Error.none { return neverVal(), true, serr; }
    let init_err = copy(g, f, empty, slot, id);
    if init_err != Error.none { return neverVal(), true, init_err; }
    bindPut(g, f, m.node(m.children(id)[0]).a, slot);
    gget(g, g.s.rt.abort_pending);
    let failed = open(g, f, OP_if_);
    let saved, werr = wrapVariant(g, f, empty.ty, tag, rejected, id);
    if werr != Error.none { return neverVal(), true, werr; }
    let cerr = copy(g, f, saved, slot, id);
    if cerr != Error.none { return neverVal(), true, cerr; }
    f.abort_sources += 1;
    abortExit(g, f, false);
    close(g, f);
    let answer, aerr = expr(g, f, success);
    return answer, true, aerr;
}


// `with Effect = { ... }: suite`: allocates stack cells for linearly shadowed
// outer locals, pushes provider frames, runs `suite`, and reads final cell
// values into the post-`with` bindings.
recursive fn withHandleNode(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let mark = f.lexical_len;
    if !adjacentSetup(g, f.handler_storage.body_at) { f.handler_storage = HandlerStorage {}; }
    f.handler_storage.active = literalSetup(g, f, id);
    let local_value, used, local_error = tryStateCall(g, f, id);
    if used { f.handler_storage = HandlerStorage {}; return local_value, local_error; }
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
            // The cell is newer than what it starts with, so this keeps no array
            // alive. An arm that writes the cell notes that itself.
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
    let made = g.s.provider_entry_count;
    for ei in extra_start..extra_end {
        let child = g.units[f.unit - 1].extra[ei];
        let cn = g.units[f.unit - 1].node(child);
        if cn.tag == squid_check_core::Tag.effect_provider {
            var target: u32 = 0;
            var env_origin: u32 = 0xffffffff;
            let prov, perr = effectProvider(g, f, child, target, env_origin);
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
            let env_local = w(g, prov, 1);
            prepareProvider(g, emit::ProviderEntry { operation: shape.a, slot: w(g, prov, 0), environment: env_local, env_origin: if env_origin != 0xffffffff { env_origin } else { env_local }, enc_slot: enc_slot, dec_slot: dec_slot, target: target });
        }
    }
    installProviders(g, f, saved, made);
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
        f.shared_blocks = SHARED_BLOCKS_SOME;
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
            let made = g.s.provider_entry_count;
            prepareProvider(g, emit::ProviderEntry { operation: shape.a, slot: w(g, provider, 0), environment: w(g, provider, 1), env_origin: w(g, provider, 1) });
            installProviders(g, f, saved, made);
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
            let made = g.s.provider_entry_count;
            prepareProvider(g, emit::ProviderEntry { operation: get_operation, slot: get, environment: address, env_origin: address, target: get_target });
            prepareProvider(g, emit::ProviderEntry { operation: set_operation, slot: set, environment: address, env_origin: address, target: set_target });
            installProviders(g, f, saved, made);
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
    f.shared_blocks = SHARED_BLOCKS_SOME;
    let final, error = readFlat(g, f, cell, 0, state, id);
    if error != Error.none { return neverVal(), error; }
    let ty, error = g.types.tuple([state, inner.ty]);
    if error != Error.none { return neverVal(), error; }
    refine(g, f, m.typeOf(id), ty);
    let result, error = packTupleOrRecord(g, f, ty, g.saveVals([final, inner]), id);
    return result, error;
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
recursive fn smallHandlerBody(m: const Module&, id: u32, budget: i64&, promote: bool&, g: Generator&, receiver: u32 = 0xffffffff) -> bool {
    if id == 0 { return true; }
    if budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        constant => { return isScalarCoreType(m, n.ty); },
        reference => { return (receiver == 0xffffffff || stateLocal(m, id)) && isScalarCoreType(m, n.ty); },
        panic => { return n.c == core::abort_transfer; },
        scalar, logical => { return smallHandlerBody(m, n.a, budget, promote, g, receiver) && smallHandlerBody(m, n.b, budget, promote, g, receiver); },
        bind => { return m.binding(n.a).scheme.variables.len == 0 && smallHandlerBody(m, n.b, budget, promote, g, receiver); },
        return_ => { return smallHandlerBody(m, n.a, budget, promote, g, receiver); },
        if_value, if_stmt => {
            return smallHandlerBody(m, n.a, budget, promote, g, receiver) && smallHandlerBody(m, n.b, budget, promote, g, receiver) && smallHandlerBody(m, n.c, budget, promote, g, receiver);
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
                    if receiver != 0xffffffff && (receiver == 0 || !forwardsOperation(g, m, child, m.operationValue(receiver).identity, true)) { return false; }
                    let args = m.call(child).arguments;
                    // Flush before the signal. A complex payload could still
                    // change the cell during argument evaluation.
                    if args.len != 1 { return false; }
                    let payload = m.node(args[0]);
                    if payload.tag != core::Tag.constant && payload.tag != core::Tag.reference { promote = false; }
                    budget -= 1;
                    if !smallHandlerBody(m, args[0], budget, promote, g, receiver) { return false; }
                } else if !smallHandlerBody(m, child, budget, promote, g, receiver) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}

fn enterOperation(g: Generator&, f: Fn&, frame: u32, offset: u32) -> u32 {
    let ctx = g.runtime_().effect_context;
    let saved = local32(g, f);
    gget(g, ctx); lset(g, saved);
    lget(g, frame); loadI32(g, offset + 8); gset(g, ctx);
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
    let value, used, err = tryInlineKnownLambda(g, f, closure, args, chain, 0, id, false, frame, known.offset);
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
        if known.instance != 0 {
            reportDecision(g, f, id, "handler", "known", "lexical-target");
            g.recordDep(known.instance);
            let result, used, error = inlineHandler(g, f, known, signature, argument, id, abort_checked);
            if used || error != Error.none { return result, true, error; }
        }
        let env = local32(g, f);
        lget(g, known.address); loadI32(g, known.offset + 4); lset(g, env);
        // Nothing looks at the context while an arm without effects runs.
        if known.instance != 0 && nonAbortingClosure(g, known.instance) {
            let result, error = callClosureInstanceDirect(g, f, known.instance, env, signature, argument, id, false);
            return result, true, error;
        }
        // As in the trampoline, the handler sees its defining outer
        // context. Evaluate the argument before switching, and never tail
        // call across the restore.
        let ctx = g.runtime_().effect_context;
        let saved = enterOperation(g, f, known.address, known.offset);
        if known.instance != 0 {
            let result, error = callClosureInstanceDirect(g, f, known.instance, env, signature, argument, id, false);
            lget(g, saved); gset(g, ctx);
            return result, true, error;
        }
        reportDecision(g, f, id, "handler", "known", "lexical-frame");
        let slot = local32(g, f);
        lget(g, known.address); loadI32(g, known.offset); lset(g, slot);
        let result, error = applyClosure(g, f, valOf2(g, signature, slot, env), argument, id);
        lget(g, saved); gset(g, ctx);
        return result, true, error;
    }
    reportDecision(g, f, id, "handler", "declined", "no-matching-frame");
    return neverVal(), false, Error.none;
}

fn prepareProvider(g: Generator&, entry: emit::ProviderEntry) {
    if g.s.provider_entry_count < g.s.provider_entries.len { g.s.provider_entries[g.s.provider_entry_count] = entry; }
    else { g.s.provider_entries.push(entry); }
    g.s.provider_entry_count += 1;
}
fn sameEffectEnv(g: const Generator&, orig0: u32, t0: u32, orig1: u32, t1: u32) -> bool {
    if orig0 == orig1 { return true; }
    if t0 == 0 || t1 == 0 { return false; }
    let i0 .= g.s.instances[t0];
    let i1 .= g.s.instances[t1];
    return i0.key.kind == emit::InstanceKind.lambda && i1.key.kind == emit::InstanceKind.lambda &&
        i0.captures.len == 0 && i1.captures.len == 0;
}
// Makes one frame for each effect that the provider entries from `first_entry` on
// belong to, and makes them the effect context. All of them run in the context `saved`.
fn installProviders(g: Generator&, f: Fn&, saved: u32, first_entry: u32) {
    var entries: emit::ProviderEntry[>..<] = [];
    for entry in g.s.provider_entries[first_entry..g.s.provider_entry_count] { entries.push(entry); }
    if entries.len == 0 { return; }
    g.s.provider_entry_count = first_entry;
    let rt = g.runtime_();
    // A replayed body can install the first provider of the program.
    if g.s.replaying && rt.effect_open == 0 { g.s.dep_match = false; }
    let context = local32(g, f);
    var places: emit::OperationSlot[>..<] = [];
    var frames: u32[>..<] = [];
    var targets: u32[>..<] = [];
    for entry, at in entries {
        let place = g.operationSlot(entry.operation);
        var frame: u32 = 0xffffffff;
        for before, other in places { if before.effect == place.effect { frame = frames[other]; break; } }
        if frame == 0xffffffff {
            frame = allocate(g, f, frameOffset(g, place.count));
            var supplied: u32 = 0;
            for other in entries[at..] { if g.operationSlot(other.operation).effect == place.effect { supplied += 1; } }
            // The scope keeps the older providers of the other operations.
            if supplied < place.count { keepEntries(g, f, saved, place, frame); }
        }
        places.push(place);
        frames.push(frame);
        var target = entry.target;
        if target == 0 {
            let known = findKnownClosure(f, entry.slot, entry.environment);
            if known >= 0 { target = f.known_closures[known].instance_id; }
        }
        targets.push(target);
        g.recordProvider(emit::operationNumber(place), target);
        let offset = frameOffset(g, place.index);
        lget(g, frame); lget(g, entry.slot); memoryOp(g, OP_i32_store, offset);
        lget(g, frame); lget(g, entry.environment); memoryOp(g, OP_i32_store, offset + 4);
        lget(g, frame); lget(g, saved); memoryOp(g, OP_i32_store, offset + 8);
        if frameBytes(g) > 12 {
            lget(g, frame); i32Const(g, entry.enc_slot); memoryOp(g, OP_i32_store, offset + 12);
            lget(g, frame); i32Const(g, entry.dec_slot); memoryOp(g, OP_i32_store, offset + 16);
        }
        if f.lexical_len < 16 { f.lexical[f.lexical_len] = LexicalFrame { entry.operation, frame, offset, target }; }
        f.lexical_len += 1;
    }
    for place, at in places {
        var first = true;
        for before in places[..at] { first = first && before.effect != place.effect; }
        if !first { continue; }
        var supplied: u32 = 0;
        var uniform = true;
        for other, j in places[at..] {
            if other.effect != place.effect { continue; }
            supplied += 1;
            let idx = at + j;
            if idx != at {
                if !sameEffectEnv(g, entries[at].env_origin, targets[at], entries[idx].env_origin, targets[idx]) { uniform = false; }
                for prev in at..idx {
                    if places[prev].effect == place.effect && places[prev].index == other.index { uniform = false; break; }
                }
            }
        }
        if supplied != place.count { uniform = false; }
        g.recordEffectEnv(place.effect, uniform);
    }
    noteAllocation(f);
    lget(g, saved);
    callf(g, rt.effect_open);
    lset(g, context);
    for place, at in places {
        var first = true;
        for before in places[..at] { first = first && before.effect != place.effect; }
        if !first { continue; }
        lget(g, context); lget(g, frames[at]); memoryOp(g, OP_i32_store, place.effect * 4);
    }
    lget(g, context);
    gset(g, rt.effect_context);
}
fn keepEntries(g: Generator&, f: Fn&, saved: u32, place: emit::OperationSlot, frame: u32) {
    let bytes = frameOffset(g, place.count);
    let older = local32(g, f);
    lget(g, saved);
    lset(g, older);
    lget(g, saved);
    let _ = open(g, f, OP_if_);
    lget(g, saved); loadI32(g, place.effect * 4); lset(g, older);
    close(g, f);
    lget(g, older);
    let _ = open(g, f, OP_if_);
    memoryCopy(g, frame, 0, older, bytes);
    op(g, OP_else_);
    lget(g, frame);
    i32Const(g, 0);
    i32Const(g, bytes);
    memoryFillOp(g);
    close(g, f);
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
            f.shared_blocks = SHARED_BLOCKS_SOME;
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
