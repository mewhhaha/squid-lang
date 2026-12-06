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

fn scalarOperator(units: const Module[:], m: const Module&, n: squid_check_core::Node) -> Op {
    if n.tag == squid_check_core::Tag.scalar { return n.op; }
    if n.tag != squid_check_core::Tag.associated || n.c == 0 { return squid_check_core::Op.none; }
    let ty = m.typeOf(n.a);
    if unsignedLimit(ty) == 0 { return squid_check_core::Op.none; }
    let target = methodTarget(units, m, ty, n.c, squid_check_types::Operator.none);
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

recursive fn numberRangeImpl(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32, facts: const Fact[:], substitutions: ArgumentRanges, budget: i64&) -> Interval {
    let n = m.node(id);
    let ok_dom, _, dom_lo, dom_hi, dom_signed = squid_check_storage_types::intDomainBounds(m.types, n.ty);
    if ok_dom && (!dom_signed || (dom_lo as! i64) >= 0) {
        if n.tag == squid_check_core::Tag.constant {
            let value = (n.b as u64) << 32 | (n.a as u64);
            return Interval {value, value};
        }
        return Interval {dom_lo, dom_hi};
    }
    let limit = unsignedLimit(n.ty);
    let unknown = Interval {0, limit};
    if id == 0 || limit == 0 || budget <= 0 { return unknown; }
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
    if n.tag == squid_check_core::Tag.scalar && n.op == squid_check_core::Op.numeric_convert {
        let src_ok, _, src_lo, src_hi, src_signed = squid_check_storage_types::intDomainBounds(m.types, m.typeOf(n.a));
        if src_ok && (!src_signed || (src_lo as! i64) >= 0) && src_hi <= limit {
            return Interval {src_lo, src_hi};
        }
        let inner = numberRangeImpl(units, m, definitions, n.a, facts, substitutions, budget);
        if inner.hi <= limit { return inner; }
    }
    if n.tag == squid_check_core::Tag.reference {
        let binding = local(m, id);
        var value = unknown;
        if binding != 0 {
            var substituted = false;
            for si in 0..substitutions.len {
                let argument = substitutions.items[si];
                if argument.binding == binding {
                    value = argument.value;
                    substituted = true;
                    break;
                }
            }
            if !substituted && binding < definitions.len && definitions[binding] != 0 {
                value = numberRangeImpl(units, m, definitions, definitions[binding], facts, substitutions, budget);
            }
        }
        let target = referenceTarget(units, m, m.reference(id));
        if target.binding != 0 {
            let defining .= units[target.unit - 1];
            let symbol = defining.binding(target.binding);
            let body .= defining.body(target.binding);
            if symbol.kind == squid_reuse_principal_interface::Kind.global && body && !body.runtime && !body.is_function {
                let origin = squid_direct_function::scratchReturned(defining, body.root);
                if origin != 0 && unsignedLimit(defining.typeOf(origin)) != 0 {
                    value = numberRangeImpl(units, defining, [], origin, [], ArgumentRanges {}, budget);
                }
            }
        }
        if binding != 0 {
            // Pass 1: apply constant comparison facts first so recursive non-constant
            // guards (e.g. `w <= src.length - (y * w)`) cannot exhaust budget before
            // simple lower/upper bounds like `w >= 2` or `x != 0`.
            var fi: i64 = facts.len;
            while fi > 0 {
                fi--;
                let bound = facts[fi];
                if bound.comparison != squid_check_core::Op.none {
                    let left = local(m, bound.left);
                    let right = local(m, bound.right);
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
            // Pass 2: apply loop bounds and non-constant comparison facts.
            fi = facts.len;
            while fi > 0 && budget > 0 {
                fi--;
                let bound = facts[fi];
                if bound.index == binding && bound.const_hi < 0xffffffffffffffff {
                    value = constrainInterval(value, Interval {0, bound.const_hi}, squid_check_core::Op.less_equal);
                }
                if bound.index == binding && bound.loop_end != 0 {
                    let end = numberRangeImpl(units, m, definitions, bound.loop_end, facts[..fi], substitutions, budget);
                    if bound.upper_only {
                        value = constrainInterval(value, end, squid_check_core::Op.less_equal);
                    } else if end.hi != 0 {
                        value = constrainInterval(value, end, squid_check_core::Op.less);
                    }
                    if bound.loop_first != 0 && (bound.upper_only || end.hi != 0) {
                        let first = numberRangeImpl(units, m, definitions, bound.loop_first, facts[..fi], substitutions, budget);
                        value = constrainInterval(value, first, squid_check_core::Op.greater_equal);
                    }
                }
                if bound.comparison != squid_check_core::Op.none {
                    let left = local(m, bound.left);
                    let right = local(m, bound.right);
                    if left == binding || right == binding {
                        let other_id = if left == binding { bound.right } else { bound.left };
                        if m.node(other_id).tag != squid_check_core::Tag.constant {
                            let compare = if left == binding { bound.comparison } else { reversedComparison(bound.comparison) };
                            let other = numberRangeImpl(units, m, definitions, other_id, facts[..fi], substitutions, budget);
                            value = constrainInterval(value, other, compare);
                        }
                    }
                }
            }
        }
        return value;
    }
    if n.tag == squid_check_core::Tag.call {
        let call = m.call(id);
        if call.arguments.len > 4 || call.own != 0 { return unknown; }
        let target = referenceTarget(units, m, call.target);
        if target.binding == 0 { return unknown; }
        let defining .= units[target.unit - 1];
        let alias, found = squid_direct_function::primitiveAlias(defining, target.binding);
        if found && call.arguments.len == 1 {
            if unsignedLimitIn(m.types, m.typeOf(call.arguments[0])) == 0 { return unknown; }
            let primitive = defining.primitive(alias);
            if primitive.kind == squid_check_core::PrimitiveKind.scalar && primitive.op == squid_check_core::Op.numeric_convert {
                let left = numberRangeImpl(units, m, definitions, call.arguments[0], facts, substitutions, budget);
                return if left.hi <= limit { left } else { unknown };
            }
        }
        if found && call.arguments.len == 2 {
            if unsignedLimit(m.typeOf(call.arguments[0])) == 0 || unsignedLimit(m.typeOf(call.arguments[1])) == 0 { return unknown; }
            let primitive = defining.primitive(alias);
            if primitive.kind != squid_check_core::PrimitiveKind.scalar { return unknown; }
            let left = numberRangeImpl(units, m, definitions, call.arguments[0], facts, substitutions, budget);
            let right = numberRangeImpl(units, m, definitions, call.arguments[1], facts, substitutions, budget);
            return arithmetic(primitive.op, left, right, limit);
        }
        let body .= defining.body(target.binding);
        if !body || !body.is_function { return unknown; }
        let parameters = defining.bodyParameters(body);
        if parameters.len != call.arguments.len { return unknown; }
        var arguments = ArgumentRanges { len: parameters.len, .. };
        for param, index in parameters {
            if unsignedLimit(param.ty) == 0 || unsignedLimit(m.typeOf(call.arguments[index])) == 0 {
                return unknown;
            }
            let value = numberRangeImpl(units, m, definitions, call.arguments[index], facts, substitutions, budget);
            arguments.items[index] = ArgumentRange {param.binding, value};
        }
        let result = squid_direct_function::scratchReturned(defining, body.root);
        if result == 0 || unsignedLimit(defining.typeOf(result)) == 0 { return unknown; }
        return numberRangeImpl(units, defining, [], result, [], arguments, budget);
    }
    if n.tag == squid_check_core::Tag.project {
        let projection = m.projection(n.b);
        let source_ty = m.typeOf(n.a);
        let source_limit = unsignedLimit(source_ty);
        if projection.variants.len == 0 && source_limit != 0 && projection.field != 0 {
            let target = methodTarget(units, m, source_ty, projection.field, squid_check_types::Operator.none);
            if target.binding != 0 {
                let defining .= units[target.unit - 1];
                let alias, found = squid_direct_function::primitiveAlias(defining, target.binding);
                if found && defining.primitive(alias).op == squid_check_core::Op.numeric_convert {
                    let source = numberRangeImpl(units, m, definitions, n.a, facts, substitutions, budget);
                    if source.hi <= limit { return source; }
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
    if n.tag != squid_check_core::Tag.scalar && n.tag != squid_check_core::Tag.associated { return unknown; }
    if unsignedLimitIn(m.types, m.typeOf(n.a)) == 0 { return unknown; }
    let op = scalarOperator(units, m, n);
    if op == squid_check_core::Op.none { return unknown; }
    let left = numberRangeImpl(units, m, definitions, n.a, facts, substitutions, budget);
    if op == squid_check_core::Op.numeric_convert {
        return if left.hi <= limit { left } else { unknown };
    }
    if n.b == 0 || unsignedLimitIn(m.types, m.typeOf(n.b)) == 0 { return unknown; }
    let right = numberRangeImpl(units, m, definitions, n.b, facts, substitutions, budget);
    return arithmetic(op, left, right, limit);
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
