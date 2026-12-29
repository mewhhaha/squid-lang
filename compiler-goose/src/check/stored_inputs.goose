// Infer ownership transfers while argument bindings and the selected
// operations are available. Callers apply the summary to concrete types,
// including calls through a dependency interface.
namespace squid_check_check;
namespace ast = squid_parse_ast;
namespace iface = squid_reuse_principal_interface;
namespace types = squid_check_types;
namespace effects = squid_check_effects;
namespace flow = squid_check_capability_flow;
namespace ops = squid_check_storage_ops;
namespace storage = squid_check_storage_types;
import .check;
import .copied_result;
import check.capability_flow;
import check.effects;
import check.storage_types;
import check.types;
import check.storage_ops;
import parse.ast;
import reuse.principal_interface;

// Track the inputs an owning call can install in its result. A value
// installed once can move on its last use. Installing a value twice
// leaves the result with shared elements, even on the last use.
enum UseSite { read, store, unknown }
struct StoreInputs {
    bindings: u32[32] = [0; 32],
    count: i64 = 0,
    sources: u32[32] = [0; 32],
    installed: u32 = 0,
    owner: u32 = 0,
    function_id: u32 = 0,
    arity: i64 = 0,
    assuming: u32 = 0,
    recurred: bool = false,
    non_escaping: bool = false,
    budget: i64 = 512,
}

// One bit per argument or local. Only paths that can reach the next
// statement participate in its overlap check. Two mutually exclusive
// returns may therefore move the same value.
struct Stores {
    live: u32 = 0,
    returned: u32 = 0,
    jumped: u32 = 0,
    jumps: bool = false,
    shared: u32 = 0,
    exits: bool = false,
}
fn unknownStores() -> Stores { return Stores { shared: 0xffffffff, .. }; }
fn storeAt(mask: u32, site: UseSite) -> Stores {
    if site == UseSite.read { return Stores {}; }
    if site == UseSite.store { return Stores { live: mask, .. }; }
    return Stores { shared: mask, .. };
}
fn appendStores(a: Stores&, b: Stores) {
    if a.exits { return; }
    a.shared |= b.shared | (a.live & (b.live | b.returned | b.jumped));
    if b.jumps { a.jumps = true; a.jumped |= a.live | b.jumped; }
    a.returned |= b.returned;
    a.live |= b.live;
    if b.exits { a.returned |= a.live; a.live = 0; a.exits = true; }
}
fn alternateStores(a: Stores&, b: Stores) {
    a.live |= b.live;
    a.jumped |= b.jumped;
    a.jumps = a.jumps || b.jumps;
    a.returned |= b.returned;
    a.shared |= b.shared;
    a.exits = a.exits && b.exits;
}

fn variableItem(self_: const Engine&, id: u32) -> bool {
    if id >= self_.expr_types.len || self_.expr_types[id] == 0 { return false; }
    let ty = self_.types.node(self_.types.head(self_.expr_types[id], 0));
    return ty.tag == types::Tag.variable || ty.tag == types::Tag.rigid || ty.tag == types::Tag.bound;
}
// Destructuring does not copy an item. Keep the newly bound names in
// the overlap check even when their source is a freshly built tuple.
recursive fn trackPattern(self_: const Engine&, inputs: StoreInputs&, id: u32, depth: u32, carries: bool) -> bool {
    if id == 0 { return true; }
    if depth > 64 || inputs.budget <= 0 { return false; }
    inputs.budget -= 1;
    let n = self_.tree.node(id);
    if n.tag == ast::tag_rebind_let {
        if n.b != 0 { return false; }
        return trackPattern(self_, inputs, n.a, depth + 1, carries);
    }
    if n.tag == ast::tag_pattern_product || n.tag == ast::tag_pattern_array || n.tag == ast::tag_pattern_record {
        for child in self_.tree.children(id) {
            if !trackPattern(self_, inputs, child, depth + 1, carries) { return false; }
        }
        return true;
    }
    if n.tag == ast::tag_pattern_constructor || (n.tag == ast::tag_pattern_field && n.b != 0) {
        return trackPattern(self_, inputs, n.b, depth + 1, carries);
    }
    if self_.resolved[id] == 0 || (!carries && !variableItem(self_, id)) { return true; }
    if inputs.count >= inputs.bindings.len { return false; }
    inputs.bindings[inputs.count] = self_.resolved[id];
    inputs.count += 1;
    return true;
}

// A branch join has a fresh name, but can still denote the value from
// either arm. A right-hand self on a whole binding denotes its old value.
recursive fn storeSources(self_: const Engine&, inputs: StoreInputs&, binding: u32, depth: u32) -> u32 {
    if binding == 0 { return 0; }
    if depth > 64 || inputs.budget <= 0 { inputs.budget = 0; return 0; }
    for param, index in inputs.bindings[..inputs.count] {
        if param == binding { return ((1 as u32) << (index as! u32)) | inputs.sources[index]; }
    }
    let b = self_.bindings[binding];
    if b.name == self_.self_name && b.declaration != 0 {
        let marker = self_.rebindings[b.declaration];
        if marker.self_binding == binding && marker.path.len == 0 {
            inputs.budget -= 1;
            return storeSources(self_, inputs, marker.root, depth + 1);
        }
    }
    if b.predecessor == 0 { return 0; }
    // Merges are appended in the order their result bindings are created.
    var low: i64 = 0;
    var high = self_.merges.len;
    while low < high {
        let mid = low + (high - low) / 2;
        let edge = self_.merges[mid];
        if edge.result < binding { low = mid + 1; continue; }
        if edge.result > binding { high = mid; continue; }
        inputs.budget -= 1;
        let left = storeSources(self_, inputs, edge.then_binding, depth + 1);
        return left | storeSources(self_, inputs, edge.else_binding, depth + 1);
    }
    return 0;
}

recursive fn inputStores(self_: const Engine&, inputs: StoreInputs&, id: u32, use: UseSite, depth: u32) -> Stores {
    if id == 0 { return Stores {}; }
    if depth > 64 || inputs.budget <= 0 { return unknownStores(); }
    inputs.budget -= 1;
    let n = self_.tree.node(id);
    if n.tag == ast::tag_name || (n.tag == ast::tag_field && n.b == 0) {
        let mask = storeSources(self_, inputs, self_.resolved[id], depth);
        if inputs.budget <= 0 { return unknownStores(); }
        if use == UseSite.store && readOnlyExpression(self_, id) { return Stores {}; }
        if use == UseSite.store { inputs.installed |= mask; }
        if mask == 0 { return Stores {}; }
        if self_.access_paths[id].len > 0 && use != UseSite.read {
            for field in self_.types.list(self_.access_paths[id]) {
                if field >= self_.projection_catalog.len || self_.projection_catalog[field].variants.len == 0 {
                    return storeAt(mask, UseSite.unknown);
                }
            }
        }
        return storeAt(mask, use);
    }
    if n.tag == ast::tag_field { return inputStores(self_, inputs, n.b, use, depth + 1); }
    if n.tag == ast::tag_boolean || n.tag == ast::tag_unit || n.tag == ast::tag_integer ||
        n.tag == ast::tag_float || n.tag == ast::tag_string || n.tag == ast::tag_intrinsic ||
        n.tag == ast::tag_constructor_ref || n.tag == ast::tag_type_witness { return Stores {}; }
    if n.tag == ast::tag_break_stmt || n.tag == ast::tag_continue_stmt {
        for edge in self_.loop_exits {
            if edge.node != id { continue; }
            var flow = Stores { exits: true, jumps: true, .. };
            for binding in self_.types.list(edge.bindings) {
                let mask = storeSources(self_, inputs, binding, depth + 1);
                inputs.installed |= mask;
                flow.shared |= flow.jumped & mask;
                flow.jumped |= mask;
            }
            return flow;
        }
        return unknownStores();
    }
    if n.tag == ast::tag_group { return inputStores(self_, inputs, n.a, use, depth + 1); }
    if n.tag == ast::tag_return_stmt { return inputStores(self_, inputs, n.a, UseSite.unknown, depth + 1); }
    if n.tag == ast::tag_function_return_stmt {
        var flow = inputStores(self_, inputs, n.a, UseSite.store, depth + 1);
        flow.returned |= flow.live;
        flow.live = 0;
        flow.exits = true;
        return flow;
    }
    if (n.tag == ast::tag_block && n.c == 0) || n.tag == ast::tag_product || n.tag == ast::tag_array || n.tag == ast::tag_record {
        var flow = Stores {};
        for child in self_.tree.children(id) { appendStores(flow, inputStores(self_, inputs, child, use, depth + 1)); }
        return flow;
    }
    if n.tag == ast::tag_let_stmt {
        // Count uses of the temporary as well as uses of its inputs.
        // `let x = @copy row` still creates only one row for `#[x,x]`.
        let decl = self_.tree.binding(id);
        var flow = inputStores(self_, inputs, decl.value, UseSite.store, depth + 1);
        let local = inputs.count;
        if !trackPattern(self_, inputs, decl.pattern, depth + 1, (flow.live & ~inputs.owner) != 0) { return unknownStores(); }
        // Reading a field into a temporary is not itself a store. With
        // one binding we can attribute its later stores to the source.
        var alias_rhs = decl.value;
        while self_.tree.node(alias_rhs).tag == ast::tag_group { alias_rhs = self_.tree.node(alias_rhs).a; }
        if inputs.count == local + 1 && self_.tree.node(alias_rhs).tag == ast::tag_name &&
            self_.access_paths[alias_rhs].len == 0 && (flow.live & inputs.owner) == 0 {
            inputs.sources[local] = flow.live;
            flow.live = 0;
        }
        if decl.fallback != 0 {
            var failed = inputStores(self_, inputs, decl.fallback, UseSite.unknown, depth + 1);
            failed.exits = false;
            appendStores(flow, failed);
        }
        return flow;
    }
    if n.tag == ast::tag_rebind_stmt {
        if self_.tree.node(n.a).tag == ast::tag_pattern_product {
            let flow = inputStores(self_, inputs, n.b, UseSite.store, depth + 1);
            if !trackPattern(self_, inputs, n.a, depth + 1, (flow.live & ~inputs.owner) != 0) { return unknownStores(); }
            return flow;
        }
        // A whole-binding assignment only stores the right-hand side.
        // Any use of the old value is explicit there (including self).
        // A field/index rebind copies the remaining fields of its root into
        // the new SSA binding, so mark the root as unknown even when the
        // updated field itself has a read-only scalar type.
        var flow = Stores {};
        let whole = self_.tree.node(n.a).tag == ast::tag_name && self_.rebindings[id].path.len == 0;
        if !whole {
            let root_mask = storeSources(self_, inputs, self_.rebindings[id].root, depth);
            if root_mask != 0 { appendStores(flow, storeAt(root_mask, UseSite.unknown)); }
            appendStores(flow, inputStores(self_, inputs, n.a, UseSite.unknown, depth + 1));
        }
        var site = UseSite.unknown;
        let rhs = self_.tree.node(n.b);
        if whole || variableItem(self_, n.b) || self_.tree.node(n.a).tag == ast::tag_index_access || rhs.tag == ast::tag_apply ||
            rhs.tag == ast::tag_array || rhs.tag == ast::tag_record || rhs.tag == ast::tag_product { site = UseSite.store; }
        appendStores(flow, inputStores(self_, inputs, n.b, site, depth + 1));
        if whole && !readOnlyExpression(self_, n.b) && (variableItem(self_, n.b) || (flow.live & ~inputs.owner) != 0) {
            if inputs.count >= inputs.bindings.len { return unknownStores(); }
            inputs.bindings[inputs.count] = self_.resolved[id];
            inputs.count += 1;
        }
        return flow;
    }
    if n.tag == ast::tag_if_stmt || n.tag == ast::tag_if_expr || n.tag == ast::tag_comptime_if {
        var first = Stores {};
        if n.tag != ast::tag_comptime_if { first = inputStores(self_, inputs, n.a, UseSite.read, depth + 1); }
        var branch = inputStores(self_, inputs, n.b, use, depth + 1);
        alternateStores(branch, inputStores(self_, inputs, n.c, use, depth + 1));
        appendStores(first, branch);
        return first;
    }
    if n.tag == ast::tag_if_let_stmt {
        var first = inputStores(self_, inputs, n.b, UseSite.store, depth + 1);
        if !trackPattern(self_, inputs, n.a, depth + 1, (first.live & ~inputs.owner) != 0) { return unknownStores(); }
        var branch = inputStores(self_, inputs, self_.tree.extra.items[n.c], use, depth + 1);
        alternateStores(branch, inputStores(self_, inputs, self_.tree.extra.items[n.c+1], use, depth + 1));
        appendStores(first, branch);
        return first;
    }
    if n.tag == ast::tag_case_expr {
        let indices = self_.tree.extra.items[..];
        var first = Stores {};
        for input in self_.tree.list(ast::List {indices[n.a], indices[n.a+1], ..}) {
            let isite = if readOnlyExpression(self_, input) { UseSite.read } else { UseSite.unknown };
            appendStores(first, inputStores(self_, inputs, input, isite, depth + 1));
        }
        var cases = Stores { exits: true, .. };
        for arm in self_.tree.list(ast::List {n.b, n.c, ..}) {
            let at = self_.tree.node(arm).c;
            var branch = inputStores(self_, inputs, indices[at], UseSite.read, depth + 1);
            appendStores(branch, inputStores(self_, inputs, indices[at+1], use, depth + 1));
            alternateStores(cases, branch);
        }
        appendStores(first, cases);
        return first;
    }
    if n.tag == ast::tag_forever_stmt || n.tag == ast::tag_while_stmt || n.tag == ast::tag_for_stmt || n.tag == ast::tag_range_stmt {
        var first = Stores {};
        var loop_body = n.a;
        var repeats = true;
        if n.tag == ast::tag_for_stmt {
            var src_site = UseSite.unknown;
            if inputs.non_escaping && n.b < self_.expr_types.len && self_.expr_types[n.b] != 0 {
                let elem = storage::loopElement(self_.types, self_.types.head(self_.expr_types[n.b], 0));
                if elem.present && readOnlyType(self_, elem.value) { src_site = UseSite.read; }
            }
            first = inputStores(self_, inputs, n.b, src_site, depth + 1);
            let end = self_.tree.extra.items[n.c];
            appendStores(first, inputStores(self_, inputs, end, UseSite.read, depth + 1));
            if end != 0 && self_.tree.node(n.b).tag == ast::tag_integer && self_.tree.node(end).tag == ast::tag_integer {
                let lo = ast::integerMagnitude(self_.tree.node(n.b));
                let hi = ast::integerMagnitude(self_.tree.node(end));
                repeats = hi > lo && hi - lo > 1;
            }
            loop_body = self_.tree.extra.items[n.c + 1];
        }
        if n.tag == ast::tag_range_stmt {
            first = inputStores(self_, inputs, n.a, UseSite.read, depth + 1);
            appendStores(first, inputStores(self_, inputs, n.b, UseSite.read, depth + 1));
            loop_body = n.c;
        }
        if n.tag == ast::tag_while_stmt {
            first = inputStores(self_, inputs, n.a, UseSite.read, depth + 1);
            first.shared |= first.live;
            loop_body = n.b;
        }
        // Locals born inside the loop are fresh on each iteration.
        var across: u32 = 0xffffffff;
        if inputs.count < 32 { across = ((1 as u32) << (inputs.count as! u32)) - 1; }
        // A loop moves its inputs into the first iteration, then passes
        // their replacements to the next iteration or out of the loop.
        // Count each of these moves once, even when the loop can be empty.
        let range = self_.loop_ranges[id];
        let carries = self_.loop_carries[range.start..range.start + range.len];
        let local = inputs.count;
        for carry in carries {
            if readOnlyType(self_, self_.bindings[carry.incoming].ty) { continue; }
            if inputs.count >= inputs.bindings.len { return unknownStores(); }
            let mask = storeSources(self_, inputs, carry.incoming, depth + 1);
            if (mask & ~inputs.owner) == 0 { continue; }
            inputs.installed |= mask;
            appendStores(first, storeAt(mask, UseSite.store));
            inputs.bindings[inputs.count] = carry.iteration;
            inputs.count += 1;
        }
        let end = inputs.count;
        var body = inputStores(self_, inputs, loop_body, use, depth + 1);
        var index = local;
        for carry in carries {
            if index >= end || inputs.bindings[index] != carry.iteration { continue; }
            let mask = storeSources(self_, inputs, carry.backedge, depth + 1);
            inputs.installed |= mask;
            appendStores(body, storeAt(mask, UseSite.store));
            inputs.bindings[index] = carry.outgoing;
            index += 1;
        }
        body.live = (body.live | body.jumped) & across;
        body.returned &= across;
        body.jumped = 0;
        body.jumps = false;
        if repeats { body.shared |= body.live; }
        body.exits = false;
        appendStores(first, body);
        return first;
    }
    if n.tag == ast::tag_lambda {
        let body = inputStores(self_, inputs, n.b, UseSite.unknown, depth + 1);
        return Stores { shared: body.live | body.returned | body.shared, .. };
    }
    var site = use;
    if readOnlyExpression(self_, id) { site = UseSite.read; }
    if n.tag == ast::tag_index_access {
        let receiver_site = if site == UseSite.read { UseSite.read } else { UseSite.unknown };
        var first = inputStores(self_, inputs, n.a, receiver_site, depth + 1);
        appendStores(first, inputStores(self_, inputs, n.b, UseSite.read, depth + 1));
        return first;
    }
    if n.tag == ast::tag_field_access {
        let field = self_.projection_resolved[id];
        if field == 0 || field >= self_.projection_catalog.len || self_.projection_catalog[field].variants.len == 0 {
            return inputStores(self_, inputs, n.a, UseSite.unknown, depth + 1);
        }
        return inputStores(self_, inputs, n.a, site, depth + 1);
    }
    if n.tag == ast::tag_binary || n.tag == ast::tag_unary {
        if site == UseSite.store { return unknownStores(); }
        var flow = inputStores(self_, inputs, n.b, site, depth + 1);
        if n.tag == ast::tag_binary { appendStores(flow, inputStores(self_, inputs, n.c, site, depth + 1)); }
        return flow;
    }
    if n.tag != ast::tag_apply { return unknownStores(); }
    var args: u32[32] = [0; 32];
    var arity: i64 = 0;
    var head = id;
    while self_.tree.node(head).tag == ast::tag_apply {
        if arity >= 32 { return unknownStores(); }
        args[arity] = self_.tree.node(head).b;
        arity += 1;
        head = self_.tree.node(head).a;
    }
    let op = self_.tree.node(head);
    if op.tag == ast::tag_constructor_ref {
        if arity != 1 { return unknownStores(); }
        return inputStores(self_, inputs, n.b, site, depth + 1);
    }
    var prefix: i64 = 0;
    if self_.access_paths[head].len > 1 { prefix = self_.access_paths[head].len - 1; }
    let binding = operationBinding(self_, head, prefix);
    let has_recv = self_.access_paths[head].len != 0 || op.tag == ast::tag_field_access;
    var one: u32 = 0;
    var read: u32 = 0;
    if op.tag == ast::tag_intrinsic {
        let name = self_.pool.get(op.a);
        let operation = ops::lookup(name);
        if operation.present {
            let code = operation.value;
            if arity != ops::arity(code) { return unknownStores(); }
            // The output and any extracted element partition the old
            // array. Extend copies the source items into its destination.
            match code {
                push, push_front, push_sized, concat => { one = 3; },
                insert, replace_at => { one = 5; },
                swap, truncate, reserve => { one = 1; },
                extend => {
                    one = 1;
                    if !inputs.non_escaping {
                        read = 2;
                    } else if arity >= 2 && args[0] < self_.expr_types.len && self_.expr_types[args[0]] != 0 {
                        let elem = storage::loopElement(self_.types, self_.types.head(self_.expr_types[args[0]], 0));
                        if elem.present && readOnlyType(self_, elem.value) { read = 2; }
                    }
                },
                copy => { read = 1; },
                _ => {},
            }
        }
        if name == "@array.concat" && arity == 2 { one = 3; }
        if name == "@flat.scalar" { read = 1; }
    } else if binding != 0 {
        let fields = self_.bindings[binding].capability_parameters;
        one = fields.stores_once;
        if inputs.non_escaping {
            let total_args = arity + (if has_recv { 1 } else { 0 });
            if fields.non_escaping_arity != 0 && total_args >= (fields.non_escaping_arity as i64) {
                read = fields.non_escaping_inputs;
            }
            if binding == inputs.function_id {
                if total_args != inputs.arity { return unknownStores(); }
                read = inputs.assuming;
                inputs.recurred = true;
            }
        } else {
            read = fields.unstored_inputs;
            if binding == inputs.function_id {
                if arity != inputs.arity { return unknownStores(); }
                one = inputs.assuming;
                inputs.recurred = true;
            }
            if self_.bindings[binding].kind == iface::Kind.parameter {
                var ty = self_.types.head(self_.expr_types[head], 0);
                for pos in 0..arity {
                    let arrow = self_.types.node(ty);
                    if arrow.tag != types::Tag.function { return unknownStores(); }
                    let param = self_.types.node(self_.types.head(arrow.a, 0));
                    if param.tag != types::Tag.usage { read |= (1 as u32) << (pos as! u32); }
                    ty = self_.types.head(arrow.b, 0);
                }
                if self_.types.node(ty).tag == types::Tag.function { return unknownStores(); }
            }
        }
        if fields.direct_op == flow::direct_copy { read |= 1; }
    }
    // A verified method reads its receiver just like argument zero of
    // a qualified call. For (p.items).method, visit the physical path
    // p.items, not the method selector as if it were another field.
    var receiver = head;
    var head_site = UseSite.unknown;
    if inputs.non_escaping {
        if site == UseSite.read { head_site = UseSite.read; }
        if has_recv && binding != 0 && (read & 1) != 0 {
            head_site = UseSite.read;
            if op.tag == ast::tag_field_access { receiver = op.a; }
        }
    }
    var flow = inputStores(self_, inputs, receiver, head_site, depth + 1);
    if op.tag != ast::tag_intrinsic && binding != 0 && has_recv { one >>= 1; read >>= 1; }
    for i in 0..arity {
        let bit = (1 as u32) << (i as! u32);
        var input_site = UseSite.unknown;
        if (one & bit) != 0 && site == UseSite.store { input_site = UseSite.store; }
        if (read & bit) != 0 || site == UseSite.read { input_site = UseSite.read; }
        appendStores(flow, inputStores(self_, inputs, args[arity - i - 1], input_site, depth + 1));
    }
    return flow;
}

recursive fn typeHasFunction(self_: const Engine&, raw_ty: u32, depth: i64 = 0) -> bool {
    if raw_ty == 0 || depth > 16 { return true; }
    let ty = self_.types.head(raw_ty, 0);
    let tn = self_.types.node(ty);
    if tn.tag == types::Tag.function || tn.tag == types::Tag.provider || tn.tag == types::Tag.state_provider ||
        tn.tag == types::Tag.variable || tn.tag == types::Tag.rigid || tn.tag == types::Tag.bound { return true; }
    if tn.tag == types::Tag.usage || tn.tag == types::Tag.array || tn.tag == types::Tag.list || tn.tag == types::Tag.cursor {
        return typeHasFunction(self_, tn.a, depth + 1);
    }
    if tn.tag == types::Tag.product {
        for item in self_.types.list(types::List { tn.a, tn.b, .. }) {
            if typeHasFunction(self_, item, depth + 1) { return true; }
        }
        return false;
    }
    if tn.tag == types::Tag.record {
        for fi in 0..tn.b {
            if typeHasFunction(self_, self_.types.recordField(tn, fi).ty, depth + 1) { return true; }
        }
        return false;
    }
    if tn.tag == types::Tag.nominal {
        for arg in self_.types.nominalArguments(tn) {
            if typeHasFunction(self_, arg, depth + 1) { return true; }
        }
        return false;
    }
    return false;
}

fn pureArrows(self_: Engine&, raw_ty: u32, arity: i64) -> bool {
    var cur = self_.types.head(raw_ty, 0);
    var any_fn_param = false;
    var any_open_tail = false;
    for _ in 0..arity {
        var steps: i64 = 0;
        while steps < 8 && cur != 0 {
            let tn = self_.types.node(cur);
            if tn.tag == types::Tag.forall { cur = self_.types.head(tn.b, 0); steps += 1; continue; }
            if tn.tag == types::Tag.usage { cur = self_.types.head(tn.a, 0); steps += 1; continue; }
            break;
        }
        if cur == 0 { return false; }
        let arrow = self_.types.node(cur);
        if arrow.tag != types::Tag.function { return false; }
        if !any_fn_param && typeHasFunction(self_, arrow.a, 0) { any_fn_param = true; }
        if arrow.c != 0 {
            let resolved, rerr = self_.types.resolveEffects(arrow.c, 0);
            if rerr != Error.none { return false; }
            let row = self_.types.row(resolved);
            if row.labels.len != 0 { return false; }
            if row.tail != effects::Tail.closed { any_open_tail = true; }
        }
        cur = self_.types.head(arrow.b, 0);
    }
    if any_open_tail && any_fn_param { return false; }
    return true;
}

fn storedInputs(self_: const Engine&, root: u32, function_id: u32, owner: u32, non_escaping: bool = false) -> u32, u32, u8 {
    var inputs = StoreInputs { owner: owner, non_escaping: non_escaping, .. };
    var count: i64 = 0;
    var at = root;
    var all: u32 = 0;
    while self_.tree.node(at).tag == ast::tag_lambda && count < inputs.bindings.len {
        let lambda = self_.tree.node(at);
        inputs.bindings[count] = self_.resolved[lambda.a];
        if inputs.bindings[count] != 0 { all |= (1 as u32) << (count as! u32); }
        count += 1;
        at = lambda.b;
    }
    if all == 0 { return 0, 0, 0; }
    inputs.count = count;
    inputs.arity = count;
    inputs.function_id = function_id;
    // Induction on recursive calls. Start by allowing each argument
    // once, then remove any promises the body cannot keep, including
    // when it passes an argument to a different position. Give up if
    // the set has not stabilized within a few passes.
    inputs.assuming = all;
    for _ in 0..4 {
        var pass = inputs;
        let uses = inputStores(self_, pass, at, UseSite.store, 0);
        if pass.budget <= 0 || (!non_escaping && (pass.installed & ~all & uses.shared) != 0) { return 0, 0, 0; }
        let known = all & ~uses.shared;
        let retained = uses.returned | uses.live;
        let next_mask = if non_escaping { known & ~retained } else { known };
        if !pass.recurred || (inputs.assuming & ~next_mask) == 0 {
            return known & retained, known & ~retained, count as! u8;
        }
        inputs.assuming &= next_mask;
    }
    return 0, 0, 0;
}

fn summarizeStores(self_: Engine&, binding: u32, body: u32) {
    if !self_.bindings[binding].named_function { return; }
    let owner = self_.bindings[binding].capability_parameters.own;
    let single, read, arity = storedInputs(self_, body, binding, owner, false);
    self_.bindings[binding].capability_parameters.stores_once = single;
    self_.bindings[binding].capability_parameters.unstored_inputs = read;
    if arity != 0 && pureArrows(self_, self_.bindings[binding].ty, arity as i64) {
        let _, non_esc, ne_arity = storedInputs(self_, body, binding, owner, true);
        if ne_arity != 0 && non_esc != 0 {
            self_.bindings[binding].capability_parameters.non_escaping_inputs = non_esc;
            self_.bindings[binding].capability_parameters.non_escaping_arity = ne_arity;
        }
    }
}
