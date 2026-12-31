// Shape evidence exposes every operand; emission separately proves lifetimes.
namespace squid_check_storage_core;
namespace core = squid_check_core;
namespace ops = squid_check_storage_ops;
namespace storage = squid_check_storage_types;
namespace types = squid_check_types;
namespace err = squid_error;
import backend.collection_ops;
import parse.ast;
import parse.lexer;
import check.core;
import check.effects;
import check.storage_ops;
import check.storage_types;
import check.types;
import support.error;
import support.option;

import std;
recursive fn equalStorageType(types: const core::Types&, left: types::Id, right: types::Id, remaining: i64&, depth: i64) -> bool, err::Error {
    if remaining == 0 || depth >= 128 { return false, err::Error.type_limit; }
    remaining -= 1;
    if left == right { return true, err::Error.none; }
    let a = types.node(left);
    let b = types.node(right);
    if a.tag != b.tag { return false, err::Error.none; }
    match a.tag {
        unit, boolean, unsigned32, floating32, unsigned8, signed32, unsigned64, signed64, floating64, signed8, unsigned16, signed16, never => { return true, err::Error.none; },
        variable => { return a.a == b.a, err::Error.none; },
        array => { return equalStorageType(types, a.a, b.a, remaining, depth + 1); },
        usage => {
            if a.b != b.b || a.c != b.c { return false, err::Error.none; }
            return equalStorageType(types, a.a, b.a, remaining, depth + 1);
        },
        function => {
            if a.c != b.c {
                let ra = types.row(a.c); let rb = types.row(b.c);
                if ra.tail != rb.tail { return false, err::Error.none; }
                let la = types.rowLabels(a.c); let lb = types.rowLabels(b.c);
                if la.len != lb.len { return false, err::Error.none; }
                for x, i in la { if x != lb[i] { return false, err::Error.none; } }
            }
            let same_a, err_a = equalStorageType(types, a.a, b.a, remaining, depth + 1);
            if err_a != err::Error.none || !same_a { return same_a, err_a; }
            return equalStorageType(types, a.b, b.b, remaining, depth + 1);
        },
        product => {
            if a.b != b.b { return false, err::Error.none; }
            let xs = types.list(types::List { a.a, a.b , ..});
            let ys = types.list(types::List { b.a, b.b , ..});
            for x, i in xs {
                let same, err = equalStorageType(types, x, ys[i], remaining, depth + 1);
                if err != err::Error.none || !same { return same, err; }
            }
            return true, err::Error.none;
        },
        record => {
            if a.b != b.b { return false, err::Error.none; }
            for i in 0..a.b {
                let fa = types.recordField(a, i);
                var found = false;
                for j in 0..b.b {
                    let fb = types.recordField(b, j);
                    if fa.name == fb.name {
                        let same, err = equalStorageType(types, fa.ty, fb.ty, remaining, depth + 1);
                        if err != err::Error.none || !same { return same, err; }
                        found = true; break;
                    }
                }
                if !found { return false, err::Error.none; }
            }
            return true, err::Error.none;
        },
        nominal, projection => {
            if a.a != b.a || a.b != b.b { return false, err::Error.none; }
            if a.tag == types::Tag.projection && types.projectionMember(a) != types.projectionMember(b) { return false, err::Error.none; }
            let xs = types.nominalArguments(a);
            let ys = types.nominalArguments(b);
            if xs.len != ys.len { return false, err::Error.none; }
            for x, i in xs {
                let same, err = equalStorageType(types, x, ys[i], remaining, depth + 1);
                if err != err::Error.none || !same { return same, err; }
            }
            return true, err::Error.none;
        },
        _ => { return a.a == b.a && a.b == b.b && a.c == b.c, err::Error.none; },
    }
}
struct Pair { expected: types::Id, actual: types::Id }
struct Contract { pairs: Pair[4] = [default<Pair>(); 4], len: i64 = 0 }
fn same(self_: Contract&, expected: types::Id, actual: types::Id) { self_.pairs[self_.len] = Pair { expected, actual , ..}; self_.len += 1; }
fn tupleTypeEqual(m: const core::Module&, lhs: u32, rhs: u32) -> bool {
    var budget: i64 = 512;
    let equal, error = equalStorageType(m.types, lhs, rhs, budget, 0);
    return error == err::Error.none && equal;
}

fn iterableItemMatches(m: const core::Module&, source: u32, item: u32) -> bool {
    var src = source;
    for _ in 0..128 {
        if m.types.node(src).tag != types::Tag.usage { break; }
        src = m.types.node(src).a;
    }
    if m.types.node(src).tag == types::Tag.usage { return false; }
    let elem = storage::iterableElement(m.types, src);
    if elem.present { return tupleTypeEqual(m, elem.value, item); }
    let stag = m.types.node(src).tag;
    if stag != types::Tag.variable && stag != types::Tag.projection { return false; }
    // A generic iterable source gets its storage layout at the call site.
    for goal in m.obligations {
        if goal.kind != types::ObligationKind.collection || goal.signature != storage::iteration { continue; }
        var goal_ty = goal.ty;
        for _ in 0..128 {
            if m.types.node(goal_ty).tag != types::Tag.usage { break; }
            goal_ty = m.types.node(goal_ty).a;
        }
        if m.types.node(goal_ty).tag == types::Tag.usage { continue; }
        if !tupleTypeEqual(m, goal_ty, src) { continue; }
        if tupleTypeEqual(m, goal.result, item) { return true; }
    }
    return false;
}

fn sequenceTypeArguments(m: const core::Module&, wrapper: types::Node, is_result: bool) -> const u32[:] {
    let arguments = m.types.nominalArguments(wrapper);
    if arguments.len == 1 && is_result {
        return m.types.list(storage::productMembers(m.types, arguments[0]));
    }
    return arguments;
}

fn tupleOperationValid(m: const core::Module&, op: ops::Op, args: const u32[:], result: u32) -> bool {
    let source = m.typeOf(args[0]);
    var input = source;
    var output = result;
    var sequence_result = false;
    var second = types::List {};
    if op == ops::Op.unzip {
        let item = storage::readableElement(m.types, source);
        if !item.present { return false; }
        input = item.value;
    } else if op == ops::Op.map_tuple {
        second = storage::productMembers(m.types, m.typeOf(args[1]));
    } else if op == ops::Op.sequence {
        let wrapper = m.types.node(result);
        if wrapper.tag != types::Tag.nominal { return false; }
        var known = false;
        for nominal in m.nominals {
            if nominal.identity.unit != wrapper.a || nominal.identity.decl != wrapper.b { continue; }
            let name = m.name(nominal.diagnostic_name);
            sequence_result = name == "Result";
            known = sequence_result || name == "Maybe";
            break;
        }
        if !known { return false; }
        let parameters = sequenceTypeArguments(m, wrapper, sequence_result);
        if parameters.len != (if sequence_result { 2 } else { 1 }) { return false; }
        output = parameters[0];
    }
    let inputs = storage::productMembers(m.types, input);
    let outputs = storage::productMembers(m.types, output);
    if inputs.len == 0 || inputs.len != outputs.len { return false; }
    if op == ops::Op.map_tuple && second.len != inputs.len { return false; }
    let result_types = m.types.list(outputs);
    for field, index in m.types.list(inputs) {
        let target = result_types[index];
        match op {
            unzip => {
                let column = m.types.node(target);
                if column.tag != types::Tag.array || !tupleTypeEqual(m, field, column.a) { return false; }
            },
            map_tuple => {
                let callback = m.types.node(field);
                if callback.tag != types::Tag.function || callback.c != 0 ||
                    !tupleTypeEqual(m, callback.a, m.types.list(second)[index]) || !tupleTypeEqual(m, callback.b, target) { return false; }
            },
            sequence => {
                let wrapper = m.types.node(result);
                let current = m.types.node(field);
                if current.tag != types::Tag.nominal || current.a != wrapper.a || current.b != wrapper.b { return false; }
                let parameters = sequenceTypeArguments(m, wrapper, sequence_result);
                let given = sequenceTypeArguments(m, current, sequence_result);
                if given.len != parameters.len || !tupleTypeEqual(m, given[0], target) { return false; }
                if given.len == 2 && !tupleTypeEqual(m, given[1], parameters[1]) { return false; }
            },
            _ => { return false; },
        }
    }
    return true;
}

fn contract(m: const core::Module&, id: core::Id) -> Contract, err::Error {
    let n = m.node(id); let op, error = ops::opFromCode(n.c);
    if error != err::Error.none { return Contract {..}, err::Error.invalid_artifact; }
    let args = m.children(id); if args.len != ops::arity(op) { return Contract {..}, err::Error.invalid_artifact; }
    let input = m.typeOf(args[0]); let kind = storage::info(m.types, input);
    var element = storage::readableElement(m.types, input);
    let index_element = storage::indexReadableElement(m.types, input);
    let iter_element = storage::iterableElement(m.types, input);
    let is_owned_packed = storage::isOwnedPacked(m.types, input);
    let is_owned_seq = storage::isOwnedSeq(m.types, input);
    let is_min_arr = kind.present && storage::isMinArray(kind.value.kind);
    let seq_elem = storage::seqElement(m.types, input);
    let is_growable = m.types.node(input).tag == types::Tag.array || is_owned_packed || is_owned_seq;
    var result = Contract {..};
    match op {
        ref, at, link, view, full_view, suffix_view => {
            let out = storage::info(m.types, n.ty); if !out.present { return Contract {..}, err::Error.invalid_artifact; }
            var expected = storage::view;
            if op == ops::Op.ref || op == ops::Op.at { expected = storage::ref; }
            else if op == ops::Op.link { expected = storage::link; }
            let ok_sized_view = op == ops::Op.full_view && out.value.kind == storage::sized_view && storage::lengthOf(m.types, storage::unwrapShared(m.types, input)).present;
            if out.value.kind != expected && !ok_sized_view { return Contract {..}, err::Error.invalid_artifact; }
            if ok_sized_view {
                let in_len = storage::lengthOf(m.types, storage::unwrapShared(m.types, input));
                let out_len = storage::lengthOf(m.types, n.ty);
                if !out_len.present { return Contract {..}, err::Error.invalid_artifact; }
                same(result, in_len.value, out_len.value);
            }
            if op == ops::Op.ref { let place = m.node(args[0]); if place.tag != core::Tag.reference && place.tag != core::Tag.project { return Contract {..}, err::Error.invalid_artifact; } same(result, input, out.value.element); }
            else { if !element.present || (op == ops::Op.link && kind.present && kind.value.kind != storage::sized_array) { return Contract {..}, err::Error.invalid_artifact; }
                same(result, element.value, out.value.element); for arg in args[1..] { same(result, types::u32_type, m.typeOf(arg)); } }
        },
        zip => {
            let input_shape = m.types.node(input);
            let output = m.types.node(n.ty);
            if input_shape.tag != types::Tag.product || input_shape.b == 0 ||
                output.tag != types::Tag.nominal || output.a != 0xffffffff ||
                output.b != storage::zipped { return Contract {..}, err::Error.invalid_artifact; }
            let arguments = m.types.nominalArguments(output);
            if arguments.len != 2 { return Contract {..}, err::Error.invalid_artifact; }
            same(result, input, arguments[0]);
            let items = m.types.node(arguments[1]);
            if items.tag != types::Tag.product || items.b != input_shape.b { return Contract {..}, err::Error.invalid_artifact; }
            let item_types = m.types.list(types::List{start:items.a,len:items.b});
            let sources = m.types.list(types::List{start:input_shape.a,len:input_shape.b});
            for source, index in sources {
                if !iterableItemMatches(m, source, item_types[index]) { return Contract {..}, err::Error.invalid_artifact; }
            }
        },
        unzip, map_tuple, sequence => {
            if !tupleOperationValid(m, op, args, n.ty) { return Contract {..}, err::Error.invalid_artifact; }
        },
        zip_length, zip_start => {
            if !kind.present || kind.value.kind != storage::zipped { return Contract {..}, err::Error.invalid_artifact; }
            if op == ops::Op.zip_length { same(result, types::u32_type, n.ty); }
            else {
                let out = storage::info(m.types, n.ty);
                if !out.present || out.value.kind != storage::zip_state { return Contract {..}, err::Error.invalid_artifact; }
                let from = m.types.nominalArguments(m.types.node(input));
                let to = m.types.nominalArguments(m.types.node(n.ty));
                same(result, from[0], to[0]);
                same(result, from[1], to[1]);
            }
        },
        zip_step => {
            let pair = storage::productMembers(m.types, n.ty);
            if !kind.present || kind.value.kind != storage::zip_state || pair.len != 2 { return Contract {..}, err::Error.invalid_artifact; }
            let items = m.types.list(pair);
            same(result, kind.value.element, items[0]);
            same(result, input, items[1]);
        },
        load => { if !kind.present || (kind.value.kind != storage::ref && kind.value.kind != storage::link) { return Contract {..}, err::Error.invalid_artifact; }
            same(result, kind.value.element, n.ty); },
        length => { if !iter_element.present { return Contract {..}, err::Error.invalid_artifact; } same(result, types::u32_type, n.ty); },
        with_indices => {
            let outer = storage::unwrapShared(m.types,input);
            let input_element = storage::readableElement(m.types,outer);
            if m.node(args[1]).tag != core::Tag.closure || !input_element.present {
                return Contract {..}, err::Error.invalid_artifact;
            }
            let callback = m.types.node(m.typeOf(args[1]));
            if callback.tag != types::Tag.function { return Contract {..}, err::Error.invalid_artifact; }
            let raw = m.types.node(callback.a);
            let takes = raw.tag == types::Tag.usage && raw.b == squid_parse_ast::usagekind_own;
            if takes && m.types.node(input).tag != types::Tag.array { return Contract {..}, err::Error.invalid_artifact; }
            let callback_input = if takes {raw.a} else {callback.a};
            let sized = storage::info(m.types, callback_input);
            let len = storage::lengthOf(m.types, callback_input);
            if !sized.present || !len.present { return Contract {..}, err::Error.invalid_artifact; }
            let old = storage::info(m.types,outer);
            let is_view = old.present && storage::isView(old.value.kind);
            let expected = if is_view {storage::sized_view} else {storage::sized_array};
            let brand = m.types.node(len.value);
            let effects = m.types.row(callback.c);
            if sized.value.kind != expected || brand.tag != types::Tag.nominal || brand.a != m.unit ||
                !storage::isScopedLength(brand.a,brand.b) ||
                effects.labels.len != 0 || effects.tail != squid_check_effects::Tail.closed {
                return Contract {..}, err::Error.invalid_artifact;
            }
            same(result, input_element.value, sized.value.element);
            let scope = brand.b & ~storage::scoped_length_base;
            if storage::scopedLengthOccurs(m.types,callback.b,brand.a,scope) {
                let output = m.types.node(n.ty);
                let out_kind = storage::info(m.types,callback.b);
                let out_len = storage::lengthOf(m.types,callback.b);
                if !takes || output.tag != types::Tag.array || !out_kind.present ||
                    out_kind.value.kind != storage::sized_array || !out_len.present ||
                    storage::scopedLengthOccurs(m.types,out_kind.value.element,brand.a,scope) {
                    return Contract {..}, err::Error.invalid_artifact;
                }
                same(result, len.value, out_len.value);
                same(result, output.a, out_kind.value.element);
            } else {
                same(result, callback.b, n.ty);
            }
        },
        index, indices => {
            let length = storage::lengthOf(m.types, storage::unwrapShared(m.types,input));
            if !length.present { return Contract {..}, err::Error.invalid_artifact; }
            var index_ty = n.ty;
            if op == ops::Op.indices {
                let array = storage::info(m.types, n.ty);
                let out_len = storage::lengthOf(m.types, n.ty);
                if !array.present || array.value.kind != storage::sized_array || !out_len.present {
                    return Contract {..}, err::Error.invalid_artifact;
                }
                same(result, length.value, out_len.value);
                index_ty = array.value.element;
            }
            let out_length = storage::indexLength(m.types, index_ty);
            if !out_length.present { return Contract {..}, err::Error.invalid_artifact; }
            same(result, length.value, out_length.value);
            if op == ops::Op.index { same(result, types::u32_type, m.typeOf(args[1])); }
        },
        index_value => {
            if !storage::indexLength(m.types, input).present { return Contract {..}, err::Error.invalid_artifact; }
            same(result, types::u32_type, n.ty);
        },
        read => {
            if !index_element.present { return Contract {..}, err::Error.invalid_artifact; }
            same(result, index_element.value, n.ty);
            let idx = m.typeOf(args[1]);
            let index_length = storage::indexLength(m.types,idx);
            if index_length.present {
                let owner_length = storage::lengthOf(m.types, storage::unwrapShared(m.types,input));
                if !owner_length.present { return Contract {..}, err::Error.invalid_artifact; }
                same(result,owner_length.value,index_length.value);
            } else {
                same(result,types::u32_type,idx);
            }
        },
        push => {
            if (!is_growable && !is_min_arr) || !iter_element.present { return Contract {..}, err::Error.invalid_artifact; }
            same(result, iter_element.value, m.typeOf(args[1]));
            same(result, input, n.ty); },
        push_sized => {
            if !kind.present || !storage::isSized(kind.value.kind) { return Contract {..}, err::Error.invalid_artifact; }
            let out_info = storage::info(m.types, n.ty);
            if !out_info.present || !storage::isSized(out_info.value.kind) { return Contract {..}, err::Error.invalid_artifact; }
            same(result, kind.value.element, m.typeOf(args[1]));
            same(result, kind.value.element, out_info.value.element); },
        pop => {
            if !is_growable || !iter_element.present { return Contract {..}, err::Error.invalid_artifact; }
            same(result, iter_element.value, n.ty); },
        pop_sized => {
            if !kind.present || !storage::isSized(kind.value.kind) { return Contract {..}, err::Error.invalid_artifact; }
            let out_node = m.types.node(n.ty);
            if out_node.tag != types::Tag.product || out_node.b != 2 { return Contract {..}, err::Error.invalid_artifact; }
            let out_items = m.types.list(types::List { out_node.a, out_node.b, .. });
            let out_info = storage::info(m.types, out_items[0]);
            if !out_info.present || !storage::isSized(out_info.value.kind) { return Contract {..}, err::Error.invalid_artifact; }
            same(result, kind.value.element, out_info.value.element);
            same(result, kind.value.element, out_items[1]); },
        truncate => {
            if m.types.node(input).tag != types::Tag.array { return Contract {..}, err::Error.invalid_artifact; }
            same(result, types::u32_type, m.typeOf(args[1])); same(result, input, n.ty); },
        share => {
            let out = storage::info(m.types, n.ty);
            if !out.present || out.value.kind != storage::shared { return Contract {..}, err::Error.invalid_artifact; }
            if kind.present && kind.value.kind == storage::shared {
                same(result, input, n.ty);
            } else {
                same(result, input, out.value.element);
            }
        },
        zeroize => {
            let is_sized = kind.present && (storage::isSized(kind.value.kind) || storage::isMinArray(kind.value.kind));
            if m.types.node(input).tag != types::Tag.array && !is_sized { return Contract {..}, err::Error.invalid_artifact; }
            same(result, types::unit, n.ty);
        },
        copy => {
            if kind.present && storage::isView(kind.value.kind) { return Contract {..}, err::Error.invalid_artifact; }
            let expected = storage::unwrapShared(m.types, input);
            same(result, expected, n.ty);
        },
        with_capacity => {
            if m.types.node(n.ty).tag != types::Tag.array && !storage::isOwnedPacked(m.types, n.ty) && !storage::isOwnedSeq(m.types, n.ty) { return Contract {..}, err::Error.invalid_artifact; }
            same(result, types::u32_type, input);
        },
        reserve => {
            if !is_growable && !is_min_arr { return Contract {..}, err::Error.invalid_artifact; }
            same(result, types::u32_type, m.typeOf(args[1]));
            same(result, input, n.ty);
        },
        extend => {
            if (!is_growable && !is_min_arr) || !iter_element.present { return Contract {..}, err::Error.invalid_artifact; }
            if !iterableItemMatches(m, m.typeOf(args[1]), iter_element.value) { return Contract {..}, err::Error.invalid_artifact; }
            same(result, input, n.ty);
        },
        push_front => {
            if !is_owned_seq || !seq_elem.present { return Contract {..}, err::Error.invalid_artifact; }
            same(result, seq_elem.value, m.typeOf(args[1]));
            same(result, input, n.ty);
        },
        pop_front => {
            if !is_owned_seq || !seq_elem.present { return Contract {..}, err::Error.invalid_artifact; }
            same(result, seq_elem.value, n.ty);
        },
        insert => {
            if !is_owned_seq || !seq_elem.present { return Contract {..}, err::Error.invalid_artifact; }
            same(result, types::u32_type, m.typeOf(args[1]));
            same(result, seq_elem.value, m.typeOf(args[2]));
            same(result, input, n.ty);
        },
        remove => {
            if !is_owned_seq || !seq_elem.present { return Contract {..}, err::Error.invalid_artifact; }
            same(result, types::u32_type, m.typeOf(args[1]));
            same(result, seq_elem.value, n.ty);
        },
        reverse => {
            if !seq_elem.present { return Contract {..}, err::Error.invalid_artifact; }
            same(result, storage::unwrapShared(m.types, input), n.ty);
        },
        split => {
            if !seq_elem.present { return Contract {..}, err::Error.invalid_artifact; }
            same(result, types::u32_type, m.typeOf(args[1]));
            let out_node = m.types.node(n.ty);
            if out_node.tag != types::Tag.product || out_node.b != 2 { return Contract {..}, err::Error.invalid_artifact; }
            let out_items = m.types.list(types::List { out_node.a, out_node.b , ..});
            let out_seq = storage::unwrapShared(m.types, input);
            same(result, out_seq, out_items[0]);
            same(result, out_seq, out_items[1]);
        },
        concat => {
            let lhs_u = storage::unwrapShared(m.types, input);
            let lhs_i = storage::info(m.types, lhs_u);
            if lhs_i.present && storage::isSized(lhs_i.value.kind) {
                let rhs_u = storage::unwrapShared(m.types, m.typeOf(args[1]));
                let rhs_i = storage::info(m.types, rhs_u);
                let out_i = storage::info(m.types, n.ty);
                if !rhs_i.present || !storage::isSized(rhs_i.value.kind) || !out_i.present || !storage::isSized(out_i.value.kind) {
                    return Contract {..}, err::Error.invalid_artifact;
                }
                same(result, lhs_i.value.element, rhs_i.value.element);
                same(result, lhs_i.value.element, out_i.value.element);
            } else {
                if !seq_elem.present { return Contract {..}, err::Error.invalid_artifact; }
                let rhs_elem = storage::seqElement(m.types, m.typeOf(args[1]));
                if !rhs_elem.present { return Contract {..}, err::Error.invalid_artifact; }
                same(result, seq_elem.value, rhs_elem.value);
                same(result, storage::unwrapShared(m.types, input), n.ty);
            }
        },
        slice => {
            if !seq_elem.present { return Contract {..}, err::Error.invalid_artifact; }
            same(result, types::u32_type, m.typeOf(args[1]));
            same(result, types::u32_type, m.typeOf(args[2]));
            same(result, storage::unwrapShared(m.types, input), n.ty);
        },
        repeat => {
            let out_seq = storage::ownedSeqElement(m.types, n.ty);
            if !out_seq.present { return Contract {..}, err::Error.invalid_artifact; }
            same(result, types::u32_type, input);
            same(result, out_seq.value, m.typeOf(args[1]));
        },
        ramp => {
            let out_seq = storage::ownedSeqElement(m.types, n.ty);
            if !out_seq.present { return Contract {..}, err::Error.invalid_artifact; }
            same(result, types::u32_type, input);
            same(result, types::u32_type, m.typeOf(args[1]));
            same(result, types::u32_type, m.typeOf(args[2]));
            same(result, types::u32_type, out_seq.value);
        },
        from_frozen => {
            let sh = storage::sharedInner(m.types, input);
            if !sh.present { return Contract {..}, err::Error.invalid_artifact; }
            let arr_elem = storage::arrayElement(m.types, sh.value);
            if !arr_elem.present { return Contract {..}, err::Error.invalid_artifact; }
            let out_seq = storage::ownedSeqElement(m.types, n.ty);
            if !out_seq.present { return Contract {..}, err::Error.invalid_artifact; }
            same(result, arr_elem.value, out_seq.value);
        },
        swap => {
            let arr_elem = storage::arrayElement(m.types, input);
            if !arr_elem.present { return Contract {..}, err::Error.invalid_artifact; }
            for idx_arg in [args[1], args[2]] {
                let idx_ty = m.typeOf(idx_arg);
                let idx_len = storage::indexLength(m.types, idx_ty);
                if idx_len.present {
                    let owner_len = storage::lengthOf(m.types, input);
                    if !owner_len.present { return Contract {..}, err::Error.invalid_artifact; }
                    same(result, owner_len.value, idx_len.value);
                } else {
                    same(result, types::u32_type, idx_ty);
                }
            }
            same(result, input, n.ty);
        },
        replace_at => {
            let arr_elem = storage::arrayElement(m.types, input);
            if !arr_elem.present { return Contract {..}, err::Error.invalid_artifact; }
            let idx_ty = m.typeOf(args[1]);
            let idx_len = storage::indexLength(m.types, idx_ty);
            if idx_len.present {
                let owner_len = storage::lengthOf(m.types, input);
                if !owner_len.present { return Contract {..}, err::Error.invalid_artifact; }
                same(result, owner_len.value, idx_len.value);
            } else {
                same(result, types::u32_type, idx_ty);
            }
            same(result, arr_elem.value, m.typeOf(args[2]));
            let out_node = m.types.node(n.ty);
            if out_node.tag != types::Tag.product || out_node.b != 2 { return Contract {..}, err::Error.invalid_artifact; }
            let out_items = m.types.list(types::List { out_node.a, out_node.b, .. });
            same(result, input, out_items[0]);
            same(result, arr_elem.value, out_items[1]);
        },
    }
    return result, err::Error.none;
}

// Inspect the count only after the bounds pass has validated every
// operand and type. Constructor results can carry an exact symbolic size
// when their count is the actual length of a sized array or view.
fn constructorSize(m: const core::Module&, id: u32, remaining: i64&) -> err::Error {
    let extent = storage::lengthOf(m.types, m.typeOf(id));
    if !extent.present { return err::Error.none; }
    let count_id = m.children(id)[0];
    let count = m.node(count_id);
    if count.tag == core::Tag.storage && count.c == ops::opCode(ops::Op.length) {
        let owner = m.typeOf(m.children(count_id)[0]);
        let length = storage::lengthOf(m.types, storage::unwrapShared(m.types, owner));
        if !length.present { return err::Error.invalid_artifact; }
        let same, error = equalStorageType(m.types, extent.value, length.value, remaining, 0);
        if error != err::Error.none { return error; }
        if !same { return err::Error.invalid_artifact; }
        return err::Error.none;
    }
    let length = m.types.node(extent.value);
    if length.tag != types::Tag.nominal || !storage::isLengthLiteral(length.a, length.b) {
        return err::Error.invalid_artifact;
    }
    // Literal fills can also use a named constant or a singleton type.
    if m.arrayOperation(id) == squid_backend_collection_ops::Op.generate || count.tag == core::Tag.constant {
        if count.tag != core::Tag.constant || count.ty != types::u32_type || count.b != 0 ||
            count.a != storage::lengthLiteralValue(length.b) { return err::Error.invalid_artifact; }
    }
    return err::Error.none;
}

// stringExpressionValues stores UTF-8 literal bytes in an array node
// whose public type is opaque. Only accept that exact lowering.
fn stringLiteral(m: const core::Module&, id: u32, string_type: types::NominalIdentity, available: i64&) -> bool {
    let node = m.node(id);
    if string_type.unit == 0 || node.op != core::Op.none || node.c != 0 { return false; }
    var ty = m.types.node(m.typeOf(id));
    if ty.tag == types::Tag.usage { ty = m.types.node(ty.a); }
    if ty.tag != types::Tag.nominal || ty.a != string_type.unit || ty.b != string_type.decl ||
       m.types.nominalArguments(ty).len != 0 { return false; }
    // Bound repeated visits even if lists share ranges in an artifact.
    if m.children(id).len > available { return false; }
    available -= m.children(id).len;
    var point: u8[4] = [0;4];
    var used: i64 = 0;
    for child in m.children(id) {
        let byte = m.node(child);
        if byte.tag != core::Tag.constant || byte.ty != types::u8_type || byte.op != core::Op.none ||
           byte.a > 255 || byte.b != 0 || byte.c != 0 { return false; }
        point[used] = byte.a as u8;
        used++;
        let width = squid_parse_lexer::utf8_width(point[0]);
        if width == 0 { return false; }
        if used == width {
            let scalar, error = squid_parse_lexer::decode_point(point[..used]);
            if error != err::Error.none { return false; }
            used = 0;
        }
    }
    return used == 0;
}

fn validate(m: const core::Module&, string_type: types::NominalIdentity) -> err::Error {
    var present = false;
    for node in m.types.nodes {
        if node.tag != types::Tag.nominal && node.tag != types::Tag.projection && node.tag != types::Tag.type_constructor { continue; }
        let kind = storage::identity(node.a, node.b);
        if !kind.present { continue; }
        if node.tag != types::Tag.nominal || m.types.nominalArguments(node).len != storage::arity(kind.value) { return err::Error.invalid_artifact; } present = true;
    }
    for node in m.nodes { if node.tag == core::Tag.storage || node.tag == core::Tag.array || storage::info(m.types, node.ty).present { present = true; break; } }
    if !present { return err::Error.none; }
    var remaining: i64 = 1000000;
    var literal_bytes = m.extra.len;
    for node, index in m.nodes {
        if node.tag == core::Tag.storage {
            let evidence, error = contract(m, index as u32); if error != err::Error.none { return error; }
            for pair in evidence.pairs[..evidence.len] { if pair.actual == types::never { continue; } let same, error = equalStorageType(m.types, pair.expected, pair.actual, remaining, 0); if error != err::Error.none || !same { return err::Error.invalid_artifact; } }
        } else if node.tag == core::Tag.array_op {
            let op = m.arrayOperation(index as u32);
            if op == squid_backend_collection_ops::Op.generate || op == squid_backend_collection_ops::Op.fill {
                let error = constructorSize(m, index as u32, remaining);
                if error != err::Error.none { return error; }
            }
        } else if node.tag == core::Tag.array {
            var element = storage::arrayElement(m.types, node.ty);
            if !element.present { element = storage::packedElement(m.types, node.ty); }
            if !element.present { element = storage::seqElement(m.types, node.ty); }
            if !element.present {
                if stringLiteral(m, index as u32, string_type, literal_bytes) { continue; }
                return err::Error.invalid_artifact;
            }
            for child in m.children(index as u32) { if m.typeOf(child) == types::never { continue; } let same, error = equalStorageType(m.types, element.value, m.typeOf(child), remaining, 0); if error != err::Error.none || !same { return err::Error.invalid_artifact; } }
        }
    }
    return err::Error.none;
}
