// Lambda set specialization in the direct backend (docs/compiler/LAMBDA_SETS.md).
//
// Two mechanisms consume the whole-program sets from `direct/lambda_sets.goose`:
// 1. Singleton sets (including multi-sets that narrow to 1 member at the call
//    site's concrete monomorphized type): record a lazy `KnownClosure` (zero
//    Wasm emitted until a call site actually consumes it). Calls become direct
//    `callTarget` / `tryInlineKnownLambda` / canonical direct calls, and
//    `CallSpec` specializes callees per lambda (including functions stored in
//    unboxed records/tuples such as `Codec` values).
// 2. Small sets (`2 <= |S| <= DISPATCH_LIMIT` after type-compatibility filtering):
//    defunctionalized `if / else if / else` dispatch comparing the closure's
//    table slot (`fn_local`) against each member's deterministic adapter or
//    canonical lambda slot, turning dynamic `call_indirect` into direct calls
//    and inline arms.
namespace squid_direct_function;
namespace core = squid_check_core;
namespace emit = squid_direct_emit;
namespace wasmty = squid_direct_types;
import direct.lambda_sets;

let RES_INELIGIBLE: u8 = 0;
let RES_OK: u8 = 1;
let RES_TYPE_MISMATCH: u8 = 2;

// Structural equality up to `Tag.domain` refinements (conservative past depth 16).
// Returns `false` only when two concrete types are provably incompatible at runtime.
recursive fn sameTyUpToDomains(g: const Generator&, a: Ty, b: Ty, depth: i64) -> bool {
    if a == b { return true; }
    let ca = g.types.carrier(a);
    let cb = g.types.carrier(b);
    if ca == cb { return true; }
    if depth > 16 { return true; }
    let na = g.types.node(ca);
    let nb = g.types.node(cb);
    if na.tag != nb.tag { return false; }
    match na.tag {
        function => {
            return sameTyUpToDomains(g, na.a, nb.a, depth + 1) &&
                sameTyUpToDomains(g, na.b, nb.b, depth + 1);
        },
        array, packed, seq, ref, view, link, cell => {
            return sameTyUpToDomains(g, na.a, nb.a, depth + 1);
        },
        tuple => {
            let ia = g.types.tupleItems(ca);
            let ib = g.types.tupleItems(cb);
            if ia.len != ib.len { return false; }
            for i in 0..ia.len {
                if !sameTyUpToDomains(g, ia[i], ib[i], depth + 1) { return false; }
            }
            return true;
        },
        record => {
            if na.b != nb.b { return false; }
            for i in 0..(na.b as i64) {
                let fa = g.types.recordField(ca, i);
                let fb = g.types.recordField(cb, i);
                if fa.name != fb.name || !sameTyUpToDomains(g, fa.ty, fb.ty, depth + 1) { return false; }
            }
            return true;
        },
        nominal => {
            let ida = g.types.nominalIdentity(ca);
            let idb = g.types.nominalIdentity(cb);
            if ida.unit != idb.unit || ida.decl != idb.decl { return false; }
            let aa = g.types.nominalArguments(ca);
            let ab = g.types.nominalArguments(cb);
            if aa.len != ab.len { return false; }
            for i in 0..aa.len {
                if !sameTyUpToDomains(g, aa[i], ab[i], depth + 1) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}

// Dispatching a stored closure requires a self-contained layout. A factory
// inlined at its creation site keeps the original locals and their memory
// bank tags, including views inside products and nominal payloads.
recursive fn lambdaPlainCapture(g: Generator&, ty: Ty, depth: i64, at_creation: bool = false) -> bool {
    if depth > 16 || !g.types.concrete(ty, 0) { return false; }
    let n = g.types.node(ty);
    match n.tag {
        unit, boolean, u32_, f32_, u8_, i32_, u64_, i64_, f64_, i8_, u16_, i16_, domain, function => { return true; },
        view => { return at_creation; },
        array, packed, seq, ref, link => { return lambdaPlainCapture(g, n.a, depth + 1); },
        tuple => {
            for item in g.types.tupleItems(ty) {
                if !lambdaPlainCapture(g, item, depth + 1, at_creation) { return false; }
            }
            return true;
        },
        record => {
            for at in 0..(n.b as i64) {
                if !lambdaPlainCapture(g, g.types.recordField(ty, at).ty, depth + 1, at_creation) { return false; }
            }
            return true;
        },
        nominal => {
            let is_rec, rerr = g.types.isRecursive(ty);
            if rerr != Error.none || is_rec { return false; }
            let cases, cerr = g.types.variants(ty);
            if cerr != Error.none { return false; }
            for payload in g.types.variantPayloads(cases) {
                if !lambdaPlainCapture(g, payload, depth + 1, at_creation) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}

// Loads captures of types `tys[0..count]` from `env_local` into `kc.caps`.
// Only called at the actual consumption site after all eligibility checks pass.
fn lambdaLoadCaptures(g: Generator&, f: Fn&, env_local: u32, tys: const Ty[4]&, count: i64, kc: KnownClosure&) -> bool {
    for ci in 0..count {
        let _, lerr = g.types.layout(tys[ci]);
        if lerr != Error.none { return false; }
    }
    var off: u32 = 0;
    for ci in 0..count {
        let cap_val, cerr = fresh(g, f, tys[ci], 0);
        if cerr != Error.none { return false; }
        for wi in 0..(cap_val.len as i64) {
            let word = g.s.words[cap_val.start + wi];
            opIndex(g, OP_local_get, env_local);
            op(g, loadOp(g, f, word));
            uleb(g, 2);
            uleb(g, off);
            opIndex(g, OP_local_set, word);
            off += squid_direct_writer::wordBytes(localType(g, f, word));
        }
        kc.caps[ci] = cap_val;
    }
    kc.caps_from_env = false;
    return true;
}

// Resolves a `KIND_NAMED` lambda at concrete closure type `ty`.
// Always checks the declared type (for both `k == 0` and `k > 0`) so lambdas
// from other monomorphizations of a polymorphic function are filtered out.
fn resolveNamedLambda(g: Generator&, lambda: u32, ty: Ty, full_out: Ty&, cap_tys: Ty[4]&, cap_count_out: u8&) -> u8 {
    let target = BindingRef { squid_direct_lambda_sets::lambdaUnit(g, lambda), squid_direct_lambda_sets::lambdaId(g, lambda) };
    let k = squid_direct_lambda_sets::lambdaArity(g, lambda) as i64;
    return resolveNamedTarget(g, target, k, ty, full_out, cap_tys, cap_count_out);
}

fn resolveNamedTarget(g: Generator&, target: BindingRef, k: i64, ty: Ty, full_out: Ty&, cap_tys: Ty[4]&, cap_count_out: u8&) -> u8 {
    if !g.hasUnit(target.unit) || !g.types.concrete(ty, 0) { return RES_INELIGIBLE; }
    let tm .= g.units[target.unit - 1];
    if target.binding == 0 || target.binding >= (tm.bindings.len as u32) { return RES_INELIGIBLE; }
    let declared = tm.binding(target.binding).ty;
    var rest, serr = tm.types.withoutForall(declared);
    if serr != squid_error::Error.none { return RES_INELIGIBLE; }
    for step in 0..k {
        let node = tm.types.node(rest);
        if node.tag != squid_check_types::Tag.function { return RES_INELIGIBLE; }
        rest = node.b;
    }
    var env = Env {};
    g.types.match_(tm, rest, ty, env);
    let rest_low, rerr = g.types.lower(tm, rest, env);
    if rerr == Error.none {
        if g.types.concrete(rest_low, 0) && !sameTyUpToDomains(g, rest_low, ty, 0) {
            return RES_TYPE_MISMATCH;
        }
    } else {
        g.dropFailure();
    }
    if k > 4 || requiresEvidence(g, target) { return RES_INELIGIBLE; }
    let body .= tm.body(target.binding);
    if !body || !body.is_function || (tm.bodyParameters(body).len as i64) <= k { return RES_INELIGIBLE; }
    let lowered, lerr = g.types.lower(tm, declared, env);
    if lerr != Error.none { g.dropFailure(); return RES_INELIGIBLE; }
    if !g.types.concrete(lowered, 0) { return RES_INELIGIBLE; }
    var cursor = lowered;
    for step in 0..k {
        let arrow = g.types.node(cursor);
        if arrow.tag != wasmty::Tag.function { return RES_INELIGIBLE; }
        if !lambdaPlainCapture(g, arrow.a, 0) { return RES_INELIGIBLE; }
        let _, lay_err = g.types.layout(arrow.a);
        if lay_err != Error.none { return RES_INELIGIBLE; }
        cap_tys[step] = arrow.a;
        cursor = arrow.b;
    }
    if cursor != ty {
        if !sameTyUpToDomains(g, cursor, ty, 0) { return RES_TYPE_MISMATCH; }
        return RES_INELIGIBLE;
    }
    full_out = lowered;
    cap_count_out = k as u8;
    return RES_OK;
}

// Resolves a `KIND_CLOSURE` lambda at concrete closure type `ty`.
fn resolveClosureLambda(g: Generator&, lambda: u32, ty: Ty, env_out: Env&, cap_tys: Ty[4]&, cap_bindings: u32[4]&, cap_count_out: u8&) -> u8 {
    let unit = squid_direct_lambda_sets::lambdaUnit(g, lambda);
    let node = squid_direct_lambda_sets::lambdaId(g, lambda);
    if !g.hasUnit(unit) || !g.types.concrete(ty, 0) { return RES_INELIGIBLE; }
    let cm .= g.units[unit - 1];
    var env = Env {};
    g.types.match_(cm, cm.typeOf(node), ty, env);
    let lowered, lerr = g.types.lower(cm, cm.typeOf(node), env);
    if lerr != Error.none { g.dropFailure(); return RES_INELIGIBLE; }
    if g.types.concrete(lowered, 0) && !sameTyUpToDomains(g, lowered, ty, 0) {
        return RES_TYPE_MISMATCH;
    }
    if lowered != ty { return RES_INELIGIBLE; }
    if (squid_direct_lambda_sets::lambdaFlags(g, lambda) & squid_direct_lambda_sets::LAMBDA_UNSAFE) != 0 { return RES_INELIGIBLE; }
    let owner = squid_direct_lambda_sets::lambdaOwner(g, lambda);
    if !g.hasUnit(owner.unit) || owner.binding == 0 || requiresEvidence(g, owner) { return RES_INELIGIBLE; }
    let om .= g.units[owner.unit - 1];
    let owner_body .= om.body(owner.binding);
    if !owner_body || owner_body.scheme.variables.len != 0 { return RES_INELIGIBLE; }
    let captures = cm.closureCaptures(node);
    if captures.len > 4 { return RES_INELIGIBLE; }
    for binding, at in captures {
        let cty, cerr = g.types.lower(cm, cm.binding(binding).ty, env);
        if cerr != Error.none { g.dropFailure(); return RES_INELIGIBLE; }
        if !lambdaPlainCapture(g, cty, 0) { return RES_INELIGIBLE; }
        let _, lay_err = g.types.layout(cty);
        if lay_err != Error.none { return RES_INELIGIBLE; }
        cap_tys[at] = cty;
        cap_bindings[at] = binding;
    }
    env_out = env;
    cap_count_out = captures.len as u8;
    return RES_OK;
}

// Resolves a `KIND_PRIMITIVE` lambda at concrete closure type `ty`.
fn resolvePrimitiveLambda(g: Generator&, lambda: u32, ty: Ty, full_out: Ty&, cap_tys: Ty[4]&, cap_count_out: u8&) -> u8 {
    let unit = squid_direct_lambda_sets::lambdaUnit(g, lambda);
    let pid = squid_direct_lambda_sets::lambdaId(g, lambda);
    let k = squid_direct_lambda_sets::lambdaArity(g, lambda) as i64;
    if k != 0 || !g.hasUnit(unit) || !g.types.concrete(ty, 0) { return RES_INELIGIBLE; }
    let tm .= g.units[unit - 1];
    var declared: TId = 0;
    var prim = core::Primitive { kind: core::PrimitiveKind.scalar, arity: 0 };
    var has_prim = false;
    if (pid & primitive_node_bit) != 0 {
        let pnode = pid & 0x7fffffff;
        declared = tm.typeOf(pnode);
        prim = tm.primitive(pnode);
        has_prim = true;
    } else if pid < (tm.bindings.len as u32) {
        declared = tm.binding(pid).ty;
        let alias, ok = primitiveAlias(tm, pid);
        if ok { prim = tm.primitive(alias); has_prim = true; }
    }
    if declared != 0 {
        var env = Env {};
        g.types.match_(tm, declared, ty, env);
        let lowered, lerr = g.types.lower(tm, declared, env);
        if lerr != Error.none { g.dropFailure(); return RES_INELIGIBLE; }
        if g.types.concrete(lowered, 0) && !sameTyUpToDomains(g, lowered, ty, 0) {
            return RES_TYPE_MISMATCH;
        }
        if lowered != ty { return RES_INELIGIBLE; }
    }
    if !has_prim || prim.kind != core::PrimitiveKind.scalar || prim.arity == 0 { return RES_INELIGIBLE; }
    full_out = ty;
    cap_count_out = 0;
    return RES_OK;
}

// Resolves a `KIND_CONSTRUCTOR` lambda at concrete closure type `ty`.
fn resolveConstructorLambda(g: Generator&, lambda: u32, ty: Ty) -> u8 {
    let unit = squid_direct_lambda_sets::lambdaUnit(g, lambda);
    let cid = squid_direct_lambda_sets::lambdaId(g, lambda);
    if !g.hasUnit(unit) || !g.types.concrete(ty, 0) { return RES_INELIGIBLE; }
    let cm .= g.units[unit - 1];
    if cid >= (cm.constructors.len as u32) { return RES_INELIGIBLE; }
    let declared = cm.constructors[cid].scheme.root;
    var env = Env {};
    g.types.match_(cm, declared, ty, env);
    let lowered, lerr = g.types.lower(cm, declared, env);
    if lerr != Error.none { g.dropFailure(); return RES_INELIGIBLE; }
    if g.types.concrete(lowered, 0) && !sameTyUpToDomains(g, lowered, ty, 0) {
        return RES_TYPE_MISMATCH;
    }
    if lowered != ty { return RES_INELIGIBLE; }
    return RES_OK;
}

// Checks at a closure creation site (`closureNode`) whether this closure's
// concrete type and captures match the canonical closed form (`parent = 0xffffffff`).
fn canonicalClosureCapturesMatch(g: Generator&, f: const Fn&, m: const Module&, id: u32, ty: Ty, capture_ids: const u32[:], captures: Vals) -> bool {
    let cty, cerr = g.types.lower(m, m.typeOf(id), Env {});
    if cerr != Error.none { g.dropFailure(); return false; }
    if cty != ty { return false; }
    if capture_ids.len != (captures.len as i64) || capture_ids.len > 4 { return false; }
    for binding, at in capture_ids {
        let _, bound_here = bindGet(g, f, binding);
        if !bound_here { return false; }
        let actual = g.s.vals[captures.start + at].ty;
        if tagOf(g, actual) == wasmty::Tag.cell { return false; }
        let expected, berr = g.types.lower(m, m.binding(binding).ty, Env {});
        if berr != Error.none { g.dropFailure(); return false; }
        if expected != actual { return false; }
    }
    return true;
}

// Checks at `materializeKnownClosure` whether a deferred closure matches the
// canonical closed form (`parent = 0xffffffff`).
fn canonicalKnownClosureMatches(g: Generator&, kc: KnownClosure) -> bool {
    if !g.hasUnit(kc.unit) { return false; }
    let m .= g.units[kc.unit - 1];
    let cty, cerr = g.types.lower(m, m.typeOf(kc.id), Env {});
    if cerr != Error.none { g.dropFailure(); return false; }
    if cty != kc.closure_ty { return false; }
    let capture_ids = m.closureCaptures(kc.id);
    if capture_ids.len != (kc.cap_count as i64) || capture_ids.len > 4 { return false; }
    for binding, at in capture_ids {
        let actual = kc.caps[at].ty;
        if tagOf(g, actual) == wasmty::Tag.cell { return false; }
        let expected, berr = g.types.lower(m, m.binding(binding).ty, Env {});
        if berr != Error.none { g.dropFailure(); return false; }
        if expected != actual { return false; }
    }
    return true;
}

// Looks up or creates the canonical `InstanceKind.lambda` (`parent = 0xffffffff`)
// instance for a canonical closure literal.
fn getOrCreateCanonicalLambda(g: Generator&, f: Fn&, unit: u32, node: u32, ty: Ty, cap_tys: const Ty[4]&, cap_count: i64, id: u32) -> u32, bool, Error {
    let key = InstanceKey { emit::InstanceKind.lambda, unit, node, ty, 0xffffffff, 0 };
    let capture_types = Tys { g.s.tys.len as u32, cap_count as u32 };
    for ci in 0..cap_count { g.s.tys.push(cap_tys[ci]); }
    let existing, present = g.findWithCaptures(key, capture_types);
    if present { return existing, true, Error.none; }
    if g.s.parallel_readonly {
        g.s.parallel_aborted = true;
        return 0, false, Error.unsupported;
    }
    let cm .= g.units[unit - 1];
    let arrow = g.types.node(ty);
    if arrow.tag != wasmty::Tag.function { return 0, false, Error.none; }
    let parameters = g.saveTys([arrow.a]);
    let made, err = g.addInstanceWith(key, Env {}, parameters, arrow.b, true, capture_types, cm, id);
    if err != Error.none { return 0, false, err; }
    return made, true, Error.none;
}

// Attaches a lazy `KnownClosure` (zero Wasm emitted!) for a singleton `lambda`
// at `(fn_local, env_local)` of concrete function type `ty`.
fn recordSingletonLambda(g: Generator&, f: Fn&, lambda: u32, fn_local: u32, env_local: u32, ty: Ty, id: u32) {
    if f.known_closures_len >= f.known_closures.len || (g.s.replaying && !g.s.reuse_analysis) { return; }
    if tagOf(g, ty) != wasmty::Tag.function { return; }
    if findKnownClosure(f, fn_local, env_local) >= 0 { return; }
    let kind = squid_direct_lambda_sets::lambdaKind(g, lambda);
    if kind == squid_direct_lambda_sets::KIND_NAMED {
        var full: Ty = 0;
        var cap_tys: Ty[4] = [0; 4];
        var cap_count: u8 = 0;
        if resolveNamedLambda(g, lambda, ty, full, cap_tys, cap_count) != RES_OK { return; }
        var kc = KnownClosure {
            fn_local: fn_local,
            env_local: env_local,
            kind: 1,
            unit: squid_direct_lambda_sets::lambdaUnit(g, lambda),
            id: squid_direct_lambda_sets::lambdaId(g, lambda),
            full_ty: full,
            cap_count: cap_count,
            depth: f.depth,
            deferred: false,
            materialized: true,
            site_id: id,
            site_unit: f.unit,
            closure_ty: ty,
            caps_from_env: cap_count > 0,
            cap_tys: cap_tys,
        };
        recordKnownClosure(f, kc);
    } else if kind == squid_direct_lambda_sets::KIND_CLOSURE {
        var env = Env {};
        var cap_tys: Ty[4] = [0; 4];
        var cap_bindings: u32[4] = [0; 4];
        var cap_count: u8 = 0;
        if resolveClosureLambda(g, lambda, ty, env, cap_tys, cap_bindings, cap_count) != RES_OK { return; }
        var kc = KnownClosure {
            fn_local: fn_local,
            env_local: env_local,
            kind: 2,
            unit: squid_direct_lambda_sets::lambdaUnit(g, lambda),
            id: squid_direct_lambda_sets::lambdaId(g, lambda),
            full_ty: ty,
            cap_count: cap_count,
            cap_bindings: cap_bindings,
            lambda_env: env,
            depth: f.depth,
            deferred: false,
            materialized: true,
            site_id: id,
            site_unit: f.unit,
            closure_ty: ty,
            caps_from_env: cap_count > 0,
            cap_tys: cap_tys,
        };
        recordKnownClosure(f, kc);
    } else if kind == squid_direct_lambda_sets::KIND_PRIMITIVE {
        var full: Ty = 0;
        var cap_tys: Ty[4] = [0; 4];
        var cap_count: u8 = 0;
        if resolvePrimitiveLambda(g, lambda, ty, full, cap_tys, cap_count) != RES_OK { return; }
        var kc = KnownClosure {
            fn_local: fn_local,
            env_local: env_local,
            kind: 3,
            unit: squid_direct_lambda_sets::lambdaUnit(g, lambda),
            id: squid_direct_lambda_sets::lambdaId(g, lambda),
            full_ty: full,
            cap_count: 0,
            depth: f.depth,
            deferred: false,
            materialized: true,
            site_id: id,
            site_unit: f.unit,
            closure_ty: ty,
            caps_from_env: false,
        };
        recordKnownClosure(f, kc);
    }
}

// Checks whether a lambda set narrows to a single type-compatible member at `ty`.
fn recordFilteredSingleton(g: Generator&, f: Fn&, set_off: u32, set_len: u32, fn_local: u32, env_local: u32, ty: Ty, id: u32) {
    if set_len == 0 || f.known_closures_len >= f.known_closures.len || (g.s.replaying && !g.s.reuse_analysis) { return; }
    if set_len == 1 {
        recordSingletonLambda(g, f, squid_direct_lambda_sets::setMember(g, set_off, 0), fn_local, env_local, ty, id);
        return;
    }
    if findKnownClosure(f, fn_local, env_local) >= 0 { return; }
    var sole: u32 = 0;
    var ok_count: u32 = 0;
    for si in 0..set_len {
        let lam = squid_direct_lambda_sets::setMember(g, set_off, si);
        let kind = squid_direct_lambda_sets::lambdaKind(g, lam);
        var status = RES_INELIGIBLE;
        if kind == squid_direct_lambda_sets::KIND_NAMED {
            var full: Ty = 0; var ctys: Ty[4] = [0; 4]; var cc: u8 = 0;
            status = resolveNamedLambda(g, lam, ty, full, ctys, cc);
        } else if kind == squid_direct_lambda_sets::KIND_CLOSURE {
            var env = Env {}; var ctys: Ty[4] = [0; 4]; var cbs: u32[4] = [0; 4]; var cc: u8 = 0;
            status = resolveClosureLambda(g, lam, ty, env, ctys, cbs, cc);
        } else if kind == squid_direct_lambda_sets::KIND_PRIMITIVE {
            var full: Ty = 0; var ctys: Ty[4] = [0; 4]; var cc: u8 = 0;
            status = resolvePrimitiveLambda(g, lam, ty, full, ctys, cc);
        } else if kind == squid_direct_lambda_sets::KIND_CONSTRUCTOR {
            status = resolveConstructorLambda(g, lam, ty);
        }
        if status == RES_TYPE_MISMATCH { continue; }
        if status != RES_OK { return; }
        ok_count += 1;
        if ok_count > 1 { return; }
        sole = lam;
    }
    if ok_count == 1 {
        recordSingletonLambda(g, f, sole, fn_local, env_local, ty, id);
    }
}


// A borrowed parameter retains the element target of the actual literal.
// Read the caller's set before joining other calls of the same signature.
// Never transfer a fact to an owned update, a different SSA binding, or a
// synthetic invocation whose arguments need not match the Core call.
fn noteCallbackElement(g: Generator&, f: Fn&, source: u32, item: Val, id: u32) {
    if f.inline_call_node == 0 || f.inlined_body_binding == 0 { return; }
    if !g.s.replaying && !squid_direct_lambda_sets::active(g) { return; }
    let m .= g.units[f.unit - 1];
    let binding = localRef(m, source);
    if binding == 0 { return; }
    let cm .= g.units[f.inline_call_unit - 1];
    if f.inline_call_node >= cm.nodes.len || cm.node(f.inline_call_node).tag != core::Tag.call { return; }
    let call = cm.call(f.inline_call_node);
    let target = g.resolve(cm, call.target);
    if target.unit != f.unit || target.binding != f.inlined_body_binding { return; }
    let body .= m.body(target.binding);
    if !body || !body.is_function { return; }
    let params = m.bodyParameters(body);
    if params.len != call.arguments.len || params.len > 16 { return; }
    for param, at in params {
        if param.binding != binding { continue; }
        if (m.binding(target.binding).capability_parameters.own & ((1 as u32) << (at as u32))) != 0 { return; }
        let arg = call.arguments[at];
        if cm.node(arg).tag != core::Tag.array { return; }
        let children = cm.children(arg);
        if children.len != 1 { return; }
        // Replay has no current whole-program lambda sets. Resolve a
        // capture-free named reference from the new call site alone.
        // Dependency matching still rejects changes to the instance graph.
        if g.s.replaying {
            let child = children[0];
            if cm.node(child).tag != core::Tag.reference ||
                squid_direct_lambda_sets::disabledByEnvironment() { return; }
            let named = g.resolve(cm, cm.reference(child));
            if !g.hasUnit(named.unit) || named.binding == 0 { return; }
            let tm .= g.units[named.unit - 1];
            if named.binding >= (tm.bindings.len as u32) ||
                tm.binding(named.binding).kind != squid_reuse_principal_interface::Kind.global { return; }
            var full: Ty = 0;
            var cap_tys: Ty[4] = [0; 4];
            var count: u8 = 0;
            if resolveNamedTarget(g, named, 0, item.ty, full, cap_tys, count) != RES_OK { return; }
            recordKnownClosure(f, KnownClosure {
                fn_local: w(g, item, 0), env_local: w(g, item, 1),
                kind: 1, unit: named.unit, id: named.binding, full_ty: full,
                depth: f.depth, materialized: true, site_id: id,
                site_unit: f.unit, closure_ty: item.ty,
            });
            return;
        }
        let off, count = squid_direct_lambda_sets::setOf(g, cm.unit, children[0]);
        if count != 1 {
            reportDecision(g, f, id, "callback", "dynamic", "unknown-or-multiple-targets");
            return;
        }
        let before = f.known_closures_len;
        recordFilteredSingleton(g, f, off, count, w(g, item, 0), w(g, item, 1), item.ty, id);
        if before < f.known_closures_len {
            reportDecision(g, f, id, "callback", "known", "borrowed-literal");
        } else {
            reportDecision(g, f, id, "callback", "declined", "ineligible-or-budget");
        }
        return;
    }
}

// Keep a small set with the actual value across aliases and captures.
// The caller can know more than the body of a shared consumer.
fn recordTargets(g: Generator&, f: Fn&, value: Val&, id: u32, offset: u32, count: u32) {
    if count == 0 || value.targets != 0 { return; }
    if count > 1 && count <= squid_direct_lambda_sets::DISPATCH_LIMIT {
        value.targets = offset;
    }
    recordFilteredSingleton(g, f, offset, count, w(g, value, 0), w(g, value, 1), value.ty, id);
}

// Record direct function values and singleton fields of unboxed products.
fn noteLambdaSet(g: Generator&, f: Fn&, id: u32, value: Val&) {
    if g.s.replaying || value.len < 2 { return; }
    if value.len == 2 && tagOf(g, value.ty) == wasmty::Tag.function {
        let off, len = squid_direct_lambda_sets::setOf(g, f.unit, id);
        recordTargets(g, f, value, id, off, len);
        return;
    }
    if f.known_closures_len >= f.known_closures.len { return; }
    if value.len > 16 { return; }
    let f_off, f_count = squid_direct_lambda_sets::nodeFieldsOf(g, f.unit, id);
    if f_count == 0 { return; }
    var cur_ty = value.ty;
    let is_box, berr = g.types.boxed(cur_ty);
    if berr != Error.none || is_box { return; }
    if tagOf(g, cur_ty) == wasmty::Tag.nominal {
        let is_pk, perr = g.types.isPackedBitfield(cur_ty);
        if perr != Error.none || is_pk { return; }
        let cases, cerr = g.types.variants(cur_ty);
        if cerr != Error.none || cases.len != 1 { return; }
        cur_ty = g.types.variantPayloads(cases)[0];
        let pbox, pberr = g.types.boxed(cur_ty);
        if pberr != Error.none || pbox { return; }
    }
    let n = g.types.node(cur_ty);
    if n.tag == wasmty::Tag.record {
        var word_off: i64 = 0;
        for fi in 0..(n.b as i64) {
            let field = g.types.recordField(cur_ty, fi);
            let lay, lerr = g.types.layout(field.ty);
            if lerr != Error.none { return; }
            if tagOf(g, field.ty) == wasmty::Tag.function && lay.len == 2 && word_off + 1 < (value.len as i64) {
                let want_sel = squid_direct_lambda_sets::SEL_FIELD | field.name;
                for ei in 0..f_count {
                    if squid_direct_lambda_sets::fieldEntrySel(g, f_off, ei) == want_sel &&
                        squid_direct_lambda_sets::fieldEntrySetLen(g, f_off, ei) == 1 {
                        let lam = squid_direct_lambda_sets::setMember(g, squid_direct_lambda_sets::fieldEntrySetOff(g, f_off, ei), 0);
                        recordSingletonLambda(g, f, lam, w(g, value, word_off), w(g, value, word_off + 1), field.ty, id);
                        break;
                    }
                }
            }
            word_off += lay.len;
        }
    } else if n.tag == wasmty::Tag.tuple {
        let items = g.types.tupleItems(cur_ty);
        var word_off: i64 = 0;
        for item_ty, ii in items {
            let lay, lerr = g.types.layout(item_ty);
            if lerr != Error.none { return; }
            if tagOf(g, item_ty) == wasmty::Tag.function && lay.len == 2 && word_off + 1 < (value.len as i64) {
                let want_sel = squid_direct_lambda_sets::SEL_INDEX | (ii as u32);
                for ei in 0..f_count {
                    if squid_direct_lambda_sets::fieldEntrySel(g, f_off, ei) == want_sel &&
                        squid_direct_lambda_sets::fieldEntrySetLen(g, f_off, ei) == 1 {
                        let lam = squid_direct_lambda_sets::setMember(g, squid_direct_lambda_sets::fieldEntrySetOff(g, f_off, ei), 0);
                        recordSingletonLambda(g, f, lam, w(g, value, word_off), w(g, value, word_off + 1), item_ty, id);
                        break;
                    }
                }
            }
            word_off += lay.len;
        }
    }
}

// Emits a direct Wasm `call` (or `return_call`) to a closure/adapter instance
// `(env_local, arg0) -> arrow.b`, avoiding `call_indirect`.
fn callClosureInstanceDirect(g: Generator&, f: Fn&, instance: u32, env_local: u32, fn_ty: Ty, argument: Val, id: u32, is_tail: bool) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let arrow = g.types.node(fn_ty);
    if arrow.tag != wasmty::Tag.function { return neverVal(), g.fail(m, id, "application of a non-function value"); }
    let key = g.s.instances[instance].key;
    if key.kind == emit::InstanceKind.lambda && leavesCaller(g, key.unit, key.id) && checksLeaving(g, f) {
        return neverVal(), refuseLeaving(g, f, id);
    }
    let maerr = materializeVal(g, f, argument);
    if maerr != Error.none { return neverVal(), maerr; }
    lget(g, env_local);
    push(g, argument);
    let fn_idx = g.s.instances[instance].function;
    if is_tail && f.assoc_tco_local == 0xffffffff && squid_direct_writer::tailCallsEnabled() && !g.s.instances[f.instance_id].inferring &&
        arrow.b == g.s.instances[f.instance_id].result &&
        g.s.instances[f.instance_id].result != wasmty::never {
        opIndex(g, OP_return_call, fn_idx);
        f.emitted_return_call = true;
        f.checked_elems_len = 0;
        return neverVal(), Error.none;
    }
    if g.s.rt.abort_pending != 0 && !nonAbortingClosure(g, instance) { f.abort_sources += 1; }
    callf(g, fn_idx);
    f.checked_elems_len = 0;
    let arg_holds, arg_herr = g.holdsMemory(arrow.a);
    if arg_herr == Error.none && arg_holds {
        if tagOf(g, argument.ty) == wasmty::Tag.array {
            invalidateCheckedOwner(g, f, argument);
        } else {
            invalidateCheckedContainers(f);
        }
    }
    return received(g, f, arrow.b, id);
}

// A materialized literal already identifies its specialization, including
// the enclosing type evidence. A target recovered from the lambda set still
// needs a canonical instance shared between creation sites.
fn knownClosureTarget(g: Generator&, f: Fn&, head: Val, kc: KnownClosure, id: u32) -> u32, bool, Error {
    var inst = kc.instance_id;
    if kc.deferred {
        let at = findKnownClosure(f, w(g, head, 0), w(g, head, 1));
        if at >= 0 { inst = f.known_closures[at].instance_id; }
    }
    if inst != 0 {
        let key = g.s.instances[inst].key;
        if key.kind != emit::InstanceKind.lambda || key.unit != kc.unit || key.id != kc.id || key.ty != head.ty {
            return 0, false, Error.none;
        }
        g.recordDep(inst);
        return inst, true, Error.none;
    }
    if kc.cap_count > 4 || !squid_direct_lambda_sets::isCanonicalClosure(g, kc.unit, kc.id) { return 0, false, Error.none; }
    if !g.hasUnit(kc.unit) { return 0, false, Error.none; }
    let cm .= g.units[kc.unit - 1];
    let cty, cerr = g.types.lower(cm, cm.typeOf(kc.id), Env {});
    if cerr != Error.none { g.dropFailure(); return 0, false, Error.none; }
    if cty != kc.closure_ty || cty != head.ty { return 0, false, Error.none; }
    var cap_tys: Ty[4] = [0; 4];
    for ci in 0..(kc.cap_count as i64) {
        cap_tys[ci] = if kc.caps_from_env { kc.cap_tys[ci] } else { kc.caps[ci].ty };
    }
    return getOrCreateCanonicalLambda(g, f, kc.unit, kc.id, kc.closure_ty, cap_tys, kc.cap_count as i64, id);
}

recursive fn tryDirectCallKnownClosure(g: Generator&, f: Fn&, head_val: Val, kc: KnownClosure, eval_args: Vals, id: u32, is_tail: bool) -> Val, bool, Error {
    if kc.kind != 2 || (g.s.replaying && !g.s.reuse_analysis) || eval_args.len == 0 { return neverVal(), false, Error.none; }
    let mherr = materializeVal(g, f, head_val);
    if mherr != Error.none { return neverVal(), true, mherr; }
    let inst, ok, ierr = knownClosureTarget(g, f, head_val, kc, id);
    if ierr != Error.none || !ok { return neverVal(), false, ierr; }
    let arg_n = eval_args.len as i64;
    let first_res, ferr = callClosureInstanceDirect(g, f, inst, kc.env_local, head_val.ty, g.s.vals[eval_args.start], id, is_tail && arg_n == 1);
    if ferr != Error.none { return first_res, true, ferr; }
    if arg_n == 1 { return first_res, true, Error.none; }
    let rem_args = Vals { eval_args.start + 1, (arg_n - 1) as u32 };
    let rest_val, rerr = applyEvaluatedChain(g, f, first_res, rem_args, id, is_tail);
    return rest_val, true, rerr;
}

// Whether every member of `set_off[0..set_len]` can take `arg_count` arguments
// purely (no side effects between arguments), so multi-arg dispatch preserves
// exact left-to-right evaluation order.
fn lambdaSetCanTakeAllArgs(g: const Generator&, set_off: u32, set_len: u32, arg_count: i64) -> bool {
    if arg_count <= 1 { return true; }
    for si in 0..set_len {
        let lam = squid_direct_lambda_sets::setMember(g, set_off, si);
        let kind = squid_direct_lambda_sets::lambdaKind(g, lam);
        if kind == squid_direct_lambda_sets::KIND_NAMED {
            let unit = squid_direct_lambda_sets::lambdaUnit(g, lam);
            let bid = squid_direct_lambda_sets::lambdaId(g, lam);
            let k = squid_direct_lambda_sets::lambdaArity(g, lam) as i64;
            if !g.hasUnit(unit) { return false; }
            let tm .= g.units[unit - 1];
            let body .= tm.body(bid);
            if !body || !body.is_function { return false; }
            if (tm.bodyParameters(body).len as i64) - k < arg_count { return false; }
        } else if kind == squid_direct_lambda_sets::KIND_CLOSURE {
            let unit = squid_direct_lambda_sets::lambdaUnit(g, lam);
            let cid = squid_direct_lambda_sets::lambdaId(g, lam);
            if !g.hasUnit(unit) { return false; }
            let lm .= g.units[unit - 1];
            var cur = cid;
            var depth: i64 = 0;
            while depth < arg_count {
                if lm.node(cur).tag != core::Tag.closure { return false; }
                depth += 1;
                if depth < arg_count {
                    cur = forwardingRoot(lm, lm.closure(cur).body);
                }
            }
        } else if kind == squid_direct_lambda_sets::KIND_PRIMITIVE {
            let unit = squid_direct_lambda_sets::lambdaUnit(g, lam);
            let pid = squid_direct_lambda_sets::lambdaId(g, lam);
            if !g.hasUnit(unit) { return false; }
            let tm .= g.units[unit - 1];
            var arity: u32 = 0;
            if (pid & primitive_node_bit) != 0 { arity = tm.primitive(pid & 0x7fffffff).arity; }
            else {
                let alias, ok = primitiveAlias(tm, pid);
                if !ok { return false; }
                arity = tm.primitive(alias).arity;
            }
            if (arity as i64) < arg_count { return false; }
        } else {
            return false;
        }
    }
    return true;
}

// Emits one arm of a defunctionalized small-set dispatch.
recursive fn emitDispatchArm(
    g: Generator&, f: Fn&, head_val: Val, eval_args: Vals,
    arm_kind: u8, arm_unit: u32, arm_id: u32, arm_full_ty: Ty, arm_cap_count: u8,
    arm_cap_tys: const Ty[4]&, arm_cap_bindings: const u32[4]&, arm_env: Env,
    arm_instance: u32, arm_has_canonical: bool, id: u32, is_tail: bool
) -> Val, Error {
    let arg_n = eval_args.len as i64;
    let fn_local = w(g, head_val, 0);
    let env_local = w(g, head_val, 1);
    if arm_kind == squid_direct_lambda_sets::KIND_NAMED {
        var kc = KnownClosure {
            fn_local: fn_local,
            env_local: env_local,
            kind: 1,
            unit: arm_unit,
            id: arm_id,
            full_ty: arm_full_ty,
            cap_count: arm_cap_count,
            depth: f.depth,
            caps_from_env: arm_cap_count > 0,
            cap_tys: arm_cap_tys,
        };
        let cap_n = arm_cap_count as i64;
        if cap_n > 0 && !lambdaLoadCaptures(g, f, env_local, arm_cap_tys, cap_n, kc) {
            return applyClosure(g, f, head_val, g.s.vals[eval_args.start], id, is_tail && arg_n == 1);
        }
        let all_args = g.reserveVals(cap_n + arg_n);
        for ci in 0..cap_n { g.s.vals[all_args.start + ci] = kc.caps[ci]; }
        for si in 0..arg_n { g.s.vals[all_args.start + cap_n + si] = g.s.vals[eval_args.start + si]; }
        let rest, rerr = restType(g, f, arm_full_ty, all_args.len as i64, id);
        if rerr == Error.none {
            if is_tail { f.tail_call_node = id; }
            let res_v, res_err = callTarget(g, f, BindingRef { arm_unit, arm_id }, all_args, arm_full_ty, rest, id);
            f.tail_call_node = 0;
            return res_v, res_err;
        }
        g.dropFailure();
    } else if arm_kind == squid_direct_lambda_sets::KIND_PRIMITIVE {
        let tm .= g.units[arm_unit - 1];
        var primitive = core::Primitive { kind: core::PrimitiveKind.scalar, arity: 0 };
        var has_prim = false;
        if (arm_id & primitive_node_bit) != 0 {
            primitive = tm.primitive(arm_id & 0x7fffffff);
            has_prim = true;
        } else {
            let alias, ok = primitiveAlias(tm, arm_id);
            if ok { primitive = tm.primitive(alias); has_prim = true; }
        }
        let rest, rerr = restType(g, f, arm_full_ty, arg_n, id);
        if has_prim && rerr == Error.none &&
            primitive.kind == core::PrimitiveKind.scalar && (arg_n as u32) <= primitive.arity {
            return applyPrimitive(g, f, primitive, eval_args, arm_full_ty, rest, BindingRef { arm_unit, arm_id }, id);
        }
        if rerr != Error.none { g.dropFailure(); }
    } else if arm_kind == squid_direct_lambda_sets::KIND_CONSTRUCTOR {
        var inst = arm_instance;
        if inst == 0 {
            let made, aerr = adapter(g, f, emit::InstanceKind.constructor, BindingRef { arm_unit, arm_id }, arm_full_ty, 0, id);
            if aerr != Error.none { return neverVal(), aerr; }
            inst = made;
        }
        let first_res, ferr = callClosureInstanceDirect(g, f, inst, env_local, head_val.ty, g.s.vals[eval_args.start], id, is_tail && arg_n == 1);
        if ferr != Error.none || arg_n == 1 { return first_res, ferr; }
        let rem_args = Vals { eval_args.start + 1, (arg_n - 1) as u32 };
        return applyEvaluatedChain(g, f, first_res, rem_args, id, is_tail);
    } else if arm_kind == squid_direct_lambda_sets::KIND_CLOSURE {
        let kc = KnownClosure {
            fn_local: fn_local,
            env_local: env_local,
            kind: 2,
            unit: arm_unit,
            id: arm_id,
            full_ty: head_val.ty,
            cap_count: arm_cap_count,
            cap_bindings: arm_cap_bindings,
            lambda_env: arm_env,
            depth: f.depth,
            deferred: false,
            materialized: true,
            site_id: id,
            site_unit: f.unit,
            closure_ty: head_val.ty,
            caps_from_env: arm_cap_count > 0,
            cap_tys: arm_cap_tys,
        };
        let empty_chain: u32[8] = [0; 8];
        let inlined, did_inline, ierr = tryInlineKnownLambda(g, f, kc, eval_args, empty_chain, 0, id, is_tail);
        if ierr != Error.none { return neverVal(), ierr; }
        if did_inline { return inlined, Error.none; }
        if arm_has_canonical {
            var inst = arm_instance;
            if inst == 0 {
                let made, ok, cerr = getOrCreateCanonicalLambda(g, f, arm_unit, arm_id, head_val.ty, arm_cap_tys, arm_cap_count as i64, id);
                if cerr != Error.none { return neverVal(), cerr; }
                if ok { inst = made; }
            }
            if inst != 0 {
                let first_res, ferr = callClosureInstanceDirect(g, f, inst, env_local, head_val.ty, g.s.vals[eval_args.start], id, is_tail && arg_n == 1);
                if ferr != Error.none || arg_n == 1 { return first_res, ferr; }
                let rem_args = Vals { eval_args.start + 1, (arg_n - 1) as u32 };
                return applyEvaluatedChain(g, f, first_res, rem_args, id, is_tail);
            }
        }
    }
    var cur = head_val;
    for step in 0..arg_n {
        let applied, aerr = applyClosure(g, f, cur, g.s.vals[eval_args.start + step], id, is_tail && step + 1 == arg_n);
        if aerr != Error.none { return applied, aerr; }
        cur = applied;
    }
    return cur, Error.none;
}

// Defunctionalizes a call to `head_val` with small lambda set `set_off[0..set_len]`
// into a chain of `if fn_local == slot_i` direct calls / inline arms (filtering out
// members whose declared type is provably incompatible with `head_val.ty`).
recursive fn tryDispatchLambdaSet(g: Generator&, f: Fn&, head_val: Val, eval_args: Vals, set_off: u32, set_len: u32, id: u32, is_tail: bool) -> Val, bool, Error {
    if set_len < 2 || set_len > squid_direct_lambda_sets::DISPATCH_LIMIT || (g.s.replaying && !g.s.reuse_analysis) || eval_args.len == 0 {
        return neverVal(), false, Error.none;
    }
    if g.s.instances[f.instance_id].inferring || f.inline_depth >= 12 {
        return neverVal(), false, Error.none;
    }
    if head_val.len != 2 || tagOf(g, head_val.ty) != wasmty::Tag.function {
        return neverVal(), false, Error.none;
    }
    let arg_n = eval_args.len as i64;
    var res_ty = head_val.ty;
    for step in 0..arg_n {
        let arrow = g.types.node(res_ty);
        if arrow.tag != wasmty::Tag.function { return neverVal(), false, Error.none; }
        let pwords, perr = layoutLen(g, f, arrow.a, id);
        if perr != Error.none { g.dropFailure(); return neverVal(), false, Error.none; }
        if pwords != g.s.vals[eval_args.start + step].len { return neverVal(), false, Error.none; }
        res_ty = arrow.b;
    }
    if res_ty == wasmty::never || !g.types.concrete(res_ty, 0) {
        return neverVal(), false, Error.none;
    }
    let _, rlay_err = g.types.layout(res_ty);
    if rlay_err != Error.none { return neverVal(), false, Error.none; }

    var arm_kind: u8[8] = [0; 8];
    var arm_unit: u32[8] = [0; 8];
    var arm_id: u32[8] = [0; 8];
    var arm_full_ty: Ty[8] = [0; 8];
    var arm_cap_count: u8[8] = [0; 8];
    var arm_cap_tys: Ty[32] = [0; 32];
    var arm_cap_bindings: u32[32] = [0; 32];
    var arm_env: Env[8] = [Env {}; 8];
    var arm_has_slot: bool[8] = [false; 8];
    var arm_instance: u32[8] = [0; 8];
    var arm_slot: u32[8] = [0; 8];

    var n: i64 = 0;
    var non_slot_idx: i64 = -1;

    for raw_i in 0..(set_len as i64) {
        let lam = squid_direct_lambda_sets::setMember(g, set_off, raw_i as u32);
        let kind = squid_direct_lambda_sets::lambdaKind(g, lam);
        let lunit = squid_direct_lambda_sets::lambdaUnit(g, lam);
        let lid = squid_direct_lambda_sets::lambdaId(g, lam);
        if kind == squid_direct_lambda_sets::KIND_NAMED {
            var full: Ty = 0;
            var ctys: Ty[4] = [0; 4];
            var cc: u8 = 0;
            let st = resolveNamedLambda(g, lam, head_val.ty, full, ctys, cc);
            if st == RES_TYPE_MISMATCH { continue; }
            if st != RES_OK { return neverVal(), false, Error.none; }
            arm_kind[n] = kind; arm_unit[n] = lunit; arm_id[n] = lid;
            arm_full_ty[n] = full; arm_cap_count[n] = cc;
            for ci in 0..4 { arm_cap_tys[n * 4 + ci] = ctys[ci]; }
            arm_has_slot[n] = true;
            n += 1;
        } else if kind == squid_direct_lambda_sets::KIND_PRIMITIVE {
            var full: Ty = 0;
            var ctys: Ty[4] = [0; 4];
            var cc: u8 = 0;
            let st = resolvePrimitiveLambda(g, lam, head_val.ty, full, ctys, cc);
            if st == RES_TYPE_MISMATCH { continue; }
            if st != RES_OK { return neverVal(), false, Error.none; }
            arm_kind[n] = kind; arm_unit[n] = lunit; arm_id[n] = lid;
            arm_full_ty[n] = full; arm_cap_count[n] = 0;
            arm_has_slot[n] = true;
            n += 1;
        } else if kind == squid_direct_lambda_sets::KIND_CONSTRUCTOR {
            let st = resolveConstructorLambda(g, lam, head_val.ty);
            if st == RES_TYPE_MISMATCH { continue; }
            if st != RES_OK { return neverVal(), false, Error.none; }
            arm_kind[n] = kind; arm_unit[n] = lunit; arm_id[n] = lid;
            arm_full_ty[n] = head_val.ty; arm_cap_count[n] = 0;
            arm_has_slot[n] = true;
            n += 1;
        } else if kind == squid_direct_lambda_sets::KIND_CLOSURE {
            var env = Env {};
            var ctys: Ty[4] = [0; 4];
            var cbs: u32[4] = [0; 4];
            var cc: u8 = 0;
            let st = resolveClosureLambda(g, lam, head_val.ty, env, ctys, cbs, cc);
            if st == RES_TYPE_MISMATCH { continue; }
            if st != RES_OK { return neverVal(), false, Error.none; }
            arm_kind[n] = kind; arm_unit[n] = lunit; arm_id[n] = lid;
            arm_full_ty[n] = head_val.ty; arm_cap_count[n] = cc;
            arm_env[n] = env;
            for ci in 0..4 {
                arm_cap_tys[n * 4 + ci] = ctys[ci];
                arm_cap_bindings[n * 4 + ci] = cbs[ci];
            }
            var can_slot = false;
            if squid_direct_lambda_sets::isCanonicalClosure(g, lunit, lid) {
                let cm .= g.units[lunit - 1];
                let cty, cerr = g.types.lower(cm, cm.typeOf(lid), Env {});
                if cerr == Error.none && cty == head_val.ty {
                    can_slot = true;
                } else if cerr != Error.none {
                    g.dropFailure();
                }
            }
            arm_has_slot[n] = can_slot;
            if !can_slot {
                if non_slot_idx >= 0 { return neverVal(), false, Error.none; }
                non_slot_idx = n;
            }
            n += 1;
        } else {
            return neverVal(), false, Error.none;
        }
    }

    if n == 0 { return neverVal(), false, Error.none; }
    if n == 1 {
        // Type filtering narrowed this set to a single compatible member!
        let mherr = materializeVal(g, f, head_val);
        if mherr != Error.none { return neverVal(), true, mherr; }
        var ctys: Ty[4] = [0; 4];
        var cbs: u32[4] = [0; 4];
        for ci in 0..4 { ctys[ci] = arm_cap_tys[ci]; cbs[ci] = arm_cap_bindings[ci]; }
        let sole_val, serr = emitDispatchArm(
            g, f, head_val, eval_args,
            arm_kind[0], arm_unit[0], arm_id[0], arm_full_ty[0], arm_cap_count[0],
            ctys, cbs, arm_env[0], 0, arm_has_slot[0], id, is_tail
        );
        return sole_val, true, serr;
    }

    // Order indices so any non-canonical closure goes last (the unconditional `else` arm).
    var order: i64[8] = [0, 1, 2, 3, 4, 5, 6, 7];
    if non_slot_idx >= 0 && non_slot_idx != n - 1 {
        let tmp = order[n - 1];
        order[n - 1] = non_slot_idx;
        order[non_slot_idx] = tmp;
    }

    // Resolve deterministic table slots for arms 0..n-2 (the compared arms).
    for oi in 0..(n - 1) {
        let si = order[oi];
        var inst: u32 = 0;
        if arm_kind[si] == squid_direct_lambda_sets::KIND_NAMED ||
            arm_kind[si] == squid_direct_lambda_sets::KIND_PRIMITIVE ||
            arm_kind[si] == squid_direct_lambda_sets::KIND_CONSTRUCTOR {
            let ikind = if arm_kind[si] == squid_direct_lambda_sets::KIND_NAMED {
                emit::InstanceKind.partial
            } else if arm_kind[si] == squid_direct_lambda_sets::KIND_PRIMITIVE {
                emit::InstanceKind.primitive
            } else {
                emit::InstanceKind.constructor
            };
            let probe = InstanceKey { ikind, arm_unit[si], arm_id[si], arm_full_ty[si], arm_cap_count[si] as u32, 0 };
            let existing, present = g.find(probe);
            if present {
                inst = existing;
            } else {
                if g.s.parallel_readonly {
                    g.s.parallel_aborted = true;
                    return neverVal(), false, Error.unsupported;
                }
                let saved_ev = f.evidence_context;
                f.evidence_context = 0;
                let made, aerr = adapter(g, f, ikind, BindingRef { arm_unit[si], arm_id[si] }, arm_full_ty[si], arm_cap_count[si] as i64, id);
                f.evidence_context = saved_ev;
                if aerr != Error.none { return neverVal(), false, aerr; }
                inst = made;
            }
        } else {
            var ctys: Ty[4] = [0; 4];
            for ci in 0..4 { ctys[ci] = arm_cap_tys[si * 4 + ci]; }
            let made, ok, cerr = getOrCreateCanonicalLambda(g, f, arm_unit[si], arm_id[si], head_val.ty, ctys, arm_cap_count[si] as i64, id);
            if cerr != Error.none { return neverVal(), false, cerr; }
            if !ok { return neverVal(), false, Error.none; }
            inst = made;
        }
        arm_instance[si] = inst;
        let sl = g.s.instances[inst].slot;
        if (sl & emit::PAR_PROV_BIT) != 0 {
            g.s.parallel_aborted = true;
            return neverVal(), false, Error.unsupported;
        }
        arm_slot[si] = sl;
    }

    // Verify all compared slots are distinct (belt-and-suspenders guard).
    for oi in 0..(n - 1) {
        for oj in (oi + 1)..(n - 1) {
            if arm_slot[order[oi]] == arm_slot[order[oj]] {
                return neverVal(), false, Error.none;
            }
        }
    }

    // Materialize callee and arguments BEFORE branching.
    let mherr = materializeVal(g, f, head_val);
    if mherr != Error.none { return neverVal(), true, mherr; }
    for step in 0..arg_n {
        let maerr = materializeVal(g, f, g.s.vals[eval_args.start + step]);
        if maerr != Error.none { return neverVal(), true, maerr; }
    }

    let res_slot = g.newSlot();
    let made_res, merr = fresh(g, f, res_ty, id);
    if merr != Error.none { return neverVal(), true, merr; }
    g.s.slots[res_slot] = emit::Slot { true, made_res, 0, Val {} };

    let fn_local = w(g, head_val, 0);
    let incoming_arrays = f.checked_arrays;
    let incoming_arrays_len = f.checked_arrays_len;
    var keep_incoming = true;
    f.checked_elems_len = 0;

    var opened_depths: u32[8] = [0; 8];
    for oi in 0..(n - 1) {
        let si = order[oi];
        lget(g, fn_local);
        i32Const(g, arm_slot[si]);
        op(g, OP_i32_eq);
        opened_depths[oi] = open(g, f, OP_if_);
        var ctys: Ty[4] = [0; 4];
        var cbs: u32[4] = [0; 4];
        for ci in 0..4 {
            ctys[ci] = arm_cap_tys[si * 4 + ci];
            cbs[ci] = arm_cap_bindings[si * 4 + ci];
        }
        let arm_val, aerr = emitDispatchArm(
            g, f, head_val, eval_args,
            arm_kind[si], arm_unit[si], arm_id[si], arm_full_ty[si], arm_cap_count[si],
            ctys, cbs, arm_env[si], arm_instance[si], arm_has_slot[si], id, is_tail
        );
        if aerr != Error.none { return neverVal(), true, aerr; }
        if arm_val.ty != wasmty::never {
            let derr = deliver(g, f, arm_val, res_slot, id);
            if derr != Error.none { return neverVal(), true, derr; }
        }
        popCheckedArraysAt(f, opened_depths[oi]);
        if f.checked_arrays_len < incoming_arrays_len { keep_incoming = false; }
        f.checked_arrays = incoming_arrays;
        f.checked_arrays_len = incoming_arrays_len;
        f.checked_elems_len = 0;
        op(g, OP_else_);
    }

    // Final `else` arm.
    let last_si = order[n - 1];
    var last_ctys: Ty[4] = [0; 4];
    var last_cbs: u32[4] = [0; 4];
    for ci in 0..4 {
        last_ctys[ci] = arm_cap_tys[last_si * 4 + ci];
        last_cbs[ci] = arm_cap_bindings[last_si * 4 + ci];
    }
    let last_val, lerr = emitDispatchArm(
        g, f, head_val, eval_args,
        arm_kind[last_si], arm_unit[last_si], arm_id[last_si], arm_full_ty[last_si], arm_cap_count[last_si],
        last_ctys, last_cbs, arm_env[last_si], arm_instance[last_si], arm_has_slot[last_si], id, is_tail
    );
    if lerr != Error.none { return neverVal(), true, lerr; }
    if last_val.ty != wasmty::never {
        let derr = deliver(g, f, last_val, res_slot, id);
        if derr != Error.none { return neverVal(), true, derr; }
    }
    if f.checked_arrays_len < incoming_arrays_len { keep_incoming = false; }

    var close_i = n - 1;
    while close_i > 0 {
        close_i -= 1;
        close(g, f);
    }

    if !keep_incoming {
        f.checked_arrays_len = 0;
        f.checked_grows_len = 0;
        f.checked_views_len = 0;
    }
    f.checked_elems_len = 0;
    for step in 0..arg_n {
        let av = g.s.vals[eval_args.start + step];
        let ah, aherr = g.holdsMemory(av.ty);
        if aherr == Error.none && ah {
            if tagOf(g, av.ty) == wasmty::Tag.array {
                invalidateCheckedOwner(g, f, av);
            } else {
                invalidateCheckedContainers(f);
            }
        }
    }
    if g.s.slots[res_slot].deliver_count == 0 {
        return neverVal(), true, Error.none;
    }
    return g.s.slots[res_slot].value, true, Error.none;
}
