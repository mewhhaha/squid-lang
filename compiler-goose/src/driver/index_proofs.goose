// Admit direct indexed accesses only where typed Core establishes the bound.
namespace squid_index_proofs;
namespace collections = squid_backend_collection_ops;
namespace core = squid_check_core;
namespace ops = squid_check_storage_ops;
namespace storage = squid_check_storage_types;
namespace types = squid_check_types;
namespace err = squid_error;
namespace iface = squid_reuse_principal_interface;
import .index_ranges;
import reuse.principal_interface;
import .index_histograms;
import .index_scans;
import .index_proof_workers;
import check.core;
import check.frozen_core_graph;
import check.scalar_ops;
import check.storage_types;
import check.storage_ops;
import direct.function;
import direct.proven;
import direct.writer;
import check.types;
import backend.collection_ops;
import support.error;
import support.native;

type Module = core::Module;
type Graph = squid_check_frozen_core_validation::Graph;
type Kind = squid_check_frozen_core_validation::Kind;
type Tag = core::Tag;
type Op = core::Op;
type Operator = types::Operator;
type BindingRef = core::BindingRef;

struct Fact {
    owner: u32,
    index: u32,
    upper_only: bool = false,
    range_end: u32 = 0,
    loop_first: u32 = 0,
    loop_end: u32 = 0,
    minimum_owner: u32 = 0,
    minimum_field: u32 = 0,
    minimum: u32 = 0,
    length_hi: u32 = 0xffffffff,
    minimum_node: u32 = 0,
    cursor_binding: u32 = 0,
    cursor_start: u32 = 0,
    cursor_stride: u32 = 0,
    cursor_end: u32 = 0,
    access_owner: u32 = 0,
    access_index: u32 = 0,
    search_owner: u32 = 0,
    search_index: u32 = 0,
    sentinel: u32 = 0,
    const_lo: u64 = 0,
    const_hi: u64 = 0xffffffffffffffff,
    comparison: Op = core::Op.none,
    left: u32 = 0,
    right: u32 = 0,
    invalidated: u32 = 0,
    invalidated_by: u32 = 0,
    witness: u32 = 0,
    // A destructured result is an independent value. Retain the call and
    // slot for length queries only, without making it an alias in definitions.
    result_binding: u32 = 0,
    result_call: u32 = 0,
    result_slot: u32 = 0,
    // With no start, the exact length can come from a collection argument.
    exact_len_owner: u32 = 0,
    exact_len_node: u32 = 0,
    exact_len_start: u32 = 0,
    span_owner: u32 = 0,
    span_start: u32 = 0,
    span_len: u32 = 0,
    checked_sum_binding: u32 = 0,
    checked_sum_a: u32 = 0,
    checked_sum_b: u32 = 0,
    simd_u8_bound_binding: u32 = 0,
    simd_u8_bound_const: u32 = 0,
    // A scan or generator associates a collection version with a strict limit.
    // An iteration links its binding to the same collection version.
    element_source: u32 = 0,
    // A U32 bound, or a collection argument whose length is the bound.
    element_limit: u32 = 0,
    // These are Core nodes. Keep the unconditional limit empty when
    // membership still depends on excluding a marker at the use site.
    guarded_limit: u32 = 0,
    element_marker: u32 = 0,
    element_other: u32 = 0, // A second explicit marker, e.g. closed = n + 1.
    // A validated row ties two projection nodes to a target node and source witness.
    row_target: u32 = 0,
    row_start: u32 = 0,
    row_count: u32 = 0,
    element_binding: u32 = 0,
    // The guard is known false only inside this specific else arm.
    else_branch: u32 = 0,
    false_guard: u32 = 0,
    // Checked `@[invariant(...)]` instantiated onto destructured local bindings.
    inv_unit: u32 = 0,
    inv_index: u32 = 0,
    inv_lhs_b: u32 = 0,
    inv_rhs1_b: u32 = 0,
    inv_rhs2_b: u32 = 0,
    // Monotonic append/extend post-length span: `grow_owner.length >= grow_prev.length + grow_min` without overflow.
    grow_owner: u32 = 0,
    grow_prev: u32 = 0,
    grow_min: u32 = 0,
    grow_count: u32 = 0, // U32 expression appended on every normal return.
    // Conditional guard implication: when `cond_node` has value `cond_truth`,
    // `implied_guard` holds with value `implied_truth` (e.g. `!(A and B)` => `A -> !B`).
    cond_node: u32 = 0,
    cond_truth: bool = false,
    implied_guard: u32 = 0,
    implied_truth: bool = false,
}

fn lastOwnerInvalidation(m: const Module&, definitions: const u32[:], owner_binding: u32, facts: const Fact[:]) -> i64 {
    return lastPathInvalidation(m, definitions, OwnerPath {binding: owner_binding, ..}, facts);
}

fn lastPathInvalidation(m: const Module&, definitions: const u32[:], path: OwnerPath, facts: const Fact[:]) -> i64 {
    if path.binding == 0 { return -1; }
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let inv = facts[fi].invalidated;
        if inv == 0 { continue; }
        let target = m.children(facts[fi].invalidated_by)[0];
        if local(m, target) != 0 {
            if keepsLength(m, definitions, path.binding, inv) { return fi; }
            continue;
        }
        // Removing a cell changes a row length but leaves the number
        // of rows intact. Different dynamic indices may name the same row.
        let row = path.has_idx_const || path.idx_binding != 0;
        var changed, indexed = mutationPath(m, target);
        if indexed && !row && !path.open_fields &&
            (path.field1 != 0 || storage::arrayElement(m.types, m.binding(path.binding).ty).present) { continue; }
        if path.field1 != 0 || row {
            var parent = path;
            parent.binding = inv;
            parent.has_idx_const = false;
            parent.idx_binding = 0;
            if !path.open_fields && !changed.open_fields && !sameOwnerPath(m, definitions, changed, parent) { continue; }
            changed = path;
            changed.binding = inv;
        }
        var current = changed;
        current.binding = path.binding;
        if sameOwnerPath(m, definitions, current, changed) { return fi; }
    }
    return -1;
}

// A forwarded projection can join names from different modules.
struct FieldRef {
    unit: u32 = 0,
    symbol: u32 = 0,
}

fn fieldName(units: const Module[:], field: FieldRef) -> const u8[:] {
    if field.symbol == 0 { return ""; }
    return units[field.unit - 1].fieldSpelling(field.symbol).value;
}

// Build requirements from the leaf back to the caller. Never publish a
// partial path when an alias or a forwarding call exceeds the proof budget.
struct FieldPath {
    items: FieldRef[32] = [FieldRef {..}; 32],
    start: i64 = 32,
}

fn prependFields(m: const Module&, owner: OwnerPath, fields: FieldPath&) -> bool {
    var path = owner;
    while path.field1 != 0 {
        let symbol = popField(m, path);
        if fields.start == 0 || !m.fieldSpelling(symbol).present { return false; }
        fields.start--;
        fields.items[fields.start] = FieldRef {m.unit, symbol};
    }
    return true;
}

fn matchesFields(units: const Module[:], m: const Module&, owner: OwnerPath, fields: const FieldRef[:]) -> bool {
    if owner.has_idx_const || owner.idx_binding != 0 { return false; }
    var path = owner;
    var i = fields.len;
    while path.field1 != 0 {
        if i == 0 { return false; }
        i--;
        let name = m.fieldSpelling(popField(m, path));
        if !name.present || name.value != fieldName(units, fields[i]) { return false; }
    }
    return i == 0;
}

var explain_proofs = false;

struct Failure {
    node: u32 = 0,
    impossible: bool = false,
    unit: u32 = 0,
    minimum: u32 = 0,
    source: u32 = 0,
    source_unit: u32 = 0,
    fields: FieldPath = FieldPath {..},
    declared_only: bool = false,
    callback_parameter: u32 = 0,
    table_argument: u32 = 0,
    row_width: u32 = 0,
    selector: u32 = 0,
    ordered: bool = false,
    end_bounded: bool = false,
    width: u32 = 0,
}

struct OwnerPath {
    binding: u32 = 0,
    field1: u32 = 0,
    field2: u32 = 0,
    // Longer paths reference the existing projection chain or update
    // selectors. Only cross-function proofs need to materialize their names.
    tail: u32 = 0,
    extra: u32 = 0,
    // Updates store selectors root first. Keep the end position when
    // unwrapping a record consumes fields at the start of the path.
    selector_end: u32 = 0,
    open_fields: bool = false,
    idx_binding: u32 = 0,
    idx_const: u32 = 0,
    has_idx_const: bool = false,
}

fn projectionFieldSymbol(m: const Module&, proj_id: u32) -> u32 {
    return m.projection(proj_id).field;
}

fn sameFieldSymbol(m: const Module&, a: u32, b: u32) -> bool {
    if a == 0 || b == 0 { return false; }
    if a == b { return true; }
    let sa = m.fieldSpelling(a);
    let sb = m.fieldSpelling(b);
    return sa.present && sb.present && sa.value == sb.value;
}

fn hasIndexedAtObligation(m: const Module&, ty: u32) -> bool {
    for ob in m.obligations {
        if ob.kind != types::ObligationKind.field || ob.ty != ty || ob.result <= types::never { continue; }
        let rn = m.types.node(ob.result);
        if rn.tag == types::Tag.function && rn.a == types::u32_type { return true; }
    }
    return false;
}

fn isElementReadMethod(units: const Module[:], target: BindingRef) -> bool {
    if target.binding == 0 || target.unit == 0 || target.unit > units.len { return false; }
    let defining .= units[target.unit - 1];
    let body .= defining.body(target.binding);
    if !body || !body.is_function || body.runtime { return false; }
    let parameters = defining.bodyParameters(body);
    if parameters.len != 2 || parameters[0].binding == 0 || parameters[1].binding == 0 { return false; }
    let result = squid_direct_function::scratchReturned(defining, body.root);
    let src, idx = readOperands(defining, result);
    return src != 0 && local(defining, src) == parameters[0].binding && local(defining, idx) == parameters[1].binding;
}

fn methodReadOperands(units: const Module[:], m: const Module&, id: u32) -> u32, u32, bool {
    if id == 0 { return 0, 0, false; }
    let n = m.node(id);
    if n.tag != core::Tag.apply || m.typeOf(n.b) != types::u32_type { return 0, 0, false; }
    let proj = m.node(n.a);
    if proj.tag != core::Tag.project { return 0, 0, false; }
    let projection = m.projection(proj.b);
    if projection.variants.len != 0 || projection.field == 0 { return 0, 0, false; }
    var ty = m.typeOf(proj.a);
    if m.types.node(ty).tag == types::Tag.usage { ty = m.types.node(ty).a; }
    ty = storage::unwrapShared(m.types, ty);
    let st = storage::info(m.types, ty);
    if st.present && (storage::isView(st.value.kind) || st.value.kind == storage::seq) {
        let rkind = if storage::isView(st.value.kind) { storage::view } else { st.value.kind };
        let target = methodTarget(units, m, rkind, projection.field, types::Operator.none, 0xffffffff);
        if isElementReadMethod(units, target) { return proj.a, n.b, false; }
        return 0, 0, false;
    }
    if storage::arrayElement(m.types, ty).present {
        let target = methodTarget(units, m, 0xffffffff, projection.field, types::Operator.none, 0);
        if isElementReadMethod(units, target) { return proj.a, n.b, false; }
        return 0, 0, false;
    }
    if m.types.node(ty).tag == types::Tag.variable {
        for ob in m.obligations {
            if ob.kind == types::ObligationKind.field && ob.ty == ty &&
                sameFieldSymbol(m, ob.name, projection.field) && ob.result > types::never {
                let rn = m.types.node(ob.result);
                if rn.tag == types::Tag.function && rn.a == types::u32_type {
                    return proj.a, n.b, true;
                }
            }
        }
    }
    return 0, 0, false;
}

// Set array_argument only when checking a direct helper at a call with a
// concrete array. The returned receiver must then be that formal parameter.
fn lengthTargetNode(units: const Module[:], m: const Module&, id: u32, array_argument: bool = false) -> u32 {
    if id == 0 { return 0; }
    let n = m.node(id);
    if n.tag == core::Tag.array_op && m.arrayOperation(id) == collections::Op.length {
        let args = m.children(id);
        if args.len != 0 { return args[0]; }
        return 0;
    }
    if n.tag == core::Tag.storage {
        let op, err = ops::opFromCode(n.c);
        if err == err::Error.none && op == ops::Op.length {
            let args = m.children(id);
            if args.len != 0 { return args[0]; }
        }
        return 0;
    }
    if n.tag == core::Tag.call || n.tag == core::Tag.apply {
        if n.ty != types::u32_type { return 0; }
        var cargs: u32[4] = [0; 4];
        var cargc: i64 = 0;
        let target, _ = unwrapCallTarget(units, m, id, cargs[..], cargc);
        if cargc == 1 && isLengthMethod(units, target) { return cargs[0]; }
        return 0;
    }
    if n.tag != core::Tag.project { return 0; }
    var ty = m.typeOf(n.a);
    if m.types.node(ty).tag == types::Tag.usage { ty = m.types.node(ty).a; }
    ty = storage::unwrapShared(m.types, ty);
    var receiver: u32 = 0xffffffff;
    var receiver_unit: u32 = 0;
    let storage = storage::info(m.types, ty);
    if storage.present && (storage::isView(storage.value.kind) || storage.value.kind == storage::seq) {
        receiver = if storage::isView(storage.value.kind) { storage::view } else { storage.value.kind };
        receiver_unit = 0xffffffff;
    } else if m.types.node(ty).tag == types::Tag.variable && !array_argument {
        // A field named length on an arbitrary record proves nothing.
        // The same type variable (or another projection of the same field on
        // the same receiver type) must also require built-in indexing.
        let spelling = m.fieldSpelling(m.projection(n.b).field);
        if !spelling.present || spelling.value != "length" { return 0; }
        for ob in m.obligations {
            if ob.kind == types::ObligationKind.collection && ob.ty == ty &&
                (ob.signature == storage::indexed_write || ob.signature == storage::indexed_read ||
                 ob.signature == storage::contiguous_read) { return n.a; }
        }
        if m.typeOf(id) == types::u32_type && hasIndexedAtObligation(m, ty) { return n.a; }
        let inner = m.node(n.a);
        if inner.tag == core::Tag.project {
            let rty = m.typeOf(inner.a);
            let ffield = m.projection(inner.b).field;
            if rty > types::never && ffield != 0 {
                for ob1 in m.obligations {
                    if (ob1.kind != types::ObligationKind.field && ob1.kind != types::ObligationKind.writable_field) ||
                        ob1.ty != rty || !sameFieldSymbol(m, ob1.name, ffield) || ob1.result <= types::never { continue; }
                    if m.typeOf(id) == types::u32_type && hasIndexedAtObligation(m, ob1.result) { return n.a; }
                    for ob2 in m.obligations {
                        if ob2.kind == types::ObligationKind.collection && ob2.ty == ob1.result &&
                            (ob2.signature == storage::indexed_write || ob2.signature == storage::indexed_read ||
                             ob2.signature == storage::contiguous_read) { return n.a; }
                    }
                }
            }
        }
        return 0;
    } else if m.types.node(ty).tag != types::Tag.variable && !storage::arrayElement(m.types, ty).present {
        return 0;
    }
    let projection = m.projection(n.b);
    if projection.variants.len != 0 || projection.field == 0 { return 0; }
    let target = methodTarget(units, m, receiver, projection.field, types::Operator.none, receiver_unit);
    if isLengthMethod(units, target) { return n.a; }
    return 0;
}

fn isLengthMethod(units: const Module[:], target: BindingRef) -> bool {
    if target.binding == 0 || target.unit == 0 || target.unit > units.len { return false; }
    let defining .= units[target.unit - 1];
    let body .= defining.body(target.binding);
    if !body || !body.is_function || body.runtime { return false; }
    let parameters = defining.bodyParameters(body);
    if parameters.len != 1 || parameters[0].binding == 0 { return false; }
    let result = squid_direct_function::scratchReturned(defining, body.root);
    return squid_direct_function::lengthReceiver(defining, result) == parameters[0].binding;
}

fn projectedOwner(m: const Module&, id: u32) -> OwnerPath {
    if id == 0 { return OwnerPath {..}; }
    let b = local(m, id);
    if b != 0 { return OwnerPath {binding: b, ..}; }
    let n = m.node(id);
    if n.tag == core::Tag.project {
        var path = OwnerPath {..};
        var cursor = id;
        while m.node(cursor).tag == core::Tag.project {
            let step = m.node(cursor);
            let symbol = projectionFieldSymbol(m, step.b);
            if symbol == 0 { return OwnerPath {..}; }
            // A computed member can depend on any sibling. The same
            // projection on an unchanged receiver (e.g. s.as_bytes)
            // still identifies the length checked by a local guard.
            if m.projectionVariants(step.b).len == 0 { path.open_fields = true; }
            if path.field2 != 0 {
                path.tail = id;
                path.extra++;
            }
            path.field2 = path.field1;
            path.field1 = symbol;
            cursor = step.a;
        }
        path.binding = local(m, cursor);
        if path.binding == 0 { return OwnerPath {..}; }
        return path;
    }
    return OwnerPath {..};
}

// A row is identified by its array (possibly a field) and its index.
// Use the same representation for a read and an update selector.
fn indexedOwner(m: const Module&, definitions: const u32[:], owner: OwnerPath, index: u32) -> OwnerPath {
    if owner.binding == 0 { return OwnerPath {..}; }
    var path = owner;
    let c, known = sameConstU32(m, definitions, index);
    if known {
        path.idx_const = c;
        path.has_idx_const = true;
    } else {
        path.idx_binding = local(m, index);
        if path.idx_binding == 0 { return OwnerPath {..}; }
    }
    return path;
}

fn readOperands(m: const Module&, id: u32) -> u32, u32 {
    if id == 0 { return 0, 0; }
    let n = m.node(id);
    if (n.tag == core::Tag.array_op && m.arrayOperation(id) == collections::Op.get) ||
        (n.tag == core::Tag.storage && n.c == ops::opCode(ops::Op.read)) {
        let args = m.children(id);
        if args.len == 2 { return args[0], args[1]; }
    }
    return 0, 0;
}

fn extractOwnerPath(m: const Module&, definitions: const u32[:], id: u32) -> OwnerPath {
    let source, index = readOperands(m, id);
    if source == 0 { return projectedOwner(m, id); }
    return indexedOwner(m, definitions, projectedOwner(m, source), index);
}

// Even an expression index may select a row whose length was checked.
fn mutationPath(m: const Module&, id: u32) -> OwnerPath, bool {
    let source, _ = readOperands(m, id);
    if source != 0 { return projectedOwner(m, source), true; }
    return projectedOwner(m, id), false;
}

fn updatePrefixOwnerPath(m: const Module&, definitions: const u32[:], id: u32, ordinal: i64) -> OwnerPath {
    let binding = local(m, m.updateInfo(id).root);
    if binding == 0 || ordinal <= 0 { return OwnerPath {..}; }
    let steps = m.updateSelectors(id);
    var path = OwnerPath {binding: binding, ..};
    for step, i in steps[..ordinal] {
        if i + 1 == ordinal && step.kind == core::UpdateKind.index {
            return indexedOwner(m, definitions, path, step.index);
        }
        if step.kind != core::UpdateKind.field { return OwnerPath {..}; }
        let field = projectionFieldSymbol(m, step.projection);
        if field == 0 { return OwnerPath {..}; }
        if i == 0 { path.field1 = field; }
        else if i == 1 { path.field2 = field; }
        else { path.tail = id; path.extra++; path.selector_end = (i + 1) as u32; }
    }
    return path;
}

// Walk from the leaf towards the root without allocating a field list.
fn popField(m: const Module&, path: OwnerPath&) -> u32 {
    if path.extra != 0 {
        path.extra--;
        let step = m.node(path.tail);
        if step.tag == core::Tag.update {
            path.selector_end--;
            return projectionFieldSymbol(m, m.updateSelectors(path.tail)[path.selector_end].projection);
        }
        path.tail = step.a;
        return projectionFieldSymbol(m, step.b);
    }
    if path.field2 != 0 {
        let field = path.field2;
        path.field2 = 0;
        return field;
    }
    let field = path.field1;
    path.field1 = 0;
    return field;
}

// A different branch preserves the value. Writing an element of this
// exact array preserves only its length. Replacing any prefix proves neither.
fn updatePreservesPath(m: const Module&, value: u32, owner: OwnerPath, length_only: bool) -> bool {
    let steps = m.updateSelectors(value);
    let row = owner.idx_binding != 0 || owner.has_idx_const;
    if owner.field1 == 0 && !row { return false; }
    let plain = m.updatePath(value);
    var count = plain.len;
    if steps.len != 0 {
        count = 0;
        for step in steps {
            if step.kind != core::UpdateKind.field { break; }
            count++;
        }
    }
    var depth: i64 = 0;
    if owner.field1 != 0 { depth = 1; }
    if owner.field2 != 0 { depth = 2 + owner.extra; }
    let indexed = count == depth && count < steps.len && steps[count].kind == core::UpdateKind.index;
    var path = owner;
    while depth > 0 {
        depth--;
        let symbol = popField(m, path);
        if depth >= count { continue; }
        var projection: u32 = 0;
        if steps.len == 0 { projection = plain[depth]; }
        else { projection = steps[depth].projection; }
        let written = projectionFieldSymbol(m, projection);
        if written == 0 { return false; }
        if !sameFieldSymbol(m, symbol, written) { return true; }
    }
    if !length_only || !indexed { return false; }
    // A write to a cell preserves the row length. Replacing a whole
    // row can change it, even when both selectors used the same index.
    return !row || (count + 1 < steps.len && steps[count + 1].kind == core::UpdateKind.index);
}

fn sameOwnerPath(m: const Module&, definitions: const u32[:], cur: OwnerPath, old: OwnerPath) -> bool {
    if cur.binding == 0 || old.binding == 0 { return false; }
    if (cur.open_fields || old.open_fields) && cur.binding != old.binding { return false; }
    let cur_has_idx = cur.idx_binding != 0 || cur.has_idx_const;
    let old_has_idx = old.idx_binding != 0 || old.has_idx_const;
    if cur_has_idx != old_has_idx { return false; }
    if cur_has_idx {
        if cur.has_idx_const && old.has_idx_const {
            if cur.idx_const != old.idx_const { return false; }
        } else if cur.idx_binding != 0 && old.idx_binding != 0 {
            if cur.idx_binding != old.idx_binding { return false; }
        } else {
            return false;
        }
    }
    if (cur.field1 == 0) != (old.field1 == 0) { return false; }
    if cur.field1 != 0 && !sameFieldSymbol(m, cur.field1, old.field1) { return false; }
    if (cur.field2 == 0) != (old.field2 == 0) { return false; }
    if cur.field2 != 0 && !sameFieldSymbol(m, cur.field2, old.field2) { return false; }
    if cur.extra != old.extra { return false; }
    if cur.extra != 0 {
        var a = cur;
        var b = old;
        while a.extra != 0 {
            if !sameFieldSymbol(m, popField(m, a), popField(m, b)) { return false; }
        }
    }
    if cur.field1 == 0 && !cur_has_idx {
        return keepsLength(m, definitions, cur.binding, old.binding);
    }
    var proof = LengthProof { remaining: 128, path: cur, .. };
    return keepsLengthWithin(m, definitions, cur.binding, old.binding, proof);
}

fn literalLengthFromType(m: const Module&, raw_ty: u32) -> u32, bool {
    if raw_ty == 0 { return 0, false; }
    var ty = raw_ty;
    if m.types.node(ty).tag == types::Tag.usage { ty = m.types.node(ty).a; }
    ty = storage::unwrapShared(m.types, ty);
    let len = storage::lengthOf(m.types, ty);
    if len.present {
        let ln = m.types.node(len.value);
        if ln.tag == types::Tag.nominal && storage::isLengthLiteral(ln.a, ln.b) {
            return storage::lengthLiteralValue(ln.b), true;
        }
    }
    return 0, false;
}

// Trace only the requested length. Different tuple elements can refer to
// different arguments, and a record update may replace just one field.
fn priorLengthPath(units: const Module[:], m: const Module&, definitions: const u32[:], path: OwnerPath, facts: const Fact[:]) -> OwnerPath {
    let unknown = OwnerPath {..};
    if path.has_idx_const || path.idx_binding != 0 || path.open_fields { return unknown; }
    var selected = FieldPath {..};
    if !prependFields(m, path, selected) { return unknown; }
    let fields = selected.items[selected.start..];
    var call: u32 = 0;
    var slot: i64 = -1;
    let src = if path.binding < definitions.len { definitions[path.binding] } else { 0 };
    if src != 0 {
        let tag = m.node(src).tag;
        if tag == core::Tag.call || tag == core::Tag.apply {
            call = src;
        } else if fields.len != 0 {
            let base, value, used = fieldSource(units, m, src, fields);
            if base != 0 {
                var prior = path;
                prior.binding = local(m, base);
                return prior;
            }
            var prior = extractOwnerPath(m, definitions, value);
            let rest = fields[used..];
            if rest.len != 0 {
                if prior.field1 != 0 || prior.has_idx_const || prior.idx_binding != 0 { return unknown; }
                prior.field1 = rest[0].symbol;
                if rest.len > 1 { prior.field2 = rest[1].symbol; }
                if rest.len > 2 {
                    prior.tail = path.tail;
                    prior.selector_end = path.selector_end;
                    prior.extra = (rest.len - 2) as u32;
                }
            }
            return prior;
        } else if tag == core::Tag.project && m.projectionVariants(m.node(src).b).len != 0 {
            return extractOwnerPath(m, definitions, src);
        } else {
            return unknown;
        }
    } else {
        for f in facts {
            if f.result_binding != path.binding { continue; }
            call = f.result_call;
            slot = f.result_slot as i64;
            break;
        }
    }
    if call == 0 { return unknown; }
    let summary, arg = selectedCallLength(units, m, call, LengthSelection {fields: fields, slot: slot});
    if summary.kind == 4 {
        var prior = path;
        prior.binding = local(m, arg);
        return prior;
    }
    if summary.kind == 1 && summary.add_const == 0 { return extractOwnerPath(m, definitions, arg); }
    return unknown;
}

fn provenPath(units: const Module[:], m: const Module&, definitions: const u32[:], target_path: OwnerPath, owner_ty: u32, index_node: u32, facts: const Fact[:]) -> bool {
    var path = target_path;
    for hop in 0..8 {
        if path.binding == 0 { break; }
        let cut = lastPathInvalidation(m, definitions, path, facts);
        if provenPathHere(units, m, definitions, path, owner_ty, index_node, facts[cut + 1..], cut < 0) { return true; }
        if cut >= 0 { break; }
        path = priorLengthPath(units, m, definitions, path, facts);
    }
    return false;
}

// A helper may measure a stored field instead of its whole argument.
// Compare the resolved projection across modules without searching for or
// synthesizing a projection node in the caller.
fn measuresField(units: const Module[:], m: const Module&, path: OwnerPath, term: u32, owner_ty: u32) -> bool {
    if path.binding == 0 || path.field1 == 0 || path.field2 != 0 || path.open_fields ||
        path.has_idx_const || path.idx_binding != 0 || term == 0 || m.node(term).tag != core::Tag.call { return false; }
    let call = m.call(term);
    if call.arguments.len != 1 || local(m, call.arguments[0]) != path.binding { return false; }
    let target = referenceTarget(units, m, call.target);
    if target.binding == 0 { return false; }
    let def .= units[target.unit - 1];
    let body .= def.body(target.binding);
    if !body || !body.is_function || body.runtime || def.bodyParameters(body).len != 1 { return false; }
    let stmt = singleStatement(def, body.root);
    if stmt == 0 { return false; }
    let value = squid_direct_function::scratchReturned(def, stmt);
    // A generic parameter can leave both projections unresolved. The
    // concrete, closed caller path identifies a real field, and only an
    // actual array allows resolving its outer operation as array length.
    let array_field = storage::arrayElement(m.types, withoutUsage(m, owner_ty)).present;
    let receiver = lengthTargetNode(units, def, value, array_field);
    if receiver == 0 { return false; }
    let projection = def.node(receiver);
    if projection.tag != core::Tag.project ||
        local(def, projection.a) != def.bodyParameters(body)[0].binding { return false; }
    if def.projectionVariants(projection.b).len == 0 && (!array_field ||
        def.types.node(withoutUsage(def, def.typeOf(projection.a))).tag != types::Tag.variable) { return false; }
    let name = def.fieldSpelling(projectionFieldSymbol(def, projection.b));
    let field = m.fieldSpelling(path.field1);
    return name.present && field.present && name.value == field.value;
}

fn provenPathHere(units: const Module[:], m: const Module&, definitions: const u32[:], target_path: OwnerPath, owner_ty: u32, index_node: u32, facts: const Fact[:], unchanged: bool) -> bool {
    if target_path.binding == 0 || index_node == 0 { return false; }
    let owner_len = squid_direct_function::collectionProofLength(m, owner_ty);
    let idx_b = local(m, index_node);
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let current = facts[fi];
        if current.loop_end != 0 && current.index != 0 {
            let end = origin(m, definitions, current.loop_end);
            if unchanged && !current.upper_only && idx_b == current.index && measuresField(units, m, target_path, end, owner_ty) { return true; }
            let ltarget = lengthTargetNode(units, m, end);
            if ltarget != 0 {
                let lpath = extractOwnerPath(m, definitions, ltarget);
                let ltarget_len = if owner_len != 0 { squid_direct_function::collectionProofLength(m, m.typeOf(ltarget)) } else { 0 };
                let same_len = owner_len != 0 && ltarget_len != 0 && squid_direct_function::sameSizedLength(m, owner_len, ltarget_len);
                if sameOwnerPath(m, definitions, target_path, lpath) || same_len {
                    if !current.upper_only && idx_b != 0 && idx_b == current.index { return true; }
                    if isStrictlyLessThanNode(units, m, definitions, index_node, current.loop_end, facts) { return true; }
                }
            }
        }
        if current.minimum_field != 0 && sameOwnerPath(m, definitions, target_path, extractOwnerPath(m, definitions, current.minimum_field)) {
            let k, known = sameConstU32(m, definitions, index_node);
            if known && k < current.minimum { return true; }
        }
        if current.comparison != core::Op.none {
            // A successful length != 0 guard is a strict lower bound.
            // Keep the original fact for sentinel and range proofs.
            var op = current.comparison;
            if op == core::Op.not_equal {
                let left, lhs_known = sameConstU32(m, definitions, current.left);
                let right, rhs_known = sameConstU32(m, definitions, current.right);
                if lhs_known && left == 0 { op = core::Op.less; }
                else if rhs_known && right == 0 { op = core::Op.greater; }
            }
            var lo_node: u32 = 0;
            var len_node: u32 = 0;
            var strict = false;
            if op == core::Op.less || op == core::Op.less_equal || op == core::Op.equal {
                let lt = lengthTargetNode(units, m, origin(m, definitions, current.right));
                if lt != 0 {
                    lo_node = current.left;
                    len_node = lt;
                    strict = op == core::Op.less;
                }
            }
            if len_node == 0 && (op == core::Op.greater || op == core::Op.greater_equal || op == core::Op.equal) {
                let lt = lengthTargetNode(units, m, origin(m, definitions, current.left));
                if lt != 0 {
                    lo_node = current.right;
                    len_node = lt;
                    strict = op == core::Op.greater;
                }
            }
            if len_node != 0 {
                let lpath = extractOwnerPath(m, definitions, len_node);
                let lnode_len = if owner_len != 0 { squid_direct_function::collectionProofLength(m, m.typeOf(len_node)) } else { 0 };
                let same_len = owner_len != 0 && lnode_len != 0 && squid_direct_function::sameSizedLength(m, owner_len, lnode_len);
                if sameOwnerPath(m, definitions, target_path, lpath) || same_len {
                    if strict {
                        if sameTerm(units, m, definitions, index_node, lo_node) ||
                            hasLeFact(units, m, definitions, index_node, lo_node, facts) { return true; }
                        var b1: i64 = 64;
                        let ri = numberRange(units, m, definitions, index_node, facts, [], b1);
                        let rl = numberRange(units, m, definitions, lo_node, facts, [], b1);
                        if ri.hi <= rl.lo { return true; }
                    } else {
                        if isStrictlyLessThanNode(units, m, definitions, index_node, lo_node, facts) { return true; }
                        var b2: i64 = 64;
                        let ri = numberRange(units, m, definitions, index_node, facts, [], b2);
                        let rl = numberRange(units, m, definitions, lo_node, facts, [], b2);
                        if ri.hi < rl.lo { return true; }
                    }
                }
            }
        }
    }
    return false;
}

fn local(m: const Module&, id: u32) -> u32 {
    return m.localBinding(id);
}

fn methodTarget(units: const Module[:], m: const Module&, nominal: u32, member: u32, operator: Operator, nominal_unit: u32 = 0) -> BindingRef {
    for method in m.associated {
        if method.identity.unit != nominal_unit || method.identity.decl != nominal { continue; }
        if member != 0 {
            if method.member != member { continue; }
        } else if method.operator != operator {
            continue;
        }
        var target = method.target;
        if target.unit == 0 { target.unit = m.unit; }
        if target.unit > units.len { continue; }
        let defining .= units[target.unit - 1];
        if defining.unit != m.unit && defining.binding(target.binding).private { continue; }
        return referenceTarget(units, m, target);
    }
    return BindingRef {binding: 0, ..};
}

fn lengthOwner(units: const Module[:], m: const Module&, id: u32) -> u32 {
    if id == 0 { return 0; }
    let t = lengthTargetNode(units, m, id);
    if t != 0 { return local(m, t); }
    return squid_direct_function::lengthReceiver(m, id);
}

fn guardFact(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32, yes: bool) -> Fact {
    let n = m.node(id);
    if n.tag != core::Tag.scalar && n.tag != core::Tag.associated { return Fact {0, 0, ..}; }
    let ty = m.typeOf(n.a);
    if !isUnsignedTypeIn(m.types, ty) || m.typeOf(n.b) != ty { return Fact {0, 0, ..}; }
    let comparison = scalarOperator(units, m, n);
    if core::inverseIntegerComparison(comparison) == core::Op.none { return Fact {0, 0, ..}; }
    let op = if yes { comparison } else { core::inverseIntegerComparison(comparison) };
    var result = Fact {comparison: op, left: n.a, right: n.b, owner: 0, index: 0, ..};
    if ty != types::u32_type { return result; }
    if op == core::Op.less || op == core::Op.less_equal {
        result.owner = lengthOwner(units, m, origin(m, definitions, n.b));
        result.index = local(m, n.a);
        result.upper_only = op == core::Op.less_equal;
    } else if op == core::Op.greater || op == core::Op.greater_equal {
        result.owner = lengthOwner(units, m, origin(m, definitions, n.a));
        result.index = local(m, n.b);
        result.upper_only = op == core::Op.greater_equal;
    }
    return result;
}

fn origin(m: const Module&, definitions: const u32[:], id: u32) -> u32 {
    var cur = id;
    let binding = local(m, cur);
    if binding != 0 && (binding as i64) < definitions.len && definitions[binding] != 0 {
        cur = definitions[binding];
    }
    for _ in 0..4 {
        if cur == 0 { break; }
        let n = m.node(cur);
        if n.tag == core::Tag.update && m.updateSelectors(cur).len == 0 && m.updatePath(cur).len == 0 {
            let v = m.updateInfo(cur).value;
            if v != 0 && v != cur {
                cur = v;
                let vb = local(m, cur);
                if vb != 0 && (vb as i64) < definitions.len && definitions[vb] != 0 {
                    cur = definitions[vb];
                }
                continue;
            }
        }
        break;
    }
    return cur;
}

fn literalLength(m: const Module&, owner: u32) -> u32, bool {
    let n = m.node(owner);
    if n.tag == core::Tag.array { return n.b, true; }
    var ty = n.ty;
    if m.types.node(ty).tag == types::Tag.usage { ty = m.types.node(ty).a; }
    ty = storage::unwrapShared(m.types, ty);
    let len = storage::lengthOf(m.types, ty);
    if len.present {
        let n = m.types.node(len.value);
        if n.tag == types::Tag.nominal && storage::isLengthLiteral(n.a, n.b) {
            return storage::lengthLiteralValue(n.b), true;
        }
    }
    return 0, false;
}

fn isLengthPreservingArrayOp(op: collections::Op) -> bool {
    match op {
        simd_store, simd_store_u8x16, simd_store_f64x2, simd_store_u16x8, simd_store_u64x2, store_u32_le, store_u64_le => { return true; },
        _ => { return false; },
    }
}

fn matchMethodSimdApply(m: const Module&, id: u32, is_store: bool&, recv_node: u32&, idx_node: u32&) -> u32 {
    is_store = false;
    recv_node = 0;
    idx_node = 0;
    if id == 0 || m.node(id).tag != core::Tag.apply { return 0; }
    var args: u32[4] = [0; 4];
    var alen: i64 = 0;
    var cur = id;
    while m.node(cur).tag == core::Tag.apply && alen < 4 {
        args[alen] = m.node(cur).b;
        alen += 1;
        cur = m.node(cur).a;
    }
    if m.node(cur).tag != core::Tag.project { return 0; }
    let proj = m.node(cur);
    if !storage::readableElement(m.types, m.typeOf(proj.a)).present { return 0; }
    let sp = m.fieldSpelling(m.projection(proj.b).field);
    if !sp.present { return 0; }
    if alen == 1 {
        if sp.value == "load_u8x16" { recv_node = proj.a; idx_node = args[0]; return 16; }
        if sp.value == "load_u32_le" { recv_node = proj.a; idx_node = args[0]; return 4; }
        if sp.value == "load_u64_le" { recv_node = proj.a; idx_node = args[0]; return 8; }
    } else if alen == 2 {
        if sp.value == "store_u8x16" { is_store = true; recv_node = proj.a; idx_node = args[1]; return 16; }
        if sp.value == "store_u32_le" { is_store = true; recv_node = proj.a; idx_node = args[1]; return 4; }
        if sp.value == "store_u64_le" { is_store = true; recv_node = proj.a; idx_node = args[1]; return 8; }
    }
    return 0;
}

fn lengthPreservingStoreCallArg(units: const Module[:], m: const Module&, call_id: u32) -> u32 {
    if call_id == 0 { return 0; }
    if m.node(call_id).tag == core::Tag.apply {
        var is_st = false;
        var recv: u32 = 0;
        var idx: u32 = 0;
        if matchMethodSimdApply(m, call_id, is_st, recv, idx) != 0 && is_st {
            return recv;
        }
        return 0;
    }
    if m.node(call_id).tag != core::Tag.call { return 0; }
    let ci = m.call(call_id);
    if ci.arguments.len < 3 { return 0; }
    let target = referenceTarget(units, m, ci.target);
    if target.binding == 0 || target.unit == 0 || (target.unit as i64) > units.len { return 0; }
    let defining .= units[target.unit - 1];
    let body .= defining.body(target.binding);
    if !body || !body.is_function { return 0; }
    let params = defining.bodyParameters(body);
    if params.len != ci.arguments.len { return 0; }
    let root = squid_direct_function::scratchReturned(defining, body.root);
    if root == 0 || defining.node(root).tag != core::Tag.array_op { return 0; }
    if !isLengthPreservingArrayOp(defining.arrayOperation(root)) { return 0; }
    let ch = defining.children(root);
    if ch.len < 3 { return 0; }
    let recv_param = local(defining, ch[0]);
    if recv_param == 0 { return 0; }
    for param, pi in params {
        if param.binding == recv_param {
            return ci.arguments[pi];
        }
    }
    return 0;
}

fn lengthPreservingStepRoot(m: const Module&, definitions: const u32[:], source: u32) -> u32, bool {
    if source == 0 { return 0, false; }
    let sn = m.node(source);
    if sn.tag == core::Tag.update {
        let path = m.updateSelectors(source);
        if path.len == 0 || path[0].kind != core::UpdateKind.index { return 0, false; }
        let rb = local(m, m.updateInfo(source).root);
        return if rb != 0 && (rb as i64) < definitions.len { definitions[rb] } else { 0 }, true;
    }
    if sn.tag == core::Tag.array_op && isLengthPreservingArrayOp(m.arrayOperation(source)) {
        let ch = m.children(source);
        if ch.len < 3 { return 0, false; }
        let rb = local(m, ch[0]);
        return if rb != 0 && (rb as i64) < definitions.len { definitions[rb] } else { 0 }, true;
    }
    if sn.tag == core::Tag.storage &&
        (sn.c == ops::opCode(ops::Op.swap) || sn.c == ops::opCode(ops::Op.reserve) ||
         sn.c == ops::opCode(ops::Op.copy) || sn.c == ops::opCode(ops::Op.reverse) ||
         sn.c == ops::opCode(ops::Op.from_frozen)) {
        let ch = m.children(source);
        if ch.len == 0 { return 0, false; }
        let rb = local(m, ch[0]);
        return if rb != 0 && (rb as i64) < definitions.len { definitions[rb] } else { 0 }, true;
    }
    if sn.tag == core::Tag.apply {
        var is_st = false;
        var recv: u32 = 0;
        var idx: u32 = 0;
        if matchMethodSimdApply(m, source, is_st, recv, idx) != 0 && is_st {
            let rb = local(m, recv);
            return if rb != 0 && (rb as i64) < definitions.len { definitions[rb] } else { 0 }, true;
        }
    }
    if sn.tag == core::Tag.reference {
        let rb = local(m, source);
        if rb == 0 || (rb as i64) >= definitions.len { return 0, false; }
        return definitions[rb], true;
    }
    return source, false;
}

// Each branch may reach the same earlier join. Cache only completed
// proofs for this one path, keyed by both bindings since loop backedges
// compare to the iteration binding rather than the incoming one.
struct ProvenLength {
    current: u32,
    old: u32,
}
struct LengthProof {
    remaining: i64,
    path: OwnerPath = OwnerPath {},
    check_shrinks: bool = false,
    allow_grow: bool = false,
    // Source membership cannot be inferred from equal typed lengths.
    track_source: bool = false,
    proven: ProvenLength[64] = [ProvenLength {..}; 64],
}

// An indexed update creates a new binding but preserves the length. Other
// rebinding forms, including merges, require evidence of their own.
recursive fn keepsLength(m: const Module&, definitions: const u32[:], current: u32, old: u32) -> bool {
    var proof = LengthProof { remaining: 256, .. };
    return keepsLengthWithin(m, definitions, current, old, proof);
}

// Proves `current.length >= old.length` by following length-preserving and
// strictly non-shrinking (push/extend/insert) transformations, including calls
// whose callee body only grows or preserves that parameter.
fn growsOrKeepsLength(units: const Module[:], m: const Module&, definitions: const u32[:], current: u32, old: u32) -> bool {
    var proof = LengthProof { remaining: 4096, check_shrinks: true, allow_grow: true, .. };
    return keepsLengthWithin(m, definitions, current, old, proof, units);
}

recursive fn hasEarlyReturnStmt(m: const Module&, id: u32, budget: i64&, depth: u32 = 0) -> bool {
    if id == 0 { return false; }
    if budget <= 0 || depth > 16 { return true; }
    budget--;
    let n = m.node(id);
    match n.tag {
        constant, reference, panic, closure, constructor_function, primitive_function, operation_value => { return false; },
        return_ => { return m.node(n.a).tag != core::Tag.panic; },
        suite, use_batch, block_, product, record, array, array_op, storage => {
            for ch in m.children(id) { if hasEarlyReturnStmt(m, ch, budget, depth + 1) { return true; } }
            return false;
        },
        bind, construct => { return hasEarlyReturnStmt(m, n.b, budget, depth + 1); },
        pattern_bind => { return hasEarlyReturnStmt(m, n.b, budget, depth + 1) || hasEarlyReturnStmt(m, n.c, budget, depth + 1); },
        project, result_associated => { return hasEarlyReturnStmt(m, n.a, budget, depth + 1); },
        scalar, logical, apply, associated => { return hasEarlyReturnStmt(m, n.a, budget, depth + 1) || hasEarlyReturnStmt(m, n.b, budget, depth + 1); },
        if_stmt, if_value => { return hasEarlyReturnStmt(m, n.a, budget, depth + 1) || hasEarlyReturnStmt(m, n.b, budget, depth + 1) || hasEarlyReturnStmt(m, n.c, budget, depth + 1); },
        call => {
            for arg in m.call(id).arguments { if hasEarlyReturnStmt(m, arg, budget, depth + 1) { return true; } }
            return false;
        },
        loop_ => {
            let info = m.loopInfo(id);
            return hasEarlyReturnStmt(m, info.first, budget, depth + 1) || hasEarlyReturnStmt(m, info.end, budget, depth + 1) || hasEarlyReturnStmt(m, info.body, budget, depth + 1);
        },
        break_ => {
            for bv in m.breakValues(id) { if hasEarlyReturnStmt(m, bv, budget, depth + 1) { return true; } }
            return false;
        },
        update => {
            let uinfo = m.updateInfo(id);
            if hasEarlyReturnStmt(m, uinfo.root, budget, depth + 1) { return true; }
            for sel in m.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index && hasEarlyReturnStmt(m, sel.index, budget, depth + 1) { return true; }
            }
            return hasEarlyReturnStmt(m, uinfo.value, budget, depth + 1);
        },
        match_ => {
            for inp in m.matchInputs(id) { if hasEarlyReturnStmt(m, inp, budget, depth + 1) { return true; } }
            for arm in m.matchArms(id) {
                if hasEarlyReturnStmt(m, arm.guard_, budget, depth + 1) || hasEarlyReturnStmt(m, arm.body, budget, depth + 1) { return true; }
            }
            return false;
        },
        _ => { return true; },
    }
}

fn calleeGrowsOrKeepsParam(units: const Module[:], m: const Module&, body: const core::Body&, param_binding: u32) -> bool {
    if param_binding == 0 || body.root == 0 { return false; }
    var cur = body.root;
    var rbud: i64 = 256;
    for _ in 0..8 {
        let cn = m.node(cur);
        if cn.tag == core::Tag.suite || cn.tag == core::Tag.block_ {
            let ch = m.children(cur);
            if ch.len == 0 { return false; }
            for st in ch[..ch.len - 1] {
                if hasEarlyReturnStmt(m, st, rbud) { return false; }
            }
            cur = ch[ch.len - 1];
            continue;
        }
        if cn.tag == core::Tag.return_ && cn.c == 0 {
            cur = cn.a;
            continue;
        }
        break;
    }
    if cur == 0 { return false; }
    var ret_b = local(m, cur);
    if ret_b == 0 {
        let rn = m.node(cur);
        if rn.tag == core::Tag.storage &&
            (rn.c == ops::opCode(ops::Op.push) || rn.c == ops::opCode(ops::Op.push_sized) ||
             rn.c == ops::opCode(ops::Op.push_front) || rn.c == ops::opCode(ops::Op.extend) ||
             rn.c == ops::opCode(ops::Op.insert) || rn.c == ops::opCode(ops::Op.reserve) ||
             rn.c == ops::opCode(ops::Op.swap) || rn.c == ops::opCode(ops::Op.reverse)) {
            let ch = m.children(cur);
            if ch.len != 0 { ret_b = local(m, ch[0]); }
        } else if rn.tag == core::Tag.update {
            let sels = m.updateSelectors(cur);
            if sels.len != 0 && sels[0].kind == core::UpdateKind.index {
                ret_b = local(m, m.updateInfo(cur).root);
            }
        }
    }
    if ret_b == 0 { return false; }
    var proof = LengthProof { remaining: 512, check_shrinks: true, allow_grow: true, .. };
    return keepsLengthWithin(m, [], ret_b, param_binding, proof);
}

recursive fn keepsLengthWithin(m: const Module&, definitions: const u32[:], current: u32, old: u32, proof: LengthProof&, units: const Module[:] = []) -> bool {
    if current == 0 || old == 0 { return false; }
    if proof.check_shrinks && shortenedInPlace(m, definitions, current) { return false; }
    if current == old { return true; }
    let slot = (current as i64) % proof.proven.len;
    let known = proof.proven[slot];
    if known.current == current {
        if known.old == old { return true; }
        // A loop may already have proved the same suffix back to its
        // iteration binding and that binding back to the original owner.
        let prior = proof.proven[(known.old as i64) % proof.proven.len];
        if prior.current == known.old && prior.old == old { return true; }
    }
    if proof.remaining <= 0 { return false; }
    proof.remaining--;
    if !proveLength(m, definitions, current, old, proof, units) { return false; }
    proof.proven[slot] = ProvenLength { current, old };
    return true;
}

// The type that stands for the length of a binding, or 0.
fn lengthType(m: const Module&, definitions: const u32[:], binding: u32) -> u32 {
    let bindings = m.bindings.len;
    if definitions.len == tables * bindings { return definitions[3 * bindings + binding]; }
    return squid_direct_function::collectionProofLength(m, m.binding(binding).ty);
}

recursive fn proveLength(m: const Module&, definitions: const u32[:], current: u32, old: u32, proof: LengthProof&, units: const Module[:] = []) -> bool {
    let projected = proof.path.binding != 0;
    if !projected && !proof.track_source {
        let cur_len = lengthType(m, definitions, current);
        let old_len = if cur_len == 0 { 0 } else { lengthType(m, definitions, old) };
        if cur_len != 0 && old_len != 0 && squid_direct_function::sameSizedLength(m, cur_len, old_len) { return true; }
    }
    let value = if (current as i64) < definitions.len { definitions[current] } else if definitions.len == 0 { m.binding(current).initializer } else { 0 };
    if value != 0 {
        let vn = m.node(value);
        if !projected && units.len != 0 && definitions.len != 0 {
            var call = value;
            var receiver: u32 = 0;
            var self_b: u32 = 0;
            if vn.tag == core::Tag.update && m.updateSelectors(value).len == 0 && m.updatePath(value).len == 0 {
                let info = m.updateInfo(value);
                call = info.value;
                receiver = local(m, info.root);
                self_b = info.self_binding;
            }
            if call != 0 && (m.node(call).tag == core::Tag.call || m.node(call).tag == core::Tag.apply) {
                let source, _, extra = callLengthExpr(units, m, call);
                // Projected methods have no direct target in unwrapCallTarget.
                // A verified positive delta also suffices for a lower bound,
                // but must never establish length equality.
                if source != 0 && (extra == 0 || (proof.allow_grow && !proof.track_source)) {
                    var prior = local(m, source);
                    if self_b != 0 && prior == self_b { prior = receiver; }
                    if keepsLengthWithin(m, definitions, prior, old, proof, units) { return true; }
                }
            }
        }
        if !projected && vn.tag == core::Tag.reference {
            return keepsLengthWithin(m, definitions, local(m, value), old, proof, units);
        }
        if vn.tag == core::Tag.update {
            let path = m.updateSelectors(value);
            if (!projected && path.len != 0 && path[0].kind == core::UpdateKind.index) ||
                (projected && updatePreservesPath(m, value, proof.path, true)) {
                return keepsLengthWithin(m, definitions, local(m, m.updateInfo(value).root), old, proof, units);
            }
            if !projected && path.len == 0 {
                let uinfo = m.updateInfo(value);
                let uv = uinfo.value;
                if uv != 0 {
                    let uvn = m.node(uv);
                    let root_b = local(m, uinfo.root);
                    if uvn.tag == core::Tag.reference {
                        let rb = local(m, uv);
                        let mapped = if rb != 0 && rb == uinfo.self_binding { root_b } else { rb };
                        if mapped != 0 {
                            return keepsLengthWithin(m, definitions, mapped, old, proof, units);
                        }
                    } else if uvn.tag == core::Tag.storage &&
                        (uvn.c == ops::opCode(ops::Op.swap) || uvn.c == ops::opCode(ops::Op.reserve) ||
                         uvn.c == ops::opCode(ops::Op.copy) || uvn.c == ops::opCode(ops::Op.reverse) ||
                         uvn.c == ops::opCode(ops::Op.from_frozen) ||
                         (proof.allow_grow && (uvn.c == ops::opCode(ops::Op.push) ||
                          uvn.c == ops::opCode(ops::Op.push_sized) || uvn.c == ops::opCode(ops::Op.push_front) ||
                          uvn.c == ops::opCode(ops::Op.extend) || uvn.c == ops::opCode(ops::Op.insert)))) {
                        let uch = m.children(uv);
                        if uch.len != 0 {
                            let rb = local(m, uch[0]);
                            let mapped = if rb != 0 && rb == uinfo.self_binding { root_b } else { rb };
                            if mapped != 0 {
                                return keepsLengthWithin(m, definitions, mapped, old, proof, units);
                            }
                        }
                    } else if proof.allow_grow && units.len != 0 && (uvn.tag == core::Tag.call || uvn.tag == core::Tag.apply) {
                        var uargs: u32[8] = [0; 8];
                        var uargc: i64 = 0;
                        let target, _ = unwrapCallTarget(units, m, uv, uargs[..], uargc);
                        if target.binding != 0 && target.unit != 0 && (target.unit as i64) <= units.len {
                            let def_m .= units[target.unit - 1];
                            let tbody .= def_m.body(target.binding);
                            if tbody && tbody.is_function {
                                let tparams = def_m.bodyParameters(tbody);
                                if tparams.len == uargc {
                                    for tp, ti in tparams {
                                        let rb = local(m, uargs[ti]);
                                        let arg_b = if rb != 0 && rb == uinfo.self_binding { root_b } else { rb };
                                        if arg_b == 0 { continue; }
                                        if !storage::arrayElement(m.types, m.binding(arg_b).ty).present { continue; }
                                        if calleeGrowsOrKeepsParam(units, def_m, tbody, tp.binding) &&
                                            keepsLengthWithin(m, definitions, arg_b, old, proof, units) {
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
        if !projected && vn.tag == core::Tag.array_op && isLengthPreservingArrayOp(m.arrayOperation(value)) {
            if proof.track_source && m.arrayOperation(value) != collections::Op.set { return false; }
            let ch = m.children(value);
            if ch.len >= 3 {
                return keepsLengthWithin(m, definitions, local(m, ch[0]), old, proof, units);
            }
        }
        if !projected && vn.tag == core::Tag.storage &&
            (vn.c == ops::opCode(ops::Op.swap) || vn.c == ops::opCode(ops::Op.reserve) ||
             vn.c == ops::opCode(ops::Op.copy) || vn.c == ops::opCode(ops::Op.reverse) ||
             vn.c == ops::opCode(ops::Op.from_frozen) ||
             (proof.allow_grow && (vn.c == ops::opCode(ops::Op.push) ||
              vn.c == ops::opCode(ops::Op.push_sized) || vn.c == ops::opCode(ops::Op.push_front) ||
              vn.c == ops::opCode(ops::Op.extend) || vn.c == ops::opCode(ops::Op.insert)))) {
            let ch = m.children(value);
            if ch.len != 0 {
                return keepsLengthWithin(m, definitions, local(m, ch[0]), old, proof, units);
            }
        }
        if !projected && !proof.track_source && vn.tag == core::Tag.apply {
            var is_st = false;
            var recv: u32 = 0;
            var idx: u32 = 0;
            if matchMethodSimdApply(m, value, is_st, recv, idx) != 0 && is_st {
                return keepsLengthWithin(m, definitions, local(m, recv), old, proof, units);
            }
        }
        if !projected && proof.allow_grow && units.len != 0 && (vn.tag == core::Tag.call || vn.tag == core::Tag.apply) {
            var cargs: u32[8] = [0; 8];
            var cargc: i64 = 0;
            let target, _ = unwrapCallTarget(units, m, value, cargs[..], cargc);
            if target.binding != 0 && target.unit != 0 && (target.unit as i64) <= units.len {
                let def_m .= units[target.unit - 1];
                let tbody .= def_m.body(target.binding);
                if tbody && tbody.is_function {
                    let tparams = def_m.bodyParameters(tbody);
                    if tparams.len == cargc {
                        for tp, ti in tparams {
                            let arg_b = local(m, cargs[ti]);
                            if arg_b == 0 { continue; }
                            if !storage::arrayElement(m.types, m.binding(arg_b).ty).present { continue; }
                            if calleeGrowsOrKeepsParam(units, def_m, tbody, tp.binding) &&
                                keepsLengthWithin(m, definitions, arg_b, old, proof, units) {
                                return true;
                            }
                        }
                    }
                }
            }
        }
        if vn.tag == core::Tag.project {
            let sp = m.fieldSpelling(m.projection(vn.b).field);
            if sp.present && ((sp.value == "copy" && storage::arrayElement(m.types, m.typeOf(vn.a)).present) || viewMaterialization(m, vn.a, sp.value)) {
                return keepsLengthWithin(m, definitions, local(m, vn.a), old, proof, units);
            }
        }
    }
    // Tables from `bindingDefinitions` name the merge and the first node
    // that introduce this binding, so there is no need to search for them.
    let bindings = m.bindings.len;
    let indexed = definitions.len == tables * bindings;
    let merge_from: i64 = if !indexed { 0 } else if definitions[bindings + current] == 0 { m.merges.len }
        else { definitions[bindings + current] as i64 - 1 };
    for merge in m.merges[merge_from..] {
        if merge.result == current {
            return keepsLengthWithin(m, definitions, merge.then_binding, old, proof, units) &&
                keepsLengthWithin(m, definitions, merge.else_binding, old, proof, units);
        }
    }
    let node_from = firstIntroduction(m, definitions, current);
    for node, offset in m.nodes[node_from..] {
        let id = node_from + offset;
        // Track slot 0 of `let (arr, old) = @storage.replace_at src i v` as length-preserving.
        if !projected && !proof.track_source && node.tag == core::Tag.pattern_bind && node.b != 0 {
            let rhs = m.node(node.b);
            if units.len != 0 && indexed && (rhs.tag == core::Tag.call || rhs.tag == core::Tag.apply) &&
                m.pattern(node.a).tag == core::PatternTag.product {
                for part, slot in m.patternChildren(node.a) {
                    let pat = m.pattern(part);
                    if pat.tag != core::PatternTag.bind || pat.a != current { continue; }
                    let summary, arg = selectedCallLength(units, m, node.b, LengthSelection {slot: slot, ..});
                    return summary.kind == 1 && summary.add_const == 0 &&
                        keepsLengthWithin(m, definitions, local(m, arg), old, proof, units);
                }
            }
            if rhs.tag == core::Tag.storage && rhs.c == ops::opCode(ops::Op.replace_at) {
                let pat = m.pattern(node.a);
                if pat.tag == core::PatternTag.product {
                    let pch = m.patternChildren(node.a);
                    if pch.len >= 1 && m.pattern(pch[0]).tag == core::PatternTag.bind && m.pattern(pch[0]).a == current {
                        let rch = m.children(node.b);
                        if rch.len >= 1 {
                            return keepsLengthWithin(m, definitions, local(m, rch[0]), old, proof, units);
                        }
                    }
                }
            }
        }
        // A #for introduces its own iteration and exit bindings. As with
        // runtime loops, follow them only when every backedge keeps length.
        if node.tag != core::Tag.loop_ && node.tag != core::Tag.comptime_for { continue; }
        let carries = lengthCarries(m, id as u32);
        for carry, ordinal in carries {
            if current != carry.iteration && current != carry.outgoing { continue; }
            if !keepsLengthWithin(m, definitions, carry.incoming, old, proof, units) { return false; }
            var back = LengthProof { remaining: proof.remaining, path: proof.path, track_source: proof.track_source, check_shrinks: true, allow_grow: proof.allow_grow, .. };
            let kept = loopKeepsLengthWithin(m, definitions, id as u32, carry, ordinal, current == carry.outgoing, back, units);
            proof.remaining = back.remaining;
            if kept { return true; }
            // Multi-carry swap/ping-pong loop (e.g. `ids := next; next := tmp` where
            // every carry in the cycle enters with the same exact length).
            if !projected && !proof.allow_grow && carries.len > 1 && carries.len <= 16 {
                let inc_len = if units.len != 0 { simpleInitLenExpr(units, m, m.binding(carry.incoming).initializer) } else { 0 as u32 };
                var group: bool[16] = [false; 16];
                var group_n: i64 = 0;
                for c2, ci2 in carries {
                    if ci2 == ordinal {
                        group[ci2] = true; group_n++;
                    } else if keepsLengthWithin(m, definitions, c2.incoming, old, proof, units) {
                        group[ci2] = true; group_n++;
                    } else if inc_len != 0 {
                        let l2 = simpleInitLenExpr(units, m, m.binding(c2.incoming).initializer);
                        if l2 != 0 && (local(m, inc_len) != 0 && local(m, inc_len) == local(m, l2)) {
                            group[ci2] = true; group_n++;
                        }
                    }
                }
                if group_n > 1 {
                    var swap_ok = true;
                    for c2, ci2 in carries {
                        if !group[ci2] { continue; }
                        var b_ok = false;
                        for c3, ci3 in carries {
                            if !group[ci3] { continue; }
                            var sb = LengthProof { remaining: proof.remaining, path: proof.path, track_source: proof.track_source, check_shrinks: true, allow_grow: false, .. };
                            if keepsLengthWithin(m, definitions, c2.backedge, c3.iteration, sb, units) {
                                proof.remaining = sb.remaining;
                                b_ok = true; break;
                            }
                            proof.remaining = sb.remaining;
                        }
                        if !b_ok { swap_ok = false; break; }
                        for bnd, bidx in jumpCandidates(m, definitions, carry.iteration, current == carry.outgoing) {
                            if bnd.tag != core::Tag.break_ || bnd.a != (id as u32) || (current != carry.outgoing && bnd.op != core::Op.continue_) { continue; }
                            let bvals = m.breakValues(bidx as u32);
                            if ci2 >= bvals.len { swap_ok = false; break; }
                            let bb = local(m, bvals[ci2]);
                            var br_ok = false;
                            for c3, ci3 in carries {
                                if !group[ci3] { continue; }
                                var sb2 = LengthProof { remaining: proof.remaining, path: proof.path, track_source: proof.track_source, check_shrinks: true, allow_grow: false, .. };
                                if keepsLengthWithin(m, definitions, bb, c3.iteration, sb2, units) {
                                    proof.remaining = sb2.remaining;
                                    br_ok = true; break;
                                }
                                proof.remaining = sb2.remaining;
                            }
                            if !br_ok { swap_ok = false; break; }
                        }
                        if !swap_ok { break; }
                    }
                    if swap_ok { return true; }
                }
            }
            return false;
        }
    }
    return false;
}

// The first introduction may be a pattern or a different carry. Start
// there and retain node order, falling back to a full scan without tables.
fn firstIntroduction(m: const Module&, definitions: const u32[:], binding: u32) -> i64 {
    let bindings = m.bindings.len;
    if definitions.len != tables * bindings || binding >= bindings { return 0; }
    let first = definitions[2 * bindings + binding];
    return if first == 0 { m.nodes.len } else { first };
}

// A storage operation can shorten a binding after its last indexed
// write without creating another binding. A backedge must not propagate
// the pre-write length through any such version.
fn shortenedInPlace(m: const Module&, definitions: const u32[:], binding: u32) -> bool {
    let bindings = m.bindings.len;
    if definitions.len == tables * bindings { return (definitions[4 * bindings + binding] & length_shrunk) != 0; }
    // Ad hoc callee comparisons without binding definitions still need the same check.
    for node, id in m.nodes {
        if shrinksInPlace(node) && local(m, m.children(id as u32)[0]) == binding { return true; }
    }
    return false;
}

fn simpleInitLenExpr(units: const Module[:], m: const Module&, init: u32) -> u32 {
    if init == 0 { return 0; }
    let sz, _ = arrayConstructor(units, m, init, collections::Op.fill);
    if sz != 0 { return sz; }
    let cnt, _ = generator(units, m, init);
    if cnt != 0 { return cnt; }
    if m.node(init).tag == core::Tag.call {
        let summary, arg = selectedCallLength(units, m, init, LengthSelection {});
        if summary.kind == 2 { return arg; }
    }
    return 0;
}

// Only skip an empty search. For loops with a relevant jump, preserve
// the original traversal order and the proof budget shared by all exits.
fn jumpCandidates(m: const Module&, definitions: const u32[:], iteration: u32, include_breaks: bool) -> const core::Node[:] {
    let bindings = m.bindings.len;
    if definitions.len != tables * bindings || iteration == 0 { return m.nodes[..]; }
    let mask = if include_breaks { length_continue | length_break } else { length_continue };
    if (definitions[4 * bindings + iteration] & mask) == 0 { return m.nodes[..0]; }
    return m.nodes[..];
}

fn loopKeepsLength(m: const Module&, definitions: const u32[:], id: u32, carry: core::LoopCarry, ordinal: i64, include_breaks: bool, check_shrinks: bool = true, units: const Module[:] = []) -> bool {
    var proof = LengthProof { remaining: 256, check_shrinks: check_shrinks, .. };
    return loopKeepsLengthWithin(m, definitions, id, carry, ordinal, include_breaks, proof, units);
}

recursive fn loopKeepsLengthWithin(m: const Module&, definitions: const u32[:], id: u32, carry: core::LoopCarry, ordinal: i64, include_breaks: bool, proof: LengthProof&, units: const Module[:] = []) -> bool {
    if !keepsLengthWithin(m, definitions, carry.backedge, carry.iteration, proof, units) { return false; }
    for node, index in jumpCandidates(m, definitions, carry.iteration, include_breaks) {
        if node.tag != core::Tag.break_ || node.a != id || (!include_breaks && node.op != core::Op.continue_) { continue; }
        let values = m.breakValues(index as u32);
        if ordinal >= values.len || !keepsLengthWithin(m, definitions, local(m, values[ordinal]), carry.iteration, proof, units) {
            return false;
        }
    }
    return true;
}

fn loopOwner(m: const Module&, definitions: const u32[:], id: u32, owner: u32) -> u32 {
    for carry, ordinal in m.loopCarries(id) {
        if carry.incoming == owner && loopKeepsLength(m, definitions, id, carry, ordinal, false) {
            return carry.iteration;
        }
    }
    return owner;
}

fn proven(m: const Module&, definitions: const u32[:], owner: u32, index: u32, facts: const Fact[:]) -> bool {
    if owner == 0 || index == 0 { return false; }
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let current = facts[fi];
        if current.search_index == index && keepsLength(m, definitions, owner, current.search_owner) {
            for test in facts[fi+1..] {
                if test.comparison != core::Op.not_equal { continue; }
                let other = if local(m, test.left) == index { test.right }
                    else if local(m, test.right) == index { test.left } else { 0 };
                let k, known = sameConstU32(m, definitions, other);
                if known && k == current.sentinel { return true; }
            }
        }
        if current.index == index && !current.upper_only {
            if keepsLength(m, definitions, owner, current.owner) { return true; }
            if current.range_end != 0 {
                var bi: i64 = fi;
                while bi > 0 {
                    bi--;
                    let bound = facts[bi];
                    if bound.index == current.range_end && keepsLength(m, definitions, owner, bound.owner) { return true; }
                }
            }
        }
        if current.index == index && current.upper_only && keepsLength(m, definitions, owner, current.owner) &&
            current.loop_end != 0 {
            let end_b = local(m, current.loop_end);
            if end_b != 0 {
                for test in facts {
                    if test.comparison != core::Op.not_equal { continue; }
                    let lb = local(m, test.left);
                    let rb = local(m, test.right);
                    if (lb == index && rb == end_b) || (rb == index && lb == end_b) { return true; }
                }
            }
        }
    }
    return false;
}

fn maskWithinLength(units: const Module[:], m: const Module&, definitions: const u32[:], owner: u32, mask: u32, facts: const Fact[:]) -> bool {
    let subtract = m.node(origin(m, definitions, mask));
    if subtract.tag != core::Tag.scalar && subtract.tag != core::Tag.associated { return false; }
    if subtract.ty != types::u32_type || scalarOperator(units, m, subtract) != core::Op.sub { return false; }
    let bound = local(m, subtract.a);
    let extent = lengthOwner(units, m, origin(m, definitions, subtract.a));
    var known = keepsLength(m, definitions, owner, extent);
    if !known && owner < definitions.len && definitions[owner] != 0 {
        let owner_def = definitions[owner];
        if m.node(owner_def).tag == core::Tag.array_op {
            let aop = m.arrayOperation(owner_def);
            if aop == collections::Op.fill || aop == collections::Op.generate {
                let ch = m.children(owner_def);
                if ch.len != 0 && sameTerm(units, m, definitions, ch[0], subtract.a) {
                    known = true;
                }
            }
        }
    }
    var fi: i64 = facts.len;
    while !known && fi > 0 {
        fi--;
        let current = facts[fi];
        if current.exact_len_owner != 0 && current.exact_len_start == 0 &&
            keepsLength(m, definitions, owner, current.exact_len_owner) &&
            sameTerm(units, m, definitions, subtract.a, current.exact_len_node) { known = true; break; }
        known = bound != 0 && current.index == bound && keepsLength(m, definitions, owner, current.owner);
    }
    if !known { return false; }
    var budget: i64 = 128;
    let offset = numberRange(units, m, definitions, subtract.b, facts, [], budget);
    let upper = numberRange(units, m, definitions, subtract.a, facts, [], budget);
    // A positive decrement makes the mask strictly smaller than the length.
    return offset.lo != 0 && upper.lo >= offset.hi;
}

// A minimum needs just one strict upper bound. Only use length - c
// when c is positive and the current length rules out underflow.
recursive fn boundedClampArm(units: const Module[:], m: const Module&, definitions: const u32[:],
    owner: u32, arm: u32, facts: const Fact[:], budget: i64&) -> bool {
    if budget <= 0 { return false; }
    budget--;
    if proven(m, definitions, owner, local(m, arm), facts) { return true; }
    let base, _, safe = matchSubConst(units, m, definitions, arm, facts);
    if safe { return lengthOwner(units, m, origin(m, definitions, base)) == owner; }
    let a, b, capped = matchMinExpr(units, m, definitions, arm);
    return capped && (boundedClampArm(units, m, definitions, owner, a, facts, budget) ||
        boundedClampArm(units, m, definitions, owner, b, facts, budget));
}

// With i < length, i + 1 cannot wrap and can only miss by equalling
// length. Either spelling of the last-element test excludes that case.
fn excludesLast(units: const Module[:], m: const Module&, definitions: const u32[:],
    owner: u32, i: u32, next: u32, lhs: u32, rhs: u32) -> bool {
    let end = origin(m, definitions, rhs);
    if lengthOwner(units, m, end) == owner {
        return sameTerm(units, m, definitions, lhs, next);
    }
    let last = m.node(end);
    if last.ty != types::u32_type || scalarOperator(units, m, last) != core::Op.sub ||
        lengthOwner(units, m, origin(m, definitions, last.a)) != owner { return false; }
    let c, known = sameConstU32(m, definitions, last.b);
    return known && c == 1 && sameTerm(units, m, definitions, lhs, i);
}

fn sameOwnerLenTarget(units: const Module[:], m: const Module&, definitions: const u32[:], owner: u32, binding: u32, opath: OwnerPath, len_node: u32) -> bool {
    let src = origin(m, definitions, len_node);
    if binding != 0 && keepsLength(m, definitions, binding, lengthOwner(units, m, src)) { return true; }
    let lt = lengthTargetNode(units, m, src);
    if lt == 0 { return false; }
    if sameTerm(units, m, definitions, owner, lt) { return true; }
    if opath.binding != 0 {
        let lp = extractOwnerPath(m, definitions, lt);
        if lp.binding != 0 && sameOwnerPath(m, definitions, opath, lp) { return true; }
    }
    return false;
}

fn provenArithmetic(units: const Module[:], m: const Module&, definitions: const u32[:], owner: u32, index: u32, facts: const Fact[:]) -> bool {
    let source = origin(m, definitions, index);
    let node = m.node(source);
    if node.ty != types::u32_type { return false; }
    let binding = local(m, owner);
    let opath = if binding == 0 { extractOwnerPath(m, definitions, owner) } else { OwnerPath {} };
    if binding == 0 && opath.binding == 0 { return false; }
    if binding != 0 {
        if node.tag == core::Tag.if_value && proven(m, definitions, binding, local(m, node.b), facts) &&
            proven(m, definitions, binding, local(m, node.c), facts) { return true; }
        if node.tag == core::Tag.call || node.tag == core::Tag.apply || node.tag == core::Tag.if_value {
            var budget: i64 = 12;
            return boundedClampArm(units, m, definitions, binding, source, facts, budget);
        }
    }
    let operator = scalarOperator(units, m, node);
    if binding != 0 && operator == core::Op.add {
        let end = childPositionLimit(units, m, definitions, source, facts);
        if end != 0 && hasLeOwnerLen(units, m, definitions, binding, end, facts) { return true; }
    }
    if binding != 0 && (operator == core::Op.div || operator == core::Op.shift_right) {
        let parent = heapParentInput(units, m, definitions, node, facts);
        if parent != 0 && positionWithinOwner(units, m, definitions, binding, parent, facts) { return true; }
    }
    if operator == core::Op.sub && binding != 0 {
        // All three associations of length - 1 - i are safe for i < length,
        // including when `length` is an exact-length variable (e.g. `Array.create n 0`).
        let left = m.node(origin(m, definitions, node.a));
        if left.ty == types::u32_type && scalarOperator(units, m, left) == core::Op.sub {
            var left_is_len = lengthOwner(units, m, origin(m, definitions, left.a)) == binding;
            if !left_is_len {
                for &fact in facts {
                    if fact.exact_len_owner != 0 && fact.exact_len_start == 0 && fact.exact_len_node != 0 &&
                        keepsLength(m, definitions, binding, fact.exact_len_owner) &&
                        sameTerm(units, m, definitions, fact.exact_len_node, left.a) {
                        left_is_len = true;
                        break;
                    }
                }
            }
            if left_is_len {
                let c, known = sameConstU32(m, definitions, left.b);
                if known && c == 1 && (proven(m, definitions, binding, local(m, node.b), facts) ||
                    isStrictlyLessThanNode(units, m, definitions, node.b, left.a, facts)) { return true; }
                let d, fixed = sameConstU32(m, definitions, node.b);
                if fixed && d == 1 && (proven(m, definitions, binding, local(m, left.b), facts) ||
                    isStrictlyLessThanNode(units, m, definitions, left.b, left.a, facts)) { return true; }
            }
        }
        var node_a_is_len = lengthOwner(units, m, origin(m, definitions, node.a)) == binding;
        if !node_a_is_len {
            for &fact in facts {
                if fact.exact_len_owner != 0 && fact.exact_len_start == 0 && fact.exact_len_node != 0 &&
                    keepsLength(m, definitions, binding, fact.exact_len_owner) &&
                    sameTerm(units, m, definitions, fact.exact_len_node, node.a) {
                    node_a_is_len = true;
                    break;
                }
            }
        }
        if node_a_is_len {
            let i, c, added = matchAddConst(units, m, definitions, node.b);
            if added && c == 1 && (proven(m, definitions, binding, local(m, i), facts) ||
                isStrictlyLessThanNode(units, m, definitions, i, node.a, facts)) { return true; }
        }
    }
    if operator == core::Op.div {
        var b_div: i64 = 128;
        let dr = numberRange(units, m, definitions, node.b, facts, [], b_div);
        if dr.lo >= 1 {
            let sum = m.node(origin(m, definitions, node.a));
            if dr.lo >= 2 && binding != 0 && sum.ty == types::u32_type && scalarOperator(units, m, sum) == core::Op.add &&
                ((hasLeOwnerLen(units, m, definitions, binding, sum.b, facts) &&
                  isStrictlyLessThanNode(units, m, definitions, sum.a, sum.b, facts)) ||
                 (hasLeOwnerLen(units, m, definitions, binding, sum.a, facts) &&
                  isStrictlyLessThanNode(units, m, definitions, sum.b, sum.a, facts))) { return true; }
            if binding != 0 && proven(m, definitions, binding, local(m, node.a), facts) { return true; }
            if opath.binding != 0 && provenPath(units, m, definitions, opath, m.typeOf(owner), node.a, facts) { return true; }
            if binding != 0 {
                let sa, sc, ok_s = matchSubConst(units, m, definitions, node.a, facts);
                if ok_s && sc >= 1 && hasLeOwnerLen(units, m, definitions, binding, sa, facts) { return true; }
                if dr.lo >= 2 && hasLeOwnerLen(units, m, definitions, binding, node.a, facts) &&
                    lengthRange(units, m, definitions, owner, facts, b_div).lo >= 1 { return true; }
            }
        }
        return false;
    }
    if operator == core::Op.shift_right {
        if binding != 0 && proven(m, definitions, binding, local(m, node.a), facts) { return true; }
        if opath.binding != 0 && provenPath(units, m, definitions, opath, m.typeOf(owner), node.a, facts) { return true; }
        if binding != 0 {
            let sa, sc, ok_s = matchSubConst(units, m, definitions, node.a, facts);
            if ok_s && sc >= 1 && hasLeOwnerLen(units, m, definitions, binding, sa, facts) { return true; }
            let sh, ksh = sameConstU32(m, definitions, node.b);
            var b_shr: i64 = 128;
            if ksh && sh >= 1 && sh < 32 && hasLeOwnerLen(units, m, definitions, binding, node.a, facts) &&
                lengthRange(units, m, definitions, owner, facts, b_shr).lo >= 1 { return true; }
        }
        return false;
    }
    if operator == core::Op.rem {
        let divisor = origin(m, definitions, node.b);
        if sameOwnerLenTarget(units, m, definitions, owner, binding, opath, divisor) { return true; }
        var b_rem: i64 = 128;
        let dr = numberRange(units, m, definitions, node.b, facts, [], b_rem);
        let lr = lengthRange(units, m, definitions, owner, facts, b_rem);
        if dr.lo >= 1 && dr.hi <= lr.lo { return true; }
        if dr.lo >= 1 && isLeOwnerLenTerm(units, m, definitions, owner, binding, node.b, facts) { return true; }
        return false;
    }
    if operator == core::Op.bit_and {
        if binding != 0 && (maskWithinLength(units, m, definitions, binding, node.a, facts) ||
            maskWithinLength(units, m, definitions, binding, node.b, facts)) { return true; }
        // For unsigned integers, `a & b <= a` and `a & b <= b`: either operand strictly `< owner.length` suffices.
        var b_and: i64 = 128;
        let lr = lengthRange(units, m, definitions, owner, facts, b_and);
        for opnd in [node.a, node.b] {
            if binding != 0 && proven(m, definitions, binding, local(m, opnd), facts) { return true; }
            if opath.binding != 0 && provenPath(units, m, definitions, opath, m.typeOf(owner), opnd, facts) { return true; }
            let r = numberRange(units, m, definitions, opnd, facts, [], b_and);
            if r.hi < lr.lo { return true; }
            let sub = m.node(origin(m, definitions, opnd));
            if (sub.tag == core::Tag.scalar || sub.tag == core::Tag.associated) &&
                sub.ty == types::u32_type && scalarOperator(units, m, sub) == core::Op.sub &&
                sameOwnerLenTarget(units, m, definitions, owner, binding, opath, sub.a) {
                let off = numberRange(units, m, definitions, sub.b, facts, [], b_and);
                if off.lo >= 1 && lr.lo >= off.hi { return true; }
            }
        }
        return false;
    }
    // `owner.length - k` where `1 <= k <= min_length(owner)` cannot underflow and stays `< owner.length`.
    if operator == core::Op.sub && sameOwnerLenTarget(units, m, definitions, owner, binding, opath, node.a) {
        var b2: i64 = 128;
        let right = numberRange(units, m, definitions, node.b, facts, [], b2);
        let len_r = lengthRange(units, m, definitions, owner, facts, b2);
        if right.lo >= 1 && right.hi <= len_r.lo { return true; }
    }
    if binding == 0 { return false; }
    // `a + c < owner.length` when `a < big - d` (`d >= c`), `a <= big - d` (`d > c`),
    // or `big - a >= c + 1` with `a <= big <= owner.length`.
    if operator == core::Op.add {
        let add_a, add_c, is_add = matchAddConst(units, m, definitions, source);
        if is_add {
            if add_c == 1 && proven(m, definitions, binding, local(m, add_a), facts) {
                for &test in facts {
                    if test.comparison != core::Op.not_equal { continue; }
                    if excludesLast(units, m, definitions, binding, add_a, source, test.left, test.right) ||
                        excludesLast(units, m, definitions, binding, add_a, source, test.right, test.left) { return true; }
                }
            }
            var bitand_upper: u32 = 0;
            let add_a_src = origin(m, definitions, add_a);
            if add_a_src != 0 {
                let aan = m.node(add_a_src);
                if aan.ty == types::u32_type && (aan.tag == core::Tag.scalar || aan.tag == core::Tag.associated) &&
                    scalarOperator(units, m, aan) == core::Op.bit_and {
                    for opnd in [aan.a, aan.b] {
                        let mbig, md, mok = matchSubConst(units, m, definitions, opnd, facts);
                        if mok && md >= 1 { bitand_upper = mbig; break; }
                    }
                }
            }
            if bitand_upper != 0 {
                var fj0: i64 = facts.len;
                while fj0 > 0 {
                    fj0--;
                    let f2 = facts[fj0];
                    var upper_rhs: u32 = 0;
                    if f2.comparison == core::Op.less_equal && sameTerm(units, m, definitions, f2.left, bitand_upper) {
                        upper_rhs = f2.right;
                    } else if f2.comparison == core::Op.greater_equal && sameTerm(units, m, definitions, f2.right, bitand_upper) {
                        upper_rhs = f2.left;
                    } else if f2.comparison == core::Op.less && sameTerm(units, m, definitions, f2.left, bitand_upper) {
                        upper_rhs = f2.right;
                    } else if f2.comparison == core::Op.greater && sameTerm(units, m, definitions, f2.right, bitand_upper) {
                        upper_rhs = f2.left;
                    } else if f2.comparison == core::Op.equal {
                        if sameTerm(units, m, definitions, f2.left, bitand_upper) { upper_rhs = f2.right; }
                        else if sameTerm(units, m, definitions, f2.right, bitand_upper) { upper_rhs = f2.left; }
                    }
                    if upper_rhs != 0 {
                        let ubig, ud, uok = matchSubConst(units, m, definitions, upper_rhs, facts);
                        if uok && ud >= add_c && hasLeOwnerLen(units, m, definitions, binding, ubig, facts) {
                            return true;
                        }
                    }
                }
            }
            var fi: i64 = facts.len;
            while fi > 0 {
                fi--;
                let current = facts[fi];
                var lt_mid: u32 = 0;
                var le_mid: u32 = 0;
                if current.comparison == core::Op.less && sameTerm(units, m, definitions, current.left, add_a) {
                    lt_mid = current.right;
                } else if current.comparison == core::Op.greater && sameTerm(units, m, definitions, current.right, add_a) {
                    lt_mid = current.left;
                } else if current.loop_end != 0 && current.index != 0 && !current.upper_only && local(m, add_a) == current.index {
                    lt_mid = current.loop_end;
                } else if current.comparison == core::Op.less_equal && sameTerm(units, m, definitions, current.left, add_a) {
                    le_mid = current.right;
                } else if current.comparison == core::Op.greater_equal && sameTerm(units, m, definitions, current.right, add_a) {
                    le_mid = current.left;
                } else if current.comparison == core::Op.equal {
                    if sameTerm(units, m, definitions, current.left, add_a) { le_mid = current.right; }
                    else if sameTerm(units, m, definitions, current.right, add_a) { le_mid = current.left; }
                } else if current.loop_end != 0 && current.index != 0 && current.upper_only && local(m, add_a) == current.index {
                    le_mid = current.loop_end;
                }
                if lt_mid != 0 {
                    let big, d, ok_sub = matchSubConstOrSat(units, m, definitions, lt_mid, facts);
                    if ok_sub && d >= add_c && hasLeOwnerLen(units, m, definitions, binding, big, facts) {
                        return true;
                    }
                }
                var strict_upper: u32 = lt_mid;
                if le_mid != 0 {
                    let big, d, ok_sub = matchSubConst(units, m, definitions, le_mid, facts);
                    if ok_sub && d > add_c && hasLeOwnerLen(units, m, definitions, binding, big, facts) {
                        return true;
                    }
                    if strict_upper == 0 && ok_sub && d >= 1 { strict_upper = big; }
                }
                // One-step transitivity: `a < mid` (or `a <= mid - 1`) and `mid <= big - d`
                // with `d >= add_c` and `big <= owner.length` implies `a + add_c < owner.length`.
                if strict_upper != 0 {
                    var fj: i64 = facts.len;
                    while fj > 0 {
                        fj--;
                        let f2 = facts[fj];
                        var upper_rhs: u32 = 0;
                        if f2.comparison == core::Op.less_equal && sameTerm(units, m, definitions, f2.left, strict_upper) {
                            upper_rhs = f2.right;
                        } else if f2.comparison == core::Op.greater_equal && sameTerm(units, m, definitions, f2.right, strict_upper) {
                            upper_rhs = f2.left;
                        } else if f2.comparison == core::Op.less && sameTerm(units, m, definitions, f2.left, strict_upper) {
                            upper_rhs = f2.right;
                        } else if f2.comparison == core::Op.greater && sameTerm(units, m, definitions, f2.right, strict_upper) {
                            upper_rhs = f2.left;
                        } else if f2.comparison == core::Op.equal {
                            if sameTerm(units, m, definitions, f2.left, strict_upper) { upper_rhs = f2.right; }
                            else if sameTerm(units, m, definitions, f2.right, strict_upper) { upper_rhs = f2.left; }
                        }
                        if upper_rhs != 0 {
                            let ubig, ud, uok = matchSubConst(units, m, definitions, upper_rhs, facts);
                            if uok && ud >= add_c && hasLeOwnerLen(units, m, definitions, binding, ubig, facts) {
                                return true;
                            }
                        }
                    }
                }
                var diff_node: u32 = 0;
                var diff_min: u64 = 0;
                if current.comparison == core::Op.greater_equal {
                    let k, ok = sameConstU32(m, definitions, current.right);
                    if ok { diff_node = current.left; diff_min = k as u64; }
                } else if current.comparison == core::Op.less_equal {
                    let k, ok = sameConstU32(m, definitions, current.left);
                    if ok { diff_node = current.right; diff_min = k as u64; }
                } else if current.comparison == core::Op.greater {
                    let k, ok = sameConstU32(m, definitions, current.right);
                    if ok { diff_node = current.left; diff_min = (k as u64) + 1; }
                } else if current.comparison == core::Op.less {
                    let k, ok = sameConstU32(m, definitions, current.left);
                    if ok { diff_node = current.right; diff_min = (k as u64) + 1; }
                } else if current.comparison == core::Op.equal {
                    let kr, okr = sameConstU32(m, definitions, current.right);
                    let kl, okl = sameConstU32(m, definitions, current.left);
                    if okr { diff_node = current.left; diff_min = kr as u64; }
                    else if okl { diff_node = current.right; diff_min = kl as u64; }
                }
                if diff_node != 0 && diff_min >= (add_c as u64) + 1 {
                    let dsrc = origin(m, definitions, diff_node);
                    if dsrc != 0 {
                        let dn = m.node(dsrc);
                        if dn.ty == types::u32_type &&
                            (dn.tag == core::Tag.scalar || dn.tag == core::Tag.associated) &&
                            scalarOperator(units, m, dn) == core::Op.sub &&
                            sameTerm(units, m, definitions, dn.b, add_a) &&
                            hasLeFact(units, m, definitions, add_a, dn.a, facts) &&
                            hasLeOwnerLen(units, m, definitions, binding, dn.a, facts) {
                            return true;
                        }
                    }
                }
            }
        }
        return false;
    }
    // A non-wrapping subtraction can only decrease a proven index,
    // and subtracting `>= 1` from `a <= owner.length` with `a >= b` yields `< owner.length`.
    if operator != core::Op.sub { return false; }
    let left_lt = proven(m, definitions, binding, local(m, node.a), facts);
    let left_le = !left_lt && hasLeOwnerLen(units, m, definitions, binding, node.a, facts);
    if !left_lt && !left_le { return false; }
    var budget: i64 = 128;
    let left = numberRange(units, m, definitions, node.a, facts, [], budget);
    let right = numberRange(units, m, definitions, node.b, facts, [], budget);
    let rc, kr = sameConstU32(m, definitions, node.b);
    if left_lt {
        if left.lo >= right.hi { return true; }
        if kr && bindingAtLeastConst(m, definitions, local(m, node.a), rc, facts) { return true; }
        return hasLeFact(units, m, definitions, node.b, node.a, facts);
    }
    if right.lo >= 1 && left.lo >= right.hi { return true; }
    if kr && rc >= 1 && bindingAtLeastConst(m, definitions, local(m, node.a), rc, facts) { return true; }
    if hasLeFact(units, m, definitions, node.b, node.a, facts) &&
        (right.lo >= 1 || bindingAtLeastConst(m, definitions, local(m, node.b), 1, facts)) {
        return true;
    }
    return false;
}

fn sameConstU32(m: const Module&, definitions: const u32[:], id: u32) -> u32, bool {
    let src = origin(m, definitions, id);
    if src == 0 { return 0, false; }
    let n = m.node(src);
    if n.tag == core::Tag.constant && n.ty == types::u32_type {
        return n.a, true;
    }
    return 0, false;
}

fn sameConstU32InUnits(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32) -> u32, bool {
    let v, ok = sameConstU32(m, definitions, id);
    if ok { return v, true; }
    let src = origin(m, definitions, id);
    if src == 0 { return 0, false; }
    let n = m.node(src);
    if n.tag == core::Tag.reference && n.ty == types::u32_type {
        let target = referenceTarget(units, m, m.reference(src));
        if target.binding != 0 {
            let defining .= units[target.unit - 1];
            let symbol = defining.binding(target.binding);
            if symbol.kind == iface::Kind.global && symbol.capability_parameters.const_u64_valid &&
                symbol.capability_parameters.const_u64_value <= 0xffffffff {
                return symbol.capability_parameters.const_u64_value as u32, true;
            }
            let body .= defining.body(target.binding);
            if symbol.kind == iface::Kind.global && body && !body.runtime && !body.is_function {
                let root = squid_direct_function::scratchReturned(defining, body.root);
                if root != 0 {
                    // Evaluate in the defining unit, without any caller
                    // bindings. Only singleton ranges are constants.
                    if defining.typeOf(root) == types::u32_type {
                        var budget: i64 = 32;
                        let value = numberRange(units, defining, [], root, [], [], budget);
                        if value.lo == value.hi && value.hi <= 0xffffffff { return value.lo as u32, true; }
                    }
                }
            }
        }
    }
    return 0, false;
}

// A write to another top-level field preserves the entire projected
// value. Do not follow writes into the selected field, even when they
// preserve its length.
fn stableProjection(m: const Module&, definitions: const u32[:], id: u32) -> OwnerPath {
    var path = extractOwnerPath(m, definitions, id);
    if path.open_fields { return path; }
    for hop in 0..16 {
        if path.binding == 0 || path.binding >= definitions.len { break; }
        let init = definitions[path.binding];
        if init == 0 || m.node(init).tag != core::Tag.update { break; }
        if !updatePreservesPath(m, init, path, false) { break; }
        let root = local(m, m.updateInfo(init).root);
        if root == 0 { break; }
        path.binding = root;
    }
    return path;
}

recursive fn sameTerm(units: const Module[:], m: const Module&, definitions: const u32[:], a: u32, b: u32, depth: i64 = 0) -> bool {
    if a == 0 || b == 0 || depth > 8 { return false; }
    if a == b { return true; }
    let la = local(m, a);
    let lb = local(m, b);
    if la != 0 && la == lb { return true; }
    let ca, ka = sameConstU32(m, definitions, a);
    let cb, kb = sameConstU32(m, definitions, b);
    if ka && kb { return ca == cb; }
    let oa = lengthOwner(units, m, origin(m, definitions, a));
    let ob = lengthOwner(units, m, origin(m, definitions, b));
    if oa != 0 && ob != 0 && (keepsLength(m, definitions, oa, ob) || keepsLength(m, definitions, ob, oa)) {
        return true;
    }
    let sa = origin(m, definitions, a);
    let sb = origin(m, definitions, b);
    if sa == sb { return true; }
    let lsa = local(m, sa);
    let lsb = local(m, sb);
    // Compare an alias with the other operand *before* expanding that
    // operand. Its initializer may be an arbitrary expression (even an if).
    if m.typeOf(a) == types::u32_type && m.typeOf(b) == types::u32_type &&
        ((lsa != 0 && lsa == lb) || (lsb != 0 && lsb == la)) { return true; }
    if lsa != 0 && lsa == lsb { return true; }
    let na = m.node(sa);
    let nb = m.node(sb);
    // A projected value is stable only on the same SSA version. Preserving
    // the length of a collection does not preserve its other fields.
    if na.tag == core::Tag.project && nb.tag == core::Tag.project &&
        m.projectionVariants(na.b).len != 0 && m.projectionVariants(nb.b).len != 0 {
        let pa = stableProjection(m, definitions, sa);
        let pb = stableProjection(m, definitions, sb);
        return pa.binding != 0 && pa.binding == pb.binding && sameOwnerPath(m, definitions, pa, pb);
    }
    if (na.tag == core::Tag.scalar || na.tag == core::Tag.associated) && (nb.tag == core::Tag.scalar || nb.tag == core::Tag.associated) {
        let opa = scalarOperator(units, m, na);
        let opb = scalarOperator(units, m, nb);
        if opa != core::Op.none && opa == opb {
            if sameTerm(units, m, definitions, na.a, nb.a, depth + 1) && sameTerm(units, m, definitions, na.b, nb.b, depth + 1) {
                return true;
            }
            if (opa == core::Op.add || opa == core::Op.mul) &&
                sameTerm(units, m, definitions, na.a, nb.b, depth + 1) &&
                sameTerm(units, m, definitions, na.b, nb.a, depth + 1) {
                return true;
            }
        }
    }
    return false;
}

fn bodyIsBoolNot(defining: const Module&, binding: u32) -> bool {
    let body .= defining.body(binding);
    if !body || !body.is_function { return false; }
    let params = defining.bodyParameters(body);
    if params.len != 1 { return false; }
    let ret = squid_direct_function::scratchReturned(defining, body.root);
    if ret == 0 { return false; }
    let rn = defining.node(ret);
    if rn.tag == core::Tag.scalar && rn.op == core::Op.not_ && local(defining, rn.a) == params[0].binding { return true; }
    if rn.tag == core::Tag.if_value && local(defining, rn.a) == params[0].binding {
        var tb_id = rn.b;
        var eb_id = rn.c;
        for _ in 0..4 {
            let tn = defining.node(tb_id);
            if (tn.tag == core::Tag.block_ || tn.tag == core::Tag.suite) && defining.children(tb_id).len == 1 { tb_id = defining.children(tb_id)[0]; }
            else { break; }
        }
        for _ in 0..4 {
            let en = defining.node(eb_id);
            if (en.tag == core::Tag.block_ || en.tag == core::Tag.suite) && defining.children(eb_id).len == 1 { eb_id = defining.children(eb_id)[0]; }
            else { break; }
        }
        let tb = defining.node(tb_id);
        let eb = defining.node(eb_id);
        if tb.tag == core::Tag.constant && literalWord(defining, tb) == 0 && eb.tag == core::Tag.constant && literalWord(defining, eb) == 1 { return true; }
    }
    return false;
}

fn isBoolNotCall(units: const Module[:], m: const Module&, id: u32) -> u32, bool {
    let n = m.node(id);
    if n.tag == core::Tag.scalar && n.op == core::Op.not_ { return n.a, true; }
    if n.tag == core::Tag.call {
        let info = m.call(id);
        if info.arguments.len == 1 {
            let target = referenceTarget(units, m, info.target);
            if target.binding != 0 && bodyIsBoolNot(units[target.unit - 1], target.binding) {
                return info.arguments[0], true;
            }
        }
    }
    if n.tag == core::Tag.apply {
        let fn_n = m.node(n.a);
        if fn_n.tag == core::Tag.reference {
            let target = referenceTarget(units, m, m.reference(n.a));
            if target.binding != 0 && bodyIsBoolNot(units[target.unit - 1], target.binding) {
                return n.b, true;
            }
        }
    }
    return 0, false;
}

// Unwraps a 1-expression wrapper function call (e.g. `simd.u8_any_gt`, `simd.u8_max`)
// into `(op, arg0, arg1)` when its body is a single `Tag.scalar` or `any_true(cmp)` call.
recursive fn matchSimdAnyGt(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32) -> u32, u32, bool {
    let cur = origin(m, definitions, id);
    if cur == 0 { return 0, 0, false; }
    let n = m.node(cur);
    if n.tag == core::Tag.scalar && n.op == core::Op.any_true {
        let cmp = origin(m, definitions, n.a);
        if cmp != 0 {
            let cn = m.node(cmp);
            if cn.tag == core::Tag.scalar && cn.op == core::Op.i8x16_gt_u {
                return cn.a, cn.b, true;
            }
            if cn.tag == core::Tag.call {
                let ci = m.call(cmp);
                if ci.arguments.len == 2 {
                    let target = referenceTarget(units, m, ci.target);
                    if target.binding != 0 && target.unit != 0 && (target.unit as i64) <= units.len {
                        let dm .= units[target.unit - 1];
                        let dbody .= dm.body(target.binding);
                        if dbody && dbody.is_function {
                            let dp = dm.bodyParameters(dbody);
                            let dr = straightLineReturned(dm, dbody.root);
                            if dp.len == 2 && dr != 0 {
                                let drn = dm.node(dr);
                                if drn.tag == core::Tag.scalar && drn.op == core::Op.i8x16_gt_u &&
                                    local(dm, drn.a) == dp[0].binding && local(dm, drn.b) == dp[1].binding {
                                    return ci.arguments[0], ci.arguments[1], true;
                                }
                            }
                        }
                    }
                }
            }
        }
        return 0, 0, false;
    }
    if n.tag == core::Tag.call {
        let ci = m.call(cur);
        let target = referenceTarget(units, m, ci.target);
        if target.binding == 0 || target.unit == 0 || (target.unit as i64) > units.len { return 0, 0, false; }
        let dm .= units[target.unit - 1];
        let dbody .= dm.body(target.binding);
        if !dbody || !dbody.is_function { return 0, 0, false; }
        let dp = dm.bodyParameters(dbody);
        let dr = straightLineReturned(dm, dbody.root);
        if dr == 0 || dp.len != ci.arguments.len { return 0, 0, false; }
        let drn = dm.node(dr);
        if ci.arguments.len == 1 && drn.tag == core::Tag.scalar && drn.op == core::Op.any_true &&
            local(dm, drn.a) == dp[0].binding {
            // `u8_any_true(u8_gt a b)`
            let arg0 = origin(m, definitions, ci.arguments[0]);
            if arg0 != 0 {
                let an = m.node(arg0);
                if an.tag == core::Tag.scalar && an.op == core::Op.i8x16_gt_u {
                    return an.a, an.b, true;
                }
                if an.tag == core::Tag.call {
                    let aci = m.call(arg0);
                    if aci.arguments.len == 2 {
                        let at = referenceTarget(units, m, aci.target);
                        if at.binding != 0 && at.unit != 0 && (at.unit as i64) <= units.len {
                            let am .= units[at.unit - 1];
                            let ab .= am.body(at.binding);
                            if ab && ab.is_function {
                                let ap = am.bodyParameters(ab);
                                let ar = straightLineReturned(am, ab.root);
                                if ap.len == 2 && ar != 0 {
                                    let arn = am.node(ar);
                                    if arn.tag == core::Tag.scalar && arn.op == core::Op.i8x16_gt_u &&
                                        local(am, arn.a) == ap[0].binding && local(am, arn.b) == ap[1].binding {
                                        return aci.arguments[0], aci.arguments[1], true;
                                    }
                                }
                            }
                        }
                    }
                }
            }
        } else if ci.arguments.len == 2 {
            // `u8_any_gt a b => u8_any_true (u8_gt a b)`
            let al, ar, ok_inner = matchSimdAnyGt(units, dm, [], dr);
            if ok_inner && local(dm, al) == dp[0].binding && local(dm, ar) == dp[1].binding {
                return ci.arguments[0], ci.arguments[1], true;
            }
        }
    }
    return 0, 0, false;
}

recursive fn emitSimdU8MaxBounds(units: const Module[:], m: const Module&, definitions: const u32[:], lhs: u32, rhs: u32, out: Fact[:], count: i64&, depth: i64 = 0) {
    if lhs == 0 || depth > 4 || count >= out.len { return; }
    let b = local(m, lhs);
    if b != 0 {
        out[count] = Fact { owner: 0, index: 0, simd_u8_bound_binding: b, simd_u8_bound_const: rhs, .. };
        count++;
    }
    let src = origin(m, definitions, lhs);
    if src == 0 { return; }
    let n = m.node(src);
    if n.tag == core::Tag.scalar && n.op == core::Op.i8x16_max_u {
        emitSimdU8MaxBounds(units, m, definitions, n.a, rhs, out, count, depth + 1);
        emitSimdU8MaxBounds(units, m, definitions, n.b, rhs, out, count, depth + 1);
        return;
    }
    if n.tag == core::Tag.call {
        let ci = m.call(src);
        if ci.arguments.len == 2 {
            let target = referenceTarget(units, m, ci.target);
            if target.binding != 0 && target.unit != 0 && (target.unit as i64) <= units.len {
                let dm .= units[target.unit - 1];
                let dbody .= dm.body(target.binding);
                if dbody && dbody.is_function {
                    let dp = dm.bodyParameters(dbody);
                    let dr = straightLineReturned(dm, dbody.root);
                    if dp.len == 2 && dr != 0 {
                        let drn = dm.node(dr);
                        if drn.tag == core::Tag.scalar && drn.op == core::Op.i8x16_max_u &&
                            ((local(dm, drn.a) == dp[0].binding && local(dm, drn.b) == dp[1].binding) ||
                             (local(dm, drn.a) == dp[1].binding && local(dm, drn.b) == dp[0].binding)) {
                            emitSimdU8MaxBounds(units, m, definitions, ci.arguments[0], rhs, out, count, depth + 1);
                            emitSimdU8MaxBounds(units, m, definitions, ci.arguments[1], rhs, out, count, depth + 1);
                        }
                    }
                }
            }
        }
    }
}

fn fullViewReceiver(m: const Module&, id: u32) -> u32 {
    let n = m.node(id);
    if n.tag == core::Tag.storage && n.c == ops::opCode(ops::Op.full_view) {
        return m.children(id)[0];
    }
    return id;
}

// Verify the actual predicate: start <= length && count <= length-start.
// Neither method spelling nor an unchecked wrapping end proves a span.
fn sliceGuard(units: const Module[:], m: const Module&, id: u32) -> Fact {
    let none = Fact {0, 0, ..};
    let n = m.node(id);
    if n.tag != core::Tag.call && n.tag != core::Tag.apply { return none; }
    var args: u32[3] = [0; 3];
    var argc: i64 = 0;
    let target = collectionCallTarget(units, m, id, args[..], argc);
    if argc != 3 || target.binding == 0 || target.unit == 0 { return none; }
    let def .= units[target.unit - 1];
    let body .= def.body(target.binding);
    if !body || !body.is_function || body.runtime { return none; }
    let params = def.bodyParameters(body);
    if params.len != 3 || params[1].ty != types::u32_type || params[2].ty != types::u32_type { return none; }
    let value = singleStatement(def, body.root);
    if value == 0 { return none; }
    let test = def.node(squid_direct_function::scratchReturned(def, value));
    if test.tag != core::Tag.logical || test.op != core::Op.and_ { return none; }
    let left = def.node(test.a);
    let right = def.node(test.b);
    if scalarOperator(units, def, left) != core::Op.less_equal || scalarOperator(units, def, right) != core::Op.less_equal ||
        local(def, left.a) != params[1].binding || local(def, right.a) != params[2].binding ||
        lengthOwner(units, def, left.b) != params[0].binding { return none; }
    let remaining = def.node(right.b);
    if scalarOperator(units, def, remaining) != core::Op.sub || local(def, remaining.b) != params[1].binding ||
        lengthOwner(units, def, remaining.a) != params[0].binding { return none; }
    let owner = fullViewReceiver(m, args[0]);
    return Fact {owner: 0, index: 0, witness: owner, span_owner: local(m, owner), span_start: args[1], span_len: args[2], ..};
}

// Only a single returned comparison against the real collection length
// qualifies. A field or a user predicate named is_empty is not evidence.
fn emptyReceiver(units: const Module[:], m: const Module&, id: u32) -> u32 {
    let n = m.node(id);
    var target = BindingRef {binding: 0, ..};
    var arg: u32 = 0;
    if n.tag == core::Tag.project {
        let field = m.projection(n.b);
        if field.variants.len != 0 { return 0; }
        arg = n.a;
        let ty = withoutUsage(m, m.typeOf(arg));
        let info = storage::info(m.types, ty);
        if info.present && storage::isView(info.value.kind) {
            target = methodTarget(units, m, storage::view, field.field, types::Operator.none, 0xffffffff);
        } else if storage::arrayElement(m.types, ty).present {
            target = methodTarget(units, m, 0xffffffff, field.field, types::Operator.none);
        }
    } else if n.tag == core::Tag.call && m.children(id).len == 1 {
        target = referenceTarget(units, m, m.call(id).target);
        arg = m.children(id)[0];
    }
    if target.binding == 0 || target.unit == 0 || arg == 0 { return 0; }
    let def .= units[target.unit-1];
    let body .= def.body(target.binding);
    if !body || !body.is_function || body.runtime || def.bodyParameters(body).len != 1 { return 0; }
    let ret = squid_direct_function::scratchReturned(def, body.root);
    if ret == 0 { return 0; }
    let test = def.node(ret);
    if (test.tag != core::Tag.scalar && test.tag != core::Tag.associated) || test.b == 0 { return 0; }
    let rhs = def.node(test.b);
    if rhs.tag != core::Tag.constant || rhs.ty != types::u32_type || rhs.a != 0 { return 0; }
    let param = def.bodyParameters(body)[0].binding;
    if param == 0 { return 0; }
    if lengthOwner(units, def, test.a) == param && scalarOperator(units, def, test) == core::Op.equal { return arg; }
    if test.tag == core::Tag.associated && test.c != 0 &&
        storage::arrayElement(m.types, withoutUsage(m, m.typeOf(arg))).present &&
        local(def, lengthTargetNode(units, def, test.a, true)) == param &&
        scalarMethod(units, def, types::u32_type, test.c) == core::Op.equal {
        return arg;
    }
    return 0;
}

// Only retain bounds shared by both paths. A weak upper bound on
// either path cannot justify an access after the join.
recursive fn commonBounds(units: const Module[:], m: const Module&, definitions: const u32[:],
    a: u32, yes_a: bool, b: u32, yes_b: bool, out: Fact[:], count: i64&, depth: i64) {
    var left: Fact[4] = [Fact {0, 0, ..}; 4];
    var right: Fact[4] = [Fact {0, 0, ..}; 4];
    var nl: i64 = 0;
    var nr: i64 = 0;
    collectGuardFacts(units, m, definitions, a, yes_a, left[..], nl, depth);
    if nl == 0 { return; }
    collectGuardFacts(units, m, definitions, b, yes_b, right[..], nr, depth);
    for &l in left[..nl] {
        if l.owner == 0 || l.index == 0 || count == out.len { continue; }
        for &r in right[..nr] {
            if l.owner != r.owner || l.index != r.index { continue; }
            out[count] = Fact {owner: l.owner, index: l.index, upper_only: l.upper_only || r.upper_only, ..};
            count++;
            break;
        }
    }
}

fn survivingGuard(m: const Module&, arm: u32) -> u32, bool {
    let stmt = singleStatement(m, arm);
    if stmt == 0 { return 0, false; }
    let n = m.node(stmt);
    if n.tag != core::Tag.if_stmt { return 0, false; }
    let yes = leavesSuite(m, n.c);
    if yes == leavesSuite(m, n.b) { return 0, false; }
    return n.a, yes;
}

fn addMinimum(m: const Module&, definitions: const u32[:], owner: u32, length: u32, out: Fact[:], count: i64&) -> bool {
    if owner == 0 || length == 0 || count >= out.len { return false; }
    let binding = local(m, owner);
    if binding != 0 {
        out[count] = Fact {owner: 0, index: 0, minimum_owner: binding, minimum: length, witness: owner, ..};
    } else {
        let path = extractOwnerPath(m, definitions, owner);
        if path.binding == 0 || path.open_fields { return false; }
        out[count] = Fact {owner: 0, index: 0, minimum_field: owner, minimum: length, ..};
    }
    count++;
    return true;
}

recursive fn collectGuardFacts(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32, yes: bool, out: Fact[:], count: i64&, depth: i64 = 0) {
    if id == 0 || depth > 12 || count >= out.len { return; }
    let inner, is_not = isBoolNotCall(units, m, id);
    if is_not {
        collectGuardFacts(units, m, definitions, inner, !yes, out, count, depth + 1);
        return;
    }
    let lb = local(m, id);
    if lb != 0 && (lb as i64) < definitions.len && definitions[lb] != 0 &&
        m.types.node(m.typeOf(id)).tag == types::Tag.boolean {
        collectGuardFacts(units, m, definitions, definitions[lb], yes, out, count, depth + 1);
        return;
    }
    let n = m.node(id);
    if yes && n.tag == core::Tag.if_value && m.types.node(n.ty).tag == types::Tag.boolean {
        // The value of this choice is true. Its selector determines
        // which test applies to a corresponding conditional index.
        out[count] = Fact {owner: 0, index: 0, cond_node: id, cond_truth: true, ..};
        count++;
        return;
    }
    if n.tag == core::Tag.logical {
        if (yes && n.op == core::Op.and_) || (!yes && n.op == core::Op.or_) {
            collectGuardFacts(units, m, definitions, n.a, yes, out, count, depth + 1);
            collectGuardFacts(units, m, definitions, n.b, yes, out, count, depth + 1);
        } else if depth < 4 {
            commonBounds(units, m, definitions, n.a, yes, n.b, yes, out, count, depth + 1);
            let c_truth = !yes;
            let i_truth = yes;
            if count < out.len {
                out[count] = Fact { owner: 0, index: 0, cond_node: n.a, cond_truth: c_truth, implied_guard: n.b, implied_truth: i_truth, .. };
                count++;
            }
            if count < out.len {
                out[count] = Fact { owner: 0, index: 0, cond_node: n.b, cond_truth: c_truth, implied_guard: n.a, implied_truth: i_truth, .. };
                count++;
            }
        }
        return;
    }
    if yes {
        let span = sliceGuard(units, m, id);
        if span.span_owner != 0 {
            out[count] = span;
            count++;
            return;
        }
    } else {
        let owner = emptyReceiver(units, m, id);
        if addMinimum(m, definitions, owner, 1, out, count) { return; }
        let gl, gr, is_any_gt = matchSimdAnyGt(units, m, definitions, id);
        if is_any_gt {
            emitSimdU8MaxBounds(units, m, definitions, gl, gr, out, count, 0);
            return;
        }
    }
    if n.tag == core::Tag.call && m.types.node(m.typeOf(id)).tag == types::Tag.boolean {
        collectValidationFacts(units, m, definitions, id, if yes { Outcome.yes } else { Outcome.no }, out, count, depth);
        return;
    }
    let fact = guardFact(units, m, definitions, id, yes);
    if fact.comparison != core::Op.none && count < out.len {
        out[count] = fact;
        count++;
    }
}

fn implicationOwnerInvalidated(units: const Module[:], m: const Module&, definitions: const u32[:],
                               guard_id: u32, after_facts: const Fact[:]) -> bool {
    if after_facts.len == 0 { return false; }
    var any_inv = false;
    for &f in after_facts { if f.invalidated != 0 { any_inv = true; break; } }
    if !any_inv { return false; }
    let g = guardFact(units, m, definitions, guard_id, false);
    if g.comparison != core::Op.none {
        let lo = lengthOwner(units, m, origin(m, definitions, g.left));
        if lo != 0 && lastOwnerInvalidation(m, definitions, lo, after_facts) >= 0 { return true; }
        let ro = lengthOwner(units, m, origin(m, definitions, g.right));
        if ro != 0 && lastOwnerInvalidation(m, definitions, ro, after_facts) >= 0 { return true; }
        return false;
    }
    // Conservatively drop complex compound implications across an invalidation.
    return true;
}

// Evaluates `c op k` for two compile-time scalar constants of the same type `ty`.
// Returns `(result, valid)` with NaN-safe IEEE-754 semantics for F32/F64.
fn evalScalarConstCmp(m: const Module&, ty: types::Id, op: core::Op, ca: u32, cb: u32, ka: u32, kb: u32) -> bool, bool {
    let tag = m.types.node(ty).tag;
    match tag {
        unsigned8, unsigned16, unsigned32, boolean => {
            match op {
                equal => { return ca == ka, true; },
                not_equal => { return ca != ka, true; },
                less => { return ca < ka, true; },
                less_equal => { return ca <= ka, true; },
                greater => { return ca > ka, true; },
                greater_equal => { return ca >= ka, true; },
                _ => { return false, false; },
            }
        },
        unsigned64 => {
            let cv = ((cb as u64) << 32) | (ca as u64);
            let kv = ((kb as u64) << 32) | (ka as u64);
            match op {
                equal => { return cv == kv, true; },
                not_equal => { return cv != kv, true; },
                less => { return cv < kv, true; },
                less_equal => { return cv <= kv, true; },
                greater => { return cv > kv, true; },
                greater_equal => { return cv >= kv, true; },
                _ => { return false, false; },
            }
        },
        signed8, signed16, signed32 => {
            let cv = ca as i32;
            let kv = ka as i32;
            match op {
                equal => { return cv == kv, true; },
                not_equal => { return cv != kv, true; },
                less => { return cv < kv, true; },
                less_equal => { return cv <= kv, true; },
                greater => { return cv > kv, true; },
                greater_equal => { return cv >= kv, true; },
                _ => { return false, false; },
            }
        },
        signed64 => {
            let cv = (((cb as u64) << 32) | (ca as u64)) as i64;
            let kv = (((kb as u64) << 32) | (ka as u64)) as i64;
            match op {
                equal => { return cv == kv, true; },
                not_equal => { return cv != kv, true; },
                less => { return cv < kv, true; },
                less_equal => { return cv <= kv, true; },
                greater => { return cv > kv, true; },
                greater_equal => { return cv >= kv, true; },
                _ => { return false, false; },
            }
        },
        floating32 => {
            let c_nan = (ca & 0x7fffffff) > 0x7f800000;
            let k_nan = (ka & 0x7fffffff) > 0x7f800000;
            if c_nan || k_nan { return op == core::Op.not_equal, true; }
            let cn = if (ca & 0x7fffffff) == 0 { 0 as u32 } else { ca };
            let kn = if (ka & 0x7fffffff) == 0 { 0 as u32 } else { ka };
            let co = if (cn & 0x80000000) != 0 { ~cn } else { cn ^ 0x80000000 };
            let ko = if (kn & 0x80000000) != 0 { ~kn } else { kn ^ 0x80000000 };
            match op {
                equal => { return cn == kn, true; },
                not_equal => { return cn != kn, true; },
                less => { return co < ko, true; },
                less_equal => { return co <= ko, true; },
                greater => { return co > ko, true; },
                greater_equal => { return co >= ko, true; },
                _ => { return false, false; },
            }
        },
        floating64 => {
            let cv = ((cb as u64) << 32) | (ca as u64);
            let kv = ((kb as u64) << 32) | (ka as u64);
            let c_nan = (cv & 0x7fffffffffffffff) > 0x7ff0000000000000;
            let k_nan = (kv & 0x7fffffffffffffff) > 0x7ff0000000000000;
            if c_nan || k_nan { return op == core::Op.not_equal, true; }
            let cn = if (cv & 0x7fffffffffffffff) == 0 { 0 as u64 } else { cv };
            let kn = if (kv & 0x7fffffffffffffff) == 0 { 0 as u64 } else { kv };
            let co = if (cn & 0x8000000000000000) != 0 { ~cn } else { cn ^ 0x8000000000000000 };
            let ko = if (kn & 0x8000000000000000) != 0 { ~kn } else { kn ^ 0x8000000000000000 };
            match op {
                equal => { return cn == kn, true; },
                not_equal => { return cn != kn, true; },
                less => { return co < ko, true; },
                less_equal => { return co <= ko, true; },
                greater => { return co > ko, true; },
                greater_equal => { return co >= ko, true; },
                _ => { return false, false; },
            }
        },
        _ => { return false, false; },
    }
}

fn swapCmpOp(op: core::Op) -> core::Op {
    match op {
        less => { return core::Op.greater; },
        less_equal => { return core::Op.greater_equal; },
        greater => { return core::Op.less; },
        greater_equal => { return core::Op.less_equal; },
        equal => { return core::Op.equal; },
        not_equal => { return core::Op.not_equal; },
        _ => { return core::Op.none; },
    }
}

fn unwrapSingleExpr(m: const Module&, id: u32) -> u32 {
    var cur = id;
    for _ in 0..4 {
        if cur == 0 { return 0; }
        let n = m.node(cur);
        if (n.tag == core::Tag.block_ || n.tag == core::Tag.suite) && m.children(cur).len == 1 {
            cur = m.children(cur)[0];
            continue;
        }
        break;
    }
    return cur;
}

// If `cond_id` compares `x` against a constant `k` with outcome `truth`, and `x`
// is defined as `if c then t else e` where one arm is a constant that cannot
// satisfy the comparison with outcome `truth`, returns `(c, implied_truth)`.
fn sentinelImpliedBranch(units: const Module[:], m: const Module&, definitions: const u32[:], cond_id: u32, truth: bool) -> u32, bool {
    if cond_id == 0 { return 0, false; }
    let n = m.node(cond_id);
    if n.tag != core::Tag.scalar && n.tag != core::Tag.associated { return 0, false; }
    let ty = m.typeOf(n.a);
    if ty == 0 || ty == types::never || m.typeOf(n.b) != ty { return 0, false; }
    var op = core::Op.none;
    if n.tag == core::Tag.scalar {
        op = n.op;
    } else if n.op != core::Op.none {
        op = n.op;
    } else if n.c != 0 {
        op = scalarMethod(units, m, ty, n.c);
    }
    if swapCmpOp(op) == core::Op.none { return 0, false; }
    let a_src = unwrapSingleExpr(m, origin(m, definitions, n.a));
    let b_src = unwrapSingleExpr(m, origin(m, definitions, n.b));
    if a_src == 0 || b_src == 0 { return 0, false; }
    let an = m.node(a_src);
    let bn = m.node(b_src);
    var expr_n = an;
    var k_n = bn;
    var cmp_op = op;
    if an.tag == core::Tag.if_value && bn.tag == core::Tag.constant {
        expr_n = an; k_n = bn; cmp_op = op;
    } else if bn.tag == core::Tag.if_value && an.tag == core::Tag.constant {
        expr_n = bn; k_n = an; cmp_op = swapCmpOp(op);
    } else {
        return 0, false;
    }
    let e_src = origin(m, definitions, unwrapSingleExpr(m, expr_n.c));
    if e_src != 0 && m.node(e_src).tag == core::Tag.constant {
        let en = m.node(e_src);
        let res, ok = evalScalarConstCmp(m, ty, cmp_op, literalWord(m, en), en.b, literalWord(m, k_n), k_n.b);
        if ok && res != truth { return expr_n.a, true; }
    }
    let t_src = origin(m, definitions, unwrapSingleExpr(m, expr_n.b));
    if t_src != 0 && m.node(t_src).tag == core::Tag.constant {
        let tn = m.node(t_src);
        let res, ok = evalScalarConstCmp(m, ty, cmp_op, literalWord(m, tn), tn.b, literalWord(m, k_n), k_n.b);
        if ok && res != truth { return expr_n.a, false; }
    }
    return 0, false;
}

recursive fn collectImpliedFacts(units: const Module[:], m: const Module&, definitions: const u32[:],
                       cond_id: u32, truth: bool, facts: const Fact[:], out: Fact[:], count: i64&, depth: i64 = 0) {
    if cond_id == 0 || count >= out.len || depth > 4 { return; }
    var cur = cond_id;
    var want = truth;
    for _ in 0..4 {
        let inner, is_not = isBoolNotCall(units, m, cur);
        if is_not { cur = inner; want = !want; continue; }
        break;
    }
    let sc, struth = sentinelImpliedBranch(units, m, definitions, cur, want);
    if sc != 0 {
        collectGuardFacts(units, m, definitions, sc, struth, out, count, 1);
        collectImpliedFacts(units, m, definitions, sc, struth, facts, out, count, depth + 1);
    }
    for fi in 0..facts.len {
        if count >= out.len { break; }
        let f = facts[fi];
        if f.implied_guard == 0 || f.cond_node == 0 || f.cond_truth != want { continue; }
        var matched = sameTerm(units, m, definitions, f.cond_node, cur);
        if !matched {
            let fb = local(m, f.cond_node);
            let cb = local(m, cur);
            if fb != 0 && fb == cb { matched = true; }
        }
        if !matched { continue; }
        if implicationOwnerInvalidated(units, m, definitions, f.implied_guard, facts[fi + 1..]) { continue; }
        collectGuardFacts(units, m, definitions, f.implied_guard, f.implied_truth, out, count, 1);
    }
}

fn factProvesLe(units: const Module[:], m: const Module&, definitions: const u32[:], fact: const Fact&, a: u32, b: u32) -> bool {
    if fact.comparison != core::Op.none {
        let op = fact.comparison;
        if (op == core::Op.less || op == core::Op.less_equal || op == core::Op.equal) &&
            sameTerm(units, m, definitions, fact.left, a) && sameTerm(units, m, definitions, fact.right, b) {
            return true;
        }
        if (op == core::Op.greater || op == core::Op.greater_equal || op == core::Op.equal) &&
            sameTerm(units, m, definitions, fact.right, a) && sameTerm(units, m, definitions, fact.left, b) {
            return true;
        }
    }
    if fact.loop_end != 0 && fact.index != 0 {
        if local(m, a) == fact.index && sameTerm(units, m, definitions, fact.loop_end, b) { return true; }
        if local(m, b) == fact.index && fact.loop_first != 0 && sameTerm(units, m, definitions, fact.loop_first, a) { return true; }
    }
    if fact.checked_sum_binding != 0 && local(m, b) == fact.checked_sum_binding {
        if sameTerm(units, m, definitions, a, fact.checked_sum_a) || sameTerm(units, m, definitions, a, fact.checked_sum_b) {
            return true;
        }
    }
    return false;
}

fn factProvesLt(units: const Module[:], m: const Module&, definitions: const u32[:], fact: const Fact&, a: u32, b: u32) -> bool {
    if fact.comparison == core::Op.less &&
        sameTerm(units, m, definitions, fact.left, a) && sameTerm(units, m, definitions, fact.right, b) {
        return true;
    }
    if fact.comparison == core::Op.greater &&
        sameTerm(units, m, definitions, fact.right, a) && sameTerm(units, m, definitions, fact.left, b) {
        return true;
    }
    if fact.loop_end != 0 && fact.index != 0 && !fact.upper_only &&
        local(m, a) == fact.index && sameTerm(units, m, definitions, fact.loop_end, b) {
        return true;
    }
    return false;
}

fn genericCmpOp(units: const Module[:], m: const Module&, id: u32, carrier: u32) -> Op, u32, u32 {
    if id == 0 { return core::Op.none, 0, 0; }
    let n = m.node(id);
    if n.tag == core::Tag.scalar {
        return n.op, n.a, n.b;
    }
    if n.tag == core::Tag.associated {
        return scalarMethod(units, m, carrier, n.c), n.a, n.b;
    }
    if n.tag == core::Tag.call || n.tag == core::Tag.apply {
        var cargs: u32[4] = [0; 4];
        var cargc: i64 = 0;
        let target, _ = unwrapCallTarget(units, m, id, cargs[..], cargc);
        if target.binding != 0 && cargc == 2 {
            let def .= units[target.unit - 1];
            let body .= def.body(target.binding);
            if body && body.is_function {
                let params = def.bodyParameters(body);
                if params.len == 2 {
                    let ret = squid_direct_function::scratchReturned(def, body.root);
                    if ret != 0 {
                        let rn = def.node(ret);
                        if rn.tag == core::Tag.associated && local(def, rn.a) == params[0].binding && local(def, rn.b) == params[1].binding {
                            return scalarMethod(units, def, carrier, rn.c), cargs[0], cargs[1];
                        }
                    }
                }
            }
        }
    }
    return core::Op.none, 0, 0;
}

fn matchMinExpr(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32) -> u32, u32, bool {
    let src = origin(m, definitions, id);
    if src == 0 { return 0, 0, false; }
    let n = m.node(src);
    if n.tag == core::Tag.if_value {
        let cn = m.node(n.a);
        if cn.tag == core::Tag.scalar || cn.tag == core::Tag.associated {
            let cop = scalarOperator(units, m, cn);
            let is_min_ab =
                ((cop == core::Op.less || cop == core::Op.less_equal) &&
                    sameTerm(units, m, definitions, cn.a, n.b) && sameTerm(units, m, definitions, cn.b, n.c)) ||
                ((cop == core::Op.greater || cop == core::Op.greater_equal) &&
                    sameTerm(units, m, definitions, cn.b, n.b) && sameTerm(units, m, definitions, cn.a, n.c));
            if is_min_ab { return n.b, n.c, true; }
        }
    }
    if n.tag == core::Tag.call || n.tag == core::Tag.apply {
        var cargs: u32[4] = [0; 4];
        var cargc: i64 = 0;
        let target, _ = unwrapCallTarget(units, m, src, cargs[..], cargc);
        if target.binding != 0 && cargc == 2 {
            let defining .= units[target.unit - 1];
            let body .= defining.body(target.binding);
            if body && body.is_function {
                let params = defining.bodyParameters(body);
                if params.len == 2 {
                    let ret = squid_direct_function::scratchReturned(defining, body.root);
                    if ret != 0 && defining.node(ret).tag == core::Tag.if_value {
                        let rn = defining.node(ret);
                        let carrier = m.typeOf(cargs[0]);
                        let cop, ca, cb = genericCmpOp(units, defining, rn.a, carrier);
                        if cop != core::Op.none {
                            let p0 = params[0].binding;
                            let p1 = params[1].binding;
                            let is_min_p01 =
                                ((cop == core::Op.less || cop == core::Op.less_equal) &&
                                    local(defining, ca) == p0 && local(defining, cb) == p1 &&
                                    local(defining, rn.b) == p0 && local(defining, rn.c) == p1) ||
                                ((cop == core::Op.greater || cop == core::Op.greater_equal) &&
                                    local(defining, ca) == p1 && local(defining, cb) == p0 &&
                                    local(defining, rn.b) == p0 && local(defining, rn.c) == p1) ||
                                ((cop == core::Op.less || cop == core::Op.less_equal) &&
                                    local(defining, ca) == p1 && local(defining, cb) == p0 &&
                                    local(defining, rn.b) == p1 && local(defining, rn.c) == p0) ||
                                ((cop == core::Op.greater || cop == core::Op.greater_equal) &&
                                    local(defining, ca) == p0 && local(defining, cb) == p1 &&
                                    local(defining, rn.b) == p1 && local(defining, rn.c) == p0);
                            if is_min_p01 { return cargs[0], cargs[1], true; }
                        }
                    }
                }
            }
        }
    }
    return 0, 0, false;
}

fn matchMaxExpr(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32) -> u32, u32, bool {
    let src = origin(m, definitions, id);
    if src == 0 { return 0, 0, false; }
    let n = m.node(src);
    if n.tag == core::Tag.if_value {
        let cn = m.node(n.a);
        if cn.tag == core::Tag.scalar || cn.tag == core::Tag.associated {
            let cop = scalarOperator(units, m, cn);
            let is_max_ab =
                ((cop == core::Op.greater || cop == core::Op.greater_equal) &&
                    sameTerm(units, m, definitions, cn.a, n.b) && sameTerm(units, m, definitions, cn.b, n.c)) ||
                ((cop == core::Op.less || cop == core::Op.less_equal) &&
                    sameTerm(units, m, definitions, cn.b, n.b) && sameTerm(units, m, definitions, cn.a, n.c));
            if is_max_ab { return n.b, n.c, true; }
        }
    }
    if n.tag == core::Tag.call || n.tag == core::Tag.apply {
        var cargs: u32[4] = [0; 4];
        var cargc: i64 = 0;
        let target, _ = unwrapCallTarget(units, m, src, cargs[..], cargc);
        if target.binding != 0 && cargc == 2 {
            let defining .= units[target.unit - 1];
            let body .= defining.body(target.binding);
            if body && body.is_function {
                let params = defining.bodyParameters(body);
                if params.len == 2 {
                    let ret = squid_direct_function::scratchReturned(defining, body.root);
                    if ret != 0 && defining.node(ret).tag == core::Tag.if_value {
                        let rn = defining.node(ret);
                        let carrier = m.typeOf(cargs[0]);
                        let cop, ca, cb = genericCmpOp(units, defining, rn.a, carrier);
                        if cop != core::Op.none {
                            let p0 = params[0].binding;
                            let p1 = params[1].binding;
                            let is_max_p01 =
                                ((cop == core::Op.greater || cop == core::Op.greater_equal) &&
                                    local(defining, ca) == p0 && local(defining, cb) == p1 &&
                                    local(defining, rn.b) == p0 && local(defining, rn.c) == p1) ||
                                ((cop == core::Op.less || cop == core::Op.less_equal) &&
                                    local(defining, ca) == p1 && local(defining, cb) == p0 &&
                                    local(defining, rn.b) == p0 && local(defining, rn.c) == p1) ||
                                ((cop == core::Op.greater || cop == core::Op.greater_equal) &&
                                    local(defining, ca) == p1 && local(defining, cb) == p0 &&
                                    local(defining, rn.b) == p1 && local(defining, rn.c) == p0) ||
                                ((cop == core::Op.less || cop == core::Op.less_equal) &&
                                    local(defining, ca) == p0 && local(defining, cb) == p1 &&
                                    local(defining, rn.b) == p1 && local(defining, rn.c) == p0);
                            if is_max_p01 { return cargs[0], cargs[1], true; }
                        }
                    }
                }
            }
        }
    }
    return 0, 0, false;
}

// Extracts `base` if `id` is guaranteed `<= base` in U32 without overflow:
// `base >> k`, `base & mask`, `base / d` (`d >= 1`), `(base >> k) << k`,
// `(base >> k) * c` (`c <= 1 << k`), `(base / d) * c` (`c <= d`).
fn matchShrinkOf(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32) -> u32, bool {
    let src = origin(m, definitions, id);
    if src == 0 { return 0, false; }
    let n = m.node(src);
    if n.ty != types::u32_type || (n.tag != core::Tag.scalar && n.tag != core::Tag.associated) {
        return 0, false;
    }
    let op = scalarOperator(units, m, n);
    if op == core::Op.shift_right || op == core::Op.bit_and {
        return n.a, true;
    }
    if op == core::Op.div {
        let d, kd = sameConstU32(m, definitions, n.b);
        if kd && d >= 1 { return n.a, true; }
    }
    if op == core::Op.shift_left || op == core::Op.mul {
        var lhs = n.a;
        var scale: u32 = 0;
        var has_scale = false;
        if op == core::Op.shift_left {
            let k, kk = sameConstU32(m, definitions, n.b);
            if kk && k < 32 { scale = (1 as u32) << k; has_scale = true; }
        } else {
            let cb, kb = sameConstU32(m, definitions, n.b);
            if kb { scale = cb; has_scale = true; }
            else {
                let ca, ka = sameConstU32(m, definitions, n.a);
                if ka { lhs = n.b; scale = ca; has_scale = true; }
            }
        }
        if has_scale && scale > 0 {
            let inner = origin(m, definitions, lhs);
            if inner != 0 {
                let in_n = m.node(inner);
                if in_n.ty == types::u32_type && (in_n.tag == core::Tag.scalar || in_n.tag == core::Tag.associated) {
                    let iop = scalarOperator(units, m, in_n);
                    if iop == core::Op.shift_right {
                        let k, kk = sameConstU32(m, definitions, in_n.b);
                        if kk && k < 32 && scale <= ((1 as u32) << k) { return in_n.a, true; }
                    }
                    if iop == core::Op.div {
                        let d, kd = sameConstU32(m, definitions, in_n.b);
                        if kd && d >= scale { return in_n.a, true; }
                    }
                }
            }
        }
    }
    return 0, false;
}

// Extracts `(base, mult)` if `id` is `base * mult` for small constant `1 <= mult <= 64`,
// including repeated additions like `w + w` (`mult = 2`) and `w + w + w` (`mult = 3`).
recursive fn matchSmallMultiple(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32, depth: i64 = 0) -> u32, u32, bool {
    if id == 0 || depth > 4 { return 0, 0, false; }
    let src = origin(m, definitions, id);
    if src == 0 { return 0, 0, false; }
    let n = m.node(src);
    if n.ty == types::u32_type && (n.tag == core::Tag.scalar || n.tag == core::Tag.associated) {
        let op = scalarOperator(units, m, n);
        if op == core::Op.mul {
            let cb, kb = sameConstU32InUnits(units, m, definitions, n.b);
            if kb && cb >= 1 && cb <= 64 { return n.a, cb, true; }
            let ca, ka = sameConstU32InUnits(units, m, definitions, n.a);
            if ka && ca >= 1 && ca <= 64 { return n.b, ca, true; }
        }
        if op == core::Op.shift_left {
            let k, kk = sameConstU32InUnits(units, m, definitions, n.b);
            if kk && k <= 6 { return n.a, (1 as u32) << k, true; }
        }
        if op == core::Op.add {
            if sameTerm(units, m, definitions, n.a, n.b) { return n.a, 2, true; }
            let ba, ma, oka = matchSmallMultiple(units, m, definitions, n.a, depth + 1);
            let bb, mb, okb = matchSmallMultiple(units, m, definitions, n.b, depth + 1);
            if oka && okb && sameTerm(units, m, definitions, ba, bb) && ma + mb <= 64 {
                return ba, ma + mb, true;
            }
        }
    }
    return id, 1, true;
}

// Checks whether `base <= limit / d` or `base <= limit >> k` with divisor `>= mult`
// (guaranteeing `base * mult` does not wrap in U32 and `<= limit`).
fn baseDivBoundedBy(units: const Module[:], m: const Module&, definitions: const u32[:], base: u32, mult: u32, owner_binding: u32, facts: const Fact[:]) -> bool {
    if mult == 0 { return false; }
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let f = facts[fi];
        var rhs: u32 = 0;
        if (f.comparison == core::Op.less || f.comparison == core::Op.less_equal || f.comparison == core::Op.equal) &&
            sameTerm(units, m, definitions, f.left, base) {
            rhs = f.right;
        } else if (f.comparison == core::Op.greater || f.comparison == core::Op.greater_equal || f.comparison == core::Op.equal) &&
            sameTerm(units, m, definitions, f.right, base) {
            rhs = f.left;
        } else if f.loop_end != 0 && f.index != 0 && local(m, base) == f.index {
            rhs = f.loop_end;
        }
        if rhs == 0 { continue; }
        let rsrc = origin(m, definitions, rhs);
        if rsrc == 0 { continue; }
        let rn = m.node(rsrc);
        if rn.ty != types::u32_type || (rn.tag != core::Tag.scalar && rn.tag != core::Tag.associated) {
            continue;
        }
        let rop = scalarOperator(units, m, rn);
        var div_val: u32 = 0;
        if rop == core::Op.div {
            let d, kd = sameConstU32InUnits(units, m, definitions, rn.b);
            if kd && d >= mult { div_val = d; }
        } else if rop == core::Op.shift_right {
            let k, kk = sameConstU32InUnits(units, m, definitions, rn.b);
            if kk && k < 31 && ((1 as u32) << k) >= mult { div_val = (1 as u32) << k; }
        }
        if div_val == 0 { continue; }
        if owner_binding == 0 { return true; }
        let lo = lengthOwner(units, m, origin(m, definitions, rn.a));
        if lo != 0 && keepsLength(m, definitions, owner_binding, lo) { return true; }
    }
    return false;
}

recursive fn hasLeFact(units: const Module[:], m: const Module&, definitions: const u32[:], a: u32, b: u32, facts: const Fact[:], depth: i64 = 0) -> bool {
    if a == 0 || b == 0 || depth > 4 { return false; }
    if sameTerm(units, m, definitions, a, b) { return true; }
    let ca, ka = sameConstU32(m, definitions, a);
    if ka && ca == 0 { return true; }
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        if factProvesLe(units, m, definitions, facts[fi], a, b) { return true; }
    }
    let mx, my, is_min = matchMinExpr(units, m, definitions, a);
    if is_min && (hasLeFact(units, m, definitions, mx, b, facts, depth + 1) || hasLeFact(units, m, definitions, my, b, facts, depth + 1)) {
        return true;
    }
    let sb, is_shrink = matchShrinkOf(units, m, definitions, a);
    if is_shrink && hasLeFact(units, m, definitions, sb, b, facts, depth + 1) {
        return true;
    }
    let a_src = origin(m, definitions, a);
    if a_src != 0 {
        let an = m.node(a_src);
        if an.ty == types::u32_type && (an.tag == core::Tag.scalar || an.tag == core::Tag.associated) &&
            scalarOperator(units, m, an) == core::Op.sub {
            if hasLeFact(units, m, definitions, an.b, an.a, facts, depth + 1) &&
                hasLeFact(units, m, definitions, an.a, b, facts, depth + 1) {
                return true;
            }
        }
        // `add_a + add_c <= b` (non-wrapping) when `big - add_a >= add_c` (with `add_a <= big <= b`),
        // `add_a <= big - d` (`d >= add_c`, non-wrapping), or `add_a < big - d` (`d >= add_c - 1`).
        let add_a, add_c, is_add = matchAddConst(units, m, definitions, a_src);
        if is_add {
            var afi: i64 = facts.len;
            while afi > 0 {
                afi--;
                let cf = facts[afi];
                var lt_mid: u32 = 0;
                var le_mid: u32 = 0;
                if cf.comparison == core::Op.less && sameTerm(units, m, definitions, cf.left, add_a) {
                    lt_mid = cf.right;
                } else if cf.comparison == core::Op.greater && sameTerm(units, m, definitions, cf.right, add_a) {
                    lt_mid = cf.left;
                } else if cf.loop_end != 0 && cf.index != 0 && !cf.upper_only && local(m, add_a) == cf.index {
                    lt_mid = cf.loop_end;
                } else if cf.comparison == core::Op.less_equal && sameTerm(units, m, definitions, cf.left, add_a) {
                    le_mid = cf.right;
                } else if cf.comparison == core::Op.greater_equal && sameTerm(units, m, definitions, cf.right, add_a) {
                    le_mid = cf.left;
                } else if cf.comparison == core::Op.equal {
                    if sameTerm(units, m, definitions, cf.left, add_a) { le_mid = cf.right; }
                    else if sameTerm(units, m, definitions, cf.right, add_a) { le_mid = cf.left; }
                }
                if lt_mid != 0 {
                    // A scan can remember the exclusive end of its last
                    // matching row. i < end also rules out wrap at i + 1.
                    if add_c == 1 && sameTerm(units, m, definitions, lt_mid, b) { return true; }
                    let big, d, ok_sub = matchSubConstOrSat(units, m, definitions, lt_mid, facts);
                    if ok_sub && d >= add_c - 1 && hasLeFact(units, m, definitions, big, b, facts, depth + 1) {
                        return true;
                    }
                }
                if le_mid != 0 {
                    let big, d, ok_sub = matchSubConst(units, m, definitions, le_mid, facts);
                    if ok_sub && d >= add_c && hasLeFact(units, m, definitions, big, b, facts, depth + 1) {
                        return true;
                    }
                }
                var diff_node: u32 = 0;
                var diff_min: u64 = 0;
                if cf.comparison == core::Op.greater_equal {
                    let k, ok = sameConstU32(m, definitions, cf.right);
                    if ok { diff_node = cf.left; diff_min = k as u64; }
                } else if cf.comparison == core::Op.less_equal {
                    let k, ok = sameConstU32(m, definitions, cf.left);
                    if ok { diff_node = cf.right; diff_min = k as u64; }
                } else if cf.comparison == core::Op.greater {
                    let k, ok = sameConstU32(m, definitions, cf.right);
                    if ok { diff_node = cf.left; diff_min = (k as u64) + 1; }
                } else if cf.comparison == core::Op.less {
                    let k, ok = sameConstU32(m, definitions, cf.left);
                    if ok { diff_node = cf.right; diff_min = (k as u64) + 1; }
                } else if cf.comparison == core::Op.equal {
                    let kr, okr = sameConstU32(m, definitions, cf.right);
                    let kl, okl = sameConstU32(m, definitions, cf.left);
                    if okr { diff_node = cf.left; diff_min = kr as u64; }
                    else if okl { diff_node = cf.right; diff_min = kl as u64; }
                }
                if diff_node != 0 && diff_min >= (add_c as u64) {
                    let dsrc = origin(m, definitions, diff_node);
                    if dsrc != 0 {
                        let dn = m.node(dsrc);
                        if dn.ty == types::u32_type &&
                            (dn.tag == core::Tag.scalar || dn.tag == core::Tag.associated) &&
                            scalarOperator(units, m, dn) == core::Op.sub &&
                            sameTerm(units, m, definitions, dn.b, add_a) &&
                            hasLeFact(units, m, definitions, add_a, dn.a, facts, depth + 1) &&
                            hasLeFact(units, m, definitions, dn.a, b, facts, depth + 1) {
                            return true;
                        }
                    }
                }
            }
        }
    }
    let b_src = origin(m, definitions, b);
    if b_src != 0 {
        let bn = m.node(b_src);
        // `a <= (b_lhs - 1)` when `a < b_lhs` (non-wrapping because `b_lhs > a >= 0`).
        if bn.ty == types::u32_type && (bn.tag == core::Tag.scalar || bn.tag == core::Tag.associated) &&
            scalarOperator(units, m, bn) == core::Op.sub {
            let c1, k1 = sameConstU32(m, definitions, bn.b);
            if k1 && c1 == 1 && isStrictlyLessThanNode(units, m, definitions, a, bn.a, facts) {
                return true;
            }
        }
        // `a <= (if cond then t else e)` when `a <= t` under `cond` and `a <= e` under `!cond`.
        if bn.tag == core::Tag.if_value && depth < 2 && facts.len <= 64 {
            var tfacts: Fact[80] = [Fact {0, 0, ..}; 80];
            var tlen: i64 = 0;
            for f0 in facts { tfacts[tlen] = f0; tlen++; }
            var tadd: Fact[16] = [Fact {0, 0, ..}; 16];
            var tcnt: i64 = 0;
            collectGuardFacts(units, m, definitions, bn.a, true, tadd[..], tcnt);
            for ai in 0..tcnt { tfacts[tlen] = tadd[ai]; tlen++; }
            if hasLeFact(units, m, definitions, a, bn.b, tfacts[0..tlen], depth + 1) {
                var elen: i64 = 0;
                for f0 in facts { tfacts[elen] = f0; elen++; }
                var eadd: Fact[16] = [Fact {0, 0, ..}; 16];
                var ecnt: i64 = 0;
                collectGuardFacts(units, m, definitions, bn.a, false, eadd[..], ecnt);
                for ai in 0..ecnt { tfacts[elen] = eadd[ai]; elen++; }
                if hasLeFact(units, m, definitions, a, bn.c, tfacts[0..elen], depth + 1) {
                    return true;
                }
            }
        }
    }
    // `base * m1 <= base * m2` when `m1 <= m2` and `base * m2` cannot wrap.
    let ba, ma, oka = matchSmallMultiple(units, m, definitions, a);
    let bb, mb, okb = matchSmallMultiple(units, m, definitions, b);
    if oka && okb && ma <= mb && mb > 1 && sameTerm(units, m, definitions, ba, bb) {
        if baseDivBoundedBy(units, m, definitions, ba, mb, 0, facts) { return true; }
        var bmul: i64 = 64;
        let rbase = numberRange(units, m, definitions, ba, facts, [], bmul);
        if rbase.hi * (mb as u64) <= (0xffffffff as u64) { return true; }
    }
    // 1-hop transitivity: `a <= mid` and `mid <= b`
    if depth < 2 {
        fi = facts.len;
        while fi > 0 {
            fi--;
            let f = facts[fi];
            var mid: u32 = 0;
            if (f.comparison == core::Op.less || f.comparison == core::Op.less_equal || f.comparison == core::Op.equal) &&
                sameTerm(units, m, definitions, f.left, a) {
                mid = f.right;
            } else if (f.comparison == core::Op.greater || f.comparison == core::Op.greater_equal || f.comparison == core::Op.equal) &&
                sameTerm(units, m, definitions, f.right, a) {
                mid = f.left;
            } else if f.loop_end != 0 && f.index != 0 && local(m, a) == f.index {
                mid = f.loop_end;
            }
            if mid != 0 && !sameTerm(units, m, definitions, mid, a) && hasLeFact(units, m, definitions, mid, b, facts, depth + 1) {
                return true;
            }
        }
    }
    var budget: i64 = 64;
    let ra = numberRange(units, m, definitions, a, facts, [], budget);
    let rb = numberRange(units, m, definitions, b, facts, [], budget);
    return ra.hi <= rb.lo;
}

// Proves `other_b.length <= owner_binding.length` from a guard fact or checked invariant.
fn ownerLenLeFact(units: const Module[:], m: const Module&, definitions: const u32[:], other_b: u32, owner_binding: u32, facts: const Fact[:]) -> bool {
    if other_b == 0 || owner_binding == 0 { return false; }
    if keepsLength(m, definitions, owner_binding, other_b) { return true; }
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let f = facts[fi];
        if f.inv_unit != 0 && (f.inv_unit as i64) <= units.len {
            let du .= units[f.inv_unit - 1];
            if (f.inv_index as i64) < du.invariants.len {
                let inv = du.invariants[f.inv_index];
                if inv.rhs_op == 0 && inv.lhs_is_len && inv.rhs1_is_len && f.inv_lhs_b != 0 && f.inv_rhs1_b != 0 {
                    // lhs.length <= rhs1.length (cmp 1==, 3<, 4<=)
                    if (inv.cmp_op == 1 || inv.cmp_op == 3 || inv.cmp_op == 4) &&
                        keepsLength(m, definitions, other_b, f.inv_lhs_b) &&
                        keepsLength(m, definitions, owner_binding, f.inv_rhs1_b) {
                        return true;
                    }
                    // lhs.length >= rhs1.length (cmp 1==, 5>, 6>=)
                    if (inv.cmp_op == 1 || inv.cmp_op == 5 || inv.cmp_op == 6) &&
                        keepsLength(m, definitions, other_b, f.inv_rhs1_b) &&
                        keepsLength(m, definitions, owner_binding, f.inv_lhs_b) {
                        return true;
                    }
                }
            }
        }
        if f.grow_owner != 0 && f.grow_prev != 0 &&
            keepsLength(m, definitions, other_b, f.grow_prev) &&
            keepsLength(m, definitions, owner_binding, f.grow_owner) &&
            lastOwnerInvalidation(m, definitions, f.grow_owner, facts) < 0 &&
            lastOwnerInvalidation(m, definitions, f.grow_prev, facts) < 0 {
            return true;
        }
        if f.comparison == core::Op.less || f.comparison == core::Op.less_equal || f.comparison == core::Op.equal {
            let lo = lengthOwner(units, m, origin(m, definitions, f.left));
            let ro = lengthOwner(units, m, origin(m, definitions, f.right));
            if lo != 0 && ro != 0 && keepsLength(m, definitions, other_b, lo) && keepsLength(m, definitions, owner_binding, ro) {
                return true;
            }
        }
        if f.comparison == core::Op.greater || f.comparison == core::Op.greater_equal || f.comparison == core::Op.equal {
            let lo = lengthOwner(units, m, origin(m, definitions, f.left));
            let ro = lengthOwner(units, m, origin(m, definitions, f.right));
            if lo != 0 && ro != 0 && keepsLength(m, definitions, other_b, ro) && keepsLength(m, definitions, owner_binding, lo) {
                return true;
            }
        }
    }
    return false;
}

// Proves `val <= owner.length` for the current version of `owner`.
recursive fn hasLeOwnerLen(units: const Module[:], m: const Module&, definitions: const u32[:], owner_binding: u32, val: u32, facts: const Fact[:], depth: i64 = 0) -> bool {
    if owner_binding == 0 || val == 0 || depth > 4 { return false; }
    let cv, kv = sameConstU32(m, definitions, val);
    if kv && cv == 0 { return true; }
    let val_len_owner = lengthOwner(units, m, origin(m, definitions, val));
    if val_len_owner != 0 && ownerLenLeFact(units, m, definitions, val_len_owner, owner_binding, facts) { return true; }
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let current = facts[fi];
        if current.access_owner != 0 && local(m, val) != 0 &&
            local(m, val) == local(m, current.access_index) &&
            accessExtent(units, m, definitions, current.access_owner, owner_binding, facts) { return true; }
        if current.minimum_node != 0 && hasLeFact(units, m, definitions, val, current.minimum_node, facts) &&
            (keepsLength(m, definitions, owner_binding, current.minimum_owner) ||
             growsOrKeepsLength(units, m, definitions, owner_binding, current.minimum_owner)) { return true; }
        if current.owner != 0 && current.index != 0 && current.index == local(m, val) &&
            ownerLenLeFact(units, m, definitions, current.owner, owner_binding, facts) {
            return true;
        }
        if current.comparison == core::Op.less || current.comparison == core::Op.less_equal || current.comparison == core::Op.equal {
            let rhs_owner = lengthOwner(units, m, origin(m, definitions, current.right));
            if rhs_owner != 0 && ownerLenLeFact(units, m, definitions, rhs_owner, owner_binding, facts) &&
                sameTerm(units, m, definitions, current.left, val) {
                return true;
            }
        }
        if current.comparison == core::Op.greater || current.comparison == core::Op.greater_equal || current.comparison == core::Op.equal {
            let lhs_owner = lengthOwner(units, m, origin(m, definitions, current.left));
            if lhs_owner != 0 && ownerLenLeFact(units, m, definitions, lhs_owner, owner_binding, facts) &&
                sameTerm(units, m, definitions, current.right, val) {
                return true;
            }
        }
        if current.loop_end != 0 && current.index != 0 && local(m, val) == current.index &&
            hasLeOwnerLen(units, m, definitions, owner_binding, current.loop_end, facts, depth + 1) {
            return true;
        }
        if current.exact_len_owner != 0 && current.exact_len_start == 0 && current.exact_len_node != 0 &&
            keepsLength(m, definitions, owner_binding, current.exact_len_owner) {
            if sameTerm(units, m, definitions, val, current.exact_len_node) ||
                hasLeFact(units, m, definitions, val, current.exact_len_node, facts) {
                return true;
            }
        }
    }
    let mx, my, is_min = matchMinExpr(units, m, definitions, val);
    if is_min && (hasLeOwnerLen(units, m, definitions, owner_binding, mx, facts, depth + 1) ||
        hasLeOwnerLen(units, m, definitions, owner_binding, my, facts, depth + 1)) {
        return true;
    }
    let sb, is_shrink = matchShrinkOf(units, m, definitions, val);
    if is_shrink && hasLeOwnerLen(units, m, definitions, owner_binding, sb, facts, depth + 1) {
        return true;
    }
    let vsrc = origin(m, definitions, val);
    if vsrc != 0 {
        let vn = m.node(vsrc);
        if vn.ty == types::u32_type && (vn.tag == core::Tag.scalar || vn.tag == core::Tag.associated) &&
            scalarOperator(units, m, vn) == core::Op.sub {
            if hasLeFact(units, m, definitions, vn.b, vn.a, facts, depth + 1) &&
                hasLeOwnerLen(units, m, definitions, owner_binding, vn.a, facts, depth + 1) {
                return true;
            }
        }
        // `a + min(k, bound - a)` with `a <= bound <= owner.length` guarantees non-wrapping `<= owner.length`.
        if vn.ty == types::u32_type && (vn.tag == core::Tag.scalar || vn.tag == core::Tag.associated) &&
            scalarOperator(units, m, vn) == core::Op.add {
            for pair in [[vn.a, vn.b], [vn.b, vn.a]] {
                let start_n = pair[0];
                let add_n = pair[1];
                let ma, mb, is_min2 = matchMinExpr(units, m, definitions, add_n);
                if !is_min2 { continue; }
                for part in [ma, mb] {
                    let pn = m.node(origin(m, definitions, part));
                    if (pn.tag == core::Tag.scalar || pn.tag == core::Tag.associated) &&
                        scalarOperator(units, m, pn) == core::Op.sub &&
                        sameTerm(units, m, definitions, start_n, pn.b) &&
                        hasLeOwnerLen(units, m, definitions, owner_binding, pn.a, facts, depth + 1) {
                        let bound_owner = lengthOwner(units, m, origin(m, definitions, pn.a));
                        if hasLeFact(units, m, definitions, start_n, pn.a, facts, depth + 1) ||
                            (bound_owner != 0 && hasLeOwnerLen(units, m, definitions, bound_owner, start_n, facts, depth + 1)) {
                            return true;
                        }
                    }
                }
            }
        }
        if vn.tag == core::Tag.if_value && depth < 2 && facts.len <= 64 {
            var tfacts: Fact[80] = [Fact {0, 0, ..}; 80];
            var tlen: i64 = 0;
            for f0 in facts { tfacts[tlen] = f0; tlen++; }
            var tadd: Fact[16] = [Fact {0, 0, ..}; 16];
            var tcnt: i64 = 0;
            collectGuardFacts(units, m, definitions, vn.a, true, tadd[..], tcnt);
            for ai in 0..tcnt { tfacts[tlen] = tadd[ai]; tlen++; }
            if hasLeOwnerLen(units, m, definitions, owner_binding, vn.b, tfacts[0..tlen], depth + 1) {
                var elen: i64 = 0;
                for f0 in facts { tfacts[elen] = f0; elen++; }
                var eadd: Fact[16] = [Fact {0, 0, ..}; 16];
                var ecnt: i64 = 0;
                collectGuardFacts(units, m, definitions, vn.a, false, eadd[..], ecnt);
                for ai in 0..ecnt { tfacts[elen] = eadd[ai]; elen++; }
                if hasLeOwnerLen(units, m, definitions, owner_binding, vn.c, tfacts[0..elen], depth + 1) {
                    return true;
                }
            }
        }
    }
    let bm, mult, okm = matchSmallMultiple(units, m, definitions, val);
    if okm && mult >= 1 && baseDivBoundedBy(units, m, definitions, bm, mult, owner_binding, facts) {
        return true;
    }
    return false;
}

// Extracts `(big, c)` if `node` is non-wrapping `big - c` (constant `c > 0`, `big >= c`).
fn matchSubConst(units: const Module[:], m: const Module&, definitions: const u32[:], node_id: u32, facts: const Fact[:]) -> u32, u32, bool {
    let src = origin(m, definitions, node_id);
    if src == 0 { return 0, 0, false; }
    let n = m.node(src);
    if n.ty != types::u32_type || (n.tag != core::Tag.scalar && n.tag != core::Tag.associated) { return 0, 0, false; }
    if scalarOperator(units, m, n) != core::Op.sub { return 0, 0, false; }
    let c, kc = sameConstU32(m, definitions, n.b);
    if !kc || c == 0 { return 0, 0, false; }
    var budget: i64 = 64;
    let ra = numberRange(units, m, definitions, n.a, facts, [], budget);
    if ra.lo >= (c as u64) { return n.a, c, true; }
    if bindingAtLeastConst(m, definitions, local(m, n.a), c, facts) { return n.a, c, true; }
    return 0, 0, false;
}

// Extracts `(big, c)` if `node` is non-wrapping `big - c` (constant `c > 0`, `big >= c`),
// OR saturating `if big >= c then big - c else 0` / `if big > c - 1 then big - c else 0`
// (valid when `node` is used as a strict unsigned upper bound `x < node`, which implies `node > 0`).
fn matchSubConstOrSat(units: const Module[:], m: const Module&, definitions: const u32[:], node_id: u32, facts: const Fact[:]) -> u32, u32, bool {
    let big0, c0, ok0 = matchSubConst(units, m, definitions, node_id, facts);
    if ok0 { return big0, c0, true; }
    let src = origin(m, definitions, node_id);
    if src == 0 { return 0, 0, false; }
    let n = m.node(src);
    if n.tag != core::Tag.if_value || n.ty != types::u32_type { return 0, 0, false; }
    let zc, zk = sameConstU32(m, definitions, n.c);
    if !zk || zc != 0 { return 0, 0, false; }
    let tsrc = origin(m, definitions, n.b);
    if tsrc == 0 { return 0, 0, false; }
    let tn = m.node(tsrc);
    if tn.ty != types::u32_type || (tn.tag != core::Tag.scalar && tn.tag != core::Tag.associated) {
        return 0, 0, false;
    }
    if scalarOperator(units, m, tn) != core::Op.sub { return 0, 0, false; }
    let c, kc = sameConstU32(m, definitions, tn.b);
    if !kc || c == 0 { return 0, 0, false; }
    let cn = m.node(n.a);
    if cn.tag != core::Tag.scalar && cn.tag != core::Tag.associated { return 0, 0, false; }
    let cop = scalarOperator(units, m, cn);
    if cop == core::Op.greater_equal && sameTerm(units, m, definitions, cn.a, tn.a) {
        let kc2, ok2 = sameConstU32(m, definitions, cn.b);
        if ok2 && kc2 >= c { return tn.a, c, true; }
    }
    if cop == core::Op.greater && sameTerm(units, m, definitions, cn.a, tn.a) {
        let kc2, ok2 = sameConstU32(m, definitions, cn.b);
        if ok2 && kc2 + 1 >= c { return tn.a, c, true; }
    }
    if cop == core::Op.less_equal && sameTerm(units, m, definitions, cn.b, tn.a) {
        let kc2, ok2 = sameConstU32(m, definitions, cn.a);
        if ok2 && kc2 >= c { return tn.a, c, true; }
    }
    if cop == core::Op.less && sameTerm(units, m, definitions, cn.b, tn.a) {
        let kc2, ok2 = sameConstU32(m, definitions, cn.a);
        if ok2 && kc2 + 1 >= c { return tn.a, c, true; }
    }
    return 0, 0, false;
}

// Extracts `(big, c)` if `node` is `big + c` (or `c + big`) with constant `c > 0`.
fn matchAddConst(units: const Module[:], m: const Module&, definitions: const u32[:], node_id: u32) -> u32, u32, bool {
    let src = origin(m, definitions, node_id);
    if src == 0 { return 0, 0, false; }
    let n = m.node(src);
    if n.ty != types::u32_type || (n.tag != core::Tag.scalar && n.tag != core::Tag.associated) { return 0, 0, false; }
    if scalarOperator(units, m, n) != core::Op.add { return 0, 0, false; }
    let cb, kb = sameConstU32(m, definitions, n.b);
    if kb && cb > 0 { return n.a, cb, true; }
    let ca, ka = sameConstU32(m, definitions, n.a);
    if ka && ca > 0 { return n.b, ca, true; }
    return 0, 0, false;
}

// Strips `+ 0` or `0 +` from a `U32` addition expression.
fn stripAddZero(units: const Module[:], m: const Module&, definitions: const u32[:], node_id: u32) -> u32 {
    let src = origin(m, definitions, node_id);
    if src == 0 { return node_id; }
    let n = m.node(src);
    if n.ty != types::u32_type || (n.tag != core::Tag.scalar && n.tag != core::Tag.associated) { return node_id; }
    if scalarOperator(units, m, n) != core::Op.add { return node_id; }
    let cb, kb = sameConstU32(m, definitions, n.b);
    if kb && cb == 0 { return n.a; }
    let ca, ka = sameConstU32(m, definitions, n.a);
    if ka && ca == 0 { return n.b; }
    return node_id;
}

// Proves non-wrapping `start_b + end_node * stride <= limit` in U32.
// `start_b == 0` represents constant 0; nonzero `start_b` is a binding ID
// whose value may be a constant or an outgoing cursor bound (`upper_only`).
recursive fn cursorExprFits(units: const Module[:], m: const Module&, definitions: const u32[:],
    start_b: u32, end_node: u32, stride: u32, limit: u32, facts: const Fact[:], depth: i64) -> bool {
    if depth > 4 || stride == 0 || end_node == 0 || limit == 0 { return false; }
    if start_b == 0 {
        if stride == 1 && sameTerm(units, m, definitions, end_node, limit) { return true; }
        let factor, scale, product = matchConstScaledFactor(units, m, definitions, limit);
        if product && (stride as u64) == scale && sameTerm(units, m, definitions, factor, end_node) { return true; }
    }
    let lsrc = origin(m, definitions, limit);
    if lsrc == 0 { return false; }
    let ln = m.node(lsrc);
    if ln.ty != types::u32_type || (ln.tag != core::Tag.scalar && ln.tag != core::Tag.associated) ||
        scalarOperator(units, m, ln) != core::Op.add { return false; }
    var rbud: i64 = 64;
    let ra = numberRange(units, m, definitions, ln.a, facts, [], rbud);
    let rb = numberRange(units, m, definitions, ln.b, facts, [], rbud);
    if ra.hi > 0xffffffff || rb.hi > 0xffffffff - ra.hi { return false; }
    if cursorExprFits(units, m, definitions, start_b, end_node, stride, ln.a, facts, depth + 1) ||
        cursorExprFits(units, m, definitions, start_b, end_node, stride, ln.b, facts, depth + 1) { return true; }
    for pair in [[ln.a, ln.b], [ln.b, ln.a]] {
        let first_part = pair[0];
        let second_part = pair[1];
        var end_matches = stride == 1 && sameTerm(units, m, definitions, end_node, second_part);
        if !end_matches {
            let f2, s2, p2 = matchConstScaledFactor(units, m, definitions, second_part);
            end_matches = p2 && (stride as u64) == s2 && sameTerm(units, m, definitions, f2, end_node);
        }
        if !end_matches { continue; }
        var fits_start = start_b == 0 || local(m, first_part) == start_b;
        if !fits_start && (start_b as i64) < definitions.len && definitions[start_b] != 0 {
            let sdef = definitions[start_b];
            if local(m, sdef) != 0 && sameTerm(units, m, definitions, sdef, first_part) {
                fits_start = true;
            } else {
                let cs, ks = sameConstU32(m, definitions, sdef);
                let ct, kt = sameConstU32(m, definitions, first_part);
                if ks && kt && cs <= ct { fits_start = true; }
            }
        }
        if !fits_start && start_b != 0 {
            for &pf in facts {
                if pf.cursor_binding == start_b && pf.upper_only && pf.cursor_stride > 0 && pf.cursor_end != 0 &&
                    cursorExprFits(units, m, definitions, pf.cursor_start, pf.cursor_end, pf.cursor_stride, first_part, facts, depth + 1) {
                    fits_start = true;
                    break;
                }
            }
        }
        if fits_start { return true; }
    }
    return false;
}

fn cursorWithinLimit(units: const Module[:], m: const Module&, definitions: const u32[:],
    expr: u32, limit: u32, facts: const Fact[:]) -> bool {
    let base, lane, added = matchAddConst(units, m, definitions, expr);
    let cursor = local(m, if added { base } else { expr });
    if cursor == 0 { return false; }
    for &f in facts {
        if f.cursor_binding == cursor && !f.upper_only && f.cursor_stride > 0 && lane < f.cursor_stride &&
            cursorExprFits(units, m, definitions, f.cursor_start, f.cursor_end, f.cursor_stride, limit, facts, 0) {
            return true;
        }
    }
    return false;
}

// Proves mathematically non-wrapping `expr < limit` in U32.
recursive fn isStrictlyLessThanNode(units: const Module[:], m: const Module&, definitions: const u32[:], expr: u32, limit: u32, facts: const Fact[:], depth: i64 = 0) -> bool {
    if expr == 0 || limit == 0 || depth > 6 { return false; }

    // A scaled cursor is valid only for the matching product/sum. Never
    // publish it as an ordinary bound by the unscaled iteration count.
    if depth == 0 && cursorWithinLimit(units, m, definitions, expr, limit, facts) {
        return true;
    }
    // 1. Direct fact `expr < limit`, or `expr <= limit` combined with `expr != limit`
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        if factProvesLt(units, m, definitions, facts[fi], expr, limit) { return true; }
    }
    var has_neq = false;
    for &f in facts {
        if f.comparison == core::Op.not_equal &&
            ((sameTerm(units, m, definitions, f.left, expr) && sameTerm(units, m, definitions, f.right, limit)) ||
             (sameTerm(units, m, definitions, f.right, expr) && sameTerm(units, m, definitions, f.left, limit))) {
            has_neq = true;
            break;
        }
    }
    if has_neq && hasLeFact(units, m, definitions, expr, limit, facts) { return true; }

    // 2. One-hop transitivity: `expr < mid` and `mid <= limit` (or `mid = limit - c` non-wrapping)
    fi = facts.len;
    while fi > 0 {
        fi--;
        let current = facts[fi];
        var mid: u32 = 0;
        if current.comparison == core::Op.less && sameTerm(units, m, definitions, current.left, expr) {
            mid = current.right;
        } else if current.comparison == core::Op.greater && sameTerm(units, m, definitions, current.right, expr) {
            mid = current.left;
        } else if current.loop_end != 0 && current.index != 0 && !current.upper_only && local(m, expr) == current.index {
            mid = current.loop_end;
        }
        if mid != 0 {
            if hasLeFact(units, m, definitions, mid, limit, facts) { return true; }
            let big, c, ok_sub = matchSubConstOrSat(units, m, definitions, mid, facts);
            if ok_sub && c > 0 && (sameTerm(units, m, definitions, big, limit) || hasLeFact(units, m, definitions, big, limit, facts)) {
                return true;
            }
        }
    }

    // 3. `expr` is non-wrapping `a - c`:
    //    - `a < limit` implies `a - c < limit`
    //    - `limit = big - c` (non-wrapping) and `a < big` implies `a - c < big - c == limit`
    let sub_a, sub_c, is_sub = matchSubConst(units, m, definitions, expr, facts);
    if is_sub {
        if isStrictlyLessThanNode(units, m, definitions, sub_a, limit, facts, depth + 1) { return true; }
        if sub_c >= 1 && hasLeFact(units, m, definitions, sub_a, limit, facts) { return true; }
        let lim_big, lim_c, lim_is_sub = matchSubConst(units, m, definitions, limit, facts);
        if lim_is_sub && sub_c >= lim_c && isStrictlyLessThanNode(units, m, definitions, sub_a, lim_big, facts, depth + 1) {
            return true;
        }
    }

    // 4. `expr` is `a + c` (constant `c > 0`):
    //    - If `a < mid` where `mid = limit - d` (non-wrapping, `d >= c`), then `a + c <= limit - 1 < limit` (no wrap!)
    //    - If `limit = big + d` (non-wrapping, `d >= c`) and `a < big`, then `a + c < big + d == limit` (no wrap!)
    let add_a, add_c, is_add = matchAddConst(units, m, definitions, expr);
    if is_add {
        fi = facts.len;
        while fi > 0 {
            fi--;
            let current = facts[fi];
            var mid: u32 = 0;
            if current.comparison == core::Op.less && sameTerm(units, m, definitions, current.left, add_a) {
                mid = current.right;
            } else if current.comparison == core::Op.greater && sameTerm(units, m, definitions, current.right, add_a) {
                mid = current.left;
            } else if current.loop_end != 0 && current.index != 0 && !current.upper_only && local(m, add_a) == current.index {
                mid = current.loop_end;
            }
            if mid != 0 {
                let big, d, ok_sub = matchSubConstOrSat(units, m, definitions, mid, facts);
                if ok_sub && d >= add_c && (sameTerm(units, m, definitions, big, limit) || hasLeFact(units, m, definitions, big, limit, facts)) {
                    return true;
                }
            }
        }
        let lim_big, lim_d, lim_is_add = matchAddConst(units, m, definitions, limit);
        if lim_is_add && lim_d >= add_c {
            var budget: i64 = 64;
            let rbig = numberRange(units, m, definitions, lim_big, facts, [], budget);
            if rbig.hi <= (0xffffffff as u64) - (lim_d as u64) &&
                isStrictlyLessThanNode(units, m, definitions, add_a, lim_big, facts, depth + 1) {
                return true;
            }
        }
    }

    // 5. Mask or modulo against `limit`
    let src = origin(m, definitions, expr);
    if src != 0 {
        let sn = m.node(src);
        if sn.ty == types::u32_type && (sn.tag == core::Tag.scalar || sn.tag == core::Tag.associated) {
            let op = scalarOperator(units, m, sn);
            // Variable reverse subtraction: `a - k < a` (non-wrapping) when `1 <= k <= a`.
            if op == core::Op.sub {
                var bk: i64 = 48;
                let rk = numberRange(units, m, definitions, sn.b, facts, [], bk);
                if rk.lo >= 1 && (hasLeFact(units, m, definitions, sn.b, sn.a, facts) ||
                    isStrictlyLessThanNode(units, m, definitions, sn.b, sn.a, facts, depth + 1)) {
                    if sameTerm(units, m, definitions, sn.a, limit) ||
                        hasLeFact(units, m, definitions, sn.a, limit, facts) ||
                        isStrictlyLessThanNode(units, m, definitions, sn.a, limit, facts, depth + 1) {
                        return true;
                    }
                }
            }
            // The checked subtraction is essential: a wrapped zero - 1
            // divided by two is still a very large unsigned index.
            if op == core::Op.div || op == core::Op.shift_right {
                let parent = heapParentInput(units, m, definitions, sn, facts);
                if parent != 0 && (sameTerm(units, m, definitions, parent, limit) ||
                    hasLeFact(units, m, definitions, parent, limit, facts) ||
                    isStrictlyLessThanNode(units, m, definitions, parent, limit, facts, depth + 1)) { return true; }
            }
            // Unsigned wrap can only reduce the mathematical numerator.
            // This proves the upper half-bound, never a lower bound.
            if op == core::Op.div || op == core::Op.shift_right {
                let d, fixed = sameConstU32(m, definitions, sn.b);
                let sum = m.node(origin(m, definitions, sn.a));
                if fixed && ((op == core::Op.div && d == 2) || (op == core::Op.shift_right && d == 1)) &&
                    sum.ty == types::u32_type && scalarOperator(units, m, sum) == core::Op.add {
                    for side in 0..2 {
                        let lo = if side == 0 { sum.a } else { sum.b };
                        let hi = if side == 0 { sum.b } else { sum.a };
                        if hasLeFact(units, m, definitions, hi, limit, facts) &&
                            isStrictlyLessThanNode(units, m, definitions, lo, hi, facts, depth + 1) { return true; }
                    }
                }
            }
            // Midpoint: if `a < b` (unsigned), then `a + ((b - a) >> k) < b` (for `k >= 1`)
            // and `a + ((b - a) / d) < b` (for `d >= 2`) without wraparound.
            if op == core::Op.add {
                for side in 0..2 {
                    let lo_cand = if side == 0 { sn.a } else { sn.b };
                    let half_cand = origin(m, definitions, if side == 0 { sn.b } else { sn.a });
                    let hn = m.node(half_cand);
                    if hn.ty == types::u32_type && (hn.tag == core::Tag.scalar || hn.tag == core::Tag.associated) {
                        let hop = scalarOperator(units, m, hn);
                        let hk, hkk = sameConstU32(m, definitions, hn.b);
                        let shrinks = (hop == core::Op.shift_right && hkk && hk >= 1 && hk < 32) || (hop == core::Op.div && hkk && hk >= 2);
                        if shrinks {
                            let dsrc = origin(m, definitions, hn.a);
                            let dn = m.node(dsrc);
                            if dn.ty == types::u32_type &&
                                (dn.tag == core::Tag.scalar || dn.tag == core::Tag.associated) &&
                                scalarOperator(units, m, dn) == core::Op.sub &&
                                sameTerm(units, m, definitions, dn.b, lo_cand) &&
                                isStrictlyLessThanNode(units, m, definitions, lo_cand, dn.a, facts, depth + 1) &&
                                hasLeFact(units, m, definitions, dn.a, limit, facts) {
                                return true;
                            }
                        }
                    }
                }
            }
            // Scaled row + column bound from divided upper bound:
            // `r <= (big - d) / k` (non-wrapping `d >= c + 1`) with `big <= limit` proves `r * k + c < limit` without overflow.
            if op == core::Op.add || op == core::Op.mul {
                let sc_base, sc_c, sc_is_add = matchAddConst(units, m, definitions, src);
                let sc_prod = if sc_is_add { sc_base } else { src };
                let sc_col: u32 = if sc_is_add { sc_c } else { 0 };
                if sc_col < 0xffffffff {
                    let sc_row, sc_k, sc_okm = matchSmallMultiple(units, m, definitions, sc_prod);
                    if sc_okm && sc_k >= 2 {
                        var sfi: i64 = facts.len;
                        while sfi > 0 {
                            sfi--;
                            let sf = facts[sfi];
                            var rhs_div: u32 = 0;
                            if (sf.comparison == core::Op.less_equal || sf.comparison == core::Op.equal) &&
                                sameTerm(units, m, definitions, sf.left, sc_row) {
                                rhs_div = sf.right;
                            } else if (sf.comparison == core::Op.greater_equal || sf.comparison == core::Op.equal) &&
                                sameTerm(units, m, definitions, sf.right, sc_row) {
                                rhs_div = sf.left;
                            }
                            if rhs_div == 0 { continue; }
                            let rdn = m.node(origin(m, definitions, rhs_div));
                            if rdn.ty != types::u32_type || (rdn.tag != core::Tag.scalar && rdn.tag != core::Tag.associated) { continue; }
                            let rdop = scalarOperator(units, m, rdn);
                            let rdk, rdk_ok = sameConstU32(m, definitions, rdn.b);
                            let matches_k = (rdop == core::Op.div && rdk_ok && rdk == sc_k) ||
                                (rdop == core::Op.shift_right && rdk_ok && rdk > 0 && rdk < 16 && ((1 as u32) << rdk) == sc_k);
                            if !matches_k { continue; }
                            let dbig, dd, ok_d = matchSubConst(units, m, definitions, rdn.a, facts);
                            if ok_d && dd >= sc_col + 1 &&
                                (sameTerm(units, m, definitions, dbig, limit) || hasLeFact(units, m, definitions, dbig, limit, facts)) {
                                return true;
                            }
                        }
                    }
                }
            }
            if op == core::Op.div {
                var bd: i64 = 64;
                if numberRange(units, m, definitions, sn.b, facts, [], bd).lo >= 1 &&
                    isStrictlyLessThanNode(units, m, definitions, sn.a, limit, facts, depth + 1) {
                    return true;
                }
            }
            if op == core::Op.rem && sameTerm(units, m, definitions, sn.b, limit) { return true; }
            if op == core::Op.bit_and {
                let ma, mc, oka = matchSubConst(units, m, definitions, sn.a, facts);
                if oka && mc > 0 && sameTerm(units, m, definitions, ma, limit) { return true; }
                let mb, md, okb = matchSubConst(units, m, definitions, sn.b, facts);
                if okb && md > 0 && sameTerm(units, m, definitions, mb, limit) { return true; }
            }
            // Shift-right: unsigned `a >> s <= a < limit`, and for `0 < k < 32`, `a < (limit << k)` unconditionally implies `(a >> k) < limit`.
            if op == core::Op.shift_right {
                if isStrictlyLessThanNode(units, m, definitions, sn.a, limit, facts, depth + 1) {
                    return true;
                }
                let k, kk = sameConstU32(m, definitions, sn.b);
                if kk && k > 0 && k < 32 {
                    var cfi: i64 = facts.len;
                    while cfi > 0 {
                        cfi--;
                        let cf = facts[cfi];
                        if cf.comparison == core::Op.equal {
                            for side in 0..2 {
                                let shl_cand = origin(m, definitions, if side == 0 { cf.left } else { cf.right });
                                let big_cand = if side == 0 { cf.right } else { cf.left };
                                let shn = m.node(shl_cand);
                                if shn.ty == types::u32_type &&
                                    (shn.tag == core::Tag.scalar || shn.tag == core::Tag.associated) &&
                                    scalarOperator(units, m, shn) == core::Op.shift_left {
                                    let sk, skk = sameConstU32(m, definitions, shn.b);
                                    if skk && sk == k && sameTerm(units, m, definitions, shn.a, limit) &&
                                        isStrictlyLessThanNode(units, m, definitions, sn.a, big_cand, facts, depth + 1) {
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

    // 6. Interval check `expr.hi < limit.lo`
    var budget: i64 = 64;
    let re = numberRange(units, m, definitions, expr, facts, [], budget);
    let rl = numberRange(units, m, definitions, limit, facts, [], budget);
    if re.hi < rl.lo { return true; }
    // Direct `limit - c < limit` when `c > 0` and `limit >= c` (non-underflowing subtraction).
    let asrc = origin(m, definitions, expr);
    if asrc != 0 {
        let an = m.node(asrc);
        if an.ty == types::u32_type && (an.tag == core::Tag.scalar || an.tag == core::Tag.associated) &&
            scalarOperator(units, m, an) == core::Op.sub {
            let c, kc = sameConstU32(m, definitions, an.b);
            if kc && c > 0 && sameTerm(units, m, definitions, an.a, limit) {
                if bindingAtLeastConst(m, definitions, local(m, an.a), c, facts) { return true; }
                var br: i64 = 64;
                let ra = numberRange(units, m, definitions, an.a, facts, [], br);
                if ra.lo >= (c as u64) { return true; }
            }
        }
    }
    return false;
}

// Proves `offset + extra_c < limit` (non-wrapping).
fn offsetWithinLimit(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    offset_node: u32,
    extra_c: u32,
    limit_node: u32,
    facts: const Fact[:],
) -> bool {
    if extra_c == 0 {
        return isStrictlyLessThanNode(units, m, definitions, offset_node, limit_node, facts);
    }
    // The span already fits. Check the lane offset in widened arithmetic,
    // before considering guards expressed as subtractions from the limit.
    var budget: i64 = 64;
    let offset = numberRange(units, m, definitions, offset_node, facts, [], budget);
    let limit = numberRange(units, m, definitions, limit_node, facts, [], budget);
    if offset.hi <= 0xffffffff && limit.lo <= 0xffffffff &&
        offset.hi + (extra_c as u64) < limit.lo { return true; }
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let f2 = facts[fi];
        var mid: u32 = 0;
        if f2.comparison == core::Op.less && sameTerm(units, m, definitions, f2.left, offset_node) {
            mid = f2.right;
        } else if f2.comparison == core::Op.greater && sameTerm(units, m, definitions, f2.right, offset_node) {
            mid = f2.left;
        } else if f2.loop_end != 0 && f2.index != 0 && !f2.upper_only && local(m, offset_node) == f2.index {
            mid = f2.loop_end;
        }
        if mid != 0 {
            let big, d, ok_sub = matchSubConstOrSat(units, m, definitions, mid, facts);
            if ok_sub && d >= extra_c && (sameTerm(units, m, definitions, big, limit_node) || hasLeFact(units, m, definitions, big, limit_node, facts)) {
                return true;
            }
        }
    }
    return false;
}

// Proves that `base + offset` (and optionally `+ extra_c`) is a non-wrapping index `< owner.length`
// using a dominating span guard established before the access/loop:
//   Form A: `base <= owner.length` AND `limit <= owner.length - base` (overflow-free subtraction)
//   Form B: `end = base + limit`, `base <= end` (or `limit <= end`, non-wrapping), AND `end <= owner.length`
fn hasSpanForOffset(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    owner_binding: u32,
    base_node: u32,
    offset_node: u32,
    extra_c: u32,
    facts: const Fact[:],
) -> bool {
    if owner_binding == 0 || base_node == 0 || offset_node == 0 { return false; }

    let base_ok = hasLeOwnerLen(units, m, definitions, owner_binding, base_node, facts);
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let current = facts[fi];
        if current.span_owner != 0 && lastOwnerInvalidation(m, definitions, current.span_owner, facts) < 0 &&
            growsOrKeepsLength(units, m, definitions, owner_binding, current.span_owner) &&
            sameTerm(units, m, definitions, current.span_start, base_node) &&
            offsetWithinLimit(units, m, definitions, offset_node, extra_c, current.span_len, facts) {
            return true;
        }
        if current.comparison != core::Op.none {
            let op = current.comparison;
            var lo_side: u32 = 0;
            var hi_side: u32 = 0;
            if op == core::Op.less || op == core::Op.less_equal || op == core::Op.equal {
                lo_side = current.left;
                hi_side = current.right;
            } else if op == core::Op.greater || op == core::Op.greater_equal {
                lo_side = current.right;
                hi_side = current.left;
            }
            if lo_side != 0 && hi_side != 0 {
                // Form A: `limit <= owner.length - base` (with `base <= owner.length`)
                if base_ok {
                    let hi_src = origin(m, definitions, hi_side);
                    let hn = m.node(hi_src);
                    if hn.ty == types::u32_type &&
                        (hn.tag == core::Tag.scalar || hn.tag == core::Tag.associated) &&
                        scalarOperator(units, m, hn) == core::Op.sub {
                        let sub_owner = lengthOwner(units, m, origin(m, definitions, hn.a));
                        if sub_owner != 0 && keepsLength(m, definitions, owner_binding, sub_owner) &&
                            sameTerm(units, m, definitions, hn.b, base_node) {
                            // A strict comparison can bound the offset itself.
                            if extra_c == 0 && (op == core::Op.less || op == core::Op.greater) &&
                                sameTerm(units, m, definitions, offset_node, lo_side) { return true; }
                            if offsetWithinLimit(units, m, definitions, offset_node, extra_c, lo_side, facts) {
                                return true;
                            }
                        }
                    }
                }

                // Form B: `end <= owner.length` where `end = base + limit` (or `limit + base`) and non-wrapping
                let hi_owner = lengthOwner(units, m, origin(m, definitions, hi_side));
                if hi_owner != 0 && keepsLength(m, definitions, owner_binding, hi_owner) {
                    let lo_src = origin(m, definitions, lo_side);
                    let ln = m.node(lo_src);
                    if ln.ty == types::u32_type &&
                        (ln.tag == core::Tag.scalar || ln.tag == core::Tag.associated) &&
                        scalarOperator(units, m, ln) == core::Op.add {
                        var limit_node: u32 = 0;
                        if sameTerm(units, m, definitions, ln.a, base_node) {
                            limit_node = ln.b;
                        } else if sameTerm(units, m, definitions, ln.b, base_node) {
                            limit_node = ln.a;
                        }
                        if limit_node != 0 {
                            var no_wrap = hasLeFact(units, m, definitions, base_node, lo_side, facts) ||
                                hasLeFact(units, m, definitions, limit_node, lo_side, facts);
                            if !no_wrap {
                                var budget: i64 = 64;
                                let rb = numberRange(units, m, definitions, base_node, facts, [], budget);
                                let rl = numberRange(units, m, definitions, limit_node, facts, [], budget);
                                no_wrap = rb.hi <= (0xffffffff as u64) - rl.hi;
                            }
                            if no_wrap && offsetWithinLimit(units, m, definitions, offset_node, extra_c, limit_node, facts) {
                                return true;
                            }
                        }
                    }
                }
                // Form C: `end <= owner.length` and `base <= end`, with `offset < limit` where `limit = end - base`.
                if hi_owner != 0 && keepsLength(m, definitions, owner_binding, hi_owner) &&
                    hasLeFact(units, m, definitions, base_node, lo_side, facts) {
                    var cfi: i64 = facts.len;
                    while cfi > 0 {
                        cfi--;
                        let cf = facts[cfi];
                        var cand_lim: u32 = 0;
                        if cf.loop_end != 0 && cf.index != 0 && !cf.upper_only && local(m, offset_node) == cf.index {
                            cand_lim = cf.loop_end;
                        } else if cf.comparison == core::Op.less && sameTerm(units, m, definitions, cf.left, offset_node) {
                            cand_lim = cf.right;
                        } else if cf.comparison == core::Op.greater && sameTerm(units, m, definitions, cf.right, offset_node) {
                            cand_lim = cf.left;
                        }
                        if cand_lim != 0 {
                            let lsrc = origin(m, definitions, cand_lim);
                            let lnd = m.node(lsrc);
                            if lnd.ty == types::u32_type &&
                                (lnd.tag == core::Tag.scalar || lnd.tag == core::Tag.associated) &&
                                scalarOperator(units, m, lnd) == core::Op.sub &&
                                sameTerm(units, m, definitions, lnd.a, lo_side) &&
                                sameTerm(units, m, definitions, lnd.b, base_node) &&
                                extra_c == 0 {
                                return true;
                            }
                        }
                    }
                }
            }
        }
    }
    return false;
}

// Proves `owner[index]` through span guards (`base + offset`, `(base + offset) + c`, `(base + offset) - c`)
// or multi-owner length relations (`other.length <= owner.length`).
fn provenSpan(units: const Module[:], m: const Module&, definitions: const u32[:], owner_node: u32, index_node: u32, facts: const Fact[:]) -> bool {
    let owner_binding = local(m, owner_node);
    if owner_binding == 0 || index_node == 0 { return false; }

    // 1. Multi-owner length transfer: if `other.length <= owner.length` and `index < other.length`
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let current = facts[fi];
        if current.span_owner != 0 && growsOrKeepsLength(units, m, definitions, owner_binding, current.span_owner) {
            // A literal index need not be written as start + offset.
            let index, known_index = sameConstU32(m, definitions, index_node);
            let start, known_start = sameConstU32(m, definitions, current.span_start);
            if known_index && known_start {
                let count, known_count = sameConstU32(m, definitions, current.span_len);
                if known_count && (index as u64) < (start as u64) + (count as u64) { return true; }
            }
            // The start itself is a valid index only for a nonempty span.
            if sameTerm(units, m, definitions, index_node, current.span_start) {
                var budget: i64 = 64;
                let count = numberRange(units, m, definitions, current.span_len, facts, [], budget);
                if count.lo > 0 { return true; }
            }
            // has_slice proves the exclusive end cannot wrap.
            for loop_fact in facts {
                if loop_fact.loop_end == 0 || loop_fact.index == 0 || loop_fact.upper_only ||
                    loop_fact.index != local(m, index_node) { continue; }
                let end = m.node(origin(m, definitions, loop_fact.loop_end));
                if scalarOperator(units, m, end) == core::Op.add &&
                    sameTerm(units, m, definitions, end.a, current.span_start) &&
                    sameTerm(units, m, definitions, end.b, current.span_len) { return true; }
            }
        }
        if current.grow_count != 0 && growthContains(units, m, definitions, current, owner_binding, index_node, facts, fi) {
            return true;
        }
        if current.grow_owner != 0 && current.grow_min > 0 &&
            growthHistory(m, definitions, current.grow_prev, definitions[current.grow_owner], facts) >= 0 &&
            growsOrKeepsLength(units, m, definitions, owner_binding, current.grow_owner) {
            let idx_clean = stripAddZero(units, m, definitions, index_node);
            let add_base, add_k, is_add = matchAddConst(units, m, definitions, idx_clean);
            let base_expr = if is_add { add_base } else { idx_clean };
            let off_k: u32 = if is_add { add_k } else { 0 };
            if off_k < current.grow_min {
                let base_lo = lengthOwner(units, m, origin(m, definitions, base_expr));
                if base_lo != 0 && keepsLength(m, definitions, current.grow_prev, base_lo) {
                    return true;
                }
            }
        }
        if current.comparison != core::Op.none {
            let op = current.comparison;
            var lo_node: u32 = 0;
            var hi_node: u32 = 0;
            if op == core::Op.less || op == core::Op.less_equal || op == core::Op.equal {
                lo_node = current.left;
                hi_node = current.right;
            } else if op == core::Op.greater || op == core::Op.greater_equal {
                lo_node = current.right;
                hi_node = current.left;
            }
            var lo_owner = lengthOwner(units, m, origin(m, definitions, lo_node));
            var hi_owner = lengthOwner(units, m, origin(m, definitions, hi_node));
            if op == core::Op.equal && hi_owner != 0 && lo_owner != 0 && keepsLength(m, definitions, owner_binding, lo_owner) {
                let tmp_o = lo_owner;
                lo_owner = hi_owner;
                hi_owner = tmp_o;
                let tmp_n = lo_node;
                lo_node = hi_node;
                hi_node = tmp_n;
            }
            if lo_owner != 0 && hi_owner != 0 && lo_owner != owner_binding && keepsLength(m, definitions, owner_binding, hi_owner) {
                if proven(m, definitions, lo_owner, local(m, index_node), facts) { return true; }
                if isStrictlyLessThanNode(units, m, definitions, index_node, lo_node, facts) { return true; }
            }
            // Also handle `limit <= owner.length` directly with `index < limit` (e.g., `for col in 1 .. w - 1` with `w <= above.length`),
            // and strict `limit < owner.length` with `index = a + 1` where `a < limit` (e.g., `starts[vertex + 1]` when `vertex_capacity < starts.length`).
            if hi_owner != 0 && keepsLength(m, definitions, owner_binding, hi_owner) && lo_node != 0 {
                if isStrictlyLessThanNode(units, m, definitions, index_node, lo_node, facts) { return true; }
                if op == core::Op.less || op == core::Op.greater {
                    let add_a, add_c, is_add = matchAddConst(units, m, definitions, index_node);
                    if is_add && add_c == 1 && isStrictlyLessThanNode(units, m, definitions, add_a, lo_node, facts) {
                        return true;
                    }
                }
            }
        }
        // Also handle loop ends of the form `owner.length - c` (e.g., `for col in 1 .. above.length - 1: above[col + 1]`),
        // and carried loop bounds `limit <= owner.length` (e.g., binary search `high <= values.length` with `middle < high`).
        if current.loop_end != 0 {
            if current.owner != 0 && keepsLength(m, definitions, owner_binding, current.owner) &&
                isStrictlyLessThanNode(units, m, definitions, index_node, current.loop_end, facts) {
                return true;
            }
            let big, _, ok_sub = matchSubConst(units, m, definitions, current.loop_end, facts);
            if ok_sub {
                let big_owner = lengthOwner(units, m, origin(m, definitions, big));
                if big_owner != 0 && keepsLength(m, definitions, owner_binding, big_owner) &&
                    isStrictlyLessThanNode(units, m, definitions, index_node, big, facts) {
                    return true;
                }
            }
        }
    }

    let src = origin(m, definitions, index_node);
    if src == 0 { return false; }
    let node = m.node(src);
    if node.ty != types::u32_type || (node.tag != core::Tag.scalar && node.tag != core::Tag.associated) {
        return false;
    }
    let op = scalarOperator(units, m, node);

    // 2. Direct `base + offset` (either operand order)
    if op == core::Op.add {
        if hasSpanForOffset(units, m, definitions, owner_binding, node.a, node.b, 0, facts) ||
            hasSpanForOffset(units, m, definitions, owner_binding, node.b, node.a, 0, facts) {
            return true;
        }
        // 3. Left-associated `(base + offset) + c` (e.g. `up + tx + 1`)
        let inner_node, c, is_const_add = matchAddConst(units, m, definitions, src);
        if is_const_add {
            let inner_src = origin(m, definitions, inner_node);
            let inn = m.node(inner_src);
            if inn.ty == types::u32_type &&
                (inn.tag == core::Tag.scalar || inn.tag == core::Tag.associated) &&
                scalarOperator(units, m, inn) == core::Op.add {
                if hasSpanForOffset(units, m, definitions, owner_binding, inn.a, inn.b, c, facts) ||
                    hasSpanForOffset(units, m, definitions, owner_binding, inn.b, inn.a, c, facts) {
                    return true;
                }
            }
            // 4. Direct `a + c` against `owner` whose length is `big + d` (`d >= c`, non-wrapping)
            let owner_def = origin(m, definitions, owner_node);
            let od = m.node(owner_def);
            if od.tag == core::Tag.array_op {
                let aop = m.arrayOperation(owner_def);
                if aop == collections::Op.fill || aop == collections::Op.generate {
                    let fill_len = m.children(owner_def)[0];
                    let lim_big, lim_d, lim_is_add = matchAddConst(units, m, definitions, fill_len);
                    if lim_is_add && lim_d >= c {
                        var budget: i64 = 64;
                        let rbig = numberRange(units, m, definitions, lim_big, facts, [], budget);
                        if rbig.hi <= (0xffffffff as u64) - (lim_d as u64) &&
                            isStrictlyLessThanNode(units, m, definitions, inner_node, lim_big, facts) {
                            return true;
                        }
                    }
                }
            }
        }
    }

    // 5. Left-associated `(base + offset) - c` (e.g. `up + x - 1` where `x >= 1` and `up + x < owner.length`)
    if op == core::Op.sub {
        let c, kc = sameConstU32(m, definitions, node.b);
        if kc && c > 0 {
            let inner_src = origin(m, definitions, node.a);
            let inn = m.node(inner_src);
            if inn.ty == types::u32_type &&
                (inn.tag == core::Tag.scalar || inn.tag == core::Tag.associated) &&
                scalarOperator(units, m, inn) == core::Op.add {
                var budget: i64 = 64;
                if hasSpanForOffset(units, m, definitions, owner_binding, inn.a, inn.b, 0, facts) {
                    let ro = numberRange(units, m, definitions, inn.b, facts, [], budget);
                    if ro.lo >= (c as u64) { return true; }
                }
                if hasSpanForOffset(units, m, definitions, owner_binding, inn.b, inn.a, 0, facts) {
                    let ro = numberRange(units, m, definitions, inn.a, facts, [], budget);
                    if ro.lo >= (c as u64) { return true; }
                }
            }
        }
    }

    return false;
}

// Field names belong to the caller's module. Compare spellings when
// following the same selection through a callee in another module.
struct LengthSelection {
    fields: const FieldRef[:] = [],
    slot: i64 = -1,
}

struct ReturnLenSummary {
    kind: u8 = 0,       // 0=unknown, 1=param collection len + add_const, 2=param u32 val, 3=const len, 4=same field of param
    param_idx: i64 = 0,
    const_len: u32 = 0,
    add_const: u32 = 0,
    // Kind 5 is a generic count projection pending dispatch at the call.
    // Kind 6 adds the U32 parameter at ordinal const_len to param_idx.length.
    member: u32 = 0,
}

// Length summaries select a parameter by ordinal. Count the complete
// application first, then fetch just the argument the summary names.
fn applicationHead(units: const Module[:], m: const Module&, id: u32) -> BindingRef, u32, i64 {
    var head = id;
    var count: i64 = 0;
    while head != 0 && m.node(head).tag == core::Tag.apply {
        count++;
        head = m.node(head).a;
    }
    if head != 0 {
        let n = m.node(head);
        if n.tag == core::Tag.call && head == id {
            let call = m.call(head);
            return referenceTarget(units, m, call.target), 0, call.arguments.len;
        }
        if n.tag == core::Tag.reference && count != 0 {
            return referenceTarget(units, m, m.reference(head)), 0, count;
        }
        if n.tag == core::Tag.project {
            return BindingRef {binding: 0, ..}, projectionFieldSymbol(m, n.b), count + 1;
        }
    }
    return BindingRef {binding: 0, ..}, 0, 0;
}

fn applicationArgument(m: const Module&, id: u32, count: i64, ordinal: i64) -> u32 {
    if ordinal < 0 || ordinal >= count { return 0; }
    if m.node(id).tag == core::Tag.call { return m.call(id).arguments[ordinal]; }
    var cur = id;
    for _ in (ordinal + 1)..count { cur = m.node(cur).a; }
    let n = m.node(cur);
    if n.tag == core::Tag.project { return n.a; }
    return n.b;
}

fn unwrapCallTarget(units: const Module[:], m: const Module&, id: u32, args_out: u32[:], argc: i64&) -> BindingRef, u32 {
    let target, field, count = applicationHead(units, m, id);
    argc = 0;
    if count > args_out.len { return BindingRef {binding: 0, ..}, 0; }
    for i in 0..count { args_out[i] = applicationArgument(m, id, count, i); }
    argc = count;
    return target, field;
}

// A projected collection method has no direct call target. Resolve the
// implementation before using its return length, including for push.
fn lengthCallTarget(units: const Module[:], m: const Module&, id: u32) -> BindingRef, i64 {
    let target, field, count = applicationHead(units, m, id);
    if field == 0 || count == 0 { return target, count; }
    let receiver = applicationArgument(m, id, count, 0);
    return collectionMethod(units, m, field, m, receiver), count;
}

// Field symbols belong to the module containing the projection. A generic
// receiver's concrete type belongs to the module containing the call.
fn collectionMethod(units: const Module[:], m: const Module&, field: u32,
    caller: const Module&, receiver: u32) -> BindingRef {
    if receiver == 0 || field == 0 { return BindingRef {binding: 0, ..}; }
    let ty = storage::unwrapShared(caller.types, withoutUsage(caller, caller.typeOf(receiver)));
    let info = storage::info(caller.types, ty);
    if info.present && (info.value.kind == storage::seq || storage::isView(info.value.kind)) {
        let rkind = if storage::isView(info.value.kind) { storage::view } else { info.value.kind };
        return methodTarget(units, m, rkind, field, types::Operator.none, 0xffffffff);
    }
    if storage::arrayElement(caller.types, ty).present {
        return methodTarget(units, m, 0xffffffff, field, types::Operator.none);
    }
    return BindingRef {binding: 0, ..};
}

fn collectionCallTarget(units: const Module[:], m: const Module&, id: u32, args: u32[:], count: i64&) -> BindingRef {
    let target, arity = lengthCallTarget(units, m, id);
    count = 0;
    if arity > args.len { return BindingRef {binding: 0, ..}; }
    for i in 0..arity { args[i] = applicationArgument(m, id, arity, i); }
    count = arity;
    return target;
}

// Count the output of a primitive or an exact two-argument forwarder.
// A call with a different body must go through the ordinary return analysis.
fn fixedAppend(units: const Module[:], m: const Module&, target: BindingRef, args: const u32[:]) -> u32 {
    if args.len != 2 || target.binding == 0 { return 0; }
    let def .= units[target.unit - 1];
    let body .= def.body(target.binding);
    if !body || !body.is_function { return 0; }
    let params = def.bodyParameters(body);
    if params.len != 2 { return 0; }
    let value = squid_direct_function::scratchReturned(def, singleStatement(def, body.root));
    if value == 0 || def.node(value).tag != core::Tag.storage { return 0; }
    let actual = def.children(value);
    if actual.len != 2 || local(def, actual[0]) != params[0].binding ||
        local(def, actual[1]) != params[1].binding { return 0; }
    return storageAppend(m, def.node(value).c, args[1]);
}

fn storageAppend(m: const Module&, code: u32, more: u32) -> u32 {
    if code == ops::opCode(ops::Op.push) || code == ops::opCode(ops::Op.push_front) ||
        code == ops::opCode(ops::Op.push_sized) { return 1; }
    if code == ops::opCode(ops::Op.extend) {
        if m.node(more).tag == core::Tag.array { return m.node(more).b; }
        let lit, ok = literalLengthFromType(m, m.typeOf(more));
        if ok { return lit; }
    }
    return 0;
}

fn growSummary(base: ReturnLenSummary, count: u32) -> ReturnLenSummary {
    if count == 0 && base.kind == 2 { return base; }
    var result = base;
    if base.kind == 1 && count <= 0xffffffff - base.add_const { result.add_const += count; return result; }
    if base.kind == 3 && count <= 0xffffffff - base.const_len { result.const_len += count; return result; }
    return ReturnLenSummary {..};
}

fn findParamIndex(params: const u32[:], binding: u32) -> i64 {
    if binding == 0 { return -1; }
    for pb, idx in params {
        if pb == binding { return idx; }
    }
    return -1;
}

fn countLengthSummary(units: const Module[:], m: const Module&, params: const u32[:], count: u32) -> ReturnLenSummary {
    let source = validationSource(m, count);
    if source == 0 { return ReturnLenSummary {..}; }
    let count_param = findParamIndex(params, local(m, source));
    if count_param >= 0 { return ReturnLenSummary {kind: 2, param_idx: count_param, ..}; }
    // A generic field obligation alone says nothing about the extent.
    // Keep the member and receiver together until we know the actual type.
    let n = m.node(source);
    if n.tag == core::Tag.project {
        let ordinal = findParamIndex(params, local(m, n.a));
        let projection = m.projection(n.b);
        let ty = storage::unwrapShared(m.types, withoutUsage(m, m.typeOf(n.a)));
        if ordinal >= 0 && m.types.node(ty).tag == types::Tag.variable &&
            projection.variants.len == 0 && projection.field != 0 {
            return ReturnLenSummary {kind: 5, param_idx: ordinal, member: projection.field, ..};
        }
    }
    let owner = findParamIndex(params, lengthOwner(units, m, source));
    if owner >= 0 { return ReturnLenSummary {kind: 1, param_idx: owner, ..}; }
    let value, known = sameConstU32(m, [], source);
    if known { return ReturnLenSummary {kind: 3, const_len: value, ..}; }
    return ReturnLenSummary {..};
}

// A record's children are in evaluation order. The destination table maps
// them to the declared fields, including reordered and default arguments.
fn recordMember(m: const Module&, id: u32, name: const u8[:]) -> u32 {
    let n = m.node(id);
    let payload = if n.tag == core::Tag.construct { n.b } else { id };
    if payload == 0 || m.node(payload).tag != core::Tag.record { return 0; }
    var ty = m.types.node(m.typeOf(payload));
    if ty.tag == types::Tag.usage { ty = m.types.node(ty.a); }
    if ty.tag != types::Tag.record { return 0; }
    for dest, ordinal in m.recordDestinations(payload) {
        let field = m.types.recordField(ty, dest as i64);
        let spelling = m.fieldSpelling(field.name);
        if spelling.present && spelling.value == name { return m.children(payload)[ordinal]; }
    }
    return 0;
}

// A sibling write preserves the path. A replacement starts a fresh
// proof at its value, consuming exactly the prefix that was assigned.
fn fieldSource(units: const Module[:], m: const Module&, id: u32, fields: const FieldRef[:]) -> u32, u32, i64 {
    if m.node(id).tag != core::Tag.update {
        return 0, recordMember(m, id, fieldName(units, fields[0])), 1;
    }
    let steps = m.updateSelectors(id);
    let plain = m.updatePath(id);
    let count = if steps.len == 0 { plain.len } else { steps.len };
    if count == 0 { return 0, 0, 0; }
    let info = m.updateInfo(id);
    for i in 0..count {
        if steps.len != 0 && steps[i].kind != core::UpdateKind.field {
            if i == fields.len && steps[i].kind == core::UpdateKind.index { return info.root, 0, 0; }
            return 0, 0, 0;
        }
        if i >= fields.len { return 0, 0, 0; }
        let projection = if steps.len == 0 { plain[i] } else { steps[i].projection };
        let name = m.fieldSpelling(projectionFieldSymbol(m, projection));
        if !name.present { return 0, 0, 0; }
        if name.value != fieldName(units, fields[i]) { return info.root, 0, 0; }
    }
    return 0, info.value, count;
}

// A merge may carry a parameter through different element updates on
// each path. The result has a symbolic length only when both paths agree.
recursive fn bindingLengthSummary(units: const Module[:], m: const Module&, params: const u32[:], body: u32, binding: u32, depth: u32, selection: LengthSelection, calls: u32) -> ReturnLenSummary {
    if binding == 0 || depth > 8 { return ReturnLenSummary {..}; }
    let pi = findParamIndex(params, binding);
    if pi >= 0 {
        if selection.slot >= 0 { return ReturnLenSummary {..}; }
        if selection.fields.len != 0 { return ReturnLenSummary {kind: 4, param_idx: pi, ..}; }
        return ReturnLenSummary {kind: 1, param_idx: pi, ..};
    }
    // Collapse straight-line stores without spending the call-depth
    // budget on every lane. For joins use the existing bounded proof
    // without units so a recursive call cannot restart the summary.
    if selection.slot < 0 && selection.fields.len == 0 && depth <= 4 &&
        storage::arrayElement(m.types, withoutUsage(m, m.binding(binding).ty)).present {
        var root = binding;
        for _ in 0..64 {
            let value = m.binding(root).initializer;
            if value == 0 || m.node(value).tag != core::Tag.update { break; }
            let path = m.updateSelectors(value);
            if path.len == 0 || path[0].kind != core::UpdateKind.index { break; }
            let prior = local(m, m.updateInfo(value).root);
            if prior == 0 { break; }
            root = prior;
        }
        let direct = findParamIndex(params, root);
        if direct >= 0 { return ReturnLenSummary {kind: 1, param_idx: direct, ..}; }
        if m.binding(root).initializer == 0 && m.loops.len + m.merges.len != 0 {
            // An early return can be nested in a different suite from
            // the loop producing this value. Check all exits by SSA id.
            for carry in m.loop_carries {
                if carry.outgoing == root && keepsLength(m, [], root, carry.incoming) {
                    return bindingLengthSummary(units, m, params, body, carry.incoming, depth + 1, selection, calls);
                }
            }
            var proof = LengthProof {remaining: 128, ..};
            for param, ordinal in params {
                if param == 0 || !storage::arrayElement(m.types, withoutUsage(m, m.binding(param).ty)).present { continue; }
                if keepsLengthWithin(m, [], root, param, proof) { return ReturnLenSummary {kind: 1, param_idx: ordinal, ..}; }
            }
        }
    }
    let init = m.binding(binding).initializer;
    if init != 0 { return summarizeExprLen(units, m, params, body, init, depth + 1, selection, calls); }
    for merge in m.merges {
        if merge.result != binding { continue; }
        let left = bindingLengthSummary(units, m, params, body, merge.then_binding, depth + 1, selection, calls);
        if left.kind == 0 { break; }
        let right = bindingLengthSummary(units, m, params, body, merge.else_binding, depth + 1, selection, calls);
        if sameSummary(left, right) { return left; }
        break;
    }
    return ReturnLenSummary {..};
}

recursive fn summarizeExprLen(units: const Module[:], m: const Module&, params: const u32[:], body_root: u32, expr_id: u32, depth: u32, selection: LengthSelection = LengthSelection {..}, calls: u32 = 0) -> ReturnLenSummary {
    if expr_id == 0 || depth > 8 { return ReturnLenSummary {..}; }
    var cur = expr_id;
    var suite_id = body_root;
    var hops: i64 = 0;
    while cur != 0 && hops < 16 {
        hops++;
        let cn = m.node(cur);
        if cn.tag == core::Tag.return_ { cur = cn.a; continue; }
        if (cn.tag == core::Tag.block_ || cn.tag == core::Tag.suite) {
            suite_id = cur;
            let ch = m.children(cur);
            if ch.len == 0 { return ReturnLenSummary {..}; }
            cur = ch[ch.len - 1];
            continue;
        }
        break;
    }
    if cur == 0 { return ReturnLenSummary {..}; }
    let n = m.node(cur);
    if n.tag == core::Tag.if_value {
        let left = summarizeExprLen(units, m, params, suite_id, n.b, depth + 1, selection, calls);
        if left.kind == 0 { return left; }
        let right = summarizeExprLen(units, m, params, suite_id, n.c, depth + 1, selection, calls);
        if sameSummary(left, right) { return left; }
        return ReturnLenSummary {..};
    }
    if n.tag == core::Tag.reference && (selection.slot >= 0 || selection.fields.len != 0) {
        return bindingLengthSummary(units, m, params, suite_id, local(m, cur), depth, selection, calls);
    }
    if n.tag != core::Tag.call && n.tag != core::Tag.apply {
        if selection.slot >= 0 {
            if n.tag == core::Tag.product && selection.slot < m.children(cur).len {
                return summarizeExprLen(units, m, params, suite_id, m.children(cur)[selection.slot], depth + 1, LengthSelection {fields: selection.fields, ..}, calls);
            }
            return ReturnLenSummary {..};
        }
        if selection.fields.len != 0 {
            let base, value, used = fieldSource(units, m, cur, selection.fields);
            if base != 0 { return summarizeExprLen(units, m, params, suite_id, base, depth + 1, selection, calls); }
            let sub = summarizeExprLen(units, m, params, suite_id, value, depth + 1, LengthSelection {fields: selection.fields[used..], ..}, calls);
            // After consuming a field, the remaining suffix alone cannot
            // identify the same full path on a parameter.
            if sub.kind == 4 { return ReturnLenSummary {..}; }
            return sub;
        }
    }
    let lit, is_lit = literalLength(m, cur);
    if is_lit { return ReturnLenSummary {kind: 3, const_len: lit, ..}; }
    if n.tag == core::Tag.reference {
        let b = local(m, cur);
        let summary = bindingLengthSummary(units, m, params, suite_id, b, depth, selection, calls);
        if summary.kind != 0 { return summary; }
        // O(1) check of loops directly in suite_id (no full m.nodes scan)
        if suite_id != 0 && (m.node(suite_id).tag == core::Tag.suite || m.node(suite_id).tag == core::Tag.block_) {
            for stmt in m.children(suite_id) {
                if m.node(stmt).tag != core::Tag.loop_ { continue; }
                let carries = m.loopCarries(stmt);
                var found_c: i64 = -1;
                for carry, ci in carries {
                    if carry.outgoing == b { found_c = ci; break; }
                }
                if found_c < 0 { continue; }
                let carry = carries[found_c];
                if !m.loopInfo(stmt).can_exit {
                    // One unconditional append per input, starting empty.
                    let init = m.binding(carry.incoming).initializer;
                    if init != 0 && m.node(init).tag == core::Tag.array && m.node(init).b == 0 {
                        let input = appendCount(units, m, stmt);
                        let pi = findParamIndex(params, local(m, input));
                        if pi >= 0 { return ReturnLenSummary {kind: 1, param_idx: pi, ..}; }
                    }
                    let back_def = m.binding(carry.backedge).initializer;
                    if back_def != 0 && m.node(back_def).tag == core::Tag.update &&
                        loopKeepsLength(m, [], stmt, carry, found_c, true) {
                        let up = m.updateSelectors(back_def);
                        if up.len != 0 && up[0].kind == core::UpdateKind.index &&
                            local(m, m.updateInfo(back_def).root) == carry.iteration {
                            let inc_pi = findParamIndex(params, carry.incoming);
                            if inc_pi >= 0 { return ReturnLenSummary {kind: 1, param_idx: inc_pi, ..}; }
                            let inc_def = m.binding(carry.incoming).initializer;
                            if inc_def != 0 {
                                return summarizeExprLen(units, m, params, suite_id, inc_def, depth + 1, LengthSelection {}, calls);
                            }
                        }
                    }
                }
                // Multi-carry length-preserving / ping-pong swap cycle (including loops with `break`).
                let base_sum = bindingLengthSummary(units, m, params, suite_id, carry.incoming, depth + 1, LengthSelection {}, calls);
                if base_sum.kind != 0 {
                    var in_group: bool[16] = [false; 16];
                    if carries.len <= 16 {
                        for c2, ci2 in carries {
                            if ci2 == found_c { in_group[ci2] = true; continue; }
                            let s2 = bindingLengthSummary(units, m, params, suite_id, c2.incoming, depth + 1, LengthSelection {}, calls);
                            if sameSummary(base_sum, s2) { in_group[ci2] = true; }
                        }
                        var all_ok = true;
                        for c2, ci2 in carries {
                            if !in_group[ci2] { continue; }
                            var back_ok = false;
                            for c3, ci3 in carries {
                                if in_group[ci3] && keepsLength(m, [], c2.backedge, c3.iteration) {
                                    back_ok = true;
                                    break;
                                }
                            }
                            if !back_ok { all_ok = false; break; }
                            for nd, nid in m.nodes {
                                if nd.tag != core::Tag.break_ || nd.a != stmt { continue; }
                                let bvals = m.breakValues(nid as u32);
                                if ci2 >= bvals.len { all_ok = false; break; }
                                let bb = local(m, bvals[ci2]);
                                var brk_ok = false;
                                for c3, ci3 in carries {
                                    if in_group[ci3] && keepsLength(m, [], bb, c3.iteration) {
                                        brk_ok = true;
                                        break;
                                    }
                                }
                                if !brk_ok { all_ok = false; break; }
                            }
                            if !all_ok { break; }
                        }
                        if all_ok { return base_sum; }
                    }
                }
            }
        }
        return ReturnLenSummary {..};
    }
    if n.tag == core::Tag.update {
        let up = m.updateSelectors(cur);
        if up.len == 0 && m.updatePath(cur).len == 0 && calls < 3 {
            let info = m.updateInfo(cur);
            let value = info.value;
            if value != 0 && info.self_binding != 0 {
                let vn = m.node(value);
                if vn.tag == core::Tag.storage {
                    let sargs = m.children(value);
                    if sargs.len == 2 && local(m, sargs[0]) == info.self_binding {
                        if vn.c == ops::opCode(ops::Op.truncate) {
                            let z, kz = sameConstU32(m, [], sargs[1]);
                            if kz && z == 0 { return ReturnLenSummary {kind: 3, const_len: 0, ..}; }
                        } else if vn.c == ops::opCode(ops::Op.reserve) {
                            return summarizeExprLen(units, m, params, body_root, info.root, depth + 1, LengthSelection {}, calls);
                        } else if vn.c == ops::opCode(ops::Op.extend) {
                            let base_sum = summarizeExprLen(units, m, params, body_root, info.root, depth + 1, LengthSelection {}, calls);
                            if base_sum.kind == 3 && base_sum.const_len == 0 {
                                return summarizeExprLen(units, m, params, body_root, sargs[1], depth + 1, LengthSelection {}, calls);
                            }
                        }
                        let cnt = storageAppend(m, vn.c, sargs[1]);
                        if cnt > 0 {
                            return growSummary(summarizeExprLen(units, m, params, body_root, info.root, depth + 1, LengthSelection {}, calls), cnt);
                        }
                    }
                } else if vn.tag == core::Tag.call || vn.tag == core::Tag.apply {
                    let target, arity = lengthCallTarget(units, m, value);
                    if arity == 2 && target.binding != 0 && target.unit != 0 && target.unit <= units.len {
                        let a0 = applicationArgument(m, value, 2, 0);
                        let a1 = applicationArgument(m, value, 2, 1);
                        if local(m, a0) == info.self_binding {
                            let tdef .= units[target.unit - 1];
                            let tbody .= tdef.body(target.binding);
                            if tbody && tbody.is_function && !tbody.runtime {
                                if squid_direct_function::forwardsStorageOp(tdef, tbody, ops::Op.truncate, 2) {
                                    let z, kz = sameConstU32(m, [], a1);
                                    if kz && z == 0 { return ReturnLenSummary {kind: 3, const_len: 0, ..}; }
                                } else if squid_direct_function::forwardsStorageOp(tdef, tbody, ops::Op.reserve, 2) {
                                    return summarizeExprLen(units, m, params, body_root, info.root, depth + 1, LengthSelection {}, calls);
                                } else if squid_direct_function::forwardsStorageOp(tdef, tbody, ops::Op.extend, 2) {
                                    let base_sum = summarizeExprLen(units, m, params, body_root, info.root, depth + 1, LengthSelection {}, calls);
                                    if base_sum.kind == 3 && base_sum.const_len == 0 {
                                        return summarizeExprLen(units, m, params, body_root, a1, depth + 1, LengthSelection {}, calls);
                                    }
                                }
                            }
                            let cnt = fixedAppend(units, m, target, [a0, a1]);
                            if cnt > 0 {
                                return growSummary(summarizeExprLen(units, m, params, body_root, info.root, depth + 1, LengthSelection {}, calls), cnt);
                            }
                        }
                    }
                    let nested = summarizeCalleeReturnLength(units, m, value, target, arity, calls + 1);
                    if nested.kind == 1 && nested.param_idx < arity {
                        let arg = applicationArgument(m, value, arity, nested.param_idx);
                        if local(m, arg) == info.self_binding {
                            return growSummary(summarizeExprLen(units, m, params, body_root, info.root, depth + 1, LengthSelection {}, calls), nested.add_const);
                        }
                    } else if nested.kind == 2 && nested.param_idx < arity {
                        let len_arg = applicationArgument(m, value, arity, nested.param_idx);
                        return countLengthSummary(units, m, params, len_arg);
                    } else if nested.kind == 6 && nested.param_idx < arity && (nested.const_len as i64) < arity {
                        let arg = applicationArgument(m, value, arity, nested.param_idx);
                        if local(m, arg) == info.self_binding {
                            let base_sum = summarizeExprLen(units, m, params, body_root, info.root, depth + 1, LengthSelection {}, calls);
                            if base_sum.kind == 3 && base_sum.const_len == 0 {
                                return countLengthSummary(units, m, params, applicationArgument(m, value, arity, nested.const_len as i64));
                            }
                        }
                    }
                }
            }
        }
        if up.len != 0 && up[0].kind == core::UpdateKind.index {
            return summarizeExprLen(units, m, params, body_root, m.updateInfo(cur).root, depth + 1, LengthSelection {}, calls);
        }
    }
    if n.tag == core::Tag.array_op {
        let aop = m.arrayOperation(cur);
        let args = m.children(cur);
        if (aop == collections::Op.fill || aop == collections::Op.generate) && args.len != 0 {
            return countLengthSummary(units, m, params, args[0]);
        }
        if (aop == collections::Op.set ||
            aop == collections::Op.simd_store ||
            aop == collections::Op.simd_store_u8x16 ||
            aop == collections::Op.simd_store_f64x2 ||
            aop == collections::Op.simd_store_u16x8 ||
            aop == collections::Op.simd_store_u64x2 ||
            aop == collections::Op.store_u32_le ||
            aop == collections::Op.store_u64_le) && args.len != 0 {
            return summarizeExprLen(units, m, params, body_root, args[0], depth + 1, LengthSelection {}, calls);
        }
    }
    if n.tag == core::Tag.storage {
        let args = m.children(cur);
        if n.c == ops::opCode(ops::Op.ramp) && args.len >= 3 {
            let lpi = findParamIndex(params, local(m, args[2]));
            if lpi >= 0 { return ReturnLenSummary {kind: 2, param_idx: lpi, ..}; }
        }
        if n.c == ops::opCode(ops::Op.repeat) && args.len >= 2 {
            let lpi = findParamIndex(params, local(m, args[0]));
            if lpi >= 0 { return ReturnLenSummary {kind: 2, param_idx: lpi, ..}; }
        }
        if (n.c == ops::opCode(ops::Op.full_view) || n.c == ops::opCode(ops::Op.copy) ||
            n.c == ops::opCode(ops::Op.reserve) ||
            n.c == ops::opCode(ops::Op.reverse) ||
            n.c == ops::opCode(ops::Op.swap) ||
            n.c == ops::opCode(ops::Op.from_frozen)) && args.len != 0 {
            return summarizeExprLen(units, m, params, body_root, args[0], depth + 1, LengthSelection {}, calls);
        }
        if n.c == ops::opCode(ops::Op.truncate) && args.len == 2 {
            let z, kz = sameConstU32(m, [], args[1]);
            if kz && z == 0 { return ReturnLenSummary {kind: 3, const_len: 0, ..}; }
        }
        if args.len == 2 {
            if n.c == ops::opCode(ops::Op.extend) {
                let base_sum = summarizeExprLen(units, m, params, body_root, args[0], depth + 1, LengthSelection {}, calls);
                if base_sum.kind == 3 && base_sum.const_len == 0 {
                    return summarizeExprLen(units, m, params, body_root, args[1], depth + 1, LengthSelection {}, calls);
                }
            }
            let count = storageAppend(m, n.c, args[1]);
            if count > 0 { return growSummary(summarizeExprLen(units, m, params, body_root, args[0], depth + 1, LengthSelection {}, calls), count); }
        }
    }
    if n.tag == core::Tag.spark {
        let sinfo = m.sparkInfo(cur);
        if sinfo.is_range && sinfo.init == 0 && m.sparkExtraDimCount(cur) == 0 {
            let c0, k0 = sameConstU32(m, [], sinfo.source);
            if k0 && c0 == 0 {
                let lpi = findParamIndex(params, local(m, sinfo.end));
                if lpi >= 0 { return ReturnLenSummary {kind: 2, param_idx: lpi, ..}; }
                let lo = lengthOwner(units, m, sinfo.end);
                let opi = findParamIndex(params, lo);
                if opi >= 0 { return ReturnLenSummary {kind: 1, param_idx: opi, ..}; }
            }
        }
    }
    if n.tag == core::Tag.project && isCollectionType(m, m.typeOf(n.a)) {
        let sp = m.fieldSpelling(m.projection(n.b).field);
        if sp.present && viewMaterialization(m, n.a, sp.value) {
            return summarizeExprLen(units, m, params, body_root, n.a, depth + 1, LengthSelection {}, calls);
        }
    }
    if n.tag == core::Tag.call || n.tag == core::Tag.apply || n.tag == core::Tag.project {
        let target, cargc = lengthCallTarget(units, m, cur);
        if selection.slot < 0 && selection.fields.len == 0 {
            // A verified primitive forwarder needs no further call
            // expansion. Keep local expression depth separate from the
            // three-call budget for user-defined wrappers.
            if cargc == 2 && n.tag == core::Tag.call {
                let fill, _ = arrayConstructor(units, m, cur, collections::Op.fill);
                if fill != 0 { return countLengthSummary(units, m, params, fill); }
                let generated, _ = arrayConstructor(units, m, cur, collections::Op.generate);
                if generated != 0 { return countLengthSummary(units, m, params, generated); }
            }
            let count = if cargc == 2 { fixedAppend(units, m, target, [applicationArgument(m, cur, cargc, 0), applicationArgument(m, cur, cargc, 1)]) } else { 0 };
            if count > 0 { return growSummary(summarizeExprLen(units, m, params, body_root, applicationArgument(m, cur, cargc, 0), depth + 1, LengthSelection {}, calls), count); }
            if cargc == 2 && target.binding != 0 && target.unit != 0 && target.unit <= units.len {
                let tdef .= units[target.unit - 1];
                let tbody .= tdef.body(target.binding);
                if tbody && tbody.is_function && !tbody.runtime {
                    let a0 = applicationArgument(m, cur, cargc, 0);
                    let a1 = applicationArgument(m, cur, cargc, 1);
                    if squid_direct_function::forwardsStorageOp(tdef, tbody, ops::Op.truncate, 2) {
                        let z, kz = sameConstU32(m, [], a1);
                        if kz && z == 0 { return ReturnLenSummary {kind: 3, const_len: 0, ..}; }
                    } else if squid_direct_function::forwardsStorageOp(tdef, tbody, ops::Op.reserve, 2) {
                        return summarizeExprLen(units, m, params, body_root, a0, depth + 1, LengthSelection {}, calls);
                    } else if squid_direct_function::forwardsStorageOp(tdef, tbody, ops::Op.extend, 2) {
                        let base_sum = summarizeExprLen(units, m, params, body_root, a0, depth + 1, LengthSelection {}, calls);
                        if base_sum.kind == 3 && base_sum.const_len == 0 {
                            return summarizeExprLen(units, m, params, body_root, a1, depth + 1, LengthSelection {}, calls);
                        }
                    }
                }
            }
        }
        if target.binding != 0 && calls < 3 {
            let csum = summarizeCalleeReturnLength(units, m, cur, target, cargc, calls + 1, selection);
            if csum.kind == 4 && csum.param_idx < cargc {
                return summarizeExprLen(units, m, params, body_root, applicationArgument(m, cur, cargc, csum.param_idx), depth + 1, LengthSelection {fields: selection.fields, ..}, calls);
            }
            if csum.kind == 3 { return csum; }
            if csum.kind == 1 && csum.param_idx < cargc {
                let inner = summarizeExprLen(units, m, params, body_root, applicationArgument(m, cur, cargc, csum.param_idx), depth + 1, LengthSelection {}, calls);
                return growSummary(inner, csum.add_const);
            }
            if csum.kind == 2 && csum.param_idx < cargc {
                let len_arg = applicationArgument(m, cur, cargc, csum.param_idx);
                return countLengthSummary(units, m, params, len_arg);
            }
            if csum.kind == 6 && csum.param_idx < cargc && (csum.const_len as i64) < cargc {
                let base_sum = summarizeExprLen(units, m, params, body_root, applicationArgument(m, cur, cargc, csum.param_idx), depth + 1, LengthSelection {}, calls);
                if base_sum.kind == 3 && base_sum.const_len == 0 {
                    return countLengthSummary(units, m, params, applicationArgument(m, cur, cargc, csum.const_len as i64));
                }
                if base_sum.kind == 1 && base_sum.add_const == 0 {
                    let amount = applicationArgument(m, cur, cargc, csum.const_len as i64);
                    let ordinal = findParamIndex(params, local(m, amount));
                    if ordinal >= 0 && m.typeOf(amount) == types::u32_type {
                        return ReturnLenSummary {kind: 6, param_idx: base_sum.param_idx, const_len: ordinal as u32, ..};
                    }
                    let width, fixed = sameConstU32(m, [], amount);
                    if fixed { return growSummary(base_sum, width); }
                }
            }
        }
    }
    return ReturnLenSummary {..};
}

fn sameSummary(a: ReturnLenSummary, b: ReturnLenSummary) -> bool {
    return a.kind != 0 && a.kind == b.kind && a.param_idx == b.param_idx && a.member == b.member &&
        a.const_len == b.const_len && a.add_const == b.add_const;
}

// Use the Core edges so mutations and early returns inside operands are
// visible too. A pop can shorten a binding without giving it a new name.
recursive fn checkEarlyReturnsAgree(units: const Module[:], graph: const Graph&, params: const u32[:],
    suite: u32, vertex: i64, want: ReturnLenSummary, selection: LengthSelection,
    sum_depth: u32, budget: i64&, checked_return: u32, depth: u32 = 0) -> bool {
    if depth > 32 || budget <= 0 { return false; }
    budget--;
    let item = graph.item(vertex);
    var root = suite;
    if item.kind == Kind.node {
        if item.id == 0 { return true; }
        let m .= graph.m;
        let id = item.id as u32;
        let n = m.node(id);
        if n.tag == core::Tag.closure { return true; }
        if n.tag == core::Tag.with_handle || n.tag == core::Tag.handle { return false; }
        if n.tag == core::Tag.storage &&
            (n.c == ops::opCode(ops::Op.pop) || n.c == ops::opCode(ops::Op.pop_front) ||
             n.c == ops::opCode(ops::Op.pop_sized) || n.c == ops::opCode(ops::Op.remove) ||
             n.c == ops::opCode(ops::Op.truncate)) { return false; }
        if n.tag == core::Tag.block_ || n.tag == core::Tag.suite { root = id; }
        if n.tag == core::Tag.return_ && id != checked_return {
            // A panic has no normal result. Still visit its children
            // below, including any nested returns in the arguments.
            if m.node(n.a).tag == core::Tag.match_ {
                for arm in m.matchArms(n.a) {
                    if m.node(arm.body).tag == core::Tag.panic { continue; }
                    let got = summarizeExprLen(units, m, params, root, arm.body, 0, selection, sum_depth);
                    if !sameSummary(got, want) { return false; }
                }
            } else if m.node(n.a).tag != core::Tag.panic {
                let got = summarizeExprLen(units, m, params, root, n.a, 0, selection, sum_depth);
                if !sameSummary(got, want) { return false; }
            }
        }
    }
    var slot: i64 = 0;
    while true {
        let child = graph.edge(vertex, slot);
        if !child.present { break; }
        if !checkEarlyReturnsAgree(units, graph, params, root, child.value, want, selection, sum_depth, budget, checked_return, depth + 1) { return false; }
        slot++;
    }
    return true;
}

recursive fn summarizeCalleeReturnLength(units: const Module[:], caller: const Module&, call: u32,
    target: BindingRef, arity: i64, depth: u32 = 0, selection: LengthSelection = LengthSelection {..}) -> ReturnLenSummary {
    if target.binding == 0 || target.unit == 0 || target.unit > units.len || depth > 3 { return ReturnLenSummary {..}; }
    let defining .= units[target.unit - 1];
    let body .= defining.body(target.binding);
    if !body || !body.is_function || body.runtime { return ReturnLenSummary {..}; }
    var all_params: u32[64] = [0; 64];
    var all_params_len: i64 = 0;
    for p in defining.bodyParameters(body) {
        if all_params_len >= all_params.len { return ReturnLenSummary {..}; }
        all_params[all_params_len] = p.binding;
        all_params_len++;
    }
    var root = body.root;
    var uhops: i64 = 0;
    while root != 0 && uhops < 64 {
        uhops++;
        var r = root;
        let rn = defining.node(r);
        if (rn.tag == core::Tag.suite || rn.tag == core::Tag.block_) && defining.children(r).len == 1 {
            root = defining.children(r)[0];
            continue;
        }
        if rn.tag == core::Tag.return_ { r = rn.a; }
        if defining.node(r).tag == core::Tag.closure {
            if all_params_len >= all_params.len { return ReturnLenSummary {..}; }
            let ci = defining.closure(r);
            all_params[all_params_len] = ci.parameter.binding;
            all_params_len++;
            root = ci.body;
            continue;
        }
        break;
    }
    let tail = summarizeExprLen(units, defining, all_params[..all_params_len], root, root, 0, selection, depth);
    if tail.kind == 0 {
        if selection.slot < 0 && selection.fields.len == 0 {
            // An explicit function exit can leave a synthetic return around
            // the entire block. Inspect that block, including every split.
            let result_body = squid_direct_function::scratchReturned(defining, root);
            let param = rejoinedParameter(defining, result_body, all_params[..all_params_len]);
            if param >= 0 { return ReturnLenSummary {kind: 1, param_idx: param, ..}; }
            let bit_sum = bitmaskAppendSummary(units, defining, all_params[..all_params_len], result_body);
            if bit_sum.kind != 0 { return bit_sum; }
            if depth < 3 {
                let res_sum = resizeToParamSummary(units, defining, all_params[..all_params_len], result_body, depth);
                if res_sum.kind != 0 { return res_sum; }
            }
        }
        return ReturnLenSummary {..};
    }
    // A wrapper may return its input unchanged specifically for count
    // zero. Check the entire body shape before reconciling these exits.
    if tail.kind == 6 && zeroGrowthExit(units, defining, root, all_params[..all_params_len], tail) {
        return tail;
    }
    // The final expression has already been summarized. Still traverse
    // all its children for mutations and embedded early returns.
    var last = root;
    for _ in 0..16 {
        let n = defining.node(last);
        if n.tag != core::Tag.block_ && n.tag != core::Tag.suite { break; }
        let statements = defining.children(last);
        if statements.len == 0 { break; }
        last = statements[statements.len - 1];
    }
    let graph, error = squid_check_frozen_core_validation::initGraph(defining);
    var budget: i64 = 2048;
    if error != err::Error.none || !checkEarlyReturnsAgree(units, graph, all_params[..all_params_len],
        root, graph.vertex(Kind.node, root), tail, selection, depth, budget, last) { return ReturnLenSummary {..}; }
    if tail.kind == 5 {
        let arg = applicationArgument(caller, call, arity, tail.param_idx);
        let method = collectionMethod(units, defining, tail.member, caller, arg);
        if !isLengthMethod(units, method) { return ReturnLenSummary {..}; }
        return ReturnLenSummary {kind: 1, param_idx: tail.param_idx, ..};
    }
    return tail;
}

// A user record can have an unrelated field called to_array. Only the
// standard view projection has the one-element-per-input guarantee.
fn viewMaterialization(m: const Module&, receiver: u32, member: const u8[:]) -> bool {
    if member != "to_array" { return false; }
    let kind = storage::info(m.types, m.typeOf(receiver));
    return kind.present && storage::isView(kind.value.kind);
}

fn isCollectionType(m: const Module&, raw_ty: u32) -> bool {
    if raw_ty == 0 { return false; }
    var ty = raw_ty;
    if m.types.node(ty).tag == types::Tag.usage { ty = m.types.node(ty).a; }
    ty = storage::unwrapShared(m.types, ty);
    if storage::arrayElement(m.types, ty).present { return true; }
    let info = storage::info(m.types, ty);
    return info.present && (info.value.kind == storage::seq || storage::isView(info.value.kind));
}

// Splitting partitions a sequence. Concatenating each part exactly once
// preserves the original length, regardless of order or reversal.
recursive fn consumeParts(m: const Module&, id: u32, parts: u32[:], depth: u32 = 0) -> bool {
    if id == 0 || depth > 16 { return false; }
    let b = local(m, id);
    if b != 0 {
        for i in 0..parts.len {
            if parts[i] == b { parts[i] = 0; return true; }
        }
        return false;
    }
    let n = m.node(id);
    if n.tag != core::Tag.storage { return false; }
    let args = m.children(id);
    if n.c == ops::opCode(ops::Op.reverse) { return consumeParts(m, args[0], parts, depth + 1); }
    return n.c == ops::opCode(ops::Op.concat) && consumeParts(m, args[0], parts, depth + 1) &&
        consumeParts(m, args[1], parts, depth + 1);
}

fn rejoinedParameter(m: const Module&, root: u32, params: const u32[:]) -> i64 {
    let n = m.node(root);
    if n.tag != core::Tag.suite && n.tag != core::Tag.block_ { return -1; }
    let stmts = m.children(root);
    var parts: u32[16] = [0; 16];
    if stmts.len < 2 || stmts.len > parts.len { return -1; }
    var param: i64 = -1;
    var budget: i64 = 64;
    for stmt, i in stmts[..stmts.len - 1] {
        let bind = m.node(stmt);
        if bind.tag != core::Tag.pattern_bind || bind.c != 0 || m.pattern(bind.a).tag != core::PatternTag.product { return -1; }
        let split = m.node(bind.b);
        if split.tag != core::Tag.storage || split.c != ops::opCode(ops::Op.split) { return -1; }
        let args = m.children(bind.b);
        let source = local(m, args[0]);
        if source == 0 || !appendOperand(m, args[1], budget) { return -1; }
        if i == 0 {
            param = findParamIndex(params, source);
            if param < 0 { return -1; }
            parts[0] = source;
        }
        let pair = m.patternChildren(bind.a);
        if pair.len != 2 { return -1; }
        let left = m.pattern(pair[0]);
        let right = m.pattern(pair[1]);
        if left.tag != core::PatternTag.bind || right.tag != core::PatternTag.bind || left.a == 0 || right.a == 0 { return -1; }
        var j: i64 = 0;
        while j <= i && parts[j] != source { j++; }
        if j > i { return -1; }
        parts[j] = left.a;
        parts[i + 1] = right.a;
    }
    let result = squid_direct_function::scratchReturned(m, stmts[stmts.len - 1]);
    if !consumeParts(m, result, parts[..stmts.len]) { return -1; }
    for b in parts { if b != 0 { return -1; } }
    return param;
}

fn exactPow2Shift(v: u32) -> u32, bool {
    if v == 0 || (v & (v - 1)) != 0 { return 0, false; }
    var t = v;
    var k: u32 = 0;
    while (t & 1) == 0 {
        t >>= 1;
        k += 1;
    }
    return k, true;
}

fn unwrapSelfUpdate(m: const Module&, expr: u32, in_b: u32) -> u32, u32 {
    if expr != 0 && m.node(expr).tag == core::Tag.update &&
        m.updateSelectors(expr).len == 0 && m.updatePath(expr).len == 0 {
        let uinfo = m.updateInfo(expr);
        if local(m, uinfo.root) == in_b {
            let sb = if uinfo.self_binding != 0 { uinfo.self_binding } else { in_b };
            return uinfo.value, sb;
        }
        return 0, 0;
    }
    return expr, in_b;
}

fn singleFixedAppendOn(units: const Module[:], m: const Module&, body_id: u32, in_b: u32, out_b: u32) -> u32 {
    let stmt = singleStatement(m, body_id);
    if stmt == 0 || m.node(stmt).tag != core::Tag.bind || m.node(stmt).a != out_b { return 0; }
    let val, recv_b = unwrapSelfUpdate(m, m.node(stmt).b, in_b);
    var budget: i64 = 128;
    if val == 0 || !appendOperand(m, val, budget) { return 0; }
    let vn = m.node(val);
    if vn.tag == core::Tag.storage {
        let args = m.children(val);
        if args.len == 2 && local(m, args[0]) == recv_b { return storageAppend(m, vn.c, args[1]); }
        return 0;
    }
    if vn.tag == core::Tag.call || vn.tag == core::Tag.apply {
        let target, cargc = lengthCallTarget(units, m, val);
        if cargc == 2 && target.binding != 0 {
            let a0 = applicationArgument(m, val, 2, 0);
            let a1 = applicationArgument(m, val, 2, 1);
            if local(m, a0) == recv_b { return fixedAppend(units, m, target, [a0, a1]); }
        }
    }
    return 0;
}

fn isEmptySuite(m: const Module&, id: u32) -> bool {
    if id == 0 { return true; }
    let n = m.node(id);
    return (n.tag == core::Tag.suite || n.tag == core::Tag.block_) && m.children(id).len == 0;
}

struct AppendMasks {
    count_p: i64 = -1,
    keys: u32[16] = [0; 16],
    values: u32[16] = [0; 16],
    count: i64 = 0,
}

fn lookupMask(m: const Module&, params: const u32[:], masks: AppendMasks&, b: u32) -> u32, bool {
    if b == 0 { return 0, false; }
    for i in 0..masks.count { if masks.keys[i] == b { return masks.values[i], true; } }
    let pi = findParamIndex(params, b);
    if pi >= 0 && m.binding(b).ty == types::u32_type {
        if masks.count_p < 0 { masks.count_p = pi; }
        if masks.count_p == pi { return 0xffffffff, true; }
    }
    return 0, false;
}

fn recordMask(masks: AppendMasks&, b: u32, mask: u32) {
    if b == 0 { return; }
    for i in 0..masks.count { if masks.keys[i] == b { masks.values[i] = mask; return; } }
    if masks.count < masks.keys.len {
        masks.keys[masks.count] = b;
        masks.values[masks.count] = mask;
        masks.count++;
    }
}

fn matchMaskedU32(units: const Module[:], m: const Module&, params: const u32[:], masks: AppendMasks&,
    node_id: u32, self_b: u32, self_root: u32) -> u32, bool {
    if node_id == 0 { return 0, false; }
    let en = m.node(node_id);
    let op = scalarOperator(units, m, en);
    if op == core::Op.bit_and {
        var lb = local(m, en.a);
        if lb != 0 && lb == self_b { lb = self_root; }
        var rb = local(m, en.b);
        if rb != 0 && rb == self_b { rb = self_root; }
        let lm, lok = lookupMask(m, params, masks, lb);
        let rc, rk = sameConstU32(m, [], en.b);
        if lok && rk { return lm & rc, true; }
        let rm, rok = lookupMask(m, params, masks, rb);
        let lc, lk = sameConstU32(m, [], en.a);
        if rok && lk { return rm & lc, true; }
        return 0, false;
    }
    var b = local(m, node_id);
    if b != 0 && b == self_b { b = self_root; }
    return lookupMask(m, params, masks, b);
}

fn bitmaskAppendSummary(units: const Module[:], m: const Module&, params: const u32[:], root: u32) -> ReturnLenSummary {
    let n = m.node(root);
    if n.tag != core::Tag.suite && n.tag != core::Tag.block_ { return ReturnLenSummary {..}; }
    let stmts = m.children(root);
    if stmts.len < 2 || stmts.len > 24 { return ReturnLenSummary {..}; }
    var dst_p: i64 = -1;
    var cur_dst: u32 = 0;
    var covered: u32 = 0;
    var masks = AppendMasks {};
    for stmt in stmts[..stmts.len - 1] {
        let sn = m.node(stmt);
        if sn.tag == core::Tag.bind {
            if sn.b != 0 && m.node(sn.b).tag == core::Tag.update &&
                m.updateSelectors(sn.b).len == 0 && m.updatePath(sn.b).len == 0 {
                let uinfo = m.updateInfo(sn.b);
                let rb = local(m, uinfo.root);
                let mask, ok = matchMaskedU32(units, m, params, masks, uinfo.value, uinfo.self_binding, rb);
                if ok { recordMask(masks, sn.a, mask); continue; }
                return ReturnLenSummary {..};
            }
            let mask, ok = matchMaskedU32(units, m, params, masks, sn.b, 0, 0);
            if ok { recordMask(masks, sn.a, mask); continue; }
            return ReturnLenSummary {..};
        }
        if sn.tag == core::Tag.loop_ {
            let linfo = m.loopInfo(stmt);
            if linfo.kind != core::LoopKind.range || linfo.can_exit { return ReturnLenSummary {..}; }
            let f0, kf0 = sameConstU32(m, [], linfo.first);
            if !kf0 || f0 != 0 { return ReturnLenSummary {..}; }
            let carries = m.loopCarries(stmt);
            if carries.len != 1 { return ReturnLenSummary {..}; }
            let carry = carries[0];
            if dst_p < 0 {
                let pi = findParamIndex(params, carry.incoming);
                if pi < 0 || !isCollectionType(m, m.binding(carry.incoming).ty) { return ReturnLenSummary {..}; }
                dst_p = pi;
                cur_dst = carry.incoming;
            } else if carry.incoming != cur_dst {
                return ReturnLenSummary {..};
            }
            let chunk = singleFixedAppendOn(units, m, linfo.body, carry.iteration, carry.backedge);
            let k, is_p2 = exactPow2Shift(chunk);
            if !is_p2 || k >= 32 { return ReturnLenSummary {..}; }
            let en = m.node(linfo.end);
            let eop = scalarOperator(units, m, en);
            var bits: u32 = 0;
            if eop == core::Op.shift_right {
                let sh, ksh = sameConstU32(m, [], en.b);
                if !ksh || sh != k { return ReturnLenSummary {..}; }
                let em, eok = matchMaskedU32(units, m, params, masks, en.a, 0, 0);
                if !eok { return ReturnLenSummary {..}; }
                bits = em & (if k == 0 { 0xffffffff } else { 0xffffffff << k });
            } else if k == 0 {
                let em, eok = matchMaskedU32(units, m, params, masks, linfo.end, 0, 0);
                if !eok { return ReturnLenSummary {..}; }
                bits = em;
            } else {
                return ReturnLenSummary {..};
            }
            if bits == 0 || (covered & bits) != 0 { return ReturnLenSummary {..}; }
            covered |= bits;
            cur_dst = carry.outgoing;
            continue;
        }
        if sn.tag == core::Tag.if_stmt {
            if !isEmptySuite(m, sn.c) { return ReturnLenSummary {..}; }
            let merges = m.branchMerges(stmt);
            if merges.len != 1 { return ReturnLenSummary {..}; }
            let mg = merges[0];
            if dst_p < 0 {
                let pi = findParamIndex(params, mg.else_binding);
                if pi < 0 || !isCollectionType(m, m.binding(mg.else_binding).ty) { return ReturnLenSummary {..}; }
                dst_p = pi;
                cur_dst = mg.else_binding;
            } else if mg.else_binding != cur_dst {
                return ReturnLenSummary {..};
            }
            let chunk = singleFixedAppendOn(units, m, sn.b, cur_dst, mg.then_binding);
            let k, is_p2 = exactPow2Shift(chunk);
            if !is_p2 || k >= 32 { return ReturnLenSummary {..}; }
            let cn = m.node(sn.a);
            if scalarOperator(units, m, cn) != core::Op.not_equal { return ReturnLenSummary {..}; }
            var test_expr: u32 = 0;
            let rc, rk = sameConstU32(m, [], cn.b);
            let lc, lk = sameConstU32(m, [], cn.a);
            if rk && rc == 0 { test_expr = cn.a; }
            else if lk && lc == 0 { test_expr = cn.b; }
            else { return ReturnLenSummary {..}; }
            let bits, ok = matchMaskedU32(units, m, params, masks, test_expr, 0, 0);
            let want_bit: u32 = (1 as u32) << k;
            if !ok || bits != want_bit || (covered & want_bit) != 0 { return ReturnLenSummary {..}; }
            covered |= want_bit;
            cur_dst = mg.result;
            continue;
        }
        return ReturnLenSummary {..};
    }
    let ret = squid_direct_function::scratchReturned(m, stmts[stmts.len - 1]);
    if dst_p < 0 || masks.count_p < 0 || covered != 0xffffffff || local(m, ret) != cur_dst {
        return ReturnLenSummary {..};
    }
    return ReturnLenSummary {kind: 6, param_idx: dst_p, const_len: masks.count_p as u32, ..};
}

fn matchStorageForwardCall(units: const Module[:], m: const Module&, val: u32, op: ops::Op) -> u32, u32, bool {
    if val == 0 { return 0, 0, false; }
    let vn = m.node(val);
    if vn.tag == core::Tag.storage && vn.c == ops::opCode(op) {
        let args = m.children(val);
        if args.len == 2 { return args[0], args[1], true; }
        return 0, 0, false;
    }
    if vn.tag == core::Tag.call || vn.tag == core::Tag.apply {
        let target, cargc = lengthCallTarget(units, m, val);
        if cargc == 2 && target.binding != 0 && target.unit != 0 && target.unit <= units.len {
            let tdef .= units[target.unit - 1];
            let tbody .= tdef.body(target.binding);
            if tbody && tbody.is_function && !tbody.runtime &&
                squid_direct_function::forwardsStorageOp(tdef, tbody, op, 2) {
                return applicationArgument(m, val, 2, 0), applicationArgument(m, val, 2, 1), true;
            }
        }
    }
    return 0, 0, false;
}

fn resizeToParamSummary(units: const Module[:], m: const Module&, params: const u32[:], root: u32, calls: u32) -> ReturnLenSummary {
    let n = m.node(root);
    if n.tag != core::Tag.suite && n.tag != core::Tag.block_ { return ReturnLenSummary {..}; }
    let stmts = m.children(root);
    if stmts.len != 4 { return ReturnLenSummary {..}; }
    // stmt 0: `let cur = dst.length`
    let s0 = m.node(stmts[0]);
    if s0.tag != core::Tag.bind || s0.a == 0 || s0.b == 0 { return ReturnLenSummary {..}; }
    let cur_b = s0.a;
    let dst_b = lengthOwner(units, m, s0.b);
    let dst_p = findParamIndex(params, dst_b);
    if dst_p < 0 { return ReturnLenSummary {..}; }
    // stmt 1: `if cur < target:` (grow branch, empty else)
    let s1 = m.node(stmts[1]);
    if s1.tag != core::Tag.if_stmt || !isEmptySuite(m, s1.c) { return ReturnLenSummary {..}; }
    let c1 = m.node(s1.a);
    let op1 = scalarOperator(units, m, c1);
    var target_b: u32 = 0;
    if op1 == core::Op.less && local(m, c1.a) == cur_b { target_b = local(m, c1.b); }
    else if op1 == core::Op.greater && local(m, c1.b) == cur_b { target_b = local(m, c1.a); }
    else { return ReturnLenSummary {..}; }
    let target_p = findParamIndex(params, target_b);
    if target_p < 0 || m.binding(target_b).ty != types::u32_type { return ReturnLenSummary {..}; }
    let mg1 = m.branchMerges(stmts[1]);
    if mg1.len != 1 || mg1[0].else_binding != dst_b { return ReturnLenSummary {..}; }
    let then1 = m.node(s1.b);
    if then1.tag != core::Tag.suite && then1.tag != core::Tag.block_ { return ReturnLenSummary {..}; }
    var extra_b: u32 = 0;
    var grow_dst = dst_b;
    var grew_exact = false;
    for ts in m.children(s1.b) {
        let tn = m.node(ts);
        if tn.tag != core::Tag.bind || tn.a == 0 || tn.b == 0 { return ReturnLenSummary {..}; }
        let bn = m.node(tn.b);
        if scalarOperator(units, m, bn) == core::Op.sub &&
            local(m, bn.a) == target_b && local(m, bn.b) == cur_b {
            extra_b = tn.a;
            continue;
        }
        let val, recv_b = unwrapSelfUpdate(m, tn.b, grow_dst);
        if val == 0 { return ReturnLenSummary {..}; }
        let ra0, _, is_res = matchStorageForwardCall(units, m, val, ops::Op.reserve);
        if is_res && local(m, ra0) == recv_b {
            grow_dst = tn.a;
            continue;
        }
        if m.node(val).tag == core::Tag.call || m.node(val).tag == core::Tag.apply {
            let ct, cc = lengthCallTarget(units, m, val);
            let csum = summarizeCalleeReturnLength(units, m, val, ct, cc, calls + 1);
            if csum.kind == 6 && csum.param_idx < cc && (csum.const_len as i64) < cc && !grew_exact {
                let d_arg = applicationArgument(m, val, cc, csum.param_idx);
                let c_arg = applicationArgument(m, val, cc, csum.const_len as i64);
                let c_ok = (extra_b != 0 && local(m, c_arg) == extra_b) ||
                    (scalarOperator(units, m, m.node(c_arg)) == core::Op.sub &&
                     local(m, m.node(c_arg).a) == target_b && local(m, m.node(c_arg).b) == cur_b);
                if local(m, d_arg) == recv_b && c_ok {
                    grow_dst = tn.a;
                    grew_exact = true;
                    continue;
                }
            }
        }
        return ReturnLenSummary {..};
    }
    if !grew_exact || grow_dst != mg1[0].then_binding { return ReturnLenSummary {..}; }
    let after_grow = mg1[0].result;
    // stmt 2: `if cur > target:` (truncate branch, empty else)
    let s2 = m.node(stmts[2]);
    if s2.tag != core::Tag.if_stmt || !isEmptySuite(m, s2.c) { return ReturnLenSummary {..}; }
    let c2 = m.node(s2.a);
    let op2 = scalarOperator(units, m, c2);
    if !((op2 == core::Op.greater && local(m, c2.a) == cur_b && local(m, c2.b) == target_b) ||
         (op2 == core::Op.less && local(m, c2.b) == cur_b && local(m, c2.a) == target_b)) {
        return ReturnLenSummary {..};
    }
    let mg2 = m.branchMerges(stmts[2]);
    if mg2.len != 1 || mg2[0].else_binding != after_grow { return ReturnLenSummary {..}; }
    let t2_stmt = singleStatement(m, s2.b);
    if t2_stmt == 0 || m.node(t2_stmt).tag != core::Tag.bind || m.node(t2_stmt).a != mg2[0].then_binding {
        return ReturnLenSummary {..};
    }
    let t2_val, t2_recv = unwrapSelfUpdate(m, m.node(t2_stmt).b, after_grow);
    let ta0, ta1, is_tr = matchStorageForwardCall(units, m, t2_val, ops::Op.truncate);
    if !is_tr || local(m, ta0) != t2_recv || local(m, ta1) != target_b { return ReturnLenSummary {..}; }
    // stmt 3: `return dst`
    let ret = squid_direct_function::scratchReturned(m, stmts[3]);
    if local(m, ret) != mg2[0].result { return ReturnLenSummary {..}; }
    return ReturnLenSummary {kind: 2, param_idx: target_p, ..};
}

recursive fn callLengthExpr(units: const Module[:], m: const Module&, id: u32) -> u32, u32, u32 {
    if !isCollectionType(m, m.typeOf(id)) { return 0, 0, 0; }
    // Returns (same_owner_node, exact_len_node, add_const):
    // - same_owner_node != 0: result.length == same_owner_node.length + add_const
    // - exact_len_node != 0: result.length == exact_len_node
    let target, cargc = lengthCallTarget(units, m, id);
    if target.binding != 0 {
        let count = if cargc == 2 { fixedAppend(units, m, target, [applicationArgument(m, id, cargc, 0), applicationArgument(m, id, cargc, 1)]) } else { 0 };
        if count > 0 { return applicationArgument(m, id, cargc, 0), 0, count; }
        let sum = summarizeCalleeReturnLength(units, m, id, target, cargc);
        if sum.kind == 1 && sum.param_idx < cargc && isCollectionType(m, m.typeOf(applicationArgument(m, id, cargc, sum.param_idx))) {
            return applicationArgument(m, id, cargc, sum.param_idx), 0, sum.add_const;
        }
        if sum.kind == 2 && sum.param_idx < cargc {
            return 0, applicationArgument(m, id, cargc, sum.param_idx), 0;
        }
    }
    return 0, 0, 0;
}

fn matchConstScaledFactor(units: const Module[:], m: const Module&, definitions: const u32[:], expr: u32) -> u32, u64, bool {
    let src = origin(m, definitions, expr);
    if src == 0 { return 0, 1, false; }
    let n = m.node(src);
    if n.ty != types::u32_type || (n.tag != core::Tag.scalar && n.tag != core::Tag.associated) { return 0, 1, false; }
    if scalarOperator(units, m, n) != core::Op.mul { return 0, 1, false; }
    let ca, ka = sameConstU32InUnits(units, m, definitions, n.a);
    if ka { return n.b, ca as u64, true; }
    let cb, kb = sameConstU32InUnits(units, m, definitions, n.b);
    if kb { return n.a, cb as u64, true; }
    return 0, 1, false;
}

fn sameMulTerms(units: const Module[:], m: const Module&, definitions: const u32[:], expr: u32, a: u32, b: u32) -> bool {
    let src = origin(m, definitions, expr);
    if src == 0 { return false; }
    let n = m.node(src);
    if n.ty != types::u32_type || (n.tag != core::Tag.scalar && n.tag != core::Tag.associated) { return false; }
    if scalarOperator(units, m, n) != core::Op.mul { return false; }
    if (sameTerm(units, m, definitions, n.a, a) && sameTerm(units, m, definitions, n.b, b)) ||
        (sameTerm(units, m, definitions, n.a, b) && sameTerm(units, m, definitions, n.b, a)) {
        return true;
    }
    // Constant-factor associativity: `(x * c1) * c2 == x * (c1 * c2)` when `c1 * c2 <= 0xffffffff`.
    let ex, ec, eok = matchConstScaledFactor(units, m, definitions, src);
    if !eok { return false; }
    let cb, kb = sameConstU32InUnits(units, m, definitions, b);
    if kb {
        let ax, ac, aok = matchConstScaledFactor(units, m, definitions, a);
        if aok && ac <= 0xffffffff && (cb as u64) <= 0xffffffff && ac * (cb as u64) == ec &&
            sameTerm(units, m, definitions, ex, ax) {
            return true;
        }
    }
    let ca, ka = sameConstU32InUnits(units, m, definitions, a);
    if ka {
        let bx, bc, bok = matchConstScaledFactor(units, m, definitions, b);
        if bok && bc <= 0xffffffff && (ca as u64) <= 0xffffffff && bc * (ca as u64) == ec &&
            sameTerm(units, m, definitions, ex, bx) {
            return true;
        }
    }
    return false;
}

fn ownerExactLengthNode(units: const Module[:], m: const Module&, definitions: const u32[:], owner_node: u32) -> u32 {
    var cur = owner_node;
    var cur_b: u32 = 0;
    var hops: i64 = 0;
    let bindings = m.bindings.len;
    let has_tables = definitions.len == tables * bindings;
    while (cur != 0 || cur_b != 0) && hops < 10 {
        hops++;
        if cur_b != 0 {
            if (cur_b as i64) < definitions.len && definitions[cur_b] != 0 {
                cur = definitions[cur_b];
                cur_b = 0;
            } else if has_tables {
                let lid = definitions[2 * bindings + cur_b];
                var stepped_b = false;
                if lid != 0 && (lid as i64) < m.nodes.len {
                    let ln = m.node(lid);
                    if ln.tag == core::Tag.loop_ || ln.tag == core::Tag.comptime_for {
                        for carry, ordinal in lengthCarries(m, lid) {
                            if (cur_b == carry.iteration || cur_b == carry.outgoing) &&
                                loopKeepsLength(m, definitions, lid, carry, ordinal, cur_b == carry.outgoing, true, units) {
                                if carry.incoming != 0 && carry.incoming != cur_b {
                                    cur_b = carry.incoming;
                                    stepped_b = true;
                                    break;
                                }
                            }
                        }
                    }
                }
                if stepped_b { continue; }
                break;
            } else {
                break;
            }
        }
        let src = origin(m, definitions, cur);
        let n = m.node(src);
        if n.tag == core::Tag.reference && has_tables {
            let rb = local(m, src);
            if rb != 0 && (definitions[rb] != 0 || definitions[2 * bindings + rb] != 0) {
                cur = 0;
                cur_b = rb;
                continue;
            }
        }
        if n.tag == core::Tag.array_op {
            let aop = m.arrayOperation(src);
            let args = m.children(src);
            if (aop == collections::Op.fill || aop == collections::Op.generate) && args.len != 0 {
                return args[0];
            }
            if (aop == collections::Op.set ||
                aop == collections::Op.simd_store ||
                aop == collections::Op.simd_store_u8x16 ||
                aop == collections::Op.simd_store_f64x2 ||
                aop == collections::Op.simd_store_u16x8 ||
                aop == collections::Op.simd_store_u64x2 ||
                aop == collections::Op.store_u32_le ||
                aop == collections::Op.store_u64_le) && args.len != 0 {
                cur = args[0]; continue;
            }
        }
        if n.tag == core::Tag.storage {
            let args = m.children(src);
            if n.c == ops::opCode(ops::Op.ramp) && args.len >= 3 { return args[2]; }
            if n.c == ops::opCode(ops::Op.repeat) && args.len >= 2 { return args[0]; }
            if (n.c == ops::opCode(ops::Op.copy) ||
                n.c == ops::opCode(ops::Op.reserve) ||
                n.c == ops::opCode(ops::Op.reverse) ||
                n.c == ops::opCode(ops::Op.swap) ||
                n.c == ops::opCode(ops::Op.from_frozen)) && args.len != 0 {
                cur = args[0]; continue;
            }
        }
        if n.tag == core::Tag.spark {
            let sinfo = m.sparkInfo(src);
            if sinfo.is_range && sinfo.init == 0 && m.sparkExtraDimCount(src) == 0 {
                let c0, k0 = sameConstU32(m, definitions, sinfo.source);
                if k0 && c0 == 0 { return sinfo.end; }
            }
        }
        if n.tag == core::Tag.update {
            let up = m.updateSelectors(src);
            if up.len != 0 && up[0].kind == core::UpdateKind.index {
                cur = m.updateInfo(src).root; continue;
            }
        }
        if n.tag == core::Tag.project || n.tag == core::Tag.call || n.tag == core::Tag.apply {
            if n.tag == core::Tag.call {
                let fsz, _ = arrayConstructor(units, m, src, collections::Op.fill);
                if fsz != 0 { return fsz; }
                let gsz, _ = arrayConstructor(units, m, src, collections::Op.generate);
                if gsz != 0 { return gsz; }
            }
            let same_o, exact_l, add_c = callLengthExpr(units, m, src);
            if exact_l != 0 { return exact_l; }
            if same_o != 0 && add_c == 0 { cur = same_o; continue; }
        }
        break;
    }
    return 0;
}

// A strict row bound of floor(length / stride) leaves room for every
// column below stride, even when the last row is incomplete. In particular
// (row + 1) * stride <= length, so neither the product nor the offset wraps.
fn rowCapacity(units: const Module[:], m: const Module&, definitions: const u32[:], bound: u32) -> u32, u32 {
    let source = origin(m, definitions, bound);
    if source == 0 { return 0, 0; }
    let n = m.node(source);
    if n.ty != types::u32_type || (n.tag != core::Tag.scalar && n.tag != core::Tag.associated) ||
        scalarOperator(units, m, n) != core::Op.div { return 0, 0; }
    return lengthOwner(units, m, origin(m, definitions, n.a)), n.b;
}

fn isRowCapacity(units: const Module[:], m: const Module&, definitions: const u32[:],
                 owner: u32, bound: u32, stride: u32) -> bool {
    let measured, width = rowCapacity(units, m, definitions, bound);
    return measured != 0 && sameTerm(units, m, definitions, width, stride) &&
        keepsLength(m, definitions, owner, measured);
}

fn loopItemBinding(m: const Module&, loop_id: u32) -> u32 {
    let pattern = m.loopInfo(loop_id).pattern;
    if pattern == 0 || m.pattern(pattern).tag != core::PatternTag.bind { return 0; }
    return m.pattern(pattern).a;
}

// Never follow synthetic length-only definitions for array contents.
fn directDefinition(m: const Module&, definitions: const u32[:], binding: u32) -> u32 {
    if binding == 0 || binding >= definitions.len || definitions[binding] != m.binding(binding).initializer { return 0; }
    return definitions[binding];
}

fn elementRead(m: const Module&, id: u32) -> u32, u32 {
    let array, index = readOperands(m, id);
    if array == 0 { return 0, 0; }
    return local(m, array), index;
}

// Follow scalar lets, but never look through a length-preserving change
// to the indices themselves. Even one element write can invalidate the scan.
fn elementSource(m: const Module&, definitions: const u32[:], value: u32, facts: const Fact[:],
    units: const Module[:] = []) -> u32 {
    var source = origin(m, definitions, value);
    for _ in 0..8 {
        if source == 0 { return 0; }
        let init = directDefinition(m, definitions, local(m, source));
        if init == 0 || init == source { break; }
        source = init;
    }
    let arr_node, _ = readOperands(m, source);
    if arr_node != 0 { return contentRoot(m, definitions, local(m, fullViewReceiver(m, arr_node))); }
    if units.len != 0 && m.node(source).tag == core::Tag.apply {
        let receiver, _, generic = methodReadOperands(units, m, source);
        if receiver != 0 && !generic { return contentRoot(m, definitions, local(m, fullViewReceiver(m, receiver))); }
    }
    let binding = local(m, source);
    if binding != 0 {
        for &fact in facts {
            if fact.element_binding == binding { return contentRoot(m, definitions, fact.element_source); }
        }
    }
    return 0;
}

// A synthetic definition for a loop or merge describes only its length.
fn contentRoot(m: const Module&, definitions: const u32[:], binding: u32) -> u32 {
    var cur = binding;
    for _ in 0..8 {
        let init = directDefinition(m, definitions, cur);
        if init == 0 { break; }
        let next = local(m, fullViewReceiver(m, init));
        if next == 0 || next == cur { break; }
        cur = next;
    }
    return cur;
}

// A bound mapped from a callee can name a collection argument directly,
// without a length expression in the caller's Core.
fn indexBoundOwner(units: const Module[:], m: const Module&, definitions: const u32[:], bound: u32) -> u32 {
    if bound == 0 { return 0; }
    if isCollectionType(m, m.typeOf(bound)) {
        let lb = local(m, bound);
        if lb != 0 { return lb; }
        let bn = m.node(bound);
        if bn.tag == core::Tag.storage && bn.c == ops::opCode(ops::Op.full_view) {
            let ch = m.children(bound);
            if ch.len >= 1 { return local(m, ch[0]); }
        }
        return 0;
    }
    return lengthOwner(units, m, origin(m, definitions, bound));
}

fn sameIndexBound(units: const Module[:], m: const Module&, definitions: const u32[:], a: u32, b: u32) -> bool {
    if a == 0 || b == 0 { return false; }
    if !isCollectionType(m, m.typeOf(a)) && !isCollectionType(m, m.typeOf(b)) {
        return sameTerm(units, m, definitions, a, b);
    }
    let left = indexBoundOwner(units, m, definitions, a);
    let right = indexBoundOwner(units, m, definitions, b);
    return keepsLength(m, definitions, left, right) || keepsLength(m, definitions, right, left);
}

// A value read from the validated list indexes either individual elements
// or complete rows. The destination may change if it keeps its length.
fn validatedIndices(units: const Module[:], m: const Module&, definitions: const u32[:],
                    owner_node: u32, indices: u32, stride: u32, facts: const Fact[:], value: u32 = 0) -> bool {
    let owner = local(m, owner_node);
    if indices == 0 { return false; }
    for &fact in facts {
        if fact.element_source != indices { continue; }
        if fact.guarded_limit != 0 && stride == 1 && owner != 0 &&
            excludesMarker(units, m, definitions, value, fact.element_marker, facts) &&
            (fact.element_other == 0 || excludesMarker(units, m, definitions, value, fact.element_other, facts)) &&
            domainFits(units, m, definitions, owner, fact.guarded_limit, facts) { return true; }
        if fact.element_limit == 0 { continue; }
        if stride == 1 {
            // The producer may filter positions from a measured field.
            // A read from that field or an unchanged copy needs only the
            // element bound, irrespective of how many positions survived.
            let term = origin(m, definitions, fact.element_limit);
            if term != 0 && m.node(term).tag == core::Tag.call {
                var field = origin(m, definitions, owner_node);
                let node = m.node(field);
                if node.tag == core::Tag.storage && node.c == ops::opCode(ops::Op.copy) {
                    field = m.children(field)[0];
                }
                let path = projectedOwner(m, field);
                if measuresField(units, m, path, term, m.typeOf(field)) &&
                    lastPathInvalidation(m, definitions, path, facts) < 0 { return true; }
            }
            if owner == 0 { continue; }
            let measured = indexBoundOwner(units, m, definitions, fact.element_limit);
            if domainFits(units, m, definitions, owner, fact.element_limit, facts) { return true; }
            if measured != 0 && lastOwnerInvalidation(m, definitions, measured, facts) >= 0 { continue; }
            if ownerLenLeFact(units, m, definitions, measured, owner, facts) { return true; }
            let exact = ownerExactLengthNode(units, m, definitions, owner_node);
            if sameIndexBound(units, m, definitions, fact.element_limit, exact) { return true; }
            for &size in facts {
                if size.exact_len_owner == 0 || size.exact_len_start != 0 { continue; }
                if size.exact_len_owner == owner &&
                    sameIndexBound(units, m, definitions, fact.element_limit, size.exact_len_node) { return true; }
                // A filtered index into a checked field also indexes an
                // independent allocation of its checked size.
                if size.exact_len_owner == measured && exact != 0 &&
                    sameIndexBound(units, m, definitions, exact, size.exact_len_node) &&
                    lastOwnerInvalidation(m, definitions, measured, facts) < 0 { return true; }
            }
        } else {
            let table, divisor = rowCapacity(units, m, definitions, fact.element_limit);
            let width, known = sameConstU32(m, definitions, divisor);
            if !known || width != stride { continue; }
            if keepsLength(m, definitions, owner, table) { return true; }
        }
    }
    return false;
}

// A count can be the loop endpoint itself or the size of its allocation.
// Only correlate the same Boolean binding, never two similar predicates.
fn selectedCount(units: const Module[:], m: const Module&, definitions: const u32[:],
    count: u32, selector: u32, yes: bool, facts: const Fact[:]) -> u32 {
    let node = m.node(origin(m, definitions, count));
    if node.tag != core::Tag.if_value || node.ty != types::u32_type || local(m, node.a) != selector { return 0; }
    let part = if yes { node.b } else { node.c };
    let source = origin(m, definitions, part);
    if m.node(source).tag == core::Tag.constant { return part; }
    let measured = lengthTargetNode(units, m, source);
    if measured == 0 { return if local(m, part) != 0 { part } else { 0 }; }
    if local(m, measured) == 0 || lastOwnerInvalidation(m, definitions, local(m, measured), facts) >= 0 { return 0; }
    return part;
}

fn selectedEnd(units: const Module[:], m: const Module&, definitions: const u32[:],
    end: u32, selector: u32, yes: bool, facts: const Fact[:]) -> u32 {
    let bound = origin(m, definitions, end);
    let owner = lengthOwner(units, m, bound);
    if owner == 0 { return selectedCount(units, m, definitions, end, selector, yes, facts); }
    if lastOwnerInvalidation(m, definitions, owner, facts) >= 0 { return 0; }
    for &f in facts {
        if f.exact_len_owner == owner && f.exact_len_start == 0 {
            let size = selectedCount(units, m, definitions, f.exact_len_node, selector, yes, facts);
            if size != 0 { return size; }
        }
    }
    return 0;
}

fn selectBranchBounds(units: const Module[:], m: const Module&, definitions: const u32[:],
    condition: u32, yes: bool, facts: Fact[>..<]&) {
    let selector = local(m, condition);
    if selector == 0 { return; }
    let saved = facts.len;
    for i in 0..saved {
        let f = facts[i];
        if f.loop_end != 0 && f.index != 0 && !f.upper_only {
            let end = selectedEnd(units, m, definitions, f.loop_end, selector, yes, facts[..saved]);
            if end != 0 {
                facts.push(Fact {owner: lengthOwner(units, m, origin(m, definitions, end)),
                    index: f.index, range_end: local(m, end), loop_end: end, ..});
            }
        }
        if f.exact_len_owner != 0 && f.exact_len_start == 0 {
            let size = selectedCount(units, m, definitions, f.exact_len_node, selector, yes, facts[..saved]);
            if size != 0 && lastOwnerInvalidation(m, definitions, f.exact_len_owner, facts[..saved]) < 0 {
                facts.push(Fact {owner: 0, index: 0, exact_len_owner: f.exact_len_owner, exact_len_node: size, ..});
            }
        }
    }
}

// Each arm independently proves membership. A gathered ID needs a
// verified element bound, even if the gather itself is in range.
fn selectedIndex(units: const Module[:], m: const Module&, definitions: const u32[:],
    owner: u32, choice: core::Node, facts: const Fact[:]) -> bool {
    let selector = local(m, choice.a);
    let binding = local(m, owner);
    if selector == 0 || binding == 0 { return false; }
    for side in 0..2 {
        let value = if side == 0 { choice.b } else { choice.c };
        let source = elementSource(m, definitions, value, facts);
        if source != 0 && lastOwnerInvalidation(m, definitions, source, facts) < 0 &&
            validatedIndices(units, m, definitions, owner, source, 1, facts, value) { continue; }
        let slot = local(m, value);
        if slot == 0 { return false; }
        var bounded = false;
        for &f in facts {
            if f.index != slot || f.loop_end == 0 || f.upper_only { continue; }
            let end = selectedEnd(units, m, definitions, f.loop_end, selector, side == 0, facts);
            if end != 0 && hasLeOwnerLen(units, m, definitions, binding, end, facts) {
                bounded = true;
                break;
            }
        }
        if !bounded { return false; }
    }
    return true;
}

// Proves non-overflowing `rows * (row_mult * stride) <= cap_expr` when `cap_expr`
// is a product `ca * cb` with `rows <= ca` and `row_mult * stride <= cb` (or swapped).
fn mulFitsCapExpr(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    rows: u32,
    stride: u32,
    cap_expr: u32,
    facts: const Fact[:],
    row_mult: u64 = 1,
) -> bool {
    if cap_expr == 0 { return false; }
    let csrc = origin(m, definitions, cap_expr);
    if csrc == 0 { return false; }
    let cn = m.node(csrc);
    if cn.ty != types::u32_type || (cn.tag != core::Tag.scalar && cn.tag != core::Tag.associated) ||
        scalarOperator(units, m, cn) != core::Op.mul {
        return false;
    }
    var bs: i64 = 48;
    let rs = numberRange(units, m, definitions, stride, facts, [], bs);
    if rs.hi > 0xffffffff || row_mult * rs.hi > 0xffffffff { return false; }
    let need_s = row_mult * rs.hi;
    var ba: i64 = 48;
    let rca = numberRange(units, m, definitions, cn.a, facts, [], ba);
    var bb: i64 = 48;
    let rcb = numberRange(units, m, definitions, cn.b, facts, [], bb);
    if rca.hi > 0xffffffff || rcb.hi > 0xffffffff || rca.hi * rcb.hi > 0xffffffff { return false; }
    // The allocation product fits even if the row interval alone is too
    // wide. Use the same variable stride or compare independent intervals.
    if (need_s <= rcb.lo || (row_mult == 1 && sameTerm(units, m, definitions, stride, cn.b))) &&
        hasLeFact(units, m, definitions, rows, cn.a, facts) { return true; }
    if (need_s <= rca.lo || (row_mult == 1 && sameTerm(units, m, definitions, stride, cn.a))) &&
        hasLeFact(units, m, definitions, rows, cn.b, facts) { return true; }
    return false;
}

// Proves `rows * (row_mult * stride) <= owner.length` without U32 overflow.
fn rowsFitOwner(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    owner_node: u32,
    owner_binding: u32,
    exact_owner_len: u32,
    rows: u32,
    stride: u32,
    row_mult: u64,
    facts: const Fact[:],
) -> bool {
    if row_mult == 1 {
        if isRowCapacity(units, m, definitions, owner_binding, rows, stride) { return true; }
        let a, b, capped = matchMinExpr(units, m, definitions, rows);
        if capped && (isRowCapacity(units, m, definitions, owner_binding, a, stride) ||
            isRowCapacity(units, m, definitions, owner_binding, b, stride)) { return true; }
        var gi: i64 = facts.len;
        while gi > 0 {
            gi--;
            let gf = facts[gi];
            if gf.comparison == core::Op.none { continue; }
            if gf.comparison == core::Op.equal {
                if (sameTerm(units, m, definitions, gf.left, rows) || hasLeFact(units, m, definitions, rows, gf.left, facts)) &&
                    isRowCapacity(units, m, definitions, owner_binding, gf.right, stride) { return true; }
                if (sameTerm(units, m, definitions, gf.right, rows) || hasLeFact(units, m, definitions, rows, gf.right, facts)) &&
                    isRowCapacity(units, m, definitions, owner_binding, gf.left, stride) { return true; }
                continue;
            }
            var lo_n: u32 = 0;
            var hi_n: u32 = 0;
            if gf.comparison == core::Op.less_equal || gf.comparison == core::Op.less {
                lo_n = gf.left; hi_n = gf.right;
            } else if gf.comparison == core::Op.greater_equal || gf.comparison == core::Op.greater {
                lo_n = gf.right; hi_n = gf.left;
            }
            if lo_n != 0 && (sameTerm(units, m, definitions, lo_n, rows) || hasLeFact(units, m, definitions, rows, lo_n, facts)) {
                if isRowCapacity(units, m, definitions, owner_binding, hi_n, stride) { return true; }
            }
        }
    }

    if exact_owner_len != 0 && mulFitsCapExpr(units, m, definitions, rows, stride, exact_owner_len, facts, row_mult) {
        return true;
    }
    // After a checked [start..start+width] the endpoints are ordered.
    // The width can still be a wrapped product, so check its factors too.
    let start, end = viewEndpoints(m, definitions, owner_node);
    if start != 0 {
        let sum = m.node(origin(m, definitions, end));
        if sum.ty == types::u32_type && (sum.tag == core::Tag.scalar || sum.tag == core::Tag.associated) &&
            scalarOperator(units, m, sum) == core::Op.add {
            let width = if sameTerm(units, m, definitions, start, sum.a) { sum.b } else { sum.a };
            if viewLengthMatches(units, m, definitions, start, end, width) &&
                mulFitsCapExpr(units, m, definitions, rows, stride, width, facts, row_mult) { return true; }
        }
        let zero, known = sameConstU32(m, definitions, start);
        if known && zero == 0 && mulFitsCapExpr(units, m, definitions, rows, stride, end, facts, row_mult) { return true; }
    }
    // Path B: non-overflowing `rows * (row_mult * stride) <= owner.length`
    var b1: i64 = 64;
    let rr = numberRange(units, m, definitions, rows, facts, [], b1);
    let rs = numberRange(units, m, definitions, stride, facts, [], b1);
    if rr.hi <= 0xffffffff && rs.hi <= 0xffffffff && row_mult * rs.hi <= 0xffffffff && rr.hi * (row_mult * rs.hi) <= 0xffffffff {
        let prod_hi = rr.hi * (row_mult * rs.hi);
        if row_mult == 1 && sameMulTerms(units, m, definitions, exact_owner_len, rows, stride) { return true; }
        // (b) interval check `rr.hi * (row_mult * rs.hi) <= lengthRange(owner).lo`
        var b2: i64 = 64;
        let ol = lengthRange(units, m, definitions, owner_node, facts, b2);
        if prod_hi <= ol.lo { return true; }
        // (c) explicit guard `lo_n <= owner.length` (or symmetric `==`) where `rows * (row_mult * stride) <= lo_n`
        var hi_fi: i64 = facts.len;
        while hi_fi > 0 {
            hi_fi--;
            let hf = facts[hi_fi];
            if hf.comparison == core::Op.none { continue; }
            if hf.comparison == core::Op.equal {
                let ho_r = lengthOwner(units, m, origin(m, definitions, hf.right));
                if ho_r != 0 && keepsLength(m, definitions, owner_binding, ho_r) &&
                    mulFitsCapExpr(units, m, definitions, rows, stride, hf.left, facts, row_mult) {
                    return true;
                }
                let ho_l = lengthOwner(units, m, origin(m, definitions, hf.left));
                if ho_l != 0 && keepsLength(m, definitions, owner_binding, ho_l) &&
                    mulFitsCapExpr(units, m, definitions, rows, stride, hf.right, facts, row_mult) {
                    return true;
                }
                continue;
            }
            var lo_n: u32 = 0;
            var hi_n: u32 = 0;
            if hf.comparison == core::Op.less_equal || hf.comparison == core::Op.less {
                lo_n = hf.left; hi_n = hf.right;
            } else if hf.comparison == core::Op.greater_equal || hf.comparison == core::Op.greater {
                lo_n = hf.right; hi_n = hf.left;
            }
            if hi_n != 0 && lo_n != 0 {
                let ho = lengthOwner(units, m, origin(m, definitions, hi_n));
                if ho != 0 && keepsLength(m, definitions, owner_binding, ho) &&
                    mulFitsCapExpr(units, m, definitions, rows, stride, lo_n, facts, row_mult) {
                    return true;
                }
            }
        }
    }
    return false;
}

fn checkProductFitsOwner(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    owner_node: u32,
    owner_binding: u32,
    r: u32,
    stride: u32,
    c: u32,
    has_c: bool,
    facts: const Fact[:],
    extra_c: u32 = 0,
    has_extra_c: bool = false,
) -> bool {
    // 1. Verify 0 <= c (+ extra_c) < stride (or stride >= 1 if no offset)
    if has_extra_c {
        var b0: i64 = 64;
        let rc1 = numberRange(units, m, definitions, c, facts, [], b0);
        let rc2 = numberRange(units, m, definitions, extra_c, facts, [], b0);
        let rs = numberRange(units, m, definitions, stride, facts, [], b0);
        if rc1.hi > 0xffffffff || rc2.hi > 0xffffffff || rc1.hi + rc2.hi >= rs.lo { return false; }
    } else if has_c {
        var c_lt_s = isStrictlyLessThanNode(units, m, definitions, c, stride, facts);
        if !c_lt_s {
            var b0: i64 = 64;
            let rc = numberRange(units, m, definitions, c, facts, [], b0);
            let rs = numberRange(units, m, definitions, stride, facts, [], b0);
            c_lt_s = rc.hi < rs.lo;
        }
        if !c_lt_s { return false; }
    } else {
        var b0: i64 = 64;
        let rs = numberRange(units, m, definitions, stride, facts, [], b0);
        if rs.lo < 1 && !bindingAtLeastConst(m, definitions, local(m, stride), 1, facts) {
            // Entering a loop bounded by length / stride implies the
            // division completed. Leave its divide-by-zero trap in place.
            let row = local(m, r);
            if row == 0 { return false; }
            for &f in facts {
                if f.index == row && !f.upper_only && f.loop_end != 0 &&
                    isRowCapacity(units, m, definitions, owner_binding, f.loop_end, stride) { return true; }
            }
            return false;
        }
    }

    // 2. Find strict upper bound `rows` for `r` (`r < rows`)
    let r_b = local(m, r);
    let r_sub_base, r_sub_c, r_is_sub = matchSubConst(units, m, definitions, r, facts);
    let r_sub_b = if r_is_sub && r_sub_c >= 1 { local(m, r_sub_base) } else { 0 };
    let indices = elementSource(m, definitions, r, facts);
    var exact_owner_len = ownerExactLengthNode(units, m, definitions, owner_node);
    if exact_owner_len == 0 && owner_binding != 0 {
        for &fact in facts {
            if fact.exact_len_owner == 0 || fact.exact_len_start != 0 ||
                !keepsLength(m, definitions, owner_binding, fact.exact_len_owner) { continue; }
            if fact.exact_len_node != 0 && m.typeOf(fact.exact_len_node) == types::u32_type {
                exact_owner_len = fact.exact_len_node;
                break;
            }
        }
    }

    // Direct structural bounds on `r`: `x % d < d`, `base - k < base` (`1 <= k <= base`),
    // and half-shifted `base + i < base * 2` (`i < base`).
    let r_src = origin(m, definitions, r);
    if r_src != 0 {
        let rn = m.node(r_src);
        if rn.ty == types::u32_type && (rn.tag == core::Tag.scalar || rn.tag == core::Tag.associated) {
            let rop = scalarOperator(units, m, rn);
            if rop == core::Op.rem {
                var bd: i64 = 64;
                let rd = numberRange(units, m, definitions, rn.b, facts, [], bd);
                if rd.lo >= 1 && rowsFitOwner(units, m, definitions, owner_node, owner_binding, exact_owner_len, rn.b, stride, 1, facts) {
                    return true;
                }
            } else if rop == core::Op.sub {
                var bk: i64 = 48;
                let rk = numberRange(units, m, definitions, rn.b, facts, [], bk);
                if rk.lo >= 1 && (hasLeFact(units, m, definitions, rn.b, rn.a, facts) ||
                    isStrictlyLessThanNode(units, m, definitions, rn.b, rn.a, facts)) &&
                    rowsFitOwner(units, m, definitions, owner_node, owner_binding, exact_owner_len, rn.a, stride, 1, facts) {
                    return true;
                }
            } else if rop == core::Op.add {
                for hside in 0..2 {
                    let base_n = if hside == 0 { rn.a } else { rn.b };
                    let idx_n = if hside == 0 { rn.b } else { rn.a };
                    if isStrictlyLessThanNode(units, m, definitions, idx_n, base_n, facts) &&
                        rowsFitOwner(units, m, definitions, owner_node, owner_binding, exact_owner_len, base_n, stride, 2, facts) {
                        return true;
                    }
                }
            }
        }
    }

    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let cf = facts[fi];
        var rows: u32 = 0;
        if cf.loop_end != 0 && !cf.upper_only && cf.index != 0 && r_b != 0 && cf.index == r_b {
            rows = cf.loop_end;
        } else if cf.comparison == core::Op.less && sameTerm(units, m, definitions, cf.left, r) {
            rows = cf.right;
        } else if cf.comparison == core::Op.greater && sameTerm(units, m, definitions, cf.right, r) {
            rows = cf.left;
        } else if r_is_sub && r_sub_c >= 1 {
            if cf.loop_end != 0 && cf.index != 0 && r_sub_b != 0 && cf.index == r_sub_b {
                rows = cf.loop_end;
            } else if (cf.comparison == core::Op.less || cf.comparison == core::Op.less_equal || cf.comparison == core::Op.equal) &&
                sameTerm(units, m, definitions, cf.left, r_sub_base) {
                rows = cf.right;
            } else if (cf.comparison == core::Op.greater || cf.comparison == core::Op.greater_equal || cf.comparison == core::Op.equal) &&
                sameTerm(units, m, definitions, cf.right, r_sub_base) {
                rows = cf.left;
            }
        }
        if rows == 0 && indices != 0 && cf.element_source == indices && cf.element_limit != 0 {
            if !isCollectionType(m, m.typeOf(cf.element_limit)) {
                rows = cf.element_limit;
            } else {
                rows = ownerExactLengthNode(units, m, definitions, cf.element_limit);
                if rows == 0 {
                    let lim_owner = indexBoundOwner(units, m, definitions, cf.element_limit);
                    if lim_owner != 0 {
                        for &sf in facts {
                            if sf.exact_len_owner == lim_owner && sf.exact_len_start == 0 && sf.exact_len_node != 0 {
                                rows = sf.exact_len_node;
                                break;
                            }
                        }
                    }
                }
            }
        }
        if rows == 0 { continue; }
        if rowsFitOwner(units, m, definitions, owner_node, owner_binding, exact_owner_len, rows, stride, 1, facts) {
            return true;
        }
    }
    return false;
}

// A visited row excludes the zero arm of a guarded count. Each operand
// of min is an upper bound. Only use the guard within its own true arm.
recursive fn packetRows(units: const Module[:], m: const Module&, definitions: const u32[:],
                        binding: u32, rows: u32, stride: u32, column: u64,
                        facts: const Fact[:], depth: i64 = 0) -> bool {
    if depth > 3 { return false; }
    let bound = m.node(origin(m, definitions, rows));
    if bound.ty != types::u32_type { return false; }
    if scalarOperator(units, m, bound) == core::Op.div {
        let width, fixed = sameConstU32(m, definitions, bound.b);
        if !fixed || width != stride { return false; }
        let length, header, safe = matchSubConst(units, m, definitions, bound.a, facts);
        return safe && column < (header as u64) + stride &&
            keepsLength(m, definitions, binding, lengthOwner(units, m, origin(m, definitions, length)));
    }
    if bound.tag == core::Tag.if_value {
        let zero, known = sameConstU32(m, definitions, bound.c);
        if known && zero == 0 {
            let condition = guardFact(units, m, definitions, bound.a, true);
            return packetRows(units, m, definitions, binding, bound.b, stride, column, [condition], depth + 1);
        }
    }
    // A checked count can be smaller than the available rows. Follow
    // one comparison, just as for an explicit minimum.
    if depth == 0 && local(m, rows) != 0 {
        for f in facts {
            if f.comparison == core::Op.none { continue; }
            let limit = if local(m, f.left) == local(m, rows) { f.right } else { f.left };
            if factProvesLe(units, m, definitions, f, rows, limit) &&
                packetRows(units, m, definitions, binding, limit, stride, column, facts, depth + 1) { return true; }
        }
    }
    let a, b, capped = matchMinExpr(units, m, definitions, rows);
    return capped && (packetRows(units, m, definitions, binding, a, stride, column, facts, depth + 1) ||
        packetRows(units, m, definitions, binding, b, stride, column, facts, depth + 1));
}

// Flatten a literal header and column on either side of the row product.
// A checked subtraction bounds the input. For outputs we must independently
// exclude overflow in the allocation before using its mathematical size.
fn packetOffset(units: const Module[:], m: const Module&, definitions: const u32[:],
                owner: u32, binding: u32, index: u32, facts: const Fact[:]) -> bool {
    let first, offset, added = matchAddConst(units, m, definitions, index);
    if !added { return false; }
    let second, extra, nested = matchAddConst(units, m, definitions, first);
    let product = if nested { second } else { first };
    let column = (offset as u64) + (extra as u64);
    let row, stride, known = matchSmallMultiple(units, m, definitions, product);
    if !known || stride <= 1 || local(m, row) == 0 { return false; }
    for f in facts {
        if f.index != local(m, row) || f.loop_end == 0 || f.upper_only { continue; }
        if packetRows(units, m, definitions, binding, f.loop_end, stride, column, facts) { return true; }
        let size = ownerExactLengthNode(units, m, definitions, owner);
        let payload, header, prefixed = matchAddConst(units, m, definitions, size);
        if !prefixed || column >= (header as u64) + stride { continue; }
        let count, width, fixed = matchSmallMultiple(units, m, definitions, payload);
        if !fixed || width != stride || !hasLeFact(units, m, definitions, f.loop_end, count, facts) { continue; }
        var budget: i64 = 96;
        let limit = numberRange(units, m, definitions, count, facts, [], budget);
        if limit.hi <= (0xffffffff - header) / stride { return true; }
    }
    return false;
}

fn provenProduct(units: const Module[:], m: const Module&, definitions: const u32[:], owner_node: u32, owner_binding: u32, index_node: u32, facts: const Fact[:]) -> bool {
    if owner_binding == 0 || index_node == 0 { return false; }
    let src = origin(m, definitions, index_node);
    if src == 0 { return false; }
    let n = m.node(src);
    if n.ty != types::u32_type || (n.tag != core::Tag.scalar && n.tag != core::Tag.associated) { return false; }
    let op = scalarOperator(units, m, n);
    if op == core::Op.add {
        if packetOffset(units, m, definitions, owner_node, owner_binding, index_node, facts) { return true; }
        // Try `(prod) + c`, `c + (prod)`, and 2-layer `((prod + c1) + c2)`
        for side in 0..2 {
            let p_node = if side == 0 { n.a } else { n.b };
            let c_node = if side == 0 { n.b } else { n.a };
            let psrc = origin(m, definitions, p_node);
            let pn = m.node(psrc);
            if pn.ty == types::u32_type && (pn.tag == core::Tag.scalar || pn.tag == core::Tag.associated) {
                let pop = scalarOperator(units, m, pn);
                if pop == core::Op.mul {
                    if checkProductFitsOwner(units, m, definitions, owner_node, owner_binding, pn.a, pn.b, c_node, true, facts) ||
                        checkProductFitsOwner(units, m, definitions, owner_node, owner_binding, pn.b, pn.a, c_node, true, facts) {
                        return true;
                    }
                } else if pop == core::Op.add {
                    for iside in 0..2 {
                        let ip_node = if iside == 0 { pn.a } else { pn.b };
                        let ic_node = if iside == 0 { pn.b } else { pn.a };
                        let ipsrc = origin(m, definitions, ip_node);
                        let ipn = m.node(ipsrc);
                        if ipn.ty == types::u32_type && (ipn.tag == core::Tag.scalar || ipn.tag == core::Tag.associated) &&
                            scalarOperator(units, m, ipn) == core::Op.mul {
                            if checkProductFitsOwner(units, m, definitions, owner_node, owner_binding, ipn.a, ipn.b, ic_node, true, facts, c_node, true) ||
                                checkProductFitsOwner(units, m, definitions, owner_node, owner_binding, ipn.b, ipn.a, ic_node, true, facts, c_node, true) {
                                return true;
                            }
                        }
                    }
                }
            }
        }
    } else if op == core::Op.mul {
        if checkProductFitsOwner(units, m, definitions, owner_node, owner_binding, n.a, n.b, 0, false, facts) ||
            checkProductFitsOwner(units, m, definitions, owner_node, owner_binding, n.b, n.a, 0, false, facts) {
            return true;
        }
    }
    return false;
}

// Follow the owner backwards, recording the exact number of appended
// elements. Stop at merges, unknown calls and changes that can shrink it.
fn priorLength(units: const Module[:], m: const Module&, definitions: const u32[:],
    src: u32, facts: const Fact[:]) -> u32, u32 {
    let n = m.node(src);
    if n.tag == core::Tag.reference {
        let b = local(m, src);
        for &f in facts {
            if f.result_binding == 0 || f.result_binding != b { continue; }
            let sum, arg = selectedCallLength(units, m, f.result_call, LengthSelection {slot: f.result_slot as i64, ..});
            if sum.kind == 1 { return arg, sum.add_const; }
            break;
        }
    }
    if n.tag == core::Tag.update {
        let path = m.updateSelectors(src);
        if path.len != 0 && path[0].kind == core::UpdateKind.index { return m.updateInfo(src).root, 0; }
    }
    if n.tag == core::Tag.storage {
        let args = m.children(src);
        if args.len == 2 {
            let count = storageAppend(m, n.c, args[1]);
            if count > 0 { return args[0], count; }
        }
        if n.c == ops::opCode(ops::Op.copy) || n.c == ops::opCode(ops::Op.reserve) ||
            n.c == ops::opCode(ops::Op.reverse) || n.c == ops::opCode(ops::Op.swap) ||
            n.c == ops::opCode(ops::Op.from_frozen) { return args[0], 0; }
    }
    if n.tag == core::Tag.project || n.tag == core::Tag.call || n.tag == core::Tag.apply {
        let prior, _, added = callLengthExpr(units, m, src);
        return prior, added;
    }
    return 0, 0;
}

// An in-place append invalidates the input's exact length. Its own
// growth proof uses the history just before that operation. Reject any
// other invalidation, including a pop before the append.
fn growthHistory(m: const Module&, definitions: const u32[:], input: u32, operation: u32, facts: const Fact[:]) -> i64 {
    let inv = lastOwnerInvalidation(m, definitions, input, facts);
    if inv < 0 { return facts.len; }
    if operation == 0 || facts[inv].invalidated_by != operation ||
        lastOwnerInvalidation(m, definitions, input, facts[..inv]) >= 0 { return -1; }
    return inv;
}

// A saved length (or a value capped by it) plus offset is valid once
// more than offset elements have been appended. Reserve contributes zero.
fn lengthRoot(units: const Module[:], m: const Module&, definitions: const u32[:], owner: u32,
    index: u32, facts: const Fact[:]) -> u32, bool {
    var cur = owner;
    var root = owner;
    var added: u64 = 0;
    var base = index;
    var offset: u32 = 0;
    var active = facts;
    for _ in 0..8 {
        if cur == 0 { break; }
        let src = origin(m, definitions, cur);
        let prior, growth = priorLength(units, m, definitions, src, active);
        if prior == 0 || (growth != 0 && index == 0) { break; }
        let binding = local(m, prior);
        let history = growthHistory(m, definitions, binding, if growth > 0 { src } else { 0 }, active);
        if history < 0 { break; }
        active = active[..history];
        if added == 0 && growth != 0 {
            let term, k, known = matchAddConst(units, m, definitions, index);
            if known { base = term; offset = k; }
        }
        added += growth as u64;
        if added == 0 { root = prior; }
        else if added > (offset as u64) && hasLeOwnerLen(units, m, definitions, binding, base, active) {
            return root, true;
        }
        cur = prior;
    }
    return root, false;
}

// A successfully constructed view has exactly end - start elements.
fn viewEndpoints(m: const Module&, definitions: const u32[:], owner: u32) -> u32, u32 {
    let source = origin(m, definitions, owner);
    let node = m.node(source);
    if node.tag != core::Tag.storage || node.c != ops::opCode(ops::Op.view) {
        return 0, 0;
    }
    let args = m.children(source);
    return args[1], args[2];
}

fn viewLengthMatches(units: const Module[:], m: const Module&, definitions: const u32[:], start: u32, end: u32, bound: u32) -> bool {
    let source = origin(m, definitions, bound);
    let owner = lengthTargetNode(units, m, source);
    if owner != 0 {
        let other_start, other_end = viewEndpoints(m, definitions, owner);
        if other_start != 0 && sameTerm(units, m, definitions, start, other_start) &&
            sameTerm(units, m, definitions, end, other_end) { return true; }
    }
    let c, constant = sameConstU32(m, definitions, start);
    if constant && c == 0 && sameTerm(units, m, definitions, end, bound) { return true; }
    let node = m.node(source);
    if node.ty == types::u32_type &&
        (node.tag == core::Tag.scalar || node.tag == core::Tag.associated) &&
        scalarOperator(units, m, node) == core::Op.sub &&
        sameTerm(units, m, definitions, end, node.a) &&
        sameTerm(units, m, definitions, start, node.b) { return true; }
    let end_node = m.node(origin(m, definitions, end));
    if end_node.ty == types::u32_type &&
        (end_node.tag == core::Tag.scalar || end_node.tag == core::Tag.associated) &&
        scalarOperator(units, m, end_node) == core::Op.add {
        if sameTerm(units, m, definitions, start, end_node.a) && sameTerm(units, m, definitions, bound, end_node.b) { return true; }
        if sameTerm(units, m, definitions, start, end_node.b) && sameTerm(units, m, definitions, bound, end_node.a) { return true; }
    }
    return false;
}

fn provenViewSpan(units: const Module[:], m: const Module&, definitions: const u32[:], owner: u32, index: u32, facts: const Fact[:]) -> bool {
    let start, end = viewEndpoints(m, definitions, owner);
    let owner_b = local(m, owner);
    var exact_len: u32 = 0;
    var exact_start: u32 = 0;
    if owner_b != 0 {
        var efi: i64 = facts.len;
        while efi > 0 {
            efi--;
            let ef = facts[efi];
            if ef.exact_len_owner != 0 && keepsLength(m, definitions, owner_b, ef.exact_len_owner) {
                exact_len = ef.exact_len_node;
                exact_start = ef.exact_len_start;
                break;
            }
        }
    }
    // If b was generated with a.length, a loop over b also indexes a.
    // Follow exact sizes backwards in statement order, stopping at any
    // mutation barrier. No search over combinations of equalities.
    let index_b = local(m, index);
    if owner_b != 0 && index_b != 0 {
        var measured: u32 = 0;
        var pos = facts.len;
        while pos > 0 {
            pos--;
            let edge = facts[pos];
            if edge.invalidated != 0 { break; }
            if measured == 0 {
                if edge.index == index_b && !edge.upper_only && edge.loop_end != 0 {
                    measured = indexBoundOwner(units, m, definitions, edge.loop_end);
                }
                continue;
            }
            if edge.exact_len_owner != measured || edge.exact_len_start != 0 { continue; }
            let size = edge.exact_len_node;
            measured = indexBoundOwner(units, m, definitions, size);
            if measured == 0 { break; }
            if keepsLength(m, definitions, owner_b, measured) { return true; }
        }
    }
    if start == 0 && exact_len == 0 { return false; }
    for fact in facts {
        var bound: u32 = 0;
        if fact.loop_end != 0 && fact.index != 0 && !fact.upper_only && local(m, index) == fact.index {
            bound = fact.loop_end;
        } else if fact.comparison == core::Op.less && sameTerm(units, m, definitions, index, fact.left) {
            bound = fact.right;
        } else if fact.comparison == core::Op.greater && sameTerm(units, m, definitions, index, fact.right) {
            bound = fact.left;
        }
        if bound != 0 {
            if start != 0 && viewLengthMatches(units, m, definitions, start, end, bound) { return true; }
            if exact_len != 0 {
                if exact_start == 0 {
                    if sameIndexBound(units, m, definitions, exact_len, bound) { return true; }
                    let a, b, is_min = matchMinExpr(units, m, definitions, bound);
                    if is_min && (sameIndexBound(units, m, definitions, exact_len, a) ||
                        sameIndexBound(units, m, definitions, exact_len, b)) { return true; }
                    let bo = lengthTargetNode(units, m, origin(m, definitions, bound));
                    let bo_b = local(m, bo);
                    if bo_b != 0 {
                        for ef2 in facts {
                            if ef2.exact_len_owner != 0 && ef2.exact_len_start == 0 &&
                                keepsLength(m, definitions, bo_b, ef2.exact_len_owner) &&
                                sameIndexBound(units, m, definitions, exact_len, ef2.exact_len_node) {
                                return true;
                            }
                        }
                    }
                } else if viewLengthMatches(units, m, definitions, exact_start, exact_len, bound) {
                    return true;
                }
            }
        }
    }
    return false;
}

// An edge lo -> hi carries the guaranteed mathematical gap, zero
// for <= and one for <. Only direct U32 bindings and this current owner
// participate. Never infer ordering from a wrapping sum or stale length.
fn guardedGap(units: const Module[:], m: const Module&, definitions: const u32[:], owner: u32, index: u32, facts: const Fact[:]) -> bool {
    if owner == 0 || facts.len < 2 || facts.len > 32 { return false; }
    let base, offset, sum = matchAddConst(units, m, definitions, index);
    if !sum || offset >= 16 { return false; }
    let start = local(m, base);
    if start == 0 { return false; }
    var keys: u32[16] = [0; 16];
    var gaps: u32[16] = [0; 16];
    keys[0] = start;
    var count: i64 = 1;
    for round in 0..16 {
        var changed = false;
        for fact in facts {
            let op = fact.comparison;
            let reverse = op == core::Op.greater || op == core::Op.greater_equal;
            if !reverse && op != core::Op.less && op != core::Op.less_equal { continue; }
            let left = if reverse { fact.right } else { fact.left };
            let right = if reverse { fact.left } else { fact.right };
            if left == 0 || right == 0 || m.typeOf(left) != types::u32_type || m.typeOf(right) != types::u32_type { continue; }
            let a = local(m, left);
            if a == 0 { continue; }
            var from: i64 = 0;
            while from < count && keys[from] != a { from += 1; }
            if from == count { continue; }
            let gap = gaps[from] + (if op == core::Op.less || op == core::Op.greater { 1 } else { 0 });
            if gap > offset && lengthOwner(units, m, right) == owner { return true; }
            let b = local(m, right);
            if b == 0 { continue; }
            var to: i64 = 0;
            while to < count && keys[to] != b { to += 1; }
            if to == count {
                if count == 16 { return false; }
                keys[count] = b;
                count += 1;
            } else if gaps[to] >= gap { continue; }
            gaps[to] = gap;
            changed = true;
        }
        if !changed { break; }
    }
    return false;
}

fn access(units: const Module[:], m: const Module&, definitions: const u32[:], node: u32, owner: u32, index: u32, facts: const Fact[:]) -> Failure {
    if squid_direct_proven::isProven(m.unit, node) { return Failure {..}; }
    return elementAccess(units, m, definitions, node, owner, index, facts);
}

// A guard on a later lane covers earlier lanes only if the addition
// cannot wrap. Compare the same U32 row binding on both sides.
fn guardedProductLane(units: const Module[:], m: const Module&, definitions: const u32[:],
    owner: u32, index: u32, facts: const Fact[:]) -> bool {
    let base, lane, added = matchAddConst(units, m, definitions, index);
    let product = if added { base } else { index };
    let row, stride, known = matchSmallMultiple(units, m, definitions, product);
    if !known || local(m, row) == 0 { return false; }
    for &f in facts {
        if f.owner == 0 || f.upper_only { continue; }
        let bound = if f.comparison == core::Op.less { f.left }
            else if f.comparison == core::Op.greater { f.right } else { 0 };
        if bound == 0 || !keepsLength(m, definitions, owner, f.owner) ||
            lastOwnerInvalidation(m, definitions, f.owner, facts) >= 0 { continue; }
        let prefix, last, offset = matchAddConst(units, m, definitions, bound);
        if !offset || last < lane { continue; }
        let other, width, ok = matchSmallMultiple(units, m, definitions, prefix);
        if !ok || stride != width || local(m, other) != local(m, row) { continue; }
        if last == lane { return true; }
        var budget: i64 = 64;
        let range = numberRange(units, m, definitions, row, facts, [], budget);
        if range.hi <= (0xffffffff - last) / stride { return true; }
    }
    return false;
}

// Learn from a completed, direct element operation only. Its index must
// have a stable value. A replacement has a new binding even on a store.
fn completedAccess(units: const Module[:], m: const Module&, definitions: const u32[:],
    binding: u32, expr: u32, facts: Fact[>..<]&) {
    var array, index = elementRead(m, expr);
    if m.node(expr).tag == core::Tag.update {
        let path = m.updateSelectors(expr);
        if path.len != 1 || path[0].kind != core::UpdateKind.index { return; }
        array = binding;
        index = path[0].index;
    }
    if array == 0 || index == 0 || m.typeOf(index) != types::u32_type { return; }
    var budget: i64 = 48;
    let lane = numberRange(units, m, definitions, index, facts[..], [], budget);
    if lane.lo == lane.hi && lane.lo < 0xffffffff {
        facts.push(Fact {owner: 0, index: 0, minimum_owner: array, minimum: (lane.lo as u32) + 1, ..});
        if local(m, index) == 0 { return; }
    }
    let base, _, added = matchAddConst(units, m, definitions, index);
    var pure_sum = false;
    if local(m, index) == 0 && (!added || local(m, base) == 0) {
        let isrc = origin(m, definitions, index);
        if isrc != 0 {
            let in_ = m.node(isrc);
            if in_.ty == types::u32_type && (in_.tag == core::Tag.scalar || in_.tag == core::Tag.associated) &&
                scalarOperator(units, m, in_) == core::Op.add &&
                local(m, in_.a) != 0 && local(m, in_.b) != 0 {
                pure_sum = true;
            }
        }
    }
    if local(m, index) == 0 && (!added || local(m, base) == 0) && !pure_sum { return; }
    facts.push(Fact {owner: 0, index: 0, access_owner: array, access_index: index, ..});
}

// Only descend into eager operands. A known true conjunction or false
// disjunction also guarantees execution of the right operand. Never
// follow a reference to its initializer or enter a callback here.
recursive fn completedReads(units: const Module[:], m: const Module&, definitions: const u32[:],
    id: u32, facts: Fact[>..<]&, budget: i64&, known: bool = false, truth: bool = false) {
    if id == 0 || budget <= 0 { return; }
    budget--;
    let n = m.node(id);
    match n.tag {
        logical => {
            let both = known && truth == (n.op == core::Op.and_);
            completedReads(units, m, definitions, n.a, facts, budget, both, truth);
            if both { completedReads(units, m, definitions, n.b, facts, budget, true, truth); }
        },
        scalar, associated, apply => {
            completedReads(units, m, definitions, n.a, facts, budget);
            completedReads(units, m, definitions, n.b, facts, budget);
            if n.tag == core::Tag.apply && !squid_direct_proven::isProven(m.unit, id) {
                let mrecv, midx, is_poly = methodReadOperands(units, m, id);
                if mrecv != 0 && !is_poly {
                    let array = local(m, mrecv);
                    if array != 0 && midx != 0 && m.typeOf(midx) == types::u32_type {
                        var rbud: i64 = 48;
                        let lane = numberRange(units, m, definitions, midx, facts[..], [], rbud);
                        if lane.lo == lane.hi && lane.lo < 0xffffffff {
                            facts.push(Fact {owner: 0, index: 0, minimum_owner: array, minimum: (lane.lo as u32) + 1, ..});
                        }
                        if local(m, midx) != 0 {
                            facts.push(Fact {owner: 0, index: 0, access_owner: array, access_index: midx, ..});
                        }
                    }
                }
            }
        },
        project, if_value => { completedReads(units, m, definitions, n.a, facts, budget); },
        construct => { completedReads(units, m, definitions, n.b, facts, budget); },
        call, product, record, array, array_op, storage => {
            for arg in m.children(id) {
                if budget <= 0 { break; }
                completedReads(units, m, definitions, arg, facts, budget);
            }
            if (n.tag == core::Tag.array_op || n.tag == core::Tag.storage) && !squid_direct_proven::isProven(m.unit, id) {
                completedAccess(units, m, definitions, 0, id, facts);
            }
        },
        _ => {},
    }
}

fn learnReads(pass: const ProofPass&, m: const Module&, definitions: const u32[:],
    id: u32, facts: Fact[>..<]&, epoch: u32, known: bool = false, truth: bool = false) {
    if !pass.opportunistic || pass.end != 0 || pass.epoch != epoch { return; }
    var budget: i64 = 32;
    completedReads(pass.units, m, definitions, id, facts, budget, known, truth);
}

// A returned value may be bound or discarded. In either case, intersect
// the normal exits once and use that summary for both comparisons and
// completed short-circuit reads. Parallel batch siblings never call this.
fn learnNormalReturn(pass: const ProofPass&, m: const Module&, definitions: const u32[:],
    id: u32, facts: Fact[>..<]&, epoch: u32, bound: bool) {
    let args = m.call(id).arguments;
    if bound {
        var predicate = false;
        for arg in args {
            if m.types.node(m.typeOf(arg)).tag == types::Tag.boolean { predicate = true; break; }
        }
        if !predicate || epoch != pass.epoch { return; }
    }
    var budget: i64 = 192;
    let checks = validationForCall(pass.units, m, id, Outcome.normal, budget, 0);
    if checks.len == 0 { return; }
    var added: Fact[16] = [Fact {0, 0, ..}; 16];
    var count: i64 = 0;
    for check in checks.items[..checks.len] {
        if check.predicate < 0 { continue; }
        learnReads(pass, m, definitions, args[check.predicate], facts, epoch, true, check.truth);
    }
    instantiateValidations(pass.units, m, definitions, args, checks, added[..], count, 0, bound);
    addEvidence(pass, m, definitions, facts, added[..count]);
}

// If x+a < x+b as U32 and a < b, the ordinary gap is exactly b-a.
// A wrap between the two sums would have reversed their order.
fn afterAccess(units: const Module[:], m: const Module&, definitions: const u32[:],
    owner: u32, index: u32, previous: u32) -> bool {
    if local(m, index) != 0 && local(m, index) == local(m, previous) { return true; }
    let isrc = origin(m, definitions, index);
    let psrc = origin(m, definitions, previous);
    if isrc != 0 && psrc != 0 {
        let in_ = m.node(isrc);
        let pn_ = m.node(psrc);
        if in_.ty == types::u32_type && pn_.ty == types::u32_type &&
            (in_.tag == core::Tag.scalar || in_.tag == core::Tag.associated) &&
            (pn_.tag == core::Tag.scalar || pn_.tag == core::Tag.associated) &&
            scalarOperator(units, m, in_) == core::Op.add &&
            scalarOperator(units, m, pn_) == core::Op.add {
            let ia = local(m, in_.a);
            let ib = local(m, in_.b);
            let pa = local(m, pn_.a);
            let pb = local(m, pn_.b);
            if ia != 0 && ib != 0 && ((ia == pa && ib == pb) || (ia == pb && ib == pa)) {
                return true;
            }
        }
    }
    let base, offset, added = matchAddConst(units, m, definitions, index);
    if !added || local(m, base) == 0 { return false; }
    let before, first, prior = matchAddConst(units, m, definitions, previous);
    if !prior || local(m, before) != local(m, base) || first > offset { return false; }
    if first == offset { return true; }
    let length = ownerExactLengthNode(units, m, definitions, owner);
    let last, end, bounded = matchAddConst(units, m, definitions, length);
    return bounded && local(m, last) == local(m, base) && offset < end;
}

// Two independent allocations can share an immutable size without
// sharing any contents. Only compare scalar snapshots, not recomputed
// length expressions that could now refer to a different extent.
fn accessExtent(units: const Module[:], m: const Module&, definitions: const u32[:],
    prior: u32, owner: u32, facts: const Fact[:]) -> bool {
    if lastOwnerInvalidation(m, definitions, prior, facts) >= 0 { return false; }
    if ownerLenLeFact(units, m, definitions, prior, owner, facts) ||
        growsOrKeepsLength(units, m, definitions, owner, prior) { return true; }
    var left: u32 = 0;
    var right: u32 = 0;
    for &f in facts {
        if f.exact_len_start != 0 || f.exact_len_node == 0 ||
            (f.exact_len_owner != prior && f.exact_len_owner != owner) ||
            m.typeOf(f.exact_len_node) != types::u32_type { continue; }
        let size = local(m, f.exact_len_node);
        if size == 0 { continue; }
        if f.exact_len_owner == prior { left = size; } else { right = size; }
        if left == right { return true; }
    }
    return false;
}

fn elementAccess(units: const Module[:], m: const Module&, definitions: const u32[:], node: u32, owner: u32, index: u32, facts: const Fact[:]) -> Failure {
    if owner != 0 {
        let owner_binding = local(m, owner);
        let inv_pos = lastOwnerInvalidation(m, definitions, owner_binding, facts);
        let start_fi: i64 = if inv_pos >= 0 { inv_pos + 1 } else { 0 };
        let typed_index = storage::indexLength(m.types, m.typeOf(index));
        if typed_index.present && inv_pos < 0 {
            let length = squid_direct_function::collectionProofLength(m, m.typeOf(owner));
            if squid_direct_function::sameSizedLength(m, length, typed_index.value) { return Failure {..}; }
        }
        if proven(m, definitions, owner_binding, local(m, index), facts[start_fi..]) ||
            (inv_pos < 0 && provenArithmetic(units, m, definitions, owner, index, facts[start_fi..])) ||
            (inv_pos < 0 && guardedGap(units, m, definitions, owner_binding, index, facts)) ||
            provenSpan(units, m, definitions, owner, index, facts[start_fi..]) ||
            (inv_pos < 0 && provenProduct(units, m, definitions, owner, owner_binding, index, facts[start_fi..])) { return Failure {..}; }
        if inv_pos < 0 {
            if validatedRowSum(units, m, definitions, owner, 0, index, facts) { return Failure {..}; }
            let choice = m.node(origin(m, definitions, index));
            if choice.tag == core::Tag.if_value && choice.ty == types::u32_type &&
                selectedIndex(units, m, definitions, owner, choice, facts) { return Failure {..}; }
            if owner_binding != 0 && guardedProductLane(units, m, definitions, owner_binding, index, facts) {
                return Failure {..};
            }
            let indices = elementSource(m, definitions, index, facts, units);
            if validatedIndices(units, m, definitions, owner, indices, 1, facts, index) { return Failure {..}; }
            if provenViewSpan(units, m, definitions, owner, index, facts[start_fi..]) { return Failure {..}; }
            let exact_len = ownerExactLengthNode(units, m, definitions, owner);
            if exact_len != 0 && isStrictlyLessThanNode(units, m, definitions, index, exact_len, facts[start_fi..]) {
                return Failure {..};
            }
            if owner_binding != 0 {
                for &f in facts {
                    if f.access_owner != 0 && afterAccess(units, m, definitions, owner, index, f.access_index) &&
                        accessExtent(units, m, definitions, f.access_owner, owner_binding, facts) { return Failure {..}; }
                    var clim: u32 = 0;
                    if f.exact_len_owner != 0 && f.exact_len_start == 0 && f.exact_len_node != 0 &&
                        keepsLength(m, definitions, owner_binding, f.exact_len_owner) {
                        clim = f.exact_len_node;
                    } else if f.comparison == core::Op.equal {
                        if keepsLength(m, definitions, owner_binding, lengthOwner(units, m, origin(m, definitions, f.left))) { clim = f.right; }
                        else if keepsLength(m, definitions, owner_binding, lengthOwner(units, m, origin(m, definitions, f.right))) { clim = f.left; }
                    } else if (f.comparison == core::Op.greater_equal || f.comparison == core::Op.greater) &&
                        keepsLength(m, definitions, owner_binding, lengthOwner(units, m, origin(m, definitions, f.left))) {
                        clim = f.right;
                    } else if (f.comparison == core::Op.less_equal || f.comparison == core::Op.less) &&
                        keepsLength(m, definitions, owner_binding, lengthOwner(units, m, origin(m, definitions, f.right))) {
                        clim = f.left;
                    }
                    if clim != 0 && cursorWithinLimit(units, m, definitions, index, clim, facts) {
                        return Failure {..};
                    }
                    if f.comparison != core::Op.equal { continue; }
                    // (x+1) mod 2^32 == length excludes wrap iff length > 0.
                    var sum: u32 = 0;
                    if lengthOwner(units, m, origin(m, definitions, f.left)) == owner_binding { sum = f.right; }
                    else if lengthOwner(units, m, origin(m, definitions, f.right)) == owner_binding { sum = f.left; }
                    if sum == 0 { continue; }
                    let prior, delta, added = matchAddConst(units, m, definitions, sum);
                    if !added || delta != 1 || !sameTerm(units, m, definitions, prior, index) { continue; }
                    var budget: i64 = 64;
                    if lengthRange(units, m, definitions, owner, facts, budget).lo > 0 { return Failure {..}; }
                }
            }
            // Any strict bound `index < lim` where `lim <= owner.length` (via min, exact_len, or copy).
            if owner_binding != 0 {
                for bf in facts[start_fi..] {
                    var lim: u32 = 0;
                    if bf.loop_end != 0 && bf.index != 0 && !bf.upper_only && local(m, index) == bf.index {
                        lim = bf.loop_end;
                    } else if bf.comparison == core::Op.less && sameTerm(units, m, definitions, index, bf.left) {
                        lim = bf.right;
                    } else if bf.comparison == core::Op.greater && sameTerm(units, m, definitions, index, bf.right) {
                        lim = bf.left;
                    }
                    if lim != 0 && hasLeOwnerLen(units, m, definitions, owner_binding, lim, facts[start_fi..]) {
                        return Failure {..};
                    }
                }
            }
            if owner_binding != 0 && guardedOffset(units, m, definitions, owner, index, facts) {
                return Failure {..};
            }
            let alt, grew = lengthRoot(units, m, definitions, owner, index, facts);
            if grew { return Failure {..}; }
            let alt_b = local(m, alt);
            if alt_b != 0 && alt_b != owner_binding && lastOwnerInvalidation(m, definitions, alt_b, facts) < 0 {
                if proven(m, definitions, alt_b, local(m, index), facts[start_fi..]) ||
                    provenSpan(units, m, definitions, alt, index, facts[start_fi..]) ||
                    provenProduct(units, m, definitions, alt, alt_b, index, facts[start_fi..]) {
                    return Failure {..};
                }
            }
            // Transitive owner length bound: if `other.length <= owner.length` and `index < other.length`.
            let idx_b = local(m, index);
            if owner_binding != 0 && idx_b != 0 {
                for tf in facts[start_fi..] {
                    if tf.owner != 0 && !tf.upper_only && tf.index == idx_b &&
                        lastOwnerInvalidation(m, definitions, tf.owner, facts) < 0 &&
                        ownerLenLeFact(units, m, definitions, tf.owner, owner_binding, facts[start_fi..]) {
                        return Failure {..};
                    }
                }
            }
        }
        let opath = extractOwnerPath(m, definitions, owner);
        if provenPath(units, m, definitions, opath, m.typeOf(owner), index, facts) { return Failure {..}; }
        if provenByInvariant(units, m, definitions, owner, index, facts[start_fi..]) { return Failure {..}; }
        var budget: i64 = 256;
        let length = lengthRange(units, m, definitions, owner, facts, budget);
        let position = numberRange(units, m, definitions, index, facts, [], budget);
        if position.hi < length.lo { return Failure {..}; }
        if position.lo >= length.hi { return Failure {node, true, ..}; }
    }
    return Failure {node, false, ..};
}

// Static bounds proof for view slicing `&owner[start..end]`:
// requires `start <= end` and `end <= owner.length`.
fn isLeOwnerLenTerm(units: const Module[:], m: const Module&, definitions: const u32[:], owner: u32, owner_binding: u32, term: u32, active: const Fact[:]) -> bool {
    let t = origin(m, definitions, term);
    let lt = lengthTargetNode(units, m, t);
    if lt != 0 {
        if sameTerm(units, m, definitions, owner, lt) { return true; }
        let op = extractOwnerPath(m, definitions, owner);
        let lp = extractOwnerPath(m, definitions, lt);
        if op.binding != 0 && sameOwnerPath(m, definitions, op, lp) { return true; }
    }
    if owner_binding != 0 && hasLeOwnerLen(units, m, definitions, owner_binding, term, active) {
        return true;
    }
    return false;
}

fn isStartLeTerm(units: const Module[:], m: const Module&, definitions: const u32[:], owner: u32, owner_binding: u32, start: u32, term: u32, active: const Fact[:]) -> bool {
    if hasLeFact(units, m, definitions, start, term, active) { return true; }
    let t = origin(m, definitions, term);
    if owner_binding != 0 {
        let len_o = lengthOwner(units, m, t);
        if len_o != 0 && keepsLength(m, definitions, owner_binding, len_o) {
            if hasLeOwnerLen(units, m, definitions, owner_binding, start, active) { return true; }
        }
    }
    // Non-wrapping `start + c` or `c + start` is `>= start`.
    let tn = m.node(t);
    if (tn.tag == core::Tag.scalar || tn.tag == core::Tag.associated) &&
        scalarOperator(units, m, tn) == core::Op.add {
        var addend: u32 = 0;
        if sameTerm(units, m, definitions, start, tn.a) { addend = tn.b; }
        else if sameTerm(units, m, definitions, start, tn.b) { addend = tn.a; }
        if addend != 0 {
            var b: i64 = 64;
            let rs = numberRange(units, m, definitions, start, active, [], b);
            let ra = numberRange(units, m, definitions, addend, active, [], b);
            if rs.hi + ra.hi <= (0xffffffff as u64) { return true; }
            if owner_binding != 0 && hasLeOwnerLen(units, m, definitions, owner_binding, start, active) {
                // `addend <= owner.length - start` guarantees non-wrapping and `<= owner.length`.
                let ma, mb, is_m = matchMinExpr(units, m, definitions, addend);
                if is_m {
                    for part in [ma, mb] {
                        let pn = m.node(origin(m, definitions, part));
                        if (pn.tag == core::Tag.scalar || pn.tag == core::Tag.associated) &&
                            scalarOperator(units, m, pn) == core::Op.sub &&
                            sameTerm(units, m, definitions, start, pn.b) {
                            let lo = lengthOwner(units, m, origin(m, definitions, pn.a));
                            if lo != 0 && keepsLength(m, definitions, owner_binding, lo) { return true; }
                        }
                    }
                }
            }
        }
    }
    return false;
}

fn matchesOwnerLength(units: const Module[:], m: const Module&, definitions: const u32[:], path: OwnerPath, term: u32) -> bool {
    let target = lengthTargetNode(units, m, origin(m, definitions, term));
    return target != 0 && sameOwnerPath(m, definitions, path, extractOwnerPath(m, definitions, target));
}

recursive fn boundedByLengthDepth(units: const Module[:], m: const Module&, definitions: const u32[:], path: OwnerPath, value: u32, facts: const Fact[:], depth: i64) -> bool {
    if path.binding == 0 || depth > 4 { return false; }
    if path.field1 == 0 && !path.has_idx_const && path.idx_binding == 0 &&
        hasLeOwnerLen(units, m, definitions, path.binding, value, facts) { return true; }
    for f in facts {
        if (f.comparison == core::Op.less || f.comparison == core::Op.less_equal || f.comparison == core::Op.equal) &&
            matchesOwnerLength(units, m, definitions, path, f.right) && hasLeFact(units, m, definitions, value, f.left, facts) { return true; }
        if (f.comparison == core::Op.greater || f.comparison == core::Op.greater_equal || f.comparison == core::Op.equal) &&
            matchesOwnerLength(units, m, definitions, path, f.left) && hasLeFact(units, m, definitions, value, f.right, facts) { return true; }
    }
    // `value = a + min(k, owner.length - a)` with `a <= owner.length` guarantees `value <= owner.length` without overflow.
    let vsrc = origin(m, definitions, value);
    if vsrc != 0 {
        let vn = m.node(vsrc);
        if (vn.tag == core::Tag.scalar || vn.tag == core::Tag.associated) &&
            scalarOperator(units, m, vn) == core::Op.add {
            for pair in [[vn.a, vn.b], [vn.b, vn.a]] {
                let start_n = pair[0];
                let add_n = pair[1];
                let ma, mb, is_min = matchMinExpr(units, m, definitions, add_n);
                if !is_min { continue; }
                for part in [ma, mb] {
                    let pn = m.node(origin(m, definitions, part));
                    if (pn.tag == core::Tag.scalar || pn.tag == core::Tag.associated) &&
                        scalarOperator(units, m, pn) == core::Op.sub &&
                        sameTerm(units, m, definitions, start_n, pn.b) &&
                        matchesOwnerLength(units, m, definitions, path, pn.a) &&
                        boundedByLengthDepth(units, m, definitions, path, start_n, facts, depth + 1) {
                        return true;
                    }
                }
            }
        }
    }
    return false;
}

fn boundedByLength(units: const Module[:], m: const Module&, definitions: const u32[:], path: OwnerPath, value: u32, facts: const Fact[:]) -> bool {
    return boundedByLengthDepth(units, m, definitions, path, value, facts, 0);
}

// Static bounds proof for `@array.slice owner start count`:
// requires `start + count <= owner.length` without U32 wraparound.
fn sliceAccess(units: const Module[:], m: const Module&, definitions: const u32[:], node: u32, owner: u32, start: u32, count: u32, facts: const Fact[:]) -> Failure {
    if owner == 0 { return Failure {node, false, ..}; }
    let owner_binding = local(m, owner);
    let path = extractOwnerPath(m, definitions, owner);
    let inv_pos = lastPathInvalidation(m, definitions, path, facts);
    let start_fi: i64 = if inv_pos >= 0 { inv_pos + 1 } else { 0 };
    let active = facts[start_fi..];

    if inv_pos < 0 && validatedRowSpan(m, definitions, owner, start, count, facts) { return Failure {..}; }
    var budget: i64 = 256;
    let length = lengthRange(units, m, definitions, owner, facts, budget);
    let r_start = numberRange(units, m, definitions, start, facts, [], budget);
    let r_count = numberRange(units, m, definitions, count, facts, [], budget);
    if r_start.hi <= 0xffffffff && r_count.hi <= 0xffffffff - r_start.hi && r_start.hi + r_count.hi <= length.lo {
        return Failure {..};
    }
    // Constant count: `count == 0` needs `start <= owner.length`; `count > 0` uses `[start .. start + count)`.
    let kc, known_c = sameConstU32InUnits(units, m, definitions, count);
    if known_c {
        if kc == 0 {
            if isLeOwnerLenTerm(units, m, definitions, owner, owner_binding, start, active) ||
                boundedByLength(units, m, definitions, path, start, active) {
                return Failure {..};
            }
        } else if provenSimdChunk(units, m, definitions, owner, start, kc, facts) {
            return Failure {..};
        }
    }
    // Direct guard: `start <= owner.length && count <= owner.length - start`.
    if isLeOwnerLenTerm(units, m, definitions, owner, owner_binding, start, active) ||
        boundedByLength(units, m, definitions, path, start, active) {
        var fi: i64 = active.len;
        while fi > 0 {
            fi--;
            let f = active[fi];
            if f.comparison == core::Op.none { continue; }
            var lo_n: u32 = 0;
            var hi_n: u32 = 0;
            if f.comparison == core::Op.less_equal || f.comparison == core::Op.less || f.comparison == core::Op.equal {
                lo_n = f.left; hi_n = f.right;
            } else if f.comparison == core::Op.greater_equal || f.comparison == core::Op.greater {
                lo_n = f.right; hi_n = f.left;
            }
            if lo_n != 0 && hi_n != 0 && hasLeFact(units, m, definitions, count, lo_n, active) {
                let hn = m.node(origin(m, definitions, hi_n));
                if (hn.tag == core::Tag.scalar || hn.tag == core::Tag.associated) &&
                    scalarOperator(units, m, hn) == core::Op.sub &&
                    sameTerm(units, m, definitions, start, hn.b) &&
                    matchesOwnerLength(units, m, definitions, path, hn.a) {
                    return Failure {..};
                }
            }
        }
    }
    return Failure {node, false, ..};
}

fn viewAccess(units: const Module[:], m: const Module&, definitions: const u32[:], node: u32, owner: u32, start: u32, end: u32, facts: const Fact[:]) -> Failure {
    if owner == 0 { return Failure {node, false, ..}; }
    let owner_binding = local(m, owner);
    let path = extractOwnerPath(m, definitions, owner);
    let inv_pos = lastPathInvalidation(m, definitions, path, facts);
    let start_fi: i64 = if inv_pos >= 0 { inv_pos + 1 } else { 0 };
    let active = facts[start_fi..];

    if inv_pos < 0 && start != 0 && validatedRowSum(units, m, definitions, owner, start, end, facts) { return Failure {..}; }
    var budget: i64 = 256;
    let length = lengthRange(units, m, definitions, owner, facts, budget);
    let r_start = numberRange(units, m, definitions, start, facts, [], budget);
    let r_end = numberRange(units, m, definitions, end, facts, [], budget);

    var end_ok = r_end.hi <= length.lo;
    if !end_ok {
        let end_lt = lengthTargetNode(units, m, origin(m, definitions, end));
        if end_lt != 0 {
            if sameTerm(units, m, definitions, owner, end_lt) {
                end_ok = true;
            } else {
                let op = extractOwnerPath(m, definitions, owner);
                let lp = extractOwnerPath(m, definitions, end_lt);
                if op.binding != 0 && sameOwnerPath(m, definitions, op, lp) {
                    end_ok = true;
                }
            }
        }
    }
    if !end_ok {
        end_ok = boundedByLength(units, m, definitions, path, end, active);
    }
    if !end_ok && inv_pos < 0 {
        let exact_len = ownerExactLengthNode(units, m, definitions, owner);
        if exact_len != 0 && hasLeFact(units, m, definitions, end, exact_len, active) {
            end_ok = true;
        }
    }
    if !end_ok && inv_pos < 0 {
        let vstart, vend = viewEndpoints(m, definitions, owner);
        if vstart != 0 && viewLengthMatches(units, m, definitions, vstart, vend, end) {
            end_ok = true;
        }
    }
    if !end_ok && inv_pos < 0 {
        // Also accept `end <= other.length` when `owner` shares length with `other`.
        let alt, _ = lengthRoot(units, m, definitions, owner, 0, facts);
        let alt_b = local(m, alt);
        if alt_b != 0 && alt_b != owner_binding && lastOwnerInvalidation(m, definitions, alt_b, facts) < 0 {
            end_ok = hasLeOwnerLen(units, m, definitions, alt_b, end, active);
        }
    }

    var start_le_end = hasLeFact(units, m, definitions, start, end, active);
    if (!end_ok || !start_le_end) && inv_pos < 0 && provenViewByInvariant(units, m, definitions, owner, start, end, active) {
        return Failure {..};
    }
    if !start_le_end && owner_binding != 0 {
        let end_len_owner = lengthOwner(units, m, origin(m, definitions, end));
        if end_len_owner != 0 && keepsLength(m, definitions, owner_binding, end_len_owner) {
            start_le_end = hasLeOwnerLen(units, m, definitions, owner_binding, start, active);
        }
    }
    if !start_le_end && inv_pos < 0 {
        let exact_len = ownerExactLengthNode(units, m, definitions, owner);
        if exact_len != 0 && sameTerm(units, m, definitions, end, exact_len) &&
            hasLeOwnerLen(units, m, definitions, owner_binding, start, active) {
            start_le_end = true;
        }
    }
    // A valid element index is strictly below this owner's length, so
    // its successor cannot wrap and is a valid exclusive end.
    if !end_ok || !start_le_end {
        let index, delta, added = matchAddConst(units, m, definitions, end);
        if added && delta == 1 && elementAccess(units, m, definitions, node, owner, index, facts).node == 0 {
            end_ok = true;
            start_le_end = start_le_end || hasLeFact(units, m, definitions, start, index, active);
        }
    }
    // `end = min(a, b)`: `end <= owner.length` if either branch is `<= owner.length`,
    // and `start <= end` if `start <= a` and `start <= b`.
    if !end_ok || !start_le_end {
        let ma, mb, is_min = matchMinExpr(units, m, definitions, end);
        if is_min {
            if !end_ok {
                end_ok = isLeOwnerLenTerm(units, m, definitions, owner, owner_binding, ma, active) ||
                    isLeOwnerLenTerm(units, m, definitions, owner, owner_binding, mb, active);
            }
            if !start_le_end {
                start_le_end = isStartLeTerm(units, m, definitions, owner, owner_binding, start, ma, active) &&
                    isStartLeTerm(units, m, definitions, owner, owner_binding, start, mb, active);
            }
        }
    }
    // `end = start + min(stride, owner.length - start)` when `start <= owner.length`:
    // guaranteed non-wrapping `start <= end <= owner.length`.
    if (!end_ok || !start_le_end) && boundedByLength(units, m, definitions, path, start, active) {
        let en = m.node(origin(m, definitions, end));
        if (en.tag == core::Tag.scalar || en.tag == core::Tag.associated) &&
            scalarOperator(units, m, en) == core::Op.add {
            var addend: u32 = 0;
            if sameTerm(units, m, definitions, start, en.a) { addend = en.b; }
            else if sameTerm(units, m, definitions, start, en.b) { addend = en.a; }
            if addend != 0 {
                let ma, mb, is_min = matchMinExpr(units, m, definitions, addend);
                if is_min {
                    for part in [ma, mb] {
                        let pn = m.node(origin(m, definitions, part));
                        if (pn.tag == core::Tag.scalar || pn.tag == core::Tag.associated) &&
                            scalarOperator(units, m, pn) == core::Op.sub &&
                            sameTerm(units, m, definitions, start, pn.b) {
                            if matchesOwnerLength(units, m, definitions, path, pn.a) {
                                end_ok = true;
                                start_le_end = true;
                            }
                        }
                    }
                }
                if !end_ok || !start_le_end {
                    for f in active {
                        var rem_node: u32 = 0;
                        if (f.comparison == core::Op.less || f.comparison == core::Op.less_equal || f.comparison == core::Op.equal) &&
                            sameTerm(units, m, definitions, addend, f.left) {
                            rem_node = f.right;
                        } else if (f.comparison == core::Op.greater || f.comparison == core::Op.greater_equal || f.comparison == core::Op.equal) &&
                            sameTerm(units, m, definitions, addend, f.right) {
                            rem_node = f.left;
                        }
                        if rem_node != 0 {
                            let rn = m.node(origin(m, definitions, rem_node));
                            if (rn.tag == core::Tag.scalar || rn.tag == core::Tag.associated) &&
                                scalarOperator(units, m, rn) == core::Op.sub &&
                                sameTerm(units, m, definitions, start, rn.b) {
                                if matchesOwnerLength(units, m, definitions, path, rn.a) {
                                    end_ok = true;
                                    start_le_end = true;
                                    break;
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    if (!end_ok || !start_le_end) && owner_binding != 0 {
        let en = m.node(origin(m, definitions, end));
        if (en.tag == core::Tag.scalar || en.tag == core::Tag.associated) &&
            scalarOperator(units, m, en) == core::Op.add {
            var addend: u32 = 0;
            if sameTerm(units, m, definitions, start, en.a) { addend = en.b; }
            else if sameTerm(units, m, definitions, start, en.b) { addend = en.a; }
            if addend != 0 {
                for f in active {
                    if f.span_owner != 0 && keepsLength(m, definitions, owner_binding, f.span_owner) &&
                        sameTerm(units, m, definitions, f.span_start, start) &&
                        (sameTerm(units, m, definitions, addend, f.span_len) || hasLeFact(units, m, definitions, addend, f.span_len, active)) {
                        end_ok = true;
                        start_le_end = true;
                        break;
                    }
                }
            }
        }
    }

    if start_le_end && end_ok {
        return Failure {..};
    }
    return Failure {node: node, impossible: r_start.lo > r_end.hi || r_end.lo > length.hi,
        ordered: start_le_end, end_bounded: end_ok, ..};
}

fn simdOpLaneCount(op: collections::Op) -> u32 {
    match op {
        simd_load, simd_store => { return 4; },
        simd_load_u8x16, simd_store_u8x16 => { return 16; },
        simd_load_u16x8, simd_store_u16x8 => { return 8; },
        simd_load_u64x2, simd_store_u64x2 => { return 2; },
        simd_load_f64x2, simd_store_f64x2 => { return 2; },
        load_u32_le, store_u32_le => { return 4; },
        load_u64_le, store_u64_le => { return 8; },
        _ => { return 0; },
    }
}

// Proves non-wrapping `x <= y` including matching products `a * s <= b * s`.
fn termLeMulTerm(units: const Module[:], m: const Module&, definitions: const u32[:], x: u32, y: u32, facts: const Fact[:]) -> bool {
    if sameTerm(units, m, definitions, x, y) || hasLeFact(units, m, definitions, x, y, facts) { return true; }
    let xs = origin(m, definitions, x);
    let ys = origin(m, definitions, y);
    if xs == 0 || ys == 0 { return false; }
    let xn = m.node(xs);
    let yn = m.node(ys);
    if xn.ty != types::u32_type || yn.ty != types::u32_type { return false; }
    if (xn.tag != core::Tag.scalar && xn.tag != core::Tag.associated) ||
        (yn.tag != core::Tag.scalar && yn.tag != core::Tag.associated) { return false; }
    if scalarOperator(units, m, xn) != core::Op.mul || scalarOperator(units, m, yn) != core::Op.mul { return false; }
    var a: u32 = 0;
    var b: u32 = 0;
    var s: u32 = 0;
    if sameTerm(units, m, definitions, xn.b, yn.b) { a = xn.a; b = yn.a; s = yn.b; }
    else if sameTerm(units, m, definitions, xn.a, yn.a) { a = xn.b; b = yn.b; s = yn.a; }
    else if sameTerm(units, m, definitions, xn.a, yn.b) { a = xn.b; b = yn.a; s = yn.b; }
    else if sameTerm(units, m, definitions, xn.b, yn.a) { a = xn.a; b = yn.b; s = yn.a; }
    else { return false; }
    var bud_b: i64 = 128;
    let rb = numberRange(units, m, definitions, b, facts, [], bud_b);
    var bud_s: i64 = 128;
    let rs = numberRange(units, m, definitions, s, facts, [], bud_s);
    if rs.hi != 0 && rb.hi > (0xffffffff as u64) / rs.hi { return false; }
    if hasLeFact(units, m, definitions, a, b, facts) { return true; }
    let bbig, bc, bok = matchSubConst(units, m, definitions, b, facts);
    if bok && bc == 1 && isStrictlyLessThanNode(units, m, definitions, a, bbig, facts) { return true; }
    return false;
}

// Proves non-wrapping `col + lane_count <= bound`.
fn colPlusConstLeBound(units: const Module[:], m: const Module&, definitions: const u32[:], col: u32, lane_count: u32, bound: u32, facts: const Fact[:]) -> bool {
    if lane_count == 0 {
        return sameTerm(units, m, definitions, col, bound) || hasLeFact(units, m, definitions, col, bound, facts);
    }
    var bud_c: i64 = 128;
    let rc = numberRange(units, m, definitions, col, facts, [], bud_c);
    var bud_b: i64 = 128;
    let rb = numberRange(units, m, definitions, bound, facts, [], bud_b);
    if rc.hi <= (0xffffffff as u64) - (lane_count as u64) && rc.hi + (lane_count as u64) <= rb.lo {
        return true;
    }
    let big, sub_c, ok_sub = matchSubConst(units, m, definitions, col, facts);
    if ok_sub && sub_c >= lane_count && (sameTerm(units, m, definitions, big, bound) || hasLeFact(units, m, definitions, big, bound, facts)) {
        return true;
    }
    let base, mult, okm = matchSmallMultiple(units, m, definitions, col);
    if okm && mult >= lane_count {
        var fi: i64 = facts.len;
        while fi > 0 {
            fi--;
            let f = facts[fi];
            var lim: u32 = 0;
            if f.comparison == core::Op.less && sameTerm(units, m, definitions, f.left, base) {
                lim = f.right;
            } else if f.comparison == core::Op.greater && sameTerm(units, m, definitions, f.right, base) {
                lim = f.left;
            } else if f.loop_end != 0 && f.index != 0 && !f.upper_only && local(m, base) == f.index {
                lim = f.loop_end;
            }
            if lim == 0 { continue; }
            let lsrc = origin(m, definitions, lim);
            if lsrc == 0 { continue; }
            let ln = m.node(lsrc);
            if ln.ty == types::u32_type && (ln.tag == core::Tag.scalar || ln.tag == core::Tag.associated) {
                let lop = scalarOperator(units, m, ln);
                var div_ok = false;
                if lop == core::Op.shift_right {
                    let k, kk = sameConstU32(m, definitions, ln.b);
                    if kk && k < 31 && ((1 as u32) << k) >= mult { div_ok = true; }
                } else if lop == core::Op.div {
                    let d, kd = sameConstU32(m, definitions, ln.b);
                    if kd && d >= mult { div_ok = true; }
                }
                if div_ok && (sameTerm(units, m, definitions, ln.a, bound) || hasLeFact(units, m, definitions, ln.a, bound, facts)) {
                    return true;
                }
            }
        }
    }
    return false;
}

// Proves non-wrapping `term_a + term_b + lane_count <= owner.length` from dominating sum bounds.
fn sumPlusConstLeOwnerLen(units: const Module[:], m: const Module&, definitions: const u32[:], owner_binding: u32, term_a: u32, term_b: u32, lane_count: u32, facts: const Fact[:]) -> bool {
    if owner_binding == 0 || term_a == 0 || term_b == 0 { return false; }
    var bud_a: i64 = 128;
    let ra = numberRange(units, m, definitions, term_a, facts, [], bud_a);
    var bud_b: i64 = 128;
    let rb = numberRange(units, m, definitions, term_b, facts, [], bud_b);
    if ra.hi > (0xffffffff as u64) - rb.hi || ra.hi + rb.hi > (0xffffffff as u64) - (lane_count as u64) {
        return false;
    }
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let f = facts[fi];
        if f.comparison == core::Op.none { continue; }
        var sum_node: u32 = 0;
        var lim_node: u32 = 0;
        if f.comparison == core::Op.less_equal || f.comparison == core::Op.less || f.comparison == core::Op.equal {
            sum_node = f.left; lim_node = f.right;
        } else if f.comparison == core::Op.greater_equal || f.comparison == core::Op.greater {
            sum_node = f.right; lim_node = f.left;
        }
        if sum_node == 0 || !hasLeOwnerLen(units, m, definitions, owner_binding, lim_node, facts) { continue; }
        let ssrc = origin(m, definitions, sum_node);
        if ssrc == 0 { continue; }
        let sn = m.node(ssrc);
        if sn.ty != types::u32_type || (sn.tag != core::Tag.scalar && sn.tag != core::Tag.associated) { continue; }
        if scalarOperator(units, m, sn) != core::Op.add { continue; }
        var b2a: i64 = 128;
        let rpa = numberRange(units, m, definitions, sn.a, facts, [], b2a);
        var b2b: i64 = 128;
        let rpb = numberRange(units, m, definitions, sn.b, facts, [], b2b);
        if rpa.hi > (0xffffffff as u64) - rpb.hi { continue; }
        if (termLeMulTerm(units, m, definitions, term_a, sn.a, facts) && colPlusConstLeBound(units, m, definitions, term_b, lane_count, sn.b, facts)) ||
            (termLeMulTerm(units, m, definitions, term_a, sn.b, facts) && colPlusConstLeBound(units, m, definitions, term_b, lane_count, sn.a, facts)) ||
            (termLeMulTerm(units, m, definitions, term_b, sn.a, facts) && colPlusConstLeBound(units, m, definitions, term_a, lane_count, sn.b, facts)) ||
            (termLeMulTerm(units, m, definitions, term_b, sn.b, facts) && colPlusConstLeBound(units, m, definitions, term_a, lane_count, sn.a, facts)) {
            return true;
        }
    }
    return false;
}

// A power of two divides 2^32, so modular addition preserves
// alignment. Reject alternative backedges that could break it.
fn alignedLoopIndex(units: const Module[:], m: const Module&, definitions: const u32[:], x: u32, width: u32) -> bool {
    for node, id in m.nodes {
        if node.tag != core::Tag.loop_ { continue; }
        for carry in m.loopCarries(id as u32) {
            if carry.iteration != x { continue; }
            let start, fixed = sameConstU32(m, definitions, definitions[carry.incoming]);
            let base, stride, known = matchAddConst(units, m, definitions, definitions[carry.backedge]);
            if !fixed || start != 0 || !known || stride != width || local(m, base) != x { return false; }
            for jump in m.nodes {
                if jump.tag == core::Tag.break_ && jump.a == id && jump.op == core::Op.continue_ { return false; }
            }
            return true;
        }
    }
    return false;
}

fn wholeBlocks(units: const Module[:], m: const Module&, definitions: const u32[:],
    owner: u32, blocks: u32, width: u32, facts: const Fact[:]) -> bool {
    let source = origin(m, definitions, blocks);
    if source == 0 { return false; }
    let n = m.node(source);
    if n.ty != types::u32_type || (n.tag != core::Tag.scalar && n.tag != core::Tag.associated) { return false; }
    let op = scalarOperator(units, m, n);
    if op != core::Op.div && op != core::Op.shift_right { return false; }
    let k, known = sameConstU32InUnits(units, m, definitions, n.b);
    if !known || (op == core::Op.shift_right && k >= 31) { return false; }
    let divisor = if op == core::Op.div { k } else { (1 as u32) << k };
    return divisor >= width && hasLeOwnerLen(units, m, definitions, owner, n.a, facts);
}

// Proves that a SIMD access at `[index .. index + lane_count)` stays in bounds
// without overflow (used to mark proven SIMD loads/stores for bounds-check elision).
recursive fn provenSimdChunk(units: const Module[:], m: const Module&, definitions: const u32[:], owner: u32, index: u32, lane_count: u32, facts: const Fact[:], depth: i64 = 0) -> bool {
    if owner == 0 || index == 0 || lane_count == 0 { return false; }
    let owner_binding = local(m, owner);
    let inv_pos = lastOwnerInvalidation(m, definitions, owner_binding, facts);
    let start_fi: i64 = if inv_pos >= 0 { inv_pos + 1 } else { 0 };
    let active = facts[start_fi..];

    var budget_l: i64 = 128;
    let length = lengthRange(units, m, definitions, owner, facts, budget_l);
    var budget_p: i64 = 128;
    let pos = numberRange(units, m, definitions, index, facts, [], budget_p);
    if pos.hi <= (0xffffffff as u64) - (lane_count as u64) && pos.hi + (lane_count as u64) <= length.lo {
        return true;
    }

    // Offset reduction: `index = a + k` (`k >= 0`) stays in `[index .. index + lane_count)`
    // without wrapping whenever `[a .. a + k + lane_count)` is proven in bounds without wrapping.
    if depth < 4 {
        let clean_idx = stripAddZero(units, m, definitions, index);
        if clean_idx != index {
            if provenSimdChunk(units, m, definitions, owner, clean_idx, lane_count, facts, depth + 1) {
                return true;
            }
        }
        let add_base, add_k, is_add = matchAddConst(units, m, definitions, index);
        if is_add && add_k <= (0xffffffff as u32) - lane_count {
            if provenSimdChunk(units, m, definitions, owner, add_base, add_k + lane_count, facts, depth + 1) {
                return true;
            }
        }
    }

    // Monotonic extend/push or validated span facts: `owner.length >= start + count` without overflow.
    if owner_binding != 0 {
        var gfi: i64 = active.len;
        while gfi > 0 {
            gfi--;
            let gf = active[gfi];
            if gf.grow_owner != 0 && gf.grow_min >= lane_count &&
                growsOrKeepsLength(units, m, definitions, owner_binding, gf.grow_owner) {
                let idx_lo = lengthOwner(units, m, origin(m, definitions, index));
                if idx_lo != 0 && keepsLength(m, definitions, gf.grow_prev, idx_lo) {
                    return true;
                }
            }
            if gf.span_owner != 0 && growsOrKeepsLength(units, m, definitions, owner_binding, gf.span_owner) &&
                sameTerm(units, m, definitions, index, gf.span_start) {
                var bs: i64 = 64;
                if numberRange(units, m, definitions, gf.span_len, active, [], bs).lo >= (lane_count as u64) {
                    return true;
                }
            }
        }
    }

    // Also check `@[invariant(...)]` strided chunks `[row * S + c .. row * S + c + lane_count)`.
    if provenSimdByInvariant(units, m, definitions, owner, index, lane_count, active) {
        return true;
    }

    // Pattern: `index = b * lane_count` or `b << log2(lane_count)` where `b < owner.length >> log2(lane_count)`
    // (or `b < owner.length / lane_count`). Unsigned `b < len / lane_count` guarantees `(b + 1) * lane_count <= len` with no wrap!
    let base, mult, okm = matchSmallMultiple(units, m, definitions, index);
    if okm && mult >= lane_count && owner_binding != 0 {
        var fi: i64 = active.len;
        while fi > 0 {
            fi--;
            let f = active[fi];
            var lim: u32 = 0;
            if f.comparison == core::Op.less && sameTerm(units, m, definitions, f.left, base) {
                lim = f.right;
            } else if f.comparison == core::Op.greater && sameTerm(units, m, definitions, f.right, base) {
                lim = f.left;
            } else if f.loop_end != 0 && f.index != 0 && !f.upper_only && local(m, base) == f.index {
                lim = f.loop_end;
            }
            if lim == 0 { continue; }
            if wholeBlocks(units, m, definitions, owner_binding, lim, mult, active) { return true; }
        }
    }

    // Aligned x < (length / width) * width leaves at least one full
    // block. Only use a strict guard in scope at this particular load.
    let x = local(m, index);
    if x != 0 && owner_binding != 0 {
        for bound in active {
            var end: u32 = 0;
            if bound.comparison == core::Op.less && local(m, bound.left) == x { end = bound.right; }
            if bound.comparison == core::Op.greater && local(m, bound.right) == x { end = bound.left; }
            if end == 0 { continue; }
            let blocks, width, known = matchSmallMultiple(units, m, definitions, end);
            if known && width >= lane_count && (width & (width - 1)) == 0 &&
                wholeBlocks(units, m, definitions, owner_binding, blocks, width, active) &&
                alignedLoopIndex(units, m, definitions, x, width) { return true; }
        }
    }

    if owner_binding != 0 {
        // Pattern 2: `index <= big - c` (`c >= lane_count`, non-wrapping) or
        // `index < big - c` (`c >= lane_count - 1`, non-wrapping or saturating) with `big <= owner.length`.
        // Pattern 3: `big - index >= lane_count` (or `> lane_count - 1`) with `index <= big <= owner.length`.
        // Pattern 4: non-wrapping `index + c <= big` (`c >= lane_count`) or `index + c < big` (`c >= lane_count - 1`) with `big <= owner.length`.
        var fi2: i64 = active.len;
        while fi2 > 0 {
            fi2--;
            let f = active[fi2];

            // Pattern 2
            var lt_mid: u32 = 0;
            var le_mid: u32 = 0;
            if f.comparison == core::Op.less && sameTerm(units, m, definitions, f.left, index) {
                lt_mid = f.right;
            } else if f.comparison == core::Op.greater && sameTerm(units, m, definitions, f.right, index) {
                lt_mid = f.left;
            } else if f.loop_end != 0 && f.index != 0 && !f.upper_only && local(m, index) == f.index {
                lt_mid = f.loop_end;
            } else if f.comparison == core::Op.less_equal && sameTerm(units, m, definitions, f.left, index) {
                le_mid = f.right;
            } else if f.comparison == core::Op.greater_equal && sameTerm(units, m, definitions, f.right, index) {
                le_mid = f.left;
            } else if f.comparison == core::Op.equal {
                if sameTerm(units, m, definitions, f.left, index) { le_mid = f.right; }
                else if sameTerm(units, m, definitions, f.right, index) { le_mid = f.left; }
            } else if f.loop_end != 0 && f.index != 0 && f.upper_only && local(m, index) == f.index {
                le_mid = f.loop_end;
            }
            if lt_mid != 0 {
                let big, c, ok_sub = matchSubConstOrSat(units, m, definitions, lt_mid, active);
                if ok_sub && c >= lane_count - 1 && hasLeOwnerLen(units, m, definitions, owner_binding, big, active) {
                    return true;
                }
            }
            if le_mid != 0 {
                let big, c, ok_sub = matchSubConst(units, m, definitions, le_mid, active);
                if ok_sub && c >= lane_count && hasLeOwnerLen(units, m, definitions, owner_binding, big, active) {
                    return true;
                }
            }

            // Pattern 3: `big - index >= lane_count` / `> lane_count - 1`
            var diff_node: u32 = 0;
            var diff_min: u64 = 0;
            if f.comparison == core::Op.greater_equal {
                let k, ok = sameConstU32(m, definitions, f.right);
                if ok { diff_node = f.left; diff_min = k as u64; }
            } else if f.comparison == core::Op.less_equal {
                let k, ok = sameConstU32(m, definitions, f.left);
                if ok { diff_node = f.right; diff_min = k as u64; }
            } else if f.comparison == core::Op.greater {
                let k, ok = sameConstU32(m, definitions, f.right);
                if ok { diff_node = f.left; diff_min = (k as u64) + 1; }
            } else if f.comparison == core::Op.less {
                let k, ok = sameConstU32(m, definitions, f.left);
                if ok { diff_node = f.right; diff_min = (k as u64) + 1; }
            } else if f.comparison == core::Op.equal {
                let kr, okr = sameConstU32(m, definitions, f.right);
                let kl, okl = sameConstU32(m, definitions, f.left);
                if okr { diff_node = f.left; diff_min = kr as u64; }
                else if okl { diff_node = f.right; diff_min = kl as u64; }
            }
            if diff_node != 0 && diff_min >= (lane_count as u64) {
                let dsrc = origin(m, definitions, diff_node);
                if dsrc != 0 {
                    let dn = m.node(dsrc);
                    if dn.ty == types::u32_type &&
                        (dn.tag == core::Tag.scalar || dn.tag == core::Tag.associated) &&
                        scalarOperator(units, m, dn) == core::Op.sub &&
                        sameTerm(units, m, definitions, dn.b, index) &&
                        hasLeFact(units, m, definitions, index, dn.a, active) &&
                        hasLeOwnerLen(units, m, definitions, owner_binding, dn.a, active) {
                        return true;
                    }
                }
            }

            // Pattern 4: non-wrapping `index + c <= big` or `index + c < big`
            if f.comparison != core::Op.none {
                var sum_cand: u32 = 0;
                var bound_cand: u32 = 0;
                var strict_cmp = false;
                if f.comparison == core::Op.less_equal || f.comparison == core::Op.equal {
                    sum_cand = f.left; bound_cand = f.right;
                } else if f.comparison == core::Op.greater_equal {
                    sum_cand = f.right; bound_cand = f.left;
                } else if f.comparison == core::Op.less {
                    sum_cand = f.left; bound_cand = f.right; strict_cmp = true;
                } else if f.comparison == core::Op.greater {
                    sum_cand = f.right; bound_cand = f.left; strict_cmp = true;
                }
                if sum_cand != 0 && bound_cand != 0 {
                    let sa, sc, is_add = matchAddConst(units, m, definitions, sum_cand);
                    let need = if strict_cmp { lane_count - 1 } else { lane_count };
                    if is_add && sc >= need && sameTerm(units, m, definitions, sa, index) {
                        let no_wrap = (pos.hi <= (0xffffffff as u64) - (sc as u64)) ||
                            hasLeFact(units, m, definitions, index, sum_cand, active) ||
                            (sc <= 65536 && hasLeOwnerLen(units, m, definitions, owner_binding, index, active));
                        if no_wrap && hasLeOwnerLen(units, m, definitions, owner_binding, bound_cand, active) {
                            return true;
                        }
                    }
                }
                if f.comparison == core::Op.equal {
                    let sa2, sc2, is_add2 = matchAddConst(units, m, definitions, f.right);
                    if is_add2 && sc2 >= lane_count && sameTerm(units, m, definitions, sa2, index) {
                        let no_wrap = (pos.hi <= (0xffffffff as u64) - (sc2 as u64)) ||
                            hasLeFact(units, m, definitions, index, f.right, active);
                        if no_wrap && hasLeOwnerLen(units, m, definitions, owner_binding, f.left, active) {
                            return true;
                        }
                    }
                }
            }
        }

        // Pattern 5: masked index `x & (big - c)` where `c >= lane_count` (non-wrapping) and `big <= owner.length`.
        let isrc = origin(m, definitions, index);
        if isrc != 0 {
            let in_n = m.node(isrc);
            if in_n.ty == types::u32_type &&
                (in_n.tag == core::Tag.scalar || in_n.tag == core::Tag.associated) &&
                scalarOperator(units, m, in_n) == core::Op.bit_and {
                let ma, mc, oka = matchSubConst(units, m, definitions, in_n.a, active);
                if oka && mc >= lane_count && hasLeOwnerLen(units, m, definitions, owner_binding, ma, active) {
                    return true;
                }
                let mb, md, okb = matchSubConst(units, m, definitions, in_n.b, active);
                if okb && md >= lane_count && hasLeOwnerLen(units, m, definitions, owner_binding, mb, active) {
                    return true;
                }
            }
            // Pattern 6: direct subtraction `big - c` (non-wrapping `big >= c`) with `c >= lane_count` and `big <= owner.length`.
            let sbig, sc, ok_sub = matchSubConst(units, m, definitions, index, active);
            if ok_sub && sc >= lane_count && hasLeOwnerLen(units, m, definitions, owner_binding, sbig, active) {
                return true;
            }
            // Pattern 7: 2D sum index `row + col` with dominating `a + b <= owner.length` (`row <= a`, `col + lane_count <= b`).
            if in_n.ty == types::u32_type &&
                (in_n.tag == core::Tag.scalar || in_n.tag == core::Tag.associated) &&
                scalarOperator(units, m, in_n) == core::Op.add {
                if sumPlusConstLeOwnerLen(units, m, definitions, owner_binding, in_n.a, in_n.b, lane_count, active) {
                    return true;
                }
            }
        }
    }
    return false;
}

struct InlineAccessReq {
    owner_param: i64 = -1,
    idx_a: i64 = -1,
    idx_b: i64 = -1,
    scale: u32 = 1,
    delta: i32 = 0,
    lane_count: u32 = 0,
}

fn findParamOrdinal(params: const core::Parameter[:], binding: u32) -> i64 {
    if binding == 0 { return -1; }
    for p, pi in params {
        if p.binding == binding { return pi; }
    }
    return -1;
}

fn lookupInlineLocal(local_bs: const u32[16]&, local_vals: const u32[16]&, local_len: i64, b: u32) -> u32 {
    if b == 0 { return 0; }
    var i = local_len;
    while i > 0 {
        i--;
        if local_bs[i] == b { return local_vals[i]; }
    }
    return 0;
}

recursive fn resolveCalleeOwnerParam(
    m: const Module&,
    params: const core::Parameter[:],
    local_bs: const u32[16]&,
    local_vals: const u32[16]&,
    local_len: i64,
    id: u32,
    depth: i64 = 0,
) -> i64 {
    if id == 0 || depth > 6 { return -1; }
    let b = local(m, id);
    if b == 0 { return -1; }
    let po = findParamOrdinal(params, b);
    if po >= 0 { return po; }
    let def = lookupInlineLocal(local_bs, local_vals, local_len, b);
    if def != 0 { return resolveCalleeOwnerParam(m, params, local_bs, local_vals, local_len, def, depth + 1); }
    return -1;
}

recursive fn resolveCalleeIndexExpr(
    units: const Module[:],
    m: const Module&,
    params: const core::Parameter[:],
    local_bs: const u32[16]&,
    local_vals: const u32[16]&,
    local_len: i64,
    id: u32,
    depth: i64 = 0,
) -> i64, i64, u32, i32, bool {
    if id == 0 || depth > 8 { return -1, -1, 1, 0, false; }
    let n = m.node(id);
    if n.tag == core::Tag.constant && n.ty == types::u32_type && n.a <= 0x3fffffff {
        return -1, -1, 1, n.a as i32, true;
    }
    if n.tag == core::Tag.reference {
        let b = local(m, id);
        if b == 0 { return -1, -1, 1, 0, false; }
        let po = findParamOrdinal(params, b);
        if po >= 0 { return po, -1, 1, 0, true; }
        let def = lookupInlineLocal(local_bs, local_vals, local_len, b);
        if def != 0 { return resolveCalleeIndexExpr(units, m, params, local_bs, local_vals, local_len, def, depth + 1); }
        return -1, -1, 1, 0, false;
    }
    if n.ty == types::u32_type && (n.tag == core::Tag.scalar || n.tag == core::Tag.associated) {
        let sop = scalarOperator(units, m, n);
        if sop == core::Op.mul {
            let la, lb, ls, ld, lok = resolveCalleeIndexExpr(units, m, params, local_bs, local_vals, local_len, n.a, depth + 1);
            let ra, rb, rs, rd, rok = resolveCalleeIndexExpr(units, m, params, local_bs, local_vals, local_len, n.b, depth + 1);
            if !lok || !rok { return -1, -1, 1, 0, false; }
            if ra < 0 && rb < 0 && rd > 0 && rd <= 65536 && lb < 0 {
                let nscale: u64 = (ls as u64) * (rd as u64);
                let nd: i64 = (ld as i64) * (rd as i64);
                if nscale <= 65536 && nd >= -0x3fffffff && nd <= 0x3fffffff {
                    return la, -1, nscale as u32, nd as i32, true;
                }
            }
            if la < 0 && lb < 0 && ld > 0 && ld <= 65536 && rb < 0 {
                let nscale: u64 = (rs as u64) * (ld as u64);
                let nd: i64 = (rd as i64) * (ld as i64);
                if nscale <= 65536 && nd >= -0x3fffffff && nd <= 0x3fffffff {
                    return ra, -1, nscale as u32, nd as i32, true;
                }
            }
        }
        if sop == core::Op.add || sop == core::Op.sub {
            let la, lb, ls, ld, lok = resolveCalleeIndexExpr(units, m, params, local_bs, local_vals, local_len, n.a, depth + 1);
            let ra, rb, rs, rd, rok = resolveCalleeIndexExpr(units, m, params, local_bs, local_vals, local_len, n.b, depth + 1);
            if !lok || !rok { return -1, -1, 1, 0, false; }
            if sop == core::Op.sub {
                if ra >= 0 || rb >= 0 || rd < 0 || rd > 0x3fffffff { return -1, -1, 1, 0, false; }
                let nd: i64 = (ld as i64) - (rd as i64);
                if nd < -0x3fffffff || nd > 0x3fffffff { return -1, -1, 1, 0, false; }
                return la, lb, ls, nd as i32, true;
            }
            let nd: i64 = (ld as i64) + (rd as i64);
            if nd < -0x3fffffff || nd > 0x3fffffff { return -1, -1, 1, 0, false; }
            if ra < 0 && rb < 0 { return la, lb, ls, nd as i32, true; }
            if la < 0 && lb < 0 { return ra, rb, rs, nd as i32, true; }
            if la >= 0 && lb < 0 && ra >= 0 && rb < 0 && ls == 1 && rs == 1 && ld == 0 && rd == 0 {
                return la, ra, 1, 0, true;
            }
        }
    }
    return -1, -1, 1, 0, false;
}

recursive fn collectInlineAccessReqs(
    units: const Module[:],
    m: const Module&,
    params: const core::Parameter[:],
    id: u32,
    reqs: InlineAccessReq[16]&,
    req_len: i64&,
    budget: i64&,
    depth: i64,
    local_bs: u32[16]&,
    local_vals: u32[16]&,
    local_len: i64&,
) -> bool {
    if id == 0 { return true; }
    if budget <= 0 || depth > 6 { return false; }
    budget--;
    let n = m.node(id);
    match n.tag {
        constant, reference, closure, constructor_function, primitive_function, operation_value, panic => { return true; },
        bind => {
            if !collectInlineAccessReqs(units, m, params, n.b, reqs, req_len, budget, depth, local_bs, local_vals, local_len) { return false; }
            if n.c == 0 && local_len < 16 {
                local_bs[local_len] = n.a;
                local_vals[local_len] = n.b;
                local_len++;
            }
            return true;
        },
        return_, project, result_associated => {
            return collectInlineAccessReqs(units, m, params, n.a, reqs, req_len, budget, depth, local_bs, local_vals, local_len);
        },
        construct => {
            return collectInlineAccessReqs(units, m, params, n.b, reqs, req_len, budget, depth, local_bs, local_vals, local_len);
        },
        scalar, logical, associated => {
            return collectInlineAccessReqs(units, m, params, n.a, reqs, req_len, budget, depth, local_bs, local_vals, local_len) &&
                collectInlineAccessReqs(units, m, params, n.b, reqs, req_len, budget, depth, local_bs, local_vals, local_len);
        },
        if_stmt, if_value => {
            let saved_ll = local_len;
            if !collectInlineAccessReqs(units, m, params, n.a, reqs, req_len, budget, depth, local_bs, local_vals, local_len) { return false; }
            if !collectInlineAccessReqs(units, m, params, n.b, reqs, req_len, budget, depth, local_bs, local_vals, local_len) { return false; }
            local_len = saved_ll;
            let ok_e = collectInlineAccessReqs(units, m, params, n.c, reqs, req_len, budget, depth, local_bs, local_vals, local_len);
            local_len = saved_ll;
            return ok_e;
        },
        suite, use_batch, block_, product, record, array => {
            let saved_ll = local_len;
            for ch in m.children(id) {
                if !collectInlineAccessReqs(units, m, params, ch, reqs, req_len, budget, depth, local_bs, local_vals, local_len) { return false; }
            }
            if n.tag != core::Tag.suite && n.tag != core::Tag.use_batch { local_len = saved_ll; }
            return true;
        },
        array_op => {
            let ch = m.children(id);
            for arg in ch {
                if !collectInlineAccessReqs(units, m, params, arg, reqs, req_len, budget, depth, local_bs, local_vals, local_len) { return false; }
            }
            let op = m.arrayOperation(id);
            if op == collections::Op.length { return true; }
            let lc: u32 = if op == collections::Op.get || op == collections::Op.set { 1 } else { simdOpLaneCount(op) };
            if lc == 0 { return false; }
            if squid_direct_proven::isProven(m.unit, id) { return true; }
            if ch.len < 2 || req_len >= 16 { return false; }
            let oparam = resolveCalleeOwnerParam(m, params, local_bs, local_vals, local_len, ch[0]);
            let ia, ib, sc, delta, ok = resolveCalleeIndexExpr(units, m, params, local_bs, local_vals, local_len, ch[1]);
            if oparam < 0 || !ok { return false; }
            reqs[req_len] = InlineAccessReq { oparam, ia, ib, sc, delta, lc };
            req_len++;
            return true;
        },
        storage => {
            let ch = m.children(id);
            for arg in ch {
                if !collectInlineAccessReqs(units, m, params, arg, reqs, req_len, budget, depth, local_bs, local_vals, local_len) { return false; }
            }
            let sop, serr = ops::opFromCode(n.c);
            if serr != err::Error.none { return false; }
            if sop == ops::Op.read || sop == ops::Op.at || sop == ops::Op.link {
                if squid_direct_proven::isProven(m.unit, id) { return true; }
                if ch.len < 2 || req_len >= 16 { return false; }
                let oparam = resolveCalleeOwnerParam(m, params, local_bs, local_vals, local_len, ch[0]);
                let ia, ib, sc, delta, ok = resolveCalleeIndexExpr(units, m, params, local_bs, local_vals, local_len, ch[1]);
                if oparam < 0 || !ok { return false; }
                reqs[req_len] = InlineAccessReq { oparam, ia, ib, sc, delta, 1 };
                req_len++;
                return true;
            }
            if sop == ops::Op.view {
                return squid_direct_proven::isProven(m.unit, id);
            }
            return false;
        },
        call => {
            let ci = m.call(id);
            for arg in ci.arguments {
                if !collectInlineAccessReqs(units, m, params, arg, reqs, req_len, budget, depth, local_bs, local_vals, local_len) { return false; }
            }
            let sub_target = referenceTarget(units, m, ci.target);
            if sub_target.binding == 0 || sub_target.unit == 0 || (sub_target.unit as i64) > units.len { return false; }
            let sub_m .= units[sub_target.unit - 1];
            let _, is_prim = squid_direct_function::primitiveAlias(sub_m, sub_target.binding);
            if is_prim { return true; }
            let sub_body .= sub_m.body(sub_target.binding);
            if !sub_body || !sub_body.is_function { return false; }
            let sub_params = sub_m.bodyParameters(sub_body);
            if sub_params.len != ci.arguments.len { return false; }
            var sub_reqs: InlineAccessReq[16] = [InlineAccessReq {}; 16];
            var sub_req_len: i64 = 0;
            var sub_lbs: u32[16] = [0; 16];
            var sub_lvs: u32[16] = [0; 16];
            var sub_llen: i64 = 0;
            if !collectInlineAccessReqs(units, sub_m, sub_params, sub_body.root, sub_reqs, sub_req_len, budget, depth + 1, sub_lbs, sub_lvs, sub_llen) {
                return false;
            }
            for sri in 0..sub_req_len {
                let sr = sub_reqs[sri];
                if sr.owner_param < 0 || sr.owner_param >= ci.arguments.len || req_len >= 16 { return false; }
                let oparam = resolveCalleeOwnerParam(m, params, local_bs, local_vals, local_len, ci.arguments[sr.owner_param]);
                if oparam < 0 { return false; }
                var ia: i64 = -1;
                var ib: i64 = -1;
                var sc_out: u32 = sr.scale;
                var dsum: i64 = sr.delta as i64;
                if sr.idx_a >= 0 {
                    if sr.idx_a >= ci.arguments.len { return false; }
                    let a1, b1, s1, d1, ok1 = resolveCalleeIndexExpr(units, m, params, local_bs, local_vals, local_len, ci.arguments[sr.idx_a]);
                    if !ok1 { return false; }
                    if sr.scale > 1 && b1 >= 0 { return false; }
                    let ns: u64 = (s1 as u64) * (sr.scale as u64);
                    if ns > 65536 { return false; }
                    ia = a1; ib = b1; sc_out = ns as u32; dsum += (d1 as i64) * (sr.scale as i64);
                }
                if sr.idx_b >= 0 {
                    if sr.scale > 1 || sr.idx_b >= ci.arguments.len { return false; }
                    let a2, b2, s2, d2, ok2 = resolveCalleeIndexExpr(units, m, params, local_bs, local_vals, local_len, ci.arguments[sr.idx_b]);
                    if !ok2 || b2 >= 0 || s2 != 1 { return false; }
                    if a2 >= 0 {
                        if ia < 0 { ia = a2; }
                        else if ib < 0 { ib = a2; }
                        else { return false; }
                    }
                    dsum += d2 as i64;
                }
                if dsum < -0x3fffffff || dsum > 0x3fffffff { return false; }
                reqs[req_len] = InlineAccessReq { oparam, ia, ib, sc_out, dsum as i32, sr.lane_count };
                req_len++;
            }
            return true;
        },
        _ => { return false; },
    }
}

fn verifyInlineAccessReq(units: const Module[:], m: const Module&, definitions: const u32[:], ci: core::Call, req: InlineAccessReq, facts: const Fact[:]) -> bool {
    if req.owner_param < 0 || req.owner_param >= ci.arguments.len || req.lane_count == 0 { return false; }
    let owner_arg = ci.arguments[req.owner_param];
    let owner_binding = local(m, owner_arg);
    let inv_pos = lastOwnerInvalidation(m, definitions, owner_binding, facts);
    let start_fi: i64 = if inv_pos >= 0 { inv_pos + 1 } else { 0 };
    let active = facts[start_fi..];

    if req.idx_a < 0 && req.idx_b < 0 {
        if req.delta < 0 { return false; }
        var bud: i64 = 64;
        let len_r = lengthRange(units, m, definitions, owner_arg, facts, bud);
        return (req.delta as u64) + (req.lane_count as u64) <= len_r.lo;
    }
    if req.idx_a >= 0 && req.idx_b < 0 {
        if req.idx_a >= ci.arguments.len { return false; }
        let idx_arg = ci.arguments[req.idx_a];
        if req.scale > 1 {
            if req.delta < 0 { return false; }
            let need = (req.delta as u64) + (req.lane_count as u64);
            if need > (req.scale as u64) { return false; }
            if provenScaledByInvariant(units, m, definitions, owner_arg, idx_arg, req.scale, need as u32, active) {
                return true;
            }
            var bud_s: i64 = 64;
            let ridx = numberRange(units, m, definitions, idx_arg, active, [], bud_s);
            let len_r = lengthRange(units, m, definitions, owner_arg, facts, bud_s);
            if ridx.hi <= (0xffffffff as u64) / (req.scale as u64) {
                let top = ridx.hi * (req.scale as u64) + need;
                if top <= len_r.lo { return true; }
            }
            if owner_binding != 0 {
                var fi: i64 = active.len;
                while fi > 0 {
                    fi--;
                    let f = active[fi];
                    var lim: u32 = 0;
                    if f.comparison == core::Op.less && sameTerm(units, m, definitions, f.left, idx_arg) {
                        lim = f.right;
                    } else if f.comparison == core::Op.greater && sameTerm(units, m, definitions, f.right, idx_arg) {
                        lim = f.left;
                    } else if f.loop_end != 0 && f.index != 0 && !f.upper_only && local(m, idx_arg) == f.index {
                        lim = f.loop_end;
                    }
                    if lim == 0 { continue; }
                    if wholeBlocks(units, m, definitions, owner_binding, lim, req.scale, active) { return true; }
                }
            }
            return false;
        }
        if req.delta >= 0 {
            let need = (req.delta as u64) + (req.lane_count as u64);
            if need > 0x3fffffff { return false; }
            return provenSimdChunk(units, m, definitions, owner_arg, idx_arg, need as u32, facts);
        }
        let c = (0 - req.delta) as u32;
        var bud: i64 = 64;
        let ridx = numberRange(units, m, definitions, idx_arg, active, [], bud);
        if ridx.lo < (c as u64) { return false; }
        if req.lane_count <= c {
            return owner_binding != 0 && hasLeOwnerLen(units, m, definitions, owner_binding, idx_arg, active);
        }
        return provenSimdChunk(units, m, definitions, owner_arg, idx_arg, req.lane_count - c, facts);
    }
    if req.idx_a >= 0 && req.idx_b >= 0 {
        if req.idx_a >= ci.arguments.len || req.idx_b >= ci.arguments.len || owner_binding == 0 { return false; }
        let arg_a = ci.arguments[req.idx_a];
        let arg_b = ci.arguments[req.idx_b];
        var bud_a: i64 = 128;
        let ra = numberRange(units, m, definitions, arg_a, active, [], bud_a);
        var bud_b: i64 = 128;
        let rb = numberRange(units, m, definitions, arg_b, active, [], bud_b);
        if ra.hi > (0xffffffff as u64) - rb.hi { return false; }
        if req.delta >= 0 {
            let need = (req.delta as u64) + (req.lane_count as u64);
            if need > 0x3fffffff { return false; }
            return sumPlusConstLeOwnerLen(units, m, definitions, owner_binding, arg_a, arg_b, need as u32, active);
        }
        let c = (0 - req.delta) as u32;
        if ra.lo + rb.lo < (c as u64) { return false; }
        let extra: u32 = if req.lane_count > c { req.lane_count - c } else { 0 };
        return sumPlusConstLeOwnerLen(units, m, definitions, owner_binding, arg_a, arg_b, extra, active);
    }
    return false;
}

recursive fn leavesSuite(m: const Module&, id: u32, depth: u32 = 0) -> bool {
    if id == 0 || depth >= 64 { return false; }
    let n = m.node(id);
    if n.tag == core::Tag.return_ || n.tag == core::Tag.break_ || n.tag == core::Tag.panic { return true; }
    if n.tag == core::Tag.block_ || n.tag == core::Tag.suite {
        let statements = m.children(id);
        return statements.len != 0 && leavesSuite(m, statements[statements.len-1], depth+1);
    }
    return false;
}

fn bindingAtLeastConst(m: const Module&, definitions: const u32[:], binding: u32, c: u32, facts: const Fact[:]) -> bool {
    if binding == 0 { return false; }
    if c == 0 { return true; }
    var target_b = binding;
    for _ in 0..4 {
        if (target_b as i64) < definitions.len && definitions[target_b] != 0 {
            let nxt = local(m, definitions[target_b]);
            if nxt != 0 && nxt != target_b { target_b = nxt; continue; }
        }
        break;
    }
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let current = facts[fi];
        if current.comparison != core::Op.none {
            let op = current.comparison;
            let ll = local(m, current.left);
            let rl = local(m, current.right);
            let match_l = ll == binding || ll == target_b;
            let match_r = rl == binding || rl == target_b;
            if op == core::Op.not_equal && c == 1 {
                let cr, kr = sameConstU32(m, definitions, current.right);
                if match_l && kr && cr == 0 { return true; }
                let cl, kl = sameConstU32(m, definitions, current.left);
                if match_r && kl && cl == 0 { return true; }
            }
            if op == core::Op.greater && match_l {
                if c == 1 { return true; }
                let cr, kr = sameConstU32(m, definitions, current.right);
                if kr && (cr as u64) + 1 >= (c as u64) { return true; }
            }
            if op == core::Op.less && match_r {
                if c == 1 { return true; }
                let cl, kl = sameConstU32(m, definitions, current.left);
                if kl && (cl as u64) + 1 >= (c as u64) { return true; }
            }
            if op == core::Op.greater_equal && match_l {
                let cr, kr = sameConstU32(m, definitions, current.right);
                if kr && cr >= c { return true; }
            }
            if op == core::Op.less_equal && match_r {
                let cl, kl = sameConstU32(m, definitions, current.left);
                if kl && cl >= c { return true; }
            }
        }
    }
    return false;
}

// Keep the first merge and the first branch that owns the binding, in
// the same order used by the unindexed fallback. A merge can exist
// without an if. In that case neither arm gets extra guard facts.
fn carryMerge(m: const Module&, definitions: const u32[:], binding: u32) -> u32, u32, u32, bool {
    let n = m.bindings.len;
    if definitions.len == tables * n && (binding as i64) < n {
        let slot = definitions[n + binding];
        if slot == 0 { return 0, 0, 0, false; }
        let merge = m.merges[slot - 1];
        return merge.then_binding, merge.else_binding, definitions[5 * n + binding], true;
    }
    for merge in m.merges {
        if merge.result != binding { continue; }
        for node, id in m.nodes {
            if node.tag != core::Tag.if_stmt && node.tag != core::Tag.if_value { continue; }
            for branch in m.branchMerges(id as u32) {
                if branch.result == binding { return merge.then_binding, merge.else_binding, id as u32, true; }
            }
        }
        return merge.then_binding, merge.else_binding, 0, true;
    }
    return 0, 0, 0, false;
}

recursive fn bindingPreservesCarryBound(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    binding: u32,
    iter_binding: u32,
    is_strict: bool,
    limit_node: u32,
    limit_owner: u32,
    facts: Fact[>..<]&,
    depth: i64 = 0,
) -> bool {
    if binding == 0 || depth > 8 { return false; }
    if binding == iter_binding { return true; }
    if limit_owner != 0 && proven(m, definitions, limit_owner, binding, facts[..]) { return true; }

    let def = if binding < definitions.len { definitions[binding] } else { 0 };
    if def != 0 {
        var expr_id = def;
        var self_b: u32 = 0;
        if m.node(def).tag == core::Tag.update && m.updateSelectors(def).len == 0 && m.updatePath(def).len == 0 {
            let uinfo = m.updateInfo(def);
            if uinfo.value != 0 {
                expr_id = uinfo.value;
                if local(m, uinfo.root) == iter_binding { self_b = uinfo.self_binding; }
            }
        }
        let ref_b = local(m, expr_id);
        if ref_b != 0 {
            if ref_b == iter_binding || (self_b != 0 && ref_b == self_b) { return true; }
            return bindingPreservesCarryBound(units, m, definitions, ref_b, iter_binding, is_strict, limit_node, limit_owner, facts, depth + 1);
        }
        let esrc = elementSource(m, definitions, expr_id, facts[..]);
        if esrc != 0 {
            let ev = indexEvidence(facts[..], esrc);
            if ev.element_limit != 0 {
                if limit_node != 0 && sameIndexBound(units, m, definitions, ev.element_limit, limit_node) { return true; }
                if limit_owner != 0 {
                    let meas = indexBoundOwner(units, m, definitions, ev.element_limit);
                    if meas != 0 && keepsLength(m, definitions, limit_owner, meas) { return true; }
                    for &sf in facts[..] {
                        if sf.exact_len_owner == limit_owner && sf.exact_len_start == 0 && sf.exact_len_node != 0 &&
                            sameIndexBound(units, m, definitions, ev.element_limit, sf.exact_len_node) {
                            return true;
                        }
                    }
                }
            }
        }
        let dn = m.node(expr_id);
        if dn.ty == types::u32_type && (dn.tag == core::Tag.scalar || dn.tag == core::Tag.associated) {
            let dop = scalarOperator(units, m, dn);
            if dop == core::Op.add && !is_strict && limit_node != 0 {
                let la = local(m, dn.a);
                let lb = local(m, dn.b);
                let ca, ka = sameConstU32(m, definitions, dn.a);
                let cb, kb = sameConstU32(m, definitions, dn.b);
                let step_one = (kb && cb == 1 && (la == iter_binding || (self_b != 0 && la == self_b))) ||
                    (ka && ca == 1 && (lb == iter_binding || (self_b != 0 && lb == self_b)));
                if step_one {
                    var lt_lim = false;
                    for &f in facts[..] {
                        if f.comparison == core::Op.not_equal &&
                            ((local(m, f.left) == iter_binding && sameTerm(units, m, definitions, f.right, limit_node)) ||
                             (local(m, f.right) == iter_binding && sameTerm(units, m, definitions, f.left, limit_node))) {
                            lt_lim = true;
                            break;
                        }
                        if f.comparison == core::Op.less && local(m, f.left) == iter_binding &&
                            sameTerm(units, m, definitions, f.right, limit_node) {
                            lt_lim = true;
                            break;
                        }
                        if f.comparison == core::Op.greater && local(m, f.right) == iter_binding &&
                            sameTerm(units, m, definitions, f.left, limit_node) {
                            lt_lim = true;
                            break;
                        }
                    }
                    if lt_lim { return true; }
                }
            } else if dop == core::Op.bit_and && limit_node != 0 {
                for opnd in [dn.a, dn.b] {
                    let big, c, ok_s = matchSubConst(units, m, definitions, opnd, facts[..]);
                    if !ok_s || c == 0 { continue; }
                    if sameTerm(units, m, definitions, big, limit_node) { return true; }
                    if limit_owner != 0 && keepsLength(m, definitions, limit_owner, lengthOwner(units, m, origin(m, definitions, big))) {
                        return true;
                    }
                }
            } else if dop == core::Op.sub {
                let c, kc = sameConstU32(m, definitions, dn.b);
                let la = local(m, dn.a);
                if kc && c > 0 && (la == iter_binding || (self_b != 0 && la == self_b)) &&
                    bindingAtLeastConst(m, definitions, iter_binding, c, facts[..]) {
                    return true;
                }
            } else if dop == core::Op.div || dop == core::Op.shift_right {
                var div_ok = dop == core::Op.shift_right;
                if !div_ok {
                    var bd: i64 = 48;
                    div_ok = numberRange(units, m, definitions, dn.b, facts[..], [], bd).lo >= 1;
                }
                if div_ok {
                    let sum = m.node(origin(m, definitions, dn.a));
                    let divisor, fixed = sameConstU32(m, definitions, dn.b);
                    if fixed && dop == core::Op.div && divisor == 2 && sum.ty == types::u32_type &&
                        scalarOperator(units, m, sum) == core::Op.add &&
                        ((local(m, sum.b) == iter_binding && isStrictlyLessThanNode(units, m, definitions, sum.a, sum.b, facts[..])) ||
                         (local(m, sum.a) == iter_binding && isStrictlyLessThanNode(units, m, definitions, sum.b, sum.a, facts[..]))) {
                        return true;
                    }
                    let la = local(m, dn.a);
                    if la == iter_binding || (self_b != 0 && la == self_b) { return true; }
                    let sa, sc, ok_s = matchSubConst(units, m, definitions, dn.a, facts[..]);
                    let lsa = local(m, sa);
                    if ok_s && sc > 0 && (lsa == iter_binding || (self_b != 0 && lsa == self_b)) { return true; }
                }
            }
        }
        if limit_node != 0 {
            if isStrictlyLessThanNode(units, m, definitions, expr_id, limit_node, facts[..]) { return true; }
            if !is_strict && hasLeFact(units, m, definitions, expr_id, limit_node, facts[..]) { return true; }
        }
    }

    let mg_then, mg_else, if_id, found_mg = carryMerge(m, definitions, binding);
    if found_mg {
        var added: Fact[8] = [Fact {0, 0, ..}; 8];
        var acount: i64 = 0;
        if if_id != 0 {
            collectGuardFacts(units, m, definitions, m.node(if_id).a, true, added[..], acount);
        }
        let saved = facts.len;
        for ai in 0..acount { facts.push(added[ai]); }
        let ok_then = bindingPreservesCarryBound(units, m, definitions, mg_then, iter_binding, is_strict, limit_node, limit_owner, facts, depth + 1);
        facts.resize(saved, Fact {0, 0, ..});
        if !ok_then { return false; }

        var added2: Fact[8] = [Fact {0, 0, ..}; 8];
        var acount2: i64 = 0;
        if if_id != 0 {
            collectGuardFacts(units, m, definitions, m.node(if_id).a, false, added2[..], acount2);
        }
        for ai in 0..acount2 { facts.push(added2[ai]); }
        let ok_else = bindingPreservesCarryBound(units, m, definitions, mg_else, iter_binding, is_strict, limit_node, limit_owner, facts, depth + 1);
        facts.resize(saved, Fact {0, 0, ..});
        return ok_else;
    }

    // Check if `binding` itself has a dominating fact `< limit_node` (or `<= limit_node`).
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let current = facts[fi];
        if current.comparison != core::Op.none && limit_node != 0 {
            let op = current.comparison;
            if (op == core::Op.less || (!is_strict && (op == core::Op.less_equal || op == core::Op.equal))) &&
                local(m, current.left) == binding && sameTerm(units, m, definitions, current.right, limit_node) {
                return true;
            }
            if (op == core::Op.greater || (!is_strict && (op == core::Op.greater_equal || op == core::Op.equal))) &&
                local(m, current.right) == binding && sameTerm(units, m, definitions, current.left, limit_node) {
                return true;
            }
        }
        if current.loop_end != 0 && current.index == binding && limit_node != 0 &&
            (!is_strict || !current.upper_only) && sameTerm(units, m, definitions, current.loop_end, limit_node) {
            return true;
        }
    }
    return false;
}

fn collectDominatingBodyGuards(units: const Module[:], m: const Module&, definitions: const u32[:], body_id: u32, out: Fact[:], count: i64&) {
    if body_id == 0 { return; }
    let bn = m.node(body_id);
    if bn.tag != core::Tag.suite && bn.tag != core::Tag.block_ { return; }
    for sid in m.children(body_id) {
        let sn = m.node(sid);
        if sn.tag != core::Tag.if_stmt { continue; }
        let then_leaves = leavesSuite(m, sn.b);
        let else_leaves = leavesSuite(m, sn.c);
        if then_leaves == else_leaves { continue; }
        collectGuardFacts(units, m, definitions, sn.a, else_leaves, out, count);
    }
}

fn findForeverCarryCandidate(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    incoming: u32,
    facts: const Fact[:],
) -> bool, bool, u32, u32 {
    if incoming == 0 || m.binding(incoming).ty != types::u32_type { return false, false, 0, 0; }
    let inc_def = if incoming < definitions.len { definitions[incoming] } else { 0 };

    // 1. `incoming = big - c` (non-wrapping `c > 0`) => strict `< big`
    if inc_def != 0 {
        let big, c, ok_sub = matchSubConst(units, m, definitions, inc_def, facts);
        if ok_sub && c > 0 {
            let big_owner = lengthOwner(units, m, origin(m, definitions, big));
            return true, true, big, big_owner;
        }
        // 1b. `incoming = a / d` (constant `d >= 2`) or `a >> s` (`1 <= s <= 15`) where `a < base * d` => strict `< base`
        let inc_n = m.node(origin(m, definitions, inc_def));
        if inc_n.ty == types::u32_type && (inc_n.tag == core::Tag.scalar || inc_n.tag == core::Tag.associated) {
            let iop = scalarOperator(units, m, inc_n);
            if iop == core::Op.bit_and {
                for opnd in [inc_n.a, inc_n.b] {
                    let big, c, ok_ms = matchSubConst(units, m, definitions, opnd, facts);
                    if ok_ms && c >= 1 {
                        return true, true, big, lengthOwner(units, m, origin(m, definitions, big));
                    }
                }
            }
            let ik, ik_ok = sameConstU32(m, definitions, inc_n.b);
            var div_d: u32 = 0;
            if iop == core::Op.div && ik_ok && ik >= 2 { div_d = ik; }
            else if iop == core::Op.shift_right && ik_ok && ik >= 1 && ik <= 15 { div_d = (1 as u32) << ik; }
            if div_d >= 2 {
                var dfi: i64 = facts.len;
                while dfi > 0 {
                    dfi--;
                    let df = facts[dfi];
                    var lim: u32 = 0;
                    if df.loop_end != 0 && !df.upper_only && df.index != 0 && local(m, inc_n.a) == df.index {
                        lim = df.loop_end;
                    } else if df.comparison == core::Op.less && sameTerm(units, m, definitions, df.left, inc_n.a) {
                        lim = df.right;
                    } else if df.comparison == core::Op.greater && sameTerm(units, m, definitions, df.right, inc_n.a) {
                        lim = df.left;
                    }
                    if lim == 0 { continue; }
                    let lbase, lmul, ok_lm = matchSmallMultiple(units, m, definitions, lim);
                    if ok_lm && lmul == div_d {
                        let bo = lengthOwner(units, m, origin(m, definitions, lbase));
                        return true, true, lbase, bo;
                    }
                }
            }
        }
        // 2. `incoming = owner.length` (including via local alias `let n = owner.length`) => non-strict `<= owner.length`
        let lo = lengthOwner(units, m, origin(m, definitions, inc_def));
        if lo != 0 || lengthTargetNode(units, m, origin(m, definitions, inc_def)) != 0 {
            return true, false, inc_def, lo;
        }
        // 2b. `incoming` read from an element-bounded array (`element_limit = L`) => strict `< L`
        let esrc = elementSource(m, definitions, inc_def, facts);
        if esrc != 0 {
            let ev = indexEvidence(facts, esrc);
            if ev.element_limit != 0 {
                let elo = indexBoundOwner(units, m, definitions, ev.element_limit);
                return true, true, ev.element_limit, elo;
            }
        }
    }

    // 3. Existing facts constraining `incoming` (or its alias) against an owner length or upper bound.
    var target_b = incoming;
    if inc_def != 0 && local(m, inc_def) != 0 { target_b = local(m, inc_def); }
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let current = facts[fi];
        if current.index == target_b {
            if current.owner != 0 {
                let lim_node = if current.loop_end != 0 { current.loop_end }
                    else if current.comparison == core::Op.less || current.comparison == core::Op.less_equal { current.right }
                    else if current.comparison == core::Op.greater || current.comparison == core::Op.greater_equal { current.left }
                    else { 0 };
                return true, !current.upper_only, lim_node, current.owner;
            }
            if current.loop_end != 0 {
                return true, !current.upper_only, current.loop_end, 0;
            }
        }
        if current.comparison != core::Op.none {
            let op = current.comparison;
            if (op == core::Op.less || op == core::Op.less_equal || op == core::Op.equal) && local(m, current.left) == target_b {
                let ro = lengthOwner(units, m, origin(m, definitions, current.right));
                return true, op == core::Op.less, current.right, ro;
            }
            if (op == core::Op.greater || op == core::Op.greater_equal || op == core::Op.equal) && local(m, current.right) == target_b {
                let lo = lengthOwner(units, m, origin(m, definitions, current.left));
                return true, op == core::Op.greater, current.left, lo;
            }
        }
    }
    return false, false, 0, 0;
}

fn preludeDeclName(units: const Module[:], m: const Module&, id: u32, args_out: u32[:], argc: i64&) -> const u8[:], bool {
    argc = 0;
    if id == 0 { return "", false; }
    let n = m.node(id);
    var target = BindingRef {binding: 0, ..};
    var fsym: u32 = 0;
    if n.tag == core::Tag.associated {
        if args_out.len > 0 { args_out[0] = n.a; argc = 1; }
        if n.b != 0 && args_out.len > 1 { args_out[1] = n.b; argc = 2; }
        fsym = n.c;
    } else {
        target, fsym = unwrapCallTarget(units, m, id, args_out, argc);
    }
    if target.binding == 0 && fsym != 0 && argc > 0 {
        var rty = m.types.head(m.typeOf(args_out[0]), 0);
        if m.types.node(rty).tag == types::Tag.usage { rty = m.types.node(rty).a; }
        rty = storage::unwrapShared(m.types, rty);
        let rnode = m.types.node(rty);
        let rsi = storage::info(m.types, rty);
        if rsi.present && (storage::isView(rsi.value.kind) || rsi.value.kind == storage::seq) {
            let rkind = if storage::isView(rsi.value.kind) { storage::view } else { rsi.value.kind };
            target = methodTarget(units, m, rkind, fsym, types::Operator.none, 0xffffffff);
        } else if rnode.tag == types::Tag.array || storage::arrayElement(m.types, rty).present {
            target = methodTarget(units, m, 0xffffffff, fsym, types::Operator.none, 0);
        } else if rnode.tag == types::Tag.nominal {
            target = methodTarget(units, m, rnode.b, fsym, types::Operator.none, rnode.a);
        } else {
            target = methodTarget(units, m, rty, fsym, types::Operator.none, 0);
        }
    }
    if target.binding == 0 || target.unit == 0 || target.unit > units.len { return "", false; }
    if units.len > 1 && target.unit != 1 { return "", false; }
    let defining .= units[target.unit - 1];
    let body .= defining.body(target.binding);
    if !body { return "", false; }
    return defining.name(body.declaration_name), true;
}

fn pushCursorIndexFact(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    loop_id: u32,
    idx_binding: u32,
    start_node: u32,
    end_node: u32,
    out: Fact[:],
    count: i64&,
) {
    if idx_binding == 0 || count >= out.len { return; }
    let receiver = lengthOwner(units, m, origin(m, definitions, end_node));
    let owner = if receiver == 0 { 0 } else { loopOwner(m, definitions, loop_id, receiver) };
    out[count] = Fact {owner: owner, index: idx_binding, range_end: local(m, end_node), loop_first: start_node, loop_end: end_node, ..};
    count++;
    let mx, my, is_min = matchMinExpr(units, m, definitions, end_node);
    if is_min {
        if count < out.len {
            let rx = lengthOwner(units, m, origin(m, definitions, mx));
            if rx != 0 {
                let ox = loopOwner(m, definitions, loop_id, rx);
                if ox != 0 {
                    out[count] = Fact {owner: ox, index: idx_binding, range_end: local(m, mx), loop_first: start_node, loop_end: mx, ..};
                    count++;
                }
            }
        }
        if count < out.len {
            let ry = lengthOwner(units, m, origin(m, definitions, my));
            if ry != 0 {
                let oy = loopOwner(m, definitions, loop_id, ry);
                if oy != 0 {
                    out[count] = Fact {owner: oy, index: idx_binding, range_end: local(m, my), loop_first: start_node, loop_end: my, ..};
                    count++;
                }
            }
        }
    }
}

fn collectCursorLoopFacts(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    loop_id: u32,
    out: Fact[:],
    count: i64&,
) {
    let loop_ = m.loopInfo(loop_id);
    if loop_.kind != core::LoopKind.forever || loop_.body == 0 { return; }
    let body_tag = m.node(loop_.body).tag;
    if body_tag != core::Tag.suite && body_tag != core::Tag.block_ { return; }
    let stmts = m.children(loop_.body);
    if stmts.len < 3 { return; }
    let s0 = m.node(stmts[0]);
    if s0.tag != core::Tag.bind { return; }
    var next_args: u32[4] = [0; 4];
    var next_argc: i64 = 0;
    let next_name, ok_next = preludeDeclName(units, m, s0.b, next_args[..], next_argc);
    if !ok_next || next_argc != 1 { return; }
    let is_range_cursor = next_name == "Range.next" || next_name == "RevRange.next" || next_name == "StepRange.next";
    let is_bits32 = next_name == "BitMask32.next";
    let is_bits64 = next_name == "BitMask64.next";
    if !is_range_cursor && !is_bits32 && !is_bits64 { return; }
    let cursor_iter_b = local(m, next_args[0]);
    if cursor_iter_b == 0 { return; }
    let step = m.iteratorStep(stmts);
    if step.item == 0 { return; }
    let item_b = step.item;
    let rest_b = step.rest;
    var user_b: u32 = 0;
    if stmts.len >= 4 {
        let s3 = m.node(stmts[3]);
        if s3.tag == core::Tag.bind && local(m, s3.b) == item_b {
            user_b = s3.a;
        }
    }
    if is_bits32 || is_bits64 {
        let hi: u64 = if is_bits64 { 63 } else { 31 };
        if count < out.len {
            out[count] = Fact {owner: 0, index: item_b, const_hi: hi, ..};
            count++;
        }
        if user_b != 0 && count < out.len {
            out[count] = Fact {owner: 0, index: user_b, const_hi: hi, ..};
            count++;
        }
        return;
    }
    // Verify the cursor carry only transitions via `rest_b`.
    let carries = m.loopCarries(loop_id);
    var carry_idx: i64 = -1;
    for carry, ci in carries {
        if carry.iteration == cursor_iter_b { carry_idx = ci; break; }
    }
    if carry_idx < 0 { return; }
    let ccarry = carries[carry_idx];
    let s2 = m.node(stmts[2]);
    if s2.tag != core::Tag.bind || s2.a != ccarry.backedge || local(m, s2.b) != rest_b { return; }
    for node, idx in jumpCandidates(m, definitions, ccarry.iteration, false) {
        if node.tag != core::Tag.break_ || node.a != loop_id || node.op != core::Op.continue_ { continue; }
        let vals = m.breakValues(idx as u32);
        if carry_idx >= vals.len { return; }
        let vb = local(m, vals[carry_idx]);
        if vb != rest_b && vb != ccarry.backedge { return; }
    }
    // Trace `ccarry.incoming` through `.iter`, `.rev`/`.step`, to `Range.new start end`.
    if (ccarry.incoming as i64) >= definitions.len { return; }
    var cur = definitions[ccarry.incoming];
    for _ in 0..4 {
        cur = origin(m, definitions, cur);
        if cur == 0 { return; }
        var args: u32[4] = [0; 4];
        var argc: i64 = 0;
        let dname, ok = preludeDeclName(units, m, cur, args[..], argc);
        if !ok { return; }
        if (dname == "Range.iter" || dname == "RevRange.iter" || dname == "StepRange.iter" || dname == "Range.rev") && argc == 1 {
            cur = args[0];
            continue;
        }
        if dname == "Range.step" && argc == 2 {
            cur = args[0];
            continue;
        }
        if dname == "Range.new" && argc == 2 {
            pushCursorIndexFact(units, m, definitions, loop_id, item_b, args[0], args[1], out, count);
            if user_b != 0 {
                pushCursorIndexFact(units, m, definitions, loop_id, user_b, args[0], args[1], out, count);
            }
            return;
        }
        return;
    }
}

fn findLoopCarryOutgoing(m: const Module&, definitions: const u32[:], result_binding: u32) -> u32, i64, bool {
    if result_binding == 0 || m.loops.len == 0 { return 0, 0, false; }
    let start = firstIntroduction(m, definitions, result_binding);
    for node, offset in m.nodes[start..] {
        if node.tag != core::Tag.loop_ { continue; }
        let id = start + offset;
        for carry, ordinal in m.loopCarries(id as u32) {
            if carry.outgoing == result_binding { return id as u32, ordinal, true; }
        }
    }
    return 0, 0, false;
}

fn pushRangeLoopFacts(units: const Module[:], m: const Module&, definitions: const u32[:], loop_id: u32, facts: Fact[>..<]&) {
    let loop_ = m.loopInfo(loop_id);
    if loop_.kind != core::LoopKind.range { return; }
    let receiver = lengthOwner(units, m, origin(m, definitions, loop_.end));
    let owner = if receiver == 0 { 0 } else { loopOwner(m, definitions, loop_id, receiver) };
    let end = local(m, loop_.end);
    var idx_binding: u32 = 0;
    if loop_.pattern != 0 {
        let pattern = m.pattern(loop_.pattern);
        if pattern.tag == core::PatternTag.bind {
            idx_binding = pattern.a;
            facts.push(Fact {owner: owner, index: idx_binding, range_end: end, loop_first: loop_.first, loop_end: loop_.end, ..});
        }
    }
    // Entering any range loop body implies `first < end` (and therefore `owner.length >= 1`),
    // even when the loop pattern is omitted or wildcard (`for 0..(min n limit):`).
    if loop_.first != 0 && loop_.end != 0 {
        facts.push(Fact {owner: 0, index: 0, comparison: core::Op.less, left: loop_.first, right: loop_.end, ..});
    }
    if owner != 0 {
        facts.push(Fact {owner: 0, index: 0, minimum_owner: owner, minimum: 1, ..});
    }
    var budget: i64 = 12;
    pushMinBounds(units, m, definitions, loop_id, idx_binding, loop_.end, facts, budget);
}

recursive fn pushMinBounds(units: const Module[:], m: const Module&, definitions: const u32[:],
    loop_id: u32, index: u32, bound: u32, facts: Fact[>..<]&, budget: i64&) {
    if budget <= 0 { return; }
    budget--;
    let x, y, capped = matchMinExpr(units, m, definitions, bound);
    if !capped { return; }
    let first = m.loopInfo(loop_id).first;
    for arm in [x, y] {
        if first != 0 && arm != 0 {
            facts.push(Fact {owner: 0, index: 0, comparison: core::Op.less, left: first, right: arm, ..});
        }
        let receiver = lengthOwner(units, m, origin(m, definitions, arm));
        if receiver == 0 {
            pushMinBounds(units, m, definitions, loop_id, index, arm, facts, budget);
            continue;
        }
        let owner = loopOwner(m, definitions, loop_id, receiver);
        if owner != 0 {
            if index != 0 {
                facts.push(Fact {owner: owner, index: index, range_end: local(m, arm),
                    loop_first: first, loop_end: arm, ..});
            }
            facts.push(Fact {owner: 0, index: 0, minimum_owner: owner, minimum: 1, ..});
        }
    }
}

fn inBindingSet(bs: const u32[:], len: i64, b: u32) -> bool {
    for i in 0..len {
        if bs[i] == b { return true; }
    }
    return false;
}

recursive fn proposeCarryConstHi(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    binding: u32,
    self_bs: u32[8]&,
    self_len: i64&,
    facts: Fact[>..<]&,
    depth: i64 = 0,
) -> u64, bool {
    if binding == 0 || depth > 8 { return 0xffffffff, false; }
    if inBindingSet(self_bs[..], self_len, binding) { return 0, true; }

    let mg_then, mg_else, if_id, found_mg = carryMerge(m, definitions, binding);
    if found_mg {
        let then_leaves = if_id != 0 && leavesSuite(m, m.node(if_id).b);
        let else_leaves = if_id != 0 && leavesSuite(m, m.node(if_id).c);
        var best: u64 = 0;
        if mg_then != 0 && !then_leaves {
            var added: Fact[8] = [Fact {0, 0, ..}; 8];
            var acount: i64 = 0;
            if if_id != 0 { collectGuardFacts(units, m, definitions, m.node(if_id).a, true, added[..], acount); }
            let saved = facts.len;
            for ai in 0..acount { facts.push(added[ai]); }
            let ht, okt = proposeCarryConstHi(units, m, definitions, mg_then, self_bs, self_len, facts, depth + 1);
            facts.resize(saved, Fact {0, 0, ..});
            if !okt { return 0xffffffff, false; }
            if ht > best { best = ht; }
        }
        if mg_else != 0 && !else_leaves {
            var added2: Fact[8] = [Fact {0, 0, ..}; 8];
            var acount2: i64 = 0;
            if if_id != 0 { collectGuardFacts(units, m, definitions, m.node(if_id).a, false, added2[..], acount2); }
            let saved = facts.len;
            for ai in 0..acount2 { facts.push(added2[ai]); }
            let he, oke = proposeCarryConstHi(units, m, definitions, mg_else, self_bs, self_len, facts, depth + 1);
            facts.resize(saved, Fact {0, 0, ..});
            if !oke { return 0xffffffff, false; }
            if he > best { best = he; }
        }
        return best, true;
    }

    let inner_id, inner_ord, found_loop = findLoopCarryOutgoing(m, definitions, binding);
    if found_loop && self_len < 8 {
        let ic = m.loopCarries(inner_id)[inner_ord];
        let h_in, ok_in = proposeCarryConstHi(units, m, definitions, ic.incoming, self_bs, self_len, facts, depth + 1);
        if !ok_in { return 0xffffffff, false; }
        var best = h_in;
        let saved_f = facts.len;
        pushRangeLoopFacts(units, m, definitions, inner_id, facts);
        let saved_body = facts.len;
        var dom_buf: Fact[16] = [Fact {0, 0, ..}; 16];
        var dom_count: i64 = 0;
        collectDominatingBodyGuards(units, m, definitions, m.loopInfo(inner_id).body, dom_buf[..], dom_count);
        for di in 0..dom_count { facts.push(dom_buf[di]); }
        self_bs[self_len] = ic.iteration;
        self_len++;
        let h_b, ok_b = proposeCarryConstHi(units, m, definitions, ic.backedge, self_bs, self_len, facts, depth + 1);
        facts.resize(saved_body, Fact {0, 0, ..});
        var ok_all = ok_b;
        if ok_b && h_b > best { best = h_b; }
        if ok_all {
            for node, idx in jumpCandidates(m, definitions, ic.iteration, true) {
                if node.tag != core::Tag.break_ || node.a != inner_id { continue; }
                let vals = m.breakValues(idx as u32);
                if inner_ord >= vals.len { ok_all = false; break; }
                let vb = local(m, vals[inner_ord]);
                if vb != 0 {
                    let hk, okk = proposeCarryConstHi(units, m, definitions, vb, self_bs, self_len, facts, depth + 1);
                    if !okk { ok_all = false; break; }
                    if hk > best { best = hk; }
                } else {
                    var cb: i64 = 48;
                    let rv = numberRange(units, m, definitions, vals[inner_ord], facts[..], [], cb);
                    if rv.hi >= 0xffffffff { ok_all = false; break; }
                    if rv.hi > best { best = rv.hi; }
                }
            }
        }
        self_len--;
        facts.resize(saved_f, Fact {0, 0, ..});
        if !ok_all { return 0xffffffff, false; }
        return best, true;
    }

    var cb: i64 = 48;
    let r = bindingRangeImpl(units, m, definitions, binding, m.binding(binding).ty, facts[..], ArgumentRanges {}, cb);
    if r.hi < 0xffffffff { return r.hi, true; }
    return 0xffffffff, false;
}

recursive fn bindingAtMostConst(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    binding: u32,
    bound_hi: u64,
    assumed_bs: u32[8]&,
    assumed_len: i64&,
    facts: Fact[>..<]&,
    depth: i64 = 0,
) -> bool {
    if binding == 0 || depth > 8 { return false; }
    if inBindingSet(assumed_bs[..], assumed_len, binding) { return true; }

    var cb: i64 = 48;
    let r_direct = bindingRangeImpl(units, m, definitions, binding, m.binding(binding).ty, facts[..], ArgumentRanges {}, cb);
    if r_direct.hi <= bound_hi { return true; }

    let mg_then, mg_else, if_id, found_mg = carryMerge(m, definitions, binding);
    if found_mg {
        let then_leaves = if_id != 0 && leavesSuite(m, m.node(if_id).b);
        let else_leaves = if_id != 0 && leavesSuite(m, m.node(if_id).c);
        if mg_then != 0 && !then_leaves {
            var added: Fact[8] = [Fact {0, 0, ..}; 8];
            var acount: i64 = 0;
            if if_id != 0 { collectGuardFacts(units, m, definitions, m.node(if_id).a, true, added[..], acount); }
            let saved = facts.len;
            for ai in 0..acount { facts.push(added[ai]); }
            let okt = bindingAtMostConst(units, m, definitions, mg_then, bound_hi, assumed_bs, assumed_len, facts, depth + 1);
            facts.resize(saved, Fact {0, 0, ..});
            if !okt { return false; }
        }
        if mg_else != 0 && !else_leaves {
            var added2: Fact[8] = [Fact {0, 0, ..}; 8];
            var acount2: i64 = 0;
            if if_id != 0 { collectGuardFacts(units, m, definitions, m.node(if_id).a, false, added2[..], acount2); }
            let saved = facts.len;
            for ai in 0..acount2 { facts.push(added2[ai]); }
            let oke = bindingAtMostConst(units, m, definitions, mg_else, bound_hi, assumed_bs, assumed_len, facts, depth + 1);
            facts.resize(saved, Fact {0, 0, ..});
            if !oke { return false; }
        }
        return true;
    }

    let inner_id, inner_ord, found_loop = findLoopCarryOutgoing(m, definitions, binding);
    if found_loop && assumed_len < 8 {
        let ic = m.loopCarries(inner_id)[inner_ord];
        if !bindingAtMostConst(units, m, definitions, ic.incoming, bound_hi, assumed_bs, assumed_len, facts, depth + 1) {
            return false;
        }
        let saved_f = facts.len;
        pushRangeLoopFacts(units, m, definitions, inner_id, facts);
        facts.push(Fact { owner: 0, index: ic.iteration, const_hi: bound_hi, .. });
        let saved_body = facts.len;
        var dom_buf: Fact[16] = [Fact {0, 0, ..}; 16];
        var dom_count: i64 = 0;
        collectDominatingBodyGuards(units, m, definitions, m.loopInfo(inner_id).body, dom_buf[..], dom_count);
        for di in 0..dom_count { facts.push(dom_buf[di]); }
        assumed_bs[assumed_len] = ic.iteration;
        assumed_len++;
        let back_ok = bindingAtMostConst(units, m, definitions, ic.backedge, bound_hi, assumed_bs, assumed_len, facts, depth + 1);
        facts.resize(saved_body, Fact {0, 0, ..});
        var all_ok = back_ok;
        if all_ok {
            for node, idx in jumpCandidates(m, definitions, ic.iteration, true) {
                if node.tag != core::Tag.break_ || node.a != inner_id { continue; }
                let vals = m.breakValues(idx as u32);
                if inner_ord >= vals.len { all_ok = false; break; }
                let vb = local(m, vals[inner_ord]);
                if vb != 0 {
                    if !bindingAtMostConst(units, m, definitions, vb, bound_hi, assumed_bs, assumed_len, facts, depth + 1) {
                        all_ok = false;
                        break;
                    }
                } else {
                    var cb2: i64 = 48;
                    let rv = numberRange(units, m, definitions, vals[inner_ord], facts[..], [], cb2);
                    if rv.hi > bound_hi { all_ok = false; break; }
                }
            }
        }
        assumed_len--;
        facts.resize(saved_f, Fact {0, 0, ..});
        return all_ok;
    }

    return false;
}

// Trace the actual array versions, not the length-only definitions
// synthesized for joins. Every write must use a value already in range.
recursive fn preservesIndexBound(units: const Module[:], m: const Module&, definitions: const u32[:],
    binding: u32, roots: const u32[:], domain: Fact&, facts: Fact[>..<]&, budget: i64&) -> bool {
    if binding == 0 || budget <= 0 { return false; }
    if inBindingSet(roots, roots.len, binding) { return true; }
    budget--;
    let init = m.binding(binding).initializer;
    if init != 0 {
        if definitions[binding] != init { return false; }
        if m.node(init).tag == core::Tag.reference {
            return preservesIndexBound(units, m, definitions, local(m, init), roots, domain, facts, budget);
        }
        if m.node(init).tag != core::Tag.update { return false; }
        let path = m.updateSelectors(init);
        if path.len != 1 || path[0].kind != core::UpdateKind.index { return false; }
        let update = m.updateInfo(init);
        let prior = local(m, update.root);
        let source = elementSource(m, definitions, update.value, facts[..], units);
        // A saved entry value, the previous version, or another bounded
        // source all work. The source read itself is checked separately.
        let limit = contentLimit(domain);
        let copied = source != 0 && (source == prior || inBindingSet(roots, roots.len, source) ||
            compatibleContent(units, m, definitions, source, domain, update.value, facts[..]));
        if !copied && !storedMarker(units, m, definitions, update.value, domain) {
            var bounded = isStrictlyLessThanNode(units, m, definitions, update.value, limit, facts[..]);
            if !bounded {
                let cv, kv = sameConstU32(m, definitions, update.value);
                if kv {
                    var bl: i64 = 48;
                    if (cv as u64) < numberRange(units, m, definitions, limit, facts[..], [], bl).lo {
                        bounded = true;
                    }
                }
            }
            if !bounded {
                let slot = local(m, update.value);
                if slot != 0 {
                    for &fact in facts[..] {
                        if fact.index == slot && !fact.upper_only && fact.loop_end != 0 &&
                            sameIndexBound(units, m, definitions, limit, fact.loop_end) {
                            bounded = true;
                            break;
                        }
                    }
                }
            }
            if !bounded { return false; }
        }
        return preservesIndexBound(units, m, definitions, prior, roots, domain, facts, budget);
    }
    let left, right, branch, merged = carryMerge(m, definitions, binding);
    if merged {
        for arm in [true, false] {
            let saved = facts.len;
            if branch != 0 && !hasLengthShrink(m, definitions) {
                var added: Fact[8] = [Fact {0, 0, ..}; 8];
                var count: i64 = 0;
                collectGuardFacts(units, m, definitions, m.node(branch).a, arm, added[..], count);
                // A direct read in an eager comparison has completed on
                // either successor. This does not prove that read itself.
                testedPositions(units, m, definitions, m.node(branch).a, facts);
                facts.append(added[..count]);
            }
            let input = if arm { left } else { right };
            let ok = preservesIndexBound(units, m, definitions, input, roots, domain, facts, budget);
            facts.resize(saved, Fact {0, 0, ..});
            if !ok { return false; }
        }
        return true;
    }
    let inner, ordinal, found = findLoopCarryOutgoing(m, definitions, binding);
    if !found { return false; }
    let carry = m.loopCarries(inner)[ordinal];
    if !preservesIndexBound(units, m, definitions, carry.incoming, roots, domain, facts, budget) { return false; }
    let saved = facts.len;
    pushRangeLoopFacts(units, m, definitions, inner, facts);
    let ok = loopPreservesIndices(units, m, definitions, inner, carry, ordinal, [carry.iteration], domain, facts, budget);
    facts.resize(saved, Fact {0, 0, ..});
    return ok;
}

// Induction must cover the normal backedge and each explicit exit,
// including continues that bypass later writes.
recursive fn loopPreservesIndices(units: const Module[:], m: const Module&, definitions: const u32[:],
    id: u32, carry: core::LoopCarry, ordinal: i64, roots: const u32[:], domain: Fact&, facts: Fact[>..<]&, budget: i64&) -> bool {
    let saved = facts.len;
    if !hasLengthShrink(m, definitions) {
        var added: Fact[8] = [Fact {0, 0, ..}; 8];
        var count: i64 = 0;
        collectDominatingBodyGuards(units, m, definitions, m.loopInfo(id).body, added[..], count);
        facts.append(added[..count]);
    }
    let valid = preservesIndexBound(units, m, definitions, carry.backedge, roots, domain, facts, budget);
    facts.resize(saved, Fact {0, 0, ..});
    if !valid { return false; }
    for node, idx in jumpCandidates(m, definitions, carry.iteration, true) {
        if node.tag != core::Tag.break_ || node.a != id { continue; }
        let values = m.breakValues(idx as u32);
        if ordinal >= values.len || !preservesIndexBound(units, m, definitions, local(m, values[ordinal]),
            roots, domain, facts, budget) { return false; }
    }
    return true;
}

fn indexEvidence(facts: const Fact[:], binding: u32) -> Fact {
    for &fact in facts {
        if fact.element_source == binding && fact.element_limit != 0 { return fact; }
    }
    return Fact {0, 0, ..};
}

// Prove a simultaneous invariant when buffers trade places. Both lengths
// and element bounds have to agree. The tentative entry facts stay local
// until every buffer has passed the backedge and exit checks.
fn collectBufferFacts(units: const Module[:], m: const Module&, definitions: const u32[:],
    id: u32, facts: Fact[>..<]&, outgoing: bool, out: Fact[:], count: i64&) {
    let carries = m.loopCarries(id);
    if carries.len < 2 || facts.len == 0 { return; }
    var roots: u32[16] = [0; 16];
    var ordinals: i64[16] = [0; 16];
    var size: i64 = 0;
    var limit: u32 = 0;
    var length: u32 = 0;
    for carry, ordinal in carries {
        let evidence = indexEvidence(facts[..], carry.incoming);
        if evidence.exact_len_owner != carry.incoming || evidence.exact_len_start != 0 || evidence.exact_len_node == 0 { continue; }
        if size == 0 {
            limit = evidence.element_limit;
            length = evidence.exact_len_node;
        } else if !sameIndexBound(units, m, definitions, limit, evidence.element_limit) ||
            !sameIndexBound(units, m, definitions, length, evidence.exact_len_node) { continue; }
        roots[size] = carry.iteration;
        ordinals[size] = ordinal;
        size++;
        if size == roots.len { break; }
    }
    if size < 2 || count + size > out.len { return; }
    let saved = facts.len;
    for root in roots[..size] {
        facts.push(Fact {owner: 0, index: 0, element_source: root, element_limit: limit, ..});
    }
    var budget: i64 = 128;
    var valid = true;
    for ordinal in ordinals[..size] {
        var domain = Fact {owner: 0, index: 0, element_limit: limit, ..};
        if !loopPreservesIndices(units, m, definitions, id, carries[ordinal], ordinal, roots[..size], domain, facts, budget) {
            valid = false;
            break;
        }
    }
    facts.resize(saved, Fact {0, 0, ..});
    if !valid { return; }
    for ordinal in ordinals[..size] {
        let carry = carries[ordinal];
        let binding = if outgoing { carry.outgoing } else { carry.iteration };
        out[count] = Fact {owner: 0, index: 0, element_source: binding, element_limit: limit,
            exact_len_owner: binding, exact_len_node: length, ..};
        count++;
    }
}

// The selected branch advances this cursor once. The other branch
// must pass through the original SSA value.
fn advancesOnBranch(units: const Module[:], m: const Module&, definitions: const u32[:],
    loop_id: u32, branch: u32, cursor: u32, start: u32, on_true: bool) -> bool {
    if cursor == 0 || m.binding(cursor).ty != types::u32_type { return false; }
    for carry in m.loopCarries(loop_id) {
        if carry.iteration != cursor { continue; }
        if carry.incoming != local(m, start) &&
            !sameTerm(units, m, definitions, definitions[carry.incoming], start) { return false; }
        for join in m.branchMerges(branch) {
            if join.result != carry.backedge { continue; }
            let unchanged = if on_true { join.else_binding } else { join.then_binding };
            let next = if on_true { join.then_binding } else { join.else_binding };
            if unchanged != cursor || next == 0 || definitions[next] == 0 { return false; }
            let step = m.node(definitions[next]);
            if scalarOperator(units, m, step) != core::Op.add || local(m, step.a) != cursor { return false; }
            let amount, known = sameConstU32(m, definitions, step.b);
            return known && amount == 1;
        }
    }
    return false;
}

// For k in low..high, i starts at low and j at mid. Exactly one
// advances per step, so i+j <= k+mid in mathematical integers (wrapping
// can only decrease the sum). Thus i >= mid implies j <= k < high.
// When i < mid, reaching the else arm of i < mid and (j >= high or p)
// also proves j < high. This says nothing about j in the true arm.
fn pairedCursorGuard(units: const Module[:], m: const Module&, definitions: const u32[:],
    id: u32, facts: Fact[>..<]&) {
    if m.loopCarries(id).len < 2 { return; }
    let loop_ = m.loopInfo(id);
    let branch = singleStatement(m, loop_.body);
    if branch == 0 || m.node(branch).tag != core::Tag.if_stmt { return; }
    let test = m.node(m.node(branch).a);
    if test.tag != core::Tag.logical || test.op != core::Op.and_ { return; }
    let choice = m.node(test.b);
    if choice.tag != core::Tag.logical || choice.op != core::Op.or_ { return; }
    let left = guardFact(units, m, definitions, test.a, true);
    let right = guardFact(units, m, definitions, choice.a, false);
    if left.comparison != core::Op.less || right.comparison != core::Op.less ||
        !sameTerm(units, m, definitions, right.right, loop_.end) { return; }
    if !advancesOnBranch(units, m, definitions, id, branch, left.index, loop_.first, true) ||
        !advancesOnBranch(units, m, definitions, id, branch, right.index, left.right, false) { return; }
    for node in jumpCandidates(m, definitions, m.loopCarries(id)[0].iteration, false) {
        if node.tag == core::Tag.break_ && node.a == id && node.op == core::Op.continue_ { return; }
    }
    facts.push(Fact {owner: 0, index: 0, else_branch: branch, false_guard: choice.a, ..});
}

// A range first..end runs at most end times. If a cursor starts at
// end and drops by at most one on every path to the next iteration,
// it is at least one on entry. The final decrement can leave zero.
fn countdownStep(units: const Module[:], m: const Module&, definitions: const u32[:],
    id: u32, carry: core::LoopCarry, ordinal: i64) -> u32 {
    let loop_ = m.loopInfo(id);
    if loop_.kind != core::LoopKind.range || m.binding(carry.incoming).ty != types::u32_type { return 0; }
    let step = definitions[carry.backedge];
    if step == 0 { return 0; }
    let n = m.node(step);
    if (n.tag != core::Tag.scalar && n.tag != core::Tag.associated) ||
        scalarOperator(units, m, n) != core::Op.sub || local(m, n.a) != carry.iteration { return 0; }
    let amount, known = sameConstU32(m, definitions, n.b);
    if !known || amount != 1 { return 0; }
    if carry.incoming != local(m, loop_.end) &&
        !sameTerm(units, m, definitions, definitions[carry.incoming], loop_.end) { return 0; }
    for node, idx in jumpCandidates(m, definitions, carry.iteration, false) {
        if node.tag != core::Tag.break_ || node.a != id || node.op != core::Op.continue_ { continue; }
        let values = m.breakValues(idx as u32);
        if ordinal >= values.len { return 0; }
        let next = local(m, values[ordinal]);
        if next != carry.iteration && next != carry.backedge { return 0; }
    }
    return step;
}

fn matchLockstepSinglePush(units: const Module[:], m: const Module&, node_id: u32, cur_b: u32) -> bool {
    if node_id == 0 || cur_b == 0 { return false; }
    var expr = node_id;
    var recv_b = cur_b;
    let n = m.node(expr);
    if n.tag == core::Tag.update {
        let uinfo = m.updateInfo(expr);
        if m.updateSelectors(expr).len != 0 || m.updatePath(expr).len != 0 { return false; }
        if local(m, uinfo.root) != cur_b { return false; }
        expr = uinfo.value;
        if uinfo.self_binding != 0 { recv_b = uinfo.self_binding; }
    }
    if expr == 0 { return false; }
    let en = m.node(expr);
    if en.tag == core::Tag.storage {
        let ch = m.children(expr);
        if ch.len >= 2 && local(m, ch[0]) == recv_b && storageAppend(m, en.c, ch[1]) == 1 {
            return true;
        }
        return false;
    }
    if en.tag == core::Tag.call {
        let ci = m.call(expr);
        if ci.target.binding == 0 || ci.arguments.len == 0 || local(m, ci.arguments[0]) != recv_b {
            return false;
        }
        let summary = summarizeCalleeReturnLength(units, m, expr, ci.target, ci.arguments.len);
        return summary.kind == 1 && summary.param_idx == 0 && summary.add_const == 1;
    }
    return false;
}

fn lockstepInitKey(units: const Module[:], m: const Module&, definitions: const u32[:], b: u32, facts: const Fact[:]) -> i64, u32 {
    if b == 0 { return -1, 0; }
    let def_id = definitions[b];
    if def_id != 0 {
        let src = origin(m, definitions, def_id);
        if src != 0 && m.node(src).tag == core::Tag.array {
            return m.node(src).b as i64, 0;
        }
        let lit, lok = literalLengthFromType(m, m.typeOf(src));
        if lok { return lit as i64, 0; }
    }
    for &f in facts {
        if f.exact_len_owner == b && f.exact_len_start == 0 && f.exact_len_node != 0 &&
            lastOwnerInvalidation(m, definitions, b, facts) < 0 {
            let cv, ck = sameConstU32(m, definitions, f.exact_len_node);
            if ck { return cv as i64, 0; }
            return -2, f.exact_len_node;
        }
    }
    return -1, 0;
}

// Reconcile a group's per-member push deltas so only members sharing the same
// count with the representative stay in sync. Returns whether >= 2 remain active.
fn lockstepDeltasEqual(delta: const i64[8]&, active_mask: u32, group_len: i64) -> bool {
    var has_ref = false;
    var ref_d: i64 = 0;
    for gi in 0..group_len {
        if ((active_mask >> (gi as u32)) & 1) == 0 { continue; }
        if !has_ref { ref_d = delta[gi]; has_ref = true; }
        else if delta[gi] != ref_d { return false; }
    }
    return has_ref;
}

// Walk `id` verifying that every active array carry in `cur[0..group_len]`
// advances only via lockstep single-element pushes with identical counts across
// every branch, merge, and loop exit.
recursive fn scanLockstepPushBody(
    units: const Module[:],
    m: const Module&,
    loop_id: u32,
    id: u32,
    ordinals: const i64[8]&,
    group_len: i64,
    active_mask: u32,
    cur: u32[8]&,
    delta: i64[8]&,
    budget: i64&,
) -> bool {
    if id == 0 { return true; }
    if budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        suite, block_ => {
            for child in m.children(id) {
                if !scanLockstepPushBody(units, m, loop_id, child, ordinals, group_len, active_mask, cur, delta, budget) {
                    return false;
                }
            }
            return true;
        },
        bind => {
            var matched_gi: i64 = -1;
            for gi in 0..group_len {
                if ((active_mask >> (gi as u32)) & 1) == 0 { continue; }
                if matchLockstepSinglePush(units, m, n.b, cur[gi]) {
                    matched_gi = gi;
                    break;
                }
            }
            if matched_gi >= 0 {
                cur[matched_gi] = n.a;
                delta[matched_gi] += 1;
                return true;
            }
            // Non-push bindings may contain early exits or nested statements;
            // require synchronized deltas before descending if non-trivial.
            if m.node(n.b).tag == core::Tag.if_value || m.node(n.b).tag == core::Tag.match_ ||
                m.node(n.b).tag == core::Tag.block_ || m.node(n.b).tag == core::Tag.suite {
                if !lockstepDeltasEqual(delta, active_mask, group_len) { return false; }
            }
            return true;
        },
        if_stmt => {
            if !lockstepDeltasEqual(delta, active_mask, group_len) { return false; }
            let base_cur = cur;
            let base_delta = delta;
            var t_cur = base_cur;
            var t_delta = base_delta;
            if !scanLockstepPushBody(units, m, loop_id, n.b, ordinals, group_len, active_mask, t_cur, t_delta, budget) {
                return false;
            }
            let t_leaves = leavesSuite(m, n.b);
            if !t_leaves && !lockstepDeltasEqual(t_delta, active_mask, group_len) { return false; }
            var e_cur = base_cur;
            var e_delta = base_delta;
            if n.c != 0 {
                if !scanLockstepPushBody(units, m, loop_id, n.c, ordinals, group_len, active_mask, e_cur, e_delta, budget) {
                    return false;
                }
            }
            let e_leaves = n.c != 0 && leavesSuite(m, n.c);
            if !e_leaves && !lockstepDeltasEqual(e_delta, active_mask, group_len) { return false; }
            if t_leaves && e_leaves { return true; }
            let merges = m.branchMerges(id);
            for gi in 0..group_len {
                if ((active_mask >> (gi as u32)) & 1) == 0 { continue; }
                var found = false;
                for merge in merges {
                    if (!t_leaves && merge.then_binding == t_cur[gi]) || (!e_leaves && merge.else_binding == e_cur[gi]) {
                        if (!t_leaves && merge.then_binding != t_cur[gi]) ||
                            (!e_leaves && merge.else_binding != e_cur[gi]) { return false; }
                        cur[gi] = merge.result;
                        found = true;
                        break;
                    }
                }
                if !found {
                    if (!t_leaves && t_cur[gi] != base_cur[gi]) || (!e_leaves && e_cur[gi] != base_cur[gi]) {
                        return false;
                    }
                    cur[gi] = base_cur[gi];
                }
                delta[gi] = base_delta[gi];
            }
            return true;
        },
        match_ => {
            if !lockstepDeltasEqual(delta, active_mask, group_len) { return false; }
            let arms = m.matchArms(id);
            if arms.len != 2 { return false; }
            let base_cur = cur;
            let base_delta = delta;
            var a0_cur = base_cur;
            var a0_delta = base_delta;
            if !scanLockstepPushBody(units, m, loop_id, arms[0].body, ordinals, group_len, active_mask, a0_cur, a0_delta, budget) {
                return false;
            }
            let a0_leaves = leavesSuite(m, arms[0].body);
            if !a0_leaves && !lockstepDeltasEqual(a0_delta, active_mask, group_len) { return false; }
            var a1_cur = base_cur;
            var a1_delta = base_delta;
            if !scanLockstepPushBody(units, m, loop_id, arms[1].body, ordinals, group_len, active_mask, a1_cur, a1_delta, budget) {
                return false;
            }
            let a1_leaves = leavesSuite(m, arms[1].body);
            if !a1_leaves && !lockstepDeltasEqual(a1_delta, active_mask, group_len) { return false; }
            if a0_leaves && a1_leaves { return true; }
            let merges = m.branchMerges(id);
            for gi in 0..group_len {
                if ((active_mask >> (gi as u32)) & 1) == 0 { continue; }
                var found = false;
                for merge in merges {
                    if (!a0_leaves && merge.then_binding == a0_cur[gi]) || (!a1_leaves && merge.else_binding == a1_cur[gi]) {
                        if (!a0_leaves && merge.then_binding != a0_cur[gi]) ||
                            (!a1_leaves && merge.else_binding != a1_cur[gi]) { return false; }
                        cur[gi] = merge.result;
                        found = true;
                        break;
                    }
                }
                if !found {
                    if (!a0_leaves && a0_cur[gi] != base_cur[gi]) || (!a1_leaves && a1_cur[gi] != base_cur[gi]) {
                        return false;
                    }
                    cur[gi] = base_cur[gi];
                }
                delta[gi] = base_delta[gi];
            }
            return true;
        },
        pattern_bind => {
            if !lockstepDeltasEqual(delta, active_mask, group_len) { return false; }
            if n.c != 0 {
                if !leavesSuite(m, n.c) { return false; }
                var e_cur = cur;
                var e_delta = delta;
                if !scanLockstepPushBody(units, m, loop_id, n.c, ordinals, group_len, active_mask, e_cur, e_delta, budget) {
                    return false;
                }
            }
            return true;
        },
        break_ => {
            if !lockstepDeltasEqual(delta, active_mask, group_len) { return false; }
            if n.a == loop_id {
                let vals = m.breakValues(id);
                for gi in 0..group_len {
                    if ((active_mask >> (gi as u32)) & 1) == 0 { continue; }
                    let ord = ordinals[gi];
                    if ord >= vals.len || local(m, vals[ord]) != cur[gi] { return false; }
                }
            }
            return true;
        },
        return_ => {
            return lockstepDeltasEqual(delta, active_mask, group_len);
        },
        _ => {
            return lockstepDeltasEqual(delta, active_mask, group_len);
        },
    }
}

fn tryLockstepGroup(
    units: const Module[:],
    m: const Module&,
    loop_id: u32,
    carries: const core::LoopCarry[:],
    grp_ord: const i64[8]&,
    grp_len: i64,
) -> bool {
    let mask: u32 = ((1 as u32) << (grp_len as u32)) - 1;
    var cur: u32[8] = [0; 8];
    var delta: i64[8] = [0; 8];
    for gi in 0..grp_len { cur[gi] = carries[grp_ord[gi]].iteration; }
    var budget: i64 = 512;
    if !scanLockstepPushBody(units, m, loop_id, m.loopInfo(loop_id).body, grp_ord, grp_len, mask, cur, delta, budget) {
        return false;
    }
    if !lockstepDeltasEqual(delta, mask, grp_len) { return false; }
    for gi in 0..grp_len {
        let carry = carries[grp_ord[gi]];
        if carry.backedge != 0 && carry.backedge != cur[gi] { return false; }
    }
    return true;
}

fn collectLockstepPushLengths(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    loop_id: u32,
    facts: const Fact[:],
    out: Fact[:],
    count: i64&,
) {
    let carries = m.loopCarries(loop_id);
    if carries.len < 2 { return; }
    var c_ord: i64[8] = [0; 8];
    var c_klen: i64[8] = [-1; 8];
    var c_nlen: u32[8] = [0; 8];
    var c_cnt: i64 = 0;
    for carry, ordinal in carries {
        if m.types.node(m.binding(carry.incoming).ty).tag != types::Tag.array { continue; }
        let kl, nl = lockstepInitKey(units, m, definitions, carry.incoming, facts);
        if kl == -1 { continue; }
        if c_cnt >= 8 { break; }
        c_ord[c_cnt] = ordinal;
        c_klen[c_cnt] = kl;
        c_nlen[c_cnt] = nl;
        c_cnt += 1;
    }
    if c_cnt < 2 { return; }
    var visited: u32 = 0;
    for i in 0..c_cnt {
        if ((visited >> (i as u32)) & 1) != 0 { continue; }
        var grp_ord: i64[8] = [0; 8];
        var grp_len: i64 = 0;
        for j in i..c_cnt {
            if ((visited >> (j as u32)) & 1) != 0 { continue; }
            var same_init = false;
            if c_klen[i] >= 0 && c_klen[j] == c_klen[i] { same_init = true; }
            else if c_klen[i] == -2 && c_klen[j] == -2 &&
                sameTerm(units, m, definitions, c_nlen[i], c_nlen[j]) { same_init = true; }
            if same_init {
                grp_ord[grp_len] = c_ord[j];
                grp_len += 1;
                visited |= (1 as u32) << (j as u32);
            }
        }
        if grp_len < 2 { continue; }
        if tryLockstepGroup(units, m, loop_id, carries, grp_ord, grp_len) {
            for a in 0..grp_len {
                let ao = carries[grp_ord[a]].outgoing;
                if ao == 0 { continue; }
                for b in 0..grp_len {
                    if a == b || count >= out.len { continue; }
                    let bo = carries[grp_ord[b]].outgoing;
                    if bo == 0 { continue; }
                    out[count] = Fact {owner: 0, index: 0, grow_owner: ao, grow_prev: bo, grow_min: 0, ..};
                    count++;
                }
            }
        } else if grp_len > 2 {
            for a in 0..grp_len {
                for b in (a + 1)..grp_len {
                    var pair: i64[8] = [0; 8];
                    pair[0] = grp_ord[a];
                    pair[1] = grp_ord[b];
                    if tryLockstepGroup(units, m, loop_id, carries, pair, 2) {
                        let ao = carries[grp_ord[a]].outgoing;
                        let bo = carries[grp_ord[b]].outgoing;
                        if ao != 0 && bo != 0 {
                            if count < out.len {
                                out[count] = Fact {owner: 0, index: 0, grow_owner: ao, grow_prev: bo, grow_min: 0, ..};
                                count++;
                            }
                            if count < out.len {
                                out[count] = Fact {owner: 0, index: 0, grow_owner: bo, grow_prev: ao, grow_min: 0, ..};
                                count++;
                            }
                        }
                    }
                }
            }
        }
    }
}

fn collectLoopCarryFacts(
    units: const Module[:],
    m: const Module&,
    definitions: const u32[:],
    loop_id: u32,
    facts: Fact[>..<]&,
    for_outgoing: bool,
    out: Fact[:],
    count: i64&,
) {
    let loop_ = m.loopInfo(loop_id);
    if loop_.kind == core::LoopKind.forever && !for_outgoing {
        collectCursorLoopFacts(units, m, definitions, loop_id, out, count);
    }
    let saved_entry = facts.len;
    if loop_.kind == core::LoopKind.range && for_outgoing {
        pushRangeLoopFacts(units, m, definitions, loop_id, facts);
    }
    let saved_range = facts.len;
    var dom_buf: Fact[16] = [Fact {0, 0, ..}; 16];
    var dom_count: i64 = 0;
    collectDominatingBodyGuards(units, m, definitions, loop_.body, dom_buf[..], dom_count);
    let carries = m.loopCarries(loop_id);
    collectBufferFacts(units, m, definitions, loop_id, facts, for_outgoing, out, count);
    if for_outgoing {
        collectLockstepPushLengths(units, m, definitions, loop_id, facts[..saved_entry], out, count);
    }
    for carry, ordinal in carries {
        if count >= out.len { break; }
        let binding = if for_outgoing { carry.outgoing } else { carry.iteration };
        // Transport a joined extent once per loop, not at every access.
        for f in facts[..saved_entry] {
            if f.minimum_owner == 0 || f.minimum_owner != carry.incoming { continue; }
            if lastOwnerInvalidation(m, definitions, carry.incoming, facts[..]) >= 0 ||
                !loopKeepsLength(m, definitions, loop_id, carry, ordinal, for_outgoing, true, units) { break; }
            var bound = f;
            bound.minimum_owner = binding;
            if bound.exact_len_owner == carry.incoming { bound.exact_len_owner = binding; }
            out[count] = bound;
            count++;
            break;
        }
        if count >= out.len { break; }
        // Transport exact scalar lengths across loops that never resize this carry.
        for f in facts[..saved_entry] {
            if f.exact_len_owner == 0 || f.exact_len_start != 0 || f.exact_len_node == 0 ||
                f.exact_len_owner != carry.incoming { continue; }
            if m.typeOf(f.exact_len_node) != types::u32_type { continue; }
            let _, is_const_len = sameConstU32(m, definitions, f.exact_len_node);
            if local(m, f.exact_len_node) == 0 && !is_const_len { continue; }
            if lastOwnerInvalidation(m, definitions, carry.incoming, facts[..]) >= 0 ||
                !loopKeepsLength(m, definitions, loop_id, carry, ordinal, for_outgoing, false, units) { break; }
            if count < out.len {
                out[count] = Fact { owner: 0, index: 0, exact_len_owner: binding, exact_len_node: f.exact_len_node, .. };
                count++;
            }
            break;
        }
        if count >= out.len { break; }
        if m.binding(carry.incoming).ty == types::u32_type {
            var stride: u32 = 0;
            if loop_.kind == core::LoopKind.range || (!for_outgoing && loop_.kind == core::LoopKind.array) {
                stride = boundedCursorCarry(units, m, definitions, loop_id, carry, ordinal, for_outgoing);
            }
            let inc_z, inc_kz = sameConstU32(m, definitions, directDefinition(m, definitions, carry.incoming));
            let inc_is_zero = inc_kz && inc_z == 0;
            if !for_outgoing && loop_.kind == core::LoopKind.array && stride == 1 && inc_is_zero {
                out[count] = Fact {owner: local(m, loop_.first), index: carry.iteration, ..};
                count++;
            } else if loop_.kind == core::LoopKind.range && loop_.first != 0 && stride != 0 {
                // A cursor that starts at the lower endpoint and advances
                // by at most one never passes the implicit range index.
                // This is an entry fact only, including after a continue.
                if !for_outgoing && stride == 1 && local(m, loop_.first) == carry.incoming &&
                    carry.incoming != 0 && loop_.end != 0 &&
                    lastPathInvalidation(m, definitions, projectedOwner(m,
                        lengthTargetNode(units, m, origin(m, definitions, loop_.end))), facts[..]) < 0 {
                    out[count] = Fact {owner: 0, index: carry.iteration, loop_end: loop_.end, ..};
                    count++;
                    if count >= out.len { break; }
                }
                let c0, k0 = sameConstU32(m, definitions, loop_.first);
                if k0 && c0 == 0 && (stride > 1 || !inc_is_zero) && loop_.end != 0 {
                    var budget: i64 = 64;
                    let r_start = if inc_is_zero { Interval {0, 0} } else {
                        bindingRangeImpl(units, m, definitions, carry.incoming, types::u32_type, facts[..saved_entry], ArgumentRanges {}, budget)
                    };
                    let rows = numberRange(units, m, definitions, loop_.end, facts[..saved_entry], [], budget);
                    if rows.hi <= 0xffffffff / (stride as u64) && r_start.hi <= 0xffffffff - rows.hi * (stride as u64) {
                        let start_b = if inc_is_zero { 0 } else { carry.incoming };
                        if !for_outgoing {
                            out[count] = Fact {owner: 0, index: 0, cursor_binding: carry.iteration,
                                cursor_start: start_b, cursor_end: loop_.end, cursor_stride: stride, ..};
                            count++;
                        } else {
                            let max_out = r_start.hi + rows.hi * (stride as u64);
                            out[count] = Fact {owner: 0, index: 0, upper_only: true, cursor_binding: carry.outgoing,
                                cursor_start: start_b, cursor_end: loop_.end, cursor_stride: stride, ..};
                            count++;
                            if count < out.len && max_out < 0xffffffff {
                                out[count] = Fact {owner: 0, index: carry.outgoing, const_hi: max_out, ..};
                                count++;
                            }
                        }
                    }
                } else if k0 && c0 == 0 && stride == 1 && inc_is_zero {
                    let end_owner = lengthOwner(units, m, origin(m, definitions, loop_.end));
                    if !for_outgoing {
                        if end_owner != 0 {
                            out[count] = Fact {owner: end_owner, index: carry.iteration, ..};
                            count++;
                        } else if loop_.end != 0 {
                            out[count] = Fact {owner: 0, index: carry.iteration, range_end: local(m, loop_.end), loop_end: loop_.end, ..};
                            count++;
                        }
                    } else {
                        if end_owner != 0 {
                            out[count] = Fact {owner: end_owner, index: carry.outgoing, upper_only: true, ..};
                            count++;
                        } else if loop_.end != 0 {
                            out[count] = Fact {owner: 0, index: carry.outgoing, upper_only: true, range_end: local(m, loop_.end), loop_end: loop_.end, ..};
                            count++;
                        }
                    }
                }
            }
            if count >= out.len { break; }
            // Bounded multiplicative scaling (e.g., `for 0..31: cap := self * 2`)
            // preserves positivity and an exact non-wrapping upper bound.
            if loop_.kind == core::LoopKind.range && loop_.first != 0 && loop_.end != 0 {
                let f_c, kf_c = sameConstU32(m, definitions, loop_.first);
                let e_c, ke_c = sameConstU32(m, definitions, loop_.end);
                if kf_c && ke_c && e_c >= f_c && (e_c - f_c) <= 31 {
                    var sb_bud: i64 = 48;
                    let r_inc_s = bindingRangeImpl(units, m, definitions, carry.incoming, types::u32_type, facts[..saved_entry], ArgumentRanges {}, sb_bud);
                    if r_inc_s.lo >= 1 && r_inc_s.hi > 0 && r_inc_s.hi <= 0xffffffff {
                        let factor = boundedScaleCarry(units, m, definitions, loop_id, carry, ordinal, for_outgoing);
                        if factor >= 1 {
                            var max_val: u64 = r_inc_s.hi;
                            var fits_scale = true;
                            for _ in 0..((e_c - f_c) as i64) {
                                if max_val > 0xffffffff / (factor as u64) { fits_scale = false; break; }
                                max_val *= factor as u64;
                            }
                            if fits_scale && count < out.len {
                                out[count] = Fact { owner: 0, index: binding, const_lo: r_inc_s.lo, const_hi: max_val, .. };
                                count++;
                            }
                        }
                    }
                }
            }
            if count >= out.len { break; }
            if for_outgoing && loop_.kind == core::LoopKind.range && loop_.can_exit {
                let found = searchResult(units, m, definitions, loop_id, carry, ordinal);
                if found.search_owner != 0 { out[count] = found; count++; }
            }
            if count >= out.len { break; }
        }
        let step = countdownStep(units, m, definitions, loop_id, carry, ordinal);
        if step != 0 {
            let n = m.node(step);
            let positive = Fact {owner: 0, index: 0, comparison: core::Op.greater_equal, left: n.a, right: n.b, ..};
            facts.push(positive);
            if !for_outgoing {
                out[count] = positive;
                count++;
                if count >= out.len { break; }
            }
        }
        var found, is_strict, limit_node, limit_owner = findForeverCarryCandidate(units, m, definitions, carry.incoming, facts[..]);
        // Base-case fallback: if `carry.incoming` is constant 0 (`0 <= big` always holds for u32),
        // propose `big` from dominating loop guards like `while big - i >= 16:` or `while i <= big - c:`,
        // or from a `range` loop's upper bound `loop_.end` (strict `< loop_.end` when `loop_.end >= 1`).
        if !found && carry.incoming != 0 && m.binding(carry.incoming).ty == types::u32_type {
            let inc_def = if carry.incoming < definitions.len { definitions[carry.incoming] } else { 0 };
            let c0, k0 = sameConstU32(m, definitions, inc_def);
            if k0 && c0 == 0 {
                for di in 0..dom_count {
                    let df = dom_buf[di];
                    if df.comparison == core::Op.none { continue; }
                    var cand_big: u32 = 0;
                    var cand_strict = false;
                    if (df.comparison == core::Op.less || df.comparison == core::Op.less_equal) &&
                        local(m, df.left) == carry.iteration {
                        let rn = m.node(origin(m, definitions, df.right));
                        let rop = if rn.ty == types::u32_type && (rn.tag == core::Tag.scalar || rn.tag == core::Tag.associated) { scalarOperator(units, m, rn) } else { core::Op.none };
                        if rop == core::Op.div || rop == core::Op.shift_right {
                            let rna_n = m.node(origin(m, definitions, rn.a));
                            if rna_n.ty == types::u32_type && (rna_n.tag == core::Tag.scalar || rna_n.tag == core::Tag.associated) &&
                                scalarOperator(units, m, rna_n) == core::Op.sub {
                                cand_big = rna_n.a;
                            } else {
                                cand_big = rn.a;
                            }
                            var db: i64 = 32;
                            cand_strict = numberRange(units, m, definitions, cand_big, facts[..], [], db).lo >= 1;
                        } else {
                            let big_s, _, ok_s = matchSubConstOrSat(units, m, definitions, df.right, facts[..]);
                            cand_big = if ok_s { big_s } else { df.right };
                        }
                    } else if (df.comparison == core::Op.greater || df.comparison == core::Op.greater_equal) &&
                        local(m, df.right) == carry.iteration {
                        let ln = m.node(origin(m, definitions, df.left));
                        let lop = if ln.ty == types::u32_type && (ln.tag == core::Tag.scalar || ln.tag == core::Tag.associated) { scalarOperator(units, m, ln) } else { core::Op.none };
                        if lop == core::Op.div || lop == core::Op.shift_right {
                            let lna_n = m.node(origin(m, definitions, ln.a));
                            if lna_n.ty == types::u32_type && (lna_n.tag == core::Tag.scalar || lna_n.tag == core::Tag.associated) &&
                                scalarOperator(units, m, lna_n) == core::Op.sub {
                                cand_big = lna_n.a;
                            } else {
                                cand_big = ln.a;
                            }
                            var db: i64 = 32;
                            cand_strict = numberRange(units, m, definitions, cand_big, facts[..], [], db).lo >= 1;
                        } else {
                            let big_s, _, ok_s = matchSubConstOrSat(units, m, definitions, df.left, facts[..]);
                            cand_big = if ok_s { big_s } else { df.left };
                        }
                    } else {
                        var diff_n: u32 = 0;
                        if df.comparison == core::Op.greater_equal || df.comparison == core::Op.greater {
                            diff_n = df.left;
                        } else if df.comparison == core::Op.less_equal || df.comparison == core::Op.less {
                            diff_n = df.right;
                        }
                        if diff_n != 0 {
                            let dsrc = origin(m, definitions, diff_n);
                            if dsrc != 0 {
                                let dn = m.node(dsrc);
                                if dn.ty == types::u32_type &&
                                    (dn.tag == core::Tag.scalar || dn.tag == core::Tag.associated) &&
                                    scalarOperator(units, m, dn) == core::Op.sub &&
                                    local(m, dn.b) == carry.iteration {
                                    cand_big = dn.a;
                                }
                            }
                        }
                        // Also propose `cand_big = rhs` from `while i + c <= rhs:` / `while rhs >= i + c:`
                        // when `rhs` is an Array/View length (bounded <= 0x3fffffff in Squid Wasm32).
                        if cand_big == 0 {
                            var add_lhs: u32 = 0;
                            var add_lim: u32 = 0;
                            if df.comparison == core::Op.less_equal || df.comparison == core::Op.less {
                                add_lhs = df.left; add_lim = df.right;
                            } else if df.comparison == core::Op.greater_equal || df.comparison == core::Op.greater {
                                add_lhs = df.right; add_lim = df.left;
                            }
                            if add_lhs != 0 && add_lim != 0 {
                                let sa, sc, is_add = matchAddConst(units, m, definitions, add_lhs);
                                if is_add && sc <= 65536 && local(m, sa) == carry.iteration {
                                    var lim_safe = lengthOwner(units, m, origin(m, definitions, add_lim)) != 0;
                                    if !lim_safe {
                                        var lb: i64 = 32;
                                        let r_lim = numberRange(units, m, definitions, add_lim, facts[..], [], lb);
                                        if r_lim.hi <= (0xffffffff as u64) - (sc as u64) {
                                            lim_safe = true;
                                        }
                                    }
                                    if !lim_safe {
                                        let lb_lim = local(m, add_lim);
                                        if lb_lim != 0 {
                                            for fc in facts {
                                                if fc.owner != 0 && fc.index == lb_lim {
                                                    lim_safe = true;
                                                    break;
                                                }
                                            }
                                        }
                                    }
                                    if lim_safe {
                                        cand_big = add_lim;
                                    }
                                }
                            }
                        }
                    }
                    if cand_big != 0 {
                        found = true;
                        is_strict = cand_strict;
                        limit_node = cand_big;
                        limit_owner = lengthOwner(units, m, origin(m, definitions, cand_big));
                        break;
                    }
                }
                // Secondary dominating-guard fallback (e.g. heap sift-down `let left = k * 2 + 1; if left >= count: break; ... k := child`):
                // propose a non-constant positive upper bound `lim` from any dominating `x < lim` guard in `dom_buf`.
                if !found {
                    for di in 0..dom_count {
                        let df = dom_buf[di];
                        var cand_lim: u32 = 0;
                        if df.comparison == core::Op.less { cand_lim = df.right; }
                        else if df.comparison == core::Op.greater { cand_lim = df.left; }
                        if cand_lim == 0 || m.typeOf(cand_lim) != types::u32_type { continue; }
                        let _, is_k = sameConstU32(m, definitions, cand_lim);
                        if is_k { continue; }
                        var lb2: i64 = 32;
                        if numberRange(units, m, definitions, cand_lim, facts[..], [], lb2).lo >= 1 {
                            found = true;
                            is_strict = true;
                            limit_node = cand_lim;
                            limit_owner = lengthOwner(units, m, origin(m, definitions, cand_lim));
                            break;
                        }
                    }
                }
                if !found && loop_.kind == core::LoopKind.range && loop_.end != 0 {
                    var eb: i64 = 32;
                    let r_end = numberRange(units, m, definitions, loop_.end, facts[..], [], eb);
                    found = true;
                    is_strict = r_end.lo >= 1;
                    limit_node = loop_.end;
                    limit_owner = lengthOwner(units, m, origin(m, definitions, loop_.end));
                }
            }
        }
        var emitted_sym = false;
        var emitted_strict = false;
        if found {
            var effective_owner = limit_owner;
            if effective_owner != 0 {
                effective_owner = loopOwner(m, definitions, loop_id, effective_owner);
            }
            var try_strict = is_strict;
            for _attempt in 0..2 {
                let saved = facts.len;
                facts.push(Fact {
                    owner: effective_owner,
                    index: carry.iteration,
                    upper_only: !try_strict,
                    loop_end: limit_node,
                    ..
                });
                let saved_with_hyp = facts.len;
                for di in 0..dom_count { facts.push(dom_buf[di]); }
                let back_ok = bindingPreservesCarryBound(units, m, definitions, carry.backedge, carry.iteration, try_strict, limit_node, effective_owner, facts, 0);
                facts.resize(saved_with_hyp, Fact {0, 0, ..});
                if back_ok {
                    var breaks_ok = true;
                    for node, idx in jumpCandidates(m, definitions, carry.iteration, for_outgoing) {
                        if node.tag != core::Tag.break_ || node.a != loop_id { continue; }
                        let is_cont = node.op == core::Op.continue_;
                        if !is_cont && !for_outgoing { continue; }
                        let vals = m.breakValues(idx as u32);
                        if ordinal >= vals.len { breaks_ok = false; break; }
                        let vb = local(m, vals[ordinal]);
                        if !bindingPreservesCarryBound(units, m, definitions, vb, carry.iteration, try_strict, limit_node, effective_owner, facts, 0) {
                            breaks_ok = false;
                            break;
                        }
                    }
                    if breaks_ok {
                        let target_binding = if for_outgoing { carry.outgoing } else { carry.iteration };
                        let fact_owner = if for_outgoing { limit_owner } else { effective_owner };
                        out[count] = Fact {
                            owner: fact_owner,
                            index: target_binding,
                            upper_only: !try_strict,
                            loop_end: limit_node,
                            ..
                        };
                        count++;
                        emitted_sym = true;
                        emitted_strict = try_strict;
                        facts.resize(saved, Fact {0, 0, ..});
                        break;
                    }
                }
                facts.resize(saved, Fact {0, 0, ..});
                if !try_strict { break; }
                try_strict = false;
            }
        }
        // Inductive constant upper-bound inference for mutable u32 loop carries
        // across all loop kinds, branch merges, and nested loops
        // (e.g., `if nb < 32: nb := nb + 1`, `if score > best: best_w := w`).
        if (!emitted_sym || !emitted_strict) && count < out.len && carry.incoming != 0 && m.binding(carry.incoming).ty == types::u32_type {
            var cb1: i64 = 64;
            let r_inc = bindingRangeImpl(units, m, definitions, carry.incoming, types::u32_type, facts[..], ArgumentRanges {}, cb1);
            if r_inc.hi < 0xffffffff {
                var self_bs: u32[8] = [0; 8];
                self_bs[0] = carry.iteration;
                var self_len: i64 = 1;
                let saved_c = facts.len;
                for di in 0..dom_count { facts.push(dom_buf[di]); }
                let h_back, ok_back = proposeCarryConstHi(units, m, definitions, carry.backedge, self_bs, self_len, facts, 0);
                facts.resize(saved_c, Fact {0, 0, ..});
                var ok_prop = ok_back;
                var cand_hi = if h_back > r_inc.hi { h_back } else { r_inc.hi };
                if ok_prop {
                    for node, idx in jumpCandidates(m, definitions, carry.iteration, false) {
                        if node.tag != core::Tag.break_ || node.a != loop_id { continue; }
                        if node.op != core::Op.continue_ { continue; }
                        let vals = m.breakValues(idx as u32);
                        if ordinal >= vals.len { ok_prop = false; break; }
                        let vb = local(m, vals[ordinal]);
                        if vb != 0 {
                            let hc, okc = proposeCarryConstHi(units, m, definitions, vb, self_bs, self_len, facts, 0);
                            if !okc { ok_prop = false; break; }
                            if hc > cand_hi { cand_hi = hc; }
                        } else {
                            var cb_c: i64 = 48;
                            let rc = numberRange(units, m, definitions, vals[ordinal], facts[..], [], cb_c);
                            if rc.hi >= 0xffffffff { ok_prop = false; break; }
                            if rc.hi > cand_hi { cand_hi = rc.hi; }
                        }
                    }
                }
                if ok_prop && cand_hi < 0xffffffff {
                    let saved_h = facts.len;
                    facts.push(Fact { owner: 0, index: carry.iteration, const_hi: cand_hi, .. });
                    var assumed_bs: u32[8] = [0; 8];
                    assumed_bs[0] = carry.iteration;
                    var assumed_len: i64 = 1;
                    let saved_dom = facts.len;
                    for di in 0..dom_count { facts.push(dom_buf[di]); }
                    let back_c_ok = bindingAtMostConst(units, m, definitions, carry.backedge, cand_hi, assumed_bs, assumed_len, facts, 0);
                    facts.resize(saved_dom, Fact {0, 0, ..});
                    var final_hi = cand_hi;
                    var breaks_c_ok = back_c_ok;
                    if breaks_c_ok {
                        for node, idx in jumpCandidates(m, definitions, carry.iteration, for_outgoing) {
                            if node.tag != core::Tag.break_ || node.a != loop_id { continue; }
                            let is_cont = node.op == core::Op.continue_;
                            if !is_cont && !for_outgoing { continue; }
                            let vals = m.breakValues(idx as u32);
                            if ordinal >= vals.len { breaks_c_ok = false; break; }
                            let vb = local(m, vals[ordinal]);
                            if is_cont {
                                if vb != 0 {
                                    if !bindingAtMostConst(units, m, definitions, vb, cand_hi, assumed_bs, assumed_len, facts, 0) {
                                        breaks_c_ok = false;
                                        break;
                                    }
                                } else {
                                    var cb3: i64 = 64;
                                    let r_v = numberRange(units, m, definitions, vals[ordinal], facts[..], [], cb3);
                                    if r_v.hi > cand_hi { breaks_c_ok = false; break; }
                                }
                            } else {
                                if vb != 0 && bindingAtMostConst(units, m, definitions, vb, final_hi, assumed_bs, assumed_len, facts, 0) {
                                    continue;
                                }
                                var cb3: i64 = 64;
                                let r_v = numberRange(units, m, definitions, vals[ordinal], facts[..], [], cb3);
                                if r_v.hi >= 0xffffffff { breaks_c_ok = false; break; }
                                if r_v.hi > final_hi { final_hi = r_v.hi; }
                            }
                        }
                    }
                    facts.resize(saved_h, Fact {0, 0, ..});
                    if breaks_c_ok && final_hi < 0xffffffff {
                        let target_binding = if for_outgoing { carry.outgoing } else { carry.iteration };
                        out[count] = Fact { owner: 0, index: target_binding, const_hi: final_hi, .. };
                        count++;
                    }
                }
            }
        }
    }
    // A reverse map can store another carry's position. Use only
    // independently established strict scalar invariants, never a
    // tentative content bound from the map being checked.
    facts.resize(saved_range, Fact {0, 0, ..});
    let scalar_end = count;
    for &bound in out[..scalar_end] {
        if bound.index == 0 || bound.upper_only || bound.loop_end == 0 { continue; }
        for pos in carries {
            if m.binding(pos.incoming).ty != types::u32_type { continue; }
            let target = if for_outgoing { pos.outgoing } else { pos.iteration };
            if bound.index == target {
                facts.push(Fact {owner: 0, index: pos.iteration, loop_end: bound.loop_end, ..});
                break;
            }
        }
    }
    for carry, ordinal in carries {
        if count >= out.len { break; }
        let evidence = contentEvidence(facts[..saved_entry], carry.incoming);
        let binding = if for_outgoing { carry.outgoing } else { carry.iteration };
        let domain = contentLimit(evidence);
        let existing = contentEvidence(out[..count], binding);
        if domain != 0 && contentLimit(existing) == 0 {
            var budget: i64 = 64;
            var bounded = copyContent(evidence, binding);
            if loopPreservesIndices(units, m, definitions, loop_id, carry, ordinal, [carry.iteration], bounded, facts, budget) {
                if evidence.exact_len_owner == carry.incoming && evidence.exact_len_start == 0 {
                    bounded.exact_len_owner = binding;
                    bounded.exact_len_node = evidence.exact_len_node;
                }
                out[count] = bounded;
                count++;
            }
        }
    }
    facts.resize(saved_entry, Fact {0, 0, ..});
}

struct CtorPayloadSummary {
    found_any: bool = false,
    failed: bool = false,
    param_idx: i64 = -1,
    strict: bool = false,
    const_hi: u64 = 0xffffffff,
}

fn mergeCtorPayloadExit(units: const Module[:], m: const Module&, params: const core::Parameter[:],
    payload: u32, guards: const Fact[:], summary: CtorPayloadSummary&) {
    if summary.failed || payload == 0 || m.typeOf(payload) != types::u32_type { summary.failed = true; return; }
    var p_found: i64 = -1;
    var p_strict = false;
    for gf in guards {
        if gf.comparison == core::Op.none { continue; }
        var other: u32 = 0;
        var strict_here = false;
        if (gf.comparison == core::Op.less || gf.comparison == core::Op.less_equal || gf.comparison == core::Op.equal) &&
            sameTerm(units, m, [], gf.left, payload) {
            other = gf.right;
            strict_here = gf.comparison == core::Op.less;
        } else if (gf.comparison == core::Op.greater || gf.comparison == core::Op.greater_equal || gf.comparison == core::Op.equal) &&
            sameTerm(units, m, [], gf.right, payload) {
            other = gf.left;
            strict_here = gf.comparison == core::Op.greater;
        }
        if other == 0 { continue; }
        let ord = findParamOrdinal(params, local(m, other));
        if ord >= 0 {
            if p_found < 0 || (ord == p_found && strict_here) {
                p_found = ord;
                p_strict = strict_here;
            }
        }
    }
    var rbud: i64 = 48;
    let hi = numberRange(units, m, [], payload, guards, [], rbud).hi;
    if p_found < 0 && hi >= 0xffffffff { summary.failed = true; return; }
    if !summary.found_any {
        summary.found_any = true;
        summary.param_idx = p_found;
        summary.strict = p_strict;
        summary.const_hi = hi;
        return;
    }
    if summary.param_idx != p_found { summary.param_idx = -1; summary.strict = false; }
    else { summary.strict = summary.strict && p_strict; }
    if hi > summary.const_hi { summary.const_hi = hi; }
    if summary.param_idx < 0 && summary.const_hi >= 0xffffffff { summary.failed = true; }
}

// Walk every reachable return of `body` constructing `want_tag`, collecting
// U32 payload upper bounds established by dominating path guards.
recursive fn ctorPayloadPaths(units: const Module[:], m: const Module&, body: const core::Body&,
    id: u32, result: bool, want_tag: u32, guards: Fact[16]&, gcount: i64,
    summary: CtorPayloadSummary&, budget: i64&, depth: u32) -> bool {
    if summary.failed || id == 0 { return false; }
    if depth >= 16 || budget <= 0 { summary.failed = true; return false; }
    budget--;
    let n = m.node(id);
    if n.tag == core::Tag.panic { return false; }
    if n.tag == core::Tag.return_ && n.b == body.root {
        let _ = ctorPayloadPaths(units, m, body, n.a, true, want_tag, guards, gcount, summary, budget, depth + 1);
        return false;
    }
    if n.tag == core::Tag.block_ || n.tag == core::Tag.suite {
        let stmts = m.children(id);
        var live = true;
        var cur_guards: Fact[16] = guards;
        var cur_g = gcount;
        for child, i in stmts {
            let is_last = result && i + 1 == stmts.len;
            let cn = m.node(child);
            if !is_last && cn.tag == core::Tag.if_stmt && simpleOperand(m, cn.a, budget) {
                var then_g: Fact[16] = cur_guards;
                var then_c = cur_g;
                collectGuardFacts(units, m, [], cn.a, true, then_g[..], then_c);
                let then_live = ctorPayloadPaths(units, m, body, cn.b, false, want_tag, then_g, then_c, summary, budget, depth + 1);
                var else_g: Fact[16] = cur_guards;
                var else_c = cur_g;
                collectGuardFacts(units, m, [], cn.a, false, else_g[..], else_c);
                let else_live = if cn.c != 0 {
                    ctorPayloadPaths(units, m, body, cn.c, false, want_tag, else_g, else_c, summary, budget, depth + 1)
                } else { true };
                if summary.failed { return false; }
                if !then_live && !else_live { return false; }
                if then_live && !else_live { cur_guards = then_g; cur_g = then_c; }
                else if !then_live && else_live { cur_guards = else_g; cur_g = else_c; }
                continue;
            }
            live = ctorPayloadPaths(units, m, body, child, is_last, want_tag, cur_guards, cur_g, summary, budget, depth + 1);
            if !live || summary.failed { return false; }
        }
        return live;
    }
    if (n.tag == core::Tag.if_stmt || n.tag == core::Tag.if_value) && simpleOperand(m, n.a, budget) {
        let is_val = result && n.tag == core::Tag.if_value;
        var then_g: Fact[16] = guards;
        var then_c = gcount;
        collectGuardFacts(units, m, [], n.a, true, then_g[..], then_c);
        let tl = ctorPayloadPaths(units, m, body, n.b, is_val, want_tag, then_g, then_c, summary, budget, depth + 1);
        var else_g: Fact[16] = guards;
        var else_c = gcount;
        collectGuardFacts(units, m, [], n.a, false, else_g[..], else_c);
        let el = if n.c != 0 {
            ctorPayloadPaths(units, m, body, n.c, is_val, want_tag, else_g, else_c, summary, budget, depth + 1)
        } else { !is_val };
        return tl || el;
    }
    if result {
        if n.tag == core::Tag.construct {
            if !simpleOperand(m, n.b, budget) { summary.failed = true; return false; }
            if m.constructor(n.a).tag == want_tag {
                mergeCtorPayloadExit(units, m, m.bodyParameters(body), n.b, guards[..gcount], summary);
            }
            return false;
        }
        summary.failed = true;
        return false;
    }
    if n.tag == core::Tag.bind {
        if !simpleOperand(m, n.b, budget) { summary.failed = true; return false; }
        return true;
    }
    if simpleOperand(m, id, budget) { return true; }
    summary.failed = true;
    return false;
}

recursive fn collectPatternLengthFacts(units: const Module[:], m: const Module&, definitions: const u32[:], pat_id: u32, val_id: u32, facts: const Fact[:], out: Fact[:], count: i64&) {
    if pat_id == 0 || val_id == 0 || count >= out.len { return; }
    let pat = m.pattern(pat_id);
    if pat.tag == core::PatternTag.collection {
        // Each fixed element on either side of a rest pattern must exist.
        var minimum = pat.b;
        if pat.c != 0 { minimum--; }
        addMinimum(m, definitions, val_id, minimum, out, count);
        return;
    }
    if pat.tag == core::PatternTag.bind && m.binding(pat.a).ty == types::u32_type {
        var b: i64 = 48;
        let r = numberRange(units, m, definitions, val_id, facts, [], b);
        if r.hi < 0xffffffff {
            out[count] = Fact { owner: 0, index: pat.a, const_hi: r.hi, .. };
            count++;
        }
        return;
    }
    if pat.tag == core::PatternTag.product {
        let pchildren = m.patternChildren(pat_id);
        let vn = m.node(origin(m, definitions, val_id));
        if vn.tag == core::Tag.product {
            let vchildren = m.children(origin(m, definitions, val_id));
            if pchildren.len == vchildren.len {
                for pi in 0..pchildren.len {
                    collectPatternLengthFacts(units, m, definitions, pchildren[pi], vchildren[pi], facts, out, count);
                }
            }
            return;
        }
        if vn.tag == core::Tag.storage && vn.c == ops::opCode(ops::Op.replace_at) && pchildren.len >= 1 {
            let first_pat = m.pattern(pchildren[0]);
            let rch = m.children(origin(m, definitions, val_id));
            if first_pat.tag == core::PatternTag.bind && rch.len >= 1 && count < out.len {
                out[count] = Fact { owner: 0, index: 0, exact_len_owner: first_pat.a, exact_len_node: rch[0], exact_len_start: 0, .. };
                count++;
            }
            return;
        }
        if vn.tag == core::Tag.call || vn.tag == core::Tag.apply {
            for child, slot in pchildren {
                if count >= out.len { break; }
                let part = m.pattern(child);
                if part.tag != core::PatternTag.bind { continue; }
                let ty = m.types.node(m.binding(part.a).ty);
                if ty.tag != types::Tag.record && ty.tag != types::Tag.nominal && ty.tag != types::Tag.array && ty.tag != types::Tag.variable { continue; }
                out[count] = Fact { owner: 0, index: 0, result_binding: part.a,
                    result_call: origin(m, definitions, val_id), result_slot: slot as u32, .. };
                count++;
            }
        }
        if pchildren.len == 4 && isU32x4Type(m.types, pat.ty) {
            var vb: i64 = 128;
            let hi = simdU32x4LaneHi(units, m, definitions, val_id, facts, vb);
            if hi < 0xffffffff {
                for pc in pchildren {
                    if count >= out.len { break; }
                    let cp = m.pattern(pc);
                    if cp.tag == core::PatternTag.bind {
                        out[count] = Fact { owner: 0, index: cp.a, const_hi: hi, .. };
                        count++;
                    }
                }
            }
        }
        return;
    }
    if pat.tag == core::PatternTag.constructor {
        if pat.b == 0 { return; }
        let inner = m.pattern(pat.b);
        if inner.tag == core::PatternTag.record_payload ||
            (inner.tag == core::PatternTag.product && m.types.node(inner.ty).tag == types::Tag.record) {
            let ctor = m.constructor(pat.a);
            let nom = m.nominal(ctor.nominal);
            let def_u, def_nom = findNominalDefByIdentity(units, nom.identity);
            let start = count;
            if def_u != 0 {
                emitPatternInvariantFacts(units, m, def_u, def_nom, ctor.tag, pat.b, out, count);
            }
            // Local guards establish field lengths even in modules that
            // declare no invariants.
            let root = local(m, val_id);
            if root != 0 && lastOwnerInvalidation(m, definitions, root, facts) < 0 {
                let checked = count;
                reconnectFields(units, m, definitions, root, pat.b, facts, out, count);
                // Combine one declared length equality with a checked
                // projection on this very pattern. Never equate contents.
                let end = count;
                for i in start..checked {
                    let f = out[i];
                    if f.inv_unit == 0 || f.inv_lhs_b == 0 || f.inv_rhs1_b == 0 { continue; }
                    let du .= units[f.inv_unit - 1];
                    let inv = du.invariants[f.inv_index];
                    if inv.cmp_op != 1 || inv.rhs_op != 0 || !inv.lhs_is_len || !inv.rhs1_is_len { continue; }
                    for j in checked..end {
                        if count >= out.len { break; }
                        let size = out[j];
                        var sibling: u32 = 0;
                        if size.exact_len_owner == f.inv_lhs_b { sibling = f.inv_rhs1_b; }
                        else if size.exact_len_owner == f.inv_rhs1_b { sibling = f.inv_lhs_b; }
                        if sibling == 0 { continue; }
                        out[count] = Fact {owner: 0, index: 0, exact_len_owner: sibling, exact_len_node: size.exact_len_node, ..};
                        count++;
                    }
                }
            }
        }
        if inner.tag == core::PatternTag.constructor || inner.tag == core::PatternTag.product {
            collectPatternLengthFacts(units, m, definitions, pat.b, val_id, facts, out, count);
            return;
        }
        if inner.tag != core::PatternTag.bind { return; }
        let src = origin(m, definitions, val_id);
        var cargs: u32[8] = [0; 8];
        var cargc: i64 = 0;
        let pname, pok = preludeDeclName(units, m, src, cargs[..], cargc);
        if pok && cargc == 3 {
            if pname == "Array.try_slice" || pname == "View.try_slice" {
                out[count] = Fact { owner: 0, index: 0, exact_len_owner: inner.a, exact_len_node: cargs[2], exact_len_start: 0, .. };
                count++;
                return;
            }
            if pname == "Array.try_view" || pname == "View.try_view" {
                out[count] = Fact { owner: 0, index: 0, exact_len_owner: inner.a, exact_len_node: cargs[2], exact_len_start: cargs[1], .. };
                count++;
                return;
            }
        }
        if pok && cargc == 2 && pname == "U32.checked_add" {
            out[count] = Fact { owner: 0, index: 0, checked_sum_binding: inner.a, checked_sum_a: cargs[0], checked_sum_b: cargs[1], .. };
            count++;
            return;
        }
        if m.binding(inner.a).ty == types::u32_type {
            var uargs: u32[8] = [0; 8];
            var uargc: i64 = 0;
            let utarget, _ = unwrapCallTarget(units, m, src, uargs[..], uargc);
            let target = referenceTarget(units, m, utarget);
            if target.binding != 0 && target.unit != 0 && (target.unit as i64) <= units.len {
                let def .= units[target.unit - 1];
                let body .= def.body(target.binding);
                if body && body.is_function && !body.runtime && !body.is_kernel && def.bodyParameters(body).len == uargc {
                    var guards: Fact[16] = [Fact {0, 0, ..}; 16];
                    var summary = CtorPayloadSummary {};
                    var cbud: i64 = 128;
                    let want_tag = m.constructor(pat.a).tag;
                    let live = ctorPayloadPaths(units, def, body, body.root, true, want_tag, guards, 0, summary, cbud, 0);
                    if !live && !summary.failed && summary.found_any {
                        if summary.param_idx >= 0 && summary.param_idx < uargc {
                            let arg = uargs[summary.param_idx];
                            var abud: i64 = 48;
                            let ar = numberRange(units, m, definitions, arg, facts, [], abud);
                            let safe_sym = local(m, arg) != 0;
                            if summary.strict {
                                if ar.hi > 0 && ar.hi <= 0xffffffff && count < out.len {
                                    out[count] = Fact { owner: 0, index: inner.a, const_hi: ar.hi - 1, .. };
                                    count++;
                                }
                                if safe_sym && count < out.len {
                                    out[count] = Fact { owner: 0, index: inner.a, upper_only: false, loop_end: arg, .. };
                                    count++;
                                }
                            } else {
                                if ar.hi < 0xffffffff && count < out.len {
                                    out[count] = Fact { owner: 0, index: inner.a, const_hi: ar.hi, .. };
                                    count++;
                                }
                                if safe_sym && count < out.len {
                                    out[count] = Fact { owner: 0, index: inner.a, upper_only: true, loop_end: arg, .. };
                                    count++;
                                }
                            }
                        } else if summary.const_hi < 0xffffffff && count < out.len {
                            out[count] = Fact { owner: 0, index: inner.a, const_hi: summary.const_hi, .. };
                            count++;
                        }
                    }
                }
            }
        }
    }
}

// The strict part of a function signature is a list of parameter bounds.
// Rebuild it on every changed project, including for reused Core bodies.
// Each round checks the new requirements or forwards them to callers.
struct Requirement {
    function: BindingRef,
    parameter: u32,
    fields: FieldPath = FieldPath {..},
    declared_only: bool = false,
    // A nonzero stride requires every element of the indices parameter
    // to select a complete row of the destination parameter. Otherwise
    // count is the minimum length of the destination or its field.
    stride: u32 = 0,
    // A scalar position parameter must leave room for count consecutive
    // elements. A list instead requires every element to name a valid row.
    scalar_position: bool = false,
    indices: u32 = 0,
    count: u32 = 0,
    source_unit: u32,
    source: u32,
    previous: i64 = -1,
    uses: i64 = 0,
    seen: i64 = 0,
    failed: bool = false,
}

struct SpeculativeSite {
    unit: u32,
    node: u32,
    req_start: i64,
    req_end: i64,
}

struct ReqEdge {
    parent: i64,
    child: i64,
}

struct ProofPass {
    opportunistic: bool = false,
    caller_facts: bool = true,
    units: const Module[:],
    needs: Requirement[>..<]&,
    heads: dictionary<BindingRef, i64>&,
    visited: bool[>..<]&,
    changes: Fact[>..<]&,
    observed: u32[>..<]&,
    speculative_reqs: i64[>..<]&,
    speculative_sites: SpeculativeSite[>..<]&,
    dep_edges: ReqEdge[>..<]&,
    active_requirement: i64 = -1,
    epoch: u32 = 0,
    may_shrink: bool = false,
    // Storage operations change lengths in place in this module.
    may_resize: bool = false,
    caller: u32 = 0,
    start: i64 = 0,
    end: i64 = 0,
}

fn firstNeed(pass: const ProofPass&, target: BindingRef) -> i64 {
    let head = pass.heads.get(target);
    if head { return head; }
    return -1;
}

fn acceptsRequirements(body: const core::Body&) -> bool {
    return body.is_function && !body.exported && !body.runtime && !body.is_kernel && body.test_kind == 0;
}

fn recordRequirement(pass: ProofPass&, m: const Module&, ordinal: i64, item: Requirement) -> bool {
    var next = item;
    next.function = BindingRef {m.unit, pass.caller};
    next.parameter = ordinal as u32;
    next.uses = 0;
    next.seen = 0;
    next.previous = firstNeed(pass, next.function);
    var at = next.previous;
    while at >= 0 {
        let prev_idx = at;
        let old = pass.needs[prev_idx];
        at = old.previous;
        // A type guarantee implies a value guarantee, but a value
        // guarantee alone cannot cover a later replacement.
        // In opportunistic mode match exact count and declared_only so a
        // stricter requirement failing does not discard a weaker valid proof.
        let count_ok = if pass.opportunistic { old.count == next.count && old.declared_only == next.declared_only }
            else { old.count >= next.count && (old.declared_only || !next.declared_only) };
        if old.parameter == next.parameter && count_ok &&
            old.indices == next.indices && old.stride == next.stride && old.scalar_position == next.scalar_position &&
            old.fields.start == next.fields.start {
            var same = true;
            for i in next.fields.start..next.fields.items.len {
                if fieldName(pass.units, old.fields.items[i]) != fieldName(pass.units, next.fields.items[i]) { same = false; break; }
            }
            if same {
                if pass.opportunistic {
                    if pass.active_requirement >= 0 {
                        if old.failed { return false; }
                        pass.dep_edges.push(ReqEdge { pass.active_requirement, prev_idx });
                    } else if pass.end == 0 {
                        pass.speculative_reqs.push(prev_idx);
                    }
                }
                return true;
            }
        }
    }
    if !pass.caller_facts || (pass.opportunistic && pass.needs.len >= 64) { return false; }
    let req_idx = pass.needs.len;
    pass.heads.insert(next.function, req_idx);
    pass.needs.push(next);
    if pass.opportunistic {
        if pass.active_requirement >= 0 {
            pass.dep_edges.push(ReqEdge { pass.active_requirement, req_idx });
        } else if pass.end == 0 {
            pass.speculative_reqs.push(req_idx);
        }
    }
    return true;
}

fn commitAccessProof(pass: ProofPass&, unit: u32, node: u32, spec_start: i64, spec_end: i64) {
    if !pass.opportunistic || spec_end <= spec_start {
        squid_direct_proven::markProven(unit, node);
    } else {
        pass.speculative_sites.push(SpeculativeSite { unit: unit, node: node, req_start: spec_start, req_end: spec_end });
    }
}

fn withoutUsage(m: const Module&, ty: u32) -> u32 {
    let n = m.types.node(ty);
    return if n.tag == types::Tag.usage { n.a } else { ty };
}

// Return a record type with the same field, or a proof established
// by the replacement type itself. Both are type equations, so this also
// covers loop carries where the same type can hold a fresh value each trip.
recursive fn traceFieldType(units: const Module[:], m: const Module&, span: types::List, root: u32, fields: const FieldRef[:], count: u32, depth: u32, budget: i64&) -> u32, bool {
    if depth >= 16 || budget <= 0 { return 0, false; }
    budget--;
    let goals = m.obligations[span.start..span.start + span.len];
    var previous: u32 = 0;
    for goal in goals {
        if goal.kind != types::ObligationKind.update || goal.result != root { continue; }
        let changed = m.fieldSpelling(goal.name);
        if !changed.present { continue; }
        if changed.value == fieldName(units, fields[0]) {
            let bound = declaredMemberRange(units, m, goal.other, fields[1..]);
            if bound.lo >= count { return 0, true; }
        } else if previous == 0 && goal.ty != root {
            previous = withoutUsage(m, goal.ty);
        }
    }
    if previous != 0 { return previous, false; }
    // A callee_use maps the helper's public variables to this call.
    // Concrete bounds need no substitution. Map a predecessor back
    // through the same instantiation before continuing in the caller.
    for goal in goals {
        if goal.kind != types::ObligationKind.callee_use { continue; }
        let product = m.types.node(goal.ty);
        if product.tag != types::Tag.product { continue; }
        let args = m.types.list(types::List {product.a, product.b});
        let decl = goal.identity.decl;
        if decl == 0 || decl >= m.bindings.len { continue; }
        let binding = m.binding(decl);
        let vars = m.types.list(binding.public_variables);
        for arg, i in args {
            if arg != root || i >= vars.len { continue; }
            var current = vars[i];
            while current != 0 && budget > 0 {
                let prior, proven = traceFieldType(units, m, binding.scheme.obligations, current, fields, count, depth + 1, budget);
                if proven { return 0, true; }
                current = prior;
                let param = findParamIndex(vars, current);
                if param >= 0 && param < args.len {
                    if args[param] != root { return args[param], false; }
                    break;
                }
            }
        }
    }
    return 0, false;
}

// A callback may replace any field. Only a guarantee on every value of
// the instantiated record type survives, never a guard on the old value.
fn requireDeclaredMinimum(pass: ProofPass&, m: const Module&, ty: u32, need: Requirement) -> bool {
    if need.fields.start == need.fields.items.len { return false; }
    let body .= m.body(pass.caller);
    if !body || !acceptsRequirements(body) { return false; }
    let fields = need.fields.items[need.fields.start..];
    var root = withoutUsage(m, ty);
    var budget: i64 = 128;
    while budget > 0 {
        if m.types.node(root).tag != types::Tag.variable { break; }
        for p, pi in m.bodyParameters(body) {
            if p.binding == 0 || withoutUsage(m, p.ty) != root { continue; }
            var next = need;
            next.declared_only = true;
            return recordRequirement(pass, m, pi, next);
        }
        let prior, proven = traceFieldType(pass.units, m, body.scheme.obligations, root, fields, need.count, 0, budget);
        if proven { return true; }
        root = prior;
    }
    return false;
}

// Use the parameter type instantiated at this call, before considering
// any value-specific information about the expression supplied for it.
fn instantiatedParameter(m: const Module&, signature: u32, ordinal: u32) -> u32 {
    var ty = signature;
    for i in 0..(ordinal + 1) {
        let arrow = m.types.node(withoutUsage(m, ty));
        if arrow.tag != types::Tag.function { return 0; }
        if i == ordinal { return arrow.a; }
        ty = arrow.b;
    }
    return 0;
}

fn requireMinimum(pass: ProofPass&, m: const Module&, definitions: const u32[:], target: OwnerPath, facts: const Fact[:], need: Requirement) -> bool {
    var next = need;
    var path = target;
    // A local alias can name the collection or an enclosing record.
    // Compose only complete paths, never a truncated prefix.
    for hop in 0..8 {
        if path.binding == 0 || path.idx_binding != 0 || path.has_idx_const ||
            path.binding >= definitions.len || definitions[path.binding] == 0 { break; }
        if lastOwnerInvalidation(m, definitions, path.binding, facts) >= 0 { return false; }
        let original = extractOwnerPath(m, definitions, definitions[path.binding]);
        if original.binding == 0 { break; }
        if !prependFields(m, path, next.fields) { return false; }
        path = original;
    }
    if path.binding == 0 || path.idx_binding != 0 || path.has_idx_const { return false; }
    if lastOwnerInvalidation(m, definitions, path.binding, facts) >= 0 { return false; }
    let body .= m.body(pass.caller);
    if !body || !acceptsRequirements(body) { return false; }
    if !prependFields(m, path, next.fields) { return false; }
    for p, pi in m.bodyParameters(body) {
        if p.binding == 0 { continue; }
        if path.field1 != 0 {
            var proof = LengthProof { remaining: 48, path: path, .. };
            if !keepsLengthWithin(m, definitions, path.binding, p.binding, proof) { continue; }
        } else if next.fields.start != next.fields.items.len {
            if path.binding != p.binding { continue; }
        } else if !keepsLength(m, definitions, path.binding, p.binding) { continue; }
        if lastOwnerInvalidation(m, definitions, p.binding, facts) >= 0 { return false; }
        return recordRequirement(pass, m, pi, next);
    }
    return requireDeclaredMinimum(pass, m, m.binding(path.binding).ty, next);
}

fn inferMinimum(pass: ProofPass&, m: const Module&, definitions: const u32[:], path: OwnerPath, index: u32, facts: const Fact[:], site: u32) -> bool {
    let k, known = sameConstU32(m, definitions, index);
    if !known || k == 0xffffffff { return false; }
    return requireMinimum(pass, m, definitions, path, facts, Requirement {
        function: BindingRef {binding: 0, ..}, parameter: 0,
        count: k + 1, source_unit: m.unit, source: site, ..});
}

// A forwarded relationship needs both actual bindings. Never transfer an
// index list by equal length, or infer a requirement for a host entry.
fn requireIndices(pass: ProofPass&, m: const Module&, owner: u32, indices: u32, need: Requirement) -> bool {
    if owner == 0 || indices == 0 { return false; }
    let body .= m.body(pass.caller);
    if !body || !acceptsRequirements(body) { return false; }
    let params = m.bodyParameters(body);
    let table = findParamOrdinal(params, owner);
    let ids = findParamOrdinal(params, indices);
    if table < 0 || ids < 0 { return false; }
    var next = need;
    next.indices = ids as u32;
    return recordRequirement(pass, m, table, next);
}

fn inferAccess(pass: ProofPass&, m: const Module&, definitions: const u32[:], owner: u32,
               index: u32, facts: const Fact[:], site: u32) -> bool {
    if inferMinimum(pass, m, definitions, extractOwnerPath(m, definitions, owner), index, facts, site) { return true; }
    let table = local(m, owner);
    if table == 0 || lastOwnerInvalidation(m, definitions, table, facts) >= 0 { return false; }
    let product, column, offset = matchAddConst(pass.units, m, definitions, index);
    let base = if offset { product } else { index };
    let position = local(m, base);
    if position != 0 && m.typeOf(base) == types::u32_type && column < 64 &&
        requireIndices(pass, m, table, position, Requirement {
            function: BindingRef {binding: 0, ..}, parameter: 0, scalar_position: true,
            count: column + 1, source_unit: m.unit, source: site, ..}) { return true; }
    let row, stride, known = matchSmallMultiple(pass.units, m, definitions, base);
    if !known || column >= stride { return false; }
    let ids = elementSource(m, definitions, row, facts);
    return requireIndices(pass, m, table, ids, Requirement {
        function: BindingRef {binding: 0, ..}, parameter: 0,
        stride: stride, source_unit: m.unit, source: site, ..});
}

fn declaredMemberType(m: const Module&, ty: u32, member: const u8[:]) -> u32 {
    var record = m.types.node(ty);
    if record.tag == types::Tag.usage { record = m.types.node(record.a); }
    if record.tag == types::Tag.nominal {
        for nom, ni in m.nominals {
            if nom.identity.unit != record.a || nom.identity.decl != record.b { continue; }
            let constructors = m.nominalConstructors(ni as u32);
            if constructors.len == 1 {
                record = m.types.node(m.constructor(constructors[0]).payload);
                break;
            }
            var uniform: u32 = 0;
            for cid in constructors {
                let p = m.types.node(m.constructor(cid).payload);
                if p.tag != types::Tag.record { continue; }
                for fi in 0..p.b {
                    let field = m.types.recordField(p, fi);
                    let spelling = m.fieldSpelling(field.name);
                    if !spelling.present || spelling.value != member { continue; }
                    if uniform == 0 { uniform = field.ty; }
                    else if uniform != field.ty { return 0; }
                }
            }
            return uniform;
        }
    }
    if record.tag != types::Tag.record { return 0; }
    for i in 0..record.b {
        let field = m.types.recordField(record, i);
        let spelling = m.fieldSpelling(field.name);
        if !spelling.present || spelling.value != member { continue; }
        return field.ty;
    }
    return 0;
}

// --- Checked `@[invariant(...)]` lookup, assumption, and static verification ---

fn invariantCmpOp(code: u8) -> core::Op {
    if code == 1 { return core::Op.equal; }
    if code == 2 { return core::Op.not_equal; }
    if code == 3 { return core::Op.less; }
    if code == 4 { return core::Op.less_equal; }
    if code == 5 { return core::Op.greater; }
    if code == 6 { return core::Op.greater_equal; }
    return core::Op.none;
}

fn findNominalDefByIdentity(units: const Module[:], id: types::NominalIdentity) -> u32, u32 {
    if id.unit == 0 || id.unit == 0xffffffff || (id.unit as i64) > units.len { return 0, 0; }
    let du .= units[id.unit - 1];
    if du.invariants.len == 0 { return 0, 0; }
    for nom, ni in du.nominals {
        if ni == 0 { continue; }
        if (nom.identity.unit == id.unit || nom.identity.unit == 0) && nom.identity.decl == id.decl {
            return id.unit, ni as u32;
        }
    }
    return 0, 0;
}

fn findNominalDefByType(units: const Module[:], m: const Module&, raw_ty: u32) -> u32, u32 {
    if raw_ty == 0 { return 0, 0; }
    let tn = m.types.node(withoutUsage(m, raw_ty));
    if tn.tag != types::Tag.nominal { return 0, 0; }
    return findNominalDefByIdentity(units, types::NominalIdentity { tn.a, tn.b, .. });
}

fn defSlotFromSpelling(du: const Module&, def_nom_idx: u32, ctor_tag: u32, spelling: const u8[:]) -> u32 {
    let ctors = du.nominalConstructors(def_nom_idx);
    if (ctor_tag as i64) >= ctors.len { return 0xffffffff; }
    let rec = du.types.node(du.constructor(ctors[ctor_tag]).payload);
    if rec.tag != types::Tag.record { return 0xffffffff; }
    for slot in 0..rec.b {
        let sp = du.fieldSpelling(du.types.recordField(rec, slot).name);
        if sp.present && sp.value == spelling { return slot; }
    }
    return 0xffffffff;
}

// Instantiate a checked field length on the new pattern binding.
fn reconnectFields(units: const Module[:], m: const Module&, definitions: const u32[:],
    root: u32, payload: u32, facts: const Fact[:], out: Fact[:], count: i64&) {
    let pattern = m.pattern(payload);
    let record = m.types.node(pattern.ty);
    if record.tag != types::Tag.record { return; }
    let list = if pattern.tag == core::PatternTag.record_payload { pattern.b } else { payload };
    if list == 0 { return; }
    for i in 0..record.b {
        if count >= out.len { return; }
        var part = list;
        if m.pattern(list).tag == core::PatternTag.product {
            let fields = m.patternChildren(list);
            if i >= fields.len { return; }
            part = fields[i];
        } else if record.b != 1 { return; }
        let child = m.pattern(part);
        if child.tag != core::PatternTag.bind || !isCollectionType(m, m.binding(child.a).ty) { continue; }
        let path = OwnerPath {binding: root, field1: m.types.recordField(record, i as u32).name, ..};
        if lastPathInvalidation(m, definitions, path, facts) >= 0 { continue; }
        for &fact in facts {
            if fact.comparison != core::Op.equal { continue; }
            var value: u32 = 0;
            if matchesOwnerLength(units, m, definitions, path, fact.left) { value = fact.right; }
            else if matchesOwnerLength(units, m, definitions, path, fact.right) { value = fact.left; }
            if value == 0 { continue; }
            out[count] = Fact {owner: 0, index: 0, exact_len_owner: child.a, exact_len_node: value, ..};
            count++;
            break;
        }
    }
}

fn emitPatternInvariantFacts(units: const Module[:], m: const Module&, def_u: u32, def_nom: u32, ctor_tag: u32, rec_pat_id: u32, out: Fact[:], count: i64&) {
    let du .= units[def_u - 1];
    let rp = m.pattern(rec_pat_id);
    let m_rec = m.types.node(rp.ty);
    if m_rec.tag != types::Tag.record { return; }
    var slot_b: u32[64] = [0; 64];
    if rp.tag == core::PatternTag.record_payload && m_rec.b == 1 {
        let sp = m.fieldSpelling(m.types.recordField(m_rec, 0).name);
        let child = m.pattern(rp.b);
        if sp.present && child.tag == core::PatternTag.bind {
            let ds = defSlotFromSpelling(du, def_nom, ctor_tag, sp.value);
            if ds < 64 { slot_b[ds] = child.a; }
        }
    } else {
        let list_pat = if rp.tag == core::PatternTag.record_payload { rp.b } else { rec_pat_id };
        if list_pat == 0 || m.pattern(list_pat).tag != core::PatternTag.product { return; }
        let pchildren = m.patternChildren(list_pat);
        for mi in 0..min<i64>(m_rec.b as i64, pchildren.len) {
            let child = m.pattern(pchildren[mi]);
            if child.tag != core::PatternTag.bind { continue; }
            let sp = m.fieldSpelling(m.types.recordField(m_rec, mi as u32).name);
            if !sp.present { continue; }
            let ds = defSlotFromSpelling(du, def_nom, ctor_tag, sp.value);
            if ds < 64 { slot_b[ds] = child.a; }
        }
    }
    for inv, inv_i in du.invariants {
        if core::isFloatInvariant(inv) { continue; }
        if inv.nominal_index != def_nom || inv.ctor_tag != ctor_tag { continue; }
        let bl: u32 = if inv.lhs_slot < 64 { slot_b[inv.lhs_slot] } else { 0 };
        let br1: u32 = if inv.rhs1_slot < 64 { slot_b[inv.rhs1_slot] } else { 0 };
        let br2: u32 = if inv.rhs2_slot < 64 { slot_b[inv.rhs2_slot] } else { 0 };
        // Always record the general invariant fact when at least lhs or rhs1 is bound.
        if (bl != 0 || br1 != 0) && count < out.len {
            out[count] = Fact { owner: 0, index: 0, inv_unit: def_u, inv_index: inv_i as u32, inv_lhs_b: bl, inv_rhs1_b: br1, inv_rhs2_b: br2, .. };
            count++;
        }
        // Also project into direct fast-path Facts so all existing analyses see them immediately!
        // 1. `arr.length >= K` / `== K` / `> K`
        if inv.rhs_op == 0 && inv.lhs_is_len && bl != 0 && inv.rhs1_slot == 0xffffffff && count < out.len {
            if inv.cmp_op == 1 || inv.cmp_op == 5 || inv.cmp_op == 6 {
                let min_v = if inv.cmp_op == 5 { inv.rhs1_const + 1 } else { inv.rhs1_const };
                if min_v > 0 {
                    out[count] = Fact { owner: 0, index: 0, minimum_owner: bl, minimum: min_v, .. };
                    count++;
                }
            }
        }
        // 2. `idx < arr.length` / `idx <= arr.length` (both directions)
        if inv.rhs_op == 0 && bl != 0 && br1 != 0 && count < out.len {
            if !inv.lhs_is_len && inv.rhs1_is_len {
                if inv.cmp_op == 3 {
                    out[count] = Fact { owner: br1, index: bl, upper_only: false, .. };
                    count++;
                } else if inv.cmp_op == 4 || inv.cmp_op == 1 {
                    out[count] = Fact { owner: br1, index: bl, upper_only: true, .. };
                    count++;
                }
            } else if inv.lhs_is_len && !inv.rhs1_is_len {
                if inv.cmp_op == 5 {
                    out[count] = Fact { owner: bl, index: br1, upper_only: false, .. };
                    count++;
                } else if inv.cmp_op == 6 || inv.cmp_op == 1 {
                    out[count] = Fact { owner: bl, index: br1, upper_only: true, .. };
                    count++;
                }
            }
        }
        // 3. `arr.length == mask + 1` or `arr.length >= mask + 1` (or `arr.length >= start + count`)
        if inv.rhs_op == 1 && inv.lhs_is_len && bl != 0 && (inv.cmp_op == 1 || inv.cmp_op == 5 || inv.cmp_op == 6) {
            if !inv.rhs1_is_len && br1 != 0 && inv.rhs2_slot == 0xffffffff && inv.rhs2_const >= 1 {
                if count < out.len {
                    out[count] = Fact { owner: bl, index: br1, upper_only: false, .. };
                    count++;
                }
                if count < out.len {
                    out[count] = Fact { owner: 0, index: 0, minimum_owner: bl, minimum: inv.rhs2_const, .. };
                    count++;
                }
            } else if !inv.rhs2_is_len && br2 != 0 && inv.rhs1_slot == 0xffffffff && inv.rhs1_const >= 1 {
                if count < out.len {
                    out[count] = Fact { owner: bl, index: br2, upper_only: false, .. };
                    count++;
                }
                if count < out.len {
                    out[count] = Fact { owner: 0, index: 0, minimum_owner: bl, minimum: inv.rhs1_const, .. };
                    count++;
                }
            } else if !inv.rhs1_is_len && !inv.rhs2_is_len && br1 != 0 && br2 != 0 {
                // Span invariant: `arena.length >= start + count` -> both `start <= arena.length` and `count <= arena.length`
                if count < out.len {
                    out[count] = Fact { owner: bl, index: br1, upper_only: true, .. };
                    count++;
                }
                if count < out.len {
                    out[count] = Fact { owner: bl, index: br2, upper_only: true, .. };
                    count++;
                }
            }
        }
        // 4. Scalar constant upper bound: `x <= K`, `x == K`, `x < K`
        if inv.rhs_op == 0 && !inv.lhs_is_len && bl != 0 && inv.rhs1_slot == 0xffffffff && count < out.len {
            if inv.cmp_op == 1 || inv.cmp_op == 4 {
                out[count] = Fact { owner: 0, index: bl, const_hi: inv.rhs1_const as u64, .. };
                count++;
            } else if inv.cmp_op == 3 && inv.rhs1_const > 0 {
                out[count] = Fact { owner: 0, index: bl, const_hi: (inv.rhs1_const - 1) as u64, .. };
                count++;
            }
        }
    }
}

// Helper: whether `expr` reads an element of the collection in `(binding_opt, base_node_opt, slot)`.
fn readsElementFromInvSlot(units: const Module[:], m: const Module&, definitions: const u32[:], expr: u32, binding_opt: u32, base_node_opt: u32, du: const Module&, def_nom: u32, ctor_tag: u32, slot: u32, facts: const Fact[:]) -> bool {
    if expr == 0 || slot == 0xffffffff { return false; }
    let src = origin(m, definitions, expr);
    let arr_node, _ = readOperands(m, src);
    if arr_node != 0 {
        if matchesInvSlotNode(units, m, definitions, arr_node, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, false) {
            return true;
        }
    }
    let esrc = elementSource(m, definitions, expr, facts);
    if esrc != 0 {
        if binding_opt != 0 && esrc == binding_opt { return true; }
        if base_node_opt != 0 && (esrc as i64) < definitions.len && definitions[esrc] != 0 {
            if matchesInvSlotNode(units, m, definitions, definitions[esrc], 0, base_node_opt, du, def_nom, ctor_tag, slot, false) {
                return true;
            }
        }
    }
    return false;
}

fn invariantFieldInterval(units: const Module[:], m: const Module&, base_node: u32, projection: core::Projection, is_len: bool, current: Interval) -> Interval {
    let def_u, def_nom = findNominalDefByType(units, m, m.typeOf(base_node));
    if def_u == 0 { return current; }
    let du .= units[def_u - 1];
    let sp = m.fieldSpelling(projection.field);
    if !sp.present { return current; }
    let variants = m.projectionVariants(0); // unused; resolve ctor tag below
    let ctors = du.nominalConstructors(def_nom);
    var ctor_tag: u32 = 0;
    if ctors.len != 1 {
        if projection.variants.len != 1 { return current; }
        ctor_tag = m.projection_variants[projection.variants.start].tag;
    }
    let slot = defSlotFromSpelling(du, def_nom, ctor_tag, sp.value);
    if slot == 0xffffffff { return current; }
    var res = current;
    for inv in du.invariants {
        if inv.nominal_index != def_nom || inv.ctor_tag != ctor_tag { continue; }
        if core::isFloatInvariant(inv) { continue; }
        if inv.lhs_slot == slot && inv.lhs_is_len == is_len {
            if inv.rhs_op == 0 && inv.rhs1_slot == 0xffffffff {
                res = constrainInterval(res, Interval { inv.rhs1_const as u64, inv.rhs1_const as u64 }, invariantCmpOp(inv.cmp_op));
            } else if inv.rhs_op == 1 && (inv.cmp_op == 1 || inv.cmp_op == 5 || inv.cmp_op == 6) {
                var min_add: u64 = 0;
                if inv.rhs1_slot == 0xffffffff { min_add += inv.rhs1_const as u64; }
                if inv.rhs2_slot == 0xffffffff { min_add += inv.rhs2_const as u64; }
                if inv.cmp_op == 5 { min_add += 1; }
                if min_add > res.lo && min_add <= res.hi { res.lo = min_add; }
            }
        }
        if inv.rhs_op == 0 && inv.rhs1_slot == slot && inv.rhs1_is_len == is_len && inv.lhs_slot == 0xffffffff {
            res = constrainInterval(res, Interval { inv.lhs_const as u64, inv.lhs_const as u64 }, reversedComparison(invariantCmpOp(inv.cmp_op)));
        }
    }
    return res;
}

// Helper: check if `expr` is strictly less than a term represented by `(binding_opt, base_node_opt, def_u, def_nom, ctor_tag, slot)`.
fn matchesInvSlotNode(units: const Module[:], m: const Module&, definitions: const u32[:], expr: u32, binding_opt: u32, base_node_opt: u32, du: const Module&, def_nom: u32, ctor_tag: u32, slot: u32, is_len: bool = false) -> bool {
    if expr == 0 || slot == 0xffffffff { return false; }
    var target_expr = expr;
    if is_len {
        target_expr = lengthTargetNode(units, m, origin(m, definitions, expr));
        if target_expr == 0 { return false; }
    }
    if binding_opt != 0 {
        let lb = local(m, target_expr);
        if lb != 0 && (lb == binding_opt || aliasesBinding(m, definitions, target_expr, binding_opt) ||
            (is_len && keepsLength(m, definitions, lb, binding_opt))) { return true; }
    }
    if base_node_opt != 0 {
        let e = origin(m, definitions, target_expr);
        let en = m.node(e);
        if en.tag == core::Tag.project {
            let sp = m.fieldSpelling(m.projection(en.b).field);
            if sp.present && defSlotFromSpelling(du, def_nom, ctor_tag, sp.value) == slot {
                if sameTerm(units, m, definitions, en.a, base_node_opt) { return true; }
                let bb = local(m, base_node_opt);
                let eb = local(m, en.a);
                if bb != 0 && eb != 0 {
                    var lp = LengthProof { remaining: 256, path: extractOwnerPath(m, definitions, e), .. };
                    if keepsLengthWithin(m, definitions, bb, eb, lp) { return true; }
                }
            }
        }
    }
    return false;
}

fn ltInvSlot(units: const Module[:], m: const Module&, definitions: const u32[:], expr: u32, binding_opt: u32, base_node_opt: u32, du: const Module&, def_nom: u32, ctor_tag: u32, slot: u32, facts: const Fact[:], is_len: bool = false) -> bool {
    if expr == 0 || slot == 0xffffffff { return false; }
    let eb = local(m, expr);
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let f = facts[fi];
        if f.loop_end != 0 && !f.upper_only && eb != 0 && f.index == eb &&
            matchesInvSlotNode(units, m, definitions, f.loop_end, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, is_len) {
            return true;
        }
        if f.comparison == core::Op.less &&
            (sameTerm(units, m, definitions, f.left, expr) || hasLeFact(units, m, definitions, expr, f.left, facts)) &&
            matchesInvSlotNode(units, m, definitions, f.right, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, is_len) {
            return true;
        }
        if f.comparison == core::Op.greater &&
            (sameTerm(units, m, definitions, f.right, expr) || hasLeFact(units, m, definitions, expr, f.right, facts)) &&
            matchesInvSlotNode(units, m, definitions, f.left, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, is_len) {
            return true;
        }
        if f.comparison == core::Op.less_equal && isStrictlyLessThanNode(units, m, definitions, expr, f.left, facts) &&
            matchesInvSlotNode(units, m, definitions, f.right, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, is_len) {
            return true;
        }
        if f.comparison == core::Op.greater_equal && isStrictlyLessThanNode(units, m, definitions, expr, f.right, facts) &&
            matchesInvSlotNode(units, m, definitions, f.left, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, is_len) {
            return true;
        }
        if !is_len && f.inv_unit != 0 && (f.inv_unit as i64) <= units.len {
            let fdu .= units[f.inv_unit - 1];
            if (f.inv_index as i64) < fdu.invariants.len {
                let finv = fdu.invariants[f.inv_index];
                if finv.rhs_op == 0 && !finv.lhs_is_len && !finv.rhs1_is_len && f.inv_lhs_b != 0 && f.inv_rhs1_b != 0 {
                    if finv.cmp_op == 3 && eb != 0 && eb == f.inv_lhs_b && binding_opt != 0 && f.inv_rhs1_b == binding_opt { return true; }
                    if finv.cmp_op == 5 && eb != 0 && eb == f.inv_rhs1_b && binding_opt != 0 && f.inv_lhs_b == binding_opt { return true; }
                    if finv.cmp_op == 8 && binding_opt != 0 && f.inv_rhs1_b == binding_opt &&
                        readsElementFromInvSlot(units, m, definitions, expr, f.inv_lhs_b, 0, fdu, finv.nominal_index, finv.ctor_tag, finv.lhs_slot, facts) {
                        return true;
                    }
                }
            }
        }
    }
    if !is_len && base_node_opt != 0 {
        for finv in du.invariants {
            if finv.nominal_index != def_nom || finv.ctor_tag != ctor_tag { continue; }
            if finv.cmp_op == 8 && finv.rhs_op == 0 && !finv.rhs1_is_len && finv.rhs1_slot == slot && finv.lhs_slot != 0xffffffff {
                if readsElementFromInvSlot(units, m, definitions, expr, 0, base_node_opt, du, def_nom, ctor_tag, finv.lhs_slot, facts) {
                    return true;
                }
            }
        }
    }
    return false;
}

recursive fn ltInvSlotScaled(units: const Module[:], m: const Module&, definitions: const u32[:], expr: u32, factor: u32, binding_opt: u32, base_node_opt: u32, du: const Module&, def_nom: u32, ctor_tag: u32, slot: u32, facts: const Fact[:], is_len: bool, depth: i64 = 0) -> bool {
    if depth > 4 { return false; }
    if ltInvSlot(units, m, definitions, expr, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, facts, is_len) {
        return true;
    }
    let expr_n = m.node(origin(m, definitions, expr));
    if expr_n.ty == types::u32_type && (expr_n.tag == core::Tag.scalar || expr_n.tag == core::Tag.associated) {
        let eop = scalarOperator(units, m, expr_n);
        let ek, ek_ok = sameConstU32(m, definitions, expr_n.b);
        var div_d: u32 = 0;
        if eop == core::Op.div && ek_ok && ek >= 2 { div_d = ek; }
        else if eop == core::Op.shift_right && ek_ok && ek >= 1 && ek <= 15 { div_d = (1 as u32) << ek; }
        if div_d >= 2 {
            let eff_factor = if factor <= 1 { 1 as u64 } else { factor as u64 };
            let next_factor = eff_factor * (div_d as u64);
            if next_factor <= 0xffffffff &&
                ltInvSlotScaled(units, m, definitions, expr_n.a, next_factor as u32, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, facts, is_len, depth + 1) {
                return true;
            }
        }
    }
    if factor <= 1 { return false; }
    // Nested radix decomposition: `expr = u * m + r` (or `(u << s) | r`) with `0 <= r < m`, `factor % m == 0`
    // and `u < (factor / m) * slot` proves `expr < factor * slot` (e.g. tree children `node * 2`, `node * 2 + 1`).
    let clean = stripAddZero(units, m, definitions, expr);
    let add_base, add_r, is_add = matchAddConst(units, m, definitions, clean);
    let mul_part = if is_add { add_base } else { clean };
    let rem_r: u32 = if is_add { add_r } else { 0 };
    let u_expr, mult_m, ok_um = matchSmallMultiple(units, m, definitions, mul_part);
    if ok_um && mult_m > 1 && rem_r < mult_m && (factor % mult_m) == 0 {
        if ltInvSlotScaled(units, m, definitions, u_expr, factor / mult_m, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, facts, is_len, depth + 1) {
            return true;
        }
    }
    let clean_n = m.node(origin(m, definitions, clean));
    if clean_n.ty == types::u32_type && (clean_n.tag == core::Tag.scalar || clean_n.tag == core::Tag.associated) {
        let cop = scalarOperator(units, m, clean_n);
        if cop == core::Op.add && factor >= 2 {
            // Half-shifted tree/buffer index: `slot + i < 2 * slot <= factor * slot` when `i < slot`.
            for hside in 0..2 {
                let ba = if hside == 0 { clean_n.a } else { clean_n.b };
                let bi = if hside == 0 { clean_n.b } else { clean_n.a };
                if matchesInvSlotNode(units, m, definitions, ba, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, is_len) &&
                    ltInvSlot(units, m, definitions, bi, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, facts, is_len) {
                    return true;
                }
            }
        }
        if cop == core::Op.bit_or {
            let cb, kb = sameConstU32(m, definitions, clean_n.b);
            if kb {
                let ou, om, oko = matchSmallMultiple(units, m, definitions, clean_n.a);
                if oko && om > 1 && (om & (om - 1)) == 0 && cb < om && (factor % om) == 0 {
                    if ltInvSlotScaled(units, m, definitions, ou, factor / om, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, facts, is_len, depth + 1) {
                        return true;
                    }
                }
            }
        }
    }
    let eb = local(m, expr);
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let f = facts[fi];
        var lim: u32 = 0;
        if f.loop_end != 0 && !f.upper_only && eb != 0 && f.index == eb {
            lim = f.loop_end;
        } else if f.comparison == core::Op.less && (sameTerm(units, m, definitions, f.left, expr) || hasLeFact(units, m, definitions, expr, f.left, facts)) {
            lim = f.right;
        } else if f.comparison == core::Op.greater && (sameTerm(units, m, definitions, f.right, expr) || hasLeFact(units, m, definitions, expr, f.right, facts)) {
            lim = f.left;
        }
        if lim == 0 { continue; }
        let lbase, lmul, okm = matchSmallMultiple(units, m, definitions, lim);
        if okm && lmul == factor && matchesInvSlotNode(units, m, definitions, lbase, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, is_len) {
            return true;
        }
    }
    // Constant index `c < factor` when `slot >= 1` (either directly or via an
    // equality invariant `other.length == slot` with `other.length >= 1`).
    let ck, k_ok = sameConstU32(m, definitions, expr);
    if k_ok && ck < factor {
        var slot_ge_1 = false;
        for f in facts {
            if f.comparison == core::Op.not_equal {
                let cl, kl = sameConstU32(m, definitions, f.left);
                let cr, kr = sameConstU32(m, definitions, f.right);
                if (kl && cl == 0 && matchesInvSlotNode(units, m, definitions, f.right, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, is_len)) ||
                    (kr && cr == 0 && matchesInvSlotNode(units, m, definitions, f.left, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, is_len)) {
                    slot_ge_1 = true;
                    break;
                }
            } else if (f.comparison == core::Op.greater && matchesInvSlotNode(units, m, definitions, f.left, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, is_len)) ||
                (f.comparison == core::Op.less && matchesInvSlotNode(units, m, definitions, f.right, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, is_len)) {
                slot_ge_1 = true;
                break;
            }
        }
        if !slot_ge_1 && !is_len && base_node_opt != 0 {
            for finv in du.invariants {
                if finv.nominal_index != def_nom || finv.ctor_tag != ctor_tag || finv.rhs_op != 0 { continue; }
                var other_slot: u32 = 0xffffffff;
                var other_is_len = false;
                if finv.cmp_op == 1 && !finv.rhs1_is_len && finv.rhs1_slot == slot && finv.lhs_slot != 0xffffffff {
                    other_slot = finv.lhs_slot; other_is_len = finv.lhs_is_len;
                } else if finv.cmp_op == 1 && !finv.lhs_is_len && finv.lhs_slot == slot && finv.rhs1_slot != 0xffffffff {
                    other_slot = finv.rhs1_slot; other_is_len = finv.rhs1_is_len;
                }
                if other_slot == 0xffffffff { continue; }
                for f in facts {
                    if f.comparison == core::Op.not_equal {
                        let cl, kl = sameConstU32(m, definitions, f.left);
                        let cr, kr = sameConstU32(m, definitions, f.right);
                        if (kl && cl == 0 && matchesInvSlotNode(units, m, definitions, f.right, 0, base_node_opt, du, def_nom, ctor_tag, other_slot, other_is_len)) ||
                            (kr && cr == 0 && matchesInvSlotNode(units, m, definitions, f.left, 0, base_node_opt, du, def_nom, ctor_tag, other_slot, other_is_len)) {
                            slot_ge_1 = true;
                            break;
                        }
                    } else if f.minimum_field != 0 && f.minimum >= 1 && other_is_len &&
                        matchesInvSlotNode(units, m, definitions, f.minimum_field, 0, base_node_opt, du, def_nom, ctor_tag, other_slot, false) {
                        slot_ge_1 = true;
                        break;
                    }
                }
                if slot_ge_1 { break; }
            }
        }
        if slot_ge_1 { return true; }
    }
    return false;
}

fn leInvSlot(units: const Module[:], m: const Module&, definitions: const u32[:], expr: u32, binding_opt: u32, base_node_opt: u32, du: const Module&, def_nom: u32, ctor_tag: u32, slot: u32, facts: const Fact[:]) -> bool {
    if matchesInvSlotNode(units, m, definitions, expr, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot) { return true; }
    if ltInvSlot(units, m, definitions, expr, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot, facts) { return true; }
    let eb = local(m, expr);
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let f = facts[fi];
        if f.loop_end != 0 && eb != 0 && f.index == eb &&
            matchesInvSlotNode(units, m, definitions, f.loop_end, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot) {
            return true;
        }
        if (f.comparison == core::Op.less_equal || f.comparison == core::Op.equal) &&
            hasLeFact(units, m, definitions, expr, f.left, facts) &&
            matchesInvSlotNode(units, m, definitions, f.right, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot) {
            return true;
        }
        if (f.comparison == core::Op.greater_equal || f.comparison == core::Op.equal) &&
            hasLeFact(units, m, definitions, expr, f.right, facts) &&
            matchesInvSlotNode(units, m, definitions, f.left, binding_opt, base_node_opt, du, def_nom, ctor_tag, slot) {
            return true;
        }
    }
    return false;
}

// Check whether a single invariant atom proves `index < owner.length`.
fn checkInvProvesIndex(units: const Module[:], m: const Module&, definitions: const u32[:], inv: core::Invariant, du: const Module&, def_nom: u32, ctor_tag: u32, base_node: u32, b_lhs: u32, b_r1: u32, b_r2: u32, owner_is_lhs: bool, owner_is_r1: bool, index: u32, facts: const Fact[:]) -> bool {
    let idx_src = origin(m, definitions, index);
    let idx_n = m.node(idx_src);
    let idx_op = if idx_n.ty == types::u32_type { scalarOperator(units, m, idx_n) } else { core::Op.none };
    // Case A: `arr.length > s` (or `s < arr.length`) => any `index <= s` is in bounds!
    if inv.rhs_op == 0 && owner_is_lhs && !inv.rhs1_is_len && inv.rhs1_slot != 0xffffffff && inv.cmp_op == 5 {
        if leInvSlot(units, m, definitions, index, b_r1, base_node, du, def_nom, ctor_tag, inv.rhs1_slot, facts) { return true; }
    }
    if inv.rhs_op == 0 && owner_is_r1 && !inv.lhs_is_len && inv.lhs_slot != 0xffffffff && inv.cmp_op == 3 {
        if leInvSlot(units, m, definitions, index, b_lhs, base_node, du, def_nom, ctor_tag, inv.lhs_slot, facts) { return true; }
    }
    // Case B: `arr.length >= s` / `== s` (or `s <= arr.length`) => any `index < s`, `x % s` (`s >= 1`), or `x & (s - 1)` (`s >= 1`) is in bounds!
    if inv.rhs_op == 0 && owner_is_lhs && !inv.rhs1_is_len && inv.rhs1_slot != 0xffffffff && (inv.cmp_op == 1 || inv.cmp_op == 5 || inv.cmp_op == 6) {
        if ltInvSlot(units, m, definitions, index, b_r1, base_node, du, def_nom, ctor_tag, inv.rhs1_slot, facts) { return true; }
        if idx_op == core::Op.rem && matchesInvSlotNode(units, m, definitions, idx_n.b, b_r1, base_node, du, def_nom, ctor_tag, inv.rhs1_slot) {
            var br: i64 = 64;
            if numberRange(units, m, definitions, idx_n.b, facts, [], br).lo >= 1 { return true; }
        }
        if idx_op == core::Op.bit_and {
            for side in [idx_n.a, idx_n.b] {
                let sb, sc, ok_s = matchSubConst(units, m, definitions, side, facts);
                if ok_s && sc >= 1 && matchesInvSlotNode(units, m, definitions, sb, b_r1, base_node, du, def_nom, ctor_tag, inv.rhs1_slot) {
                    var br: i64 = 64;
                    if numberRange(units, m, definitions, sb, facts, [], br).lo >= (sc as u64) { return true; }
                }
            }
        }
    }
    if inv.rhs_op == 0 && owner_is_r1 && !inv.lhs_is_len && inv.lhs_slot != 0xffffffff && (inv.cmp_op == 1 || inv.cmp_op == 3 || inv.cmp_op == 4) {
        if ltInvSlot(units, m, definitions, index, b_lhs, base_node, du, def_nom, ctor_tag, inv.lhs_slot, facts) { return true; }
        if idx_op == core::Op.rem && matchesInvSlotNode(units, m, definitions, idx_n.b, b_lhs, base_node, du, def_nom, ctor_tag, inv.lhs_slot) {
            var br: i64 = 64;
            if numberRange(units, m, definitions, idx_n.b, facts, [], br).lo >= 1 { return true; }
        }
        if idx_op == core::Op.bit_and {
            for side in [idx_n.a, idx_n.b] {
                let sb, sc, ok_s = matchSubConst(units, m, definitions, side, facts);
                if ok_s && sc >= 1 && matchesInvSlotNode(units, m, definitions, sb, b_lhs, base_node, du, def_nom, ctor_tag, inv.lhs_slot) {
                    var br: i64 = 64;
                    if numberRange(units, m, definitions, sb, facts, [], br).lo >= (sc as u64) { return true; }
                }
            }
        }
    }
    // Case C: `a.length == b.length` / `a.length >= b.length` on direct projections (`base.a[i]` when `i < base.b.length`)
    if inv.rhs_op == 0 && base_node != 0 && inv.lhs_is_len && inv.rhs1_is_len {
        var other_slot: u32 = 0xffffffff;
        if owner_is_lhs && (inv.cmp_op == 1 || inv.cmp_op == 5 || inv.cmp_op == 6) { other_slot = inv.rhs1_slot; }
        else if owner_is_r1 && (inv.cmp_op == 1 || inv.cmp_op == 3 || inv.cmp_op == 4) { other_slot = inv.lhs_slot; }
        if other_slot != 0xffffffff {
            let ctors = du.nominalConstructors(def_nom);
            if (ctor_tag as i64) < ctors.len {
                let drec = du.types.node(du.constructor(ctors[ctor_tag]).payload);
                if drec.tag == types::Tag.record && other_slot < drec.b {
                    let osp = du.fieldSpelling(du.types.recordField(drec, other_slot).name);
                    if osp.present {
                        var fi: i64 = facts.len;
                        while fi > 0 {
                            fi--;
                            let f = facts[fi];
                            var len_t: u32 = 0;
                            var ok_idx = false;
                            if f.loop_end != 0 && !f.upper_only && local(m, index) != 0 && f.index == local(m, index) {
                                len_t = lengthTargetNode(units, m, origin(m, definitions, f.loop_end));
                                ok_idx = true;
                            } else if f.comparison == core::Op.less && (sameTerm(units, m, definitions, f.left, index) || hasLeFact(units, m, definitions, index, f.left, facts)) {
                                len_t = lengthTargetNode(units, m, origin(m, definitions, f.right));
                                ok_idx = true;
                            } else if f.comparison == core::Op.greater && (sameTerm(units, m, definitions, f.right, index) || hasLeFact(units, m, definitions, index, f.right, facts)) {
                                len_t = lengthTargetNode(units, m, origin(m, definitions, f.left));
                                ok_idx = true;
                            }
                            if ok_idx && len_t != 0 {
                                let ltn = m.node(origin(m, definitions, len_t));
                                if ltn.tag == core::Tag.project && sameTerm(units, m, definitions, ltn.a, base_node) {
                                    let lsp = m.fieldSpelling(m.projection(ltn.b).field);
                                    if lsp.present && lsp.value == osp.value { return true; }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    // Case D: `arr.length == mask + 1` or `arr.length >= mask + 1` => `x & mask < arr.length` and `mask < arr.length`
    if inv.rhs_op == 1 && owner_is_lhs && (inv.cmp_op == 1 || inv.cmp_op == 5 || inv.cmp_op == 6) {
        var mask_slot: u32 = 0xffffffff;
        var mask_b: u32 = 0;
        if !inv.rhs1_is_len && inv.rhs1_slot != 0xffffffff && inv.rhs2_slot == 0xffffffff && inv.rhs2_const >= 1 {
            mask_slot = inv.rhs1_slot; mask_b = b_r1;
        } else if !inv.rhs2_is_len && inv.rhs2_slot != 0xffffffff && inv.rhs1_slot == 0xffffffff && inv.rhs1_const >= 1 {
            mask_slot = inv.rhs2_slot; mask_b = b_r2;
        }
        if mask_slot != 0xffffffff {
            if leInvSlot(units, m, definitions, index, mask_b, base_node, du, def_nom, ctor_tag, mask_slot, facts) { return true; }
            if idx_op == core::Op.bit_and &&
                (leInvSlot(units, m, definitions, idx_n.a, mask_b, base_node, du, def_nom, ctor_tag, mask_slot, facts) ||
                 leInvSlot(units, m, definitions, idx_n.b, mask_b, base_node, du, def_nom, ctor_tag, mask_slot, facts)) {
                return true;
            }
        }
        // Case E: Span invariant `arena.length >= start + count` (or `==`) => `arena[start + i]` for `i < count`!
        if !inv.rhs1_is_len && !inv.rhs2_is_len && inv.rhs1_slot != 0xffffffff && inv.rhs2_slot != 0xffffffff {
            if idx_op == core::Op.add {
                if (matchesInvSlotNode(units, m, definitions, idx_n.a, b_r1, base_node, du, def_nom, ctor_tag, inv.rhs1_slot) &&
                    ltInvSlot(units, m, definitions, idx_n.b, b_r2, base_node, du, def_nom, ctor_tag, inv.rhs2_slot, facts)) ||
                   (matchesInvSlotNode(units, m, definitions, idx_n.b, b_r1, base_node, du, def_nom, ctor_tag, inv.rhs1_slot) &&
                    ltInvSlot(units, m, definitions, idx_n.a, b_r2, base_node, du, def_nom, ctor_tag, inv.rhs2_slot, facts)) ||
                   (matchesInvSlotNode(units, m, definitions, idx_n.a, b_r2, base_node, du, def_nom, ctor_tag, inv.rhs2_slot) &&
                    ltInvSlot(units, m, definitions, idx_n.b, b_r1, base_node, du, def_nom, ctor_tag, inv.rhs1_slot, facts)) ||
                   (matchesInvSlotNode(units, m, definitions, idx_n.b, b_r2, base_node, du, def_nom, ctor_tag, inv.rhs2_slot) &&
                    ltInvSlot(units, m, definitions, idx_n.a, b_r1, base_node, du, def_nom, ctor_tag, inv.rhs1_slot, facts)) {
                    return true;
                }
            }
            // `arena[start]` when `count >= 1`
            if matchesInvSlotNode(units, m, definitions, index, b_r1, base_node, du, def_nom, ctor_tag, inv.rhs1_slot) && b_r2 != 0 {
                var bc: i64 = 32;
                if bindingRangeImpl(units, m, definitions, b_r2, types::u32_type, facts, ArgumentRanges {}, bc).lo >= 1 { return true; }
            }
        }
    }
    // Case F: 2D Grid product invariant `cells.length >= width * height` (or `==`) => `cells[y * width + x]` (or `x + y * width`) for `y < height, x < width`!
    if inv.rhs_op == 3 && owner_is_lhs && (inv.cmp_op == 1 || inv.cmp_op == 5 || inv.cmp_op == 6) &&
        !inv.rhs1_is_len && !inv.rhs2_is_len && inv.rhs1_slot != 0xffffffff && inv.rhs2_slot != 0xffffffff {
        var mul_node: u32 = 0;
        var add_term: u32 = 0;
        if idx_op == core::Op.add {
            let la = m.node(origin(m, definitions, idx_n.a));
            let lb = m.node(origin(m, definitions, idx_n.b));
            if la.ty == types::u32_type && scalarOperator(units, m, la) == core::Op.mul {
                mul_node = origin(m, definitions, idx_n.a); add_term = idx_n.b;
            } else if lb.ty == types::u32_type && scalarOperator(units, m, lb) == core::Op.mul {
                mul_node = origin(m, definitions, idx_n.b); add_term = idx_n.a;
            }
        } else if idx_op == core::Op.mul {
            mul_node = idx_src;
            add_term = 0;
        }
        if mul_node != 0 {
            let mn = m.node(mul_node);
            // Match either `(y < r2) * r1 + (x < r1)` or `(x < r1) * r2 + (y < r2)`.
            for swap_dims in [false, true] {
                let s_stride = if swap_dims { inv.rhs2_slot } else { inv.rhs1_slot };
                let b_stride = if swap_dims { b_r2 } else { b_r1 };
                let s_rows = if swap_dims { inv.rhs1_slot } else { inv.rhs2_slot };
                let b_rows = if swap_dims { b_r1 } else { b_r2 };
                var row_expr: u32 = 0;
                if matchesInvSlotNode(units, m, definitions, mn.b, b_stride, base_node, du, def_nom, ctor_tag, s_stride) {
                    row_expr = mn.a;
                } else if matchesInvSlotNode(units, m, definitions, mn.a, b_stride, base_node, du, def_nom, ctor_tag, s_stride) {
                    row_expr = mn.b;
                }
                if row_expr != 0 && ltInvSlot(units, m, definitions, row_expr, b_rows, base_node, du, def_nom, ctor_tag, s_rows, facts) {
                    if add_term == 0 {
                        // `row * stride` valid whenever `stride >= 1`
                        var bs: i64 = 32;
                        let sr = if matchesInvSlotNode(units, m, definitions, mn.b, b_stride, base_node, du, def_nom, ctor_tag, s_stride) {
                            numberRange(units, m, definitions, mn.b, facts, [], bs)
                        } else {
                            numberRange(units, m, definitions, mn.a, facts, [], bs)
                        };
                        if sr.lo >= 1 { return true; }
                    } else if ltInvSlot(units, m, definitions, add_term, b_stride, base_node, du, def_nom, ctor_tag, s_stride, facts) {
                        return true;
                    }
                }
            }
        }
    }
    // Case F2: Strided SoA product invariant `arr.length >= count_or_len * K` (or `==`, constant `K >= 1`)
    // => `arr[row * S + c]` (or `arr[row * S]`) for `K % S == 0`, `row < count_or_len * (K / S)`, `0 <= c < S`!
    if inv.rhs_op == 3 && owner_is_lhs && (inv.cmp_op == 1 || inv.cmp_op == 5 || inv.cmp_op == 6) {
        var count_slot: u32 = 0xffffffff;
        var count_b: u32 = 0;
        var count_is_len = false;
        var stride_k: u32 = 0;
        if inv.rhs1_slot != 0xffffffff && inv.rhs2_slot == 0xffffffff && inv.rhs2_const >= 1 {
            count_slot = inv.rhs1_slot; count_b = b_r1; count_is_len = inv.rhs1_is_len; stride_k = inv.rhs2_const;
        } else if inv.rhs2_slot != 0xffffffff && inv.rhs1_slot == 0xffffffff && inv.rhs1_const >= 1 {
            count_slot = inv.rhs2_slot; count_b = b_r2; count_is_len = inv.rhs2_is_len; stride_k = inv.rhs1_const;
        }
        if count_slot != 0xffffffff && stride_k >= 1 {
            let idx_clean = stripAddZero(units, m, definitions, index);
            let add_base, add_c, is_add = matchAddConst(units, m, definitions, idx_clean);
            var prod_expr = if is_add { add_base } else { idx_clean };
            var off_c: u64 = if is_add { add_c as u64 } else { 0 };
            if is_add {
                let add_base2, add_c2, is_add2 = matchAddConst(units, m, definitions, add_base);
                if is_add2 {
                    prod_expr = add_base2;
                    off_c += add_c2 as u64;
                }
            }
            let row_expr, mult_s, okm = matchSmallMultiple(units, m, definitions, prod_expr);
            if okm && mult_s >= 1 && off_c < (mult_s as u64) && (stride_k % mult_s) == 0 {
                let factor = stride_k / mult_s;
                if ltInvSlotScaled(units, m, definitions, row_expr, factor, count_b, base_node, du, def_nom, ctor_tag, count_slot, facts, count_is_len) {
                    return true;
                }
            } else if !is_add && stride_k >= 1 {
                // Direct `arr[row]` when `row < count_or_len` and `stride_k >= 1`.
                if ltInvSlot(units, m, definitions, index, count_b, base_node, du, def_nom, ctor_tag, count_slot, facts, count_is_len) {
                    return true;
                }
            }
        }
    }
    // Case G: Bitset / packed-word shift invariant `words.length >= (count + C) >> S` (with `C >= (1 << S) - 1`) => `words[i >> S]` for `i < count`!
    if inv.rhs_op == 4 && owner_is_lhs && (inv.cmp_op == 1 || inv.cmp_op == 5 || inv.cmp_op == 6) &&
        !inv.rhs1_is_len && inv.rhs1_slot != 0xffffffff && inv.rhs2_slot == 0xffffffff && inv.rhs2_shift <= 30 {
        let needed_c = ((1 as u32) << inv.rhs2_shift) - 1;
        if inv.rhs2_const >= needed_c && idx_op == core::Op.shift_right {
            let sh_c, sh_ok = sameConstU32(m, definitions, idx_n.b);
            if sh_ok && sh_c == inv.rhs2_shift &&
                ltInvSlot(units, m, definitions, idx_n.a, b_r1, base_node, du, def_nom, ctor_tag, inv.rhs1_slot, facts) {
                return true;
            }
        }
    }
    // Case H: Element-bound quantifier `indices.all (\i => i < table.length)` (cmp_op == 8)
    if inv.cmp_op == 8 && inv.rhs_op == 0 && owner_is_r1 && inv.rhs1_is_len && inv.lhs_slot != 0xffffffff {
        if readsElementFromInvSlot(units, m, definitions, index, b_lhs, base_node, du, def_nom, ctor_tag, inv.lhs_slot, facts) {
            return true;
        }
    }
    return false;
}

fn provenByInvariantField(units: const Module[:], m: const Module&, definitions: const u32[:], base_node: u32, proj_id: u32, index: u32, facts: const Fact[:]) -> bool {
    let proj = m.projection(proj_id);
    let sp = m.fieldSpelling(proj.field);
    let def_u, def_nom = findNominalDefByType(units, m, m.typeOf(base_node));
    if def_u == 0 || !sp.present { return false; }
    let du .= units[def_u - 1];
    let ctors = du.nominalConstructors(def_nom);
    var ctor_tag: u32 = 0;
    var have_tag = ctors.len == 1;
    if !have_tag && proj.variants.len == 1 {
        ctor_tag = m.projection_variants[proj.variants.start].tag;
        have_tag = true;
    }
    if !have_tag { return false; }
    let o_slot = defSlotFromSpelling(du, def_nom, ctor_tag, sp.value);
    if o_slot == 0xffffffff { return false; }
    for inv in du.invariants {
        if inv.nominal_index != def_nom || inv.ctor_tag != ctor_tag { continue; }
        let is_lhs = inv.lhs_is_len && inv.lhs_slot == o_slot;
        let is_r1 = inv.rhs1_is_len && inv.rhs1_slot == o_slot;
        if !is_lhs && !is_r1 { continue; }
        if checkInvProvesIndex(units, m, definitions, inv, du, def_nom, ctor_tag, base_node, 0, 0, 0, is_lhs, is_r1, index, facts) {
            return true;
        }
    }
    return false;
}

fn checkInvProvesSimd(units: const Module[:], m: const Module&, definitions: const u32[:], inv: core::Invariant, du: const Module&, def_nom: u32, ctor_tag: u32, base_node: u32, b_r1: u32, b_r2: u32, index: u32, lane_count: u32, facts: const Fact[:]) -> bool {
    if inv.rhs_op == 3 && inv.lhs_is_len && (inv.cmp_op == 1 || inv.cmp_op == 5 || inv.cmp_op == 6) {
        var count_slot: u32 = 0xffffffff;
        var count_b: u32 = 0;
        var count_is_len = false;
        var stride_k: u32 = 0;
        if inv.rhs1_slot != 0xffffffff && inv.rhs2_slot == 0xffffffff && inv.rhs2_const >= lane_count {
            count_slot = inv.rhs1_slot; count_b = b_r1; count_is_len = inv.rhs1_is_len; stride_k = inv.rhs2_const;
        } else if inv.rhs2_slot != 0xffffffff && inv.rhs1_slot == 0xffffffff && inv.rhs1_const >= lane_count {
            count_slot = inv.rhs2_slot; count_b = b_r2; count_is_len = inv.rhs2_is_len; stride_k = inv.rhs1_const;
        }
        if count_slot != 0xffffffff && stride_k >= lane_count {
            let idx_clean = stripAddZero(units, m, definitions, index);
            let add_base, add_c, is_add = matchAddConst(units, m, definitions, idx_clean);
            let prod_expr = if is_add { add_base } else { idx_clean };
            let off_c: u32 = if is_add { add_c } else { 0 };
            let row_expr, mult_s, okm = matchSmallMultiple(units, m, definitions, prod_expr);
            if okm && mult_s >= lane_count && off_c <= mult_s - lane_count && (stride_k % mult_s) == 0 {
                let factor = stride_k / mult_s;
                if ltInvSlotScaled(units, m, definitions, row_expr, factor, count_b, base_node, du, def_nom, ctor_tag, count_slot, facts, count_is_len) {
                    return true;
                }
            }
        }
    }
    return false;
}

fn checkInvProvesScaled(units: const Module[:], m: const Module&, definitions: const u32[:], inv: core::Invariant, du: const Module&, def_nom: u32, ctor_tag: u32, base_node: u32, b_r1: u32, b_r2: u32, idx_arg: u32, scale: u32, need: u32, facts: const Fact[:]) -> bool {
    if scale == 0 || need > scale { return false; }
    if inv.rhs_op == 3 && inv.lhs_is_len && (inv.cmp_op == 1 || inv.cmp_op == 5 || inv.cmp_op == 6) {
        var count_slot: u32 = 0xffffffff;
        var count_b: u32 = 0;
        var count_is_len = false;
        var stride_k: u32 = 0;
        if inv.rhs1_slot != 0xffffffff && inv.rhs2_slot == 0xffffffff && inv.rhs2_const >= scale {
            count_slot = inv.rhs1_slot; count_b = b_r1; count_is_len = inv.rhs1_is_len; stride_k = inv.rhs2_const;
        } else if inv.rhs2_slot != 0xffffffff && inv.rhs1_slot == 0xffffffff && inv.rhs1_const >= scale {
            count_slot = inv.rhs2_slot; count_b = b_r2; count_is_len = inv.rhs2_is_len; stride_k = inv.rhs1_const;
        }
        if count_slot != 0xffffffff && (stride_k % scale) == 0 {
            let factor = stride_k / scale;
            if ltInvSlotScaled(units, m, definitions, idx_arg, factor, count_b, base_node, du, def_nom, ctor_tag, count_slot, facts, count_is_len) {
                return true;
            }
        }
    }
    return false;
}

fn provenScaledByInvariant(units: const Module[:], m: const Module&, definitions: const u32[:], owner: u32, idx_arg: u32, scale: u32, need: u32, facts: const Fact[:]) -> bool {
    let owner_b = local(m, owner);
    if owner_b != 0 {
        var fi: i64 = facts.len;
        while fi > 0 {
            fi--;
            let f = facts[fi];
            if f.inv_unit == 0 || (f.inv_unit as i64) > units.len { continue; }
            let du .= units[f.inv_unit - 1];
            if (f.inv_index as i64) >= du.invariants.len { continue; }
            let inv = du.invariants[f.inv_index];
            if inv.lhs_is_len && f.inv_lhs_b != 0 && keepsLength(m, definitions, owner_b, f.inv_lhs_b) {
                if checkInvProvesScaled(units, m, definitions, inv, du, inv.nominal_index, inv.ctor_tag, 0, f.inv_rhs1_b, f.inv_rhs2_b, idx_arg, scale, need, facts) {
                    return true;
                }
            }
        }
    }
    let o_src = origin(m, definitions, owner);
    let on = m.node(o_src);
    if on.tag == core::Tag.project {
        let proj = m.projection(on.b);
        let sp = m.fieldSpelling(proj.field);
        let def_u, def_nom = findNominalDefByType(units, m, m.typeOf(on.a));
        if def_u != 0 && sp.present {
            let du .= units[def_u - 1];
            let ctors = du.nominalConstructors(def_nom);
            var ctor_tag: u32 = 0;
            var have_tag = ctors.len == 1;
            if !have_tag && proj.variants.len == 1 {
                ctor_tag = m.projection_variants[proj.variants.start].tag;
                have_tag = true;
            }
            if have_tag {
                let o_slot = defSlotFromSpelling(du, def_nom, ctor_tag, sp.value);
                if o_slot != 0xffffffff {
                    for inv in du.invariants {
                        if inv.nominal_index != def_nom || inv.ctor_tag != ctor_tag { continue; }
                        if inv.lhs_is_len && inv.lhs_slot == o_slot &&
                            checkInvProvesScaled(units, m, definitions, inv, du, def_nom, ctor_tag, on.a, 0, 0, idx_arg, scale, need, facts) {
                            return true;
                        }
                    }
                }
            }
        }
    }
    return false;
}

fn provenSimdByInvariant(units: const Module[:], m: const Module&, definitions: const u32[:], owner: u32, index: u32, lane_count: u32, facts: const Fact[:]) -> bool {
    let owner_b = local(m, owner);
    if owner_b != 0 {
        var fi: i64 = facts.len;
        while fi > 0 {
            fi--;
            let f = facts[fi];
            if f.inv_unit == 0 || (f.inv_unit as i64) > units.len { continue; }
            let du .= units[f.inv_unit - 1];
            if (f.inv_index as i64) >= du.invariants.len { continue; }
            let inv = du.invariants[f.inv_index];
            if inv.lhs_is_len && f.inv_lhs_b != 0 && keepsLength(m, definitions, owner_b, f.inv_lhs_b) {
                if checkInvProvesSimd(units, m, definitions, inv, du, inv.nominal_index, inv.ctor_tag, 0, f.inv_rhs1_b, f.inv_rhs2_b, index, lane_count, facts) {
                    return true;
                }
            }
        }
    }
    let o_src = origin(m, definitions, owner);
    let on = m.node(o_src);
    if on.tag == core::Tag.project {
        let proj = m.projection(on.b);
        let sp = m.fieldSpelling(proj.field);
        let def_u, def_nom = findNominalDefByType(units, m, m.typeOf(on.a));
        if def_u != 0 && sp.present {
            let du .= units[def_u - 1];
            let ctors = du.nominalConstructors(def_nom);
            var ctor_tag: u32 = 0;
            var have_tag = ctors.len == 1;
            if !have_tag && proj.variants.len == 1 {
                ctor_tag = m.projection_variants[proj.variants.start].tag;
                have_tag = true;
            }
            if have_tag {
                let o_slot = defSlotFromSpelling(du, def_nom, ctor_tag, sp.value);
                if o_slot != 0xffffffff {
                    for inv in du.invariants {
                        if inv.nominal_index != def_nom || inv.ctor_tag != ctor_tag { continue; }
                        if inv.lhs_is_len && inv.lhs_slot == o_slot &&
                            checkInvProvesSimd(units, m, definitions, inv, du, def_nom, ctor_tag, on.a, 0, 0, index, lane_count, facts) {
                            return true;
                        }
                    }
                }
            }
        }
    }
    return false;
}

fn provenByInvariant(units: const Module[:], m: const Module&, definitions: const u32[:], owner: u32, index: u32, facts: const Fact[:]) -> bool {
    let owner_b = local(m, owner);
    // 1. Check destructured invariant facts in `facts`!
    if owner_b != 0 {
        var fi: i64 = facts.len;
        while fi > 0 {
            fi--;
            let f = facts[fi];
            if f.inv_unit == 0 || (f.inv_unit as i64) > units.len { continue; }
            let du .= units[f.inv_unit - 1];
            if (f.inv_index as i64) >= du.invariants.len { continue; }
            let inv = du.invariants[f.inv_index];
            let is_lhs = inv.lhs_is_len && f.inv_lhs_b != 0 && keepsLength(m, definitions, owner_b, f.inv_lhs_b);
            let is_r1 = inv.rhs1_is_len && f.inv_rhs1_b != 0 && keepsLength(m, definitions, owner_b, f.inv_rhs1_b);
            if !is_lhs && !is_r1 { continue; }
            if checkInvProvesIndex(units, m, definitions, inv, du, inv.nominal_index, inv.ctor_tag, 0, f.inv_lhs_b, f.inv_rhs1_b, f.inv_rhs2_b, is_lhs, is_r1, index, facts) {
                return true;
            }
        }
    }
    // 2. Check direct field projection `base.field` without destructuring!
    let o_src = origin(m, definitions, owner);
    let on = m.node(o_src);
    if on.tag == core::Tag.project {
        return provenByInvariantField(units, m, definitions, on.a, on.b, index, facts);
    }
    return false;
}

fn checkInvProvesView(units: const Module[:], m: const Module&, definitions: const u32[:], inv: core::Invariant, du: const Module&, def_nom: u32, ctor_tag: u32, base_node: u32, b_r1: u32, b_r2: u32, start: u32, end: u32, facts: const Fact[:]) -> bool {
    // `arena.length >= start + count` (or `==`) proves `&arena[start .. start + count]` (and any sub-span)!
    if inv.rhs_op == 1 && inv.lhs_is_len && (inv.cmp_op == 1 || inv.cmp_op == 5 || inv.cmp_op == 6) &&
        !inv.rhs1_is_len && !inv.rhs2_is_len && inv.rhs1_slot != 0xffffffff && inv.rhs2_slot != 0xffffffff {
        let en = m.node(origin(m, definitions, end));
        if en.ty == types::u32_type && scalarOperator(units, m, en) == core::Op.add {
            if matchesInvSlotNode(units, m, definitions, start, b_r1, base_node, du, def_nom, ctor_tag, inv.rhs1_slot) &&
                ((matchesInvSlotNode(units, m, definitions, en.a, b_r1, base_node, du, def_nom, ctor_tag, inv.rhs1_slot) &&
                  leInvSlot(units, m, definitions, en.b, b_r2, base_node, du, def_nom, ctor_tag, inv.rhs2_slot, facts)) ||
                 (matchesInvSlotNode(units, m, definitions, en.b, b_r1, base_node, du, def_nom, ctor_tag, inv.rhs1_slot) &&
                  leInvSlot(units, m, definitions, en.a, b_r2, base_node, du, def_nom, ctor_tag, inv.rhs2_slot, facts))) {
                return true;
            }
        }
    }
    // `arr.length >= count` (or `==`) proves `&arr[start .. end]` whenever `start <= end <= count`!
    if inv.rhs_op == 0 && inv.lhs_is_len && !inv.rhs1_is_len && inv.rhs1_slot != 0xffffffff &&
        (inv.cmp_op == 1 || inv.cmp_op == 5 || inv.cmp_op == 6) {
        if hasLeFact(units, m, definitions, start, end, facts) &&
            leInvSlot(units, m, definitions, end, b_r1, base_node, du, def_nom, ctor_tag, inv.rhs1_slot, facts) {
            return true;
        }
    }
    return false;
}

fn provenViewByInvariant(units: const Module[:], m: const Module&, definitions: const u32[:], owner: u32, start: u32, end: u32, facts: const Fact[:]) -> bool {
    let owner_b = local(m, owner);
    if owner_b != 0 {
        var fi: i64 = facts.len;
        while fi > 0 {
            fi--;
            let f = facts[fi];
            if f.inv_unit == 0 || (f.inv_unit as i64) > units.len { continue; }
            let du .= units[f.inv_unit - 1];
            if (f.inv_index as i64) >= du.invariants.len { continue; }
            let inv = du.invariants[f.inv_index];
            if inv.lhs_is_len && f.inv_lhs_b != 0 && keepsLength(m, definitions, owner_b, f.inv_lhs_b) {
                if checkInvProvesView(units, m, definitions, inv, du, inv.nominal_index, inv.ctor_tag, 0, f.inv_rhs1_b, f.inv_rhs2_b, start, end, facts) {
                    return true;
                }
            }
        }
    }
    let o_src = origin(m, definitions, owner);
    let on = m.node(o_src);
    if on.tag == core::Tag.project {
        let proj = m.projection(on.b);
        let sp = m.fieldSpelling(proj.field);
        let def_u, def_nom = findNominalDefByType(units, m, m.typeOf(on.a));
        if def_u != 0 && sp.present {
            let du .= units[def_u - 1];
            let ctors = du.nominalConstructors(def_nom);
            var ctor_tag: u32 = 0;
            var have_tag = ctors.len == 1;
            if !have_tag && proj.variants.len == 1 {
                ctor_tag = m.projection_variants[proj.variants.start].tag;
                have_tag = true;
            }
            if have_tag {
                let o_slot = defSlotFromSpelling(du, def_nom, ctor_tag, sp.value);
                if o_slot != 0xffffffff {
                    for inv in du.invariants {
                        if inv.nominal_index != def_nom || inv.ctor_tag != ctor_tag { continue; }
                        if inv.lhs_is_len && inv.lhs_slot == o_slot &&
                            checkInvProvesView(units, m, definitions, inv, du, def_nom, ctor_tag, on.a, 0, 0, start, end, facts) {
                            return true;
                        }
                    }
                }
            }
        }
    }
    return false;
}

fn evalInvTermInterval(units: const Module[:], m: const Module&, definitions: const u32[:], slot: u32, is_len: bool, const_val: u32, slot_nodes: const u32[:], facts: const Fact[:]) -> Interval, bool {
    if slot == 0xffffffff { return Interval { const_val as u64, const_val as u64 }, true; }
    if (slot as i64) >= slot_nodes.len || slot_nodes[slot] == 0 { return Interval { 0, 0xffffffff }, false; }
    let nid = slot_nodes[slot];
    var bud: i64 = 128;
    if is_len { return lengthRange(units, m, definitions, nid, facts, bud), true; }
    return numberRange(units, m, definitions, nid, facts, [], bud), true;
}

fn arrayFillOrGenLenArg(m: const Module&, definitions: const u32[:], nid: u32) -> u32 {
    if nid == 0 { return 0; }
    let s = origin(m, definitions, nid);
    let n = m.node(s);
    if n.tag == core::Tag.array_op {
        let op = m.arrayOperation(s);
        if (op == collections::Op.fill || op == collections::Op.generate) && m.children(s).len >= 1 {
            return m.children(s)[0];
        }
    }
    return 0;
}

// Returns: `1` = statically proven true, `0` = needs runtime check, `-1` = statically impossible.
fn proveInvariantAtom(units: const Module[:], m: const Module&, definitions: const u32[:], inv: core::Invariant, slot_nodes: const u32[:], facts: const Fact[:]) -> i32 {
    let ln: u32 = if inv.lhs_slot < 64 { slot_nodes[inv.lhs_slot] } else { 0 };
    let r1n: u32 = if inv.rhs1_slot < 64 { slot_nodes[inv.rhs1_slot] } else { 0 };
    let r2n: u32 = if inv.rhs2_slot < 64 { slot_nodes[inv.rhs2_slot] } else { 0 };
    if inv.cmp_op == 7 {
        let lhs_iv, ok_l = evalInvTermInterval(units, m, definitions, inv.lhs_slot, inv.lhs_is_len, inv.lhs_const, slot_nodes, facts);
        if ok_l && lhs_iv.lo == lhs_iv.hi {
            let v = lhs_iv.lo;
            if inv.rhs1_const == 1 { return if ((v + 1) & v) == 0 { 1 } else { -1 }; }
            return if (v & (v - 1)) == 0 { 1 } else { -1 };
        }
        if ln != 0 && !inv.lhs_is_len {
            let src = origin(m, definitions, ln);
            let sn = m.node(src);
            if inv.rhs1_const == 0 && sn.ty == types::u32_type && scalarOperator(units, m, sn) == core::Op.shift_left {
                let c1, ok1 = sameConstU32(m, definitions, sn.a);
                if ok1 && c1 == 1 { return 1; }
            }
            if inv.rhs1_const == 1 {
                let sb, sc, is_sub = matchSubConst(units, m, definitions, ln, facts);
                if is_sub && sc == 1 {
                    let sbn = m.node(origin(m, definitions, sb));
                    if sbn.ty == types::u32_type && scalarOperator(units, m, sbn) == core::Op.shift_left {
                        let c1, ok1 = sameConstU32(m, definitions, sbn.a);
                        if ok1 && c1 == 1 { return 1; }
                    }
                }
            }
        }
    } else if inv.cmp_op == 8 || inv.cmp_op == 9 {
        if ln != 0 {
            var bud: i64 = 128;
            let len_iv = lengthRange(units, m, definitions, ln, facts, bud);
            if len_iv.hi == 0 { return 1; }
            let r1_iv, ok_r1 = evalInvTermInterval(units, m, definitions, inv.rhs1_slot, inv.rhs1_is_len, inv.rhs1_const, slot_nodes, facts);
            if ok_r1 {
                var rhs_iv = r1_iv;
                var rhs_ok = true;
                if inv.rhs_op != 0 {
                    let r2_iv, ok_r2 = evalInvTermInterval(units, m, definitions, inv.rhs2_slot, inv.rhs2_is_len, inv.rhs2_const, slot_nodes, facts);
                    if !ok_r2 { rhs_ok = false; }
                    else if inv.rhs_op == 1 { rhs_iv = Interval { r1_iv.lo + r2_iv.lo, r1_iv.hi + r2_iv.hi }; }
                    else if inv.rhs_op == 2 {
                        if r1_iv.lo < r2_iv.hi { rhs_ok = false; }
                        else { rhs_iv = Interval { r1_iv.lo - r2_iv.hi, r1_iv.hi - r2_iv.lo }; }
                    } else if inv.rhs_op == 3 { rhs_iv = Interval { r1_iv.lo * r2_iv.lo, r1_iv.hi * r2_iv.hi }; }
                    else if inv.rhs_op == 4 { rhs_iv = Interval { (r1_iv.lo + r2_iv.lo) >> (inv.rhs2_shift as u64), (r1_iv.hi + r2_iv.hi) >> (inv.rhs2_shift as u64) }; }
                }
                let src = origin(m, definitions, ln);
                let sn = m.node(src);
                if rhs_ok && sn.tag == core::Tag.array_op && m.arrayOperation(src) == collections::Op.fill && m.children(src).len >= 2 {
                    var vb: i64 = 64;
                    let val_iv = numberRange(units, m, definitions, m.children(src)[1], facts, [], vb);
                    if inv.cmp_op == 8 && val_iv.hi < rhs_iv.lo { return 1; }
                    if inv.cmp_op == 9 && val_iv.hi <= rhs_iv.lo { return 1; }
                }
            }
            let lb = local(m, ln);
            if inv.cmp_op == 8 && inv.rhs_op == 0 && lb != 0 && r1n != 0 {
                if inv.rhs1_is_len && validatedIndices(units, m, definitions, r1n, lb, 1, facts) { return 1; }
                if !inv.rhs1_is_len {
                    for &ef in facts {
                        if ef.element_source == lb && ef.element_limit != 0 && sameTerm(units, m, definitions, ef.element_limit, r1n) {
                            return 1;
                        }
                    }
                }
            }
        }
    } else {
    let lhs_iv, ok_l = evalInvTermInterval(units, m, definitions, inv.lhs_slot, inv.lhs_is_len, inv.lhs_const, slot_nodes, facts);
    let r1_iv, ok_r1 = evalInvTermInterval(units, m, definitions, inv.rhs1_slot, inv.rhs1_is_len, inv.rhs1_const, slot_nodes, facts);
    if !ok_l || !ok_r1 { return 0; }
    var rhs_iv = r1_iv;
    var r2_iv = Interval { 0, 0xffffffff };
    var rhs_no_overflow = true;
    if inv.rhs_op != 0 {
        let r2_eval, ok_r2 = evalInvTermInterval(units, m, definitions, inv.rhs2_slot, inv.rhs2_is_len, inv.rhs2_const, slot_nodes, facts);
        if !ok_r2 { return 0; }
        r2_iv = r2_eval;
        if inv.rhs_op == 1 {
            rhs_iv = Interval { r1_iv.lo + r2_iv.lo, r1_iv.hi + r2_iv.hi };
        } else if inv.rhs_op == 2 {
            if r1_iv.hi < r2_iv.lo { return -1; } // always underflows -> impossible
            if r1_iv.lo < r2_iv.hi { rhs_no_overflow = false; }
            else { rhs_iv = Interval { r1_iv.lo - r2_iv.hi, r1_iv.hi - r2_iv.lo }; }
        } else if inv.rhs_op == 3 {
            rhs_iv = Interval { r1_iv.lo * r2_iv.lo, r1_iv.hi * r2_iv.hi };
        } else if inv.rhs_op == 4 {
            rhs_iv = Interval { (r1_iv.lo + r2_iv.lo) >> (inv.rhs2_shift as u64), (r1_iv.hi + r2_iv.hi) >> (inv.rhs2_shift as u64) };
        }
    }
    // 1. General exact u64 interval check (works across all 6 comparisons and all 5 rhs_ops!).
    if rhs_no_overflow {
        if inv.cmp_op == 1 { // ==
            if lhs_iv.lo == lhs_iv.hi && rhs_iv.lo == rhs_iv.hi && lhs_iv.lo == rhs_iv.lo { return 1; }
            if lhs_iv.hi < rhs_iv.lo || lhs_iv.lo > rhs_iv.hi { return -1; }
        } else if inv.cmp_op == 2 { // !=
            if lhs_iv.hi < rhs_iv.lo || lhs_iv.lo > rhs_iv.hi { return 1; }
            if lhs_iv.lo == lhs_iv.hi && rhs_iv.lo == rhs_iv.hi && lhs_iv.lo == rhs_iv.lo { return -1; }
        } else if inv.cmp_op == 3 { // <
            if lhs_iv.hi < rhs_iv.lo { return 1; }
            if lhs_iv.lo >= rhs_iv.hi { return -1; }
        } else if inv.cmp_op == 4 { // <=
            if lhs_iv.hi <= rhs_iv.lo { return 1; }
            if lhs_iv.lo > rhs_iv.hi { return -1; }
        } else if inv.cmp_op == 5 { // >
            if lhs_iv.lo > rhs_iv.hi { return 1; }
            if lhs_iv.hi <= rhs_iv.lo { return -1; }
        } else if inv.cmp_op == 6 { // >=
            if lhs_iv.lo >= rhs_iv.hi { return 1; }
            if lhs_iv.hi < rhs_iv.lo { return -1; }
        }
    }
    // 2. Symbolic / relational proofs when exact intervals are open!
    if inv.rhs_op == 0 && ln != 0 && r1n != 0 {
        if inv.lhs_is_len && inv.rhs1_is_len {
            let lb = local(m, ln);
            let rb = local(m, r1n);
            let fl = arrayFillOrGenLenArg(m, definitions, ln);
            let fr = arrayFillOrGenLenArg(m, definitions, r1n);
            let same_fill = fl != 0 && fr != 0 && sameTerm(units, m, definitions, fl, fr);
            let same_arr = sameTerm(units, m, definitions, ln, r1n) || same_fill;
            if same_arr && (inv.cmp_op == 1 || inv.cmp_op == 4 || inv.cmp_op == 6) { return 1; }
            if lb != 0 && rb != 0 {
                if inv.cmp_op == 1 && ownerLenLeFact(units, m, definitions, lb, rb, facts) && ownerLenLeFact(units, m, definitions, rb, lb, facts) { return 1; }
                if inv.cmp_op == 4 && ownerLenLeFact(units, m, definitions, lb, rb, facts) { return 1; }
                if inv.cmp_op == 6 && ownerLenLeFact(units, m, definitions, rb, lb, facts) { return 1; }
            }
        } else if !inv.lhs_is_len && inv.rhs1_is_len {
            if inv.cmp_op == 3 && elementAccess(units, m, definitions, ln, r1n, ln, facts).node == 0 { return 1; }
            if inv.cmp_op == 4 && boundedByLength(units, m, definitions, extractOwnerPath(m, definitions, r1n), ln, facts) { return 1; }
            if inv.cmp_op == 1 {
                let fr = arrayFillOrGenLenArg(m, definitions, r1n);
                if fr != 0 && sameTerm(units, m, definitions, ln, fr) { return 1; }
            }
        } else if inv.lhs_is_len && !inv.rhs1_is_len {
            if inv.cmp_op == 5 && elementAccess(units, m, definitions, r1n, ln, r1n, facts).node == 0 { return 1; }
            if inv.cmp_op == 6 && boundedByLength(units, m, definitions, extractOwnerPath(m, definitions, ln), r1n, facts) { return 1; }
            if inv.cmp_op == 1 {
                let fl = arrayFillOrGenLenArg(m, definitions, ln);
                if fl != 0 && sameTerm(units, m, definitions, fl, r1n) { return 1; }
            }
        } else if !inv.lhs_is_len && !inv.rhs1_is_len {
            if inv.cmp_op == 1 && sameTerm(units, m, definitions, ln, r1n) { return 1; }
            if inv.cmp_op == 3 && isStrictlyLessThanNode(units, m, definitions, ln, r1n, facts) { return 1; }
            if inv.cmp_op == 4 && hasLeFact(units, m, definitions, ln, r1n, facts) { return 1; }
            if inv.cmp_op == 5 && isStrictlyLessThanNode(units, m, definitions, r1n, ln, facts) { return 1; }
            if inv.cmp_op == 6 && hasLeFact(units, m, definitions, r1n, ln, facts) { return 1; }
        }
    }
    // `arr.length == cap` where `arr = @array.fill cap _` and `mask = cap - 1` (with `cap >= 1`): proves `arr.length == mask + 1`!
    if inv.rhs_op == 1 && inv.lhs_is_len && ln != 0 && (inv.cmp_op == 1 || inv.cmp_op == 6) {
        let fl = arrayFillOrGenLenArg(m, definitions, ln);
        if fl != 0 && !inv.rhs1_is_len && r1n != 0 && inv.rhs2_slot == 0xffffffff && inv.rhs2_const == 1 {
            let sub_base, sub_c, is_sub = matchSubConst(units, m, definitions, r1n, facts);
            if is_sub && sub_c == 1 && sameTerm(units, m, definitions, sub_base, fl) && lhs_iv.lo >= 1 { return 1; }
        }
        // `arena.length >= start + count`: if `start` and `count` match an existing `inv_*` fact for `ln`
        if !inv.rhs1_is_len && !inv.rhs2_is_len && r1n != 0 && r2n != 0 {
            if r1_iv.hi == 0 && boundedByLength(units, m, definitions, extractOwnerPath(m, definitions, ln), r2n, facts) { return 1; }
            if r2_iv.hi == 0 && boundedByLength(units, m, definitions, extractOwnerPath(m, definitions, ln), r1n, facts) { return 1; }
        }
    }
    // `cells.length == width * height` OR `arr.length == count_or_len * K` (constant K):
    // prove via `ownerExactLengthNode` when U32 multiply cannot overflow (`r1_iv.hi * r2_iv.hi <= 0xffffffff`).
    if inv.rhs_op == 3 && inv.lhs_is_len && ln != 0 && (inv.cmp_op == 1 || inv.cmp_op == 6) &&
        r1_iv.hi <= 0xffffffff && r2_iv.hi <= 0xffffffff && r1_iv.hi * r2_iv.hi <= 0xffffffff {
        var fl = ownerExactLengthNode(units, m, definitions, ln);
        if fl == 0 {
            let lb = local(m, ln);
            if lb != 0 {
                for ef in facts {
                    if ef.exact_len_owner != 0 && ef.exact_len_start == 0 && ef.exact_len_node != 0 &&
                        keepsLength(m, definitions, lb, ef.exact_len_owner) {
                        fl = ef.exact_len_node;
                        break;
                    }
                }
            }
        }
        if fl != 0 {
            let fn_ = m.node(origin(m, definitions, fl));
            if fn_.ty == types::u32_type && scalarOperator(units, m, fn_) == core::Op.mul {
                if r1n != 0 && r2n != 0 && !inv.rhs1_is_len && !inv.rhs2_is_len {
                    if (sameTerm(units, m, definitions, fn_.a, r1n) && sameTerm(units, m, definitions, fn_.b, r2n)) ||
                       (sameTerm(units, m, definitions, fn_.a, r2n) && sameTerm(units, m, definitions, fn_.b, r1n)) {
                        return 1;
                    }
                } else {
                    var cnt_n: u32 = 0;
                    var cnt_is_len = false;
                    var k_const: u32 = 0;
                    if r1n != 0 && inv.rhs2_slot == 0xffffffff { cnt_n = r1n; cnt_is_len = inv.rhs1_is_len; k_const = inv.rhs2_const; }
                    else if r2n != 0 && inv.rhs1_slot == 0xffffffff { cnt_n = r2n; cnt_is_len = inv.rhs2_is_len; k_const = inv.rhs1_const; }
                    if cnt_n != 0 && k_const >= 1 {
                        let mb, mm, okm = matchSmallMultiple(units, m, definitions, fl);
                        if okm && mm == k_const {
                            if !cnt_is_len && sameTerm(units, m, definitions, mb, cnt_n) { return 1; }
                            if cnt_is_len {
                                let lo = lengthOwner(units, m, origin(m, definitions, mb));
                                let cb = local(m, cnt_n);
                                if lo != 0 && cb != 0 && keepsLength(m, definitions, cb, lo) { return 1; }
                                let ce = ownerExactLengthNode(units, m, definitions, cnt_n);
                                if ce != 0 && sameTerm(units, m, definitions, mb, ce) { return 1; }
                            }
                        }
                    }
                }
            }
        }
    }
    // `words.length >= (count + C) >> S`: if `words = @array.fill ((count + C) >> S) _` and `count + C` does not overflow
    if inv.rhs_op == 4 && inv.lhs_is_len && ln != 0 && r1n != 0 && inv.rhs2_slot == 0xffffffff && (inv.cmp_op == 1 || inv.cmp_op == 6) {
        let fl = arrayFillOrGenLenArg(m, definitions, ln);
        if fl != 0 && r1_iv.hi + (inv.rhs2_const as u64) <= 0xffffffff {
            let fn_ = m.node(origin(m, definitions, fl));
            if fn_.ty == types::u32_type && scalarOperator(units, m, fn_) == core::Op.shift_right {
                let sh_c, sh_ok = sameConstU32(m, definitions, fn_.b);
                if sh_ok && sh_c == inv.rhs2_shift {
                    if inv.rhs2_const == 0 && sameTerm(units, m, definitions, fn_.a, r1n) { return 1; }
                    let add_a, add_c, is_add = matchAddConst(units, m, definitions, fn_.a);
                    if is_add && add_c == inv.rhs2_const && sameTerm(units, m, definitions, add_a, r1n) { return 1; }
                }
            }
        }
    }
    }
    // Preserved invariant from destructured parent: if all involved slots match an active `inv_*` fact with the same invariant!
    var fi: i64 = facts.len;
    while fi > 0 {
        fi--;
        let f = facts[fi];
        if f.inv_unit == 0 || (f.inv_unit as i64) > units.len { continue; }
        let fdu .= units[f.inv_unit - 1];
        if (f.inv_index as i64) >= fdu.invariants.len { continue; }
        let finv = fdu.invariants[f.inv_index];
        if finv.cmp_op != inv.cmp_op || finv.rhs_op != inv.rhs_op || finv.rhs2_shift != inv.rhs2_shift ||
            finv.lhs_is_len != inv.lhs_is_len || finv.rhs1_is_len != inv.rhs1_is_len || finv.rhs2_is_len != inv.rhs2_is_len {
            continue;
        }
        var ok = true;
        if inv.lhs_slot == 0xffffffff { ok = ok && finv.lhs_slot == 0xffffffff && finv.lhs_const == inv.lhs_const; }
        else { ok = ok && f.inv_lhs_b != 0 && ln != 0 && (if inv.lhs_is_len { keepsLength(m, definitions, local(m, ln), f.inv_lhs_b) } else { aliasesBinding(m, definitions, ln, f.inv_lhs_b) }); }
        if inv.rhs1_slot == 0xffffffff { ok = ok && finv.rhs1_slot == 0xffffffff && finv.rhs1_const == inv.rhs1_const; }
        else { ok = ok && f.inv_rhs1_b != 0 && r1n != 0 && (if inv.rhs1_is_len { keepsLength(m, definitions, local(m, r1n), f.inv_rhs1_b) } else { aliasesBinding(m, definitions, r1n, f.inv_rhs1_b) }); }
        if inv.rhs_op != 0 {
            if inv.rhs2_slot == 0xffffffff { ok = ok && finv.rhs2_slot == 0xffffffff && finv.rhs2_const == inv.rhs2_const; }
            else { ok = ok && f.inv_rhs2_b != 0 && r2n != 0 && (if inv.rhs2_is_len { keepsLength(m, definitions, local(m, r2n), f.inv_rhs2_b) } else { aliasesBinding(m, definitions, r2n, f.inv_rhs2_b) }); }
        }
        if ok { return 1; }
    }
    return 0;
}

// Whether the module changes the length of a named array in place. Its value
// then keeps the name while the facts about its length go stale. An operation
// that is the whole value of an update gives its result a new name.
fn resizesInPlace(m: const Module&) -> bool {
    var named: i64 = 0;
    for node, id in m.nodes {
        if resizedPlace(m, node, id as u32) != 0 { named++; }
        if node.tag == core::Tag.update {
            let info = m.updateInfo(id as u32);
            let place = if info.value != 0 { resizedPlace(m, m.node(info.value), info.value) } else { 0 };
            if place != 0 && info.self_binding != 0 && local(m, place) == info.self_binding { named--; }
        }
    }
    return named != 0;
}
// The array that a length-changing storage operation names, or 0.
fn resizedPlace(m: const Module&, node: core::Node, id: u32) -> u32 {
    if node.tag != core::Tag.storage { return 0; }
    let op, error = ops::opFromCode(node.c);
    if error != err::Error.none { return 0; }
    match op {
        pop, pop_sized, pop_front, remove, truncate, push, push_sized, push_front, extend, insert, split, concat => { return m.children(id)[0]; },
        _ => { return 0; },
    }
}

// Follow scalar aliases such as `const floor = F32.floor`. For the generic
// prelude helpers, match the actual projection or comparison and both arms.
recursive fn constantF32Op(units: const Module[:], m: const Module&, id: u32, budget: i64&, comparison: bool = false) -> Op, u32, u32 {
    let node = m.node(id);
    if squid_direct_function::isScalarOrAssocOp(node) { return node.op, node.a, node.b; }
    if node.tag != core::Tag.call && node.tag != core::Tag.apply { return core::Op.none, 0, 0; }
    let start, _, count = applicationHead(units, m, id);
    if count < 1 || count > 2 { return core::Op.none, 0, 0; }
    let left = applicationArgument(m, id, count, 0);
    let right = applicationArgument(m, id, count, 1);
    var target = start;
    while target.binding != 0 && budget > 0 {
        budget--;
        let owner .= units[target.unit - 1];
        let alias, primitive = squid_direct_function::primitiveAlias(owner, target.binding);
        if primitive {
            let info = owner.primitive(alias);
            if info.kind != core::PrimitiveKind.scalar || info.arity != count { break; }
            return info.op, left, right;
        }
        let body .= owner.body(target.binding);
        if !body || body.runtime { break; }
        let root = squid_direct_function::forwardingRoot(owner, body.root);
        let n = owner.node(root);
        if !body.is_function && n.tag == core::Tag.reference {
            target = referenceTarget(units, owner, owner.reference(root));
            continue;
        }
        if comparison || !body.is_function || body.parameters.len != count || m.typeOf(left) != types::f32_type { break; }
        let params = owner.bodyParameters(body);
        let first = params[0].binding;
        if count == 1 && n.tag == core::Tag.project && owner.projectionVariants(n.b).len == 0 &&
            local(owner, n.a) == first && scalarMethod(units, owner, types::f32_type, owner.projection(n.b).field) == core::Op.abs {
            return core::Op.abs, left, 0;
        }
        if count != 2 || n.tag != core::Tag.if_value { break; }
        let second = params[1].binding;
        if local(owner, squid_direct_function::unwrapSingleBody(owner, n.b)) != first ||
            local(owner, squid_direct_function::unwrapSingleBody(owner, n.c)) != second { break; }
        let cmp, a, b = constantF32Op(units, owner, n.a, budget, true);
        if local(owner, a) != first || local(owner, b) != second { break; }
        if cmp == core::Op.less || cmp == core::Op.greater { return cmp, left, right; }
        break;
    }
    return core::Op.none, 0, 0;
}

// The same budget covers both operands and every module visited, including
// repeated references to a shared expression. Unknown values retain checks.
recursive fn constantF32Bits(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32,
    budget: i64&, depth: i64 = 0, ty: u32 = types::f32_type) -> u32, bool {
    if id == 0 || depth >= 64 || budget <= 0 { return 0, false; }
    budget--;
    let src = origin(m, definitions, id);
    if src == 0 || m.typeOf(src) != ty { return 0, false; }
    let n = m.node(src);
    if n.tag == core::Tag.constant { return literalWord(m, n), true; }
    if ty == types::u32_type { return sameConstU32InUnits(units, m, definitions, src); }
    if n.tag == core::Tag.reference {
        let target = referenceTarget(units, m, m.reference(src));
        if target.binding == 0 { return 0, false; }
        let owner .= units[target.unit - 1];
        if owner.binding(target.binding).kind != iface::Kind.global { return 0, false; }
        let body .= owner.body(target.binding);
        if !body || body.runtime || body.is_function { return 0, false; }
        let root = squid_direct_function::forwardingRoot(owner, body.root);
        return constantF32Bits(units, owner, [], root, budget, depth + 1, ty);
    }
    if ty == types::i32_type {
        if n.tag != core::Tag.scalar || n.op != core::Op.neg { return 0, false; }
        let a, known = constantF32Bits(units, m, definitions, n.a, budget, depth + 1, ty);
        let _, bits = squid_check_scalar_ops::foldU32(core::Op.sub, 0, a);
        return bits, known;
    }
    var op, left, right = constantF32Op(units, m, src, budget);
    if op == core::Op.none { return 0, false; }
    var operand = types::f32_type;
    if op == core::Op.numeric_convert {
        if m.typeOf(left) == types::i32_type { op = core::Op.convert_i32_f32; }
        else if m.typeOf(left) == types::u32_type { op = core::Op.convert_u32_f32; }
        else { return 0, false; }
    }
    if op == core::Op.from_bits || op == core::Op.convert_u32_f32 { operand = types::u32_type; }
    if op == core::Op.convert_i32_f32 { operand = types::i32_type; }
    let a, known = constantF32Bits(units, m, definitions, left, budget, depth + 1, operand);
    if !known { return 0, false; }
    var b: u32 = 0;
    if right != 0 {
        let bits, ok = constantF32Bits(units, m, definitions, right, budget, depth + 1);
        if !ok { return 0, false; }
        b = bits;
    }
    // Prelude min/max select the second operand on ties and unordered inputs.
    if op == core::Op.less || op == core::Op.greater {
        let x = squid_native::f32_from_bits(a);
        let y = squid_native::f32_from_bits(b);
        if (op == core::Op.less && x < y) || (op == core::Op.greater && x > y) { return a, true; }
        return b, true;
    }
    return squid_check_scalar_ops::foldF32(op, a, b);
}

fn verifyConstructInvariants(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32, facts: const Fact[:], may_resize: bool) -> i32 {
    let n = m.node(id);
    let ctor = m.constructor(n.a);
    let nom = m.nominal(ctor.nominal);
    var identity = nom.identity;
    if identity.unit == 0 { identity.unit = m.unit; }
    let def_u, def_nom = findNominalDefByIdentity(units, identity);
    if def_u == 0 { return 1; }
    let du .= units[def_u - 1];
    var has_any = false;
    for inv in du.invariants {
        if inv.nominal_index == def_nom && inv.ctor_tag == ctor.tag { has_any = true; break; }
    }
    if !has_any { return 1; }
    var small: u32[64] = [0; 64];
    var wide: u32[>..<] = [];
    let declared = du.constructor(du.nominalConstructors(def_nom)[ctor.tag]);
    let width = du.types.node(declared.payload).b;
    if width > small.len { wide.resize(width, 0); }
    let slot_nodes = if width > small.len { wide[..] } else { small[..] };
    if n.b != 0 {
        let bn = m.node(n.b);
        if bn.tag == core::Tag.record {
            let m_rec = m.types.node(m.typeOf(n.b));
            let ch = m.children(n.b);
            let dests = m.recordDestinations(n.b);
            for at in 0..ch.len {
                if dests[at] >= m_rec.b { continue; }
                let sp = m.fieldSpelling(m.types.recordField(m_rec, dests[at]).name);
                if !sp.present { continue; }
                let ds = defSlotFromSpelling(du, def_nom, ctor.tag, sp.value);
                if ds < slot_nodes.len { slot_nodes[ds] = ch[at]; }
            }
        } else if bn.tag == core::Tag.product {
            let m_rec = m.types.node(ctor.payload);
            let ch = m.children(n.b);
            if m_rec.tag == types::Tag.record && ch.len == (m_rec.b as i64) {
                for at in 0..ch.len {
                    let sp = m.fieldSpelling(m.types.recordField(m_rec, at as u32).name);
                    if !sp.present { continue; }
                    let ds = defSlotFromSpelling(du, def_nom, ctor.tag, sp.value);
                    if ds < slot_nodes.len { slot_nodes[ds] = ch[at]; }
                }
            }
        } else if bn.ty == types::f32_type && width == 1 { slot_nodes[0] = n.b; }
        // Any other payload is a whole record, whose fields are unknown here.
    }
    var all_proven: i32 = 1;
    for inv in du.invariants {
        if inv.nominal_index != def_nom || inv.ctor_tag != ctor.tag { continue; }
        if core::isFloatInvariant(inv) {
            var budget: i64 = 256;
            let bits, known = constantF32Bits(units, m, definitions, slot_nodes[inv.lhs_slot], budget);
            if known && !core::floatInvariantHolds(inv, bits) { return -1; }
            // Only the direct backend can discharge a float check.
            all_proven = 0;
            continue;
        }
        // Resizing can invalidate length facts, but never a float literal.
        if may_resize { all_proven = 0; continue; }
        let st = proveInvariantAtom(units, m, definitions, inv, slot_nodes[..], facts);
        if st < 0 { return -1; }
        if st == 0 { all_proven = 0; }
    }
    return all_proven;
}

fn declaredMemberRange(units: const Module[:], m: const Module&, record: u32, fields: const FieldRef[:]) -> Interval {
    var ty = record;
    for field in fields {
        if ty == 0 { break; }
        ty = declaredMemberType(m, ty, fieldName(units, field));
    }
    if ty != 0 {
        let fixed, known = literalLengthFromType(m, ty);
        if known { return Interval {fixed, fixed}; }
        let minimum = storage::minLengthOf(m.types, ty);
        if minimum.present { return Interval {minimum.value, 0xffffffff}; }
    }
    return Interval {0, 0xffffffff};
}

recursive fn memberMinimum(units: const Module[:], m: const Module&, definitions: const u32[:], arg: u32, fields: const FieldRef[:], facts: const Fact[:], budget: i64&) -> Interval {
    var bound = declaredMemberRange(units, m, m.typeOf(arg), fields);
    if bound.lo == bound.hi { return bound; }
    let minimum = bound.lo;
    bound = fieldLengthRange(units, m, definitions, arg, fields, facts, budget);
    if minimum > bound.lo && minimum <= bound.hi { bound.lo = minimum; }
    let b = local(m, arg);
    if b == 0 || lastOwnerInvalidation(m, definitions, b, facts) >= 0 { return bound; }
    var i = facts.len;
    while i != 0 && budget > 0 {
        i--;
        let f = facts[i];
        if f.comparison == core::Op.none { continue; }
        for left in [true, false] {
            let term = if left { f.left } else { f.right };
            let target = lengthTargetNode(units, m, origin(m, definitions, term));
            let path = extractOwnerPath(m, definitions, target);
            // The caller may have reached this binding through a helper
            // that changed a sibling. A computed member can depend on it.
            if path.open_fields || !matchesFields(units, m, path, fields) { continue; }
            var selected = path;
            selected.binding = b;
            if !sameOwnerPath(m, definitions, selected, path) { continue; }
            let other = if left { f.right } else { f.left };
            let value = numberRangeImpl(units, m, definitions, other, facts[..i], ArgumentRanges {}, budget);
            bound = constrainInterval(bound, value, if left { f.comparison } else { reversedComparison(f.comparison) });
        }
    }
    return bound;
}

// A caller can pass a new version of its record through several helpers.
// Only forward a field requirement if the return summary identifies the
// same named field of one parameter on every path.
fn forwardedRecord(units: const Module[:], m: const Module&, definitions: const u32[:], facts: const Fact[:], caller: u32, arg: u32, selection: LengthSelection) -> u32 {
    let b = local(m, arg);
    if lastOwnerInvalidation(m, definitions, b, facts) >= 0 { return 0; }
    let body .= m.body(caller);
    if !body || !body.is_function { return 0; }
    let parameters = m.bodyParameters(body);
    if findParamOrdinal(parameters, b) >= 0 { return b; }
    if b != 0 && definitions[b] == 0 && m.binding(b).initializer != 0 { return 0; }
    var params: u32[>..] = [];
    for p in parameters { params.push(p.binding); }
    let summary = summarizeExprLen(units, m, params[..], body.root, arg, 0, selection);
    if summary.kind != 4 || summary.param_idx >= params.len { return 0; }
    return params[summary.param_idx];
}

fn checkOneRequirement(pass: ProofPass&, units: const Module[:], m: const Module&, definitions: const u32[:], id: u32, reference: bool, ni: i64, facts: const Fact[:]) -> Failure {
    var need = pass.needs[ni];
    if !reference && need.parameter >= m.children(id).len { return Failure {node: id, ..}; }
    let arg = if reference { id } else { m.children(id)[need.parameter] };
    if need.scalar_position {
        if reference || need.indices >= m.children(id).len { return Failure {node: id, ..}; }
        let position = m.children(id)[need.indices];
        // A helper that reads one item has exactly the same precondition
        // as writing xs[i] in the caller, including range and path facts.
        if need.count == 1 && elementAccess(units, m, definitions, id, arg, position, facts).node == 0 { return Failure {..}; }
        if provenSimdChunk(units, m, definitions, arg, position, need.count, facts) { return Failure {..}; }
        let owner = local(m, arg);
        if lastOwnerInvalidation(m, definitions, owner, facts) < 0 &&
            requireIndices(pass, m, owner, local(m, position), need) { return Failure {..}; }
        return Failure {node: position, width: need.count, source: need.source, source_unit: need.source_unit, ..};
    }
    if need.stride != 0 {
        if reference || need.indices >= m.children(id).len { return Failure {node: id, ..}; }
        let list = m.children(id)[need.indices];
        let owner = local(m, arg);
        let indices = local(m, list);
        if lastOwnerInvalidation(m, definitions, owner, facts) < 0 &&
            (validatedIndices(units, m, definitions, arg, indices, need.stride, facts) ||
             requireIndices(pass, m, owner, indices, need)) { return Failure {..}; }
        return Failure {node: list, source: need.source, source_unit: need.source_unit,
            table_argument: need.parameter + 1, row_width: need.stride, ..};
    }
    var budget: i64 = 192;
    var range = Interval {0, 0xffffffff};
    // A function reference can be invoked with any value allowed by
    // its signature. It never inherits a guard from a particular call.
    if reference || need.declared_only {
        let signature = if reference { m.typeOf(id) } else { m.call(id).callee_type };
        let ty = instantiatedParameter(m, signature, need.parameter);
        range = declaredMemberRange(units, m, ty, need.fields.items[need.fields.start..]);
        if range.lo >= need.count || requireDeclaredMinimum(pass, m, ty, need) { return Failure {..}; }
    } else {
        var current = arg;
        var path = OwnerPath {..};
        while need.fields.start < need.fields.items.len {
            let fields = need.fields.items[need.fields.start..];
            range = memberMinimum(units, m, definitions, current, fields, facts, budget);
            if range.lo >= need.count || range.hi < need.count { break; }
            // A literal or replacement starts a new proof at the assigned
            // value. Continue with the remaining suffix.
            if lastOwnerInvalidation(m, definitions, local(m, current), facts) >= 0 { break; }
            let _, value, used = fieldSource(units, m, origin(m, definitions, current), fields);
            if value == 0 {
                path = extractOwnerPath(m, definitions, current);
                if path.field1 == 0 {
                    let owner = forwardedRecord(units, m, definitions, facts, pass.caller, current, LengthSelection {fields: fields, ..});
                    if owner != 0 { path.binding = owner; }
                }
                break;
            }
            current = value;
            need.fields.start += used;
        }
        if need.fields.start == need.fields.items.len {
            range = lengthRange(units, m, definitions, current, facts, budget);
            path = extractOwnerPath(m, definitions, current);
        }
        if range.lo >= need.count { return Failure {..}; }
        if range.hi >= need.count && requireMinimum(pass, m, definitions, path, facts, need) { return Failure {..}; }
        if path.binding == 0 && range.hi >= need.count && requireDeclaredMinimum(pass, m, m.typeOf(current), need) { return Failure {..}; }
    }
    return Failure {
        node: arg, impossible: range.hi < need.count, minimum: need.count,
        source: need.source, source_unit: need.source_unit,
        fields: pass.needs[ni].fields, declared_only: need.declared_only,
        callback_parameter: if reference { need.parameter + 1 } else { 0 }, ..};
}

fn checkRequirements(pass: ProofPass&, units: const Module[:], m: const Module&, definitions: const u32[:], id: u32, facts: const Fact[:]) -> Failure {
    let reference = m.node(id).tag == core::Tag.reference;
    let ref = if reference { m.reference(id) } else { m.call(id).target };
    let target = referenceTarget(units, m, ref);
    let repeated = pass.visited[id];
    pass.visited[id] = true;
    var at = firstNeed(pass, target);
    while at >= pass.start {
        let ni = at;
        at = pass.needs[ni].previous;
        if ni >= pass.end || pass.needs[ni].failed { continue; }
        if !repeated { pass.needs[ni].seen++; }
        let saved_req = pass.active_requirement;
        pass.active_requirement = ni;
        let failed = checkOneRequirement(pass, units, m, definitions, id, reference, ni, facts);
        pass.active_requirement = saved_req;
        if failed.node != 0 {
            if pass.opportunistic {
                pass.needs[ni].failed = true;
                continue;
            }
            return failed;
        }
    }
    return Failure {..};
}

fn unproven(need: Requirement) -> Failure {
    return Failure {node: need.source, unit: need.source_unit, ..};
}

// A requirement can remain on a generic signature until instantiation.
// Check the parameter of the current function, not the original access:
// forwarding can specialize a generic record or wrap it in another record.
// An unrelated type parameter (including the element type of #[a]) cannot
// supply the missing length.
fn generalizesMinimum(units: const Module[:], need: Requirement) -> bool {
    if need.stride != 0 || need.scalar_position { return false; }
    let m .= units[need.function.unit - 1];
    let body .= m.body(need.function.binding);
    if !body || body.scheme.variables.len == 0 { return false; }
    let variables = m.types.list(body.scheme.variables);
    var ty = withoutUsage(m, m.bodyParameters(body)[need.parameter].ty);
    for field in need.fields.items[need.fields.start..] {
        if findParamIndex(variables, ty) >= 0 { return true; }
        let member = declaredMemberType(m, ty, fieldName(units, field));
        if member == 0 { return false; }
        ty = withoutUsage(m, member);
    }
    return findParamIndex(variables, ty) >= 0;
}

// Implicit dispatch and host entries have no explicit signature to
// check at the use. They still require a local proof.
fn indirectUse(units: const Module[:], m: const Module&, target: BindingRef, pass: ProofPass&) -> Failure {
    if target.binding != 0 {
        let resolved = referenceTarget(units, m, target);
        var at = firstNeed(pass, resolved);
        while at >= pass.start {
            if at < pass.end {
                if pass.opportunistic { pass.needs[at].failed = true; }
                else { return unproven(pass.needs[at]); }
            }
            at = pass.needs[at].previous;
        }
    }
    return Failure {..};
}

fn checkUses(units: const Module[:], m: const Module&, pass: ProofPass&) -> Failure, bool {
    for method in m.associated {
        let failed = indirectUse(units, m, method.target, pass);
        if failed.node != 0 { return failed, false; }
    }
    for member in m.implementation_members {
        let failed = indirectUse(units, m, BindingRef {member.target.unit, member.target.binding}, pass);
        if failed.node != 0 { return failed, false; }
    }
    for kernel in m.kernels {
        for target in [kernel.prepare_target, kernel.run_target] {
            let failed = indirectUse(units, m, target, pass);
            if failed.node != 0 { return failed, false; }
        }
    }
    for process in m.processes {
        for target in [process.init_target, process.step_target] {
            let failed = indirectUse(units, m, target, pass);
            if failed.node != 0 { return failed, false; }
        }
    }
    var active = false;
    for node, id in m.nodes {
        if node.tag == core::Tag.reference || node.tag == core::Tag.call {
            let ref = if node.tag == core::Tag.reference { m.reference(id as u32) } else { m.call(id as u32).target };
            let target = referenceTarget(units, m, ref);
            var at = firstNeed(pass, target);
            while at >= pass.start {
                if at < pass.end && !pass.needs[at].failed { pass.needs[at].uses++; active = true; }
                at = pass.needs[at].previous;
            }
        }
    }
    return Failure {..}, active;
}

// Use the same Core operands as the failed proof. Only render short,
// single-line spans from the failing unit, never a caller's source file.
fn operand(m: const Module&, source: const u8[:], id: u32, fallback: const u8[:]) -> const u8[:] {
    let span = m.span(id);
    return excerpt(source, span.start, span.end, fallback);
}

fn excerpt(source: const u8[:], start: u32, end: u32, fallback: const u8[:]) -> const u8[:] {
    if end <= start || end > source.len || end - start > 80 { return fallback; }
    let text = source[start..end];
    for c in text { if c < 32 || c == 127 { return fallback; } }
    return text;
}

fn explainFailure(m: const Module&, failure: Failure, source: const u8[:], out: u8[>..]&) {
    let id = failure.node;
    let n = m.node(id);
    if failure.minimum != 0 || failure.table_argument != 0 {
        out.append(" The argument here is `");
        out.append(operand(m, source, id, "the supplied value"));
        out.append("`.");
        return;
    }
    if failure.width != 0 {
        out.append(" The starting position `");
        out.append(operand(m, source, id, "index"));
        out.append("` must leave room for ");
        squid_direct_function::appendU32Dec(out, failure.width);
        if failure.width == 1 { out.append(" element."); }
        else { out.append(" elements."); }
        return;
    }
    var index: u32 = 0;
    var start: u32 = 0;
    var end: u32 = 0;
    if n.tag == Tag.update {
        let steps = m.updateSelectors(id);
        if failure.selector >= steps.len || steps[failure.selector].kind != core::UpdateKind.index { return; }
        index = steps[failure.selector].index;
        // A synthesized root spans the whole assignment. Stop at this
        // selector's bracket so earlier indices are part of the receiver.
        start = m.span(id).start;
        end = m.span(index).start;
        if end <= source.len {
            while end > start && source[end - 1] == ' ' { end--; }
            if end > start && source[end - 1] == '[' { end--; }
            else { end = start; }
        }
    } else if n.tag == Tag.storage || n.tag == Tag.array_op {
        let args = m.children(id);
        if args.len < 2 { return; }
        if n.tag == Tag.storage {
            let op, error = ops::opFromCode(n.c);
            if error == err::Error.none && op == ops::Op.view && args.len >= 3 {
                let end = operand(m, source, args[2], "end");
                out.append(" Required slice bound `");
                if !failure.ordered {
                    out.append(operand(m, source, args[1], "start"));
                    out.append(" <= ");
                }
                out.append(end);
                if !failure.end_bounded {
                    out.append(" <= ");
                    out.append(operand(m, source, args[0], "collection"));
                    out.append(".length");
                }
                out.append("`.");
                return;
            }
        }
        start = m.span(args[0]).start;
        end = m.span(args[0]).end;
        index = args[1];
    } else { return; }
    out.append(" Required bound `");
    out.append(operand(m, source, index, "index"));
    out.append(" < ");
    out.append(excerpt(source, start, end, "collection"));
    out.append(".length`.");
}

fn describeFailure(units: const Module[:], failure: Failure, origin_path: const u8[:], message: u8[>..]&, source: const u8[:] = []) {
    describeRequirement(units, failure, origin_path, message);
    if explain_proofs {
        if message.len != 0 && message[message.len - 1] != '.' { message.push('.'); }
        explainFailure(units[failure.unit - 1], failure, source, message);
    }
}

fn describeRequirement(units: const Module[:], failure: Failure, origin_path: const u8[:], message: u8[>..]&) {
    if failure.table_argument != 0 {
        message.append("Check that every index in this argument is below the length of argument ");
        squid_direct_function::appendU32Dec(message, failure.table_argument);
        if failure.row_width != 1 {
            message.append(" divided by ");
            squid_direct_function::appendU32Dec(message, failure.row_width);
        }
        message.append(" before calling this function.");
        return;
    }
    if failure.minimum == 0 {
        if failure.impossible && units[failure.unit - 1].node(failure.node).tag == core::Tag.construct {
            message.append("Constructor violates a representation invariant");
            return;
        }
        if failure.impossible { message.append("Index is outside the collection's bounds"); }
        else { message.append("Indexed access needs a bounds proof. Use a bounds guard, a range ending at the collection length, or a fallible accessor."); }
        return;
    }
    if failure.callback_parameter != 0 {
        message.append("Callback parameter ");
        squid_direct_function::appendU32Dec(message, failure.callback_parameter);
    } else { message.append("This argument"); }
    if failure.fields.start != failure.fields.items.len {
        message.append("'s field `");
        for field, i in failure.fields.items[failure.fields.start..] {
            if i != 0 { message.append("."); }
            message.append(fieldName(units, field));
        }
        message.append("`");
    }
    message.append(" needs at least ");
    squid_direct_function::appendU32Dec(message, failure.minimum);
    if failure.minimum == 1 { message.append(" element"); } else { message.append(" elements"); }
    message.append(" for the indexed access in ");
    message.append(origin_path);
    message.append(" at byte ");
    squid_direct_function::appendU32Dec(message, units[failure.source_unit - 1].span(failure.source).start);
    if failure.impossible { message.append(". The argument is too short."); }
    else if failure.callback_parameter != 0 { message.append(". The callback signature must guarantee this length."); }
    else if failure.declared_only { message.append(". A replacement can change the length. Give the field a minimum length in its type."); }
    else { message.append(". Check the length before calling."); }
}

// Strict proofs can follow a constant into a different unit. Record the
// defining unit, even on a failed inference or a speculative path. Every
// read of a constant payload that can be F32 must go through literalWord.
// The project server checks the other Core fields and all non-F32 words.
var strict_inputs: u32[>..<] = [];
var recording_inputs = false;
let reads_f32: u32 = 1;
let skipped_unit: u32 = 2;

inline fn literalWord(m: const Module&, n: core::Node) -> u32 {
    if recording_inputs && n.ty == types::f32_type { strict_inputs[m.unit - 1] |= reads_f32; }
    return n.a;
}

fn check(units: const Module[:], skip: const bool[:], track: bool = false) -> Failure, err::Error {
    squid_direct_proven::reset();
    if track {
        strict_inputs.clear();
        for _, i in units { strict_inputs.push(if skip.len != 0 && skip[i] { skipped_unit } else { 0 }); }
    }
    recording_inputs = track;
    let failure, error = checkProject(units, skip);
    recording_inputs = false;
    // Marks from the first pass are conditional until all callers pass.
    if failure.node != 0 || error != err::Error.none { squid_direct_proven::reset(); }
    return failure, error;
}

// A scalar application can have no initial access obligations. Check the
// current Core on every revision. An unknown tag, indirect invocation or
// call outside the inspected application keeps the full strict pass.
fn scalarProject(units: const Module[:], skip: const bool[:]) -> bool {
    for m, i in units {
        if skip.len != 0 && skip[i] { continue; }
        for n, id in m.nodes {
            match n.tag {
                invalid, constant, reference, scalar, logical, if_value, if_stmt,
                block_, suite, bind, return_ => {},
                call => {
                    let target = referenceTarget(units, m, m.call(id as u32).target);
                    if target.binding == 0 || target.unit == 0 || target.unit > units.len ||
                        (skip.len != 0 && skip[target.unit - 1]) { return false; }
                },
                _ => { return false; },
            }
        }
    }
    return true;
}

fn indexCandidates(m: const Module&) -> u32 {
    var count: u32 = 0;
    for n, id in m.nodes {
        if n.tag == core::Tag.array_op {
            let op = m.arrayOperation(id as u32);
            if op == collections::Op.get || op == collections::Op.set || op == collections::Op.slice || simdOpLaneCount(op) != 0 { count += 1; }
        } else if n.tag == core::Tag.storage {
            let op, e = ops::opFromCode(n.c);
            if e == err::Error.none && (op == ops::Op.read || op == ops::Op.at || op == ops::Op.link || op == ops::Op.view || op == ops::Op.suffix_view || op == ops::Op.index || op == ops::Op.swap || op == ops::Op.replace_at) { count += 1; }
        } else if n.tag == core::Tag.update || n.tag == core::Tag.construct { count += 1; }
        else if n.tag == core::Tag.apply && m.node(n.a).tag == core::Tag.project { count += 1; }
    }
    return count;
}

// Large projects keep a bounded set of independent local proofs. Never
// infer caller requirements without the complete use inventory.
fn opportunistic(units: const Module[:], skip: const bool[:], workers: i64, prior: const PriorProofs = PriorProofs {..}) -> bool {
    squid_direct_proven::reset();
    unit_kinds.clear();
    reused_units = 0;
    var work: i64 = 0;
    var total: i64 = 0;
    var candidates: u32 = 0;
    for m, i in units {
        total += m.nodes.len;
        if !skip[i] { work += m.nodes.len; }
    }
    // Charge for module traversal without imposing a cliff on large projects.
    let limited = work > 8192 || total + 16 * units.len > 65536;
    var rejected = false;
    var lanes: u32 = 1;
    if !limited {
        for m, i in units {
            if !skip[i] { candidates += indexCandidates(m); }
        }
        if candidates > 0 {
            let failure, error = checkProject(units, skip, true, true);
            if error != err::Error.none || failure.node != 0 {
                squid_direct_proven::reset();
                rejected = true;
                let local_failure, local_error = checkProject(units, skip, true, false);
                if local_error != err::Error.none || local_failure.node != 0 { squid_direct_proven::reset(); }
            }
        }
    } else {
        // Large projects run local per-unit proofs (`caller_facts = false`) across
        // each unit independently, keeping total traversal bounded without a 512-node cliff.
        let found, processes = proveUnits(units, skip, workers, prior);
        candidates = found;
        lanes = processes;
    }
    var published: u32 = 0;
    for bit in squid_direct_proven::bits { if bit != 0 { published += 1; } }
    if squid_direct_writer::reportAllocEnabled() {
        var line: u8[>..] = [];
        line.append("index-proof: candidates="); squid_direct_function::appendU32Dec(line, candidates);
        line.append(" published="); squid_direct_function::appendU32Dec(line, published);
        line.append(" caller_rollback="); line.append(if rejected { "1" } else { "0" });
        line.append(" budget="); line.append(if limited { "1" } else { "0" });
        line.append(" workers="); squid_direct_function::appendU32Dec(line, lanes);
        line.push('\n'); squid_direct_writer::emitAllocReport(line[..]);
    }
    return published != 0;
}

fn checkProject(units: const Module[:], skip: const bool[:], opportunistic_mode: bool = false, caller_facts: bool = true, selected: const bool[:] = default<const bool[:]>()) -> Failure, err::Error {
    var needs: Requirement[>..<] = [];
    var heads = dictionary<BindingRef, i64>{};
    var visited: bool[>..<] = [];
    let scalar_only = !opportunistic_mode && scalarProject(units, skip);
    var changes: Fact[>..<] = [];
    var observed: u32[>..<] = [];
    var speculative_reqs: i64[>..<] = [];
    var speculative_sites: SpeculativeSite[>..<] = [];
    var dep_edges: ReqEdge[>..<] = [];
    var pass = ProofPass {changes: changes, observed: observed, speculative_reqs: speculative_reqs,
        speculative_sites: speculative_sites, dep_edges: dep_edges, opportunistic: opportunistic_mode,
        caller_facts: caller_facts, units: units, needs: needs, heads: heads, visited: visited, ..};
    while true {
        for m, i in units {
            if selected.len != 0 && !selected[i] { continue; }
            if pass.end != 0 {
                let failed, active = checkUses(units, m, pass);
                if failed.node != 0 { return failed, err::Error.none; }
                if !active { continue; }
                // Compare visited call and reference nodes against the whole
                // module inventory, including uses outside the body walk.
                visited.resize(0, false);
                visited.resize(m.nodes.len, false);
            }
            if skip.len != 0 && skip[i] {
                // Library bodies keep dynamic checks by default. Counting
                // passes have a self-contained proof with no caller needs.
                if pass.end == 0 && hasCountingPass(m) {
                    var definitions: u32[>..<] = [];
                    bindingDefinitions(m, definitions);
                    squid_direct_proven::beginUnit(m.unit, m.nodes.len as u32);
                    proveHistogramWrites(units, m, definitions[..]);
                }
                continue;
            }
            if scalar_only { continue; }
            var failed, error = checkUnit(units, m, pass);
            if error != err::Error.none || failed.node != 0 {
                failed.unit = m.unit;
                return failed, error;
            }
        }
        for &need in needs[pass.start..pass.end] {
            if need.failed { continue; }
            // Even a generic requirement must be checked at every actual use.
            if need.seen != need.uses || (need.uses == 0 && (pass.opportunistic || !generalizesMinimum(units, need))) {
                if pass.opportunistic { need.failed = true; }
                else { return unproven(need), err::Error.none; }
            }
        }
        if pass.end == needs.len {
            if pass.opportunistic && pass.caller_facts {
                // Propagate failures back along requirement forwarding edges.
                while true {
                    var changed = false;
                    for edge in dep_edges {
                        if needs[edge.child].failed && !needs[edge.parent].failed {
                            needs[edge.parent].failed = true;
                            changed = true;
                        }
                    }
                    if !changed { break; }
                }
                // Commit only speculative sites whose requirements all succeeded.
                for site in speculative_sites {
                    var all_ok = true;
                    for ri in site.req_start..site.req_end {
                        if needs[speculative_reqs[ri]].failed { all_ok = false; break; }
                    }
                    if all_ok { squid_direct_proven::markProven(site.unit, site.node); }
                }
                for m, i in units {
                    if (selected.len != 0 && !selected[i]) || (skip.len != 0 && skip[i]) { continue; }
                    propagateForwardedGetters(units, m);
                }
            }
            return Failure {..}, err::Error.none;
        }
        pass.start = pass.end;
        pass.end = needs.len;
    }
}

// A validator's result is a fact about its arguments on normal return.
// Keep parameter positions here. Core node ids belong to one module only.
struct Validation {
    elements: bool = false,
    predicate: i64 = -1,
    truth: bool = true,
    collection: i64 = -1,
    count: i64 = -1,
    start: i64 = -1,
    field_unit: u32 = 0,
    start_field: u32 = 0,
    count_field: u32 = 0,
}

enum Outcome { normal, yes, no }

// An empty live path establishes nothing. A path that traps, or that
// returns the other Boolean result, does not participate in a join.
struct Guarantees {
    live: bool = true,
    items: Validation[8] = [Validation {}; 8],
    len: i64 = 0,
}

fn containsValidation(path: const Guarantees&, item: Validation) -> bool {
    for old in path.items[..path.len] {
        if old.elements == item.elements && old.predicate == item.predicate && old.truth == item.truth &&
            old.collection == item.collection && old.count == item.count && old.start == item.start &&
            old.field_unit == item.field_unit && old.start_field == item.start_field && old.count_field == item.count_field { return true; }
    }
    return false;
}

fn establish(path: Guarantees&, item: Validation) {
    if path.len == path.items.len || containsValidation(path, item) { return; }
    path.items[path.len] = item;
    path.len++;
}

fn joinValidations(common: Guarantees&, path: const Guarantees&) {
    if !path.live { return; }
    if !common.live { common = path; return; }
    var kept: i64 = 0;
    for i in 0..common.len {
        let item = common.items[i];
        if containsValidation(path, item) { common.items[kept] = item; kept++; }
    }
    common.len = kept;
}

// Only skip setup and evaluate guards whose operands cannot leave the
// function midway through evaluation. Unknown control flow stops the scan.
recursive fn simpleOperand(m: const Module&, id: u32, budget: i64&, depth: u32 = 0) -> bool {
    if id == 0 { return true; }
    if depth > 12 || budget <= 0 { return false; }
    budget--;
    let n = m.node(id);
    match n.tag {
        reference, constant => { return true; },
        project => { return simpleOperand(m, n.a, budget, depth + 1); },
        scalar, logical, associated, apply => {
            return simpleOperand(m, n.a, budget, depth + 1) && simpleOperand(m, n.b, budget, depth + 1);
        },
        call, storage, array_op, product, record, array => {
            for arg in m.children(id) {
                if !simpleOperand(m, arg, budget, depth + 1) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}

// Use the original SSA value of a let-bound condition or length. Stop at
// parameters, joins, and nontrivial control flow.
fn validationSource(m: const Module&, id: u32) -> u32 {
    var source = id;
    for _ in 0..8 {
        let b = local(m, source);
        if b == 0 { break; }
        let init = m.binding(b).initializer;
        if init == 0 { break; }
        source = init;
    }
    return source;
}

// A slice descriptor may supply one or both bounds. Only structural
// fields of an argument qualify, never a method with the same spelling.
fn boundParameter(m: const Module&, params: const core::Parameter[:], id: u32) -> i64, u32 {
    let source = validationSource(m, id);
    let n = m.node(source);
    if n.tag == core::Tag.project && m.projectionVariants(n.b).len != 0 {
        let field = projectionFieldSymbol(m, n.b);
        if field != 0 { return findParamOrdinal(params, local(m, n.a)), field; }
    }
    return findParamOrdinal(params, local(m, source)), 0;
}

// Facts use node ids in the caller. Reuse an existing projection of
// the same argument version, translating field symbols across modules.
fn boundArgument(units: const Module[:], m: const Module&, arg: u32, unit: u32, field: u32) -> u32 {
    if field == 0 { return arg; }
    let binding = local(m, arg);
    let name = units[unit - 1].fieldSpelling(field);
    if binding == 0 || !name.present { return 0; }
    for node, i in m.nodes {
        if node.tag != core::Tag.project || local(m, node.a) != binding || m.projectionVariants(node.b).len == 0 { continue; }
        let spelling = m.fieldSpelling(projectionFieldSymbol(m, node.b));
        if spelling.present && spelling.value == name.value { return i as u32; }
    }
    return 0;
}

recursive fn assumeValidation(units: const Module[:], m: const Module&, params: const core::Parameter[:],
    condition: u32, truth: bool, path: Guarantees&, budget: i64&, depth: u32) {
    if condition == 0 || depth >= 24 || budget <= 0 { return; }
    budget--;
    let id = validationSource(m, condition);
    let n = m.node(id);
    if n.tag == core::Tag.constant && m.types.node(m.typeOf(id)).tag == types::Tag.boolean {
        if (n.a != 0) != truth { path.live = false; }
        return;
    }
    let inner, negated = isBoolNotCall(units, m, id);
    if negated {
        assumeValidation(units, m, params, inner, !truth, path, budget, depth + 1);
        return;
    }
    if n.tag == core::Tag.logical {
        if (truth && n.op == core::Op.and_) || (!truth && n.op == core::Op.or_) {
            let checked = parameterSpan(units, m, params, id, truth);
            if checked.collection >= 0 { establish(path, checked); }
            assumeValidation(units, m, params, n.a, truth, path, budget, depth + 1);
            assumeValidation(units, m, params, n.b, truth, path, budget, depth + 1);
        }
        return;
    }
    let predicate = findParamOrdinal(params, local(m, id));
    if predicate >= 0 {
        establish(path, Validation {predicate: predicate, truth: truth, ..});
        return;
    }
    if truth {
        let span = sliceGuard(units, m, id);
        if span.span_owner != 0 {
            let collection = findParamOrdinal(params, span.span_owner);
            let start, start_field = boundParameter(m, params, span.span_start);
            let count, count_field = boundParameter(m, params, span.span_len);
            if collection >= 0 && start >= 0 && count >= 0 {
                let unit = if start_field != 0 || count_field != 0 { m.unit } else { 0 };
                establish(path, Validation {collection: collection, start: start, count: count,
                    field_unit: unit, start_field: start_field, count_field: count_field, ..});
            }
            return;
        }
    }
    if n.tag == core::Tag.call {
        inheritValidations(units, m, params, id, if truth { Outcome.yes } else { Outcome.no }, path, budget, depth + 1);
        return;
    }
    let fact = guardFact(units, m, [], id, truth);
    if fact.comparison != core::Op.equal || m.typeOf(fact.left) != types::u32_type { return; }
    for left in [true, false] {
        let length = if left { fact.left } else { fact.right };
        let other = if left { fact.right } else { fact.left };
        let collection = findParamOrdinal(params, lengthOwner(units, m, validationSource(m, length)));
        let count = findParamOrdinal(params, validationBinding(m, other));
        if collection >= 0 && count >= 0 {
            establish(path, Validation {collection: collection, count: count, ..});
        }
    }
}

fn validationBinding(m: const Module&, id: u32) -> u32 {
    return local(m, validationSource(m, id));
}

recursive fn inheritValidations(units: const Module[:], m: const Module&, params: const core::Parameter[:],
    id: u32, outcome: Outcome, path: Guarantees&, budget: i64&, depth: u32) {
    let checks = validationForCall(units, m, id, outcome, budget, depth + 1);
    let args = m.call(id).arguments;
    for inner in checks.items[..checks.len] {
        if inner.predicate >= 0 {
            assumeValidation(units, m, params, args[inner.predicate], inner.truth, path, budget, depth + 1);
        } else {
            let collection = findParamOrdinal(params, validationBinding(m, fullViewReceiver(m, args[inner.collection])));
            let count = findParamOrdinal(params, validationBinding(m, args[inner.count]));
            let start = if inner.start >= 0 { findParamOrdinal(params, validationBinding(m, args[inner.start])) } else { -1 };
            if inner.start >= 0 && start < 0 { continue; }
            if collection >= 0 && count >= 0 {
                var mapped = inner;
                mapped.collection = collection;
                mapped.count = count;
                mapped.start = start;
                establish(path, mapped);
            }
        }
    }
}

fn singleStatement(m: const Module&, input: u32) -> u32 {
    var id = input;
    for _ in 0..4 {
        if id == 0 { return 0; }
        let tag = m.node(id).tag;
        if tag != core::Tag.suite && tag != core::Tag.block_ { return id; }
        let children = m.children(id);
        if children.len != 1 { return 0; }
        id = children[0];
    }
    return 0;
}

fn arrayConstructor(units: const Module[:], m: const Module&, id: u32, op: collections::Op) -> u32, u32 {
    let n = m.node(id);
    if n.tag == core::Tag.array_op && m.arrayOperation(id) == op {
        let args = m.children(id);
        if args.len == 2 { return args[0], args[1]; }
    } else if n.tag == core::Tag.call {
        let info = m.call(id);
        let args = info.arguments;
        if args.len != 2 { return 0, 0; }
        let target = referenceTarget(units, m, info.target);
        if target.binding == 0 { return 0, 0; }
        let defining .= units[target.unit - 1];
        let body .= defining.body(target.binding);
        if body && squid_direct_function::forwardsArrayOp(defining, body, op) { return args[0], args[1]; }
    }
    return 0, 0;
}

// An inline callback cannot escape the generator. A named function might
// also be invoked with arbitrary arguments, so it gets no range assumption.
fn generator(units: const Module[:], m: const Module&, id: u32) -> u32, u32 {
    let count, callback = arrayConstructor(units, m, id, collections::Op.generate);
    if callback == 0 || m.node(callback).tag != core::Tag.closure { return count, 0; }
    return count, callback;
}

// A one-expression generator returns either a position in its own range
// or a value from a previously bounded list. The inner read is checked
// separately when visiting the callback, including on composed gathers.
fn generatedLimit(units: const Module[:], m: const Module&, definitions: const u32[:],
    count: u32, callback: u32, facts: const Fact[:]) -> u32 {
    if callback == 0 { return 0; }
    let closure = m.closure(callback);
    var result = singleStatement(m, closure.body);
    if result == 0 { return 0; }
    if m.node(result).tag == core::Tag.return_ { result = m.node(result).a; }
    if result == 0 || m.typeOf(result) != types::u32_type { return 0; }
    let index = closure.parameter.binding;
    if index == 0 { return 0; }
    if local(m, result) == index { return count; }
    let n = m.node(result);
    // For every invocation i < count, so neither subtraction can wrap.
    if (n.tag == core::Tag.scalar || n.tag == core::Tag.associated) &&
        scalarOperator(units, m, n) == core::Op.sub && local(m, n.b) == index {
        let last = m.node(n.a);
        if (last.tag == core::Tag.scalar || last.tag == core::Tag.associated) &&
            scalarOperator(units, m, last) == core::Op.sub && sameTerm(units, m, definitions, last.a, count) {
            let one, known = sameConstU32(m, definitions, last.b);
            if known && one == 1 { return count; }
        }
    }
    // Require a straight chain such as a[b[i]]. An arbitrary index
    // expression could itself contain an early return from the callback.
    let source, position = elementRead(m, result);
    if source == 0 { return 0; }
    var cursor = position;
    for _ in 0..8 {
        if local(m, cursor) == index {
            for &fact in facts {
                if fact.element_source == source && fact.element_limit != 0 { return fact.element_limit; }
            }
            break;
        }
        let inner, next = elementRead(m, cursor);
        if inner == 0 { break; }
        cursor = next;
    }
    return 0;
}

// Without input facts the only recognized results are the forward
// and reverse positions. Their length and element limit coincide.
fn positionCount(units: const Module[:], m: const Module&, id: u32) -> u32 {
    let count, callback = generator(units, m, id);
    return generatedLimit(units, m, [], count, callback, []);
}

// A complete fill of the form out[i] := i is another way to generate
// indices. Requiring exactly one statement rules out skips and early exits.
// The allocation and loop must cover exactly the same interval.
// Verifies that a carried `#[U32]` binding in a range loop only appends
// the loop variable `idx_b` (via push/push_sized/push_front) or stays unchanged.
recursive fn onlyPushesLoopIndex(units: const Module[:], m: const Module&, iter_b: u32, cur_b: u32, idx_b: u32, depth: i64 = 0) -> bool {
    if cur_b == 0 || depth > 12 { return false; }
    if cur_b == iter_b { return true; }
    let init = m.binding(cur_b).initializer;
    if init != 0 {
        let vn = m.node(init);
        if vn.tag == core::Tag.reference {
            return onlyPushesLoopIndex(units, m, iter_b, local(m, init), idx_b, depth + 1);
        }
        var expr_id = init;
        var self_b: u32 = 0;
        var root_b: u32 = 0;
        if vn.tag == core::Tag.update && m.updateSelectors(init).len == 0 && m.updatePath(init).len == 0 {
            let uinfo = m.updateInfo(init);
            expr_id = uinfo.value;
            self_b = uinfo.self_binding;
            root_b = local(m, uinfo.root);
        }
        let en = m.node(expr_id);
        if en.tag == core::Tag.storage &&
            (en.c == ops::opCode(ops::Op.push) || en.c == ops::opCode(ops::Op.push_sized) || en.c == ops::opCode(ops::Op.push_front)) {
            let ch = m.children(expr_id);
            if ch.len >= 2 && local(m, ch[1]) == idx_b {
                let recv = local(m, ch[0]);
                let next_b = if self_b != 0 && recv == self_b { root_b } else { recv };
                return onlyPushesLoopIndex(units, m, iter_b, next_b, idx_b, depth + 1);
            }
        }
        if en.tag == core::Tag.call || en.tag == core::Tag.apply {
            var cargs: u32[8] = [0; 8];
            var cargc: i64 = 0;
            let target = collectionCallTarget(units, m, expr_id, cargs[..], cargc);
            if target.binding != 0 && cargc == 2 && fixedAppend(units, m, target, cargs[..cargc]) == 1 && local(m, cargs[1]) == idx_b {
                let recv = local(m, cargs[0]);
                let next_b = if self_b != 0 && recv == self_b { root_b } else { recv };
                return onlyPushesLoopIndex(units, m, iter_b, next_b, idx_b, depth + 1);
            }
        }
        return false;
    }
    for merge in m.merges {
        if merge.result == cur_b {
            return onlyPushesLoopIndex(units, m, iter_b, merge.then_binding, idx_b, depth + 1) &&
                onlyPushesLoopIndex(units, m, iter_b, merge.else_binding, idx_b, depth + 1);
        }
    }
    return false;
}

fn collectPushedRangeIndices(units: const Module[:], m: const Module&, id: u32, facts: Fact[>..<]&) {
    let loop_ = m.loopInfo(id);
    if loop_.kind != core::LoopKind.range || loop_.pattern == 0 || loop_.end == 0 { return; }
    let pattern = m.pattern(loop_.pattern);
    if pattern.tag != core::PatternTag.bind || pattern.a == 0 { return; }
    let idx_b = pattern.a;
    for carry, ordinal in m.loopCarries(id) {
        let elem = storage::readableElement(m.types, m.binding(carry.incoming).ty);
        if !elem.present || elem.value != types::u32_type { continue; }
        let inc_init = m.binding(carry.incoming).initializer;
        if inc_init == 0 { continue; }
        let inc_n = m.node(inc_init);
        let starts_empty = (inc_n.tag == core::Tag.array && inc_n.b == 0) ||
            (inc_n.tag == core::Tag.storage && inc_n.c == ops::opCode(ops::Op.with_capacity));
        if !starts_empty { continue; }
        if !onlyPushesLoopIndex(units, m, carry.iteration, carry.backedge, idx_b) { continue; }
        var breaks_ok = true;
        for bnode, bid in m.nodes {
            if bnode.tag != core::Tag.break_ || bnode.a != id { continue; }
            let vals = m.breakValues(bid as u32);
            if ordinal >= vals.len || !onlyPushesLoopIndex(units, m, carry.iteration, local(m, vals[ordinal]), idx_b) {
                breaks_ok = false;
                break;
            }
        }
        if breaks_ok {
            facts.push(Fact { owner: 0, index: 0, element_source: carry.outgoing, element_limit: loop_.end, .. });
        }
    }
}

fn filledIndices(units: const Module[:], m: const Module&, id: u32) -> u32, u32 {
    let loop_ = m.loopInfo(id);
    let carries = m.loopCarries(id);
    if loop_.kind != core::LoopKind.range || loop_.can_exit || loop_.pattern == 0 || carries.len != 1 { return 0, 0; }
    let pattern = m.pattern(loop_.pattern);
    if pattern.tag != core::PatternTag.bind || pattern.a == 0 { return 0, 0; }
    let first, known = sameConstU32(m, [], loop_.first);
    if !known || first != 0 { return 0, 0; }
    let carry = carries[0];
    let stmt = singleStatement(m, loop_.body);
    if stmt == 0 { return 0, 0; }
    let write = m.node(stmt);
    if write.tag != core::Tag.bind || write.a != carry.backedge || m.node(write.b).tag != core::Tag.update { return 0, 0; }
    let path = m.updateSelectors(write.b);
    if path.len != 1 || path[0].kind != core::UpdateKind.index || local(m, path[0].index) != pattern.a { return 0, 0; }
    let update = m.updateInfo(write.b);
    if local(m, update.root) != carry.iteration || local(m, update.value) != pattern.a { return 0, 0; }
    let init = m.binding(carry.incoming).initializer;
    if init == 0 { return 0, 0; }
    let length = ownerExactLengthNode(units, m, [], init);
    if !sameTerm(units, m, [], length, loop_.end) { return 0, 0; }
    return carry.outgoing, loop_.end;
}

// Histogram scatter needs every position exactly once. Accept a direct
// position generator or a complete identity fill. In particular a list
// of zeroes and a filtered traversal are not permutations.
fn returnedPermutationLimit(units: const Module[:], m: const Module&, id: u32, budget: i64&, depth: u32) -> u32 {
    if depth >= 16 || budget <= 0 || m.node(id).tag != core::Tag.call { return 0; }
    let call = m.call(id);
    let target = referenceTarget(units, m, call.target);
    if target.binding == 0 { return 0; }
    let def .= units[target.unit - 1];
    let body .= def.body(target.binding);
    if !body || !body.is_function || body.runtime { return 0; }
    let root = squid_direct_function::scratchReturned(def, body.root);
    if root == 0 { return 0; }
    var count: u32 = 0;
    let n = def.node(root);
    if n.tag == core::Tag.block_ || n.tag == core::Tag.suite {
        let stmts = def.children(root);
        if stmts.len != 3 { return 0; }
        let init = def.node(stmts[0]);
        let tail = def.node(stmts[2]);
        if init.tag != core::Tag.bind || def.node(stmts[1]).tag != core::Tag.loop_ ||
            tail.tag != core::Tag.return_ || !simpleOperand(def, init.b, budget) { return 0; }
        let filled, end = filledIndices(units, def, stmts[1]);
        if filled == 0 || local(def, tail.a) != filled || def.loopCarries(stmts[1])[0].incoming != init.a { return 0; }
        count = end;
    } else {
        count = positionCount(units, def, root);
    }
    if count == 0 || !simpleOperand(def, count, budget) { return 0; }
    let param = limitParameter(units, def, body, count);
    if param < 0 || param >= call.arguments.len { return 0; }
    return call.arguments[param];
}

// This summary proves only an element bound, never a length or bijection.
// Only the parameter position crosses the module boundary.
// A scalar argument supplies the bound directly. A collection supplies its
// length. Translate through the actual argument at every wrapper.
recursive fn returnedElementLimit(units: const Module[:], m: const Module&, id: u32, budget: i64&, depth: u32) -> u32 {
    if depth >= 16 || budget <= 0 || m.node(id).tag != core::Tag.call { return 0; }
    let elem = storage::readableElement(m.types, m.typeOf(id));
    if !elem.present || elem.value != types::u32_type { return 0; }
    let call = m.call(id);
    let target = referenceTarget(units, m, call.target);
    if target.binding == 0 { return 0; }
    let defining .= units[target.unit - 1];
    let body .= defining.body(target.binding);
    if !body || !body.is_function || body.runtime || defining.bodyParameters(body).len != call.arguments.len { return 0; }
    let param = indexResultParameter(units, defining, body, body.root, budget, depth + 1);
    if param < 0 || param >= call.arguments.len { return 0; }
    return fullViewReceiver(m, call.arguments[param]);
}

fn limitParameter(units: const Module[:], m: const Module&, body: const core::Body&, limit: u32) -> i64 {
    if limit == 0 { return -1; }
    let source = validationSource(m, limit);
    var binding = local(m, source);
    if binding == 0 { binding = lengthOwner(units, m, source); }
    let body_params = m.bodyParameters(body);
    if binding != 0 {
        let ord = findParamOrdinal(body_params, binding);
        if ord >= 0 { return ord; }
    }
    var pbs: u32[16] = [0; 16];
    var pbs_len: i64 = 0;
    for p in body_params {
        if pbs_len < 16 { pbs[pbs_len] = p.binding; pbs_len++; }
    }
    let lsum = summarizeExprLen(units, m, pbs[..pbs_len], body.root, limit, 0);
    if (lsum.kind == 1 || lsum.kind == 2) && lsum.add_const == 0 {
        return lsum.param_idx;
    }
    return -1;
}

// Check whether every `return_` inside `node_id` yields the same index bound
// parameter (`required`). Returns `(ok, required)`.
recursive fn checkSubtreeReturnsParam(units: const Module[:], m: const Module&, body: const core::Body&,
    node_id: u32, required: i64, budget: i64&, call_depth: u32, ast_depth: u32 = 0) -> bool, i64 {
    if node_id == 0 { return true, required; }
    if budget <= 0 || ast_depth > 48 { return false, -1; }
    budget--;
    let n = m.node(node_id);
    match n.tag {
        constant, reference, panic, closure, constructor_function, primitive_function, operation_value => { return true, required; },
        return_ => {
            if n.c != 0 || n.b != body.root { return false, -1; }
            if m.node(n.a).tag == core::Tag.panic { return true, required; }
            let p = indexResultParameter(units, m, body, n.a, budget, call_depth + 1);
            if p < 0 || (required >= 0 && required != p) { return false, -1; }
            return true, p;
        },
        suite, use_batch, block_, product, record, array, array_op, storage => {
            var req = required;
            for ch in m.children(node_id) {
                let ok, r2 = checkSubtreeReturnsParam(units, m, body, ch, req, budget, call_depth, ast_depth + 1);
                if !ok { return false, -1; }
                req = r2;
            }
            return true, req;
        },
        bind, construct => { return checkSubtreeReturnsParam(units, m, body, n.b, required, budget, call_depth, ast_depth + 1); },
        pattern_bind => {
            let ok1, r1 = checkSubtreeReturnsParam(units, m, body, n.b, required, budget, call_depth, ast_depth + 1);
            if !ok1 { return false, -1; }
            return checkSubtreeReturnsParam(units, m, body, n.c, r1, budget, call_depth, ast_depth + 1);
        },
        project, result_associated => { return checkSubtreeReturnsParam(units, m, body, n.a, required, budget, call_depth, ast_depth + 1); },
        scalar, logical, apply, associated => {
            let ok1, r1 = checkSubtreeReturnsParam(units, m, body, n.a, required, budget, call_depth, ast_depth + 1);
            if !ok1 { return false, -1; }
            return checkSubtreeReturnsParam(units, m, body, n.b, r1, budget, call_depth, ast_depth + 1);
        },
        if_stmt, if_value => {
            let ok1, r1 = checkSubtreeReturnsParam(units, m, body, n.a, required, budget, call_depth, ast_depth + 1);
            if !ok1 { return false, -1; }
            let ok2, r2 = checkSubtreeReturnsParam(units, m, body, n.b, r1, budget, call_depth, ast_depth + 1);
            if !ok2 { return false, -1; }
            return checkSubtreeReturnsParam(units, m, body, n.c, r2, budget, call_depth, ast_depth + 1);
        },
        call => {
            var req = required;
            for arg in m.call(node_id).arguments {
                let ok, r2 = checkSubtreeReturnsParam(units, m, body, arg, req, budget, call_depth, ast_depth + 1);
                if !ok { return false, -1; }
                req = r2;
            }
            return true, req;
        },
        loop_ => {
            let info = m.loopInfo(node_id);
            let ok1, r1 = checkSubtreeReturnsParam(units, m, body, info.first, required, budget, call_depth, ast_depth + 1);
            if !ok1 { return false, -1; }
            let ok2, r2 = checkSubtreeReturnsParam(units, m, body, info.end, r1, budget, call_depth, ast_depth + 1);
            if !ok2 { return false, -1; }
            return checkSubtreeReturnsParam(units, m, body, info.body, r2, budget, call_depth, ast_depth + 1);
        },
        break_ => {
            var req = required;
            for bv in m.breakValues(node_id) {
                let ok, r2 = checkSubtreeReturnsParam(units, m, body, bv, req, budget, call_depth, ast_depth + 1);
                if !ok { return false, -1; }
                req = r2;
            }
            return true, req;
        },
        update => {
            var req = required;
            let uinfo = m.updateInfo(node_id);
            let ok0, r0 = checkSubtreeReturnsParam(units, m, body, uinfo.root, req, budget, call_depth, ast_depth + 1);
            if !ok0 { return false, -1; }
            req = r0;
            for sel in m.updateSelectors(node_id) {
                if sel.kind == core::UpdateKind.index {
                    let ok, r2 = checkSubtreeReturnsParam(units, m, body, sel.index, req, budget, call_depth, ast_depth + 1);
                    if !ok { return false, -1; }
                    req = r2;
                }
            }
            return checkSubtreeReturnsParam(units, m, body, uinfo.value, req, budget, call_depth, ast_depth + 1);
        },
        match_ => {
            var req = required;
            for inp in m.matchInputs(node_id) {
                let ok, r2 = checkSubtreeReturnsParam(units, m, body, inp, req, budget, call_depth, ast_depth + 1);
                if !ok { return false, -1; }
                req = r2;
            }
            for arm in m.matchArms(node_id) {
                let ok1, r1 = checkSubtreeReturnsParam(units, m, body, arm.guard_, req, budget, call_depth, ast_depth + 1);
                if !ok1 { return false, -1; }
                let ok2, r2 = checkSubtreeReturnsParam(units, m, body, arm.body, r1, budget, call_depth, ast_depth + 1);
                if !ok2 { return false, -1; }
                req = r2;
            }
            return true, req;
        },
        _ => { return false, -1; },
    }
}

fn initOrigin(m: const Module&, id: u32) -> u32 {
    let b = local(m, id);
    if b != 0 {
        let init = m.binding(b).initializer;
        if init != 0 { return init; }
    }
    return id;
}

fn bindingInGroup(m: const Module&, b: u32, group_iters: const u32[:], group_len: i64) -> bool {
    if b == 0 { return false; }
    var proof = LengthProof {remaining: 256, track_source: true, ..};
    for gi in 0..group_len {
        if keepsLengthWithin(m, [], b, group_iters[gi], proof) { return true; }
    }
    return false;
}

fn rangeEndBoundedByParam(units: const Module[:], m: const Module&, body: const core::Body&, end_node: u32, target_param: i64) -> bool {
    if end_node == 0 || target_param < 0 { return false; }
    if limitParameter(units, m, body, end_node) == target_param { return true; }
    let a, b, is_min = matchMinExpr(units, m, [], initOrigin(m, end_node));
    if is_min {
        return limitParameter(units, m, body, a) == target_param || limitParameter(units, m, body, b) == target_param;
    }
    return false;
}

// Verify every indexed write into any array derived from `group_iters` inside
// `node_id` writes only an element read from an array in `group_iters` or a
// range-loop index bounded by `target_param`.
recursive fn checkBoundedGroupWrites(
    units: const Module[:], m: const Module&, body: const core::Body&,
    node_id: u32, group_iters: const u32[:], group_len: i64, read_srcs: const u32[:], read_src_len: i64, target_param: i64,
    bounded_idxs: u32[8]&, bounded_idx_len: i64&, budget: i64&, depth: u32,
) -> bool {
    if node_id == 0 { return true; }
    if budget <= 0 || depth > 24 { return false; }
    budget--;
    let n = m.node(node_id);
    match n.tag {
        constant, reference, panic, closure, constructor_function, primitive_function, operation_value => { return true; },
        suite, use_batch, block_, product, record, array => {
            for ch in m.children(node_id) {
                if !checkBoundedGroupWrites(units, m, body, ch, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1) { return false; }
            }
            return true;
        },
        bind, construct => {
            return checkBoundedGroupWrites(units, m, body, n.b, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1);
        },
        pattern_bind => {
            return checkBoundedGroupWrites(units, m, body, n.b, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1) &&
                checkBoundedGroupWrites(units, m, body, n.c, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1);
        },
        return_, project, result_associated => {
            return checkBoundedGroupWrites(units, m, body, n.a, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1);
        },
        scalar, logical, apply, associated => {
            return checkBoundedGroupWrites(units, m, body, n.a, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1) &&
                checkBoundedGroupWrites(units, m, body, n.b, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1);
        },
        if_stmt, if_value => {
            return checkBoundedGroupWrites(units, m, body, n.a, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1) &&
                checkBoundedGroupWrites(units, m, body, n.b, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1) &&
                checkBoundedGroupWrites(units, m, body, n.c, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1);
        },
        call => {
            for arg in m.call(node_id).arguments {
                if !checkBoundedGroupWrites(units, m, body, arg, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1) { return false; }
            }
            return true;
        },
        array_op => {
            let ch = m.children(node_id);
            for arg in ch {
                if !checkBoundedGroupWrites(units, m, body, arg, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1) { return false; }
            }
            if m.arrayOperation(node_id) == collections::Op.set && ch.len >= 3 {
                if bindingInGroup(m, local(m, ch[0]), group_iters, group_len) {
                    let rhs_src = initOrigin(m, ch[2]);
                    let rsrc, _ = readOperands(m, rhs_src);
                    var ok_val = rsrc != 0 && bindingInGroup(m, local(m, rsrc), read_srcs, read_src_len);
                    if !ok_val {
                        let rb = local(m, rhs_src);
                        if rb != 0 {
                            for bi in 0..bounded_idx_len {
                                if bounded_idxs[bi] == rb { ok_val = true; break; }
                            }
                        }
                    }
                    if !ok_val { return false; }
                }
            }
            return true;
        },
        storage => {
            let ch = m.children(node_id);
            for arg in ch {
                if !checkBoundedGroupWrites(units, m, body, arg, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1) { return false; }
            }
            let sop, serr = ops::opFromCode(n.c);
            if serr == err::Error.none && ch.len >= 1 && bindingInGroup(m, local(m, ch[0]), group_iters, group_len) {
                match sop {
                    read, length, at, index, link, view, suffix_view, full_view, swap, reverse, reserve, copy => {},
                    _ => { return false; },
                }
            }
            return true;
        },
        update => {
            let uinfo = m.updateInfo(node_id);
            if !checkBoundedGroupWrites(units, m, body, uinfo.root, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1) { return false; }
            let sels = m.updateSelectors(node_id);
            for sel in sels {
                if sel.kind == core::UpdateKind.index {
                    if !checkBoundedGroupWrites(units, m, body, sel.index, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1) { return false; }
                }
            }
            if !checkBoundedGroupWrites(units, m, body, uinfo.value, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1) { return false; }
            if sels.len == 1 && sels[0].kind == core::UpdateKind.index &&
                bindingInGroup(m, local(m, uinfo.root), group_iters, group_len) {
                let rhs_src = initOrigin(m, uinfo.value);
                let rsrc, _ = readOperands(m, rhs_src);
                var ok_val = rsrc != 0 && bindingInGroup(m, local(m, rsrc), read_srcs, read_src_len);
                if !ok_val {
                    let rb = local(m, rhs_src);
                    if rb != 0 {
                        for bi in 0..bounded_idx_len {
                            if bounded_idxs[bi] == rb { ok_val = true; break; }
                        }
                    }
                }
                if !ok_val { return false; }
            }
            return true;
        },
        loop_ => {
            let linfo = m.loopInfo(node_id);
            if !checkBoundedGroupWrites(units, m, body, linfo.first, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1) { return false; }
            if !checkBoundedGroupWrites(units, m, body, linfo.end, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1) { return false; }
            let saved_bi = bounded_idx_len;
            if linfo.kind == core::LoopKind.range && linfo.pattern != 0 &&
                rangeEndBoundedByParam(units, m, body, linfo.end, target_param) {
                let pat = m.pattern(linfo.pattern);
                if pat.tag == core::PatternTag.bind && pat.a != 0 && bounded_idx_len < 8 {
                    bounded_idxs[bounded_idx_len] = pat.a;
                    bounded_idx_len++;
                }
            }
            let ok = checkBoundedGroupWrites(units, m, body, linfo.body, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1);
            bounded_idx_len = saved_bi;
            return ok;
        },
        break_ => {
            for bv in m.breakValues(node_id) {
                if !checkBoundedGroupWrites(units, m, body, bv, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1) { return false; }
            }
            return true;
        },
        match_ => {
            for inp in m.matchInputs(node_id) {
                if !checkBoundedGroupWrites(units, m, body, inp, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1) { return false; }
            }
            for arm in m.matchArms(node_id) {
                if !checkBoundedGroupWrites(units, m, body, arm.guard_, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1) { return false; }
                if !checkBoundedGroupWrites(units, m, body, arm.body, group_iters, group_len, read_srcs, read_src_len, target_param, bounded_idxs, bounded_idx_len, budget, depth + 1) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}

// Only summarize paths whose normal returns all have the same bound.
// Reject unexamined control flow, including returns inside call arguments.
recursive fn indexResultParameter(units: const Module[:], m: const Module&, body: const core::Body&,
    input: u32, budget: i64&, depth: u32) -> i64 {
    if depth >= 16 { return -1; }
    // A multiline forwarder can wrap its result in several blocks and
    // returns. Charge each node to the work budget without pushing a
    // recursive frame for a wrapper with just one possible result.
    var id = input;
    while true {
        if id == 0 || budget <= 0 { return -1; }
        budget--;
        let wrapper = m.node(id);
        if wrapper.tag == core::Tag.return_ {
            if wrapper.c != 0 || wrapper.b != body.root { return -1; }
            id = wrapper.a;
            continue;
        }
        if wrapper.tag != core::Tag.suite && wrapper.tag != core::Tag.block_ { break; }
        let children = m.children(id);
        if children.len != 1 { break; }
        id = children[0];
    }
    let n = m.node(id);
    if n.tag == core::Tag.if_value || n.tag == core::Tag.if_stmt {
        if !simpleOperand(m, n.a, budget) { return -1; }
        let left = indexResultParameter(units, m, body, n.b, budget, depth + 1);
        if left < 0 || left != indexResultParameter(units, m, body, n.c, budget, depth + 1) { return -1; }
        return left;
    }
    if n.tag == core::Tag.suite || n.tag == core::Tag.block_ {
        let statements = m.children(id);
        if statements.len == 0 { return -1; }
        let last = statements[statements.len - 1];
        var required: i64 = -1;
        var filled: u32 = 0;
        var end: u32 = 0;
        var bounded_b: u32[16] = [0; 16];
        var bounded_p: i64[16] = [-1; 16];
        var bounded_len: i64 = 0;
        for stmt in statements[..statements.len - 1] {
            if budget <= 0 { return -1; }
            budget--;
            let child = m.node(stmt);
            if child.tag == core::Tag.bind {
                var bp: i64 = -1;
                let bound = positionCount(units, m, child.b);
                if bound != 0 {
                    bp = limitParameter(units, m, body, bound);
                } else {
                    let elem = storage::readableElement(m.types, m.typeOf(child.b));
                    if elem.present && elem.value == types::u32_type {
                        let ref_b = local(m, child.b);
                        if ref_b != 0 {
                            for bi in 0..bounded_len {
                                if bounded_b[bi] == ref_b { bp = bounded_p[bi]; break; }
                            }
                        }
                        if bp < 0 && m.node(child.b).tag == core::Tag.call {
                            let plim = returnedElementLimit(units, m, child.b, budget, depth + 1);
                            if plim != 0 { bp = limitParameter(units, m, body, plim); }
                        }
                        if bp < 0 {
                            let sz, seed = arrayConstructor(units, m, child.b, collections::Op.fill);
                            if sz != 0 && m.typeOf(seed) == types::u32_type {
                                let sv, sk = sameConstU32(m, [], seed);
                                if sk && sv == 0 { bp = limitParameter(units, m, body, sz); }
                            }
                        }
                    }
                }
                if bp >= 0 && bounded_len < 16 {
                    bounded_b[bounded_len] = child.a;
                    bounded_p[bounded_len] = bp;
                    bounded_len++;
                }
                let ok_ret, req2 = checkSubtreeReturnsParam(units, m, body, child.b, required, budget, depth + 1);
                if !ok_ret { return -1; }
                required = req2;
            } else if child.tag == core::Tag.loop_ {
                let result, count = filledIndices(units, m, stmt);
                if result != 0 && simpleOperand(m, count, budget) {
                    filled = result;
                    end = count;
                    let fp = limitParameter(units, m, body, count);
                    if fp >= 0 && bounded_len < 16 {
                        bounded_b[bounded_len] = result;
                        bounded_p[bounded_len] = fp;
                        bounded_len++;
                    }
                    continue;
                }
                let ok_ret, req2 = checkSubtreeReturnsParam(units, m, body, stmt, required, budget, depth + 1);
                if !ok_ret { return -1; }
                required = req2;
                let carries = m.loopCarries(stmt);
                // The subtree return check above covers early returns. The
                // filtered list need not contain every position.
                if m.loopInfo(stmt).kind == core::LoopKind.range && carries.len == 1 && bounded_len < 16 {
                    let idx = loopItemBinding(m, stmt);
                    let carry = carries[0];
                    let init = m.binding(carry.incoming).initializer;
                    if idx != 0 && init != 0 && m.node(init).tag == core::Tag.array && m.node(init).b == 0 &&
                        onlyPushesLoopIndex(units, m, carry.iteration, carry.backedge, idx) {
                        var safe = true;
                        for node, ni in m.nodes {
                            if node.tag != core::Tag.break_ || node.a != stmt { continue; }
                            let vals = m.breakValues(ni as u32);
                            if vals.len != 1 || !onlyPushesLoopIndex(units, m, carry.iteration, local(m, vals[0]), idx) {
                                safe = false;
                                break;
                            }
                        }
                        let param = limitParameter(units, m, body, m.loopInfo(stmt).end);
                        if safe && param >= 0 {
                            bounded_b[bounded_len] = carry.outgoing;
                            bounded_p[bounded_len] = param;
                            bounded_len++;
                        }
                    }
                }
                if carries.len > 0 && carries.len <= 16 && bounded_len > 0 {
                    var group_param: i64 = -1;
                    var group_mask: bool[16] = [false; 16];
                    var group_iters: u32[16] = [0; 16];
                    var group_len: i64 = 0;
                    for carry, ci in carries {
                        var cp: i64 = -1;
                        for bi in 0..bounded_len {
                            if bounded_b[bi] == carry.incoming { cp = bounded_p[bi]; break; }
                        }
                        if cp >= 0 && (group_param < 0 || group_param == cp) {
                            group_param = cp;
                            group_mask[ci] = true;
                            group_iters[group_len] = carry.iteration;
                            group_len++;
                        }
                    }
                    if group_len > 0 && group_param >= 0 {
                        var group_ok = true;
                        for carry, ci in carries {
                            if !group_mask[ci] { continue; }
                            if !bindingInGroup(m, carry.backedge, group_iters[..], group_len) {
                                group_ok = false; break;
                            }
                            for nd, nid in m.nodes {
                                if nd.tag != core::Tag.break_ || nd.a != stmt { continue; }
                                let bvals = m.breakValues(nid as u32);
                                if ci >= bvals.len || !bindingInGroup(m, local(m, bvals[ci]), group_iters[..], group_len) {
                                    group_ok = false; break;
                                }
                            }
                            if !group_ok { break; }
                        }
                        if group_ok {
                            var read_srcs: u32[32] = [0; 32];
                            var read_src_len: i64 = 0;
                            for gi in 0..group_len { read_srcs[read_src_len] = group_iters[gi]; read_src_len++; }
                            for bi in 0..bounded_len {
                                if bounded_p[bi] == group_param && read_src_len < 32 {
                                    read_srcs[read_src_len] = bounded_b[bi];
                                    read_src_len++;
                                }
                            }
                            var bidxs: u32[8] = [0; 8];
                            var bidx_len: i64 = 0;
                            let outer = loopItemBinding(m, stmt);
                            if outer != 0 && m.loopInfo(stmt).kind == core::LoopKind.range &&
                                rangeEndBoundedByParam(units, m, body, m.loopInfo(stmt).end, group_param) {
                                bidxs[0] = outer;
                                bidx_len = 1;
                            }
                            var wbud: i64 = 512;
                            if checkBoundedGroupWrites(units, m, body, m.loopInfo(stmt).body, group_iters[..], group_len, read_srcs[..], read_src_len, group_param, bidxs, bidx_len, wbud, 0) {
                                for carry, ci in carries {
                                    if group_mask[ci] && bounded_len < 16 {
                                        bounded_b[bounded_len] = carry.outgoing;
                                        bounded_p[bounded_len] = group_param;
                                        bounded_len++;
                                    }
                                }
                            }
                        }
                    }
                }
            } else if child.tag == core::Tag.if_stmt && child.c == 0 && simpleOperand(m, child.a, budget) {
                // Early return inside `if cond: return expr` may reference a local tracked in `bounded_b`.
                var early: i64 = -1;
                let single = singleStatement(m, child.b);
                if single != 0 && m.node(single).tag == core::Tag.return_ && m.node(single).b == body.root && m.node(single).c == 0 {
                    let rb = local(m, m.node(single).a);
                    if rb != 0 {
                        for bi in 0..bounded_len {
                            if bounded_b[bi] == rb { early = bounded_p[bi]; break; }
                        }
                    }
                }
                if early < 0 {
                    early = indexResultParameter(units, m, body, child.b, budget, depth + 1);
                }
                if early < 0 || (required >= 0 && required != early) { return -1; }
                required = early;
            } else { return -1; }
        }
        let tail = m.node(last);
        let value = if tail.tag == core::Tag.return_ && tail.b == body.root && tail.c == 0 { tail.a } else { last };
        var result: i64 = -1;
        if filled != 0 && local(m, value) == filled {
            result = limitParameter(units, m, body, end);
        } else {
            let vb = local(m, value);
            if vb != 0 {
                for bi in 0..bounded_len {
                    if bounded_b[bi] == vb { result = bounded_p[bi]; break; }
                }
            }
            if result < 0 {
                result = indexResultParameter(units, m, body, last, budget, depth + 1);
            }
        }
        if required >= 0 && required != result { return -1; }
        return result;
    }
    let expr = validationSource(m, id);
    let bound = positionCount(units, m, expr);
    if bound != 0 && simpleOperand(m, bound, budget) { return limitParameter(units, m, body, bound); }
    // Creating a closure does not execute its body. The callee still
    // has to establish the bound independently of callback results.
    if m.node(expr).tag != core::Tag.call { return -1; }
    for arg in m.call(expr).arguments {
        if m.node(arg).tag != core::Tag.closure && !simpleOperand(m, arg, budget) { return -1; }
    }
    return limitParameter(units, m, body, returnedElementLimit(units, m, expr, budget, depth + 1));
}

// A completed scan proves a universal bound only when every iteration
// checks its own value. Partial scans, filters and loop exits prove nothing.
fn scanRejection(m: const Module&, id: u32, root: u32) -> u32, u32 {
    let scan = m.loopInfo(id);
    if scan.kind != core::LoopKind.array || scan.pattern == 0 || scan.can_exit ||
        m.loopCarries(id).len != 0 { return 0, 0; }
    let source = local(m, scan.first);
    let pattern = m.pattern(scan.pattern);
    if source == 0 || pattern.tag != core::PatternTag.bind || pattern.a == 0 { return 0, 0; }
    let stmt = singleStatement(m, scan.body);
    if stmt == 0 { return 0, 0; }
    let branch = m.node(stmt);
    if branch.tag != core::Tag.if_stmt || branch.c != 0 { return 0, 0; }
    let failed = singleStatement(m, branch.b);
    if failed == 0 { return 0, 0; }
    let reject = m.node(failed);
    if reject.tag != core::Tag.panic &&
        (reject.tag != core::Tag.return_ || reject.c != 0 || reject.b != root) {
        return 0, 0;
    }
    return branch.a, failed;
}

fn checkedElements(units: const Module[:], m: const Module&, id: u32, root: u32) -> Fact, u32 {
    let empty = Fact {0, 0, ..};
    let test, failed = scanRejection(m, id, root);
    if failed == 0 { return empty, 0; }
    let scan = m.loopInfo(id);
    let source = local(m, scan.first);
    let pattern = m.pattern(scan.pattern);
    let element = storage::readableElement(m.types, m.typeOf(scan.first));
    if !element.present || element.value != types::u32_type { return empty, 0; }
    let condition = m.node(test);
    if condition.tag == core::Tag.logical && condition.op == core::Op.and_ {
        var budget: i64 = 65536;
        if skipsIteration(m, id, budget) { return empty, 0; }
        let guarded = guardedScan(units, m, condition, source, pattern.a);
        if guarded.guarded_limit != 0 { return guarded, failed; }
        return empty, 0;
    }
    let fact = guardFact(units, m, [], test, false);
    if fact.index != pattern.a || fact.upper_only { return empty, 0; }
    let limit = if fact.comparison == core::Op.less { fact.right } else { fact.left };
    return Fact {owner: 0, index: 0, element_source: source, element_limit: limit, ..}, failed;
}

// Track fallthrough separately from completed returns. Once a path returns,
// a later check in the enclosing suite cannot strengthen that path.
recursive fn validationPaths(units: const Module[:], m: const Module&, body: const core::Body&, id: u32,
    result: bool, outcome: Outcome, path: Guarantees&, exits: Guarantees&, budget: i64&, depth: u32) {
    if !path.live || id == 0 { return; }
    if depth >= 24 || budget <= 0 {
        joinValidations(exits, path);
        path.live = false;
        return;
    }
    budget--;
    let n = m.node(id);
    let params = m.bodyParameters(body);
    if n.tag == core::Tag.panic { path.live = false; return; }
    if n.tag == core::Tag.return_ && n.b == body.root {
        validationPaths(units, m, body, n.a, true, outcome, path, exits, budget, depth + 1);
        joinValidations(exits, path);
        path.live = false;
        return;
    }
    if n.tag == core::Tag.block_ || n.tag == core::Tag.suite {
        let statements = m.children(id);
        for child, i in statements {
            validationPaths(units, m, body, child, result && i + 1 == statements.len, outcome, path, exits, budget, depth + 1);
            if !path.live { break; }
        }
        return;
    }
    if (n.tag == core::Tag.if_stmt || n.tag == core::Tag.if_value) && simpleOperand(m, n.a, budget) {
        var other = path;
        assumeValidation(units, m, params, n.a, true, path, budget, depth + 1);
        assumeValidation(units, m, params, n.a, false, other, budget, depth + 1);
        let value = result && n.tag == core::Tag.if_value;
        validationPaths(units, m, body, n.b, value, outcome, path, exits, budget, depth + 1);
        validationPaths(units, m, body, n.c, value, outcome, other, exits, budget, depth + 1);
        joinValidations(path, other);
        return;
    }
    if n.tag == core::Tag.loop_ {
        let fact, failed = checkedElements(units, m, id, body.root);
        if failed != 0 && fact.element_limit != 0 {
            let collection = findParamOrdinal(params, fact.element_source);
            let count = findParamOrdinal(params, validationBinding(m, fact.element_limit));
            if collection >= 0 && count >= 0 {
                // A rejecting return participates in the same path join as
                // any other return. Only fallthrough gains the new bound.
                var rejected = path;
                validationPaths(units, m, body, failed, false, outcome, rejected, exits, budget, depth + 1);
                joinValidations(exits, rejected);
                establish(path, Validation {elements: true, collection: collection, count: count, ..});
                return;
            }
        }
    }
    let expr = if n.tag == core::Tag.bind { n.b } else { id };
    if !simpleOperand(m, expr, budget) {
        // Even a loop or a local block can hide a return. Keep only facts
        // already established on entry to the unsupported expression.
        joinValidations(exits, path);
        path.live = false;
        return;
    }
    if result && outcome != Outcome.normal && n.tag != core::Tag.bind {
        assumeValidation(units, m, params, expr, outcome == Outcome.yes, path, budget, depth + 1);
    } else if m.node(expr).tag == core::Tag.call {
        inheritValidations(units, m, params, expr, Outcome.normal, path, budget, depth + 1);
    }
}

recursive fn validationForCall(units: const Module[:], caller: const Module&, id: u32, outcome: Outcome, budget: i64&, depth: u32) -> Guarantees {
    if depth >= 24 || budget <= 0 { return Guarantees {}; }
    let call = caller.call(id);
    let target = referenceTarget(units, caller, call.target);
    if target.binding == 0 || call.own != 0 { return Guarantees {}; }
    let m .= units[target.unit - 1];
    let body .= m.body(target.binding);
    if !body || !body.is_function || body.runtime || body.is_kernel { return Guarantees {}; }
    if m.bodyParameters(body).len != call.arguments.len { return Guarantees {}; }
    var path = Guarantees {};
    var exits = Guarantees {live: false, ..};
    validationPaths(units, m, body, body.root, true, outcome, path, exits, budget, depth + 1);
    joinValidations(exits, path);
    if !exits.live { return Guarantees {}; }
    return exits;
}

recursive fn collectValidationFacts(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32,
    outcome: Outcome, out: Fact[:], count: i64&, depth: i64) {
    if depth > 12 { return; }
    var budget: i64 = 192;
    let checks = validationForCall(units, m, id, outcome, budget, 0);
    instantiateValidations(units, m, definitions, m.call(id).arguments, checks, out, count, depth, false);
}

recursive fn instantiateValidations(units: const Module[:], m: const Module&, definitions: const u32[:],
    args: const u32[:], checks: const Guarantees&, out: Fact[:], count: i64&, depth: i64, predicates_only: bool) {
    for check in checks.items[..checks.len] {
        if count >= out.len { return; }
        if check.predicate >= 0 {
            collectGuardFacts(units, m, definitions, args[check.predicate], check.truth, out, count, depth + 1);
            continue;
        }
        if predicates_only { continue; }
        // A full borrow has the same origin and extent as its receiver.
        // Keep the actual read as the witness for saved predicate invalidation.
        let witness = fullViewReceiver(m, args[check.collection]);
        let owner = local(m, witness);
        if owner == 0 { continue; }
        if check.elements {
            out[count] = Fact {owner: 0, index: 0, witness: witness, element_source: owner, element_limit: args[check.count], ..};
        } else if check.start >= 0 {
            let start = boundArgument(units, m, args[check.start], check.field_unit, check.start_field);
            let length = boundArgument(units, m, args[check.count], check.field_unit, check.count_field);
            if start == 0 || length == 0 { continue; }
            out[count] = Fact {owner: 0, index: 0, witness: witness, span_owner: owner, span_start: start, span_len: length, ..};
        } else {
            out[count] = Fact {owner: 0, index: 0, witness: witness, exact_len_owner: owner, exact_len_node: args[check.count], ..};
        }
        count++;
    }
}

// A saved predicate or length describes the collection version it read.
// Remember evaluation order only in modules that mutate storage in place.
// A reference can appear before or after a pop inside the same guard.
fn invalidateLength(pass: ProofPass&, m: const Module&, facts: Fact[>..<]&, binding: u32, id: u32) {
    if pass.epoch == 0 { pass.observed.resize(m.nodes.len, 0); }
    pass.epoch++;
    pass.observed[id] = pass.epoch;
    facts.push(Fact {owner: 0, index: 0, invalidated: binding, invalidated_by: id, ..});
}

fn staleRead(pass: const ProofPass&, m: const Module&, definitions: const u32[:], facts: const Fact[:], ref: u32) -> bool {
    if ref == 0 || pass.epoch == 0 { return false; }
    let at = lastPathInvalidation(m, definitions, extractOwnerPath(m, definitions, ref), facts);
    return at >= 0 && pass.observed[ref] < pass.observed[facts[at].invalidated_by];
}

recursive fn staleLength(pass: const ProofPass&, m: const Module&, definitions: const u32[:], facts: const Fact[:], id: u32, depth: u32 = 0) -> bool {
    if id == 0 || pass.epoch == 0 { return false; }
    if depth >= 12 { return true; }
    let ref = lengthTargetNode(pass.units, m, origin(m, definitions, id));
    if ref != 0 { return staleRead(pass, m, definitions, facts, ref); }
    let a, b, capped = matchMinExpr(pass.units, m, definitions, id);
    return capped && (staleLength(pass, m, definitions, facts, a, depth + 1) ||
        staleLength(pass, m, definitions, facts, b, depth + 1));
}

fn addEvidence(pass: const ProofPass&, m: const Module&, definitions: const u32[:], facts: Fact[>..<]&, evidence: const Fact[:]) {
    for &fact in evidence {
        if pass.epoch != 0 {
            if staleRead(pass, m, definitions, facts[..], fact.witness) ||
                staleRead(pass, m, definitions, facts[..], fact.minimum_field) ||
                staleLength(pass, m, definitions, facts[..], fact.left) ||
                staleLength(pass, m, definitions, facts[..], fact.right) { continue; }
            // A common bound merged from different tests has no single read.
            if fact.owner != 0 && fact.comparison == core::Op.none &&
                lastOwnerInvalidation(m, definitions, fact.owner, facts[..]) >= 0 { continue; }
        }
        facts.push(fact);
    }
}

// Facts learned in a branch expire at its end. Length changes outlive
// the branch, including changes to more than one owner's storage.
fn keepInvalidations(facts: Fact[>..<]&, saved: i64) {
    var end = saved;
    for i in saved..facts.len {
        if facts[i].invalidated != 0 {
            facts[end] = facts[i];
            end++;
        }
    }
    facts.resize(end, Fact {0, 0, ..});
}

fn finishBranch(facts: Fact[>..<]&, saved: i64, changes: Fact[>..<]&) {
    for i in saved..facts.len {
        if facts[i].invalidated != 0 { changes.push(facts[i]); }
    }
    facts.resize(saved, Fact {0, 0, ..});
}

// Only a successful Wasm array reserve checks length + additional against
// the runtime element cap. Sequence reserve need not allocate anything.
fn reservedCount(units: const Module[:], m: const Module&, expr: u32) -> u32 {
    var id = expr;
    if m.node(id).tag == core::Tag.update && m.updateSelectors(id).len == 0 && m.updatePath(id).len == 0 {
        id = m.updateInfo(id).value;
    }
    if id == 0 || !storage::arrayElement(m.types, withoutUsage(m, m.typeOf(id))).present { return 0; }
    let n = m.node(id);
    if n.tag == core::Tag.storage && n.c == ops::opCode(ops::Op.reserve) {
        return local(m, m.children(id)[1]);
    }
    if n.tag != core::Tag.call && n.tag != core::Tag.apply { return 0; }
    var args: u32[3] = [0; 3];
    var count: i64 = 0;
    let target = collectionCallTarget(units, m, id, args[..], count);
    if count != 2 || target.binding == 0 || target.unit == 0 { return 0; }
    let def .= units[target.unit - 1];
    let body .= def.body(target.binding);
    if !body || body.runtime || !squid_direct_function::forwardsStorageOp(def, body, ops::Op.reserve, 2) { return 0; }
    return local(m, args[1]);
}

recursive fn visitSuite(pass: ProofPass&, units: const Module[:], graph: const Graph&, definitions: const u32[:], statements: const u32[:], facts: Fact[>..<]&, depth: u32, ordered: bool) -> Failure {
    let m .= graph.m;
    let entry_saved = facts.len;
    for id in statements {
        let epoch = pass.epoch;
        let failure = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, id), facts, depth+1);
        if failure.node != 0 { facts.resize(entry_saved, Fact {0, 0, ..}); return failure; }
        let n = m.node(id);
        if ordered && n.tag == core::Tag.bind && definitions[n.a] == n.b {
            let bn = m.node(n.b);
            if bn.tag != core::Tag.update {
                learnReads(pass, m, definitions, n.b, facts, epoch);
                if bn.tag == core::Tag.call {
                    learnNormalReturn(pass, m, definitions, n.b, facts, epoch, true);
                }
            } else {
                let uinfo = m.updateInfo(n.b);
                learnReads(pass, m, definitions, uinfo.value, facts, epoch);
                for sel in m.updateSelectors(n.b) {
                    if sel.kind == core::UpdateKind.index {
                        learnReads(pass, m, definitions, sel.index, facts, epoch);
                    }
                }
                if pass.opportunistic && pass.end == 0 && pass.epoch == epoch && !squid_direct_proven::isProven(m.unit, n.b) {
                    completedAccess(units, m, definitions, n.a, n.b, facts);
                }
            }
            let additional = reservedCount(units, m, n.b);
            if additional != 0 && m.binding(additional).ty == types::u32_type {
                facts.push(Fact {owner: 0, index: additional, const_hi: 0x10000000, ..});
            }
            // Record monotonic post-length spans from `@storage.extend` and `@storage.push*`.
            if bn.tag == core::Tag.storage {
                let sargs = m.children(n.b);
                if (bn.c == ops::opCode(ops::Op.push) || bn.c == ops::opCode(ops::Op.push_sized) ||
                    bn.c == ops::opCode(ops::Op.push_front)) && sargs.len >= 1 {
                    let prev_b = local(m, sargs[0]);
                    if prev_b != 0 {
                        facts.push(Fact { owner: 0, index: 0, grow_owner: n.a, grow_prev: prev_b, grow_min: 1, .. });
                    }
                } else if bn.c == ops::opCode(ops::Op.extend) && sargs.len >= 2 {
                    let prev_b = local(m, sargs[0]);
                    if prev_b != 0 {
                        var b_ext: i64 = 64;
                        let more_iv = lengthRange(units, m, definitions, sargs[1], facts[..], b_ext);
                        if more_iv.lo > 0 && more_iv.lo <= 0x10000000 {
                            facts.push(Fact { owner: 0, index: 0, grow_owner: n.a, grow_prev: prev_b, grow_min: more_iv.lo as u32, .. });
                        }
                    }
                }
            }
            if (bn.tag == core::Tag.call || bn.tag == core::Tag.apply ||
                (bn.tag == core::Tag.update && m.updateSelectors(n.b).len == 0)) &&
                storage::arrayElement(m.types, withoutUsage(m, m.typeOf(n.b))).present {
                let growth = returnedGrowth(units, m, definitions, n.a, n.b, facts[..]);
                if growth.grow_owner != 0 { facts.push(growth); }
            }
            // Preserve element-value bounds across straight-line indexed updates (`a[i] := v` where `v < limit`).
            if bn.tag == core::Tag.update {
                let sels = m.updateSelectors(n.b);
                if sels.len == 1 && sels[0].kind == core::UpdateKind.index {
                    let prior = local(m, m.updateInfo(n.b).root);
                    if prior != 0 {
                        let ev = contentEvidence(facts[..], contentRoot(m, definitions, prior));
                        if contentLimit(ev) != 0 {
                            var ubud: i64 = 8;
                            var upd = copyContent(ev, n.a);
                            if preservesIndexBound(units, m, definitions, n.a, [prior], upd, facts, ubud) {
                                if ev.exact_len_owner == prior && ev.exact_len_start == 0 {
                                    upd.exact_len_owner = n.a;
                                    upd.exact_len_node = ev.exact_len_node;
                                }
                                facts.push(upd);
                            }
                        }
                    }
                }
            }
            let count, callback = generator(units, m, n.b);
            var length = count;
            var limit = generatedLimit(units, m, definitions, count, callback, facts[..]);
            if callback == 0 && bn.tag == core::Tag.call {
                var budget: i64 = 1024;
                if storage::arrayElement(m.types, m.typeOf(n.b)).present {
                    let source = appendArgument(units, m, n.b);
                    if source != 0 { recordAppend(units, m, definitions, source, n.a, facts); }
                }
                limit = returnedElementLimit(units, m, n.b, budget, 0);
                // A filtered or reordered result can have a strict element
                // bound without having that many elements.
                if limit != 0 {
                    let summary, arg = selectedCallLength(units, m, n.b, LengthSelection {});
                    if (summary.kind == 1 && summary.add_const == 0) || summary.kind == 2 {
                        length = fullViewReceiver(m, arg);
                    }
                    // Snapshot a non-shrunk allocation's scalar size. This
                    // relates independent key and payload arrays made with
                    // the same count, including count = pairs.length / d.
                    if isCollectionType(m, m.typeOf(limit)) && local(m, limit) != 0 &&
                        lastOwnerInvalidation(m, definitions, local(m, limit), facts[..]) < 0 {
                        let size = ownerExactLengthNode(units, m, definitions, limit);
                        if size != 0 && m.typeOf(size) == types::u32_type &&
                            !staleLength(pass, m, definitions, facts[..], size) {
                            if length == limit { length = size; }
                            limit = size;
                        }
                    }
                }
            }
            // Empty fills are vacuous. A nonzero seed need not be below
            // the allocation length, so preserve it as an explicit exception.
            var marker: u32 = 0;
            if limit == 0 && callback == 0 {
                let size, seed = arrayConstructor(units, m, n.b, collections::Op.fill);
                if size != 0 {
                    length = size;
                    if m.typeOf(seed) == types::u32_type {
                        let value, known = sameConstU32(m, definitions, seed);
                        if known && value == 0 { limit = size; }
                        else if known || (local(m, seed) != 0 && sameTerm(units, m, definitions, seed, size)) {
                            marker = seed;
                        }
                    }
                }
            }
            if limit != 0 {
                var result = Fact {owner: 0, index: 0, element_source: n.a, element_limit: limit, ..};
                if length != 0 { result.exact_len_owner = n.a; result.exact_len_node = length; }
                facts.push(result);
            } else if marker != 0 {
                facts.push(Fact {owner: 0, index: 0, element_source: n.a, guarded_limit: length,
                    element_marker: marker, exact_len_owner: n.a, exact_len_node: length, ..});
            } else if length != 0 {
                facts.push(Fact {owner: 0, index: 0, exact_len_owner: n.a, exact_len_node: length, ..});
            }
        }
        // Independent batch items may execute in parallel. Only subsequent
        // statements in a sequential suite can rely on normal return.
        if ordered && n.tag == core::Tag.call {
            learnReads(pass, m, definitions, id, facts, epoch);
            learnNormalReturn(pass, m, definitions, id, facts, epoch, false);
        }
        if n.tag == core::Tag.loop_ {
            if ordered {
                let input = appendCount(units, m, id);
                if input != 0 { recordAppend(units, m, definitions, input, m.loopCarries(id)[0].outgoing, facts); }
            }
            if ordered && m.loopInfo(id).kind == core::LoopKind.range {
                let appended, rows = appendedRange(units, m, id);
                if appended != 0 && !staleLength(pass, m, definitions, facts[..], rows) {
                    facts.push(Fact {owner: 0, index: 0, minimum_owner: appended, minimum_node: rows,
                        grow_owner: appended, grow_prev: m.loopCarries(id)[0].incoming, grow_count: rows, ..});
                }
                let source, limit = filledIndices(units, m, id);
                if source != 0 { facts.push(Fact {owner: 0, index: 0, element_source: source, element_limit: limit, ..}); }
                collectPushedRangeIndices(units, m, id, facts);
            }
            if ordered && m.loopInfo(id).kind == core::LoopKind.array {
                let body .= m.body(pass.caller);
                if body {
                    let scan, failed = checkedElements(units, m, id, body.root);
                    if failed != 0 {
                        var bound = scan;
                        bound.element_source = contentRoot(m, definitions, scan.element_source);
                        facts.push(bound);
                    } else {
                        let rows = checkedRowSpans(units, m, id, body.root);
                        if rows.row_target != 0 { facts.push(rows); }
                    }
                }
            }
            var out_added: Fact[32] = [Fact {0, 0, ..}; 32];
            var out_count: i64 = 0;
            collectLoopCarryFacts(units, m, definitions, id, facts, true, out_added[..], out_count);
            for i in 0..out_count { facts.push(out_added[i]); }
            continue;
        }
        if n.tag == core::Tag.pattern_bind && (n.c == 0 || leavesSuite(m, n.c)) {
            var p_added: Fact[16] = [Fact {0, 0, ..}; 16];
            var p_count: i64 = 0;
            collectPatternLengthFacts(units, m, definitions, n.a, n.b, facts[..], p_added[..], p_count);
            for i in 0..p_count { facts.push(p_added[i]); }
            if ordered && epoch == pass.epoch && m.node(n.b).tag == core::Tag.call {
                let span = returnedSpan(units, m, n.a, n.b);
                if span.span_owner != 0 { facts.push(span); }
            }
            continue;
        }
        if n.tag != core::Tag.if_stmt { continue; }
        let then_leaves = leavesSuite(m, n.b);
        let else_leaves = leavesSuite(m, n.c);
        if ordered { learnReads(pass, m, definitions, n.a, facts, epoch, then_leaves != else_leaves, else_leaves); }
        var added: Fact[16] = [Fact {0, 0, ..}; 16];
        var count: i64 = 0;
        if then_leaves != else_leaves {
            collectGuardFacts(units, m, definitions, n.a, else_leaves, added[..], count);
            collectImpliedFacts(units, m, definitions, n.a, else_leaves, facts[..], added[..], count);
        } else if !then_leaves && n.c != 0 {
            let a, yes_a = survivingGuard(m, n.b);
            let b, yes_b = survivingGuard(m, n.c);
            if a == 0 || b == 0 { continue; }
            commonBounds(units, m, definitions, a, yes_a, b, yes_b, added[..], count, 0);
        }
        addEvidence(pass, m, definitions, facts, added[..count]);
    }
    keepInvalidations(facts, entry_saved);
    return Failure {..};
}

fn shrinksInPlace(node: core::Node) -> bool {
    if node.tag != core::Tag.storage { return false; }
    let op, error = ops::opFromCode(node.c);
    if error != err::Error.none { return false; }
    match op {
        pop, pop_sized, pop_front, remove, truncate => { return true; },
        _ => { return false; },
    }
}

// A pop or truncation can shorten an array on the next iteration. Do not start a
// new iteration with its original length. Locals initialized by the body
// itself are fresh each time.
recursive fn previousShrinks(pass: ProofPass&, graph: const Graph&, definitions: const u32[:], vertex: i64, facts: Fact[>..<]&, depth: u32) {
    if depth >= 1024 { return; }
    let m .= graph.m;
    let item = graph.item(vertex);
    if item.kind == Kind.node {
        let id = item.id as u32;
        if id == 0 { return; }
        if shrinksInPlace(m.node(id)) {
            let owner, _ = mutationPath(m, m.children(id)[0]);
            let b = owner.binding;
            if b != 0 && (definitions[b] == 0 || pass.observed[definitions[b]] != 0) {
                invalidateLength(pass, m, facts, b, id);
            }
        }
    }
    var slot: i64 = 0;
    while true {
        let child = graph.edge(vertex, slot);
        if !child.present { break; }
        previousShrinks(pass, graph, definitions, child.value, facts, depth + 1);
        slot++;
    }
}

// Whether every access in a small callee is in bounds for these arguments.
fn inlineAccessesProven(units: const Module[:], m: const Module&, definitions: const u32[:], call: core::Call,
    defining: const Module&, params: const core::Parameter[:], root: u32, facts: const Fact[:]) -> bool {
    var reqs: InlineAccessReq[16] = [InlineAccessReq {}; 16];
    var req_len: i64 = 0;
    var budget: i64 = 512;
    var local_bs: u32[16] = [0; 16];
    var local_vals: u32[16] = [0; 16];
    var local_len: i64 = 0;
    if !collectInlineAccessReqs(units, defining, params, root, reqs, req_len, budget, 0, local_bs, local_vals, local_len) || req_len == 0 {
        return false;
    }
    for &req in reqs[..req_len] {
        if !verifyInlineAccessReq(units, m, definitions, call, req, facts) { return false; }
    }
    return true;
}

recursive fn visitLogical(pass: ProofPass&, units: const Module[:], graph: const Graph&, definitions: const u32[:], id: u32, facts: Fact[>..<]&, depth: u32) -> Failure {
    let m .= graph.m;
    let n = m.node(id);
    let epoch = pass.epoch;
    let lhs_fail = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, n.a), facts, depth + 1);
    if lhs_fail.node != 0 { return lhs_fail; }
    var added: Fact[16] = [Fact {0, 0, ..}; 16];
    var count: i64 = 0;
    collectGuardFacts(units, m, definitions, n.a, n.op == core::Op.and_, added[..], count);
    collectImpliedFacts(units, m, definitions, n.a, n.op == core::Op.and_, facts[..], added[..], count);
    let saved = facts.len;
    learnReads(pass, m, definitions, n.a, facts, epoch, true, n.op == core::Op.and_);
    addEvidence(pass, m, definitions, facts, added[..count]);
    let res = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, n.b), facts, depth + 1);
    keepInvalidations(facts, saved);
    return res;
}

// Merge only the facts of reachable versions. Core omits exiting arms
// and supplies the old binding for an absent else. Match joins are binary
// too, but do not imply a boolean condition on their scrutinee.
fn joinCollectionLengths(pass: const ProofPass&, units: const Module[:], m: const Module&,
    definitions: const u32[:], id: u32, facts: Fact[>..<]&) {
    let n = m.node(id);
    for merge in m.branchMerges(id) {
        if merge.result != 0 && m.binding(merge.result).ty == types::u32_type {
            joinIndexBound(units, m, definitions, merge.result, facts);
            continue;
        }
        if merge.result == 0 || !isCollectionType(m, m.binding(merge.result).ty) { continue; }
        joinContent(units, m, definitions, merge.result, merge.then_binding, facts);
        var exact: u32 = 0;
        var extent = Interval {0, 0xffffffff};
        for branch in 0..2 {
            let saved = facts.len;
            if n.tag == core::Tag.if_stmt || n.tag == core::Tag.if_value {
                var added: Fact[16] = [Fact {0, 0, ..}; 16];
                var count: i64 = 0;
                collectGuardFacts(units, m, definitions, n.a, branch == 0, added[..], count);
                addEvidence(pass, m, definitions, facts, added[..count]);
            }
            let source = if branch == 0 { merge.then_binding } else { merge.else_binding };
            let part, size = branchExtent(units, m, definitions, source, facts[..]);
            facts.resize(saved, Fact {0, 0, ..});
            if branch == 0 {
                extent = part;
                exact = size;
            } else {
                extent = joinedExtent(extent, part);
                if !sameTerm(units, m, definitions, exact, size) {
                    // One arm can keep the input while the other rebuilds
                    // it with a count measured from that very input.
                    let candidate = if exact == 0 { size } else { exact };
                    let prior = if exact == 0 { merge.then_binding } else { merge.else_binding };
                    let measured = lengthOwner(units, m, origin(m, definitions, candidate));
                    exact = 0;
                    if measured != 0 && lastOwnerInvalidation(m, definitions, measured, facts[..]) < 0 &&
                        keepsLength(m, definitions, prior, measured) { exact = candidate; }
                }
            }
        }
        if extent.lo == 0 && extent.hi == 0xffffffff && exact == 0 { continue; }
        var joined = Fact {owner: 0, index: 0, minimum_owner: merge.result,
            minimum: extent.lo as u32, length_hi: extent.hi as u32, ..};
        if exact != 0 {
            joined.exact_len_owner = merge.result;
            joined.exact_len_node = exact;
        }
        facts.push(joined);
    }
}

recursive fn visitBranches(pass: ProofPass&, units: const Module[:], graph: const Graph&, definitions: const u32[:], id: u32, facts: Fact[>..<]&, depth: u32) -> Failure {
    let m .= graph.m;
    let n = m.node(id);
    let epoch = pass.epoch;
    let condition = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, n.a), facts, depth + 1);
    if condition.node != 0 { return condition; }
    let mark = pass.changes.len;
    for branch in 0..2 {
        let target = if branch == 0 { n.b } else { n.c };
        var added: Fact[16] = [Fact {0, 0, ..}; 16];
        var count: i64 = 0;
        collectGuardFacts(units, m, definitions, n.a, branch == 0, added[..], count);
        collectImpliedFacts(units, m, definitions, n.a, branch == 0, facts[..], added[..], count);
        if branch == 1 && m.node(n.a).tag == core::Tag.logical && count < added.len {
            for &fact in facts[..] {
                if fact.else_branch == id {
                    added[count] = guardFact(units, m, definitions, fact.false_guard, false);
                    count++;
                    break;
                }
            }
        }
        let saved = facts.len;
        learnReads(pass, m, definitions, n.a, facts, epoch, true, branch == 0);
        selectBranchBounds(units, m, definitions, n.a, branch == 0, facts);
        addEvidence(pass, m, definitions, facts, added[..count]);
        let failure = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, target), facts, depth + 1);
        finishBranch(facts, saved, pass.changes);
        if failure.node != 0 { return failure; }
    }
    if pass.changes.len == mark { joinCollectionLengths(pass, units, m, definitions, id, facts); }
    facts.append(pass.changes[mark..]);
    pass.changes.resize(mark, Fact {0, 0, ..});
    return Failure {..};
}

recursive fn visitMatch(pass: ProofPass&, units: const Module[:], graph: const Graph&, definitions: const u32[:], id: u32, facts: Fact[>..<]&, depth: u32) -> Failure {
    let m .= graph.m;
    let inputs = m.matchInputs(id);
    for inp in inputs {
        let failed = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, inp), facts, depth + 1);
        if failed.node != 0 { return failed; }
    }
    let mark = pass.changes.len;
    for arm in m.matchArms(id) {
        var added: Fact[16] = [Fact {0, 0, ..}; 16];
        var count: i64 = 0;
        let rows = m.armRows(arm);
        // All alternatives share the guard and body. A wildcard or a
        // nonliteral alternative contributes no minimum for this input.
        for inp, pi in inputs {
            if rows.len == 0 || count == added.len || m.typeOf(inp) != types::u32_type { continue; }
            let owner = lengthTargetNode(units, m, inp);
            if owner == 0 { continue; }
            var minimum: u32 = 0xffffffff;
            for row in rows {
                let patterns = m.rowPatterns(row);
                if pi >= patterns.len { minimum = 0; break; }
                let pat = m.pattern(patterns[pi]);
                if pat.tag != core::PatternTag.constant || pat.ty != types::u32_type || pat.c != 0 {
                    minimum = 0;
                    break;
                }
                minimum = min(minimum, pat.a);
            }
            addMinimum(m, definitions, owner, minimum, added[..], count);
        }
        if rows.len == 1 {
            let pats = m.rowPatterns(rows[0]);
            if pats.len == inputs.len {
                for pi in 0..pats.len {
                    collectPatternLengthFacts(units, m, definitions, pats[pi], inputs[pi], facts[..], added[..], count);
                }
            }
        }
        let saved = facts.len;
        addEvidence(pass, m, definitions, facts, added[..count]);
        if arm.guard_ != 0 {
            let failed = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, arm.guard_), facts, depth + 1);
            if failed.node != 0 { return failed; }
        }
        // Failed guards may run before a later arm. Only the matching
        // body may rely on the guard being true.
        let body_saved = facts.len;
        if arm.guard_ != 0 {
            count = 0;
            collectGuardFacts(units, m, definitions, arm.guard_, true, added[..], count);
            collectImpliedFacts(units, m, definitions, arm.guard_, true, facts[..], added[..], count);
            addEvidence(pass, m, definitions, facts, added[..count]);
        }
        let failure = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, arm.body), facts, depth + 1);
        finishBranch(facts, body_saved, pass.changes);
        keepInvalidations(facts, saved);
        if failure.node != 0 { return failure; }
    }
    if pass.changes.len == mark { joinCollectionLengths(pass, units, m, definitions, id, facts); }
    facts.append(pass.changes[mark..]);
    pass.changes.resize(mark, Fact {0, 0, ..});
    return Failure {..};
}

recursive fn visitLoop(pass: ProofPass&, units: const Module[:], graph: const Graph&, definitions: const u32[:], id: u32, facts: Fact[>..<]&, depth: u32) -> Failure {
    let m .= graph.m;
    let loop_ = m.loopInfo(id);
    for limit in [loop_.first, loop_.end] {
        if limit != 0 {
            let failed = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, limit), facts, depth + 1);
            if failed.node != 0 { return failed; }
        }
    }
    let saved = facts.len;
    if pass.may_shrink { previousShrinks(pass, graph, definitions, graph.vertex(Kind.node, loop_.body), facts, depth + 1); }
    if loop_.kind == core::LoopKind.range && !staleLength(pass, m, definitions, facts[..], loop_.end) {
        pushRangeLoopFacts(units, m, definitions, id, facts);
        pairedCursorGuard(units, m, definitions, id, facts);
        searchMidpoint(units, m, definitions, id, facts);
    } else if loop_.kind == core::LoopKind.array && loop_.pattern != 0 {
        let pattern = m.pattern(loop_.pattern);
        let source = local(m, loop_.first);
        if pattern.tag == core::PatternTag.bind {
            facts.push(Fact {owner: 0, index: 0, witness: loop_.first, element_source: source, element_binding: pattern.a, ..});
        }
    }
    var added: Fact[32] = [Fact {0, 0, ..}; 32];
    var count: i64 = 0;
    collectLoopCarryFacts(units, m, definitions, id, facts, false, added[..], count);
    for ai in 0..count { facts.push(added[ai]); }
    let res = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, loop_.body), facts, depth + 1);
    if res.node != 0 {
        facts.resize(saved, Fact {0, 0, ..});
        return res;
    }
    if loop_.pattern != 0 {
        let pres = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.pattern, loop_.pattern), facts, depth + 1);
        keepInvalidations(facts, saved);
        return pres;
    }
    keepInvalidations(facts, saved);
    return Failure {..};
}

recursive fn visit(pass: ProofPass&, units: const Module[:], graph: const Graph&, definitions: const u32[:], vertex: i64, facts: Fact[>..<]&, depth: u32) -> Failure {
    let m .= graph.m;
    let item = graph.item(vertex);
    if item.kind == squid_check_frozen_core_validation::Kind.node && item.id == 0 { return Failure {..}; }
    if depth >= 1024 && item.kind == squid_check_frozen_core_validation::Kind.node { return Failure {item.id as u32, false, ..}; }
    if item.kind == squid_check_frozen_core_validation::Kind.node {
        let id = item.id as u32;
        let n = m.node(id);
        if pass.epoch != 0 { pass.observed[id] = pass.epoch; }
        if n.tag == core::Tag.suite || n.tag == core::Tag.use_batch || n.tag == core::Tag.block_ {
            return visitSuite(pass, units, graph, definitions, m.children(id), facts, depth, n.tag != core::Tag.use_batch);
        }
        if pass.end != 0 && (n.tag == core::Tag.call || n.tag == core::Tag.reference) {
            let failed = checkRequirements(pass, units, m, definitions, id, facts[..]);
            if failed.node != 0 { return failed; }
        }
        if n.tag == core::Tag.array_op || n.tag == core::Tag.call {
            let count, callback = generator(units, m, id);
            if callback != 0 {
                let failed = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, count), facts, depth + 1);
                if failed.node != 0 { return failed; }
                let saved = facts.len;
                if !staleLength(pass, m, definitions, facts[..], count) {
                    facts.push(Fact {owner: lengthOwner(units, m, origin(m, definitions, count)),
                        index: m.closure(callback).parameter.binding, range_end: local(m, count), loop_end: count, ..});
                }
                let result = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, callback), facts, depth + 1);
                facts.resize(saved, Fact {0, 0, ..});
                return result;
            }
        }
        if pass.end == 0 && n.tag == core::Tag.array_op {
            let op = m.arrayOperation(id);
            if op == collections::Op.get || op == collections::Op.set {
                let args = m.children(id);
                let spec_start = pass.speculative_reqs.len;
                let failed = access(units, m, definitions, id, args[0], args[1], facts[..]);
                if failed.node == 0 || (!failed.impossible && inferAccess(pass, m, definitions, args[0], args[1], facts[..], id)) {
                    commitAccessProof(pass, m.unit, id, spec_start, pass.speculative_reqs.len);
                } else if !pass.opportunistic { return failed; }
            } else if op == collections::Op.slice {
                let args = m.children(id);
                if args.len >= 3 && !staleLength(pass, m, definitions, facts[..], args[2]) {
                    let failed = sliceAccess(units, m, definitions, id, args[0], args[1], args[2], facts[..]);
                    if failed.node == 0 { squid_direct_proven::markProven(m.unit, id); }
                }
            } else {
                let lc = simdOpLaneCount(op);
                if lc != 0 {
                    let args = m.children(id);
                    if args.len >= 2 && provenSimdChunk(units, m, definitions, args[0], args[1], lc, facts[..]) {
                        squid_direct_proven::markProven(m.unit, id);
                    }
                }
            }
        }
        if pass.end == 0 && n.tag == core::Tag.apply {
            var is_st = false;
            var recv: u32 = 0;
            var idx: u32 = 0;
            let lc = matchMethodSimdApply(m, id, is_st, recv, idx);
            if lc != 0 && provenSimdChunk(units, m, definitions, recv, idx, lc, facts[..]) {
                squid_direct_proven::markProven(m.unit, id);
            } else {
                let mrecv, midx, is_poly = methodReadOperands(units, m, id);
                if mrecv != 0 {
                    let spec_start = pass.speculative_reqs.len;
                    let failed = access(units, m, definitions, id, mrecv, midx, facts[..]);
                    if failed.node == 0 || (pass.opportunistic && !is_poly && !failed.impossible && inferAccess(pass, m, definitions, mrecv, midx, facts[..], id)) {
                        commitAccessProof(pass, m.unit, id, spec_start, pass.speculative_reqs.len);
                    }
                }
            }
        }
        if pass.end == 0 && n.tag == core::Tag.call {
            let ci = m.call(id);
            let target = referenceTarget(units, m, ci.target);
            if target.binding != 0 && target.unit != 0 && (target.unit as i64) <= units.len {
                let defining .= units[target.unit - 1];
                let tbody .= defining.body(target.binding);
                if tbody && tbody.is_function {
                    let params = defining.bodyParameters(tbody);
                    if params.len == ci.arguments.len {
                        var marked = false;
                        let inner = squid_direct_function::scratchReturned(defining, tbody.root);
                        if inner != 0 && defining.node(inner).tag == core::Tag.array_op {
                            let lc = simdOpLaneCount(defining.arrayOperation(inner));
                            if lc != 0 {
                                let ich = defining.children(inner);
                                if ich.len >= 2 {
                                    let arr_pb = local(defining, ich[0]);
                                    let idx_pb = local(defining, ich[1]);
                                    var arr_arg: u32 = 0;
                                    var idx_arg: u32 = 0;
                                    for p, pi in params {
                                        if p.binding == arr_pb { arr_arg = ci.arguments[pi]; }
                                        if p.binding == idx_pb { idx_arg = ci.arguments[pi]; }
                                    }
                                    if arr_arg != 0 && idx_arg != 0 && provenSimdChunk(units, m, definitions, arr_arg, idx_arg, lc, facts[..]) {
                                        squid_direct_proven::markProven(m.unit, id);
                                        marked = true;
                                    }
                                }
                            }
                        }
                        if !marked && inlineAccessesProven(units, m, definitions, ci, defining, params, tbody.root, facts[..]) {
                            squid_direct_proven::markProven(m.unit, id);
                        }
                    }
                }
            }
        }
        if n.tag == core::Tag.storage {
            let operation, error = ops::opFromCode(n.c);
            if pass.end == 0 && error == err::Error.none && (operation == ops::Op.read ||
                operation == ops::Op.at || operation == ops::Op.link || operation == ops::Op.replace_at) {
                let args = m.children(id);
                let spec_start = pass.speculative_reqs.len;
                let failed = access(units, m, definitions, id, args[0], args[1], facts[..]);
                if failed.node == 0 || (!failed.impossible && inferAccess(pass, m, definitions, args[0], args[1], facts[..], id)) {
                    commitAccessProof(pass, m.unit, id, spec_start, pass.speculative_reqs.len);
                } else if !pass.opportunistic { return failed; }
            }
            if pass.end == 0 && error == err::Error.none && operation == ops::Op.index {
                let args = m.children(id);
                let failed = access(units, m, definitions, id, args[0], args[1], facts[..]);
                if failed.node == 0 { squid_direct_proven::markProven(m.unit, id); }
            }
            if pass.end == 0 && error == err::Error.none && operation == ops::Op.swap {
                let args = m.children(id);
                let spec_start = pass.speculative_reqs.len;
                let f1 = access(units, m, definitions, id, args[0], args[1], facts[..]);
                let ok1 = f1.node == 0 || (!f1.impossible && inferAccess(pass, m, definitions, args[0], args[1], facts[..], id));
                if !ok1 {
                    pass.speculative_reqs.resize(spec_start, 0);
                    if !pass.opportunistic { return f1; }
                } else {
                    let f2 = access(units, m, definitions, id, args[0], args[2], facts[..]);
                    let ok2 = f2.node == 0 || (!f2.impossible && inferAccess(pass, m, definitions, args[0], args[2], facts[..], id));
                    if ok2 { commitAccessProof(pass, m.unit, id, spec_start, pass.speculative_reqs.len); }
                    else {
                        pass.speculative_reqs.resize(spec_start, 0);
                        if !pass.opportunistic { return f2; }
                    }
                }
            }
            if pass.end == 0 && error == err::Error.none && operation == ops::Op.view {
                let child = visitEdges(pass, units, graph, definitions, vertex, facts, depth);
                if child.node != 0 { return child; }
                let args = m.children(id);
                if args.len >= 3 {
                    var failed = Failure {node: id, ..};
                    if !staleLength(pass, m, definitions, facts[..], args[2]) {
                        failed = viewAccess(units, m, definitions, id, args[0], args[1], args[2], facts[..]);
                    }
                    if failed.node == 0 { squid_direct_proven::markProven(m.unit, id); }
                    else if !pass.opportunistic { return failed; }
                }
                return Failure {..};
            }
            if pass.end == 0 && error == err::Error.none && operation == ops::Op.suffix_view {
                let child = visitEdges(pass, units, graph, definitions, vertex, facts, depth);
                if child.node != 0 { return child; }
                let args = m.children(id);
                if args.len >= 2 {
                    let owner = args[0];
                    let start = args[1];
                    let owner_b = local(m, owner);
                    let path = extractOwnerPath(m, definitions, owner);
                    let inv_pos = lastPathInvalidation(m, definitions, path, facts[..]);
                    let active = facts[if inv_pos >= 0 { inv_pos + 1 } else { 0 }..];
                    var bud: i64 = 128;
                    let lr = lengthRange(units, m, definitions, owner, facts[..], bud);
                    let sr = numberRange(units, m, definitions, start, facts[..], [], bud);
                    if sr.hi <= lr.lo || isLeOwnerLenTerm(units, m, definitions, owner, owner_b, start, active) ||
                        boundedByLength(units, m, definitions, path, start, active) {
                        squid_direct_proven::markProven(m.unit, id);
                    }
                }
                return Failure {..};
            }
            if error == err::Error.none {
                var mutates_len = false;
                match operation {
                    push, push_sized => { mutates_len = true; },
                    push_front => { mutates_len = true; },
                    insert => { mutates_len = true; },
                    truncate => { mutates_len = true; },
                    pop, pop_sized => { mutates_len = true; },
                    pop_front => { mutates_len = true; },
                    remove => { mutates_len = true; },
                    extend => { mutates_len = true; },
                    _ => {},
                }
                if mutates_len {
                    let failed = visitEdges(pass, units, graph, definitions, vertex, facts, depth);
                    if failed.node != 0 { return failed; }
                    let args = m.children(id);
                    if args.len != 0 {
                        let owner, _ = mutationPath(m, args[0]);
                        if owner.binding != 0 { invalidateLength(pass, m, facts, owner.binding, id); }
                    }
                    return Failure {..};
                }
            }
        }
        if pass.end == 0 && n.tag == core::Tag.construct {
            let child = visitEdges(pass, units, graph, definitions, vertex, facts, depth);
            if child.node != 0 { return child; }
            let inv_status = verifyConstructInvariants(units, m, definitions, id, facts[..], pass.may_resize);
            if inv_status > 0 { squid_direct_proven::markInvariantProven(m.unit, id); }
            else if inv_status < 0 && !pass.opportunistic { return Failure { node: id, impossible: true, .. }; }
            return Failure {..};
        }
        if pass.end == 0 && n.tag == core::Tag.update {
            var complete = true;
            let spec_start = pass.speculative_reqs.len;
            let root = m.updateInfo(id).root;
            let selectors = m.updateSelectors(id);
            for step, ordinal in selectors {
                if step.kind == core::UpdateKind.index {
                    if ordinal == 0 {
                        let failed = access(units, m, definitions, id, root, step.index, facts[..]);
                        if failed.node != 0 && (failed.impossible || !inferAccess(pass, m, definitions, root, step.index, facts[..], id)) {
                            if !pass.opportunistic { return failed; }
                            complete = false;
                        }
                    } else {
                        var step_ok = false;
                        let typed_idx = storage::indexLength(m.types, m.typeOf(step.index));
                        if typed_idx.present && step.source_type != 0 {
                            let slen = squid_direct_function::collectionProofLength(m, step.source_type);
                            if squid_direct_function::sameSizedLength(m, slen, typed_idx.value) { step_ok = true; }
                        }
                        if !step_ok {
                            let lit_len, lit_known = literalLengthFromType(m, step.source_type);
                            if lit_known {
                                var b: i64 = 128;
                                let pos = numberRange(units, m, definitions, step.index, facts[..], [], b);
                                if pos.hi < (lit_len as u64) { step_ok = true; }
                                else if pos.lo >= (lit_len as u64) && !pass.opportunistic { return Failure {node: id, impossible: true, selector: ordinal as u32, ..}; }
                            }
                        }
                        if !step_ok && step.source_type != 0 {
                            let min_opt = storage::minLengthOf(m.types, step.source_type);
                            if min_opt.present {
                                var b_min: i64 = 128;
                                let pos = numberRange(units, m, definitions, step.index, facts[..], [], b_min);
                                if pos.hi < (min_opt.value as u64) { step_ok = true; }
                            }
                        }
                        if !step_ok {
                            let p = updatePrefixOwnerPath(m, definitions, id, ordinal);
                            if provenPath(units, m, definitions, p, step.source_type, step.index, facts[..]) ||
                                inferMinimum(pass, m, definitions, p, step.index, facts[..], id) {
                                step_ok = true;
                            }
                        }
                        if !step_ok && ordinal == 1 && selectors[0].kind == core::UpdateKind.field {
                            let p = updatePrefixOwnerPath(m, definitions, id, ordinal);
                            let inv_pos = lastPathInvalidation(m, definitions, p, facts[..]);
                            let active = facts[if inv_pos >= 0 { inv_pos + 1 } else { 0 }..];
                            if provenByInvariantField(units, m, definitions, root, selectors[0].projection, step.index, active) {
                                step_ok = true;
                            }
                        }
                        if !step_ok { if !pass.opportunistic { return Failure {node: id, selector: ordinal as u32, ..}; } complete = false; }
                    }
                }
            }
            let sel_spec_end = pass.speculative_reqs.len;
            // The selector is evaluated before its replacement. A proof for
            // that read cannot also justify the write if the target shrinks.
            let mark = facts.len;
            let child = visitEdges(pass, units, graph, definitions, vertex, facts, depth);
            if child.node != 0 { return child; }
            // The one proof covers every selector. A pop of a nested
            // array can invalidate the last selector alone.
            for &fact in facts[mark..] {
                if fact.invalidated != 0 && keepsLength(m, definitions, local(m, root), fact.invalidated) {
                    complete = false;
                    break;
                }
            }
            if complete { commitAccessProof(pass, m.unit, id, spec_start, sel_spec_end); }
            return Failure {..};
        }
        if n.tag == core::Tag.logical {
            return visitLogical(pass, units, graph, definitions, id, facts, depth);
        }
        if n.tag == core::Tag.if_stmt || n.tag == core::Tag.if_value {
            return visitBranches(pass, units, graph, definitions, id, facts, depth);
        }
        if n.tag == core::Tag.match_ {
            return visitMatch(pass, units, graph, definitions, id, facts, depth);
        }
        if n.tag == core::Tag.spark {
            let sinfo = m.sparkInfo(id);
            if sinfo.is_range && sinfo.pattern != 0 {
                let owner = lengthOwner(units, m, origin(m, definitions, sinfo.end));
                let end = local(m, sinfo.end);
                let pattern = m.pattern(sinfo.pattern);
                if pattern.tag == core::PatternTag.bind {
                    for limit in [sinfo.source, sinfo.end] {
                        let failed = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, limit), facts, depth + 1);
                        if failed.node != 0 { return failed; }
                    }
                    let edims = m.sparkExtraDimCount(id);
                    for dim in 0..edims {
                        for limit in [m.sparkExtraDimStart(id, dim), m.sparkExtraDimEnd(id, dim)] {
                            let failed = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, limit), facts, depth + 1);
                            if failed.node != 0 { return failed; }
                        }
                    }
                    if sinfo.init != 0 {
                        let fi = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, sinfo.init), facts, depth + 1);
                        if fi.node != 0 { return fi; }
                        let fc = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, sinfo.combine), facts, depth + 1);
                        if fc.node != 0 { return fc; }
                    }
                    let saved = facts.len;
                    facts.push(Fact {owner: owner, index: pattern.a, range_end: end, loop_first: sinfo.source, loop_end: sinfo.end, ..});
                    let mx, my, is_min = matchMinExpr(units, m, definitions, sinfo.end);
                    if is_min {
                        let ox = lengthOwner(units, m, origin(m, definitions, mx));
                        if ox != 0 { facts.push(Fact {owner: ox, index: pattern.a, range_end: local(m, mx), loop_first: sinfo.source, loop_end: mx, ..}); }
                        let oy = lengthOwner(units, m, origin(m, definitions, my));
                        if oy != 0 { facts.push(Fact {owner: oy, index: pattern.a, range_end: local(m, my), loop_first: sinfo.source, loop_end: my, ..}); }
                    }
                    for dim in 0..edims {
                        let ds = m.sparkExtraDimStart(id, dim);
                        let de = m.sparkExtraDimEnd(id, dim);
                        let dp = m.pattern(m.sparkExtraDimPattern(id, dim));
                        if dp.tag == core::PatternTag.bind {
                            facts.push(Fact {owner: lengthOwner(units, m, origin(m, definitions, de)), index: dp.a, range_end: local(m, de), loop_first: ds, loop_end: de, ..});
                        }
                    }
                    let res = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, sinfo.body), facts, depth + 1);
                    facts.resize(saved, Fact {0, 0, ..});
                    return res;
                }
            }
        }
        if n.tag == core::Tag.comptime_for && m.extra[n.c + 2] == 4 {
            let cf_first = m.extra[n.c + 3];
            let cf_end = m.extra[n.c + 4];
            for limit in [cf_first, cf_end] {
                let failed = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, limit), facts, depth + 1);
                if failed.node != 0 { return failed; }
            }
            let receiver = lengthOwner(units, m, origin(m, definitions, cf_end));
            let owner = if receiver == 0 { 0 } else { loopOwner(m, definitions, id, receiver) };
            let end_b = local(m, cf_end);
            let saved = facts.len;
            facts.push(Fact {owner: owner, index: n.a, range_end: end_b, loop_first: cf_first, loop_end: cf_end, ..});
            let res = visit(pass, units, graph, definitions, graph.vertex(squid_check_frozen_core_validation::Kind.node, n.b), facts, depth + 1);
            facts.resize(saved, Fact {0, 0, ..});
            return res;
        }
        if n.tag == core::Tag.loop_ {
            return visitLoop(pass, units, graph, definitions, id, facts, depth);
        }
    }

    return visitEdges(pass, units, graph, definitions, vertex, facts, depth);
}

recursive fn visitEdges(pass: ProofPass&, units: const Module[:], graph: const Graph&, definitions: const u32[:], vertex: i64, facts: Fact[>..<]&, depth: u32) -> Failure {
    // Arguments are eager, left to right. Keep their evidence local to
    // this expression. The enclosing statement handles fallthrough.
    let saved = facts.len;
    var eager: i64 = 0;
    if pass.opportunistic && pass.end == 0 {
        let parent = graph.item(vertex);
        if parent.kind == Kind.node {
            let n = graph.m.node(parent.id as u32);
            match n.tag {
                scalar, associated, apply => { if n.b != 0 { eager = 2; } },
                call, product, record, array, array_op, storage => { eager = graph.m.children(parent.id as u32).len; },
                _ => {},
            }
        }
    }
    var slot: i64 = 0;
    while true {
        let child = graph.edge(vertex, slot);
        if !child.present { break; }
        let epoch = pass.epoch;
        let failure = visit(pass, units, graph, definitions, child.value, facts, depth + 1);
        if failure.node != 0 { return failure; }
        slot++;
        if slot < eager { learnReads(pass, graph.m, definitions, graph.item(child.value).id as u32, facts, epoch); }
    }
    if eager > 1 { keepInvalidations(facts, saved); }
    return Failure {..};
}

// What `bindingDefinitions` writes for each binding, one table after another.
let tables: i64 = 6;
let length_shrunk: u32 = 1;
let length_continue: u32 = 2;
let length_break: u32 = 4;
let length_resized: u32 = 8;

fn introduces(definitions: u32[>..<]&, base: i64, binding: u32, node: i64) {
    if definitions[base + binding] == 0 { definitions[base + binding] = node as u32; }
}

fn lengthCarries(m: const Module&, id: u32) -> const core::LoopCarry[:] {
    let node = m.node(id);
    if node.tag != core::Tag.comptime_for { return m.loopCarries(id); }
    let start = m.extra[node.c];
    return m.loop_carries[start..start + m.extra[node.c + 1]];
}

fn bindingDefinitions(m: const Module&, definitions: u32[>..<]&) {
    definitions.resize(m.bindings.len, 0);
    var mutable_binding: bool[>..<] = [];
    mutable_binding.resize(m.bindings.len, false);
    for node, nid in m.nodes {
        if node.tag == core::Tag.bind {
            if definitions[node.a] != 0 { mutable_binding[node.a] = true; }
            definitions[node.a] = node.b;
        } else if node.tag == core::Tag.with_handle {
            for ch in m.children(nid as u32) {
                let cn = m.node(ch);
                if cn.tag == core::Tag.bind { mutable_binding[cn.a] = true; }
            }
        }
    }
    for is_mut, bi in mutable_binding {
        if is_mut { definitions[bi] = 0; }
    }
    for node, nid in m.nodes {
        if node.tag == core::Tag.update && m.updateSelectors(nid as u32).len == 0 && m.updatePath(nid as u32).len == 0 {
            let uinfo = m.updateInfo(nid as u32);
            if uinfo.self_binding != 0 && uinfo.root != 0 && (uinfo.self_binding as i64) < definitions.len && definitions[uinfo.self_binding] == 0 {
                definitions[uinfo.self_binding] = uinfo.root;
            }
        }
    }

    // Five more tables follow: the merge (plus one), the first loop or
    // pattern that introduces a binding, its length type, the storage
    // and jump flags used on backedges, and the first if owning a merge.
    // Slot zero of the flags records any shrink, even without a local owner.
    let bindings = m.bindings.len;
    definitions.resize(tables * bindings, 0);
    for at in 1..bindings {
        definitions[3 * bindings + at] = squid_direct_function::collectionProofLength(m, m.binding(at as u32).ty);
    }
    for merge, i in m.merges {
        let slot = bindings + merge.result;
        if definitions[slot] == 0 { definitions[slot] = i as u32 + 1; }
    }
    let flags = 4 * bindings;
    for node, nid in m.nodes {
        if bindings > 0 && shrinksInPlace(node) {
            let owner = local(m, m.children(nid as u32)[0]);
            definitions[flags] |= length_shrunk;
            definitions[flags + owner] |= length_shrunk;
        } else if node.tag == core::Tag.if_stmt || node.tag == core::Tag.if_value {
            for merge in m.branchMerges(nid as u32) {
                if merge.result != 0 { introduces(definitions, 5 * bindings, merge.result, nid); }
            }
        } else if node.tag == core::Tag.break_ && node.a != 0 && (node.a as i64) < m.nodes.len {
            let target = m.node(node.a);
            if target.tag == core::Tag.loop_ || target.tag == core::Tag.comptime_for {
                let flag = if node.op == core::Op.continue_ { length_continue } else { length_break };
                for carry in lengthCarries(m, node.a) {
                    definitions[flags + carry.iteration] |= flag;
                }
            }
        } else if node.tag == core::Tag.pattern_bind && node.b != 0 {
            let pattern = m.pattern(node.a);
            if pattern.tag != core::PatternTag.product { continue; }
            let rhs = m.node(node.b);
            if rhs.tag != core::Tag.storage && rhs.tag != core::Tag.call && rhs.tag != core::Tag.apply { continue; }
            for part in m.patternChildren(node.a) {
                let pat = m.pattern(part);
                if pat.tag == core::PatternTag.bind { introduces(definitions, 2 * bindings, pat.a, nid); }
            }
        } else if node.tag == core::Tag.loop_ || node.tag == core::Tag.comptime_for {
            for carry in lengthCarries(m, nid as u32) {
                introduces(definitions, 2 * bindings, carry.iteration, nid);
                introduces(definitions, 2 * bindings, carry.outgoing, nid);
            }
        }
    }
}

// A direct yield takes its new state from the step. In a stream input
// adapter or 'helper yield', the generated closure passes the step as an
// argument instead. That driver could substitute a shorter seed.
recursive fn generatedProducer(units: const Module[:], m: const Module&, root: u32, applied: i64 = 0, depth: u32 = 0) -> bool {
    if depth > 4 || root == 0 { return false; }
    let node = m.node(root);
    if node.tag == core::Tag.closure {
        if node.b == 0 { return false; }
        let step = m.closure(root).parameter.binding;
        for site, id in m.nodes {
            if site.tag == core::Tag.apply && local(m, site.b) == step { return false; }
            if site.tag != core::Tag.call && site.tag != core::Tag.contract_method { continue; }
            for arg in m.children(id as u32) {
                if local(m, arg) == step { return false; }
            }
        }
        return true;
    }
    var args: u32[8] = [0; 8];
    var count: i64 = 0;
    var target, field = unwrapCallTarget(units, m, root, args[..], count);
    if node.tag == core::Tag.call { count = node.c; }
    else if count == args.len { return false; }
    if field != 0 && count != 0 {
        if node.tag != core::Tag.project { return false; }
        let receiver = m.types.node(withoutUsage(m, m.typeOf(args[0])));
        if receiver.tag != types::Tag.nominal || m.projection(node.b).variants.len != 0 { return false; }
        target = methodTarget(units, m, receiver.b, field, types::Operator.none, receiver.a);
    }
    if target.binding == 0 || target.unit == 0 || target.unit > units.len { return false; }
    let owner .= units[target.unit - 1];
    let body .= owner.body(target.binding);
    if !body || !body.is_function || owner.bodyParameters(body).len + applied != count { return false; }
    return generatedProducer(units, owner, squid_direct_function::scratchReturned(owner, body.root), 0, depth + 1);
}

fn returnedState(units: const Module[:], m: const Module&, id: u32) -> u32 {
    if m.node(id).tag != core::Tag.call { return 0; }
    let call = m.call(id);
    if call.arguments.len != 1 { return 0; }
    let target = referenceTarget(units, m, call.target);
    if target.binding == 0 || target.unit == 0 || target.unit > units.len { return 0; }
    let owner .= units[target.unit - 1];
    let body .= owner.body(target.binding);
    if !body || !body.is_function { return 0; }
    let parameters = owner.bodyParameters(body);
    let result = squid_direct_function::scratchReturned(owner, body.root);
    if parameters.len != 1 || local(owner, recordMember(owner, result, "value")) != parameters[0].binding { return 0; }
    return call.arguments[0];
}

// A loop carries either one binding or a tuple of bindings. Nonlocal
// jumps wrap this in another tuple with one flag or payload per exit.
fn keptStateField(units: const Module[:], m: const Module&, definitions: const u32[:], exit_id: u32,
    iteration: u32, outer: i64, inner: i64) -> bool {
    var proof = LengthProof { remaining: 256, check_shrinks: true, .. };
    var found = false;
    for n in m.nodes {
        if n.tag != core::Tag.return_ || n.b != exit_id || m.typeOf(n.a) == types::never { continue; }
        var state = returnedState(units, m, n.a);
        for slot in [outer, inner] {
            if slot < 0 { continue; }
            if m.node(state).tag != core::Tag.product || slot >= m.children(state).len { return false; }
            state = m.children(state)[slot];
        }
        if !keepsLengthWithin(m, definitions, local(m, state), iteration, proof) { return false; }
        found = true;
    }
    return found;
}

recursive fn carryStreamLengths(units: const Module[:], m: const Module&, definitions: u32[:], exit_id: u32, seed: u32,
    input: u32, output: u32, parameter: u32, outer: i64 = -1, inner: i64 = -1) -> bool {
    let result = m.pattern(output);
    if result.tag == core::PatternTag.product {
        if inner >= 0 || m.pattern(input).tag != core::PatternTag.product || m.node(seed).tag != core::Tag.product { return false; }
        let before = m.patternChildren(input);
        let after = m.patternChildren(output);
        let items = m.children(seed);
        if before.len != after.len || before.len != items.len { return false; }
        var changed = false;
        for item, i in items {
            var a = outer;
            var b = i;
            if a < 0 { a = i; b = -1; }
            if carryStreamLengths(units, m, definitions, exit_id, item, before[i], after[i], 0, a, b) { changed = true; }
        }
        return changed;
    }
    if result.tag != core::PatternTag.bind || definitions[result.a] != 0 || !storage::arrayElement(m.types, result.ty).present { return false; }
    let initial = local(m, seed);
    if initial == 0 || shortenedInPlace(m, definitions, initial) { return false; }
    // A caller can establish a length with a guard even if the seed
    // has no local allocator (for example an owned function argument).
    var source = definitions[initial];
    if source == 0 { source = seed; }
    var iteration = parameter;
    if input != 0 && m.pattern(input).tag == core::PatternTag.bind { iteration = m.pattern(input).a; }
    if iteration == 0 { return false; }
    if definitions[iteration] != 0 || !keptStateField(units, m, definitions[..], exit_id, iteration, outer, inner) { return false; }
    definitions[iteration] = source;
    definitions[result.a] = source;
    return true;
}

fn streamLengths(units: const Module[:], m: const Module&, definitions: u32[:], suite: u32) -> bool {
    let statements = m.children(suite);
    if statements.len < 3 { return false; }
    let run = m.node(statements[0]);
    let extract = m.node(statements[1]);
    if run.tag != core::Tag.bind || extract.tag != core::Tag.pattern_bind || local(m, extract.b) != run.a { return false; }
    // A fully selected call includes the step and seed as its last
    // arguments. For a method or a local stream these are two applies.
    let finish = m.node(run.b);
    var source = run.b;
    var step: u32 = 0;
    var seed: u32 = 0;
    var applied: i64 = 0;
    if finish.tag == core::Tag.call {
        let args = m.children(run.b);
        if args.len < 2 { return false; }
        step = args[args.len - 2];
        seed = args[args.len - 1];
        applied = 2;
    } else {
        if finish.tag != core::Tag.apply { return false; }
        let open = m.node(finish.a);
        if open.tag != core::Tag.apply { return false; }
        source = origin(m, definitions[..], open.a);
        step = open.b;
        seed = finish.b;
    }
    if m.node(step).tag != core::Tag.closure { return false; }
    let callback = m.closure(step);
    if m.node(callback.body).tag != core::Tag.closure { return false; }
    let body = m.closure(callback.body).body;
    let pattern = m.pattern(extract.a);
    if pattern.tag != core::PatternTag.constructor || m.pattern(pattern.b).tag != core::PatternTag.product { return false; }
    let fields = m.patternChildren(pattern.b);
    let payload = m.types.node(m.pattern(pattern.b).ty);
    if fields.len != 2 || payload.tag != types::Tag.record { return false; }
    let name = m.fieldSpelling(m.types.recordField(payload, 1).name);
    if !name.present || name.value != "value" { return false; }

    let output = m.pattern(fields[1]);
    if output.tag == core::PatternTag.bind {
        if definitions[output.a] != 0 || !storage::arrayElement(m.types, output.ty).present { return false; }
    } else if output.tag != core::PatternTag.product { return false; }
    if !generatedProducer(units, m, source, applied) { return false; }
    var input: u32 = 0;
    if output.tag == core::PatternTag.product {
        for n in m.nodes {
            if n.tag == core::Tag.pattern_bind && n.c == 0 && local(m, n.b) == callback.parameter.binding {
                input = n.a;
                break;
            }
        }
        if input == 0 { return false; }
    }
    return carryStreamLengths(units, m, definitions, body, seed, input, fields[1], callback.parameter.binding);
}

fn propagateForwardedGetters(units: const Module[:], m: const Module&) {
    for n, nid in m.nodes {
        if n.tag != core::Tag.call { continue; }
        let target = referenceTarget(units, m, m.call(nid as u32).target);
        if target.binding == 0 || target.unit == 0 || (target.unit as i64) > units.len { continue; }
        let defining .= units[target.unit - 1];
        let body .= defining.body(target.binding);
        if !body || !body.is_function { continue; }
        let root = squid_direct_function::scratchReturned(defining, body.root);
        if root != 0 && squid_direct_proven::isProven(defining.unit, root) {
            squid_direct_proven::markProven(m.unit, nid as u32);
        }
    }
}

fn checkUnit(units: const Module[:], m: const Module&, pass: ProofPass&) -> Failure, err::Error {
    var any_non_scalar = false;
    for body in m.bodies {
        if body.root != 0 && !body.scalar_only { any_non_scalar = true; break; }
    }
    if !any_non_scalar { return Failure {..}, err::Error.none; }
    pass.observed.resize(0, 0);
    pass.epoch = 0;
    let graph, error = squid_check_frozen_core_validation::initGraph(m);
    if error != err::Error.none { return Failure {..}, error; }
    var definitions: u32[>..<] = [];
    bindingDefinitions(m, definitions);
    pass.may_shrink = m.bindings.len != 0 && (definitions[4 * m.bindings.len] & length_shrunk) != 0;
    pass.may_resize = resizesInPlace(m);
    if pass.may_resize && m.bindings.len != 0 { definitions[4 * m.bindings.len] |= length_resized; }
    if pass.may_shrink {
        pass.observed.resize(m.nodes.len, 0);
        pass.epoch = 1;
    }
    if pass.end == 0 {
        squid_direct_proven::beginUnit(m.unit, m.nodes.len as u32);
        proveFieldScans(units, m, definitions[..]);
        if hasCountingPass(m) { proveHistogramWrites(units, m, definitions[..]); }
    }
    // Canonicalize 1-op length-preserving SIMD/bytes store wrapper calls to their source array arg
    // so `keepsLengthWithin` and loop/merge propagation track array length through stdlib store calls.
    for def_id, bi in definitions[..m.bindings.len] {
        if def_id == 0 { continue; }
        if !storage::arrayElement(m.types, m.binding(bi as u32).ty).present { continue; }
        let src_arg = lengthPreservingStoreCallArg(units, m, def_id);
        if src_arg != 0 && local(m, src_arg) != 0 {
            definitions[bi] = src_arg;
        }
    }
    // Propagate length-preserving allocation definitions through loops and branch merges.
    for _ in 0..4 {
        var changed = false;
        for node, id in m.nodes {
            if node.tag == core::Tag.suite && streamLengths(units, m, definitions[..], id as u32) { changed = true; }
            if node.tag != core::Tag.loop_ { continue; }
            for carry, ordinal in m.loopCarries(id as u32) {
                let ty = m.binding(carry.incoming).ty;
                if pass.may_shrink && carry.incoming != 0 && shortenedInPlace(m, definitions, carry.incoming) { continue; }
                var source = definitions[carry.incoming];
                var hops: i64 = 0;
                while source != 0 && hops < 32 {
                    let next_src, stepped = lengthPreservingStepRoot(m, definitions[..], source);
                    if !stepped { break; }
                    source = next_src;
                    hops++;
                }
                let _, still_step = lengthPreservingStepRoot(m, definitions[..], source);
                if source == 0 || still_step || !storage::arrayElement(m.types, ty).present { continue; }
                if loopKeepsLength(m, definitions[..], id as u32, carry, ordinal, false, pass.may_shrink, units) {
                    if definitions[carry.iteration] == 0 {
                        definitions[carry.iteration] = source;
                        changed = true;
                    }
                    if definitions[carry.outgoing] == 0 && (!m.loopInfo(id as u32).can_exit || loopKeepsLength(m, definitions[..], id as u32, carry, ordinal, true, pass.may_shrink, units)) {
                        definitions[carry.outgoing] = source;
                        changed = true;
                    }
                }
            }
        }
        for merge in m.merges {
            if definitions[merge.result] != 0 { continue; }
            let ty = m.binding(merge.result).ty;
            if !storage::arrayElement(m.types, ty).present { continue; }
            var st = if merge.then_binding != 0 { definitions[merge.then_binding] } else { 0 };
            var se = if merge.else_binding != 0 { definitions[merge.else_binding] } else { 0 };
            var h1: i64 = 0;
            while st != 0 && h1 < 32 {
                let next_st, stepped = lengthPreservingStepRoot(m, definitions[..], st);
                if !stepped { break; }
                st = next_st;
                h1++;
            }
            var h2: i64 = 0;
            while se != 0 && h2 < 32 {
                let next_se, stepped = lengthPreservingStepRoot(m, definitions[..], se);
                if !stepped { break; }
                se = next_se;
                h2++;
            }
            let _, st_step = lengthPreservingStepRoot(m, definitions[..], st);
            if st != 0 && st == se && !st_step {
                definitions[merge.result] = st;
                changed = true;
            }
        }
        if !changed { break; }
    }
    var facts: Fact[>..<] = [];
    for body in m.bodies {
        if body.root == 0 || body.scalar_only { continue; }
        pass.caller = body.binding;
        facts.resize(0, Fact {0, 0, ..});
        let failed = visit(pass, units, graph, definitions[..], graph.vertex(squid_check_frozen_core_validation::Kind.node, body.root), facts, 0);
        if failed.node != 0 {
            return failed, err::Error.none;
        }
    }
    if pass.end != 0 { return Failure {..}, err::Error.none; }
    // In opportunistic caller-facts mode, forwarded getters are propagated in
    // checkProject after surviving speculative sites are committed.
    if !pass.opportunistic || !pass.caller_facts {
        propagateForwardedGetters(units, m);
    }
    return Failure {..}, err::Error.none;
}
