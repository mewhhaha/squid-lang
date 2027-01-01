// Calls, closures applied, partial applications and generalized locals of the
// direct backend's function emitter (call and worker emission).
namespace squid_direct_function;
namespace collections = squid_backend_collection_ops;
namespace core = squid_check_core;
namespace ops = squid_check_storage_ops;
namespace types = squid_check_types;
namespace emit = squid_direct_emit;
namespace reloc = squid_direct_relocations;
namespace wasmty = squid_direct_types;
namespace ast = squid_parse_ast;
namespace intmap = squid_support_intmap;
namespace iface = squid_reuse_principal_interface;
import .function;

// Generic requirements specialize in the caller's evidence context. A
// closed use in a body can instead select its defining module's evidence.
fn requiresEvidence(g: const Generator&, target: BindingRef) -> bool {
    if !g.hasUnit(target.unit) { return false; }
    let m .= g.units[target.unit - 1];
    if target.binding >= m.bindings.len { return false; }
    let body .= m.body(target.binding);
    if !body { return false; }
    if m.node(body.root).tag == core::Tag.contract_method { return true; }
    let goals = body.scheme.obligations;
    for obligation in m.obligations[goals.start..goals.start + goals.len] {
        if obligation.kind == types::ObligationKind.contract { return true; }
    }
    return false;
}
fn evidenceContext(g: Generator&, f: const Fn&, target: BindingRef, id: u32) -> u32 {
    return callEvidenceContext(g, f.unit, f.evidence_context, target, id);
}
fn callEvidenceContext(g: Generator&, source: u32, context_: u32, target: BindingRef, id: u32) -> u32 {
    if !requiresEvidence(g, target) { return 0; }
    if context_ == 0 { return source; }
    if id != 0 && source != context_ {
        let m .= g.units[source - 1];
        var signature = m.typeOf(id);
        if m.node(id).tag == core::Tag.call { signature = m.call(id).callee_type; }
        let _, error = g.types.lower(m, signature, Env {});
        if error == Error.none { return source; }
    }
    return context_;
}

// Callback keys retain their ownership modes and effects when used
// in trait heads. Opaque runtime handles still lack dispatch identity.
recursive fn hasContractArgumentIdentity(g: const Generator&, ty: Ty, depth: i64) -> bool {
    if depth >= 256 { return false; }
    let shape = g.types.node(ty);
    match shape.tag {
        unit, boolean, u32_, f32_, u8_, i32_, u64_, i64_, f64_, i8_, u16_, i16_, domain => { return true; },
        function => {
            return hasContractArgumentIdentity(g, shape.a, depth + 1) && hasContractArgumentIdentity(g, shape.b, depth + 1);
        },
        provider, state_provider, cell, never => { return false; },
        array, packed, seq, ref, view, link => { return hasContractArgumentIdentity(g, shape.a, depth + 1); },
        tuple => {
            for child in g.types.words[shape.a..shape.a + shape.b] {
                if !hasContractArgumentIdentity(g, child, depth + 1) { return false; }
            }
        },
        record => {
            for index in 0..shape.b {
                if !hasContractArgumentIdentity(g, g.types.recordField(ty, index).ty, depth + 1) { return false; }
            }
        },
        nominal => {
            for child in g.types.words[shape.a + 2..shape.a + 2 + shape.b] {
                if !hasContractArgumentIdentity(g, child, depth + 1) { return false; }
            }
        },
    }
    return true;
}

fn staticContractTarget(g: Generator&, source: u32, env: Env, context_: u32, id: u32) -> BindingRef, Error {
    let m .= g.units[source - 1];
    let template = m.member_templates[m.node(id).a];
    var context = context_;
    if context == 0 { context = source; }
    let ct_unit = if template.contract.unit != 0 && g.hasUnit(template.contract.unit) { template.contract.unit } else { m.unit };
    let contract_owner .= g.units[ct_unit - 1];
    for contract in contract_owner.contracts {
        if contract.identity == template.contract && contract.row_parameters.len != 0 {
            return BindingRef { 0, 0 }, g.fail(m, id, "a contract method with effect row arguments");
        }
    }
    var parameters: Ty[>..<] = [];
    for argument in m.types.list(template.arguments) {
        let resolved, error = g.types.lower(m, argument, env);
        if error != Error.none { return BindingRef { 0, 0 }, g.typeFailure(m, id); }
        if !hasContractArgumentIdentity(g, resolved, 0) {
            return BindingRef { 0, 0 }, g.fail(m, id, "a contract method whose arguments contain a provider, cell or unresolved type");
        }
        parameters.push(resolved);
    }
    let want_sp = m.fieldSpelling(template.name);
    var target = BindingRef { 0, 0 };
    for unit in g.units {
        if unit.implementations.len == 0 { continue; }
        let same_unit = unit.unit == m.unit;
        if !same_unit && !want_sp.present { continue; }
        for impl_ in unit.implementations {
            if impl_.contract != template.contract { continue; }
            if impl_.private && unit.unit != context { continue; }
            let head_list = unit.types.list(impl_.head);
            if head_list.len != parameters.len { continue; }
            var match_env = Env {};
            var matches = true;
            for head_arg, index in head_list {
                let want = parameters[index];
                g.types.match_(unit, head_arg, want, match_env);
                let lowered, lerr = g.types.lower(unit, head_arg, match_env);
                if lerr != Error.none { matches = false; break; }
                if !g.types.sameImplType(lowered, want) {
                    matches = false; break;
                }
            }
            if !matches { continue; }
            for member in unit.implementation_members[impl_.members.start..impl_.members.start + impl_.members.len] {
                if member.kind != squid_reuse_principal_interface::ImplementationMemberKind.value { continue; }
                var name_match = same_unit && member.name == template.name;
                if !name_match && want_sp.present {
                    let msp = unit.fieldSpelling(member.name);
                    name_match = msp.present && msp.value == want_sp.value;
                }
                if !name_match { continue; }
                let candidate = g.resolve(unit, BindingRef { member.target.unit, member.target.binding });
                if target.binding != 0 && target != candidate { return BindingRef { 0, 0 }, g.fail(m, id, "ambiguous contract methods at this concrete type"); }
                target = candidate;
            }
        }
    }
    if target.binding == 0 {
        return BindingRef { 0, 0 }, g.fail(m, id, "contract method has no selected implementation in its evidence context");
    }
    return target, Error.none;
}
recursive fn staticContractMethod(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let flat_sum_here = f.pending_flat_sum_node == id;
    f.pending_flat_sum_node = 0;
    let m .= g.units[f.unit - 1];
    let target, error = staticContractTarget(g, f.unit, f.env, f.evidence_context, id);
    if error != Error.none { return neverVal(), error; }
    let arguments = m.children(id);
    let values = g.reserveVals(arguments.len);
    for argument, index in arguments {
        let value, error = expr(g, f, argument);
        if error != Error.none { return value, error; }
        g.s.vals[values.start + index] = value;
    }
    let result, error = typeOf(g, f, id);
    if error != Error.none { return neverVal(), error; }
    let signature, error = curried(g, values, result);
    if error != Error.none { return neverVal(), error; }
    let taken = squid_check_uniqueness::readerOwnMask(m, m.member_templates[m.node(id).a].binding);
    let lent = lentMember(g, f, target, signature, taken);
    if lent != Error.none { return neverVal(), lent; }
    if flat_sum_here { f.pending_flat_sum_node = id; }
    let res_v, res_err = callTarget(g, f, target, values, signature, result, id);
    f.pending_flat_sum_node = 0;
    return res_v, res_err;
}
let held_twice: const u8[:] = "The result can hold one array in two places, or share one with a function that was only lent it, so a change in one would show in the other. Copy it for one of them with `@copy`, or let that function take it with `own`";
// Whether `part` is a value that a handler can keep. See `judgeKept`.
fn keptPart(m: const Module&, mark: u32, part: u32) -> bool {
    let words = m.borrowedIf(mark);
    var at: i64 = 0;
    while at < words.len {
        if words[at + 1] >= 2 && words[at + 2] == 1 && words[at + 3] == 1 && part == (if words[at + 4] == 0 { words[at] } else { words[at + 5] }) { return true; }
        at += 2 + (words[at + 1] as i64) * 4;
    }
    return false;
}
// Refuses a function whose result holds one array of its own twice at these
// types: `func twice (own x: a): (a, a) => (x, x)`.
fn bodyHasAnyLentEdge(tm: const Module&, mark: u32) -> bool {
    if mark == core::not_borrowed { return false; }
    if mark < core::conditional_borrow { return true; }
    let words = tm.borrowedIf(mark);
    var at: i64 = 0;
    while at < words.len {
        let edge_count = words[at + 1] as i64;
        let edges = words[at + 2..at + 2 + edge_count * 4];
        at += 2 + edges.len;
        for ei in 0..edge_count {
            let base = ei * 4;
            if edges[base + 1] == 1 && !(edges[base + 2] == 0 && edges[base + 3] != 0) {
                return true;
            }
        }
    }
    return false;
}
fn bodyLendsBorrowed(g: Generator&, f: Fn&, tm: const Module&, body: const core::Body&, signature: Ty = wasmty::never) -> bool {
    if body.lent_result == core::not_borrowed { return false; }
    if !bodyHasAnyLentEdge(tm, body.lent_result) { return false; }
    if signature <= wasmty::never { return true; }
    var env = Env {};
    g.types.match_(tm, tm.binding(body.binding).ty, signature, env);
    if g.solveObligationsPublic(tm, body.scheme.obligations, env) != Error.none {
        g.dropFailure();
        return true;
    }
    let outer = f.env;
    f.env = env;
    let part = lentPart(g, f, tm, body.lent_result);
    f.env = outer;
    return part != 0;
}
fn givesTwice(g: Generator&, f: Fn&, m: const Module&, body: const core::Body&, signature: Ty) -> Error {
    var env = Env {};
    g.types.match_(m, m.binding(body.binding).ty, signature, env);
    if g.solveObligationsPublic(m, body.scheme.obligations, env) != Error.none { g.dropFailure(); }
    let outer = f.env;
    f.env = env;
    let part = heldTwice(g, f, m, body.lent_result);
    f.env = outer;
    if part == 0 { return Error.none; }
    if keptPart(m, body.lent_result, part) { return g.failCode(m, part, squid_check_diagnostic_code::Code.kept_value, ""); }
    return g.failCode(m, part, squid_check_diagnostic_code::Code.result_not_owned, held_twice);
}
// Refuses an implementation's member whose result holds a part of an input
// at these types. Whoever calls the trait takes the result for its own.
// `taken` has a bit for each input that the trait's member takes over.
fn lentMember(g: Generator&, f: Fn&, target: BindingRef, signature: Ty, taken: u32) -> Error {
    if !g.hasUnit(target.unit) || !holdsArray(g, finalResult(g, signature)) { return Error.none; }
    var lends = false;
    var arrow = g.types.node(signature);
    var position: u32 = 0;
    while arrow.tag == wasmty::Tag.function {
        if (position >= 32 || (taken >> position) & 1 == 0) && holdsArray(g, arrow.a) { lends = true; }
        arrow = g.types.node(arrow.b);
        position += 1;
    }
    if !lends { return Error.none; }
    let owner .= g.units[target.unit - 1];
    let member .= owner.body(target.binding);
    if !member { return Error.none; }
    // The member can name another function: `{ get: Box.part }`.
    let named = if member.is_function { target } else { recordAliasChain(g, target) };
    if !g.hasUnit(named.unit) { return Error.none; }
    let m .= g.units[named.unit - 1];
    let body .= m.body(named.binding);
    if named.unit == target.unit && body && body.is_function {
        if body.lent_result == core::not_borrowed { return Error.none; }
        var env = Env {};
        g.types.match_(m, m.binding(named.binding).ty, signature, env);
        if g.solveObligationsPublic(m, body.scheme.obligations, env) != Error.none { g.dropFailure(); }
        let outer = f.env;
        f.env = env;
        let part = lentPart(g, f, m, body.lent_result);
        f.env = outer;
        if part == 0 { return Error.none; }
        if named == target { return g.failCode(m, part, squid_check_diagnostic_code::Code.result_not_owned, ""); }
        return g.failCode(owner, member.root, squid_check_diagnostic_code::Code.lent_result_value, "");
    }
    // Only its own module looks into its body, and a function that is computed
    // has none. Here the type decides.
    let computed = body && !body.is_function;
    let result = finalResult(g, signature);
    arrow = g.types.node(signature);
    var inputs: Ty[>..<] = [];
    while arrow.tag == wasmty::Tag.function { inputs.push(arrow.a); arrow = g.types.node(arrow.b); }
    arrow = g.types.node(signature);
    position = 0;
    while arrow.tag == wasmty::Tag.function {
        var budget: i64 = 64;
        let owned = position < 32 && (taken >> position) & 1 != 0;
        var lent = false;
        if !owned && holdsArray(g, arrow.a) {
            lent = if computed { sharesArray(g, arrow.a, result) } else { squid_check_uniqueness::callArgumentLoan(g, m, named.binding, position as i64, inputs[..], budget) != 0 };
        }
        if lent {
            return g.failCode(owner, member.root, squid_check_diagnostic_code::Code.lent_result_value, "");
        }
        arrow = g.types.node(arrow.b);
        position += 1;
    }
    return Error.none;
}

// Marks a primitive node (rather than a binding) as a partial target.
let primitive_node_bit: u32 = 0x80000000;

fn namedReturnDeclaration(g: const Generator&, target: BindingRef) -> core::Name {
    let candidate .= g.units[target.unit-1].body(target.binding);
    if candidate {return candidate.declaration_name;}
    return core::Name {..};
}

fn leavesCaller(g: const Generator&, unit: u32, closure: u32) -> bool {
    return g.s.leaving_closures.contains(squid_direct_leaving_closures::key(unit, closure));
}
fn refuseLeaving(g: Generator&, f: const Fn&, id: u32) -> Error {
    return g.fail(g.units[f.unit - 1], id, "this call cannot be inlined, so `return[name]` in the called function cannot leave its caller");
}
// A separate copy of a closure that leaves its caller is never called, so
// neither are the functions that only it calls.
fn checksLeaving(g: const Generator&, f: const Fn&) -> bool {
    if g.s.leaving_closures.count == 0 { return false; }
    let instance .= g.s.instances[f.instance_id];
    return !instance.inferring &&
        !(instance.key.kind == emit::InstanceKind.lambda && leavesCaller(g, instance.key.unit, instance.key.id));
}
// Such a call has no other way to work. Helpers that call each other can
// double the size at each level, and an engine needs gigabytes to compile a
// function of one megabyte with thousands of locals.
fn mustInline(g: const Generator&, f: const Fn&, unit: u32, closure: u32) -> bool {
    return checksLeaving(g, f) && leavesCaller(g, unit, closure) && g.s.code.len - f.code_base < 512 * 1024;
}
// Refuses an indirect call that can go to a closure with a jump out of it.
fn checkLeaving(g: Generator&, f: Fn&, callee: Val, id: u32, set_off: u32, set_len: u32) -> Error {
    if !checksLeaving(g, f) || callee.len != 2 { return Error.none; }
    let known = findKnownClosure(f, w(g, callee, 0), w(g, callee, 1));
    if known >= 0 {
        let kc = f.known_closures[known];
        if kc.kind == 2 && leavesCaller(g, kc.unit, kc.id) { return refuseLeaving(g, f, id); }
        return Error.none;
    }
    // `if ready then stop else func x => stop (x + 1)` gives both functions
    // one set, so the second one seems to call itself. Dispatch stops at
    // this depth, on a path that no program takes.
    if f.inline_depth >= 12 { return Error.none; }
    for at in 0..set_len {
        let lambda = squid_direct_lambda_sets::setMember(g, set_off, at);
        if squid_direct_lambda_sets::lambdaKind(g, lambda) != squid_direct_lambda_sets::KIND_CLOSURE ||
            !leavesCaller(g, squid_direct_lambda_sets::lambdaUnit(g, lambda), squid_direct_lambda_sets::lambdaId(g, lambda)) { continue; }
        var env = Env {};
        var types_: Ty[4] = [0; 4];
        var bindings: u32[4] = [0; 4];
        var count: u8 = 0;
        if resolveClosureLambda(g, lambda, callee.ty, env, types_, bindings, count) != RES_TYPE_MISMATCH { return refuseLeaving(g, f, id); }
    }
    return Error.none;
}

fn guestCallCanKeepBorrows(g: const Generator&, f: const Fn&) -> bool {
    return !(g.s.has_rt && mayFork(g, f)) && g.s.handle_cells_len == f.handle_cells_base &&
        f.handler_state.len == 0 && f.evidence_context == 0;
}

// Trait evidence and an open effect row do not give a guest callee
// ownership of the caller's other arrays. Its release mark is newer
// than those owners, and ABI callbacks cannot reenter the invocation.
// A fork or a handler with mutable caller cells can still reach storage
// outside the explicit arguments; otherwise only passed `own`/provider
// arguments can mutate cached fields.
fn invalidateGuestEffects(g: Generator&, f: Fn&) {
    if (g.s.has_rt && mayFork(g, f)) || g.s.handle_cells_len > f.handle_cells_base || f.handler_state.len != 0 {
        invalidateOwnerLifetime(f);
        return;
    }
    f.cond_snap.valid = false;
}

// A closure signature can erase the input mode. A boxed argument can
// hide a resize, but a normal guest return cannot recycle a live caller
// handle. Keep generation and writability separate from cached addresses.
fn invalidateClosureCall(g: Generator&, f: Fn&, parameter: Ty, argument: Val) {
    f.checked_elems_len = 0;
    invalidateGuestEffects(g, f);
    let holds, err = g.holdsMemory(parameter);
    if err != Error.none {
        invalidateOwnerLifetime(f);
    } else if holds && !invalidateOwnedFlatVal(g, f, argument) {
        invalidateCheckedContainers(f, guestCallCanKeepBorrows(g, f), !f.exported);
        if argument.len == 1 { dropBoxFieldVals(f, w(g, argument, 0)); }
    }
}

// Wasm return_call must match all results of the enclosing function.
fn ordinaryReturnABI(g: const Generator&, f: const Fn&) -> bool {
    if f.worker_spec < 0 { return true; }
    let spec = g.s.worker_specs[f.worker_spec];
    return !spec.checked_return && spec.drop_param == 0xff;
}

// Calls the closure `callee` with one argument.
fn applyClosure(g: Generator&, f: Fn&, callee: Val, argument: Val, id: u32, is_tail: bool = false) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let arrow = g.types.node(callee.ty);
    if arrow.tag != wasmty::Tag.function || callee.len != 2 { return neverVal(), g.fail(m, id, "application of a non-function value"); }
    let parameter_words, error = layoutLen(g, f, arrow.a, id);
    if error != Error.none { return neverVal(), error; }
    if parameter_words != argument.len {
        g.failOpen(m, id);
        g.put("closure argument of ");
        g.putNumber(argument.len);
        g.put(" words for a ");
        g.put(wasmty::tagName(tagOf(g, arrow.a)));
        g.put(" parameter of ");
        g.putNumber(parameter_words);
        g.put(" words");
        return neverVal(), g.failClose();
    }
    if g.s.leaving_closures.count != 0 {
        // The value may know its closures, or else the function applied here.
        var set_off: u32 = 0;
        var set_len: u32 = 0;
        if squid_direct_lambda_sets::active(g) && !g.s.replaying {
            if callee.targets != 0 {
                set_off = callee.targets;
                set_len = squid_direct_lambda_sets::setLength(g, set_off);
            } else if m.node(id).tag == core::Tag.apply {
                let off, len = squid_direct_lambda_sets::setOf(g, f.unit, m.node(id).a);
                set_off = off;
                set_len = len;
            }
        }
        let leaving = checkLeaving(g, f, callee, id, set_off, set_len);
        if leaving != Error.none { return neverVal(), leaving; }
    }
    let mcerr = materializeVal(g, f, callee);
    if mcerr != Error.none { return neverVal(), mcerr; }
    let maerr = materializeVal(g, f, argument);
    if maerr != Error.none { return neverVal(), maerr; }
    lget(g, w(g, callee, 1));
    push(g, argument);
    lget(g, w(g, callee, 0));
    let signature, error = g.closureSignature(arrow.a, arrow.b);
    if error != Error.none { return neverVal(), g.typeFailure(m, id); }
    if is_tail && f.assoc_tco_local == 0xffffffff && ordinaryReturnABI(g, f) && squid_direct_writer::tailCallsEnabled() && !g.s.instances[f.instance_id].inferring &&
        arrow.b == g.s.instances[f.instance_id].result &&
        g.s.instances[f.instance_id].result != wasmty::never {
        reportDecision(g, f, id, "dispatch", "declined", "indirect");
        opIndex(g, OP_return_call_indirect, signature);
        uleb(g, 0);
        f.emitted_return_call = true;
        f.checked_elems_len = 0;
        return neverVal(), Error.none;
    }
    reportDecision(g, f, id, "dispatch", "declined", "indirect");
    // The slot may select an operation with an aborting handler, even
    // when its public signature says nothing about Abort.
    if g.s.rt.abort_pending != 0 { f.abort_sources += 1; }
    opIndex(g, OP_call_indirect, signature);
    uleb(g, 0);
    invalidateClosureCall(g, f, arrow.a, argument);
    let value, receive_error = received(g, f, arrow.b, id);
    if receive_error == Error.none && tagOf(g, value.ty) == wasmty::Tag.view {
        let known = findKnownClosure(f, w(g, callee, 0), w(g, callee, 1));
        if known >= 0 && f.known_closures[known].kind == known_closure_host_view {
            recordViewMem(f, w(g, value, 0), 1);
        }
    }
    return value, receive_error;
}
// A bound method can return a polymorphic function. Its receiver and
// supplied arguments need not determine the remaining type variables
// (e.g. the accumulator of a returned stream). Use the checked result
// when available, just as for a qualified call to the same function.
fn methodCallee(g: Generator&, f: Fn&, target: BindingRef, arguments: Vals, id: u32) -> Ty, Error {
    let m .= g.units[f.unit - 1];
    let result, known = lowerInEnv(g, m, m.typeOf(id), f.env);
    if known && tagOf(g, result) == wasmty::Tag.function {
        return curried(g, arguments, result);
    }
    return calleeOf(g, f, target, arguments, id);
}

// The function that `id` names, if it takes `count` arguments, and its type here. A function
// with evidence keeps no known closures, because they could be used where other evidence
// holds. An application of the name itself still knows its target: `x |> Word.from_word`.
fn namedHead(g: Generator&, f: Fn&, id: u32, count: i64) -> BindingRef, Ty, bool {
    let none = BindingRef { 0, 0 };
    let m .= g.units[f.unit - 1];
    if m.node(id).tag != core::Tag.reference { return none, 0, false; }
    let target = g.resolve(m, m.reference(id));
    if !g.hasUnit(target.unit) { return none, 0, false; }
    let tm .= g.units[target.unit - 1];
    if target.binding == 0 || target.binding >= (tm.bindings.len as u32) || tm.binding(target.binding).kind != iface::Kind.global { return none, 0, false; }
    let body .= tm.body(target.binding);
    if !body || !body.is_function || tm.bodyParameters(body).len != count { return none, 0, false; }
    let ty, known = lowerInEnv(g, m, m.typeOf(id), f.env);
    return target, ty, known && g.types.concrete(ty, 0);
}

// Match a 2-param pure unwrap-or helper: `case p1 of $Ok x => x; $Err _ => p0`.
fn matchUnwrapOrTarget(g: Generator&, target: BindingRef) -> bool, u32, BindingRef {
    let none = BindingRef { 0, 0 };
    if !g.hasUnit(target.unit) { return false, 0, none; }
    let resolved = followAliasTarget(g, target);
    if !g.hasUnit(resolved.unit) { return false, 0, none; }
    let tm .= g.units[resolved.unit - 1];
    let body .= tm.body(resolved.binding);
    if !body || !body.is_function || body.runtime ||
        ast::isNoInlineHint(tm.binding(resolved.binding).capability_parameters.inline_hint) {
        return false, 0, none;
    }
    let params = tm.bodyParameters(body);
    if params.len != 2 || params[0].binding == 0 || params[1].binding == 0 { return false, 0, none; }
    let root = unwrapSingleBody(tm, body.root);
    if root == 0 || tm.node(root).tag != core::Tag.match_ { return false, 0, none; }
    let inputs = tm.matchInputs(root);
    let arms = tm.matchArms(root);
    if inputs.len != 1 || arms.len != 2 || localRef(tm, inputs[0]) != params[1].binding { return false, 0, none; }
    if arms[0].guard_ != 0 || arms[1].guard_ != 0 { return false, 0, none; }
    var ok_tag: u32 = 0;
    var fb_tag: u32 = 0;
    var has_ok = false;
    var has_fb = false;
    var has_fb_tag = false;
    for arm, arm_idx in arms {
        let rows = tm.armRows(arm);
        if rows.len != 1 { return false, 0, none; }
        let rp = tm.rowPatterns(rows[0]);
        if rp.len != 1 { return false, 0, none; }
        let pat = tm.pattern(rp[0]);
        let ab = unwrapSingleBody(tm, arm.body);
        if ab == 0 { return false, 0, none; }
        if pat.tag == core::PatternTag.constructor && pat.b != 0 {
            let sub = tm.pattern(pat.b);
            if sub.tag == core::PatternTag.bind && sub.a != 0 && localRef(tm, ab) == sub.a {
                ok_tag = tm.constructor(pat.a).tag;
                has_ok = true;
                continue;
            }
            if sub.tag == core::PatternTag.wildcard &&
                localRef(tm, ab) == params[0].binding {
                fb_tag = tm.constructor(pat.a).tag;
                has_fb = true;
                has_fb_tag = true;
                continue;
            }
        } else if pat.tag == core::PatternTag.constructor &&
            localRef(tm, ab) == params[0].binding {
            fb_tag = tm.constructor(pat.a).tag;
            has_fb = true;
            has_fb_tag = true;
            continue;
        } else if pat.tag == core::PatternTag.wildcard &&
            arm_idx == 1 && localRef(tm, ab) == params[0].binding {
            has_fb = true;
            continue;
        }
        return false, 0, none;
    }
    if !has_ok || !has_fb { return false, 0, none; }
    if has_fb_tag && fb_tag == ok_tag { return false, 0, none; }
    return true, ok_tag, resolved;
}

// Conservative check that `node` has zero traps, zero side effects, zero invariant checks,
// and cannot observe any mutation performed while evaluating `cand_node`.
recursive fn isPureNonTrappingFallback(g: Generator&, f: const Fn&, m: const Module&, node: u32, budget: i64&) -> bool {
    if node == 0 || budget <= 0 { return false; }
    budget -= 1;
    let nt, nok = lowerInEnv(g, m, m.typeOf(node), f.env);
    if !nok || g.types.isDomain(nt) || invariantOwner(g, nt).unit != 0 { return false; }
    let n = m.node(node);
    match n.tag {
        constant => { return true; },
        array => {
            let ch = m.children(node);
            if ch.len > 64 { return false; }
            for c in ch {
                if !isPureNonTrappingFallback(g, f, m, c, budget) { return false; }
            }
            return true;
        },
        record, product => {
            for c in m.children(node) {
                if !isPureNonTrappingFallback(g, f, m, c, budget) { return false; }
            }
            return true;
        },
        construct => {
            if n.b != 0 && !isPureNonTrappingFallback(g, f, m, n.b, budget) { return false; }
            return true;
        },
        _ => { return false; },
    }
}

// Match `@array.length param`, `@storage.length param`, or a 1-arg wrapper forwarding to one.
fn matchLengthForwarder(g: Generator&, m: const Module&, node: u32, param_b: u32) -> bool, bool, BindingRef, BindingRef {
    let none = BindingRef { 0, 0 };
    let n = m.node(node);
    if n.tag == core::Tag.array_op && m.arrayOperation(node) == collections::Op.length {
        let ch = m.children(node);
        if ch.len == 1 && localRef(m, ch[0]) == param_b { return true, false, none, none; }
        return false, false, none, none;
    }
    if n.tag == core::Tag.storage {
        let sop, sok = ops::opFromCode(n.c);
        let ch = m.children(node);
        if sok == squid_error::Error.none && sop == ops::Op.length && ch.len == 1 && localRef(m, ch[0]) == param_b {
            return true, true, none, none;
        }
        return false, false, none, none;
    }
    var orig = none;
    if n.tag == core::Tag.call {
        let ci = m.call(node);
        if ci.arguments.len != 1 || localRef(m, ci.arguments[0]) != param_b { return false, false, none, none; }
        orig = g.resolve(m, ci.target);
    } else if n.tag == core::Tag.apply && m.node(n.a).tag == core::Tag.reference && localRef(m, n.b) == param_b {
        orig = g.resolve(m, m.reference(n.a));
    } else if n.tag == core::Tag.associated && n.op == core::Op.none && n.b == 0 && localRef(m, n.a) == param_b {
        let sp = m.fieldSpelling(n.c);
        if !sp.present || sp.value != "length" { return false, false, none, none; }
        var rtid = m.typeOf(n.a);
        if rtid != 0 && m.types.node(rtid).tag == types::Tag.usage { rtid = m.types.node(rtid).a; }
        if rtid != 0 && m.types.node(rtid).tag == types::Tag.array { return true, false, none, none; }
        return false, false, none, none;
    } else {
        return false, false, none, none;
    }
    if !g.hasUnit(orig.unit) { return false, false, none, none; }
    let res = followAliasTarget(g, orig);
    if !g.hasUnit(res.unit) { return false, false, none, none; }
    let tm .= g.units[res.unit - 1];
    let body .= tm.body(res.binding);
    if !body || !body.is_function || body.runtime ||
        ast::isNoInlineHint(tm.binding(res.binding).capability_parameters.inline_hint) {
        return false, false, none, none;
    }
    let params = tm.bodyParameters(body);
    if params.len != 1 || params[0].binding == 0 { return false, false, none, none; }
    let root = scratchReturned(tm, unwrapSingleBody(tm, body.root));
    if root == 0 { return false, false, none, none; }
    let rn = tm.node(root);
    if rn.tag == core::Tag.array_op && tm.arrayOperation(root) == collections::Op.length {
        let ch = tm.children(root);
        if ch.len == 1 && localRef(tm, ch[0]) == params[0].binding { return true, false, orig, res; }
    } else if rn.tag == core::Tag.storage {
        let sop, sok = ops::opFromCode(rn.c);
        let ch = tm.children(root);
        if sok == squid_error::Error.none && sop == ops::Op.length && ch.len == 1 && localRef(tm, ch[0]) == params[0].binding {
            return true, true, orig, res;
        }
    }
    return false, false, none, none;
}

// Match `Array.get` / `View.get`: `if p1 < len(p0): return $Ok (read p0 p1); return $None`.
fn matchCheckedGetTarget(g: Generator&, target: BindingRef, ok_tag: u32) -> bool, bool, BindingRef, BindingRef, BindingRef {
    let none = BindingRef { 0, 0 };
    if !g.hasUnit(target.unit) { return false, false, none, none, none; }
    let resolved = followAliasTarget(g, target);
    if !g.hasUnit(resolved.unit) { return false, false, none, none, none; }
    let tm .= g.units[resolved.unit - 1];
    let body .= tm.body(resolved.binding);
    if !body || !body.is_function || body.runtime ||
        ast::isNoInlineHint(tm.binding(resolved.binding).capability_parameters.inline_hint) {
        return false, false, none, none, none;
    }
    let params = tm.bodyParameters(body);
    if params.len != 2 || params[0].binding == 0 || params[1].binding == 0 {
        return false, false, none, none, none;
    }
    let p0 = params[0].binding;
    let p1 = params[1].binding;
    let root = forwardingRoot(tm, body.root);
    if root == 0 { return false, false, none, none, none; }
    let rn = tm.node(root);
    var cond_id: u32 = 0;
    var then_val: u32 = 0;
    var else_val: u32 = 0;
    if rn.tag == core::Tag.if_value {
        cond_id = rn.a;
        then_val = unwrapSingleBody(tm, rn.b);
        else_val = unwrapSingleBody(tm, rn.c);
    } else if rn.tag == core::Tag.suite || rn.tag == core::Tag.block_ {
        let stmts = tm.children(root);
        if stmts.len != 2 { return false, false, none, none, none; }
        let s0 = tm.node(stmts[0]);
        if s0.tag != core::Tag.if_stmt || s0.c != 0 { return false, false, none, none, none; }
        cond_id = s0.a;
        let tb = unwrapSingleBody(tm, s0.b);
        if tb == 0 { return false, false, none, none, none; }
        let tbn = tm.node(tb);
        if tbn.tag == core::Tag.return_ {
            then_val = unwrapSingleBody(tm, tbn.a);
        } else if (tbn.tag == core::Tag.suite || tbn.tag == core::Tag.block_) && tm.children(tb).len == 2 {
            let tc = tm.children(tb);
            let b0 = tm.node(tc[0]);
            let r1 = tm.node(tc[1]);
            if b0.tag == core::Tag.bind && b0.c < 2 && r1.tag == core::Tag.return_ {
                let rv = unwrapSingleBody(tm, r1.a);
                if rv != 0 && tm.node(rv).tag == core::Tag.construct && tm.node(rv).b != 0 &&
                    localRef(tm, tm.node(rv).b) == b0.a && tm.constructor(tm.node(rv).a).tag == ok_tag {
                    // Temporarily store the bound read node in `then_val` via `tc[0]`; handled below.
                    then_val = tc[0];
                }
            }
        }
        if then_val == 0 { return false, false, none, none, none; }
        let s1 = tm.node(stmts[1]);
        else_val = if s1.tag == core::Tag.return_ { unwrapSingleBody(tm, s1.a) } else { unwrapSingleBody(tm, stmts[1]) };
    } else {
        return false, false, none, none, none;
    }
    if cond_id == 0 || then_val == 0 || else_val == 0 { return false, false, none, none, none; }
    let cn = tm.node(cond_id);
    if cn.tag != core::Tag.scalar && !(cn.tag == core::Tag.associated && cn.op != core::Op.none) {
        return false, false, none, none, none;
    }
    var len_ok = false;
    var is_view = false;
    var len_orig = none;
    var len_res = none;
    if cn.op == core::Op.less && localRef(tm, cn.a) == p1 {
        len_ok, is_view, len_orig, len_res = matchLengthForwarder(g, tm, cn.b, p0);
    } else if cn.op == core::Op.greater && localRef(tm, cn.b) == p1 {
        len_ok, is_view, len_orig, len_res = matchLengthForwarder(g, tm, cn.a, p0);
    }
    if !len_ok { return false, false, none, none, none; }
    let tn = tm.node(then_val);
    var read_id: u32 = 0;
    if tn.tag == core::Tag.bind {
        read_id = unwrapSingleBody(tm, tn.b);
    } else {
        if tn.tag != core::Tag.construct || tn.b == 0 || tm.constructor(tn.a).tag != ok_tag {
            return false, false, none, none, none;
        }
        read_id = unwrapSingleBody(tm, tn.b);
    }
    if read_id == 0 { return false, false, none, none, none; }
    let read_n = tm.node(read_id);
    if !is_view {
        if read_n.tag != core::Tag.array_op || tm.arrayOperation(read_id) != collections::Op.get {
            return false, false, none, none, none;
        }
        let ch = tm.children(read_id);
        if ch.len != 2 || localRef(tm, ch[0]) != p0 || localRef(tm, ch[1]) != p1 {
            return false, false, none, none, none;
        }
    } else {
        if read_n.tag != core::Tag.storage { return false, false, none, none, none; }
        let sop, sok = ops::opFromCode(read_n.c);
        let ch = tm.children(read_id);
        if sok != squid_error::Error.none || sop != ops::Op.read || ch.len != 2 ||
            localRef(tm, ch[0]) != p0 || localRef(tm, ch[1]) != p1 {
            return false, false, none, none, none;
        }
    }
    let en = tm.node(else_val);
    if en.tag != core::Tag.construct || en.b != 0 || tm.constructor(en.a).tag == ok_tag {
        return false, false, none, none, none;
    }
    return true, is_view, resolved, len_orig, len_res;
}

// Match an `Array.get` / `View.get` call expression (direct call, method syntax, or curried apply).
fn matchCheckedGetCall(g: Generator&, f: const Fn&, m: const Module&, cand_id: u32, ok_tag: u32) -> bool, bool, u32, u32, BindingRef, BindingRef, BindingRef, BindingRef {
    let none = BindingRef { 0, 0 };
    if cand_id == 0 { return false, false, 0, 0, none, none, none, none; }
    let n = m.node(cand_id);
    var get_orig = none;
    var container_id: u32 = 0;
    var index_id: u32 = 0;
    if n.tag == core::Tag.call {
        let ci = m.call(cand_id);
        if ci.arguments.len != 2 { return false, false, 0, 0, none, none, none, none; }
        get_orig = g.resolve(m, ci.target);
        container_id = ci.arguments[0];
        index_id = ci.arguments[1];
    } else if n.tag == core::Tag.apply {
        let inner = m.node(n.a);
        if inner.tag == core::Tag.project {
            container_id = inner.a;
            index_id = n.b;
            let cty, cok = lowerInEnv(g, m, m.typeOf(container_id), f.env);
            if !cok || (tagOf(g, cty) != wasmty::Tag.array && tagOf(g, cty) != wasmty::Tag.view) {
                return false, false, 0, 0, none, none, none, none;
            }
            let identity, known = g.receiverIdentity(cty);
            if !known { return false, false, 0, 0, none, none, none, none; }
            let method, found = g.dispatchTarget(m, identity, m.projection(inner.b).field, types::Operator.none);
            if !found { return false, false, 0, 0, none, none, none, none; }
            get_orig = method;
        } else if inner.tag == core::Tag.call {
            let ci = m.call(n.a);
            if ci.arguments.len != 1 { return false, false, 0, 0, none, none, none, none; }
            get_orig = g.resolve(m, ci.target);
            container_id = ci.arguments[0];
            index_id = n.b;
        } else if inner.tag == core::Tag.apply && m.node(inner.a).tag == core::Tag.reference {
            get_orig = g.resolve(m, m.reference(inner.a));
            container_id = inner.b;
            index_id = n.b;
        } else {
            return false, false, 0, 0, none, none, none, none;
        }
    } else if n.tag == core::Tag.associated && n.op == core::Op.none && n.b != 0 {
        container_id = n.a;
        index_id = n.b;
        let cty, cok = lowerInEnv(g, m, m.typeOf(container_id), f.env);
        if !cok || (tagOf(g, cty) != wasmty::Tag.array && tagOf(g, cty) != wasmty::Tag.view) {
            return false, false, 0, 0, none, none, none, none;
        }
        let identity, known = g.receiverIdentity(cty);
        if !known { return false, false, 0, 0, none, none, none, none; }
        let method, found = g.dispatchTarget(m, identity, n.c, types::Operator.none);
        if !found { return false, false, 0, 0, none, none, none, none; }
        get_orig = method;
    } else {
        return false, false, 0, 0, none, none, none, none;
    }
    if get_orig.unit == 0 || isColdBindingTarget(g, get_orig) {
        return false, false, 0, 0, none, none, none, none;
    }
    let ok, is_view, get_res, len_orig, len_res = matchCheckedGetTarget(g, get_orig, ok_tag);
    if !ok { return false, false, 0, 0, none, none, none, none; }
    return true, is_view, container_id, index_id, get_orig, get_res, len_orig, len_res;
}

// Evaluate `candidate` BEFORE `fallback` and skip `fallback` on `$Just`/`$Ok`,
// eliminating dead `#[]` / literal allocations and `runtime.release` inside hot loops.
recursive fn tryLazyUnwrapOr(g: Generator&, f: Fn&, target: BindingRef, fallback_id: u32, cand_id: u32, id: u32, elide_nan: bool) -> Val, bool, Error {
    let matched, ok_tag, resolved = matchUnwrapOrTarget(g, target);
    if !matched { return neverVal(), false, Error.none; }
    let m .= g.units[f.unit - 1];
    var fbud: i64 = 64;
    if !isPureNonTrappingFallback(g, f, m, fallback_id, fbud) { return neverVal(), false, Error.none; }
    let cand_ty, cand_ok = lowerInEnv(g, m, m.typeOf(cand_id), f.env);
    if !cand_ok || tagOf(g, cand_ty) != wasmty::Tag.nominal { return neverVal(), false, Error.none; }
    let cases, cerr = g.types.variants(cand_ty);
    if cerr != Error.none || cases.len != 2 { return neverVal(), false, Error.none; }
    let pos, perr = variantPosition(g, f, cases, ok_tag, id);
    if perr != Error.none { g.dropFailure(); return neverVal(), false, Error.none; }
    let payload_ty = g.types.variant_payloads[cases.payloads + pos];
    let res_ty, res_ok = lowerInEnv(g, m, m.typeOf(id), f.env);
    let out_ty = if res_ok && res_ty != wasmty::never { res_ty } else { payload_ty };
    if out_ty != payload_ty { return neverVal(), false, Error.none; }
    // Fuse `Array.get` / `View.get` + `Maybe.unwrap_or` into a single bounds check
    // (or zero branches when `idx < len` is already proven), skipping `Maybe` materialization.
    let get_ok, is_view, container_id, index_id, get_orig, get_res, len_orig, len_res =
        matchCheckedGetCall(g, f, m, cand_id, ok_tag);
    if get_ok {
        let cty, cok = lowerInEnv(g, m, m.typeOf(container_id), f.env);
        let ity, iok = lowerInEnv(g, m, m.typeOf(index_id), f.env);
        var fuse_ready = cok && iok && tagOf(g, ity) == wasmty::Tag.u32_ &&
            tagOf(g, cty) == (if is_view { wasmty::Tag.view } else { wasmty::Tag.array });
        if fuse_ready {
            let ety, eerr = elementOf(g, f, cty, id);
            if eerr != Error.none { g.dropFailure(); fuse_ready = false; }
            else if ety != out_ty { fuse_ready = false; }
        }
        if fuse_ready && !is_view {
            let _, is_rd = tryResolveRodata(g, f, container_id);
            if is_rd { fuse_ready = false; }
        }
        if fuse_ready {
            var da_idx: i64 = if !is_view { findDirectArray(f, localRef(m, container_id)) } else { -1 };
            var container_val = neverVal();
            if da_idx < 0 {
                let cv, cerr2 = expr(g, f, container_id);
                if cerr2 != Error.none { return cv, true, cerr2; }
                if cv.ty == wasmty::never { return neverVal(), true, Error.none; }
                container_val = cv;
                if !is_view { da_idx = findDirectArrayBySlot(f, w(g, container_val, 0)); }
            }
            let idx_val, ierr = expr(g, f, index_id);
            if ierr != Error.none { return idx_val, true, ierr; }
            if idx_val.ty == wasmty::never { return neverVal(), true, Error.none; }
            let idx_loc, ilerr = scalarLocal(g, f, idx_val, id);
            if ilerr != Error.none { return neverVal(), true, ilerr; }
            var len_loc: u32 = 0;
            if is_view {
                // Preserves lazy view semantics: no generation check when `idx >= vlen`.
                len_loc = w(g, container_val, 3);
            } else if da_idx >= 0 {
                len_loc = directArrayLength(g, f, f.direct_arrays[da_idx]);
            } else {
                let _, arr_len = ensureCheckedArray(g, f, container_val);
                len_loc = arr_len;
            }
            var always_in_bounds = findCheckedBound(f, idx_loc, len_loc) >= 0;
            if !always_in_bounds && f.checked_range.end_local != 0xffffffff && idx_loc == f.checked_range.index {
                if len_loc == f.checked_range.end_local || provesUnsignedLe(f, f.checked_range.end_local, len_loc) {
                    always_in_bounds = true;
                }
            }
            if resolved != target { let _ = recordAliasChain(g, target); }
            g.recordInlined(resolved.unit, resolved.binding);
            if get_res != get_orig { let _ = recordAliasChain(g, get_orig); }
            g.recordInlined(get_res.unit, get_res.binding);
            if len_res.unit != 0 {
                if len_res != len_orig { let _ = recordAliasChain(g, len_orig); }
                g.recordInlined(len_res.unit, len_res.binding);
            }
            if always_in_bounds {
                if da_idx >= 0 {
                    let dv, derr = emitDirectArrayRead(g, f, f.direct_arrays[da_idx], idx_loc, id, true);
                    return dv, true, derr;
                }
                let rv, rerr2 = readElement(g, f, container_val, idx_loc, id, m.typeOf(container_id), true, !is_view);
                return rv, true, rerr2;
            }
            let result, rerr = fresh(g, f, out_ty, id);
            if rerr != Error.none { return result, true, rerr; }
            lget(g, idx_loc);
            lget(g, len_loc);
            op(g, OP_i32_lt_u);
            let ok_if = open(g, f, OP_if_);
            recordCheckedBound(f, idx_loc, len_loc);
            var elem_val = neverVal();
            var eerr2 = Error.none;
            if da_idx >= 0 {
                elem_val, eerr2 = emitDirectArrayRead(g, f, f.direct_arrays[da_idx], idx_loc, id, true);
            } else {
                // Pass `proven_index = !is_view`: arrays skip redundant bounds; views skip
                // `idx >= vlen` via `checked_bounds` while still preserving `ensureViewExtent`.
                elem_val, eerr2 = readElement(g, f, container_val, idx_loc, id, m.typeOf(container_id), true, !is_view);
            }
            if eerr2 != Error.none { return neverVal(), true, eerr2; }
            let c1 = copy(g, f, elem_val, result, id);
            if c1 != Error.none { return neverVal(), true, c1; }
            popCheckedArraysAt(f, ok_if);
            op(g, OP_else_);
            if elide_nan { f.elide_f32_nan_node = fallback_id; }
            let fb_val, fberr = expr(g, f, fallback_id);
            f.elide_f32_nan_node = 0;
            if fberr != Error.none { return neverVal(), true, fberr; }
            let c2 = copy(g, f, fb_val, result, id);
            if c2 != Error.none { return neverVal(), true, c2; }
            close(g, f);
            return result, true, Error.none;
        }
    }
    let cand_val, eval_err = expr(g, f, cand_id);
    if eval_err != Error.none { return cand_val, true, eval_err; }
    if cand_val.ty == wasmty::never { return neverVal(), true, Error.none; }
    let result, rerr = fresh(g, f, out_ty, id);
    if rerr != Error.none { return result, true, rerr; }
    let terr = emitValueTag(g, f, cand_val, id);
    if terr != Error.none { return neverVal(), true, terr; }
    i32Const(g, ok_tag);
    op(g, OP_i32_eq);
    let ok_if = open(g, f, OP_if_);
    let payload, uerr = unwrapVariant(g, f, cand_val, ok_tag, id);
    if uerr != Error.none { return neverVal(), true, uerr; }
    let c1 = copy(g, f, payload, result, id);
    if c1 != Error.none { return neverVal(), true, c1; }
    popCheckedArraysAt(f, ok_if);
    op(g, OP_else_);
    if elide_nan { f.elide_f32_nan_node = fallback_id; }
    let fb_val, fberr = expr(g, f, fallback_id);
    f.elide_f32_nan_node = 0;
    if fberr != Error.none { return neverVal(), true, fberr; }
    let c2 = copy(g, f, fb_val, result, id);
    if c2 != Error.none { return neverVal(), true, c2; }
    close(g, f);
    if resolved != target { let _ = recordAliasChain(g, target); }
    g.recordInlined(resolved.unit, resolved.binding);
    return result, true, Error.none;
}

// Conservative check that `node` is pure (zero effects/panics/unknown calls) and
// never references `out_b` (so it cannot observe `out_b`'s prior length or contents).
recursive fn isPureExprNoOut(g: Generator&, m: const Module&, node: u32, out_b: u32, budget: i64&) -> bool {
    if node == 0 { return true; }
    if budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(node);
    match n.tag {
        constant => { return true; },
        reference => {
            let r = m.reference(node);
            if (r.unit == 0 || r.unit == m.unit) && r.binding == out_b { return false; }
            return isCoreScalar(m, node) || isConstScalarArrayRef(g, m, node);
        },
        scalar, logical, associated => {
            if n.tag == core::Tag.associated && n.op == core::Op.none { return false; }
            return isPureExprNoOut(g, m, n.a, out_b, budget) && isPureExprNoOut(g, m, n.b, out_b, budget);
        },
        project => {
            let rt = m.types.node(m.typeOf(n.a)).tag;
            if !types::isNumeric(rt) && rt != types::Tag.boolean { return false; }
            return isPureScalarProject(g, m, node) && isPureExprNoOut(g, m, n.a, out_b, budget);
        },
        array_op => {
            if m.arrayOperation(node) != collections::Op.get { return false; }
            let ch = m.children(node);
            if ch.len != 2 || !isConstScalarArrayRef(g, m, ch[0]) { return false; }
            return isPureExprNoOut(g, m, ch[1], out_b, budget);
        },
        array => {
            let ch = m.children(node);
            if ch.len > 64 { return false; }
            for c in ch {
                if !isPureExprNoOut(g, m, c, out_b, budget) { return false; }
            }
            return true;
        },
        if_value => {
            return isPureExprNoOut(g, m, n.a, out_b, budget) &&
                isPureExprNoOut(g, m, n.b, out_b, budget) &&
                isPureExprNoOut(g, m, n.c, out_b, budget);
        },
        _ => { return false; },
    }
}

// Check that `expr_id` returns `out_b` with only pure append/reserve mutations
// (so `expr_id(out)` is observationally identical to `out.extend (expr_id #[])`).
recursive fn isAppendExprOn(g: Generator&, m: const Module&, expr_id: u32, out_b: u32, depth: i64, budget: i64&) -> bool {
    if expr_id == 0 || budget <= 0 { return false; }
    budget -= 1;
    if localRef(m, expr_id) == out_b { return true; }
    let n = m.node(expr_id);
    if n.tag == core::Tag.storage {
        let sop, sok = ops::opFromCode(n.c);
        if sok != squid_error::Error.none { return false; }
        let ch = m.children(expr_id);
        if (sop == ops::Op.push || sop == ops::Op.extend || sop == ops::Op.reserve) && ch.len == 2 &&
            localRef(m, ch[0]) == out_b {
            return isPureExprNoOut(g, m, ch[1], out_b, budget);
        }
        return false;
    }
    if n.tag == core::Tag.apply && m.node(n.a).tag == core::Tag.project {
        let pn = m.node(n.a);
        let sp = m.fieldSpelling(m.projection(pn.b).field);
        var recv_ty = m.typeOf(pn.a);
        if recv_ty != 0 && m.types.node(recv_ty).tag == types::Tag.usage { recv_ty = m.types.node(recv_ty).a; }
        if sp.present && localRef(m, pn.a) == out_b &&
            (sp.value == "push" || sp.value == "extend" || sp.value == "extend_view" || sp.value == "reserve") &&
            recv_ty != 0 && m.types.node(recv_ty).tag == types::Tag.array {
            return isPureExprNoOut(g, m, n.b, out_b, budget);
        }
        return false;
    }
    if n.tag == core::Tag.call {
        let ci = m.call(expr_id);
        if ci.arguments.len != 2 { return false; }
        let ct = followAliasTarget(g, g.resolve(m, ci.target));
        if !g.hasUnit(ct.unit) { return false; }
        let ctm .= g.units[ct.unit - 1];
        let cbody .= ctm.body(ct.binding);
        if !cbody || !cbody.is_function || cbody.runtime { return false; }
        if localRef(m, ci.arguments[0]) == out_b &&
            (forwardsStorageOp(ctm, cbody, ops::Op.push, 2) ||
             forwardsStorageOp(ctm, cbody, ops::Op.extend, 2) ||
             forwardsStorageOp(ctm, cbody, ops::Op.reserve, 2)) {
            return isPureExprNoOut(g, m, ci.arguments[1], out_b, budget);
        }
        if depth < 3 && localRef(m, ci.arguments[1]) == out_b &&
            isPureExprNoOut(g, m, ci.arguments[0], out_b, budget) {
            return isPureAppendOnlyHelper(g, ct, depth + 1, budget);
        }
    }
    return false;
}

recursive fn isAppendStmtOn(g: Generator&, m: const Module&, node: u32, out_b: u32, is_tail: bool, depth: i64, budget: i64&) -> bool {
    if node == 0 || budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(node);
    match n.tag {
        suite, block_ => {
            let ch = m.children(node);
            if ch.len == 0 { return !is_tail; }
            var cur_out = out_b;
            for ci in 0..ch.len {
                let last = ci + 1 == ch.len;
                let cn = m.node(ch[ci]);
                if !last && cn.tag == core::Tag.bind && cn.c < 2 && cn.a != 0 {
                    let saved_bud = budget;
                    if isAppendExprOn(g, m, cn.b, cur_out, depth, budget) {
                        cur_out = cn.a;
                        continue;
                    }
                    budget = saved_bud;
                    if isPureExprNoOut(g, m, cn.b, cur_out, budget) {
                        continue;
                    }
                    return false;
                }
                if !isAppendStmtOn(g, m, ch[ci], cur_out, is_tail && last, depth, budget) { return false; }
            }
            return true;
        },
        bind => {
            if is_tail || n.c >= 2 || n.a == 0 { return false; }
            let saved_bud = budget;
            if isAppendExprOn(g, m, n.b, out_b, depth, budget) { return true; }
            budget = saved_bud;
            return isPureExprNoOut(g, m, n.b, out_b, budget);
        },
        return_ => {
            let inner = m.node(n.a);
            if inner.tag == core::Tag.block_ || inner.tag == core::Tag.suite {
                return isAppendStmtOn(g, m, n.a, out_b, true, depth, budget);
            }
            return isAppendExprOn(g, m, n.a, out_b, depth, budget);
        },
        if_stmt => {
            if !isPureExprNoOut(g, m, n.a, out_b, budget) { return false; }
            if !isAppendStmtOn(g, m, n.b, out_b, is_tail, depth, budget) { return false; }
            if n.c != 0 {
                if !isAppendStmtOn(g, m, n.c, out_b, is_tail, depth, budget) { return false; }
            } else if is_tail {
                return false;
            }
            return true;
        },
        if_value => {
            if !is_tail { return false; }
            return isPureExprNoOut(g, m, n.a, out_b, budget) &&
                isAppendStmtOn(g, m, n.b, out_b, true, depth, budget) &&
                isAppendStmtOn(g, m, n.c, out_b, true, depth, budget);
        },
        _ => {
            if is_tail { return isAppendExprOn(g, m, node, out_b, depth, budget); }
            return false;
        },
    }
}

recursive fn isPureAppendOnlyHelper(g: Generator&, target: BindingRef, depth: i64, budget: i64&) -> bool {
    if depth > 3 || !g.hasUnit(target.unit) { return false; }
    let resolved = followAliasTarget(g, target);
    if !g.hasUnit(resolved.unit) { return false; }
    let tm .= g.units[resolved.unit - 1];
    let body .= tm.body(resolved.binding);
    if !body || !body.is_function || body.runtime || body.exported || body.scheme.variables.len != 0 { return false; }
    let params = tm.bodyParameters(body);
    if params.len != 2 || params[0].binding == 0 || params[1].binding == 0 { return false; }
    return isAppendStmtOn(g, tm, body.root, params[1].binding, true, depth, budget);
}

// Match a 1-arg builder `f(x) => $String (append_fn x #[])` or `f(x) => append_fn x #[]`
// where `append_fn` is provably pure and append-only on its second argument, so
// `dst.extend_view (f x).as_bytes` appends directly into `dst` with zero temp buffer.
recursive fn matchBuilderToAppend(g: Generator&, target: BindingRef, expect_string: bool, depth: i64) -> BindingRef, bool {
    let none = BindingRef { 0, 0 };
    if depth > 3 || !g.hasUnit(target.unit) { return none, false; }
    let resolved = followAliasTarget(g, target);
    if !g.hasUnit(resolved.unit) { return none, false; }
    let tm .= g.units[resolved.unit - 1];
    let body .= tm.body(resolved.binding);
    if !body || !body.is_function || body.runtime || body.scheme.variables.len != 0 ||
        ast::isNoInlineHint(tm.binding(resolved.binding).capability_parameters.inline_hint) {
        return none, false;
    }
    let params = tm.bodyParameters(body);
    if params.len != 1 || params[0].binding == 0 { return none, false; }
    var root = scratchReturned(tm, unwrapSingleBody(tm, body.root));
    if root == 0 { return none, false; }
    // Peel single-arg forwarding wrapper (e.g., `string.from_u32 -> String.from_u32`).
    let rn = tm.node(root);
    var fwd_target = BindingRef { 0, 0 };
    if rn.tag == core::Tag.call {
        let ci = tm.call(root);
        if ci.arguments.len == 1 && localRef(tm, ci.arguments[0]) == params[0].binding {
            fwd_target = g.resolve(tm, ci.target);
        }
    } else if rn.tag == core::Tag.apply && tm.node(rn.a).tag == core::Tag.reference &&
        localRef(tm, rn.b) == params[0].binding {
        fwd_target = g.resolve(tm, tm.reference(rn.a));
    }
    if fwd_target.unit != 0 {
        let app, ok = matchBuilderToAppend(g, fwd_target, expect_string, depth + 1);
        if ok {
            if resolved != target { let _ = recordAliasChain(g, target); }
            g.recordInlined(resolved.unit, resolved.binding);
            return app, true;
        }
        return none, false;
    }
    // Peel `$String (...)` when invoked through `.as_bytes`; otherwise expect raw `#[U8]`.
    if rn.tag == core::Tag.construct {
        if !expect_string || rn.b == 0 { return none, false; }
        root = unwrapSingleBody(tm, rn.b);
    } else if expect_string {
        return none, false;
    }
    let call_node = tm.node(root);
    var app_target = BindingRef { 0, 0 };
    var seed_id: u32 = 0;
    if call_node.tag == core::Tag.call {
        let ci = tm.call(root);
        if ci.arguments.len == 2 && localRef(tm, ci.arguments[0]) == params[0].binding {
            app_target = g.resolve(tm, ci.target);
            seed_id = ci.arguments[1];
        }
    } else if call_node.tag == core::Tag.apply && tm.node(call_node.a).tag == core::Tag.apply &&
        tm.node(tm.node(call_node.a).a).tag == core::Tag.reference &&
        localRef(tm, tm.node(call_node.a).b) == params[0].binding {
        app_target = g.resolve(tm, tm.reference(tm.node(call_node.a).a));
        seed_id = call_node.b;
    }
    if seed_id == 0 || app_target.unit == 0 { return none, false; }
    let seed = tm.node(seed_id);
    var seed_ok = seed.tag == core::Tag.array && tm.children(seed_id).len == 0;
    if !seed_ok && seed.tag == core::Tag.storage {
        let sop, sok = ops::opFromCode(seed.c);
        let sch = tm.children(seed_id);
        if sok == squid_error::Error.none && sop == ops::Op.with_capacity && sch.len == 1 &&
            tm.node(sch[0]).tag == core::Tag.constant && tm.node(sch[0]).a <= 64 {
            seed_ok = true;
        }
    }
    if !seed_ok && seed.tag == core::Tag.call {
        let sci = tm.call(seed_id);
        if sci.arguments.len == 1 && tm.node(sci.arguments[0]).tag == core::Tag.constant && tm.node(sci.arguments[0]).a <= 64 {
            let stgt = followAliasTarget(g, g.resolve(tm, sci.target));
            if g.hasUnit(stgt.unit) {
                let stm .= g.units[stgt.unit - 1];
                let sbody .= stm.body(stgt.binding);
                if sbody && forwardsStorageOp(stm, sbody, ops::Op.with_capacity, 1) { seed_ok = true; }
            }
        }
    }
    if !seed_ok && seed.tag == core::Tag.apply && tm.node(seed.a).tag == core::Tag.reference &&
        tm.node(seed.b).tag == core::Tag.constant && tm.node(seed.b).a <= 64 {
        let stgt = followAliasTarget(g, g.resolve(tm, tm.reference(seed.a)));
        if g.hasUnit(stgt.unit) {
            let stm .= g.units[stgt.unit - 1];
            let sbody .= stm.body(stgt.binding);
            if sbody && forwardsStorageOp(stm, sbody, ops::Op.with_capacity, 1) { seed_ok = true; }
        }
    }
    if !seed_ok { return none, false; }
    var abud: i64 = 4096;
    if !isPureAppendOnlyHelper(g, app_target, 0, abud) { return none, false; }
    if resolved != target { let _ = recordAliasChain(g, target); }
    g.recordInlined(resolved.unit, resolved.binding);
    return app_target, true;
}

var builder_fuse_unit: u32 = 0;
var builder_fuse_node: u32 = 0;
var builder_fuse_self: u32 = 0;
var builder_fuse_app: BindingRef = BindingRef { 0, 0 };
var builder_fuse_arg: Val = Val {};

recursive fn emitFusedBuilderAppend(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let app_target = builder_fuse_app;
    let arg_val = builder_fuse_arg;
    let self_b = builder_fuse_self;
    builder_fuse_node = 0;
    let dst, ok = bindGet(g, f, self_b);
    if !ok { return neverVal(), g.fail(g.units[f.unit - 1], id, "missing fused builder self binding"); }
    let all_args = g.reserveVals(2);
    g.s.vals[all_args.start] = arg_val;
    g.s.vals[all_args.start + 1] = dst;
    let callee, cerr = calleeOf(g, f, app_target, all_args, id);
    if cerr != Error.none { return neverVal(), cerr; }
    let rest, rerr = restType(g, f, callee, 2, id);
    if rerr != Error.none { return neverVal(), rerr; }
    return callTarget(g, f, app_target, all_args, callee, rest, id);
}

// Match a 2-param wrapper `f (p: own P) (s: String|#[U8]|&[U8]): P` whose body is
// `p.<path> := self.extend_view s.as_bytes; return p` (or `self.extend s`).
fn matchFieldExtendWrapper(g: Generator&, resolved: BindingRef) -> bool, u32, u32, bool {
    if !g.hasUnit(resolved.unit) { return false, 0, 0, false; }
    let tm .= g.units[resolved.unit - 1];
    let body .= tm.body(resolved.binding);
    if !body || !body.is_function || body.runtime || body.exported ||
        body.scheme.variables.len != 0 || body.scheme.obligations.len != 0 ||
        ast::isNoInlineHint(tm.binding(resolved.binding).capability_parameters.inline_hint) {
        return false, 0, 0, false;
    }
    let params = tm.bodyParameters(body);
    if params.len != 2 || params[0].binding == 0 || params[1].binding == 0 { return false, 0, 0, false; }
    let body_id = unwrapSingleBody(tm, scratchReturned(tm, unwrapSingleBody(tm, body.root)));
    if body_id == 0 { return false, 0, 0, false; }
    let root = tm.node(body_id);
    if root.tag != core::Tag.suite && root.tag != core::Tag.block_ { return false, 0, 0, false; }
    let ch = tm.children(body_id);
    if ch.len != 2 { return false, 0, 0, false; }
    let st0 = unwrapSingleBody(tm, ch[0]);
    let s0 = tm.node(st0);
    var upd_id: u32 = 0;
    var ret_binding = params[0].binding;
    if s0.tag == core::Tag.update {
        upd_id = st0;
    } else if s0.tag == core::Tag.bind && s0.c < 2 && s0.a != 0 && tm.node(s0.b).tag == core::Tag.update {
        upd_id = s0.b;
        ret_binding = s0.a;
    } else {
        return false, 0, 0, false;
    }
    let ret_id = scratchReturned(tm, unwrapSingleBody(tm, ch[1]));
    if localRef(tm, ret_id) != ret_binding { return false, 0, 0, false; }
    let uinfo = tm.updateInfo(upd_id);
    if localRef(tm, uinfo.root) != params[0].binding || uinfo.self_binding == 0 || uinfo.value == 0 {
        return false, 0, 0, false;
    }
    // Selectors must not reference `params[1]` since `params[1]` is elided.
    var sel_bud: i64 = 64;
    for sel in tm.updateSelectors(upd_id) {
        if sel.kind == core::UpdateKind.index && !isPureExprNoOut(g, tm, sel.index, params[1].binding, sel_bud) {
            return false, 0, 0, false;
        }
    }
    let self_ty, self_ok = lowerInEnv(g, tm, tm.binding(uinfo.self_binding).ty, Env {});
    if !self_ok || tagOf(g, self_ty) != wasmty::Tag.array || g.types.arrayFrozen(self_ty) ||
        g.types.node(self_ty).a != wasmty::u8_ {
        return false, 0, 0, false;
    }
    let vn = tm.node(uinfo.value);
    var src_id: u32 = 0;
    if vn.tag == core::Tag.storage {
        let sop, sok = ops::opFromCode(vn.c);
        let vch = tm.children(uinfo.value);
        if sok == squid_error::Error.none && sop == ops::Op.extend && vch.len == 2 &&
            localRef(tm, vch[0]) == uinfo.self_binding {
            src_id = vch[1];
        }
    } else if vn.tag == core::Tag.apply && tm.node(vn.a).tag == core::Tag.project {
        let pn = tm.node(vn.a);
        let sp = tm.fieldSpelling(tm.projection(pn.b).field);
        if sp.present && (sp.value == "extend" || sp.value == "extend_view") &&
            localRef(tm, pn.a) == uinfo.self_binding {
            src_id = vn.b;
        }
    } else if vn.tag == core::Tag.call {
        let ci = tm.call(uinfo.value);
        if ci.arguments.len == 2 && localRef(tm, ci.arguments[0]) == uinfo.self_binding {
            let ct = followAliasTarget(g, g.resolve(tm, ci.target));
            if g.hasUnit(ct.unit) {
                let ctm .= g.units[ct.unit - 1];
                let cbody .= ctm.body(ct.binding);
                if cbody && forwardsStorageOp(ctm, cbody, ops::Op.extend, 2) { src_id = ci.arguments[1]; }
            }
        }
    }
    if src_id == 0 { return false, 0, 0, false; }
    let nf_tm = unitFn(tm.unit);
    let inner_s, inner_is_str = unwrapFixedExtendSource(g, nf_tm, tm, src_id, false);
    if localRef(tm, inner_s) != params[1].binding { return false, 0, 0, false; }
    return true, uinfo.value, uinfo.self_binding, inner_is_str;
}

recursive fn tryFieldExtendForwarder(
    g: Generator&,
    f: Fn&,
    target: BindingRef,
    resolved: BindingRef,
    first: u32,
    second: u32,
    id: u32,
    prepared: Val,
) -> Val, bool, Error {
    match g.s.instances[f.instance_id].key.kind { partial => { return neverVal(), false, Error.none; }, _ => {}, }
    if f.inline_depth >= 16 || f.inlining_targets_len >= f.inlining_targets.len { return neverVal(), false, Error.none; }
    for it in 0..f.inlining_targets_len {
        if f.inlining_targets[it] == resolved { return neverVal(), false, Error.none; }
    }
    let matched, fuse_node, fuse_self, inner_is_str = matchFieldExtendWrapper(g, resolved);
    if !matched { return neverVal(), false, Error.none; }
    let m .= g.units[f.unit - 1];
    let inner, caller_is_str = unwrapFixedExtendSource(g, f, m, second, false);
    let expect_str = inner_is_str || caller_is_str;
    let in_node = m.node(inner);
    var b_target = BindingRef { 0, 0 };
    var b_arg: u32 = 0;
    if in_node.tag == core::Tag.call {
        let bci = m.call(inner);
        if bci.arguments.len == 1 {
            b_target = g.resolve(m, bci.target);
            b_arg = bci.arguments[0];
        }
    } else if in_node.tag == core::Tag.apply && m.node(in_node.a).tag == core::Tag.reference {
        b_target = g.resolve(m, m.reference(in_node.a));
        b_arg = in_node.b;
    }
    if b_arg == 0 || b_target.unit == 0 { return neverVal(), false, Error.none; }
    let app_target, ok_app = matchBuilderToAppend(g, b_target, expect_str, 0);
    if !ok_app { return neverVal(), false, Error.none; }
    // Verify concrete monomorphic parameter and return types before evaluating arguments.
    let tm .= g.units[resolved.unit - 1];
    let tbody .= tm.body(resolved.binding);
    if !tbody { return neverVal(), false, Error.none; }
    let tparams = tm.bodyParameters(tbody);
    let p0_ty, p0_ok = lowerInEnv(g, tm, tparams[0].ty, Env {});
    let p1_ty, p1_ok = lowerInEnv(g, tm, tparams[1].ty, Env {});
    let ret_ty, ret_ok = lowerInEnv(g, m, m.typeOf(id), f.env);
    if !p0_ok || !p1_ok || !ret_ok || ret_ty == wasmty::never || tagOf(g, ret_ty) == wasmty::Tag.function {
        return neverVal(), false, Error.none;
    }
    let first_ty, f_ok = lowerInEnv(g, m, m.typeOf(first), f.env);
    let sec_ty, s_ok = lowerInEnv(g, m, m.typeOf(second), f.env);
    if !f_ok || !s_ok || first_ty != p0_ty || sec_ty != p1_ty { return neverVal(), false, Error.none; }
    let _, _ = unwrapFixedExtendSource(g, f, m, second, true);
    var dst_obj = prepared;
    if dst_obj.ty == wasmty::never {
        let dv, derr = expr(g, f, first);
        if derr != Error.none { return dv, true, derr; }
        if dv.ty == wasmty::never { return neverVal(), true, Error.none; }
        dst_obj = dv;
    }
    let arg_val, aerr = expr(g, f, b_arg);
    if aerr != Error.none { return arg_val, true, aerr; }
    if arg_val.ty == wasmty::never { return neverVal(), true, Error.none; }
    let dummy_p1, ferr = fresh(g, f, p1_ty, id);
    if ferr != Error.none { return neverVal(), true, ferr; }
    let all_args = g.reserveVals(2);
    g.s.vals[all_args.start] = dst_obj;
    g.s.vals[all_args.start + 1] = dummy_p1;
    let callee, cerr = calleeOf(g, f, resolved, all_args, id);
    if cerr != Error.none { return neverVal(), true, cerr; }
    let after, rerr = restType(g, f, callee, 2, id);
    if rerr != Error.none { return neverVal(), true, rerr; }
    let prev_u = builder_fuse_unit;
    let prev_n = builder_fuse_node;
    let prev_s = builder_fuse_self;
    let prev_a = builder_fuse_app;
    let prev_v = builder_fuse_arg;
    builder_fuse_unit = resolved.unit;
    builder_fuse_node = fuse_node;
    builder_fuse_self = fuse_self;
    builder_fuse_app = app_target;
    builder_fuse_arg = arg_val;
    let inlined, was_inlined, ierr = inlineSmall(g, f, resolved, all_args, callee, after, id, false, true);
    builder_fuse_unit = prev_u;
    builder_fuse_node = prev_n;
    builder_fuse_self = prev_s;
    builder_fuse_app = prev_a;
    builder_fuse_arg = prev_v;
    if ierr != Error.none { return neverVal(), true, ierr; }
    if was_inlined {
        if resolved != target { let _ = recordAliasChain(g, target); }
        g.recordInlined(resolved.unit, resolved.binding);
        return inlined, true, Error.none;
    }
    return neverVal(), true, g.fail(m, id, "fused field extend inline failed");
}

// Direct calls and methods may use the same path only when the resolved
// body forwards both arguments unchanged. A method has evaluated its receiver.
recursive fn tryExtendForwarder(g: Generator&, f: Fn&, target: BindingRef, first: u32, second: u32, id: u32, prepared: Val) -> Val, bool, Error {
    if !g.hasUnit(target.unit) { return neverVal(), false, Error.none; }
    let resolved = followAliasTarget(g, target);
    if !g.hasUnit(resolved.unit) { return neverVal(), false, Error.none; }
    let tm .= g.units[resolved.unit - 1];
    let body .= tm.body(resolved.binding);
    if !body || !forwardsStorageOp(tm, body, ops::Op.extend, 2) {
        return tryFieldExtendForwarder(g, f, target, resolved, first, second, id, prepared);
    }
    let value, handled, err = tryFixedExtend(g, f, first, second, id, prepared);
    if handled {
        if resolved != target { let _ = recordAliasChain(g, target); }
        g.recordInlined(resolved.unit, resolved.binding);
        return value, true, err;
    }
    // Builder-extend fusion: `dst.extend_view (string.from_u32 v).as_bytes` -> `append_u32_bytes v dst`.
    let m .= g.units[f.unit - 1];
    let dst_ty, dst_ok = lowerInEnv(g, m, m.typeOf(first), f.env);
    if dst_ok && tagOf(g, dst_ty) == wasmty::Tag.array && !g.types.arrayFrozen(dst_ty) &&
        g.types.node(dst_ty).a == wasmty::u8_ {
        let inner, is_str_bytes = unwrapFixedExtendSource(g, f, m, second, false);
        let in_node = m.node(inner);
        var b_target = BindingRef { 0, 0 };
        var b_arg: u32 = 0;
        if in_node.tag == core::Tag.call {
            let bci = m.call(inner);
            if bci.arguments.len == 1 {
                b_target = g.resolve(m, bci.target);
                b_arg = bci.arguments[0];
            }
        } else if in_node.tag == core::Tag.apply && m.node(in_node.a).tag == core::Tag.reference {
            b_target = g.resolve(m, m.reference(in_node.a));
            b_arg = in_node.b;
        }
        if b_arg != 0 && b_target.unit != 0 {
            let app_target, ok_app = matchBuilderToAppend(g, b_target, is_str_bytes, 0);
            if ok_app {
                let _, _ = unwrapFixedExtendSource(g, f, m, second, true);
                var dst = prepared;
                if dst.ty == wasmty::never {
                    let dv, derr = expr(g, f, first);
                    if derr != Error.none { return dv, true, derr; }
                    if dv.ty == wasmty::never { return neverVal(), true, Error.none; }
                    dst = dv;
                }
                let av, aerr = expr(g, f, b_arg);
                if aerr != Error.none { return av, true, aerr; }
                if av.ty == wasmty::never { return neverVal(), true, Error.none; }
                let all_args = g.reserveVals(2);
                g.s.vals[all_args.start] = av;
                g.s.vals[all_args.start + 1] = dst;
                let callee, cerr = calleeOf(g, f, app_target, all_args, id);
                if cerr != Error.none { return neverVal(), true, cerr; }
                let rest, rerr = restType(g, f, callee, 2, id);
                if rerr != Error.none { return neverVal(), true, rerr; }
                if resolved != target { let _ = recordAliasChain(g, target); }
                g.recordInlined(resolved.unit, resolved.binding);
                let res_v, call_err = callTarget(g, f, app_target, all_args, callee, rest, id);
                return res_v, true, call_err;
            }
        }
    }
    return neverVal(), false, Error.none;
}

recursive fn apply(g: Generator&, f: Fn&, id: u32, abort_checked: bool&, elide_nan: bool = false) -> Val, Error {
    let is_tail = f.tail_call_node == id;
    f.tail_call_node = 0;
    let m .= g.units[f.unit - 1];
    // Unwind `receiver.method a1 ... aK` into a direct call without allocating
    // intermediate partial-application closures or using `call_indirect`.
    var chain_args: u32[8] = [0; 8];
    var chain_len: i64 = 0;
    var cursor = id;
    while m.node(cursor).tag == core::Tag.apply && chain_len < 8 {
        chain_args[chain_len] = m.node(cursor).b;
        chain_len += 1;
        cursor = m.node(cursor).a;
    }
    if chain_len > 0 && m.node(cursor).tag == core::Tag.project {
        let const_val, did_const, const_err = tryProjectConstRecord(g, f, cursor);
        if const_err != Error.none { return const_val, const_err; }
        if did_const {
            return applyChain(g, f, const_val, chain_args, chain_len, id, is_tail, cursor, elide_nan);
        }
        let proj = m.node(cursor);
        if chain_len == 1 && isRodataCandidateArg(m, proj.a) {
            let ty, lowered = lowerInEnv(g, m, m.typeOf(proj.a), f.env);
            if lowered {
                let identity, has_id = g.receiverIdentity(ty);
                if has_id {
                    let target, found = g.dispatchTarget(m, identity, m.projection(proj.b).field, types::Operator.none);
                    if found {
                        let value, used, error = tryRodataReadForwarder(g, f, target, proj.a, chain_args[0], id);
                        if used { return value, error; }
                    }
                }
            }
        }
        var proj_arg_mask: u32 = 0;
        if g.s.float_bits_observable {
            let pty, plowered = lowerInEnv(g, m, m.typeOf(proj.a), f.env);
            if plowered {
                let pid, has_pid = g.receiverIdentity(pty);
                if has_pid {
                    let ptgt, pfound = g.dispatchTarget(m, pid, m.projection(proj.b).field, types::Operator.none);
                    if pfound {
                        var pfmask: u32 = 0;
                        if isFloatCoreExpr(g, f, m, proj.a) { pfmask |= 1; }
                        for step in 0..chain_len {
                            if isFloatCoreExpr(g, f, m, chain_args[chain_len - 1 - step]) { pfmask |= ((1 as u32) << ((1 + step) as u32)); }
                        }
                        let pam, prm = calleeNanParamSummary(g, ptgt, 1 + chain_len, pfmask, 0);
                        proj_arg_mask = if elide_nan || f.defer_f32_nan { pam | prm } else { pam };
                    }
                }
            }
        }
        if (proj_arg_mask & 1) != 0 { f.elide_f32_nan_node = proj.a; }
        let receiver, error = expr(g, f, proj.a);
        f.elide_f32_nan_node = 0;
        if error != Error.none { return receiver, error; }
        let field_val, target, is_method, error = projectFieldOrMethod(g, f, cursor, receiver);
        if error != Error.none { return neverVal(), error; }
        if is_method {
            if chain_len == 1 && !isColdBindingTarget(g, target) {
                let value, handled, err = tryExtendForwarder(g, f, target, proj.a, chain_args[0], id, receiver);
                if handled { return value, err; }
            }
            let all_args = g.reserveVals(1 + chain_len);
            g.s.vals[all_args.start] = receiver;
            for step in 0..chain_len {
                let arg_node = chain_args[chain_len - 1 - step];
                if ((proj_arg_mask >> ((1 + step) as u32)) & 1) != 0 { f.elide_f32_nan_node = arg_node; }
                let val, error = expr(g, f, arg_node);
                f.elide_f32_nan_node = 0;
                if error != Error.none { return val, error; }
                g.s.vals[all_args.start + 1 + step] = val;
            }
            let callee, error = methodCallee(g, f, target, all_args, id);
            if error != Error.none { return neverVal(), error; }
            let rest, error = restType(g, f, callee, all_args.len as i64, id);
            if error != Error.none { return neverVal(), error; }
            if is_tail { f.tail_call_node = id; }
            let is_upd_rhs = f.boxed_update_rhs_node == id;
            f.boxed_update_rhs_node = 0;
            let res_v, res_err = callTarget(g, f, target, all_args, callee, rest, id, elide_nan);
            f.tail_call_node = 0;
            if res_err == Error.none && res_v.ty != wasmty::never {
                var arg_nodes: u32[9] = [0; 9];
                arg_nodes[0] = proj.a;
                for step in 0..chain_len { arg_nodes[1 + step] = chain_args[chain_len - 1 - step]; }
                let own_m = targetOwnMask(g, target);
                let sig = m.dispatchSignature(cursor);
                let is_pure = sig != 0 && coreCallTypeIsPure(m, sig, 1 + chain_len);
                let non_lending = targetNonLending(g, f, target, callee);
                markSafeBoxedCallArgs(g, f, m, arg_nodes[..1 + chain_len], own_m, is_pure, non_lending, res_v.ty, is_upd_rhs);
            }
            return res_v, res_err;
        }
        return applyChain(g, f, field_val, chain_args, chain_len, id, is_tail, cursor, elide_nan);
    }
    if chain_len == 2 && m.node(cursor).tag == core::Tag.reference {
        let u_target = g.resolve(m, m.reference(cursor));
        if !isColdBindingTarget(g, u_target) {
            let uval, uhandled, uerr = tryLazyUnwrapOr(g, f, u_target, chain_args[1], chain_args[0], id, elide_nan);
            if uhandled { return uval, uerr; }
        }
    } else if chain_len == 1 && m.node(cursor).tag == core::Tag.call {
        let uci = m.call(cursor);
        if uci.arguments.len == 1 {
            let u_target = g.resolve(m, uci.target);
            if !isColdBindingTarget(g, u_target) {
                let uval, uhandled, uerr = tryLazyUnwrapOr(g, f, u_target, uci.arguments[0], chain_args[0], id, elide_nan);
                if uhandled { return uval, uerr; }
            }
        }
    }
    if chain_len > 0 && f.evidence_context != 0 {
        let target, callee, is_named = namedHead(g, f, cursor, chain_len);
        if is_named {
            let arguments = g.reserveVals(chain_len);
            for step in 0..chain_len {
                let value, error = expr(g, f, chain_args[chain_len - 1 - step]);
                if error != Error.none { return value, error; }
                g.s.vals[arguments.start + step] = value;
            }
            let rest, error = restType(g, f, callee, chain_len, id);
            if error != Error.none { return neverVal(), error; }
            // The type at the name selects the evidence.
            if is_tail { f.tail_call_node = cursor; }
            let res, cerr = callTarget(g, f, target, arguments, callee, rest, cursor, elide_nan);
            f.tail_call_node = 0;
            return res, cerr;
        }
    }
    if chain_len > 0 && m.node(cursor).tag != core::Tag.operation_value {
        let head_val, herr = expr(g, f, cursor);
        if herr != Error.none { return head_val, herr; }
        return applyChain(g, f, head_val, chain_args, chain_len, id, is_tail, cursor, elide_nan);
    }
    let n = m.node(id);
    if m.node(n.a).tag == core::Tag.operation_value {
        if f.handler_state.len != 0 {
            return threadedOperation(g, f, id, abort_checked);
        }
        if f.lexical_len > 0 || squid_direct_writer::reportAllocEnabled() {
            let result, handled, err = lexicalOperation(g, f, n.a, n.b, id, abort_checked);
            if handled { return result, err; }
        }
        // The operation is fixed even if the installed implementation is
        // dynamic. Call its lookup trampoline directly with an empty environment.
        let instance, signature, err = operationTarget(g, f, n.a);
        if err != Error.none { return neverVal(), err; }
        refine(g, f, m.typeOf(n.a), signature);
        let argument, aerr = expr(g, f, n.b);
        if aerr != Error.none { return argument, aerr; }
        let words, werr = layoutLen(g, f, g.types.node(signature).a, id);
        if werr != Error.none { return neverVal(), werr; }
        if words != argument.len { return neverVal(), g.fail(m, id, "operation argument layout mismatch"); }
        return callClosureInstanceDirect(g, f, instance, constLocal(g, f, 0), signature, argument, id, is_tail);
    }
    let callee, error = expr(g, f, n.a);
    if error != Error.none { return callee, error; }
    let argument, error = expr(g, f, n.b);
    if error != Error.none { return argument, error; }
    // An effect operation's handler that keeps its argument notes that itself,
    // where it writes the argument into its state.
    return applyClosure(g, f, callee, argument, id, is_tail);
}

// Applies an evaluated function value `head_val` to an unwound chain of
// arguments (stored in reverse in `chain_args[0..chain_len]`), specializing
// and inlining statically known closures and partials without `call_indirect`.
recursive fn applyChain(g: Generator&, f: Fn&, head_val: Val, chain_args: const u32[8]&, chain_len: i64, id: u32, is_tail: bool, head_node: u32 = 0, elide_nan: bool = false) -> Val, Error {
    let kc_idx = if head_val.len == 2 && tagOf(g, head_val.ty) == wasmty::Tag.function {
        findKnownClosure(f, w(g, head_val, 0), w(g, head_val, 1))
    } else { -1 };
    if kc_idx >= 0 {
        var kc = f.known_closures[kc_idx];
        var elide_arg_mask: u32 = 0;
        if g.s.float_bits_observable && (kc.kind == 1 || kc.kind == 3) {
            let cap_n = kc.cap_count as i64;
            if cap_n + chain_len <= 16 {
                var fmask: u32 = 0;
                for ci in 0..cap_n {
                    let ct = tagOf(g, kc.cap_tys[ci]);
                    if ct == wasmty::Tag.f32_ || ct == wasmty::Tag.f64_ { fmask |= ((1 as u32) << (ci as u32)); }
                }
                for step in 0..chain_len {
                    let arg_node = chain_args[chain_len - 1 - step];
                    if isFloatCoreExpr(g, f, g.units[f.unit - 1], arg_node) { fmask |= ((1 as u32) << ((cap_n + step) as u32)); }
                }
                if kc.kind == 3 {
                    let tm .= g.units[kc.unit - 1];
                    var pop = core::Op.none;
                    var parity: u32 = 0;
                    if (kc.id & primitive_node_bit) != 0 {
                        let pr = tm.primitive(kc.id & 0x7fffffff);
                        if pr.kind == core::PrimitiveKind.scalar { pop = pr.op; parity = pr.arity; }
                    } else {
                        let al, has_al = primitiveAlias(tm, kc.id);
                        if has_al {
                            let pr = tm.primitive(al);
                            if pr.kind == core::PrimitiveKind.scalar { pop = pr.op; parity = pr.arity; }
                        }
                    }
                    if pop != core::Op.none && ((cap_n + chain_len) as u32) == parity && (fmask & 1) != 0 {
                        if isCanonicalF32Consumer(pop) {
                            elide_arg_mask = (((1 as u32) << ((cap_n + chain_len) as u32)) - 1) >> (cap_n as u32);
                        } else if (pop == core::Op.neg || pop == core::Op.abs) && (elide_nan || f.defer_f32_nan) {
                            elide_arg_mask = (1 as u32) >> (cap_n as u32);
                        }
                    }
                } else {
                    let always_m, ret_safe_m = calleeNanParamSummary(g, BindingRef { kc.unit, kc.id }, cap_n + chain_len, fmask, 0);
                    let mask = if elide_nan || f.defer_f32_nan { always_m | ret_safe_m } else { always_m };
                    elide_arg_mask = mask >> (cap_n as u32);
                }
            }
        }
        let eval_args = g.reserveVals(chain_len);
        for step in 0..chain_len {
            let arg_node = chain_args[chain_len - 1 - step];
            if step < 16 && ((elide_arg_mask >> (step as u32)) & 1) != 0 { f.elide_f32_nan_node = arg_node; }
            let arg_val, aerr = expr(g, f, arg_node);
            f.elide_f32_nan_node = 0;
            if aerr != Error.none { return arg_val, aerr; }
            g.s.vals[eval_args.start + step] = arg_val;
        }
        return applyKnownArguments(g, f, kc, head_val, eval_args, chain_args, chain_len, id, is_tail, elide_nan);
    }
    if head_node != 0 && head_val.len == 2 && tagOf(g, head_val.ty) == wasmty::Tag.function &&
        squid_direct_lambda_sets::active(g) && !g.s.replaying {
        let set_off, set_len = squid_direct_lambda_sets::setOf(g, f.unit, head_node, head_val.targets);
        if set_len > squid_direct_lambda_sets::DISPATCH_LIMIT {
            // Fall through to ordinary curried evaluation. Retaining a
            // large set must not evaluate later arguments any earlier.
            if squid_direct_writer::reportAllocEnabled() {
                reportTargetFacts(g, f, id, set_off, set_len);
            }
            let leaving = checkLeaving(g, f, head_val, id, set_off, set_len);
            if leaving != Error.none { return neverVal(), leaving; }
        } else if set_len == 1 {
            let leaving = checkLeaving(g, f, head_val, id, set_off, set_len);
            if leaving != Error.none { return neverVal(), leaving; }
        } else if set_len >= 2 {
            let dispatch_n = if lambdaSetCanTakeAllArgs(g, set_off, set_len, chain_len) { chain_len } else { 1 };
            let eval_args = g.reserveVals(dispatch_n);
            for step in 0..dispatch_n {
                let arg_node = chain_args[chain_len - 1 - step];
                let arg_val, aerr = expr(g, f, arg_node);
                if aerr != Error.none { return arg_val, aerr; }
                g.s.vals[eval_args.start + step] = arg_val;
            }
            let dispatched, did_dispatch, derr = tryDispatchLambdaSet(g, f, head_val, eval_args, set_off, set_len, id, is_tail && dispatch_n == chain_len);
            if derr != Error.none { return neverVal(), derr; }
            if did_dispatch {
                if dispatch_n == chain_len { return dispatched, Error.none; }
                return applyChain(g, f, dispatched, chain_args, chain_len - dispatch_n, id, is_tail, 0);
            }
            let leaving = checkLeaving(g, f, head_val, id, set_off, set_len);
            if leaving != Error.none { return neverVal(), leaving; }
            var cur = head_val;
            for step in 0..dispatch_n {
                let applied, aerr = applyClosure(g, f, cur, g.s.vals[eval_args.start + step], id, is_tail && step + 1 == chain_len);
                if aerr != Error.none { return applied, aerr; }
                cur = applied;
            }
            for step in dispatch_n..chain_len {
                let arg_node = chain_args[chain_len - 1 - step];
                let arg_val, error = expr(g, f, arg_node);
                if error != Error.none { return arg_val, error; }
                let applied, error = applyClosure(g, f, cur, arg_val, id, is_tail && step + 1 == chain_len);
                if error != Error.none { return applied, error; }
                cur = applied;
            }
            return cur, Error.none;
        }
    }
    var current = head_val;
    for step in 0..chain_len {
        let arg_node = chain_args[chain_len - 1 - step];
        let arg_val, error = expr(g, f, arg_node);
        if error != Error.none { return arg_val, error; }
        let applied, error = applyClosure(g, f, current, arg_val, id, is_tail && step + 1 == chain_len);
        if error != Error.none { return applied, error; }
        current = applied;
    }
    return current, Error.none;
}

// Applies an evaluated function value `head_val` to already-evaluated arguments,
// dispatching statically known closures without `call_indirect`.
recursive fn applyEvaluatedChain(g: Generator&, f: Fn&, head_val: Val, eval_args: Vals, id: u32, is_tail: bool, elide_nan: bool = false) -> Val, Error {
    let kc_idx = if head_val.len == 2 && tagOf(g, head_val.ty) == wasmty::Tag.function {
        findKnownClosure(f, w(g, head_val, 0), w(g, head_val, 1))
    } else { -1 };
    if kc_idx >= 0 {
        var kc = f.known_closures[kc_idx];
        let empty_chain: u32[8] = [0; 8];
        return applyKnownArguments(g, f, kc, head_val, eval_args, empty_chain, 0, id, is_tail, elide_nan);
    }
    if head_val.targets != 0 && squid_direct_lambda_sets::active(g) && !g.s.replaying {
        let count = squid_direct_lambda_sets::setLength(g, head_val.targets);
        let dispatched, did_dispatch, derr = tryDispatchLambdaSet(g, f, head_val, eval_args, head_val.targets, count, id, is_tail);
        if derr != Error.none { return neverVal(), derr; }
        if did_dispatch { return dispatched, Error.none; }
    }
    return applyIndirectArguments(g, f, head_val, eval_args, id, is_tail);
}

// Both ordinary calls and generated loops may know the exact function.
// Only ordinary calls have source nodes for matching the arguments.
recursive fn applyKnownArguments(
    g: Generator&, f: Fn&, kc: KnownClosure&, head_val: Val, eval_args: Vals,
    chain_args: const u32[8]&, node_count: i64, id: u32, is_tail: bool, elide_nan: bool = false,
) -> Val, Error {
    let arg_n = eval_args.len as i64;
    if kc.kind == 1 {
        let cap_n = kc.cap_count as i64;
        let rest, rerr = restType(g, f, kc.full_ty, cap_n + arg_n, id);
        if rerr == Error.none {
            var caps_ok = true;
            if kc.caps_from_env && cap_n > 0 {
                caps_ok = lambdaLoadCaptures(g, f, kc.env_local, kc.cap_tys, cap_n, kc);
            }
            if caps_ok {
                let all_args = g.reserveVals(cap_n + arg_n);
                for ci in 0..cap_n { g.s.vals[all_args.start + ci] = kc.caps[ci]; }
                for si in 0..arg_n { g.s.vals[all_args.start + cap_n + si] = g.s.vals[eval_args.start + si]; }
                if is_tail { f.tail_call_node = id; }
                let res_v, res_err = callTarget(g, f, BindingRef { kc.unit, kc.id }, all_args, kc.full_ty, rest, id, elide_nan);
                f.tail_call_node = 0;
                return res_v, res_err;
            }
        } else {
            g.dropFailure();
        }
    } else if kc.kind == 3 {
        let cap_n = kc.cap_count as i64;
        let rest, rerr = restType(g, f, kc.full_ty, cap_n + arg_n, id);
        if rerr == Error.none {
            let tm .= g.units[kc.unit - 1];
            var primitive = core::Primitive { kind: core::PrimitiveKind.scalar, arity: 0 };
            var has_prim = false;
            if (kc.id & primitive_node_bit) != 0 {
                primitive = tm.primitive(kc.id & 0x7fffffff);
                has_prim = true;
            } else {
                let alias, has_alias = primitiveAlias(tm, kc.id);
                if has_alias { primitive = tm.primitive(alias); has_prim = true; }
            }
            if has_prim && primitive.kind == core::PrimitiveKind.scalar && ((cap_n + arg_n) as u32) <= primitive.arity {
                var caps_ok = true;
                if kc.caps_from_env && cap_n > 0 {
                    caps_ok = lambdaLoadCaptures(g, f, kc.env_local, kc.cap_tys, cap_n, kc);
                }
                if caps_ok {
                    let all_args = g.reserveVals(cap_n + arg_n);
                    for ci in 0..cap_n { g.s.vals[all_args.start + ci] = kc.caps[ci]; }
                    for si in 0..arg_n { g.s.vals[all_args.start + cap_n + si] = g.s.vals[eval_args.start + si]; }
                    return applyPrimitive(g, f, primitive, all_args, kc.full_ty, rest, BindingRef { kc.unit, kc.id }, id, elide_nan);
                }
            }
        } else {
            g.dropFailure();
        }
    } else if kc.kind == 2 {
        let inlined, did_inline, ierr = tryInlineKnownLambda(g, f, kc, eval_args, chain_args, node_count, id, is_tail);
        if ierr != Error.none { return neverVal(), ierr; }
        if did_inline { return inlined, Error.none; }
        let direct_v, did_direct, derr = tryDirectCallKnownClosure(g, f, head_val, kc, eval_args, id, is_tail);
        if derr != Error.none { return neverVal(), derr; }
        if did_direct { return direct_v, Error.none; }
    }
    return applyIndirectArguments(g, f, head_val, eval_args, id, is_tail);
}

fn applyIndirectArguments(g: Generator&, f: Fn&, head_val: Val, eval_args: Vals, id: u32, is_tail: bool) -> Val, Error {
    var cur = head_val;
    for step in 0..(eval_args.len as i64) {
        let applied, aerr = applyClosure(g, f, cur, g.s.vals[eval_args.start + step], id, is_tail && step + 1 == (eval_args.len as i64));
        if aerr != Error.none { return applied, aerr; }
        cur = applied;
    }
    return cur, Error.none;
}

// Conservatively reports whether `binding` is captured by any closure node inside `id`.
recursive fn bindingCapturedInBody(m: const Module&, id: u32, binding: u32, left: i64&) -> bool {
    if id == 0 { return false; }
    if left <= 0 { return true; }
    left -= 1;
    let n = m.node(id);
    match n.tag {
        constant, reference, panic, constructor_function, primitive_function, operation_value => { return false; },
        closure => {
            for cap in m.closureCaptures(id) {
                if cap == binding { return true; }
            }
            return false;
        },
        suite, use_batch, block_, product, record, array, array_op, storage, contract_method, flat_op => {
            for child in m.children(id) {
                if bindingCapturedInBody(m, child, binding, left) { return true; }
            }
            return false;
        },
        call => {
            for child in m.call(id).arguments {
                if bindingCapturedInBody(m, child, binding, left) { return true; }
            }
            return false;
        },
        break_ => {
            for child in m.breakValues(id) {
                if bindingCapturedInBody(m, child, binding, left) { return true; }
            }
            return false;
        },
        if_stmt, if_value, comptime_if => {
            return bindingCapturedInBody(m, n.a, binding, left) ||
                bindingCapturedInBody(m, n.b, binding, left) ||
                bindingCapturedInBody(m, n.c, binding, left);
        },
        bind, construct => { return bindingCapturedInBody(m, n.b, binding, left); },
        pattern_bind => {
            return bindingCapturedInBody(m, n.b, binding, left) || bindingCapturedInBody(m, n.c, binding, left);
        },
        return_, project, result_associated => { return bindingCapturedInBody(m, n.a, binding, left); },
        scalar, logical, associated, apply => {
            return bindingCapturedInBody(m, n.a, binding, left) || bindingCapturedInBody(m, n.b, binding, left);
        },
        update => {
            let uinfo = m.updateInfo(id);
            if bindingCapturedInBody(m, uinfo.root, binding, left) || bindingCapturedInBody(m, uinfo.value, binding, left) {
                return true;
            }
            for sel in m.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index && bindingCapturedInBody(m, sel.index, binding, left) {
                    return true;
                }
            }
            return false;
        },
        match_ => {
            for inp in m.matchInputs(id) {
                if bindingCapturedInBody(m, inp, binding, left) { return true; }
            }
            for arm in m.matchArms(id) {
                if bindingCapturedInBody(m, arm.guard_, binding, left) || bindingCapturedInBody(m, arm.body, binding, left) {
                    return true;
                }
            }
            return false;
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            return bindingCapturedInBody(m, linfo.first, binding, left) ||
                bindingCapturedInBody(m, linfo.end, binding, left) ||
                bindingCapturedInBody(m, linfo.body, binding, left);
        },
        spark => {
            let sinfo = m.sparkInfo(id);
            if bindingCapturedInBody(m, sinfo.source, binding, left) ||
                bindingCapturedInBody(m, sinfo.end, binding, left) ||
                bindingCapturedInBody(m, sinfo.init, binding, left) ||
                bindingCapturedInBody(m, sinfo.combine, binding, left) ||
                bindingCapturedInBody(m, sinfo.body, binding, left) { return true; }
            let edims = m.sparkExtraDimCount(id);
            for dim in 0..edims {
                if bindingCapturedInBody(m, m.sparkExtraDimStart(id, dim), binding, left) ||
                    bindingCapturedInBody(m, m.sparkExtraDimEnd(id, dim), binding, left) { return true; }
            }
            return false;
        },
        _ => { return true; },
    }
}

// A push loop returns continue_with after an append. A final yield
// returns stop_with state if the step stopped, continue_with state
// otherwise. In that case the outer flag is just the inner flag.
recursive fn inlineLambdaBody(g: Generator&, f: Fn&, body: u32, kc: const KnownClosure&, args: Vals, result: Ty) -> Val, Error {
    if args.len != 2 { return stmt(g, f, body); }
    let m .= g.units[f.unit - 1];
    let root = peelStreamExpr(m, body);
    if root == 0 || m.node(root).tag != core::Tag.block_ || m.node(root).c != 0 { return stmt(g, f, body); }
    let stmts = m.children(root);
    let seed = g.s.vals[args.start];
    if stmts.len == 4 && kc.cap_count == 0 && streamPush(g, kc, seed.ty) {
        for id in stmts[..3] {
            let value, error = stmt(g, f, id);
            if error != Error.none || value.ty == wasmty::never { return value, error; }
        }
        return stmt(g, f, m.node(stmts[3]).a);
    }
    if (stmts.len == 6 || (stmts.len == 7 && m.node(stmts[2]).tag == core::Tag.bind)) &&
        seed.len >= 2 && g.types.stepPayload(result) == seed.ty && g.types.stepPayload(seed.ty) != 0 {
        // A boxed Step is a single pointer, with no flag at word zero.
        let words, err = g.types.layout(result);
        if err != Error.none || (words.len as u32) != seed.len + 1 { return stmt(g, f, body); }
        let acc, item, _ = binaryStreamBody(m, kc.id);
        if acc == 0 || item == 0 { return stmt(g, f, body); }
        let forward, _, _ = streamYield(g, m, stmts, acc, item);
        if forward != 0 {
            let point = stmts.len - 4;
            for id in stmts[..point] {
                let value, error = stmt(g, f, id);
                if error != Error.none || value.ty == wasmty::never { return value, error; }
            }
            let state, error = stmt(g, f, m.node(stmts[point]).b);
            if error != Error.none || state.ty == wasmty::never { return state, error; }
            let start = g.s.words.len as u32;
            g.s.words.push(w(g, state, 0));
            for i in 0..state.len { g.s.words.push(w(g, state, i)); }
            return Val { result, start, state.len + 1 }, Error.none;
        }
    }
    return stmt(g, f, body);
}

recursive fn tryInlineKnownLambda(g: Generator&, f: Fn&, kc: KnownClosure, eval_args: Vals, chain_args: const u32[8]&, chain_len: i64, id: u32, is_tail: bool, operation_frame: u32 = 0xffffffff, operation_offset: u32 = 0) -> Val, bool, Error {
    if f.inline_depth >= 20 {
        return neverVal(), false, Error.none;
    }
    if g.s.instances[f.instance_id].key.kind == emit::InstanceKind.partial {
        return neverVal(), false, Error.none;
    }
    if !g.types.concrete(kc.full_ty, 0) {
        return neverVal(), false, Error.none;
    }
    var peeled: i64 = 0;
    var param_bs: u32[8] = [0; 8];
    var param_tys: TId[8] = [0; 8];
    var final_closure: u32 = 0;
    var final_body: u32 = 0;
    var after_ty: Ty = kc.full_ty;
    var is_partial_closure = false;
    var promote_cell = operation_frame != 0xffffffff && f.loop_cell.site == id;
    {
        let lm .= g.units[kc.unit - 1];
        var cur = kc.id;
        while peeled < (eval_args.len as i64) && peeled < 8 {
            if lm.node(cur).tag != core::Tag.closure { break; }
            let cinfo = lm.closure(cur);
            if tagOf(g, after_ty) != wasmty::Tag.function { break; }
            param_bs[peeled] = cinfo.parameter.binding;
            param_tys[peeled] = cinfo.parameter.ty;
            final_closure = cur;
            final_body = cinfo.body;
            after_ty = g.types.node(after_ty).b;
            peeled += 1;
            let next = forwardingRoot(lm, final_body);
            if peeled < (eval_args.len as i64) && lm.node(next).tag == core::Tag.closure {
                cur = next;
            } else {
                break;
            }
        }
        if peeled == 0 || final_body == 0 || tagOf(g, after_ty) == wasmty::Tag.never || !g.types.concrete(after_ty, 0) {
            return neverVal(), false, Error.none;
        }
        let unwrapped = forwardingRoot(lm, final_body);
        if lm.node(unwrapped).tag == core::Tag.closure {
            if peeled != (eval_args.len as i64) || f.inline_depth >= 18 {
                return neverVal(), false, Error.none;
            }
            is_partial_closure = true;
        } else if operation_frame != 0xffffffff {
            var budget: i64 = 32;
            if !smallHandlerBody(lm, final_body, budget, promote_cell, g) { return neverVal(), false, Error.none; }
        } else {
            var budget: i64 = 256;
            // Keep a known consumer inside a larger producer loop. Limit
            // the number of sites that can duplicate the step's body.
            if peeled == 2 && lm.node(kc.id).b != 0 && f.inline_depth < stream_pipeline_limit &&
                isStreamType(g, kc.full_ty) && bindingUses(g, lm, param_bs[0]) <= 4 {
                let step = g.s.vals[eval_args.start];
                if step.len == 2 && findKnownClosure(f, w(g, step, 0), w(g, step, 1)) >= 0 {
                    budget = 512;
                }
            }
            // Inline the installation around the run thunk. Its body can
            // then use the same lexical targets as a scoped handler.
            let installation = isHandlerInstallation(g.units[f.unit - 1], id);
            var margin = budget;
            let candidate = InlineCandidate { BindingRef { 0, 0 }, 0, installation };
            // A jump to a named function needs that function's label, so
            // no separate copy of the closure can carry it out.
            if !canInlineBodyMargin(g, lm, final_body, candidate, budget, margin, true) &&
                !mustInline(g, f, kc.unit, final_closure) {
                return neverVal(), false, Error.none;
            }
        }
    }
    let _, berr = g.types.boxed(after_ty);
    if berr != Error.none {
        return neverVal(), false, Error.none;
    }
    var env = kc.lambda_env;
    {
        let lm .= g.units[kc.unit - 1];
        for pi in 0..peeled {
            let aval = g.s.vals[eval_args.start + pi];
            g.types.match_(lm, param_tys[pi], aval.ty, env);
            let pty, perr = g.types.lower(lm, param_tys[pi], env);
            if perr != Error.none {
                g.dropFailure();
                return neverVal(), false, Error.none;
            }
            let pwords, werr = g.types.layout(pty);
            if werr != Error.none || (pwords.len as u32) != aval.len {
                return neverVal(), false, Error.none;
            }
        }
    }

    var unique_arg_mask: u32 = 0;
    var unique_boxed_mask: u32 = 0;
    var unique_boxed_pre_mask: u32 = 0;
    var unique_boxed_check_mask: u32 = 0;
    if peeled <= 8 && chain_len >= peeled {
        let cm .= g.units[f.unit - 1];
        var arg_bs: u32[8] = [0; 8];
        for pi in 0..peeled { arg_bs[pi] = localRef(cm, chain_args[chain_len - 1 - pi]); }
        for pi in 0..peeled {
            let ab = arg_bs[pi];
            if ab == 0 { continue; }
            let aval = g.s.vals[eval_args.start + pi];
            var dup = false;
            for pj in 0..peeled {
                if pj != pi && arg_bs[pj] == ab { dup = true; break; }
            }
            if !dup {
                if kc.caps_from_env && kc.cap_count > 0 {
                    dup = true;
                } else {
                    for ci in 0..(kc.cap_count as i64) {
                        if sameWords(g, aval, knownCapture(g, kc, ci)) { dup = true; break; }
                    }
                }
            }
            if dup || bindingCaptured(g, f, ab) { continue; }
            if !mayFork(g, f) && isUniqueOwned(g, f, ab) && ownedTotalUses(g, f, ab) == 1 {
                unique_arg_mask |= ((1 as u32) << (pi as u32));
            }
            if canReuseBoxedRoot(g, f, cm, chain_args[chain_len - 1 - pi], ab) {
                unique_boxed_mask |= ((1 as u32) << (pi as u32));
                if isUniqueBoxedPreexisting(g, f, ab) {
                    unique_boxed_pre_mask |= ((1 as u32) << (pi as u32));
                }
                if isUniqueBoxedCheckPath(g, f, ab) {
                    unique_boxed_check_mask |= ((1 as u32) << (pi as u32));
                }
            }
        }
    }

    let caller_locals_mark = localCount(g, f);
    let saved_unit = f.unit;
    let saved_env = f.env;
    let saved_bindings = f.bindings;
    let saved_with_cells = f.with_cells;
    let saved_unique_boxed = f.unique_boxed;
    let saved_unique_boxed_safe_refs = f.unique_boxed_safe_refs;
    let saved_excl_merge_base = f.excl_merge_base;
    let saved_excl_merge_len = f.excl_merge_len;
    let saved_excl_arm_base = f.excl_arm_base;
    let saved_excl_arm_len = f.excl_arm_len;
    let saved_dead_base = f.dead_subtrees_base;
    let saved_dead_len = f.dead_subtrees_len;
    let saved_exit_base = f.exiting_arm_base;
    let saved_exit_len = f.exiting_arm_len;
    let saved_non_esc_proj = f.non_escaping_project_node;
    let saved_last_snap = f.last_snapshot_box_node;
    let saved_const_rec_bindings = f.const_rec_bindings;
    let saved_const_rec_units = f.const_rec_units;
    let saved_const_rec_targets = f.const_rec_targets;
    let saved_const_rec_len = f.const_rec_len;
    var saved_cr_vals: Val[4] = [Val {}; 4];
    for ri in 0..saved_const_rec_len {
        let crv, cr_ok = bindGet(g, f, saved_const_rec_bindings[ri]);
        if cr_ok { saved_cr_vals[ri] = crv; }
    }
    var arg_cr_units: u32[8] = [0; 8];
    var arg_cr_targets: u32[8] = [0; 8];
    if peeled <= 8 && chain_len >= peeled {
        let cm .= g.units[f.unit - 1];
        for pi in 0..peeled {
            let arg_n = chain_args[chain_len - 1 - pi];
            if arg_n == 0 || cm.node(arg_n).tag != core::Tag.reference { continue; }
            let cref = cm.reference(arg_n);
            if cref.unit == 0 || cref.unit == cm.unit {
                let cbk = cm.binding(cref.binding).kind;
                if cbk == iface::Kind.local || cbk == iface::Kind.parameter {
                    for ri in 0..saved_const_rec_len {
                        if saved_const_rec_bindings[ri] == cref.binding {
                            arg_cr_units[pi] = saved_const_rec_units[ri];
                            arg_cr_targets[pi] = saved_const_rec_targets[ri];
                            break;
                        }
                    }
                    continue;
                }
            }
            let ct = g.resolve(cm, cref);
            if ct.unit != 0 && g.hasUnit(ct.unit) && evidenceContext(g, f, ct, arg_n) == 0 {
                let ctm .= g.units[ct.unit - 1];
                let cbody .= ctm.body(ct.binding);
                if cbody && !cbody.is_function && !cbody.exported &&
                    (cbody.scheme.obligations.len == 0 || constRecordObligationsPure(ctm, cbody.scheme.obligations)) &&
                    constRecordHoldsFunctions(g, ct.unit, cbody.root) {
                    arg_cr_units[pi] = ct.unit;
                    arg_cr_targets[pi] = ct.binding;
                }
            }
        }
    }
    let saved_inlined_uncaptured = f.inlined_uncaptured;
    let saved_inlined_uncaptured_len = f.inlined_uncaptured_len;
    let saved_unique_owned = f.unique_owned;
    let saved_reuse_nodes = f.reuse_nodes;
    let saved_reuse_nodes_len = f.reuse_nodes_len;
    let saved_reuse_block = f.reuse_block;
    let saved_reuse_ty = f.reuse_ty;
    let saved_reuse_preexisting = f.reuse_preexisting;
    let saved_reuse_check_path = f.reuse_check_path;
    let saved_boxed_noop_alias = f.boxed_noop_alias;
    let saved_boxed_update_copied = f.boxed_update_copied;
    let saved_boxed_update_rhs = f.boxed_update_rhs_node;
    let saved_loop_depth = f.loop_depth;
    let saved_enclosing_loop = f.enclosing_loop;
    let saved_indirect_b = f.indirect_bound_binding;
    let saved_indirect_l = f.indirect_bound_len;
    let saved_indirect_d = f.indirect_bound_distinct_local;
    let saved_fn_ret_block = f.fn_return_block;
    let saved_self_tco_loop = f.self_tco_loop;
    let saved_tail_call = f.tail_call_node;
    let saved_tco_inhibit = f.tco_inhibit;
    let saved_owned_computed = f.owned_uses_computed;
    let saved_owned_uses = f.owned_uses;
    let saved_owned_flows = f.owned_flows;
    let saved_owned_kept = f.owned_kept;
    let saved_owned_last = f.owned_last;
    let saved_nan_computed = f.nan_elide_computed;
    let saved_nan_observed = f.nan_observed;
    let saved_return_ignores_nan = f.return_ignores_nan;
    let saved_elide_nan_block = f.elide_nan_block;
    let saved_f32_scope = f.f32_scope;
    let saved_f32_branch = f.f32_branch;
    let saved_packs = f.packed_f32x4;
    let saved_packs_len = f.packed_f32x4_len;
    let saved_finite_f32 = f.finite_f32;
    let saved_finite_f32_len = f.finite_f32_len;
    let saved_inlined_body = f.inlined_body_binding;
    let saved_inlined_root = f.inlined_body_root;
    let saved_labels_base = f.labels_base;
    let saved_scratch_body = f.scratch_body;
    let saved_scratch_cut = f.scratch_cut;
    let saved_serial = f.serial;
    let saved_checked_range = f.checked_range;
    let saved_current_call = f.current_call;
    let saved_field_value = f.field_value;
    let saved_evidence_context = f.evidence_context;
    let saved_direct_returns = f.direct_returns;
    let saved_worker_spec = f.worker_spec;
    let saved_worker_scc_idx = f.worker_scc_idx;
    let saved_peel_active = f.peel_active;
    let saved_peel_force_leaf = f.peel_force_leaf;
    let saved_tag_peel_active = f.tag_peel_active;
    let saved_tag_peel_in_progress = f.tag_peel_in_progress;
    let saved_inlining_targets_base = f.inlining_targets_base;

    let slot = g.newSlot();
    g.s.slots[slot] = emit::Slot {};

    let exit = open(g, f, OP_block);
    let s .= g.s;
    let labels_mark = s.labels.len;
    s.labels.push(emit::Label { target: final_closure, depth: exit, result: slot, kind: emit::LabelKind.function });

    s.serial += 1;
    f.serial = s.serial;
    f.unit = kc.unit;
    f.env = env;
    f.bindings = intmap::Map {};
    f.with_cells = intmap::Map {};
    f.unique_boxed = intmap::Map {};
    f.unique_boxed_safe_refs = intmap::Map {};
    f.excl_merge_base = f.excl_merge_len;
    f.excl_arm_base = f.excl_arm_len;
    f.dead_subtrees_base = f.dead_subtrees_len;
    f.exiting_arm_base = f.exiting_arm_len;
    f.non_escaping_project_node = 0;
    f.last_snapshot_box_node = 0;
    f.const_rec_len = 0;
    f.boxed_update_copied = false;
    f.boxed_update_rhs_node = 0;
    f.inlined_uncaptured = [0; 8];
    f.inlined_uncaptured_len = 0;
    f.unique_owned = intmap::Map {};
    f.reuse_nodes = [0; 4];
    f.reuse_nodes_len = 0;
    f.reuse_block = 0;
    f.reuse_ty = 0;
    f.reuse_preexisting = false;
    f.reuse_check_path = false;
    f.boxed_noop_alias = false;
    f.boxed_update_copied = false;
    f.boxed_update_rhs_node = 0;
    f.enclosing_loop = saved_enclosing_loop || saved_loop_depth > 0;
    f.loop_depth = 0;
    f.indirect_bound_binding = 0;
    f.indirect_bound_len = 0;
    f.indirect_bound_distinct_local = 0xffffffff;
    f.fn_return_block = 0;
    f.self_tco_loop = 0xffffffff;
    f.tail_call_node = 0;
    f.tco_inhibit = saved_tco_inhibit + 1;
    f.owned_uses_computed = false;
    f.owned_uses = intmap::Map {};
    f.owned_flows = intmap::Map {};
    f.owned_kept = intmap::Map {};
    f.owned_last = intmap::Map {};
    f.nan_elide_computed = false;
    f.nan_observed = intmap::Map {};
    f.return_ignores_nan = false;
    f.elide_nan_block = 0;
    f.f32_scope = 0;
    f.f32_branch = 0;
    f.packed_f32x4_len = 0;
    f.finite_f32_len = 0;
    f.inlined_body_binding = 0;
    f.inlined_body_root = final_body;
    f.labels_base = labels_mark;
    f.scratch_body = 0;
    f.scratch_cut = ScratchCut {};
    f.checked_range = CheckedRange {};
    f.current_call = 0;
    f.field_value = false;
    f.evidence_context = kc.evidence_context;
    f.direct_returns = false;
    f.worker_spec = -1;
    f.worker_scc_idx = -1;
    f.peel_active = false;
    f.peel_force_leaf = false;
    f.tag_peel_active = false;
    f.tag_peel_in_progress = false;
    let saved_seek_base = f.stream_seek_base;
    let traversal = peeled == 2 && singleStreamTraversal(g, g.units[kc.unit - 1], final_body, param_bs[0], param_bs[1]);
    if !traversal {
        f.stream_seek_base = f.inlining_targets_len;
    }
    f.inlining_targets_base = f.inlining_targets_len;
    // A chain of adapters first calls the drivers, then its steps in
    // reverse order. A map or filter that forwards to an earlier known
    // step gets a separate, bounded depth allowance.
    let linear = f.inline_depth >= stream_pipeline_limit && f.inline_steps < f.inlining_targets.len && peeled == 2 &&
        (traversal || forwardsStreamStep(g, f, kc, g.s.vals[eval_args.start]));
    if linear { f.inline_steps += 1; }
    else { f.inline_depth += 1; }

    if !is_partial_closure && peeled > 1 {
        let lm .= g.units[kc.unit - 1];
        for pi in 0..(peeled - 1) {
            if param_bs[pi] == 0 { continue; }
            var cbud: i64 = 512;
            if !bindingCapturedInBody(lm, final_body, param_bs[pi], cbud) && f.inlined_uncaptured_len < 8 {
                f.inlined_uncaptured[f.inlined_uncaptured_len] = param_bs[pi];
                f.inlined_uncaptured_len += 1;
            }
        }
    }
    var loaded_kc = kc;
    let saved_cell = f.loop_cell;
    let threaded = operation_frame != 0xffffffff && f.handler_state.len != 0;
    if threaded {
        // Reuse promoted-cell reads (including snapshots) and writes. There
        // is no backing address to load or flush at a loop boundary.
        f.loop_cell = LoopCell { address: operation_frame, value: f.handler_state };
        loaded_kc.caps[0] = valOf1(g, kc.cap_tys[0], operation_frame);
        intmap::put(g.s.map_pool, f.with_cells, kc.cap_bindings[0], f.handler_state.ty);
    } else if operation_frame != 0xffffffff {
        // Load the cell only after accepting the inline. A declined
        // operation keeps the original direct-call instruction sequence.
        let start = g.s.code.len;
        let env_local = local32(g, f);
        lget(g, operation_frame); loadI32(g, operation_offset + 4); lset(g, env_local);
        let elem = g.types.node(kc.cap_tys[0]).a;
        if promote_cell && isWideLoopCell(tagOf(g, elem)) {
            // These two loads use only locals and fixed memory offsets.
            // Move them together once the loop and its release marks close.
            let state, err = readFlat(g, f, env_local, 0, elem, final_body);
            assert(err == Error.none && state.len == 1);
            let len = g.s.code.len - start;
            if len <= f.loop_cell.prefix.len {
                f.loop_cell.address = env_local;
                f.loop_cell.value = state;
                f.loop_cell.len = len;
                for i in 0..len { f.loop_cell.prefix[i] = g.s.code[start + i]; }
                g.s.code.resize(start);
            }
        }
        loaded_kc.caps[0] = valOf1(g, kc.cap_tys[0], env_local);
        intmap::put(g.s.map_pool, f.with_cells, kc.cap_bindings[0], elem);
    }
    if loaded_kc.caps_from_env && loaded_kc.cap_count > 0 {
        let ok_load = lambdaLoadCaptures(g, f, loaded_kc.env_local, loaded_kc.cap_tys, loaded_kc.cap_count as i64, loaded_kc);
        assert(ok_load);
    }
    for ci in 0..(loaded_kc.cap_count as i64) {
        let cap_b = knownCaptureBinding(g, loaded_kc, ci);
        let cap_v = knownCapture(g, loaded_kc, ci);
        bindPut(g, f, cap_b, cap_v);
        if !loaded_kc.caps_from_env && cap_b != 0 && f.const_rec_len < 4 {
            let l_u, l_t, l_ok = findConstRecLocal(g, f, cap_v);
            if l_ok {
                f.const_rec_bindings[f.const_rec_len] = cap_b;
                f.const_rec_units[f.const_rec_len] = l_u;
                f.const_rec_targets[f.const_rec_len] = l_t;
                f.const_rec_len += 1;
            } else {
                for ri in 0..saved_const_rec_len {
                    if saved_cr_vals[ri].len != 0 && saved_cr_vals[ri].ty == cap_v.ty && sameWords(g, cap_v, saved_cr_vals[ri]) {
                        f.const_rec_bindings[f.const_rec_len] = cap_b;
                        f.const_rec_units[f.const_rec_len] = saved_const_rec_units[ri];
                        f.const_rec_targets[f.const_rec_len] = saved_const_rec_targets[ri];
                        f.const_rec_len += 1;
                        break;
                    }
                }
            }
        }
    }
    for pi in 0..peeled {
        if param_bs[pi] == 0 { continue; }
        let aval = g.s.vals[eval_args.start + pi];
        bindPut(g, f, param_bs[pi], aval);
        if f.const_rec_len < 4 {
            if pi < 8 && arg_cr_units[pi] != 0 {
                f.const_rec_bindings[f.const_rec_len] = param_bs[pi];
                f.const_rec_units[f.const_rec_len] = arg_cr_units[pi];
                f.const_rec_targets[f.const_rec_len] = arg_cr_targets[pi];
                f.const_rec_len += 1;
                recordConstRecLocal(g, f, aval, arg_cr_units[pi], arg_cr_targets[pi]);
            } else {
                let l_u, l_t, l_ok = findConstRecLocal(g, f, aval);
                if l_ok {
                    f.const_rec_bindings[f.const_rec_len] = param_bs[pi];
                    f.const_rec_units[f.const_rec_len] = l_u;
                    f.const_rec_targets[f.const_rec_len] = l_t;
                    f.const_rec_len += 1;
                } else {
                    for ri in 0..saved_const_rec_len {
                        if saved_cr_vals[ri].len != 0 && saved_cr_vals[ri].ty == aval.ty && sameWords(g, aval, saved_cr_vals[ri]) {
                            f.const_rec_bindings[f.const_rec_len] = param_bs[pi];
                            f.const_rec_units[f.const_rec_len] = saved_const_rec_units[ri];
                            f.const_rec_targets[f.const_rec_len] = saved_const_rec_targets[ri];
                            f.const_rec_len += 1;
                            break;
                        }
                    }
                }
            }
        }
        if (unique_arg_mask & ((1 as u32) << (pi as u32))) != 0 {
            intmap::put(g.s.map_pool, f.unique_owned, param_bs[pi], 1);
        }
        if (unique_boxed_mask & ((1 as u32) << (pi as u32))) != 0 {
            var pflag: u32 = if (unique_boxed_pre_mask & ((1 as u32) << (pi as u32))) != 0 { UNIQUE_BOXED_PREEXISTING } else { 0 };
            if (unique_boxed_check_mask & ((1 as u32) << (pi as u32))) != 0 { pflag |= UNIQUE_BOXED_CHECK_PATH; }
            intmap::put(g.s.map_pool, f.unique_boxed, param_bs[pi], 1 | pflag);
        }
    }
    let saved_lexical = f.lexical_len;
    let saved_frame = f.inline_operation_frame;
    let saved_offset = f.inline_operation_offset;
    if operation_frame != 0xffffffff {
        f.lexical_len = 0;
        f.inline_operation_frame = operation_frame;
        f.inline_operation_offset = operation_offset;
    }
    // In flat_map, a callback often constructs a stream for each
    // element. Its arguments are already in locals. A straight-line
    // return can keep those locals until the inner traversal finishes.
    var delivery = final_body;
    var stream = false;
    if operation_frame == 0xffffffff && peeled == (eval_args.len as i64) && isStreamType(g, after_ty) {
        let lm .= g.units[kc.unit - 1];
        let tail = peelStreamExpr(lm, final_body);
        var budget: i64 = 32;
        if streamConstruction(g, lm, [], Vals {}, tail, [], budget) {
            stream = true;
            delivery = tail;
        }
    }
    let first_closure = f.known_closures_len;
    let saved_promote_ret = f.promote_tail_return_depth;
    {
        var rleft: i64 = 1024;
        if !returnsEarlyOrRegion(g.units[kc.unit - 1], delivery, true, rleft) {
            f.promote_tail_return_depth = exit;
        } else {
            f.promote_tail_return_depth = 0;
        }
    }
    let body_val, b_err = inlineLambdaBody(g, f, delivery, kc, eval_args, after_ty);
    f.promote_tail_return_depth = saved_promote_ret;
    if threaded { f.loop_cell = saved_cell; }
    f.inline_operation_frame = saved_frame;
    f.inline_operation_offset = saved_offset;
    f.lexical_len = saved_lexical;
    var final_err = b_err;
    let no_early_exit = s.slots[slot].deliver_count == 0;
    if final_err == Error.none && stream && body_val.ty == after_ty && !s.slots[slot].present {
        forwardFactoryResult(g, f, slot, exit, first_closure, body_val);
    } else if final_err == Error.none {
        let derr = deliver(g, f, body_val, slot, final_body);
        if derr == Error.unsupported { g.recordFailure(g.units[kc.unit - 1], final_body); }
        else if derr != Error.none { final_err = derr; }
    }
    if final_err == Error.none && s.slots[slot].deliver_count == 1 {
        propagateKnownClosures(g, f, s.slots[slot].last_src, s.slots[slot].value, exit - 1);
        propagateValOwnerFacts(g, f, s.slots[slot].last_src, s.slots[slot].value);
    }
    if final_err == Error.none && no_early_exit && body_val.ty != wasmty::never {
        promoteCheckedFacts(f, exit);
    }
    close(g, f);
    if final_err == Error.none {
        propagateSlotMask(g, f, slot, caller_locals_mark);
    }

    s.labels.resize(labels_mark);
    if linear { f.inline_steps -= 1; }
    else { f.inline_depth -= 1; }
    f.stream_seek_base = saved_seek_base;
    f.inlining_targets_base = saved_inlining_targets_base;
    f.unit = saved_unit;
    f.env = saved_env;
    f.bindings = saved_bindings;
    f.with_cells = saved_with_cells;
    f.unique_boxed = saved_unique_boxed;
    f.unique_boxed_safe_refs = saved_unique_boxed_safe_refs;
    f.excl_merge_len = saved_excl_merge_len;
    f.excl_merge_base = saved_excl_merge_base;
    f.excl_arm_len = saved_excl_arm_len;
    f.excl_arm_base = saved_excl_arm_base;
    f.dead_subtrees_len = saved_dead_len;
    f.dead_subtrees_base = saved_dead_base;
    f.exiting_arm_len = saved_exit_len;
    f.exiting_arm_base = saved_exit_base;
    f.non_escaping_project_node = saved_non_esc_proj;
    f.last_snapshot_box_node = saved_last_snap;
    f.const_rec_bindings = saved_const_rec_bindings;
    f.const_rec_units = saved_const_rec_units;
    f.const_rec_targets = saved_const_rec_targets;
    f.const_rec_len = saved_const_rec_len;
    f.inlined_uncaptured = saved_inlined_uncaptured;
    f.inlined_uncaptured_len = saved_inlined_uncaptured_len;
    f.unique_owned = saved_unique_owned;
    f.reuse_nodes = saved_reuse_nodes;
    f.reuse_nodes_len = saved_reuse_nodes_len;
    f.reuse_block = saved_reuse_block;
    f.reuse_ty = saved_reuse_ty;
    f.reuse_preexisting = saved_reuse_preexisting;
    f.reuse_check_path = saved_reuse_check_path;
    f.boxed_noop_alias = saved_boxed_noop_alias;
    f.boxed_update_copied = saved_boxed_update_copied;
    f.boxed_update_rhs_node = saved_boxed_update_rhs;
    f.loop_depth = saved_loop_depth;
    f.enclosing_loop = saved_enclosing_loop;
    f.indirect_bound_binding = saved_indirect_b;
    f.indirect_bound_len = saved_indirect_l;
    f.indirect_bound_distinct_local = saved_indirect_d;
    f.fn_return_block = saved_fn_ret_block;
    f.self_tco_loop = saved_self_tco_loop;
    f.tail_call_node = saved_tail_call;
    f.tco_inhibit = saved_tco_inhibit;
    f.owned_uses_computed = saved_owned_computed;
    f.owned_uses = saved_owned_uses;
    f.owned_flows = saved_owned_flows;
    f.owned_kept = saved_owned_kept;
    f.owned_last = saved_owned_last;
    f.nan_elide_computed = saved_nan_computed;
    f.nan_observed = saved_nan_observed;
    f.return_ignores_nan = saved_return_ignores_nan;
    f.elide_nan_block = saved_elide_nan_block;
    f.f32_scope = saved_f32_scope;
    f.f32_branch = saved_f32_branch;
    f.packed_f32x4 = saved_packs;
    f.packed_f32x4_len = saved_packs_len;
    f.finite_f32 = saved_finite_f32;
    f.finite_f32_len = saved_finite_f32_len;
    f.inlined_body_binding = saved_inlined_body;
    f.inlined_body_root = saved_inlined_root;
    f.labels_base = saved_labels_base;
    f.scratch_body = saved_scratch_body;
    f.scratch_cut = saved_scratch_cut;
    f.serial = saved_serial;
    f.checked_range = saved_checked_range;
    f.current_call = saved_current_call;
    f.field_value = saved_field_value;
    f.evidence_context = saved_evidence_context;
    f.direct_returns = saved_direct_returns;
    f.worker_spec = saved_worker_spec;
    f.worker_scc_idx = saved_worker_scc_idx;
    f.peel_active = saved_peel_active;
    f.peel_force_leaf = saved_peel_force_leaf;
    f.tag_peel_active = saved_tag_peel_active;
    f.tag_peel_in_progress = saved_tag_peel_in_progress;

    if final_err != Error.none { return neverVal(), false, final_err; }
    if !g.s.slots[slot].present { return neverVal(), true, Error.none; }
    var ret_val = g.s.slots[slot].value;
    if !is_partial_closure && peeled == (eval_args.len as i64) && isMutableOwnerTag(tagOf(g, ret_val.ty)) {
        let lm .= g.units[kc.unit - 1];
        for pi in 0..peeled {
            if param_bs[pi] == 0 { continue; }
            let aval = g.s.vals[eval_args.start + pi];
            if isMutableOwnerTag(tagOf(g, aval.ty)) && calleeReturnsParamHandle(g, lm, final_body, param_bs[pi], 0) {
                if !lengthFollowsBody(g, lm, final_body) { invalidateCheckedOwner(g, f, aval); }
                propagateArrayFacts(g, f, aval, ret_val);
                break;
            }
        }
    }
    if peeled < (eval_args.len as i64) {
        let rem_args = Vals { eval_args.start + (peeled as u32), ((eval_args.len as i64) - peeled) as u32 };
        let applied, aerr = applyEvaluatedChain(g, f, ret_val, rem_args, id, is_tail);
        if aerr != Error.none { return applied, true, aerr; }
        ret_val = applied;
    }
    return ret_val, true, Error.none;
}

recursive fn canInlineConstBody(g: Generator&, tm: const Module&, id: u32, target: BindingRef, budget: i64&) -> bool {
    if id == 0 { return true; }
    if budget <= 0 { return false; }
    budget -= 1;
    let n = tm.node(id);
    match n.tag {
        constant => { return true; },
        reference => {
            if isLocalOrParamRef(tm, id) { return true; }
            let resolved = g.resolve(tm, tm.reference(id));
            return !(resolved == target);
        },
        bind => { return n.c < 2 && canInlineConstBody(g, tm, n.b, target, budget); },
        scalar, associated, apply => {
            return canInlineConstBody(g, tm, n.a, target, budget) && canInlineConstBody(g, tm, n.b, target, budget);
        },
        closure => {
            return tm.closureCaptures(id).len == 0;
        },
        construct => { return canInlineConstBody(g, tm, n.b, target, budget); },
        return_, project => { return canInlineConstBody(g, tm, n.a, target, budget); },
        record, product, block_, suite => {
            let ch = tm.children(id);
            if ch.len > 16 { return false; }
            for child in ch {
                if !canInlineConstBody(g, tm, child, target, budget) { return false; }
            }
            return true;
        },
        call => {
            let info = tm.call(id);
            let callee_ref = g.resolve(tm, info.target);
            if callee_ref == target || !g.hasUnit(callee_ref.unit) { return false; }
            let ctm .= g.units[callee_ref.unit - 1];
            let _, is_prim = primitiveAlias(ctm, callee_ref.binding);
            if !is_prim {
                let cbody .= ctm.body(callee_ref.binding);
                if !cbody || !cbody.is_function || cbody.exported { return false; }
                var cb: i64 = 32;
                var lb: i64 = 32;
                if bodyContainsCall(ctm, cbody.root, cb) || bodyContainsLoop(ctm, cbody.root, lb) { return false; }
                if !canInlineTarget(g, callee_ref, 0) { return false; }
            }
            for arg in info.arguments {
                if !canInlineConstBody(g, tm, arg, target, budget) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}

// These are the private projection and one-field record from
// installationLayer and the parser's handler literal, respectively.
fn isHandlerInstallation(m: const Module&, id: u32) -> bool {
    if id == 0 || m.node(id).tag != core::Tag.apply { return false; }
    let site = m.node(id);
    let head = m.node(site.a);
    if head.tag != core::Tag.project || m.node(site.b).tag != core::Tag.closure { return false; }
    let name = m.fieldSpelling(m.projection(head.b).field);
    return name.present && name.value == "$handler.install";
}

fn isHandlerLiteral(m: const Module&, id: u32) -> bool {
    if m.node(id).tag != core::Tag.record || m.children(id).len != 1 { return false; }
    let child = m.children(id)[0];
    if m.node(child).tag != core::Tag.closure || m.closureCaptures(child).len != 0 { return false; }
    let source = m.types.node(m.typeOf(id));
    if source.tag != types::Tag.record { return false; }
    let name = m.fieldSpelling(m.types.recordField(source, 0).name);
    return name.present && name.value == "$handler.install";
}

recursive fn inlineSmallConst(g: Generator&, f: Fn&, target: BindingRef, ty: Ty, id: u32, elide_nan: bool = false) -> Val, bool, Error {
    if g.s.instances[f.instance_id].key.kind == emit::InstanceKind.partial {
        return neverVal(), false, Error.none;
    }
    let boxed, berr = g.types.boxed(ty);
    if berr != Error.none || boxed {
        return neverVal(), false, Error.none;
    }
    var body_root: u32 = 0;
    var env = Env {};
    var obligations = types::List {};
    {
        let tm .= g.units[target.unit - 1];
        let body .= tm.body(target.binding);
        if !body || body.is_function || body.exported { return neverVal(), false, Error.none; }
        body_root = body.root;
        var budget: i64 = 24;
        if !canInlineConstBody(g, tm, body_root, target, budget) {
            return neverVal(), false, Error.none;
        }
        g.types.match_(tm, tm.binding(body.binding).ty, ty, env);
        obligations = body.scheme.obligations;
    }
    if obligations.len != 0 {
        let solved = g.solveObligationsPublic(g.units[target.unit - 1], obligations, env);
        if solved != Error.none {
            g.dropFailure();
            return neverVal(), false, Error.none;
        }
    }
    {
        let tm .= g.units[target.unit - 1];
        let body .= tm.body(target.binding);
        if !body { return neverVal(), false, Error.none; }
        for v in tm.types.list(body.scheme.variables) {
            let _, verr = g.types.lower(tm, v, env);
            if verr != Error.none {
                g.dropFailure();
                return neverVal(), false, Error.none;
            }
        }
    }

    let caller_locals_mark = localCount(g, f);
    let saved_unit = f.unit;
    let saved_env = f.env;
    let saved_bindings = f.bindings;
    let saved_with_cells = f.with_cells;
    let saved_unique_boxed = f.unique_boxed;
    let saved_unique_boxed_safe_refs = f.unique_boxed_safe_refs;
    let saved_excl_merge_base = f.excl_merge_base;
    let saved_excl_merge_len = f.excl_merge_len;
    let saved_excl_arm_base = f.excl_arm_base;
    let saved_excl_arm_len = f.excl_arm_len;
    let saved_dead_base = f.dead_subtrees_base;
    let saved_dead_len = f.dead_subtrees_len;
    let saved_exit_base = f.exiting_arm_base;
    let saved_exit_len = f.exiting_arm_len;
    let saved_non_esc_proj = f.non_escaping_project_node;
    let saved_last_snap = f.last_snapshot_box_node;
    let saved_const_rec_bindings = f.const_rec_bindings;
    let saved_const_rec_units = f.const_rec_units;
    let saved_const_rec_targets = f.const_rec_targets;
    let saved_const_rec_len = f.const_rec_len;
    let saved_boxed_update_copied = f.boxed_update_copied;
    let saved_boxed_update_rhs = f.boxed_update_rhs_node;
    let saved_inlined_uncaptured = f.inlined_uncaptured;
    let saved_inlined_uncaptured_len = f.inlined_uncaptured_len;
    let saved_unique_owned = f.unique_owned;
    let saved_loop_depth = f.loop_depth;
    let saved_enclosing_loop = f.enclosing_loop;
    let saved_fn_ret_block = f.fn_return_block;
    let saved_self_tco_loop = f.self_tco_loop;
    let saved_tail_call = f.tail_call_node;
    let saved_tco_inhibit = f.tco_inhibit;
    let saved_owned_computed = f.owned_uses_computed;
    let saved_owned_uses = f.owned_uses;
    let saved_owned_flows = f.owned_flows;
    let saved_owned_kept = f.owned_kept;
    let saved_owned_last = f.owned_last;
    let saved_nan_computed = f.nan_elide_computed;
    let saved_nan_observed = f.nan_observed;
    let saved_return_ignores_nan = f.return_ignores_nan;
    let saved_elide_nan_block = f.elide_nan_block;
    let saved_f32_scope = f.f32_scope;
    let saved_f32_branch = f.f32_branch;
    let saved_packs = f.packed_f32x4;
    let saved_packs_len = f.packed_f32x4_len;
    let saved_finite_f32 = f.finite_f32;
    let saved_finite_f32_len = f.finite_f32_len;
    let saved_inlined_body = f.inlined_body_binding;
    let saved_inlined_root = f.inlined_body_root;
    let saved_labels_base = f.labels_base;
    let saved_scratch_body = f.scratch_body;
    let saved_scratch_cut = f.scratch_cut;
    let saved_serial = f.serial;
    let saved_checked_range = f.checked_range;
    let saved_current_call = f.current_call;
    let saved_field_value = f.field_value;
    let saved_evidence_context = f.evidence_context;
    let saved_direct_returns = f.direct_returns;

    let slot = g.newSlot();
    g.s.slots[slot] = emit::Slot {};

    let exit = open(g, f, OP_block);
    let s .= g.s;
    let labels_mark = s.labels.len;
    s.labels.push(emit::Label { target: 0xffffffff, depth: exit, result: slot, kind: emit::LabelKind.function, named_unit: target.unit, named_declaration: namedReturnDeclaration(g, target), named_result: ty });

    s.serial += 1;
    f.serial = s.serial;
    f.unit = target.unit;
    f.env = env;
    f.bindings = intmap::Map {};
    f.with_cells = intmap::Map {};
    f.unique_boxed = intmap::Map {};
    f.unique_boxed_safe_refs = intmap::Map {};
    f.excl_merge_base = f.excl_merge_len;
    f.excl_arm_base = f.excl_arm_len;
    f.dead_subtrees_base = f.dead_subtrees_len;
    f.exiting_arm_base = f.exiting_arm_len;
    f.non_escaping_project_node = 0;
    f.last_snapshot_box_node = 0;
    f.const_rec_len = 0;
    f.boxed_update_copied = false;
    f.boxed_update_rhs_node = 0;
    f.inlined_uncaptured = [0; 8];
    f.inlined_uncaptured_len = 0;
    f.unique_owned = intmap::Map {};
    f.enclosing_loop = saved_enclosing_loop || saved_loop_depth > 0;
    f.loop_depth = 0;
    f.fn_return_block = 0;
    f.self_tco_loop = 0xffffffff;
    f.tail_call_node = 0;
    f.tco_inhibit = saved_tco_inhibit + 1;
    f.owned_uses_computed = false;
    f.owned_uses = intmap::Map {};
    f.owned_flows = intmap::Map {};
    f.owned_kept = intmap::Map {};
    f.owned_last = intmap::Map {};
    f.nan_elide_computed = false;
    f.nan_observed = intmap::Map {};
    f.return_ignores_nan = elide_nan || f.defer_f32_nan;
    f.elide_nan_block = 0;
    f.f32_scope = 0;
    f.f32_branch = 0;
    f.packed_f32x4_len = 0;
    f.finite_f32_len = 0;
    f.inlined_body_binding = target.binding;
    f.inlined_body_root = body_root;
    f.labels_base = labels_mark;
    f.scratch_body = 0;
    f.scratch_cut = ScratchCut {};
    f.checked_range = CheckedRange {};
    f.current_call = 0;
    f.field_value = false;
    f.evidence_context = 0;
    f.direct_returns = false;
    f.inline_depth += 1;

    let saved_promote_ret_n = f.promote_tail_return_depth;
    {
        var rleft_n: i64 = 1024;
        if !returnsEarlyOrRegion(g.units[f.unit - 1], body_root, true, rleft_n) {
            f.promote_tail_return_depth = exit;
        } else {
            f.promote_tail_return_depth = 0;
        }
    }
    if f.return_ignores_nan { f.elide_f32_nan_node = body_root; }
    let body_val, b_err = stmt(g, f, body_root);
    f.elide_f32_nan_node = 0;
    f.promote_tail_return_depth = saved_promote_ret_n;
    var final_err = b_err;
    // A bare installation lambda has no captures or competing returns.
    // Forward its deferred pair across the block instead of materializing
    // an extra generic copy of the handler just to fill the return slot.
    var forwarded = false;
    if final_err == Error.none && body_val.len == 2 && !s.slots[slot].present &&
        isHandlerLiteral(g.units[f.unit - 1], body_root) {
        let known = findKnownClosure(f, w(g, body_val, 0), w(g, body_val, 1));
        if known >= 0 && known + 1 == f.known_closures_len &&
            f.known_closures[known].depth == exit && f.known_closures[known].deferred {
            f.known_closures[known].depth = exit - 1;
            s.slots[slot] = emit::Slot { true, body_val };
            forwarded = true;
        }
    }
    let no_early_exit_n = s.slots[slot].deliver_count == 0;
    if final_err == Error.none && !forwarded {
        let derr = deliver(g, f, body_val, slot, body_root);
        if derr == Error.unsupported { g.recordFailure(g.units[target.unit - 1], body_root); }
        else if derr != Error.none { final_err = derr; }
    }
    if final_err == Error.none && s.slots[slot].deliver_count == 1 {
        propagateKnownClosures(g, f, s.slots[slot].last_src, s.slots[slot].value, exit - 1);
        propagateValOwnerFacts(g, f, s.slots[slot].last_src, s.slots[slot].value);
    }
    if final_err == Error.none && no_early_exit_n && body_val.ty != wasmty::never {
        promoteCheckedFacts(f, exit);
    }
    close(g, f);
    if final_err == Error.none {
        propagateSlotMask(g, f, slot, caller_locals_mark);
    }

    s.labels.resize(labels_mark);
    f.inline_depth -= 1;
    f.unit = saved_unit;
    f.env = saved_env;
    f.bindings = saved_bindings;
    f.with_cells = saved_with_cells;
    f.unique_boxed = saved_unique_boxed;
    f.unique_boxed_safe_refs = saved_unique_boxed_safe_refs;
    f.excl_merge_len = saved_excl_merge_len;
    f.excl_merge_base = saved_excl_merge_base;
    f.excl_arm_len = saved_excl_arm_len;
    f.excl_arm_base = saved_excl_arm_base;
    f.dead_subtrees_len = saved_dead_len;
    f.dead_subtrees_base = saved_dead_base;
    f.exiting_arm_len = saved_exit_len;
    f.exiting_arm_base = saved_exit_base;
    f.non_escaping_project_node = saved_non_esc_proj;
    f.last_snapshot_box_node = saved_last_snap;
    f.const_rec_bindings = saved_const_rec_bindings;
    f.const_rec_units = saved_const_rec_units;
    f.const_rec_targets = saved_const_rec_targets;
    f.const_rec_len = saved_const_rec_len;
    f.boxed_update_copied = saved_boxed_update_copied;
    f.boxed_update_rhs_node = saved_boxed_update_rhs;
    f.inlined_uncaptured = saved_inlined_uncaptured;
    f.inlined_uncaptured_len = saved_inlined_uncaptured_len;
    f.unique_owned = saved_unique_owned;
    f.loop_depth = saved_loop_depth;
    f.enclosing_loop = saved_enclosing_loop;
    f.fn_return_block = saved_fn_ret_block;
    f.self_tco_loop = saved_self_tco_loop;
    f.tail_call_node = saved_tail_call;
    f.tco_inhibit = saved_tco_inhibit;
    f.owned_uses_computed = saved_owned_computed;
    f.owned_uses = saved_owned_uses;
    f.owned_flows = saved_owned_flows;
    f.owned_kept = saved_owned_kept;
    f.owned_last = saved_owned_last;
    f.nan_elide_computed = saved_nan_computed;
    f.nan_observed = saved_nan_observed;
    f.return_ignores_nan = saved_return_ignores_nan;
    f.elide_nan_block = saved_elide_nan_block;
    f.f32_scope = saved_f32_scope;
    f.f32_branch = saved_f32_branch;
    f.packed_f32x4 = saved_packs;
    f.packed_f32x4_len = saved_packs_len;
    f.finite_f32 = saved_finite_f32;
    f.finite_f32_len = saved_finite_f32_len;
    f.inlined_body_binding = saved_inlined_body;
    f.inlined_body_root = saved_inlined_root;
    f.labels_base = saved_labels_base;
    f.scratch_body = saved_scratch_body;
    f.scratch_cut = saved_scratch_cut;
    f.serial = saved_serial;
    f.checked_range = saved_checked_range;
    f.current_call = saved_current_call;
    f.field_value = saved_field_value;
    f.evidence_context = saved_evidence_context;
    f.direct_returns = saved_direct_returns;

    if final_err != Error.none { return neverVal(), false, final_err; }
    if !g.s.slots[slot].present { return neverVal(), true, Error.none; }
    return g.s.slots[slot].value, true, Error.none;
}
fn constructorFunction(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let n = g.units[f.unit - 1].node(id);
    let ty, error = typeOf(g, f, id);
    if error != Error.none { return neverVal(), error; }
    return partial(g, f, emit::InstanceKind.constructor, BindingRef { f.unit, n.a }, ty, Vals {}, id);
}
fn primitiveFunction(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let ty, error = typeOf(g, f, id);
    if error != Error.none { return neverVal(), error; }
    // A primitive node is its own target: the unit's primitive catalog.
    return partial(g, f, emit::InstanceKind.primitive, BindingRef { f.unit, id | primitive_node_bit }, ty, Vals {}, id);
}

// A global constant: an array has one persistent owner per instance, which the
// start function makes. Other results of calls are computed at the first use.
fn pool(g: Generator&, f: Fn&, target: BindingRef, ty: Ty, id: u32) -> Val, Error {
    let cached = findCheckedPool(f, target.unit, target.binding, ty);
    if cached >= 0 {
        let cp = f.checked_pools[cached];
        if cp.generation == 0xffffffff {
            return valOf1(g, ty, cp.slot), Error.none;
        }
        return valOf2(g, ty, cp.slot, cp.generation), Error.none;
    }
    let key = InstanceKey { emit::InstanceKind.pool, target.unit, target.binding, ty, 0, 0 };
    var instance, present = g.find(key);
    if !present {
        if g.s.parallel_readonly {
            emit::abortParallel(g, 10);
            return neverVal(), Error.unsupported;
        } else {
            let created, error = g.addInstanceWith(key, Env {}, Tys {}, ty, false, Tys {}, g.units[f.unit - 1], id);
            if error != Error.none { return neverVal(), error; }
            let at = g.s.pool_words.len as u32;
            let first = g.module.addGlobal(VT_i32, true, 0);
            let second = g.module.addGlobal(VT_i32, true, 0);
            let third = g.module.addGlobal(VT_i32, true, 0);
            g.s.pool_words.push(first);
            g.s.pool_words.push(second);
            g.s.pool_words.push(third);
            g.s.instances[created].pool_offset = at;
            if emit::isOwnerTag(tagOf(g, ty)) { g.s.pool_order.push(created); }
            instance = created;
        }
    }
    let pool_at = g.s.instances[instance].pool_offset;
    var popped = neverVal();
    var perr = Error.none;
    if pool_at != 0xffffffff {
        let lay, lerr = g.types.layout(ty);
        if lerr == Error.none && (lay.len == 1 || lay.len == 2) &&
            lay[0] == VT_i32 && (lay.len == 1 || lay[1] == VT_i32) {
            let slot_global = g.s.pool_words[pool_at];
            let generation_global = g.s.pool_words[pool_at + 1];
            let state_global = g.s.pool_words[pool_at + 2];
            let made, ferr = fresh(g, f, ty, id);
            if ferr != Error.none { return neverVal(), ferr; }
            gget(g, state_global);
            i32Const(g, 1);
            op(g, OP_i32_eq);
            let _ = open(g, f, OP_if_);
            gget(g, slot_global);
            lset(g, w(g, made, 0));
            if made.len == 2 {
                gget(g, generation_global);
                lset(g, w(g, made, 1));
            }
            op(g, OP_else_);
            callf(g, g.s.instances[instance].function);
            if made.len == 2 { lset(g, w(g, made, 1)); }
            lset(g, w(g, made, 0));
            close(g, f);
            popped = made;
        }
    }
    if popped.ty == wasmty::never {
        callf(g, g.s.instances[instance].function);
        popped, perr = pop(g, f, ty, id);
    }
    if perr == Error.none && (popped.len == 1 || popped.len == 2) {
        var exact_length: u32 = 0xffffffff;
        if tagOf(g, ty) == wasmty::Tag.array && popped.len == 2 {
            let tm .= g.units[target.unit - 1];
            let body .= tm.body(target.binding);
            if body && !body.is_function {
                let root = unwrapSingleBody(tm, body.root);
                if root != 0 && tm.node(root).tag == core::Tag.array {
                    g.recordInlined(target.unit, target.binding);
                    exact_length = tm.children(root).len as u32;
                }
            }
        }
        let gen_loc: u32 = if popped.len == 2 { w(g, popped, 1) } else { 0xffffffff };
        recordCheckedPool(f, target.unit, target.binding, ty, w(g, popped, 0), gen_loc, exact_length);
    }
    return popped, perr;
}
// Emit a memoized helper `persist_rec(old_ptr: i32) -> new_ptr: i32` that copies a
// recursive nominal node into the persistent bump region and recursively persists
// all nested owners and recursive pointers, recording deeply-immutable boxes in `static_blocks`.
recursive fn ensurePersistRecHelper(g: Generator&, unit: u32, ty: Ty) -> u32, Error {
    let key = emit::key64(ty, 1);
    let existing, found = g.s.persist_rec_helpers.get(key);
    if found { return existing, Error.none; }
    if g.s.parallel_readonly { emit::abortParallel(g, 10); return 0, Error.unsupported; }
    let fn_id = g.module.addFunction(g.module.signature([VT_i32], [VT_i32]));
    g.s.persist_rec_helpers.put(key, fn_id);
    emit::recordParentAux(3, ty, fn_id);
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
    let bbytes, berr = blockBytes(g, nf, ty, 0);
    if berr != Error.none {
        reloc::rewind(sites_mark);
        s.code.resize(code_mark); s.locals.resize(locals_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
        return 0, berr;
    }
    let rt = g.runtime_();
    let new_ptr = local32(g, nf);
    lget(g, old_ptr);
    op(g, OP_i32_eqz);
    let z_if = open(g, nf, OP_if_);
    i32Const(g, 0);
    op(g, OP_return_);
    close(g, nf);
    i32Const(g, bbytes);
    callf(g, rt.alloc_persistent);
    lset(g, new_ptr);
    memoryCopy(g, new_ptr, 0, old_ptr, bbytes);
    if rt.has_persistent_state {
        lget(g, new_ptr);
        i32Const(g, bbytes);
        i32Const(g, ty);
        callf(g, rt.record_static_block);
    }
    let is_rec, rec_err = g.types.isRecursive(ty);
    if rec_err != Error.none {
        reloc::rewind(sites_mark);
        s.code.resize(code_mark); s.locals.resize(locals_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
        return 0, rec_err;
    }
    if !is_rec {
        let perr = persistFlatAt(g, nf, new_ptr, 0, ty, 0, 0);
        if perr != Error.none {
            reloc::rewind(sites_mark);
            s.code.resize(code_mark); s.locals.resize(locals_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
            return 0, perr;
        }
    } else {
    let cases, cerr = g.types.variants(ty);
    if cerr != Error.none {
        reloc::rewind(sites_mark);
        s.code.resize(code_mark); s.locals.resize(locals_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
        return 0, cerr;
    }
    if cases.len == 1 {
        let perr = persistFlatAt(g, nf, new_ptr, 0, g.types.variant_payloads[cases.payloads], 0, 0);
        if perr != Error.none {
            reloc::rewind(sites_mark);
            s.code.resize(code_mark); s.locals.resize(locals_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
            return 0, perr;
        }
    } else if cases.len > 1 {
        let _, payload_off, serr = g.types.sumTagInfo(ty);
        if serr != Error.none {
            reloc::rewind(sites_mark);
            s.code.resize(code_mark); s.locals.resize(locals_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
            return 0, serr;
        }
        let tag_loc = local32(g, nf);
        lget(g, new_ptr);
        let tlerr = emitTagLoad(g, ty, 0);
        if tlerr != Error.none {
            reloc::rewind(sites_mark);
            s.code.resize(code_mark); s.locals.resize(locals_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
            return 0, tlerr;
        }
        lset(g, tag_loc);
        for ci in 0..(cases.len as i64) {
            let pty = g.types.variant_payloads[cases.payloads + ci];
            let pholds, herr = g.contentsHoldMemory(pty);
            if herr != Error.none {
                reloc::rewind(sites_mark);
                s.code.resize(code_mark); s.locals.resize(locals_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
                return 0, herr;
            }
            if !pholds { continue; }
            lget(g, tag_loc);
            i32Const(g, g.types.variant_tags[cases.tags + ci]);
            op(g, OP_i32_eq);
            let cif = open(g, nf, OP_if_);
            let perr = persistFlatAt(g, nf, new_ptr, payload_off, pty, 0, 0);
            if perr != Error.none {
                reloc::rewind(sites_mark);
                s.code.resize(code_mark); s.locals.resize(locals_mark); s.labels.resize(labels_mark); s.handles.resize(handles_mark); s.handle_cells_len = handle_cells_mark;
                return 0, perr;
            }
            close(g, nf);
        }
    }
    }
    lget(g, new_ptr);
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

// Recursively persists nested owned arrays and recursive boxes stored flat at `base + offset`.
// All module const pools are deeply immutable, so nested pools always use mode = 2 (static_pool_flag | live_flag).
recursive fn persistFlatAt(g: Generator&, f: Fn&, base: u32, offset: u32, ty: Ty, id: u32, depth: i64) -> Error {
    if depth > 32 { return Error.none; }
    let holds, herr = g.contentsHoldMemory(ty);
    if herr != Error.none { return herr; }
    if !holds { return Error.none; }
    let is_rec, rerr = g.types.isRecursive(ty);
    if rerr != Error.none { return rerr; }
    if is_rec {
        let helper_fn, aerr = ensurePersistRecHelper(g, f.unit, ty);
        if aerr != Error.none { return aerr; }
        let old_p = local32(g, f);
        lget(g, base);
        loadI32(g, offset);
        lset(g, old_p);
        lget(g, base);
        lget(g, old_p);
        callf(g, helper_fn);
        storeI32(g, offset);
        return Error.none;
    }
    let n = g.types.node(ty);
    match n.tag {
        array => {
            let c_slot = local32(g, f);
            let c_gen = local32(g, f);
            let p_slot = local32(g, f);
            let p_gen = local32(g, f);
            lget(g, base);
            loadI32(g, offset);
            lset(g, c_slot);
            lget(g, base);
            loadI32(g, offset + 4);
            lset(g, c_gen);
            let elem_ty = n.a;
            let elem_step, serr = stride(g, f, elem_ty, id);
            if serr != Error.none { return serr; }
            lget(g, c_slot);
            lget(g, c_gen);
            i32Const(g, elem_step);
            i32Const(g, 2);
            callf(g, g.runtime_().persist);
            lset(g, p_gen);
            lset(g, p_slot);
            lget(g, base);
            lget(g, p_slot);
            storeI32(g, offset);
            lget(g, base);
            lget(g, p_gen);
            storeI32(g, offset + 4);
            let elem_holds, eherr = g.contentsHoldMemory(elem_ty);
            if eherr != Error.none { return eherr; }
            if elem_holds {
                let perr = persistArrayElements(g, f, p_slot, p_gen, elem_ty, elem_step, id, depth + 1);
                if perr != Error.none { return perr; }
            }
            return Error.none;
        },
        packed => {
            let c_slot = local32(g, f);
            let c_gen = local32(g, f);
            lget(g, base);
            loadI32(g, offset);
            lset(g, c_slot);
            lget(g, base);
            loadI32(g, offset + 4);
            lset(g, c_gen);
            let p_slot, p_gen, perr = emitPackedPersist(g, f, c_slot, c_gen, ty, id, depth);
            if perr != Error.none { return perr; }
            lget(g, base);
            lget(g, p_slot);
            storeI32(g, offset);
            lget(g, base);
            lget(g, p_gen);
            storeI32(g, offset + 4);
            return Error.none;
        },
        seq => {
            let c_slot = local32(g, f);
            let c_gen = local32(g, f);
            lget(g, base);
            loadI32(g, offset);
            lset(g, c_slot);
            lget(g, base);
            loadI32(g, offset + 4);
            lset(g, c_gen);
            let p_slot, p_gen, perr = emitSeqPersist(g, f, c_slot, c_gen, ty, id, depth);
            if perr != Error.none { return perr; }
            lget(g, base);
            lget(g, p_slot);
            storeI32(g, offset);
            lget(g, base);
            lget(g, p_gen);
            storeI32(g, offset + 4);
            return Error.none;
        },
        ref, link, view => {
            let c_slot = local32(g, f);
            let c_gen = local32(g, f);
            lget(g, base);
            loadI32(g, offset);
            lset(g, c_slot);
            lget(g, c_slot);
            i32Const(g, g.runtime_().layout.persistent_split);
            op(g, OP_i32_lt_u);
            let _ = open(g, f, OP_if_);
            lget(g, base);
            loadI32(g, offset + 4);
            lset(g, c_gen);
            let elem_ty = n.a;
            let elem_step, serr = stride(g, f, elem_ty, id);
            if serr != Error.none { return serr; }
            let p_slot = local32(g, f);
            let p_gen = local32(g, f);
            lget(g, c_slot);
            lget(g, c_gen);
            i32Const(g, elem_step);
            i32Const(g, 2);
            callf(g, g.runtime_().persist);
            lset(g, p_gen);
            lset(g, p_slot);
            lget(g, base);
            lget(g, p_slot);
            storeI32(g, offset);
            lget(g, base);
            lget(g, p_gen);
            storeI32(g, offset + 4);
            let elem_holds, eherr = g.contentsHoldMemory(elem_ty);
            if eherr != Error.none { return eherr; }
            if elem_holds {
                let perr = persistArrayElements(g, f, p_slot, p_gen, elem_ty, elem_step, id, depth + 1);
                if perr != Error.none { return perr; }
            }
            close(g, f);
            return Error.none;
        },
        tuple => {
            for at in 0..(n.b as i64) {
                let item_ty = g.types.words[n.a + at];
                let ioff, ierr = g.types.tupleItemByteOffset(ty, at);
                if ierr != Error.none { return ierr; }
                let perr = persistFlatAt(g, f, base, offset + ioff, item_ty, id, depth + 1);
                if perr != Error.none { return perr; }
            }
            return Error.none;
        },
        record => {
            for idx in 0..(n.b as i64) {
                let field_ty = g.types.recordField(ty, idx).ty;
                let foff, ferr = g.types.recordFieldByteOffset(ty, idx);
                if ferr != Error.none { return ferr; }
                let perr = persistFlatAt(g, f, base, offset + foff, field_ty, id, depth + 1);
                if perr != Error.none { return perr; }
            }
            return Error.none;
        },
        nominal => {
            let cases, cerr = g.types.variants(ty);
            if cerr != Error.none { return cerr; }
            if cases.len == 1 {
                return persistFlatAt(g, f, base, offset, g.types.variant_payloads[cases.payloads], id, depth + 1);
            }
            if cases.len > 1 {
                let is_sn, _, _, _, _, _, _, sn_err = g.types.scalarNiche(ty);
                if sn_err != Error.none { return sn_err; }
                let is_fn, _, _, _, _, _, fn_err = g.types.fieldNiche(ty);
                if fn_err != Error.none { return fn_err; }
                let is_dn, _, _, _, _, _, dn_err = g.types.disjointNiche(ty);
                if dn_err != Error.none { return dn_err; }
                if is_sn || is_fn || is_dn { return Error.none; }
                let is_niche, _, _, some_pty, nerr = g.types.nullableNiche(ty);
                if nerr != Error.none { return nerr; }
                if is_niche {
                    let helper_fn, aerr = ensurePersistRecHelper(g, f.unit, some_pty);
                    if aerr != Error.none { return aerr; }
                    let old_p = local32(g, f);
                    lget(g, base);
                    loadI32(g, offset);
                    lset(g, old_p);
                    lget(g, base);
                    lget(g, old_p);
                    callf(g, helper_fn);
                    storeI32(g, offset);
                    return Error.none;
                }
                let _, payload_off, serr = g.types.sumTagInfo(ty);
                if serr != Error.none { return serr; }
                let tag_loc = local32(g, f);
                lget(g, base);
                let tlerr = emitTagLoad(g, ty, offset);
                if tlerr != Error.none { return tlerr; }
                lset(g, tag_loc);
                for ci in 0..(cases.len as i64) {
                    let pty = g.types.variant_payloads[cases.payloads + ci];
                    let is_out, oerr = g.types.variantOutlined(ty, ci);
                    if oerr != Error.none { return oerr; }
                    let pholds, pherr = g.contentsHoldMemory(pty);
                    if pherr != Error.none { return pherr; }
                    if !is_out && !pholds { continue; }
                    lget(g, tag_loc);
                    i32Const(g, g.types.variant_tags[cases.tags + ci]);
                    op(g, OP_i32_eq);
                    let cif = open(g, f, OP_if_);
                    if is_out {
                        let helper_fn, aerr = ensurePersistRecHelper(g, f.unit, pty);
                        if aerr != Error.none { return aerr; }
                        let old_p = local32(g, f);
                        lget(g, base);
                        loadI32(g, offset + payload_off);
                        lset(g, old_p);
                        lget(g, base);
                        lget(g, old_p);
                        callf(g, helper_fn);
                        storeI32(g, offset + payload_off);
                    } else {
                        let perr = persistFlatAt(g, f, base, offset + payload_off, pty, id, depth + 1);
                        if perr != Error.none { return perr; }
                    }
                    close(g, f);
                }
            }
            return Error.none;
        },
        _ => { return Error.none; },
    }
}

recursive fn persistArrayElements(g: Generator&, f: Fn&, p_slot: u32, p_gen: u32, elem_ty: Ty, elem_step: u32, id: u32, depth: i64) -> Error {
    let rt = g.runtime_();
    let entry = local32(g, f);
    let arr_base = local32(g, f);
    let arr_len = local32(g, f);
    let idx = local32(g, f);
    let elem_addr = local32(g, f);
    lget(g, p_slot);
    lget(g, p_gen);
    callf(g, rt.check);
    ltee(g, entry);
    loadI32(g, squid_direct_runtime::entry_base);
    lset(g, arr_base);
    lget(g, entry);
    loadI32(g, squid_direct_runtime::entry_length);
    lset(g, arr_len);
    i32Const(g, 0);
    lset(g, idx);
    let exit = open(g, f, OP_block);
    let top = open(g, f, OP_loop);
    lget(g, idx);
    lget(g, arr_len);
    op(g, OP_i32_ge_u);
    br(g, f, OP_br_if, exit);
    lget(g, arr_base);
    lget(g, idx);
    i32Const(g, elem_step);
    op(g, OP_i32_mul);
    op(g, OP_i32_add);
    lset(g, elem_addr);
    let perr = persistFlatAt(g, f, elem_addr, 0, elem_ty, id, depth);
    if perr != Error.none { return perr; }
    lget(g, idx);
    i32Const(g, 1);
    op(g, OP_i32_add);
    lset(g, idx);
    br(g, f, OP_br, top);
    close(g, f);
    close(g, f);
    return Error.none;
}

recursive fn poolBody(g: Generator&, f: Fn&, instance_id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let at = g.s.instances[f.instance_id].pool_offset;
    assert(at != 0xffffffff);
    let slot_global = g.s.pool_words[at];
    let generation_global = g.s.pool_words[at + 1];
    let state_global = g.s.pool_words[at + 2];
    let rt = g.runtime_();
    let persist = rt.persist;
    let key = g.s.instances[instance_id].key;
    gget(g, state_global);
    i32Const(g, 1);
    op(g, OP_i32_ne);
    let opened = open(g, f, OP_if_);
    // Initialization cycles trap.
    gget(g, state_global);
    i32Const(g, 2);
    op(g, OP_i32_eq);
    trap(g, f);
    i32Const(g, 2);
    gset(g, state_global);
    // The first use can be anywhere, so what the caller knows about its own arrays has to stay.
    let is_owner = emit::isOwnerTag(tagOf(g, key.ty));
    var escape_mark: u32 = 0;
    if !is_owner {
        escape_mark = local32(g, f);
        gget(g, rt.escape_min_slot);
        lset(g, escape_mark);
    }
    let owner_mark = local32(g, f);
    let stack_mark = local32(g, f);
    markInto(g, g.s.code, owner_mark, stack_mark);
    let value_instance, error = g.named(BindingRef { key.unit, key.id }, key.ty, m, 0);
    if error != Error.none { return neverVal(), error; }
    callf(g, g.s.instances[value_instance].function);
    let value, error = pop(g, f, key.ty, 0);
    if error != Error.none { return neverVal(), error; }
    var p_slot: u32 = 0;
    var p_gen: u32 = 0;
    if !is_owner {
        p_slot = w(g, value, 0);
        if value.len == 2 { p_gen = w(g, value, 1); }
    } else if tagOf(g, key.ty) == wasmty::Tag.packed {
        let ps, pg, perr = emitPackedPersist(g, f, w(g, value, 0), w(g, value, 1), key.ty, 0, 0);
        if perr != Error.none { return neverVal(), perr; }
        p_slot = ps;
        p_gen = pg;
    } else if tagOf(g, key.ty) == wasmty::Tag.seq {
        let ps, pg, perr = emitSeqPersist(g, f, w(g, value, 0), w(g, value, 1), key.ty, 0, 0);
        if perr != Error.none { return neverVal(), perr; }
        p_slot = ps;
        p_gen = pg;
    } else {
        lget(g, w(g, value, 0));
        lget(g, w(g, value, 1));
        let element, error = elementOf(g, f, key.ty, 0);
        if error != Error.none { return neverVal(), error; }
        let step, error = stride(g, f, element, 0);
        if error != Error.none { return neverVal(), error; }
        i32Const(g, step);
        // All module const pools are deeply immutable: always emit mode = 2 (static_pool_flag | live_flag).
        i32Const(g, 2);
        callf(g, persist);
        p_slot = local32(g, f);
        p_gen = local32(g, f);
        lset(g, p_gen);
        lset(g, p_slot);
        let elem_holds, eherr = g.contentsHoldMemory(element);
        if eherr != Error.none { return neverVal(), eherr; }
        if elem_holds {
            let perr = persistArrayElements(g, f, p_slot, p_gen, element, step, 0, 0);
            if perr != Error.none { return neverVal(), perr; }
        }
    }
    lget(g, p_slot);
    gset(g, slot_global);
    if value.len == 2 {
        lget(g, p_gen);
        gset(g, generation_global);
    }
    releaseTo(g, owner_mark, stack_mark);
    if is_owner { i32Const(g, 0xffffffff); } else { lget(g, escape_mark); }
    gset(g, rt.escape_min_slot);
    i32Const(g, 1);
    gset(g, state_global);
    close(g, f);
    let result, error = fresh(g, f, key.ty, 0);
    if error != Error.none { return result, error; }
    gget(g, slot_global);
    lset(g, w(g, result, 0));
    if result.len == 2 {
        gget(g, generation_global);
        lset(g, w(g, result, 1));
    }
    return result, Error.none;
}

fn isRodataCandidateArg(m: const Module&, node_id: u32) -> bool {
    if node_id == 0 { return false; }
    let t = m.node(node_id).tag;
    return t == core::Tag.reference || t == core::Tag.project;
}

fn matchRodataIndexParam(g: const Generator&, tm: const Module&, idx_node: u32, param_b: u32) -> bool {
    if idx_node == 0 { return false; }
    if localRef(tm, idx_node) == param_b { return true; }
    let n = tm.node(idx_node);
    // Allow zero-extending U8/U16 -> U32 via `byte.to_u32` or `numeric_convert`.
    if (n.tag == core::Tag.scalar || n.tag == core::Tag.associated) &&
        n.op == core::Op.numeric_convert && localRef(tm, n.a) == param_b {
        let pt = tm.types.node(tm.typeOf(n.a)).tag;
        return pt == types::Tag.unsigned8 || pt == types::Tag.unsigned16 || pt == types::Tag.unsigned32;
    }
    if n.tag == core::Tag.project && localRef(tm, n.a) == param_b {
        let sp = tm.fieldSpelling(tm.projection(n.b).field);
        if sp.present && sp.value == "to_u32" {
            let pt = tm.types.node(tm.typeOf(n.a)).tag;
            return pt == types::Tag.unsigned8 || pt == types::Tag.unsigned16 || pt == types::Tag.unsigned32;
        }
    }
    return false;
}

fn forwardsElementRead(g: Generator&, target: BindingRef) -> bool {
    if !g.hasUnit(target.unit) { return false; }
    let m .= g.units[target.unit - 1];
    let body .= m.body(target.binding);
    if !body || !body.is_function || body.runtime ||
        ast::isNoInlineHint(m.binding(target.binding).capability_parameters.inline_hint) { return false; }
    let params = m.bodyParameters(body);
    if params.len != 2 || params[0].binding == 0 || params[1].binding == 0 { return false; }
    let root = scratchReturned(m, unwrapSingleBody(m, body.root));
    if root == 0 { return false; }
    let ok, values, index = matchArrayGet(m, root);
    if !ok || localRef(m, values) != params[0].binding || localRef(m, index) != params[1].binding { return false; }
    g.recordInlined(target.unit, target.binding);
    return true;
}

// Loop proofs use only direct element accesses. The method name alone
// says nothing about which element is read or whether the call allocates.
fn readsElement(g: Generator&, m: const Module&, receiver: u32, field: u32, env: Env, allow_packed_or_seq: bool = false) -> bool {
    let source = m.typeOf(receiver);
    let ty, known = lowerInEnv(g, m, source, env);
    if !known { return false; }
    let kind = tagOf(g, ty);
    if kind != wasmty::Tag.array && kind != wasmty::Tag.view &&
        (!allow_packed_or_seq || (kind != wasmty::Tag.seq && kind != wasmty::Tag.packed)) { return false; }
    let target, exists, _ = g.dispatchTargetForReceiver(m, source, ty, field, types::Operator.none);
    return exists && forwardsElementRead(g, target);
}
fn readsElementMethod(g: Generator&, m: const Module&, id: u32, env: Env = Env {}) -> bool {
    let project = m.node(id);
    return project.tag == core::Tag.project && readsElement(g, m, project.a, m.projection(project.b).field, env, true);
}
fn matchArrayGetOrAt(g: Generator&, m: const Module&, inner: u32, env: Env = Env {}) -> bool, u32, u32 {
    let ok, arr_n, idx_n = matchArrayGet(m, inner);
    if ok { return true, arr_n, idx_n; }
    let n = m.node(inner);
    if n.tag == core::Tag.apply && m.node(n.a).tag == core::Tag.project {
        let project = m.node(n.a);
        if readsElement(g, m, project.a, m.projection(project.b).field, env) { return true, project.a, n.b; }
    } else if n.tag == core::Tag.call {
        let ci = m.call(inner);
        if ci.arguments.len == 2 && forwardsElementRead(g, followAliasTarget(g, g.resolve(m, ci.target))) {
            return true, ci.arguments[0], ci.arguments[1];
        }
    }
    return false, 0, 0;
}

fn matchRodataLengthExpr(g: Generator&, tm: const Module&, node_id: u32, param0: u32, arr_ty: Ty) -> bool, BindingRef {
    let none = BindingRef { 0, 0 };
    if node_id == 0 { return false, none; }
    if lengthReceiver(tm, node_id) == param0 { return true, none; }
    let n = tm.node(node_id);
    if n.tag == core::Tag.call {
        let ci = tm.call(node_id);
        if ci.arguments.len != 1 || localRef(tm, ci.arguments[0]) != param0 { return false, none; }
        let tgt = followAliasTarget(g, g.resolve(tm, ci.target));
        if !g.hasUnit(tgt.unit) { return false, none; }
        let lm .= g.units[tgt.unit - 1];
        let lbody .= lm.body(tgt.binding);
        if !lbody || !lbody.is_function || lbody.runtime ||
            ast::isNoInlineHint(lm.binding(tgt.binding).capability_parameters.inline_hint) { return false, none; }
        let lp = lm.bodyParameters(lbody);
        if lp.len != 1 || lengthReceiver(lm, scratchReturned(lm, lbody.root)) != lp[0].binding { return false, none; }
        return true, tgt;
    }
    if n.tag == core::Tag.project && localRef(tm, n.a) == param0 {
        let field = tm.projection(n.b).field;
        if readsLength(g, tm, n.a, field, Env {}) { return true, none; }
        if arr_ty != 0 {
            let tgt, exists, _ = g.dispatchTargetForReceiver(tm, tm.typeOf(n.a), arr_ty, field, types::Operator.none);
            if exists && g.hasUnit(tgt.unit) {
                let lm .= g.units[tgt.unit - 1];
                let lbody .= lm.body(tgt.binding);
                if lbody && lbody.is_function && !lbody.runtime &&
                    !ast::isNoInlineHint(lm.binding(tgt.binding).capability_parameters.inline_hint) {
                    let lp = lm.bodyParameters(lbody);
                    if lp.len == 1 && lengthReceiver(lm, scratchReturned(lm, lbody.root)) == lp[0].binding {
                        return true, tgt;
                    }
                }
            }
        }
    }
    return false, none;
}

// Matches checked `Array.get`-style bodies:
//   if index < Array.length values: return $Just (@array.get values index)
//   return $Nothing
// (or the equivalent `if ... then $Just ... else $Nothing` expression).
fn matchCheckedArrayGet(g: Generator&, tm: const Module&, body: const core::Body&, p0: u32, p1: u32, arr_ty: Ty) -> bool, u32, u32, BindingRef {
    let none = BindingRef { 0, 0 };
    if body.runtime || ast::isNoInlineHint(tm.binding(body.binding).capability_parameters.inline_hint) {
        return false, 0, 0, none;
    }
    let root = forwardingRoot(tm, body.root);
    if root == 0 { return false, 0, 0, none; }
    var cond_id: u32 = 0;
    var then_id: u32 = 0;
    var else_id: u32 = 0;
    let rn = tm.node(root);
    if rn.tag == core::Tag.suite || rn.tag == core::Tag.block_ {
        let stmts = tm.children(root);
        if stmts.len != 2 { return false, 0, 0, none; }
        let s0 = tm.node(stmts[0]);
        if s0.tag != core::Tag.if_stmt || s0.c != 0 || tm.branchMerges(stmts[0]).len != 0 {
            return false, 0, 0, none;
        }
        let tb = unwrapSingleBody(tm, s0.b);
        if tb == 0 || tm.node(tb).tag != core::Tag.return_ ||
            (tm.node(tb).b != body.root && tm.node(tb).b != root) {
            return false, 0, 0, none;
        }
        cond_id = s0.a;
        then_id = scratchReturned(tm, tb);
        else_id = scratchReturned(tm, unwrapSingleBody(tm, stmts[1]));
    } else if rn.tag == core::Tag.if_stmt && rn.c != 0 && tm.branchMerges(root).len == 0 {
        let tb = unwrapSingleBody(tm, rn.b);
        let eb = unwrapSingleBody(tm, rn.c);
        if tb == 0 || tm.node(tb).tag != core::Tag.return_ ||
            (tm.node(tb).b != body.root && tm.node(tb).b != root) ||
            eb == 0 || tm.node(eb).tag != core::Tag.return_ ||
            (tm.node(eb).b != body.root && tm.node(eb).b != root) {
            return false, 0, 0, none;
        }
        cond_id = rn.a;
        then_id = scratchReturned(tm, tb);
        else_id = scratchReturned(tm, eb);
    } else if rn.tag == core::Tag.if_value {
        cond_id = rn.a;
        then_id = scratchReturned(tm, unwrapSingleBody(tm, rn.b));
        else_id = scratchReturned(tm, unwrapSingleBody(tm, rn.c));
    } else {
        return false, 0, 0, none;
    }
    if cond_id == 0 || then_id == 0 || else_id == 0 { return false, 0, 0, none; }
    let cn = tm.node(cond_id);
    if cn.tag != core::Tag.scalar { return false, 0, 0, none; }
    var idx_cond: u32 = 0;
    var len_cond: u32 = 0;
    if cn.op == core::Op.less {
        idx_cond = cn.a;
        len_cond = cn.b;
    } else if cn.op == core::Op.greater {
        len_cond = cn.a;
        idx_cond = cn.b;
    } else {
        return false, 0, 0, none;
    }
    if !matchRodataIndexParam(g, tm, idx_cond, p1) { return false, 0, 0, none; }
    let idx_ty = tm.types.node(tm.typeOf(idx_cond)).tag;
    if idx_ty != types::Tag.unsigned8 && idx_ty != types::Tag.unsigned16 && idx_ty != types::Tag.unsigned32 {
        return false, 0, 0, none;
    }
    let len_ok, len_tgt = matchRodataLengthExpr(g, tm, len_cond, p0, arr_ty);
    if !len_ok { return false, 0, 0, none; }
    let tn = tm.node(then_id);
    let en = tm.node(else_id);
    if tn.tag != core::Tag.construct || tn.b == 0 || en.tag != core::Tag.construct || en.b != 0 {
        return false, 0, 0, none;
    }
    let reads, arr_n, idx_n = matchArrayGetOrAt(g, tm, tn.b);
    if !reads || localRef(tm, arr_n) != p0 || !matchRodataIndexParam(g, tm, idx_n, p1) {
        return false, 0, 0, none;
    }
    let just_tag = tm.constructor(tn.a).tag;
    let nothing_tag = tm.constructor(en.a).tag;
    if just_tag == nothing_tag { return false, 0, 0, none; }
    return true, just_tag, nothing_tag, len_tgt;
}

// A forwarding check can read an immutable literal without constructing
// an array handle. Match the body so user-defined wrappers qualify too.
fn tryRodataReadForwarder(g: Generator&, f: Fn&, target: BindingRef, first: u32, second: u32, id: u32) -> Val, bool, Error {
    let m .= g.units[f.unit - 1];
    if (!isRodataCandidateArg(m, first) && !isRodataCandidateArg(m, second)) ||
        !g.hasUnit(target.unit) {
        return neverVal(), false, Error.none;
    }
    let resolved = followAliasTarget(g, target);
    if !g.hasUnit(resolved.unit) { return neverVal(), false, Error.none; }
    let tm .= g.units[resolved.unit - 1];
    let body .= tm.body(resolved.binding);
    if !body || !body.is_function { return neverVal(), false, Error.none; }
    let params = tm.bodyParameters(body);
    if params.len != 2 { return neverVal(), false, Error.none; }
    let inner = scratchReturned(tm, unwrapSingleBody(tm, body.root));
    if inner == 0 { return neverVal(), false, Error.none; }
    let reads, array_node, index_node = matchArrayGetOrAt(g, tm, inner);
    if reads {
        if localRef(tm, array_node) == params[0].binding && matchRodataIndexParam(g, tm, index_node, params[1].binding) {
            let rd, found = tryResolveRodata(g, f, first);
            if !found { return neverVal(), false, Error.none; }
            g.recordInlined(resolved.unit, resolved.binding);
            let value, error = emitRodataRead(g, f, rd, second, id);
            return value, true, error;
        }
        // Wrapper projecting a scalar array field from a #run const struct, e.g. `AsciiLut.at lut byte => lut.table.at byte.to_u32`.
        if tm.node(array_node).tag == core::Tag.project &&
            localRef(tm, tm.node(array_node).a) == params[0].binding &&
            matchRodataIndexParam(g, tm, index_node, params[1].binding) {
            let field_name, has_fn = projectFieldNameId(g, tm, array_node);
            if has_fn {
                let field_ty, ferr = g.types.lower(tm, tm.typeOf(array_node), Env {});
                if ferr != Error.none {
                    g.dropFailure();
                } else {
                    let rd, found = tryResolveRodataField(g, f, first, field_name, field_ty);
                    if found {
                        g.recordInlined(resolved.unit, resolved.binding);
                        let value, error = emitRodataRead(g, f, rd, second, id);
                        return value, true, error;
                    }
                }
            }
        }
        return neverVal(), false, Error.none;
    }
    let arr_ty, arr_ok = lowerInEnv(g, m, m.typeOf(first), f.env);
    let checked_get, just_tag, nothing_tag, len_tgt = matchCheckedArrayGet(
        g, tm, body, params[0].binding, params[1].binding, if arr_ok { arr_ty } else { 0 },
    );
    if checked_get {
        let rd, found = tryResolveRodata(g, f, first);
        if found {
            let result_ty, rerr = g.types.lower(m, m.typeOf(id), f.env);
            if rerr != Error.none {
                g.dropFailure();
            } else if tagOf(g, result_ty) == wasmty::Tag.nominal &&
                invariantOwner(g, result_ty).unit == 0 &&
                !hasConstructorInvariants(g, m, m.typeOf(id), just_tag) &&
                !hasConstructorInvariants(g, m, m.typeOf(id), nothing_tag) {
                let cases, cerr = g.types.variants(result_ty);
                if cerr == Error.none {
                    var just_pos: i64 = -1;
                    var nothing_pos: i64 = -1;
                    for ci in 0..(cases.len as i64) {
                        let t = g.types.variant_tags[cases.tags + ci];
                        if t == just_tag { just_pos = ci; }
                        else if t == nothing_tag { nothing_pos = ci; }
                    }
                    if just_pos >= 0 && nothing_pos >= 0 &&
                        g.types.variant_payloads[cases.payloads + just_pos] == rd.elem_ty {
                        let nlen, nlerr = layoutLen(g, f, g.types.variant_payloads[cases.payloads + nothing_pos], id);
                        if nlerr == Error.none && nlen == 0 {
                            if resolved != target { let _ = recordAliasChain(g, target); }
                            if len_tgt.unit != 0 { g.recordInlined(len_tgt.unit, len_tgt.binding); }
                            g.recordInlined(resolved.unit, resolved.binding);
                            let value, error = emitRodataCheckedGet(g, f, rd, second, result_ty, just_tag, nothing_tag, id);
                            return value, true, error;
                        }
                        if nlerr != Error.none { g.dropFailure(); }
                    }
                }
            }
        }
        return neverVal(), false, Error.none;
    }
    if tm.node(inner).tag != core::Tag.array_op { return neverVal(), false, Error.none; }
    let operation = tm.arrayOperation(inner);
    if rodataSimdLaneCount(operation) == 0 { return neverVal(), false, Error.none; }
    let children = tm.children(inner);
    if children.len != 2 { return neverVal(), false, Error.none; }
    let arr = localRef(tm, children[0]);
    let pos = localRef(tm, children[1]);
    var receiver: u32 = 0;
    var index: u32 = 0;
    if arr == params[0].binding && pos == params[1].binding {
        receiver = first; index = second;
    } else if arr == params[1].binding && pos == params[0].binding {
        receiver = second; index = first;
    } else {
        return neverVal(), false, Error.none;
    }
    let rd, found = tryResolveRodata(g, f, receiver);
    if !found { return neverVal(), false, Error.none; }
    g.recordInlined(resolved.unit, resolved.binding);
    let value, error = emitRodataSimdRead(g, f, rd, operation, index, id);
    return value, true, error;
}

recursive fn call(g: Generator&, f: Fn&, id: u32, elide_nan: bool = false, elide_narrow: bool = false) -> Val, Error {
    let previous_call = f.current_call;
    f.current_call = id;
    var skip_nan = elide_nan;
    if !skip_nan && g.s.float_bits_observable && g.units[f.unit - 1].typeOf(id) == types::f32_type {
        skip_nan = isBoundedFiniteF32(rangeF32(g, f, g.units[f.unit - 1], id));
    }
    let value, error = callInner(g, f, id, skip_nan, elide_narrow);
    f.current_call = previous_call;
    return value, error;
}
fn matchU8ShrCall(g: Generator&, f: const Fn&, m: const Module&, node_id: u32) -> u32, u32, bool {
    let n = m.node(node_id);
    if n.tag == core::Tag.scalar && n.op == core::Op.i8x16_shr_u && n.c == 0 {
        let kn = m.node(n.b);
        if kn.tag == core::Tag.constant {
            let k = kn.a & 7;
            if k >= 1 && k <= 7 { return n.a, k, true; }
        }
        return 0, 0, false;
    }
    if n.tag != core::Tag.call { return 0, 0, false; }
    let ci = m.call(node_id);
    if ci.arguments.len != 2 { return 0, 0, false; }
    let tgt = followAliasTarget(g, g.resolve(m, ci.target));
    if !g.hasUnit(tgt.unit) { return 0, 0, false; }
    let tm .= g.units[tgt.unit - 1];
    let tb .= tm.body(tgt.binding);
    if !tb || !tb.is_function { return 0, 0, false; }
    let tp = tm.bodyParameters(tb);
    if tp.len != 2 { return 0, 0, false; }
    let inner = unwrapSingleBody(tm, tb.root);
    if inner == 0 { return 0, 0, false; }
    let in_node = tm.node(inner);
    if in_node.tag != core::Tag.scalar || in_node.op != core::Op.i8x16_shr_u || in_node.c != 0 { return 0, 0, false; }
    let la = forwardedParameter(tm, tb, in_node.a);
    let lb = forwardedParameter(tm, tb, in_node.b);
    if la < 0 || lb < 0 || la == lb { return 0, 0, false; }
    let lanes_arg = ci.arguments[la];
    let shift_arg = ci.arguments[lb];
    let sn = m.node(shift_arg);
    if sn.tag == core::Tag.constant {
        let k = sn.a & 7;
        if k >= 1 && k <= 7 { return lanes_arg, k, true; }
    }
    return 0, 0, false;
}

fn tryPeekConstU8x16(g: Generator&, f: const Fn&, m: const Module&, node_id: u32) -> u64, u64, bool {
    let n = m.node(node_id);
    if n.tag == core::Tag.reference {
        let loc = localRef(m, node_id);
        if loc != 0 {
            let at, present = intmap::get(g.s.map_pool, f.bindings, loc);
            if present {
                let bval = g.s.vals[at];
                if bval.len == 2 && isShadowWord(g.s.words[bval.start]) {
                    let sh = g.s.v128_shadows[shadowIndex(g.s.words[bval.start])];
                    if sh.has_const { return sh.const_lo, sh.const_hi, true; }
                }
            }
        }
        return 0, 0, false;
    }
    if n.tag == core::Tag.call {
        let ci = m.call(node_id);
        if ci.arguments.len == 1 {
            let tgt = followAliasTarget(g, g.resolve(m, ci.target));
            if g.hasUnit(tgt.unit) {
                let tm .= g.units[tgt.unit - 1];
                let tb .= tm.body(tgt.binding);
                if tb && tb.is_function && tm.bodyParameters(tb).len == 1 {
                    let inner = unwrapSingleBody(tm, tb.root);
                    if inner != 0 {
                        let in_node = tm.node(inner);
                        if in_node.tag == core::Tag.scalar && in_node.op == core::Op.i8x16_splat && in_node.c == 0 &&
                            forwardedParameter(tm, tb, in_node.a) == 0 && m.node(ci.arguments[0]).tag == core::Tag.constant {
                            let c = (m.node(ci.arguments[0]).a & 0xff) as u64;
                            let rep = c * 0x0101010101010101;
                            return rep, rep, true;
                        }
                    }
                }
            }
        }
    }
    return 0, 0, false;
}

fn tryFoldU8ShrMask(g: Generator&, f: Fn&, target: BindingRef, arg0: u32, arg1: u32, id: u32) -> Val, bool, Error {
    let resolved = followAliasTarget(g, target);
    if !g.hasUnit(resolved.unit) { return neverVal(), false, Error.none; }
    let tm .= g.units[resolved.unit - 1];
    let tb .= tm.body(resolved.binding);
    if !tb || !tb.is_function || tm.bodyParameters(tb).len != 2 { return neverVal(), false, Error.none; }
    let inner = unwrapSingleBody(tm, tb.root);
    if inner == 0 { return neverVal(), false, Error.none; }
    let in_node = tm.node(inner);
    if in_node.tag != core::Tag.scalar || in_node.op != core::Op.bit_and || in_node.c != 0 { return neverVal(), false, Error.none; }
    let p0 = forwardedParameter(tm, tb, in_node.a);
    let p1 = forwardedParameter(tm, tb, in_node.b);
    if !((p0 == 0 && p1 == 1) || (p0 == 1 && p1 == 0)) { return neverVal(), false, Error.none; }
    let m .= g.units[f.unit - 1];
    var lanes_node: u32 = 0;
    var mask_node: u32 = 0;
    var k: u32 = 0;
    var shr_first = true;
    let l0, k0, ok0 = matchU8ShrCall(g, f, m, arg0);
    if ok0 {
        lanes_node = l0; mask_node = arg1; k = k0; shr_first = true;
    } else {
        let l1, k1, ok1 = matchU8ShrCall(g, f, m, arg1);
        if !ok1 { return neverVal(), false, Error.none; }
        lanes_node = l1; mask_node = arg0; k = k1; shr_first = false;
    }
    let mlo, mhi, ok_mask = tryPeekConstU8x16(g, f, m, mask_node);
    if !ok_mask { return neverVal(), false, Error.none; }
    let top_mask = ((0xff << (8 - k)) & 0xff) as u64;
    let forbidden = top_mask * 0x0101010101010101;
    if ((mlo | mhi) & forbidden) != 0 { return neverVal(), false, Error.none; }
    let out_ty, ok_out = lowerInEnv(g, m, m.typeOf(id), f.env);
    if !ok_out { return neverVal(), false, Error.none; }
    let on = g.types.node(out_ty);
    if on.tag != wasmty::Tag.tuple || on.b != 2 { return neverVal(), false, Error.none; }
    var lanes_val = neverVal();
    var mask_val = neverVal();
    if shr_first {
        let lv, lerr = expr(g, f, lanes_node);
        if lerr != Error.none { return lv, true, lerr; }
        let mv, merr = expr(g, f, mask_node);
        if merr != Error.none { return mv, true, merr; }
        lanes_val = lv; mask_val = mv;
    } else {
        let mv, merr = expr(g, f, mask_node);
        if merr != Error.none { return mv, true, merr; }
        let lv, lerr = expr(g, f, lanes_node);
        if lerr != Error.none { return lv, true, lerr; }
        lanes_val = lv; mask_val = mv;
    }
    let a = ensureV128(g, f, lanes_val);
    let b = ensureV128(g, f, mask_val);
    lget(g, a);
    i32Const(g, k);
    simdOp(g, SIMD_i16x8_shr_u);
    lget(g, b);
    simdOp(g, SIMD_v128_and);
    return popV128(g, f, out_ty), true, Error.none;
}

fn isColdBindingTarget(g: Generator&, target: BindingRef) -> bool {
    if !g.hasUnit(target.unit) { return false; }
    let tm .= g.units[target.unit - 1];
    if target.binding < tm.bindings.len && ast::isNoInlineHint(tm.binding(target.binding).capability_parameters.inline_hint) {
        return true;
    }
    let resolved = followAliasTarget(g, target);
    if g.hasUnit(resolved.unit) {
        let rm .= g.units[resolved.unit - 1];
        if resolved.binding < rm.bindings.len && ast::isNoInlineHint(rm.binding(resolved.binding).capability_parameters.inline_hint) {
            return true;
        }
    }
    return false;
}

recursive fn callInner(g: Generator&, f: Fn&, id: u32, elide_nan: bool = false, elide_narrow: bool = false) -> Val, Error {
    let tail_here = f.tail_call_node == id;
    f.tail_call_node = 0;
    let flat_sum_here = f.pending_flat_sum_node == id;
    f.pending_flat_sum_node = 0;
    let dest_here = f.pending_dest_node == id;
    f.pending_dest_node = 0;
    let m .= g.units[f.unit - 1];
    let info = m.call(id);
    let target = g.resolve(m, info.target);
    let arguments = info.arguments;
    let cold_target = isColdBindingTarget(g, target);
    if !cold_target && arguments.len == 1 && m.node(arguments[0]).tag == core::Tag.array && g.hasUnit(target.unit) {
        let resolved_s = followAliasTarget(g, target);
        if g.hasUnit(resolved_s.unit) {
            let tm .= g.units[resolved_s.unit - 1];
            let tbody .= tm.body(resolved_s.binding);
            if tbody && tbody.is_function {
                let tparams = tm.bodyParameters(tbody);
                if tparams.len == 1 {
                    let inner = unwrapSingleBody(tm, tbody.root);
                    if inner != 0 && tm.node(inner).tag == core::Tag.array_op {
                        let aop = tm.arrayOperation(inner);
                        let is_u8v = aop == collections::Op.simd_load_u8x16;
                        let is_u16v = aop == collections::Op.simd_load_u16x8;
                        if is_u8v || is_u16v {
                            let ich = tm.children(inner);
                            if ich.len == 2 && localRef(tm, ich[0]) == tparams[0].binding &&
                                tm.node(ich[1]).tag == core::Tag.constant && tm.node(ich[1]).a == 0 {
                                let elems = m.children(arguments[0]);
                                let want_len: i64 = if is_u8v { 16 } else { 8 };
                                if elems.len == want_len {
                                    var all_c = true;
                                    var words: u32[4] = [0, 0, 0, 0];
                                    for el, ei in elems {
                                        let en = m.node(el);
                                        if en.tag != core::Tag.constant { all_c = false; break; }
                                        if is_u8v {
                                            words[ei >> 2] |= (en.a & 0xff) << (((ei & 3) as u32) << 3);
                                        } else {
                                            words[ei >> 1] |= (en.a & 0xffff) << (((ei & 1) as u32) << 4);
                                        }
                                    }
                                    if all_c {
                                        let out_ty, ok_out = lowerInEnv(g, m, m.typeOf(id), f.env);
                                        if ok_out {
                                            let on = g.types.node(out_ty);
                                            if on.tag == wasmty::Tag.tuple && on.b == 2 &&
                                                g.types.words[on.a] == wasmty::u64_ &&
                                                g.types.words[on.a + 1] == wasmty::u64_ {
                                                for el in elems {
                                                    reloc::unpatchableOperand(m.unit, el);
                                                }
                                                v128ConstWords(g, words[0], words[1], words[2], words[3]);
                                                let out_val = popV128(g, f, out_ty);
                                                let sh_idx = shadowIndex(g.s.words[out_val.start]);
                                                g.s.v128_shadows[sh_idx].has_const = true;
                                                g.s.v128_shadows[sh_idx].const_lo = (words[0] as u64) | ((words[1] as u64) << 32);
                                                g.s.v128_shadows[sh_idx].const_hi = (words[2] as u64) | ((words[3] as u64) << 32);
                                                return out_val, Error.none;
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    if !cold_target && arguments.len == 2 {
        let fval, fused, ferr = tryFoldU8ShrMask(g, f, target, arguments[0], arguments[1], id);
        if fused { return fval, ferr; }
        let value, used, error = tryRodataReadForwarder(g, f, target, arguments[0], arguments[1], id);
        if used { return value, error; }
    }
    // Fast path: intercept 2-arg forwarding wrappers around `@array.generate`
    // (such as `std/array.generate`) when given a direct closure literal so we
    // never construct a closure or emit per-element `call_indirect`.
    var gen_wrap = false;
    var gen_arg0: u32 = 0;
    var gen_arg1: u32 = 0;
    var gen_out_ty: Ty = 0;
    var gen_resolved = BindingRef { 0, 0 };
    if !cold_target && arguments.len == 2 && m.node(arguments[1]).tag == core::Tag.closure && g.hasUnit(target.unit) {
        let resolved_g = followAliasTarget(g, target);
        if g.hasUnit(resolved_g.unit) {
            let tm .= g.units[resolved_g.unit - 1];
            let tbody .= tm.body(resolved_g.binding);
            if tbody && forwardsArrayOp(tm, tbody, collections::Op.generate) {
                let out_ty, ok_out = lowerInEnv(g, m, m.typeOf(id), f.env);
                if ok_out && tagOf(g, out_ty) == wasmty::Tag.array {
                    gen_wrap = true;
                    gen_arg0 = arguments[0];
                    gen_arg1 = arguments[1];
                    gen_out_ty = out_ty;
                    gen_resolved = resolved_g;
                }
            }
        }
    }
    if gen_wrap {
        let counted, cerr = expr(g, f, gen_arg0);
        if cerr != Error.none { return counted, cerr; }
        let count_loc, clerr = scalarLocal(g, f, counted, id);
        if clerr != Error.none { return neverVal(), clerr; }
        let inlined, did_inline, ierr = tryEmitGenerateInlineClosure(g, f, gen_arg0, count_loc, gen_arg1, gen_out_ty, id);
        if ierr != Error.none { return inlined, ierr; }
        if did_inline {
            g.recordInlined(gen_resolved.unit, gen_resolved.binding);
            return inlined, Error.none;
        }
        // Fallback: count already evaluated; build closure and run generate.
        let src_val, serr = expr(g, f, gen_arg1);
        if serr != Error.none { return src_val, serr; }
        g.recordInlined(gen_resolved.unit, gen_resolved.binding);
        return emitFillOrGenerate(g, f, false, count_loc, src_val, gen_out_ty, id);
    }
    if !cold_target && arguments.len == 2 {
        let uval, uhandled, uerr = tryLazyUnwrapOr(g, f, target, arguments[0], arguments[1], id, elide_nan);
        if uhandled { return uval, uerr; }
        let value, handled, err = tryExtendForwarder(g, f, target, arguments[0], arguments[1], id, neverVal());
        if handled { return value, err; }
    }
    var elide_args = false;
    var elide_vector_args = false;
    var elide_arg_mask: u32 = 0;
    if arguments.len >= 1 && arguments.len <= 16 && g.hasUnit(target.unit) {
        if g.s.float_bits_observable {
            var float_arg_mask: u32 = 0;
            for argument, at in arguments {
                if isFloatCoreExpr(g, f, m, argument) { float_arg_mask |= ((1 as u32) << (at as u32)); }
            }
            let always_m, ret_safe_m = calleeNanParamSummary(g, target, arguments.len, float_arg_mask, 0);
            elide_arg_mask = if elide_nan || f.defer_f32_nan { always_m | ret_safe_m } else { always_m };
        }
        if arguments.len <= 4 {
            let resolved_prim = followAliasTarget(g, target);
            if g.hasUnit(resolved_prim.unit) {
                let rtm .= g.units[resolved_prim.unit - 1];
                let body .= rtm.body(resolved_prim.binding);
                if body && body.is_function && rtm.bodyParameters(body).len == arguments.len {
                    let root = forwardingRoot(rtm, body.root);
                    let node = rtm.node(root);
                    elide_vector_args = node.tag == core::Tag.scalar && node.c == 0 &&
                        (isF32x4CoreExpr(rtm, node.a) || isF64x2CoreExpr(rtm, node.a)) &&
                        (isCanonicalF32Consumer(node.op) || canonicalV128Producer(node.op)) &&
                        simdForwardingOperands(rtm, body, node.a, node.b);
                    if !elide_vector_args && !body.exported {
                        var nb: i64 = 96;
                        if bodyOnlyCanonicalFloatOps(g, rtm, body.root, false, nb) {
                            elide_vector_args = true;
                            elide_args = true;
                        }
                    }
                }
                let palias, has_palias = primitiveAlias(rtm, resolved_prim.binding);
                if has_palias {
                    let pinfo = rtm.primitive(palias);
                    if pinfo.kind == core::PrimitiveKind.scalar && (pinfo.arity as i64) == arguments.len && isCanonicalF32Consumer(pinfo.op) && isFloatCoreExpr(g, f, m, arguments[0]) {
                        elide_args = true;
                    }
                }
            }
        }
    }
    if arguments.len == 1 && !tail_here && !flat_sum_here && !dest_here &&
        m.node(arguments[0]).tag == core::Tag.product {
        let factory, ty = splitTupleFactory(g, f, target, id, arguments[0]);
        if factory != 0 {
            let result, ok, err = inlineSmall(g, f, target, Vals {}, ty, g.types.node(ty).b, id,
                elide_nan, true, 0, false, factory, arguments[0]);
            if err != Error.none { return neverVal(), err; }
            if ok {
                g.recordInlined(target.unit, target.binding);
                refine(g, f, info.callee_type, ty);
                return result, Error.none;
            }
        }
    }
    let values = g.reserveVals(arguments.len);
    var pure_non_esc_call = false;
    if arguments.len > 0 && coreCallTypeIsPure(m, info.callee_type, arguments.len) {
        let call_res_ty, cr_ok = lowerInEnv(g, m, m.typeOf(id), f.env);
        if cr_ok && !typeMayHoldBoxPtr(g, f, call_res_ty, 0, false) {
            pure_non_esc_call = true;
        }
    }
    // Building a function value has no effects, so one whose type the other
    // arguments still determine is built after them.
    var deferred = false;
    for argument, at in arguments {
        if pureFunctionValue(g, f, argument) && !lowers(g, f, m.typeOf(argument)) {
            deferred = true;
            g.s.vals[values.start + at] = neverVal();
            continue;
        }
        if elide_args || (at < 16 && ((elide_arg_mask >> (at as u32)) & 1) != 0) ||
            (elide_vector_args && (isF32x4CoreExpr(m, argument) || isF64x2CoreExpr(m, argument))) {
            f.elide_f32_nan_node = argument;
        }
        if pure_non_esc_call && m.node(argument).tag == core::Tag.project &&
            laterArgsPureNoUpdate(m, arguments, at + 1) {
            f.non_escaping_project_node = argument;
        }
        let value, error = expr(g, f, argument);
        f.non_escaping_project_node = 0;
        f.elide_f32_nan_node = 0;
        if error != Error.none { return value, error; }
        g.s.vals[values.start + at] = value;
    }
    if deferred {
        for argument, index in arguments {
            if g.s.vals[values.start + index].ty != wasmty::never { continue; }
            // Still unknown: take the type the callee expects from the
            // arguments known so far, with holes for what they leave open.
            if !lowers(g, f, m.typeOf(argument)) {
                let expected, has_expected, error = expectedArgument(g, f, target, values, index);
                if error != Error.none { return neverVal(), error; }
                if has_expected { refine(g, f, m.typeOf(argument), expected); }
            }
            let value, error = expr(g, f, argument);
            if error != Error.none { return value, error; }
            g.s.vals[values.start + index] = value;
        }
    }
    // Intercept 1-argument std/ `@flat.encode` / `@flat.decode` / `@flat.schema_hash`
    // forwarding helpers at the call site so caller-side concrete Core types (including
    // `#[K; E]` length literals and nominal identities) are preserved through generics.
    if arguments.len == 1 && !deferred && g.hasUnit(target.unit) {
        let resolved_f = followAliasTarget(g, target);
        if g.hasUnit(resolved_f.unit) {
            let tm .= g.units[resolved_f.unit - 1];
            let tbody .= tm.body(resolved_f.binding);
            if tbody && tbody.is_function {
                let tparams = tm.bodyParameters(tbody);
                if tparams.len == 1 {
                    let inner = unwrapSingleBody(tm, tbody.root);
                    if inner != 0 && tm.node(inner).tag == core::Tag.flat_op {
                        let fn_node = tm.node(inner);
                        if localRef(tm, fn_node.a) == tparams[0].binding {
                            let arg_ct = m.typeOf(arguments[0]);
                            let res_ct = m.typeOf(id);
                            if fn_node.c == core::flat_op_encode && m.types.node(arg_ct).tag != types::Tag.variable {
                                let out_ty, ty_err = typeOf(g, f, id);
                                if ty_err != Error.none { return neverVal(), ty_err; }
                                g.recordInlined(resolved_f.unit, resolved_f.binding);
                                return emitFlatEncodeVal(g, f, g.s.vals[values.start], arg_ct, out_ty, id);
                            }
                            if fn_node.c == core::flat_op_decode && m.types.node(res_ct).tag == types::Tag.nominal {
                                let maybe_ty, ty_err = typeOf(g, f, id);
                                if ty_err != Error.none { return neverVal(), ty_err; }
                                g.recordInlined(resolved_f.unit, resolved_f.binding);
                                return emitFlatDecodeVal(g, f, g.s.vals[values.start], res_ct, maybe_ty, id);
                            }
                            if fn_node.c == core::flat_op_encode_wire && m.types.node(arg_ct).tag != types::Tag.variable {
                                let out_ty, ty_err = typeOf(g, f, id);
                                if ty_err != Error.none { return neverVal(), ty_err; }
                                g.recordInlined(resolved_f.unit, resolved_f.binding);
                                return emitFlatEncodeWireVal(g, f, g.s.vals[values.start], arg_ct, out_ty, id);
                            }
                            if fn_node.c == core::flat_op_decode_wire && m.types.node(res_ct).tag == types::Tag.nominal {
                                let maybe_ty, ty_err = typeOf(g, f, id);
                                if ty_err != Error.none { return neverVal(), ty_err; }
                                g.recordInlined(resolved_f.unit, resolved_f.binding);
                                return emitFlatDecodeWireVal(g, f, g.s.vals[values.start], res_ct, maybe_ty, id);
                            }
                            if fn_node.c == core::flat_op_encode_batch && m.types.node(arg_ct).tag != types::Tag.variable {
                                let out_ty, ty_err = typeOf(g, f, id);
                                if ty_err != Error.none { return neverVal(), ty_err; }
                                g.recordInlined(resolved_f.unit, resolved_f.binding);
                                return emitFlatEncodeBatchVal(g, f, g.s.vals[values.start], arg_ct, out_ty, id);
                            }
                            if fn_node.c == core::flat_op_decode_batch && m.types.node(res_ct).tag == types::Tag.nominal {
                                let maybe_ty, ty_err = typeOf(g, f, id);
                                if ty_err != Error.none { return neverVal(), ty_err; }
                                g.recordInlined(resolved_f.unit, resolved_f.binding);
                                return emitFlatDecodeBatchVal(g, f, g.s.vals[values.start], res_ct, maybe_ty, id);
                            }
                            if fn_node.c == core::flat_op_schema_hash && m.types.node(arg_ct).tag != types::Tag.variable {
                                let out_ty, ty_err = typeOf(g, f, id);
                                if ty_err != Error.none { return neverVal(), ty_err; }
                                let h, ok = squid_check_wire_schema::computeSchemaHash(g.units, f.unit, arg_ct);
                                if !ok {
                                    return neverVal(), g.failCode(m, id, squid_check_diagnostic_code::Code.kernel_type, "@flat.schema_hash requires a closed FlatNumeric, Unit, #[U32], or #[F32] type");
                                }
                                g.recordInlined(resolved_f.unit, resolved_f.binding);
                                let lo = constLocal(g, f, (h & 0xffffffff) as u32);
                                let hi = constLocal(g, f, (h >> 32) as u32);
                                let words = g.saveWords([lo, hi]);
                                return Val { out_ty, words.start, words.len }, Error.none;
                            }
                        }
                    }
                }
            }
        }
    }
    var callee, error = g.types.lower(m, info.callee_type, f.env);
    if error != Error.none {
        let derived, error = calleeOf(g, f, target, values, id);
        if error != Error.none { return neverVal(), error; }
        callee = derived;
    }
    refine(g, f, info.callee_type, callee);
    let rest, error = restType(g, f, callee, values.len, id);
    if error != Error.none { return neverVal(), error; }
    if tail_here { f.tail_call_node = id; }
    if flat_sum_here { f.pending_flat_sum_node = id; }
    if dest_here { f.pending_dest_node = id; }
    let is_upd_rhs = f.boxed_update_rhs_node == id;
    f.boxed_update_rhs_node = 0;
    let res_v, res_err = callTarget(g, f, target, values, callee, rest, id, elide_nan, elide_narrow);
    f.tail_call_node = 0;
    f.pending_flat_sum_node = 0;
    f.pending_dest_node = 0;
    if res_err == Error.none && res_v.ty != wasmty::never {
        let own_m = targetOwnMask(g, target);
        let is_pure = coreCallTypeIsPure(m, info.callee_type, arguments.len);
        let non_lending = targetNonLending(g, f, target, callee);
        markSafeBoxedCallArgs(g, f, m, arguments, own_m, is_pure, non_lending, res_v.ty, is_upd_rhs);
    }
    return res_v, res_err;
}
fn targetOwnMask(g: const Generator&, target: BindingRef) -> u32 {
    if !g.hasUnit(target.unit) { return 0; }
    let tm .= g.units[target.unit - 1];
    if (target.binding as i64) >= tm.bindings.len { return 0; }
    return tm.binding(target.binding).capability_parameters.own;
}
fn targetNonLending(g: Generator&, f: Fn&, target: BindingRef, callee: Ty) -> bool {
    if !g.hasUnit(target.unit) { return false; }
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body || !body.is_function || body.runtime || body.exported { return false; }
    return !bodyLendsBorrowed(g, f, tm, body, callee);
}
recursive fn typeHoldsClosure(g: Generator&, f: const Fn&, ty: Ty, depth: i64) -> bool {
    if ty == wasmty::never { return false; }
    if depth > 16 { return true; }
    let n = g.types.node(ty);
    match n.tag {
        unit, boolean, i8_, u8_, i16_, u16_, i32_, u32_, i64_, u64_, f32_, f64_, never, domain => { return false; },
        array, packed, seq, view, ref, link => { return typeHoldsClosure(g, f, n.a, depth + 1); },
        tuple => {
            for at in 0..(n.b as i64) {
                if typeHoldsClosure(g, f, g.types.words[n.a + at], depth + 1) { return true; }
            }
            return false;
        },
        record => {
            for idx in 0..(n.b as i64) {
                if typeHoldsClosure(g, f, g.types.recordField(ty, idx).ty, depth + 1) { return true; }
            }
            return false;
        },
        nominal => {
            let cases, cerr = g.types.variants(ty);
            if cerr != Error.none { return true; }
            for ci in 0..(cases.len as i64) {
                if typeHoldsClosure(g, f, g.types.variant_payloads[cases.payloads + ci], depth + 1) { return true; }
            }
            return false;
        },
        _ => { return true; },
    }
}
recursive fn typeMayHoldBoxPtr(g: Generator&, f: const Fn&, ty: Ty, depth: i64, allow_owned_box: bool = false) -> bool {
    if ty == wasmty::never { return false; }
    if depth > 16 { return true; }
    let cb, cberr = copiedBox(g, f, ty, 0);
    if cberr != Error.none { return true; }
    if cb {
        return !(allow_owned_box && directSubfieldsOwnSafe(g, f, ty, true, 0) && !typeHoldsClosure(g, f, ty, 0));
    }
    let n = g.types.node(ty);
    match n.tag {
        unit, boolean, i8_, u8_, i16_, u16_, i32_, u32_, i64_, u64_, f32_, f64_, never, domain => { return false; },
        array, packed, seq, view, ref, link => { return typeHoldsClosure(g, f, n.a, depth + 1); },
        tuple => {
            for at in 0..(n.b as i64) {
                if typeMayHoldBoxPtr(g, f, g.types.words[n.a + at], depth + 1, allow_owned_box) { return true; }
            }
            return false;
        },
        record => {
            for idx in 0..(n.b as i64) {
                if typeMayHoldBoxPtr(g, f, g.types.recordField(ty, idx).ty, depth + 1, allow_owned_box) { return true; }
            }
            return false;
        },
        nominal => {
            let is_rec, rerr = g.types.isRecursive(ty);
            if rerr != Error.none || is_rec { return true; }
            let cases, cerr = g.types.variants(ty);
            if cerr != Error.none { return true; }
            for ci in 0..(cases.len as i64) {
                if typeMayHoldBoxPtr(g, f, g.types.variant_payloads[cases.payloads + ci], depth + 1, allow_owned_box) { return true; }
            }
            return false;
        },
        _ => { return true; },
    }
}
fn markSafeBoxedCallArgs(g: Generator&, f: Fn&, m: const Module&, arg_nodes: const u32[:], own_mask: u32, is_pure: bool, non_lending: bool, result_ty: Ty, is_update_rhs: bool) {
    if arg_nodes.len == 0 { return; }
    var checked_ret = false;
    var ret_safe = false;
    var needs_check_path = false;
    for arg_node, at in arg_nodes {
        let ref_b = localRef(m, arg_node);
        if ref_b == 0 || !isUniqueBoxedAnyDepth(g, f, ref_b) { continue; }
        if at < 32 && ((own_mask >> (at as u32)) & 1) != 0 {
            intmap::put(g.s.map_pool, f.unique_boxed_safe_refs, arg_node, 2);
            continue;
        }
        if !is_pure { continue; }
        if !checked_ret {
            checked_ret = true;
            if !typeMayHoldBoxPtr(g, f, result_ty, 0, non_lending) || (is_update_rhs && !typeHoldsClosure(g, f, result_ty, 0)) {
                ret_safe = true;
            } else if non_lending && !typeHoldsClosure(g, f, result_ty, 0) {
                ret_safe = true;
                needs_check_path = true;
            }
        }
        if ret_safe {
            if needs_check_path {
                let bv, bok = bindGet(g, f, ref_b);
                if !bok || !directTypeMayHoldOwned(g, bv.ty, 0) {
                    markUniqueBoxedCheckPath(g, f, ref_b);
                }
            }
            intmap::put(g.s.map_pool, f.unique_boxed_safe_refs, arg_node, 1);
        }
    }
}
// Parameter `index` of `target` as fixed by the evaluated `values` (entries
// typed never are not yet evaluated), with holes.
fn expectedArgument(g: Generator&, f: Fn&, target: BindingRef, values: Vals, index: i64) -> Ty, bool, Error {
    let tm .= g.units[target.unit - 1];
    var env = Env {};
    var arrow = tm.binding(target.binding).ty;
    var has_parameter = false;
    var parameter: TId = 0;
    for at in 0..(values.len as i64) {
        let value = g.s.vals[values.start + at];
        var n = tm.types.node(arrow);
        while n.tag == types::Tag.forall || n.tag == types::Tag.usage {
            arrow = n.a;
            n = tm.types.node(arrow);
        }
        if n.tag != types::Tag.function { return 0, false, Error.none; }
        if at == index { has_parameter = true; parameter = n.a; }
        else if value.ty != wasmty::never { g.types.match_(tm, n.a, value.ty, env); }
        arrow = n.b;
    }
    let body .= tm.body(target.binding);
    if body {
        let solved = g.solveObligationsPublic(tm, body.scheme.obligations, env);
        if solved != Error.none { return 0, false, solved; }
    }
    if !has_parameter { return 0, false, Error.none; }
    let expected, error = g.types.lowerHoles(tm, parameter, env);
    if error != Error.none { return 0, false, error; }
    if tagOf(g, expected) != wasmty::Tag.never { return expected, true, Error.none; }
    // The parameter is a bare variable: its field constraints and the
    // argument's own nominal type give the argument's type arguments.
    if !body { return 0, false, Error.none; }
    return fromFieldConstraints(g, f, tm, body.scheme.obligations, parameter, env, index);
}
// The nominal type of argument `index` of the current call, with its type
// arguments taken from the callee's field constraints on it.
fn fromFieldConstraints(g: Generator&, f: Fn&, tm: const Module&, goals_span: types::List, formal: TId, env: Env, index: i64) -> Ty, bool, Error {
    let m .= g.units[f.unit - 1];
    let info = m.call(f.current_call);
    let argument_type = m.typeOf(info.arguments[index]);
    let shape = m.types.node(argument_type);
    if shape.tag != types::Tag.nominal { return 0, false, Error.none; }
    let identity = types::NominalIdentity { shape.a, shape.b };
    if !g.hasUnit(identity.unit) { return 0, false, Error.none; }
    let owner .= g.units[identity.unit - 1];
    let ordinal, error = g.types.nominalOrdinal(owner, identity);
    if error != Error.none { return 0, false, Error.none; }
    let constructors = owner.nominalConstructors(ordinal);
    if constructors.len != 1 { return 0, false, Error.none; }
    let constructor = owner.constructor(constructors[0]);
    let payload = owner.types.node(constructor.payload);
    if payload.tag != types::Tag.record { return 0, false, Error.none; }
    var params_env = Env {};
    for at in 0..(goals_span.len as i64) {
        let goal = tm.obligations[goals_span.start + at];
        if (goal.kind != types::ObligationKind.field && goal.kind != types::ObligationKind.writable_field) || goal.ty != formal || goal.result == 0 { continue; }
        let spelling = tm.fieldSpelling(goal.name);
        if !spelling.present { continue; }
        let wanted, error = g.types.lowerHoles(tm, goal.result, env);
        if error != Error.none { return 0, false, error; }
        for field_index in 0..(payload.b as i64) {
            let field = owner.types.recordField(payload, field_index);
            let name = owner.fieldSpelling(field.name);
            if !name.present { continue; }
            if name.value == spelling.value { g.types.match_(owner, field.ty, wanted, params_env); }
        }
    }
    // The payload's fields bind the constructor's scheme variables.
    let signature = owner.types.node(constructor.scheme.root);
    var result = constructor.scheme.root;
    if signature.tag == types::Tag.function { result = signature.b; }
    let lowered, error = g.types.lowerHoles(owner, result, params_env);
    if error != Error.none { return 0, false, error; }
    return lowered, true, Error.none;
}
// `acc := @list.append acc x` (a comprehension's accumulator) where the old
// `acc` has no other use: grow the same owner in place, so the loop carries
// an owner created before it instead of a fresh one.
recursive fn linearAppend(g: Generator&, f: Fn&, id: u32) -> Val, bool, Error {
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    if n.tag != core::Tag.array_op || m.arrayOperation(id) != collections::Op.append { return neverVal(), false, Error.none; }
    let children = m.children(id);
    if children.len != 2 || m.node(children[0]).tag != core::Tag.reference { return neverVal(), false, Error.none; }
    let ref = m.reference(children[0]);
    if ref.unit != 0 && ref.unit != m.unit { return neverVal(), false, Error.none; }
    let list, present = bindGet(g, f, ref.binding);
    if !present { return neverVal(), false, Error.none; }
    if tagOf(g, list.ty) != wasmty::Tag.array { return neverVal(), false, Error.none; }
    if uses(g, f, ref.binding) != 1 || !isUniqueOwned(g, f, ref.binding) || bindingCaptured(g, f, ref.binding) { return neverVal(), false, Error.none; }
    let value, error = expr(g, f, children[1]);
    if error != Error.none { return value, false, error; }
    let push_function = g.runtime_().push;
    let address = local32(g, f);
    lget(g, w(g, list, 0));
    lget(g, w(g, list, 1));
    let element, error = elementOf(g, f, list.ty, id);
    if error != Error.none { return neverVal(), false, error; }
    let step, error = stride(g, f, element, id);
    if error != Error.none { return neverVal(), false, error; }
    i32Const(g, step);
    callf(g, push_function);
    lset(g, address);
    let noted = noteStoreToSlot(g, f, w(g, list, 0), value);
    if noted != Error.none { return neverVal(), false, noted; }
    if mayFork(g, f) {
        recordBeforeWrite(g, f, w(g, list, 0), address, 0, step);
    }
    let written = writeElement(g, f, address, 0, value, id);
    if written != Error.none { return neverVal(), false, written; }
    invalidateCheckedOwner(g, f, list);
    return list, true, Error.none;
}
// The value a closure captures for `binding`. Deferred polymorphic local
// closures (`Tag.closure`) are NOT monomorphized at the enclosing closure's
// creation site: we pack only their own concrete captures and forward the
// polymorphic entry into the child lambda so every use inside the child (or a
// nested polymorphic closure inside it) instantiates at its exact concrete type.
recursive fn captureValue(g: Generator&, f: Fn&, binding: u32, id: u32) -> Val, Error {
    return captureValueInner(g, f, binding, id, 0);
}
recursive fn captureValueInner(g: Generator&, f: Fn&, binding: u32, id: u32, depth: i64) -> Val, Error {
    if depth >= 32 { return neverVal(), g.fail(g.units[f.unit - 1], id, "polymorphic capture nesting limit"); }
    let m .= g.units[f.unit - 1];
    let bound, present = bindGet(g, f, binding);
    if present { return bound, Error.none; }
    let initializer, generalized = g.s.polymorphic.get(polyKey(f, binding));
    if !generalized { return neverVal(), g.fail(m, id, "closure capture without a value"); }
    if m.node(initializer).tag == core::Tag.closure {
        return packPolyCaptures(g, f, initializer, id, depth + 1);
    }
    var chosen: Ty = 0;
    var has_chosen = false;
    var saw_open = false;
    if m.node(id).tag == core::Tag.closure {
        let scan_err = usesTypeIn(g, f, m.closure(id).body, binding, initializer, chosen, has_chosen, saw_open, 0);
        if scan_err != Error.none { return neverVal(), scan_err; }
    }
    if !has_chosen && !saw_open {
        let fallback_ty, found, fb_err = usesType(g, f, binding, initializer, 0);
        if fb_err != Error.none { return neverVal(), fb_err; }
        if found { chosen = fallback_ty; has_chosen = true; }
    }
    var env = f.env;
    if has_chosen { g.types.match_(m, m.typeOf(initializer), chosen, env); }
    let previous = f.env;
    f.env = env;
    let value, error = expr(g, f, initializer);
    f.env = previous;
    return value, error;
}
recursive fn packPolyCaptures(g: Generator&, f: Fn&, initializer: u32, id: u32, depth: i64) -> Val, Error {
    if depth >= 32 { return neverVal(), g.fail(g.units[f.unit - 1], id, "polymorphic capture nesting limit"); }
    let m .= g.units[f.unit - 1];
    let inner_caps = m.closureCaptures(initializer);
    if inner_caps.len == 0 { return unitVal(), Error.none; }
    if inner_caps.len == 1 { return captureValueInner(g, f, inner_caps[0], initializer, depth + 1); }
    let values = g.reserveVals(inner_caps.len);
    for cap, at in inner_caps {
        let v, err = captureValueInner(g, f, cap, initializer, depth + 1);
        if err != Error.none { return neverVal(), err; }
        g.s.vals[values.start + at] = v;
    }
    var items: Ty[>..] = [];
    for at in 0..(values.len as i64) { items.push(g.s.vals[values.start + at].ty); }
    let tup_ty, terr = g.types.tuple(items[..]);
    if terr != Error.none { return neverVal(), terr; }
    let boxed, berr = isBoxed(g, f, tup_ty, id);
    if berr != Error.none { return neverVal(), berr; }
    if boxed {
        let memory_block, merr = newBlock(g, f, tup_ty, id);
        if merr != Error.none { return neverVal(), merr; }
        for index in 0..(values.len as i64) {
            let offset, oerr = itemOffset(g, f, tup_ty, index, id);
            if oerr != Error.none { return neverVal(), oerr; }
            let werr = writeFlat(g, f, memory_block, offset, g.s.vals[values.start + index], id);
            if werr != Error.none { return neverVal(), werr; }
        }
        return valOf1(g, tup_ty, memory_block), Error.none;
    }
    let s .= g.s;
    let mark = s.scratch.len;
    for index in 0..(values.len as i64) {
        let value = g.s.vals[values.start + index];
        for at in 0..(value.len as i64) { s.scratch.push(g.s.words[value.start + at]); }
    }
    let start = g.s.words.len as u32;
    let words_count = (s.scratch.len - mark) as u32;
    for at in mark..s.scratch.len { let word = s.scratch[at]; g.s.words.push(word); }
    s.scratch.resize(mark);
    return Val { tup_ty, start, words_count }, Error.none;
}
fn polyCaptureKey(instance_id: u32, binding: u32) -> u64 {
    return emit::key64(0x80000000 | instance_id, binding);
}
recursive fn recordPolyCapture(g: Generator&, f: const Fn&, target_instance: u32, binding: u32, init_node: u32, depth: i64) {
    if depth >= 32 { return; }
    let m .= g.units[f.unit - 1];
    if g.s.parallel_readonly {
        // Only the coordinator can assign the final instance ID.
        emit::par_parent_poly.push(emit::ParPolyEntry { binding: binding, init_node: init_node });
    } else {
        g.s.polymorphic.put(polyCaptureKey(target_instance, binding), init_node);
        emit::recordParentPoly(target_instance, binding, init_node);
    }
    if m.node(init_node).tag != core::Tag.closure { return; }
    for c in m.closureCaptures(init_node) {
        let _, bound_here = bindGet(g, f, c);
        if bound_here { continue; }
        let c_init, c_poly = g.s.polymorphic.get(polyKey(f, c));
        if c_poly && m.node(c_init).tag == core::Tag.closure {
            recordPolyCapture(g, f, target_instance, c, c_init, depth + 1);
        }
    }
}
recursive fn restorePolyCapture(g: Generator&, f: Fn&, instance_id: u32, binding: u32, init_node: u32, cap_val: Val, depth: i64) -> Error {
    if depth >= 32 { return Error.none; }
    let m .= g.units[f.unit - 1];
    g.s.polymorphic.put(polyKey(f, binding), init_node);
    if m.node(init_node).tag != core::Tag.closure { return Error.none; }
    let inner_caps = m.closureCaptures(init_node);
    if inner_caps.len == 0 { return Error.none; }
    if inner_caps.len == 1 {
        let c = inner_caps[0];
        let c_init, c_poly = g.s.polymorphic.get(polyCaptureKey(instance_id, c));
        if c_poly {
            return restorePolyCapture(g, f, instance_id, c, c_init, cap_val, depth + 1);
        }
        bindPut(g, f, c, cap_val);
        if tagOf(g, cap_val.ty) == wasmty::Tag.cell {
            intmap::put(g.s.map_pool, f.with_cells, c, g.types.node(cap_val.ty).a);
        }
        return Error.none;
    }
    for c, idx in inner_caps {
        let item, err = tupleItem(g, f, cap_val, idx, init_node);
        if err != Error.none { return err; }
        let c_init, c_poly = g.s.polymorphic.get(polyCaptureKey(instance_id, c));
        if c_poly {
            let rerr = restorePolyCapture(g, f, instance_id, c, c_init, item, depth + 1);
            if rerr != Error.none { return rerr; }
        } else {
            bindPut(g, f, c, item);
            if tagOf(g, item.ty) == wasmty::Tag.cell {
                intmap::put(g.s.map_pool, f.with_cells, c, g.types.node(item.ty).a);
            }
        }
    }
    return Error.none;
}
recursive fn usesTypeIn(g: Generator&, f: Fn&, id: u32, binding: u32, site: u32, chosen: Ty&, has_chosen: bool&, saw_open: bool&, depth: u32) -> Error {
    if id == 0 || depth >= 128 { return Error.none; }
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    match n.tag {
        reference => {
            let target = m.references[n.a];
            if (target.unit == 0 || target.unit == m.unit) && target.binding == binding {
                var ty, error = g.types.lower(m, m.typeOf(id), f.env);
                if error != Error.none {
                    let aliased, found, aerr = aliasType(g, f, id, site, 0);
                    if aerr != Error.none { return aerr; }
                    if !found { saw_open = true; return Error.none; }
                    ty = aliased;
                }
                if has_chosen {
                    if chosen != ty { return g.fail(m, site, "a local value is used at different types; give it an annotation"); }
                } else { has_chosen = true; chosen = ty; }
            }
            return Error.none;
        },
        comptime_if, if_value, if_stmt, state_provider => {
            let e1 = usesTypeIn(g, f, n.a, binding, site, chosen, has_chosen, saw_open, depth + 1);
            if e1 != Error.none { return e1; }
            let e2 = usesTypeIn(g, f, n.b, binding, site, chosen, has_chosen, saw_open, depth + 1);
            if e2 != Error.none { return e2; }
            return usesTypeIn(g, f, n.c, binding, site, chosen, has_chosen, saw_open, depth + 1);
        },
        suite, use_batch, block_, product, record, array, array_op, storage => {
            for child in m.children(id) {
                let err = usesTypeIn(g, f, child, binding, site, chosen, has_chosen, saw_open, depth + 1);
                if err != Error.none { return err; }
            }
            return Error.none;
        },
        call, contract_method, break_ => {
            for child in m.extra[n.b..n.b + n.c] {
                let err = usesTypeIn(g, f, child, binding, site, chosen, has_chosen, saw_open, depth + 1);
                if err != Error.none { return err; }
            }
            return Error.none;
        },
        with_handle => {
            for child in m.extra[n.b..n.b + n.c] {
                let err = usesTypeIn(g, f, child, binding, site, chosen, has_chosen, saw_open, depth + 1);
                if err != Error.none { return err; }
            }
            return usesTypeIn(g, f, n.a, binding, site, chosen, has_chosen, saw_open, depth + 1);
        },
        bind, construct, comptime_for => {
            return usesTypeIn(g, f, n.b, binding, site, chosen, has_chosen, saw_open, depth + 1);
        },
        return_, project, result_associated, fork_ => {
            return usesTypeIn(g, f, n.a, binding, site, chosen, has_chosen, saw_open, depth + 1);
        },
        scalar, logical, apply, associated, type_same, effect_provider, handle, staging => {
            let e1 = usesTypeIn(g, f, n.a, binding, site, chosen, has_chosen, saw_open, depth + 1);
            if e1 != Error.none { return e1; }
            return usesTypeIn(g, f, n.b, binding, site, chosen, has_chosen, saw_open, depth + 1);
        },
        pattern_bind => {
            let e1 = usesTypeIn(g, f, n.b, binding, site, chosen, has_chosen, saw_open, depth + 1);
            if e1 != Error.none { return e1; }
            return usesTypeIn(g, f, n.c, binding, site, chosen, has_chosen, saw_open, depth + 1);
        },
        update => {
            let u = m.updateInfo(id);
            let e1 = usesTypeIn(g, f, u.root, binding, site, chosen, has_chosen, saw_open, depth + 1);
            if e1 != Error.none { return e1; }
            for step in m.updateSelectors(id) {
                let es = usesTypeIn(g, f, step.index, binding, site, chosen, has_chosen, saw_open, depth + 1);
                if es != Error.none { return es; }
            }
            return usesTypeIn(g, f, u.value, binding, site, chosen, has_chosen, saw_open, depth + 1);
        },
        loop_ => {
            let info = m.loopInfo(id);
            let e1 = usesTypeIn(g, f, info.first, binding, site, chosen, has_chosen, saw_open, depth + 1);
            if e1 != Error.none { return e1; }
            let e2 = usesTypeIn(g, f, info.end, binding, site, chosen, has_chosen, saw_open, depth + 1);
            if e2 != Error.none { return e2; }
            return usesTypeIn(g, f, info.body, binding, site, chosen, has_chosen, saw_open, depth + 1);
        },
        match_ => {
            for inp in m.matchInputs(id) {
                let ei = usesTypeIn(g, f, inp, binding, site, chosen, has_chosen, saw_open, depth + 1);
                if ei != Error.none { return ei; }
            }
            for arm in m.matchArms(id) {
                let eg = usesTypeIn(g, f, arm.guard_, binding, site, chosen, has_chosen, saw_open, depth + 1);
                if eg != Error.none { return eg; }
                let eb = usesTypeIn(g, f, arm.body, binding, site, chosen, has_chosen, saw_open, depth + 1);
                if eb != Error.none { return eb; }
            }
            return Error.none;
        },
        closure => {
            return usesTypeIn(g, f, m.closure(id).body, binding, site, chosen, has_chosen, saw_open, depth + 1);
        },
        comptime_meta => {
            if n.c == 0 { return usesTypeIn(g, f, n.a, binding, site, chosen, has_chosen, saw_open, depth + 1); }
            if n.c == 8 || n.c == 9 { return usesTypeIn(g, f, n.b, binding, site, chosen, has_chosen, saw_open, depth + 1); }
            return Error.none;
        },
        spark => {
            let info = m.sparkInfo(id);
            let e1 = usesTypeIn(g, f, info.source, binding, site, chosen, has_chosen, saw_open, depth + 1);
            if e1 != Error.none { return e1; }
            let e2 = usesTypeIn(g, f, info.end, binding, site, chosen, has_chosen, saw_open, depth + 1);
            if e2 != Error.none { return e2; }
            let edims = m.sparkExtraDimCount(id);
            for dim in 0..edims {
                let es = usesTypeIn(g, f, m.sparkExtraDimStart(id, dim), binding, site, chosen, has_chosen, saw_open, depth + 1);
                if es != Error.none { return es; }
                let ee = usesTypeIn(g, f, m.sparkExtraDimEnd(id, dim), binding, site, chosen, has_chosen, saw_open, depth + 1);
                if ee != Error.none { return ee; }
            }
            let e3 = usesTypeIn(g, f, info.init, binding, site, chosen, has_chosen, saw_open, depth + 1);
            if e3 != Error.none { return e3; }
            let e4 = usesTypeIn(g, f, info.combine, binding, site, chosen, has_chosen, saw_open, depth + 1);
            if e4 != Error.none { return e4; }
            return usesTypeIn(g, f, info.body, binding, site, chosen, has_chosen, saw_open, depth + 1);
        },
        flat_op => {
            if core::flatOpHasOperand(n.c) {
                return usesTypeIn(g, f, n.a, binding, site, chosen, has_chosen, saw_open, depth + 1);
            }
            return Error.none;
        },
        _ => { return Error.none; },
    }
}
// Binds the scheme variables of generalized local `binding` to the one
// concrete type its references in this unit give it. References at different
// types cannot share one computed value.
fn typeByUses(g: Generator&, f: Fn&, binding: u32, id: u32) -> Error {
    let ty, found, error = usesType(g, f, binding, id, 0);
    if error != Error.none { return error; }
    if found { refine(g, f, g.units[f.unit - 1].binding(binding).ty, ty); }
    return Error.none;
}
// The one concrete type the references to local `binding` agree on. A
// reference that is the whole value of another generalized local
// (`let c = b`) takes the type of that alias's uses.
fn ensureLocalRefs(g: Generator&, m: const Module&) -> u32 {
    let uid = (m.unit - 1) as i64;
    while g.s.local_refs_base.len < g.units.len { g.s.local_refs_base.push(0xffffffff); }
    var base = g.s.local_refs_base[uid];
    if base == 0xffffffff {
        base = g.s.local_refs_head.len as u32;
        g.s.local_refs_base[uid] = base;
        emit::growZerosU32(g.s.local_refs_head, m.bindings.len);
        var idx = m.nodes.len;
        while idx > 0 {
            idx -= 1;
            let node = m.nodes[idx];
            if node.tag != core::Tag.reference { continue; }
            let target = m.references[node.a];
            if target.unit != 0 && target.unit != m.unit { continue; }
            let slot = (base as i64) + (target.binding as i64);
            let prev = g.s.local_refs_head[slot];
            let entry = (g.s.local_refs_node.len as u32) + 1;
            g.s.local_refs_node.push(idx as u32);
            g.s.local_refs_next.push(prev);
            g.s.local_refs_head[slot] = entry;
        }
    }
    return base;
}
fn recordNodeParent(g: Generator&, base: i64, limit: i64, child: u32, parent: u32) {
    if child != 0 && (child as i64) < limit {
        g.s.node_parent_vals[base + (child as i64)] = parent;
    }
}
fn ensureNodeParents(g: Generator&, m: const Module&) -> u32 {
    let uid = (m.unit - 1) as i64;
    while g.s.node_parent_base.len < g.units.len { g.s.node_parent_base.push(0xffffffff); }
    var base = g.s.node_parent_base[uid];
    if base == 0xffffffff {
        base = g.s.node_parent_vals.len as u32;
        g.s.node_parent_base[uid] = base;
        let limit = m.nodes.len;
        emit::growZerosU32(g.s.node_parent_vals, limit);
        let b = base as i64;
        for i in 0..limit {
            let pid = i as u32;
            let n = m.nodes[i];
            match n.tag {
                suite, use_batch, block_, product, record, array, array_op, storage, with_handle, handle => {
                    for c in m.children(pid) { recordNodeParent(g, b, limit, c, pid); }
                },
                break_ => {
                    for c in m.breakValues(pid) { recordNodeParent(g, b, limit, c, pid); }
                },
                loop_ => {
                    let linfo = m.loopInfo(pid);
                    recordNodeParent(g, b, limit, linfo.first, pid);
                    recordNodeParent(g, b, limit, linfo.end, pid);
                    recordNodeParent(g, b, limit, linfo.body, pid);
                },
                spark => {
                    let sinfo = m.sparkInfo(pid);
                    recordNodeParent(g, b, limit, sinfo.source, pid);
                    recordNodeParent(g, b, limit, sinfo.end, pid);
                    recordNodeParent(g, b, limit, sinfo.body, pid);
                    recordNodeParent(g, b, limit, sinfo.init, pid);
                    recordNodeParent(g, b, limit, sinfo.combine, pid);
                },
                bind, construct => { recordNodeParent(g, b, limit, n.b, pid); },
                return_, project, result_associated, panic, trace => { recordNodeParent(g, b, limit, n.a, pid); },
                flat_op => { if core::flatOpHasOperand(n.c) { recordNodeParent(g, b, limit, n.a, pid); } },
                scalar, logical, associated, apply => {
                    recordNodeParent(g, b, limit, n.a, pid);
                    recordNodeParent(g, b, limit, n.b, pid);
                },
                pattern_bind => {
                    recordNodeParent(g, b, limit, n.b, pid);
                    recordNodeParent(g, b, limit, n.c, pid);
                },
                if_stmt, if_value => {
                    recordNodeParent(g, b, limit, n.a, pid);
                    recordNodeParent(g, b, limit, n.b, pid);
                    recordNodeParent(g, b, limit, n.c, pid);
                },
                match_ => {
                    for inp in m.matchInputs(pid) { recordNodeParent(g, b, limit, inp, pid); }
                    for arm in m.matchArms(pid) {
                        recordNodeParent(g, b, limit, arm.guard_, pid);
                        recordNodeParent(g, b, limit, arm.body, pid);
                    }
                },
                call => {
                    for arg in m.call(pid).arguments { recordNodeParent(g, b, limit, arg, pid); }
                },
                update => {
                    let u = m.updateInfo(pid);
                    recordNodeParent(g, b, limit, u.root, pid);
                    recordNodeParent(g, b, limit, u.value, pid);
                    for sel in m.updateSelectors(pid) {
                        if sel.kind == core::UpdateKind.index { recordNodeParent(g, b, limit, sel.index, pid); }
                    }
                },
                _ => {},
            }
        }
    }
    return base;
}
fn nodeIsInside(g: Generator&, m: const Module&, node: u32, ancestor: u32) -> bool {
    if node == 0 || ancestor == 0 { return false; }
    let base = ensureNodeParents(g, m) as i64;
    let limit = m.nodes.len;
    var cur = node;
    var steps: i64 = 0;
    while cur != 0 && (cur as i64) < limit && steps < 128 {
        if cur == ancestor { return true; }
        cur = g.s.node_parent_vals[base + (cur as i64)];
        steps += 1;
    }
    return false;
}
// Whether every path through `id` exits the enclosing function (via non-local
// `return_` or `panic`) without falling through past `ctrl_id`.
recursive fn stmtAlwaysExitsFn(g: Generator&, m: const Module&, id: u32, ctrl_id: u32, depth: i64) -> bool {
    if id == 0 || depth > 32 { return false; }
    let n = m.node(id);
    match n.tag {
        panic => { return true; },
        return_ => {
            if n.c != 0 { return false; }
            if n.b == 0 { return true; }
            return n.b != ctrl_id && !nodeIsInside(g, m, n.b, ctrl_id);
        },
        suite => {
            for c in m.children(id) {
                if stmtAlwaysExitsFn(g, m, c, ctrl_id, depth + 1) { return true; }
            }
            return false;
        },
        block_ => {
            if n.c != 0 { return false; }
            for c in m.children(id) {
                if stmtAlwaysExitsFn(g, m, c, ctrl_id, depth + 1) { return true; }
            }
            return false;
        },
        if_stmt, if_value => {
            return n.c != 0 &&
                stmtAlwaysExitsFn(g, m, n.b, ctrl_id, depth + 1) &&
                stmtAlwaysExitsFn(g, m, n.c, ctrl_id, depth + 1);
        },
        match_ => {
            let arms = m.matchArms(id);
            if arms.len == 0 { return false; }
            for arm in arms {
                if !stmtAlwaysExitsFn(g, m, arm.body, ctrl_id, depth + 1) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}
fn isDeadOrExclRef(g: Generator&, f: const Fn&, m: const Module&, rnode: u32) -> bool {
    if rnode == 0 { return false; }
    let has_dead = f.dead_subtrees_len > f.dead_subtrees_base;
    let has_excl = f.excl_arm_len > f.excl_arm_base;
    let has_exit = f.exiting_arm_len > f.exiting_arm_base;
    if !has_dead && !has_excl && !has_exit { return false; }
    let base = ensureNodeParents(g, m) as i64;
    let limit = m.nodes.len;
    var cur = rnode;
    var steps: i64 = 0;
    while cur != 0 && (cur as i64) < limit && steps < 128 {
        if has_dead {
            for di in f.dead_subtrees_base..f.dead_subtrees_len {
                if f.dead_subtrees_depth[di] == f.loop_depth && f.dead_subtrees[di] == cur {
                    return true;
                }
            }
        }
        let parent = g.s.node_parent_vals[base + (cur as i64)];
        if parent == 0 { break; }
        if has_excl {
            for fi in f.excl_arm_base..f.excl_arm_len {
                if f.excl_arm_depth[fi] != f.loop_depth || f.excl_arm_ctrl[fi] != parent { continue; }
                if cur == f.excl_arm_active[fi] { break; }
                let pn = m.node(parent);
                if pn.tag == core::Tag.if_stmt || pn.tag == core::Tag.if_value {
                    if cur == pn.b || cur == pn.c { return true; }
                } else if pn.tag == core::Tag.match_ {
                    let active_idx = f.excl_arm_idx[fi];
                    for arm, ai in m.matchArms(parent) {
                        if cur == arm.body && (ai as u32) != active_idx { return true; }
                        if cur == arm.guard_ && (ai as u32) > active_idx { return true; }
                    }
                }
                break;
            }
        }
        cur = parent;
        steps += 1;
    }
    if has_exit {
        for ei in f.exiting_arm_base..f.exiting_arm_len {
            if f.exiting_arm_depth[ei] != f.loop_depth { continue; }
            let exit_ctrl = f.exiting_arm_ctrl[ei];
            if nodeIsInside(g, m, rnode, exit_ctrl) { continue; }
            var anc_p: u32[32] = [0; 32];
            var anc_c: u32[32] = [0; 32];
            var anc_len: i64 = 0;
            var ec = exit_ctrl;
            while ec != 0 && (ec as i64) < limit && anc_len < 32 {
                let ep = g.s.node_parent_vals[base + (ec as i64)];
                if ep == 0 { break; }
                let ept = m.node(ep).tag;
                if ept == core::Tag.closure || ept == core::Tag.loop_ || ept == core::Tag.spark { break; }
                anc_p[anc_len] = ep;
                anc_c[anc_len] = ec;
                anc_len += 1;
                ec = ep;
            }
            var rc = rnode;
            var rsteps: i64 = 0;
            while rc != 0 && (rc as i64) < limit && rsteps < 128 {
                let rp = g.s.node_parent_vals[base + (rc as i64)];
                if rp == 0 { break; }
                let rpt = m.node(rp).tag;
                if rpt == core::Tag.suite || rpt == core::Tag.block_ || rpt == core::Tag.use_batch {
                    for ak in 0..anc_len {
                        if anc_p[ak] == rp {
                            var idx_e: i64 = -1;
                            var idx_r: i64 = -1;
                            for ch, ci in m.children(rp) {
                                if ch == anc_c[ak] { idx_e = ci; }
                                if ch == rc { idx_r = ci; }
                            }
                            if idx_e >= 0 && idx_r > idx_e { return true; }
                        }
                    }
                }
                if rpt == core::Tag.closure || rpt == core::Tag.loop_ || rpt == core::Tag.spark { break; }
                rc = rp;
                rsteps += 1;
            }
        }
    }
    return false;
}
recursive fn armHasOtherNonRefUse(m: const Module&, id: u32, binding: u32, f: const Fn&, budget: i64&) -> bool {
    if id == 0 { return false; }
    if budget <= 0 { return true; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        suite, use_batch, block_, product, record, array, array_op, storage, with_handle, handle => {
            for c in m.children(id) {
                if armHasOtherNonRefUse(m, c, binding, f, budget) { return true; }
            }
            return false;
        },
        loop_ => {
            for carry in m.loopCarries(id) {
                if carry.incoming == binding || carry.backedge == binding { return true; }
            }
            let li = m.loopInfo(id);
            return armHasOtherNonRefUse(m, li.first, binding, f, budget) ||
                armHasOtherNonRefUse(m, li.end, binding, f, budget) ||
                armHasOtherNonRefUse(m, li.body, binding, f, budget);
        },
        spark => { return true; },
        if_stmt, if_value => {
            var is_active = false;
            for fi in f.excl_arm_base..f.excl_arm_len {
                if f.excl_arm_ctrl[fi] == id { is_active = true; break; }
            }
            if !is_active {
                for mg in m.branchMerges(id) {
                    if mg.then_binding == binding || mg.else_binding == binding { return true; }
                }
            }
            return armHasOtherNonRefUse(m, n.a, binding, f, budget) ||
                armHasOtherNonRefUse(m, n.b, binding, f, budget) ||
                armHasOtherNonRefUse(m, n.c, binding, f, budget);
        },
        match_ => {
            var is_active = false;
            for fi in f.excl_arm_base..f.excl_arm_len {
                if f.excl_arm_ctrl[fi] == id { is_active = true; break; }
            }
            if !is_active {
                for mg in m.branchMerges(id) {
                    if mg.then_binding == binding || mg.else_binding == binding { return true; }
                }
            }
            for inp in m.matchInputs(id) {
                if armHasOtherNonRefUse(m, inp, binding, f, budget) { return true; }
            }
            for arm in m.matchArms(id) {
                if armHasOtherNonRefUse(m, arm.guard_, binding, f, budget) ||
                    armHasOtherNonRefUse(m, arm.body, binding, f, budget) { return true; }
            }
            return false;
        },
        bind, construct => { return armHasOtherNonRefUse(m, n.b, binding, f, budget); },
        return_, project, result_associated, panic, trace => { return armHasOtherNonRefUse(m, n.a, binding, f, budget); },
        scalar, logical, associated, apply => {
            return armHasOtherNonRefUse(m, n.a, binding, f, budget) || armHasOtherNonRefUse(m, n.b, binding, f, budget);
        },
        pattern_bind => {
            return armHasOtherNonRefUse(m, n.b, binding, f, budget) || armHasOtherNonRefUse(m, n.c, binding, f, budget);
        },
        call => {
            for arg in m.call(id).arguments {
                if armHasOtherNonRefUse(m, arg, binding, f, budget) { return true; }
            }
            return false;
        },
        update => {
            let u = m.updateInfo(id);
            if armHasOtherNonRefUse(m, u.root, binding, f, budget) || armHasOtherNonRefUse(m, u.value, binding, f, budget) { return true; }
            for sel in m.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index && armHasOtherNonRefUse(m, sel.index, binding, f, budget) { return true; }
            }
            return false;
        },
        break_ => {
            for c in m.breakValues(id) {
                if armHasOtherNonRefUse(m, c, binding, f, budget) { return true; }
            }
            return false;
        },
        _ => { return false; },
    }
}
fn exitingArmHasNoOtherNonRefUse(g: Generator&, f: const Fn&, m: const Module&, binding: u32) -> bool {
    if f.exiting_arm_len <= f.exiting_arm_base { return false; }
    let top = f.exiting_arm_len - 1;
    if f.exiting_arm_depth[top] != f.loop_depth { return false; }
    var budget: i64 = 128;
    return !armHasOtherNonRefUse(m, f.exiting_arm_body[top], binding, f, budget);
}
recursive fn exprHasNoEffectsOrClosures(m: const Module&, id: u32, budget: i64&) -> bool {
    if id == 0 { return true; }
    if budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        constant, reference, constructor_function, primitive_function => { return true; },
        project, return_, trace => { return exprHasNoEffectsOrClosures(m, n.a, budget); },
        bind, construct => { return n.c < 2 && exprHasNoEffectsOrClosures(m, n.b, budget); },
        scalar, logical, associated => {
            return exprHasNoEffectsOrClosures(m, n.a, budget) && exprHasNoEffectsOrClosures(m, n.b, budget);
        },
        suite, block_, product, record, array, array_op => {
            for c in m.children(id) {
                if !exprHasNoEffectsOrClosures(m, c, budget) { return false; }
            }
            return true;
        },
        if_stmt, if_value => {
            return exprHasNoEffectsOrClosures(m, n.a, budget) &&
                exprHasNoEffectsOrClosures(m, n.b, budget) &&
                exprHasNoEffectsOrClosures(m, n.c, budget);
        },
        call => {
            let ci = m.call(id);
            if !coreCallTypeIsPure(m, ci.callee_type, ci.arguments.len) { return false; }
            for arg in ci.arguments {
                if !exprHasNoEffectsOrClosures(m, arg, budget) { return false; }
            }
            return true;
        },
        update => {
            let u = m.updateInfo(id);
            if !exprHasNoEffectsOrClosures(m, u.root, budget) || !exprHasNoEffectsOrClosures(m, u.value, budget) { return false; }
            for sel in m.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index && !exprHasNoEffectsOrClosures(m, sel.index, budget) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}
// Whether `let binding = proj_id` extracts a pure-data `copiedBox` from a
// borrowed (non-`own`) parameter of the current function and never lets its
// pointer escape (only scalar/non-box projections or pure non-box calls).
fn localBoxBindingNeverEscapes(g: Generator&, f: Fn&, m: const Module&, binding: u32, proj_id: u32) -> bool {
    if binding == 0 || proj_id == 0 || bindingCaptured(g, f, binding) { return false; }
    var root = proj_id;
    while m.node(root).tag == core::Tag.project { root = m.node(root).a; }
    let root_b = localRef(m, root);
    if root_b == 0 || isUniqueBoxedAnyDepth(g, f, root_b) { return false; }
    if m.binding(root_b).kind != iface::Kind.parameter { return false; }
    let _, is_cell = withCellType(g, f, root_b);
    if is_cell { return false; }
    let ucnt = uses(g, f, binding);
    if ucnt == 0 || ucnt > 512 { return false; }
    let lbase = ensureLocalRefs(g, m);
    let pbase = ensureNodeParents(g, m) as i64;
    let limit = m.nodes.len;
    var ref_count: u32 = 0;
    var cur = g.s.local_refs_head[(lbase as i64) + (binding as i64)];
    while cur != 0 {
        let rnode = g.s.local_refs_node[(cur - 1) as i64];
        cur = g.s.local_refs_next[(cur - 1) as i64];
        ref_count += 1;
        if rnode == 0 || (rnode as i64) >= limit { return false; }
        var node = rnode;
        var parent = g.s.node_parent_vals[pbase + (node as i64)];
        while parent != 0 && (parent as i64) < limit &&
            m.node(parent).tag == core::Tag.project && m.node(parent).a == node {
            node = parent;
            parent = g.s.node_parent_vals[pbase + (node as i64)];
        }
        if node != rnode {
            let out_ty, ok_ty = lowerInEnv(g, m, m.typeOf(node), f.env);
            if ok_ty {
                let out_cb, ocb_err = copiedBox(g, f, out_ty, node);
                if ocb_err == Error.none && !out_cb && !typeMayHoldBoxPtr(g, f, out_ty, 0, false) {
                    continue;
                }
            }
        }
        if parent != 0 && (parent as i64) < limit && m.node(parent).tag == core::Tag.call {
            let ci = m.call(parent);
            if coreCallTypeIsPure(m, ci.callee_type, ci.arguments.len) {
                let cres_ty, ok_r = lowerInEnv(g, m, m.typeOf(parent), f.env);
                if ok_r && !typeMayHoldBoxPtr(g, f, cres_ty, 0, false) {
                    continue;
                }
            }
        }
        return false;
    }
    return ucnt == ref_count;
}
recursive fn exprIsPureReadOnly(m: const Module&, id: u32, budget: i64&) -> bool {
    if id == 0 { return true; }
    if budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        constant, reference, constructor_function, primitive_function => { return true; },
        project => { return exprIsPureReadOnly(m, n.a, budget); },
        scalar, logical, associated => {
            return exprIsPureReadOnly(m, n.a, budget) && exprIsPureReadOnly(m, n.b, budget);
        },
        product, record, construct => {
            if n.tag == core::Tag.construct { return exprIsPureReadOnly(m, n.b, budget); }
            for c in m.children(id) {
                if !exprIsPureReadOnly(m, c, budget) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}
fn laterArgsPureNoUpdate(m: const Module&, arguments: const u32[:], start: i64) -> bool {
    var budget: i64 = 64;
    for i in start..arguments.len {
        if !exprIsPureReadOnly(m, arguments[i], budget) { return false; }
    }
    return true;
}
recursive fn usesType(g: Generator&, f: Fn&, binding: u32, id: u32, depth: u32) -> Ty, bool, Error {
    let m .= g.units[f.unit - 1];
    let base = ensureLocalRefs(g, m);
    var has_chosen = false;
    var chosen: Ty = 0;
    var cur = g.s.local_refs_head[(base as i64) + (binding as i64)];
    while cur != 0 {
        let index = g.s.local_refs_node[(cur - 1) as i64];
        cur = g.s.local_refs_next[(cur - 1) as i64];
        var ty, error = g.types.lower(m, m.typeOf(index), f.env);
        if error != Error.none {
            let aliased, found, error = aliasType(g, f, index, id, depth);
            if error != Error.none { return 0, false, error; }
            if !found { continue; }
            ty = aliased;
        }
        if has_chosen {
            if chosen != ty { return 0, false, g.fail(m, id, "a local value is used at different types; give it an annotation"); }
        } else { has_chosen = true; chosen = ty; }
    }
    return chosen, has_chosen, Error.none;
}
recursive fn aliasType(g: Generator&, f: Fn&, use: u32, id: u32, depth: u32) -> Ty, bool, Error {
    if depth >= 8 { return 0, false, Error.none; }
    let m .= g.units[f.unit - 1];
    for index in 0..m.nodes.len {
        let node = m.nodes[index];
        if node.tag != core::Tag.bind || node.b != use { continue; }
        if m.binding(node.a).scheme.variables.len == 0 { return 0, false, Error.none; }
        return usesType(g, f, node.a, id, depth + 1);
    }
    return 0, false, Error.none;
}
// Whether Core subtree `id` reads local `binding` (directly, via branch merge,
// loop carry, or closure capture). Conservative on excessive depth.
recursive fn nodeReadsBinding(m: const Module&, id: u32, binding: u32, depth: i64) -> bool {
    if id == 0 || binding == 0 { return false; }
    if depth > 64 { return true; }
    let n = m.node(id);
    match n.tag {
        constant, panic => { return false; },
        reference => { return localRef(m, id) == binding; },
        suite, use_batch, block_, product, record, array, array_op, storage, break_ => {
            for child in m.children(id) {
                if nodeReadsBinding(m, child, binding, depth + 1) { return true; }
            }
            return false;
        },
        bind => { return nodeReadsBinding(m, n.b, binding, depth + 1); },
        pattern_bind => {
            return nodeReadsBinding(m, n.b, binding, depth + 1) || nodeReadsBinding(m, n.c, binding, depth + 1);
        },
        if_stmt, if_value => {
            if nodeReadsBinding(m, n.a, binding, depth + 1) ||
                nodeReadsBinding(m, n.b, binding, depth + 1) ||
                nodeReadsBinding(m, n.c, binding, depth + 1) { return true; }
            for merge in m.branchMerges(id) {
                if merge.then_binding == binding || merge.else_binding == binding { return true; }
            }
            return false;
        },
        match_ => {
            for inp in m.matchInputs(id) {
                if nodeReadsBinding(m, inp, binding, depth + 1) { return true; }
            }
            for arm in m.matchArms(id) {
                if nodeReadsBinding(m, arm.guard_, binding, depth + 1) ||
                    nodeReadsBinding(m, arm.body, binding, depth + 1) { return true; }
            }
            for merge in m.branchMerges(id) {
                if merge.then_binding == binding || merge.else_binding == binding { return true; }
            }
            return false;
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            if nodeReadsBinding(m, linfo.first, binding, depth + 1) ||
                nodeReadsBinding(m, linfo.end, binding, depth + 1) { return true; }
            for carry in m.loopCarries(id) {
                if carry.incoming == binding || carry.backedge == binding { return true; }
            }
            return nodeReadsBinding(m, linfo.body, binding, depth + 1);
        },
        return_, result_associated, fork_, project, flat_op => {
            return nodeReadsBinding(m, n.a, binding, depth + 1);
        },
        construct => {
            return nodeReadsBinding(m, n.b, binding, depth + 1);
        },
        update => {
            let uinfo = m.updateInfo(id);
            if nodeReadsBinding(m, uinfo.root, binding, depth + 1) ||
                nodeReadsBinding(m, uinfo.value, binding, depth + 1) { return true; }
            for sel in m.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index && nodeReadsBinding(m, sel.index, binding, depth + 1) { return true; }
            }
            return false;
        },
        scalar, logical, apply, associated => {
            return nodeReadsBinding(m, n.a, binding, depth + 1) || nodeReadsBinding(m, n.b, binding, depth + 1);
        },
        call => {
            for arg in m.call(id).arguments {
                if nodeReadsBinding(m, arg, binding, depth + 1) { return true; }
            }
            return false;
        },
        closure => {
            for cap in m.closureCaptures(id) {
                if cap == binding { return true; }
            }
            return false;
        },
        spark => {
            let sinfo = m.sparkInfo(id);
            if nodeReadsBinding(m, sinfo.source, binding, depth + 1) ||
                nodeReadsBinding(m, sinfo.end, binding, depth + 1) ||
                nodeReadsBinding(m, sinfo.init, binding, depth + 1) ||
                nodeReadsBinding(m, sinfo.combine, binding, depth + 1) ||
                nodeReadsBinding(m, sinfo.body, binding, depth + 1) { return true; }
            let edims = m.sparkExtraDimCount(id);
            for dim in 0..edims {
                if nodeReadsBinding(m, m.sparkExtraDimStart(id, dim), binding, depth + 1) ||
                    nodeReadsBinding(m, m.sparkExtraDimEnd(id, dim), binding, depth + 1) { return true; }
            }
            return false;
        },
        _ => { return true; },
    }
}
// Follow the version a loop gives to its next iteration. Only a terminal
// rebinding in an actual arm may count as a use of the old list. Conditions,
// guards, item expressions and earlier statements still count as ordinary
// references. A statement case lowers to nested two-arm matches.
recursive fn terminalAppends(m: const Module&, suite: u32, incoming: u32, outgoing: u32, depth: i64) -> u32 {
    if incoming == 0 || depth >= 64 { return 0; }
    if incoming == outgoing {
        if depth == 0 { return 0; }
        if suite == 0 || !nodeReadsBinding(m, suite, incoming, 0) { return 1; }
        return 0;
    }
    if suite == 0 { return 0; }
    if m.node(suite).tag != core::Tag.suite { return 0; }
    let statements = m.children(suite);
    if statements.len == 0 { return 0; }
    let id = statements[statements.len - 1];
    let n = m.node(id);
    if n.tag == core::Tag.bind {
        if n.a != outgoing || n.c != 1 { return 0; }
        if m.node(n.b).tag != core::Tag.array_op || m.arrayOperation(n.b) != collections::Op.append { return 0; }
        let args = m.children(n.b);
        if args.len == 2 && localRef(m, args[0]) == incoming { return 1; }
        return 0;
    }
    var yes: u32 = 0;
    var no: u32 = 0;
    if n.tag == core::Tag.if_stmt { yes = n.b; no = n.c; }
    else if n.tag == core::Tag.match_ && m.matchInfo(id).statement {
        let arms = m.matchArms(id);
        if arms.len != 2 { return 0; }
        yes = arms[0].body;
        no = arms[1].body;
    } else { return 0; }
    for merge in m.branchMerges(id) {
        if merge.result == outgoing {
            return terminalAppends(m, yes, incoming, merge.then_binding, depth + 1)
                 + terminalAppends(m, no, incoming, merge.else_binding, depth + 1);
        }
    }
    return 0;
}
// References to local `binding` in this unit, counted once. A loop exit
// (`break_`) carrying a version is on a path exclusive with any later
// rebinding of it, so it does not count. Implicit reads in branch merges
// (`then_binding`/`else_binding`) and loop carries (`incoming`/`backedge`)
// are included so aliases via merges or carries are never treated as single-use.
fn uses(g: Generator&, f: const Fn&, binding: u32) -> u32 {
    return bindingUses(g, g.units[f.unit - 1], binding);
}
fn bindingUses(g: Generator&, m: const Module&, binding: u32) -> u32 {
    let uid = (m.unit - 1) as i64;
    while g.s.use_count_base.len < g.units.len { g.s.use_count_base.push(0xffffffff); }
    var base = g.s.use_count_base[uid];
    if base == 0xffffffff {
        base = g.s.use_count_vals.len as u32;
        g.s.use_count_base[uid] = base;
        emit::growZerosU32(g.s.use_count_vals, m.bindings.len);
        var is_exit: u8[>..<] = [];
        is_exit.resize(m.nodes.len, 0);
        for index in 0..m.nodes.len {
            if m.nodes[index].tag != core::Tag.break_ { continue; }
            for child in m.children(index as u32) { is_exit[child] = 1; }
        }
        for index in 0..m.nodes.len {
            let node = m.nodes[index];
            // Direct calls store their target in the call table, without
            // a separate reference node. Include those sites for inlining.
            if node.tag != core::Tag.call && (node.tag != core::Tag.reference || is_exit[index] != 0) { continue; }
            let target = if node.tag == core::Tag.call { m.calls[node.a].target } else { m.references[node.a] };
            if target.unit != 0 && target.unit != m.unit { continue; }
            g.s.use_count_vals[(base as i64) + (target.binding as i64)] += 1;
        }
        for merge in m.merges {
            if merge.then_binding != 0 && (merge.then_binding as i64) < m.bindings.len {
                g.s.use_count_vals[(base as i64) + (merge.then_binding as i64)] += 1;
            }
            if merge.else_binding != 0 && (merge.else_binding as i64) < m.bindings.len {
                g.s.use_count_vals[(base as i64) + (merge.else_binding as i64)] += 1;
            }
        }
        for carry in m.loop_carries {
            if carry.incoming != 0 && (carry.incoming as i64) < m.bindings.len {
                g.s.use_count_vals[(base as i64) + (carry.incoming as i64)] += 1;
            }
            if carry.backedge != 0 && (carry.backedge as i64) < m.bindings.len {
                g.s.use_count_vals[(base as i64) + (carry.backedge as i64)] += 1;
            }
        }
        // Each arm hands its successor to the same carry, so only one of
        // these receivers can run before the old version is replaced.
        for loop_ in m.loops {
            for carry in m.loop_carries[loop_.carries.start..loop_.carries.start + loop_.carries.len] {
                let slot = (base as i64) + (carry.iteration as i64);
                let count = g.s.use_count_vals[slot];
                if count < 2 || m.types.node(m.binding(carry.iteration).ty).tag != types::Tag.array { continue; }
                if terminalAppends(m, loop_.body, carry.iteration, carry.backedge, 0) == count {
                    g.s.use_count_vals[slot] = 1;
                }
            }
        }
    }
    return g.s.use_count_vals[(base as i64) + (binding as i64)];
}
// Whether call node `id` applies a named function to fewer arguments than its
// parameters.
fn partialCall(g: const Generator&, f: const Fn&, id: u32) -> bool {
    let m .= g.units[f.unit - 1];
    let info = m.call(id);
    let target = g.resolve(m, info.target);
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body { return false; }
    return body.is_function && info.arguments.len < tm.bodyParameters(body).len;
}
// Whether an apply chain applies a named function to fewer arguments than its
// parameters (with pure arguments).
fn partialApply(g: const Generator&, f: const Fn&, id: u32) -> bool {
    let m .= g.units[f.unit - 1];
    var head = id;
    var count: i64 = 0;
    while m.node(head).tag == core::Tag.apply { head = m.node(head).a; count += 1; }
    if m.node(head).tag != core::Tag.reference { return false; }
    let target = g.resolve(m, m.reference(head));
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body { return false; }
    return body.is_function && count < tm.bodyParameters(body).len;
}
fn pureFunctionValue(g: const Generator&, f: const Fn&, id: u32) -> bool {
    match g.units[f.unit - 1].node(id).tag {
        reference, closure, constructor_function, primitive_function => { return true; },
        _ => { return false; },
    }
}
// Whether `ty` lowers under the current environment (no failure kept).
fn lowers(g: Generator&, f: const Fn&, ty: TId) -> bool {
    let lowered, error = g.types.lower(g.units[f.unit - 1], ty, f.env);
    return error == Error.none;
}
recursive fn bodyContainsCall(m: const Module&, id: u32, left: i64&) -> bool {
    if id == 0 { return false; }
    if left <= 0 { return true; }
    left -= 1;
    let n = m.node(id);
    match n.tag {
        call, apply, contract_method, spark => { return true; },
        suite, use_batch, block_, product, record, array, array_op, storage => {
            for child in m.children(id) {
                if bodyContainsCall(m, child, left) { return true; }
            }
            return false;
        },
        if_stmt, if_value => {
            return bodyContainsCall(m, n.a, left) || bodyContainsCall(m, n.b, left) || bodyContainsCall(m, n.c, left);
        },
        bind, construct => { return bodyContainsCall(m, n.b, left); },
        pattern_bind => { return bodyContainsCall(m, n.b, left) || bodyContainsCall(m, n.c, left); },
        return_, project => { return bodyContainsCall(m, n.a, left); },
        scalar, logical, associated => { return bodyContainsCall(m, n.a, left) || bodyContainsCall(m, n.b, left); },
        match_ => {
            for inp in m.matchInputs(id) {
                if bodyContainsCall(m, inp, left) { return true; }
            }
            for arm in m.matchArms(id) {
                if bodyContainsCall(m, arm.guard_, left) || bodyContainsCall(m, arm.body, left) { return true; }
            }
            return false;
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            return bodyContainsCall(m, linfo.first, left) || bodyContainsCall(m, linfo.end, left) || bodyContainsCall(m, linfo.body, left);
        },
        _ => { return false; },
    }
}

// With a parameter binding, require positive evidence that it is a range end.
// The inliner instead uses the conservative answer for unknown bodies.
recursive fn exprMentionsBinding(m: const Module&, id: u32, binding: u32, left: i64&) -> bool {
    if id == 0 || binding == 0 || left <= 0 { return false; }
    left -= 1;
    if localRef(m, id) == binding { return true; }
    let n = m.node(id);
    match n.tag {
        scalar, logical, associated, apply => {
            return exprMentionsBinding(m, n.a, binding, left) || exprMentionsBinding(m, n.b, binding, left);
        },
        project, return_ => { return exprMentionsBinding(m, n.a, binding, left); },
        call => {
            for arg in m.call(id).arguments {
                if exprMentionsBinding(m, arg, binding, left) { return true; }
            }
            return false;
        },
        suite, use_batch, block_, product, record, array, array_op, storage => {
            for child in m.children(id) {
                if exprMentionsBinding(m, child, binding, left) { return true; }
            }
            return false;
        },
        if_value, if_stmt => {
            return exprMentionsBinding(m, n.a, binding, left) || exprMentionsBinding(m, n.b, binding, left) || exprMentionsBinding(m, n.c, binding, left);
        },
        _ => { return false; },
    }
}

recursive fn bodyUsesComptimeU32(m: const Module&, id: u32, left: i64&, target_b: u32) -> bool {
    if id == 0 || target_b == 0 || left <= 0 { return false; }
    left -= 1;
    let n = m.node(id);
    match n.tag {
        comptime_for => {
            let mode = m.extra[n.c + 2];
            if mode == 4 {
                let start_node = m.extra[n.c + 3];
                let end_node = m.extra[n.c + 4];
                if exprMentionsBinding(m, start_node, target_b, left) || exprMentionsBinding(m, end_node, target_b, left) {
                    return true;
                }
            }
            return bodyUsesComptimeU32(m, n.b, left, target_b);
        },
        comptime_if => {
            if exprMentionsBinding(m, n.a, target_b, left) { return true; }
            return bodyUsesComptimeU32(m, n.b, left, target_b) || bodyUsesComptimeU32(m, n.c, left, target_b);
        },
        loop_ => {
            let info = m.loopInfo(id);
            return bodyUsesComptimeU32(m, info.body, left, target_b);
        },
        suite, use_batch, block_, product, record, array, array_op, storage => {
            for child in m.children(id) {
                if bodyUsesComptimeU32(m, child, left, target_b) { return true; }
            }
            return false;
        },
        if_stmt, if_value => {
            return bodyUsesComptimeU32(m, n.a, left, target_b) || bodyUsesComptimeU32(m, n.b, left, target_b) || bodyUsesComptimeU32(m, n.c, left, target_b);
        },
        bind, construct => { return bodyUsesComptimeU32(m, n.b, left, target_b); },
        pattern_bind => { return bodyUsesComptimeU32(m, n.b, left, target_b) || bodyUsesComptimeU32(m, n.c, left, target_b); },
        return_, project => { return bodyUsesComptimeU32(m, n.a, left, target_b); },
        scalar, logical, associated, apply => { return bodyUsesComptimeU32(m, n.a, left, target_b) || bodyUsesComptimeU32(m, n.b, left, target_b); },
        match_ => {
            for arm in m.matchArms(id) {
                if bodyUsesComptimeU32(m, arm.body, left, target_b) { return true; }
            }
            return false;
        },
        _ => { return false; },
    }
}

recursive fn bodyContainsLoop(m: const Module&, id: u32, left: i64&, range_end: u32 = 0) -> bool {
    if id == 0 { return false; }
    if left <= 0 { return range_end == 0; }
    left -= 1;
    let n = m.node(id);
    match n.tag {
        loop_ => {
            if range_end == 0 { return true; }
            let info = m.loopInfo(id);
            return (info.kind == core::LoopKind.range && localRef(m, info.end) == range_end) ||
                bodyContainsLoop(m, info.body, left, range_end);
        },
        spark => {
            if range_end == 0 { return true; }
            let info = m.sparkInfo(id);
            return (info.is_range && localRef(m, info.end) == range_end) ||
                bodyContainsLoop(m, info.body, left, range_end);
        },
        suite, use_batch, block_, product, record, array, array_op, storage => {
            for child in m.children(id) {
                if bodyContainsLoop(m, child, left, range_end) { return true; }
            }
            return false;
        },
        if_stmt, if_value => {
            return bodyContainsLoop(m, n.a, left, range_end) || bodyContainsLoop(m, n.b, left, range_end) || bodyContainsLoop(m, n.c, left, range_end);
        },
        bind, construct => { return bodyContainsLoop(m, n.b, left, range_end); },
        pattern_bind => { return bodyContainsLoop(m, n.b, left, range_end) || bodyContainsLoop(m, n.c, left, range_end); },
        return_, project => { return bodyContainsLoop(m, n.a, left, range_end); },
        scalar, logical, associated, apply => { return bodyContainsLoop(m, n.a, left, range_end) || bodyContainsLoop(m, n.b, left, range_end); },
        match_ => {
            for inp in m.matchInputs(id) {
                if bodyContainsLoop(m, inp, left, range_end) { return true; }
            }
            for arm in m.matchArms(id) {
                if bodyContainsLoop(m, arm.guard_, left, range_end) || bodyContainsLoop(m, arm.body, left, range_end) { return true; }
            }
            return false;
        },
        _ => { return false; },
    }
}

// A missing path preserves every property. Effects on the same path meet by
// intersection, including across branches and repeated calls. No proof comes
// from a method spelling, a parameter mode, or an unexecuted check.
let same_handle_gen: u8 = 1;
let same_backing_addr: u8 = 2;
let same_length: u8 = 4;
let nondecreasing_length: u8 = 8;
let no_escaping_borrow: u8 = 16;
let no_surviving_temp_owner: u8 = 32;
let field_identity: u8 = same_handle_gen | no_escaping_borrow | no_surviving_temp_owner;
let field_stable: u8 = field_identity | same_backing_addr | same_length | nondecreasing_length;

fn storagePreserves(op: ops::Op) -> u8 {
    match op {
        push, push_sized, extend => { return field_identity | nondecreasing_length; },
        reserve => { return field_identity | same_length | nondecreasing_length; },
        truncate => { return field_identity | same_backing_addr; },
        swap => { return field_stable; },
        _ => { return 0; },
    }
}

// Only SSA names proven to denote the entire input may acquire an alias.
// Keep Core paths until instantiation. An update of a scalar, an array
// element and replacement of a whole subrecord have different footprints.
struct FieldFlow {
    aliases: u32[64] = [0; 64],
    count: i64 = 0,
    effects: emit::FieldEffect[64] = [emit::FieldEffect {}; 64],
    used: i64 = 0,
    budget: i64 = 1024,
}
fn fieldAlias(flow: const FieldFlow&, binding: u32) -> bool {
    if binding == 0 { return false; }
    for b in flow.aliases[..flow.count] { if b == binding { return true; } }
    return false;
}
fn addFieldAlias(flow: FieldFlow&, binding: u32) -> bool {
    if binding == 0 || flow.count == flow.aliases.len { return false; }
    flow.aliases[flow.count] = binding;
    flow.count += 1;
    return true;
}
fn addFieldEffect(flow: FieldFlow&, effect: emit::FieldEffect) -> bool {
    if flow.used == flow.effects.len { return false; }
    flow.effects[flow.used] = effect;
    flow.used += 1;
    return true;
}

recursive fn scanFieldChild(g: Generator&, m: const Module&, flow: FieldFlow&, depth: i64, child: u32) -> bool {
    let ok, _ = scanFieldFlow(g, m, child, flow, depth + 1);
    return ok;
}

// The two results are "safe to summarize" and "returns the input product".
// Inspect every evaluated subtree, even discarded expressions. A loan, a
// callback, a region exit or an unrecognized write rejects the whole proof.
recursive fn scanFieldFlow(g: Generator&, m: const Module&, id: u32, flow: FieldFlow&, depth: i64) -> bool, bool {
    if id == 0 { return true, false; }
    if depth > 48 || flow.budget <= 0 { return false, false; }
    flow.budget -= 1;
    let n = m.node(id);
    match n.tag {
        reference => { return true, fieldAlias(flow, localRef(m, id)); },
        constant => { return true, false; },
        return_ => {
            if n.c != 0 { return false, false; }
            let ok, alias = scanFieldFlow(g, m, n.a, flow, depth + 1);
            return ok && alias, alias;
        },
        block_, suite => {
            if n.tag == core::Tag.block_ && n.c == 1 { return false, false; }
            var alias = false;
            for child in m.children(id) {
                let ok, next = scanFieldFlow(g, m, child, flow, depth + 1);
                if !ok { return false, false; }
                alias = next;
            }
            return true, alias;
        },
        bind, pattern_bind => {
            let ok, alias = scanFieldFlow(g, m, n.b, flow, depth + 1);
            if !ok { return false, false; }
            var b = n.a;
            if n.tag == core::Tag.pattern_bind {
                if n.c != 0 || m.pattern(n.a).tag != core::PatternTag.bind { return false, false; }
                b = m.pattern(n.a).a;
            } else if n.c >= 2 { return false, false; }
            if !alias { return !fieldAlias(flow, b), false; }
            return addFieldAlias(flow, b), false;
        },
        if_stmt, if_value => {
            if !scanFieldChild(g, m, flow, depth, n.a) { return false, false; }
            let ok, yes = scanFieldFlow(g, m, n.b, flow, depth + 1);
            let valid, no = scanFieldFlow(g, m, n.c, flow, depth + 1);
            if !ok || !valid { return false, false; }
            for merge in m.branchMerges(id) {
                if fieldAlias(flow, merge.then_binding) && fieldAlias(flow, merge.else_binding) &&
                    !addFieldAlias(flow, merge.result) { return false, false; }
            }
            return true, yes && no;
        },
        loop_ => {
            let info = m.loopInfo(id);
            if info.kind == core::LoopKind.update_ || !scanFieldChild(g, m, flow, depth, info.first) || !scanFieldChild(g, m, flow, depth, info.end) { return false, false; }
            for carry in m.loopCarries(id) {
                if fieldAlias(flow, carry.incoming) && !addFieldAlias(flow, carry.iteration) { return false, false; }
            }
            if !scanFieldChild(g, m, flow, depth, info.body) { return false, false; }
            for carry in m.loopCarries(id) {
                if !fieldAlias(flow, carry.incoming) { continue; }
                if !fieldAlias(flow, carry.backedge) || !addFieldAlias(flow, carry.outgoing) { return false, false; }
            }
            return true, false;
        },
        update => {
            let info = m.updateInfo(id);
            let alias = fieldAlias(flow, localRef(m, info.root));
            if !alias { return isCoreScalar(m, info.root) && scanFieldChild(g, m, flow, depth, info.value), false; }
            let selectors = m.updateSelectors(id);
            if selectors.len == 0 && m.updatePath(id).len == 0 {
                if !addFieldAlias(flow, info.self_binding) { return false, false; }
                return scanFieldFlow(g, m, info.value, flow, depth + 1);
            }
            var indexed = false;
            for step in selectors {
                if step.kind == core::UpdateKind.comptime_field { return false, false; }
                if step.kind == core::UpdateKind.index {
                    if !scanFieldChild(g, m, flow, depth, step.index) { return false, false; }
                    indexed = true;
                }
            }
            let rhs = m.node(info.value);
            // A literal replacement cannot escape a borrow of the old
            // field, but its new owner must not inherit any validation.
            var kept: u8 = no_escaping_borrow;
            if indexed {
                // Element writes cannot resize the enclosing array.
                return scanFieldChild(g, m, flow, depth, info.value), true;
            }
            if rhs.tag == core::Tag.storage && info.self_binding != 0 &&
                m.children(info.value).len != 0 && localRef(m, m.children(info.value)[0]) == info.self_binding {
                let op, err = ops::opFromCode(rhs.c);
                if err != squid_error::Error.none { return false, false; }
                kept = storagePreserves(op);
                if kept == 0 { return false, false; }
                for arg in m.children(info.value)[1..] { if !scanFieldChild(g, m, flow, depth, arg) { return false, false; } }
            } else if rhs.tag == core::Tag.call && info.self_binding != 0 {
                let call = m.call(info.value);
                if call.target.binding == 0 || call.arguments.len == 0 ||
                    localRef(m, call.arguments[0]) != info.self_binding { return false, false; }
                let target = g.resolve(m, call.target);
                if !g.hasUnit(target.unit) || target.binding == 0 { return false, false; }
                let tm .= g.units[target.unit - 1];
                let body .= tm.body(target.binding);
                if !body || body.runtime || body.exported || !body.is_function ||
                    !coreCallTypeIsPure(tm, body.scheme.root, call.arguments.len) ||
                    bodyHasAnyLentEdge(tm, body.lent_result) { return false, false; }
                let root = forwardingRoot(tm, body.root);
                if root == 0 || tm.node(root).tag != core::Tag.storage { return false, false; }
                let op, err = ops::opFromCode(tm.node(root).c);
                if err != squid_error::Error.none || !forwardsStorageOp(tm, body, op, call.arguments.len) { return false, false; }
                kept = storagePreserves(op);
                if kept == 0 || !addFieldEffect(flow, emit::FieldEffect { unit: target.unit, binding: target.binding }) { return false, false; }
                for arg in call.arguments[1..] { if !scanFieldChild(g, m, flow, depth, arg) { return false, false; } }
            } else if rhs.tag == core::Tag.apply || (rhs.tag == core::Tag.associated && rhs.op == core::Op.none) {
                // Resolve the method and verify its forwarding body in the
                // caller so incremental compilation records the dependency.
                var head = rhs;
                while head.tag == core::Tag.apply {
                    if !scanFieldChild(g, m, flow, depth, head.b) { return false, false; }
                    head = m.node(head.a);
                }
                if head.tag == core::Tag.associated && !scanFieldChild(g, m, flow, depth, head.b) { return false, false; }
                if (head.tag != core::Tag.project && head.tag != core::Tag.associated) ||
                    info.self_binding == 0 || localRef(m, head.a) != info.self_binding { return false, false; }
            } else if !scanFieldChild(g, m, flow, depth, info.value) { return false, false; }
            return addFieldEffect(flow, emit::FieldEffect { unit: m.unit, update: id, preserved: kept }), true;
        },
        call => {
            let call = m.call(id);
            if call.target.binding == 0 { return false, false; }
            let target = g.resolve(m, call.target);
            if !g.hasUnit(target.unit) || target.binding == 0 { return false, false; }
            let tm .= g.units[target.unit - 1];
            let body .= tm.body(target.binding);
            if !body || tm.bodyParameters(body).len != call.arguments.len { return false, false; }
            let index = summarizeFieldBody(g, tm, body, depth + 1);
            if index == 0 { return false, false; }
            let sub = g.s.field_returns[index - 1];
            for arg, i in call.arguments {
                let ok, alias = scanFieldFlow(g, m, arg, flow, depth + 1);
                if !ok || alias != (i == sub.parameter) { return false, false; }
            }
            if !addFieldEffect(flow, emit::FieldEffect { unit: target.unit, binding: target.binding }) { return false, false; }
            for effect in g.s.field_effects[sub.start..sub.start + sub.len] {
                if !addFieldEffect(flow, effect) { return false, false; }
            }
            return true, true;
        },
        project => {
            if !scanFieldChild(g, m, flow, depth, n.a) { return false, false; }
            // A projection can also dispatch a parameterless method.
            if m.projectionVariants(n.b).len == 0 && m.types.node(m.typeOf(n.a)).tag != types::Tag.record {
                return addFieldEffect(flow, emit::FieldEffect { unit: m.unit, update: id }), false;
            }
            if fieldAlias(flow, localRef(m, n.a)) {
                return addFieldEffect(flow, emit::FieldEffect { unit: m.unit, update: id, preserved: field_stable }), false;
            }
            return true, false;
        },
        scalar, logical, associated => {
            if n.tag == core::Tag.associated && (!isScalarOrAssocOp(n) || !isCoreScalar(m, n.a) ||
                (n.b != 0 && !isCoreScalar(m, n.b))) { return false, false; }
            return scanFieldChild(g, m, flow, depth, n.a) && scanFieldChild(g, m, flow, depth, n.b), false;
        },
        construct => { return scanFieldChild(g, m, flow, depth, n.b), false; },
        storage, array_op, product, record, array => {
            if n.tag == core::Tag.storage {
                let op, err = ops::opFromCode(n.c);
                if err != squid_error::Error.none || (op != ops::Op.read && op != ops::Op.length &&
                    op != ops::Op.index && op != ops::Op.index_value && op != ops::Op.copy) { return false, false; }
            }
            if n.tag == core::Tag.array_op && m.arrayOperation(id) != collections::Op.get &&
                m.arrayOperation(id) != collections::Op.length { return false, false; }
            for child in m.children(id) { if !scanFieldChild(g, m, flow, depth, child) { return false, false; } }
            return true, false;
        },
        _ => { return false, false; },
    }
}

recursive fn summarizeFieldBody(g: Generator&, m: const Module&, body: const core::Body&, depth: i64) -> u32 {
    if depth > 32 || !body.is_function || body.runtime || body.exported || body.root == 0 { return 0; }
    let own = m.binding(body.binding).capability_parameters.own;
    if own == 0 || (own & (own - 1)) != 0 { return 0; }
    let key = emit::key64(m.unit, body.binding);
    let known, found = g.s.field_summaries.get(key);
    if found { return known; }
    // Zero is both the recursion barrier and the conservative result.
    g.s.field_summaries.put(key, 0);
    let params = m.bodyParameters(body);
    if params.len > 32 || bodyHasAnyLentEdge(m, body.lent_result) ||
        !coreCallTypeIsPure(m, body.scheme.root, params.len) { return 0; }
    for p, pi in params {
        if (own & (1 << (pi as u32))) == 0 { continue; }
        var flow = FieldFlow {};
        if !addFieldAlias(flow, p.binding) { return 0; }
        let ok, alias = scanFieldFlow(g, m, body.root, flow, depth + 1);
        if !ok || !alias { return 0; }
        let first = g.s.field_effects.len as u32;
        g.s.field_effects.append(flow.effects[..flow.used]);
        g.s.field_returns.push(emit::FieldReturn { pi as u32, first, flow.used as u32 });
        let index = g.s.field_returns.len as u32;
        g.s.field_summaries.put(key, index);
        return index;
    }
    return 0;
}
fn summarizeFieldReturns(g: Generator&) {
    g.s.field_summaries.clear();
    g.s.field_returns.clear();
    g.s.field_effects.clear();
    for m in g.units {
        for body in m.bodies { let _ = summarizeFieldBody(g, m, body, 0); }
    }
}

// Offsets are Wasm words for flat arguments and bytes for boxes. Copy
// descriptors before invalidation, never by emitting a speculative load.
struct CallField {
    offset: u32 = 0,
    source: Val = Val {},
    preserved: u8 = field_stable,
    array: CheckedArray = CheckedArray {},
    checked: bool = false,
}
fn collectCallFields(g: Generator&, f: const Fn&, arg: Val, boxed: bool, fields: CallField[64]&, count: i64&) -> bool {
    if boxed {
        let ptr = w(g, arg, 0);
        if isImmutableBoxPtr(f, ptr) { return false; }
        for e in f.checked_field_vals[..f.checked_field_vals_len] {
            if e.ptr != ptr || e.val.len != 2 || tagOf(g, e.val.ty) != wasmty::Tag.array { continue; }
            if count == fields.len { return false; }
            fields[count] = CallField { offset: e.offset, source: e.val };
            count += 1;
        }
    } else {
        var mask: u64 = 0;
        if arg.len > 64 || !markUnboxedArrayLeafWords(g, arg.ty, 0, mask) { return false; }
        for i in 0..(arg.len as i64) {
            let word = i as u32;
            if (mask & ((1 as u64) << word)) == 0 { continue; }
            let ty = flatLeafArrayTy(g, arg.ty, word);
            if ty == 0 || word + 1 >= arg.len { return false; }
            fields[count] = CallField { offset: word, source: Val { ty, arg.start + word, 2 } };
            count += 1;
        }
    }
    for i in 0..count {
        let src = fields[i].source;
        let slot = w(g, src, 0);
        let gen = w(g, src, 1);
        let nested, err = g.contentsHoldMemory(g.types.node(src.ty).a);
        if err != Error.none || nested || slot == gen || g.types.arrayFrozen(src.ty) ||
            findCheckedPoolByHandle(f, slot, gen) >= 0 || findDirectArrayBySlot(f, slot) >= 0 ||
            findWorkerR(g, f, slot, gen) >= 0 || findWorkerM(g, f, slot, gen) >= 0 { return false; }
        for j in 0..i {
            if w(g, fields[j].source, 0) == slot { return false; }
        }
        let ca = findCheckedArray(f, slot, gen);
        if ca >= 0 {
            fields[i].array = f.checked_arrays[ca];
            fields[i].checked = true;
        }
    }
    return count != 0;
}

fn fieldEffectOffset(g: Generator&, m: const Module&, id: u32, ty: Ty, boxed: bool) -> u32, Ty, bool {
    var off: u32 = 0;
    var cur = ty;
    let steps = m.updateSelectors(id);
    let path = m.updatePath(id);
    if steps.len != 0 && steps.len < path.len { return 0, 0, false; }
    for i in 0..max(steps.len, path.len) {
        var proj: u32 = 0;
        if steps.len != 0 { proj = steps[i].projection; }
        else { proj = path[i]; }
        var delta: u32 = 0;
        var child: Ty = 0;
        var ok = false;
        if boxed { delta, child, ok = boxedRecordFieldOffset(g, m, cur, proj); }
        else { delta, child, ok = unboxedFieldWordOffset(g, m, cur, proj); }
        if !ok { return 0, 0, false; }
        off += delta;
        cur = child;
    }
    return off, cur, true;
}

fn fieldPreservation(g: Generator&, m: const Module&, effect: emit::FieldEffect) -> u8 {
    let info = m.updateInfo(effect.update);
    let rhs = m.node(info.value);
    if rhs.tag != core::Tag.apply && (rhs.tag != core::Tag.associated || rhs.op != core::Op.none) {
        return effect.preserved;
    }
    let recv, code = forwardedStorageReceiver(g, m, info.value, Env {});
    if recv == 0 || localRef(m, recv) != info.self_binding { return 0; }
    let op, err = ops::opFromCode(code);
    if err != squid_error::Error.none { return 0; }
    return storagePreserves(op);
}

fn meetFieldEffect(g: Generator&, ty: Ty, boxed: bool, effect: emit::FieldEffect, fields: CallField[:], all: u8&) -> bool {
    let m .= g.units[effect.unit - 1];
    let id = effect.update;
    if id == 0 {
        g.recordInlined(effect.unit, effect.binding);
        return true;
    }
    let n = m.node(id);
    if n.tag == core::Tag.project {
        if effect.preserved == field_stable { return true; }
        return readsLength(g, m, n.a, m.projection(n.b).field, Env {});
    }
    let kept = fieldPreservation(g, m, effect);
    if kept == 0 { return false; }
    let off, cur, resolved = fieldEffectOffset(g, m, id, ty, boxed);
    if !resolved { return false; }
    let holds, err = g.contentsHoldMemory(cur);
    if err != Error.none { return false; }
    if !holds { return true; }
    if tagOf(g, cur) != wasmty::Tag.array || g.types.arrayFrozen(cur) { return false; }
    all &= kept;
    for &leaf in fields {
        if leaf.offset != off { continue; }
        if leaf.source.ty != cur { return false; }
        leaf.preserved &= kept;
    }
    return true;
}

fn fieldProduct(g: Generator&, ty: Ty) -> bool {
    let tag = tagOf(g, ty);
    if tag != wasmty::Tag.record && tag != wasmty::Tag.tuple && tag != wasmty::Tag.nominal { return false; }
    if g.types.node(ty).tag != wasmty::Tag.nominal { return true; }
    let identity = g.types.nominalIdentity(ty);
    if !g.hasUnit(identity.unit) { return false; }
    let owner .= g.units[identity.unit - 1];
    let ordinal, error = g.types.nominalOrdinal(owner, identity);
    return error == Error.none && !owner.nominal(ordinal).is_opaque && owner.nominalConstructors(ordinal).len == 1;
}

// The original owner words are still available in both ordinary and
// checked-leaf calls. Only a proven same-position return can carry their
// checks onto the new locals. An entry outlives buffer growth, its loaded
// address and length do not.
fn applyFieldReturn(g: Generator&, f: Fn&, target: BindingRef, direct: Vals, result: Val) -> bool {
    if f.exported || !guestCallCanKeepBorrows(g, f) || f.handles_len != 0 ||
        !g.s.has_rt || (g.s.rt.has_fork && !isBodyForkFree(g, target.unit, target.binding)) { return false; }
    let index, found = g.s.field_summaries.get(emit::key64(target.unit, target.binding));
    if !found || index == 0 { return false; }
    let summary = g.s.field_returns[index - 1];
    if summary.parameter >= direct.len { return false; }
    let arg = g.s.vals[direct.start + summary.parameter];
    if arg.ty != result.ty || arg.len != result.len || arg.len == 0 { return false; }
    if !fieldProduct(g, arg.ty) { return false; }
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body || tm.bodyParameters(body).len != direct.len { return false; }
    let param = tm.bodyParameters(body)[summary.parameter];
    if squid_check_storage_types::isShared(tm.types, param.ty) { return false; }
    for i in 0..(direct.len as i64) {
        let t = tagOf(g, g.s.vals[direct.start + i].ty);
        if t == wasmty::Tag.provider || t == wasmty::Tag.state_provider || t == wasmty::Tag.cell ||
            t == wasmty::Tag.function { return false; }
    }
    let boxed, err = g.types.boxed(arg.ty);
    if err != Error.none || (boxed && arg.len != 1) { return false; }
    var fields: CallField[64] = [CallField {}; 64];
    var count: i64 = 0;
    if !collectCallFields(g, f, arg, boxed, fields, count) { return false; }
    var all = field_stable;
    for effect in g.s.field_effects[summary.start..summary.start + summary.len] {
        if !meetFieldEffect(g, arg.ty, boxed, effect, fields[..count], all) { return false; }
    }
    g.recordInlined(target.unit, target.binding);
    if boxed {
        // Other projections may have different pointer locals into this
        // block. Forget them and restore only the proven leaf descriptors.
        if all != field_stable { invalidateCheckedArrayState(f, false, true); }
        dropCachedFieldVals(f, (all & field_identity) == field_identity);
    }
    for leaf in fields[..count] {
        let src = leaf.source;
        let bits = leaf.preserved;
        let stable = (bits & field_stable) == field_stable;
        if !boxed && !stable { invalidateCheckedOwner(g, f, src, (bits & nondecreasing_length) != 0); }
        if (bits & field_identity) != field_identity { continue; }
        var dst = src;
        if boxed {
            recordCheckedFieldVal(f, w(g, result, 0), leaf.offset, src);
        } else {
            dst = Val { src.ty, result.start + leaf.offset, 2 };
            let cg = findCheckedGrow(f, w(g, src, 0), w(g, src, 1));
            if cg >= 0 { recordCheckedGrow(f, w(g, dst, 0), w(g, dst, 1), f.checked_grows[cg].entry); }
            if knownMutable(g, f, src) { recordMutableScoped(g, f, dst); }
        }
        if stable && leaf.checked {
            recordCheckedArray(f, w(g, dst, 0), w(g, dst, 1), leaf.array.base, leaf.array.length);
        }
    }
    return true;
}

// Selectively invalidate only the array/seq/packed handles contained inside a
// flat `own` argument (e.g. `#[T]`, single-ctor flat wrapper like `Writer`, or
// flat tuple/record of arrays and scalars). Returns `false` if the argument may
// reach boxed heap fields or nested containers, falling back to full invalidation.
recursive fn invalidateOwnedFlatVal(g: Generator&, f: Fn&, val: Val, depth: i64 = 0) -> bool {
    if depth > 4 { return false; }
    let t = tagOf(g, val.ty);
    if val.ty <= wasmty::never || t == wasmty::Tag.view {
        return true;
    }
    if isMutableOwnerTag(t) && val.len == 2 {
        let elem = g.types.node(val.ty).a;
        let elem_holds, herr = g.contentsHoldMemory(elem);
        if herr != Error.none || elem_holds { return false; }
        invalidateCheckedOwner(g, f, val);
        return true;
    }
    let boxed, berr = g.types.boxed(val.ty);
    if berr != Error.none || boxed { return false; }
    var inner_ty = val.ty;
    if t == wasmty::Tag.nominal {
        let cases, cerr = g.types.variants(val.ty);
        if cerr != Error.none || cases.len != 1 { return false; }
        inner_ty = g.types.variant_payloads[cases.payloads];
        return invalidateOwnedFlatVal(g, f, Val { inner_ty, val.start, val.len }, depth + 1);
    }
    if t == wasmty::Tag.record {
        let rn = g.types.node(inner_ty);
        var woff: u32 = 0;
        for fi in 0..(rn.b as i64) {
            let fty = g.types.recordField(inner_ty, fi).ty;
            let flay, ferr = g.types.layout(fty);
            if ferr != Error.none { return false; }
            let flen = flay.len as u32;
            if woff + flen > val.len { return false; }
            if !invalidateOwnedFlatVal(g, f, Val { fty, val.start + woff, flen }, depth + 1) { return false; }
            woff += flen;
        }
        return true;
    }
    if t == wasmty::Tag.tuple {
        let tn = g.types.node(inner_ty);
        var woff: u32 = 0;
        for ei in 0..(tn.b as i64) {
            let ety = g.types.words[tn.a + ei];
            let elay, eerr = g.types.layout(ety);
            if eerr != Error.none { return false; }
            let elen = elay.len as u32;
            if woff + elen > val.len { return false; }
            if !invalidateOwnedFlatVal(g, f, Val { ety, val.start + woff, elen }, depth + 1) { return false; }
            woff += elen;
        }
        return true;
    }
    return false;
}

// Invalidate cached array base/length facts for any `own` argument passed to a
// non-inlined callee, since the callee may push, truncate or reallocate it.
fn invalidateOwnCallArgs(g: Generator&, f: Fn&, own_mask: u32, direct: Vals, keep_borrows: bool) {
    if own_mask == 0 { return; }
    var full = false;
    for at in 0..(direct.len as i64) {
        if at >= 32 || ((own_mask >> (at as u32)) & 1) != 0 {
            let arg_v = g.s.vals[direct.start + at];
            if !full {
                if !invalidateOwnedFlatVal(g, f, arg_v) {
                    full = true;
                    invalidateCheckedContainers(f, keep_borrows, !f.exported);
                }
            }
            if full && arg_v.len == 1 { dropBoxFieldVals(f, w(g, arg_v, 0), true); }
        }
    }
}

// Applies a resolved module-level binding to evaluated arguments. `callee` is
// its concrete (curried) function type at this site.
fn siteCalleeCoreType(m: const Module&, id: u32) -> u32 {
    if id == 0 { return 0; }
    let n = m.node(id);
    if n.tag == core::Tag.call { return m.call(id).callee_type; }
    if n.tag == core::Tag.apply {
        var cur = id;
        for _ in 0..32 {
            let cn = m.node(cur);
            if cn.tag != core::Tag.apply { break; }
            cur = cn.a;
        }
        return m.typeOf(cur);
    }
    return 0;
}

// A tuple mapper binds its private slots once per field. No single
// concrete type for these slots exists at the outer call boundary.
recursive fn tupleMapperSlot(m: const Module&, ty: u32, slot: u32, depth: i64) -> bool {
    if ty <= types::never || depth > 12 { return false; }
    let n = m.types.node(ty);
    if n.tag == types::Tag.projection && types::isTupleFields(n.a, n.b) {
        let params = m.types.node(m.types.nominalArguments(n)[2]);
        if params.tag != types::Tag.product { return false; }
        for var_ in m.types.list(types::List { params.a, params.b }) {
            if var_ == slot { return true; }
        }
    }
    if n.tag == types::Tag.function { return tupleMapperSlot(m, n.b, slot, depth + 1); }
    if n.tag == types::Tag.product {
        for field in m.types.list(types::List { n.a, n.b }) {
            if tupleMapperSlot(m, field, slot, depth + 1) { return true; }
        }
    }
    return false;
}

fn hasUnboundSchemeVar(g: const Generator&, tm: const Module&, body: const core::Body&, env: Env) -> bool {
    for v in tm.types.list(body.scheme.variables) {
        let _, present = g.types.envGet(env, tm.unit, v);
        if !present { return true; }
    }
    return false;
}

recursive fn matchCoreEffectRows(g: Generator&, tm: const Module&, pat: u32, site: const Module&, act: u32, caller_env: Env, env: Env&, depth: i64) {
    if pat <= types::never || act <= types::never || depth > 64 { return; }
    var p = pat;
    var pn = tm.types.node(p);
    while pn.tag == types::Tag.usage || pn.tag == types::Tag.forall {
        p = pn.a;
        pn = tm.types.node(p);
    }
    var a = act;
    var an = site.types.node(a);
    while an.tag == types::Tag.usage || an.tag == types::Tag.forall {
        a = an.a;
        an = site.types.node(a);
    }
    if pn.tag == types::Tag.function && an.tag == types::Tag.function {
        if pn.c != 0 && an.c != 0 {
            for plbl in tm.types.rowLabels(pn.c) {
                let pop = tm.types.operation(plbl);
                let pargs = tm.types.operationArguments(plbl);
                if pargs.len == 0 { continue; }
                for albl in site.types.rowLabels(an.c) {
                    let aop = site.types.operation(albl);
                    if aop.identity.unit != pop.identity.unit || aop.identity.decl != pop.identity.decl { continue; }
                    let aargs = site.types.operationArguments(albl);
                    if aargs.len != pargs.len { continue; }
                    for ai in 0..pargs.len {
                        let arg_ty, aerr = g.types.lowerHoles(site, aargs[ai], caller_env);
                        if aerr == Error.none && arg_ty != wasmty::never {
                            g.types.match_(tm, pargs[ai], arg_ty, env);
                        }
                    }
                    break;
                }
            }
        }
        matchCoreEffectRows(g, tm, pn.a, site, an.a, caller_env, env, depth + 1);
        matchCoreEffectRows(g, tm, pn.b, site, an.b, caller_env, env, depth + 1);
    } else if pn.tag == types::Tag.product && an.tag == types::Tag.product && pn.b == an.b {
        let pitems = tm.types.list(types::List { pn.a, pn.b });
        let aitems = site.types.list(types::List { an.a, an.b });
        for idx in 0..pitems.len {
            matchCoreEffectRows(g, tm, pitems[idx], site, aitems[idx], caller_env, env, depth + 1);
        }
    } else if pn.tag == types::Tag.nominal && an.tag == types::Tag.nominal && pn.a == an.a && pn.b == an.b {
        let pargs = tm.types.nominalArguments(pn);
        let aargs = site.types.nominalArguments(an);
        if pargs.len == aargs.len {
            for idx in 0..pargs.len {
                matchCoreEffectRows(g, tm, pargs[idx], site, aargs[idx], caller_env, env, depth + 1);
            }
        }
    } else if pn.tag == types::Tag.array && an.tag == types::Tag.array {
        matchCoreEffectRows(g, tm, pn.a, site, an.a, caller_env, env, depth + 1);
    }
}

// A stream parameter can introduce a local forwarding closure before
// the returned lambda. Share this shape with the parameter read scan.
fn closureFactoryResult(tm: const Module&, outer: u32) -> u32, u32 {
    let suite = tm.node(outer);
    if (suite.tag == core::Tag.block_ || suite.tag == core::Tag.suite) && suite.b == 2 {
        let children = tm.children(outer);
        let local = tm.node(children[0]);
        if local.tag != core::Tag.bind || local.c != 0 || tm.node(local.b).tag != core::Tag.closure { return 0, 0; }
        return forwardingRoot(tm, children[1]), children[0];
    }
    return outer, 0;
}

// A single returned lambda, optionally passed to a partial adapter,
// constructs closures without running either body. Their capture facts
// dominate the caller after inlining. A saturated adapter could run effects
// or choose a result.
fn returnedClosureRoot(g: Generator&, tm: const Module&, body: const core::Body&, direct: Vals) -> u32 {
    let outer = forwardingRoot(tm, body.root);
    let root, setup = closureFactoryResult(tm, outer);
    if root == 0 { return 0; }
    var bound: u32 = 0;
    if setup != 0 {
        let local = tm.node(setup);
        if !plainFactoryCaptures(g, tm, tm.bodyParameters(body), direct, local.b, []) { return 0; }
        bound = local.a;
    }
    if bound != 0 && localRef(tm, root) == bound { return outer; }
    let n = tm.node(root);
    var closure = root;
    if n.tag != core::Tag.closure {
        // A typed helper can return a partial adapter with both a
        // mapper and the local source, as in xs |> iter.map (func ...).
        // Keep both closures visible only when the call is unsaturated.
        var adapter_head = n;
        var supplied: i64 = 1;
        if bound != 0 && n.tag == core::Tag.apply && localRef(tm, n.b) == bound {
            adapter_head = tm.node(n.a);
            supplied = 2;
        }
        if adapter_head.tag != core::Tag.apply || tm.node(adapter_head.a).tag != core::Tag.reference ||
            tm.node(adapter_head.b).tag != core::Tag.closure { return 0; }
        let target = g.resolve(tm, tm.reference(adapter_head.a));
        if !g.hasUnit(target.unit) || target.binding == 0 || requiresEvidence(g, target) { return 0; }
        let am .= g.units[target.unit - 1];
        let adapter .= am.body(target.binding);
        if !adapter || !adapter.is_function || am.bodyParameters(adapter).len <= supplied { return 0; }
        closure = adapter_head.b;
    }
    if !plainFactoryCaptures(g, tm, tm.bodyParameters(body), direct, closure, [bound]) { return 0; }
    return outer;
}

// A direct tuple can hold named functions or capture-free lambdas.
// Evaluate a literal or nullary initializer in place, before the callbacks.
// Each lambda keeps the enclosing evidence context.
fn literalClosureTuple(m: const Module&, body: const core::Body&) -> u32 {
    let root = forwardingRoot(m, body.root);
    if m.node(root).tag != core::Tag.product { return 0; }
    var found = false;
    for field, at in m.children(root) {
        let n = m.node(field);
        if n.tag == core::Tag.reference {
            let ref_ = m.reference(field);
            if ref_.unit != 0 && ref_.unit != m.unit { return 0; }
            let target .= m.body(ref_.binding);
            if !target || !target.is_function { return 0; }
            found = true;
            continue;
        }
        if at == 0 && (n.tag == core::Tag.call || n.tag == core::Tag.contract_method) &&
            m.children(field).len == 1 && m.node(m.children(field)[0]).tag == core::Tag.constant { continue; }
        if n.tag == core::Tag.constant || (n.tag == core::Tag.construct && n.b == 0) { continue; }
        if n.tag != core::Tag.closure || m.closureCaptures(field).len != 0 { return 0; }
        found = true;
    }
    if !found { return 0; }
    return root;
}

// Boxing a wide tuple hides known closures behind memory loads. Fuse a
// literal with its sole unpack when the entire call type is already known.
// boxedTupleLiteral excludes fields that need a storage snapshot.
fn splitTupleFactory(g: Generator&, f: Fn&, target: BindingRef, id: u32, arg: u32) -> u32, Ty {
    if g.s.replaying || f.inline_depth >= 20 || f.worker_spec >= 0 || !g.hasUnit(target.unit) { return 0, 0; }
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body || !body.is_function || body.exported || tm.bodyParameters(body).len != 1 ||
        tm.binding(target.binding).capability_parameters.inline_hint != ast::compiler_hint_inline ||
        !boxedTupleLiteral(g, f, arg) || evidenceContext(g, f, target, id) != 0 { return 0, 0; }
    let m .= g.units[f.unit - 1];
    let ty, known = lowerInEnv(g, m, m.call(id).callee_type, f.env);
    if !known || tagOf(g, ty) != wasmty::Tag.function { return 0, 0; }
    let arrow = g.types.node(ty);
    let input, ok = lowerInEnv(g, m, m.typeOf(arg), f.env);
    if !ok || arrow.a != input || tagOf(g, arrow.b) != wasmty::Tag.tuple { return 0, 0; }
    return returnedTupleRoot(g, tm, body, input, true), ty;
}

fn returnedColumns(g: Generator&, m: const Module&, root: u32, param: u32, input: Ty) -> u32 {
    let stmts = m.children(root);
    let tail = forwardingRoot(m, stmts[stmts.len - 1]);
    if m.node(tail).tag != core::Tag.product { return 0; }
    var columns: i64 = 0;
    for id in stmts[..stmts.len-1] {
        let n = m.node(id);
        if n.tag != core::Tag.bind || n.c != 0 { return 0; }
        if m.node(n.b).tag == core::Tag.closure { break; }
        if tagOf(g, input) != wasmty::Tag.tuple || g.types.tupleItems(input).len == 0 { return 0; }
        let index, _, _, ref_ = m.tupleColumn(n.b);
        if index < 0 || localRef(m, ref_) != param { return 0; }
        for row in g.types.tupleItems(input) {
            if tagOf(g, row) != wasmty::Tag.tuple || index >= g.types.tupleItems(row).len { return 0; }
        }
        columns += 1;
    }
    // A small factory can also bind its callbacks directly, capturing
    // just the scalar parameter (for example a stopping threshold).
    if columns == 0 {
        if input != wasmty::unit && !isScalarTag(tagOf(g, input)) { return 0; }
    } else if columns == stmts.len - 1 || bindingUses(g, m, param) != columns { return 0; }
    for id in stmts[columns..stmts.len-1] {
        let n = m.node(id);
        if n.tag != core::Tag.bind || n.c != 0 || m.node(n.b).tag != core::Tag.closure { return 0; }
        for capture in m.closureCaptures(n.b) {
            if columns == 0 && capture == param { continue; }
            var known = false;
            for init in stmts[..columns] {
                let col = m.node(init);
                if col.a != capture { continue; }
                let index, _, value, _ = m.tupleColumn(col.b);
                if m.node(value).tag != core::Tag.reference { return 0; }
                for row in g.types.tupleItems(input) {
                    if tagOf(g, g.types.tupleItems(row)[index]) != wasmty::Tag.function { return 0; }
                }
                known = true;
            }
            if !known { return 0; }
        }
    }
    for item in m.children(tail) {
        if columns == 0 {
            let field = m.node(item);
            if field.tag == core::Tag.constant { continue; }
            if field.tag == core::Tag.closure && m.closureCaptures(item).len == 0 { continue; }
        }
        let binding = localRef(m, item);
        var known = false;
        for id in stmts[..stmts.len-1] { if m.node(id).a == binding { known = true; } }
        if !known { return 0; }
    }
    return root;
}

recursive fn inlineColumn(g: Generator&, f: Fn&, id: u32, param: u32, fields: Vals) -> Error {
    let m .= g.units[f.unit - 1];
    let col = m.node(id);
    let index, name, value, _ = m.tupleColumn(col.b);
    let n = m.node(col.b);
    let field = m.node(m.children(n.b)[0]).b;
    let input, terr = lower(g, f, m.typeOf(m.node(field).a), id);
    if terr != Error.none { return terr; }
    let result, rerr = lower(g, f, n.ty, id);
    if rerr != Error.none { return rerr; }
    let output = g.reserveVals(g.types.tupleItems(input).len);
    let saved = f.env;
    for i in 0..(output.len as i64) {
        var row = Val {};
        if fields.len != 0 { row = g.s.vals[fields.start+i]; }
        else {
            let tuple, ok = bindGet(g, f, param);
            if !ok { return g.fail(m, id, "missing tuple input"); }
            let v, err = tupleItem(g, f, tuple, i, id);
            if err != Error.none { return err; }
            row = v;
        }
        let v, err = tupleItem(g, f, row, index, id);
        if err != Error.none { return err; }
        if m.node(value).tag == core::Tag.reference {
            g.s.vals[output.start+i] = v;
            continue;
        }
        f.env = saved;
        g.types.match_(m, m.typeOf(field), row.ty, f.env);
        bindPut(g, f, name, v);
        let item, ierr = expr(g, f, value);
        if ierr != Error.none { return ierr; }
        g.s.vals[output.start+i] = item;
    }
    f.env = saved;
    let packed, err = packProduct(g, f, col.b, result, output);
    if err == Error.none { bindPut(g, f, col.a, packed); }
    return err;
}

// An inline factory can unpack callbacks, build a seed and return the new
// closures alongside it. Keep their original locals only when every result
// is defined unconditionally and the captures come from the input tuple.
fn returnedTupleRoot(g: Generator&, m: const Module&, body: const core::Body&, input: Ty, split: bool = false) -> u32 {
    let root = forwardingRoot(m, body.root);
    let suite = m.node(root);
    if suite.tag != core::Tag.block_ && suite.tag != core::Tag.suite { return 0; }
    let stmts = m.children(root);
    if stmts.len < 2 || stmts.len > 8 { return 0; }
    let unpack = m.node(stmts[0]);
    if unpack.tag == core::Tag.bind { return returnedColumns(g, m, root, m.bodyParameters(body)[0].binding, input); }
    if split && bindingUses(g, m, m.bodyParameters(body)[0].binding) != 1 { return 0; }
    if unpack.tag != core::Tag.pattern_bind || unpack.c != 0 ||
        localRef(m, unpack.b) != m.bodyParameters(body)[0].binding ||
        m.pattern(unpack.a).tag != core::PatternTag.product || !isIrrefutableSubpat(m, unpack.a) { return 0; }
    let result = forwardingRoot(m, stmts[stmts.len - 1]);
    if m.node(result).tag != core::Tag.product { return 0; }
    let fields = m.children(result);
    if fields.len != stmts.len - 2 { return 0; }
    var has_closure = false;
    for field, at in fields {
        let local = m.node(stmts[at + 1]);
        if local.tag != core::Tag.bind || local.c != 0 || localRef(m, field) != local.a { return 0; }
        let init = m.node(local.b);
        if init.tag == core::Tag.closure {
            let captures = m.closureCaptures(local.b);
            if captures.len > wasmty::box_words { return 0; }
            for binding in captures {
                if !tupleCallback(g, m, unpack.a, input, binding) { return 0; }
            }
            has_closure = true;
        } else if at == 0 && init.tag == core::Tag.product {
            // A seed may wrap each input in a direct call. No nested
            // control flow or callback construction in its arguments.
            for item in m.children(local.b) {
                if localRef(m, item) != 0 { continue; }
                if m.node(item).tag != core::Tag.call { return 0; }
                let args = m.call(item).arguments;
                if args.len != 1 || localRef(m, args[0]) == 0 { return 0; }
            }
        } else { return 0; }
    }
    return if has_closure { root } else { 0 };
}

// Follow the irrefutable pattern and the concrete argument in lockstep.
// A matching function field is a caller value, never a local cell or view.
recursive fn tupleCallback(g: const Generator&, m: const Module&, pat: u32, ty: Ty, binding: u32) -> bool {
    let p = m.pattern(pat);
    if p.tag == core::PatternTag.bind { return p.a == binding && g.types.node(ty).tag == wasmty::Tag.function; }
    if p.tag != core::PatternTag.product || g.types.node(ty).tag != wasmty::Tag.tuple { return false; }
    let parts = m.patternChildren(pat);
    let items = g.types.tupleItems(ty);
    if parts.len != items.len { return false; }
    for child, at in parts {
        if tupleCallback(g, m, child, items[at], binding) { return true; }
    }
    return false;
}

// (state -> item -> Step state) -> state -> Step state
fn isStreamType(g: Generator&, ty: Ty) -> bool {
    if tagOf(g, ty) != wasmty::Tag.function { return false; }
    let stream = g.types.node(ty);
    if tagOf(g, stream.a) != wasmty::Tag.function || tagOf(g, stream.b) != wasmty::Tag.function { return false; }
    let push = g.types.node(stream.a);
    let drive = g.types.node(stream.b);
    if push.a != drive.a || tagOf(g, push.b) != wasmty::Tag.function ||
        g.types.node(push.b).b != drive.b || g.types.stepPayload(drive.b) != drive.a { return false; }
    return true;
}

// A single exit needs no join. Keep the concrete closures and their
// captured locals available after the inlined block closes.
fn forwardFactoryResult(g: Generator&, f: Fn&, slot: u32, exit: u32, start: i64, value: Val) {
    for i in start..f.known_closures_len {
        f.known_closures[i].depth = exit - 1;
    }
    g.s.slots[slot] = emit::Slot { true, value };
}

// A helper returning a push stream can hide a partial map/take/skip behind
// a call boundary. Keep the actual result and captures of a straight-line
// construction in the caller. This is not a purity proof: all calls still
// run in order, and the callback walk separately proves what may be skipped.
fn returnedStreamRoot(g: Generator&, m: const Module&, body: const core::Body&, direct: Vals, after: Ty) -> u32 {
    if !isStreamType(g, after) { return 0; }
    let params = m.bodyParameters(body);
    let root = forwardingRoot(m, body.root);
    let n = m.node(root);
    var tail = root;
    // A stream parameter is bound once at entry. A producer can close
    // over several such inputs, all of which dominate its construction.
    var bound: u32[8] = [0; 8];
    var count: i64 = 0;
    var budget: i64 = 32;
    if n.tag == core::Tag.block_ || n.tag == core::Tag.suite {
        let stmts = m.children(root);
        if stmts.len < 2 || stmts.len > 8 { return 0; }
        for i in 0..(stmts.len - 1) {
            let local = m.node(stmts[i]);
            if local.tag != core::Tag.bind || local.c != 0 ||
                !streamConstruction(g, m, params, direct, local.b, bound[0..count], budget) { return 0; }
            bound[count] = local.a;
            count += 1;
        }
        tail = forwardingRoot(m, stmts[stmts.len - 1]);
    }
    if !streamConstruction(g, m, params, direct, tail, bound[0..count], budget) { return 0; }
    return root;
}

recursive fn streamConstruction(g: Generator&, m: const Module&, params: const core::Parameter[:], direct: Vals,
    id: u32, bound: const u32[:], budget: i64&) -> bool {
    if id == 0 || budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        reference, constant => { return true; },
        closure => { return plainFactoryCaptures(g, m, params, direct, id, bound); },
        project => { return streamConstruction(g, m, params, direct, n.a, bound, budget); },
        apply, scalar => {
            return streamConstruction(g, m, params, direct, n.a, bound, budget) &&
                (n.b == 0 || streamConstruction(g, m, params, direct, n.b, bound, budget));
        },
        call => {
            for arg in m.call(id).arguments {
                if !streamConstruction(g, m, params, direct, arg, bound, budget) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}

fn plainFactoryCaptures(g: Generator&, tm: const Module&, params: const core::Parameter[:], direct: Vals, closure: u32, bound: const u32[:]) -> bool {
    let captures = tm.closureCaptures(closure);
    if captures.len > 8 { return false; }
    for binding in captures {
        var found = false;
        for local in bound {
            if binding == local { found = true; break; }
        }
        if found { continue; }
        for param, at in params {
            if param.binding != binding { continue; }
            let ty = g.s.vals[direct.start + at].ty;
            if !lambdaPlainCapture(g, ty, 0, true) { return false; }
            found = true;
            break;
        }
        if !found { return false; }
    }
    return true;
}

// Follow the first evaluated expression through scalar readers. A read
// after a branch is insufficient: the caller may never touch the view.
recursive fn startsWithViewRead(g: Generator&, m: const Module&, id: u32, param: u32, left: i64) -> bool {
    if id == 0 || left == 0 || param == 0 { return false; }
    let n = m.node(id);
    match n.tag {
        block_, suite => {
            let ch = m.children(id);
            return ch.len > 0 && startsWithViewRead(g, m, ch[0], param, left - 1);
        },
        bind => { return startsWithViewRead(g, m, n.b, param, left - 1); },
        return_, scalar => { return startsWithViewRead(g, m, n.a, param, left - 1); },
        call => {
            let call = m.call(id);
            if call.arguments.len == 0 { return false; }
            let first = call.arguments[0];
            if localRef(m, first) != param { return startsWithViewRead(g, m, first, param, left - 1); }
            let target = g.resolve(m, call.target);
            if !g.hasUnit(target.unit) { return false; }
            let tm .= g.units[target.unit - 1];
            let body .= tm.body(target.binding);
            if !body || !body.is_function || tm.bodyParameters(body).len != call.arguments.len { return false; }
            return startsWithViewRead(g, tm, body.root, tm.bodyParameters(body)[0].binding, left - 1);
        },
        apply, storage, array_op => {
            let read, view, _ = matchArrayGetOrAt(g, m, id);
            return read && localRef(m, view) == param;
        },
        _ => { return false; },
    }
}

// A saturated three-argument visitor avoids two intermediate closures.
// Reserve extra contexts only for small consumers and forwarding helpers
// with one known function. This never changes the dynamic dispatch limit.
fn smallVisitorContext(g: Generator&, m: const Module&, body: const core::Body&, direct: Vals, spec: const emit::CallSpec&) -> bool {
    if spec.len != 1 || spec.constants_len != 0 || spec.handlers_len != 0 ||
        spec.effect_vars_len != 0 || spec.host_ro_mask != 0 || spec.guest_view_mask != 0 ||
        body.scheme.variables.len != 0 || body.scheme.obligations.len != 0 { return false; }
    let slot = spec.slots[0];
    if slot.kind != 1 || slot.cap_count != 0 || slot.word_off != 0 || !g.hasUnit(slot.unit) { return false; }
    let arg = g.s.vals[direct.start + (slot.param_idx as i64)];
    if arg.len != 2 || arg.ty != slot.full_ty || tagOf(g, arg.ty) != wasmty::Tag.function { return false; }
    let vm .= g.units[slot.unit - 1];
    let visitor .= vm.body(slot.id);
    if !visitor || !visitor.is_function || vm.bodyParameters(visitor).len < 3 ||
        (vm.binding(slot.id).capability_parameters.own & 1) == 0 { return false; }
    var nodes: i64 = 0;
    countAstNodesBounded(m, body.root, nodes, 257);
    return nodes <= 256;
}

// A return summary describes the handle, never its current base or length.
// Nonnegative values are parameter indices. Only an actual allocation
// confers writable authority without a writable input.
let owner_unknown: i64 = -1;
let owner_fresh: i64 = -2;
let owner_unset: i64 = -3;
fn ownerEnvGet(env_b: const u32[64]&, env_o: const i64[64]&, env_len: i64, b: u32) -> i64 {
    var i = env_len;
    while i > 0 {
        i -= 1;
        if env_b[i] == b { return env_o[i]; }
    }
    return owner_unknown;
}
fn ownerEnvSet(env_b: u32[64]&, env_o: i64[64]&, env_len: i64&, b: u32, orig: i64) {
    if b == 0 { return; }
    for i in 0..env_len {
        if env_b[i] == b { env_o[i] = orig; return; }
    }
    if env_len < 64 {
        env_b[env_len] = b;
        env_o[env_len] = orig;
        env_len += 1;
    }
}
fn ownerEnvJoin(a: i64, b: i64) -> i64 {
    if a == owner_unset { return b; }
    if b == owner_unset { return a; }
    if a == b { return a; }
    return owner_unknown;
}
// Walks statements updating local owner origins and intersecting any early
// function returns (`return_` with `c == 0`). Returns `false` if an opaque
// region or targeted return is encountered.
recursive fn scanOwnerBreaks(g: Generator&, m: const Module&, params: const core::Parameter[:],
    loop_id: u32, carry_at: i64, want: i64, id: u32,
    env_b: u32[64]&, env_o: i64[64]&, env_len: i64&,
    early: i64&, budget: i64&, depth: i64) -> bool {
    if id == 0 { return true; }
    if depth > 48 || budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        block_, suite => {
            if n.tag == core::Tag.block_ && n.c == 1 { return false; }
            let saved = env_len;
            for child in m.children(id) {
                if !scanOwnerBreaks(g, m, params, loop_id, carry_at, want, child, env_b, env_o, env_len, early, budget, depth + 1) {
                    env_len = saved;
                    return false;
                }
            }
            return true;
        },
        bind => {
            if !scanOwnerBreaks(g, m, params, loop_id, carry_at, want, n.b, env_b, env_o, env_len, early, budget, depth + 1) { return false; }
            let orig = ownerReturnIn(g, m, params, n.b, env_b, env_o, env_len, early, budget, depth + 1);
            ownerEnvSet(env_b, env_o, env_len, n.a, orig);
            return true;
        },
        pattern_bind => {
            if n.c != 0 { return false; }
            if !scanOwnerBreaks(g, m, params, loop_id, carry_at, want, n.b, env_b, env_o, env_len, early, budget, depth + 1) { return false; }
            if m.pattern(n.a).tag == core::PatternTag.bind {
                let orig = ownerReturnIn(g, m, params, n.b, env_b, env_o, env_len, early, budget, depth + 1);
                ownerEnvSet(env_b, env_o, env_len, m.pattern(n.a).a, orig);
            }
            return true;
        },
        if_stmt, if_value => {
            if !scanOwnerBreaks(g, m, params, loop_id, carry_at, want, n.a, env_b, env_o, env_len, early, budget, depth + 1) { return false; }
            var tb = env_b; var to = env_o; var tlen = env_len;
            if !scanOwnerBreaks(g, m, params, loop_id, carry_at, want, n.b, tb, to, tlen, early, budget, depth + 1) { return false; }
            var eb = env_b; var eo = env_o; var elen = env_len;
            if n.c != 0 && !scanOwnerBreaks(g, m, params, loop_id, carry_at, want, n.c, eb, eo, elen, early, budget, depth + 1) { return false; }
            for merge in m.branchMerges(id) {
                let lv = ownerEnvGet(tb, to, tlen, merge.then_binding);
                let rv = ownerEnvGet(eb, eo, elen, merge.else_binding);
                if lv != owner_unknown && lv == rv {
                    ownerEnvSet(env_b, env_o, env_len, merge.result, lv);
                }
            }
            return true;
        },
        match_ => {
            for inp in m.matchInputs(id) {
                if !scanOwnerBreaks(g, m, params, loop_id, carry_at, want, inp, env_b, env_o, env_len, early, budget, depth + 1) { return false; }
            }
            let arms = m.matchArms(id);
            var a0b = env_b; var a0o = env_o; var a0len = env_len;
            var a1b = env_b; var a1o = env_o; var a1len = env_len;
            for arm, ai in arms {
                var ab = env_b; var ao = env_o; var alen = env_len;
                if arm.guard_ != 0 && !scanOwnerBreaks(g, m, params, loop_id, carry_at, want, arm.guard_, ab, ao, alen, early, budget, depth + 1) { return false; }
                if !scanOwnerBreaks(g, m, params, loop_id, carry_at, want, arm.body, ab, ao, alen, early, budget, depth + 1) { return false; }
                if ai == 0 { a0b = ab; a0o = ao; a0len = alen; }
                else if ai == 1 { a1b = ab; a1o = ao; a1len = alen; }
            }
            if arms.len == 2 {
                for merge in m.branchMerges(id) {
                    let lv = ownerEnvGet(a0b, a0o, a0len, merge.then_binding);
                    let rv = ownerEnvGet(a1b, a1o, a1len, merge.else_binding);
                    if lv != owner_unknown && lv == rv {
                        ownerEnvSet(env_b, env_o, env_len, merge.result, lv);
                    }
                }
            }
            return true;
        },
        loop_ => {
            let info = m.loopInfo(id);
            if !scanOwnerBreaks(g, m, params, loop_id, carry_at, want, info.first, env_b, env_o, env_len, early, budget, depth + 1) ||
                !scanOwnerBreaks(g, m, params, loop_id, carry_at, want, info.end, env_b, env_o, env_len, early, budget, depth + 1) { return false; }
            var lb = env_b; var lo = env_o; var llen = env_len;
            let carries = m.loopCarries(id);
            var inc_origs: i64[16] = [owner_unknown; 16];
            for carry, ci in carries {
                if ci >= 16 { break; }
                let orig = ownerEnvGet(env_b, env_o, env_len, carry.incoming);
                inc_origs[ci] = orig;
                if orig != owner_unknown { ownerEnvSet(lb, lo, llen, carry.iteration, orig); }
            }
            if !scanOwnerBreaks(g, m, params, loop_id, carry_at, want, info.body, lb, lo, llen, early, budget, depth + 1) { return false; }
            for carry, ci in carries {
                if ci >= 16 { break; }
                let orig = inc_origs[ci];
                if orig == owner_unknown { continue; }
                let back_ok = carry.backedge == 0 || carry.backedge == carry.iteration ||
                    ownerEnvGet(lb, lo, llen, carry.backedge) == orig;
                if !back_ok { continue; }
                var cb = env_b; var co = env_o; var clen = env_len;
                for c2, c2i in carries {
                    if c2i < 16 && inc_origs[c2i] != owner_unknown { ownerEnvSet(cb, co, clen, c2.iteration, inc_origs[c2i]); }
                }
                var break_early = early;
                if scanOwnerBreaks(g, m, params, id, ci, orig, info.body, cb, co, clen, break_early, budget, depth + 1) {
                    early = break_early;
                    ownerEnvSet(env_b, env_o, env_len, carry.outgoing, orig);
                }
            }
            return true;
        },
        break_ => {
            let vals = m.breakValues(id);
            for child in vals {
                if !scanOwnerBreaks(g, m, params, loop_id, carry_at, want, child, env_b, env_o, env_len, early, budget, depth + 1) { return false; }
            }
            if loop_id != 0 && n.a == loop_id {
                if carry_at >= vals.len { return false; }
                let got = ownerReturnIn(g, m, params, vals[carry_at], env_b, env_o, env_len, early, budget, depth + 1);
                if got != want { return false; }
            }
            return true;
        },
        return_ => {
            if n.c != 0 { return false; }
            let rv = ownerReturnIn(g, m, params, n.a, env_b, env_o, env_len, early, budget, depth + 1);
            early = ownerEnvJoin(early, rv);
            return early != owner_unknown;
        },
        product, record, array, array_op, storage => {
            for child in m.children(id) {
                if !scanOwnerBreaks(g, m, params, loop_id, carry_at, want, child, env_b, env_o, env_len, early, budget, depth + 1) { return false; }
            }
            return true;
        },
        construct => { return scanOwnerBreaks(g, m, params, loop_id, carry_at, want, n.b, env_b, env_o, env_len, early, budget, depth + 1); },
        project => { return scanOwnerBreaks(g, m, params, loop_id, carry_at, want, n.a, env_b, env_o, env_len, early, budget, depth + 1); },
        scalar, logical, apply, associated => {
            return scanOwnerBreaks(g, m, params, loop_id, carry_at, want, n.a, env_b, env_o, env_len, early, budget, depth + 1) &&
                scanOwnerBreaks(g, m, params, loop_id, carry_at, want, n.b, env_b, env_o, env_len, early, budget, depth + 1);
        },
        call => {
            for arg in m.call(id).arguments {
                if !scanOwnerBreaks(g, m, params, loop_id, carry_at, want, arg, env_b, env_o, env_len, early, budget, depth + 1) { return false; }
            }
            return true;
        },
        update => {
            for sel in m.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index &&
                    !scanOwnerBreaks(g, m, params, loop_id, carry_at, want, sel.index, env_b, env_o, env_len, early, budget, depth + 1) { return false; }
            }
            let info = m.updateInfo(id);
            return scanOwnerBreaks(g, m, params, loop_id, carry_at, want, info.root, env_b, env_o, env_len, early, budget, depth + 1) &&
                scanOwnerBreaks(g, m, params, loop_id, carry_at, want, info.value, env_b, env_o, env_len, early, budget, depth + 1);
        },
        constant, reference, panic, closure, result_associated, invalid => { return true; },
        _ => { return false; },
    }
}
recursive fn ownerReturnIn(g: Generator&, m: const Module&, params: const core::Parameter[:],
    id: u32, env_b: u32[64]&, env_o: i64[64]&, env_len: i64&,
    early: i64&, budget: i64&, depth: i64) -> i64 {
    if id == 0 || depth > 48 || budget <= 0 { return owner_unknown; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        return_ => {
            if n.c != 0 { return owner_unknown; }
            return ownerReturnIn(g, m, params, n.a, env_b, env_o, env_len, early, budget, depth + 1);
        },
        block_, suite => {
            if n.tag == core::Tag.block_ && n.c == 1 { return owner_unknown; }
            let ch = m.children(id);
            if ch.len == 0 { return owner_unknown; }
            var lb = env_b; var lo = env_o; var llen = env_len;
            if n.tag == core::Tag.block_ && n.c == 2 {
                // Ordinary `do:` / comprehension block: local `return_` targeting `id`
                // exits only this block, not the enclosing function.
                var local_early = owner_unset;
                for i in 0..(ch.len - 1) {
                    if returnsEarlyOrRegion(m, ch[i], false, budget, 0) { return owner_unknown; }
                    if !scanOwnerBreaks(g, m, params, 0, 0, owner_unknown, ch[i], lb, lo, llen, local_early, budget, depth + 1) {
                        return owner_unknown;
                    }
                }
                let tail = ownerReturnIn(g, m, params, ch[ch.len - 1], lb, lo, llen, local_early, budget, depth + 1);
                if tail == owner_unknown { return owner_unknown; }
                return ownerEnvJoin(local_early, tail);
            }
            for i in 0..(ch.len - 1) {
                if !scanOwnerBreaks(g, m, params, 0, 0, owner_unknown, ch[i], lb, lo, llen, early, budget, depth + 1) {
                    return owner_unknown;
                }
            }
            return ownerReturnIn(g, m, params, ch[ch.len - 1], lb, lo, llen, early, budget, depth + 1);
        },
        if_value, if_stmt => {
            if n.c == 0 { return owner_unknown; }
            var cb = env_b; var co = env_o; var clen = env_len;
            if !scanOwnerBreaks(g, m, params, 0, 0, owner_unknown, n.a, cb, co, clen, early, budget, depth + 1) { return owner_unknown; }
            let a = ownerReturnIn(g, m, params, n.b, cb, co, clen, early, budget, depth + 1);
            if a == owner_unknown { return owner_unknown; }
            let b = ownerReturnIn(g, m, params, n.c, cb, co, clen, early, budget, depth + 1);
            if b != a { return owner_unknown; }
            return a;
        },
        match_ => {
            var cb = env_b; var co = env_o; var clen = env_len;
            for input in m.matchInputs(id) {
                if !scanOwnerBreaks(g, m, params, 0, 0, owner_unknown, input, cb, co, clen, early, budget, depth + 1) { return owner_unknown; }
            }
            var result = owner_unknown;
            for arm in m.matchArms(id) {
                if arm.guard_ != 0 { return owner_unknown; }
                let a = ownerReturnIn(g, m, params, arm.body, cb, co, clen, early, budget, depth + 1);
                if a == owner_unknown || (result != owner_unknown && result != a) { return owner_unknown; }
                result = a;
            }
            return result;
        },
        reference => {
            let b = localRef(m, id);
            if b == 0 || squid_check_storage_types::isShared(m.types, m.typeOf(id)) { return owner_unknown; }
            let mapped = ownerEnvGet(env_b, env_o, env_len, b);
            if mapped != owner_unknown { return mapped; }
            for p, at in params { if p.binding == b { return at; } }
        },
        array, spark, array_op, storage, update => {
            if returnsEarlyOrRegion(m, id, false, budget) { return owner_unknown; }
            if n.tag == core::Tag.array { return owner_fresh; }
            if n.tag == core::Tag.spark { return if m.sparkInfo(id).combine == 0 { owner_fresh } else { owner_unknown }; }
            if n.tag == core::Tag.update {
                let selectors = m.updateSelectors(id);
                let path = m.updatePath(id);
                let uinfo = m.updateInfo(id);
                if selectors.len == 0 && path.len == 0 {
                    if uinfo.value == 0 { return owner_unknown; }
                    if uinfo.self_binding != 0 {
                        let root_orig = ownerReturnIn(g, m, params, uinfo.root, env_b, env_o, env_len, early, budget, depth + 1);
                        var sb = env_b; var so = env_o; var slen = env_len;
                        ownerEnvSet(sb, so, slen, uinfo.self_binding, root_orig);
                        return ownerReturnIn(g, m, params, uinfo.value, sb, so, slen, early, budget, depth + 1);
                    }
                    return ownerReturnIn(g, m, params, uinfo.value, env_b, env_o, env_len, early, budget, depth + 1);
                }
                if selectors.len != 0 && selectors[0].kind == core::UpdateKind.index {
                    return ownerReturnIn(g, m, params, uinfo.root, env_b, env_o, env_len, early, budget, depth + 1);
                }
                var has_idx = false;
                for sel in selectors { if sel.kind == core::UpdateKind.index { has_idx = true; break; } }
                if has_idx || isCoreScalar(m, uinfo.value) {
                    return ownerReturnIn(g, m, params, uinfo.root, env_b, env_o, env_len, early, budget, depth + 1);
                }
                if uinfo.self_binding != 0 {
                    let root_orig = ownerReturnIn(g, m, params, uinfo.root, env_b, env_o, env_len, early, budget, depth + 1);
                    if root_orig >= 0 {
                        var sb = env_b; var so = env_o; var slen = env_len;
                        let sentinel: i64 = 100000;
                        ownerEnvSet(sb, so, slen, uinfo.self_binding, sentinel);
                        var dummy_early = owner_unset;
                        if ownerReturnIn(g, m, params, uinfo.value, sb, so, slen, dummy_early, budget, depth + 1) == sentinel {
                            return root_orig;
                        }
                    }
                }
                return owner_unknown;
            }
            if n.tag == core::Tag.array_op {
                if freshArrayOperation(m.arrayOperation(id)) { return owner_fresh; }
                if !isDirectArraySimdStoreOp(m.arrayOperation(id)) { return owner_unknown; }
            } else {
                let kind, err = ops::opFromCode(n.c);
                if err != squid_error::Error.none { return owner_unknown; }
                if kind == ops::Op.copy || kind == ops::Op.with_capacity || kind == ops::Op.indices { return owner_fresh; }
                if kind != ops::Op.push && kind != ops::Op.push_sized && kind != ops::Op.reserve &&
                    kind != ops::Op.extend && kind != ops::Op.truncate && kind != ops::Op.swap { return owner_unknown; }
            }
            let ch = m.children(id);
            if ch.len != 0 { return ownerReturnIn(g, m, params, ch[0], env_b, env_o, env_len, early, budget, depth + 1); }
        },
        call => {
            if returnsEarlyOrRegion(m, id, false, budget) { return owner_unknown; }
            let call = m.call(id);
            if call.target.binding == 0 { return owner_unknown; }
            let target = g.resolve(m, call.target);
            if !g.hasUnit(target.unit) || target.binding == 0 { return owner_unknown; }
            let tm .= g.units[target.unit - 1];
            let body .= tm.body(target.binding);
            if !body || !body.is_function || body.runtime || body.exported { return owner_unknown; }
            let args = tm.bodyParameters(body);
            if args.len != call.arguments.len || !coreCallTypeIsPure(tm, body.scheme.root, args.len) { return owner_unknown; }
            g.recordInlined(target.unit, target.binding);
            let which = ownerReturn(g, tm, args, body.root, budget, depth + 1);
            if which < 0 { return which; }
            return ownerReturnIn(g, m, params, call.arguments[which], env_b, env_o, env_len, early, budget, depth + 1);
        },
        _ => {},
    }
    return owner_unknown;
}
recursive fn ownerReturn(g: Generator&, m: const Module&, params: const core::Parameter[:],
    id: u32, budget: i64&, depth: i64) -> i64 {
    var env_b: u32[64] = [0; 64];
    var env_o: i64[64] = [owner_unknown; 64];
    var env_len: i64 = 0;
    for p, at in params {
        if env_len < 64 && p.binding != 0 {
            env_b[env_len] = p.binding;
            env_o[env_len] = at;
            env_len += 1;
        }
    }
    var early = owner_unset;
    let tail = ownerReturnIn(g, m, params, id, env_b, env_o, env_len, early, budget, depth);
    if tail == owner_unknown { return owner_unknown; }
    return ownerEnvJoin(early, tail);
}
fn summarizeOwnerReturn(g: Generator&, target: BindingRef, arity: i64) -> i64 {
    if !g.hasUnit(target.unit) { return owner_unknown; }
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body || !body.is_function || body.runtime || body.exported { return owner_unknown; }
    let params = tm.bodyParameters(body);
    if params.len != arity || !coreCallTypeIsPure(tm, body.scheme.root, arity) { return owner_unknown; }
    var budget: i64 = 512;
    let which = ownerReturn(g, tm, params, body.root, budget, 0);
    if which != owner_unknown { g.recordInlined(target.unit, target.binding); }
    return which;
}
// Mark every unboxed non-frozen array leaf of `ty` as passed through from `param_idx` at its matching word offset.
recursive fn markAggregatePassThrough(g: Generator&, ty: Ty, base_off: u32, param_idx: i8,
    pass_param: i8[64]&, pass_word: i8[64]&, depth: i64 = 0) {
    if depth > 8 || base_off >= 64 { return; }
    let shape = g.types.node(ty);
    if shape.tag == wasmty::Tag.array && !g.types.arrayFrozen(ty) {
        pass_param[base_off] = param_idx;
        pass_word[base_off] = base_off as i8;
        return;
    }
    let boxed, berr = g.types.boxed(ty);
    if berr != Error.none || boxed { return; }
    if shape.tag == wasmty::Tag.nominal {
        let cases, cerr = g.types.variants(ty);
        if cerr != Error.none || cases.len != 1 { return; }
        markAggregatePassThrough(g, g.types.variant_payloads[cases.payloads], base_off, param_idx, pass_param, pass_word, depth + 1);
    } else if shape.tag == wasmty::Tag.record {
        var off = base_off;
        for i in 0..(shape.b as i64) {
            let fty = g.types.recordField(ty, i).ty;
            let lay, lerr = g.types.layout(fty);
            if lerr != Error.none { return; }
            if lay.len >= 2 { markAggregatePassThrough(g, fty, off, param_idx, pass_param, pass_word, depth + 1); }
            off += lay.len as u32;
        }
    } else if shape.tag == wasmty::Tag.tuple {
        var off = base_off;
        for i in 0..(shape.b as i64) {
            let ety = g.types.words[shape.a + i];
            let lay, lerr = g.types.layout(ety);
            if lerr != Error.none { return; }
            if lay.len >= 2 { markAggregatePassThrough(g, ety, off, param_idx, pass_param, pass_word, depth + 1); }
            off += lay.len as u32;
        }
    }
}
recursive fn flatLeafViewTy(g: Generator&, ty: Ty, target_word: u32, base_word: u32 = 0, depth: i64 = 0) -> Ty {
    if depth > 8 { return 0; }
    let shape = g.types.node(ty);
    if shape.tag == wasmty::Tag.view {
        return if base_word == target_word { ty } else { 0 };
    }
    let boxed, berr = g.types.boxed(ty);
    if berr != Error.none || boxed { return 0; }
    if shape.tag == wasmty::Tag.nominal {
        let cases, cerr = g.types.variants(ty);
        if cerr != Error.none || cases.len != 1 { return 0; }
        return flatLeafViewTy(g, g.types.variant_payloads[cases.payloads], target_word, base_word, depth + 1);
    } else if shape.tag == wasmty::Tag.record {
        var off = base_word;
        for i in 0..(shape.b as i64) {
            let fty = g.types.recordField(ty, i).ty;
            let lay, lerr = g.types.layout(fty);
            if lerr != Error.none { return 0; }
            let wlen = lay.len as u32;
            if target_word >= off && target_word < off + wlen {
                return flatLeafViewTy(g, fty, target_word, off, depth + 1);
            }
            off += wlen;
        }
    } else if shape.tag == wasmty::Tag.tuple {
        var off = base_word;
        for i in 0..(shape.b as i64) {
            let ety = g.types.words[shape.a + i];
            let lay, lerr = g.types.layout(ety);
            if lerr != Error.none { return 0; }
            let wlen = lay.len as u32;
            if target_word >= off && target_word < off + wlen {
                return flatLeafViewTy(g, ety, target_word, off, depth + 1);
            }
            off += wlen;
        }
    }
    return 0;
}

recursive fn flatLeafArrayTy(g: Generator&, ty: Ty, target_word: u32, base_word: u32 = 0, depth: i64 = 0) -> Ty {
    if depth > 8 { return 0; }
    let shape = g.types.node(ty);
    if shape.tag == wasmty::Tag.array {
        return if base_word == target_word && !g.types.arrayFrozen(ty) { ty } else { 0 };
    }
    let boxed, berr = g.types.boxed(ty);
    if berr != Error.none || boxed { return 0; }
    if shape.tag == wasmty::Tag.nominal {
        let cases, cerr = g.types.variants(ty);
        if cerr != Error.none || cases.len != 1 { return 0; }
        return flatLeafArrayTy(g, g.types.variant_payloads[cases.payloads], target_word, base_word, depth + 1);
    } else if shape.tag == wasmty::Tag.record {
        var off = base_word;
        for i in 0..(shape.b as i64) {
            let fty = g.types.recordField(ty, i).ty;
            let lay, lerr = g.types.layout(fty);
            if lerr != Error.none { return 0; }
            let wlen = lay.len as u32;
            if target_word >= off && target_word < off + wlen {
                return flatLeafArrayTy(g, fty, target_word, off, depth + 1);
            }
            off += wlen;
        }
    } else if shape.tag == wasmty::Tag.tuple {
        var off = base_word;
        for i in 0..(shape.b as i64) {
            let ety = g.types.words[shape.a + i];
            let lay, lerr = g.types.layout(ety);
            if lerr != Error.none { return 0; }
            let wlen = lay.len as u32;
            if target_word >= off && target_word < off + wlen {
                return flatLeafArrayTy(g, ety, target_word, off, depth + 1);
            }
            off += wlen;
        }
    }
    return 0;
}
// A bit names the start word of a fresh owner in an unboxed product,
// or the array ordinal in a boxed product. For a selected
// constructor, other constructors contribute no incoming path.
// Also records pass-through own parameter indices and word offsets when unboxed.
recursive fn freshResultWordsEnv(g: Generator&, m: const Module&, params: const core::Parameter[:],
    id: u32, ty: Ty, selected: u32, seen: bool&, scope: u32,
    env_b: u32[64]&, env_o: i64[64]&, env_len: i64&,
    pass_params: i8[64]&, pass_words: i8[64]&, track_pass: bool,
    budget: i64&, depth: i64) -> u64 {
    if id == 0 || depth > 48 || budget <= 0 { return 0; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        return_ => {
            if n.c != 0 { return 0; }
            return freshResultWordsEnv(g, m, params, n.a, ty, selected, seen, scope, env_b, env_o, env_len, pass_params, pass_words, track_pass, budget, depth + 1);
        },
        block_, suite => {
            if n.tag == core::Tag.block_ && n.c == 1 { return 0; }
            let ch = m.children(id);
            if ch.len == 0 { return 0; }
            var lb = env_b; var lo = env_o; var llen = env_len;
            var dummy_early = owner_unset;
            for i in 0..(ch.len - 1) {
                if returnsEarlyOrRegion(m, ch[i], false, budget) { return 0; }
                if !scanOwnerBreaks(g, m, params, 0, 0, owner_unknown, ch[i], lb, lo, llen, dummy_early, budget, depth + 1) { return 0; }
            }
            return freshResultWordsEnv(g, m, params, ch[ch.len - 1], ty, selected, seen, id, lb, lo, llen, pass_params, pass_words, track_pass, budget, depth + 1);
        },
        if_value, if_stmt => {
            if n.c == 0 || returnsEarlyOrRegion(m, n.a, false, budget) { return 0; }
            var p1 = pass_params; var w1 = pass_words;
            let yes = freshResultWordsEnv(g, m, params, n.b, ty, selected, seen, scope, env_b, env_o, env_len, p1, w1, track_pass, budget, depth + 1);
            var p2 = pass_params; var w2 = pass_words;
            let no = freshResultWordsEnv(g, m, params, n.c, ty, selected, seen, scope, env_b, env_o, env_len, p2, w2, track_pass, budget, depth + 1);
            if track_pass {
                for k in 0..64 {
                    if p1[k] >= 0 && p1[k] == p2[k] && w1[k] == w2[k] {
                        pass_params[k] = p1[k];
                        pass_words[k] = w1[k];
                    }
                }
            }
            return yes & no;
        },
        match_ => {
            for inp in m.matchInputs(id) { if returnsEarlyOrRegion(m, inp, false, budget) { return 0; } }
            var bits: u64 = 0xffffffffffffffff;
            var first_arm = true;
            var acc_p: i8[64] = [-1; 64];
            var acc_w: i8[64] = [0; 64];
            for arm in m.matchArms(id) {
                if arm.guard_ != 0 { return 0; }
                var ap: i8[64] = [-1; 64];
                var aw: i8[64] = [0; 64];
                bits = bits & freshResultWordsEnv(g, m, params, arm.body, ty, selected, seen, scope, env_b, env_o, env_len, ap, aw, track_pass, budget, depth + 1);
                if track_pass {
                    if first_arm { acc_p = ap; acc_w = aw; first_arm = false; }
                    else {
                        for k in 0..64 { if acc_p[k] != ap[k] || acc_w[k] != aw[k] { acc_p[k] = -1; } }
                    }
                }
                if bits == 0 && !track_pass { return 0; }
            }
            if track_pass && !first_arm {
                for k in 0..64 { if acc_p[k] >= 0 { pass_params[k] = acc_p[k]; pass_words[k] = acc_w[k]; } }
            }
            return bits;
        },
        reference => {
            let b = localRef(m, id);
            if b == 0 || squid_check_storage_types::isShared(m.types, m.typeOf(id)) { return 0; }
            let orig = ownerEnvGet(env_b, env_o, env_len, b);
            if orig == owner_fresh && tagOf(g, ty) == wasmty::Tag.array && !g.types.arrayFrozen(ty) { return 1; }
            if track_pass && selected == 0xffffffff && orig >= 0 && orig < 64 {
                if tagOf(g, ty) == wasmty::Tag.array && !g.types.arrayFrozen(ty) {
                    pass_params[0] = orig as i8;
                    pass_words[0] = 0;
                    return 0;
                }
                let boxed, berr = g.types.boxed(ty);
                if berr == Error.none && !boxed {
                    markAggregatePassThrough(g, ty, 0, orig as i8, pass_params, pass_words, 0);
                    return 0;
                }
            }
            if scope != 0 {
                for child in m.children(scope) {
                    let def = m.node(child);
                    if def.tag == core::Tag.bind && def.a == b {
                        return freshResultWordsEnv(g, m, params, def.b, ty, selected, seen, scope, env_b, env_o, env_len, pass_params, pass_words, track_pass, budget, depth + 1);
                    }
                }
            }
            return 0;
        },
        call => {
            if returnsEarlyOrRegion(m, id, false, budget) || squid_check_storage_types::isShared(m.types, m.typeOf(id)) { return 0; }
            let ci = m.call(id);
            if ci.target.binding == 0 { return 0; }
            let target = g.resolve(m, ci.target);
            if !g.hasUnit(target.unit) || target.binding == 0 { return 0; }
            let tm .= g.units[target.unit - 1];
            let body .= tm.body(target.binding);
            if !body || !body.is_function || body.runtime || body.exported || bodyHasAnyLentEdge(tm, body.lent_result) { return 0; }
            let cparams = tm.bodyParameters(body);
            if cparams.len != ci.arguments.len || !coreCallTypeIsPure(tm, body.scheme.root, cparams.len) { return 0; }
            var cb: u32[64] = [0; 64];
            var co: i64[64] = [owner_unknown; 64];
            var clen: i64 = 0;
            for cp, cat in cparams {
                if clen < 64 && cp.binding != 0 {
                    cb[clen] = cp.binding;
                    co[clen] = cat;
                    clen += 1;
                }
            }
            var sub_p: i8[64] = [-1; 64];
            var sub_w: i8[64] = [0; 64];
            var sub_seen = selected == 0xffffffff;
            var res = freshResultWordsEnv(g, tm, cparams, body.root, ty, selected, sub_seen, 0, cb, co, clen, sub_p, sub_w, track_pass && selected == 0xffffffff, budget, depth + 1);
            if !sub_seen { return 0; }
            if selected != 0xffffffff { seen = true; }
            if track_pass && selected == 0xffffffff {
                for k in 0..64 {
                    let pidx = sub_p[k] as i64;
                    if pidx < 0 || pidx >= ci.arguments.len { continue; }
                    var dummy_early = owner_unset;
                    let arg_orig = ownerReturnIn(g, m, params, ci.arguments[pidx], env_b, env_o, env_len, dummy_early, budget, depth + 1);
                    if arg_orig == owner_fresh && sub_w[k] == 0 {
                        res |= (1 as u64) << (k as u32);
                    } else if arg_orig >= 0 && arg_orig < 64 {
                        pass_params[k] = arg_orig as i8;
                        pass_words[k] = sub_w[k];
                    }
                }
            }
            if res != 0 || track_pass { g.recordInlined(target.unit, target.binding); }
            return res;
        },
        _ => {},
    }
    if returnsEarlyOrRegion(m, id, false, budget) || squid_check_storage_types::isShared(m.types, m.typeOf(id)) { return 0; }
    if selected != 0xffffffff {
        if n.tag != core::Tag.construct { return 0; }
        if m.constructor(n.a).tag != selected { return 0xffffffffffffffff; }
        seen = true;
        return freshResultWordsEnv(g, m, params, n.b, ty, 0xffffffff, seen, scope, env_b, env_o, env_len, pass_params, pass_words, track_pass, budget, depth + 1);
    }
    let shape = g.types.node(ty);
    if shape.tag == wasmty::Tag.array && !g.types.arrayFrozen(ty) {
        var dummy_early = owner_unset;
        let orig = ownerReturnIn(g, m, params, id, env_b, env_o, env_len, dummy_early, budget, depth);
        if orig == owner_fresh { return 1; }
        if track_pass && orig >= 0 && orig < 64 { pass_params[0] = orig as i8; pass_words[0] = 0; }
        return 0;
    }
    if n.tag == core::Tag.update && track_pass {
        let boxed, berr = g.types.boxed(ty);
        if berr == Error.none && !boxed {
            var dummy_early = owner_unset;
            let orig = ownerReturnIn(g, m, params, id, env_b, env_o, env_len, dummy_early, budget, depth);
            if orig >= 0 && orig < 64 {
                markAggregatePassThrough(g, ty, 0, orig as i8, pass_params, pass_words, 0);
                return 0;
            }
        }
    }
    if shape.tag == wasmty::Tag.nominal && n.tag == core::Tag.construct {
        let cases, err = g.types.variants(ty);
        if err != Error.none || cases.len != 1 || g.types.variant_tags[cases.tags] != m.constructor(n.a).tag { return 0; }
        return freshResultWordsEnv(g, m, params, n.b, g.types.variant_payloads[cases.payloads], 0xffffffff, seen, scope, env_b, env_o, env_len, pass_params, pass_words, track_pass, budget, depth + 1);
    }
    if (shape.tag != wasmty::Tag.record && shape.tag != wasmty::Tag.tuple) ||
        (n.tag != core::Tag.record && n.tag != core::Tag.product) { return 0; }
    let ch = m.children(id);
    let source = m.types.node(m.typeOf(id));
    let boxed, err = g.types.boxed(ty);
    if err != Error.none || ch.len != shape.b { return 0; }
    var off: u32 = 0;
    var result: u64 = 0;
    for child, i in ch {
        var pos = i;
        var field_ty: Ty = 0;
        if shape.tag == wasmty::Tag.record {
            if source.tag != types::Tag.record { return 0; }
            if n.tag == core::Tag.record { pos = m.recordDestinations(id)[i]; }
            let field = m.types.recordField(source, pos);
            if squid_check_storage_types::isShared(m.types, field.ty) { continue; }
            let name, ok = g.types.fieldNameOf(m, field.name, false);
            if !ok { return 0; }
            pos = g.types.findField(ty, name);
            if pos < 0 { return 0; }
            field_ty = g.types.recordField(ty, pos).ty;
            if !boxed {
                let word, _, werr = g.types.recordFieldWordSlice(ty, pos);
                if werr != Error.none { return 0; }
                off = word;
            }
        } else {
            if n.tag != core::Tag.product { return 0; }
            field_ty = g.types.words[shape.a + i];
        }
        let layout, lerr = g.types.layout(field_ty);
        if lerr != Error.none { return 0; }
        if boxed {
            if !isMutableOwnerTag(tagOf(g, field_ty)) { continue; }
            off = 0;
            for j in 0..pos {
                let prior = if shape.tag == wasmty::Tag.record { g.types.recordField(ty, j).ty } else { g.types.words[shape.a + j] };
                if isMutableOwnerTag(tagOf(g, prior)) { off += 1; }
            }
        }
        if off < 64 && layout.len >= 2 {
            var child_pass: i8[64] = [-1; 64];
            var child_word: i8[64] = [0; 64];
            let bits = freshResultWordsEnv(g, m, params, child, field_ty, 0xffffffff, seen, scope, env_b, env_o, env_len, child_pass, child_word, track_pass && !boxed, budget, depth + 1);
            result |= bits << off;
            if track_pass && !boxed {
                for k in 0..(layout.len as i64) {
                    if (off as i64) + k < 64 && child_pass[k] >= 0 {
                        pass_params[(off as i64) + k] = child_pass[k];
                        pass_words[(off as i64) + k] = child_word[k];
                    }
                }
            }
        }
        off += layout.len as u32;
    }
    return result;
}
fn transferBoxedWritableFacts(f: Fn&, src_ptr: u32, dst_ptr: u32, box_ty: Ty, dst_base_off: u32, whole_dst: bool = true) -> bool {
    var transferred = false;
    if hasWholeBoxWritable(f, src_ptr) {
        if whole_dst && dst_base_off == 0 {
            recordWholeBoxWritable(f, dst_ptr, box_ty);
        } else {
            recordCheckedFieldVal(f, dst_ptr, dst_base_off, Val { box_ty, 0, 0 });
        }
        return true;
    }
    let prior_len = f.checked_field_vals_len;
    for fi in 0..prior_len {
        let e = f.checked_field_vals[fi];
        if e.ptr == src_ptr && e.offset != whole_box_writable_offset && e.offset != immutable_box_offset &&
            e.val.len == 0 && e.val.ty != 0 {
            recordCheckedFieldVal(f, dst_ptr, dst_base_off + e.offset, e.val);
            transferred = true;
        }
    }
    return transferred;
}

// Track which `own` boxed parameter flows through updates, branches, loops, and
// pure helpers to the returned value (or to each element of a returned tuple).
// Sound because uniqueness already enforces `resultChecked` + `openRecordOwned`
// on non-exported, non-lent functions, rejecting any borrowed/pooled field write.
recursive fn scanBoxedFlowStmt(
    g: Generator&, m: const Module&, params: const core::Parameter[:], own_mask: u32,
    id: u32, env_b: u32[64]&, env_o: i64[64]&, env_len: i64&,
    early: i64&, budget: i64&, depth: i64,
) -> bool {
    if id == 0 { return true; }
    if depth > 32 || budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        block_, suite => {
            if n.tag == core::Tag.block_ && n.c == 1 { return false; }
            let saved = env_len;
            for child in m.children(id) {
                if !scanBoxedFlowStmt(g, m, params, own_mask, child, env_b, env_o, env_len, early, budget, depth + 1) {
                    env_len = saved;
                    return false;
                }
            }
            return true;
        },
        bind => {
            if !scanBoxedFlowStmt(g, m, params, own_mask, n.b, env_b, env_o, env_len, early, budget, depth + 1) { return false; }
            let orig = boxedParamFlowIn(g, m, params, own_mask, n.b, env_b, env_o, env_len, early, budget, depth + 1);
            if orig >= 0 { ownerEnvSet(env_b, env_o, env_len, n.a, orig); }
            return true;
        },
        pattern_bind => {
            if !scanBoxedFlowStmt(g, m, params, own_mask, n.b, env_b, env_o, env_len, early, budget, depth + 1) { return false; }
            if n.c != 0 {
                var eb = env_b; var eo = env_o; var elen = env_len;
                if !scanBoxedFlowStmt(g, m, params, own_mask, n.c, eb, eo, elen, early, budget, depth + 1) { return false; }
                if m.typeOf(n.c) != types::never { return true; }
            }
            let pat = m.pattern(n.a);
            if pat.tag == core::PatternTag.bind {
                let orig = boxedParamFlowIn(g, m, params, own_mask, n.b, env_b, env_o, env_len, early, budget, depth + 1);
                if orig >= 0 { ownerEnvSet(env_b, env_o, env_len, pat.a, orig); }
            } else if pat.tag == core::PatternTag.product {
                let items = m.patternChildren(n.a);
                var slots: i64[8] = [owner_unknown; 8];
                let ok = boxedTupleReturnIn(g, m, params, own_mask, n.b, env_b, env_o, env_len, items.len, slots, budget, depth + 1);
                if ok {
                    for sub, si in items {
                        if si < 8 && slots[si] >= 0 && m.pattern(sub).tag == core::PatternTag.bind {
                            ownerEnvSet(env_b, env_o, env_len, m.pattern(sub).a, slots[si]);
                        }
                    }
                }
            }
            return true;
        },
        if_stmt, if_value => {
            var tb = env_b; var to = env_o; var tlen = env_len;
            if !scanBoxedFlowStmt(g, m, params, own_mask, n.b, tb, to, tlen, early, budget, depth + 1) { return false; }
            var eb = env_b; var eo = env_o; var elen = env_len;
            if n.c != 0 && !scanBoxedFlowStmt(g, m, params, own_mask, n.c, eb, eo, elen, early, budget, depth + 1) { return false; }
            for merge in m.branchMerges(id) {
                let lv = ownerEnvGet(tb, to, tlen, merge.then_binding);
                let rv = ownerEnvGet(eb, eo, elen, merge.else_binding);
                if lv >= 0 && lv == rv { ownerEnvSet(env_b, env_o, env_len, merge.result, lv); }
            }
            return true;
        },
        match_ => {
            let arms = m.matchArms(id);
            var a0b = env_b; var a0o = env_o; var a0len = env_len;
            var a1b = env_b; var a1o = env_o; var a1len = env_len;
            for arm, ai in arms {
                var ab = env_b; var ao = env_o; var alen = env_len;
                if !scanBoxedFlowStmt(g, m, params, own_mask, arm.body, ab, ao, alen, early, budget, depth + 1) { return false; }
                if ai == 0 { a0b = ab; a0o = ao; a0len = alen; }
                else if ai == 1 { a1b = ab; a1o = ao; a1len = alen; }
            }
            if arms.len == 2 {
                for merge in m.branchMerges(id) {
                    let lv = ownerEnvGet(a0b, a0o, a0len, merge.then_binding);
                    let rv = ownerEnvGet(a1b, a1o, a1len, merge.else_binding);
                    if lv >= 0 && lv == rv { ownerEnvSet(env_b, env_o, env_len, merge.result, lv); }
                }
            }
            return true;
        },
        loop_ => {
            let info = m.loopInfo(id);
            var lb = env_b; var lo = env_o; var llen = env_len;
            let carries = m.loopCarries(id);
            var inc_origs: i64[16] = [owner_unknown; 16];
            for carry, ci in carries {
                if ci >= 16 { break; }
                let orig = ownerEnvGet(env_b, env_o, env_len, carry.incoming);
                inc_origs[ci] = orig;
                if orig >= 0 { ownerEnvSet(lb, lo, llen, carry.iteration, orig); }
            }
            if !scanBoxedFlowStmt(g, m, params, own_mask, info.body, lb, lo, llen, early, budget, depth + 1) { return false; }
            if !info.can_exit {
                for carry, ci in carries {
                    if ci >= 16 { break; }
                    let orig = inc_origs[ci];
                    if orig < 0 { continue; }
                    if carry.backedge == 0 || carry.backedge == carry.iteration ||
                        ownerEnvGet(lb, lo, llen, carry.backedge) == orig {
                        ownerEnvSet(env_b, env_o, env_len, carry.outgoing, orig);
                    }
                }
            }
            return true;
        },
        return_ => {
            if n.c != 0 || n.b != 0 { return false; }
            let rv = boxedParamFlowIn(g, m, params, own_mask, n.a, env_b, env_o, env_len, early, budget, depth + 1);
            if rv < 0 { return false; }
            early = ownerEnvJoin(early, rv);
            return early >= 0;
        },
        _ => { return true; },
    }
}

recursive fn boxedParamFlowIn(
    g: Generator&, m: const Module&, params: const core::Parameter[:], own_mask: u32,
    id: u32, env_b: u32[64]&, env_o: i64[64]&, env_len: i64&,
    early: i64&, budget: i64&, depth: i64,
) -> i64 {
    if id == 0 || depth > 32 || budget <= 0 { return owner_unknown; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        return_ => {
            if n.c != 0 { return owner_unknown; }
            return boxedParamFlowIn(g, m, params, own_mask, n.a, env_b, env_o, env_len, early, budget, depth + 1);
        },
        block_, suite => {
            if n.tag == core::Tag.block_ && n.c == 1 { return owner_unknown; }
            let ch = m.children(id);
            if ch.len == 0 { return owner_unknown; }
            var lb = env_b; var lo = env_o; var llen = env_len;
            for i in 0..(ch.len - 1) {
                if !scanBoxedFlowStmt(g, m, params, own_mask, ch[i], lb, lo, llen, early, budget, depth + 1) { return owner_unknown; }
            }
            return boxedParamFlowIn(g, m, params, own_mask, ch[ch.len - 1], lb, lo, llen, early, budget, depth + 1);
        },
        if_value, if_stmt => {
            if n.c == 0 { return owner_unknown; }
            let a = boxedParamFlowIn(g, m, params, own_mask, n.b, env_b, env_o, env_len, early, budget, depth + 1);
            if a < 0 { return owner_unknown; }
            let b = boxedParamFlowIn(g, m, params, own_mask, n.c, env_b, env_o, env_len, early, budget, depth + 1);
            return if a == b { a } else { owner_unknown };
        },
        match_ => {
            var res = owner_unknown;
            for arm in m.matchArms(id) {
                if m.typeOf(arm.body) == types::never { continue; }
                let a = boxedParamFlowIn(g, m, params, own_mask, arm.body, env_b, env_o, env_len, early, budget, depth + 1);
                if a < 0 || (res >= 0 && res != a) { return owner_unknown; }
                res = a;
            }
            return res;
        },
        reference => {
            let b = localRef(m, id);
            if b == 0 || squid_check_storage_types::isShared(m.types, m.typeOf(id)) { return owner_unknown; }
            let mapped = ownerEnvGet(env_b, env_o, env_len, b);
            if mapped >= 0 { return mapped; }
            for p, at in params {
                if p.binding == b && at < 32 && ((own_mask >> (at as u32)) & 1) != 0 { return at; }
            }
            return owner_unknown;
        },
        update => {
            let uinfo = m.updateInfo(id);
            let sels = m.updateSelectors(id);
            let path = m.updatePath(id);
            if sels.len == 0 && path.len == 0 {
                var sb = env_b; var so = env_o; var slen = env_len;
                if uinfo.self_binding != 0 {
                    let rorig = boxedParamFlowIn(g, m, params, own_mask, uinfo.root, env_b, env_o, env_len, early, budget, depth + 1);
                    if rorig >= 0 { ownerEnvSet(sb, so, slen, uinfo.self_binding, rorig); }
                }
                return boxedParamFlowIn(g, m, params, own_mask, uinfo.value, sb, so, slen, early, budget, depth + 1);
            }
            return boxedParamFlowIn(g, m, params, own_mask, uinfo.root, env_b, env_o, env_len, early, budget, depth + 1);
        },
        call => {
            let ci = m.call(id);
            if ci.target.binding == 0 { return owner_unknown; }
            let target = g.resolve(m, ci.target);
            if !g.hasUnit(target.unit) || target.binding == 0 { return owner_unknown; }
            let tm .= g.units[target.unit - 1];
            let body .= tm.body(target.binding);
            if !body || !body.is_function || body.runtime || body.exported || bodyHasAnyLentEdge(tm, body.lent_result) { return owner_unknown; }
            let cparams = tm.bodyParameters(body);
            if cparams.len != ci.arguments.len { return owner_unknown; }
            let cown = tm.binding(target.binding).capability_parameters.own;
            var cb: u32[64] = [0; 64]; var co: i64[64] = [owner_unknown; 64]; var clen: i64 = 0;
            for cp, cat in cparams {
                if clen < 64 && cp.binding != 0 && cat < 32 && ((cown >> (cat as u32)) & 1) != 0 {
                    cb[clen] = cp.binding; co[clen] = cat; clen += 1;
                }
            }
            if clen == 0 { return owner_unknown; }
            var sub_early = owner_unset;
            let tail = boxedParamFlowIn(g, tm, cparams, cown, body.root, cb, co, clen, sub_early, budget, depth + 1);
            if tail < 0 { return owner_unknown; }
            let which = ownerEnvJoin(sub_early, tail);
            if which < 0 || which >= ci.arguments.len { return owner_unknown; }
            g.recordInlined(target.unit, target.binding);
            return boxedParamFlowIn(g, m, params, own_mask, ci.arguments[which], env_b, env_o, env_len, early, budget, depth + 1);
        },
        _ => { return owner_unknown; },
    }
}

fn mergeTupleSlots(dst: i64[8]&, src: const i64[8]&, arity: i64, has_any: bool&) -> bool {
    if !has_any {
        for i in 0..arity { dst[i] = src[i]; }
        has_any = true;
        return true;
    }
    var any_kept = false;
    for i in 0..arity {
        if dst[i] != src[i] { dst[i] = owner_unknown; }
        if dst[i] >= 0 { any_kept = true; }
    }
    return any_kept;
}

recursive fn scanBoxedTupleStmt(
    g: Generator&, m: const Module&, params: const core::Parameter[:], own_mask: u32,
    id: u32, env_b: u32[64]&, env_o: i64[64]&, env_len: i64&,
    arity: i64, early_slots: i64[8]&, has_early: bool&, budget: i64&, depth: i64,
) -> bool {
    if id == 0 { return true; }
    if depth > 32 || budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        block_, suite => {
            if n.tag == core::Tag.block_ && n.c == 1 { return false; }
            let saved = env_len;
            for child in m.children(id) {
                if !scanBoxedTupleStmt(g, m, params, own_mask, child, env_b, env_o, env_len, arity, early_slots, has_early, budget, depth + 1) {
                    env_len = saved;
                    return false;
                }
            }
            return true;
        },
        bind => {
            if !scanBoxedTupleStmt(g, m, params, own_mask, n.b, env_b, env_o, env_len, arity, early_slots, has_early, budget, depth + 1) { return false; }
            var dummy = owner_unset;
            let orig = boxedParamFlowIn(g, m, params, own_mask, n.b, env_b, env_o, env_len, dummy, budget, depth + 1);
            if dummy != owner_unset { return false; }
            if orig >= 0 { ownerEnvSet(env_b, env_o, env_len, n.a, orig); }
            return true;
        },
        pattern_bind => {
            if !scanBoxedTupleStmt(g, m, params, own_mask, n.b, env_b, env_o, env_len, arity, early_slots, has_early, budget, depth + 1) { return false; }
            if n.c != 0 {
                var eb = env_b; var eo = env_o; var elen = env_len;
                if !scanBoxedTupleStmt(g, m, params, own_mask, n.c, eb, eo, elen, arity, early_slots, has_early, budget, depth + 1) { return false; }
                if m.typeOf(n.c) != types::never { return true; }
            }
            let pat = m.pattern(n.a);
            if pat.tag == core::PatternTag.bind {
                var dummy = owner_unset;
                let orig = boxedParamFlowIn(g, m, params, own_mask, n.b, env_b, env_o, env_len, dummy, budget, depth + 1);
                if dummy != owner_unset { return false; }
                if orig >= 0 { ownerEnvSet(env_b, env_o, env_len, pat.a, orig); }
            } else if pat.tag == core::PatternTag.product {
                let items = m.patternChildren(n.a);
                var sub_slots: i64[8] = [owner_unknown; 8];
                if boxedTupleReturnIn(g, m, params, own_mask, n.b, env_b, env_o, env_len, items.len, sub_slots, budget, depth + 1) {
                    for sub, si in items {
                        if si < 8 && sub_slots[si] >= 0 && m.pattern(sub).tag == core::PatternTag.bind {
                            ownerEnvSet(env_b, env_o, env_len, m.pattern(sub).a, sub_slots[si]);
                        }
                    }
                }
            }
            return true;
        },
        if_stmt, if_value => {
            if !scanBoxedTupleStmt(g, m, params, own_mask, n.a, env_b, env_o, env_len, arity, early_slots, has_early, budget, depth + 1) { return false; }
            var tb = env_b; var to = env_o; var tlen = env_len;
            if !scanBoxedTupleStmt(g, m, params, own_mask, n.b, tb, to, tlen, arity, early_slots, has_early, budget, depth + 1) { return false; }
            var eb = env_b; var eo = env_o; var elen = env_len;
            if n.c != 0 && !scanBoxedTupleStmt(g, m, params, own_mask, n.c, eb, eo, elen, arity, early_slots, has_early, budget, depth + 1) { return false; }
            for merge in m.branchMerges(id) {
                let lv = ownerEnvGet(tb, to, tlen, merge.then_binding);
                let rv = ownerEnvGet(eb, eo, elen, merge.else_binding);
                if lv >= 0 && lv == rv { ownerEnvSet(env_b, env_o, env_len, merge.result, lv); }
            }
            return true;
        },
        match_ => {
            for mi in m.matchInputs(id) {
                if !scanBoxedTupleStmt(g, m, params, own_mask, mi, env_b, env_o, env_len, arity, early_slots, has_early, budget, depth + 1) { return false; }
            }
            let arms = m.matchArms(id);
            var a0b = env_b; var a0o = env_o; var a0len = env_len;
            var a1b = env_b; var a1o = env_o; var a1len = env_len;
            for arm, ai in arms {
                var ab = env_b; var ao = env_o; var alen = env_len;
                if arm.guard_ != 0 && !scanBoxedTupleStmt(g, m, params, own_mask, arm.guard_, ab, ao, alen, arity, early_slots, has_early, budget, depth + 1) { return false; }
                if !scanBoxedTupleStmt(g, m, params, own_mask, arm.body, ab, ao, alen, arity, early_slots, has_early, budget, depth + 1) { return false; }
                if ai == 0 { a0b = ab; a0o = ao; a0len = alen; }
                else if ai == 1 { a1b = ab; a1o = ao; a1len = alen; }
            }
            if arms.len == 2 {
                for merge in m.branchMerges(id) {
                    let lv = ownerEnvGet(a0b, a0o, a0len, merge.then_binding);
                    let rv = ownerEnvGet(a1b, a1o, a1len, merge.else_binding);
                    if lv >= 0 && lv == rv { ownerEnvSet(env_b, env_o, env_len, merge.result, lv); }
                }
            }
            return true;
        },
        loop_ => {
            let info = m.loopInfo(id);
            let carries = m.loopCarries(id);
            var inc_origs: i64[16] = [owner_unknown; 16];
            var stable: bool[16] = [false; 16];
            for carry, ci in carries {
                if ci >= 16 { break; }
                let orig = ownerEnvGet(env_b, env_o, env_len, carry.incoming);
                inc_origs[ci] = orig;
                stable[ci] = orig >= 0;
            }
            // Establish carry-origin stability before collecting any early
            // returns from the loop body, so later iterations cannot observe a
            // replaced owner.
            var lb = env_b; var lo = env_o; var llen = env_len;
            for _ in 0..2 {
                lb = env_b; lo = env_o; llen = env_len;
                for carry, ci in carries {
                    if ci >= 16 { break; }
                    if stable[ci] { ownerEnvSet(lb, lo, llen, carry.iteration, inc_origs[ci]); }
                }
                var dry_slots: i64[8] = [owner_unknown; 8];
                var dry_has = false;
                if !scanBoxedTupleStmt(g, m, params, own_mask, info.body, lb, lo, llen, arity, dry_slots, dry_has, budget, depth + 1) { return false; }
                var changed = false;
                for carry, ci in carries {
                    if ci >= 16 { break; }
                    if !stable[ci] { continue; }
                    if carry.backedge != 0 && carry.backedge != carry.iteration &&
                        ownerEnvGet(lb, lo, llen, carry.backedge) != inc_origs[ci] {
                        stable[ci] = false;
                        changed = true;
                    }
                }
                if !changed { break; }
            }
            lb = env_b; lo = env_o; llen = env_len;
            for carry, ci in carries {
                if ci >= 16 { break; }
                if stable[ci] { ownerEnvSet(lb, lo, llen, carry.iteration, inc_origs[ci]); }
            }
            if !scanBoxedTupleStmt(g, m, params, own_mask, info.body, lb, lo, llen, arity, early_slots, has_early, budget, depth + 1) { return false; }
            if !info.can_exit {
                for carry, ci in carries {
                    if ci >= 16 { break; }
                    if stable[ci] { ownerEnvSet(env_b, env_o, env_len, carry.outgoing, inc_origs[ci]); }
                }
            }
            return true;
        },
        return_ => {
            if n.c != 0 || n.b != 0 { return false; }
            var sub_slots: i64[8] = [owner_unknown; 8];
            if !boxedTupleReturnIn(g, m, params, own_mask, n.a, env_b, env_o, env_len, arity, sub_slots, budget, depth + 1) { return false; }
            return mergeTupleSlots(early_slots, sub_slots, arity, has_early);
        },
        _ => { return !returnsEarlyOrRegion(m, id, false, budget); },
    }
}

recursive fn boxedTupleReturnIn(
    g: Generator&, m: const Module&, params: const core::Parameter[:], own_mask: u32,
    id: u32, env_b: u32[64]&, env_o: i64[64]&, env_len: i64&,
    arity: i64, slots: i64[8]&, budget: i64&, depth: i64,
) -> bool {
    if id == 0 || depth > 32 || budget <= 0 || arity <= 0 || arity > 8 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        return_ => {
            if n.c != 0 { return false; }
            return boxedTupleReturnIn(g, m, params, own_mask, n.a, env_b, env_o, env_len, arity, slots, budget, depth + 1);
        },
        block_, suite => {
            if n.tag == core::Tag.block_ && n.c == 1 { return false; }
            let ch = m.children(id);
            if ch.len == 0 { return false; }
            var lb = env_b; var lo = env_o; var llen = env_len;
            var early_slots: i64[8] = [owner_unknown; 8];
            var has_early = false;
            for i in 0..(ch.len - 1) {
                if !scanBoxedTupleStmt(g, m, params, own_mask, ch[i], lb, lo, llen, arity, early_slots, has_early, budget, depth + 1) { return false; }
            }
            var tail_slots: i64[8] = [owner_unknown; 8];
            if !boxedTupleReturnIn(g, m, params, own_mask, ch[ch.len - 1], lb, lo, llen, arity, tail_slots, budget, depth + 1) { return false; }
            if has_early {
                if !mergeTupleSlots(early_slots, tail_slots, arity, has_early) { return false; }
                for i in 0..arity { slots[i] = early_slots[i]; }
                return true;
            }
            for i in 0..arity { slots[i] = tail_slots[i]; }
            return true;
        },
        product => {
            let ch = m.children(id);
            if ch.len != arity { return false; }
            var any = false;
            for child, i in ch {
                var sub_early = owner_unset;
                let p = boxedParamFlowIn(g, m, params, own_mask, child, env_b, env_o, env_len, sub_early, budget, depth + 1);
                let joined = if p >= 0 { ownerEnvJoin(sub_early, p) } else { owner_unknown };
                slots[i] = joined;
                if joined >= 0 { any = true; }
            }
            return any;
        },
        call => {
            let ci = m.call(id);
            if ci.target.binding == 0 { return false; }
            let target = g.resolve(m, ci.target);
            if !g.hasUnit(target.unit) || target.binding == 0 { return false; }
            let tm .= g.units[target.unit - 1];
            let body .= tm.body(target.binding);
            if !body || !body.is_function || body.runtime || body.exported || bodyHasAnyLentEdge(tm, body.lent_result) { return false; }
            let cparams = tm.bodyParameters(body);
            if cparams.len != ci.arguments.len { return false; }
            let cown = tm.binding(target.binding).capability_parameters.own;
            var cb: u32[64] = [0; 64]; var co: i64[64] = [owner_unknown; 64]; var clen: i64 = 0;
            for cp, cat in cparams {
                if clen < 64 && cp.binding != 0 && cat < 32 && ((cown >> (cat as u32)) & 1) != 0 {
                    cb[clen] = cp.binding; co[clen] = cat; clen += 1;
                }
            }
            if clen == 0 { return false; }
            var sub: i64[8] = [owner_unknown; 8];
            if !boxedTupleReturnIn(g, tm, cparams, cown, body.root, cb, co, clen, arity, sub, budget, depth + 1) { return false; }
            var any = false;
            for i in 0..arity {
                if sub[i] >= 0 && sub[i] < ci.arguments.len {
                    var sub_early = owner_unset;
                    let p = boxedParamFlowIn(g, m, params, own_mask, ci.arguments[sub[i]], env_b, env_o, env_len, sub_early, budget, depth + 1);
                    let mapped = if p >= 0 { ownerEnvJoin(sub_early, p) } else { owner_unknown };
                    slots[i] = mapped;
                    if mapped >= 0 { any = true; }
                } else {
                    slots[i] = owner_unknown;
                }
            }
            if any { g.recordInlined(target.unit, target.binding); }
            return any;
        },
        _ => { return false; },
    }
}

// True when every mutable owner leaf inside `val` is already proven writable
// in the caller (including whole-box writability for boxed aggregates).
recursive fn allArgLeavesWritable(g: Generator&, f: Fn&, val: Val, depth: i64 = 0) -> bool {
    if depth > 12 || val.len == 0 { return false; }
    let holds, herr = g.holdsMemory(val.ty);
    if herr != Error.none { return false; }
    if !holds { return true; }
    let tag = tagOf(g, val.ty);
    if tag == wasmty::Tag.view || tag == wasmty::Tag.function { return true; }
    if isMutableOwnerTag(tag) {
        return !g.types.arrayFrozen(val.ty) && val.len == 2 && knownMutable(g, f, val);
    }
    let boxed, berr = g.types.boxed(val.ty);
    if berr != Error.none { return false; }
    if boxed { return val.len == 1 && hasWholeBoxWritable(f, w(g, val, 0)); }
    if tag == wasmty::Tag.nominal {
        let cases, cerr = g.types.variants(val.ty);
        if cerr != Error.none || cases.len != 1 { return false; }
        let payload = g.types.variant_payloads[cases.payloads];
        let lay, lerr = g.types.layout(payload);
        if lerr != Error.none || lay.len != val.len { return false; }
        return allArgLeavesWritable(g, f, Val { payload, val.start, val.len }, depth + 1);
    }
    if tag == wasmty::Tag.record {
        let count = g.types.node(val.ty).b as i64;
        for i in 0..count {
            let part, perr = recordField(g, f, val, i, 0);
            if perr != Error.none || !allArgLeavesWritable(g, f, part, depth + 1) { return false; }
        }
        return true;
    }
    if tag == wasmty::Tag.tuple {
        let count = g.types.node(val.ty).b as i64;
        for i in 0..count {
            let part, perr = tupleItem(g, f, val, i, 0);
            if perr != Error.none || !allArgLeavesWritable(g, f, part, depth + 1) { return false; }
        }
        return true;
    }
    return false;
}

// True when every `own` argument passed to `body` already has all mutable
// leaves proven writable in the caller. Prevents a callee from washing an
// untrusted/pooled handle carried in through an `own` argument.
fn allOwnArgsWritable(g: Generator&, f: Fn&, tm: const Module&, body: const core::Body&, direct: Vals) -> bool {
    let own = tm.binding(body.binding).capability_parameters.own;
    if own == 0 { return true; }
    let params = tm.bodyParameters(body);
    if (direct.len as i64) != params.len || params.len > 32 { return false; }
    for _, at in params {
        if ((own >> (at as u32)) & 1) == 0 { continue; }
        if !allArgLeavesWritable(g, f, g.s.vals[direct.start + at], 0) { return false; }
    }
    return true;
}

fn applyAggregateReturn(g: Generator&, f: Fn&, target: BindingRef, arity: i64, result: Val, direct: Vals = Vals {}, selected: u32 = 0xffffffff, callee: Ty = wasmty::never, call_id: u32 = 0, own_args_writable: bool = false) {
    if !g.hasUnit(target.unit) || target.binding == 0 || f.exported || f.evidence_context != 0 { return; }
    let holds, herr = g.holdsMemory(result.ty);
    if herr != Error.none || !holds { return; }
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body || !body.is_function || body.runtime || body.exported || bodyLendsBorrowed(g, f, tm, body, callee) { return; }
    let params = tm.bodyParameters(body);
    if params.len != arity { return; }
    let is_pure = coreCallTypeIsPure(tm, body.scheme.root, arity);
    // A non-exported, non-lent function whose `own` arguments are all already
    // proven writable can never inject pooled or borrowed storage into any
    // concrete unshared return field (enforced by uniqueness `result_not_owned`).
    if selected == 0xffffffff && (own_args_writable || allOwnArgsWritable(g, f, tm, body, direct)) {
        var seeded = false;
        let res_core_ty = unwrapForallUsage(tm, schemeResultAfter(tm, body.scheme.root, arity));
        if res_core_ty > types::never && !squid_check_storage_types::isShared(tm.types, res_core_ty) {
            let rn = tm.types.node(res_core_ty);
            if rn.tag == types::Tag.nominal || rn.tag == types::Tag.record || rn.tag == types::Tag.product {
                seedWritableLeaves(g, f, tm, res_core_ty, result, 0, false, false);
                seeded = true;
            }
        }
        if !seeded && call_id != 0 {
            let cm .= g.units[f.unit - 1];
            let cty = unwrapForallUsage(cm, cm.typeOf(call_id));
            if cty > types::never && !squid_check_storage_types::isShared(cm.types, cty) {
                let cn = cm.types.node(cty);
                if cn.tag == types::Tag.nominal || cn.tag == types::Tag.record || cn.tag == types::Tag.product {
                    seedWritableLeaves(g, f, cm, cty, result, 0, false, false);
                    seeded = true;
                }
            }
        }
        if seeded { g.recordInlined(target.unit, target.binding); }
    }
    // Preserve boxed `own` record writability across direct returns (`access := helper access ...`)
    // and tuple returns (`(key, access) := prepare_obstacles access ()`).
    if selected == 0xffffffff && (direct.len as i64) == arity {
        let own = tm.binding(target.binding).capability_parameters.own;
        if own != 0 {
            var bb: u32[64] = [0; 64]; var bo: i64[64] = [owner_unknown; 64]; var blen: i64 = 0;
            for p, at in params {
                if blen < 64 && p.binding != 0 && at < 32 && ((own >> (at as u32)) & 1) != 0 {
                    bb[blen] = p.binding; bo[blen] = at; blen += 1;
                }
            }
            if blen != 0 {
                let res_boxed, rberr = g.types.boxed(result.ty);
                var bbud: i64 = 2048;
                if rberr == Error.none && res_boxed && result.len == 1 {
                    var sub_early = owner_unset;
                    let tail_p = boxedParamFlowIn(g, tm, params, own, body.root, bb, bo, blen, sub_early, bbud, 0);
                    let which = if tail_p >= 0 { ownerEnvJoin(sub_early, tail_p) } else { owner_unknown };
                    if which >= 0 && which < (direct.len as i64) {
                        let arg = g.s.vals[direct.start + which];
                        if arg.len == 1 && arg.ty == result.ty &&
                            transferBoxedWritableFacts(f, w(g, arg, 0), w(g, result, 0), result.ty, 0) {
                            g.recordInlined(target.unit, target.binding);
                        }
                    } else if tagOf(g, result.ty) == wasmty::Tag.tuple {
                        let items = g.types.tupleItems(result.ty);
                        if items.len > 0 && items.len <= 8 {
                            var slots: i64[8] = [owner_unknown; 8];
                            if boxedTupleReturnIn(g, tm, params, own, body.root, bb, bo, blen, items.len, slots, bbud, 0) {
                                var did_any = false;
                                for item_ty, si in items {
                                    let pidx = slots[si];
                                    if pidx < 0 || pidx >= (direct.len as i64) { continue; }
                                    let arg = g.s.vals[direct.start + pidx];
                                    let ib, iberr = g.types.boxed(item_ty);
                                    if iberr == Error.none && ib && arg.len == 1 && arg.ty == item_ty {
                                        let ioff, ioerr = g.types.tupleItemByteOffset(result.ty, si);
                                        if ioerr == Error.none &&
                                            transferBoxedWritableFacts(f, w(g, arg, 0), w(g, result, 0), item_ty, ioff, false) {
                                            did_any = true;
                                        }
                                    }
                                }
                                if did_any { g.recordInlined(target.unit, target.binding); }
                            }
                        }
                    }
                } else if rberr == Error.none && !res_boxed && tagOf(g, result.ty) == wasmty::Tag.tuple {
                    let items = g.types.tupleItems(result.ty);
                    if items.len > 0 && items.len <= 8 {
                        var slots: i64[8] = [owner_unknown; 8];
                        if boxedTupleReturnIn(g, tm, params, own, body.root, bb, bo, blen, items.len, slots, bbud, 0) {
                            var woff: i64 = 0;
                            var did_any = false;
                            for item_ty, si in items {
                                let lay, lerr = g.types.layout(item_ty);
                                if lerr != Error.none { break; }
                                let pidx = slots[si];
                                if pidx >= 0 && pidx < (direct.len as i64) && lay.len == 1 && woff < (result.len as i64) {
                                    let arg = g.s.vals[direct.start + pidx];
                                    let ib, iberr = g.types.boxed(item_ty);
                                    if iberr == Error.none && ib && arg.len == 1 && arg.ty == item_ty &&
                                        transferBoxedWritableFacts(f, w(g, arg, 0), w(g, result, woff), item_ty, 0) {
                                        did_any = true;
                                    }
                                }
                                woff += lay.len;
                            }
                            if did_any { g.recordInlined(target.unit, target.binding); }
                        }
                    }
                }
            }
        }
    }
    if !is_pure { return; }
    var env_b: u32[64] = [0; 64];
    var env_o: i64[64] = [owner_unknown; 64];
    var env_len: i64 = 0;
    for p, at in params {
        if env_len < 64 && p.binding != 0 {
            env_b[env_len] = p.binding;
            env_o[env_len] = at;
            env_len += 1;
        }
    }
    var pass_params: i8[64] = [-1; 64];
    var pass_words: i8[64] = [0; 64];
    let track_pass = selected == 0xffffffff && result.len >= 2 && result.len <= 64 && (direct.len as i64) == arity;
    var budget: i64 = 1024;
    var seen = selected == 0xffffffff;
    let fresh_bits = freshResultWordsEnv(g, tm, params, body.root, result.ty, selected, seen, 0, env_b, env_o, env_len, pass_params, pass_words, track_pass, budget, 0);
    if !seen { return; }
    var writable_bits = fresh_bits;
    var valid_bits = if result.len >= 2 && !mayFork(g, f) { fresh_bits } else { 0 };
    if track_pass {
        let own = tm.binding(target.binding).capability_parameters.own;
        for woff in 0..(result.len as i64) {
            let pidx = pass_params[woff] as i64;
            let pword = pass_words[woff] as i64;
            if pidx < 0 || pidx >= (direct.len as i64) || pword < 0 { continue; }
            let arg = g.s.vals[direct.start + pidx];
            if (pword + 1) >= (arg.len as i64) { continue; }
            let leaf_ty = flatLeafArrayTy(g, arg.ty, pword as u32);
            if leaf_ty == 0 { continue; }
            let s0 = w(g, arg, pword);
            let s1 = w(g, arg, pword + 1);
            if s0 == s1 || findDirectArrayBySlot(f, s0) >= 0 || findWorkerR(g, f, s0, s1) >= 0 || findWorkerM(g, f, s0, s1) >= 0 { continue; }
            let bit = (1 as u64) << (woff as u32);
            let leaf_val = Val { leaf_ty, arg.start + (pword as u32), 2 };
            if pidx < 32 && ((own >> (pidx as u32)) & 1) != 0 && knownMutable(g, f, leaf_val) {
                writable_bits |= bit;
            }
            if !mayFork(g, f) && (findCheckedGrow(f, s0, s1) >= 0 || findCheckedPoolByHandle(f, s0, s1) >= 0) {
                valid_bits |= bit;
            }
        }
    }
    if writable_bits == 0 && valid_bits == 0 { return; }
    g.recordInlined(target.unit, target.binding);
    if writable_bits != 0 { let _ = ownerWords(g, f, result, OwnerFact.writable, true, writable_bits); }
    if valid_bits != 0 { let _ = ownerWords(g, f, result, OwnerFact.validated, true, valid_bits); }
}
fn applyMatchedReturn(g: Generator&, f: Fn&, id: u32, pat: u32, payload: Val) {
    let m .= g.units[f.unit - 1];
    if id == 0 || payload.len == 0 { return; }
    let node = m.node(id);
    var input: u32 = 0;
    if node.tag == core::Tag.pattern_bind && node.a == pat {
        input = node.b;
    } else if node.tag == core::Tag.match_ && m.matchInputs(id).len == 1 {
        // Only a top-level test is evidence for the returned variant.
        for arm in m.matchArms(id) {
            let rows = m.armRows(arm);
            if rows.len != 1 { continue; }
            let pats = m.rowPatterns(rows[0]);
            if pats.len == 1 && pats[0] == pat { input = m.matchInputs(id)[0]; break; }
        }
    }
    applyReturnedPayload(g, f, input, pat, payload);
}
fn applyReturnedPayload(g: Generator&, f: Fn&, input: u32, pat: u32, payload: Val) {
    let m .= g.units[f.unit - 1];
    if input == 0 || m.node(input).tag != core::Tag.call || squid_check_storage_types::isShared(m.types, m.typeOf(input)) { return; }
    let ci = m.call(input);
    if ci.target.binding == 0 { return; }
    let target = g.resolve(m, ci.target);
    applyAggregateReturn(g, f, target, ci.arguments.len, payload, Vals {}, m.constructor(m.pattern(pat).a).tag);
}
fn applyOwnerReturn(g: Generator&, f: Fn&, target: BindingRef, direct: Vals, result: Val, callee: Ty = wasmty::never, call_id: u32 = 0, own_args_writable: bool = false) {
    let tag = tagOf(g, result.ty);
    if tag == wasmty::Tag.record || tag == wasmty::Tag.tuple || tag == wasmty::Tag.nominal {
        applyAggregateReturn(g, f, target, direct.len as i64, result, direct, 0xffffffff, callee, call_id, own_args_writable);
        return;
    }
    if result.len != 2 || tag != wasmty::Tag.array || g.types.arrayFrozen(result.ty) ||
        f.evidence_context != 0 { return; }
    var is_pure = false;
    if g.hasUnit(target.unit) && target.binding != 0 {
        let tm .= g.units[target.unit - 1];
        let body .= tm.body(target.binding);
        if body && body.is_function && !body.runtime {
            is_pure = coreCallTypeIsPure(tm, body.scheme.root, direct.len as i64);
            if !f.exported && !body.exported && !bodyLendsBorrowed(g, f, tm, body, callee) &&
                tm.bodyParameters(body).len == (direct.len as i64) &&
                (own_args_writable || allOwnArgsWritable(g, f, tm, body, direct)) {
                var seeded = false;
                let res_core_ty = unwrapForallUsage(tm, schemeResultAfter(tm, body.scheme.root, direct.len as i64));
                if res_core_ty > types::never && !squid_check_storage_types::isShared(tm.types, res_core_ty) {
                    let rn = tm.types.node(res_core_ty);
                    if rn.tag == types::Tag.array || (rn.tag == types::Tag.nominal && coreTypeHoldsOwnedUnshared(g, tm, res_core_ty, 0)) {
                        recordMutableScoped(g, f, result);
                        seeded = true;
                    }
                }
                if !seeded && call_id != 0 {
                    let cm .= g.units[f.unit - 1];
                    let cty = unwrapForallUsage(cm, cm.typeOf(call_id));
                    if cty > types::never && !squid_check_storage_types::isShared(cm.types, cty) {
                        let cn = cm.types.node(cty);
                        if cn.tag == types::Tag.array || (cn.tag == types::Tag.nominal && coreTypeHoldsOwnedUnshared(g, cm, cty, 0)) {
                            recordMutableScoped(g, f, result);
                            seeded = true;
                        }
                    }
                }
                if seeded { g.recordInlined(target.unit, target.binding); }
            }
        }
    }
    if !is_pure { return; }
    let which = summarizeOwnerReturn(g, target, direct.len as i64);
    if which == owner_fresh {
        if !f.exported { recordMutableScoped(g, f, result); }
        if !mayFork(g, f) { recordCheckedGrow(f, w(g, result, 0), w(g, result, 1), 0xffffffff); }
        return;
    }
    if which < 0 || which >= direct.len || mayFork(g, f) { return; }
    let arg = g.s.vals[direct.start + which];
    if arg.len != 2 || tagOf(g, arg.ty) != wasmty::Tag.array || g.types.arrayFrozen(arg.ty) { return; }
    let slot = w(g, arg, 0);
    let gen = w(g, arg, 1);
    if findDirectArrayBySlot(f, slot) >= 0 || findWorkerR(g, f, slot, gen) >= 0 || findWorkerM(g, f, slot, gen) >= 0 { return; }
    // An exported caller can reuse its own first-use check. Carry only
    // the entry (including a lazy proof), since the callee may resize.
    let cg = findCheckedGrow(f, slot, gen);
    if cg >= 0 { recordCheckedGrow(f, w(g, result, 0), w(g, result, 1), f.checked_grows[cg].entry); }
    if f.exported { return; }
    let tm .= g.units[target.unit - 1];
    let own = tm.binding(target.binding).capability_parameters.own;
    if which < 32 && ((own >> (which as u32)) & 1) != 0 && knownMutable(g, f, arg) {
        recordMutableScoped(g, f, result);
    }
}

fn checkWorkerArg(g: const Generator&, f: const Fn&, v: Val, mode: u8, missing: bool&, private_arg: bool&) {
    let slot = w(g, v, 0);
    let gen = w(g, v, 1);
    if tagOf(g, v.ty) == wasmty::Tag.view {
        if findWorkerV(g, f, slot, gen) >= 0 { private_arg = true; return; }
        let start = w(g, v, 2);
        let len = w(g, v, 3);
        if findCheckedView(f, slot, gen, start, len) >= 0 { return; }
        if findCheckedArray(f, slot, gen) >= 0 && findProvenView(f, slot, gen, start, len, true) >= 0 { return; }
        missing = true;
        return;
    }
    if findWorkerR(g, f, slot, gen) >= 0 || findWorkerM(g, f, slot, gen) >= 0 ||
        findDirectArrayBySlot(f, slot) >= 0 { private_arg = true; return; }
    if f.exported && (mode == 2 || mode == 3) && !knownMutable(g, f, v) { missing = true; return; }
    if (mode == 1 || mode == 2) && findCheckedArray(f, slot, gen) >= 0 { return; }
    if findCheckedGrow(f, slot, gen) < 0 && findCheckedPoolByHandle(f, slot, gen) < 0 { missing = true; }
}

// A generic or inlined body can copy a single site into many callers.
// Recursive peer calls already enter the worker before this decision.
fn preferCheckedWorker(g: const Generator&, f: const Fn&, spec: const emit::WorkerSpec&, direct: Vals,
    target: BindingRef) -> bool {
    if spec.keep_ordinary_body {
        // A resize may be conditional or follow a trap. Only use this
        // variant when every entry is already validated in this scope.
        var forwarded = false;
        for leaf in spec.leaves[..spec.leaves_len] {
            if leaf.kind == 2 || leaf.kind == 4 { forwarded = true; break; }
        }
        if forwarded {
            if f.exported || !guestCallCanKeepBorrows(g, f) { return false; }
            for i in 0..(spec.leaves_len as i64) {
                let v = checkedInputLeaf(g, f, direct, spec, i);
                if v.len != 2 || findCheckedPoolByHandle(f, w(g, v, 0), w(g, v, 1)) >= 0 { return false; }
                if findDirectArrayBySlot(f, w(g, v, 0)) >= 0 || w(g, v, 0) == w(g, v, 1) { return false; }
                if (spec.leaves[i].kind == 4 || spec.leaves[i].kind == 2) && !knownMutable(g, f, v) { return false; }
                if findCheckedGrow(f, w(g, v, 0), w(g, v, 1)) < 0 { return false; }
            }
            return true;
        } else if f.loop_depth == 0 && !f.enclosing_loop { return false; }
    }
    let count, found = g.s.direct_call_sites.get(emit::key64(target.unit, target.binding));
    let caller = g.s.instances[f.instance_id];
    let key = caller.key;
    if !spec.keep_ordinary_body && found && count == 1 && f.inline_depth == 0 && key.kind == emit::InstanceKind.named && !caller.closure && key.parent == 0 {
        let body .= g.units[key.unit - 1].body(key.id);
        if body && body.scheme.variables.len == 0 { return true; }
    }
    var missing = false;
    var private_arg = false;
    for i in 0..(direct.len as i64) {
        let mode = spec.param_modes[i];
        if mode != 0 && mode != 4 { checkWorkerArg(g, f, g.s.vals[direct.start + i], mode, missing, private_arg); }
    }
    for i in 0..(spec.leaves_len as i64) { checkWorkerArg(g, f, checkedInputLeaf(g, f, direct, spec, i), 0, missing, private_arg); }
    return private_arg || !missing;
}

recursive fn callTarget(g: Generator&, f: Fn&, target: BindingRef, arguments: Vals, callee: Ty, result: Ty, id: u32, elide_nan: bool = false, elide_narrow: bool = false) -> Val, Error {
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if body && body.is_function {
        if body.lent_result != core::not_borrowed {
            let error = givesTwice(g, f, tm, body, callee);
            if error != Error.none { return neverVal(), error; }
        }
        let parameters = tm.bodyParameters(body);
        let param_count = parameters.len;
        let tail_here = f.tail_call_node == id;
        let is_tail = tail_here && (arguments.len as i64) == param_count;
        f.tail_call_node = 0;
        let flat_sum_here = (arguments.len as i64) == param_count && f.pending_flat_sum_node == id;
        f.pending_flat_sum_node = 0;
        let dest_here = (arguments.len as i64) == param_count && f.pending_dest_node == id;
        f.pending_dest_node = 0;
        if arguments.len < param_count {
            let rest, error = restType(g, f, callee, arguments.len, id);
            if error != Error.none { return neverVal(), error; }
            return partial(g, f, emit::InstanceKind.partial, target, rest, arguments, id);
        }
        let direct = Vals { arguments.start, param_count as u32 };
        let after, error = restType(g, f, callee, param_count, id);
        if error != Error.none { return neverVal(), error; }
        // Forwarding chains are short; a cycle (a function that forwards to
        // itself) ends in an ordinary call.
        var value = neverVal();
        var has_value = false;
        let evidence_context = evidenceContext(g, f, target, id);
        let self_tco_target = is_tail && f.self_tco_loop != 0xffffffff &&
            target.unit == f.unit && target.binding == g.s.instances[f.instance_id].key.id;
        let is_scc_peer = f.worker_spec >= 0 &&
            sccMemberIndex(g.s.worker_specs[f.worker_spec], target) >= 0;
        var skip_inline_for_tco = self_tco_target || is_scc_peer;
        if !skip_inline_for_tco && is_tail && squid_direct_writer::tailCallsEnabled() {
            var cbud: i64 = 64;
            if bodyContainsCall(tm, body.root, cbud) { skip_inline_for_tco = true; }
        }
        let inline_hint = tm.binding(target.binding).capability_parameters.inline_hint;
        let is_force_inline = inline_hint == ast::compiler_hint_inline;
        let is_cold = ast::isNoInlineHint(inline_hint);
        var caller_is_cold = false;
        let caller_key = g.s.instances[f.instance_id].key;
        if caller_key.kind == emit::InstanceKind.named && g.hasUnit(caller_key.unit) {
            caller_is_cold = g.units[caller_key.unit - 1].binding(caller_key.id).capability_parameters.inline_hint == ast::compiler_hint_cold;
        }
        if !is_cold && !self_tco_target && !is_scc_peer && f.forward_depth < 8 && evidence_context == 0 {
            f.forward_depth += 1;
            if flat_sum_here { f.pending_flat_sum_node = id; }
            let forwarded, was_forwarded, error = forward(g, f, tm, body, direct, callee, after, id, elide_nan, elide_narrow);
            f.pending_flat_sum_node = 0;
            f.forward_depth -= 1;
            if error != Error.none { return neverVal(), error; }
            if was_forwarded { g.recordInlined(target.unit, target.binding); }
            value = forwarded;
            has_value = was_forwarded;
        }
        var has_direct_array_arg = false;
        for at in 0..(direct.len as i64) {
            let av = g.s.vals[direct.start + at];
            if valHasDirectArray(g, f, av) {
                has_direct_array_arg = true;
                break;
            }
        }
        let has_own_param = tm.binding(target.binding).capability_parameters.own != 0;
        let can_flat_sum, _, _, _, sum_is_flat = canFlatten2VariantUnitSum(g, f, after, id);
        let cold_needs_inline = (can_flat_sum && !sum_is_flat) || has_own_param;
        let effective_cold = caller_is_cold && !cold_needs_inline;
        var factory: u32 = 0;
        if !has_value && !dest_here && !flat_sum_here && !effective_cold && !is_cold &&
            !g.s.replaying && !body.exported {
            if tagOf(g, after) == wasmty::Tag.function {
                if evidence_context == 0 { factory = returnedClosureRoot(g, tm, body, direct); }
                // A stream factory constructs the actual closures under
                // the callee's evidence. Each driver retains that context.
                if factory == 0 { factory = returnedStreamRoot(g, tm, body, direct, after); }
            } else if is_force_inline && tagOf(g, after) == wasmty::Tag.tuple {
                factory = literalClosureTuple(tm, body);
                if factory == 0 && evidence_context == 0 && direct.len == 1 {
                    factory = returnedTupleRoot(g, tm, body, g.s.vals[direct.start].ty);
                }
            }
        }
        // A concrete stream consumer needs the same callback environment
        // as a generic one. Keep it with the caller when both targets are
        // known, subject to the normal small-body budget.
        var inline_consumer = false;
        if !has_value && !is_cold && !effective_cold && !body.exported && !g.s.replaying &&
            !skip_inline_for_tco && evidence_context == 0 && f.inline_depth < 4 &&
            tagOf(g, after) != wasmty::Tag.function {
            for at in 0..(direct.len as i64) {
                let v = g.s.vals[direct.start + at];
                if v.len != 2 || tagOf(g, v.ty) != wasmty::Tag.function { continue; }
                let arg = g.types.node(v.ty);
                if tagOf(g, arg.a) != wasmty::Tag.function || tagOf(g, arg.b) != wasmty::Tag.function { continue; }
                if findKnownClosure(f, w(g, v, 0), w(g, v, 1)) < 0 { continue; }
                if body.scheme.obligations.len == 0 && !isStreamType(g, v.ty) { continue; }
                var budget: i64 = 240;
                inline_consumer = canInlineBody(g, tm, body.root, target, budget, true);
                break;
            }
        }
        if direct.len == 3 && !has_value && !effective_cold && !is_cold && !body.exported &&
            !g.s.replaying && evidence_context == 0 && tagOf(g, g.s.vals[direct.start].ty) == wasmty::Tag.function &&
            forwardsStreamDriver(g, target) {
            let step = g.s.vals[direct.start + 1];
            let seed = g.s.vals[direct.start + 2];
            inline_consumer = knownStreamPipeline(g, f, step, seed);
        }
        // For a small helper in a loop, expose a stateless fallback to
        // the caller without expanding arbitrary handler bodies.
        var inline_operation = false;
        if !has_value && f.loop_depth > 0 && f.lexical_len > 0 && f.lexical_len <= 16 && f.inline_depth < 8 &&
            !is_cold && !effective_cold && !skip_inline_for_tco && !body.exported && !g.s.replaying &&
            firstHandler(g, f, tm, body) + 1 == f.lexical_len && simpleHandler(g, f.lexical[f.lexical_len - 1].instance) {
            var budget: i64 = 48;
            var margin = budget;
            inline_operation = canInlineBodyMargin(g, tm, body.root, InlineCandidate { binding: target, operation: true }, budget, margin);
        }
        var inline_reader = false;
        if !has_value && !effective_cold && !is_cold && !body.exported && f.inline_depth < 10 &&
            direct.len > 0 && tagOf(g, g.s.vals[direct.start].ty) == wasmty::Tag.view {
            let v = g.s.vals[direct.start];
            var budget: i64 = 40;
            if tagOf(g, after) == wasmty::Tag.view && viewMemKind(g, f, v) == 1 {
                // A returned slice loses its known host memory across a call.
                // Keep small adapters local so each load needs no memory switch.
                var scan: i64 = 40;
                inline_reader = canInlineBody(g, tm, body.root, target, budget) &&
                    !bodyContainsLoop(tm, body.root, scan);
            } else if isScalarTag(tagOf(g, after)) {
                // A scalar reader pays for four parameter words and slice
                // validation per call. Allow a bounded chain through wrappers.
                inline_reader = canInlineBody(g, tm, body.root, target, budget) &&
                    startsWithViewRead(g, tm, body.root, parameters[0].binding, 24);
            }
            if inline_reader && !mayFork(g, f) && viewMemKind(g, f, v) == 0 &&
                findDirectArrayBySlot(f, w(g, v, 0)) < 0 && f.checked_views_len < max_checked_views &&
                findCheckedView(f, w(g, v, 0), w(g, v, 1), w(g, v, 2), w(g, v, 3)) < 0 {
                let elem, err = elementOf(g, f, v.ty, id);
                if err != Error.none { return neverVal(), err; }
                let step, serr = stride(g, f, elem, id);
                if serr != Error.none { return neverVal(), serr; }
                let _ = precheckGuestView(g, f, v, step, id);
            }
        }
        var call_arg_nodes: u32[16] = [0; 16];
        var call_arg_len: i64 = 0;
        if id != 0 {
            let cm .= g.units[f.unit - 1];
            if cm.node(id).tag == core::Tag.call {
                let cargs = cm.call(id).arguments;
                if cargs.len == (direct.len as i64) && cargs.len <= 16 {
                    for ci in 0..cargs.len { call_arg_nodes[ci] = cargs[ci]; }
                    call_arg_len = cargs.len;
                }
            } else if cm.node(id).tag == core::Tag.apply {
                var rev_a: u32[16] = [0; 16];
                var rev_n: i64 = 0;
                var ap = id;
                while cm.node(ap).tag == core::Tag.apply && rev_n < 16 {
                    rev_a[rev_n] = cm.node(ap).b;
                    rev_n += 1;
                    ap = cm.node(ap).a;
                }
                if rev_n == (direct.len as i64) {
                    for ci in 0..rev_n { call_arg_nodes[ci] = rev_a[rev_n - 1 - ci]; }
                    call_arg_len = rev_n;
                }
            }
        }
        let effective_force_inline = (is_force_inline && !effective_cold) || has_direct_array_arg || inline_consumer || inline_operation || factory != 0 || inline_reader;
        if has_direct_array_arg { skip_inline_for_tco = false; }
        let max_inline_depth: u32 = if effective_force_inline { 20 } else if effective_cold { 1 } else { 3 };
        if !is_cold && !has_value && !skip_inline_for_tco && f.inline_depth < max_inline_depth {
            if flat_sum_here { f.pending_flat_sum_node = id; }
            if dest_here { f.pending_dest_node = id; }
            let inlined, was_inlined, ierr = inlineSmall(g, f, target, direct, callee, after, id, elide_nan, effective_force_inline, evidence_context, effective_cold, factory);
            f.pending_flat_sum_node = 0;
            f.pending_dest_node = 0;
            if ierr != Error.none { return neverVal(), ierr; }
            if was_inlined {
                g.recordInlined(target.unit, target.binding);
                value = inlined;
                has_value = true;
            }
        }
        if !has_value {
            let m .= g.units[f.unit - 1];
            var spec_id: u32 = 0;
            let caller_inferring = g.s.instances[f.instance_id].inferring;
            var call_spec = emit::CallSpec { len: 0, depth: f.call_spec_depth };
            var constants: ConstU32[4] = [ConstU32 {}; 4];
            var any_comptime_u32 = false;
            if body.scheme.variables.len != 0 {
                var probe_env = Env {};
                g.types.match_(tm, tm.binding(body.binding).ty, callee, probe_env);
                if hasUnboundSchemeVar(g, tm, body, probe_env) {
                    let site_core_ty = siteCalleeCoreType(m, id);
                    if site_core_ty != 0 {
                        var filled_env = probe_env;
                        matchCoreEffectRows(g, tm, tm.binding(body.binding).ty, m, site_core_ty, f.env, filled_env, 0);
                        for v in tm.types.list(body.scheme.variables) {
                            let _, was_bound = g.types.envGet(probe_env, tm.unit, v);
                            if !was_bound {
                                let bound_ty, now_bound = g.types.envGet(filled_env, tm.unit, v);
                                if now_bound && call_spec.effect_vars_len < 8 {
                                    let slot = call_spec.effect_vars_len as i64;
                                    call_spec.effect_var_ids[slot] = v;
                                    call_spec.effect_var_tys[slot] = bound_ty;
                                    call_spec.effect_vars_len += 1;
                                }
                            }
                        }
                    }
                }
            }
            let body_span = tm.span(body.root);
            let body_span_bytes: u32 = if body_span.end > body_span.start { body_span.end - body_span.start } else { 0 };
            var body_nodes: i64 = 0;
            if !body.exported && evidence_context == 0 && !caller_inferring && (g.module.has_host_ro || body_span_bytes > 4096) {
                countAstNodesBounded(tm, body.root, body_nodes, 2049);
            }
            var has_worker_arr_arg = false;
            if f.worker_spec >= 0 {
                for at in 0..(direct.len as i64) {
                    let arg_v = g.s.vals[direct.start + at];
                    if tagOf(g, arg_v.ty) == wasmty::Tag.view &&
                        findWorkerV(g, f, w(g, arg_v, 0), w(g, arg_v, 1)) >= 0 {
                        has_worker_arr_arg = true;
                        break;
                    }
                    if tagOf(g, arg_v.ty) == wasmty::Tag.array &&
                        (findWorkerR(g, f, w(g, arg_v, 0), w(g, arg_v, 1)) >= 0 ||
                         findWorkerM(g, f, w(g, arg_v, 0), w(g, arg_v, 1)) >= 0) {
                        has_worker_arr_arg = true;
                        break;
                    }
                }
            }
            if !body.exported && evidence_context == 0 &&
                (f.const_u32_len > 0 || (!caller_inferring && (g.module.has_host_ro || (f.call_spec_depth < 3 && f.known_closures_len > 0)))) {
                var small_range = false;
                let allow_cc = !caller_inferring && !has_worker_arr_arg && f.call_spec_depth < 3 && (f.known_closures_len > 0 || f.const_u32_len > 0);
                let allow_view_spec = !caller_inferring && g.module.has_host_ro && body_nodes <= 2048;
                for at in 0..(direct.len as i64) {
                    if at >= 32 { break; }
                    let arg_v = g.s.vals[direct.start + at];
                    if allow_view_spec && tagOf(g, arg_v.ty) == wasmty::Tag.view {
                        let vm = viewMemKind(g, f, arg_v);
                        if vm == 1 {
                            call_spec.host_ro_mask |= (1 as u32) << (at as u32);
                        } else if vm == 0 {
                            call_spec.guest_view_mask |= (1 as u32) << (at as u32);
                        }
                    }
                    if !has_worker_arr_arg && arg_v.ty == wasmty::u32_ && call_spec.constants_len < 4 && f.const_u32_len > 0 {
                        let fact, known = constU32(f, w(g, arg_v, 0), true);
                        var ct_budget: i64 = 256;
                        let used_comptime = known && fact.value <= 256 &&
                            bodyUsesComptimeU32(tm, body.root, ct_budget, parameters[at].binding);
                        if used_comptime || (allow_cc && known && fact.value <= 32) {
                            let slot = call_spec.constants_len as i64;
                            constants[slot] = fact;
                            call_spec.constants[slot] = emit::ConstantArgument { at as u8, fact.value };
                            call_spec.constants_len += 1;
                            if used_comptime {
                                small_range = true;
                                any_comptime_u32 = true;
                            } else if !small_range {
                                var budget: i64 = 256;
                                small_range = bodyContainsLoop(tm, body.root, budget, parameters[at].binding);
                            }
                        }
                    }
                    if !allow_cc { continue; }
                    if call_spec.len >= 8 || arg_v.len < 2 || arg_v.len > 16 { continue; }
                    var off: i64 = 0;
                    while off + 1 < (arg_v.len as i64) && (call_spec.len as i64) < 8 {
                        let kci = findKnownClosure(f, w(g, arg_v, off), w(g, arg_v, off + 1));
                        if kci >= 0 {
                            let kc = f.known_closures[kci];
                            var slot_ok = kc.evidence_context == 0 && (kc.kind == 1 || kc.kind == 2 || kc.kind == 3) &&
                                kc.cap_count <= 4 && g.types.concrete(kc.full_ty, 0);
                            var sl = emit::ClosureSpecSlot {
                                param_idx: at as u8,
                                word_off: off as u8,
                                kind: kc.kind,
                                cap_count: kc.cap_count,
                                unit: kc.unit,
                                id: kc.id,
                                full_ty: kc.full_ty,
                                cap_bindings: kc.cap_bindings,
                                lambda_env: kc.lambda_env,
                            };
                            if slot_ok {
                                for ci in 0..(kc.cap_count as i64) {
                                    let cty = if kc.caps_from_env { kc.cap_tys[ci] } else { kc.caps[ci].ty };
                                    if !g.types.concrete(cty, 0) || tagOf(g, cty) == wasmty::Tag.cell {
                                        slot_ok = false;
                                        break;
                                    }
                                    sl.cap_tys[ci] = cty;
                                }
                            }
                            if slot_ok {
                                call_spec.slots[call_spec.len as i64] = sl;
                                call_spec.len += 1;
                            }
                            off += 2;
                        } else {
                            off += 1;
                        }
                    }
                }
                if !small_range { call_spec.constants_len = 0; }
                if call_spec.len > 0 || call_spec.constants_len > 0 {
                    call_spec.depth = f.call_spec_depth + 1;
                }
            }
            if !body.exported && !caller_inferring && evidence_context == 0 && f.call_spec_depth < 3 && id != 0 {
                for ai in 0..call_arg_len {
                    if call_spec.const_recs_len >= 4 { break; }
                    let arg_n = call_arg_nodes[ai];
                    if arg_n == 0 || m.node(arg_n).tag != core::Tag.reference { continue; }
                    let cref = m.reference(arg_n);
                    var resolved_cr = BindingRef { 0, 0 };
                    var has_cr = false;
                    if cref.unit == 0 || cref.unit == m.unit {
                        let cbk = m.binding(cref.binding).kind;
                        if cbk == iface::Kind.local || cbk == iface::Kind.parameter {
                            for ri in 0..f.const_rec_len {
                                if f.const_rec_bindings[ri] == cref.binding {
                                    resolved_cr = BindingRef { f.const_rec_units[ri], f.const_rec_targets[ri] };
                                    has_cr = true;
                                    break;
                                }
                            }
                        } else {
                            resolved_cr = g.resolve(m, cref);
                            has_cr = true;
                        }
                    } else {
                        resolved_cr = g.resolve(m, cref);
                        has_cr = true;
                    }
                    if !has_cr || resolved_cr.unit == 0 || !g.hasUnit(resolved_cr.unit) { continue; }
                    let crm .= g.units[resolved_cr.unit - 1];
                    let crbody .= crm.body(resolved_cr.binding);
                    if !crbody || crbody.is_function || crbody.exported { continue; }
                    if !constRecordObligationsPure(crm, crbody.scheme.obligations) { continue; }
                    if !constRecordHoldsFunctions(g, resolved_cr.unit, crbody.root) { continue; }
                    call_spec.const_recs[call_spec.const_recs_len as i64] = emit::ConstRecordArgument {
                        param_idx: ai as u8,
                        unit: resolved_cr.unit,
                        binding: resolved_cr.binding,
                    };
                    call_spec.const_recs_len += 1;
                }
                if call_spec.const_recs_len > 0 && call_spec.depth == 0 {
                    call_spec.depth = f.call_spec_depth + 1;
                }
            }
            var instance: u32 = 0;
            var error = Error.none;
            var resolved_parallel_spec = false;
            if f.lexical_len > 0 && f.lexical_len <= 16 && f.call_spec_depth < 4 &&
                !body.exported && !caller_inferring && !has_worker_arr_arg && evidence_context == 0 {
                specializeHandlers(g, f, tm, body, call_spec);
            }
            if call_spec.len > 0 || call_spec.constants_len > 0 || call_spec.const_recs_len > 0 || call_spec.host_ro_mask != 0 ||
                call_spec.guest_view_mask != 0 || call_spec.effect_vars_len > 0 || call_spec.handlers_len > 0 {
                let existing_spec = g.findCallSpec(call_spec);
                var reused_inst = false;
                if existing_spec != 0 {
                    let probe_key = emit::InstanceKey {
                        emit::InstanceKind.named, target.unit, target.binding, callee, existing_spec, evidence_context
                    };
                    let _, found_inst = g.find(probe_key);
                    if found_inst {
                        spec_id = existing_spec;
                        reused_inst = true;
                    }
                }
                var limit: u8 = 8;
                if !any_comptime_u32 {
                    let view_only = call_spec.len == 0 && call_spec.constants_len == 0 && call_spec.const_recs_len == 0 && call_spec.handlers_len == 0 &&
                        (call_spec.host_ro_mask != 0 || call_spec.guest_view_mask != 0);
                    if call_spec.constants_len > 0 { limit = 4; }
                    else if !view_only && body_nodes > 1024 { limit = 2; }
                    else if !reused_inst && smallVisitorContext(g, tm, body, direct, call_spec) { limit = 24; }
                }
                if !reused_inst && g.s.parallel_readonly && call_spec.effect_vars_len == 0 && emit::expectRefusedSpec(g, target, call_spec, limit) {
                    emit::recordRefusedSpec(g, target, callee, call_spec, limit, evidence_context);
                } else if !reused_inst && g.s.parallel_readonly {
                    for ci in 0..(call_spec.constants_len as i64) { useConstU32(constants[ci]); }
                    let pinst, perr = g.namedWithParallelSpec(target, callee, call_spec, limit, false, m, id, evidence_context);
                    if perr != Error.none { return neverVal(), perr; }
                    instance = pinst;
                    resolved_parallel_spec = true;
                } else {
                    if !reused_inst {
                        let chosen, accepted = g.allocateCallSpec(target, call_spec, limit);
                        spec_id = chosen;
                        if !accepted && call_spec.len > 0 {
                            reportDecision(g, f, id, "callback-context", "declined", "budget");
                        }
                    }
                    if spec_id != 0 {
                        for ci in 0..(call_spec.constants_len as i64) { useConstU32(constants[ci]); }
                    }
                }
            }
            if !resolved_parallel_spec {
                instance, error = g.namedWithSpec(target, callee, spec_id, false, m, id, evidence_context);
                if error != Error.none { return neverVal(), error; }
            }
            if g.s.instances[instance].inferring { return neverVal(), g.fail(m, id, "recursion through a function whose result type its body determines"); }
            let instance_parameters = g.s.instances[instance].parameters;
            for at in 0..(direct.len as i64) {
                let argument = g.s.vals[direct.start + at];
                let parameter = g.s.tys[instance_parameters.start + at];
                let width, error = layoutLen(g, f, parameter, id);
                if error != Error.none { return neverVal(), error; }
                if width != argument.len {
                    g.failOpen(m, id);
                    g.put("argument of ");
                    g.putNumber(argument.len);
                    g.put(" words for a ");
                    g.put(wasmty::tagName(tagOf(g, parameter)));
                    g.put(" parameter of ");
                    g.putNumber(width);
                    g.put(" words");
                    return neverVal(), g.failClose();
                }
            }
            for at in 0..(direct.len as i64) {
                let merr = materializeVal(g, f, g.s.vals[direct.start + at]);
                if merr != Error.none { return neverVal(), merr; }
            }
            var tco_ok = is_tail && f.self_tco_loop != 0xffffffff && instance == f.instance_id && direct.len == f.self_tco_inputs.len;
            if tco_ok {
                let self_spec_id = g.s.instances[f.instance_id].key.parent;
                if self_spec_id != 0 && ((self_spec_id - 1) as i64) < g.s.call_specs.len {
                    let sspec = g.s.call_specs[(self_spec_id - 1) as i64];
                    for si in 0..(sspec.len as i64) {
                        let sl = sspec.slots[si];
                        if sl.cap_count > 0 && (sl.param_idx as i64) < (direct.len as i64) {
                            let arg_v = g.s.vals[direct.start + (sl.param_idx as i64)];
                            let param_v = g.s.vals[f.self_tco_inputs.start + (sl.param_idx as i64)];
                            if !sameWords(g, arg_v, param_v) {
                                tco_ok = false;
                                break;
                            }
                        }
                    }
                }
            }
            if tco_ok {
                // Default MVP self-tail-call-to-loop: push changing argument words onto the
                // Wasm stack, pop in reverse into parameter locals (parallel-swap safe!),
                // clear non-invariant caches, and jump back to the function's TCO loop header.
                var changed_mask: u32 = 0;
                for at in 0..(direct.len as i64) {
                    let arg_v = g.s.vals[direct.start + at];
                    let param_v = g.s.vals[f.self_tco_inputs.start + at];
                    if !sameWords(g, arg_v, param_v) {
                        if at < 32 { changed_mask |= ((1 as u32) << (at as u32)); }
                        push(g, arg_v);
                    }
                }
                var at = direct.len as i64;
                while at > 0 {
                    at -= 1;
                    let param_v = g.s.vals[f.self_tco_inputs.start + at];
                    if at < 32 && ((changed_mask >> (at as u32)) & 1) == 0 { continue; }
                    invalidateCheckedArrayVal(g, f, param_v);
                    var wi = param_v.len as i64;
                    while wi > 0 {
                        wi -= 1;
                        lset(g, w(g, param_v, wi));
                    }
                }
                var keep_ca: i64 = 0;
                for ci in 0..f.checked_arrays_len {
                    let ca = f.checked_arrays[ci];
                    var clob = false;
                    for pi in 0..(direct.len as i64) {
                        if pi < 32 && ((changed_mask >> (pi as u32)) & 1) == 0 { continue; }
                        let pv = g.s.vals[f.self_tco_inputs.start + pi];
                        if hasWord(g, pv, ca.slot) || hasWord(g, pv, ca.generation) { clob = true; break; }
                    }
                    if !clob && ca.depth <= f.self_tco_loop {
                        f.checked_arrays[keep_ca] = ca;
                        keep_ca += 1;
                    }
                }
                f.checked_arrays_len = keep_ca;
                var keep_cg: i64 = 0;
                for ci in 0..f.checked_grows_len {
                    let cg = f.checked_grows[ci];
                    var clob = false;
                    for pi in 0..(direct.len as i64) {
                        if pi < 32 && ((changed_mask >> (pi as u32)) & 1) == 0 { continue; }
                        let pv = g.s.vals[f.self_tco_inputs.start + pi];
                        if hasWord(g, pv, cg.slot) || hasWord(g, pv, cg.generation) { clob = true; break; }
                    }
                    if !clob && cg.depth <= f.self_tco_loop {
                        f.checked_grows[keep_cg] = cg;
                        keep_cg += 1;
                    }
                }
                f.checked_grows_len = keep_cg;
                var keep_kc: i64 = 0;
                for ci in 0..f.known_closures_len {
                    let kc = f.known_closures[ci];
                    var clob = false;
                    for pi in 0..(direct.len as i64) {
                        if pi < 32 && ((changed_mask >> (pi as u32)) & 1) == 0 { continue; }
                        let pv = g.s.vals[f.self_tco_inputs.start + pi];
                        if hasWord(g, pv, kc.fn_local) || hasWord(g, pv, kc.env_local) { clob = true; break; }
                    }
                    if !clob && kc.depth <= f.self_tco_loop {
                        f.known_closures[keep_kc] = kc;
                        keep_kc += 1;
                    }
                }
                f.known_closures_len = keep_kc;
                f.checked_views_len = 0;
                f.checked_elems_len = 0;
                f.checked_bounds_len = 0;
                f.checked_le_len = 0;
                f.checked_ge_const_len = 0;
                f.const_tags_len = 0;
                // All argument words have been rebound. A pointer argument
                // could still refer to this pass, including a boxed record.
                if f.allocates && !f.direct_returns && !squid_direct_writer::singleShotEnabled() && !mayFork(g, f) &&
                    f.handles_len == 0 && f.lexical_len == 0 && !f.handler_storage.active &&
                    memoryFreeValues(g, f.self_tco_inputs) {
                    let frame .= g.s.labels[f.physical_labels_base];
                    frame.has_release = true;
                    releaseUnescaped(g, f, frame.release_owner, frame.release_stack);
                    invalidateOwnerLifetime(f);
                }
                br(g, f, OP_br, f.self_tco_loop);
                return neverVal(), Error.none;
            }
            // Use the finalized scheme. Inlined bodies and all earlier
            // dispatch arms have already contributed their own sources.
            if g.s.rt.abort_pending != 0 && !nonAbortingCall(g, f, tm, body) {
                f.abort_sources += 1;
            }
            var call_spec_idx: i64 = -1;
            var call_peer_idx: i64 = -1;
            var external_worker_call = false;
            if f.worker_spec >= 0 {
                let spec = g.s.worker_specs[f.worker_spec];
                for si in 0..(spec.scc_len as i64) {
                    if spec.scc_insts[si] == instance {
                        call_spec_idx = f.worker_spec;
                        call_peer_idx = si;
                        break;
                    }
                }
            }
            let par_spec_blocked = resolved_parallel_spec &&
                (call_spec.len != 0 || call_spec.constants_len != 0 || call_spec.effect_vars_len != 0 || call_spec.handlers_len != 0 ||
                 (call_spec.host_ro_mask == 0 && call_spec.guest_view_mask == 0 && call_spec.const_recs_len == 0));
            let fork_caller = g.s.has_rt && mayFork(g, f);
            if call_peer_idx < 0 && instance != f.instance_id && !par_spec_blocked && (!fork_caller || f.exported) && !g.s.instances[f.instance_id].inferring {
                let ext_spec, ext_peer = resolveWorkerSpec(g, instance, true);
                if g.s.parallel_aborted { return neverVal(), Error.unsupported; }
                if ext_spec >= 0 && ext_peer >= 0 {
                    let sp = g.s.worker_specs[ext_spec];
                    var ext_ok = !fork_caller;
                    for at in 0..(direct.len as i64) {
                        let pmode = sp.param_modes[at];
                        if pmode == 1 || pmode == 2 || pmode == 3 {
                            let av = g.s.vals[direct.start + at];
                            let da_i = findDirectArrayBySlot(f, w(g, av, 0));
                            if tagOf(g, av.ty) != wasmty::Tag.array || (da_i >= 0 && (pmode == 3 || isDirectNonAos(f.direct_arrays[da_i]))) {
                                ext_ok = false;
                                break;
                            }
                        }
                    }
                    if ext_ok && preferCheckedWorker(g, f, sp, direct, target) {
                        call_spec_idx = ext_spec;
                        call_peer_idx = ext_peer;
                        external_worker_call = true;
                    } else if f.exported && sp.drop_param != 0xff {
                        // The shared wrapper validates generation only. Guard the
                        // exported owner here even when taking the ordinary entry.
                        checkMutableForAddress(g, f, g.s.vals[direct.start + sp.drop_param]);
                    }
                }
            }
            // Never put private view words on an ordinary ABI call, even
            // when a specialization budget or parallel replay intervenes.
            if f.worker_v >= 0 {
                for at in 0..(direct.len as i64) {
                    let v = g.s.vals[direct.start + at];
                    if tagOf(g, v.ty) != wasmty::Tag.view || findWorkerV(g, f, w(g, v, 0), w(g, v, 1)) < 0 { continue; }
                    if call_spec_idx < 0 || g.s.worker_specs[call_spec_idx].param_modes[at] != 5 {
                        return neverVal(), g.fail(m, id, "private view requires a checked consumer");
                    }
                }
            }
            if call_spec_idx >= 0 && call_peer_idx >= 0 {
                let spec = g.s.worker_specs[call_spec_idx];
                if !external_worker_call && f.peel_force_leaf && call_peer_idx == f.worker_scc_idx && spec.scc_len == 1 {
                    let peeled, perr = emitPeelLeafCall(g, f, direct, id);
                    if perr != Error.none { return neverVal(), perr; }
                    value = peeled;
                } else if !external_worker_call && f.tag_peel_active && !f.tag_peel_in_progress && call_peer_idx == f.worker_scc_idx && spec.scc_len == 1 {
                    let peeled, perr = emitTagPeelCall(g, f, spec, direct, id);
                    if perr != Error.none { return neverVal(), perr; }
                    value = peeled;
                } else {
                    var leaf_exit: u32 = 0;
                    var leaf_value = neverVal();
                    if !external_worker_call && call_peer_idx == f.worker_scc_idx && spec.scc_len == 1 &&
                        spec.no_scope_alloc && spec.drop_param == 0xff && f.assoc_tco_local != 0xffffffff &&
                        f.inline_depth == 0 && direct.len <= 8 {
                        let exit, result, err = openRecordLeafReturn(g, f, spec, direct, id);
                        if err != Error.none { return neverVal(), err; }
                        leaf_exit = exit;
                        leaf_value = result;
                    }
                    for at in 0..(direct.len as i64) {
                        let arg_v = g.s.vals[direct.start + at];
                        let pmode = spec.param_modes[at];
                        if pmode == 5 {
                            let e = pushWorkerView(g, f, arg_v, id);
                            if e != Error.none { return neverVal(), e; }
                        } else if pmode == 3 {
                            let entry_loc = ensureCheckedGrow(g, f, arg_v);
                            if external_worker_call && f.exported { checkMutableOwner(g, f, arg_v, entry_loc); }
                            lget(g, entry_loc);
                        } else if pmode == 1 || pmode == 2 {
                            let base_loc, len_loc = ensureCheckedArray(g, f, arg_v);
                            if external_worker_call && f.exported && pmode == 2 { checkMutableOwner(g, f, arg_v); }
                            lget(g, base_loc);
                            lget(g, len_loc);
                        } else if pmode == 4 {
                            for vi in 0..((arg_v.len as i64) / 4) {
                                let vloc = packF32x4Cached(g, f, w(g, arg_v, vi * 4), w(g, arg_v, vi * 4 + 1), w(g, arg_v, vi * 4 + 2), w(g, arg_v, vi * 4 + 3));
                                lget(g, vloc);
                            }
                        } else {
                            push(g, arg_v);
                        }
                    }
                    pushCheckedLeaves(g, f, direct, spec, id);
                    callf(g, spec.scc_fns[call_peer_idx]);
                    var returned_entry: u32 = 0xffffffff;
                    if spec.checked_return {
                        returned_entry = local32(g, f);
                        lset(g, returned_entry);
                    }
                    f.checked_elems_len = 0;
                    let res_ty = g.s.instances[instance].result;
                    if !spec.no_scope_alloc {
                        let holds, herr = g.holdsMemory(res_ty);
                        if herr != Error.none { return neverVal(), herr; }
                        if holds { noteAllocation(f); }
                    }
                    if spec.drop_param != 0xff {
                        let drop_arg = g.s.vals[direct.start + (spec.drop_param as i64)];
                        let popped, perr = popWorkerResult(g, f, res_ty, spec.drop_word_start, drop_arg, id);
                        if perr != Error.none { return neverVal(), perr; }
                        value = popped;
                    } else {
                        let popped, perr = pop(g, f, res_ty, id);
                        if perr != Error.none { return neverVal(), perr; }
                        value = popped;
                    }
                    let transferred = external_worker_call && leaf_exit == 0 && evidence_context == 0 &&
                        !spec.is_recursive && applyFieldReturn(g, f, target, direct, value);
                    // Invalidate CheckedArray ONLY for potentially resized `own` args (Mode 3 or
                    // non-worker own params); keep Mode-2 non-resizing arrays and Mode-3 CheckedGrow entries!
                    let own_mask = tm.binding(body.binding).capability_parameters.own;
                    var invalidate_fields = f.evidence_context != 0;
                    for at in 0..(direct.len as i64) {
                        if transferred { break; }
                        let arg_v = g.s.vals[direct.start + at];
                        let atag = tagOf(g, arg_v.ty);
                        if atag == wasmty::Tag.provider || atag == wasmty::Tag.state_provider || atag == wasmty::Tag.cell {
                            invalidate_fields = true;
                        }
                        let pmode = spec.param_modes[at];
                        if pmode == 1 { continue; }
                        if pmode == 2 {
                            if isMutableOwnerTag(atag) {
                                let elem = g.types.node(arg_v.ty).a;
                                let elem_holds, herr = g.contentsHoldMemory(elem);
                                if herr != Error.none || elem_holds { invalidate_fields = true; }
                            } else {
                                invalidate_fields = true;
                            }
                            continue;
                        }
                        if pmode == 3 || (own_mask != 0 && (at >= 32 || ((own_mask >> (at as u32)) & 1) != 0)) {
                            if pmode == 3 && atag == wasmty::Tag.array {
                                let elem = g.types.node(arg_v.ty).a;
                                let elem_holds, herr = g.contentsHoldMemory(elem);
                                if herr != Error.none || elem_holds { invalidate_fields = true; }
                                invalidateCheckedOwner(g, f, arg_v);
                            } else if !invalidateOwnedFlatVal(g, f, arg_v) {
                                invalidate_fields = true;
                                invalidateCheckedContainers(f, guestCallCanKeepBorrows(g, f), !f.exported);
                                if arg_v.len == 1 { dropBoxFieldVals(f, w(g, arg_v, 0), true); }
                                break;
                            }
                        }
                    }
                    if invalidate_fields {
                        dropCachedFieldVals(f, !f.exported);
                        for at in 0..(direct.len as i64) {
                            if own_mask != 0 && (at >= 32 || ((own_mask >> (at as u32)) & 1) != 0) {
                                let av = g.s.vals[direct.start + at];
                                if av.len == 1 { dropBoxFieldVals(f, w(g, av, 0), true); }
                            }
                        }
                    }
                    let worker_own_writable = !body.runtime && !f.exported && leaf_exit == 0 && evidence_context == 0 &&
                        allOwnArgsWritable(g, f, tm, body, direct);
                    if body.runtime {
                        invalidateOwnerLifetime(f);
                    } else {
                        if !coreCallTypeIsPure(tm, body.scheme.root, param_count) {
                            invalidateGuestEffects(g, f);
                        }
                        if leaf_exit == 0 && evidence_context == 0 {
                            applyOwnerReturn(g, f, target, direct, value, callee, id, worker_own_writable);
                        }
                    }
                    if spec.checked_return {
                        // applyOwnerReturn grants writability only for fresh
                        // results or a writable owner passed by the caller.
                        recordCheckedGrow(f, w(g, value, 0), w(g, value, 1), returned_entry);
                    }
                    if leaf_exit != 0 {
                        lget(g, w(g, value, 0)); lset(g, w(g, leaf_value, 0));
                        close(g, f);
                        value = leaf_value;
                    }
                }
                has_value = true;
            }
            if !has_value && is_tail && f.assoc_tco_local == 0xffffffff &&
                ordinaryReturnABI(g, f) &&
                squid_direct_writer::tailCallsEnabled() && !g.s.instances[f.instance_id].inferring &&
                g.s.instances[instance].result == g.s.instances[f.instance_id].result &&
                g.s.instances[f.instance_id].result != wasmty::never {
                // Opt-in Wasm 3.0 `return_call` (0x12) for non-self / mutual tail calls.
                for at in 0..(direct.len as i64) { push(g, g.s.vals[direct.start + at]); }
                opIndex(g, OP_return_call, g.s.instances[instance].function);
                f.emitted_return_call = true;
                f.checked_elems_len = 0;
                return neverVal(), Error.none;
            }
            if !has_value {
                let call_own_writable = !body.runtime && !f.exported && evidence_context == 0 &&
                    allOwnArgsWritable(g, f, tm, body, direct);
                for at in 0..(direct.len as i64) { push(g, g.s.vals[direct.start + at]); }
                callf(g, g.s.instances[instance].function);
                f.checked_elems_len = 0;
                let pure_call = !body.runtime && coreCallTypeIsPure(tm, body.scheme.root, param_count);
                if body.runtime {
                    invalidateOwnerLifetime(f);
                } else {
                    if !pure_call {
                        invalidateGuestEffects(g, f);
                        for at in 0..(direct.len as i64) {
                            let atag = tagOf(g, g.s.vals[direct.start + at].ty);
                            if atag == wasmty::Tag.provider || atag == wasmty::Tag.state_provider || atag == wasmty::Tag.cell {
                                dropCachedFieldVals(f, !f.exported);
                                break;
                            }
                        }
                    }
                }
                let w_idx, has_w = g.s.worker_map.get(instance as u64);
                let skip_alloc_note = has_w && w_idx != 0 && ((w_idx - 1) as i64) < g.s.worker_specs.len && g.s.worker_specs[(w_idx - 1) as i64].no_scope_alloc;
                if skip_alloc_note {
                    let returned, error = pop(g, f, g.s.instances[instance].result, id);
                    if error != Error.none { return neverVal(), error; }
                    value = returned;
                } else {
                    let returned, error = received(g, f, g.s.instances[instance].result, id);
                    if error != Error.none { return neverVal(), error; }
                    value = returned;
                }
                if !body.runtime && (evidence_context != 0 || !applyFieldReturn(g, f, target, direct, value)) {
                    invalidateOwnCallArgs(g, f, tm.binding(body.binding).capability_parameters.own, direct, guestCallCanKeepBorrows(g, f));
                }
                if !body.runtime && evidence_context == 0 { applyOwnerReturn(g, f, target, direct, value, callee, id, call_own_writable); }
            }
        }
        if param_count < (arguments.len as i64) {
            let rem_args = Vals { arguments.start + (param_count as u32), ((arguments.len as i64) - param_count) as u32 };
            if value.len == 2 && squid_direct_lambda_sets::active(g) && !g.s.replaying {
                let off, len = squid_direct_lambda_sets::setOfGlobalResult(g, target.unit, target.binding);
                recordTargets(g, f, value, id, off, len);
            }
            let applied, error = applyEvaluatedChain(g, f, value, rem_args, id, tail_here, elide_nan);
            if error != Error.none { return applied, error; }
            value = applied;
        }
        return value, Error.none;
    }
    let tail_const = f.tail_call_node == id;
    f.tail_call_node = 0;
    if body && !body.is_function && tm.node(body.root).tag == core::Tag.reference && f.forward_depth < 8 {
        let next = g.resolve(tm, tm.reference(body.root));
        if next != target {
            g.recordInlined(target.unit, target.binding);
            f.forward_depth += 1;
            if tail_const { f.tail_call_node = id; }
            let forwarded, ferr = callTarget(g, f, next, arguments, callee, result, id, elide_nan);
            f.tail_call_node = 0;
            f.forward_depth -= 1;
            return forwarded, ferr;
        }
    }
    let node, has_alias = primitiveAlias(tm, target.binding);
    if has_alias {
        g.recordInlined(target.unit, target.binding);
        return applyPrimitive(g, f, tm.primitive(node), arguments, callee, result, target, id, elide_nan, elide_narrow);
    }
    // A constant holding a function value: apply via known closures / lambda sets.
    var value, error = namedValue(g, f, target, callee, id);
    if error != Error.none { return value, error; }
    if value.len == 2 && squid_direct_lambda_sets::active(g) && !g.s.replaying {
        let off, len = squid_direct_lambda_sets::setOfGlobal(g, target.unit, target.binding);
        recordTargets(g, f, value, id, off, len);
    }
    return applyEvaluatedChain(g, f, value, arguments, id, tail_const, elide_nan);
}
fn namedValue(g: Generator&, f: Fn&, target: BindingRef, ty: Ty, id: u32) -> Val, Error {
    let instance, error = g.namedWith(target, ty, false, g.units[f.unit - 1], id, evidenceContext(g, f, target, id));
    if error != Error.none { return neverVal(), error; }
    callf(g, g.s.instances[instance].function);
    return received(g, f, ty, id);
}
fn applyPrimitive(g: Generator&, f: Fn&, primitive: core::Primitive, arguments: Vals, callee: Ty, result: Ty, target: BindingRef, id: u32, elide_nan: bool = false, elide_narrow: bool = false) -> Val, Error {
    let m .= g.units[f.unit - 1];
    if primitive.kind != core::PrimitiveKind.scalar { return neverVal(), g.fail(m, id, "array primitives are not supported yet"); }
    if arguments.len < primitive.arity {
        let rest, error = restType(g, f, callee, arguments.len, id);
        if error != Error.none { return neverVal(), error; }
        return partial(g, f, emit::InstanceKind.primitive, target, rest, arguments, id);
    }
    if arguments.len > primitive.arity { return neverVal(), g.fail(m, id, "primitive over-application"); }
    if arguments.len == 2 {
        let lhs_v = g.s.vals[arguments.start];
        let rhs_v = g.s.vals[arguments.start + 1];
        if lhs_v.len == 1 && rhs_v.len == 1 {
            let lcar = g.types.carrier(lhs_v.ty);
            let rcar = g.types.carrier(rhs_v.ty);
            if lcar == wasmty::u32_ && rcar == wasmty::u32_ &&
                emitU32StrengthReduction(g, f, primitive.op, 0, lhs_v, 0, rhs_v) {
                return pop(g, f, result, id);
            }
            if lcar == wasmty::u64_ && rcar == wasmty::u64_ &&
                emitU64StrengthReduction(g, f, primitive.op, 0, lhs_v, 0, rhs_v) {
                return pop(g, f, result, id);
            }
            if lcar == wasmty::i32_ && g.types.domainNonNeg(lhs_v.ty) {
                if primitive.op == core::Op.div || primitive.op == core::Op.rem {
                    let rc, rk = u32OperandConstant(g, f, 0, rhs_v, true);
                    if rk && (rc.value as! i32) > 0 && emitU32StrengthReduction(g, f, primitive.op, 0, lhs_v, 0, rhs_v) {
                        return pop(g, f, result, id);
                    }
                    if g.types.domainNonNeg(rhs_v.ty) || (rk && (rc.value as! i32) > 0) {
                        pushScalarOperand(g, f, 0, lhs_v);
                        pushScalarOperand(g, f, 0, rhs_v);
                        op(g, if primitive.op == core::Op.div { OP_i32_div_u } else { OP_i32_rem_u });
                        return pop(g, f, result, id);
                    }
                } else if primitive.op == core::Op.shift_right {
                    pushScalarOperand(g, f, 0, lhs_v);
                    pushScalarOperand(g, f, 0, rhs_v);
                    op(g, OP_i32_shr_u);
                    return pop(g, f, result, id);
                }
            }
            if lcar == wasmty::i64_ && g.types.domainNonNeg(lhs_v.ty) {
                if primitive.op == core::Op.div || primitive.op == core::Op.rem {
                    let rc, rk = u64OperandConstant(g, f, 0, rhs_v, true);
                    if rk && (rc.value as! i64) > 0 && emitU64StrengthReduction(g, f, primitive.op, 0, lhs_v, 0, rhs_v) {
                        return pop(g, f, result, id);
                    }
                    if g.types.domainNonNeg(rhs_v.ty) || (rk && (rc.value as! i64) > 0) {
                        pushScalarOperand(g, f, 0, lhs_v);
                        pushScalarOperand(g, f, 0, rhs_v);
                        op(g, if primitive.op == core::Op.div { OP_i64_div_u } else { OP_i64_rem_u });
                        return pop(g, f, result, id);
                    }
                } else if primitive.op == core::Op.shift_right {
                    pushScalarOperand(g, f, 0, lhs_v);
                    pushScalarOperand(g, f, 0, rhs_v);
                    op(g, OP_i64_shr_u);
                    return pop(g, f, result, id);
                }
            }
        }
    }
    for at in 0..(arguments.len as i64) { pushScalarOperand(g, f, 0, g.s.vals[arguments.start + at]); }
    let skip_nan = elide_nan || (f.defer_f32_nan && isCanonicalF32Op(primitive.op));
    let emitted = scalarOp(g, f, primitive.op, g.s.vals[arguments.start].ty, id, !skip_nan, result, elide_narrow);
    if emitted != Error.none { return neverVal(), emitted; }
    let popped, perr = pop(g, f, result, id);
    if perr == Error.none && primitive.op == core::Op.numeric_convert &&
        arguments.len == 1 && g.types.carrier(g.s.vals[arguments.start].ty) == wasmty::u32_ && g.types.carrier(result) == wasmty::u64_ {
        let src = g.s.vals[arguments.start];
        let cf, known = constU32(f, w(g, src, 0), true);
        if known { recordConstU64(f, w(g, popped, 0), cf.value as u64, cf.unit, cf.node, cf.folded); }
        else {
            if isAnyConstU32(f, w(g, src, 0)) { recordConstU64(f, w(g, popped, 0), 0, 0xffffffff, 0); }
            recordExtU32U64(f, w(g, popped, 0), w(g, src, 0));
        }
    }
    return popped, perr;
}
// The type left after applying `count` arguments to function type `ty`.
fn restType(g: Generator&, f: const Fn&, ty: Ty, count: i64, id: u32) -> Ty, Error {
    var rest = ty;
    for step in 0..count {
        let arrow = g.types.node(rest);
        if arrow.tag != wasmty::Tag.function { return 0, g.fail(g.units[f.unit - 1], id, "too many arguments"); }
        rest = arrow.b;
    }
    return rest, Error.none;
}
// The reference identifies recursive calls. The reuse estimate is fixed
// for the entire walk, including loops nested in branches and closures.
struct InlineCandidate {
    binding: BindingRef,
    extra_uses: i64 = 0,
    installation: bool = false,
    operation: bool = false
}

// Estimate the copy at the loop header before specialization. Use the
// number of top-level fields as a bounded proxy for the element layout.
fn loopCopyWidth(g: const Generator&, m: const Module&, info: core::LoopInfo) -> i64 {
    if info.kind != core::LoopKind.array || info.pattern == 0 { return 0; }
    let ty = m.pattern(info.pattern).ty;
    if ty == 0 { return 0; }
    let shape = m.types.node(ty);
    if shape.tag == types::Tag.record || shape.tag == types::Tag.product { return min(shape.b as i64, wasmty::box_words); }
    if shape.tag != types::Tag.nominal || !g.hasUnit(shape.a) { return 1; }
    let owner .= g.units[shape.a - 1];
    for nominal, i in owner.nominals {
        if nominal.identity.unit != shape.a || nominal.identity.decl != shape.b { continue; }
        let ctors = owner.nominalConstructors(i as u32);
        if ctors.len != 1 { return 1; }
        let payload = owner.constructor(ctors[0]).payload;
        if payload == 0 { return 0; }
        let n = owner.types.node(payload);
        if n.tag == types::Tag.record || n.tag == types::Tag.product { return min(n.b as i64, wasmty::box_words); }
        break;
    }
    return 1;
}

recursive fn canInlineBodyMargin(g: const Generator&, tm: const Module&, id: u32, target: InlineCandidate, budget: i64&, margin: i64&, allow_closures: bool = false) -> bool {
    if id == 0 { return true; }
    if budget <= 0 { return false; }
    budget -= 1;
    let n = tm.node(id);
    match n.tag {
        comptime_for => {
            // Inline a straight-line tuple mapper so its captured
            // functions still resolve to the caller's known targets.
            if !allow_closures || tm.extra[n.c + 2] != 3 || tm.extra[n.c + 1] != 0 ||
                tm.node(n.b).tag != core::Tag.block_ || tm.children(n.b).len != 1 { return false; }
            return canInlineBodyMargin(g, tm, n.b, target, budget, margin, allow_closures);
        },
        comptime_meta => {
            return n.c == 0 && tm.node(n.a).tag == core::Tag.reference;
        },
        with_handle => {
            if !target.installation { return false; }
            for child in tm.extra[n.b..n.b + n.c] {
                if !canInlineBodyMargin(g, tm, child, target, budget, margin, allow_closures) { return false; }
            }
            return canInlineBodyMargin(g, tm, n.a, target, budget, margin, allow_closures);
        },
        operation_value => { return target.installation || target.operation; },
        effect_provider => {
            // The arm still has its own function and cell environment.
            return target.installation && tm.node(n.b).tag == core::Tag.closure;
        },
        constant, panic => { return true; },
        reference => {
            let resolved = g.resolve(tm, tm.reference(id));
            return !(resolved == target.binding);
        },
        scalar, logical, associated => {
            return canInlineBodyMargin(g, tm, n.a, target, budget, margin, allow_closures) && canInlineBodyMargin(g, tm, n.b, target, budget, margin, allow_closures);
        },
        if_value, if_stmt => {
            return canInlineBodyMargin(g, tm, n.a, target, budget, margin, allow_closures) &&
                canInlineBodyMargin(g, tm, n.b, target, budget, margin, allow_closures) &&
                canInlineBodyMargin(g, tm, n.c, target, budget, margin, allow_closures);
        },
        block_, suite => {
            for child in tm.children(id) {
                if !canInlineBodyMargin(g, tm, child, target, budget, margin, allow_closures) { return false; }
            }
            return true;
        },
        bind => {
            if n.c >= 2 || tm.binding(n.a).scheme.variables.len != 0 { return false; }
            return canInlineBodyMargin(g, tm, n.b, target, budget, margin, allow_closures);
        },
        pattern_bind => {
            return canInlineBodyMargin(g, tm, n.b, target, budget, margin, allow_closures) && canInlineBodyMargin(g, tm, n.c, target, budget, margin, allow_closures);
        },
        return_ => { return canInlineBodyMargin(g, tm, n.a, target, budget, margin, allow_closures); },
        product, record, array => {
            let children = tm.children(id);
            if n.tag == core::Tag.array && (!allow_closures || children.len > 8) { return false; }
            if children.len > 16 && (!allow_closures || children.len > 32) { return false; }
            for child in children {
                if !canInlineBodyMargin(g, tm, child, target, budget, margin, allow_closures) { return false; }
            }
            return true;
        },
        construct => { return canInlineBodyMargin(g, tm, n.b, target, budget, margin, allow_closures); },
        project, result_associated => { return canInlineBodyMargin(g, tm, n.a, target, budget, margin, allow_closures); },
        match_ => {
            for inp in tm.matchInputs(id) {
                if !canInlineBodyMargin(g, tm, inp, target, budget, margin, allow_closures) { return false; }
            }
            for arm in tm.matchArms(id) {
                if !canInlineBodyMargin(g, tm, arm.guard_, target, budget, margin, allow_closures) ||
                    !canInlineBodyMargin(g, tm, arm.body, target, budget, margin, allow_closures) { return false; }
            }
            return true;
        },
        array_op => {
            let op = tm.arrayOperation(id);
            if op == collections::Op.fill && isSmallScalarPackedFillExpr(tm, id) {
                if margin > 0 { margin = 0; }
            } else if op != collections::Op.length && op != collections::Op.get &&
                op != collections::Op.simd_load && op != collections::Op.simd_store &&
                op != collections::Op.simd_load_u8x16 && op != collections::Op.simd_store_u8x16 &&
                op != collections::Op.simd_load_f64x2 && op != collections::Op.simd_store_f64x2 &&
                op != collections::Op.simd_load_u16x8 && op != collections::Op.simd_store_u16x8 &&
                op != collections::Op.simd_load_u64x2 && op != collections::Op.simd_store_u64x2 &&
                op != collections::Op.load_u32_le && op != collections::Op.load_u64_le &&
                op != collections::Op.store_u32_le && op != collections::Op.store_u64_le { return false; }
            for child in tm.children(id) {
                if !canInlineBodyMargin(g, tm, child, target, budget, margin, allow_closures) { return false; }
            }
            return true;
        },
        storage => {
            let op_kind, ok = ops::opFromCode(n.c);
            if ok != squid_error::Error.none { return false; }
            match op_kind {
                length, read, push, pop, push_front, pop_front, insert, remove, truncate,
                with_capacity, reserve, extend, view, full_view, suffix_view, index, index_value => {},
                copy => {
                    // A generic item can specialize to a scalar. Keep small
                    // helpers visible, and copy storage at its concrete type.
                    let tag = tm.types.node(tm.typeOf(id)).tag;
                    if !allow_closures && !isCoreScalar(tm, id) &&
                        tag != types::Tag.bound && tag != types::Tag.rigid && tag != types::Tag.variable { return false; }
                },
                _ => { return false; },
            }
            for child in tm.children(id) {
                if !canInlineBodyMargin(g, tm, child, target, budget, margin, allow_closures) { return false; }
            }
            return true;
        },
        call => {
            let info = tm.call(id);
            let callee_ref = g.resolve(tm, info.target);
            if callee_ref == target.binding { return false; }
            for arg in info.arguments {
                if !canInlineBodyMargin(g, tm, arg, target, budget, margin, allow_closures) { return false; }
            }
            return true;
        },
        apply => {
            if !canInlineBodyMargin(g, tm, n.a, target, budget, margin, allow_closures) { return false; }
            // @handle inserts a thunk around the supplied callback. Count
            // that callback's invocation as part of the runner itself.
            if !allow_closures && isHandlerInstallation(tm, id) {
                let caps = tm.closureCaptures(n.b);
                if caps.len == 1 && tm.types.node(tm.binding(caps[0]).ty).tag == types::Tag.function {
                    return canInlineBodyMargin(g, tm, tm.closure(n.b).body, target, budget, margin);
                }
            }
            return canInlineBodyMargin(g, tm, n.b, target, budget, margin, allow_closures);
        },
        update => {
            let uinfo = tm.updateInfo(id);
            if !canInlineBodyMargin(g, tm, uinfo.root, target, budget, margin, allow_closures) ||
                !canInlineBodyMargin(g, tm, uinfo.value, target, budget, margin, allow_closures) { return false; }
            for sel in tm.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index && !canInlineBodyMargin(g, tm, sel.index, target, budget, margin, allow_closures) { return false; }
            }
            return true;
        },
        loop_ => {
            let linfo = tm.loopInfo(id);
            // Each extra copy duplicates the loop control, carried locals
            // and element materialization, even for a short source loop.
            if target.extra_uses > 0 {
                budget -= target.extra_uses * (4 + linfo.carries.len as i64 + loopCopyWidth(g, tm, linfo));
            }
            if budget < 8 { return false; }
            if budget - 8 < margin { margin = budget - 8; }
            budget -= 4;
            return canInlineBodyMargin(g, tm, linfo.first, target, budget, margin, allow_closures) &&
                canInlineBodyMargin(g, tm, linfo.end, target, budget, margin, allow_closures) &&
                canInlineBodyMargin(g, tm, linfo.body, target, budget, margin, allow_closures);
        },
        break_ => {
            for child in tm.breakValues(id) {
                if !canInlineBodyMargin(g, tm, child, target, budget, margin, allow_closures) { return false; }
            }
            return true;
        },
        spark => {
            if budget < 24 { return false; }
            if budget - 24 < margin { margin = budget - 24; }
            budget -= 16;
            let sinfo = tm.sparkInfo(id);
            if !(canInlineBodyMargin(g, tm, sinfo.source, target, budget, margin, allow_closures) &&
                canInlineBodyMargin(g, tm, sinfo.end, target, budget, margin, allow_closures) &&
                canInlineBodyMargin(g, tm, sinfo.init, target, budget, margin, allow_closures) &&
                canInlineBodyMargin(g, tm, sinfo.combine, target, budget, margin, allow_closures) &&
                canInlineBodyMargin(g, tm, sinfo.body, target, budget, margin, allow_closures)) { return false; }
            let edims = tm.sparkExtraDimCount(id);
            for dim in 0..edims {
                if !canInlineBodyMargin(g, tm, tm.sparkExtraDimStart(id, dim), target, budget, margin, allow_closures) ||
                    !canInlineBodyMargin(g, tm, tm.sparkExtraDimEnd(id, dim), target, budget, margin, allow_closures) { return false; }
            }
            return true;
        },
        closure => {
            if !allow_closures || budget < 8 { return false; }
            let cinfo = tm.closure(id);
            return canInlineBodyMargin(g, tm, cinfo.body, target, budget, margin, allow_closures);
        },
        contract_method => {
            for child in tm.children(id) {
                if !canInlineBodyMargin(g, tm, child, target, budget, margin, allow_closures) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}
fn canInlineBody(g: const Generator&, tm: const Module&, id: u32, target: BindingRef, budget: i64&, allow_closures: bool = false) -> bool {
    var margin: i64 = budget;
    return canInlineBodyMargin(g, tm, id, InlineCandidate { target, 0 }, budget, margin, allow_closures);
}

fn isGrowingStorageOp(op: ops::Op) -> bool {
    match op {
        push, push_sized, pop, pop_sized, push_front, pop_front, insert, remove, truncate, with_capacity, reserve, extend => { return true; },
        _ => { return false; },
    }
}

recursive fn bodyHasGrowingStorageSmall(g: const Generator&, owner: const Module&, id: u32, left: i64&, depth: i64) -> bool {
    if id == 0 || left <= 0 || depth > 2 { return false; }
    left -= 1;
    let n = owner.node(id);
    match n.tag {
        storage => {
            let op, ok = ops::opFromCode(n.c);
            return ok == squid_error::Error.none && isGrowingStorageOp(op);
        },
        call => {
            if depth >= 1 { return false; }
            let callee_ref = g.resolve(owner, owner.call(id).target);
            return callForwardsGrowingStorage(g, callee_ref, depth + 1);
        },
        block_, suite, product => {
            for child in owner.children(id) {
                if bodyHasGrowingStorageSmall(g, owner, child, left, depth) { return true; }
            }
            return false;
        },
        bind => { return bodyHasGrowingStorageSmall(g, owner, n.b, left, depth); },
        return_ => { return bodyHasGrowingStorageSmall(g, owner, n.a, left, depth); },
        _ => { return false; },
    }
}

recursive fn callForwardsGrowingStorage(g: const Generator&, target: BindingRef, depth: i64 = 0) -> bool {
    if depth > 1 || target.binding == 0 || !g.hasUnit(target.unit) { return false; }
    let owner .= g.units[target.unit - 1];
    if (target.binding as i64) >= owner.bindings.len { return false; }
    let body .= owner.body(target.binding);
    if !body || !body.is_function || body.root == 0 { return false; }
    var left: i64 = 12;
    return bodyHasGrowingStorageSmall(g, owner, body.root, left, depth);
}

fn scoreCalleeWeight(g: const Generator&, callee_ref: BindingRef, grow_ops: i64&, call_weight: i64&) {
    if callForwardsGrowingStorage(g, callee_ref) {
        grow_ops += 1;
    } else if callee_ref.binding != 0 && g.hasUnit(callee_ref.unit) &&
        (callee_ref.binding as i64) < g.units[callee_ref.unit - 1].bindings.len &&
        g.units[callee_ref.unit - 1].binding(callee_ref.binding).capability_parameters.inline_hint == ast::compiler_hint_inline {
        call_weight += 12;
    } else {
        call_weight += 4;
    }
}

// Count expansion-heavy operations in a candidate body so multi-caller
// duplication budgets reflect actual Wasm code growth (e.g. repeated pushes
// or @[inline] helper calls) rather than bare AST node counts alone.
recursive fn bodyDuplicateWeight(g: const Generator&, tm: const Module&, id: u32, left: i64&,
    grow_ops: i64&, call_weight: i64&, has_loop: bool&) {
    if id == 0 || left <= 0 { return; }
    left -= 1;
    let n = tm.node(id);
    match n.tag {
        storage => {
            let op_kind, ok = ops::opFromCode(n.c);
            if ok == squid_error::Error.none && isGrowingStorageOp(op_kind) { grow_ops += 1; }
            for child in tm.children(id) { bodyDuplicateWeight(g, tm, child, left, grow_ops, call_weight, has_loop); }
        },
        call => {
            let info = tm.call(id);
            scoreCalleeWeight(g, g.resolve(tm, info.target), grow_ops, call_weight);
            for arg in info.arguments { bodyDuplicateWeight(g, tm, arg, left, grow_ops, call_weight, has_loop); }
        },
        apply => {
            // Walk a curried apply chain once at its head so direct curried calls
            // to storage forwarders or @[inline] helpers receive the same weight.
            var head = n.a;
            while left > 0 && tm.node(head).tag == core::Tag.apply {
                left -= 1;
                bodyDuplicateWeight(g, tm, tm.node(head).b, left, grow_ops, call_weight, has_loop);
                head = tm.node(head).a;
            }
            if tm.node(head).tag == core::Tag.reference {
                let rref = tm.reference(head);
                if rref.unit != 0 || ((rref.binding as i64) < tm.bindings.len &&
                    tm.bindings[rref.binding].kind != iface::Kind.local &&
                    tm.bindings[rref.binding].kind != iface::Kind.parameter) {
                    scoreCalleeWeight(g, g.resolve(tm, rref), grow_ops, call_weight);
                }
            } else {
                bodyDuplicateWeight(g, tm, head, left, grow_ops, call_weight, has_loop);
            }
            bodyDuplicateWeight(g, tm, n.b, left, grow_ops, call_weight, has_loop);
        },
        block_, suite, product, record, array, array_op, break_, contract_method => {
            for child in tm.children(id) { bodyDuplicateWeight(g, tm, child, left, grow_ops, call_weight, has_loop); }
        },
        if_value, if_stmt => {
            bodyDuplicateWeight(g, tm, n.a, left, grow_ops, call_weight, has_loop);
            bodyDuplicateWeight(g, tm, n.b, left, grow_ops, call_weight, has_loop);
            bodyDuplicateWeight(g, tm, n.c, left, grow_ops, call_weight, has_loop);
        },
        bind, construct => { bodyDuplicateWeight(g, tm, n.b, left, grow_ops, call_weight, has_loop); },
        pattern_bind => {
            bodyDuplicateWeight(g, tm, n.b, left, grow_ops, call_weight, has_loop);
            bodyDuplicateWeight(g, tm, n.c, left, grow_ops, call_weight, has_loop);
        },
        return_, project, result_associated => { bodyDuplicateWeight(g, tm, n.a, left, grow_ops, call_weight, has_loop); },
        scalar, logical, associated => {
            bodyDuplicateWeight(g, tm, n.a, left, grow_ops, call_weight, has_loop);
            bodyDuplicateWeight(g, tm, n.b, left, grow_ops, call_weight, has_loop);
        },
        update => {
            let uinfo = tm.updateInfo(id);
            bodyDuplicateWeight(g, tm, uinfo.root, left, grow_ops, call_weight, has_loop);
            bodyDuplicateWeight(g, tm, uinfo.value, left, grow_ops, call_weight, has_loop);
            for sel in tm.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index { bodyDuplicateWeight(g, tm, sel.index, left, grow_ops, call_weight, has_loop); }
            }
        },
        match_ => {
            for inp in tm.matchInputs(id) { bodyDuplicateWeight(g, tm, inp, left, grow_ops, call_weight, has_loop); }
            for arm in tm.matchArms(id) {
                bodyDuplicateWeight(g, tm, arm.guard_, left, grow_ops, call_weight, has_loop);
                bodyDuplicateWeight(g, tm, arm.body, left, grow_ops, call_weight, has_loop);
            }
        },
        loop_ => {
            has_loop = true;
            let linfo = tm.loopInfo(id);
            bodyDuplicateWeight(g, tm, linfo.first, left, grow_ops, call_weight, has_loop);
            bodyDuplicateWeight(g, tm, linfo.end, left, grow_ops, call_weight, has_loop);
            bodyDuplicateWeight(g, tm, linfo.body, left, grow_ops, call_weight, has_loop);
        },
        spark => {
            has_loop = true;
            let sinfo = tm.sparkInfo(id);
            bodyDuplicateWeight(g, tm, sinfo.source, left, grow_ops, call_weight, has_loop);
            bodyDuplicateWeight(g, tm, sinfo.end, left, grow_ops, call_weight, has_loop);
            bodyDuplicateWeight(g, tm, sinfo.init, left, grow_ops, call_weight, has_loop);
            bodyDuplicateWeight(g, tm, sinfo.combine, left, grow_ops, call_weight, has_loop);
            bodyDuplicateWeight(g, tm, sinfo.body, left, grow_ops, call_weight, has_loop);
            let edims = tm.sparkExtraDimCount(id);
            for dim in 0..edims {
                bodyDuplicateWeight(g, tm, tm.sparkExtraDimStart(id, dim), left, grow_ops, call_weight, has_loop);
                bodyDuplicateWeight(g, tm, tm.sparkExtraDimEnd(id, dim), left, grow_ops, call_weight, has_loop);
            }
        },
        _ => {},
    }
}

fn wholeProgramUses(g: Generator&, tm: const Module&, target: BindingRef) -> i64 {
    let local_refs = bindingUses(g, tm, target.binding) as i64;
    let packed, found = g.s.direct_call_sites.get(emit::key64(target.unit, target.binding));
    if found {
        let total = ((packed & 0xffff) as i64) + (if (packed & 0x10000) != 0 { 2 } else { 0 });
        if total > local_refs { return total; }
    }
    return local_refs;
}

fn canInlineTarget(g: Generator&, target: BindingRef, inline_depth: u32, cold_caller: bool = false) -> bool {
    let uid = (target.unit - 1) as i64;
    if ast::isNoInlineHint(g.units[uid].binding(target.binding).capability_parameters.inline_hint) {
        return false;
    }
    while g.s.inline_ok_base.len < g.units.len { g.s.inline_ok_base.push(0xffffffff); }
    var base = g.s.inline_ok_base[uid];
    if base == 0xffffffff {
        base = g.s.inline_ok_vals.len as u32;
        g.s.inline_ok_base[uid] = base;
        emit::growZerosU8(g.s.inline_ok_vals, g.units[uid].bindings.len);
    }
    let slot = (base as i64) + (target.binding as i64);
    var mask = g.s.inline_ok_vals[slot];
    if mask == 0 {
        mask = 0x80;
        let tm .= g.units[uid];
        let body .= tm.body(target.binding);
        if body && body.is_function && !body.exported {
            var b240: i64 = 240;
            var margin: i64 = 240;
            // Count sites deterministically across the whole program (frozen before
            // parallel emission), independent of worker count or emission order.
            let refs = wholeProgramUses(g, tm, target);
            let total_extra = max(0, refs - 1);
            let extra = min(3, total_extra);
            if canInlineBodyMargin(g, tm, body.root, InlineCandidate { target, extra }, b240, margin) {
                let slack = min(b240, margin);
                // Keep substantial call-bearing loop bodies out of the caller's
                // register allocation, while allowing pure call-free leaf loop
                // helpers that fit the inline budget to keep inner loops call-free.
                var scan: i64 = 240;
                var cscan: i64 = 240;
                if extra > 0 && slack < 176 && bodyContainsLoop(tm, body.root, scan) && bodyContainsCall(tm, body.root, cscan) {
                    g.s.inline_ok_vals[slot] = mask;
                    return false;
                }
                // Budget duplicate inlining across callers. Single-use functions and
                // tiny wrappers/leaves stay inline (preserving `Array.with_capacity`,
                // `Array.push`, direct-array lowering, and hot math helpers); multi-caller
                // storage builders (such as repeated-push geometry/UI helpers) stay out of
                // line once total replicated cost exceeds the cross-caller budget.
                if total_extra > 0 {
                    var wleft: i64 = 240;
                    var grow_ops: i64 = 0;
                    var call_weight: i64 = 0;
                    var has_loop = false;
                    bodyDuplicateWeight(g, tm, body.root, wleft, grow_ops, call_weight, has_loop);
                    let ast_cost = 240 - slack;
                    let effective_cost = ast_cost + grow_ops * 12 + call_weight;
                    let tiny_wrapper = !has_loop && grow_ops <= 1 && ast_cost <= 24;
                    if !tiny_wrapper {
                        let dup_budget: i64 = if grow_ops >= 2 { 640 } else if has_loop { 960 } else { 2400 };
                        if total_extra * effective_cost > dup_budget {
                            g.s.inline_ok_vals[slot] = mask;
                            return false;
                        }
                    }
                }
                mask |= 1;
                if slack >= 16 { mask |= 2; }
                if slack >= 208 {
                    mask |= 4;
                    var lb: i64 = 240;
                    if !bodyContainsLoop(tm, body.root, lb) { mask |= 8; }
                }
            }
        }
        g.s.inline_ok_vals[slot] = mask;
    }
    if cold_caller { return (mask & 8) != 0; }
    var bit: u8 = 1;
    if inline_depth == 1 { bit = 2; }
    else if inline_depth >= 2 { bit = 4; }
    return (mask & bit) != 0;
}

recursive fn inlineSmall(g: Generator&, f: Fn&, target: BindingRef, direct: Vals, callee: Ty, after: Ty, id: u32, elide_nan: bool = false, force_inline: bool = false, evidence_context: u32 = 0, cold_caller: bool = false, factory: u32 = 0, split_arg: u32 = 0) -> Val, bool, Error {
    match g.s.instances[f.instance_id].key.kind { partial => { return neverVal(), false, Error.none; }, _ => {}, }
    var fn_ret = false;
    match tagOf(g, after) {
        never => { return neverVal(), false, Error.none; },
        function => { fn_ret = true; },
        _ => {},
    }
    if f.inlining_targets_len >= f.inlining_targets.len {
        return neverVal(), false, Error.none;
    }
    var repetitions: u32 = 0;
    var in_pipeline = false;
    for it in 0..f.inlining_targets_len {
        if f.inlining_targets[it] != target { continue; }
        if !force_inline { return neverVal(), false, Error.none; }
        repetitions += 1;
        if it >= f.inlining_targets_base { in_pipeline = true; }
    }
    // A repeated adapter can have a different continuation at each layer.
    // Only forwarding steps may repeat beyond the cursor analysis limit.
    // Keep the ordinary recursion limit across lambda boundaries.
    var linear_driver = false;
    if in_pipeline {
        if direct.len < 2 { return neverVal(), false, Error.none; }
        if repetitions >= stream_pipeline_limit {
            let owner .= g.units[target.unit - 1];
            let adapter .= owner.body(target.binding);
            if !adapter || !singleStreamAdapter(g, owner, adapter) { return neverVal(), false, Error.none; }
            linear_driver = true;
        }
        let seed = g.s.vals[direct.start + direct.len - 1];
        let step = g.s.vals[direct.start + direct.len - 2];
        if !knownStreamPipeline(g, f, step, seed, repetitions) { return neverVal(), false, Error.none; }
    } else if repetitions >= 3 { return neverVal(), false, Error.none; }
    if ast::isNoInlineHint(g.units[target.unit - 1].binding(target.binding).capability_parameters.inline_hint) {
        return neverVal(), false, Error.none;
    }
    if !force_inline && fn_ret && !canInlineTarget(g, target, 2) {
        return neverVal(), false, Error.none;
    }
    if !g.types.concrete(callee, 0) || !g.types.concrete(after, 0) {
        return neverVal(), false, Error.none;
    }
    let caller_bytes = g.s.code.len - f.code_base;
    let caller_cap: i64 = if f.loop_depth > 0 { 8192 } else { 3072 };
    if !force_inline && f.worker_spec < 0 && f.loop_depth == 0 && caller_bytes > 8192 {
        return neverVal(), false, Error.none;
    }
    if !force_inline && f.worker_spec < 0 && caller_bytes > caller_cap && !canInlineTarget(g, target, 2) {
        return neverVal(), false, Error.none;
    }
    var used_wide_cap = false;
    var used_wide_loop_leaf = false;
    if !force_inline && !canInlineTarget(g, target, f.inline_depth, cold_caller) {
        // Pillar 3: Aggregate call-traffic inlining cost model. A non-recursive,
        // call-free, loop-free leaf function passing wide flat aggregates (e.g.
        // 12-field F32 transforms or 16-field Mat4) pays heavy call-boundary
        // spilling/moves, so grant extra AST budget proportional to flat ABI word count.
        var wide_ok = false;
        let wide_loop_leaf = f.inline_depth >= 1 && f.inline_depth <= 2 && (f.loop_depth > 0 || f.enclosing_loop);
        if (f.inline_depth == 0 || wide_loop_leaf) && !cold_caller &&
            (caller_bytes <= caller_cap || (wide_loop_leaf && caller_bytes <= 32768)) {
            var total_words: i64 = 0;
            for at in 0..(direct.len as i64) { total_words += g.s.vals[direct.start + at].len as i64; }
            let ret_layout, rlerr = g.types.layout(after);
            if !wasmty::isErr(rlerr) { total_words += ret_layout.len; }
            let min_words: i64 = if wide_loop_leaf { 16 } else { 8 };
            if total_words >= min_words {
                let uid = (target.unit - 1) as i64;
                let slot = (g.s.inline_ok_base[uid] as i64) + (target.binding as i64);
                var wmask = g.s.inline_ok_vals[slot];
                if (wmask & 0x40) == 0 {
                    wmask |= 0x40;
                    let tm .= g.units[uid];
                    let body .= tm.body(target.binding);
                    if body && body.is_function && !body.exported {
                        var cb: i64 = 384;
                        var lb: i64 = 384;
                        var wrem: i64 = 384;
                        var wgrow: i64 = 0;
                        var wcall: i64 = 0;
                        var wloop = false;
                        bodyDuplicateWeight(g, tm, body.root, wrem, wgrow, wcall, wloop);
                        let wide_multi_builder = wgrow >= 2 && wholeProgramUses(g, tm, target) >= 3;
                        if !wide_multi_builder && !bodyContainsCall(tm, body.root, cb) && !bodyContainsLoop(tm, body.root, lb) {
                            var b384: i64 = 384;
                            var m384: i64 = 384;
                            if canInlineBodyMargin(g, tm, body.root, InlineCandidate { target, 0 }, b384, m384) {
                                wmask |= 0x10;
                                if min(b384, m384) >= 152 { wmask |= 0x20; }
                            }
                        }
                    }
                    g.s.inline_ok_vals[slot] = wmask;
                }
                if (wmask & 0x10) != 0 {
                    var budget = 168 + 8 * total_words;
                    if budget >= 384 || (wmask & 0x20) != 0 {
                        wide_ok = true;
                    } else {
                        let tm .= g.units[uid];
                        let body .= tm.body(target.binding);
                        if body {
                            var margin = budget;
                            wide_ok = canInlineBodyMargin(g, tm, body.root, InlineCandidate { target, 0 }, budget, margin);
                        }
                    }
                }
            }
        }
        if !wide_ok {
            return neverVal(), false, Error.none;
        }
        used_wide_cap = true;
        used_wide_loop_leaf = wide_loop_leaf;
    }
    let boxed_ret, berr = g.types.boxed(after);
    if wasmty::isErr(berr) {
        return neverVal(), false, Error.none;
    }
    if !force_inline && boxed_ret && !canInlineTarget(g, target, 2) {
        return neverVal(), false, Error.none;
    }
    if !force_inline && g.s.parallel_readonly {
        if f.worker_spec < 0 && f.loop_depth == 0 { emit::checkInlineLimit(g, caller_bytes, 8192); }
        if used_wide_cap {
            emit::checkInlineLimit(g, caller_bytes, if used_wide_loop_leaf { 32768 } else { caller_cap });
        } else if f.worker_spec < 0 && !canInlineTarget(g, target, 2) {
            emit::checkInlineLimit(g, caller_bytes, caller_cap);
        }
    }
    var body_root: u32 = 0;
    var param_bindings: u32[16] = [0; 16];
    var param_count: i64 = 0;
    var obligations = types::List {};
    var env = Env {};
    {
        let tm .= g.units[target.unit - 1];
        let body .= tm.body(target.binding);
        if !body || !body.is_function || (!force_inline && body.exported) { return neverVal(), false, Error.none; }
        body_root = body.root;
        g.types.match_(tm, tm.binding(body.binding).ty, callee, env);
        if body.scheme.variables.len != 0 && hasUnboundSchemeVar(g, tm, body, env) {
            let cm .= g.units[f.unit - 1];
            let site_core_ty = siteCalleeCoreType(cm, id);
            if site_core_ty != 0 {
                matchCoreEffectRows(g, tm, tm.binding(body.binding).ty, cm, site_core_ty, f.env, env, 0);
            }
        }
        obligations = body.scheme.obligations;
    }
    if obligations.len != 0 {
        let solved = g.solveObligationsPublic(g.units[target.unit - 1], obligations, env);
        if solved != Error.none {
            g.dropFailure();
            return neverVal(), false, Error.none;
        }
    }
    {
        let tm .= g.units[target.unit - 1];
        let body .= tm.body(target.binding);
        if !body { return neverVal(), false, Error.none; }
        for v in tm.types.list(body.scheme.variables) {
            if factory != 0 && tupleMapperSlot(tm, body.scheme.root, v, 0) { continue; }
            let _, verr = g.types.lower(tm, v, env);
            if verr != Error.none {
                g.dropFailure();
                return neverVal(), false, Error.none;
            }
        }
        let parameters = tm.bodyParameters(body);
        if split_arg != 0 {
            param_bindings[0] = parameters[0].binding;
            let pty, known = lowerInEnv(g, tm, parameters[0].ty, env);
            if !known || pty != g.types.node(callee).a { return neverVal(), false, Error.none; }
        } else if parameters.len > 16 || parameters.len != direct.len {
            return neverVal(), false, Error.none;
        }
        for parameter, at in parameters[0..direct.len] {
            let pty, perr = g.types.lower(tm, parameter.ty, env);
            if perr != Error.none {
                g.dropFailure();
                return neverVal(), false, Error.none;
            }
            let pwords, werr = g.types.layout(pty);
            if werr != Error.none || (pwords.len as u32) != g.s.vals[direct.start + at].len {
                return neverVal(), false, Error.none;
            }
            param_bindings[at] = parameter.binding;
        }
        param_count = direct.len as i64;
    }

    // All declines precede evaluation. The split argument has no parameter
    // local and its fields are evaluated exactly once in caller order.
    var fields = Vals {};
    if split_arg != 0 {
        let values, err = emitProductFields(g, f, split_arg);
        if err != Error.none { return neverVal(), false, err; }
        fields = values;
    }

    // Forward single-use uniquely-owned array arguments from caller into the
    // inlined callee so `spark` inside inlined helpers (e.g. `integrate_particles`)
    // can reuse the caller's uniquely-owned buffer in place!
    var unique_arg_mask: u32 = 0;
    var unique_boxed_mask: u32 = 0;
    var unique_boxed_pre_mask: u32 = 0;
    var unique_boxed_check_mask: u32 = 0;
    if id != 0 && param_count <= 16 {
        let cm .= g.units[f.unit - 1];
        if cm.node(id).tag == core::Tag.call {
            let call_info = cm.call(id);
            if call_info.arguments.len == param_count {
                var arg_bs: u32[16] = [0; 16];
                for ai in 0..param_count { arg_bs[ai] = localRef(cm, call_info.arguments[ai]); }
                for ai in 0..param_count {
                    let ab = arg_bs[ai];
                    if ab == 0 { continue; }
                    var dup = false;
                    for aj in 0..param_count {
                        if aj != ai && arg_bs[aj] == ab { dup = true; break; }
                    }
                    if dup || bindingCaptured(g, f, ab) { continue; }
                    if isUniqueOwned(g, f, ab) && (ownedTotalUses(g, f, ab) == 1 || lastOwnedRead(g, f, ab, call_info.arguments[ai])) {
                        unique_arg_mask |= ((1 as u32) << (ai as u32));
                    }
                    if canReuseBoxedRoot(g, f, cm, call_info.arguments[ai], ab) {
                        unique_boxed_mask |= ((1 as u32) << (ai as u32));
                        if isUniqueBoxedPreexisting(g, f, ab) {
                            unique_boxed_pre_mask |= ((1 as u32) << (ai as u32));
                        }
                        if isUniqueBoxedCheckPath(g, f, ab) {
                            unique_boxed_check_mask |= ((1 as u32) << (ai as u32));
                        }
                    }
                }
            }
        }
    }

    // Emit the callee body directly in the caller's Wasm function while keeping
    // the caller's CheckedArray/CheckedGrow/CheckedView descriptors live.
    let caller_locals_mark = localCount(g, f);
    let saved_unit = f.unit;
    let saved_env = f.env;
    let saved_bindings = f.bindings;
    let saved_with_cells = f.with_cells;
    let saved_unique_boxed = f.unique_boxed;
    let saved_unique_boxed_safe_refs = f.unique_boxed_safe_refs;
    let saved_excl_merge_base = f.excl_merge_base;
    let saved_excl_merge_len = f.excl_merge_len;
    let saved_excl_arm_base = f.excl_arm_base;
    let saved_excl_arm_len = f.excl_arm_len;
    let saved_dead_base = f.dead_subtrees_base;
    let saved_dead_len = f.dead_subtrees_len;
    let saved_exit_base = f.exiting_arm_base;
    let saved_exit_len = f.exiting_arm_len;
    let saved_non_esc_proj = f.non_escaping_project_node;
    let saved_last_snap = f.last_snapshot_box_node;
    let saved_const_rec_bindings = f.const_rec_bindings;
    let saved_const_rec_units = f.const_rec_units;
    let saved_const_rec_targets = f.const_rec_targets;
    let saved_const_rec_len = f.const_rec_len;
    var saved_cr_vals: Val[4] = [Val {}; 4];
    for ri in 0..saved_const_rec_len {
        let crv, cr_ok = bindGet(g, f, saved_const_rec_bindings[ri]);
        if cr_ok { saved_cr_vals[ri] = crv; }
    }
    let saved_inlined_uncaptured = f.inlined_uncaptured;
    let saved_inlined_uncaptured_len = f.inlined_uncaptured_len;
    let saved_unique_owned = f.unique_owned;
    let saved_reuse_nodes = f.reuse_nodes;
    let saved_reuse_nodes_len = f.reuse_nodes_len;
    let saved_reuse_block = f.reuse_block;
    let saved_reuse_ty = f.reuse_ty;
    let saved_reuse_preexisting = f.reuse_preexisting;
    let saved_reuse_check_path = f.reuse_check_path;
    let saved_boxed_noop_alias = f.boxed_noop_alias;
    let saved_boxed_update_copied = f.boxed_update_copied;
    let saved_boxed_update_rhs = f.boxed_update_rhs_node;
    let saved_loop_depth = f.loop_depth;
    let saved_enclosing_loop = f.enclosing_loop;
    let saved_indirect_b = f.indirect_bound_binding;
    let saved_indirect_l = f.indirect_bound_len;
    let saved_indirect_d = f.indirect_bound_distinct_local;
    let saved_fn_ret_block = f.fn_return_block;
    let saved_self_tco_loop = f.self_tco_loop;
    let saved_tail_call = f.tail_call_node;
    let saved_tco_inhibit = f.tco_inhibit;
    let saved_owned_computed = f.owned_uses_computed;
    let saved_owned_uses = f.owned_uses;
    let saved_owned_flows = f.owned_flows;
    let saved_owned_kept = f.owned_kept;
    let saved_owned_last = f.owned_last;
    let saved_nan_computed = f.nan_elide_computed;
    let saved_nan_observed = f.nan_observed;
    let saved_return_ignores_nan = f.return_ignores_nan;
    let saved_elide_nan_block = f.elide_nan_block;
    let saved_f32_scope = f.f32_scope;
    let saved_f32_branch = f.f32_branch;
    let saved_packs = f.packed_f32x4;
    let saved_packs_len = f.packed_f32x4_len;
    let saved_finite_f32 = f.finite_f32;
    let saved_finite_f32_len = f.finite_f32_len;
    let saved_inlined_body = f.inlined_body_binding;
    let saved_call_unit = f.inline_call_unit;
    let saved_call_node = f.inline_call_node;
    let saved_inlined_root = f.inlined_body_root;
    let saved_labels_base = f.labels_base;
    let saved_scratch_body = f.scratch_body;
    let saved_scratch_cut = f.scratch_cut;
    let saved_serial = f.serial;
    let saved_checked_range = f.checked_range;
    let saved_current_call = f.current_call;
    let saved_field_value = f.field_value;
    let saved_evidence_context = f.evidence_context;
    let saved_direct_returns = f.direct_returns;
    let saved_worker_spec = f.worker_spec;
    let saved_worker_scc_idx = f.worker_scc_idx;
    let saved_peel_active = f.peel_active;
    let saved_peel_force_leaf = f.peel_force_leaf;
    let saved_tag_peel_active = f.tag_peel_active;
    let saved_tag_peel_in_progress = f.tag_peel_in_progress;
    let saved_inlining_targets_base = f.inlining_targets_base;
    let saved_pfs = f.pending_flat_sum;
    let saved_pfs_node = f.pending_flat_sum_node;
    let saved_pfs_used = f.pending_flat_sum_used;
    let saved_afs = f.active_flat_sum;
    let saved_dest_val = f.pending_dest_val;
    let saved_dest_node = f.pending_dest_node;
    let saved_dest_used = f.pending_dest_used;
    let saved_ic_bind = f.inplace_carry_bind;
    let saved_ic_replaced = f.inplace_carry_replaced;
    let saved_ic_val = f.inplace_carry_val;
    let saved_iter_pat = f.iter_carry_pat_bind;
    let saved_iter_val = f.iter_carry_val;
    let saved_inlined_proven_all = f.inlined_proven_all;
    var call_proven = id != 0 && squid_direct_proven::isProven(saved_unit, id);
    if call_proven && direct.len == 2 {
        call_proven = provenAtCallSafe(g, saved_unit, id, target, g.s.vals[direct.start].ty, saved_env);
    } else if call_proven {
        call_proven = provenAtCallSafe(g, saved_unit, id, target, wasmty::never, saved_env);
    }

    let fail_barrier_clear = !saved_pfs.has_fail_branch || flatFailBarrierClear(g, f, saved_pfs.fail_depth);
    let use_flat_sum = id != 0 && saved_pfs_node == id && saved_pfs.active && after == saved_pfs.sum_ty && fail_barrier_clear;
    let use_dest_val = !use_flat_sum && id != 0 && saved_dest_node == id && saved_dest_val.ty == after && saved_dest_val.len >= 2 && !isShadowVal(g, saved_dest_val);
    var use_da_ret = false;
    var da_ret_val = Val {};
    if !use_flat_sum && !use_dest_val && f.direct_arrays_len > 0 {
        let tm_r .= g.units[target.unit - 1];
        let atag = tagOf(g, after);
        if atag == wasmty::Tag.array {
            for at in 0..param_count {
                let av = g.s.vals[direct.start + at];
                if tagOf(g, av.ty) == wasmty::Tag.array && av.len >= 2 {
                    let da_i = findDirectArrayBySlot(f, w(g, av, 0));
                    if da_i >= 0 && calleeReturnsParamHandle(g, tm_r, body_root, param_bindings[at], 0) {
                        let da = f.direct_arrays[da_i];
                        da_ret_val = valOf2(g, after, da.slot_local, da.slot_local);
                        use_da_ret = true;
                        break;
                    }
                }
            }
        } else if atag == wasmty::Tag.tuple || atag == wasmty::Tag.record || atag == wasmty::Tag.nominal {
            let aboxed, ab_err = g.types.boxed(after);
            if ab_err == Error.none && !aboxed {
                let alay, al_err = g.types.layout(after);
                if al_err == Error.none && alay.len > 0 && alay.len <= 16 {
                    var word_map: u32[16] = [0xffffffff; 16];
                    var mapped_any = false;
                    if atag == wasmty::Tag.tuple {
                        var woff: i64 = 0;
                        let titems = g.types.tupleItems(after);
                        for item_ty, ci in titems {
                            let ilay, il_err = g.types.layout(item_ty);
                            if il_err != Error.none { mapped_any = false; break; }
                            if tagOf(g, item_ty) == wasmty::Tag.array && woff + 1 < alay.len {
                                for at in 0..param_count {
                                    let av = g.s.vals[direct.start + at];
                                    if tagOf(g, av.ty) == wasmty::Tag.array && av.len >= 2 {
                                        let da_i = findDirectArrayBySlot(f, w(g, av, 0));
                                        if da_i >= 0 && calleeReturnsParamAt(g, tm_r, body_root, param_bindings[at], ci, 0) {
                                            let sl = f.direct_arrays[da_i].slot_local;
                                            word_map[woff] = sl;
                                            word_map[woff + 1] = sl;
                                            mapped_any = true;
                                            break;
                                        }
                                    }
                                }
                            } else if valHasDirectArray(g, f, Val { ty: item_ty }) || tagOf(g, item_ty) == wasmty::Tag.record || tagOf(g, item_ty) == wasmty::Tag.nominal {
                                for at in 0..param_count {
                                    let av = g.s.vals[direct.start + at];
                                    if av.ty == item_ty && (av.len as i64) == ilay.len && valHasDirectArray(g, f, av) &&
                                        calleeReturnsParamAt(g, tm_r, body_root, param_bindings[at], ci, 0) {
                                        var offs: i64[16] = [0; 16];
                                        var olen: i64 = 0;
                                        collectDirectArrayWordOffsets(g, item_ty, 0, offs, olen, 0);
                                        for oi in 0..olen {
                                            let p = offs[oi];
                                            if p + 1 < (av.len as i64) && woff + p + 1 < alay.len && findDirectArrayBySlot(f, w(g, av, p)) >= 0 {
                                                let sl = w(g, av, p);
                                                word_map[woff + p] = sl;
                                                word_map[woff + p + 1] = sl;
                                                mapped_any = true;
                                            }
                                        }
                                        break;
                                    }
                                }
                            }
                            woff += ilay.len;
                        }
                    } else {
                        var rec_ty = after;
                        var ok_rec = atag == wasmty::Tag.record;
                        if atag == wasmty::Tag.nominal {
                            let cases, cerr = g.types.variants(after);
                            if cerr == Error.none && cases.len == 1 {
                                rec_ty = g.types.variant_payloads[cases.payloads];
                                ok_rec = tagOf(g, rec_ty) == wasmty::Tag.record;
                            }
                        }
                        if ok_rec {
                            let rn = g.types.node(rec_ty);
                            var woff: i64 = 0;
                            for fi in 0..(rn.b as i64) {
                                let rf = g.types.recordField(rec_ty, fi);
                                let flay, fl_err = g.types.layout(rf.ty);
                                if fl_err != Error.none { mapped_any = false; break; }
                                if tagOf(g, rf.ty) == wasmty::Tag.array && woff + 1 < alay.len {
                                    for at in 0..param_count {
                                        let av = g.s.vals[direct.start + at];
                                        if av.ty == after && (av.len as i64) == alay.len && findDirectArrayBySlot(f, w(g, av, woff)) >= 0 {
                                            if calleePreservesRecordField(g, tm_r, body_root, param_bindings[at], rf.name, 0) {
                                                let sl = w(g, av, woff);
                                                word_map[woff] = sl;
                                                word_map[woff + 1] = sl;
                                                mapped_any = true;
                                                break;
                                            }
                                        }
                                    }
                                }
                                woff += flay.len;
                            }
                        }
                    }
                    if mapped_any {
                        let start = g.s.words.len as u32;
                        for wi in 0..alay.len {
                            if word_map[wi] != 0xffffffff {
                                g.s.words.push(word_map[wi]);
                            } else {
                                g.s.words.push(local(g, f, alay[wi]));
                            }
                        }
                        da_ret_val = Val { ty: after, start: start, len: alay.len as u32 };
                        use_da_ret = true;
                    }
                }
            }
        }
    }
    let slot = g.newSlot();
    if use_flat_sum {
        g.s.slots[slot] = emit::Slot {};
    } else if use_dest_val {
        g.s.slots[slot] = emit::Slot { present: true, value: saved_dest_val, in_place: true };
    } else if use_da_ret {
        g.s.slots[slot] = emit::Slot { present: true, value: da_ret_val, in_place: true };
    } else {
        g.s.slots[slot] = emit::Slot {};
    }

    let exit = open(g, f, OP_block);
    let s .= g.s;
    let labels_mark = s.labels.len;
    s.labels.push(emit::Label { target: 0xffffffff, depth: exit, result: slot, kind: emit::LabelKind.function, named_unit: target.unit, named_declaration: namedReturnDeclaration(g, target), named_result: after });

    s.serial += 1;
    f.serial = s.serial;
    f.unit = target.unit;
    f.env = env;
    f.bindings = intmap::Map {};
    f.with_cells = intmap::Map {};
    f.unique_boxed = intmap::Map {};
    f.unique_boxed_safe_refs = intmap::Map {};
    f.excl_merge_base = f.excl_merge_len;
    f.excl_arm_base = f.excl_arm_len;
    f.dead_subtrees_base = f.dead_subtrees_len;
    f.exiting_arm_base = f.exiting_arm_len;
    f.non_escaping_project_node = 0;
    f.last_snapshot_box_node = 0;
    f.const_rec_len = 0;
    f.boxed_update_copied = false;
    f.boxed_update_rhs_node = 0;
    f.inlined_uncaptured = [0; 8];
    f.inlined_uncaptured_len = 0;
    f.unique_owned = intmap::Map {};
    f.reuse_nodes = [0; 4];
    f.reuse_nodes_len = 0;
    f.reuse_block = 0;
    f.reuse_ty = 0;
    f.reuse_preexisting = false;
    f.reuse_check_path = false;
    f.boxed_noop_alias = false;
    f.boxed_update_copied = false;
    f.boxed_update_rhs_node = 0;
    f.enclosing_loop = saved_enclosing_loop || saved_loop_depth > 0;
    f.loop_depth = 0;
    f.indirect_bound_binding = 0;
    f.indirect_bound_len = 0;
    f.indirect_bound_distinct_local = 0xffffffff;
    f.fn_return_block = 0;
    f.self_tco_loop = 0xffffffff;
    f.tail_call_node = 0;
    f.tco_inhibit = saved_tco_inhibit + 1;
    f.owned_uses_computed = false;
    f.owned_uses = intmap::Map {};
    f.owned_flows = intmap::Map {};
    f.owned_kept = intmap::Map {};
    f.owned_last = intmap::Map {};
    f.nan_elide_computed = false;
    f.nan_observed = intmap::Map {};
    f.return_ignores_nan = elide_nan || f.defer_f32_nan;
    f.elide_nan_block = 0;
    f.f32_scope = 0;
    f.f32_branch = 0;
    f.packed_f32x4_len = 0;
    f.finite_f32_len = 0;
    f.inlined_body_binding = target.binding;
    f.inline_call_unit = saved_unit;
    f.inline_call_node = id;
    f.inlined_body_root = body_root;
    f.labels_base = labels_mark;
    f.scratch_body = 0;
    f.scratch_cut = ScratchCut {};
    f.checked_range = CheckedRange {};
    f.current_call = 0;
    f.field_value = false;
    f.evidence_context = evidence_context;
    f.direct_returns = false;
    f.worker_spec = -1;
    f.worker_scc_idx = -1;
    f.peel_active = false;
    f.peel_force_leaf = false;
    f.tag_peel_active = false;
    f.tag_peel_in_progress = false;
    f.pending_flat_sum = FlatSumDest {};
    f.pending_flat_sum_node = 0;
    f.pending_flat_sum_used = false;
    if use_flat_sum {
        f.active_flat_sum = saved_pfs;
        f.active_flat_sum.slot = slot;
        f.active_flat_sum.returned_null = false;
    } else {
        f.active_flat_sum = FlatSumDest {};
    }
    f.pending_dest_val = Val {};
    f.pending_dest_node = 0;
    f.pending_dest_used = false;
    f.inplace_carry_bind = 0;
    f.inplace_carry_replaced = false;
    f.inplace_carry_val = Val {};
    f.iter_carry_pat_bind = 0;
    f.iter_carry_val = Val {};
    f.inlining_targets[f.inlining_targets_len] = target;
    f.inlining_targets_len += 1;
    if !linear_driver { f.inline_depth += 1; }
    f.inlined_proven_all = saved_inlined_proven_all || call_proven;

    var own_param_mask: u32 = 0;
    var defer_inline_nan = false;
    {
        let tm .= g.units[target.unit - 1];
        let body .= tm.body(target.binding);
        if body {
            own_param_mask = tm.binding(body.binding).capability_parameters.own;
            if elide_nan && !f.defer_f32_nan {
                var nb: i64 = 96;
                defer_inline_nan = bodyOnlyCanonicalFloatOps(g, tm, body_root, false, nb);
            }
        }
    }
    let saved_defer_nan = f.defer_f32_nan;
    if defer_inline_nan { f.defer_f32_nan = true; }
    for at in 0..param_count {
        var aval = g.s.vals[direct.start + at];
        if !g.types.isDomain(aval.ty) {
            let tm_p .= g.units[target.unit - 1];
            let pty, perr = g.types.lower(tm_p, tm_p.binding(param_bindings[at]).ty, f.env);
            if perr == Error.none && g.types.isDomain(pty) && g.types.carrier(pty) == aval.ty {
                aval.ty = pty;
            } else if perr != Error.none {
                g.dropFailure();
            }
        }
        bindPut(g, f, param_bindings[at], aval);
        if f.const_rec_len < 4 {
            let l_u, l_t, l_ok = findConstRecLocal(g, f, aval);
            if l_ok {
                f.const_rec_bindings[f.const_rec_len] = param_bindings[at];
                f.const_rec_units[f.const_rec_len] = l_u;
                f.const_rec_targets[f.const_rec_len] = l_t;
                f.const_rec_len += 1;
            } else {
                for ri in 0..saved_const_rec_len {
                    if saved_cr_vals[ri].len != 0 && saved_cr_vals[ri].ty == aval.ty && sameWords(g, aval, saved_cr_vals[ri]) {
                        f.const_rec_bindings[f.const_rec_len] = param_bindings[at];
                        f.const_rec_units[f.const_rec_len] = saved_const_rec_units[ri];
                        f.const_rec_targets[f.const_rec_len] = saved_const_rec_targets[ri];
                        f.const_rec_len += 1;
                        break;
                    }
                }
            }
        }
        recordDomainMask(g, f, aval);
        if tagOf(g, aval.ty) == wasmty::Tag.array && aval.len >= 2 {
            let da_p = findDirectArrayBySlot(f, w(g, aval, 0));
            if da_p >= 0 {
                let da = f.direct_arrays[da_p];
                recordDirectArray(f, param_bindings[at], da.slot_local, da.base, da.len_local, da.length, da.elem_ty, da.step, da.scalar_packed, da.pack_lo, da.pack_hi, da.static_addr, da.soa_idx);
            }
        }
        if (unique_arg_mask & ((1 as u32) << (at as u32))) != 0 {
            intmap::put(g.s.map_pool, f.unique_owned, param_bindings[at], f.loop_depth + 1);
        }
        let from_unique_boxed = (unique_boxed_mask & ((1 as u32) << (at as u32))) != 0;
        if from_unique_boxed {
            var pflag: u32 = if (unique_boxed_pre_mask & ((1 as u32) << (at as u32))) != 0 { UNIQUE_BOXED_PREEXISTING } else { 0 };
            if (unique_boxed_check_mask & ((1 as u32) << (at as u32))) != 0 { pflag |= UNIQUE_BOXED_CHECK_PATH; }
            intmap::put(g.s.map_pool, f.unique_boxed, param_bindings[at], (f.loop_depth + 1) | pflag);
        }
        if at < 32 && ((own_param_mask >> (at as u32)) & 1) != 0 {
            intmap::put(g.s.map_pool, f.unique_owned, param_bindings[at], f.loop_depth + 1);
            let tm_own .= g.units[target.unit - 1];
            let own_body .= tm_own.body(target.binding);
            let param_core_ty = tm_own.binding(param_bindings[at]).ty;
            if !f.exported && own_body && !own_body.exported && !squid_check_storage_types::isShared(tm_own.types, param_core_ty) && !g.types.arrayFrozen(aval.ty) {
                if isMutableOwnerTag(tagOf(g, aval.ty)) { recordMutableScoped(g, f, aval); }
                else { seedWritableLeaves(g, f, tm_own, param_core_ty, aval); }
            }
            if !from_unique_boxed {
                if own_body && !own_body.exported {
                    let uflags, uok = ownBoxedParamFlags(g, f, tm_own, own_body.scheme.obligations, param_core_ty, aval.ty);
                    if uok {
                        intmap::put(g.s.map_pool, f.unique_boxed, param_bindings[at], 1 | uflags);
                    }
                }
            }
        }
    }
    if use_flat_sum {
        f.pending_flat_sum = f.active_flat_sum;
        f.pending_flat_sum.returned_null = false;
        f.pending_flat_sum_node = body_root;
        f.pending_flat_sum_used = false;
    } else if use_dest_val {
        f.pending_dest_val = saved_dest_val;
        f.pending_dest_node = body_root;
        f.pending_dest_used = false;
    }
    let first_closure = f.known_closures_len;
    var setup_err = Error.none;
    if param_count == 4 && factory == 0 && !use_flat_sum && !use_dest_val && !use_da_ret {
        setup_err = prepareStreamSuffix(g, f, body_root, param_bindings, after, slot, exit);
    }
    var delivered = if factory != 0 { factory } else { body_root };
    if factory != 0 {
        let tm .= g.units[target.unit - 1];
        let suite = tm.node(factory);
        if suite.tag == core::Tag.suite || suite.tag == core::Tag.block_ {
            let children = tm.children(factory);
            for i in 0..(children.len - 1) {
                let init = tm.node(children[i]);
                if init.tag == core::Tag.bind && tm.node(init.b).tag == core::Tag.comptime_for && tm.node(children[0]).tag == core::Tag.bind {
                    setup_err = inlineColumn(g, f, children[i], param_bindings[0], fields);
                    if setup_err != Error.none { break; }
                    continue;
                }
                if i == 0 && split_arg != 0 {
                    if (own_param_mask & 1) != 0 {
                        intmap::put(g.s.map_pool, f.unique_owned, param_bindings[0], 1);
                    }
                    let _, bind_err = patternBind(g, f, children[i], fields);
                    if bind_err != Error.none { setup_err = bind_err; break; }
                    continue;
                }
                let _, prefix_err = stmt(g, f, children[i]);
                if prefix_err != Error.none { setup_err = prefix_err; break; }
            }
            delivered = forwardingRoot(tm, children[children.len - 1]);
        }
    }
    var body_val = neverVal();
    var b_err = setup_err;
    let saved_promote_ret_c = f.promote_tail_return_depth;
    if setup_err == Error.none {
        var rleft_c: i64 = 1024;
        if !use_flat_sum && !returnsEarlyOrRegion(g.units[target.unit - 1], delivered, true, rleft_c) {
            f.promote_tail_return_depth = exit;
        } else {
            f.promote_tail_return_depth = 0;
        }
        if f.return_ignores_nan { f.elide_f32_nan_node = delivered; }
        let v, err = stmt(g, f, delivered);
        f.elide_f32_nan_node = 0;
        body_val = v;
        b_err = err;
    }
    f.promote_tail_return_depth = saved_promote_ret_c;
    let fallthrough_flat_used = f.pending_flat_sum_used;
    let fallthrough_flat_sum = f.pending_flat_sum;
    f.pending_flat_sum_node = 0;
    f.pending_flat_sum_used = false;
    f.pending_dest_node = 0;
    f.pending_dest_used = false;
    f.defer_f32_nan = saved_defer_nan;
    var final_err = b_err;
    let no_early_exit_c = !use_flat_sum && s.slots[slot].deliver_count == 0;
    let early_flat_some = f.active_flat_sum.some_deliveries;
    if final_err == Error.none {
        if factory != 0 && body_val.ty == after {
            forwardFactoryResult(g, f, slot, exit, first_closure, body_val);
        } else if use_flat_sum {
            if body_val.ty != wasmty::never {
                if fallthrough_flat_used {
                    if fallthrough_flat_sum.has_fail_branch && fallthrough_flat_sum.returned_null {
                        br(g, f, OP_br, fallthrough_flat_sum.fail_depth);
                    } else {
                        let active_slot = f.active_flat_sum.slot;
                        f.active_flat_sum = fallthrough_flat_sum;
                        f.active_flat_sum.slot = active_slot;
                        f.active_flat_sum.returned_null = false;
                    }
                } else {
                    let uerr = emitUnpackNullableToFlat(g, f, body_val, f.active_flat_sum, body_root);
                    if uerr == Error.unsupported { g.recordFailure(g.units[target.unit - 1], body_root); }
                    else if uerr != Error.none { final_err = uerr; }
                }
            }
        } else {
            let derr = deliver(g, f, body_val, slot, body_root);
            if derr == Error.unsupported { g.recordFailure(g.units[target.unit - 1], body_root); }
            else if derr != Error.none { final_err = derr; }
        }
    }
    if final_err == Error.none && !use_flat_sum && s.slots[slot].deliver_count == 1 {
        propagateKnownClosures(g, f, s.slots[slot].last_src, s.slots[slot].value, exit - 1);
        propagateValOwnerFacts(g, f, s.slots[slot].last_src, s.slots[slot].value);
    }
    let flat_some_only = use_flat_sum && f.active_flat_sum.has_fail_branch &&
        early_flat_some == 0 && body_val.ty != wasmty::never &&
        !(fallthrough_flat_used && fallthrough_flat_sum.returned_null);
    if final_err == Error.none && ((no_early_exit_c && body_val.ty != wasmty::never) || flat_some_only) {
        promoteCheckedFacts(f, exit);
    }
    close(g, f);
    var final_flat_sum = f.active_flat_sum;
    final_flat_sum.returned_null = false;
    if final_err == Error.none {
        if use_flat_sum {
            applyViewMemsFromArray(g, f, final_flat_sum.payload, final_flat_sum.view_mems);
        } else {
            propagateSlotMask(g, f, slot, caller_locals_mark);
        }
    }

    s.labels.resize(labels_mark);
    if !linear_driver { f.inline_depth -= 1; }
    f.inlined_proven_all = saved_inlined_proven_all;
    f.inlining_targets_base = saved_inlining_targets_base;
    f.inlining_targets_len -= 1;
    f.unit = saved_unit;
    f.env = saved_env;
    f.bindings = saved_bindings;
    f.with_cells = saved_with_cells;
    f.unique_boxed = saved_unique_boxed;
    f.unique_boxed_safe_refs = saved_unique_boxed_safe_refs;
    f.excl_merge_len = saved_excl_merge_len;
    f.excl_merge_base = saved_excl_merge_base;
    f.excl_arm_len = saved_excl_arm_len;
    f.excl_arm_base = saved_excl_arm_base;
    f.dead_subtrees_len = saved_dead_len;
    f.dead_subtrees_base = saved_dead_base;
    f.exiting_arm_len = saved_exit_len;
    f.exiting_arm_base = saved_exit_base;
    f.non_escaping_project_node = saved_non_esc_proj;
    f.last_snapshot_box_node = saved_last_snap;
    f.const_rec_bindings = saved_const_rec_bindings;
    f.const_rec_units = saved_const_rec_units;
    f.const_rec_targets = saved_const_rec_targets;
    f.const_rec_len = saved_const_rec_len;
    f.inlined_uncaptured = saved_inlined_uncaptured;
    f.inlined_uncaptured_len = saved_inlined_uncaptured_len;
    f.unique_owned = saved_unique_owned;
    f.reuse_nodes = saved_reuse_nodes;
    f.reuse_nodes_len = saved_reuse_nodes_len;
    f.reuse_block = saved_reuse_block;
    f.reuse_ty = saved_reuse_ty;
    f.reuse_preexisting = saved_reuse_preexisting;
    f.reuse_check_path = saved_reuse_check_path;
    f.boxed_noop_alias = saved_boxed_noop_alias;
    f.boxed_update_copied = saved_boxed_update_copied;
    f.boxed_update_rhs_node = saved_boxed_update_rhs;
    f.loop_depth = saved_loop_depth;
    f.enclosing_loop = saved_enclosing_loop;
    f.indirect_bound_binding = saved_indirect_b;
    f.indirect_bound_len = saved_indirect_l;
    f.indirect_bound_distinct_local = saved_indirect_d;
    f.fn_return_block = saved_fn_ret_block;
    f.self_tco_loop = saved_self_tco_loop;
    f.tail_call_node = saved_tail_call;
    f.tco_inhibit = saved_tco_inhibit;
    f.owned_uses_computed = saved_owned_computed;
    f.owned_uses = saved_owned_uses;
    f.owned_flows = saved_owned_flows;
    f.owned_kept = saved_owned_kept;
    f.owned_last = saved_owned_last;
    f.nan_elide_computed = saved_nan_computed;
    f.nan_observed = saved_nan_observed;
    f.return_ignores_nan = saved_return_ignores_nan;
    f.elide_nan_block = saved_elide_nan_block;
    f.f32_scope = saved_f32_scope;
    f.f32_branch = saved_f32_branch;
    f.packed_f32x4 = saved_packs;
    f.packed_f32x4_len = saved_packs_len;
    f.finite_f32 = saved_finite_f32;
    f.finite_f32_len = saved_finite_f32_len;
    f.inlined_body_binding = saved_inlined_body;
    f.inline_call_unit = saved_call_unit;
    f.inline_call_node = saved_call_node;
    f.inlined_body_root = saved_inlined_root;
    f.labels_base = saved_labels_base;
    f.scratch_body = saved_scratch_body;
    f.scratch_cut = saved_scratch_cut;
    f.serial = saved_serial;
    f.checked_range = saved_checked_range;
    f.current_call = saved_current_call;
    f.field_value = saved_field_value;
    f.evidence_context = saved_evidence_context;
    f.direct_returns = saved_direct_returns;
    f.worker_spec = saved_worker_spec;
    f.worker_scc_idx = saved_worker_scc_idx;
    f.peel_active = saved_peel_active;
    f.peel_force_leaf = saved_peel_force_leaf;
    f.tag_peel_active = saved_tag_peel_active;
    f.tag_peel_in_progress = saved_tag_peel_in_progress;
    f.pending_flat_sum = saved_pfs;
    f.pending_flat_sum_node = 0;
    f.pending_flat_sum_used = saved_pfs_used;
    f.active_flat_sum = saved_afs;
    f.pending_dest_val = saved_dest_val;
    f.pending_dest_node = 0;
    f.pending_dest_used = saved_dest_used;
    f.inplace_carry_bind = saved_ic_bind;
    f.inplace_carry_replaced = saved_ic_replaced;
    f.inplace_carry_val = saved_ic_val;
    f.iter_carry_pat_bind = saved_iter_pat;
    f.iter_carry_val = saved_iter_val;

    if final_err != Error.none { return neverVal(), false, final_err; }
    if use_flat_sum {
        final_flat_sum.slot = saved_pfs.slot;
        f.pending_flat_sum = final_flat_sum;
        f.pending_flat_sum_used = true;
        let dummy_loc = if final_flat_sum.has_fail_branch { w(g, final_flat_sum.payload, 0) } else { final_flat_sum.tag_local };
        return valOf1(g, after, dummy_loc), true, Error.none;
    }
    if use_dest_val {
        f.pending_dest_used = true;
    }
    if !g.s.slots[slot].present {
        return neverVal(), true, Error.none;
    }
    let ret_val = g.s.slots[slot].value;
    if !use_dest_val && direct.len == 1 && ret_val.len >= 2 && tagOf(g, ret_val.ty) == wasmty::Tag.nominal {
        noteStepSeed(g, f, target, body_root, param_bindings[0], g.s.vals[direct.start], ret_val);
    }
    if tagOf(g, ret_val.ty) == wasmty::Tag.array && ret_val.len >= 2 && !g.types.arrayFrozen(ret_val.ty) {
        let tm .= g.units[target.unit - 1];
        var matched_param = false;
        for at in 0..param_count {
            let aval = g.s.vals[direct.start + at];
            if tagOf(g, aval.ty) != wasmty::Tag.array || aval.len < 2 { continue; }
            if calleeReturnsParamHandle(g, tm, body_root, param_bindings[at], 0) {
                if !lengthFollowsBody(g, tm, body_root) { invalidateCheckedOwner(g, f, aval); }
                propagateArrayFacts(g, f, aval, ret_val);
                if aval.ty == ret_val.ty {
                    return aval, true, Error.none;
                }
                matched_param = true;
                break;
            }
        }
        if !matched_param && summarizeOwnerReturn(g, target, direct.len as i64) == owner_fresh {
            recordMutable(g, f, ret_val);
        }
    } else if tagOf(g, ret_val.ty) == wasmty::Tag.tuple {
        let rboxed, rb_err = g.types.boxed(ret_val.ty);
        if rb_err == Error.none && !rboxed {
            let tn = g.types.node(ret_val.ty);
            let tm .= g.units[target.unit - 1];
            var woff: u32 = 0;
            for ei in 0..(tn.b as i64) {
                let ety = g.types.words[tn.a + ei];
                let elen, lerr = layoutLen(g, f, ety, id);
                if lerr != Error.none { break; }
                if tagOf(g, ety) == wasmty::Tag.array && elen == 2 && woff + 2 <= ret_val.len && !g.types.arrayFrozen(ety) {
                    let elem_val = Val { ety, ret_val.start + woff, 2 };
                    for at in 0..param_count {
                        let aval = g.s.vals[direct.start + at];
                        if tagOf(g, aval.ty) != wasmty::Tag.array || aval.len < 2 { continue; }
                        if calleeReturnsParamAt(g, tm, body_root, param_bindings[at], ei, 0) {
                            if !lengthFollowsBody(g, tm, body_root) { invalidateCheckedOwner(g, f, aval); }
                            propagateArrayFacts(g, f, aval, elem_val);
                            break;
                        }
                    }
                }
                woff += elen;
            }
        }
    }
    return ret_val, true, Error.none;
}

// What is known of an argument's length after an inlined body is what held at
// the end of the body. An early return leaves from another place, where the
// body may have resized the array.
fn lengthFollowsBody(g: Generator&, m: const Module&, body_root: u32) -> bool {
    var left: i64 = 1024;
    if !returnsEarly(m, body_root, true, left) { return true; }
    left = 1024;
    return noStorageResize(g, m, body_root, left);
}
// Whether `id` always traps (`@panic`) without branching to any return label.
recursive fn exprAlwaysTraps(m: const Module&, id: u32, depth: i64 = 0) -> bool {
    if id == 0 || depth > 8 { return false; }
    let n = m.node(id);
    match n.tag {
        panic => { return true; },
        suite, block_ => {
            if n.tag == core::Tag.block_ && n.c != 0 { return false; }
            let ch = m.children(id);
            if ch.len == 0 { return false; }
            return exprAlwaysTraps(m, ch[ch.len - 1], depth + 1);
        },
        if_stmt, if_value => {
            return n.c != 0 && exprAlwaysTraps(m, n.b, depth + 1) && exprAlwaysTraps(m, n.c, depth + 1);
        },
        _ => { return false; },
    }
}

// Whether `id` may return from another place than its end. `tail`: `id` is there.
recursive fn returnsEarly(m: const Module&, id: u32, tail: bool, left: i64&) -> bool {
    if id == 0 { return false; }
    if left <= 0 { return true; }
    left -= 1;
    let n = m.node(id);
    match n.tag {
        constant, reference, panic, closure => { return false; },
        return_ => { if exprAlwaysTraps(m, n.a) { return false; } return !tail || returnsEarly(m, n.a, true, left); },
        suite, block_ => {
            let children = m.children(id);
            for child, at in children { if returnsEarly(m, child, tail && at + 1 == children.len, left) { return true; } }
            return false;
        },
        product, record, array, array_op, storage => {
            for child in m.children(id) { if returnsEarly(m, child, false, left) { return true; } }
            return false;
        },
        bind, construct => { return returnsEarly(m, n.b, false, left); },
        project => { return returnsEarly(m, n.a, false, left); },
        scalar, logical, apply, associated => { return returnsEarly(m, n.a, false, left) || returnsEarly(m, n.b, false, left); },
        if_stmt, if_value => {
            return returnsEarly(m, n.a, false, left) || returnsEarly(m, n.b, false, left) || returnsEarly(m, n.c, false, left);
        },
        call => {
            for argument in m.call(id).arguments { if returnsEarly(m, argument, false, left) { return true; } }
            return false;
        },
        loop_ => {
            let info = m.loopInfo(id);
            return returnsEarly(m, info.first, false, left) || returnsEarly(m, info.end, false, left) || returnsEarly(m, info.body, false, left);
        },
        match_ => {
            for input in m.matchInputs(id) { if returnsEarly(m, input, false, left) { return true; } }
            for arm in m.matchArms(id) {
                if returnsEarly(m, arm.guard_, false, left) || returnsEarly(m, arm.body, false, left) { return true; }
            }
            return false;
        },
        update => {
            for selector in m.updateSelectors(id) {
                if selector.kind == core::UpdateKind.index && returnsEarly(m, selector.index, false, left) { return true; }
            }
            return returnsEarly(m, m.updateInfo(id).value, false, left);
        },
        _ => { return true; },
    }
}

// Whether `id` may return early or cross a region/handler barrier along its tail path.
recursive fn returnsEarlyOrRegion(m: const Module&, id: u32, tail: bool, left: i64&, block_target: u32 = 0) -> bool {
    if id == 0 { return false; }
    if left <= 0 { return true; }
    left -= 1;
    let n = m.node(id);
    match n.tag {
        constant, reference, panic, closure => { return false; },
        return_ => {
            if exprAlwaysTraps(m, n.a) { return false; }
            if n.c != 0 { return true; }
            if block_target != 0 && n.b == block_target {
                return !tail || returnsEarlyOrRegion(m, n.a, true, left, block_target);
            }
            return !tail || returnsEarlyOrRegion(m, n.a, true, left, 0);
        },
        suite => {
            let children = m.children(id);
            for child, at in children { if returnsEarlyOrRegion(m, child, tail && at + 1 == children.len, left, block_target) { return true; } }
            return false;
        },
        block_ => {
            if n.c == 1 { return true; }
            let target = if n.c == 2 { id } else { block_target };
            let children = m.children(id);
            for child, at in children { if returnsEarlyOrRegion(m, child, (if n.c == 2 { true } else { tail }) && at + 1 == children.len, left, target) { return true; } }
            return false;
        },
        product, record, array, array_op, storage => {
            for child in m.children(id) { if returnsEarlyOrRegion(m, child, false, left) { return true; } }
            return false;
        },
        bind, construct => { return returnsEarlyOrRegion(m, n.b, false, left); },
        project => { return returnsEarlyOrRegion(m, n.a, false, left); },
        scalar, logical, apply, associated => { return returnsEarlyOrRegion(m, n.a, false, left) || returnsEarlyOrRegion(m, n.b, false, left); },
        if_stmt, if_value => {
            return returnsEarlyOrRegion(m, n.a, false, left) || returnsEarlyOrRegion(m, n.b, false, left) || returnsEarlyOrRegion(m, n.c, false, left);
        },
        call => {
            for argument in m.call(id).arguments { if returnsEarlyOrRegion(m, argument, false, left) { return true; } }
            return false;
        },
        loop_ => {
            let info = m.loopInfo(id);
            return returnsEarlyOrRegion(m, info.first, false, left) || returnsEarlyOrRegion(m, info.end, false, left) || returnsEarlyOrRegion(m, info.body, false, left);
        },
        match_ => {
            for input in m.matchInputs(id) { if returnsEarlyOrRegion(m, input, false, left) { return true; } }
            for arm in m.matchArms(id) {
                if returnsEarlyOrRegion(m, arm.guard_, false, left) || returnsEarlyOrRegion(m, arm.body, false, left) { return true; }
            }
            return false;
        },
        update => {
            for selector in m.updateSelectors(id) {
                if selector.kind == core::UpdateKind.index && returnsEarlyOrRegion(m, selector.index, false, left) { return true; }
            }
            let info = m.updateInfo(id);
            return returnsEarlyOrRegion(m, info.root, false, left) || returnsEarlyOrRegion(m, info.value, false, left);
        },
        spark => {
            let sinfo = m.sparkInfo(id);
            if returnsEarlyOrRegion(m, sinfo.source, false, left) ||
                returnsEarlyOrRegion(m, sinfo.end, false, left) ||
                returnsEarlyOrRegion(m, sinfo.body, false, left) ||
                returnsEarlyOrRegion(m, sinfo.init, false, left) ||
                returnsEarlyOrRegion(m, sinfo.combine, false, left) { return true; }
            for dim in 0..m.sparkExtraDimCount(id) {
                if returnsEarlyOrRegion(m, m.sparkExtraDimStart(id, dim), false, left) ||
                    returnsEarlyOrRegion(m, m.sparkExtraDimEnd(id, dim), false, left) { return true; }
            }
            return false;
        },
        _ => { return true; },
    }
}

fn propagateArrayFacts(g: const Generator&, f: Fn&, src: Val, dst: Val) {
    if src.len < 2 || dst.len < 2 { return; }
    if knownMutable(g, f, src) { recordMutable(g, f, dst); }
    let s0 = w(g, src, 0);
    let s1 = w(g, src, 1);
    let d0 = w(g, dst, 0);
    let d1 = w(g, dst, 1);
    let ca = findCheckedArray(f, s0, s1);
    if ca >= 0 {
        recordCheckedArray(f, d0, d1, f.checked_arrays[ca].base, f.checked_arrays[ca].length);
    }
    let cg = findCheckedGrow(f, s0, s1);
    if cg >= 0 {
        recordCheckedGrow(f, d0, d1, f.checked_grows[cg].entry);
    }
    let wr = findWorkerR(g, f, s0, s1);
    if wr >= 0 {
        recordWorkerR(g, f, d0, d1, g.s.worker_facts[wr].base, g.s.worker_facts[wr].length);
    }
    let wm = findWorkerM(g, f, s0, s1);
    if wm >= 0 {
        recordWorkerM(g, f, d0, d1, g.s.worker_facts[wm].entry);
    }
    let cp = findCheckedPoolByHandle(f, s0, s1);
    if cp >= 0 && findCheckedPoolByHandle(f, d0, d1) < 0 && f.checked_pools_len < 32 {
        let e = f.checked_pools[cp];
        f.checked_pools[f.checked_pools_len] = CheckedPool {
            unit: e.unit, binding: e.binding, ty: dst.ty, slot: d0, generation: d1,
            base: e.base, length: e.length, exact_length: e.exact_length, depth: f.depth,
        };
        f.checked_pools_len += 1;
    }
}
fn propagateViewFacts(g: const Generator&, f: Fn&, src: Val, dst: Val) {
    if src.len != 4 || dst.len != 4 { return; }
    let s0 = w(g, src, 0); let s1 = w(g, src, 1); let s2 = w(g, src, 2); let s3 = w(g, src, 3);
    let d0 = w(g, dst, 0); let d1 = w(g, dst, 1); let d2 = w(g, dst, 2); let d3 = w(g, dst, 3);
    let ca = findCheckedArray(f, s0, s1);
    if ca >= 0 { recordCheckedArray(f, d0, d1, f.checked_arrays[ca].base, f.checked_arrays[ca].length); }
    let cg = findCheckedGrow(f, s0, s1);
    if cg >= 0 { recordCheckedGrow(f, d0, d1, f.checked_grows[cg].entry); }
    let cv = findCheckedView(f, s0, s1, s2, s3);
    if cv >= 0 { recordCheckedView(f, d0, d1, d2, d3, f.checked_views[cv].base); }
    let pv = findProvenView(f, s0, s1, s2, s3, true);
    if pv >= 0 {
        let e = f.proven_views[pv];
        recordProvenView(f, d0, d1, d2, d3, e.nonempty_only, e.borrowed_param, e.guard_index);
    }
    let wv = findWorkerV(g, f, s0, s1);
    if wv >= 0 { recordWorkerV(g, f, dst, g.s.worker_facts[wv].base, g.s.worker_facts[wv].length); }
    let cp = findCheckedPoolByHandle(f, s0, s1);
    if cp >= 0 && findCheckedPoolByHandle(f, d0, d1) < 0 && f.checked_pools_len < 32 {
        let e = f.checked_pools[cp];
        f.checked_pools[f.checked_pools_len] = CheckedPool {
            unit: e.unit, binding: e.binding, ty: e.ty, slot: d0, generation: d1,
            base: e.base, length: e.length, exact_length: e.exact_length, depth: f.depth,
        };
        f.checked_pools_len += 1;
    }
}
recursive fn propagateValOwnerFacts(g: Generator&, f: Fn&, src: Val, dst: Val, depth: i64 = 0) {
    if depth > 8 || src.ty != dst.ty || src.len != dst.len { return; }
    if src.len == 1 {
        let sp = w(g, src, 0);
        let dp = w(g, dst, 0);
        if sp != dp && f.checked_field_vals_len != 0 {
            let boxed, berr = g.types.boxed(src.ty);
            if berr == Error.none && boxed {
                let n = f.checked_field_vals_len;
                for fi in 0..n {
                    let entry = f.checked_field_vals[fi];
                    if entry.ptr == sp {
                        recordCheckedFieldVal(f, dp, entry.offset, entry.val);
                    }
                }
            }
        }
        return;
    }
    if src.len < 2 { return; }
    let t = tagOf(g, src.ty);
    if isMutableOwnerTag(t) && src.len == 2 {
        propagateArrayFacts(g, f, src, dst);
        return;
    }
    if t == wasmty::Tag.view && src.len == 4 {
        propagateViewFacts(g, f, src, dst);
        return;
    }
    // Single-constructor flat nominal/record/tuple wrappers (e.g. Writer wrapping #[U8]).
    let boxed, berr = g.types.boxed(src.ty);
    if berr != Error.none || boxed { return; }
    var inner_ty = src.ty;
    if t == wasmty::Tag.nominal {
        let cases, cerr = g.types.variants(src.ty);
        if cerr != Error.none || cases.len != 1 { return; }
        inner_ty = g.types.variant_payloads[cases.payloads];
        propagateValOwnerFacts(g, f, Val { inner_ty, src.start, src.len }, Val { inner_ty, dst.start, dst.len }, depth + 1);
        return;
    }
    if t == wasmty::Tag.record {
        let rn = g.types.node(inner_ty);
        var woff: u32 = 0;
        for fi in 0..(rn.b as i64) {
            let fty = g.types.recordField(inner_ty, fi).ty;
            let flay, ferr = g.types.layout(fty);
            if ferr != Error.none { return; }
            let flen = flay.len as u32;
            if woff + flen > src.len { return; }
            if flen >= 1 {
                propagateValOwnerFacts(g, f, Val { fty, src.start + woff, flen }, Val { fty, dst.start + woff, flen }, depth + 1);
            }
            woff += flen;
        }
    } else if t == wasmty::Tag.tuple {
        let tn = g.types.node(inner_ty);
        var woff: u32 = 0;
        for ei in 0..(tn.b as i64) {
            let ety = g.types.words[tn.a + ei];
            let elay, eerr = g.types.layout(ety);
            if eerr != Error.none { return; }
            let elen = elay.len as u32;
            if woff + elen > src.len { return; }
            if elen >= 1 {
                propagateValOwnerFacts(g, f, Val { ety, src.start + woff, elen }, Val { ety, dst.start + woff, elen }, depth + 1);
            }
            woff += elen;
        }
    }
}

fn forwardingRoot(tm: const Module&, body_root: u32) -> u32 {
    var root = body_root;
    for step in 0..8 {
        let n = tm.node(root);
        if n.tag == core::Tag.return_ { root = n.a; }
        else if (n.tag == core::Tag.block_ || n.tag == core::Tag.suite) && n.b == 1 {
            root = tm.children(root)[0];
        } else { break; }
    }
    return root;
}
fn forwardedParameter(tm: const Module&, body: const core::Body&, id: u32) -> i64 {
    let binding = localRef(tm, id);
    if binding != 0 {
        for parameter, at in tm.bodyParameters(body) {
            if parameter.binding == binding { return at; }
        }
    }
    return -1;
}
fn simdForwardingOperands(tm: const Module&, body: const core::Body&, left: u32, right: u32) -> bool {
    if forwardedParameter(tm, body, left) < 0 { return false; }
    if right == 0 || forwardedParameter(tm, body, right) >= 0 { return true; }
    if tm.node(right).tag != core::Tag.product { return false; }
    let pair = tm.children(right);
    return pair.len == 2 && forwardedParameter(tm, body, pair[0]) >= 0 && forwardedParameter(tm, body, pair[1]) >= 0;
}
// Forward immutable tuple lanes by sharing their word IDs. A two-vector
// product stays flat for select, shuffle and multiply-add, so forwarding
// these wrappers never copies a vector through a result slot.
fn forwardSimd(g: Generator&, f: Fn&, tm: const Module&, body: const core::Body&, root: u32,
    args: Vals, result: Ty, id: u32, elide_nan: bool) -> Val, bool, Error {
    let n = tm.node(root);
    if n.tag == core::Tag.scalar && n.c == 0 && simdForwardingOperands(tm, body, n.a, n.b) {
        let left = g.s.vals[args.start + forwardedParameter(tm, body, n.a)];
        if (left.len == 4 || left.len == 2) && tagOf(g, left.ty) == wasmty::Tag.tuple {
            var right = neverVal();
            if n.b != 0 {
                let index = forwardedParameter(tm, body, n.b);
                if index >= 0 {
                    right = g.s.vals[args.start + index];
                } else {
                    let pair = tm.children(n.b);
                    let first = g.s.vals[args.start + forwardedParameter(tm, body, pair[0])];
                    let second = g.s.vals[args.start + forwardedParameter(tm, body, pair[1])];
                    if first.len != left.len || second.len != left.len { return neverVal(), false, Error.none; }
                    let start = g.s.words.len as u32;
                    for lane in 0..(first.len as i64) { g.s.words.push(w(g, first, lane)); }
                    for lane in 0..(second.len as i64) { g.s.words.push(w(g, second, lane)); }
                    right = Val { start: start, len: first.len + second.len };
                }
            }
            let selector = laneSelectorOperand(n.op, n.a, n.b);
            var selector_node: u32 = 0;
            if selector != 0 && f.forward_depth == 1 {
                let cm .= g.units[f.unit - 1];
                if cm.node(id).tag == core::Tag.call {
                    let call = cm.call(id);
                    let wrapper = BindingRef { tm.unit, body.binding };
                    if g.resolve(cm, call.target) == wrapper {
                        let at = forwardedParameter(tm, body, selector);
                        if at >= 0 && at < call.arguments.len { selector_node = call.arguments[at]; }
                    }
                }
            }
            let value, error = lanes(g, f, n.op, left, right, result, id, elide_nan, selector_node);
            return value, true, error;
        }
        if left.len == 1 && (n.op == core::Op.i8x16_splat || n.op == core::Op.i16x8_splat) {
            let cf, known = constU32(f, w(g, left, 0), true);
            if known {
                useConstU32(cf);
                let word: u32 = if n.op == core::Op.i8x16_splat {
                    (cf.value & 0xff) * 0x01010101
                } else {
                    (cf.value & 0xffff) * 0x00010001
                };
                v128Const4(g, word);
                let out_val = popV128(g, f, result);
                let sh_idx = shadowIndex(g.s.words[out_val.start]);
                let w64 = (word as u64) | ((word as u64) << 32);
                g.s.v128_shadows[sh_idx].has_const = true;
                g.s.v128_shadows[sh_idx].const_lo = w64;
                g.s.v128_shadows[sh_idx].const_hi = w64;
                return out_val, true, Error.none;
            }
            lget(g, w(g, left, 0));
            if n.op == core::Op.i8x16_splat { simdOp(g, SIMD_i8x16_splat); } else { simdOp(g, SIMD_i16x8_splat); }
            return popV128(g, f, result), true, Error.none;
        }
    } else if n.tag == core::Tag.product && args.len == 1 && (n.b == 4 || n.b == 2) {
        let arg = g.s.vals[args.start];
        if n.b == 4 && (arg.ty == wasmty::f32_ || arg.ty == wasmty::u32_) {
            for child in tm.children(root) {
                if forwardedParameter(tm, body, child) != 0 { return neverVal(), false, Error.none; }
            }
            let word = w(g, arg, 0);
            if arg.ty == wasmty::u32_ {
                let cf, known = constU32(f, word, true);
                if known {
                    useConstU32(cf);
                    v128Const4(g, cf.value);
                    let out_val = popV128(g, f, result);
                    let sh_idx = shadowIndex(g.s.words[out_val.start]);
                    let w64 = (cf.value as u64) | ((cf.value as u64) << 32);
                    g.s.v128_shadows[sh_idx].has_const = true;
                    g.s.v128_shadows[sh_idx].const_lo = w64;
                    g.s.v128_shadows[sh_idx].const_hi = w64;
                    return out_val, true, Error.none;
                }
            }
            lget(g, word);
            if arg.ty == wasmty::f32_ { simdOp(g, SIMD_f32x4_splat); } else { simdOp(g, SIMD_i32x4_splat); }
            return popV128(g, f, result), true, Error.none;
        }
        if n.b == 2 && (arg.ty == wasmty::f64_ || arg.ty == wasmty::u64_) {
            for child in tm.children(root) {
                if forwardedParameter(tm, body, child) != 0 { return neverVal(), false, Error.none; }
            }
            let word = w(g, arg, 0);
            if arg.ty == wasmty::u64_ {
                let cf, known = constU64(f, word, true);
                if known {
                    useConstU64(cf);
                    let lo32 = (cf.value & 0xffffffff) as u32;
                    let hi32 = (cf.value >> 32) as u32;
                    v128ConstWords(g, lo32, hi32, lo32, hi32);
                    let out_val = popV128(g, f, result);
                    let sh_idx = shadowIndex(g.s.words[out_val.start]);
                    g.s.v128_shadows[sh_idx].has_const = true;
                    g.s.v128_shadows[sh_idx].const_lo = cf.value;
                    g.s.v128_shadows[sh_idx].const_hi = cf.value;
                    return out_val, true, Error.none;
                }
            }
            lget(g, word);
            if arg.ty == wasmty::f64_ { simdOp(g, SIMD_f64x2_splat); } else { simdOp(g, SIMD_i64x2_splat); }
            return popV128(g, f, result), true, Error.none;
        }
    }
    return neverVal(), false, Error.none;
}

// A wrapper whose body only passes its parameters to an intrinsic, associated
// member or named function can be resolved at the call site.
// Polymorphic `.at` proofs in `index_proofs` defer receiver verification until
// monomorphization. Ensure the concrete receiver is a built-in collection whose
// `.at` forwards a primitive element read and whose `.length` is primitive.
fn provenAtCallSafe(g: Generator&, unit: u32, id: u32, target: BindingRef, recv_ty: Ty, env: Env) -> bool {
    if id == 0 || !g.hasUnit(unit) { return true; }
    let cm .= g.units[unit - 1];
    let cn = cm.node(id);
    if cn.tag != core::Tag.apply || cm.node(cn.a).tag != core::Tag.project { return true; }
    let proj = cm.node(cn.a);
    var r_core = cm.typeOf(proj.a);
    if cm.types.node(r_core).tag == types::Tag.usage { r_core = cm.types.node(r_core).a; }
    r_core = squid_check_storage_types::unwrapShared(cm.types, r_core);
    if cm.types.node(r_core).tag != types::Tag.variable { return true; }
    if recv_ty <= wasmty::never || !forwardsElementRead(g, target) { return false; }
    let rtag = tagOf(g, recv_ty);
    if rtag != wasmty::Tag.array && rtag != wasmty::Tag.view && rtag != wasmty::Tag.seq { return false; }
    for ob in cm.obligations {
        if ob.kind == types::ObligationKind.field && ob.name != 0 {
            let sp = cm.fieldSpelling(ob.name);
            if sp.present && sp.value == "length" {
                return readsLength(g, cm, proj.a, ob.name, env);
            }
        }
    }
    return true;
}

recursive fn forward(g: Generator&, f: Fn&, tm: const Module&, body: const core::Body&, arguments: Vals, callee: Ty, result: Ty, id: u32, elide_nan: bool, elide_narrow: bool = false) -> Val, bool, Error {
    let m .= g.units[f.unit - 1];
    let parameters = tm.bodyParameters(body);
    let root = forwardingRoot(tm, body.root);
    let n = tm.node(root);
    if !body.exported {
        let value, forwarded, error = forwardSimd(g, f, tm, body, root, arguments, result, id, elide_nan);
        if forwarded { return value, true, error; }
    }
    // Forward single-argument scalar conversions through their checked
    // methods. The dispatch receiver can be either the input or the result.
    if (n.tag == core::Tag.result_associated || n.tag == core::Tag.project) &&
        arguments.len == 1 && parameters.len == 1 && forwardedParameter(tm, body, n.a) == 0 &&
        isScalarTag(g.types.node(result).tag) {
        let input = g.s.vals[arguments.start].ty;
        if !isScalarTag(g.types.node(input).tag) { return neverVal(), false, Error.none; }
        var receiver = result;
        var member = n.b;
        if n.tag == core::Tag.project {
            receiver = input;
            member = tm.projection(n.b).field;
        }
        let identity, ok = g.receiverIdentity(receiver);
        if !ok { return neverVal(), false, Error.none; }
        let target, found = g.dispatchTarget(tm, identity, member, types::Operator.none);
        if !found || requiresEvidence(g, target) { return neverVal(), false, Error.none; }
        let value, error = callTarget(g, f, target, arguments, callee, result, id, elide_nan);
        return value, true, error;
    }
    var operands: u32[8] = [0; 8];
    var operand_count: i64 = 0;
    if n.tag == core::Tag.associated {
        operands[0] = n.a;
        operand_count = 1;
        if n.b != 0 { operands[1] = n.b; operand_count = 2; }
    } else if n.tag == core::Tag.call {
        let inner_arguments = tm.call(root).arguments;
        if inner_arguments.len > 8 { return neverVal(), false, Error.none; }
        for operand, at in inner_arguments { operands[at] = operand; }
        operand_count = inner_arguments.len;
    } else if n.tag == core::Tag.array_op || n.tag == core::Tag.storage {
        let children = tm.children(root);
        if children.len == 0 || children.len > 8 { return neverVal(), false, Error.none; }
        for operand, at in children { operands[at] = operand; }
        operand_count = children.len;
    } else { return neverVal(), false, Error.none; }
    let forwarded = g.reserveVals(operand_count);
    for at in 0..operand_count {
        let operand = operands[at];
        if tm.node(operand).tag != core::Tag.reference { return neverVal(), false, Error.none; }
        let ref = tm.reference(operand);
        if ref.unit != 0 && ref.unit != tm.unit { return neverVal(), false, Error.none; }
        var found = false;
        for parameter, position in parameters {
            if parameter.binding == ref.binding {
                g.s.vals[forwarded.start + at] = g.s.vals[arguments.start + position];
                found = true;
                break;
            }
        }
        if !found { return neverVal(), false, Error.none; }
    }
    if n.tag == core::Tag.array_op {
        let operation = tm.arrayOperation(root);
        match operation {
            length => {
                if operand_count != 1 { return neverVal(), false, Error.none; }
                let length, error = lengthOf(g, f, g.s.vals[forwarded.start], id);
                if error != Error.none { return neverVal(), false, error; }
                return valOf1(g, wasmty::u32_, length), true, Error.none;
            },
            get => {
                if operand_count != 2 { return neverVal(), false, Error.none; }
                let index, error = scalarLocal(g, f, g.s.vals[forwarded.start + 1], id);
                if error != Error.none { return neverVal(), false, error; }
                let recv = g.s.vals[forwarded.start];
                let proof_id = if provenAtCallSafe(g, f.unit, id, BindingRef { tm.unit, body.binding }, recv.ty, f.env) { id } else { 0 };
                let value, error = readElement(g, f, recv, index, proof_id);
                return value, true, error;
            },
            simd_load, simd_store, simd_load_u8x16, simd_store_u8x16, simd_load_f64x2, simd_store_f64x2, simd_load_u16x8, simd_store_u16x8, simd_load_u64x2, simd_store_u64x2, load_u32_le, load_u64_le, store_u32_le, store_u64_le => {
                let container = g.s.vals[forwarded.start];
                let index, error = scalarLocal(g, f, g.s.vals[forwarded.start + 1], id);
                if error != Error.none { return neverVal(), true, error; }
                let element, error = elementOf(g, f, container.ty, id);
                if error != Error.none { return neverVal(), true, error; }
                let step, error = stride(g, f, element, id);
                if error != Error.none { return neverVal(), true, error; }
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
                    let value, error = emitSimdLoadOp(g, f, operation, container, index, element, step, id, 0, lane_count);
                    return value, true, error;
                }
                if tagOf(g, container.ty) == wasmty::Tag.array {
                    let da_idx = findDirectArrayBySlot(f, w(g, container, 0));
                    if da_idx >= 0 && !isDirectNonAos(f.direct_arrays[da_idx]) {
                        let da = f.direct_arrays[da_idx];
                        let value, error = emitDirectArraySimdStore(g, f, da, container, operation, index, lane_count,
                            g.s.vals[forwarded.start + 2], id);
                        return value, true, error;
                    }
                }
                let address, error = simdAddress(g, f, container, index, step, id, 0, lane_count);
                if error != Error.none { return neverVal(), true, error; }
                // Every argument has already run. The wrapper has no RHS
                // evaluation between the first bounds check and the write.
                if is_store_u32_le || is_store_u64_le {
                    let value, error = scalarUnalignedStoreAt(g, f, container, index, address, step, lane_count, is_store_u64_le,
                        g.s.vals[forwarded.start + 2], true, id);
                    return value, true, error;
                }
                if is_u8x16 || is_u16x8 || is_u64x2 || is_f64x2 {
                    let align_log2: u32 = if is_f64x2 || is_u64x2 { 3 } else if is_u16x8 { 1 } else { 0 };
                    let value, error = simdStoreWideAt(g, f, container, index, address, step, lane_count, align_log2,
                        g.s.vals[forwarded.start + 2], true, id);
                    return value, true, error;
                }
                let value, error = simdStoreAt(g, f, container, index, address, element, step,
                    g.s.vals[forwarded.start + 2], true, id);
                return value, true, error;
            },
            fill, generate => {
                if operand_count != 2 || tagOf(g, result) == wasmty::Tag.never { return neverVal(), false, Error.none; }
                let count, error = scalarLocal(g, f, g.s.vals[forwarded.start], id);
                if error != Error.none { return neverVal(), false, error; }
                let value, error = emitFillOrGenerate(g, f, operation == collections::Op.fill, count, g.s.vals[forwarded.start + 1], result, id);
                return value, true, error;
            },
            _ => { return neverVal(), false, Error.none; },
        }
    }
    if n.tag == core::Tag.storage {
        let operation, decoded = ops::opFromCode(n.c);
        if decoded != squid_error::Error.none { return neverVal(), false, Error.none; }
        match operation {
            length => {
                if operand_count != 1 { return neverVal(), false, Error.none; }
                let length, error = lengthOf(g, f, g.s.vals[forwarded.start], id);
                if error != Error.none { return neverVal(), false, error; }
                return valOf1(g, wasmty::u32_, length), true, Error.none;
            },
            read => {
                if operand_count != 2 { return neverVal(), false, Error.none; }
                let index, error = scalarLocal(g, f, g.s.vals[forwarded.start + 1], id);
                if error != Error.none { return neverVal(), false, error; }
                let recv = g.s.vals[forwarded.start];
                let proof_id = if provenAtCallSafe(g, f.unit, id, BindingRef { tm.unit, body.binding }, recv.ty, f.env) { id } else { 0 };
                let value, error = readElement(g, f, recv, index, proof_id);
                return value, true, error;
            },
            push => {
                if operand_count != 2 { return neverVal(), false, Error.none; }
                let owner = g.s.vals[forwarded.start];
                if tagOf(g, result) != wasmty::Tag.array && !(tagOf(g, result) == wasmty::Tag.packed &&
                    findCheckedGrow(f, w(g, owner, 0), w(g, owner, 1)) >= 0) { return neverVal(), false, Error.none; }
                let pushed = g.s.vals[forwarded.start + 1];
                let holds, herr = g.contentsHoldMemory(pushed.ty);
                if herr != Error.none { return neverVal(), false, herr; }
                if holds { return neverVal(), false, Error.none; }
                let value, error = emitStoragePushVal(g, f, g.s.vals[forwarded.start], pushed, id, false);
                return value, true, error;
            },
            truncate => {
                if operand_count != 2 { return neverVal(), false, Error.none; }
                let container = g.s.vals[forwarded.start];
                let count, error = scalarLocal(g, f, g.s.vals[forwarded.start + 1], id);
                if error != Error.none { return neverVal(), false, error; }
                let caller .= g.units[f.unit - 1];
                let site = caller.node(id);
                var is_direct = false;
                if site.tag == core::Tag.call && caller.call(id).arguments.len >= 1 {
                    is_direct = localRef(caller, caller.call(id).arguments[0]) != 0;
                } else if site.tag == core::Tag.apply && caller.node(site.a).tag == core::Tag.project {
                    is_direct = localRef(caller, caller.node(site.a).a) != 0;
                }
                return emitStorageTruncateVal(g, f, container, count, is_direct), true, Error.none;
            },
            copy => {
                if operand_count != 1 || tagOf(g, result) == wasmty::Tag.never { return neverVal(), false, Error.none; }
                let caller .= g.units[f.unit - 1];
                let site = caller.node(id);
                var source: u32 = 0;
                if site.tag == core::Tag.call && caller.call(id).arguments.len == 1 { source = caller.call(id).arguments[0]; }
                if site.tag == core::Tag.project || (site.tag == core::Tag.associated && site.b == 0) { source = site.a; }
                if source != 0 {
                    let moved, done, error = moveCopied(g, f, source, g.s.vals[forwarded.start], result, id);
                    if done || error != Error.none { return moved, true, error; }
                }
                let value, error = deepCopyValue(g, f, g.s.vals[forwarded.start], result, id, 0);
                return value, true, error;
            },
            view => {
                if operand_count != 3 || tagOf(g, result) == wasmty::Tag.never { return neverVal(), false, Error.none; }
                let start, error = scalarLocal(g, f, g.s.vals[forwarded.start + 1], id);
                if error != Error.none { return neverVal(), false, error; }
                let end, error = scalarLocal(g, f, g.s.vals[forwarded.start + 2], id);
                if error != Error.none { return neverVal(), false, error; }
                let value, error = emitStorageViewVal(g, f, g.s.vals[forwarded.start], start, end, result, id);
                return value, true, error;
            },
            _ => { return neverVal(), false, Error.none; },
        }
    }
    if n.tag == core::Tag.associated {
        let left = g.s.vals[forwarded.start];
        let tag = tagOf(g, left.ty);
        var all_scalar = isScalarTag(tag);
        if all_scalar {
            for at in 1..(forwarded.len as i64) {
                if !isScalarTag(tagOf(g, g.s.vals[forwarded.start + at].ty)) { all_scalar = false; break; }
            }
        }
        if n.op != core::Op.none && all_scalar {
            let is_shift = n.op == core::Op.shift_left || n.op == core::Op.shift_right;
            let lcar = g.types.carrier(left.ty);
            for at in 1..(forwarded.len as i64) {
                let value = g.s.vals[forwarded.start + at];
                let vcar = g.types.carrier(value.ty);
                let ok_mixed = is_shift && forwarded.len == 2 && isIntegerTag(tag) && vcar == wasmty::u32_;
                if value.ty != left.ty && !ok_mixed {
                    g.failOpenCode(m, id, squid_check_diagnostic_code::Code.type_mismatch);
                    g.put(opName(n.op));
                    g.put(" applied to a ");
                    g.put(wasmty::tagName(tag));
                    g.put(" and a ");
                    g.put(wasmty::tagName(tagOf(g, value.ty)));
                    return neverVal(), false, g.failClose();
                }
            }
            let machine, error = scalarMember(g, f, tm, left.ty, n.c, n.op, id);
            if error != Error.none { return neverVal(), false, error; }
            for at in 0..(forwarded.len as i64) {
                let v = g.s.vals[forwarded.start + at];
                push(g, v);
                if at == 1 && is_shift && (lcar == wasmty::u64_ || lcar == wasmty::i64_) && g.types.carrier(v.ty) == wasmty::u32_ {
                    op(g, OP_i64_extend_i32_u);
                }
            }
            let skip_nan = elide_nan || (f.defer_f32_nan && isCanonicalF32Op(machine));
            let emitted = scalarOp(g, f, machine, left.ty, id, !skip_nan, result, elide_narrow);
            if emitted != Error.none { return neverVal(), false, emitted; }
            var popped_ty = result;
            if tagOf(g, result) == wasmty::Tag.never { popped_ty = scalarResult(machine, g.types.carrier(left.ty)); }
            let value, error = pop(g, f, popped_ty, id);
            return value, true, error;
        }
        var target = BindingRef { 0, 0 };
        var has_target = false;
        if isScalarTag(tag) && forwarded.len == 2 && n.op != core::Op.none {
            let right = g.s.vals[forwarded.start + 1];
            let r_identity, has_r_identity = g.receiverIdentity(right.ty);
            if has_r_identity {
                target, has_target = g.findReverseDispatchTarget(tm, r_identity, n.op);
            }
        }
        if !has_target {
            let identity, has_identity = g.receiverIdentity(left.ty);
            if has_identity {
                target, has_target = g.dispatchTarget(tm, identity, n.c, types::Operator.none);
            }
        }
        if !has_target && forwarded.len == 2 && n.op != core::Op.none {
            let right = g.s.vals[forwarded.start + 1];
            let r_identity, has_r_identity = g.receiverIdentity(right.ty);
            if has_r_identity {
                target, has_target = g.findReverseDispatchTarget(tm, r_identity, n.op);
            }
        }
        if !has_target { return neverVal(), false, Error.none; }
        let full, error = curried(g, forwarded, result);
        if error != Error.none { return neverVal(), false, error; }
        let value, error = callTarget(g, f, target, forwarded, full, result, id, elide_nan);
        return value, true, error;
    }
    // Lower the inner call's type under the wrapper's own instance types.
    var env = Env {};
    g.types.match_(tm, tm.binding(body.binding).ty, callee, env);
    if body.scheme.variables.len != 0 && hasUnboundSchemeVar(g, tm, body, env) {
        return neverVal(), false, Error.none;
    }
    let inner = tm.call(root);
    let target = g.resolve(tm, inner.target);
    if requiresEvidence(g, target) { return neverVal(), false, Error.none; }
    let inner_type, error = g.types.lower(tm, inner.callee_type, env);
    if error != Error.none { return neverVal(), false, Error.none; }
    let value, error = callTarget(g, f, target, forwarded, inner_type, result, id, elide_nan);
    return value, true, error;
}
// The curried function type taking `arguments` and returning `result`.
fn curried(g: Generator&, arguments: Vals, result: Ty) -> Ty, Error {
    var ty = result;
    var at = arguments.len as i64;
    while at != 0 {
        at -= 1;
        let wrapped, error = g.types.function(g.s.vals[arguments.start + at].ty, ty);
        if error != Error.none { return 0, error; }
        ty = wrapped;
    }
    return ty, Error.none;
}

// The method that operator or member `n` calls on operands of these types, and
// whether one of them has a type that can have methods.
fn operatorTarget(g: Generator&, m: const Module&, n: core::Node, left: Ty, right: Ty, has_right: bool) -> BindingRef, bool, bool {
    var target = BindingRef { 0, 0 };
    var has_target = false;
    var has_identity = false;
    if isScalarTag(tagOf(g, left)) && has_right && n.op != core::Op.none {
        let r_identity, has_r_identity = g.receiverIdentity(right);
        if has_r_identity {
            has_identity = true;
            target, has_target = g.findReverseDispatchTarget(m, r_identity, n.op);
        }
    }
    if !has_target {
        let identity, has_l_identity = g.receiverIdentity(left);
        if has_l_identity {
            has_identity = true;
            target, has_target = g.dispatchTarget(m, identity, n.c, types::Operator.none);
        }
    }
    if !has_target && has_right && n.op != core::Op.none {
        let r_identity, has_r_identity = g.receiverIdentity(right);
        if has_r_identity {
            has_identity = true;
            target, has_target = g.findReverseDispatchTarget(m, r_identity, n.op);
        }
    }
    return target, has_target, has_identity;
}
// Operator or member dispatch on the left operand's concrete type.
recursive fn associated(g: Generator&, f: Fn&, id: u32, elide_nan: bool = false, elide_narrow: bool = false) -> Val, Error {
    let flat_sum_here = f.pending_flat_sum_node == id;
    f.pending_flat_sum_node = 0;
    let dest_here = f.pending_dest_node == id;
    f.pending_dest_node = 0;
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    if n.b == 0 && n.c != 0 && m.node(n.a).tag == core::Tag.reference {
        let sp = m.fieldSpelling(n.c);
        if sp.present && sp.value == "length" {
            let da_idx = findDirectArray(f, localRef(m, n.a));
            if da_idx >= 0 {
                return valOf1(g, wasmty::u32_, f.direct_arrays[da_idx].len_local), Error.none;
            }
        }
    }
    let transparent_unary = elide_nan && (n.op == core::Op.neg || n.op == core::Op.abs) && isFloatCoreExpr(g, f, m, n.a);
    let elide_children = (n.op != core::Op.none && isCanonicalF32Consumer(n.op) && isFloatCoreExpr(g, f, m, n.a)) || transparent_unary;
    var assoc_arg_mask: u32 = 0;
    if !elide_children && g.s.float_bits_observable {
        let op_t, has_op_t = nanAssocOpTargetEnv(g, m, id, f.env);
        if has_op_t {
            let arity: i64 = if n.b != 0 { 2 } else { 1 };
            var fmask: u32 = 0;
            if isFloatCoreExpr(g, f, m, n.a) { fmask |= 1; }
            if n.b != 0 && isFloatCoreExpr(g, f, m, n.b) { fmask |= 2; }
            let always_m, ret_safe_m = calleeNanParamSummary(g, op_t, arity, fmask, 0);
            assoc_arg_mask = if elide_nan || f.defer_f32_nan { always_m | ret_safe_m } else { always_m };
        }
    }
    if elide_children || (assoc_arg_mask & 1) != 0 { f.elide_f32_nan_node = n.a; }
    let left, error = expr(g, f, n.a);
    f.elide_f32_nan_node = 0;
    if error != Error.none { return left, error; }
    var has_right = false;
    var right = neverVal();
    if n.b != 0 {
        if elide_children || (assoc_arg_mask & 2) != 0 { f.elide_f32_nan_node = n.b; }
        let value, error = expr(g, f, n.b);
        f.elide_f32_nan_node = 0;
        if error != Error.none { return value, error; }
        has_right = true;
        right = value;
    }
    let result, result_error = g.types.lower(m, m.typeOf(id), f.env);
    let has_result = result_error == Error.none;
    let tag = tagOf(g, left.ty);
    if n.op != core::Op.none && isScalarTag(tag) && (!has_right || isScalarTag(tagOf(g, right.ty))) {
        let machine, error = scalarMember(g, f, m, left.ty, n.c, n.op, id);
        if error != Error.none { return neverVal(), error; }
        var popped_ty = scalarResult(machine, g.types.carrier(left.ty));
        if has_result { popped_ty = result; }
        let lcar = g.types.carrier(left.ty);
        let rcar = if has_right { g.types.carrier(right.ty) } else { wasmty::never };
        let pcar = g.types.carrier(popped_ty);
        if has_right && lcar == wasmty::u32_ && rcar == wasmty::u32_ &&
            emitU32StrengthReduction(g, f, machine, n.a, left, n.b, right) {
            return pop(g, f, popped_ty, id);
        }
        if has_right && lcar == wasmty::u64_ && rcar == wasmty::u64_ &&
            emitU64StrengthReduction(g, f, machine, n.a, left, n.b, right) {
            return pop(g, f, popped_ty, id);
        }
        if has_right && lcar == wasmty::i32_ && exprIsNonNegSigned(g, f, m, n.a, left) {
            if machine == core::Op.div || machine == core::Op.rem {
                let rc, rk = u32OperandConstant(g, f, n.b, right, true);
                if rk && (rc.value as! i32) > 0 && emitU32StrengthReduction(g, f, machine, n.a, left, n.b, right) {
                    return pop(g, f, popped_ty, id);
                }
                if exprIsNonNegSigned(g, f, m, n.b, right) || (rk && (rc.value as! i32) > 0) {
                    pushScalarOperand(g, f, n.a, left);
                    pushScalarOperand(g, f, n.b, right);
                    op(g, if machine == core::Op.div { OP_i32_div_u } else { OP_i32_rem_u });
                    return pop(g, f, popped_ty, id);
                }
            } else if machine == core::Op.shift_right {
                pushScalarOperand(g, f, n.a, left);
                pushScalarOperand(g, f, n.b, right);
                op(g, OP_i32_shr_u);
                return pop(g, f, popped_ty, id);
            }
        }
        if has_right && lcar == wasmty::i64_ && exprIsNonNegSigned(g, f, m, n.a, left) {
            if machine == core::Op.div || machine == core::Op.rem {
                let rc, rk = u64OperandConstant(g, f, n.b, right, true);
                if rk && (rc.value as! i64) > 0 && emitU64StrengthReduction(g, f, machine, n.a, left, n.b, right) {
                    return pop(g, f, popped_ty, id);
                }
                if exprIsNonNegSigned(g, f, m, n.b, right) || (rk && (rc.value as! i64) > 0) {
                    pushScalarOperand(g, f, n.a, left);
                    pushScalarOperand(g, f, n.b, right);
                    op(g, if machine == core::Op.div { OP_i64_div_u } else { OP_i64_rem_u });
                    return pop(g, f, popped_ty, id);
                }
            } else if machine == core::Op.shift_right {
                pushScalarOperand(g, f, n.a, left);
                pushScalarOperand(g, f, n.b, right);
                if rcar == wasmty::u32_ { op(g, OP_i64_extend_i32_u); }
                op(g, OP_i64_shr_u);
                return pop(g, f, popped_ty, id);
            }
        }
        pushScalarOperand(g, f, n.a, left);
        if has_right {
            pushScalarOperand(g, f, n.b, right);
            if (machine == core::Op.shift_left || machine == core::Op.shift_right) &&
                (lcar == wasmty::u64_ || lcar == wasmty::i64_) &&
                rcar == wasmty::u32_ {
                op(g, OP_i64_extend_i32_u);
            }
        }
        var skip_nan = elide_nan || (f.defer_f32_nan && isCanonicalF32Op(machine));
        if !skip_nan && g.s.float_bits_observable && tag == wasmty::Tag.f32_ && isCanonicalF32Op(machine) {
            skip_nan = isBoundedFiniteF32(rangeF32(g, f, m, id));
        }
        let emitted = scalarOp(g, f, machine, left.ty, id, !skip_nan, result, elide_narrow);
        if emitted != Error.none { return neverVal(), emitted; }
        let popped, perr = pop(g, f, popped_ty, id);
        if perr == Error.none && machine == core::Op.numeric_convert &&
            lcar == wasmty::u32_ && pcar == wasmty::u64_ {
            let cf, known = constU32(f, w(g, left, 0), true);
            if known { recordConstU64(f, w(g, popped, 0), cf.value as u64, cf.unit, cf.node, cf.folded); }
            else {
                if isAnyConstU32(f, w(g, left, 0)) { recordConstU64(f, w(g, popped, 0), 0, 0xffffffff, 0); }
                recordExtU32U64(f, w(g, popped, 0), w(g, left, 0));
            }
        }
        return popped, perr;
    }
    let target, has_target, has_identity = operatorTarget(g, m, n, left.ty, right.ty, has_right);
    if !has_identity {
        g.failOpen(m, id);
        g.put("associated member on a ");
        g.put(wasmty::tagName(tag));
        return neverVal(), g.failClose();
    }
    if !has_target { return neverVal(), g.failCode(m, id, squid_check_diagnostic_code::Code.missing_associated, "no associated member for this receiver"); }
    var owned = g.saveVals([left]);
    if has_right { owned = g.saveVals([left, right]); }
    var callee: Ty = 0;
    if has_result {
        let full, error = curried(g, owned, result);
        if error != Error.none { return neverVal(), error; }
        callee = full;
    } else {
        let derived, error = calleeOf(g, f, target, owned, id);
        if error != Error.none { return neverVal(), error; }
        callee = derived;
    }
    let rest, error = restType(g, f, callee, owned.len, id);
    if error != Error.none { return neverVal(), error; }
    if m.freshResult(n.borrow) && targetLends(g, target, [left.ty, if has_right { right.ty } else { wasmty::never }], rest) { return neverVal(), g.failCode(m, id, squid_check_diagnostic_code::Code.own_argument, ""); }
    if g.hasUnit(target.unit) && holdsArray(g, rest) && isTraitMember(g, target) {
        let lent = lentMember(g, f, target, callee, 0);
        if lent != Error.none { return neverVal(), lent; }
    }
    if flat_sum_here { f.pending_flat_sum_node = id; }
    if dest_here { f.pending_dest_node = id; }
    let res_v, res_err = callTarget(g, f, target, owned, callee, rest, id, elide_nan);
    f.pending_flat_sum_node = 0;
    f.pending_dest_node = 0;
    return res_v, res_err;
}
