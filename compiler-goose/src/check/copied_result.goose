// A reusable helper can return a copy of the same type as its input.
// Prove that its result is independent of the input's writable storage.
// The caller still checks for views and other retained borrows.
namespace squid_check_check;
namespace ast = squid_parse_ast;
namespace storage = squid_check_storage_types;
namespace types = squid_check_types;
namespace flow = squid_check_capability_flow;
import .check;
import check.capability_flow;
import check.types;
import check.storage_types;
import parse.ast;

// A nested return in an argument could bypass the copy.
recursive fn simpleInput(tree: const ast::Tree&, id: u32, depth: u32 = 0) -> bool {
    if depth > 16 { return false; }
    let n = tree.node(id);
    if n.tag == ast::tag_name || n.tag == ast::tag_unit || n.tag == ast::tag_integer || n.tag == ast::tag_boolean || n.tag == ast::tag_intrinsic || n.tag == ast::tag_constructor_ref { return true; }
    if n.tag == ast::tag_group || n.tag == ast::tag_field_access { return simpleInput(tree, n.a, depth + 1); }
    if n.tag == ast::tag_apply || n.tag == ast::tag_index_access { return simpleInput(tree, n.a, depth + 1) && simpleInput(tree, n.b, depth + 1); }
    if n.tag == ast::tag_unary { return simpleInput(tree, n.b, depth + 1); }
    if n.tag == ast::tag_binary { return simpleInput(tree, n.b, depth + 1) && simpleInput(tree, n.c, depth + 1); }
    if n.tag == ast::tag_field { return n.b == 0 || simpleInput(tree, n.b, depth + 1); }
    if n.tag != ast::tag_product && n.tag != ast::tag_array && n.tag != ast::tag_record { return false; }
    for child in tree.children(id) {
        if !simpleInput(tree, child, depth + 1) { return false; }
    }
    return true;
}

// Look up the selected implementation. A field named copy can alias its receiver.
fn receiverBinding(self_: const Engine&, input: u32, name: u32) -> u32 {
    let receiver = self_.identityOf(input);
    if !receiver.present { return 0; }
    let method .= self_.declaredMember(AssociatedMember { receiver.value, name });
    if !method { return 0; }
    let binding = self_.associated[method].binding;
    if binding == 0 || binding >= self_.bindings.len { return 0; }
    return binding;
}
fn operationBinding(self_: const Engine&, id: u32, prefix: i64 = 0) -> u32 {
    let n = self_.tree.node(id);
    if n.tag == ast::tag_field_access && self_.dispatch_signatures[id] != 0 {
        return receiverBinding(self_, self_.types.head(self_.expr_types[n.a], 0), n.b);
    }
    if n.tag != ast::tag_name { return 0; }
    let path = self_.access_paths[id];
    if path.len != 0 {
        if path.len != prefix + 1 || self_.dispatch_signatures[id] == 0 { return 0; }
        let arrow = self_.types.node(self_.types.head(self_.dispatch_signatures[id], 0));
        if arrow.tag != types::Tag.function { return 0; }
        let index = self_.types.list(path)[prefix];
        if index >= self_.projection_catalog.len { return 0; }
        var input = self_.types.head(arrow.a, 0);
        if self_.types.node(input).tag == types::Tag.usage { input = self_.types.node(input).a; }
        return receiverBinding(self_, input, self_.projection_catalog[index].field);
    }
    let binding = self_.resolved[id];
    if binding == 0 || binding >= self_.bindings.len { return 0; }
    return binding;
}
fn copyOperation(self_: const Engine&, id: u32, prefix: i64 = 0) -> u8 {
    let binding = operationBinding(self_, id, prefix);
    if binding == 0 { return 0; }
    return self_.bindings[binding].capability_parameters.direct_op;
}
// Only physical fields preserve the path to the parameter. Never
// assume that another method with the same spelling reads its receiver.
fn storedParameter(self_: const Engine&, id: u32, param: u32, suffix: i64) -> bool {
    if self_.tree.node(id).tag != ast::tag_name || self_.resolved[id] == 0 || self_.resolved[id] != self_.resolved[param] { return false; }
    let path = self_.types.list(self_.access_paths[id]);
    if path.len <= suffix { return false; }
    for index in path[..path.len - suffix] {
        if index >= self_.projection_catalog.len || self_.projection_catalog[index].variants.len == 0 { return false; }
    }
    return true;
}
fn storedArray(self_: const Engine&, id: u32, param: u32) -> bool {
    if !storedParameter(self_, id, param, 0) { return false; }
    let ty = self_.types.head(self_.expr_types[id], 0);
    return storage::isArray(self_.types, ty) || storage::isOwnedSeq(self_.types, ty);
}
fn storedRead(self_: const Engine&, read: ast::Node, owner: u32, index: u32) -> u8 {
    if !directParameter(self_, read.b, index) { return 0; }
    if read.tag == ast::tag_index_access {
        if storedArray(self_, read.a, owner) { return flow::direct_read; }
        return 0;
    }
    if !storedParameter(self_, read.a, owner, 1) { return 0; }
    let prefix = self_.types.list(self_.access_paths[read.a]).len - 1;
    if self_.dispatch_signatures[read.a] == 0 { return 0; }
    let arrow = self_.types.node(self_.types.head(self_.dispatch_signatures[read.a], 0));
    if arrow.tag != types::Tag.function { return 0; }
    let ty = self_.types.head(arrow.a, 0);
    if self_.types.node(ty).tag == types::Tag.variable { return 0; }
    if !storage::isArray(self_.types, ty) && !storage::isOwnedSeq(self_.types, ty) { return 0; }
    if copyOperation(self_, read.a, prefix) != flow::direct_read { return 0; }
    return flow::direct_read;
}
fn explicitCopy(self_: const Engine&, value: u32) -> bool {
    let id = unwrapGroupNode(self_.tree, value);
    let n = self_.tree.node(id);
    if n.tag == ast::tag_apply {
        let f = self_.tree.node(n.a);
        if f.tag == ast::tag_intrinsic { return self_.pool.get(f.a) == "@copy" && simpleInput(self_.tree, n.b); }
    }
    // A partially applied function keeps its arguments. Count the
    // implicit receiver when checking for a fully applied copy.
    var fn_id = id;
    var argc = 0;
    while self_.tree.node(fn_id).tag == ast::tag_apply {
        fn_id = self_.tree.node(fn_id).a;
        argc += 1;
    }
    let binding = operationBinding(self_, fn_id);
    if binding == 0 { return false; }
    let op = self_.bindings[binding].capability_parameters.direct_op;
    if op != flow::direct_copy && op != flow::copied_result { return false; }
    if self_.tree.node(fn_id).tag == ast::tag_field_access || self_.access_paths[fn_id].len != 0 { argc += 1; }
    if argc == 0 { return false; }
    var ty = self_.bindings[binding].scheme.root;
    for _ in 0..argc {
        let arrow = self_.types.node(ty);
        if arrow.tag != types::Tag.function { return false; }
        ty = arrow.b;
    }
    return self_.types.node(ty).tag != types::Tag.function && simpleInput(self_.tree, id);
}
fn emptyArray(self_: const Engine&, id: u32) -> bool {
    let n = self_.tree.node(id);
    if n.tag == ast::tag_array { return n.b == 0; }
    if n.tag != ast::tag_apply || !simpleInput(self_.tree, n.b) { return false; }
    let head = self_.tree.node(n.a);
    if head.tag == ast::tag_intrinsic { return self_.pool.get(head.a) == "@storage.with_capacity"; }
    return copyOperation(self_, n.a) == flow::direct_empty;
}
// A loop can return a copy, replace its accumulator with a copy or
// append one. Do not follow a second statement that can add another value.
fn copyTraversal(self_: const Engine&, id: u32, name: u32) -> bool {
    let walk = self_.tree.node(id);
    if walk.tag != ast::tag_for_stmt || self_.tree.for_is_in_place(id) || !simpleInput(self_.tree, walk.b) { return false; }
    let end = self_.tree.extra.items[walk.c];
    if end != 0 && !simpleInput(self_.tree, end) { return false; }
    let body_id = self_.tree.extra.items[walk.c + 1];
    let suite = self_.tree.node(body_id);
    if suite.tag != ast::tag_block || suite.c != 0 { return false; }
    let body = self_.tree.children(body_id);
    if body.len == 0 { return false; }
    var start = 0;
    // A failed pattern can skip the append but cannot add a shared item.
    if self_.tree.node(body[0]).tag == ast::tag_let_stmt {
        let pattern = self_.tree.binding(body[0]);
        if pattern.fallback == 0 || !simpleInput(self_.tree, pattern.value) { return false; }
        let skipped = self_.tree.children(pattern.fallback);
        if skipped.len != 1 || self_.tree.node(skipped[0]).tag != ast::tag_continue_stmt { return false; }
        start = 1;
    }
    if body.len != start + 1 && (body.len != start + 2 || self_.tree.node(body[start + 1]).tag != ast::tag_break_stmt) { return false; }
    let action = self_.tree.node(body[start]);
    if name == 0 { return action.tag == ast::tag_function_return_stmt && explicitCopy(self_, action.a); }
    if action.tag != ast::tag_rebind_stmt { return false; }
    let target = self_.tree.node(action.a);
    if target.tag != ast::tag_name || target.a != name || self_.access_paths[action.a].len != 0 { return false; }
    if explicitCopy(self_, action.b) { return true; }
    let append = self_.tree.node(action.b);
    if append.tag != ast::tag_apply || !explicitCopy(self_, append.b) { return false; }
    return appendsTo(self_, append.a, action.a);
}
// Recognize the resolved push method and its underlying primitive.
fn appendsTo(self_: const Engine&, id: u32, target: u32) -> bool {
    let owner = self_.resolved[target];
    if owner == 0 { return false; }
    let head = self_.tree.node(id);
    if head.tag == ast::tag_name {
        return self_.resolved[id] == owner && self_.access_paths[id].len == 1 && copyOperation(self_, id) == flow::direct_append;
    }
    if head.tag != ast::tag_apply || self_.tree.node(head.b).tag != ast::tag_name ||
        self_.resolved[head.b] != owner || self_.access_paths[head.b].len != 0 { return false; }
    let op = self_.tree.node(head.a);
    return op.tag == ast::tag_intrinsic && self_.pool.get(op.a) == "@storage.push";
}
// Reading from a copied array transfers its element. For an inferred
// receiver, postpone this decision until the selected method and the
// receiver's ownership are both known. A view keeps its original source.
fn copiedRead(self_: const Engine&, receiver: u32, method: u32) -> u8 {
    let source = self_.types.head(self_.expr_types[receiver], 0);
    if method != 0 && self_.types.node(source).tag == types::Tag.variable {
        return flow::copied_read;
    }
    if method != 0 {
        let binding = receiverBinding(self_, source, method);
        if binding == 0 || self_.bindings[binding].capability_parameters.direct_op != flow::direct_read { return 0; }
    }
    if !storage::isArray(self_.types, source) && !storage::isOwnedSeq(self_.types, source) {
        let node = self_.types.node(source);
        if method == 0 || node.tag != types::Tag.nominal || storage::identity(node.a, node.b).present { return 0; }
    }
    return flow::copied_result;
}
// Scalars and variants with no payload cannot retain an argument.
fn readOnlyExpression(self_: const Engine&, id: u32) -> bool {
    if id >= self_.expr_types.len || self_.expr_types[id] == 0 { return false; }
    return readOnlyType(self_, self_.expr_types[id]);
}
fn readOnlyType(self_: const Engine&, value: u32) -> bool {
    let ty = self_.types.node(self_.types.head(value, 0));
    if types::isNumeric(ty.tag) || ty.tag == types::Tag.boolean || ty.tag == types::Tag.unit { return true; }
    if ty.tag != types::Tag.nominal { return false; }
    let index = self_.nominalIndex(Identity {ty.a, ty.b});
    if !index.present || self_.nominals[index.value].constructors.len == 0 { return false; }
    for ctor in self_.types.list(self_.nominals[index.value].constructors) {
        if self_.constructors[ctor].payload != 0 { return false; }
    }
    return true;
}
// The receiver can be a named copy, a temporary, or an element of
// an array of copies.
recursive fn copiedValue(self_: const Engine&, value: u32, seed: u32 = 0, depth: u32 = 0) -> u8 {
    if depth > 16 { return 0; }
    let id = unwrapGroupNode(self_.tree, value);
    if explicitCopy(self_, id) { return flow::copied_result; }
    let n = self_.tree.node(id);
    if n.tag == ast::tag_apply && self_.tree.node(n.a).tag == ast::tag_constructor_ref {
        return copiedValue(self_, n.b, 0, depth + 1);
    }
    // Each slot must be a separate copy. Repeating one named copy
    // twice would still give both slots the same writable storage.
    if n.tag == ast::tag_array || n.tag == ast::tag_product || n.tag == ast::tag_record {
        let items = self_.tree.children(id);
        var copied = false;
        for item in items {
            var value_id = item;
            if n.tag == ast::tag_record { value_id = self_.tree.node(item).b; }
            if value_id == 0 { return 0; }
            if readOnlyExpression(self_, value_id) && simpleInput(self_.tree, value_id) { continue; }
            if copiedValue(self_, value_id, 0, depth + 1) != flow::copied_result { return 0; }
            copied = true;
        }
        if !copied { return 0; }
        return flow::copied_result;
    }
    var name: u32 = 0;
    if seed != 0 { name = self_.tree.node(seed).a; }
    if n.tag == ast::tag_name && name != 0 && n.a == name && self_.access_paths[id].len == 0 { return flow::copied_result; }
    if n.tag != ast::tag_apply && n.tag != ast::tag_index_access { return 0; }
    if !simpleInput(self_.tree, n.b) { return 0; }
    var receiver = n.a;
    var method: u32 = 0;
    if n.tag == ast::tag_apply {
        let field = self_.tree.node(n.a);
        if field.tag == ast::tag_name {
            let base = self_.resolved[n.a];
            let path = self_.access_paths[n.a];
            if name == 0 || base == 0 || self_.bindings[base].name != name || path.len != 1 { return 0; }
            let index = self_.types.list(path)[0];
            if index >= self_.projection_catalog.len { return 0; }
            return copiedRead(self_, seed, self_.projection_catalog[index].field);
        }
        if field.tag != ast::tag_field_access { return 0; }
        receiver = field.a;
        method = field.b;
    }
    if copiedValue(self_, receiver, seed, depth + 1) != flow::copied_result { return 0; }
    return copiedRead(self_, receiver, method);
}
// The local block of a comprehension returns its accumulator.
// A source function can return either the collection or one item.
recursive fn copiedBody(self_: const Engine&, id: u32, local_block: bool) -> u8 {
    let suite = self_.tree.node(id);
    if suite.tag != ast::tag_block || suite.c != 0 { return 0; }
    let parts = self_.tree.children(id);
    if parts.len == 0 || parts.len > 3 { return 0; }
    let exit = self_.tree.node(parts[parts.len - 1]);
    if local_block {
        if exit.tag != ast::tag_return_stmt { return 0; }
    } else if exit.tag != ast::tag_function_return_stmt { return 0; }
    if parts.len == 1 { return copiedValue(self_, exit.a); }
    // An early return is independent only if it and the fallthrough
    // both detach their result, with no possible exit in the guard.
    if !local_block && self_.tree.node(parts[0]).tag == ast::tag_if_stmt {
        for part in parts[..parts.len - 1] {
            let branch = self_.tree.node(part);
            if branch.tag != ast::tag_if_stmt || branch.c != 0 || !simpleInput(self_.tree, branch.a) ||
                copiedBody(self_, branch.b, false) != flow::copied_result { return 0; }
        }
        if copiedValue(self_, exit.a) == flow::copied_result { return flow::copied_result; }
        return 0;
    }
    if parts.len == 2 && emptyArray(self_, exit.a) && copyTraversal(self_, parts[0], 0) { return flow::copied_result; }
    let seed = self_.tree.node(parts[0]);
    if seed.tag != ast::tag_let_stmt || self_.tree.node(seed.a).tag != ast::tag_pattern_name || self_.tree.binding(parts[0]).fallback != 0 { return 0; }
    if parts.len == 2 {
        if simpleInput(self_.tree, seed.b) && explicitCopy(self_, exit.a) { return flow::copied_result; }
        if !explicitCopy(self_, seed.b) && (local_block || copiedBody(self_, seed.b, true) != flow::copied_result) { return 0; }
    } else if !emptyArray(self_, seed.b) || !copyTraversal(self_, parts[1], self_.tree.node(seed.a).a) { return 0; }
    // A loop rebinds the accumulator. Its result has a new binding
    // under the same name, in the same scope as the initializer.
    return copiedValue(self_, exit.a, seed.a);
}
fn copiedResult(self_: const Engine&, root: u32) -> u8 {
    var id = root;
    while self_.tree.node(id).tag == ast::tag_lambda { id = self_.tree.node(id).b; }
    id = unwrapGroupNode(self_.tree, id);
    if self_.tree.node(id).tag != ast::tag_block { return copiedValue(self_, id); }
    let value = copiedBody(self_, id, false);
    if value != 0 { return value; }
    return copiedBody(self_, id, true);
}

fn parameterBit(params: const u32[:], binding: u32) -> u32 {
    if binding == 0 { return 0; }
    for param, i in params { if param == binding { return (1 as u32) << (i as! u32); } }
    return 0;
}
// Mark a parameter only when every use goes through a copy. Named
// temporaries and argument order do not affect that property. Check
// both branches, and give up on unrecognised expressions.
recursive fn copyUses(self_: const Engine&, id: u32, params: const u32[:], copied: u32&, shared: u32&, depth: u32 = 0) -> bool {
    if depth > 16 { return false; }
    let n = self_.tree.node(id);
    if n.tag == ast::tag_name {
        shared |= parameterBit(params, self_.resolved[id]);
        return true;
    }
    if n.tag == ast::tag_apply {
        let op = self_.tree.node(n.a);
        let primitive = op.tag == ast::tag_intrinsic && self_.pool.get(op.a) == "@copy";
        if primitive || (op.tag == ast::tag_name && self_.access_paths[n.a].len == 0 && copyOperation(self_, n.a) == flow::direct_copy) {
            let item = unwrapGroupNode(self_.tree, n.b);
            if self_.tree.node(item).tag == ast::tag_name && self_.access_paths[item].len == 0 {
                copied |= parameterBit(params, self_.resolved[item]);
                return true;
            }
        }
    }
    if n.tag == ast::tag_if_stmt || n.tag == ast::tag_if_expr {
        for child in [n.a, n.b, n.c] {
            if child != 0 && !copyUses(self_, child, params, copied, shared, depth + 1) { return false; }
        }
        return true;
    }
    if n.tag == ast::tag_group || n.tag == ast::tag_field_access || n.tag == ast::tag_function_return_stmt {
        return copyUses(self_, n.a, params, copied, shared, depth + 1);
    }
    if n.tag == ast::tag_let_stmt && self_.tree.binding(id).fallback == 0 {
        return copyUses(self_, self_.tree.binding(id).value, params, copied, shared, depth + 1);
    }
    if n.tag == ast::tag_apply || n.tag == ast::tag_index_access {
        return copyUses(self_, n.a, params, copied, shared, depth + 1) && copyUses(self_, n.b, params, copied, shared, depth + 1);
    }
    if n.tag == ast::tag_field && n.b != 0 {
        return copyUses(self_, n.b, params, copied, shared, depth + 1);
    }
    if n.tag == ast::tag_product || n.tag == ast::tag_array || n.tag == ast::tag_record || (n.tag == ast::tag_block && n.c == 0) {
        for child in self_.tree.children(id) {
            if !copyUses(self_, child, params, copied, shared, depth + 1) { return false; }
        }
        return true;
    }
    return n.tag == ast::tag_integer || n.tag == ast::tag_boolean || n.tag == ast::tag_unit || n.tag == ast::tag_intrinsic || n.tag == ast::tag_constructor_ref;
}
fn copiedInputs(self_: const Engine&, root: u32) -> u32 {
    var params: u32[32] = [0;32];
    var count: i64 = 0;
    var at = root;
    while self_.tree.node(at).tag == ast::tag_lambda && count < params.len {
        let lambda = self_.tree.node(at);
        params[count] = self_.resolved[lambda.a];
        count += 1;
        at = lambda.b;
    }
    if count == 0 { return 0; }
    var copied: u32 = 0;
    var shared: u32 = 0;
    if !copyUses(self_, at, params[..count], copied, shared) { return 0; }
    return copied & ~shared;
}
