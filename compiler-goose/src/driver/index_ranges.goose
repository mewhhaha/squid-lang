// Unsigned ranges describe values after evaluation. When an operation can wrap
// or the callee has no visible scalar body, keep the full range of the result.
namespace squid_index_proofs;
namespace collections = squid_backend_collection_ops;
namespace core = squid_check_core;
namespace ops = squid_check_storage_ops;
namespace storage = squid_check_storage_types;
namespace types = squid_check_types;
namespace iface = squid_reuse_principal_interface;
import .index_proofs;
import check.core;
import check.types;
import check.storage_types;
import check.storage_ops;
import check.typed_staging;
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
    op: Op = core::Op.none,
    left: u32 = 0,
    right: u32 = 0,
}

struct ExtraGuards {
    len: i64 = 0,
    items: GuardRange[12] = [GuardRange {}; 12],
}

fn unsignedLimit(ty: u32) -> u64 {
    match ty {
        types::u8_type => { return 255; },
        types::u16_type => { return 65535; },
        types::u32_type => { return 0xffffffff; },
        types::u64_type => { return 0xffffffffffffffff; },
        _ => { return 0; },
    }
}

fn isUnsignedTypeIn(types, ty: u32) -> bool {
    let ok, _, lo, _, signed = storage::intDomainBounds(types, ty);
    if ok && (!signed || (lo as! i64) >= 0) { return true; }
    return unsignedLimit(ty) != 0;
}

fn isV128PairType(types, ty: u32) -> bool {
    if ty == 0 { return false; }
    var t = ty;
    if types.node(t).tag == types::Tag.usage { t = types.node(t).a; }
    let node = types.node(t);
    if node.tag != types::Tag.product || node.b != 2 { return false; }
    for child in types.list(types::List {node.a, node.b}) {
        if child != types::u64_type { return false; }
    }
    return true;
}

fn isU32x4Type(types, ty: u32) -> bool {
    if ty == 0 { return false; }
    var t = ty;
    if types.node(t).tag == types::Tag.usage { t = types.node(t).a; }
    let node = types.node(t);
    if node.tag != types::Tag.product || node.b != 4 { return false; }
    for child in types.list(types::List {node.a, node.b}) {
        if child != types::u32_type { return false; }
    }
    return true;
}

fn scalarOperator(units: const Module[:], m: const Module&, n: core::Node) -> Op {
    if n.tag == core::Tag.scalar { return n.op; }
    if n.tag != core::Tag.associated || n.c == 0 { return core::Op.none; }
    let ty = m.typeOf(n.a);
    let ok_dom, dom_carrier, dom_lo, _, dom_signed = storage::intDomainBounds(m.types, ty);
    let carrier = if ok_dom && (!dom_signed || (dom_lo as! i64) >= 0) { dom_carrier } else { ty };
    if unsignedLimit(carrier) == 0 { return core::Op.none; }
    return scalarMethod(units, m, carrier, n.c);
}

fn scalarMethod(units: const Module[:], m: const Module&, carrier: u32, member: u32) -> Op {
    let target = methodTarget(units, m, carrier, member, types::Operator.none);
    if target.binding == 0 { return core::Op.none; }
    let defining .= units[target.unit - 1];
    let alias, found = squid_direct_function::primitiveAlias(defining, target.binding);
    if !found { return core::Op.none; }
    let primitive = defining.primitive(alias);
    return if primitive.kind == core::PrimitiveKind.scalar { primitive.op } else { core::Op.none };
}

fn bitCover(v: u64) -> u64 {
    var x = v;
    x |= x >> 1;
    x |= x >> 2;
    x |= x >> 4;
    x |= x >> 8;
    x |= x >> 16;
    x |= x >> 32;
    return x;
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
            // Evaluation traps on zero, so every resulting divisor is >= max(right.lo, 1).
            if right.hi > 0 {
                let d_lo = if right.lo > 0 { right.lo } else { 1 };
                return Interval {left.lo / right.hi, left.hi / d_lo};
            }
        },
        rem => {
            // Evaluation can trap on zero, but every resulting value is
            // below its divisor and no greater than the dividend.
            if right.hi > 0 {
                if left.hi < right.lo { return Interval {left.lo, left.hi}; }
                return Interval {0, min(left.hi, right.hi - 1)};
            }
        },
        bit_and => {
            if left.lo == left.hi && right.lo == right.hi {
                let v = left.lo & right.lo;
                return Interval {v, v};
            }
            return Interval {0, min(left.hi, right.hi)};
        },
        bit_or => {
            if left.lo == left.hi && right.lo == right.hi {
                let v = left.lo | right.lo;
                return Interval {v, v};
            }
            let hi_cov = bitCover(left.hi | right.hi);
            let hi_sum = if right.hi <= max_value && left.hi <= max_value - right.hi { left.hi + right.hi } else { max_value };
            return Interval {max(left.lo, right.lo), min(max_value, min(hi_cov, hi_sum))};
        },
        bit_xor => {
            if left.lo == left.hi && right.lo == right.hi {
                let v = left.lo ^ right.lo;
                return Interval {v, v};
            }
            return Interval {0, min(max_value, bitCover(left.hi | right.hi))};
        },
        min => { return Interval {min(left.lo, right.lo), min(left.hi, right.hi)}; },
        max => { return Interval {max(left.lo, right.lo), max(left.hi, right.hi)}; },
        shift_right => {
            let width_mask: u64 = if max_value == 0xffffffffffffffff { 63 } else { 31 };
            if right.lo == right.hi {
                let shift = (right.lo & width_mask) as u32;
                return Interval {left.lo >> shift, left.hi >> shift};
            }
            if right.hi <= width_mask {
                return Interval {left.lo >> (right.hi as u32), left.hi >> (right.lo as u32)};
            }
            return Interval {0, left.hi};
        },
        shift_left => {
            let width_mask: u64 = if max_value == 0xffffffffffffffff { 63 } else { 31 };
            if right.lo == right.hi {
                let shift = (right.lo & width_mask) as u32;
                if left.hi <= max_value >> shift { return Interval {left.lo << shift, left.hi << shift}; }
            } else if right.hi <= width_mask && left.hi <= (max_value >> (right.hi as u32)) {
                return Interval {left.lo << (right.lo as u32), left.hi << (right.hi as u32)};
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
        if binding.kind != iface::Kind.external { return current; }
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
        less => { return core::Op.greater; },
        less_equal => { return core::Op.greater_equal; },
        greater => { return core::Op.less; },
        greater_equal => { return core::Op.less_equal; },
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
    let ok_dom, _, dom_lo, dom_hi, dom_signed = storage::intDomainBounds(m.types, ty);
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
        var def_bud: i64 = if budget > 20 { budget - 16 } else { budget };
        let def_start = def_bud;
        value = numberRangeImpl(units, m, definitions, definitions[binding], facts, substitutions, def_bud, extra);
        let used = def_start - def_bud;
        if used >= budget { budget = 0; } else { budget -= used; }
    } else if !substituted && budget > 4 {
        let mg_then, mg_else, if_id, found_mg = carryMerge(m, definitions, binding);
        if found_mg && (mg_then != 0 || mg_else != 0) {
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
                        if added[ai].comparison != core::Op.none && next_extra.len < 12 {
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
                        if added2[ai].comparison != core::Op.none && next_extra2.len < 12 {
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
        if bound.comparison != core::Op.none {
            let left = if aliasesBinding(m, definitions, bound.left, binding) { binding } else { 0 };
            let right = if aliasesBinding(m, definitions, bound.right, binding) { binding } else { 0 };
            if left == binding || right == binding {
                let other_id = if left == binding { bound.right } else { bound.left };
                let on = m.node(other_id);
                if on.tag == core::Tag.constant {
                    let compare = if left == binding { bound.comparison } else { reversedComparison(bound.comparison) };
                    let kv = (on.b as u64) << 32 | (literalWord(m, on) as u64);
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
            if on.tag == core::Tag.constant {
                let compare = if left == binding { g.op } else { reversedComparison(g.op) };
                let kv = (on.b as u64) << 32 | (literalWord(m, on) as u64);
                value = constrainInterval(value, Interval {kv, kv}, compare);
            }
        }
    }
    // Pass 2: apply loop bounds and non-constant comparison facts.
    fi = facts.len;
    while fi > 0 && budget > 0 {
        fi--;
        let bound = facts[fi];
        if bound.index == binding && bound.const_lo > 0 {
            value = constrainInterval(value, Interval {bound.const_lo, 0xffffffffffffffff}, core::Op.greater_equal);
        }
        if bound.index == binding && bound.const_hi < 0xffffffffffffffff {
            value = constrainInterval(value, Interval {0, bound.const_hi}, core::Op.less_equal);
        }
        if bound.inv_unit != 0 && (bound.inv_unit as i64) <= units.len {
            let du .= units[bound.inv_unit - 1];
            if (bound.inv_index as i64) < du.invariants.len {
                let inv = du.invariants[bound.inv_index];
                if core::isFloatInvariant(inv) { continue; }
                if inv.rhs_op == 0 && !inv.lhs_is_len && bound.inv_lhs_b == binding && inv.rhs1_slot == 0xffffffff {
                    value = constrainInterval(value, Interval { inv.rhs1_const as u64, inv.rhs1_const as u64 }, invariantCmpOp(inv.cmp_op));
                }
                if inv.rhs_op == 0 && !inv.rhs1_is_len && bound.inv_rhs1_b == binding && inv.lhs_slot == 0xffffffff {
                    value = constrainInterval(value, Interval { inv.lhs_const as u64, inv.lhs_const as u64 }, reversedComparison(invariantCmpOp(inv.cmp_op)));
                }
            }
        }
        if bound.index == binding && bound.loop_end != 0 {
            let end = numberRangeImpl(units, m, definitions, bound.loop_end, facts[..fi], substitutions, budget, extra);
            if bound.upper_only {
                value = constrainInterval(value, end, core::Op.less_equal);
            } else if end.hi != 0 {
                value = constrainInterval(value, end, core::Op.less);
            }
            if bound.loop_first != 0 && (bound.upper_only || end.hi != 0) {
                let first = numberRangeImpl(units, m, definitions, bound.loop_first, facts[..fi], substitutions, budget, extra);
                value = constrainInterval(value, first, core::Op.greater_equal);
            }
        }
        if bound.comparison != core::Op.none {
            let left = if aliasesBinding(m, definitions, bound.left, binding) { binding } else { 0 };
            let right = if aliasesBinding(m, definitions, bound.right, binding) { binding } else { 0 };
            if left == binding || right == binding {
                let other_id = if left == binding { bound.right } else { bound.left };
                if m.node(other_id).tag != core::Tag.constant {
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
            if m.node(other_id).tag != core::Tag.constant {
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

// Exact floor upper bound in U32 for an IEEE-754 F32 bit pattern.
// Returns (floor_hi, valid); NaN and +Inf return (0, false), <= 0.0 returns (0, true).
fn f32BitsFloorU32(bits: u32) -> u64, bool {
    let sign = bits >> 31;
    let exp = (bits >> 23) & 0xff;
    let mant = bits & 0x7fffff;
    if exp == 0xff {
        if sign == 1 && mant == 0 { return 0, true; }
        return 0, false;
    }
    if sign == 1 || exp < 127 { return 0, true; }
    let shift = (exp as i32) - 127;
    if shift >= 32 { return 0, false; }
    let sig: u64 = ((1 as u64) << 23) | (mant as u64);
    if shift >= 23 { return sig << ((shift - 23) as u32), true; }
    return sig >> ((23 - shift) as u32), true;
}

struct FloatArgBound { binding: u32 = 0, hi: u64 = 0, valid: bool = false }
struct FloatArgBounds { items: FloatArgBound[4] = [FloatArgBound {}; 4], len: i64 = 0 }

// Sound upper bound for `i32.trunc_sat_f32_u(expr)` (maps NaN and <= 0.0 to 0).
// Every finite upper bound `hi` on `min`/`clamp`/`floor`/`trunc`/literal/exact `U32.to_f32`
// yields `i32.trunc_sat_f32_u(expr) <= hi` unconditionally, even on NaN inputs.
recursive fn floatUpperBoundU32(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32, facts: const Fact[:], substitutions: ArgumentRanges, fsubs: FloatArgBounds, budget: i64&, depth: i64 = 0) -> u64, bool {
    if id == 0 || depth > 8 || budget <= 0 { return 0, false; }
    budget--;
    let src = origin(m, definitions, id);
    if src == 0 { return 0, false; }
    let n = m.node(src);
    if n.tag == core::Tag.reference {
        let b = local(m, src);
        for i in 0..fsubs.len {
            if fsubs.items[i].binding == b {
                if fsubs.items[i].valid { return fsubs.items[i].hi, true; }
                return 0, false;
            }
        }
        let target = referenceTarget(units, m, m.reference(src));
        if target.binding != 0 {
            let defining .= units[target.unit - 1];
            let symbol = defining.binding(target.binding);
            let body .= defining.body(target.binding);
            if symbol.kind == iface::Kind.global && body && !body.is_function {
                let init = squid_direct_function::scratchReturned(defining, body.root);
                if init != 0 {
                    return floatUpperBoundU32(units, defining, [], init, [], ArgumentRanges {}, FloatArgBounds {}, budget, depth + 1);
                }
            }
        }
        return 0, false;
    }
    if n.tag == core::Tag.constant && n.ty == types::f32_type {
        return f32BitsFloorU32(literalWord(m, n));
    }
    if n.tag == core::Tag.scalar || n.tag == core::Tag.associated {
        let op = scalarOperator(units, m, n);
        if (op == core::Op.convert_u32_f32 || op == core::Op.numeric_convert) && isUnsignedTypeIn(m.types, m.typeOf(n.a)) {
            let iv = numberRangeImpl(units, m, definitions, n.a, facts, substitutions, budget);
            // U32 values <= 2^24 are exact in IEEE-754 F32 (never round upward).
            if iv.hi <= 16777216 { return iv.hi, true; }
            return 0, false;
        }
        if op == core::Op.floor || op == core::Op.trunc {
            return floatUpperBoundU32(units, m, definitions, n.a, facts, substitutions, fsubs, budget, depth + 1);
        }
        if op == core::Op.min {
            let ha, oka = floatUpperBoundU32(units, m, definitions, n.a, facts, substitutions, fsubs, budget, depth + 1);
            let hb, okb = floatUpperBoundU32(units, m, definitions, n.b, facts, substitutions, fsubs, budget, depth + 1);
            if oka && okb { return min(ha, hb), true; }
            if oka { return ha, true; }
            if okb { return hb, true; }
            return 0, false;
        }
    }
    if n.tag == core::Tag.if_value {
        let mx, my, is_min = matchMinExpr(units, m, definitions, src);
        if is_min {
            let ha, oka = floatUpperBoundU32(units, m, definitions, mx, facts, substitutions, fsubs, budget, depth + 1);
            let hb, okb = floatUpperBoundU32(units, m, definitions, my, facts, substitutions, fsubs, budget, depth + 1);
            if oka && okb { return min(ha, hb), true; }
            if oka { return ha, true; }
            if okb { return hb, true; }
            return 0, false;
        }
        // Polymorphic `if a <= b then a else b` (or `a < b`, `b >= a`, `b > a`) inside generic `min`/`clamp`.
        let cop, ca, cb = genericCmpOp(units, m, n.a, types::f32_type);
        if cop != core::Op.none {
            let is_min_if =
                ((cop == core::Op.less || cop == core::Op.less_equal) &&
                    sameTerm(units, m, definitions, ca, n.b) && sameTerm(units, m, definitions, cb, n.c)) ||
                ((cop == core::Op.greater || cop == core::Op.greater_equal) &&
                    sameTerm(units, m, definitions, cb, n.b) && sameTerm(units, m, definitions, ca, n.c));
            if is_min_if {
                let ha, oka = floatUpperBoundU32(units, m, definitions, n.b, facts, substitutions, fsubs, budget, depth + 1);
                let hb, okb = floatUpperBoundU32(units, m, definitions, n.c, facts, substitutions, fsubs, budget, depth + 1);
                if oka && okb { return min(ha, hb), true; }
                if oka { return ha, true; }
                if okb { return hb, true; }
                return 0, false;
            }
        }
        let ha, oka = floatUpperBoundU32(units, m, definitions, n.b, facts, substitutions, fsubs, budget, depth + 1);
        let hb, okb = floatUpperBoundU32(units, m, definitions, n.c, facts, substitutions, fsubs, budget, depth + 1);
        if oka && okb { return max(ha, hb), true; }
        return 0, false;
    }
    if n.tag == core::Tag.call || n.tag == core::Tag.apply {
        let mx, my, is_min = matchMinExpr(units, m, definitions, src);
        if is_min {
            let ha, oka = floatUpperBoundU32(units, m, definitions, mx, facts, substitutions, fsubs, budget, depth + 1);
            let hb, okb = floatUpperBoundU32(units, m, definitions, my, facts, substitutions, fsubs, budget, depth + 1);
            if oka && okb { return min(ha, hb), true; }
            if oka { return ha, true; }
            if okb { return hb, true; }
            return 0, false;
        }
        var cargs: u32[4] = [0; 4];
        var cargc: i64 = 0;
        var target = BindingRef {binding: 0, ..};
        if n.tag == core::Tag.call {
            let call = m.call(src);
            if call.arguments.len > 4 || call.own != 0 { return 0, false; }
            for a in call.arguments { cargs[cargc] = a; cargc++; }
            target = referenceTarget(units, m, call.target);
        } else {
            let t, fsym = unwrapCallTarget(units, m, src, cargs[..], cargc);
            if fsym != 0 || cargc > 4 { return 0, false; }
            target = t;
        }
        if target.binding == 0 { return 0, false; }
        let defining .= units[target.unit - 1];
        let alias, found = squid_direct_function::primitiveAlias(defining, target.binding);
        if found && cargc == 1 {
            let prim = defining.primitive(alias);
            if prim.kind == core::PrimitiveKind.scalar {
                if (prim.op == core::Op.convert_u32_f32 || prim.op == core::Op.numeric_convert) && isUnsignedTypeIn(m.types, m.typeOf(cargs[0])) {
                    let iv = numberRangeImpl(units, m, definitions, cargs[0], facts, substitutions, budget);
                    if iv.hi <= 16777216 { return iv.hi, true; }
                }
                if prim.op == core::Op.floor || prim.op == core::Op.trunc {
                    return floatUpperBoundU32(units, m, definitions, cargs[0], facts, substitutions, fsubs, budget, depth + 1);
                }
            }
            return 0, false;
        }
        if found && cargc == 2 {
            let prim = defining.primitive(alias);
            if prim.kind == core::PrimitiveKind.scalar && prim.op == core::Op.min {
                let ha, oka = floatUpperBoundU32(units, m, definitions, cargs[0], facts, substitutions, fsubs, budget, depth + 1);
                let hb, okb = floatUpperBoundU32(units, m, definitions, cargs[1], facts, substitutions, fsubs, budget, depth + 1);
                if oka && okb { return min(ha, hb), true; }
                if oka { return ha, true; }
                if okb { return hb, true; }
            }
            return 0, false;
        }
        let body .= defining.body(target.binding);
        if !body || !body.is_function { return 0, false; }
        let params = defining.bodyParameters(body);
        if params.len != cargc { return 0, false; }
        let ret = squid_direct_function::scratchReturned(defining, body.root);
        if ret == 0 { return 0, false; }
        var next_u = ArgumentRanges {};
        var next_f = FloatArgBounds {};
        for param, pi in params {
            if isUnsignedTypeIn(m.types, m.typeOf(cargs[pi])) {
                let iv = numberRangeImpl(units, m, definitions, cargs[pi], facts, substitutions, budget);
                next_u.items[next_u.len] = ArgumentRange { param.binding, iv };
                next_u.len++;
            } else {
                let fh, fok = floatUpperBoundU32(units, m, definitions, cargs[pi], facts, substitutions, fsubs, budget, depth + 1);
                if fok {
                    next_f.items[next_f.len] = FloatArgBound { param.binding, fh, true };
                    next_f.len++;
                }
            }
        }
        return floatUpperBoundU32(units, defining, [], ret, [], next_u, next_f, budget, depth + 1);
    }
    return 0, false;
}

recursive fn numberRangeImpl(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32, facts: const Fact[:], substitutions: ArgumentRanges, budget: i64&, extra: ExtraGuards = ExtraGuards {}) -> Interval {
    let n = m.node(id);
    let ok_dom, _, dom_lo, dom_hi, dom_signed = storage::intDomainBounds(m.types, n.ty);
    let is_unsigned_dom = ok_dom && (!dom_signed || (dom_lo as! i64) >= 0);
    let limit = if is_unsigned_dom { dom_hi } else { unsignedLimit(n.ty) };
    let unknown = if is_unsigned_dom { Interval {dom_lo, dom_hi} } else { Interval {0, limit} };
    if id == 0 || (limit == 0 && !is_unsigned_dom) { return unknown; }
    if n.tag == core::Tag.constant {
        let value = (n.b as u64) << 32 | (literalWord(m, n) as u64);
        return Interval {value, value};
    }
    if budget <= 0 { return unknown; }
    budget--;
    if n.tag == core::Tag.scalar &&
        (n.op == core::Op.trailing_zeros || n.op == core::Op.leading_zeros || n.op == core::Op.popcnt) {
        let max_bits: u64 = if m.typeOf(n.a) == types::u64_type { 64 } else { 32 };
        return Interval {0, max_bits};
    }
    if n.tag == core::Tag.scalar {
        let sr, is_simd = simdScalarOutputRange(n.op);
        if is_simd { return if is_unsigned_dom { clampToInterval(sr, unknown) } else { sr }; }
    }
    if n.tag == core::Tag.scalar && (n.op == core::Op.numeric_convert || n.op == core::Op.convert_f32_u32) {
        if m.typeOf(n.a) == types::f32_type && n.ty == types::u32_type {
            let fhi, fok = floatUpperBoundU32(units, m, definitions, n.a, facts, substitutions, FloatArgBounds {}, budget, 0);
            if fok && fhi <= limit {
                let res = Interval {0, fhi};
                return if is_unsigned_dom { clampToInterval(res, unknown) } else { res };
            }
        }
        let inner = numberRangeImpl(units, m, definitions, n.a, facts, substitutions, budget, extra);
        if inner.hi <= limit { return if is_unsigned_dom { clampToInterval(inner, unknown) } else { inner }; }
        let src_ok, _, src_lo, src_hi, src_signed = storage::intDomainBounds(m.types, m.typeOf(n.a));
        if src_ok && (!src_signed || (src_lo as! i64) >= 0) && src_hi <= limit {
            return if is_unsigned_dom { clampToInterval(Interval {src_lo, src_hi}, unknown) } else { Interval {src_lo, src_hi} };
        }
    }
    if n.tag == core::Tag.update && m.updateSelectors(id).len == 0 && m.updatePath(id).len == 0 {
        let uinfo = m.updateInfo(id);
        if uinfo.value != 0 {
            let inner = numberRangeImpl(units, m, definitions, uinfo.value, facts, substitutions, budget, extra);
            return if is_unsigned_dom { clampToInterval(inner, unknown) } else { inner };
        }
    }
    if n.tag == core::Tag.reference {
        let binding = local(m, id);
        if binding != 0 && m.binding(binding).kind != iface::Kind.global {
            return bindingRangeImpl(units, m, definitions, binding, n.ty, facts, substitutions, budget, extra);
        }
        var value = unknown;
        let target = referenceTarget(units, m, m.reference(id));
        if target.binding != 0 {
            let defining .= units[target.unit - 1];
            let symbol = defining.binding(target.binding);
            let cv = symbol.capability_parameters.const_u64_value;
            if symbol.kind == iface::Kind.global && symbol.capability_parameters.const_u64_valid && cv <= limit {
                value = Interval {cv, cv};
            } else {
                let body .= defining.body(target.binding);
                if symbol.kind == iface::Kind.global && body && !body.runtime && !body.is_function {
                    let origin = squid_direct_function::scratchReturned(defining, body.root);
                    if origin != 0 && isUnsignedTypeIn(defining.types, defining.typeOf(origin)) {
                        value = numberRangeImpl(units, defining, [], origin, [], ArgumentRanges {}, budget);
                    }
                }
            }
        }
        return if is_unsigned_dom { clampToInterval(value, unknown) } else { value };
    }
    if n.tag == core::Tag.if_value {
        // Preserve the comparison inside each arm, including for a
        // computed result such as 1 + x * 4 below a checked threshold.
        var yes = extra;
        var no = extra;
        let condition = guardFact(units, m, definitions, n.a, true);
        if condition.comparison != core::Op.none && extra.len < extra.items.len {
            yes.items[yes.len] = GuardRange {condition.comparison, condition.left, condition.right};
            no.items[no.len] = GuardRange {core::inverseIntegerComparison(condition.comparison), condition.left, condition.right};
            yes.len++;
            no.len++;
        }
        var rt = numberRangeImpl(units, m, definitions, n.b, facts, substitutions, budget, yes);
        var re = numberRangeImpl(units, m, definitions, n.c, facts, substitutions, budget, no);
        let cn = m.node(n.a);
        if budget > 4 && (cn.tag == core::Tag.scalar || cn.tag == core::Tag.associated) {
            let cop = scalarOperator(units, m, cn);
            if core::inverseIntegerComparison(cop) != core::Op.none && isUnsignedTypeIn(m.types, m.typeOf(cn.a)) && m.typeOf(cn.b) == m.typeOf(cn.a) {
                let tb_a = sameTerm(units, m, definitions, n.b, cn.a);
                let tb_b = !tb_a && sameTerm(units, m, definitions, n.b, cn.b);
                let ec_a = sameTerm(units, m, definitions, n.c, cn.a);
                let ec_b = !ec_a && sameTerm(units, m, definitions, n.c, cn.b);
                if tb_a || tb_b || ec_a || ec_b {
                    let inv = core::inverseIntegerComparison(cop);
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
    if n.tag == core::Tag.call || n.tag == core::Tag.apply {
        let mx, my, is_min = matchMinExpr(units, m, definitions, id);
        if is_min && isUnsignedTypeIn(m.types, m.typeOf(mx)) && isUnsignedTypeIn(m.types, m.typeOf(my)) {
            let rx = numberRangeImpl(units, m, definitions, mx, facts, substitutions, budget, extra);
            let ry = numberRangeImpl(units, m, definitions, my, facts, substitutions, budget, extra);
            let res = arithmetic(core::Op.min, rx, ry, limit);
            return if is_unsigned_dom { clampToInterval(res, unknown) } else { res };
        }
        let gx, gy, is_max = matchMaxExpr(units, m, definitions, id);
        if is_max && isUnsignedTypeIn(m.types, m.typeOf(gx)) && isUnsignedTypeIn(m.types, m.typeOf(gy)) {
            let rx = numberRangeImpl(units, m, definitions, gx, facts, substitutions, budget, extra);
            let ry = numberRangeImpl(units, m, definitions, gy, facts, substitutions, budget, extra);
            let res = arithmetic(core::Op.max, rx, ry, limit);
            return if is_unsigned_dom { clampToInterval(res, unknown) } else { res };
        }
        var cargs: u32[4] = [0; 4];
        var cargc: i64 = 0;
        var target = BindingRef {binding: 0, ..};
        if n.tag == core::Tag.call {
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
            if primitive.kind == core::PrimitiveKind.scalar {
                let sr, is_simd = simdScalarOutputRange(primitive.op);
                if is_simd { return if is_unsigned_dom { clampToInterval(sr, unknown) } else { sr }; }
                if isUnsignedTypeIn(m.types, m.typeOf(cargs[0])) && primitive.op == core::Op.numeric_convert {
                    let left = numberRangeImpl(units, m, definitions, cargs[0], facts, substitutions, budget, extra);
                    if left.hi <= limit { return if is_unsigned_dom { clampToInterval(left, unknown) } else { left }; }
                    return unknown;
                }
                if m.typeOf(cargs[0]) == types::f32_type && n.ty == types::u32_type &&
                    (primitive.op == core::Op.convert_f32_u32 || primitive.op == core::Op.numeric_convert) {
                    let fhi, fok = floatUpperBoundU32(units, m, definitions, cargs[0], facts, substitutions, FloatArgBounds {}, budget, 0);
                    if fok && fhi <= limit {
                        let res = Interval {0, fhi};
                        return if is_unsigned_dom { clampToInterval(res, unknown) } else { res };
                    }
                    return unknown;
                }
            }
            return unknown;
        }
        if found && cargc == 2 {
            let primitive = defining.primitive(alias);
            if primitive.kind != core::PrimitiveKind.scalar { return unknown; }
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
        if defining.node(result).tag == core::Tag.scalar {
            let sr, is_simd = simdScalarOutputRange(defining.node(result).op);
            if is_simd { return if is_unsigned_dom { clampToInterval(sr, unknown) } else { sr }; }
        }
        if !isUnsignedTypeIn(defining.types, defining.typeOf(result)) { return unknown; }
        var arguments = ArgumentRanges { len: 0, .. };
        for param, index in parameters {
            if !isUnsignedTypeIn(defining.types, param.ty) || !isUnsignedTypeIn(m.types, m.typeOf(cargs[index])) {
                continue;
            }
            let value = numberRangeImpl(units, m, definitions, cargs[index], facts, substitutions, budget, extra);
            if arguments.len < arguments.items.len {
                arguments.items[arguments.len] = ArgumentRange {param.binding, value};
                arguments.len += 1;
            }
        }
        let res = numberRangeImpl(units, defining, [], result, [], arguments, budget);
        return if is_unsigned_dom { clampToInterval(res, unknown) } else { res };
    }
    if n.tag == core::Tag.project {
        let projection = m.projection(n.b);
        let source_ty = m.typeOf(n.a);
        let s_ok, s_carrier, s_lo, _, s_signed = storage::intDomainBounds(m.types, source_ty);
        let lookup_ty = if s_ok && (!s_signed || (s_lo as! i64) >= 0) { s_carrier } else { source_ty };
        if projection.variants.len == 0 && unsignedLimit(lookup_ty) != 0 && projection.field != 0 {
            let target = methodTarget(units, m, lookup_ty, projection.field, types::Operator.none);
            if target.binding != 0 {
                let defining .= units[target.unit - 1];
                let alias, found = squid_direct_function::primitiveAlias(defining, target.binding);
                var is_conv_or_id = found && defining.primitive(alias).op == core::Op.numeric_convert;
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
        let ltarget = lengthTargetNode(units, m, id);
        if ltarget != 0 { return lengthRange(units, m, definitions, ltarget, facts, budget); }
        return invariantFieldInterval(units, m, n.a, projection, false, unknown);
    }
    if n.tag == core::Tag.array_op && m.arrayOperation(id) == collections::Op.length {
        return lengthRange(units, m, definitions, m.children(id)[0], facts, budget);
    }
    if is_unsigned_dom { return unknown; }
    if n.tag != core::Tag.scalar && n.tag != core::Tag.associated { return unknown; }
    if !isUnsignedTypeIn(m.types, m.typeOf(n.a)) { return unknown; }
    let op = scalarOperator(units, m, n);
    if op == core::Op.none { return unknown; }
    if op == core::Op.numeric_convert {
        let left = numberRangeImpl(units, m, definitions, n.a, facts, substitutions, budget, extra);
        return if left.hi <= limit { left } else { unknown };
    }
    if n.b == 0 || !isUnsignedTypeIn(m.types, m.typeOf(n.b)) { return unknown; }
    var left = unknown;
    if m.node(n.b).tag != core::Tag.constant && budget > 8 {
        var lbud = budget / 2;
        if budget - 20 > lbud { lbud = budget - 20; }
        let lstart = lbud;
        left = numberRangeImpl(units, m, definitions, n.a, facts, substitutions, lbud, extra);
        let lused = lstart - lbud;
        if lused >= budget { budget = 0; } else { budget -= lused; }
    } else {
        left = numberRangeImpl(units, m, definitions, n.a, facts, substitutions, budget, extra);
    }
    let right = numberRangeImpl(units, m, definitions, n.b, facts, substitutions, budget, extra);
    // Exact U32 operands have an exact modular result even when the
    // non-wrapping interval rule would discard it. Never use this as
    // evidence that the corresponding mathematical product fits.
    if n.ty == types::u32_type && left.lo == left.hi && right.lo == right.hi &&
        left.hi <= 0xffffffff && right.hi <= 0xffffffff {
        var v: u64 = 0;
        match op {
            add => { v = left.lo + right.lo; },
            sub => { v = left.lo + 0x100000000 - right.lo; },
            mul => { v = left.lo * right.lo; },
            shift_left => { v = left.lo << ((right.lo & 31) as u32); },
            _ => { return arithmetic(op, left, right, limit); },
        }
        v &= 0xffffffff;
        return Interval {v, v};
    }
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

struct V128ByteBound {
    binding: u32 = 0,
    hi: u8[16] = [255 as u8; 16],
}

struct V128ArgBounds {
    len: i64 = 0,
    items: V128ByteBound[4] = [V128ByteBound {}; 4],
}

struct LocalDefs {
    len: i64 = 0,
    keys: u32[16] = [0; 16],
    vals: u32[16] = [0; 16],
}

fn lookupDef(definitions: const u32[:], local_defs: LocalDefs, b: u32) -> u32 {
    if b == 0 { return 0; }
    var i = local_defs.len;
    while i > 0 {
        i--;
        if local_defs.keys[i] == b { return local_defs.vals[i]; }
    }
    if (b as i64) < definitions.len { return definitions[b]; }
    return 0;
}

fn originWithLocalDefs(m: const Module&, definitions: const u32[:], local_defs: LocalDefs, id: u32) -> u32 {
    var cur = id;
    for _ in 0..8 {
        if cur == 0 { return 0; }
        let b = local(m, cur);
        if b == 0 { return cur; }
        let nxt = lookupDef(definitions, local_defs, b);
        if nxt == 0 || nxt == cur { return cur; }
        cur = nxt;
    }
    return cur;
}

fn constSmallInt(m: const Module&, definitions: const u32[:], local_defs: LocalDefs, id: u32) -> u32, bool {
    var cur = id;
    for _ in 0..8 {
        if cur == 0 { return 0, false; }
        let n = m.node(cur);
        if n.tag == core::Tag.constant {
            if n.ty == types::u8_type || n.ty == types::u16_type ||
               n.ty == types::u32_type || storage::isIntDomain(m.types, n.ty) {
                return n.a, true;
            }
            return 0, false;
        }
        if n.tag == core::Tag.scalar && n.op == core::Op.numeric_convert {
            cur = n.a;
            continue;
        }
        let b = local(m, cur);
        if b == 0 { return 0, false; }
        let nxt = lookupDef(definitions, local_defs, b);
        if nxt == 0 || nxt == cur { return 0, false; }
        cur = nxt;
    }
    return 0, false;
}

fn straightLineReturnedDefs(m: const Module&, id: u32, out_defs: LocalDefs&) -> u32 {
    var cur = squid_direct_function::scratchReturned(m, id);
    for _ in 0..8 {
        if cur == 0 { return 0; }
        let n = m.node(cur);
        if n.tag == core::Tag.return_ {
            cur = n.a;
        } else if n.tag == core::Tag.suite || n.tag == core::Tag.block_ {
            let stmts = m.children(cur);
            if stmts.len == 0 { return 0; }
            for si in 0..(stmts.len - 1) {
                let sn = m.node(stmts[si]);
                if sn.tag != core::Tag.bind && sn.tag != core::Tag.pattern_bind { return 0; }
                if sn.tag == core::Tag.pattern_bind && sn.c != 0 { return 0; }
                if sn.tag == core::Tag.bind && sn.a != 0 && sn.b != 0 && out_defs.len < 16 {
                    out_defs.keys[out_defs.len] = sn.a;
                    out_defs.vals[out_defs.len] = sn.b;
                    out_defs.len++;
                }
            }
            cur = stmts[stmts.len - 1];
        } else {
            break;
        }
    }
    return cur;
}

recursive fn constV128Bytes(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    local_defs: LocalDefs,
    id: u32,
    out: u8[16]&,
    budget: i64&,
) -> bool {
    if id == 0 || budget <= 0 { return false; }
    budget--;
    let n = m.node(id);
    if n.tag == core::Tag.reference {
        let b = local(m, id);
        if b != 0 && m.binding(b).kind != iface::Kind.global {
            let def = lookupDef(definitions, local_defs, b);
            if def != 0 {
                return constV128Bytes(units, m, definitions, local_defs, def, out, budget);
            }
            return false;
        }
        let target = referenceTarget(units, m, m.reference(id));
        if target.binding != 0 && target.unit != 0 && (target.unit as i64) <= units.len {
            let dm .= units[target.unit - 1];
            let sym = dm.binding(target.binding);
            let dbody .= dm.body(target.binding);
            if sym.kind == iface::Kind.global && dbody && !dbody.runtime && !dbody.is_function {
                var sub_defs = LocalDefs {};
                let ret = straightLineReturnedDefs(dm, dbody.root, sub_defs);
                if ret != 0 {
                    if dm.unit == m.unit { return constV128Bytes(units, dm, definitions, sub_defs, ret, out, budget); }
                    return constV128Bytes(units, dm, [], sub_defs, ret, out, budget);
                }
            }
        }
        return false;
    }
    if n.tag == core::Tag.scalar {
        if n.op == core::Op.i8x16_splat {
            let v, ok = constSmallInt(m, definitions, local_defs, n.a);
            if !ok { return false; }
            for i in 0..16 { out[i] = (v & 0xff) as u8; }
            return true;
        }
        if n.op == core::Op.i16x8_splat {
            let v, ok = constSmallInt(m, definitions, local_defs, n.a);
            if !ok { return false; }
            let lo = (v & 0xff) as u8;
            let hi = ((v >> 8) & 0xff) as u8;
            for i in 0..8 {
                out[i * 2] = lo;
                out[i * 2 + 1] = hi;
            }
            return true;
        }
        return false;
    }
    if n.tag == core::Tag.array_op {
        let op = m.arrayOperation(id);
        let ch = m.children(id);
        if ch.len >= 2 {
            let off, oko = constSmallInt(m, definitions, local_defs, ch[1]);
            if oko && off == 0 {
                let arr_id = originWithLocalDefs(m, definitions, local_defs, ch[0]);
                if arr_id != 0 && m.node(arr_id).tag == core::Tag.array {
                    let elems = m.children(arr_id);
                    if op == collections::Op.simd_load_u8x16 && elems.len == 16 {
                        for i in 0..16 {
                            let ev, eok = constSmallInt(m, definitions, local_defs, elems[i]);
                            if !eok { return false; }
                            out[i] = (ev & 0xff) as u8;
                        }
                        return true;
                    }
                    if op == collections::Op.simd_load_u16x8 && elems.len == 8 {
                        for i in 0..8 {
                            let ev, eok = constSmallInt(m, definitions, local_defs, elems[i]);
                            if !eok { return false; }
                            out[i * 2] = (ev & 0xff) as u8;
                            out[i * 2 + 1] = ((ev >> 8) & 0xff) as u8;
                        }
                        return true;
                    }
                }
            }
        }
        return false;
    }
    if n.tag == core::Tag.call {
        let ci = m.call(id);
        if ci.arguments.len == 1 {
            let target = referenceTarget(units, m, ci.target);
            if target.binding != 0 && target.unit != 0 && (target.unit as i64) <= units.len {
                let dm .= units[target.unit - 1];
                let dbody .= dm.body(target.binding);
                if dbody && dbody.is_function {
                    let dp = dm.bodyParameters(dbody);
                    let ret = straightLineReturned(dm, dbody.root);
                    if dp.len == 1 && ret != 0 {
                        let rn = dm.node(ret);
                        if rn.tag == core::Tag.scalar && local(dm, rn.a) == dp[0].binding {
                            if rn.op == core::Op.i8x16_splat {
                                let v, ok = constSmallInt(m, definitions, local_defs, ci.arguments[0]);
                                if ok {
                                    for i in 0..16 { out[i] = (v & 0xff) as u8; }
                                    return true;
                                }
                            } else if rn.op == core::Op.i16x8_splat {
                                let v, ok = constSmallInt(m, definitions, local_defs, ci.arguments[0]);
                                if ok {
                                    let lo = (v & 0xff) as u8;
                                    let hi = ((v >> 8) & 0xff) as u8;
                                    for i in 0..8 { out[i * 2] = lo; out[i * 2 + 1] = hi; }
                                    return true;
                                }
                            }
                        } else if rn.tag == core::Tag.array_op {
                            let rch = dm.children(ret);
                            if rch.len >= 2 && local(dm, rch[0]) == dp[0].binding {
                                let roff, roko = constSmallInt(dm, [], LocalDefs {}, rch[1]);
                                if roko && roff == 0 {
                                    let arr_id = originWithLocalDefs(m, definitions, local_defs, ci.arguments[0]);
                                    if arr_id != 0 && m.node(arr_id).tag == core::Tag.array {
                                        let elems = m.children(arr_id);
                                        let rop = dm.arrayOperation(ret);
                                        if rop == collections::Op.simd_load_u8x16 && elems.len == 16 {
                                            for i in 0..16 {
                                                let ev, eok = constSmallInt(m, definitions, local_defs, elems[i]);
                                                if !eok { return false; }
                                                out[i] = (ev & 0xff) as u8;
                                            }
                                            return true;
                                        }
                                        if rop == collections::Op.simd_load_u16x8 && elems.len == 8 {
                                            for i in 0..8 {
                                                let ev, eok = constSmallInt(m, definitions, local_defs, elems[i]);
                                                if !eok { return false; }
                                                out[i * 2] = (ev & 0xff) as u8;
                                                out[i * 2 + 1] = ((ev >> 8) & 0xff) as u8;
                                            }
                                            return true;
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
    return false;
}

recursive fn simdU8x16ByteHi(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    local_defs: LocalDefs,
    id: u32,
    facts: const Fact[:],
    v128_subs: V128ArgBounds,
    out: u8[16]&,
    budget: i64&,
) -> bool {
    if id == 0 || budget <= 0 { return false; }
    budget--;
    if constV128Bytes(units, m, definitions, local_defs, id, out, budget) { return true; }
    let b = local(m, id);
    if b != 0 {
        for si in 0..v128_subs.len {
            if v128_subs.items[si].binding == b {
                for i in 0..16 { out[i] = v128_subs.items[si].hi[i]; }
                return true;
            }
        }
        var fi: i64 = facts.len;
        var found_fact = false;
        var acc: u8[16] = [255 as u8; 16];
        while fi > 0 {
            fi--;
            let f = facts[fi];
            if f.simd_u8_bound_binding == b && f.simd_u8_bound_const != 0 {
                var cb: u8[16] = [255 as u8; 16];
                if constV128Bytes(units, m, definitions, local_defs, f.simd_u8_bound_const, cb, budget) {
                    if !found_fact {
                        for i in 0..16 { acc[i] = cb[i]; }
                        found_fact = true;
                    } else {
                        for i in 0..16 { if cb[i] < acc[i] { acc[i] = cb[i]; } }
                    }
                }
            }
        }
        if found_fact {
            for i in 0..16 { out[i] = acc[i]; }
            return true;
        }
        let def = lookupDef(definitions, local_defs, b);
        if def != 0 {
            return simdU8x16ByteHi(units, m, definitions, local_defs, def, facts, v128_subs, out, budget);
        }
    }
    return false;
}

recursive fn simdU16x8LaneHi(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    local_defs: LocalDefs,
    id: u32,
    facts: const Fact[:],
    scalar_subs: ArgumentRanges,
    v128_subs: V128ArgBounds,
    out: u32[8]&,
    budget: i64&,
) -> bool {
    if id == 0 || budget <= 0 { return false; }
    budget--;
    var bytes: u8[16] = [255 as u8; 16];
    if constV128Bytes(units, m, definitions, local_defs, id, bytes, budget) {
        for i in 0..8 {
            out[i] = (bytes[i * 2] as u32) | ((bytes[i * 2 + 1] as u32) << 8);
        }
        return true;
    }
    let n = m.node(id);
    if n.tag == core::Tag.reference {
        let b = local(m, id);
        if b != 0 && m.binding(b).kind != iface::Kind.global {
            if simdU8x16ByteHi(units, m, definitions, local_defs, id, facts, v128_subs, bytes, budget) {
                for i in 0..8 {
                    out[i] = (bytes[i * 2] as u32) | ((bytes[i * 2 + 1] as u32) << 8);
                }
                return true;
            }
            let def = lookupDef(definitions, local_defs, b);
            if def != 0 {
                return simdU16x8LaneHi(units, m, definitions, local_defs, def, facts, scalar_subs, v128_subs, out, budget);
            }
        }
        return false;
    }
    var op = core::Op.none;
    var arg_a: u32 = 0;
    var arg_b: u32 = 0;
    if n.tag == core::Tag.scalar {
        op = n.op; arg_a = n.a; arg_b = n.b;
    } else if n.tag == core::Tag.call {
        let ci = m.call(id);
        let target = referenceTarget(units, m, ci.target);
        if target.binding != 0 && target.unit != 0 && (target.unit as i64) <= units.len {
            let dm .= units[target.unit - 1];
            let dbody .= dm.body(target.binding);
            if dbody && dbody.is_function {
                let dp = dm.bodyParameters(dbody);
                let ret = straightLineReturned(dm, dbody.root);
                if dp.len == ci.arguments.len && ret != 0 {
                    let rn = dm.node(ret);
                    if rn.tag == core::Tag.reference && dp.len == 1 && local(dm, ret) == dp[0].binding {
                        return simdU16x8LaneHi(units, m, definitions, local_defs, ci.arguments[0], facts, scalar_subs, v128_subs, out, budget);
                    }
                    if rn.tag == core::Tag.scalar && dp.len == 2 {
                        let pa = local(dm, rn.a);
                        let pb = local(dm, rn.b);
                        if pa == dp[0].binding && pb == dp[1].binding {
                            op = rn.op; arg_a = ci.arguments[0]; arg_b = ci.arguments[1];
                        } else if pa == dp[1].binding && pb == dp[0].binding {
                            op = rn.op; arg_a = ci.arguments[1]; arg_b = ci.arguments[0];
                        }
                    }
                }
            }
        }
    }
    if op == core::Op.bit_and {
        var cbytes: u8[16] = [255 as u8; 16];
        var abytes: u8[16] = [255 as u8; 16];
        if constV128Bytes(units, m, definitions, local_defs, arg_b, cbytes, budget) &&
            simdU8x16ByteHi(units, m, definitions, local_defs, arg_a, facts, v128_subs, abytes, budget) {
            for i in 0..8 {
                let lo = min(abytes[i * 2] as u32, cbytes[i * 2] as u32);
                let hi = min(abytes[i * 2 + 1] as u32, cbytes[i * 2 + 1] as u32);
                out[i] = lo | (hi << 8);
            }
            return true;
        }
        if constV128Bytes(units, m, definitions, local_defs, arg_a, cbytes, budget) &&
            simdU8x16ByteHi(units, m, definitions, local_defs, arg_b, facts, v128_subs, abytes, budget) {
            for i in 0..8 {
                let lo = min(abytes[i * 2] as u32, cbytes[i * 2] as u32);
                let hi = min(abytes[i * 2 + 1] as u32, cbytes[i * 2 + 1] as u32);
                out[i] = lo | (hi << 8);
            }
            return true;
        }
        var la: u32[8] = [65535; 8];
        var lb: u32[8] = [65535; 8];
        let oka = simdU16x8LaneHi(units, m, definitions, local_defs, arg_a, facts, scalar_subs, v128_subs, la, budget);
        let okb = simdU16x8LaneHi(units, m, definitions, local_defs, arg_b, facts, scalar_subs, v128_subs, lb, budget);
        if oka && okb {
            for i in 0..8 { out[i] = min(la[i], lb[i]); }
            return true;
        }
        return false;
    }
    if op == core::Op.i16x8_shr_u {
        let rsh = numberRangeImpl(units, m, definitions, arg_b, facts, scalar_subs, budget);
        if rsh.lo == rsh.hi {
            let sh = (rsh.lo & 15) as u32;
            var abytes: u8[16] = [255 as u8; 16];
            if sh == 8 && simdU8x16ByteHi(units, m, definitions, local_defs, arg_a, facts, v128_subs, abytes, budget) {
                for i in 0..8 { out[i] = abytes[i * 2 + 1] as u32; }
                return true;
            }
            var la: u32[8] = [65535; 8];
            if simdU16x8LaneHi(units, m, definitions, local_defs, arg_a, facts, scalar_subs, v128_subs, la, budget) {
                for i in 0..8 { out[i] = la[i] >> sh; }
                return true;
            }
        }
        return false;
    }
    if op == core::Op.i16x8_mul {
        var la: u32[8] = [65535; 8];
        var lb: u32[8] = [65535; 8];
        if simdU16x8LaneHi(units, m, definitions, local_defs, arg_a, facts, scalar_subs, v128_subs, la, budget) &&
            simdU16x8LaneHi(units, m, definitions, local_defs, arg_b, facts, scalar_subs, v128_subs, lb, budget) {
            for i in 0..8 {
                let prod: u64 = (la[i] as u64) * (lb[i] as u64);
                if prod > 65535 { return false; }
                out[i] = prod as u32;
            }
            return true;
        }
        return false;
    }
    if op == core::Op.i16x8_add {
        var la: u32[8] = [65535; 8];
        var lb: u32[8] = [65535; 8];
        if simdU16x8LaneHi(units, m, definitions, local_defs, arg_a, facts, scalar_subs, v128_subs, la, budget) &&
            simdU16x8LaneHi(units, m, definitions, local_defs, arg_b, facts, scalar_subs, v128_subs, lb, budget) {
            for i in 0..8 {
                let sum: u64 = (la[i] as u64) + (lb[i] as u64);
                if sum > 65535 { return false; }
                out[i] = sum as u32;
            }
            return true;
        }
        return false;
    }
    return false;
}

fn straightLineReturned(m: const Module&, id: u32) -> u32 {
    var unused = LocalDefs {};
    return straightLineReturnedDefs(m, id, unused);
}

recursive fn simdU32x4LaneHiImpl(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    local_defs: LocalDefs,
    id: u32,
    facts: const Fact[:],
    scalar_subs: ArgumentRanges,
    vec_subs: U32x4ArgRanges,
    v128_subs: V128ArgBounds,
    budget: i64&,
) -> u64 {
    if id == 0 || budget <= 0 { return 0xffffffff; }
    budget--;
    let n = m.node(id);
    if n.tag == core::Tag.reference {
        let binding = local(m, id);
        if binding != 0 && m.binding(binding).kind != iface::Kind.global {
            for si in 0..vec_subs.len {
                if vec_subs.items[si].binding == binding { return vec_subs.items[si].hi; }
            }
            let def = lookupDef(definitions, local_defs, binding);
            if def != 0 {
                return simdU32x4LaneHiImpl(units, m, definitions, local_defs, def, facts, scalar_subs, vec_subs, v128_subs, budget);
            }
            return 0xffffffff;
        }
        let target = referenceTarget(units, m, m.reference(id));
        if target.binding != 0 {
            let defining .= units[target.unit - 1];
            let symbol = defining.binding(target.binding);
            let body .= defining.body(target.binding);
            if symbol.kind == iface::Kind.global && body && !body.runtime && !body.is_function {
                var sub_defs = LocalDefs {};
                let ret = straightLineReturnedDefs(defining, body.root, sub_defs);
                if ret != 0 {
                    if defining.unit == m.unit {
                        return simdU32x4LaneHiImpl(units, defining, definitions, sub_defs, ret, [], ArgumentRanges {}, U32x4ArgRanges {}, V128ArgBounds {}, budget);
                    }
                    return simdU32x4LaneHiImpl(units, defining, [], sub_defs, ret, [], ArgumentRanges {}, U32x4ArgRanges {}, V128ArgBounds {}, budget);
                }
            }
        }
        return 0xffffffff;
    }
    if n.tag == core::Tag.product && n.b == 4 {
        let ch = m.children(id);
        var max_hi: u64 = 0;
        for c in ch {
            let r = numberRangeImpl(units, m, definitions, c, facts, scalar_subs, budget);
            if r.hi > max_hi { max_hi = r.hi; }
        }
        return min(max_hi, 0xffffffff as u64);
    }
    if n.tag == core::Tag.scalar {
        match n.op {
            bit_and, min => {
                let ha = simdU32x4LaneHiImpl(units, m, definitions, local_defs, n.a, facts, scalar_subs, vec_subs, v128_subs, budget);
                let hb = simdU32x4LaneHiImpl(units, m, definitions, local_defs, n.b, facts, scalar_subs, vec_subs, v128_subs, budget);
                return min(ha, hb);
            },
            max => {
                let ha = simdU32x4LaneHiImpl(units, m, definitions, local_defs, n.a, facts, scalar_subs, vec_subs, v128_subs, budget);
                let hb = simdU32x4LaneHiImpl(units, m, definitions, local_defs, n.b, facts, scalar_subs, vec_subs, v128_subs, budget);
                return max(ha, hb);
            },
            add => {
                let ha = simdU32x4LaneHiImpl(units, m, definitions, local_defs, n.a, facts, scalar_subs, vec_subs, v128_subs, budget);
                let hb = simdU32x4LaneHiImpl(units, m, definitions, local_defs, n.b, facts, scalar_subs, vec_subs, v128_subs, budget);
                if ha <= (0xffffffff as u64) - hb { return ha + hb; }
                return 0xffffffff;
            },
            mul => {
                let ha = simdU32x4LaneHiImpl(units, m, definitions, local_defs, n.a, facts, scalar_subs, vec_subs, v128_subs, budget);
                let hb = simdU32x4LaneHiImpl(units, m, definitions, local_defs, n.b, facts, scalar_subs, vec_subs, v128_subs, budget);
                if hb == 0 { return 0; }
                if ha <= (0xffffffff as u64) / hb { return ha * hb; }
                return 0xffffffff;
            },
            shift_right => {
                let r_sh = numberRangeImpl(units, m, definitions, n.b, facts, scalar_subs, budget);
                if r_sh.lo == r_sh.hi {
                    let sh = (r_sh.lo & 31) as u32;
                    let ha = simdU32x4LaneHiImpl(units, m, definitions, local_defs, n.a, facts, scalar_subs, vec_subs, v128_subs, budget);
                    return ha >> sh;
                }
                return 0xffffffff;
            },
            i32x4_extadd_pairwise_i16x8_u => {
                var la: u32[8] = [65535; 8];
                if simdU16x8LaneHi(units, m, definitions, local_defs, n.a, facts, scalar_subs, v128_subs, la, budget) {
                    var mx: u64 = 0;
                    for k in 0..4 {
                        let s = (la[k * 2] as u64) + (la[k * 2 + 1] as u64);
                        if s > mx { mx = s; }
                    }
                    return mx;
                }
                return 131070;
            },
            i32x4_dot_i16x8_s => {
                var la: u32[8] = [65535; 8];
                var lb: u32[8] = [65535; 8];
                if simdU16x8LaneHi(units, m, definitions, local_defs, n.a, facts, scalar_subs, v128_subs, la, budget) &&
                    simdU16x8LaneHi(units, m, definitions, local_defs, n.b, facts, scalar_subs, v128_subs, lb, budget) {
                    var mx: u64 = 0;
                    for k in 0..4 {
                        let a0 = la[k * 2]; let a1 = la[k * 2 + 1];
                        let b0 = lb[k * 2]; let b1 = lb[k * 2 + 1];
                        if a0 > 32767 || a1 > 32767 || b0 > 32767 || b1 > 32767 { return 0xffffffff; }
                        let s: u64 = (a0 as u64) * (b0 as u64) + (a1 as u64) * (b1 as u64);
                        if s > 0x7fffffff { return 0xffffffff; }
                        if s > mx { mx = s; }
                    }
                    return mx;
                }
                return 0xffffffff;
            },
            v128_bitcast => {
                var la: u32[8] = [65535; 8];
                if simdU16x8LaneHi(units, m, definitions, local_defs, n.a, facts, scalar_subs, v128_subs, la, budget) {
                    var mx: u64 = 0;
                    for k in 0..4 {
                        let v: u64 = (la[k * 2] as u64) | ((la[k * 2 + 1] as u64) << 16);
                        if v > mx { mx = v; }
                    }
                    return mx;
                }
                return 0xffffffff;
            },
            swizzle => {
                return simdU32x4LaneHiImpl(units, m, definitions, local_defs, n.b, facts, scalar_subs, vec_subs, v128_subs, budget);
            },
            broadcast => {
                return simdU32x4LaneHiImpl(units, m, definitions, local_defs, n.a, facts, scalar_subs, vec_subs, v128_subs, budget);
            },
            _ => { return 0xffffffff; },
        }
    }
    if n.tag == core::Tag.call || n.tag == core::Tag.apply {
        var cargs: u32[8] = [0; 8];
        var cargc: i64 = 0;
        var target = BindingRef {binding: 0, ..};
        if n.tag == core::Tag.call {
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
        var sub_defs = LocalDefs {};
        let ret = straightLineReturnedDefs(defining, body.root, sub_defs);
        if ret == 0 { return 0xffffffff; }
        // Fast-path direct 1-op scalar wrappers (`i32_dot_i16`, `u16x8_as_u32x4`, `u32_extadd_pairwise_u16`)
        // whose inputs are `U16x8`/`I16x8` pairs in the caller's scope.
        let rn = defining.node(ret);
        if rn.tag == core::Tag.scalar {
            if rn.op == core::Op.v128_bitcast && cargc == 1 && local(defining, rn.a) == params[0].binding {
                var la: u32[8] = [65535; 8];
                if simdU16x8LaneHi(units, m, definitions, local_defs, cargs[0], facts, scalar_subs, v128_subs, la, budget) {
                    var mx: u64 = 0;
                    for k in 0..4 {
                        let v: u64 = (la[k * 2] as u64) | ((la[k * 2 + 1] as u64) << 16);
                        if v > mx { mx = v; }
                    }
                    return mx;
                }
            } else if rn.op == core::Op.i32x4_extadd_pairwise_i16x8_u && cargc == 1 && local(defining, rn.a) == params[0].binding {
                var la: u32[8] = [65535; 8];
                if simdU16x8LaneHi(units, m, definitions, local_defs, cargs[0], facts, scalar_subs, v128_subs, la, budget) {
                    var mx: u64 = 0;
                    for k in 0..4 {
                        let s = (la[k * 2] as u64) + (la[k * 2 + 1] as u64);
                        if s > mx { mx = s; }
                    }
                    return mx;
                }
                return 131070;
            } else if rn.op == core::Op.i32x4_dot_i16x8_s && cargc == 2 &&
                local(defining, rn.a) == params[0].binding && local(defining, rn.b) == params[1].binding {
                var la: u32[8] = [65535; 8];
                var lb: u32[8] = [65535; 8];
                if simdU16x8LaneHi(units, m, definitions, local_defs, cargs[0], facts, scalar_subs, v128_subs, la, budget) &&
                    simdU16x8LaneHi(units, m, definitions, local_defs, cargs[1], facts, scalar_subs, v128_subs, lb, budget) {
                    var mx: u64 = 0;
                    for k in 0..4 {
                        let a0 = la[k * 2]; let a1 = la[k * 2 + 1];
                        let b0 = lb[k * 2]; let b1 = lb[k * 2 + 1];
                        if a0 > 32767 || a1 > 32767 || b0 > 32767 || b1 > 32767 { return 0xffffffff; }
                        let s: u64 = (a0 as u64) * (b0 as u64) + (a1 as u64) * (b1 as u64);
                        if s > 0x7fffffff { return 0xffffffff; }
                        if s > mx { mx = s; }
                    }
                    return mx;
                }
                return 0xffffffff;
            }
        }
        var next_scalar = ArgumentRanges {};
        var next_vec = U32x4ArgRanges {};
        var next_v128 = V128ArgBounds {};
        for p, pi in params {
            if isUnsignedTypeIn(defining.types, p.ty) && isUnsignedTypeIn(m.types, m.typeOf(cargs[pi])) && next_scalar.len < 4 {
                let rv = numberRangeImpl(units, m, definitions, cargs[pi], facts, scalar_subs, budget);
                next_scalar.items[next_scalar.len] = ArgumentRange {p.binding, rv};
                next_scalar.len++;
            } else if isU32x4Type(defining.types, p.ty) && isU32x4Type(m.types, m.typeOf(cargs[pi])) && next_vec.len < 4 {
                let vh = simdU32x4LaneHiImpl(units, m, definitions, local_defs, cargs[pi], facts, scalar_subs, vec_subs, v128_subs, budget);
                next_vec.items[next_vec.len] = U32x4ArgRange {p.binding, vh};
                next_vec.len++;
            } else if isV128PairType(defining.types, p.ty) && isV128PairType(m.types, m.typeOf(cargs[pi])) && next_v128.len < 4 {
                var bh: u8[16] = [255 as u8; 16];
                if simdU8x16ByteHi(units, m, definitions, local_defs, cargs[pi], facts, v128_subs, bh, budget) {
                    next_v128.items[next_v128.len] = V128ByteBound {p.binding, bh};
                    next_v128.len++;
                }
            }
        }
        if defining.unit == m.unit {
            return simdU32x4LaneHiImpl(units, defining, definitions, sub_defs, ret, [], next_scalar, next_vec, next_v128, budget);
        }
        return simdU32x4LaneHiImpl(units, defining, [], sub_defs, ret, [], next_scalar, next_vec, next_v128, budget);
    }
    return 0xffffffff;
}

fn simdU32x4LaneHi(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32, facts: const Fact[:], budget: i64&) -> u64 {
    return simdU32x4LaneHiImpl(units, m, definitions, LocalDefs {}, id, facts, ArgumentRanges {}, U32x4ArgRanges {}, V128ArgBounds {}, budget);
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

fn selectedCallLength(units: const Module[:], m: const Module&, id: u32, selection: LengthSelection) -> ReturnLenSummary, u32 {
    let target, count = lengthCallTarget(units, m, id);
    let summary = summarizeCalleeReturnLength(units, m, id, target, count, 0, selection);
    if summary.kind == 3 { return summary, 0; }
    if summary.kind == 0 || summary.param_idx >= count { return ReturnLenSummary {..}, 0; }
    return summary, applicationArgument(m, id, count, summary.param_idx);
}

recursive fn selectedLengthRange(units: const Module[:], m: const Module&, definitions: const u32[:], call: u32, selection: LengthSelection, facts: const Fact[:], budget: i64&) -> Interval {
    let summary, arg = selectedCallLength(units, m, call, selection);
    if summary.kind == 3 { return Interval {summary.const_len as u64, summary.const_len as u64}; }
    // A preserved path inherits both the argument's declared length and
    // guards on that version of the argument. Share the traversal budget.
    if summary.kind == 4 { return memberMinimum(units, m, definitions, arg, selection.fields, facts, budget); }
    if summary.kind == 1 {
        let base = lengthRange(units, m, definitions, arg, facts, budget);
        let add = summary.add_const as u64;
        return arithmetic(core::Op.add, base, Interval {add, add}, 0xffffffff);
    }
    if summary.kind == 2 { return numberRangeImpl(units, m, definitions, arg, facts, ArgumentRanges {}, budget); }
    return Interval {0, 0xffffffff};
}

recursive fn fieldLengthRange(units: const Module[:], m: const Module&, definitions: const u32[:], record: u32, fields: const FieldRef[:], facts: const Fact[:], budget: i64&) -> Interval {
    let unknown = Interval {0, 0xffffffff};
    if record == 0 || budget <= 0 { return unknown; }
    budget--;
    if lastOwnerInvalidation(m, definitions, local(m, record), facts) >= 0 { return unknown; }
    let src = origin(m, definitions, record);
    let n = m.node(src);
    if n.tag == core::Tag.reference && src != record {
        return fieldLengthRange(units, m, definitions, src, fields, facts, budget);
    }
    if n.tag == core::Tag.call || n.tag == core::Tag.apply {
        return selectedLengthRange(units, m, definitions, src, LengthSelection {fields: fields, ..}, facts, budget);
    }
    if n.tag == core::Tag.reference {
        for f, fi in facts {
            if f.result_binding != 0 && f.result_binding == local(m, src) {
                return selectedLengthRange(units, m, definitions, f.result_call, LengthSelection {fields: fields, slot: f.result_slot as i64}, facts[..fi], budget);
            }
        }
    }
    if n.tag == core::Tag.project && m.projectionVariants(n.b).len != 0 {
        let symbol = projectionFieldSymbol(m, n.b);
        if !m.fieldSpelling(symbol).present { return unknown; }
        var joined = FieldPath {..};
        if fields.len >= joined.items.len { return unknown; }
        joined.items[0] = FieldRef {m.unit, symbol};
        for field, i in fields { joined.items[i + 1] = field; }
        // A caller can guard the full path and pass only its parent.
        // Match guards once the projection chain reaches its binding.
        let path = joined.items[..fields.len + 1];
        if local(m, n.a) != 0 { return memberMinimum(units, m, definitions, n.a, path, facts, budget); }
        return fieldLengthRange(units, m, definitions, n.a, path, facts, budget);
    }
    let base, value, used = fieldSource(units, m, src, fields);
    if base != 0 { return fieldLengthRange(units, m, definitions, base, fields, facts, budget); }
    if value == 0 { return unknown; }
    if used < fields.len { return fieldLengthRange(units, m, definitions, value, fields[used..], facts, budget); }
    return lengthRange(units, m, definitions, value, facts, budget);
}

recursive fn lengthRange(units: const Module[:], m: const Module&, definitions: const u32[:], owner: u32, facts: const Fact[:], budget: i64&) -> Interval {
    var result = lengthRangeInner(units, m, definitions, owner, facts, budget);
    if owner != 0 {
        let min_opt = storage::minLengthOf(m.types, m.typeOf(owner));
        if min_opt.present && (min_opt.value as u64) > result.lo && (min_opt.value as u64) <= result.hi {
            result.lo = min_opt.value as u64;
        }
    }
    return result;
}

// Compute a branch exit without turning a length-only equality into a
// definition (which would incorrectly identify the two arrays' contents).
fn branchExtent(units: const Module[:], m: const Module&, definitions: const u32[:],
    binding: u32, facts: const Fact[:]) -> Interval, u32 {
    let unknown = Interval {0, 0xffffffff};
    if binding == 0 || binding >= definitions.len ||
        lastOwnerInvalidation(m, definitions, binding, facts) >= 0 { return unknown, 0; }
    var budget: i64 = 96;
    let init = definitions[binding];
    var extent = lengthRange(units, m, definitions, origin(m, definitions, init), facts, budget);
    var exact = ownerExactLengthNode(units, m, definitions, init);
    // An arm can end at another merge, a loop exit, or a destructured
    // call result with no initializer. Follow only verified length edges,
    // never transfer element facts or cross an in-place shrink.
    var proof = LengthProof {remaining: 256, ..};
    var stable = true;
    var i = facts.len;
    while i > 0 {
        i--;
        let f = facts[i];
        if f.invalidated != 0 { stable = false; }
        if f.minimum_owner != 0 && (f.minimum_owner == binding ||
            (stable && keepsLengthWithin(m, definitions, binding, f.minimum_owner, proof, units))) {
            extent = constrainInterval(extent, Interval {f.minimum as u64, f.length_hi as u64}, core::Op.equal);
        }
        if f.exact_len_owner != 0 && f.exact_len_start == 0 && (f.exact_len_owner == binding ||
            (stable && keepsLengthWithin(m, definitions, binding, f.exact_len_owner, proof, units))) {
            exact = f.exact_len_node;
        }
        if f.comparison == core::Op.none { continue; }
        var op = f.comparison;
        var bound: u32 = 0;
        if lengthOwner(units, m, origin(m, definitions, f.left)) == binding { bound = f.right; }
        else if lengthOwner(units, m, origin(m, definitions, f.right)) == binding {
            bound = f.left;
            op = reversedComparison(op);
        }
        if bound == 0 { continue; }
        if op == core::Op.equal { exact = bound; }
        let other = numberRange(units, m, definitions, bound, facts[..i], [], budget);
        extent = constrainInterval(extent, other, op);
    }
    if exact != 0 && m.typeOf(exact) == types::u32_type {
        let size = numberRange(units, m, definitions, exact, facts, [], budget);
        extent = constrainInterval(extent, size, core::Op.equal);
    }
    return extent, exact;
}

fn joinedExtent(a: Interval, b: Interval) -> Interval {
    return Interval {min(a.lo, b.lo), max(a.hi, b.hi)};
}

recursive fn lengthRangeInner(units: const Module[:], m: const Module&, definitions: const u32[:], owner: u32, facts: const Fact[:], budget: i64&) -> Interval {
    let unknown = Interval {0, 0xffffffff};
    if owner == 0 || budget <= 0 { return unknown; }
    budget--;
    let n = m.node(owner);
    if n.tag == core::Tag.reference {
        let binding = local(m, owner);
        let inv_pos = lastOwnerInvalidation(m, definitions, binding, facts);
        var length = unknown;
        if inv_pos < 0 {
            let lit_len, lit_known = literalLength(m, owner);
            if lit_known { return Interval {lit_len as u64, lit_len as u64}; }
            let next = origin(m, definitions, owner);
            if next != owner {
                length = lengthRange(units, m, definitions, next, facts, budget);
                // A long chain of indexed stores should not recompute the
                // same exact comparisons on the way back up every edge.
                if length.lo == length.hi { return length; }
            }
            else {
                let target = referenceTarget(units, m, m.reference(owner));
                if target.binding != 0 {
                    let defining .= units[target.unit - 1];
                    let symbol = defining.binding(target.binding);
                    if symbol.kind == iface::Kind.global && symbol.capability_parameters.const_arr_len != 0xffffffff {
                        let cl = symbol.capability_parameters.const_arr_len as u64;
                        length = Interval { cl, cl };
                    } else {
                        let body .= defining.body(target.binding);
                        if symbol.kind == iface::Kind.global && body && !body.is_function {
                            let init = squid_direct_function::scratchReturned(defining, body.root);
                            if init != 0 {
                                length = lengthRange(units, defining, [], init, [], budget);
                            }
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
            if current.minimum_owner != 0 {
                let preserved = keepsLength(m, definitions, binding, current.minimum_owner);
                if preserved {
                    length = constrainInterval(length, Interval {current.minimum, current.length_hi}, core::Op.equal);
                }
                if current.minimum_node != 0 && (preserved ||
                    (inv_pos < 0 && lastOwnerInvalidation(m, definitions, current.minimum_owner, facts) < 0 &&
                     growsOrKeepsLength(units, m, definitions, binding, current.minimum_owner))) {
                    var bound = numberRangeImpl(units, m, definitions, current.minimum_node, facts[..fi], ArgumentRanges {}, budget);
                    // The loop captured this scalar version. Later tests on
                    // it refine the minimum without re-evaluating the loop
                    // expression against a possibly different collection.
                    let rows = local(m, current.minimum_node);
                    if rows != 0 && fi + 1 < facts.len && budget > 0 {
                        var captured = ArgumentRanges {len: 1, ..};
                        captured.items[0] = ArgumentRange {rows, bound};
                        bound = bindingRangeImpl(units, m, definitions, rows, types::u32_type, facts, captured, budget);
                    }
                    length = constrainInterval(length, bound, core::Op.greater_equal);
                }
            }
            if current.inv_unit != 0 && (current.inv_unit as i64) <= units.len {
                let du .= units[current.inv_unit - 1];
                if (current.inv_index as i64) < du.invariants.len {
                    let inv = du.invariants[current.inv_index];
                    if inv.lhs_is_len && current.inv_lhs_b != 0 && keepsLength(m, definitions, binding, current.inv_lhs_b) {
                        if inv.rhs_op == 0 && inv.rhs1_slot == 0xffffffff {
                            length = constrainInterval(length, Interval { inv.rhs1_const as u64, inv.rhs1_const as u64 }, invariantCmpOp(inv.cmp_op));
                        } else if inv.rhs_op == 0 && inv.rhs1_is_len && current.inv_rhs1_b != 0 && current.inv_rhs1_b != binding {
                            let ob = current.inv_rhs1_b;
                            if ob < definitions.len && definitions[ob] != 0 {
                                let other_iv = lengthRange(units, m, definitions, definitions[ob], facts[..fi], budget);
                                length = constrainInterval(length, other_iv, invariantCmpOp(inv.cmp_op));
                            }
                        }
                    } else if inv.rhs_op == 0 && inv.rhs1_is_len && current.inv_rhs1_b != 0 && keepsLength(m, definitions, binding, current.inv_rhs1_b) {
                        if inv.lhs_slot == 0xffffffff {
                            length = constrainInterval(length, Interval { inv.lhs_const as u64, inv.lhs_const as u64 }, reversedComparison(invariantCmpOp(inv.cmp_op)));
                        }
                    }
                }
            }
            if current.result_binding != 0 && binding == current.result_binding {
                let bound = selectedLengthRange(units, m, definitions, current.result_call, LengthSelection {slot: current.result_slot as i64, ..}, facts[..fi], budget);
                length = constrainInterval(length, bound, core::Op.equal);
            }
            if current.exact_len_owner != 0 && keepsLength(m, definitions, binding, current.exact_len_owner) {
                if current.exact_len_start == 0 {
                    let source = current.exact_len_node;
                    let bound = if isCollectionType(m, m.typeOf(source)) {
                        lengthRange(units, m, definitions, source, facts[..fi], budget)
                    } else {
                        numberRangeImpl(units, m, definitions, source, facts[..fi], ArgumentRanges {}, budget)
                    };
                    length = constrainInterval(length, bound, core::Op.equal);
                } else {
                    let r_end = numberRangeImpl(units, m, definitions, current.exact_len_node, facts[..fi], ArgumentRanges {}, budget);
                    let r_start = numberRangeImpl(units, m, definitions, current.exact_len_start, facts[..fi], ArgumentRanges {}, budget);
                    if r_end.lo >= r_start.hi {
                        let span_iv = Interval { r_end.lo - r_start.hi, r_end.hi - r_start.lo };
                        length = constrainInterval(length, span_iv, core::Op.equal);
                    }
                }
            }
            if current.comparison != core::Op.none {
                let left = lengthOwner(units, m, origin(m, definitions, current.left));
                let right = lengthOwner(units, m, origin(m, definitions, current.right));
                if keepsLength(m, definitions, binding, left) {
                    let bound = numberRangeImpl(units, m, definitions, current.right, facts[..fi], ArgumentRanges {}, budget);
                    length = constrainInterval(length, bound, current.comparison);
                } else if keepsLength(m, definitions, binding, right) {
                    let bound = numberRangeImpl(units, m, definitions, current.left, facts[..fi], ArgumentRanges {}, budget);
                    length = constrainInterval(length, bound, reversedComparison(current.comparison));
                } else {
                    var div_op = current.comparison;
                    var div_other: u32 = 0;
                    var div_k: u32 = 0;
                    let lm, ld = rowCapacity(units, m, definitions, current.left);
                    if lm != 0 && keepsLength(m, definitions, binding, lm) {
                        let k, ok_k = sameConstU32(m, definitions, ld);
                        if ok_k && k >= 2 { div_k = k; div_other = current.right; }
                    }
                    if div_k == 0 {
                        let rm, rd = rowCapacity(units, m, definitions, current.right);
                        if rm != 0 && keepsLength(m, definitions, binding, rm) {
                            let k, ok_k = sameConstU32(m, definitions, rd);
                            if ok_k && k >= 2 { div_k = k; div_other = current.left; div_op = reversedComparison(current.comparison); }
                        }
                    }
                    if div_k >= 2 && div_other != 0 {
                        let bound = numberRangeImpl(units, m, definitions, div_other, facts[..fi], ArgumentRanges {}, budget);
                        let ku = div_k as u64;
                        var new_lo = length.lo;
                        var new_hi = length.hi;
                        if div_op == core::Op.equal || div_op == core::Op.greater_equal {
                            let cand = bound.lo * ku;
                            if cand <= 0xffffffff && cand > new_lo { new_lo = cand; }
                        } else if div_op == core::Op.greater {
                            let cand = (bound.lo + 1) * ku;
                            if cand <= 0xffffffff && cand > new_lo { new_lo = cand; }
                        } else if div_op == core::Op.not_equal && bound.lo == 0 && bound.hi == 0 {
                            if ku > new_lo { new_lo = ku; }
                        }
                        if div_op == core::Op.equal || div_op == core::Op.less_equal {
                            let cand = (bound.hi + 1) * ku - 1;
                            if cand < new_hi { new_hi = cand; }
                        } else if div_op == core::Op.less && bound.hi >= 1 {
                            let cand = bound.hi * ku - 1;
                            if cand < new_hi { new_hi = cand; }
                        }
                        if new_lo <= new_hi {
                            length = Interval { new_lo, new_hi };
                        }
                    }
                }
            }
        }
        return length;
    }
    let length, known = literalLength(m, owner);
    if known { return Interval {length as u64, length as u64}; }
    if n.tag == core::Tag.if_value {
        if leavesSuite(m, n.b) { return lengthRange(units, m, definitions, n.c, facts, budget); }
        if leavesSuite(m, n.c) { return lengthRange(units, m, definitions, n.b, facts, budget); }
        let a = lengthRange(units, m, definitions, n.b, facts, budget);
        let b = lengthRange(units, m, definitions, n.c, facts, budget);
        return joinedExtent(a, b);
    }
    if n.tag == core::Tag.match_ {
        var result = unknown;
        var live = false;
        for arm in m.matchArms(owner) {
            if leavesSuite(m, arm.body) { continue; }
            let part = lengthRange(units, m, definitions, arm.body, facts, budget);
            result = if live { joinedExtent(result, part) } else { part };
            live = true;
        }
        return result;
    }
    if n.tag == core::Tag.project {
        let projection = m.projection(n.b);
        let sp = m.fieldSpelling(projection.field);
        if sp.present && ((sp.value == "copy" && storage::arrayElement(m.types, m.typeOf(n.a)).present) || viewMaterialization(m, n.a, sp.value)) {
            return lengthRange(units, m, definitions, n.a, facts, budget);
        }

        let path = extractOwnerPath(m, definitions, owner);
        if !sp.present || m.projectionVariants(n.b).len == 0 || lastPathInvalidation(m, definitions, path, facts) >= 0 { return unknown; }
        let selected = [FieldRef {m.unit, projection.field}];
        var result = fieldLengthRange(units, m, definitions, n.a, selected[..], facts, budget);
        result = invariantFieldInterval(units, m, n.a, projection, true, result);
        if path.binding == 0 { return result; }
        // Only earlier facts may constrain a bound. This also terminates
        // chains of equalities between the lengths of parallel fields.
        var fi = facts.len;
        while fi > 0 && budget > 0 {
            fi--;
            let f = facts[fi];
            if f.minimum_field != 0 && f.minimum > result.lo && f.minimum <= result.hi &&
                sameOwnerPath(m, definitions, path, extractOwnerPath(m, definitions, f.minimum_field)) {
                result.lo = f.minimum;
            }
            if f.comparison == core::Op.none { continue; }
            var other: u32 = 0;
            var op = f.comparison;
            if matchesOwnerLength(units, m, definitions, path, f.left) { other = f.right; }
            else if matchesOwnerLength(units, m, definitions, path, f.right) {
                other = f.left;
                op = reversedComparison(op);
            }
            if other != 0 {
                let target = lengthTargetNode(units, m, origin(m, definitions, other));
                let bound = if target != 0 { lengthRange(units, m, definitions, target, facts[..fi], budget) }
                    else { numberRangeImpl(units, m, definitions, other, facts[..fi], ArgumentRanges {}, budget) };
                result = constrainInterval(result, bound, op);
            }
        }
        return result;
    }
    if n.tag == core::Tag.update {
        let selectors = m.updateSelectors(owner);
        if selectors.len != 0 && selectors[0].kind == core::UpdateKind.index {
            return lengthRange(units, m, definitions, m.updateInfo(owner).root, facts, budget);
        }
    }
    if n.tag == core::Tag.array_op {
        let op = m.arrayOperation(owner);
        let args = m.children(owner);
        if op == collections::Op.fill || op == collections::Op.generate {
            return numberRangeImpl(units, m, definitions, args[0], facts, ArgumentRanges {}, budget);
        }
        if op == collections::Op.set ||
            op == collections::Op.simd_store ||
            op == collections::Op.simd_store_u8x16 ||
            op == collections::Op.simd_store_u16x8 ||
            op == collections::Op.simd_store_u64x2 ||
            op == collections::Op.simd_store_f64x2 ||
            op == collections::Op.store_u32_le ||
            op == collections::Op.store_u64_le {
            return lengthRange(units, m, definitions, args[0], facts, budget);
        }
        if op == collections::Op.concat && args.len >= 2 {
            let left = lengthRange(units, m, definitions, args[0], facts, budget);
            let right = lengthRange(units, m, definitions, args[1], facts, budget);
            return arithmetic(core::Op.add, left, right, 0xffffffff);
        }
    }
    if n.tag == core::Tag.storage {
        let args = m.children(owner);
        if n.c == ops::opCode(ops::Op.with_capacity) { return Interval {0, 0}; }
        if n.c == ops::opCode(ops::Op.suffix_view) {
            let start = numberRangeImpl(units, m, definitions, args[1], facts, ArgumentRanges {}, budget);
            let end = lengthRange(units, m, definitions, args[0], facts, budget);
            return arithmetic(core::Op.sub, end, start, 0xffffffff);
        }
        if n.c == ops::opCode(ops::Op.view) {
            let start = numberRangeImpl(units, m, definitions, args[1], facts, ArgumentRanges {}, budget);
            let end = numberRangeImpl(units, m, definitions, args[2], facts, ArgumentRanges {}, budget);
            var length = arithmetic(core::Op.sub, end, start, 0xffffffff);
            // On a successful view, end - start is its exact width. Guards
            // on that difference work before or after creating the view.
            for &fact in facts {
                if length.lo == 0 && length.hi != 0 &&
                    (factProvesLt(units, m, definitions, fact, args[1], args[2]) ||
                    (fact.comparison == core::Op.not_equal &&
                     ((sameTerm(units, m, definitions, fact.left, args[1]) && sameTerm(units, m, definitions, fact.right, args[2])) ||
                      (sameTerm(units, m, definitions, fact.left, args[2]) && sameTerm(units, m, definitions, fact.right, args[1]))))) {
                    length.lo = 1;
                }
                if fact.comparison == core::Op.none { continue; }
                var op = fact.comparison;
                var width = fact.left;
                var k, known = sameConstU32(m, definitions, fact.right);
                if !known {
                    k, known = sameConstU32(m, definitions, fact.left);
                    width = fact.right;
                    op = reversedComparison(op);
                }
                if known && viewLengthMatches(units, m, definitions, args[1], args[2], width) {
                    length = constrainInterval(length, Interval {k as u64, k as u64}, op);
                }
            }
            return length;
        }
        if n.c == ops::opCode(ops::Op.full_view) ||
            n.c == ops::opCode(ops::Op.copy) ||
            n.c == ops::opCode(ops::Op.reserve) ||
            n.c == ops::opCode(ops::Op.reverse) ||
            n.c == ops::opCode(ops::Op.swap) ||
            n.c == ops::opCode(ops::Op.from_frozen) {
            return lengthRange(units, m, definitions, args[0], facts, budget);
        }
        if n.c == ops::opCode(ops::Op.ramp) && args.len >= 3 {
            return numberRangeImpl(units, m, definitions, args[2], facts, ArgumentRanges {}, budget);
        }
        if n.c == ops::opCode(ops::Op.repeat) && args.len >= 2 {
            return numberRangeImpl(units, m, definitions, args[0], facts, ArgumentRanges {}, budget);
        }
        if n.c == ops::opCode(ops::Op.concat) && args.len >= 2 {
            let left = lengthRange(units, m, definitions, args[0], facts, budget);
            let right = lengthRange(units, m, definitions, args[1], facts, budget);
            return arithmetic(core::Op.add, left, right, 0xffffffff);
        }
        if (n.c == ops::opCode(ops::Op.push) ||
            n.c == ops::opCode(ops::Op.push_sized) ||
            n.c == ops::opCode(ops::Op.push_front)) && args.len != 0 {
            var cut: i64 = facts.len;
            var fi: i64 = 0;
            while fi < facts.len {
                if facts[fi].invalidated_by == owner { cut = fi; break; }
                fi++;
            }
            let prev = lengthRange(units, m, definitions, args[0], facts[..cut], budget);
            return arithmetic(core::Op.add, prev, Interval {1, 1}, 0xffffffff);
        }
        if n.c == ops::opCode(ops::Op.extend) && args.len >= 2 {
            var cut: i64 = facts.len;
            var fi: i64 = 0;
            while fi < facts.len {
                if facts[fi].invalidated_by == owner { cut = fi; break; }
                fi++;
            }
            let prev = lengthRange(units, m, definitions, args[0], facts[..cut], budget);
            let more = lengthRange(units, m, definitions, args[1], facts[..cut], budget);
            return arithmetic(core::Op.add, prev, more, 0xffffffff);
        }
    }
    if n.tag == core::Tag.staging && n.c == squid_check_typed_staging::opCode(squid_check_typed_staging::Op.evaluate) {
        return lengthRange(units, m, definitions, n.a, facts, budget);
    }
    if n.tag == core::Tag.call || n.tag == core::Tag.apply {
        let same_o, exact_l, add_c = callLengthExpr(units, m, owner);
        if exact_l != 0 {
            return numberRangeImpl(units, m, definitions, exact_l, facts, ArgumentRanges {}, budget);
        }
        if same_o != 0 {
            let prev = lengthRange(units, m, definitions, same_o, facts, budget);
            if add_c == 0 { return prev; }
            return arithmetic(core::Op.add, prev, Interval {add_c as u64, add_c as u64}, 0xffffffff);
        }
        var cargs: u32[8] = [0; 8];
        var cargc: i64 = 0;
        let target, fsym = unwrapCallTarget(units, m, owner, cargs[..], cargc);
        if fsym != 0 && cargc >= 2 {
            let sp = m.fieldSpelling(fsym);
            if sp.present && sp.value == "concat" {
                let left = lengthRange(units, m, definitions, cargs[0], facts, budget);
                let right = lengthRange(units, m, definitions, cargs[1], facts, budget);
                return arithmetic(core::Op.add, left, right, 0xffffffff);
            }
        }
        if target.binding != 0 {
            let csum = summarizeCalleeReturnLength(units, m, owner, target, cargc);
            if csum.kind == 3 {
                return Interval {csum.const_len as u64, csum.const_len as u64};
            }
        }
    }
    if n.tag == core::Tag.spark {
        let sinfo = m.sparkInfo(owner);
        if sinfo.is_range && m.sparkExtraDimCount(owner) == 0 {
            let start = numberRangeImpl(units, m, definitions, sinfo.source, facts, ArgumentRanges {}, budget);
            let end = numberRangeImpl(units, m, definitions, sinfo.end, facts, ArgumentRanges {}, budget);
            if end.lo >= start.hi {
                return arithmetic(core::Op.sub, end, start, 0xffffffff);
            }
        }
    }
    return unknown;
}

// Match only the primitive operations. The returned input is positive,
// hence the quotient is strictly below it even when it equals the end.
fn heapParentInput(units: const Module[:], m: const Module&, definitions: const u32[:],
    node: core::Node, facts: const Fact[:]) -> u32 {
    let divisor, known = sameConstU32(m, definitions, node.b);
    if !known { return 0; }
    let op = scalarOperator(units, m, node);
    if !((op == core::Op.div && divisor == 2) || (op == core::Op.shift_right && divisor == 1)) { return 0; }
    let pos, step, safe = matchSubConst(units, m, definitions, node.a, facts);
    if safe && step == 1 { return pos; }
    return 0;
}

// Include a strict intermediate bound such as pos < count <= length.
fn positionWithinOwner(units: const Module[:], m: const Module&, definitions: const u32[:],
    owner: u32, position: u32, facts: const Fact[:]) -> bool {
    if hasLeOwnerLen(units, m, definitions, owner, position, facts) { return true; }
    for &fact in facts {
        var limit: u32 = 0;
        if fact.comparison == core::Op.less && sameTerm(units, m, definitions, position, fact.left) {
            limit = fact.right;
        } else if fact.comparison == core::Op.greater && sameTerm(units, m, definitions, position, fact.right) {
            limit = fact.left;
        }
        if limit != 0 && hasLeOwnerLen(units, m, definitions, owner, limit, facts) { return true; }
    }
    return false;
}

// p < floor((end - slack) / 2) implies 2*p + 2 <= end - slack.
// A direct child comparison already bounds the computed U32. This
// stronger rule proves the arithmetic itself fits without assuming any
// address width or storage stride for the receiver.
fn childPositionLimit(units: const Module[:], m: const Module&, definitions: const u32[:],
    child: u32, facts: const Fact[:]) -> u32 {
    var product, lane, added = matchAddConst(units, m, definitions, child);
    if !added || lane > 2 { return 0; }
    if lane == 1 {
        let first, extra, nested = matchAddConst(units, m, definitions, product);
        if nested && extra == 1 { product = first; lane = 2; }
    }
    let pos, factor, scaled = matchSmallMultiple(units, m, definitions, product);
    if !scaled || factor != 2 { return 0; }
    for &fact in facts {
        var half: u32 = 0;
        if fact.comparison == core::Op.less && sameTerm(units, m, definitions, pos, fact.left) {
            half = fact.right;
        } else if fact.comparison == core::Op.greater && sameTerm(units, m, definitions, pos, fact.right) {
            half = fact.left;
        }
        if half == 0 { continue; }
        let h = m.node(origin(m, definitions, half));
        if h.ty != types::u32_type || (h.tag != core::Tag.scalar && h.tag != core::Tag.associated) { continue; }
        let op = scalarOperator(units, m, h);
        let divisor, known = sameConstU32(m, definitions, h.b);
        if !known || !((op == core::Op.div && divisor == 2) || (op == core::Op.shift_right && divisor == 1)) { continue; }
        let end, slack, safe = matchSubConst(units, m, definitions, h.a, facts);
        if safe && slack >= 1 { return end; }
        if lane == 1 { return h.a; }
    }
    return 0;
}

// An interior column is not the final element only for complete rows.
// Without the divisibility test even cell < length and column+1 < width
// admit the last cell of a short row.
fn fullRows(units: const Module[:], m: const Module&, definitions: const u32[:],
    length: u32, width: u32, facts: const Fact[:]) -> bool {
    for &f in facts {
        if f.comparison != core::Op.equal { continue; }
        let zero, known = sameConstU32(m, definitions, f.right);
        if !known || zero != 0 { continue; }
        let rem = m.node(origin(m, definitions, f.left));
        if rem.ty == types::u32_type && scalarOperator(units, m, rem) == core::Op.rem &&
            sameTerm(units, m, definitions, rem.a, length) &&
            sameTerm(units, m, definitions, rem.b, width) { return true; }
    }
    return false;
}

fn boundedStep(units: const Module[:], m: const Module&, definitions: const u32[:],
    owner: u32, step: core::Node, tested: const Fact&, facts: const Fact[:]) -> bool {
    let op = scalarOperator(units, m, step);
    if step.ty != types::u32_type || (op != core::Op.add && op != core::Op.sub) { return false; }
    let base = local(m, step.a);
    if base == 0 { return false; }
    let target = local(m, owner);
    let delta, fixed = sameConstU32(m, definitions, step.b);
    if op == core::Op.add && tested.comparison == core::Op.less && local(m, tested.left) == base {
        let gap = m.node(origin(m, definitions, tested.right));
        // base < end - delta is useful only if the subtraction cannot wrap.
        if gap.ty == types::u32_type && scalarOperator(units, m, gap) == core::Op.sub &&
            sameTerm(units, m, definitions, gap.b, step.b) &&
            hasLeOwnerLen(units, m, definitions, target, gap.a, facts) &&
            (hasLeFact(units, m, definitions, gap.b, gap.a, facts) ||
                fullRows(units, m, definitions, gap.a, gap.b, facts) &&
                isStrictlyLessThanNode(units, m, definitions, step.a, gap.a, facts)) { return true; }
    }
    var column_width: u32 = 0;
    if op == core::Op.sub {
        var safe = tested.comparison == core::Op.greater_equal && local(m, tested.left) == base &&
            sameTerm(units, m, definitions, tested.right, step.b);
        if !safe && fixed && delta == 1 && tested.comparison == core::Op.greater {
            let column = m.node(origin(m, definitions, tested.left));
            safe = column.ty == types::u32_type &&
                (scalarOperator(units, m, column) == core::Op.rem || scalarOperator(units, m, column) == core::Op.bit_and) &&
                local(m, column.a) == base;
        }
        if !safe { return false; }
    } else {
        if !fixed || delta != 1 || tested.comparison != core::Op.less { return false; }
        let x, amount, added = matchAddConst(units, m, definitions, tested.left);
        if !added || amount != 1 { return false; }
        let column = m.node(origin(m, definitions, x));
        if column.ty != types::u32_type || scalarOperator(units, m, column) != core::Op.rem ||
            local(m, column.a) != base || !sameTerm(units, m, definitions, column.b, tested.right) { return false; }
        column_width = column.b;
    }
    for &f in facts {
        var end: u32 = 0;
        if f.comparison == core::Op.less && local(m, f.left) == base { end = f.right; }
        if f.comparison == core::Op.greater && local(m, f.right) == base { end = f.left; }
        if f.index == base && !f.upper_only && f.loop_end != 0 { end = f.loop_end; }
        if end == 0 || !hasLeOwnerLen(units, m, definitions, target, end, facts) { continue; }
        if column_width == 0 || fullRows(units, m, definitions, end, column_width, facts) { return true; }
    }
    return false;
}

// Pair each test with exactly the same arm of the index. Comparing
// only the set of predicates would also accept swapped directions.
recursive fn pairedOffsets(units: const Module[:], m: const Module&, definitions: const u32[:],
    owner: u32, value: u32, predicate: u32, facts: const Fact[:], budget: i64&) -> bool {
    if budget <= 0 { return false; }
    budget--;
    let step = m.node(origin(m, definitions, unwrapSingleExpr(m, value)));
    let test = origin(m, definitions, unwrapSingleExpr(m, predicate));
    let g = m.node(test);
    if step.tag != core::Tag.if_value {
        let condition = guardFact(units, m, definitions, test, true);
        return boundedStep(units, m, definitions, owner, step, condition, facts);
    }
    if g.tag != core::Tag.if_value || !sameTerm(units, m, definitions, step.a, g.a) { return false; }
    return pairedOffsets(units, m, definitions, owner, step.b, g.b, facts, budget) &&
        pairedOffsets(units, m, definitions, owner, step.c, g.c, facts, budget);
}

fn guardedOffset(units: const Module[:], m: const Module&, definitions: const u32[:],
    owner: u32, index: u32, facts: const Fact[:]) -> bool {
    let step = m.node(origin(m, definitions, index));
    let op = scalarOperator(units, m, step);
    if step.tag != core::Tag.if_value && op != core::Op.add && op != core::Op.sub { return false; }
    // The width or remainder can be a saved expression over a different
    // array. Checking only the destination's version would miss that resize.
    for &f in facts {
        if f.invalidated != 0 { return false; }
    }
    for &f in facts {
        if step.tag == core::Tag.if_value {
            if f.cond_node == 0 || f.implied_guard != 0 || !f.cond_truth || hasLengthShrink(m, definitions) { continue; }
            var budget: i64 = 16;
            if pairedOffsets(units, m, definitions, owner, index, f.cond_node, facts, budget) { return true; }
        } else if f.comparison != core::Op.none && boundedStep(units, m, definitions, owner, step, f, facts) {
            return true;
        }
    }
    return false;
}
