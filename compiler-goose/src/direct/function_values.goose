// Scalar and lane arithmetic, logic and conditionals of the direct backend's
// function emitter (value and scalar emission).
namespace squid_direct_function;
namespace core = squid_check_core;
namespace types = squid_check_types;
namespace reloc = squid_direct_relocations;
namespace wasmty = squid_direct_types;
namespace wasm = squid_direct_writer;
import .function;
type Op = core::Op;

fn opName(value: Op) -> Chars {
    match value { const for <N, V> in variants<core::Op> { V => { return N; }, } }
}
fn isScalarTag(tag: wasmty::Tag) -> bool {
    match tag {
        u8_, i8_, u16_, i16_, i32_, u32_, i64_, u64_, f32_, f64_, boolean => { return true; },
        _ => { return false; },
    }
}
fn isIntegerTag(tag: wasmty::Tag) -> bool {
    match tag {
        u8_, i8_, u16_, i16_, i32_, u32_, i64_, u64_ => { return true; },
        _ => { return false; },
    }
}
fn isComparisonOp(op_: Op) -> bool {
    return op_ == core::Op.equal || op_ == core::Op.not_equal || op_ == core::Op.less || op_ == core::Op.less_equal || op_ == core::Op.greater || op_ == core::Op.greater_equal;
}
fn isCanonicalF32Op(op_: Op) -> bool {
    return op_ == core::Op.add || op_ == core::Op.sub || op_ == core::Op.mul || op_ == core::Op.div || op_ == core::Op.sqrt || op_ == core::Op.floor || op_ == core::Op.ceil || op_ == core::Op.trunc;
}
fn isCanonicalF32Consumer(op_: Op) -> bool {
    return isCanonicalF32Op(op_) || isComparisonOp(op_) || op_ == core::Op.convert_f32_u32 || op_ == core::Op.convert_f32_i32 || op_ == core::Op.numeric_convert;
}
fn canonicalV128Producer(op_: Op) -> bool {
    return isCanonicalF32Op(op_) || op_ == core::Op.relaxed_madd || op_ == core::Op.relaxed_nmadd;
}
fn isF32x4CoreExpr(m: const Module&, id: u32) -> bool {
    let ty = m.types.node(m.typeOf(id));
    if ty.tag != types::Tag.product || ty.b != 4 { return false; }
    for lane in 0..4 {
        if m.types.extra[ty.a + lane] != types::f32_type { return false; }
    }
    return true;
}
fn isF64x2CoreExpr(m: const Module&, id: u32) -> bool {
    let ty = m.types.node(m.typeOf(id));
    if ty.tag != types::Tag.product || ty.b != 2 { return false; }
    return m.types.extra[ty.a] == types::f64_type && m.types.extra[ty.a + 1] == types::f64_type;
}
fn canonicalizeF32StackAlways(g: Generator&, f: const Fn&) {
    let tmp = local(g, f, VT_f32);
    ltee(g, tmp);
    f32Const(g, 0x7fc00000);
    lget(g, tmp);
    lget(g, tmp);
    op(g, OP_f32_eq);
    op(g, OP_select);
}
fn canonicalizeF32Stack(g: Generator&, f: const Fn&) {
    if !g.s.float_bits_observable { return; }
    canonicalizeF32StackAlways(g, f);
}
fn isFloatCoreExpr(g: Generator&, f: const Fn&, m: const Module&, expr_id: u32) -> bool {
    if expr_id == 0 { return false; }
    let raw = m.typeOf(expr_id);
    if raw == types::f32_type || raw == types::f64_type { return true; }
    if raw <= types::never { return false; }
    let ty, err = g.types.lower(m, raw, f.env);
    if err != Error.none { g.dropFailure(); return false; }
    let tag = tagOf(g, ty);
    return tag == wasmty::Tag.f32_ || tag == wasmty::Tag.f64_;
}
// Endpoints are signed powers of two, rounded outwards. Zero covers both
// signs. +/-278 stand for +/-FLT_MAX and +/-279 include infinity. Ordered
// excludes NaN only: a comparison against zero alone cannot exclude infinity.
let f32_one: i32 = 150; // 1 encodes the least subnormal, 2^-149.
let f32_limit: i32 = 278;
let f32_inf: i32 = 279;
struct F32Range {
    lo: i32 = -f32_inf,
    hi: i32 = f32_inf,
    ordered: bool = false,
}
struct F32Fact {
    binding: u32 = 0,
    bounds: F32Range = F32Range {},
    spark_leaf: bool = false,
}
fn magnitudeF32(r: F32Range) -> i32 { return max(-r.lo, r.hi); }
fn isBoundedFiniteF32(r: F32Range) -> bool { return r.ordered && magnitudeF32(r) <= f32_limit; }
fn lookupF32(facts: const F32Fact[:], binding: u32) -> F32Range {
    if binding == 0 { return F32Range {}; }
    var at = facts.len;
    while at > 0 {
        at -= 1;
        if facts[at].binding == binding { return facts[at].bounds; }
    }
    return F32Range {};
}
fn literalF32(m: const Module&, id: u32) -> F32Range {
    reloc::operand(m.unit, id, reloc::f32_range_offset);
    return bitsRangeF32(m.node(id).a);
}
fn bitsRangeF32(bits: u32) -> F32Range {
    let mag = bits & 0x7fffffff;
    if mag > 0x7f800000 { return F32Range {}; }
    if mag == 0 { return F32Range { 0, 0, true }; }
    var low = ((mag >> 23) as i32) + f32_one - 127;
    var high = low;
    if mag == 0x7f800000 { low = f32_inf; high = f32_inf; }
    else if mag < 0x800000 {
        low = 1;
        var leading: u32 = 1;
        while leading * 2 <= mag { leading *= 2; low += 1; }
        high = low;
        if leading != mag { high += 1; }
    }
    else if (mag & 0x7fffff) != 0 { high += 1; }
    if bits != mag { return F32Range { -high, -low, true }; }
    return F32Range { low, high, true };
}
// A read uses outward rounding. To discharge a check, the entire
// inferred range must instead fit inside the exact (possibly non-power
// of two) bounds, so compare against the inner endpoints.
fn invariantRangeF32(inv: core::Invariant, inward: bool = false) -> F32Range {
    if inv.cmp_op == squid_parse_ast::inv_finite { return F32Range { -f32_limit, f32_limit, true }; }
    let first = bitsRangeF32(inv.rhs1_const);
    if inv.cmp_op == squid_parse_ast::inv_abs {
        let limit = if inward { first.lo } else { first.hi };
        return F32Range { -limit, limit, true };
    }
    let second = bitsRangeF32(inv.rhs2_const);
    if inward { return F32Range { first.hi, second.lo, true }; }
    return F32Range { first.lo, second.hi, true };
}

fn fieldRangeF32(owner: const Module&, nominal: u32, tag: u32, slot: u32) -> F32Range {
    var result = F32Range {};
    for inv in owner.invariants {
        if inv.nominal_index != nominal || inv.ctor_tag != tag || inv.lhs_slot != slot || !core::isFloatInvariant(inv) { continue; }
        let r = invariantRangeF32(inv);
        result = F32Range { max(result.lo, r.lo), min(result.hi, r.hi), true };
    }
    if result.lo > result.hi { return F32Range {}; }
    return result;
}

// Core projections name declaration slots independently of how the
// receiver is stored (locals, a box, or an indexed array element).
fn projectionRangeF32(g: Generator&, m: const Module&, n: core::Node) -> F32Range {
    let projection = m.projection(n.b);
    let variants = m.projectionVariants(n.b);
    if variants.len == 0 || projection.nominal.decl == 0 { return F32Range {}; }
    let unit = if projection.nominal.unit == 0 { m.unit } else { projection.nominal.unit };
    let found = declaredInvariants(g, unit, projection.nominal.decl);
    if found.unit == 0 { return F32Range {}; }
    let owner .= g.units[found.unit - 1];
    var result = F32Range {};
    for variant in variants {
        let r = fieldRangeF32(owner, found.nominal, variant.tag, variant.field);
        if !r.ordered { return F32Range {}; }
        if !result.ordered { result = r; }
        else { result = F32Range { min(result.lo, r.lo), max(result.hi, r.hi), true }; }
    }
    return result;
}
fn rangeOpF32(op_: Op, a: F32Range, b: F32Range, square: bool = false) -> F32Range {
    if op_ == core::Op.convert_u32_f32 { return F32Range { 0, f32_one + 32, true }; }
    if op_ == core::Op.convert_i32_f32 { return F32Range { -f32_one - 31, f32_one + 31, true }; }
    if !a.ordered { return F32Range {}; }
    let x = magnitudeF32(a);
    let y = magnitudeF32(b);
    match op_ {
        neg => { return F32Range { -a.hi, -a.lo, true }; },
        abs => { return F32Range { max(0, max(a.lo, -a.hi)), x, true }; },
        floor, ceil, trunc => {
            let bound = max(f32_one, x);
            return F32Range { -bound, bound, true };
        },
        sqrt => {
            if a.lo < 0 || x > f32_limit { return F32Range {}; }
            var low: i32 = 0;
            if a.lo > 0 { low = (min(a.lo, f32_limit - 1) + f32_one) / 2; }
            return F32Range { low, (x + f32_one + 1) / 2, true };
        },
        min, max => {
            // Require both ordered. Prelude comparisons choose their second
            // operand on ties and unordered inputs. Never replace that choice.
            if !b.ordered { return F32Range {}; }
            if op_ == core::Op.min { return F32Range { min(a.lo, b.lo), min(a.hi, b.hi), true }; }
            return F32Range { max(a.lo, b.lo), max(a.hi, b.hi), true };
        },
        _ => {},
    }
    if x > f32_limit || !isBoundedFiniteF32(b) { return F32Range {}; }
    var bound: i32 = 0;
    var nonnegative = false;
    match op_ {
        add, sub => {
            bound = max(x, y) + 1;
            nonnegative = op_ == core::Op.add && a.lo >= 0 && b.lo >= 0;
        },
        mul => {
            if x == 0 || y == 0 { return F32Range { 0, 0, true }; }
            if min(x, y) <= f32_one && max(x, y) == f32_limit { return F32Range { -f32_limit, f32_limit, true }; }
            bound = x + y - f32_one;
            nonnegative = square || (a.lo >= 0 && b.lo >= 0);
        },
        div => {
            let least = max(b.lo, -b.hi);
            if least <= 0 { return F32Range {}; }
            if x == 0 { return a; }
            if least >= f32_one && x == f32_limit { return F32Range { -x, x, true }; }
            bound = x + f32_one - min(least, f32_limit - 1);
        },
        _ => { return F32Range {}; },
    }
    // A mathematical upper bound of 2^128 already permits overflow.
    if bound >= f32_limit { bound = f32_inf; }
    bound = max(1, bound);
    if nonnegative { return F32Range { 0, bound, true }; }
    return F32Range { -bound, bound, true };
}

// Resolve the actual primitive, including prelude aliases such as sqrt.
fn primitiveF32(g: Generator&, m: const Module&, id: u32, known_receiver: u32 = 0) -> Op, u32, u32 {
    if id == 0 { return core::Op.none, 0, 0; }
    let n = m.node(id);
    if isScalarOrAssocOp(n) {
        if n.c == 0 && n.tag == core::Tag.scalar { return n.op, n.a, n.b; }
        if m.typeOf(n.a) != types::f32_type &&
            (known_receiver == 0 || localRef(m, n.a) != known_receiver ||
             m.types.node(m.typeOf(n.a)).tag != types::Tag.variable) { return core::Op.none, 0, 0; }
        let member = if n.tag == core::Tag.associated { n.c } else { 0 };
        let machine, target, ok = resolveSparkScalarOp(g, m, n.op, member, true, wasmty::f32_);
        if !ok { return core::Op.none, 0, 0; }
        if target.unit != 0 { g.recordInlined(target.unit, target.binding); }
        return machine, n.a, n.b;
    }
    if n.tag == core::Tag.project && isPureScalarProject(g, m, id) {
        let proj = m.projection(n.b);
        let receiver = types::receiverIdentity(m.types.node(m.typeOf(n.a)));
        let target, found = g.dispatchTarget(m, receiver.value, proj.field, types::Operator.none);
        if !found || !g.hasUnit(target.unit) { return core::Op.none, 0, 0; }
        let tm .= g.units[target.unit - 1];
        let node, alias = primitiveAlias(tm, target.binding);
        if !alias { return core::Op.none, 0, 0; }
        g.recordInlined(target.unit, target.binding);
        return tm.primitive(node).op, n.a, 0;
    }
    if n.tag == core::Tag.call {
        let ci = m.call(id);
        let target = recordAliasChain(g, g.resolve(m, ci.target));
        if !g.hasUnit(target.unit) { return core::Op.none, 0, 0; }
        let tm .= g.units[target.unit - 1];
        let node, found = primitiveAlias(tm, target.binding);
        if !found { return core::Op.none, 0, 0; }
        let p = tm.primitive(node);
        if p.kind != core::PrimitiveKind.scalar || ci.arguments.len != p.arity { return core::Op.none, 0, 0; }
        g.recordInlined(target.unit, target.binding);
        if p.arity == 1 { return p.op, ci.arguments[0], 0; }
        if p.arity == 2 { return p.op, ci.arguments[0], ci.arguments[1]; }
    }
    return core::Op.none, 0, 0;
}

fn rangeF32(g: Generator&, f: Fn&, m: const Module&, id: u32) -> F32Range {
    if !activeF32(f) || id == 0 { return F32Range {}; }
    if m.node(id).tag == core::Tag.constant && m.typeOf(id) == types::f32_type { return literalF32(m, id); }
    let mark = f.finite_f32_len;
    precedingGuardsF32(g, f, m, id);
    let result = guardedRangeF32(g, f, m, id);
    f.finite_f32_len = mark;
    return result;
}

fn guardedRangeF32(g: Generator&, f: Fn&, m: const Module&, id: u32) -> F32Range {
    var budget: i64 = 96;
    let n = m.node(id);
    // Re-establish the guard when summarizing a let after both arms closed.
    if n.tag == core::Tag.if_value {
        let mark = f.finite_f32_len;
        guardF32(g, f, m, n.a);
        let yes = exprRangeF32(g, m, unwrapSingleBody(m, n.b), f.finite_f32[..f.finite_f32_len], budget, 0);
        f.finite_f32_len = mark;
        guardF32(g, f, m, n.a, 0, true);
        let no = exprRangeF32(g, m, unwrapSingleBody(m, n.c), f.finite_f32[..f.finite_f32_len], budget, 0);
        f.finite_f32_len = mark;
        if !yes.ordered || !no.ordered { return F32Range {}; }
        return F32Range { min(yes.lo, no.lo), max(yes.hi, no.hi), true };
    }
    let op_, a, b = primitiveF32(g, m, id);
    if op_ == core::Op.div && m.typeOf(id) == types::f32_type {
        let scale = stableF32(g, f, m, b);
        let component = stableF32(g, f, m, a);
        if scale != 0 && stableComponentF32(g, f, m, a) {
            let r = lookupF32(f.finite_f32[..f.finite_f32_len], scale);
            if isBoundedFiniteF32(r) && r.lo > 0 {
                var parts: u32[8] = [0; 8];
                var count: i64 = 0;
                let init = m.binding(scale).initializer;
                if scalePartsF32(g, f, m, init, parts, count) {
                    for part in parts[..count] {
                        if sameProjectionPath(m, part, a) { return F32Range { -f32_one, f32_one, true }; }
                    }
                }
                let root, sum, _ = primitiveF32(g, m, init);
                if root == core::Op.sqrt && component != 0 {
                    let squared = stableF32(g, f, m, sum);
                    if squared != 0 && squareSumF32(g, f, m, m.binding(squared).initializer, component) {
                        // The positive rounded sum dominates each rounded square.
                        // Even at the subnormal boundary allow a factor of two
                        // for rounding the square, sqrt and final quotient.
                        return F32Range { -f32_one - 1, f32_one + 1, true };
                    }
                }
            }
        }
    }
    let result = exprRangeF32(g, m, id, f.finite_f32[..f.finite_f32_len], budget, 0);
    if op_ == core::Op.sqrt && isBoundedFiniteF32(result) && result.lo == 0 &&
        scaledSquaresF32(g, f, m, a) {
        return F32Range { f32_one, result.hi, true };
    }
    return result;
}
recursive fn exprRangeF32(g: Generator&, m: const Module&, id: u32, facts: const F32Fact[:], budget: i64&, depth: i64) -> F32Range {
    if id == 0 || depth >= 16 || budget <= 0 { return F32Range {}; }
    budget -= 1;
    let n = m.node(id);
    if n.tag == core::Tag.reference { return lookupF32(facts, localRef(m, id)); }
    if n.tag == core::Tag.project && m.typeOf(id) == types::f32_type {
        let field = projectionRangeF32(g, m, n);
        if field.ordered { return field; }
    }
    if n.tag == core::Tag.constant && m.typeOf(id) == types::f32_type { return literalF32(m, id); }
    if n.tag == core::Tag.if_value {
        let yes = unwrapSingleBody(m, n.b);
        let no = unwrapSingleBody(m, n.c);
        let a = exprRangeF32(g, m, yes, facts, budget, depth + 1);
        let b = exprRangeF32(g, m, no, facts, budget, depth + 1);
        if !a.ordered || !b.ordered { return F32Range {}; }
        let first = localRef(m, yes);
        let second = localRef(m, no);
        let cmp, l, r = primitiveF32(g, m, n.a, first);
        if first != 0 && second != 0 && first == localRef(m, l) && second == localRef(m, r) {
            if cmp == core::Op.less { return rangeOpF32(core::Op.min, a, b); }
            if cmp == core::Op.greater { return rangeOpF32(core::Op.max, a, b); }
        }
        return F32Range { min(a.lo, b.lo), max(a.hi, b.hi), true };
    }
    let machine, left, right = primitiveF32(g, m, id);
    if machine == core::Op.none && n.tag == core::Tag.call {
        return calleeRangeF32(g, m, id, facts, budget, depth + 1);
    }
    if m.typeOf(id) != types::f32_type || machine == core::Op.none { return F32Range {}; }
    if machine == core::Op.convert_u32_f32 || machine == core::Op.convert_i32_f32 {
        return rangeOpF32(machine, F32Range {}, F32Range {});
    }
    if machine == core::Op.numeric_convert {
        match m.typeOf(left) {
            types::u8_type, types::u16_type, types::u32_type => { return F32Range { 0, f32_one + 32, true }; },
            types::i8_type, types::i16_type, types::i32_type => { return F32Range { -f32_one - 31, f32_one + 31, true }; },
            types::u64_type => { return F32Range { 0, f32_one + 64, true }; },
            types::i64_type => { return F32Range { -f32_one - 63, f32_one + 63, true }; },
            _ => { return F32Range {}; },
        }
    }
    let a = exprRangeF32(g, m, left, facts, budget, depth + 1);
    if !a.ordered { return F32Range {}; }
    let b = exprRangeF32(g, m, right, facts, budget, depth + 1);
    let square = localRef(m, left) != 0 && localRef(m, left) == localRef(m, right);
    return rangeOpF32(machine, a, b, square);
}

// Guard refinements are only for stable local bindings. A true ordered
// comparison rules out NaN. Its false edge includes NaN, even for <=.
fn stableF32(g: const Generator&, f: const Fn&, m: const Module&, id: u32) -> u32 {
    let b = localRef(m, id);
    if b == 0 || m.typeOf(id) != types::f32_type { return 0; }
    let _, cell = withCellType(g, f, b);
    let value, bound = bindGet(g, f, b);
    if cell || !bound || value.ty != wasmty::f32_ { return 0; }
    return b;
}
// A finite sum cannot contain an infinite or NaN square. Require an
// all-square tree for nonnegativity and for relating a quotient to its norm.
recursive fn squareTermsF32(g: Generator&, f: Fn&, m: const Module&, id: u32,
    parts: u32[8]&, count: i64&, depth: i64 = 0) -> bool {
    if id == 0 || depth >= 8 || count >= parts.len || m.typeOf(id) != types::f32_type { return false; }
    let op_, a, b = primitiveF32(g, m, id);
    if op_ == core::Op.add {
        let left = squareTermsF32(g, f, m, a, parts, count, depth + 1);
        let right = squareTermsF32(g, f, m, b, parts, count, depth + 1);
        return left && right;
    }
    if op_ != core::Op.mul { return false; }
    let binding = stableF32(g, f, m, a);
    if binding == 0 || binding != localRef(m, b) { return false; }
    parts[count] = binding;
    count += 1;
    return true;
}
fn squareSumF32(g: Generator&, f: Fn&, m: const Module&, id: u32, member: u32) -> bool {
    var parts: u32[8] = [0; 8];
    var count: i64 = 0;
    if !squareTermsF32(g, f, m, id, parts, count) { return false; }
    for part in parts[..count] { if part == member { return true; } }
    return false;
}

// Resolve both direct intrinsics and the prelude's generic ABS projection
// and MAX comparison. Match their implementations, never their names.
fn scaleOpF32(g: Generator&, m: const Module&, id: u32) -> Op, u32, u32 {
    let op_, a, b = primitiveF32(g, m, id);
    if op_ != core::Op.none || m.node(id).tag != core::Tag.call { return op_, a, b; }
    let ci = m.call(id);
    let target = recordAliasChain(g, g.resolve(m, ci.target));
    if !g.hasUnit(target.unit) { return core::Op.none, 0, 0; }
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body || !body.is_function || body.runtime || body.exported { return core::Op.none, 0, 0; }
    let params = tm.bodyParameters(body);
    if params.len != ci.arguments.len { return core::Op.none, 0, 0; }
    let root = forwardingRoot(tm, body.root);
    let n = tm.node(root);
    if params.len == 2 && n.tag == core::Tag.if_value &&
        localRef(tm, unwrapSingleBody(tm, n.b)) == params[0].binding &&
        localRef(tm, unwrapSingleBody(tm, n.c)) == params[1].binding {
        let cmp, l, r = primitiveF32(g, tm, n.a, params[0].binding);
        if cmp == core::Op.greater && localRef(tm, l) == params[0].binding && localRef(tm, r) == params[1].binding {
            g.recordInlined(target.unit, target.binding);
            return core::Op.max, ci.arguments[0], ci.arguments[1];
        }
    }
    if params.len == 1 && n.tag == core::Tag.project && tm.projectionVariants(n.b).len == 0 &&
        localRef(tm, n.a) == params[0].binding && m.typeOf(ci.arguments[0]) == types::f32_type {
        let member = tm.projection(n.b).field;
        let actual, impl, ok = resolveSparkScalarOp(g, tm, core::Op.none, member, true, wasmty::f32_);
        if ok && actual == core::Op.abs && impl.unit != 0 {
            g.recordInlined(target.unit, target.binding);
            g.recordInlined(impl.unit, impl.binding);
            return core::Op.abs, ci.arguments[0], 0;
        }
    }
    return core::Op.none, 0, 0;
}

recursive fn maxAbsTermsF32(g: Generator&, m: const Module&, id: u32, parts: u32[8]&, count: i64&, depth: i64 = 0) -> bool {
    if id == 0 || depth >= 8 || count >= parts.len || m.typeOf(id) != types::f32_type { return false; }
    let op_, a, b = scaleOpF32(g, m, id);
    if op_ == core::Op.max {
        return maxAbsTermsF32(g, m, a, parts, count, depth + 1) &&
            maxAbsTermsF32(g, m, b, parts, count, depth + 1);
    }
    if op_ != core::Op.abs || m.typeOf(a) != types::f32_type || localRef(m, a) == 0 { return false; }
    parts[count] = a;
    count += 1;
    return true;
}

// Repeated projections are interchangeable only for a stored field of
// the same immutable, unboxed value. A method or cell can change on read.
fn stableComponentF32(g: Generator&, f: Fn&, m: const Module&, id: u32) -> bool {
    if stableF32(g, f, m, id) != 0 { return true; }
    if id == 0 || m.typeOf(id) != types::f32_type { return false; }
    let n = m.node(id);
    if n.tag != core::Tag.project || m.projectionVariants(n.b).len != 1 { return false; }
    let base = localRef(m, n.a);
    if base == 0 { return false; }
    let _, cell = withCellType(g, f, base);
    let value, bound = bindGet(g, f, base);
    if cell || !bound || value.len < 2 || !plainRowElement(g, value.ty) { return false; }
    var path: u32[8] = [0; 8];
    path[0] = id;
    let _, ty, ok = resolveInlineProjectionChain(g, m, value.ty, path, 1);
    return ok && ty == wasmty::f32_;
}

recursive fn requiresFiniteF32(g: Generator&, m: const Module&, id: u32, binding: u32, depth: i64 = 0) -> bool {
    if id == 0 || depth >= 8 { return false; }
    let n = m.node(id);
    if n.tag == core::Tag.logical && n.op == core::Op.and_ {
        return requiresFiniteF32(g, m, n.a, binding, depth + 1) || requiresFiniteF32(g, m, n.b, binding, depth + 1);
    }
    let arg, _ = finitePredicateF32(g, m, id);
    return arg != 0 && localRef(m, arg) == binding;
}

// A finite maximum alone is insufficient: a comparison can discard NaN.
// Require finite operands, or a pure helper returning zero on guard failure.
fn scalePartsF32(g: Generator&, f: Fn&, m: const Module&, init: u32, parts: u32[8]&, count: i64&) -> bool {
    if init == 0 { return false; }
    if maxAbsTermsF32(g, m, init, parts, count) {
        for arg in parts[..count] {
            let binding = stableF32(g, f, m, arg);
            if binding == 0 || !isBoundedFiniteF32(lookupF32(f.finite_f32[..f.finite_f32_len], binding)) { return false; }
        }
        return true;
    }
    if m.node(init).tag != core::Tag.call { return false; }
    let ci = m.call(init);
    if ci.arguments.len == 0 || ci.arguments.len > parts.len { return false; }
    let target = recordAliasChain(g, g.resolve(m, ci.target));
    if !g.hasUnit(target.unit) { return false; }
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body || !body.is_function || body.runtime || body.exported || !coreCallTypeIsPure(tm, body.scheme.root, ci.arguments.len) ||
        tm.bodyParameters(body).len != ci.arguments.len { return false; }
    let root = forwardingRoot(tm, body.root);
    let tag = tm.node(root).tag;
    if tag != core::Tag.block_ && tag != core::Tag.suite { return false; }
    let items = tm.children(root);
    if items.len != 2 { return false; }
    let guard_node = tm.node(items[0]);
    if guard_node.tag != core::Tag.if_stmt || guard_node.c != 0 || tm.branchMerges(items[0]).len != 0 { return false; }
    let cond = tm.node(guard_node.a);
    let exit = tm.node(unwrapSingleBody(tm, guard_node.b));
    if cond.tag != core::Tag.scalar || cond.op != core::Op.not_ || exit.tag != core::Tag.return_ ||
        (exit.b != root && exit.b != body.root) || tm.node(exit.a).tag != core::Tag.constant || tm.typeOf(exit.a) != types::f32_type { return false; }
    let zero = literalF32(tm, exit.a);
    if !zero.ordered || magnitudeF32(zero) != 0 { return false; }
    count = 0;
    if !maxAbsTermsF32(g, tm, forwardingRoot(tm, items[1]), parts, count) { return false; }
    for i in 0..count {
        let binding = localRef(tm, parts[i]);
        if !requiresFiniteF32(g, tm, cond.a, binding) { return false; }
        var actual: u32 = 0;
        for param, at in tm.bodyParameters(body) {
            if param.binding == binding { actual = ci.arguments[at]; }
        }
        if !stableComponentF32(g, f, m, actual) { return false; }
        parts[i] = actual;
    }
    g.recordInlined(target.unit, target.binding);
    return true;
}

// The sum must cover every possible winner of the maximum. At least one
// ratio then equals +/-1 exactly, even for a subnormal scale.
fn scaledSquaresF32(g: Generator&, f: Fn&, m: const Module&, id: u32) -> bool {
    var terms: u32[8] = [0; 8];
    var count: i64 = 0;
    if !squareTermsF32(g, f, m, id, terms, count) { return false; }
    var scale: u32 = 0;
    for i in 0..count {
        let op_, a, b = primitiveF32(g, m, m.binding(terms[i]).initializer);
        if op_ != core::Op.div { return false; }
        let divisor = stableF32(g, f, m, b);
        if divisor == 0 || (i != 0 && scale != divisor) { return false; }
        scale = divisor;
        if !stableComponentF32(g, f, m, a) { return false; }
        terms[i] = a;
    }
    let r = lookupF32(f.finite_f32[..f.finite_f32_len], scale);
    if !isBoundedFiniteF32(r) || r.lo <= 0 { return false; }
    var parts: u32[8] = [0; 8];
    var size: i64 = 0;
    if !scalePartsF32(g, f, m, m.binding(scale).initializer, parts, size) { return false; }
    for part in parts[..size] {
        var found = false;
        for term in terms[..count] { if sameProjectionPath(m, part, term) { found = true; break; } }
        if !found { return false; }
    }
    return true;
}

fn refineF32(g: Generator&, f: Fn&, m: const Module&, id: u32, lo: i32, hi: i32) {
    let binding = stableF32(g, f, m, id);
    if binding == 0 { return; }
    let prev = lookupF32(f.finite_f32[..f.finite_f32_len], binding);
    var r = F32Range { max(prev.lo, lo), min(prev.hi, hi), true };
    var parts: u32[8] = [0; 8];
    var count: i64 = 0;
    let squares = squareTermsF32(g, f, m, m.binding(binding).initializer, parts, count);
    if squares { r.lo = max(0, r.lo); }
    if r.lo > r.hi { return; }
    if prev.ordered && r.lo == prev.lo && r.hi == prev.hi { return; }
    recordFiniteF32(g, f, binding, r);
    if count != 0 && isBoundedFiniteF32(r) {
        // Even in a mixed sum a component of magnitude 2^64 would
        // overflow its square. Only an all-square sum bounds every term.
        var limit = f32_one + 64;
        if squares {
            // Allow one power of two for rounding, including underflow.
            limit = min(limit, (max(1, r.hi) + f32_one + 1) / 2 + 1);
        }
        for part in parts[..count] {
            let old = lookupF32(f.finite_f32[..f.finite_f32_len], part);
            if old.ordered && magnitudeF32(old) <= limit { continue; }
            recordFiniteF32(g, f, part, F32Range { max(old.lo, -limit), min(old.hi, limit), true });
        }
    }
}
fn finitePredicateF32(g: Generator&, m: const Module&, id: u32) -> u32, i32 {
    if id == 0 || m.node(id).tag != core::Tag.call { return 0, 0; }
    let ci = m.call(id);
    if ci.arguments.len != 1 || m.typeOf(ci.arguments[0]) != types::f32_type { return 0, 0; }
    let target = recordAliasChain(g, g.resolve(m, ci.target));
    if !g.hasUnit(target.unit) { return 0, 0; }
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body || !body.is_function || body.runtime || tm.bodyParameters(body).len != 1 ||
        !coreCallTypeIsPure(tm, body.scheme.root, 1) { return 0, 0; }
    let test, a, k = primitiveF32(g, tm, forwardingRoot(tm, body.root));
    if test != core::Op.less_equal && test != core::Op.less { return 0, 0; }
    let unary, x, _ = primitiveF32(g, tm, a);
    if unary != core::Op.abs || localRef(tm, x) != tm.bodyParameters(body)[0].binding ||
        tm.node(k).tag != core::Tag.constant || tm.typeOf(k) != types::f32_type { return 0, 0; }
    let limit = literalF32(tm, k);
    if !isBoundedFiniteF32(limit) { return 0, 0; }
    g.recordInlined(target.unit, target.binding);
    return ci.arguments[0], limit.hi;
}

recursive fn guardF32(g: Generator&, f: Fn&, m: const Module&, id: u32, depth: i64 = 0, invert: bool = false) {
    if id == 0 || depth >= 12 || !activeF32(f) { return; }
    let n = m.node(id);
    if n.tag == core::Tag.scalar && n.op == core::Op.not_ {
        guardF32(g, f, m, n.a, depth + 1, !invert);
        return;
    }
    if n.tag == core::Tag.logical {
        if (!invert && n.op == core::Op.and_) || (invert && n.op == core::Op.or_) {
            // Visit the right side first on false OR: its finite test can
            // make the false edge of an earlier ordered comparison usable.
            if invert {
                guardF32(g, f, m, n.b, depth + 1, true);
                guardF32(g, f, m, n.a, depth + 1, true);
            } else {
                guardF32(g, f, m, n.a, depth + 1);
                guardF32(g, f, m, n.b, depth + 1);
            }
        }
        return;
    }
    var cmp, left, right = primitiveF32(g, m, id);
    if !invert && cmp == core::Op.none {
        let arg, high = finitePredicateF32(g, m, id);
        if arg != 0 { refineF32(g, f, m, arg, -high, high); }
        return;
    }
    if !isComparisonOp(cmp) || m.typeOf(left) != types::f32_type ||
        m.typeOf(right) != types::f32_type { return; }
    if m.node(left).tag == core::Tag.constant {
        let tmp = left;
        left = right;
        right = tmp;
        cmp = flipU8CmpOp(cmp);
    }
    if invert {
        if cmp != core::Op.equal && cmp != core::Op.not_equal &&
            !lookupF32(f.finite_f32[..f.finite_f32_len], stableF32(g, f, m, left)).ordered { return; }
        cmp = core::inverseIntegerComparison(cmp);
    }
    if m.node(right).tag != core::Tag.constant {
        if cmp == core::Op.equal && localRef(m, left) == localRef(m, right) {
            refineF32(g, f, m, left, -f32_inf, f32_inf);
        }
        return;
    }
    let c = literalF32(m, right);
    if !isBoundedFiniteF32(c) { return; }
    if c.lo == 0 && c.hi == 0 && (cmp == core::Op.not_equal || cmp == core::Op.greater) {
        let b = stableF32(g, f, m, left);
        if b != 0 {
            var parts: u32[8] = [0; 8];
            var count: i64 = 0;
            if scalePartsF32(g, f, m, m.binding(b).initializer, parts, count) {
                refineF32(g, f, m, left, 1, f32_limit);
                return;
            }
        }
    }
    if cmp == core::Op.less || cmp == core::Op.less_equal {
        let unary, x, _ = primitiveF32(g, m, left);
        if unary == core::Op.abs { refineF32(g, f, m, x, -c.hi, c.hi); return; }
        var high = c.hi;
        if high == 0 && cmp == core::Op.less { high = -1; }
        refineF32(g, f, m, left, -f32_inf, high);
    } else if cmp == core::Op.greater || cmp == core::Op.greater_equal {
        var low = c.lo;
        if low == 0 && cmp == core::Op.greater { low = 1; }
        refineF32(g, f, m, left, low, f32_inf);
    } else if cmp == core::Op.equal {
        refineF32(g, f, m, left, c.lo, c.hi);
    }
}
fn isCoreScalar(m: const Module&, id: u32) -> bool {
    if id == 0 { return false; }
    let ty = m.typeOf(id);
    if squid_check_storage_types::isDomain(m.types, ty) { return true; }
    let tag = m.types.node(ty).tag;
    return types::isNumeric(tag) || tag == types::Tag.boolean;
}

// A scalar literal can stay as a typed operand until its consumer needs it.
fn canonicalizeF64StackAlways(g: Generator&, f: const Fn&) {
    let tmp = local(g, f, VT_f64);
    ltee(g, tmp);
    f64Const(g, 0, 0x7ff80000);
    lget(g, tmp);
    lget(g, tmp);
    op(g, OP_f64_eq);
    op(g, OP_select);
}
recursive fn canonicalizeF64Stack(g: Generator&, f: const Fn&) {
    if !g.s.float_bits_observable { return; }
    canonicalizeF64StackAlways(g, f);
}
fn maskU8(g: Generator&) {
    i32Const(g, 255);
    op(g, OP_i32_and);
}
fn maskU16(g: Generator&) {
    i32Const(g, 65535);
    op(g, OP_i32_and);
}
fn extendI8(g: Generator&) {
    op(g, OP_i32_extend8_s);
}
fn extendI16(g: Generator&) {
    op(g, OP_i32_extend16_s);
}
fn normalizeNarrow(g: Generator&, tag: wasmty::Tag) {
    match tag {
        u8_ => { maskU8(g); },
        i8_ => { extendI8(g); },
        u16_ => { maskU16(g); },
        i16_ => { extendI16(g); },
        _ => {},
    }
}
fn signedAbs(g: Generator&, f: const Fn&, wide: bool) {
    let value = local(g, f, if wide { VT_i64 } else { VT_i32 });
    lset(g, value);
    if wide { i64Const(g, 0); } else { i32Const(g, 0); }
    lget(g, value);
    op(g, if wide { OP_i64_sub } else { OP_i32_sub });
    lget(g, value);
    lget(g, value);
    if wide { i64Const(g, 0); } else { i32Const(g, 0); }
    op(g, if wide { OP_i64_lt_s } else { OP_i32_lt_s });
    op(g, OP_select);
}
fn scalarI64(g: Generator&, f: const Fn&, operation: Op, signed: bool, id: u32) -> Error {
    var code: u8 = 0;
    match operation {
        add => { code = OP_i64_add; },
        sub => { code = OP_i64_sub; },
        mul => { code = OP_i64_mul; },
        equal => { code = OP_i64_eq; },
        not_equal => { code = OP_i64_ne; },
        bit_and => { code = OP_i64_and; },
        bit_or => { code = OP_i64_or; },
        bit_xor => { code = OP_i64_xor; },
        shift_left => { code = OP_i64_shl; },
        rotl => { code = OP_i64_rotl; },
        rotr => { code = OP_i64_rotr; },
        from_bits => { code = OP_f64_reinterpret_i64; },
        div => { code = if signed { OP_i64_div_s } else { OP_i64_div_u }; },
        rem => { code = if signed { OP_i64_rem_s } else { OP_i64_rem_u }; },
        less => { code = if signed { OP_i64_lt_s } else { OP_i64_lt_u }; },
        less_equal => { code = if signed { OP_i64_le_s } else { OP_i64_le_u }; },
        greater => { code = if signed { OP_i64_gt_s } else { OP_i64_gt_u }; },
        greater_equal => { code = if signed { OP_i64_ge_s } else { OP_i64_ge_u }; },
        shift_right => { code = if signed { OP_i64_shr_s } else { OP_i64_shr_u }; },
        bit_not => { i64Const(g, -1); code = OP_i64_xor; },
        neg => {
            let value = local(g, f, VT_i64);
            lset(g, value);
            i64Const(g, 0);
            lget(g, value);
            code = OP_i64_sub;
        },
        abs => {
            if signed { signedAbs(g, f, true); }
            return Error.none;
        },
        mul_wide => {
            let bv = local(g, f, VT_i64);
            let av = local(g, f, VT_i64);
            lset(g, bv);
            lset(g, av);
            // Push lo first, then hi on top so `pop` unpacks (lo, hi).
            lget(g, av);
            lget(g, bv);
            op(g, OP_i64_mul);
            let b_lo = local(g, f, VT_i64);
            let b_hi = local(g, f, VT_i64);
            lget(g, bv);
            i64Const(g, 0xffffffff);
            op(g, OP_i64_and);
            lset(g, b_lo);
            lget(g, bv);
            i64Const(g, 32);
            op(g, OP_i64_shr_u);
            lset(g, b_hi);
            emitMulHi64(g, f, av, b_lo as u64, b_hi as u64, true);
            return Error.none;
        },
        _ => { return g.fail(g.units[f.unit - 1], id, "unsupported 64-bit integer operation"); },
    }
    op(g, code);
    return Error.none;
}
fn scalarF64(g: Generator&, f: const Fn&, operation: Op, id: u32, canonicalize: bool = true) -> Error {
    var code: u8 = 0;
    match operation {
        add => { code = OP_f64_add; },
        sub => { code = OP_f64_sub; },
        mul => { code = OP_f64_mul; },
        div => { code = OP_f64_div; },
        abs => { code = OP_f64_abs; },
        neg => { code = OP_f64_neg; },
        sqrt => { code = OP_f64_sqrt; },
        floor => { code = OP_f64_floor; },
        ceil => { code = OP_f64_ceil; },
        trunc => { code = OP_f64_trunc; },
        equal => { code = OP_f64_eq; },
        not_equal => { code = OP_f64_ne; },
        less => { code = OP_f64_lt; },
        less_equal => { code = OP_f64_le; },
        greater => { code = OP_f64_gt; },
        greater_equal => { code = OP_f64_ge; },
        min => { code = OP_f64_min; },
        max => { code = OP_f64_max; },
        bits => {
            if g.s.float_bits_canon_at_bits { canonicalizeF64StackAlways(g, f); }
            code = OP_i64_reinterpret_f64;
        },
        _ => { return g.fail(g.units[f.unit - 1], id, "unsupported F64 operation"); },
    }
    op(g, code);
    if canonicalize && (isCanonicalF32Op(operation) || operation == core::Op.min || operation == core::Op.max) { canonicalizeF64Stack(g, f); }
    return Error.none;
}
fn convertScalar(g: Generator&, f: const Fn&, input: Ty, output: Ty, id: u32, elide_narrow: bool = false) -> Error {
    if input == output { return Error.none; }
    let src = tagOf(g, input);
    let dst = tagOf(g, output);
    if !isScalarTag(src) || !isScalarTag(dst) {
        return g.fail(g.units[f.unit - 1], id, "conversion requires concrete numeric types");
    }
    let src_float = src == wasmty::Tag.f32_ || src == wasmty::Tag.f64_;
    let dst_float = dst == wasmty::Tag.f32_ || dst == wasmty::Tag.f64_;
    let src_wide = src == wasmty::Tag.i64_ || src == wasmty::Tag.u64_;
    let dst_wide = dst == wasmty::Tag.i64_ || dst == wasmty::Tag.u64_;
    let src_signed = src == wasmty::Tag.i8_ || src == wasmty::Tag.i16_ || src == wasmty::Tag.i32_ || src == wasmty::Tag.i64_;
    let dst_signed = dst == wasmty::Tag.i8_ || dst == wasmty::Tag.i16_ || dst == wasmty::Tag.i32_ || dst == wasmty::Tag.i64_;
    if src_float && dst_float {
        if dst == wasmty::Tag.f64_ {
            op(g, OP_f64_promote_f32);
            canonicalizeF64Stack(g, f);
        } else {
            op(g, OP_f32_demote_f64);
            canonicalizeF32Stack(g, f);
        }
    } else if src_float {
        // 0..7 are trunc_sat: result width, input width, then signedness.
        var subop: u32 = 0;
        if dst_wide { subop += 4; }
        if src == wasmty::Tag.f64_ { subop += 2; }
        if !dst_signed { subop += 1; }
        op(g, OP_prefix_fc);
        uleb(g, subop);
        if dst == wasmty::Tag.u8_ || dst == wasmty::Tag.u16_ {
            let max_u: u32 = if dst == wasmty::Tag.u8_ { 255 } else { 65535 };
            let value = local32(g, f);
            ltee(g, value);
            i32Const(g, max_u);
            lget(g, value);
            i32Const(g, max_u);
            op(g, OP_i32_le_u);
            op(g, OP_select);
        } else if dst == wasmty::Tag.i8_ || dst == wasmty::Tag.i16_ {
            let min_s: u32 = if dst == wasmty::Tag.i8_ { 0xffffff80 } else { 0xffff8000 };
            let max_s: u32 = if dst == wasmty::Tag.i8_ { 127 } else { 32767 };
            let value = local32(g, f);
            ltee(g, value);
            i32Const(g, min_s);
            lget(g, value);
            i32Const(g, min_s);
            op(g, OP_i32_ge_s);
            op(g, OP_select);
            ltee(g, value);
            i32Const(g, max_s);
            lget(g, value);
            i32Const(g, max_s);
            op(g, OP_i32_le_s);
            op(g, OP_select);
        }
    } else if dst_float {
        var code = if dst == wasmty::Tag.f32_ { OP_f32_convert_i32_s } else { OP_f64_convert_i32_s };
        if src_wide { code += 2; }
        if !src_signed { code += 1; }
        op(g, code);
    } else {
        if src_wide && !dst_wide { op(g, OP_i32_wrap_i64); }
        if !src_wide && dst_wide { op(g, if src_signed { OP_i64_extend_i32_s } else { OP_i64_extend_i32_u }); }
        if !elide_narrow { normalizeNarrow(g, dst); }
    }
    return Error.none;
}

fn scalarOperand(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    if m.node(id).tag == core::Tag.constant && isCoreScalar(m, id) {
        let ty, error = typeOf(g, f, id);
        return Val { ty: ty }, error;
    }
    return expr(g, f, id);
}
fn pushScalarOperand(g: Generator&, f: const Fn&, id: u32, value: Val) {
    let is_c, clo, chi = g.types.domainIsConst(value.ty);
    if is_c {
        let cty = g.types.carrier(value.ty);
        if cty == wasmty::u64_ || cty == wasmty::i64_ {
            i64Const(g, ((clo as u64) | ((chi as u64) << 32)) as! i64);
        } else {
            i32Const(g, clo);
        }
        return;
    }
    if value.len != 0 || !isScalarTag(tagOf(g, value.ty)) { push(g, value); return; }
    let m .= g.units[f.unit - 1];
    reloc::operand(m.unit, id, g.s.code.len);
    let n = m.node(id);
    pushConstant(g, value.ty, n.a, n.b);
}
fn unwrapDomainWiden(m: const Module&, id: u32) -> u32 {
    if id == 0 { return 0; }
    let n = m.node(id);
    if n.tag == core::Tag.scalar && n.op == core::Op.numeric_convert && n.b == 0 {
        return n.a;
    }
    return id;
}
fn exprIsNonNegSigned(g: const Generator&, f: const Fn&, m: const Module&, id: u32, val: Val) -> bool {
    if g.types.domainNonNeg(val.ty) { return true; }
    if id == 0 { return false; }
    let inner = unwrapDomainWiden(m, id);
    let inner_ty = m.typeOf(inner);
    if squid_check_storage_types::isIntDomain(m.types, inner_ty) {
        let ok, _, lo, _, sgn = squid_check_storage_types::intDomainBounds(m.types, inner_ty);
        if ok && (!sgn || (lo as! i64) >= 0) { return true; }
    }
    let b = localRef(m, inner);
    if b != 0 {
        let bv, found = bindGet(g, f, b);
        if found && g.types.domainNonNeg(bv.ty) { return true; }
    }
    return false;
}
fn u32OperandConstant(g: const Generator&, f: const Fn&, id: u32, value: Val, allow_folded: bool = false) -> ConstU32, bool {
    let is_c, clo, _ = g.types.domainIsConst(value.ty);
    if is_c {
        let cty = g.types.carrier(value.ty);
        if cty == wasmty::u32_ || cty == wasmty::i32_ || cty == wasmty::u8_ || cty == wasmty::i8_ || cty == wasmty::u16_ || cty == wasmty::i16_ {
            return ConstU32 { value: clo, unit: 0, node: 0 }, true;
        }
    }
    if value.len == 0 {
        let m .= g.units[f.unit - 1];
        return ConstU32 { value: m.node(id).a, unit: m.unit, node: id }, true;
    }
    return constU32(f, w(g, value, 0), allow_folded);
}
fn floorLog2U32(value: u32) -> u32 {
    var bits = value;
    var log: u32 = 0;
    while bits > 1 { bits >>= 1; log += 1; }
    return log;
}

// The rounded-up reciprocal at 32 + ceil(log2(d)) has an error strictly
// below 1/d for every U32 dividend. Subtract the implicit high word before
// multiplying, so both the reciprocal construction and product fit in u64.
fn reciprocalLow(d: u64, shift: u32) -> u64 {
    return (((((1 as u64) << shift) - d) << 32) + (d - 1)) / d;
}
fn emitReciprocalQuotient(g: Generator&, f: const Fn&, left_id: u32, left: Val, multiplier: u64, shift: u32, add: bool, runtime: bool) {
    pushScalarOperand(g, f, left_id, left);
    op(g, OP_i64_extend_i32_u);
    if runtime { lget(g, multiplier as u32); } else { i64Const(g, multiplier as i64); }
    op(g, OP_i64_mul);
    if add {
        i64Const(g, 32);
        op(g, OP_i64_shr_u);
        pushScalarOperand(g, f, left_id, left);
        op(g, OP_i64_extend_i32_u);
        op(g, OP_i64_add);
    }
    if runtime { lget(g, shift); } else { i64Const(g, shift); }
    op(g, OP_i64_shr_u);
    op(g, OP_i32_wrap_i64);
}

fn emitU32StrengthReduction(g: Generator&, f: Fn&, machine: Op, left_id: u32, left: Val, right_id: u32, right: Val) -> bool {
    if machine != core::Op.mul && machine != core::Op.div && machine != core::Op.rem { return false; }
    let rhs, rhs_known = u32OperandConstant(g, f, right_id, right, true);
    // A literal edit can enable a shift as well as remove one. Recheck
    // both decisions when a multiplier or divisor changes.
    if rhs_known { useConstU32(rhs); }
    if machine == core::Op.mul {
        var input = left;
        var input_id = left_id;
        var factor = rhs;
        if !rhs_known || (rhs.value != 0 && (rhs.value & (rhs.value - 1)) != 0) {
            let lhs, lhs_known = u32OperandConstant(g, f, left_id, left, true);
            if lhs_known { useConstU32(lhs); }
            if !lhs_known || (lhs.value != 0 && (lhs.value & (lhs.value - 1)) != 0) { return false; }
            factor = lhs;
            input = right;
            input_id = right_id;
        }
        if factor.value == 0 { i32Const(g, 0); }
        else {
            pushScalarOperand(g, f, input_id, input);
            if factor.value > 1 {
                i32Const(g, floorLog2U32(factor.value));
                op(g, OP_i32_shl);
            }
        }
        return true;
    }
    let remainder = machine == core::Op.rem;
    if rhs_known {
        let d = rhs.value;
        // Keep the native divide-by-zero instruction and its trap.
        if d == 0 { return false; }
        if d != 1 && (d & (d - 1)) != 0 && wasm::singleShotEnabled() {
            return false;
        }
        if d == 1 {
            if remainder { i32Const(g, 0); } else { pushScalarOperand(g, f, left_id, left); }
            return true;
        }
        let log = floorLog2U32(d);
        if (d & (d - 1)) == 0 {
            pushScalarOperand(g, f, left_id, left);
            if remainder { i32Const(g, d - 1); op(g, OP_i32_and); }
            else { i32Const(g, log); op(g, OP_i32_shr_u); }
            return true;
        }
        if remainder && left.len == 1 {
            let lhs_loc = w(g, left, 0);
            for at in 0..f.loop_reciprocals_len {
                let rec = f.loop_reciprocals[at];
                if rec.divisor == 0xffffffff && rec.multiplier == d && rec.iv_rem != 0xffffffff && rec.iv_local == lhs_loc {
                    lget(g, rec.iv_rem);
                    return true;
                }
            }
        }
        if remainder { pushScalarOperand(g, f, left_id, left); }
        let scale = (1 as u64) << (32 + log);
        let d64 = d as u64;
        let rounding = d64 - scale % d64;
        if rounding <= ((1 as u64) << log) {
            // This smaller reciprocal also has error below 1/d.
            emitReciprocalQuotient(g, f, left_id, left, scale / d64 + 1, 32 + log, false, false);
        } else {
            let shift = log + 1;
            emitReciprocalQuotient(g, f, left_id, left, reciprocalLow(d64, shift), shift, true, false);
        }
        if remainder { i32Const(g, d); op(g, OP_i32_mul); op(g, OP_i32_sub); }
        return true;
    }
    let divisor = w(g, right, 0);
    for at in 0..f.loop_reciprocals_len {
        let reciprocal = f.loop_reciprocals[at];
        if reciprocal.divisor != divisor { continue; }
        // Without an unconditional, trap-free prefix, defer a zero
        // divisor trap to the operation that actually executes.
        if reciprocal.check_at_use && !g.types.domainNonZero(right.ty) && findCheckedBound(f, 0xfffffffe, divisor) < 0 {
            lget(g, divisor);
            op(g, OP_i32_eqz);
            trap(g, f);
            recordCheckedBound(f, 0xfffffffe, divisor);
        }
        if remainder && reciprocal.iv_rem != 0xffffffff && left.len == 1 && w(g, left, 0) == reciprocal.iv_local {
            lget(g, reciprocal.iv_rem);
            return true;
        }
        if remainder { pushScalarOperand(g, f, left_id, left); }
        emitReciprocalQuotient(g, f, left_id, left, reciprocal.multiplier, reciprocal.shift, true, true);
        if remainder { lget(g, divisor); op(g, OP_i32_mul); op(g, OP_i32_sub); }
        return true;
    }
    return false;
}

fn floorLog2U64(value: u64) -> u64 {
    var bits = value;
    var log: u64 = 0;
    while bits > 1 { bits >>= 1; log += 1; }
    return log;
}
fn u64OperandConstant(g: const Generator&, f: const Fn&, id: u32, value: Val, allow_folded: bool = false) -> ConstU64, bool {
    let is_c, clo, chi = g.types.domainIsConst(value.ty);
    if is_c {
        let cty = g.types.carrier(value.ty);
        if cty == wasmty::u64_ || cty == wasmty::i64_ {
            return ConstU64 { value: (clo as u64) | ((chi as u64) << 32), unit: 0, node: 0 }, true;
        }
    }
    if value.len == 0 {
        let m .= g.units[f.unit - 1];
        let n = m.node(id);
        return ConstU64 { value: (n.a as u64) | ((n.b as u64) << 32), unit: m.unit, node: id }, true;
    }
    return constU64(f, w(g, value, 0), allow_folded);
}
// Exact Granlund-Montgomery 64-bit unsigned division parameters for non-pow2 d >= 2.
// Returns (multiplier, shift, add):
//   if !add: q = mulhi64(x, m) >> shift
//   if  add: t = mulhi64(x, m); q = (((x - t) >> 1) + t) >> shift
fn u64DivParams(d: u64) -> u64, u64, bool {
    let log = floorLog2U64(d);
    var rem: u64 = (1 as u64) << log;
    var q_log: u64 = 0;
    for _ in 0..64 {
        let carry = rem >> 63;
        let rem2 = rem << 1;
        q_log <<= 1;
        if carry != 0 || rem2 >= d {
            rem = rem2 - d;
            q_log |= 1;
        } else {
            rem = rem2;
        }
    }
    let rounding = d - rem;
    if rounding <= ((1 as u64) << log) {
        return q_log + 1, log, false;
    }
    var rem_a: u64 = 0;
    if log == 63 { rem_a = (0 as u64) - d; } else { rem_a = ((1 as u64) << (log + 1)) - d; }
    var m_low: u64 = 0;
    for _ in 0..64 {
        let carry = rem_a >> 63;
        let rem2 = rem_a << 1;
        m_low <<= 1;
        if carry != 0 || rem2 >= d {
            rem_a = rem2 - d;
            m_low |= 1;
        } else {
            rem_a = rem2;
        }
    }
    return m_low + 1, log, true;
}
// Pushes upper 64 bits of (xv * ((m_hi << 32) | m_lo)) onto the stack.
// When `runtime` is true, `m_lo_arg`/`m_hi_arg` are VT_i64 local indices holding 32-bit halves;
// otherwise they are 32-bit half constants.
fn emitMulHi64(g: Generator&, f: const Fn&, xv: u32, m_lo_arg: u64, m_hi_arg: u64, runtime: bool) {
    if !runtime && m_hi_arg == 0 {
        // Form 2 (`m_hi == 0`): matches wtime-aot `try_fold_schoolbook_mul_hi_u` Form 2 -> `mul r64`.
        let x_lo = local(g, f, VT_i64);
        let x_hi = local(g, f, VT_i64);
        let p2 = local(g, f, VT_i64);
        lget(g, xv);
        i64Const(g, 0xffffffff);
        op(g, OP_i64_and);
        lset(g, x_lo);
        lget(g, xv);
        i64Const(g, 32);
        op(g, OP_i64_shr_u);
        lset(g, x_hi);
        lget(g, x_hi);
        i64Const(g, m_lo_arg as! i64);
        op(g, OP_i64_mul);
        lset(g, p2);
        lget(g, x_lo);
        i64Const(g, m_lo_arg as! i64);
        op(g, OP_i64_mul);
        i64Const(g, 32);
        op(g, OP_i64_shr_u);
        lget(g, p2);
        i64Const(g, 0xffffffff);
        op(g, OP_i64_and);
        op(g, OP_i64_add);
        i64Const(g, 32);
        op(g, OP_i64_shr_u);
        lget(g, p2);
        i64Const(g, 32);
        op(g, OP_i64_shr_u);
        op(g, OP_i64_add);
        return;
    }
    let x_lo = local(g, f, VT_i64);
    let x_hi = local(g, f, VT_i64);
    let p1 = local(g, f, VT_i64);
    let p2 = local(g, f, VT_i64);
    lget(g, xv);
    i64Const(g, 0xffffffff);
    op(g, OP_i64_and);
    lset(g, x_lo);
    lget(g, xv);
    i64Const(g, 32);
    op(g, OP_i64_shr_u);
    lset(g, x_hi);
    // p1 = x_lo * m_hi
    lget(g, x_lo);
    if runtime { lget(g, m_hi_arg as u32); } else { i64Const(g, m_hi_arg as! i64); }
    op(g, OP_i64_mul);
    lset(g, p1);
    // p2 = x_hi * m_lo
    lget(g, x_hi);
    if runtime { lget(g, m_lo_arg as u32); } else { i64Const(g, m_lo_arg as! i64); }
    op(g, OP_i64_mul);
    lset(g, p2);
    // mid = ((x_lo * m_lo) >> 32) + (p1 & 0xffffffff) + (p2 & 0xffffffff)
    lget(g, x_lo);
    if runtime { lget(g, m_lo_arg as u32); } else { i64Const(g, m_lo_arg as! i64); }
    op(g, OP_i64_mul);
    i64Const(g, 32);
    op(g, OP_i64_shr_u);
    lget(g, p1);
    i64Const(g, 0xffffffff);
    op(g, OP_i64_and);
    op(g, OP_i64_add);
    lget(g, p2);
    i64Const(g, 0xffffffff);
    op(g, OP_i64_and);
    op(g, OP_i64_add);
    i64Const(g, 32);
    op(g, OP_i64_shr_u);
    // + (p1 >> 32) + (p2 >> 32) + (x_hi * m_hi)
    lget(g, p1);
    i64Const(g, 32);
    op(g, OP_i64_shr_u);
    op(g, OP_i64_add);
    lget(g, p2);
    i64Const(g, 32);
    op(g, OP_i64_shr_u);
    op(g, OP_i64_add);
    lget(g, x_hi);
    if runtime { lget(g, m_hi_arg as u32); } else { i64Const(g, m_hi_arg as! i64); }
    op(g, OP_i64_mul);
    op(g, OP_i64_add);
}
fn emitU64StrengthReduction(g: Generator&, f: Fn&, machine: Op, left_id: u32, left: Val, right_id: u32, right: Val) -> bool {
    if machine != core::Op.mul && machine != core::Op.div && machine != core::Op.rem { return false; }
    let rhs, rhs_known = u64OperandConstant(g, f, right_id, right, true);
    if machine == core::Op.mul {
        var input = left;
        var input_id = left_id;
        var factor = rhs;
        if !rhs_known || (rhs.value != 0 && (rhs.value & (rhs.value - 1)) != 0) {
            let lhs, lhs_known = u64OperandConstant(g, f, left_id, left, true);
            if !lhs_known || (lhs.value != 0 && (lhs.value & (lhs.value - 1)) != 0) { return false; }
            factor = lhs;
            input = right;
            input_id = right_id;
        }
        useConstU64(factor);
        if factor.value == 0 { i64Const(g, 0); }
        else {
            pushScalarOperand(g, f, input_id, input);
            if factor.value > 1 {
                i64Const(g, floorLog2U64(factor.value) as! i64);
                op(g, OP_i64_shl);
            }
        }
        return true;
    }
    let remainder = machine == core::Op.rem;
    if rhs_known {
        let d = rhs.value;
        if d == 0 { return false; }
        if d != 1 && (d & (d - 1)) != 0 && wasm::singleShotEnabled() {
            return false;
        }
        useConstU64(rhs);
        if d == 1 {
            if remainder { i64Const(g, 0); } else { pushScalarOperand(g, f, left_id, left); }
            return true;
        }
        if (d & (d - 1)) == 0 {
            pushScalarOperand(g, f, left_id, left);
            if remainder {
                i64Const(g, (d - 1) as! i64);
                op(g, OP_i64_and);
            } else {
                i64Const(g, floorLog2U64(d) as! i64);
                op(g, OP_i64_shr_u);
            }
            return true;
        }
        // Non-power-of-two 64-bit constant divisors: exact Granlund-Montgomery
        // reciprocal multiply (`emitMulHi64`). wtime-aot folds this schoolbook
        // mulhi64 pattern into a single native `mul r64` (`MulHiU`).
        let mult, sh, add = u64DivParams(d);
        let m_lo = mult & 0xffffffff;
        let m_hi = mult >> 32;
        let xv = local(g, f, VT_i64);
        pushScalarOperand(g, f, left_id, left);
        lset(g, xv);
        if !add {
            emitMulHi64(g, f, xv, m_lo, m_hi, false);
            if sh != 0 {
                i64Const(g, sh as! i64);
                op(g, OP_i64_shr_u);
            }
        } else {
            let t = local(g, f, VT_i64);
            emitMulHi64(g, f, xv, m_lo, m_hi, false);
            lset(g, t);
            lget(g, xv);
            lget(g, t);
            op(g, OP_i64_sub);
            i64Const(g, 1);
            op(g, OP_i64_shr_u);
            lget(g, t);
            op(g, OP_i64_add);
            if sh != 0 {
                i64Const(g, sh as! i64);
                op(g, OP_i64_shr_u);
            }
        }
        if remainder {
            i64Const(g, d as! i64);
            op(g, OP_i64_mul);
            let prod = local(g, f, VT_i64);
            lset(g, prod);
            lget(g, xv);
            lget(g, prod);
            op(g, OP_i64_sub);
        }
        return true;
    }
    if f.loop_reciprocals_u64_len > 0 && right.len == 1 {
        let d_loc = w(g, right, 0);
        let ext_u32, has_ext = findExtU32U64(f, d_loc);
        for at in 0..f.loop_reciprocals_u64_len {
            let rec = f.loop_reciprocals_u64[at];
            let matched = (!rec.from_u32 && rec.divisor == d_loc) ||
                (rec.from_u32 && has_ext && rec.divisor == ext_u32);
            if !matched { continue; }
            if rec.check_at_use && !g.types.domainNonZero(right.ty) {
                lget(g, d_loc);
                op(g, OP_i64_eqz);
                trap(g, f);
            }
            let xv = local(g, f, VT_i64);
            pushScalarOperand(g, f, left_id, left);
            lset(g, xv);
            let t = local(g, f, VT_i64);
            emitMulHi64(g, f, xv, rec.m_lo as u64, rec.m_hi as u64, true);
            lset(g, t);
            lget(g, xv);
            lget(g, t);
            op(g, OP_i64_sub);
            lget(g, rec.sh1);
            op(g, OP_i64_shr_u);
            lget(g, t);
            op(g, OP_i64_add);
            lget(g, rec.sh2);
            op(g, OP_i64_shr_u);
            if remainder {
                lget(g, d_loc);
                op(g, OP_i64_mul);
                let prod = local(g, f, VT_i64);
                lset(g, prod);
                lget(g, xv);
                lget(g, prod);
                op(g, OP_i64_sub);
            }
            return true;
        }
    }
    return false;
}

fn foldConstU32Op(machine: Op, a: u32, b: u32) -> u32, bool {
    match machine {
        add => { return a + b, a <= 0xffffffff - b; },
        sub => { return a - b, a >= b; },
        mul => { return a * b, b == 0 || a <= 0xffffffff / b; },
        div => { if b == 0 { return 0, false; } return a / b, true; },
        rem => { if b == 0 { return 0, false; } return a % b, true; },
        bit_and => { return a & b, true; },
        bit_or => { return a | b, true; },
        bit_xor => { return a ^ b, true; },
        min => { if a < b { return a, true; } return b, true; },
        shift_left => { return a << (b & 31), a <= (0xffffffff >> (b & 31)); },
        shift_right => { return a >> (b & 31), true; },
        _ => { return 0, false; },
    }
}
fn foldConstU64Op(machine: Op, a: u64, b: u64) -> u64, bool {
    match machine {
        add => { return a + b, true; },
        sub => { return a - b, true; },
        mul => { return a * b, true; },
        div => { if b == 0 { return 0, false; } return a / b, true; },
        rem => { if b == 0 { return 0, false; } return a % b, true; },
        bit_and => { return a & b, true; },
        bit_or => { return a | b, true; },
        bit_xor => { return a ^ b, true; },
        shift_left => { return a << (b & 63), true; },
        shift_right => { return a >> (b & 63), true; },
        _ => { return 0, false; },
    }
}
// Unsigned bounds belong to the scalar definition, independent of later
// changes to the owner from which it was loaded.
fn maskUpper(f: const Fn&, loc: u32) -> u32 {
    let cm = findCheckedMask(f, loc);
    if cm >= 0 && f.checked_masks[cm].has_const { return f.checked_masks[cm].max_const; }
    return 0xffffffff;
}
// Probing a range must leave literals patchable. Commit a dependency
// only when the chosen bound needs more than the existing range proof.
fn peekScalarUpper(f: const Fn&, loc: u32) -> u32 {
    let c, known = constU32(f, loc, true);
    if known { return c.value; }
    return maskUpper(f, loc);
}
fn useScalarUpper(f: const Fn&, loc: u32, limit: u32) {
    let _ = scalarAtMost(f, loc, limit);
}
fn scalarAtMost(f: const Fn&, loc: u32, limit: u32) -> bool {
    if maskUpper(f, loc) <= limit { return true; }
    let c, known = constU32(f, loc, true);
    if !known || c.value > limit { return false; }
    useConstU32(c);
    return true;
}
fn recordFoldedU32(g: const Generator&, f: Fn&, machine: Op, left_id: u32, left: Val, right_id: u32, right: Val, out_local: u32) {
    let m .= g.units[f.unit - 1];
    let la, lak = u32OperandConstant(g, f, left_id, left, true);
    let ra, rak = u32OperandConstant(g, f, right_id, right, true);
    // Two known operands have already gone through the exact fold.
    // Reaching this point means wrap, a trap, or too many dependencies.
    if lak && rak {
        recordConstU32(f, out_local, 0, 0xffffffff, 0);
        return;
    }
    // A bound must describe the unsigned result even when a dynamic
    // operand is at its maximum. Do not infer arithmetic through wrap.
    if f.checked_masks_len < max_scalar_masks && (lak || left.len == 1) && (rak || right.len == 1) {
        let a = if lak { la.value } else { maskUpper(f, w(g, left, 0)) };
        let b = if rak { ra.value } else { maskUpper(f, w(g, right, 0)) };
        var upper: u32 = 0xffffffff;
        var need_left = lak;
        var need_right = rak;
        match machine {
            add => { if a <= 0xffffffff - b { upper = a + b; } },
            sub => {
                var no_wrap = lak && b <= a;
                if left.len == 1 && a < maskUpper(f, out_local) {
                    let lhs = w(g, left, 0);
                    if right.len == 1 {
                        let rhs = w(g, right, 0);
                        if provesUnsignedLe(f, rhs, lhs) || findCheckedBound(f, rhs, lhs) >= 0 {
                            no_wrap = true;
                            need_right = false;
                        }
                    }
                    if !no_wrap && rak && (b == 0 || findCheckedGeConst(f, lhs, b)) { no_wrap = true; }
                }
                if no_wrap { upper = a; }
            },
            mul => {
                if b == 0 || a <= 0xffffffff / b { upper = a * b; }
                if b == 0 { need_left = false; }
                if a == 0 { need_right = false; }
            },
            shift_left, shift_right => {
                if a == 0 { upper = 0; need_right = false; }
                else if rak && machine == core::Op.shift_right { upper = a >> (b & 31); }
                else if rak && a <= (0xffffffff >> (b & 31)) { upper = a << (b & 31); }
            },
            // The unsigned division itself traps for zero. Every
            // quotient that reaches the next instruction is at most a.
            div => {
                if rak && b != 0 { upper = a / b; }
                else if !rak { upper = a; }
                if upper == a { need_right = false; }
            },
            rem => {
                if rak && b != 0 {
                    upper = b - 1;
                    if a <= upper { upper = a; need_right = false; }
                }
            },
            bit_and, min => {
                upper = min(a, b);
                need_left = lak && a < b;
                need_right = rak && b < a;
            },
            _ => {},
        }
        if upper != 0xffffffff && upper < maskUpper(f, out_local) {
            if need_left { useConstU32(la); }
            if need_right { useConstU32(ra); }
            if machine == core::Op.bit_and && (right.len == 1 || left.len == 1) {
                let bound = if right.len == 1 { w(g, right, 0) } else { w(g, left, 0) };
                recordCheckedMask(f, out_local, bound, upper, true);
            } else {
                recordCheckedMask(f, out_local, 0xffffffff, upper, true);
            }
        } else if machine == core::Op.bit_and && right.len == 1 {
            recordCheckedMask(f, out_local, w(g, right, 0), 0, false);
        }
    }
    let la_c = m.node(left_id).tag == core::Tag.constant || (left.len == 1 && isAnyConstU32(f, w(g, left, 0)));
    let ra_c = m.node(right_id).tag == core::Tag.constant || (right.len == 1 && isAnyConstU32(f, w(g, right, 0)));
    if la_c && ra_c { recordConstU32(f, out_local, 0, 0xffffffff, 0); }
}
fn recordFoldedU64(g: const Generator&, f: Fn&, machine: Op, left_id: u32, left: Val, right_id: u32, right: Val, out_local: u32) {
    let m .= g.units[f.unit - 1];
    let la, lak = u64OperandConstant(g, f, left_id, left, true);
    let ra, rak = u64OperandConstant(g, f, right_id, right, true);
    if lak && rak {
        let folded, ok = foldConstU64Op(machine, la.value, ra.value);
        var origins = FoldOrigins {};
        if ok && mergeConstOrigins(origins, la.unit, la.node, la.folded) &&
            mergeConstOrigins(origins, ra.unit, ra.node, ra.folded) {
            recordConstU64(f, out_local, folded, 0, 0, origins);
            return;
        }
    }
    let la_c = m.node(left_id).tag == core::Tag.constant || (left.len == 1 && isAnyConstU64(f, w(g, left, 0)));
    let ra_c = m.node(right_id).tag == core::Tag.constant || (right.len == 1 && isAnyConstU64(f, w(g, right, 0)));
    if la_c && ra_c { recordConstU64(f, out_local, 0, 0xffffffff, 0); }
}

// A scalar at i+k occupies one lane. Derive the bound at the add,
// while its literal origins are still available to the patcher.
fn recordWindowOffset(f: Fn&, result: u32, index: u32, offset: ConstU32) {
    for at in 0..f.checked_simd_len {
        let span = f.checked_simd[at];
        if span.idx_local != index { continue; }
        useConstU32(offset);
        if span.slot == 0xffffffff && span.base_local == 0xffffffff &&
            span.min_delta <= 0 && (offset.value as i32) < span.max_end_delta {
            recordCheckedBound(f, result, span.generation);
        }
    }
}

// A second emission of a nested loop can still see bindings from the
// first copy during discovery. bindPut appends a fresh value on rebind.
// Only reuse the precomputed result if every leaf still predates it.
recursive fn sameInvariantInputs(g: const Generator&, f: const Fn&, m: const Module&, id: u32, limit: u32) -> bool {
    let n = m.node(id);
    if n.tag == core::Tag.constant { return true; }
    if n.tag == core::Tag.reference && !isLocalOrParamRef(m, id) { return true; }
    if n.tag == core::Tag.scalar {
        return sameInvariantInputs(g, f, m, n.a, limit) && sameInvariantInputs(g, f, m, n.b, limit);
    }
    let b = localRef(m, if n.tag == core::Tag.project { n.a } else { id });
    let at, found = squid_support_intmap::get(g.s.map_pool, f.bindings, b);
    return found && at < limit;
}

recursive fn scalar(g: Generator&, f: Fn&, id: u32, elide_nan: bool = false, stack_result: bool = false, elide_narrow: bool = false) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    if !stack_result {
        for at in 0..f.invariants_len {
            let item = f.invariants[at];
            if item.const_unit == 0 && item.node == id && item.serial == f.serial &&
                sameInvariantInputs(g, f, m, id, item.bindings_end) { return item.value, Error.none; }
        }
    }
    // Peephole-elide NaN canonicalization on direct F32/F64 operands ONLY when this
    // operation itself canonicalizes or ignores NaN payloads (arithmetic/rounding,
    // float comparisons, float->int trunc_sat / float->float conversions), or for
    // unary `neg`/`abs` when its own consumer already ignores NaN payloads/signs.
    let transparent_unary = elide_nan && (n.op == core::Op.neg || n.op == core::Op.abs) && isFloatCoreExpr(g, f, m, n.a);
    let scalar_children = (isCanonicalF32Consumer(n.op) && isFloatCoreExpr(g, f, m, n.a)) || transparent_unary;
    let vector_children = (isCanonicalF32Consumer(n.op) || canonicalV128Producer(n.op) ||
        (elide_nan && (n.op == core::Op.neg || n.op == core::Op.abs))) && (isF32x4CoreExpr(m, n.a) || isF64x2CoreExpr(m, n.a));
    var op_arg_mask: u32 = 0;
    if !scalar_children && !vector_children && n.c == 1 && g.s.float_bits_observable {
        let op_t, has_op_t = nanScalarOpTarget(g, f, m, id, true);
        if has_op_t {
            let arity: i64 = if n.b != 0 { 2 } else { 1 };
            var fmask: u32 = 0;
            if isFloatCoreExpr(g, f, m, n.a) { fmask |= 1; }
            if n.b != 0 && isFloatCoreExpr(g, f, m, n.b) { fmask |= 2; }
            let always_m, ret_safe_m = calleeNanParamSummary(g, op_t, arity, fmask, 0);
            op_arg_mask = if elide_nan || f.defer_f32_nan { always_m | ret_safe_m } else { always_m };
        }
    }
    let elide_children = scalar_children || vector_children;
    if elide_children || (op_arg_mask & 1) != 0 { f.elide_f32_nan_node = n.a; }
    let left, error = scalarOperand(g, f, n.a);
    f.elide_f32_nan_node = 0;
    if error != Error.none { return left, error; }
    var has_right = false;
    var right = neverVal();
    if n.b != 0 {
        if elide_children || (op_arg_mask & 2) != 0 { f.elide_f32_nan_node = n.b; }
        var value = neverVal();
        var error = Error.none;
        if isScalarTag(tagOf(g, left.ty)) { value, error = scalarOperand(g, f, n.b); }
        else { value, error = expr(g, f, n.b); }
        f.elide_f32_nan_node = 0;
        if error != Error.none { return value, error; }
        has_right = true;
        right = value;
    }
    var tag = tagOf(g, left.ty);
    var operand_left = left;
    var operand_right = right;
    // Opaque wrappers of a scalar are erased at run time.
    if tag == wasmty::Tag.nominal {
        let inner, has_inner = scalarPayload(g, left);
        if has_inner {
            var dispatch = false;
            if n.c == 1 {
                let identity, has_identity = g.receiverIdentity(left.ty);
                assert(has_identity);
                let operator, has_operator = operatorOf(n.op);
                let target, has_target = g.dispatchTarget(m, identity, 0, operator);
                dispatch = has_target;
            }
            if !dispatch {
                operand_left = inner;
                if has_right {
                    let right_inner, has_right_inner = scalarPayload(g, right);
                    if has_right_inner { operand_right = right_inner; }
                }
                tag = tagOf(g, inner.ty);
            }
        }
    }
    if isScalarTag(tag) && operand_left.ty != left.ty {
        push(g, operand_left);
        if has_right { push(g, operand_right); }
        let emitted = scalarOp(g, f, n.op, operand_left.ty, id, !elide_nan);
        if emitted != Error.none { return neverVal(), emitted; }
        var result: Ty = 0;
        if n.c == 1 {
            if isComparisonOp(n.op) { result = wasmty::boolean; } else { result = left.ty; }
        } else {
            let lowered, error = typeOf(g, f, id);
            if error != Error.none { return neverVal(), error; }
            result = lowered;
        }
        return pop(g, f, result, id);
    }
    if n.c == 1 && !isScalarTag(tag) && tag != wasmty::Tag.tuple {
        // Operator dispatch: the operand type's associated operator member.
        let operator, has_operator = operatorOf(n.op);
        if !has_operator {
            g.failOpen(m, id);
            g.put(opName(n.op));
            g.put(" has no associated operator");
            return neverVal(), g.failClose();
        }
        let identity, has_identity = g.receiverIdentity(left.ty);
        if !has_identity {
            g.failOpen(m, id);
            g.put(opName(n.op));
            g.put(" on a ");
            g.put(wasmty::tagName(tag));
            return neverVal(), g.failClose();
        }
        let target, has_target = g.dispatchTarget(m, identity, 0, operator);
        if !has_target {
            g.failOpen(m, id);
            g.put("no ");
            g.put(opName(n.op));
            g.put(" operator for this type");
            return neverVal(), g.failClose();
        }
        var arguments = g.saveVals([left]);
        if has_right { arguments = g.saveVals([left, right]); }
        let callee, error = calleeOf(g, f, target, arguments, id);
        if error != Error.none { return neverVal(), error; }
        let rest, error = restType(g, f, callee, arguments.len, id);
        if error != Error.none { return neverVal(), error; }
        return callTarget(g, f, target, arguments, callee, rest, id, elide_nan);
    }
    var result: Ty = 0;
    if n.c == 1 && isScalarTag(tag) {
        // An operand narrowed by `if x == 4:` has a type that holds only 4.
        // The result can be any value of the carrier.
        if isComparisonOp(n.op) { result = wasmty::boolean; } else { result = g.types.carrier(left.ty); }
    } else {
        let lowered, error = typeOf(g, f, id);
        if error != Error.none { return neverVal(), error; }
        result = lowered;
    }
    if n.op == core::Op.i8x16_splat {
        pushScalarOperand(g, f, n.a, left);
        simdOp(g, SIMD_i8x16_splat);
        return popV128(g, f, result), Error.none;
    }
    if n.op == core::Op.i16x8_splat {
        pushScalarOperand(g, f, n.a, left);
        simdOp(g, SIMD_i16x8_splat);
        return popV128(g, f, result), Error.none;
    }
    if tag == wasmty::Tag.tuple {
        let selectors = laneSelectorOperand(n.op, n.a, n.b);
        return lanes(g, f, n.op, left, right, result, id, elide_nan, selectors);
    }
    // Machine operations take operands of one type; the checker should reject
    // a mix, so never emit one.
    let mixed_shift = has_right && (n.op == core::Op.shift_left || n.op == core::Op.shift_right) &&
        isIntegerTag(tagOf(g, left.ty)) && g.types.carrier(right.ty) == wasmty::u32_;
    if has_right && g.types.carrier(right.ty) != g.types.carrier(left.ty) && !mixed_shift {
        g.failOpenCode(m, id, squid_check_diagnostic_code::Code.type_mismatch);
        g.put(opName(n.op));
        g.put(" applied to a ");
        g.put(wasmty::tagName(tagOf(g, left.ty)));
        g.put(" and a ");
        g.put(wasmty::tagName(tagOf(g, right.ty)));
        return neverVal(), g.failClose();
    }
    var machine = n.op;
    if n.c == 1 {
        let member, error = scalarMember(g, f, m, left.ty, 0, n.op, id);
        if error != Error.none { return neverVal(), error; }
        machine = member;
    }
    var skip_nan = elide_nan;
    if !skip_nan && f.defer_f32_nan && (tagOf(g, left.ty) == wasmty::Tag.f32_ || tagOf(g, left.ty) == wasmty::Tag.f64_) && isCanonicalF32Op(machine) {
        skip_nan = true;
    }
    if !skip_nan && g.s.float_bits_observable && tag == wasmty::Tag.f32_ && isCanonicalF32Op(machine) {
        skip_nan = isBoundedFiniteF32(rangeF32(g, f, m, id));
    }
    // Strength-reduce exact IEEE-754 `2.0 * x` / `x * 2.0` to `x + x` (bit-identical for all F32 values).
    if tagOf(g, left.ty) == wasmty::Tag.f32_ && has_right && machine == core::Op.mul {
        let na = m.node(n.a);
        let nb = m.node(n.b);
        if na.tag == core::Tag.constant && na.a == 0x40000000 {
            reloc::unpatchableOperand(m.unit, n.a);
            pushScalarOperand(g, f, n.b, right);
            pushScalarOperand(g, f, n.b, right);
            let emitted = scalarOp(g, f, core::Op.add, left.ty, id, !skip_nan);
            if emitted != Error.none { return neverVal(), emitted; }
            return pop(g, f, result, id);
        }
        if nb.tag == core::Tag.constant && nb.a == 0x40000000 {
            reloc::unpatchableOperand(m.unit, n.b);
            pushScalarOperand(g, f, n.a, left);
            pushScalarOperand(g, f, n.a, left);
            let emitted = scalarOp(g, f, core::Op.add, left.ty, id, !skip_nan);
            if emitted != Error.none { return neverVal(), emitted; }
            return pop(g, f, result, id);
        }
    }
    let lcar = g.types.carrier(left.ty);
    let rcar = g.types.carrier(result);
    // Both operands have already been evaluated. Only the comparison is constant.
    if has_right && machine == core::Op.less_equal && lcar == wasmty::u32_ {
        let upper, known = u32OperandConstant(g, f, n.b, right, true);
        if known && upper.value == 0xffffffff {
            useConstU32(upper);
            i32Const(g, 1);
            if stack_result { return Val { ty: result }, Error.none; }
            return pop(g, f, result, id);
        }
    }
    // Zero-cost domain-to-carrier widening: elide redundant local copy and preserve singleton constants.
    if !has_right && machine == core::Op.numeric_convert && lcar == rcar && !stack_result && left.len == 1 {
        let is_c, clo, chi = g.types.domainIsConst(left.ty);
        if is_c {
            if rcar == wasmty::u32_ || rcar == wasmty::i32_ {
                recordConstU32(f, w(g, left, 0), clo);
            } else if rcar == wasmty::u64_ || rcar == wasmty::i64_ {
                recordConstU64(f, w(g, left, 0), (clo as u64) | ((chi as u64) << 32));
            }
        }
        recordDomainMask(g, f, left);
        return Val { ty: result, start: left.start, len: left.len }, Error.none;
    }
    // Fold after evaluating both operands. Every contributing literal
    // must be known to the incremental writer before replacing the op.
    if has_right && lcar == wasmty::u32_ && rcar == wasmty::u32_ {
        let a, ak = u32OperandConstant(g, f, n.a, left, true);
        let b, bk = u32OperandConstant(g, f, n.b, right, true);
        if ak && bk {
            let folded, ok = foldConstU32Op(machine, a.value, b.value);
            var origins = FoldOrigins {};
            if ok && mergeConstOrigins(origins, a.unit, a.node, a.folded) &&
                mergeConstOrigins(origins, b.unit, b.node, b.folded) {
                useConstU32(a);
                useConstU32(b);
                i32Const(g, folded);
                if stack_result { return Val { ty: result }, Error.none; }
                let out, err = pop(g, f, result, id);
                if err == Error.none {
                    let loc = w(g, out, 0);
                    recordConstU32(f, loc, folded, 0, 0, origins);
                    // The operands are already pinned. Keep the range
                    // even after the rolling constant table evicts it.
                    recordTighterConstMask(f, loc, folded);
                }
                return out, err;
            }
        }
    }
    if has_right && lcar == wasmty::u32_ &&
        emitU32StrengthReduction(g, f, machine, n.a, left, n.b, right) {
        let popped, perr = pop(g, f, result, id);
        if perr == Error.none && rcar == wasmty::u32_ {
            recordFoldedU32(g, f, machine, n.a, left, n.b, right, w(g, popped, 0));
        }
        return popped, perr;
    }
    if has_right && lcar == wasmty::u64_ &&
        emitU64StrengthReduction(g, f, machine, n.a, left, n.b, right) {
        let popped, perr = pop(g, f, result, id);
        if perr == Error.none && rcar == wasmty::u64_ {
            recordFoldedU64(g, f, machine, n.a, left, n.b, right, w(g, popped, 0));
        }
        return popped, perr;
    }
    // Non-negative signed I32/I64 domains can use unsigned div/rem/shr and strength reduction.
    if has_right && lcar == wasmty::i32_ && exprIsNonNegSigned(g, f, m, n.a, left) {
        if machine == core::Op.div || machine == core::Op.rem {
            let rc, rk = u32OperandConstant(g, f, n.b, right, true);
            if rk && (rc.value as! i32) > 0 && emitU32StrengthReduction(g, f, machine, n.a, left, n.b, right) {
                if stack_result { return Val { ty: result }, Error.none; }
                return pop(g, f, result, id);
            }
            if exprIsNonNegSigned(g, f, m, n.b, right) || (rk && (rc.value as! i32) > 0) {
                pushScalarOperand(g, f, n.a, left);
                pushScalarOperand(g, f, n.b, right);
                op(g, if machine == core::Op.div { OP_i32_div_u } else { OP_i32_rem_u });
                if stack_result { return Val { ty: result }, Error.none; }
                return pop(g, f, result, id);
            }
        } else if machine == core::Op.shift_right {
            pushScalarOperand(g, f, n.a, left);
            pushScalarOperand(g, f, n.b, right);
            op(g, OP_i32_shr_u);
            if stack_result { return Val { ty: result }, Error.none; }
            return pop(g, f, result, id);
        }
    }
    if has_right && lcar == wasmty::i64_ && exprIsNonNegSigned(g, f, m, n.a, left) {
        if machine == core::Op.div || machine == core::Op.rem {
            let rc, rk = u64OperandConstant(g, f, n.b, right, true);
            if rk && (rc.value as! i64) > 0 && emitU64StrengthReduction(g, f, machine, n.a, left, n.b, right) {
                if stack_result { return Val { ty: result }, Error.none; }
                return pop(g, f, result, id);
            }
            if exprIsNonNegSigned(g, f, m, n.b, right) || (rk && (rc.value as! i64) > 0) {
                pushScalarOperand(g, f, n.a, left);
                pushScalarOperand(g, f, n.b, right);
                op(g, if machine == core::Op.div { OP_i64_div_u } else { OP_i64_rem_u });
                if stack_result { return Val { ty: result }, Error.none; }
                return pop(g, f, result, id);
            }
        } else if machine == core::Op.shift_right {
            pushScalarOperand(g, f, n.a, left);
            pushScalarOperand(g, f, n.b, right);
            if rcar == wasmty::u32_ { op(g, OP_i64_extend_i32_u); }
            op(g, OP_i64_shr_u);
            if stack_result { return Val { ty: result }, Error.none; }
            return pop(g, f, result, id);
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
    let emitted = scalarOp(g, f, machine, left.ty, id, !skip_nan, result, elide_narrow);
    if emitted != Error.none { return neverVal(), emitted; }
    if stack_result { return Val { ty: result }, Error.none; }
    let popped, perr = pop(g, f, result, id);
    if perr != Error.none { return popped, perr; }
    if machine == core::Op.numeric_convert && lcar == wasmty::u32_ && rcar == wasmty::u64_ {
        let cf, known = u32OperandConstant(g, f, n.a, left, true);
        if known { recordConstU64(f, w(g, popped, 0), cf.value as u64, cf.unit, cf.node, cf.folded); }
        else if left.len == 1 {
            if isAnyConstU32(f, w(g, left, 0)) { recordConstU64(f, w(g, popped, 0), 0, 0xffffffff, 0); }
            recordExtU32U64(f, w(g, popped, 0), w(g, left, 0));
        }
    } else if !has_right && machine == core::Op.numeric_convert && rcar == wasmty::u32_ && popped.len == 1 {
        let ploc = w(g, popped, 0);
        let dok, _, dhi, dsig = g.types.domainBounds32(left.ty);
        if dok && !dsig {
            recordCheckedMask(f, ploc, 0xffffffff, dhi, true);
        } else if lcar == wasmty::u8_ {
            recordCheckedMask(f, ploc, 0xffffffff, 255, true);
        } else if lcar == wasmty::u16_ {
            recordCheckedMask(f, ploc, 0xffffffff, 65535, true);
        } else if lcar == wasmty::u32_ && left.len == 1 {
            let cm = findCheckedMask(f, w(g, left, 0));
            if cm >= 0 {
                let me = f.checked_masks[cm];
                recordCheckedMask(f, ploc, me.max_local, me.max_const, me.has_const);
            }
        }
    } else if !has_right && rcar == wasmty::u32_ && popped.len == 1 &&
        (machine == core::Op.trailing_zeros || machine == core::Op.leading_zeros || machine == core::Op.popcnt) {
        let ploc = w(g, popped, 0);
        if machine == core::Op.trailing_zeros && lcar == wasmty::u32_ && left.len == 1 {
            var max_tz: u32 = 32;
            let ll = w(g, left, 0);
            if findCheckedBound(f, 0xfffffffe, ll) >= 0 {
                max_tz = 31;
                let cm = findCheckedMask(f, ll);
                if cm >= 0 && f.checked_masks[cm].has_const && f.checked_masks[cm].max_const > 0 {
                    var mc = f.checked_masks[cm].max_const;
                    var hi_bit: u32 = 0;
                    while mc > 1 {
                        mc >>= 1;
                        hi_bit += 1;
                    }
                    if hi_bit < max_tz { max_tz = hi_bit; }
                }
            }
            recordTighterConstMask(f, ploc, max_tz);
        } else if lcar == wasmty::u32_ || lcar == wasmty::i32_ {
            recordTighterConstMask(f, ploc, 32);
        } else if lcar == wasmty::u64_ || lcar == wasmty::i64_ {
            recordTighterConstMask(f, ploc, 64);
        }
    } else if has_right && rcar == wasmty::u64_ && lcar == wasmty::u64_ {
        recordFoldedU64(g, f, machine, n.a, left, n.b, right, w(g, popped, 0));
    } else if has_right && rcar == wasmty::u32_ && lcar == wasmty::u32_ {
        recordFoldedU32(g, f, machine, n.a, left, n.b, right, w(g, popped, 0));
        if machine == core::Op.add {
            let rc, rk = u32OperandConstant(g, f, n.b, right);
            let lc, lk = u32OperandConstant(g, f, n.a, left);
            var matched_affine = false;
            if f.checked_affines_len > 0 && left.len == 1 && right.len == 1 {
                let ll = w(g, left, 0);
                let rl = w(g, right, 0);
                for ai in 0..f.checked_affines_len {
                    if f.checked_affines[ai].base == 0xffffffff {
                        // A patched offset could exceed the range margin.
                        if rk { useConstU32(rc); }
                        if lk { useConstU32(lc); }
                    } else if f.checked_affines[ai].base == ll {
                        recordCheckedAdd(f, w(g, popped, 0), ll, rl, 0, false);
                        matched_affine = true;
                        break;
                    } else if f.checked_affines[ai].base == rl {
                        recordCheckedAdd(f, w(g, popped, 0), rl, ll, 0, false);
                        matched_affine = true;
                        break;
                    }
                }
            }
            let max_addend = if f.checked_simd_len > 0 { simd_window_max_delta } else { 16 };
            if matched_affine {
            } else if rk && rc.value >= 1 && rc.value <= max_addend && left.len == 1 {
                let ll = w(g, left, 0);
                recordWindowOffset(f, w(g, popped, 0), ll, rc);
                // Prefer a window anchored at the exact index, even when
                // the caller formed it from an earlier base plus a constant.
                let prev = findCheckedAdd(f, ll);
                if prev >= 0 && !hasCheckedSimdIdx(f, ll) && !f.checked_adds[prev].neg && f.checked_adds[prev].c + rc.value <= max_addend {
                    recordCheckedAdd(f, w(g, popped, 0), f.checked_adds[prev].base, f.checked_adds[prev].idx, f.checked_adds[prev].c + rc.value, false);
                } else if rc.value <= 4 || hasCheckedSimdIdx(f, ll) {
                    recordCheckedAdd(f, w(g, popped, 0), 0xffffffff, ll, rc.value, false);
                }
            } else if lk && lc.value >= 1 && lc.value <= max_addend && right.len == 1 {
                let rl = w(g, right, 0);
                recordWindowOffset(f, w(g, popped, 0), rl, lc);
                let prev = findCheckedAdd(f, rl);
                if prev >= 0 && !hasCheckedSimdIdx(f, rl) && !f.checked_adds[prev].neg && f.checked_adds[prev].c + lc.value <= max_addend {
                    recordCheckedAdd(f, w(g, popped, 0), f.checked_adds[prev].base, f.checked_adds[prev].idx, f.checked_adds[prev].c + lc.value, false);
                } else if lc.value <= 4 || hasCheckedSimdIdx(f, rl) {
                    recordCheckedAdd(f, w(g, popped, 0), 0xffffffff, rl, lc.value, false);
                }
            } else if !rk && !lk && left.len == 1 && right.len == 1 {
                let ll = w(g, left, 0);
                let rl = w(g, right, 0);
                if !f.checked_range.is_view && f.checked_range.end_local != 0xffffffff && rl == f.checked_range.index {
                    recordCheckedAdd(f, w(g, popped, 0), ll, rl, 0, false);
                } else if !f.checked_range.is_view && f.checked_range.end_local != 0xffffffff && ll == f.checked_range.index {
                    recordCheckedAdd(f, w(g, popped, 0), rl, ll, 0, false);
                } else if f.checked_simd_len > 0 {
                    if hasCheckedSimdIdx(f, rl) {
                        recordCheckedAdd(f, w(g, popped, 0), ll, rl, 0, false);
                    } else if hasCheckedSimdIdx(f, ll) {
                        recordCheckedAdd(f, w(g, popped, 0), rl, ll, 0, false);
                    }
                }
            }
        } else if machine == core::Op.shift_left {
            // `1u32 << k` in Wasm (`i32.shl`) always produces a nonzero power of two (`0 < result`).
            let lc, lk = u32OperandConstant(g, f, n.a, left);
            if lk && lc.value == 1 {
                useConstU32(lc);
                recordCheckedBound(f, 0xfffffffe, w(g, popped, 0));
            }
        } else if machine == core::Op.sub {
            let rc, rk = u32OperandConstant(g, f, n.b, right);
            if rk && left.len == 1 {
                let ll = w(g, left, 0);
                if rc.value == 1 {
                    recordCheckedSub1(f, w(g, popped, 0), ll);
                    if findCheckedBound(f, 0xfffffffe, ll) >= 0 {
                        useConstU32(rc);
                        recordCheckedBound(f, w(g, popped, 0), ll);
                    }
                }
                var recorded_sub = false;
                if (f.checked_simd_len > 0 || f.checked_affines_len > 0) && rc.value >= 1 && rc.value <= 16 {
                    let prev = findCheckedAdd(f, ll);
                    if prev >= 0 && !f.checked_adds[prev].neg && f.checked_adds[prev].c == 0 {
                        recordCheckedAdd(f, w(g, popped, 0), f.checked_adds[prev].base, f.checked_adds[prev].idx, rc.value, true);
                        recorded_sub = true;
                    } else if hasCheckedSimdIdx(f, ll) {
                        recordCheckedAdd(f, w(g, popped, 0), 0xffffffff, ll, rc.value, true);
                        recorded_sub = true;
                    }
                }
                if !recorded_sub && rc.value >= 1 && rc.value <= simd_window_max_delta && findCheckedGeConst(f, ll, rc.value) {
                    recordCheckedAdd(f, w(g, popped, 0), 0xffffffff, ll, rc.value, true);
                    recorded_sub = true;
                }
                if !recorded_sub && rc.value == 1 && !f.checked_range.is_view && f.checked_range.end_local != 0xffffffff && ll == f.checked_range.index {
                    recordCheckedAdd(f, w(g, popped, 0), 0xffffffff, ll, 1, true);
                }
            }
        }
    }
    return popped, Error.none;
}
// `calleeFromArguments` for values: the callee's type from argument types.
fn calleeOf(g: Generator&, f: const Fn&, target: BindingRef, arguments: Vals, id: u32) -> Ty, Error {
    let types = Tys { g.s.tys.len as u32, arguments.len };
    for at in 0..(arguments.len as i64) { g.s.tys.push(g.s.vals[arguments.start + at].ty); }
    return g.calleeFromArguments(target, types, g.units[f.unit - 1], id, evidenceContext(g, f, target, id));
}
// The machine operation an operator or member `member` (a symbol, or zero to
// look up `op`'s operator) applies to a U32, F32 or Bool receiver. The
// receiver's type must have the member; one that aliases a primitive applies
// that primitive. Function members stand for the machine operation until
// traits replace this dispatch.
// `catalog` is the module whose associated members the operator sees; `id` in
// this function's module is where a missing member is reported.
fn scalarMember(g: Generator&, f: const Fn&, catalog: const Module&, receiver: Ty, member: u32, standard: Op, id: u32) -> Op, Error {
    let identity, has_identity = g.receiverIdentity(receiver);
    if !has_identity { return standard, Error.none; }
    var operator = types::Operator.none;
    if member == 0 {
        let found, has_operator = operatorOf(standard);
        if !has_operator { return standard, Error.none; }
        operator = found;
    }
    let target, has_target = g.dispatchTarget(catalog, identity, member, operator);
    if !has_target {
        if member == 0 { return standard, Error.none; }
        g.failOpenCode(g.units[f.unit - 1], id, squid_check_diagnostic_code::Code.missing_associated);
        g.put(wasmty::tagName(tagOf(g, receiver)));
        g.put(" has no `");
        var named = false;
        if member != 0 {
            let spelling = catalog.fieldSpelling(member);
            if spelling.present { g.put(spelling.value); named = true; }
        }
        if !named { g.put(opName(standard)); }
        g.put("` member");
        return standard, g.failClose();
    }
    if !g.hasUnit(target.unit) { return standard, Error.none; }
    let defining .= g.units[target.unit - 1];
    let alias, has_alias = primitiveAlias(defining, target.binding);
    if !has_alias { return standard, Error.none; }
    g.recordInlined(target.unit, target.binding);
    let primitive = defining.primitive(alias);
    if primitive.kind == core::PrimitiveKind.scalar && primitive.op != core::Op.none { return primitive.op, Error.none; }
    return standard, Error.none;
}
// The scalar payload of a single-constructor value, if it has one.
fn scalarPayload(g: Generator&, value: Val) -> Val, bool {
    if tagOf(g, value.ty) != wasmty::Tag.nominal { return value, false; }
    let cases, error = g.types.variants(value.ty);
    if error != Error.none { return value, false; }
    if cases.len != 1 { return value, false; }
    let payload = g.types.variant_payloads[cases.payloads];
    if !isScalarTag(tagOf(g, payload)) { return value, false; }
    return Val { payload, value.start, value.len }, true;
}
// The shadow's scalar locals are private to this immutable vector result.
// Branch joins and loop carries still copy through the ordinary tuple layout.
fn shadowV128(g: Generator&, f: const Fn&, ty: Ty, vloc: u32, depth: u32 = 0xffffffff) -> Val {
    let n = g.types.node(ty);
    let elem = g.types.words[n.a];
    return shadowOf(g, f, ty, vloc, elem == wasmty::f32_ || elem == wasmty::f64_, n.b == 2, depth);
}
// A new shadow for a copy of `source`, itself one shadow. Its lanes come from
// that shadow, because the type can be a record around the lanes.
fn freshShadowLike(g: Generator&, f: const Fn&, source: Val, depth: u32 = 0xffffffff) -> Val {
    let shadow = g.s.v128_shadows[shadowIndex(w(g, source, 0))];
    return shadowOf(g, f, source.ty, local(g, f, VT_v128), shadow.is_float, shadow.is_wide, depth);
}
fn shadowOf(g: Generator&, f: const Fn&, ty: Ty, vloc: u32, is_float: bool, is_wide: bool, depth: u32) -> Val {
    var kind = VT_i32;
    if is_wide {
        kind = if is_float { VT_f64 } else { VT_i64 };
    } else if is_float {
        kind = VT_f32;
    }
    let count: u32 = if is_wide { 2 } else { 4 };
    let start = g.s.words.len as u32;
    let w0 = local(g, f, kind);
    let key = shadow_word_bit | ((g.s.v128_shadows.len as u32) << 2);
    let eff_depth = if depth == 0xffffffff { f.depth } else { depth };
    g.s.v128_shadows.push(squid_direct_emit::V128Shadow { w0, vloc, is_float, is_wide, eff_depth, .. });
    g.s.words.push(key);
    for lane in 1..(count as i64) {
        let _ = local(g, f, kind);
        g.s.words.push(key + (lane as u32));
    }
    return Val { ty, start, count };
}
fn popV128(g: Generator&, f: const Fn&, ty: Ty) -> Val {
    let vloc = local(g, f, VT_v128);
    lset(g, vloc);
    return shadowV128(g, f, ty, vloc);
}
fn liveShadow(g: const Generator&, f: const Fn&, word: u32) -> bool {
    if !isShadowWord(word) { return false; }
    let at = shadowIndex(word);
    return at >= f.shadows_base && at < g.s.v128_shadows.len && g.s.v128_shadows[at].depth <= f.depth;
}

fn sameVector(g: const Generator&, f: const Fn&, a: u32, b: u32, c: u32, d: u32) -> bool {
    return liveShadow(g, f, a) && !g.s.v128_shadows[shadowIndex(a)].is_wide &&
        (a >> 2) == (b >> 2) && (a >> 2) == (c >> 2) && (a >> 2) == (d >> 2);
}

fn ensureV128(g: Generator&, f: Fn&, value: Val) -> u32 {
    if value.len == 2 {
        let first = w(g, value, 0);
        let second = w(g, value, 1);
        if isShadowWord(first) && (first & 3) == 0 && second == first + 1 {
            let at = shadowIndex(first);
            let shadow = g.s.v128_shadows[at];
            assert(at >= f.shadows_base && shadow.depth <= f.depth && shadow.is_wide);
            return shadow.vloc;
        }
        let pair = g.s.packed_pair;
        if pair.epoch == g.s.shadow_epoch && pair.serial == f.serial &&
            pair.first == first && pair.second == second {
            return pair.vloc;
        }
        let float = localType(g, f, first) == VT_f64;
        lget(g, first);
        if float { simdOp(g, SIMD_f64x2_splat); } else { simdOp(g, SIMD_i64x2_splat); }
        if second != first {
            lget(g, second);
            simdLaneOp(g, if float { SIMD_f64x2_replace_lane } else { SIMD_i64x2_replace_lane }, 1);
        }
        let vloc = local(g, f, VT_v128);
        lset(g, vloc);
        if !isShadowWord(first) && !isShadowWord(second) {
            g.s.packed_pair = squid_direct_emit::PackedPair { g.s.shadow_epoch, f.serial, first, second, vloc };
        }
        return vloc;
    }
    let first = w(g, value, 0);
    let second = w(g, value, 1);
    let third = w(g, value, 2);
    let fourth = w(g, value, 3);
    if sameVector(g, f, first, second, third, fourth) {
        let source = g.s.v128_shadows[shadowIndex(first)].vloc;
        if (first & 3) == 0 && second == first + 1 && third == first + 2 && fourth == first + 3 {
            return source;
        }
        let reg = local(g, f, VT_v128);
        lget(g, source);
        lget(g, source);
        emitI32x4Shuffle(g, first & 3, second & 3, third & 3, fourth & 3);
        lset(g, reg);
        return reg;
    }
    return packF32x4Cached(g, f, first, second, third, fourth, localType(g, f, first) == VT_f32);
}

fn wideLaneOpcode(op_: Op, float: bool) -> u32 {
    match op_ {
        add => { if float { return SIMD_f64x2_add; } return SIMD_i64x2_add; },
        sub => { if float { return SIMD_f64x2_sub; } return SIMD_i64x2_sub; },
        mul => { if float { return SIMD_f64x2_mul; } return SIMD_i64x2_mul; },
        div => { if float { return SIMD_f64x2_div; } return 0; },
        abs => { if float { return SIMD_f64x2_abs; } return SIMD_i64x2_abs; },
        neg => { if float { return SIMD_f64x2_neg; } return SIMD_i64x2_neg; },
        ceil => { if float { return SIMD_f64x2_ceil; } return 0; },
        floor => { if float { return SIMD_f64x2_floor; } return 0; },
        trunc => { if float { return SIMD_f64x2_trunc; } return 0; },
        sqrt => { if float { return SIMD_f64x2_sqrt; } return 0; },
        min => { if float { return SIMD_f64x2_lt; } return 0; },
        max => { if float { return SIMD_f64x2_gt; } return 0; },
        equal => { if float { return SIMD_f64x2_eq; } return SIMD_i64x2_eq; },
        not_equal => { if float { return SIMD_f64x2_ne; } return SIMD_i64x2_ne; },
        less => { if float { return SIMD_f64x2_lt; } return SIMD_i64x2_lt_s; },
        less_equal => { if float { return SIMD_f64x2_le; } return SIMD_i64x2_le_s; },
        greater => { if float { return SIMD_f64x2_gt; } return SIMD_i64x2_gt_s; },
        greater_equal => { if float { return SIMD_f64x2_ge; } return SIMD_i64x2_ge_s; },
        shift_left => { return SIMD_i64x2_shl; },
        shift_right => { return SIMD_i64x2_shr_u; },
        shift_right_signed => { return SIMD_i64x2_shr_s; },
        bit_and => { return SIMD_v128_and; },
        bit_or => { return SIMD_v128_or; },
        bit_xor => { return SIMD_v128_xor; },
        bit_not => { return SIMD_v128_not; },
        bit_andnot => { return SIMD_v128_andnot; },
        any_true => { return SIMD_v128_any_true; },
        all_true => { return SIMD_i64x2_all_true; },
        i64x2_bitmask => { return SIMD_i64x2_bitmask; },
        i8x16_add => { return SIMD_i8x16_add; },
        i8x16_sub => { return SIMD_i8x16_sub; },
        i8x16_min_u => { return SIMD_i8x16_min_u; },
        i8x16_max_u => { return SIMD_i8x16_max_u; },
        i8x16_eq => { return SIMD_i8x16_eq; },
        i8x16_ne => { return SIMD_i8x16_ne; },
        i8x16_lt_u => { return SIMD_i8x16_lt_u; },
        i8x16_gt_u => { return SIMD_i8x16_gt_u; },
        i8x16_le_u => { return SIMD_i8x16_le_u; },
        i8x16_ge_u => { return SIMD_i8x16_ge_u; },
        i8x16_lt_s => { return SIMD_i8x16_lt_s; },
        i8x16_gt_s => { return SIMD_i8x16_gt_s; },
        i8x16_le_s => { return SIMD_i8x16_le_s; },
        i8x16_ge_s => { return SIMD_i8x16_ge_s; },
        i8x16_swizzle => { return SIMD_i8x16_swizzle; },
        i8x16_popcnt => { return SIMD_i8x16_popcnt; },
        i8x16_avgr_u => { return SIMD_i8x16_avgr_u; },
        i8x16_bitmask => { return SIMD_i8x16_bitmask; },
        i8x16_narrow_u => { return SIMD_i8x16_narrow_i16x8_u; },
        i8x16_shl => { return SIMD_i8x16_shl; },
        i8x16_shr_u => { return SIMD_i8x16_shr_u; },
        i8x16_shr_s => { return SIMD_i8x16_shr_s; },
        i8x16_all_true => { return SIMD_i8x16_all_true; },
        i16x8_extend_low_u => { return SIMD_i16x8_extend_low_i8x16_u; },
        i16x8_extend_high_u => { return SIMD_i16x8_extend_high_i8x16_u; },
        i16x8_extadd_pairwise_u => { return SIMD_i16x8_extadd_pairwise_i8x16_u; },
        i32x4_extadd_pairwise_i16x8_u => { return SIMD_i32x4_extadd_pairwise_i16x8_u; },
        i32x4_dot_i16x8_s => { return SIMD_i32x4_dot_i16x8_s; },
        i16x8_add => { return SIMD_i16x8_add; },
        i16x8_sub => { return SIMD_i16x8_sub; },
        i16x8_mul => { return SIMD_i16x8_mul; },
        i16x8_shl => { return SIMD_i16x8_shl; },
        i16x8_shr_u => { return SIMD_i16x8_shr_u; },
        i16x8_shr_s => { return SIMD_i16x8_shr_s; },
        i16x8_min_u => { return SIMD_i16x8_min_u; },
        i16x8_max_u => { return SIMD_i16x8_max_u; },
        i16x8_eq => { return SIMD_i16x8_eq; },
        i16x8_ne => { return SIMD_i16x8_ne; },
        i16x8_lt_u => { return SIMD_i16x8_lt_u; },
        i16x8_gt_u => { return SIMD_i16x8_gt_u; },
        i16x8_le_u => { return SIMD_i16x8_le_u; },
        i16x8_ge_u => { return SIMD_i16x8_ge_u; },
        i16x8_bitmask => { return SIMD_i16x8_bitmask; },
        i16x8_all_true => { return SIMD_i16x8_all_true; },
        _ => { return 0; },
    }
}

fn laneOpcode(op_: Op, float: bool) -> u32 {
    match op_ {
        add => { if float { return SIMD_f32x4_add; } return SIMD_i32x4_add; },
        sub => { if float { return SIMD_f32x4_sub; } return SIMD_i32x4_sub; },
        mul => { if float { return SIMD_f32x4_mul; } return SIMD_i32x4_mul; },
        div => { return SIMD_f32x4_div; },
        abs => { return SIMD_f32x4_abs; },
        neg => { return SIMD_f32x4_neg; },
        ceil => { return SIMD_f32x4_ceil; },
        floor => { return SIMD_f32x4_floor; },
        trunc => { return SIMD_f32x4_trunc; },
        sqrt => { return SIMD_f32x4_sqrt; },
        min => { if float { return SIMD_f32x4_lt; } return SIMD_i32x4_min_u; },
        max => { if float { return SIMD_f32x4_gt; } return SIMD_i32x4_max_u; },
        equal => { if float { return SIMD_f32x4_eq; } return SIMD_i32x4_eq; },
        not_equal => { if float { return SIMD_f32x4_ne; } return SIMD_i32x4_ne; },
        less => { if float { return SIMD_f32x4_lt; } return SIMD_i32x4_lt_u; },
        less_equal => { if float { return SIMD_f32x4_le; } return SIMD_i32x4_le_u; },
        greater => { if float { return SIMD_f32x4_gt; } return SIMD_i32x4_gt_u; },
        greater_equal => { if float { return SIMD_f32x4_ge; } return SIMD_i32x4_ge_u; },
        bit_and => { return SIMD_v128_and; },
        bit_or => { return SIMD_v128_or; },
        bit_xor => { return SIMD_v128_xor; },
        bit_not => { return SIMD_v128_not; },
        bit_andnot => { return SIMD_v128_andnot; },
        shift_left => { return SIMD_i32x4_shl; },
        shift_right => { return SIMD_i32x4_shr_u; },
        shift_right_signed => { return SIMD_i32x4_shr_s; },
        any_true => { return SIMD_v128_any_true; },
        all_true => { return SIMD_i32x4_all_true; },
        i32x4_bitmask => { return SIMD_i32x4_bitmask; },
        i64x2_extend_low_u => { return SIMD_i64x2_extend_low_i32x4_u; },
        i64x2_extend_high_u => { return SIMD_i64x2_extend_high_i32x4_u; },
        i64x2_extmul_low_u => { return SIMD_i64x2_extmul_low_i32x4_u; },
        i64x2_extmul_high_u => { return SIMD_i64x2_extmul_high_i32x4_u; },
        convert_u32_f32 => { return SIMD_f32x4_convert_i32x4_u; },
        convert_i32_f32 => { return SIMD_f32x4_convert_i32x4_s; },
        convert_f32_u32 => { return SIMD_i32x4_trunc_sat_f32x4_u; },
        convert_f32_i32 => { return SIMD_i32x4_trunc_sat_f32x4_s; },
        _ => { return 0; },
    }
}
fn laneSelectorOperand(op_: Op, left: u32, right: u32) -> u32 {
    match op_ {
        broadcast, i8x16_extract_lane_u, i16x8_extract_lane_u => { return right; },
        shuffle, swizzle, i8x16_shuffle => { return left; },
        _ => { return 0; },
    }
}
fn literalLaneSelector(m: const Module&, selectors: u32, broadcast: bool, lane: i64) -> ConstU32, bool {
    if selectors == 0 { return ConstU32 {}, false; }
    var source = selectors;
    if !broadcast {
        let node = m.node(selectors);
        if node.tag != core::Tag.product || (node.b != 4 && node.b != 2) || lane >= (node.b as i64) { return ConstU32 {}, false; }
        source = m.children(selectors)[lane];
    }
    let literal = m.node(source);
    if literal.tag != core::Tag.constant { return ConstU32 {}, false; }
    return ConstU32 { value: literal.a, unit: m.unit, node: source }, true;
}
fn literalU64LaneSelector(m: const Module&, selectors: u32, lane: i64) -> ConstU64, bool {
    if selectors == 0 { return ConstU64 {}, false; }
    let node = m.node(selectors);
    if node.tag != core::Tag.product || node.b != 2 || lane >= 2 { return ConstU64 {}, false; }
    let source = m.children(selectors)[lane];
    let literal = m.node(source);
    if literal.tag != core::Tag.constant { return ConstU64 {}, false; }
    return ConstU64 { value: (literal.a as u64) | ((literal.b as u64) << 32), unit: m.unit, node: source }, true;
}
fn wideLaneByteShuffle(g: Generator&, f: Fn&, selectors: Val, candidates: Val, result_ty: Ty, id: u32, selector_node: u32) -> Val, Error {
    var words: u64[2] = [0; 2];
    var facts: ConstU64[2] = [ConstU64 {}; 2];
    var constant = false;
    if isShadowVal(g, selectors) {
        let sh = g.s.v128_shadows[shadowIndex(w(g, selectors, 0))];
        if sh.has_const {
            words[0] = sh.const_lo;
            words[1] = sh.const_hi;
            constant = true;
        }
    } else {
        constant = true;
        for lane in 0..2 {
            var fact, known = literalU64LaneSelector(g.units[f.unit - 1], selector_node, lane);
            if !known { fact, known = constU64(f, w(g, selectors, lane), true); }
            if !known { constant = false; break; }
            facts[lane] = fact;
            words[lane] = fact.value;
        }
    }
    let first = ensureV128(g, f, Val { candidates.ty, candidates.start, 2 });
    let second = ensureV128(g, f, Val { candidates.ty, candidates.start + 2, 2 });
    // Wasm shuffle immediates must be below 32. The two swizzles below
    // naturally zero out-of-range bytes, including in a constant mask.
    if constant && ((words[0] | words[1]) & 0xe0e0e0e0e0e0e0e0) == 0 {
        for fact in facts { useConstU64(fact); }
        lget(g, first);
        lget(g, second);
        simdOp(g, SIMD_i8x16_shuffle);
        for word in words {
            wasm::word(g.s.code, (word & 0xffffffff) as u32);
            wasm::word(g.s.code, (word >> 32) as u32);
        }
        return popV128(g, f, result_ty), Error.none;
    }
    let mask_v = ensureV128(g, f, selectors);
    lget(g, first);
    lget(g, mask_v);
    simdOp(g, SIMD_i8x16_swizzle);
    lget(g, second);
    lget(g, mask_v);
    i32Const(g, 16);
    simdOp(g, SIMD_i8x16_splat);
    simdOp(g, SIMD_i8x16_sub);
    simdOp(g, SIMD_i8x16_swizzle);
    simdOp(g, SIMD_v128_or);
    return popV128(g, f, result_ty), Error.none;
}
fn wideLaneShuffle(g: Generator&, f: Fn&, selectors: Val, candidates: Val, result_ty: Ty, id: u32, selector_node: u32) -> Val, Error {
    var indices: u32[2] = [0; 2];
    var facts: ConstU32[2] = [ConstU32 {}; 2];
    var constant = true;
    for lane in 0..2 {
        var fact, known = literalLaneSelector(g.units[f.unit - 1], selector_node, false, lane);
        if !known { fact, known = constU32(f, w(g, selectors, lane)); }
        if !known { constant = false; break; }
        facts[lane] = fact;
        if fact.value < candidates.len { indices[lane] = fact.value; }
    }
    if constant {
        for fact in facts { useConstU32(fact); }
        let first = ensureV128(g, f, Val { candidates.ty, candidates.start, 2 });
        let second = ensureV128(g, f, Val { candidates.ty, candidates.start + 2, 2 });
        lget(g, first);
        lget(g, second);
        emitI64x2Shuffle(g, indices[0], indices[1]);
        return popV128(g, f, result_ty), Error.none;
    }
    let result, error = fresh(g, f, result_ty, id);
    if error != Error.none { return result, error; }
    let chosen = local(g, f, localType(g, f, w(g, candidates, 0)));
    for lane in 0..2 {
        let selector = w(g, selectors, lane);
        lget(g, w(g, candidates, 0));
        for position in 1..(candidates.len as i64) {
            lset(g, chosen);
            lget(g, w(g, candidates, position));
            lget(g, chosen);
            lget(g, selector);
            i32Const(g, position as u32);
            op(g, OP_i32_eq);
            op(g, OP_select);
        }
        lset(g, w(g, result, lane));
    }
    return result, Error.none;
}
fn lanePermutation(g: Generator&, f: Fn&, op_: Op, left: Val, right: Val, result_ty: Ty, id: u32, selector_node: u32) -> Val, Error {
    let broadcast = op_ == core::Op.broadcast;
    var selectors = left;
    var candidates = right;
    if broadcast { selectors = right; candidates = left; }

    var indices: u32[4] = [0; 4];
    var facts: ConstU32[4] = [ConstU32 {}; 4];
    var constant = true;
    for lane in 0..4 {
        var sel = 0;
        if !broadcast { sel = lane; }
        var fact, known = literalLaneSelector(g.units[f.unit - 1], selector_node, broadcast, lane);
        if !known { fact, known = constU32(f, w(g, selectors, sel)); }
        if !known { constant = false; break; }
        facts[lane] = fact;
        if fact.value < candidates.len { indices[lane] = fact.value; }
    }
    if constant {
        for fact in facts { useConstU32(fact); }
        let first = ensureV128(g, f, Val { candidates.ty, candidates.start, 4 });
        var second = first;
        if candidates.len == 8 { second = ensureV128(g, f, Val { candidates.ty, candidates.start + 4, 4 }); }
        lget(g, first);
        lget(g, second);
        emitI32x4Shuffle(g, indices[0], indices[1], indices[2], indices[3]);
        return popV128(g, f, result_ty), Error.none;
    }

    // A selector arriving via a scalar ABI boundary may have lost its
    // literal fact. Preserve the scalar fallback's lane-zero default.
    let result, error = fresh(g, f, result_ty, id);
    if error != Error.none { return result, error; }
    let chosen = local(g, f, localType(g, f, w(g, candidates, 0)));
    for lane in 0..4 {
        var sel = 0;
        if !broadcast { sel = lane; }
        let selector = w(g, selectors, sel);
        lget(g, w(g, candidates, 0));
        for position in 1..(candidates.len as i64) {
            lset(g, chosen);
            lget(g, w(g, candidates, position));
            lget(g, chosen);
            lget(g, selector);
            i32Const(g, position as u32);
            op(g, OP_i32_eq);
            op(g, OP_select);
        }
        lset(g, w(g, result, lane));
    }
    return result, Error.none;
}

fn wideLaneExtract(g: Generator&, f: Fn&, op_: Op, left: Val, right: Val, result_ty: Ty, id: u32, selector_node: u32) -> Val, Error {
    let is_u8 = op_ == core::Op.i8x16_extract_lane_u;
    let limit: u32 = if is_u8 { 16 } else { 8 };
    let vloc = ensureV128(g, f, left);
    var fact, known = literalLaneSelector(g.units[f.unit - 1], selector_node, true, 0);
    if !known { fact, known = constU32(f, w(g, right, 0)); }
    if known {
        useConstU32(fact);
        let lane = fact.value & (limit - 1);
        lget(g, vloc);
        simdLaneOp(g, if is_u8 { SIMD_i8x16_extract_lane_u } else { SIMD_i16x8_extract_lane_u }, lane as u8);
        return pop(g, f, result_ty, id);
    }
    let idx = w(g, right, 0);
    let half_lanes: u32 = if is_u8 { 8 } else { 4 };
    let bit_shift: u32 = if is_u8 { 3 } else { 4 };
    let byte_mask: u32 = if is_u8 { 0xff } else { 0xffff };
    lget(g, vloc); simdLaneOp(g, SIMD_i64x2_extract_lane, 1);
    lget(g, vloc); simdLaneOp(g, SIMD_i64x2_extract_lane, 0);
    lget(g, idx); i32Const(g, limit - 1); op(g, OP_i32_and);
    i32Const(g, half_lanes); op(g, OP_i32_ge_u);
    op(g, OP_select);
    lget(g, idx); i32Const(g, half_lanes - 1); op(g, OP_i32_and);
    i32Const(g, bit_shift); op(g, OP_i32_shl);
    op(g, OP_i64_extend_i32_u);
    op(g, OP_i64_shr_u);
    op(g, OP_i32_wrap_i64);
    i32Const(g, byte_mask); op(g, OP_i32_and);
    return pop(g, f, result_ty, id);
}

fn lanes(g: Generator&, f: Fn&, op_: Op, left: Val, right: Val, result_ty: Ty, id: u32, elide_nan: bool, selector_node: u32) -> Val, Error {
    if left.len == 2 {
        if op_ == core::Op.shuffle && right.len == 4 {
            return wideLaneShuffle(g, f, left, right, result_ty, id, selector_node);
        }
        if op_ == core::Op.i8x16_shuffle && right.len == 4 {
            return wideLaneByteShuffle(g, f, left, right, result_ty, id, selector_node);
        }
        if op_ == core::Op.i8x16_extract_lane_u || op_ == core::Op.i16x8_extract_lane_u {
            return wideLaneExtract(g, f, op_, left, right, result_ty, id, selector_node);
        }
        let a = ensureV128(g, f, left);
        if op_ == core::Op.bits || op_ == core::Op.from_bits || op_ == core::Op.v128_bitcast {
            return shadowV128(g, f, result_ty, a), Error.none;
        }
        if right.len == 4 {
            let b = ensureV128(g, f, Val { right.ty, right.start, 2 });
            let c = ensureV128(g, f, Val { right.ty, right.start + 2, 2 });
            match op_ {
                select => {
                    lget(g, b); lget(g, c); lget(g, a);
                    simdOp(g, SIMD_v128_bitselect);
                },
                relaxed_madd, relaxed_nmadd => {
                    let neg = op_ == core::Op.relaxed_nmadd;
                    if wasm::relaxedSimdEnabled() {
                        lget(g, a); lget(g, b); lget(g, c);
                        if neg { simdOp(g, SIMD_f64x2_relaxed_nmadd); } else { simdOp(g, SIMD_f64x2_relaxed_madd); }
                    } else {
                        if neg { lget(g, c); }
                        lget(g, a); lget(g, b);
                        simdOp(g, SIMD_f64x2_mul);
                        if neg { simdOp(g, SIMD_f64x2_sub); } else { lget(g, c); simdOp(g, SIMD_f64x2_add); }
                    }
                },
                _ => { return neverVal(), g.fail(g.units[f.unit - 1], id, "unsupported paired wide lane operation"); },
            }
        } else {
            let float = localType(g, f, w(g, left, 0)) == VT_f64;
            let opcode = wideLaneOpcode(op_, float);
            if opcode == 0 { return neverVal(), g.fail(g.units[f.unit - 1], id, "unsupported wide lane operation"); }
            let float_minmax = float && (op_ == core::Op.min || op_ == core::Op.max);
            if right.len == 2 {
                let b = ensureV128(g, f, right);
                if float_minmax { lget(g, b); lget(g, a); } else { lget(g, a); lget(g, b); }
            } else {
                lget(g, a);
                if right.len == 1 { lget(g, w(g, right, 0)); }
            }
            if float_minmax { simdOp(g, if op_ == core::Op.min { SIMD_f64x2_pmin } else { SIMD_f64x2_pmax }); }
            else { simdOp(g, opcode); }
        }
        if op_ == core::Op.any_true || op_ == core::Op.all_true ||
            op_ == core::Op.i8x16_all_true || op_ == core::Op.i16x8_all_true ||
            op_ == core::Op.i8x16_bitmask || op_ == core::Op.i16x8_bitmask ||
            op_ == core::Op.i64x2_bitmask {
            let popped, perr = pop(g, f, result_ty, id);
            if perr == Error.none && popped.len == 1 {
                if op_ == core::Op.i8x16_bitmask {
                    recordTighterConstMask(f, w(g, popped, 0), 65535);
                } else if op_ == core::Op.i16x8_bitmask {
                    recordTighterConstMask(f, w(g, popped, 0), 255);
                } else if op_ == core::Op.i64x2_bitmask {
                    recordTighterConstMask(f, w(g, popped, 0), 3);
                }
            }
            return popped, perr;
        }
        if !elide_nan && !f.defer_f32_nan && canonicalV128Producer(op_) && localType(g, f, w(g, left, 0)) == VT_f64 {
            canonicalizeF64x2(g, f);
        }
        return popV128(g, f, result_ty), Error.none;
    }
    if left.len != 4 {
        return neverVal(), g.fail(g.units[f.unit - 1], id, "lane operation requires a four-word tuple");
    }
    if op_ == core::Op.shuffle || op_ == core::Op.swizzle || op_ == core::Op.broadcast {
        return lanePermutation(g, f, op_, left, right, result_ty, id, selector_node);
    }
    let a = ensureV128(g, f, left);
    if op_ == core::Op.bits || op_ == core::Op.from_bits || op_ == core::Op.v128_bitcast {
        return shadowV128(g, f, result_ty, a), Error.none;
    }
    if right.len == 8 {
        let b = ensureV128(g, f, Val { right.ty, right.start, 4 });
        let c = ensureV128(g, f, Val { right.ty, right.start + 4, 4 });
        match op_ {
            select => {
                // Wasm bitselect(yes, no, mask) takes yes for set mask bits.
                lget(g, b); lget(g, c); lget(g, a);
                simdOp(g, SIMD_v128_bitselect);
            },
            relaxed_madd, relaxed_nmadd => {
                let neg = op_ == core::Op.relaxed_nmadd;
                if wasm::relaxedSimdEnabled() {
                    lget(g, a); lget(g, b); lget(g, c);
                    if neg { simdOp(g, SIMD_f32x4_relaxed_nmadd); } else { simdOp(g, SIMD_f32x4_relaxed_madd); }
                } else {
                    if neg { lget(g, c); }
                    lget(g, a); lget(g, b);
                    simdOp(g, SIMD_f32x4_mul);
                    if neg { simdOp(g, SIMD_f32x4_sub); } else { lget(g, c); simdOp(g, SIMD_f32x4_add); }
                }
            },
            _ => { return neverVal(), g.fail(g.units[f.unit - 1], id, "unsupported paired lane operation"); },
        }
    } else {
        let float = localType(g, f, w(g, left, 0)) == VT_f32;
        let opcode = laneOpcode(op_, float);
        if opcode == 0 { return neverVal(), g.fail(g.units[f.unit - 1], id, "unsupported lane operation"); }
        let float_minmax = float && (op_ == core::Op.min || op_ == core::Op.max);
        if right.len == 4 {
            let b = ensureV128(g, f, right);
            if float_minmax { lget(g, b); lget(g, a); } else { lget(g, a); lget(g, b); }
        } else {
            lget(g, a);
            if right.len == 1 { lget(g, w(g, right, 0)); }
        }
        // `pmin b a` is `if a < b then a else b`, including unordered operands
        // and ties between signed zeros, and keeps the selected bits.
        if float_minmax { simdOp(g, if op_ == core::Op.min { SIMD_f32x4_pmin } else { SIMD_f32x4_pmax }); }
        else { simdOp(g, opcode); }
    }
    if op_ == core::Op.any_true || op_ == core::Op.all_true || op_ == core::Op.i32x4_bitmask {
        let popped, perr = pop(g, f, result_ty, id);
        if perr == Error.none && popped.len == 1 && op_ == core::Op.i32x4_bitmask {
            recordTighterConstMask(f, w(g, popped, 0), 15);
        }
        return popped, perr;
    }
    if !elide_nan && !f.defer_f32_nan && canonicalV128Producer(op_) && localType(g, f, w(g, left, 0)) == VT_f32 {
        canonicalizeF32x4(g, f, 0xffffffff);
    }
    return popV128(g, f, result_ty), Error.none;
}
// Emits the machine operation for `op` on operands already on the stack.
// F32/F64 arithmetic & rounding producers (+, -, *, /, sqrt, floor, ceil, trunc)
// canonicalize NaN outputs unless `canonicalize` is false (peephole-elided into
// a canonicalizing or NaN-payload-ignoring consumer).
fn scalarOp(g: Generator&, f: const Fn&, op_: Op, operand: Ty, id: u32, canonicalize: bool = true, result: Ty = 0, elide_narrow: bool = false) -> Error {
    let m .= g.units[f.unit - 1];
    let tag = tagOf(g, operand);
    let float = tag == wasmty::Tag.f32_;
    if !isScalarTag(tag) {
        g.failOpen(m, id);
        g.put(opName(op_));
        g.put(" on a ");
        g.put(wasmty::tagName(tag));
        g.put(" operand at a ");
        g.put(squid_direct_emit::nodeTagName(m.node(id).tag));
        g.put(" node");
        return g.failClose();
    }
    if op_ == core::Op.numeric_convert { return convertScalar(g, f, operand, result, id, elide_narrow); }
    if op_ == core::Op.trailing_zeros {
        if tag == wasmty::Tag.u32_ {
            op(g, wasm::OP_i32_ctz);
            return Error.none;
        }
        if tag == wasmty::Tag.u64_ {
            op(g, wasm::OP_i64_ctz);
            op(g, OP_i32_wrap_i64);
            return Error.none;
        }
        return g.fail(m, id, "trailing_zeros requires U32 or U64");
    }
    if op_ == core::Op.leading_zeros {
        if tag == wasmty::Tag.u32_ {
            op(g, wasm::OP_i32_clz);
            return Error.none;
        }
        if tag == wasmty::Tag.u64_ {
            op(g, wasm::OP_i64_clz);
            op(g, OP_i32_wrap_i64);
            return Error.none;
        }
        return g.fail(m, id, "leading_zeros requires U32 or U64");
    }
    if op_ == core::Op.popcnt {
        if tag == wasmty::Tag.u32_ {
            op(g, wasm::OP_i32_popcnt);
            return Error.none;
        }
        if tag == wasmty::Tag.u64_ {
            op(g, wasm::OP_i64_popcnt);
            op(g, OP_i32_wrap_i64);
            return Error.none;
        }
        return g.fail(m, id, "popcnt requires U32 or U64");
    }
    if op_ == core::Op.crypto_barrier {
        if !g.module.has_memory {
            g.module.has_memory = true;
            g.module.memory_pages = 1;
            g.module.memory_max_pages = if wasm::singleShotEnabled() { 4096 } else { 1 };
        }
        if tag == wasmty::Tag.u8_ {
            i32Const(g, 0);
            memOp(g, OP_i32_load8_u, 0, 776);
            op(g, OP_i32_xor);
            return Error.none;
        }
        if tag == wasmty::Tag.u32_ {
            i32Const(g, 0);
            loadI32(g, 776);
            op(g, OP_i32_xor);
            return Error.none;
        }
        if tag == wasmty::Tag.u64_ {
            i32Const(g, 0);
            memOp(g, OP_i64_load, 3, 776);
            op(g, OP_i64_xor);
            return Error.none;
        }
        return g.fail(m, id, "crypto_barrier requires U8, U32, or U64");
    }
    if tag == wasmty::Tag.f64_ { return scalarF64(g, f, op_, id, canonicalize); }
    if tag == wasmty::Tag.u64_ || tag == wasmty::Tag.i64_ {
        return scalarI64(g, f, op_, tag == wasmty::Tag.i64_, id);
    }
    let byte_ = tag == wasmty::Tag.u8_;
    let sbyte_ = tag == wasmty::Tag.i8_;
    let u16_t = tag == wasmty::Tag.u16_;
    let i16_t = tag == wasmty::Tag.i16_;
    let signed = tag == wasmty::Tag.i32_ || sbyte_ || i16_t;
    if (byte_ || sbyte_) && (op_ == core::Op.shift_left || op_ == core::Op.shift_right) {
        i32Const(g, 7);
        op(g, OP_i32_and);
    } else if (u16_t || i16_t) && (op_ == core::Op.shift_left || op_ == core::Op.shift_right) {
        i32Const(g, 15);
        op(g, OP_i32_and);
    }
    var code: u8 = 0;
    match op_ {
        add => { if float { code = OP_f32_add; } else { code = OP_i32_add; } },
        sub => { if float { code = OP_f32_sub; } else { code = OP_i32_sub; } },
        mul => { if float { code = OP_f32_mul; } else { code = OP_i32_mul; } },
        div => { if float { code = OP_f32_div; } else { code = if signed { OP_i32_div_s } else { OP_i32_div_u }; } },
        rem => { if float { return g.fail(m, id, "F32 remainder"); } code = if signed { OP_i32_rem_s } else { OP_i32_rem_u }; },
        equal => { if float { code = OP_f32_eq; } else { code = OP_i32_eq; } },
        not_equal => { if float { code = OP_f32_ne; } else { code = OP_i32_ne; } },
        less => { if float { code = OP_f32_lt; } else { code = if signed { OP_i32_lt_s } else { OP_i32_lt_u }; } },
        less_equal => { if float { code = OP_f32_le; } else { code = if signed { OP_i32_le_s } else { OP_i32_le_u }; } },
        greater => { if float { code = OP_f32_gt; } else { code = if signed { OP_i32_gt_s } else { OP_i32_gt_u }; } },
        greater_equal => { if float { code = OP_f32_ge; } else { code = if signed { OP_i32_ge_s } else { OP_i32_ge_u }; } },
        bit_and => { code = OP_i32_and; },
        bit_or => { code = OP_i32_or; },
        bit_xor => { code = OP_i32_xor; },
        shift_left => { code = OP_i32_shl; },
        shift_right => { code = if signed { OP_i32_shr_s } else { OP_i32_shr_u }; },
        shift_right_signed => { code = OP_i32_shr_s; },
        rotl => { code = OP_i32_rotl; },
        rotr => { code = OP_i32_rotr; },
        neg => {
            if float { code = OP_f32_neg; }
            else {
                // 0 - x: the operand is already on the stack.
                let value = local32(g, f);
                lset(g, value);
                i32Const(g, 0);
                lget(g, value);
                op(g, OP_i32_sub);
                if !elide_narrow { normalizeNarrow(g, tag); }
                return Error.none;
            }
        },
        abs => {
            if float { code = OP_f32_abs; }
            else {
                if signed { signedAbs(g, f, false); if !elide_narrow { normalizeNarrow(g, tag); } }
                return Error.none;
            }
        },
        ceil => { code = OP_f32_ceil; },
        floor => { code = OP_f32_floor; },
        trunc => { code = OP_f32_trunc; },
        sqrt => { code = OP_f32_sqrt; },
        min => { code = OP_f32_min; },
        max => { code = OP_f32_max; },
        convert_u32_f32 => { code = OP_f32_convert_i32_u; },
        convert_f32_u32 => {
            op(g, OP_prefix_fc);
            uleb(g, 1); // i32.trunc_sat_f32_u
            return Error.none;
        },
        convert_f32_i32 => {
            op(g, OP_prefix_fc);
            uleb(g, 0); // i32.trunc_sat_f32_s
            return Error.none;
        },
        convert_i32_f32 => { code = OP_f32_convert_i32_s; },
        bit_andnot => {
            // left & ~right, both already on the stack.
            i32Const(g, if byte_ { 0xff } else if u16_t { 0xffff } else { 0xffffffff });
            op(g, OP_i32_xor);
            op(g, OP_i32_and);
            return Error.none;
        },
        bit_not => {
            i32Const(g, if byte_ { 0xff } else if u16_t { 0xffff } else { 0xffffffff });
            op(g, OP_i32_xor);
            return Error.none;
        },
        bits => {
            if g.s.float_bits_canon_at_bits { canonicalizeF32StackAlways(g, f); }
            code = OP_i32_reinterpret_f32;
        },
        from_bits => { code = if tag == wasmty::Tag.u64_ { OP_f64_reinterpret_i64 } else { OP_f32_reinterpret_i32 }; },
        not_ => { code = OP_i32_eqz; },
        _ => {
            g.failOpen(m, id);
            g.put("scalar operation ");
            g.put(opName(op_));
            return g.failClose();
        },
    }
    op(g, code);
    if op_ == core::Op.div && (sbyte_ || i16_t) && !g.types.domainNoMin(operand) {
        let q = local32(g, f);
        ltee(g, q);
        i32Const(g, if sbyte_ { 128 } else { 32768 });
        op(g, OP_i32_eq);
        op(g, OP_if_);
        g.s.code.push(0x40);
        op(g, OP_unreachable_);
        op(g, OP_end);
        lget(g, q);
    }
    if !elide_narrow && (byte_ || sbyte_ || u16_t || i16_t) && (op_ == core::Op.add || op_ == core::Op.sub || op_ == core::Op.mul || op_ == core::Op.shift_left) { normalizeNarrow(g, tag); }
    if float && canonicalize && isCanonicalF32Op(op_) { canonicalizeF32Stack(g, f); }
    return Error.none;
}

fn matchUnsignedConstCmp(
    g: Generator&,
    f: const Fn&,
    m: const Module&,
    node_id: u32,
    is_or: bool,
) -> u32, u32, u32, u32, u32, bool {
    if node_id == 0 { return 0, 0, 0, 0, 0, false; }
    let n = m.node(node_id);
    if !isScalarOrAssocOp(n) { return 0, 0, 0, 0, 0, false; }
    var op_ = n.op;
    if op_ != core::Op.less && op_ != core::Op.less_equal &&
        op_ != core::Op.greater && op_ != core::Op.greater_equal {
        return 0, 0, 0, 0, 0, false;
    }
    var var_node: u32 = 0;
    var const_node: u32 = 0;
    var flipped = false;
    let ba = localRef(m, n.a);
    let bb = localRef(m, n.b);
    if ba != 0 && m.node(n.b).tag == core::Tag.constant {
        var_node = n.a;
        const_node = n.b;
    } else if bb != 0 && m.node(n.a).tag == core::Tag.constant {
        var_node = n.b;
        const_node = n.a;
        flipped = true;
    } else {
        return 0, 0, 0, 0, 0, false;
    }
    let var_b = localRef(m, var_node);
    let _, is_cell = withCellType(g, f, var_b);
    if is_cell { return 0, 0, 0, 0, 0, false; }
    let xv, xok = bindGet(g, f, var_b);
    if !xok || xv.len != 1 { return 0, 0, 0, 0, 0, false; }
    let xtag = tagOf(g, xv.ty);
    if xtag != wasmty::Tag.u8_ && xtag != wasmty::Tag.u16_ && xtag != wasmty::Tag.u32_ {
        return 0, 0, 0, 0, 0, false;
    }
    let cn = m.node(const_node);
    let max_v: u32 = if xtag == wasmty::Tag.u8_ { 255 } else if xtag == wasmty::Tag.u16_ { 65535 } else { 0xffffffff };
    let kval: u32 = if xtag == wasmty::Tag.u8_ { cn.a & 255 } else if xtag == wasmty::Tag.u16_ { cn.a & 65535 } else { cn.a };
    if flipped {
        match op_ {
            less => { op_ = core::Op.greater; },
            less_equal => { op_ = core::Op.greater_equal; },
            greater => { op_ = core::Op.less; },
            greater_equal => { op_ = core::Op.less_equal; },
            _ => {},
        }
    }
    if is_or {
        if op_ == core::Op.less {
            return var_b, w(g, xv, 0), kval, const_node, 1, true;
        }
        if op_ == core::Op.less_equal && kval < max_v {
            return var_b, w(g, xv, 0), kval + 1, const_node, 1, true;
        }
        if op_ == core::Op.greater {
            return var_b, w(g, xv, 0), kval, const_node, 2, true;
        }
        if op_ == core::Op.greater_equal && kval > 0 {
            return var_b, w(g, xv, 0), kval - 1, const_node, 2, true;
        }
    } else {
        if op_ == core::Op.greater_equal {
            return var_b, w(g, xv, 0), kval, const_node, 1, true;
        }
        if op_ == core::Op.greater && kval < max_v {
            return var_b, w(g, xv, 0), kval + 1, const_node, 1, true;
        }
        if op_ == core::Op.less_equal {
            return var_b, w(g, xv, 0), kval, const_node, 2, true;
        }
        if op_ == core::Op.less && kval > 0 {
            return var_b, w(g, xv, 0), kval - 1, const_node, 2, true;
        }
    }
    return 0, 0, 0, 0, 0, false;
}

recursive fn logical(g: Generator&, f: Fn&, id: u32, stack_result: bool = false) -> Val, Error {
    let n = g.units[f.unit - 1].node(id);
    // Fold unsigned range tests `(x < lo or x > hi)` -> `(x - lo) >_u (hi - lo)`
    // and `(x >= lo and x <= hi)` -> `(x - lo) <=_u (hi - lo)` for pure U8/U32 locals.
    {
        let m .= g.units[f.unit - 1];
        let is_or = n.op == core::Op.or_;
        let ba, la, va, ca, sa, oka = matchUnsignedConstCmp(g, f, m, n.a, is_or);
        if oka {
            let bb, _, vb, cb, sb, okb = matchUnsignedConstCmp(g, f, m, n.b, is_or);
            if okb && ba == bb && sa != sb {
                let lo = if sa == 1 { va } else { vb };
                let hi = if sa == 1 { vb } else { va };
                if lo <= hi {
                    reloc::unpatchableOperand(m.unit, ca);
                    reloc::unpatchableOperand(m.unit, cb);
                    lget(g, la);
                    if lo != 0 {
                        i32Const(g, lo);
                        op(g, OP_i32_sub);
                    }
                    i32Const(g, hi - lo);
                    if is_or { op(g, OP_i32_gt_u); } else { op(g, OP_i32_le_u); }
                    if stack_result { return Val { ty: wasmty::boolean }, Error.none; }
                    return pop(g, f, wasmty::boolean, id);
                }
            }
        }
    }
    var branchless = false;
    {
        let m .= g.units[f.unit - 1];
        // Keep cheap tests branchless. In control flow, skip a compound
        // RHS completely when the first test decides the branch.
        branchless = isPureBranchlessLogicalRhs(g, f, m, n.b) &&
            (!stack_result || isPureLogicalAtom(g, f, m, n.b));
    }
    if branchless {
        let left, lerr = pushCondition(g, f, n.a);
        if lerr != Error.none { return left, lerr; }
        if left.ty == wasmty::never { return left, Error.none; }
        let right, rerr = pushCondition(g, f, n.b);
        if rerr != Error.none { return right, rerr; }
        if right.ty == wasmty::never { return right, Error.none; }
        f.cond_snap.valid = false;
        if n.op == core::Op.and_ { op(g, OP_i32_and); }
        else { op(g, OP_i32_or); }
        if stack_result { return Val { ty: wasmty::boolean }, Error.none; }
        return pop(g, f, wasmty::boolean, id);
    }
    let left, error = pushCondition(g, f, n.a);
    if error != Error.none { return left, error; }
    let is_and = n.op == core::Op.and_;
    var lhs_has_snap = false;
    var lhs_snap = CondSnap {};
    if f.cond_snap.valid && f.cond_snap.unit == f.unit && f.cond_snap.node == n.a &&
        f.cond_snap.depth == f.depth && f.cond_snap.for_true == is_and {
        lhs_snap = f.cond_snap;
        lhs_has_snap = true;
        f.cond_snap.valid = false;
    }
    // Both arms produce one Bool directly on the stack. The right operand
    // may diverge on its own arm without making the expression diverge.
    let opened = open(g, f, OP_if_, VT_i32);
    if is_and {
        if lhs_has_snap { applyCondSnap(f, lhs_snap); }
        recordCondBounds(g, f, g.units[f.unit - 1], n.a, false);
        let mark = f.finite_f32_len;
        if g.s.float_bits_observable { guardF32(g, f, g.units[f.unit - 1], n.a); }
        let right, error = pushCondition(g, f, n.b, true);
        f.finite_f32_len = mark;
        if error != Error.none { return right, error; }
        if right.ty != wasmty::never {
            let merge_rhs = f.cond_snap.valid && f.cond_snap.unit == f.unit && f.cond_snap.node == n.b &&
                f.cond_snap.depth == opened && f.cond_snap.for_true;
            saveCondSnap(f, f.unit, id, opened, true, merge_rhs);
        } else {
            f.cond_snap.valid = false;
        }
        popCheckedArraysAt(f, opened);
        op(g, OP_else_);
        i32Const(g, 0);
    } else {
        i32Const(g, 1);
        popCheckedArraysAt(f, opened);
        op(g, OP_else_);
        if lhs_has_snap { applyCondSnap(f, lhs_snap); }
        recordCondBounds(g, f, g.units[f.unit - 1], n.a, true);
        let mark = f.finite_f32_len;
        if g.s.float_bits_observable { guardF32(g, f, g.units[f.unit - 1], n.a, 0, true); }
        let right, error = pushCondition(g, f, n.b, true);
        f.finite_f32_len = mark;
        if error != Error.none { return right, error; }
        if right.ty != wasmty::never {
            let merge_rhs = f.cond_snap.valid && f.cond_snap.unit == f.unit && f.cond_snap.node == n.b &&
                f.cond_snap.depth == opened && !f.cond_snap.for_true;
            saveCondSnap(f, f.unit, id, opened, false, merge_rhs);
        } else {
            f.cond_snap.valid = false;
        }
    }
    close(g, f);
    if stack_result { return Val { ty: wasmty::boolean }, Error.none; }
    return pop(g, f, wasmty::boolean, id);
}
