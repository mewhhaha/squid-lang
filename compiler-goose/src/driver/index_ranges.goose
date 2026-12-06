// Unsigned ranges describe values after evaluation. When an operation can wrap
// or the callee has no visible scalar body, keep the full range of the result.
namespace squid_index_proofs;
import .index_proofs;
import check.core;
import check.types;
import check.storage_types;
import check.storage_ops;
import backend.collection_ops;
import direct.function;
import reuse.principal_interface;

struct Interval {
    lo: u64,
    hi: u64,
}

struct ArgumentRange {
    binding: u32,
    value: Interval,
}

struct ArgumentRanges {
    len: i64 = 0,
    items: ArgumentRange[4] = [ArgumentRange {0, Interval {0, 0}}; 4],
}

struct GuardRange {
    op: Op = squid_check_core::Op.none,
    left: u32 = 0,
    right: u32 = 0,
}

struct ExtraGuards {
    len: i64 = 0,
    items: GuardRange[12] = [GuardRange {}; 12],
}

fn unsignedLimit(ty: u32) -> u64 {
    match ty {
        squid_check_types::u8_type => { return 255; },
        squid_check_types::u16_type => { return 65535; },
        squid_check_types::u32_type => { return 0xffffffff; },
        squid_check_types::u64_type => { return 0xffffffffffffffff; },
        _ => { return 0; },
    }
}
fn unsignedLimitIn(types, ty: u32) -> u64 {
    let ok, _, lo, hi, signed = squid_check_storage_types::intDomainBounds(types, ty);
    if ok && (!signed || (lo as! i64) >= 0) { return hi; }
    return unsignedLimit(ty);
}

fn isUnsignedTypeIn(types, ty: u32) -> bool {
    let ok, _, lo, _, signed = squid_check_storage_types::intDomainBounds(types, ty);
    if ok && (!signed || (lo as! i64) >= 0) { return true; }
    return unsignedLimit(ty) != 0;
}

fn isU32x4Type(types, ty: u32) -> bool {
    if ty == 0 { return false; }
    var t = ty;
    if types.node(t).tag == squid_check_types::Tag.usage { t = types.node(t).a; }
    let node = types.node(t);
    if node.tag != squid_check_types::Tag.product || node.b != 4 { return false; }
    for child in types.list(squid_check_types::List {node.a, node.b}) {
        if child != squid_check_types::u32_type { return false; }
    }
    return true;
}

fn scalarOperator(units: const Module[:], m: const Module&, n: squid_check_core::Node) -> Op {
    if n.tag == squid_check_core::Tag.scalar { return n.op; }
    if n.tag != squid_check_core::Tag.associated || n.c == 0 { return squid_check_core::Op.none; }
    let ty = m.typeOf(n.a);
    let ok_dom, dom_carrier, dom_lo, _, dom_signed = squid_check_storage_types::intDomainBounds(m.types, ty);
    let carrier = if ok_dom && (!dom_signed || (dom_lo as! i64) >= 0) { dom_carrier } else { ty };
    if unsignedLimit(carrier) == 0 { return squid_check_core::Op.none; }
    let target = methodTarget(units, m, carrier, n.c, squid_check_types::Operator.none);
    if target.binding == 0 { return squid_check_core::Op.none; }
    let defining .= units[target.unit - 1];
    let alias, found = squid_direct_function::primitiveAlias(defining, target.binding);
    if !found { return squid_check_core::Op.none; }
    let primitive = defining.primitive(alias);
    return if primitive.kind == squid_check_core::PrimitiveKind.scalar { primitive.op } else { squid_check_core::Op.none };
}

fn arithmetic(op: Op, left: Interval, right: Interval, max_value: u64) -> Interval {
    match op {
        add => {
            if right.hi <= max_value && left.hi <= max_value - right.hi {
                return Interval {left.lo + right.lo, left.hi + right.hi};
            }
        },
        sub => {
            if left.lo >= right.hi { return Interval {left.lo - right.hi, left.hi - right.lo}; }
        },
        mul => {
            if right.hi == 0 { return Interval {0, 0}; }
            if left.hi <= max_value / right.hi { return Interval {left.lo * right.lo, left.hi * right.hi}; }
        },
        div => {
            if right.lo > 0 { return Interval {left.lo / right.hi, left.hi / right.lo}; }
        },
        rem => {
            // Evaluation can trap on zero, but every resulting value is
            // below its divisor and no greater than the dividend.
            if right.hi > 0 { return Interval {0, min(left.hi, right.hi - 1)}; }
        },
        bit_and => { return Interval {0, min(left.hi, right.hi)}; },
        min => { return Interval {min(left.lo, right.lo), min(left.hi, right.hi)}; },
        max => { return Interval {max(left.lo, right.lo), max(left.hi, right.hi)}; },
        shift_right => {
            if right.lo == right.hi {
                let width_mask:u64 = if max_value == 0xffffffffffffffff {63} else {31};
                let shift = (right.lo & width_mask) as u32;
                return Interval {left.lo >> shift, left.hi >> shift};
            }
        },
        shift_left => {
            let width_mask: u64 = if max_value == 0xffffffffffffffff { 63 } else { 31 };
            if right.lo == right.hi {
                let shift = (right.lo & width_mask) as u32;
                if left.hi <= max_value >> shift { return Interval {left.lo << shift, left.hi << shift}; }
            } else if left.lo == 1 && left.hi == 1 {
                return Interval {1, (1 as u64) << (width_mask as u32)};
            }
        },
        _ => {},
    }
    return Interval {0, max_value};
}

fn referenceTarget(units: const Module[:], m: const Module&, target: BindingRef) -> BindingRef {
    var current = target;
    if current.unit == 0 { current.unit = m.unit; }
    for hop in 0..64 {
        if current.unit > units.len || current.binding == 0 { break; }
        let defining .= units[current.unit - 1];
        let binding = defining.binding(current.binding);
        if binding.kind != squid_reuse_principal_interface::Kind.external { return current; }
        current.binding = binding.target.binding;
        if binding.target.unit != 0 { current.unit = binding.target.unit; }
    }
    return BindingRef {binding: 0, ..};
}

fn constrainInterval(value: Interval, other: Interval, op: Op) -> Interval {
    var result = value;
    match op {
        less => { if other.hi != 0 { result.hi = min(value.hi, other.hi-1); } },
        less_equal => { result.hi = min(value.hi, other.hi); },
        greater => { if other.lo != 0xffffffffffffffff { result.lo = max(value.lo, other.lo+1); } },
        greater_equal => { result.lo = max(value.lo, other.lo); },
        equal => { result = Interval {max(value.lo, other.lo), min(value.hi, other.hi)}; },
        not_equal => {
            if other.lo == other.hi && value.lo != value.hi {
                if other.lo == value.lo { result.lo++; }
                if other.hi == value.hi { result.hi--; }
            }
        },
        _ => {},
    }
    return if result.lo <= result.hi { result } else { value };
}

fn reversedComparison(op: Op) -> Op {
    match op {
        less => { return squid_check_core::Op.greater; },
        less_equal => { return squid_check_core::Op.greater_equal; },
        greater => { return squid_check_core::Op.less; },
        greater_equal => { return squid_check_core::Op.less_equal; },
        _ => { return op; },
    }
}

fn aliasesBinding(m: const Module&, definitions: const u32[:], expr_id: u32, target: u32) -> bool {
    var cur = local(m, expr_id);
    for _ in 0..8 {
        if cur == 0 { return false; }
        if cur == target { return true; }
        if (cur as i64) >= definitions.len || definitions[cur] == 0 { return false; }
        cur = local(m, definitions[cur]);
    }
    return false;
}

fn clampToInterval(value: Interval, bounds: Interval) -> Interval {
    let lo = max(value.lo, bounds.lo);
    let hi = min(value.hi, bounds.hi);
    return if lo <= hi { Interval {lo, hi} } else { bounds };
}

fn simdScalarOutputRange(op: Op) -> Interval, bool {
    match op {
        i8x16_bitmask, i16x8_extract_lane_u => { return Interval {0, 65535}, true; },
        i16x8_bitmask, i8x16_extract_lane_u => { return Interval {0, 255}, true; },
        i32x4_bitmask => { return Interval {0, 15}, true; },
        _ => { return Interval {0, 0}, false; },
    }
}

recursive fn bindingRangeImpl(units: const Module[:], m: const Module&, definitions: const u32[:], binding: u32, ty: u32, facts: const Fact[:], substitutions: ArgumentRanges, budget: i64&, extra: ExtraGuards = ExtraGuards {}) -> Interval {
    let ok_dom, _, dom_lo, dom_hi, dom_signed = squid_check_storage_types::intDomainBounds(m.types, ty);
    let is_unsigned_dom = ok_dom && (!dom_signed || (dom_lo as! i64) >= 0);
    let limit = if is_unsigned_dom { dom_hi } else { unsignedLimit(ty) };
    let unknown = if is_unsigned_dom { Interval {dom_lo, dom_hi} } else { Interval {0, limit} };
    if binding == 0 || (limit == 0 && !is_unsigned_dom) || budget <= 0 { return unknown; }
    budget--;
    var value = unknown;
    var substituted = false;
    for si in 0..substitutions.len {
        let argument = substitutions.items[si];
        if argument.binding == binding {
            value = argument.value;
            substituted = true;
            break;
        }
    }
    if !substituted && (binding as i64) < definitions.len && definitions[binding] != 0 {
        value = numberRangeImpl(units, m, definitions, definitions[binding], facts, substitutions, budget, extra);
    } else if !substituted && budget > 4 {
        var found_mg = false;
        var mg_then: u32 = 0;
        var mg_else: u32 = 0;
        for mg in m.merges {
            if mg.result == binding {
                found_mg = true;
                mg_then = mg.then_binding;
                mg_else = mg.else_binding;
                break;
            }
        }
        if found_mg && (mg_then != 0 || mg_else != 0) {
            let if_id = findMergeOwnerIf(m, binding);
            let then_leaves = if_id != 0 && leavesSuite(m, m.node(if_id).b);
            let else_leaves = if_id != 0 && leavesSuite(m, m.node(if_id).c);
            var has_t = false;
            var rt = unknown;
            if mg_then != 0 && !then_leaves {
                has_t = true;
                let then_ty = m.binding(mg_then).ty;
                var next_extra = extra;
                if if_id != 0 {
                    var added: Fact[8] = [Fact {0, 0, ..}; 8];
                    var acount: i64 = 0;
                    collectGuardFacts(units, m, definitions, m.node(if_id).a, true, added[..], acount);
                    for ai in 0..acount {
                        if added[ai].comparison != squid_check_core::Op.none && next_extra.len < 12 {
                            next_extra.items[next_extra.len] = GuardRange { added[ai].comparison, added[ai].left, added[ai].right };
                            next_extra.len++;
                        }
                    }
                }
                rt = bindingRangeImpl(units, m, definitions, mg_then, then_ty, facts, substitutions, budget, next_extra);
            }
            var has_e = false;
            var re = unknown;
            if mg_else != 0 && !else_leaves {
                has_e = true;
                let else_ty = m.binding(mg_else).ty;
                var next_extra2 = extra;
                if if_id != 0 {
                    var added2: Fact[8] = [Fact {0, 0, ..}; 8];
                    var acount2: i64 = 0;
                    collectGuardFacts(units, m, definitions, m.node(if_id).a, false, added2[..], acount2);
                    for ai in 0..acount2 {
                        if added2[ai].comparison != squid_check_core::Op.none && next_extra2.len < 12 {
                            next_extra2.items[next_extra2.len] = GuardRange { added2[ai].comparison, added2[ai].left, added2[ai].right };
                            next_extra2.len++;
                        }
                    }
                }
                re = bindingRangeImpl(units, m, definitions, mg_else, else_ty, facts, substitutions, budget, next_extra2);
            }
            if has_t && has_e {
                value = Interval { min(rt.lo, re.lo), max(rt.hi, re.hi) };
            } else if has_t {
                value = rt;
            } else if has_e {
                value = re;
            }
        }
    }
    if is_unsigned_dom { value = clampToInterval(value, unknown); }
    // Pass 1: apply constant comparison facts first so recursive non-constant
    // guards (e.g. `w <= src.length - (y * w)`) cannot exhaust budget before
    // simple lower/upper bounds like `w >= 2` or `x != 0`.
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let bound = facts[fi];
        if bound.comparison != squid_check_core::Op.none {
            let left = if aliasesBinding(m, definitions, bound.left, binding) { binding } else { 0 };
            let right = if aliasesBinding(m, definitions, bound.right, binding) { binding } else { 0 };
            if left == binding || right == binding {
                let other_id = if left == binding { bound.right } else { bound.left };
                let on = m.node(other_id);
                if on.tag == squid_check_core::Tag.constant {
                    let compare = if left == binding { bound.comparison } else { reversedComparison(bound.comparison) };
                    let kv = (on.b as u64) << 32 | (on.a as u64);
                    value = constrainInterval(value, Interval {kv, kv}, compare);
                }
            }
        }
    }
    var ei: i64 = extra.len;
    while ei > 0 {
        ei--;
        let g = extra.items[ei];
        let left = if aliasesBinding(m, definitions, g.left, binding) { binding } else { 0 };
        let right = if aliasesBinding(m, definitions, g.right, binding) { binding } else { 0 };
        if left == binding || right == binding {
            let other_id = if left == binding { g.right } else { g.left };
            let on = m.node(other_id);
            if on.tag == squid_check_core::Tag.constant {
                let compare = if left == binding { g.op } else { reversedComparison(g.op) };
                let kv = (on.b as u64) << 32 | (on.a as u64);
                value = constrainInterval(value, Interval {kv, kv}, compare);
            }
        }
    }
    // Pass 2: apply loop bounds and non-constant comparison facts.
    fi = facts.len;
    while fi > 0 && budget > 0 {
        fi--;
        let bound = facts[fi];
        if bound.index == binding && bound.const_hi < 0xffffffffffffffff {
            value = constrainInterval(value, Interval {0, bound.const_hi}, squid_check_core::Op.less_equal);
        }
        if bound.index == binding && bound.loop_end != 0 {
            let end = numberRangeImpl(units, m, definitions, bound.loop_end, facts[..fi], substitutions, budget, extra);
            if bound.upper_only {
                value = constrainInterval(value, end, squid_check_core::Op.less_equal);
            } else if end.hi != 0 {
                value = constrainInterval(value, end, squid_check_core::Op.less);
            }
            if bound.loop_first != 0 && (bound.upper_only || end.hi != 0) {
                let first = numberRangeImpl(units, m, definitions, bound.loop_first, facts[..fi], substitutions, budget, extra);
                value = constrainInterval(value, first, squid_check_core::Op.greater_equal);
            }
        }
        if bound.comparison != squid_check_core::Op.none {
            let left = if aliasesBinding(m, definitions, bound.left, binding) { binding } else { 0 };
            let right = if aliasesBinding(m, definitions, bound.right, binding) { binding } else { 0 };
            if left == binding || right == binding {
                let other_id = if left == binding { bound.right } else { bound.left };
                if m.node(other_id).tag != squid_check_core::Tag.constant {
                    let compare = if left == binding { bound.comparison } else { reversedComparison(bound.comparison) };
                    let other = numberRangeImpl(units, m, definitions, other_id, facts[..fi], substitutions, budget, extra);
                    value = constrainInterval(value, other, compare);
                }
            }
        }
    }
    ei = extra.len;
    while ei > 0 && budget > 0 {
        ei--;
        let g = extra.items[ei];
        let left = if aliasesBinding(m, definitions, g.left, binding) { binding } else { 0 };
        let right = if aliasesBinding(m, definitions, g.right, binding) { binding } else { 0 };
        if left == binding || right == binding {
            let other_id = if left == binding { g.right } else { g.left };
            if m.node(other_id).tag != squid_check_core::Tag.constant {
                let compare = if left == binding { g.op } else { reversedComparison(g.op) };
                var prev_extra = extra;
                prev_extra.len = ei;
                let other = numberRangeImpl(units, m, definitions, other_id, facts, substitutions, budget, prev_extra);
                value = constrainInterval(value, other, compare);
            }
        }
    }
    if is_unsigned_dom { value = clampToInterval(value, unknown); }
    return value;
}

recursive fn numberRangeImpl(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32, facts: const Fact[:], substitutions: ArgumentRanges, budget: i64&, extra: ExtraGuards = ExtraGuards {}) -> Interval {
    let n = m.node(id);
    let ok_dom, _, dom_lo, dom_hi, dom_signed = squid_check_storage_types::intDomainBounds(m.types, n.ty);
    let is_unsigned_dom = ok_dom && (!dom_signed || (dom_lo as! i64) >= 0);
    let limit = if is_unsigned_dom { dom_hi } else { unsignedLimit(n.ty) };
    let unknown = if is_unsigned_dom { Interval {dom_lo, dom_hi} } else { Interval {0, limit} };
    if id == 0 || (limit == 0 && !is_unsigned_dom) || budget <= 0 { return unknown; }
    budget--;
    if n.tag == squid_check_core::Tag.constant {
        let value = (n.b as u64) << 32 | (n.a as u64);
        return Interval {value, value};
    }
    if n.tag == squid_check_core::Tag.scalar &&
        (n.op == squid_check_core::Op.trailing_zeros || n.op == squid_check_core::Op.leading_zeros || n.op == squid_check_core::Op.popcnt) {
        let max_bits: u64 = if m.typeOf(n.a) == squid_check_types::u64_type { 64 } else { 32 };
        return Interval {0, max_bits};
    }
    if n.tag == squid_check_core::Tag.scalar {
        let sr, is_simd = simdScalarOutputRange(n.op);
        if is_simd { return if is_unsigned_dom { clampToInterval(sr, unknown) } else { sr }; }
    }
    if n.tag == squid_check_core::Tag.scalar && n.op == squid_check_core::Op.numeric_convert {
        let inner = numberRangeImpl(units, m, definitions, n.a, facts, substitutions, budget, extra);
        if inner.hi <= limit { return if is_unsigned_dom { clampToInterval(inner, unknown) } else { inner }; }
        let src_ok, _, src_lo, src_hi, src_signed = squid_check_storage_types::intDomainBounds(m.types, m.typeOf(n.a));
        if src_ok && (!src_signed || (src_lo as! i64) >= 0) && src_hi <= limit {
            return if is_unsigned_dom { clampToInterval(Interval {src_lo, src_hi}, unknown) } else { Interval {src_lo, src_hi} };
        }
    }
    if n.tag == squid_check_core::Tag.reference {
        let binding = local(m, id);
        if binding != 0 && m.binding(binding).kind != squid_reuse_principal_interface::Kind.global {
            return bindingRangeImpl(units, m, definitions, binding, n.ty, facts, substitutions, budget, extra);
        }
        var value = unknown;
        let target = referenceTarget(units, m, m.reference(id));
        if target.binding != 0 {
            let defining .= units[target.unit - 1];
            let symbol = defining.binding(target.binding);
            let body .= defining.body(target.binding);
            if symbol.kind == squid_reuse_principal_interface::Kind.global && body && !body.runtime && !body.is_function {
                let origin = squid_direct_function::scratchReturned(defining, body.root);
                if origin != 0 && isUnsignedTypeIn(defining.types, defining.typeOf(origin)) {
                    value = numberRangeImpl(units, defining, [], origin, [], ArgumentRanges {}, budget);
                }
            }
        }
        return if is_unsigned_dom { clampToInterval(value, unknown) } else { value };
    }
    if n.tag == squid_check_core::Tag.if_value {
        var rt = numberRangeImpl(units, m, definitions, n.b, facts, substitutions, budget, extra);
        var re = numberRangeImpl(units, m, definitions, n.c, facts, substitutions, budget, extra);
        let cn = m.node(n.a);
        if budget > 4 && (cn.tag == squid_check_core::Tag.scalar || cn.tag == squid_check_core::Tag.associated) {
            let cop = scalarOperator(units, m, cn);
            if inverseComparison(cop) != squid_check_core::Op.none && isUnsignedTypeIn(m.types, m.typeOf(cn.a)) && m.typeOf(cn.b) == m.typeOf(cn.a) {
                let tb_a = sameTerm(units, m, definitions, n.b, cn.a);
                let tb_b = !tb_a && sameTerm(units, m, definitions, n.b, cn.b);
                let ec_a = sameTerm(units, m, definitions, n.c, cn.a);
                let ec_b = !ec_a && sameTerm(units, m, definitions, n.c, cn.b);
                if tb_a || tb_b || ec_a || ec_b {
                    let inv = inverseComparison(cop);
                    if tb_a || ec_a {
                        var cb: i64 = 12;
                        let rcb = numberRangeImpl(units, m, definitions, cn.b, facts, substitutions, cb, extra);
                        if tb_a { rt = constrainInterval(rt, rcb, cop); }
                        if ec_a { re = constrainInterval(re, rcb, inv); }
                    }
                    if tb_b || ec_b {
                        var ca: i64 = 12;
                        let rca = numberRangeImpl(units, m, definitions, cn.a, facts, substitutions, ca, extra);
                        if tb_b { rt = constrainInterval(rt, rca, reversedComparison(cop)); }
                        if ec_b { re = constrainInterval(re, rca, reversedComparison(inv)); }
                    }
                }
            }
        }
        let joined = Interval { if rt.lo < re.lo { rt.lo } else { re.lo }, if rt.hi > re.hi { rt.hi } else { re.hi } };
        return if is_unsigned_dom { clampToInterval(joined, unknown) } else { joined };
    }
    if n.tag == squid_check_core::Tag.call || n.tag == squid_check_core::Tag.apply {
        let mx, my, is_min = matchMinExpr(units, m, definitions, id);
        if is_min && isUnsignedTypeIn(m.types, m.typeOf(mx)) && isUnsignedTypeIn(m.types, m.typeOf(my)) {
            let rx = numberRangeImpl(units, m, definitions, mx, facts, substitutions, budget, extra);
            let ry = numberRangeImpl(units, m, definitions, my, facts, substitutions, budget, extra);
            let res = arithmetic(squid_check_core::Op.min, rx, ry, limit);
            return if is_unsigned_dom { clampToInterval(res, unknown) } else { res };
        }
        let gx, gy, is_max = matchMaxExpr(units, m, definitions, id);
        if is_max && isUnsignedTypeIn(m.types, m.typeOf(gx)) && isUnsignedTypeIn(m.types, m.typeOf(gy)) {
            let rx = numberRangeImpl(units, m, definitions, gx, facts, substitutions, budget, extra);
            let ry = numberRangeImpl(units, m, definitions, gy, facts, substitutions, budget, extra);
            let res = arithmetic(squid_check_core::Op.max, rx, ry, limit);
            return if is_unsigned_dom { clampToInterval(res, unknown) } else { res };
        }
        var cargs: u32[4] = [0; 4];
        var cargc: i64 = 0;
        var target = BindingRef {binding: 0, ..};
        if n.tag == squid_check_core::Tag.call {
            let call = m.call(id);
            if call.arguments.len > 4 || call.own != 0 { return unknown; }
            for a in call.arguments { cargs[cargc] = a; cargc++; }
            target = referenceTarget(units, m, call.target);
        } else {
            let t, fsym = unwrapCallTarget(units, m, id, cargs[..], cargc);
            if fsym != 0 || cargc > 4 { return unknown; }
            target = t;
        }
        if target.binding == 0 { return unknown; }
        let defining .= units[target.unit - 1];
        let alias, found = squid_direct_function::primitiveAlias(defining, target.binding);
        if found && cargc == 1 {
            let primitive = defining.primitive(alias);
            if primitive.kind == squid_check_core::PrimitiveKind.scalar {
                let sr, is_simd = simdScalarOutputRange(primitive.op);
                if is_simd { return if is_unsigned_dom { clampToInterval(sr, unknown) } else { sr }; }
                if isUnsignedTypeIn(m.types, m.typeOf(cargs[0])) && primitive.op == squid_check_core::Op.numeric_convert {
                    let left = numberRangeImpl(units, m, definitions, cargs[0], facts, substitutions, budget, extra);
                    if left.hi <= limit { return if is_unsigned_dom { clampToInterval(left, unknown) } else { left }; }
                    return unknown;
                }
            }
            return unknown;
        }
        if found && cargc == 2 {
            let primitive = defining.primitive(alias);
            if primitive.kind != squid_check_core::PrimitiveKind.scalar { return unknown; }
            let sr, is_simd = simdScalarOutputRange(primitive.op);
            if is_simd { return if is_unsigned_dom { clampToInterval(sr, unknown) } else { sr }; }
            if !isUnsignedTypeIn(m.types, m.typeOf(cargs[0])) || !isUnsignedTypeIn(m.types, m.typeOf(cargs[1])) { return unknown; }
            let left = numberRangeImpl(units, m, definitions, cargs[0], facts, substitutions, budget, extra);
            let right = numberRangeImpl(units, m, definitions, cargs[1], facts, substitutions, budget, extra);
            let res = arithmetic(primitive.op, left, right, limit);
            return if is_unsigned_dom { clampToInterval(res, unknown) } else { res };
        }
        let body .= defining.body(target.binding);
        if !body || !body.is_function { return unknown; }
        let parameters = defining.bodyParameters(body);
        if parameters.len != cargc { return unknown; }
        let result = squid_direct_function::scratchReturned(defining, body.root);
        if result == 0 { return unknown; }
        if defining.node(result).tag == squid_check_core::Tag.scalar {
            let sr, is_simd = simdScalarOutputRange(defining.node(result).op);
            if is_simd { return if is_unsigned_dom { clampToInterval(sr, unknown) } else { sr }; }
        }
        if !isUnsignedTypeIn(defining.types, defining.typeOf(result)) { return unknown; }
        var arguments = ArgumentRanges { len: parameters.len, .. };
        for param, index in parameters {
            if !isUnsignedTypeIn(defining.types, param.ty) || !isUnsignedTypeIn(m.types, m.typeOf(cargs[index])) {
                return unknown;
            }
            let value = numberRangeImpl(units, m, definitions, cargs[index], facts, substitutions, budget, extra);
            arguments.items[index] = ArgumentRange {param.binding, value};
        }
        let res = numberRangeImpl(units, defining, [], result, [], arguments, budget);
        return if is_unsigned_dom { clampToInterval(res, unknown) } else { res };
    }
    if n.tag == squid_check_core::Tag.project {
        let projection = m.projection(n.b);
        let source_ty = m.typeOf(n.a);
        let s_ok, s_carrier, s_lo, _, s_signed = squid_check_storage_types::intDomainBounds(m.types, source_ty);
        let lookup_ty = if s_ok && (!s_signed || (s_lo as! i64) >= 0) { s_carrier } else { source_ty };
        if projection.variants.len == 0 && unsignedLimit(lookup_ty) != 0 && projection.field != 0 {
            let target = methodTarget(units, m, lookup_ty, projection.field, squid_check_types::Operator.none);
            if target.binding != 0 {
                let defining .= units[target.unit - 1];
                let alias, found = squid_direct_function::primitiveAlias(defining, target.binding);
                var is_conv_or_id = found && defining.primitive(alias).op == squid_check_core::Op.numeric_convert;
                if !is_conv_or_id {
                    let body .= defining.body(target.binding);
                    if body && body.is_function {
                        let params = defining.bodyParameters(body);
                        let ret = squid_direct_function::scratchReturned(defining, body.root);
                        if params.len == 1 && ret != 0 && local(defining, ret) == params[0].binding {
                            is_conv_or_id = true;
                        }
                    }
                }
                if is_conv_or_id {
                    let source = numberRangeImpl(units, m, definitions, n.a, facts, substitutions, budget, extra);
                    if source.hi <= limit { return if is_unsigned_dom { clampToInterval(source, unknown) } else { source }; }
                }
            }
        }
        let owner = lengthOwner(units, m, id);
        if owner != 0 { return lengthRange(units, m, definitions, n.a, facts, budget); }
        return unknown;
    }
    if n.tag == squid_check_core::Tag.array_op && m.arrayOperation(id) == squid_backend_collection_ops::Op.length {
        return lengthRange(units, m, definitions, m.children(id)[0], facts, budget);
    }
    if is_unsigned_dom { return unknown; }
    if n.tag != squid_check_core::Tag.scalar && n.tag != squid_check_core::Tag.associated { return unknown; }
    if !isUnsignedTypeIn(m.types, m.typeOf(n.a)) { return unknown; }
    let op = scalarOperator(units, m, n);
    if op == squid_check_core::Op.none { return unknown; }
    let left = numberRangeImpl(units, m, definitions, n.a, facts, substitutions, budget, extra);
    if op == squid_check_core::Op.numeric_convert {
        return if left.hi <= limit { left } else { unknown };
    }
    if n.b == 0 || !isUnsignedTypeIn(m.types, m.typeOf(n.b)) { return unknown; }
    let right = numberRangeImpl(units, m, definitions, n.b, facts, substitutions, budget, extra);
    return arithmetic(op, left, right, limit);
}

struct U32x4ArgRange {
    binding: u32,
    hi: u64,
}

struct U32x4ArgRanges {
    len: i64 = 0,
    items: U32x4ArgRange[4] = [U32x4ArgRange {0, 0xffffffff}; 4],
}

fn straightLineReturned(m: const Module&, id: u32) -> u32 {
    var cur = squid_direct_function::scratchReturned(m, id);
    for _ in 0..8 {
        if cur == 0 { return 0; }
        let n = m.node(cur);
        if n.tag == squid_check_core::Tag.return_ {
            cur = n.a;
        } else if n.tag == squid_check_core::Tag.suite || n.tag == squid_check_core::Tag.block_ {
            let stmts = m.children(cur);
            if stmts.len == 0 { return 0; }
            for si in 0..(stmts.len - 1) {
                let sn = m.node(stmts[si]);
                if sn.tag != squid_check_core::Tag.bind && sn.tag != squid_check_core::Tag.pattern_bind { return 0; }
                if sn.tag == squid_check_core::Tag.pattern_bind && sn.c != 0 { return 0; }
            }
            cur = stmts[stmts.len - 1];
        } else {
            break;
        }
    }
    return cur;
}

recursive fn simdU32x4LaneHiImpl(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    id: u32,
    facts: const Fact[:],
    scalar_subs: ArgumentRanges,
    vec_subs: U32x4ArgRanges,
    budget: i64&,
) -> u64 {
    if id == 0 || budget <= 0 { return 0xffffffff; }
    budget--;
    let n = m.node(id);
    if n.tag == squid_check_core::Tag.reference {
        let binding = local(m, id);
        if binding != 0 && m.binding(binding).kind != squid_reuse_principal_interface::Kind.global {
            for si in 0..vec_subs.len {
                if vec_subs.items[si].binding == binding { return vec_subs.items[si].hi; }
            }
            if (binding as i64) < definitions.len && definitions[binding] != 0 {
                return simdU32x4LaneHiImpl(units, m, definitions, definitions[binding], facts, scalar_subs, vec_subs, budget);
            }
            return 0xffffffff;
        }
        let target = referenceTarget(units, m, m.reference(id));
        if target.binding != 0 {
            let defining .= units[target.unit - 1];
            let symbol = defining.binding(target.binding);
            let body .= defining.body(target.binding);
            if symbol.kind == squid_reuse_principal_interface::Kind.global && body && !body.runtime && !body.is_function {
                let ret = straightLineReturned(defining, body.root);
                if ret != 0 {
                    if defining.unit == m.unit {
                        return simdU32x4LaneHiImpl(units, defining, definitions, ret, [], ArgumentRanges {}, U32x4ArgRanges {}, budget);
                    }
                    return simdU32x4LaneHiImpl(units, defining, [], ret, [], ArgumentRanges {}, U32x4ArgRanges {}, budget);
                }
            }
        }
        return 0xffffffff;
    }
    if n.tag == squid_check_core::Tag.product && n.b == 4 {
        let ch = m.children(id);
        var max_hi: u64 = 0;
        for c in ch {
            let r = numberRangeImpl(units, m, definitions, c, facts, scalar_subs, budget);
            if r.hi > max_hi { max_hi = r.hi; }
        }
        return min(max_hi, 0xffffffff as u64);
    }
    if n.tag == squid_check_core::Tag.scalar {
        match n.op {
            bit_and, min => {
                let ha = simdU32x4LaneHiImpl(units, m, definitions, n.a, facts, scalar_subs, vec_subs, budget);
                let hb = simdU32x4LaneHiImpl(units, m, definitions, n.b, facts, scalar_subs, vec_subs, budget);
                return min(ha, hb);
            },
            max => {
                let ha = simdU32x4LaneHiImpl(units, m, definitions, n.a, facts, scalar_subs, vec_subs, budget);
                let hb = simdU32x4LaneHiImpl(units, m, definitions, n.b, facts, scalar_subs, vec_subs, budget);
                return max(ha, hb);
            },
            add => {
                let ha = simdU32x4LaneHiImpl(units, m, definitions, n.a, facts, scalar_subs, vec_subs, budget);
                let hb = simdU32x4LaneHiImpl(units, m, definitions, n.b, facts, scalar_subs, vec_subs, budget);
                if ha <= (0xffffffff as u64) - hb { return ha + hb; }
                return 0xffffffff;
            },
            mul => {
                let ha = simdU32x4LaneHiImpl(units, m, definitions, n.a, facts, scalar_subs, vec_subs, budget);
                let hb = simdU32x4LaneHiImpl(units, m, definitions, n.b, facts, scalar_subs, vec_subs, budget);
                if hb == 0 { return 0; }
                if ha <= (0xffffffff as u64) / hb { return ha * hb; }
                return 0xffffffff;
            },
            shift_right => {
                let r_sh = numberRangeImpl(units, m, definitions, n.b, facts, scalar_subs, budget);
                if r_sh.lo == r_sh.hi {
                    let sh = (r_sh.lo & 31) as u32;
                    let ha = simdU32x4LaneHiImpl(units, m, definitions, n.a, facts, scalar_subs, vec_subs, budget);
                    return ha >> sh;
                }
                return 0xffffffff;
            },
            i32x4_extadd_pairwise_i16x8_u => { return 131070; },
            swizzle => {
                return simdU32x4LaneHiImpl(units, m, definitions, n.b, facts, scalar_subs, vec_subs, budget);
            },
            broadcast => {
                return simdU32x4LaneHiImpl(units, m, definitions, n.a, facts, scalar_subs, vec_subs, budget);
            },
            _ => { return 0xffffffff; },
        }
    }
    if n.tag == squid_check_core::Tag.call || n.tag == squid_check_core::Tag.apply {
        var cargs: u32[8] = [0; 8];
        var cargc: i64 = 0;
        var target = BindingRef {binding: 0, ..};
        if n.tag == squid_check_core::Tag.call {
            let call = m.call(id);
            if call.arguments.len > 8 || call.own != 0 { return 0xffffffff; }
            for a in call.arguments { cargs[cargc] = a; cargc++; }
            target = referenceTarget(units, m, call.target);
        } else {
            let t, fsym = unwrapCallTarget(units, m, id, cargs[..], cargc);
            if fsym != 0 || cargc > 8 { return 0xffffffff; }
            target = t;
        }
        if target.binding == 0 { return 0xffffffff; }
        let defining .= units[target.unit - 1];
        let body .= defining.body(target.binding);
        if !body || !body.is_function { return 0xffffffff; }
        let params = defining.bodyParameters(body);
        if params.len != cargc { return 0xffffffff; }
        let ret = straightLineReturned(defining, body.root);
        if ret == 0 { return 0xffffffff; }
        var next_scalar = ArgumentRanges {};
        var next_vec = U32x4ArgRanges {};
        for p, pi in params {
            if isUnsignedTypeIn(defining.types, p.ty) && isUnsignedTypeIn(m.types, m.typeOf(cargs[pi])) && next_scalar.len < 4 {
                let rv = numberRangeImpl(units, m, definitions, cargs[pi], facts, scalar_subs, budget);
                next_scalar.items[next_scalar.len] = ArgumentRange {p.binding, rv};
                next_scalar.len++;
            } else if isU32x4Type(defining.types, p.ty) && isU32x4Type(m.types, m.typeOf(cargs[pi])) && next_vec.len < 4 {
                let vh = simdU32x4LaneHiImpl(units, m, definitions, cargs[pi], facts, scalar_subs, vec_subs, budget);
                next_vec.items[next_vec.len] = U32x4ArgRange {p.binding, vh};
                next_vec.len++;
            }
        }
        if defining.unit == m.unit {
            return simdU32x4LaneHiImpl(units, defining, definitions, ret, [], next_scalar, next_vec, budget);
        }
        return simdU32x4LaneHiImpl(units, defining, [], ret, [], next_scalar, next_vec, budget);
    }
    return 0xffffffff;
}

fn simdU32x4LaneHi(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32, facts: const Fact[:], budget: i64&) -> u64 {
    return simdU32x4LaneHiImpl(units, m, definitions, id, facts, ArgumentRanges {}, U32x4ArgRanges {}, budget);
}

fn numberRange(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32, facts: const Fact[:], substitutions: const ArgumentRange[:], budget: i64&) -> Interval {
    var args = ArgumentRanges {};
    for arg, i in substitutions {
        if i >= 4 { break; }
        args.items[i] = arg;
        args.len = i + 1;
    }
    return numberRangeImpl(units, m, definitions, id, facts, args, budget);
}

recursive fn lengthRange(units: const Module[:], m: const Module&, definitions: const u32[:], owner: u32, facts: const Fact[:], budget: i64&) -> Interval {
    var result = lengthRangeInner(units, m, definitions, owner, facts, budget);
    if owner != 0 {
        let min_opt = squid_check_storage_types::minLengthOf(m.types, m.typeOf(owner));
        if min_opt.present && (min_opt.value as u64) > result.lo && (min_opt.value as u64) <= result.hi {
            result.lo = min_opt.value as u64;
        }
    }
    return result;
}
recursive fn lengthRangeInner(units: const Module[:], m: const Module&, definitions: const u32[:], owner: u32, facts: const Fact[:], budget: i64&) -> Interval {
    let unknown = Interval {0, 0xffffffff};
    if owner == 0 || budget <= 0 { return unknown; }
    budget--;
    let n = m.node(owner);
    if n.tag == squid_check_core::Tag.reference {
        let binding = local(m, owner);
        let inv_pos = lastOwnerInvalidation(m, definitions, binding, facts);
        var length = unknown;
        if inv_pos < 0 {
            let lit_len, lit_known = literalLength(m, owner);
            if lit_known { return Interval {lit_len as u64, lit_len as u64}; }
            let next = origin(m, definitions, owner);
            if next != owner { length = lengthRange(units, m, definitions, next, facts, budget); }
            else {
                let target = referenceTarget(units, m, m.reference(owner));
                if target.binding != 0 {
                    let defining .= units[target.unit - 1];
                    let symbol = defining.binding(target.binding);
                    let body .= defining.body(target.binding);
                    if symbol.kind == squid_reuse_principal_interface::Kind.global && body && !body.runtime && !body.is_function {
                        let init = squid_direct_function::scratchReturned(defining, body.root);
                        if init != 0 {
                            length = lengthRange(units, defining, [], init, [], budget);
                        }
                    }
                }
            }
        }
        let min_fi = if inv_pos >= 0 { inv_pos + 1 } else { 0 };
        var fi: i64 = facts.len;
        while fi > min_fi && budget > 0 {
            fi--;
            let current = facts[fi];
            if current.exact_len_owner != 0 && keepsLength(m, definitions, binding, current.exact_len_owner) {
                if current.exact_len_start == 0 {
                    let bound = numberRangeImpl(units, m, definitions, current.exact_len_node, facts[..fi], ArgumentRanges {}, budget);
                    length = constrainInterval(length, bound, squid_check_core::Op.equal);
                } else {
                    let r_end = numberRangeImpl(units, m, definitions, current.exact_len_node, facts[..fi], ArgumentRanges {}, budget);
                    let r_start = numberRangeImpl(units, m, definitions, current.exact_len_start, facts[..fi], ArgumentRanges {}, budget);
                    if r_end.lo >= r_start.hi {
                        let span_iv = Interval { r_end.lo - r_start.hi, r_end.hi - r_start.lo };
                        length = constrainInterval(length, span_iv, squid_check_core::Op.equal);
                    }
                }
            }
            if current.comparison != squid_check_core::Op.none {
                let left = lengthOwner(units, m, current.left);
                let right = lengthOwner(units, m, current.right);
                if keepsLength(m, definitions, binding, left) {
                    let bound = numberRangeImpl(units, m, definitions, current.right, facts[..fi], ArgumentRanges {}, budget);
                    length = constrainInterval(length, bound, current.comparison);
                } else if keepsLength(m, definitions, binding, right) {
                    let bound = numberRangeImpl(units, m, definitions, current.left, facts[..fi], ArgumentRanges {}, budget);
                    length = constrainInterval(length, bound, reversedComparison(current.comparison));
                }
            }
        }
        return length;
    }
    let length, known = literalLength(m, owner);
    if known { return Interval {length as u64, length as u64}; }
    if n.tag == squid_check_core::Tag.project {
        let projection = m.projection(n.b);
        let sp = m.fieldSpelling(projection.field);
        if sp.present && sp.value == "copy" && squid_check_storage_types::arrayElement(m.types, m.typeOf(n.a)).present {
            return lengthRange(units, m, definitions, n.a, facts, budget);
        }
    }
    if n.tag == squid_check_core::Tag.update {
        let selectors = m.updateSelectors(owner);
        if selectors.len != 0 && selectors[0].kind == squid_check_core::UpdateKind.index {
            return lengthRange(units, m, definitions, m.updateInfo(owner).root, facts, budget);
        }
    }
    if n.tag == squid_check_core::Tag.array_op {
        let op = m.arrayOperation(owner);
        let args = m.children(owner);
        if op == squid_backend_collection_ops::Op.fill || op == squid_backend_collection_ops::Op.generate {
            return numberRangeImpl(units, m, definitions, args[0], facts, ArgumentRanges {}, budget);
        }
        if op == squid_backend_collection_ops::Op.set ||
            op == squid_backend_collection_ops::Op.simd_store ||
            op == squid_backend_collection_ops::Op.simd_store_u8x16 ||
            op == squid_backend_collection_ops::Op.simd_store_u16x8 ||
            op == squid_backend_collection_ops::Op.simd_store_u64x2 ||
            op == squid_backend_collection_ops::Op.simd_store_f64x2 {
            return lengthRange(units, m, definitions, args[0], facts, budget);
        }
        if op == squid_backend_collection_ops::Op.concat && args.len >= 2 {
            let left = lengthRange(units, m, definitions, args[0], facts, budget);
            let right = lengthRange(units, m, definitions, args[1], facts, budget);
            return arithmetic(squid_check_core::Op.add, left, right, 0xffffffff);
        }
    }
    if n.tag == squid_check_core::Tag.storage {
        let args = m.children(owner);
        if n.c == squid_check_storage_ops::opCode(squid_check_storage_ops::Op.with_capacity) { return Interval {0, 0}; }
        if n.c == squid_check_storage_ops::opCode(squid_check_storage_ops::Op.view) {
            let start = numberRangeImpl(units, m, definitions, args[1], facts, ArgumentRanges {}, budget);
            let end = numberRangeImpl(units, m, definitions, args[2], facts, ArgumentRanges {}, budget);
            return arithmetic(squid_check_core::Op.sub, end, start, 0xffffffff);
        }
        if n.c == squid_check_storage_ops::opCode(squid_check_storage_ops::Op.full_view) ||
            n.c == squid_check_storage_ops::opCode(squid_check_storage_ops::Op.copy) ||
            n.c == squid_check_storage_ops::opCode(squid_check_storage_ops::Op.reserve) ||
            n.c == squid_check_storage_ops::opCode(squid_check_storage_ops::Op.reverse) ||
            n.c == squid_check_storage_ops::opCode(squid_check_storage_ops::Op.from_frozen) {
            return lengthRange(units, m, definitions, args[0], facts, budget);
        }
        if n.c == squid_check_storage_ops::opCode(squid_check_storage_ops::Op.ramp) && args.len >= 3 {
            return numberRangeImpl(units, m, definitions, args[2], facts, ArgumentRanges {}, budget);
        }
        if n.c == squid_check_storage_ops::opCode(squid_check_storage_ops::Op.repeat) && args.len >= 2 {
            return numberRangeImpl(units, m, definitions, args[0], facts, ArgumentRanges {}, budget);
        }
        if n.c == squid_check_storage_ops::opCode(squid_check_storage_ops::Op.concat) && args.len >= 2 {
            let left = lengthRange(units, m, definitions, args[0], facts, budget);
            let right = lengthRange(units, m, definitions, args[1], facts, budget);
            return arithmetic(squid_check_core::Op.add, left, right, 0xffffffff);
        }
        if (n.c == squid_check_storage_ops::opCode(squid_check_storage_ops::Op.push) ||
            n.c == squid_check_storage_ops::opCode(squid_check_storage_ops::Op.push_sized) ||
            n.c == squid_check_storage_ops::opCode(squid_check_storage_ops::Op.push_front)) && args.len != 0 {
            var cut: i64 = facts.len;
            var fi: i64 = 0;
            while fi < facts.len {
                if facts[fi].invalidated_by == owner { cut = fi; break; }
                fi++;
            }
            let prev = lengthRange(units, m, definitions, args[0], facts[..cut], budget);
            return arithmetic(squid_check_core::Op.add, prev, Interval {1, 1}, 0xffffffff);
        }
    }
    if n.tag == squid_check_core::Tag.call || n.tag == squid_check_core::Tag.apply {
        let same_o, exact_l, add_c = callLengthExpr(units, m, owner);
        if exact_l != 0 {
            return numberRangeImpl(units, m, definitions, exact_l, facts, ArgumentRanges {}, budget);
        }
        if same_o != 0 {
            let prev = lengthRange(units, m, definitions, same_o, facts, budget);
            if add_c == 0 { return prev; }
            return arithmetic(squid_check_core::Op.add, prev, Interval {add_c as u64, add_c as u64}, 0xffffffff);
        }
        var cargs: u32[8] = [0; 8];
        var cargc: i64 = 0;
        let target, fsym = unwrapCallTarget(units, m, owner, cargs[..], cargc);
        if fsym != 0 && cargc >= 2 {
            let sp = m.fieldSpelling(fsym);
            if sp.present && sp.value == "concat" {
                let left = lengthRange(units, m, definitions, cargs[0], facts, budget);
                let right = lengthRange(units, m, definitions, cargs[1], facts, budget);
                return arithmetic(squid_check_core::Op.add, left, right, 0xffffffff);
            }
        }
        if target.binding != 0 {
            let csum = summarizeCalleeReturnLength(units, target, 0);
            if csum.kind == 3 {
                return Interval {csum.const_len as u64, csum.const_len as u64};
            }
        }
    }
    if n.tag == squid_check_core::Tag.spark {
        let sinfo = m.sparkInfo(owner);
        if sinfo.is_range && m.sparkExtraDimCount(owner) == 0 {
            let start = numberRangeImpl(units, m, definitions, sinfo.source, facts, ArgumentRanges {}, budget);
            let end = numberRangeImpl(units, m, definitions, sinfo.end, facts, ArgumentRanges {}, budget);
            if end.lo >= start.hi {
                return arithmetic(squid_check_core::Op.sub, end, start, 0xffffffff);
            }
        }
    }
    return unknown;
}
