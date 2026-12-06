// Shape evidence exposes every operand; emission separately proves lifetimes.
namespace squid_check_storage_core;
import parse.ast;
import check.core;
import check.effects;
import check.storage_ops;
import check.storage_types;
import check.types;
import support.error;
import support.option;

import std;
recursive fn equalStorageType(types: const squid_check_core::Types&, left: squid_check_types::Id, right: squid_check_types::Id, remaining: i64&, depth: i64) -> bool, squid_error::Error {
    if remaining == 0 || depth >= 128 { return false, squid_error::Error.type_limit; }
    remaining -= 1;
    if left == right { return true, squid_error::Error.none; }
    let a = types.node(left);
    let b = types.node(right);
    if a.tag != b.tag { return false, squid_error::Error.none; }
    match a.tag {
        unit, boolean, unsigned32, floating32, unsigned8, signed32, unsigned64, signed64, floating64, signed8, unsigned16, signed16, never => { return true, squid_error::Error.none; },
        variable => { return a.a == b.a, squid_error::Error.none; },
        array => { return equalStorageType(types, a.a, b.a, remaining, depth + 1); },
        usage => {
            if a.b != b.b || a.c != b.c { return false, squid_error::Error.none; }
            return equalStorageType(types, a.a, b.a, remaining, depth + 1);
        },
        function => {
            if a.c != b.c {
                let ra = types.row(a.c); let rb = types.row(b.c);
                if ra.tail != rb.tail { return false, squid_error::Error.none; }
                let la = types.rowLabels(a.c); let lb = types.rowLabels(b.c);
                if la.len != lb.len { return false, squid_error::Error.none; }
                for x, i in la { if x != lb[i] { return false, squid_error::Error.none; } }
            }
            let same_a, err_a = equalStorageType(types, a.a, b.a, remaining, depth + 1);
            if err_a != squid_error::Error.none || !same_a { return same_a, err_a; }
            return equalStorageType(types, a.b, b.b, remaining, depth + 1);
        },
        product => {
            if a.b != b.b { return false, squid_error::Error.none; }
            let xs = types.list(squid_check_types::List { a.a, a.b , ..});
            let ys = types.list(squid_check_types::List { b.a, b.b , ..});
            for x, i in xs {
                let same, err = equalStorageType(types, x, ys[i], remaining, depth + 1);
                if err != squid_error::Error.none || !same { return same, err; }
            }
            return true, squid_error::Error.none;
        },
        record => {
            if a.b != b.b { return false, squid_error::Error.none; }
            for i in 0..a.b {
                let fa = types.recordField(a, i);
                var found = false;
                for j in 0..b.b {
                    let fb = types.recordField(b, j);
                    if fa.name == fb.name {
                        let same, err = equalStorageType(types, fa.ty, fb.ty, remaining, depth + 1);
                        if err != squid_error::Error.none || !same { return same, err; }
                        found = true; break;
                    }
                }
                if !found { return false, squid_error::Error.none; }
            }
            return true, squid_error::Error.none;
        },
        nominal, projection => {
            if a.a != b.a || a.b != b.b { return false, squid_error::Error.none; }
            if a.tag == squid_check_types::Tag.projection && types.projectionMember(a) != types.projectionMember(b) { return false, squid_error::Error.none; }
            let xs = types.nominalArguments(a);
            let ys = types.nominalArguments(b);
            if xs.len != ys.len { return false, squid_error::Error.none; }
            for x, i in xs {
                let same, err = equalStorageType(types, x, ys[i], remaining, depth + 1);
                if err != squid_error::Error.none || !same { return same, err; }
            }
            return true, squid_error::Error.none;
        },
        _ => { return a.a == b.a && a.b == b.b && a.c == b.c, squid_error::Error.none; },
    }
}
struct Pair { expected: squid_check_types::Id, actual: squid_check_types::Id }
struct Contract { pairs: Pair[4] = [default<Pair>(); 4], len: i64 = 0 }
fn same(self_: Contract&, expected: squid_check_types::Id, actual: squid_check_types::Id) { self_.pairs[self_.len] = Pair { expected, actual , ..}; self_.len += 1; }
fn tupleTypeEqual(m: const squid_check_core::Module&, lhs: u32, rhs: u32) -> bool {
    var budget: i64 = 512;
    let equal, error = equalStorageType(m.types, lhs, rhs, budget, 0);
    return error == squid_error::Error.none && equal;
}

fn sequenceTypeArguments(m: const squid_check_core::Module&, wrapper: squid_check_types::Node, is_result: bool) -> const u32[:] {
    let arguments = m.types.nominalArguments(wrapper);
    if arguments.len == 1 && is_result {
        return m.types.list(squid_check_storage_types::productMembers(m.types, arguments[0]));
    }
    return arguments;
}

fn tupleOperationValid(m: const squid_check_core::Module&, op: squid_check_storage_ops::Op, args: const u32[:], result: u32) -> bool {
    let source = m.typeOf(args[0]);
    var input = source;
    var output = result;
    var collection_item: u32 = 0;
    var sequence_result = false;
    var second = squid_check_types::List {};
    if op == squid_check_storage_ops::Op.unzip {
        let item = squid_check_storage_types::readableElement(m.types, source);
        if !item.present { return false; }
        input = item.value;
    } else if op == squid_check_storage_ops::Op.folds {
        let item = squid_check_storage_types::readableElement(m.types, m.typeOf(args[1]));
        if !item.present { return false; }
        collection_item = item.value;
    } else if op == squid_check_storage_ops::Op.map_tuple {
        second = squid_check_storage_types::productMembers(m.types, m.typeOf(args[1]));
    } else if op == squid_check_storage_ops::Op.sequence {
        let wrapper = m.types.node(result);
        if wrapper.tag != squid_check_types::Tag.nominal { return false; }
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
    let inputs = squid_check_storage_types::productMembers(m.types, input);
    let outputs = squid_check_storage_types::productMembers(m.types, output);
    if inputs.len == 0 || inputs.len != outputs.len { return false; }
    if op == squid_check_storage_ops::Op.map_tuple && second.len != inputs.len { return false; }
    let result_types = m.types.list(outputs);
    for field, index in m.types.list(inputs) {
        let target = result_types[index];
        match op {
            unzip => {
                let column = m.types.node(target);
                if column.tag != squid_check_types::Tag.array || !tupleTypeEqual(m, field, column.a) { return false; }
            },
            map_tuple => {
                let callback = m.types.node(field);
                if callback.tag != squid_check_types::Tag.function || callback.c != 0 ||
                    !tupleTypeEqual(m, callback.a, m.types.list(second)[index]) || !tupleTypeEqual(m, callback.b, target) { return false; }
            },
            folds => {
                let parts = m.types.list(squid_check_storage_types::productMembers(m.types, field));
                if parts.len != 3 { return false; }
                let step = m.types.node(parts[1]);
                let finish = m.types.node(parts[2]);
                if step.tag != squid_check_types::Tag.function || finish.tag != squid_check_types::Tag.function ||
                    step.c != 0 || finish.c != 0 { return false; }
                let pair = m.types.list(squid_check_storage_types::productMembers(m.types, step.a));
                if pair.len != 2 || !tupleTypeEqual(m, pair[0], parts[0]) || !tupleTypeEqual(m, pair[1], collection_item) ||
                    !tupleTypeEqual(m, step.b, parts[0]) || !tupleTypeEqual(m, finish.a, parts[0]) ||
                    !tupleTypeEqual(m, finish.b, target) { return false; }
            },
            sequence => {
                let wrapper = m.types.node(result);
                let current = m.types.node(field);
                if current.tag != squid_check_types::Tag.nominal || current.a != wrapper.a || current.b != wrapper.b { return false; }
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

fn contract(m: const squid_check_core::Module&, id: squid_check_core::Id) -> Contract, squid_error::Error {
    let n = m.node(id); let op, error = squid_check_storage_ops::opFromCode(n.c);
    if error != squid_error::Error.none { return Contract {..}, squid_error::Error.invalid_artifact; }
    let args = m.children(id); if args.len != squid_check_storage_ops::arity(op) { return Contract {..}, squid_error::Error.invalid_artifact; }
    let input = m.typeOf(args[0]); let kind = squid_check_storage_types::info(m.types, input);
    var element = squid_check_storage_types::readableElement(m.types, input);
    let index_element = squid_check_storage_types::indexReadableElement(m.types, input);
    let iter_element = squid_check_storage_types::iterableElement(m.types, input);
    let is_owned_packed = squid_check_storage_types::isOwnedPacked(m.types, input);
    let is_owned_seq = squid_check_storage_types::isOwnedSeq(m.types, input);
    let is_min_arr = kind.present && squid_check_storage_types::isMinArray(kind.value.kind);
    let seq_elem = squid_check_storage_types::seqElement(m.types, input);
    let is_growable = m.types.node(input).tag == squid_check_types::Tag.array || is_owned_packed || is_owned_seq;
    var result = Contract {..};
    match op {
        ref, at, link, view, full_view => {
            let out = squid_check_storage_types::info(m.types, n.ty); if !out.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            var expected = squid_check_storage_types::view;
            if op == squid_check_storage_ops::Op.ref || op == squid_check_storage_ops::Op.at { expected = squid_check_storage_types::ref; }
            else if op == squid_check_storage_ops::Op.link { expected = squid_check_storage_types::link; }
            if out.value.kind != expected { return Contract {..}, squid_error::Error.invalid_artifact; }
            if op == squid_check_storage_ops::Op.ref { let place = m.node(args[0]); if place.tag != squid_check_core::Tag.reference && place.tag != squid_check_core::Tag.project { return Contract {..}, squid_error::Error.invalid_artifact; } same(result, input, out.value.element); }
            else { if !element.present || (op == squid_check_storage_ops::Op.link && kind.present && kind.value.kind != squid_check_storage_types::sized_array) { return Contract {..}, squid_error::Error.invalid_artifact; }
                same(result, element.value, out.value.element); for arg in args[1..] { same(result, squid_check_types::u32_type, m.typeOf(arg)); } }
        },
        zip => {
            let input_shape = m.types.node(input);
            let output = m.types.node(n.ty);
            if input_shape.tag != squid_check_types::Tag.product || input_shape.b == 0 ||
                output.tag != squid_check_types::Tag.nominal || output.a != 0xffffffff ||
                output.b != squid_check_storage_types::zipped { return Contract {..}, squid_error::Error.invalid_artifact; }
            let arguments = m.types.nominalArguments(output);
            if arguments.len != 2 { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, input, arguments[0]);
            let items = m.types.node(arguments[1]);
            if items.tag != squid_check_types::Tag.product || items.b != input_shape.b { return Contract {..}, squid_error::Error.invalid_artifact; }
            let item_types = m.types.list(squid_check_types::List{start:items.a,len:items.b});
            let sources = m.types.list(squid_check_types::List{start:input_shape.a,len:input_shape.b});
            for source, index in sources {
                let elem = squid_check_storage_types::readableElement(m.types, source);
                if !elem.present { return Contract {..}, squid_error::Error.invalid_artifact; }
                var budget: i64 = 512;
                let equal, error = equalStorageType(m.types, elem.value, item_types[index], budget, 0);
                if error != squid_error::Error.none { return Contract {..}, error; }
                if !equal { return Contract {..}, squid_error::Error.invalid_artifact; }
            }
        },
        unzip, map_tuple, folds, sequence => {
            if !tupleOperationValid(m, op, args, n.ty) { return Contract {..}, squid_error::Error.invalid_artifact; }
        },
        zip_length, zip_at => {
            if !kind.present || kind.value.kind != squid_check_storage_types::zipped { return Contract {..}, squid_error::Error.invalid_artifact; }
            if op == squid_check_storage_ops::Op.zip_at {
                same(result, squid_check_types::u32_type, m.typeOf(args[1]));
                same(result, kind.value.element, n.ty);
            } else {
                same(result, squid_check_types::u32_type, n.ty);
            }
        },
        load => { if !kind.present || (kind.value.kind != squid_check_storage_types::ref && kind.value.kind != squid_check_storage_types::link) { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, kind.value.element, n.ty); },
        length => { if !iter_element.present { return Contract {..}, squid_error::Error.invalid_artifact; } same(result, squid_check_types::u32_type, n.ty); },
        with_indices => {
            let outer = squid_check_storage_types::unwrapShared(m.types,input);
            let input_element = squid_check_storage_types::readableElement(m.types,outer);
            if m.node(args[1]).tag != squid_check_core::Tag.closure || !input_element.present {
                return Contract {..}, squid_error::Error.invalid_artifact;
            }
            let callback = m.types.node(m.typeOf(args[1]));
            if callback.tag != squid_check_types::Tag.function { return Contract {..}, squid_error::Error.invalid_artifact; }
            let raw = m.types.node(callback.a);
            let takes = raw.tag == squid_check_types::Tag.usage && raw.b == squid_parse_ast::usagekind_own;
            if takes && m.types.node(input).tag != squid_check_types::Tag.array { return Contract {..}, squid_error::Error.invalid_artifact; }
            let callback_input = if takes {raw.a} else {callback.a};
            let sized = squid_check_storage_types::info(m.types, callback_input);
            let len = squid_check_storage_types::lengthOf(m.types, callback_input);
            if !sized.present || !len.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            let old = squid_check_storage_types::info(m.types,outer);
            let is_view = old.present && squid_check_storage_types::isView(old.value.kind);
            let expected = if is_view {squid_check_storage_types::sized_view} else {squid_check_storage_types::sized_array};
            let brand = m.types.node(len.value);
            let effects = m.types.row(callback.c);
            if sized.value.kind != expected || brand.tag != squid_check_types::Tag.nominal || brand.a != m.unit ||
                !squid_check_storage_types::isScopedLength(brand.a,brand.b) ||
                effects.labels.len != 0 || effects.tail != squid_check_effects::Tail.closed {
                return Contract {..}, squid_error::Error.invalid_artifact;
            }
            same(result, input_element.value, sized.value.element);
            let scope = brand.b & ~squid_check_storage_types::scoped_length_base;
            if squid_check_storage_types::scopedLengthOccurs(m.types,callback.b,brand.a,scope) {
                let output = m.types.node(n.ty);
                let out_kind = squid_check_storage_types::info(m.types,callback.b);
                let out_len = squid_check_storage_types::lengthOf(m.types,callback.b);
                if !takes || output.tag != squid_check_types::Tag.array || !out_kind.present ||
                    out_kind.value.kind != squid_check_storage_types::sized_array || !out_len.present ||
                    squid_check_storage_types::scopedLengthOccurs(m.types,out_kind.value.element,brand.a,scope) {
                    return Contract {..}, squid_error::Error.invalid_artifact;
                }
                same(result, len.value, out_len.value);
                same(result, output.a, out_kind.value.element);
            } else {
                same(result, callback.b, n.ty);
            }
        },
        index, indices => {
            let length = squid_check_storage_types::lengthOf(m.types, squid_check_storage_types::unwrapShared(m.types,input));
            var index_ty = n.ty;
            if op == squid_check_storage_ops::Op.indices {
                let array = m.types.node(n.ty);
                if array.tag != squid_check_types::Tag.array { return Contract {..}, squid_error::Error.invalid_artifact; }
                index_ty = array.a;
            }
            let out_length = squid_check_storage_types::indexLength(m.types, index_ty);
            if !length.present || !out_length.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, length.value, out_length.value);
            if op == squid_check_storage_ops::Op.index { same(result, squid_check_types::u32_type, m.typeOf(args[1])); }
        },
        index_value => {
            if !squid_check_storage_types::indexLength(m.types, input).present { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, squid_check_types::u32_type, n.ty);
        },
        read => {
            if !index_element.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, index_element.value, n.ty);
            let idx = m.typeOf(args[1]);
            let index_length = squid_check_storage_types::indexLength(m.types,idx);
            if index_length.present {
                let owner_length = squid_check_storage_types::lengthOf(m.types, squid_check_storage_types::unwrapShared(m.types,input));
                if !owner_length.present { return Contract {..}, squid_error::Error.invalid_artifact; }
                same(result,owner_length.value,index_length.value);
            } else {
                same(result,squid_check_types::u32_type,idx);
            }
        },
        push => {
            if (!is_growable && !is_min_arr) || !iter_element.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, iter_element.value, m.typeOf(args[1]));
            same(result, input, n.ty); },
        push_sized => {
            if !kind.present || !squid_check_storage_types::isSized(kind.value.kind) { return Contract {..}, squid_error::Error.invalid_artifact; }
            let out_info = squid_check_storage_types::info(m.types, n.ty);
            if !out_info.present || !squid_check_storage_types::isSized(out_info.value.kind) { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, kind.value.element, m.typeOf(args[1]));
            same(result, kind.value.element, out_info.value.element); },
        pop => {
            if !is_growable || !iter_element.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, iter_element.value, n.ty); },
        pop_sized => {
            if !kind.present || !squid_check_storage_types::isSized(kind.value.kind) { return Contract {..}, squid_error::Error.invalid_artifact; }
            let out_node = m.types.node(n.ty);
            if out_node.tag != squid_check_types::Tag.product || out_node.b != 2 { return Contract {..}, squid_error::Error.invalid_artifact; }
            let out_items = m.types.list(squid_check_types::List { out_node.a, out_node.b, .. });
            let out_info = squid_check_storage_types::info(m.types, out_items[0]);
            if !out_info.present || !squid_check_storage_types::isSized(out_info.value.kind) { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, kind.value.element, out_info.value.element);
            same(result, kind.value.element, out_items[1]); },
        truncate => {
            if m.types.node(input).tag != squid_check_types::Tag.array { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, squid_check_types::u32_type, m.typeOf(args[1])); same(result, input, n.ty); },
        share => {
            let out = squid_check_storage_types::info(m.types, n.ty);
            if !out.present || out.value.kind != squid_check_storage_types::shared { return Contract {..}, squid_error::Error.invalid_artifact; }
            if kind.present && kind.value.kind == squid_check_storage_types::shared {
                same(result, input, n.ty);
            } else {
                same(result, input, out.value.element);
            }
        },
        zeroize => {
            if m.types.node(input).tag != squid_check_types::Tag.array { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, squid_check_types::unit, n.ty);
        },
        copy => {
            if kind.present && squid_check_storage_types::isView(kind.value.kind) { return Contract {..}, squid_error::Error.invalid_artifact; }
            let expected = squid_check_storage_types::unwrapShared(m.types, input);
            same(result, expected, n.ty);
        },
        with_capacity => {
            if m.types.node(n.ty).tag != squid_check_types::Tag.array && !squid_check_storage_types::isOwnedPacked(m.types, n.ty) && !squid_check_storage_types::isOwnedSeq(m.types, n.ty) { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, squid_check_types::u32_type, input);
        },
        reserve => {
            if !is_growable && !is_min_arr { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, squid_check_types::u32_type, m.typeOf(args[1]));
            same(result, input, n.ty);
        },
        extend => {
            if (!is_growable && !is_min_arr) || !iter_element.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            let src_elem = squid_check_storage_types::iterableElement(m.types, m.typeOf(args[1]));
            if !src_elem.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, iter_element.value, src_elem.value);
            same(result, input, n.ty);
        },
        push_front => {
            if !is_owned_seq || !seq_elem.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, seq_elem.value, m.typeOf(args[1]));
            same(result, input, n.ty);
        },
        pop_front => {
            if !is_owned_seq || !seq_elem.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, seq_elem.value, n.ty);
        },
        insert => {
            if !is_owned_seq || !seq_elem.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, squid_check_types::u32_type, m.typeOf(args[1]));
            same(result, seq_elem.value, m.typeOf(args[2]));
            same(result, input, n.ty);
        },
        remove => {
            if !is_owned_seq || !seq_elem.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, squid_check_types::u32_type, m.typeOf(args[1]));
            same(result, seq_elem.value, n.ty);
        },
        reverse => {
            if !seq_elem.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, squid_check_storage_types::unwrapShared(m.types, input), n.ty);
        },
        split => {
            if !seq_elem.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, squid_check_types::u32_type, m.typeOf(args[1]));
            let out_node = m.types.node(n.ty);
            if out_node.tag != squid_check_types::Tag.product || out_node.b != 2 { return Contract {..}, squid_error::Error.invalid_artifact; }
            let out_items = m.types.list(squid_check_types::List { out_node.a, out_node.b , ..});
            let out_seq = squid_check_storage_types::unwrapShared(m.types, input);
            same(result, out_seq, out_items[0]);
            same(result, out_seq, out_items[1]);
        },
        concat => {
            let lhs_u = squid_check_storage_types::unwrapShared(m.types, input);
            let lhs_i = squid_check_storage_types::info(m.types, lhs_u);
            if lhs_i.present && squid_check_storage_types::isSized(lhs_i.value.kind) {
                let rhs_u = squid_check_storage_types::unwrapShared(m.types, m.typeOf(args[1]));
                let rhs_i = squid_check_storage_types::info(m.types, rhs_u);
                let out_i = squid_check_storage_types::info(m.types, n.ty);
                if !rhs_i.present || !squid_check_storage_types::isSized(rhs_i.value.kind) || !out_i.present || !squid_check_storage_types::isSized(out_i.value.kind) {
                    return Contract {..}, squid_error::Error.invalid_artifact;
                }
                same(result, lhs_i.value.element, rhs_i.value.element);
                same(result, lhs_i.value.element, out_i.value.element);
            } else {
                if !seq_elem.present { return Contract {..}, squid_error::Error.invalid_artifact; }
                let rhs_elem = squid_check_storage_types::seqElement(m.types, m.typeOf(args[1]));
                if !rhs_elem.present { return Contract {..}, squid_error::Error.invalid_artifact; }
                same(result, seq_elem.value, rhs_elem.value);
                same(result, squid_check_storage_types::unwrapShared(m.types, input), n.ty);
            }
        },
        slice => {
            if !seq_elem.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, squid_check_types::u32_type, m.typeOf(args[1]));
            same(result, squid_check_types::u32_type, m.typeOf(args[2]));
            same(result, squid_check_storage_types::unwrapShared(m.types, input), n.ty);
        },
        repeat => {
            let out_seq = squid_check_storage_types::ownedSeqElement(m.types, n.ty);
            if !out_seq.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, squid_check_types::u32_type, input);
            same(result, out_seq.value, m.typeOf(args[1]));
        },
        ramp => {
            let out_seq = squid_check_storage_types::ownedSeqElement(m.types, n.ty);
            if !out_seq.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, squid_check_types::u32_type, input);
            same(result, squid_check_types::u32_type, m.typeOf(args[1]));
            same(result, squid_check_types::u32_type, m.typeOf(args[2]));
            same(result, squid_check_types::u32_type, out_seq.value);
        },
        from_frozen => {
            let sh = squid_check_storage_types::sharedInner(m.types, input);
            if !sh.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            let arr_elem = squid_check_storage_types::arrayElement(m.types, sh.value);
            if !arr_elem.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            let out_seq = squid_check_storage_types::ownedSeqElement(m.types, n.ty);
            if !out_seq.present { return Contract {..}, squid_error::Error.invalid_artifact; }
            same(result, arr_elem.value, out_seq.value);
        },
    }
    return result, squid_error::Error.none;
}
fn validate(m: const squid_check_core::Module&) -> squid_error::Error {
    var present = false;
    for node in m.types.nodes {
        if node.tag != squid_check_types::Tag.nominal && node.tag != squid_check_types::Tag.projection && node.tag != squid_check_types::Tag.type_constructor { continue; }
        let kind = squid_check_storage_types::identity(node.a, node.b);
        if !kind.present { continue; }
        if node.tag != squid_check_types::Tag.nominal || m.types.nominalArguments(node).len != squid_check_storage_types::arity(kind.value) { return squid_error::Error.invalid_artifact; } present = true;
    }
    for node in m.nodes { if node.tag == squid_check_core::Tag.storage || squid_check_storage_types::info(m.types, node.ty).present { present = true; break; } }
    if !present { return squid_error::Error.none; } var remaining: i64 = 1000000;
    for node, index in m.nodes {
        if node.tag == squid_check_core::Tag.storage {
            let evidence, error = contract(m, index as u32); if error != squid_error::Error.none { return error; }
            for pair in evidence.pairs[..evidence.len] { if pair.actual == squid_check_types::never { continue; } let same, error = equalStorageType(m.types, pair.expected, pair.actual, remaining, 0); if error != squid_error::Error.none || !same { return squid_error::Error.invalid_artifact; } }
        } else if node.tag == squid_check_core::Tag.array {
            var element = squid_check_storage_types::arrayElement(m.types, node.ty);
            if !element.present { element = squid_check_storage_types::packedElement(m.types, node.ty); }
            if !element.present { element = squid_check_storage_types::seqElement(m.types, node.ty); }
            if !element.present { return squid_error::Error.invalid_artifact; }
            for child in m.children(index as u32) { if m.typeOf(child) == squid_check_types::never { continue; } let same, error = equalStorageType(m.types, element.value, m.typeOf(child), remaining, 0); if error != squid_error::Error.none || !same { return squid_error::Error.invalid_artifact; } }
        }
    }
    return squid_error::Error.none;
}
