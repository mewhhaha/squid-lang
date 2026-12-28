// Prove indexed reads and writes in later passes over validated records.
// The scan, optional array build and consumers must be ordered siblings
// in the function body. A consumer can repeat inside a counted loop.
namespace squid_index_proofs;
namespace core = squid_check_core;
namespace ops = squid_check_storage_ops;
namespace storage = squid_check_storage_types;
namespace types = squid_check_types;
import .index_proofs;
import check.core;
import check.storage_types;
import check.storage_ops;
import check.types;
import direct.function;
import direct.proven;

fn hasFieldScan(m: const Module&) -> bool {
    if m.loops.len < 2 { return false; }
    for loop_ in m.loops {
        if loop_.kind != core::LoopKind.array || loop_.carries.len != 0 || loop_.can_exit { continue; }
        let stmt = singleStatement(m, loop_.body);
        if stmt != 0 && m.node(stmt).tag == core::Tag.if_stmt { return true; }
    }
    return false;
}

// A continue can bypass the push or the rejecting return, even from
// inside an expression. A normal function return never reaches a use.
fn skipsIteration(m: const Module&, id: u32, budget: i64&) -> bool {
    if budget < m.nodes.len { return true; }
    budget -= m.nodes.len;
    for node in m.nodes {
        if node.tag == core::Tag.break_ && node.a == id { return true; }
    }
    return false;
}

// A checked field belongs to one immutable traversal source. Core gives an
// edited array a new binding, even when the edit preserves its length.
fn rowField(m: const Module&, expr: u32, row: u32) -> u32 {
    let n = m.node(expr);
    if n.tag != core::Tag.project || n.ty != types::u32_type || local(m, n.a) != row { return 0; }
    let p = m.projection(n.b);
    if p.variants.len == 0 { return 0; }
    return p.field;
}

// Reaching the end of a full traversal that appends on every backedge
// establishes a lower bound. Capacity alone says nothing about length.
fn appendedRows(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32, source: u32, budget: i64&) -> u32 {
    let loop_ = m.loopInfo(id);
    if loop_.kind != core::LoopKind.array || loop_.can_exit || loopItemBinding(m, id) == 0 ||
        local(m, loop_.first) != source || m.loopCarries(id).len != 1 { return 0; }
    let carry = m.loopCarries(id)[0];
    if !pushStep(units, m, carry, directDefinition(m, definitions, carry.backedge)) { return 0; }
    return if skipsIteration(m, id, budget) { 0 } else { carry.outgoing };
}

fn pushStep(units: const Module[:], m: const Module&, carry: core::LoopCarry, value: u32) -> bool {
    if value == 0 || !storage::arrayElement(m.types, m.binding(carry.iteration).ty).present { return false; }
    var receiver = carry.iteration;
    var operation = value;
    if m.node(value).tag == core::Tag.update && m.updateSelectors(value).len == 0 && m.updatePath(value).len == 0 {
        let info = m.updateInfo(value);
        if local(m, info.root) != receiver || info.self_binding == 0 { return false; }
        receiver = info.self_binding;
        operation = info.value;
    }
    let n = m.node(operation);
    if n.tag == core::Tag.storage && n.c == ops::opCode(ops::Op.push) {
        if local(m, m.children(operation)[0]) != receiver { return false; }
    } else {
        var args: u32[3] = [0; 3];
        var argc: i64 = 0;
        let target = collectionCallTarget(units, m, operation, args[..], argc);
        if argc != 2 || local(m, args[0]) != receiver { return false; }
        if target.unit == 0 || target.unit > units.len || target.binding == 0 { return false; }
        let defining .= units[target.unit - 1];
        let body .= defining.body(target.binding);
        if !body || !squid_direct_function::forwardsStorageOp(defining, body, ops::Op.push, 2) { return false; }
    }
    return true;
}

// A zero-based range can establish a symbolic lower length even when
// the array was not empty. Reject all control transfers and in-place
// shortening, including operations nested in the value being appended.
recursive fn appendOperand(m: const Module&, id: u32, budget: i64&, depth: u32 = 0) -> bool {
    if id == 0 || budget <= 0 || depth > 16 { return false; }
    budget--;
    let n = m.node(id);
    if shrinksInPlace(n) { return false; }
    match n.tag {
        reference, constant => { return true; },
        project => { return appendOperand(m, n.a, budget, depth + 1); },
        construct => { return appendOperand(m, n.b, budget, depth + 1); },
        scalar, associated, apply => {
            return appendOperand(m, n.a, budget, depth + 1) &&
                (n.b == 0 || appendOperand(m, n.b, budget, depth + 1));
        },
        storage, array_op, product, record, array, call => {
            for arg in m.children(id) {
                if !appendOperand(m, arg, budget, depth + 1) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}

fn appendedRange(units: const Module[:], m: const Module&, id: u32) -> u32, u32 {
    let loop_ = m.loopInfo(id);
    if loop_.kind != core::LoopKind.range || loop_.can_exit || m.loopCarries(id).len != 1 { return 0, 0; }
    let carry = m.loopCarries(id)[0];
    let start, known = sameConstU32(m, [], loop_.first);
    if !known || start != 0 || loop_.end == 0 || m.typeOf(loop_.end) != types::u32_type { return 0, 0; }
    let body = m.node(loop_.body);
    if body.tag != core::Tag.suite && body.tag != core::Tag.block_ { return 0, 0; }
    let statements = m.children(loop_.body);
    if statements.len == 0 { return 0, 0; }
    let last = m.node(statements[statements.len - 1]);
    if last.tag != core::Tag.bind || last.a != carry.backedge || !pushStep(units, m, carry, last.b) { return 0, 0; }
    var budget: i64 = 128;
    for stmt in statements[..statements.len - 1] {
        let n = m.node(stmt);
        if n.tag != core::Tag.bind || !appendOperand(m, n.b, budget) { return 0, 0; }
    }
    var value = last.b;
    if m.node(value).tag == core::Tag.update { value = m.updateInfo(value).value; }
    if !appendOperand(m, value, budget) { return 0, 0; }
    return carry.outgoing, loop_.end;
}

// The entire body must append once. This excludes skipped iterations,
// early exits hidden in arguments and a conditional push at a merge.
fn appendCount(units: const Module[:], m: const Module&, id: u32, array_argument: bool = false, count: u32 = 0) -> u32 {
    let loop_ = m.loopInfo(id);
    if loop_.can_exit || m.loopCarries(id).len != 1 { return 0; }
    let carry = m.loopCarries(id)[0];
    let stmt = singleStatement(m, loop_.body);
    if stmt == 0 { return 0; }
    let bind = m.node(stmt);
    var budget: i64 = 64;
    if bind.tag != core::Tag.bind || bind.a != carry.backedge ||
        !simpleOperand(m, bind.b, budget) || !pushStep(units, m, carry, bind.b) { return 0; }
    if loop_.kind == core::LoopKind.array { return loop_.first; }
    if loop_.kind != core::LoopKind.range { return 0; }
    let start, known = sameConstU32(m, [], loop_.first);
    if !known || start != 0 { return 0; }
    let end = if count == 0 { loop_.end } else { count };
    if !simpleOperand(m, end, budget) { return 0; }
    return lengthTargetNode(units, m, end, array_argument);
}

// A direct helper consisting only of a traversal and a return can forward
// the same minimum. No assumptions about the destination's initial size.
fn appendArgument(units: const Module[:], m: const Module&, id: u32) -> u32 {
    let call = m.call(id);
    let ref = referenceTarget(units, m, call.target);
    if ref.binding == 0 { return 0; }
    let def .= units[ref.unit-1];
    let body .= def.body(ref.binding);
    if !body || !body.is_function || body.runtime { return 0; }
    let returned = squid_direct_function::scratchReturned(def, body.root);
    let root = def.node(returned);
    if root.tag != core::Tag.block_ && root.tag != core::Tag.suite { return 0; }
    let stmts = def.children(returned);
    if stmts.len < 2 || stmts.len > 3 { return 0; }
    let loop_id = stmts[stmts.len - 2];
    if def.node(loop_id).tag != core::Tag.loop_ { return 0; }
    var saved_count: u32 = 0;
    if stmts.len == 3 {
        let count = def.node(stmts[0]);
        if count.tag != core::Tag.bind || count.a == 0 || count.a != local(def, def.loopInfo(loop_id).end) { return 0; }
        saved_count = count.b;
    }
    let source = appendCount(units, def, loop_id, true, saved_count);
    if source == 0 { return 0; }
    let ret = def.node(stmts[stmts.len - 1]);
    if ret.tag != core::Tag.return_ || local(def, ret.a) != def.loopCarries(loop_id)[0].outgoing { return 0; }
    let ordinal = findParamOrdinal(def.bodyParameters(body), local(def, source));
    if ordinal < 0 || ordinal >= call.arguments.len ||
        !storage::arrayElement(m.types, withoutUsage(m, m.typeOf(call.arguments[ordinal]))).present { return 0; }
    return call.arguments[ordinal];
}

fn recordAppend(units: const Module[:], m: const Module&, definitions: const u32[:],
                source: u32, dest: u32, facts: Fact[>..<]&) {
    var budget: i64 = 96;
    let size = lengthRange(units, m, definitions, source, facts[..], budget);
    if size.lo > 0 {
        facts.push(Fact {owner: 0, index: 0, minimum_owner: dest, minimum: size.lo as u32, ..});
    }
}

// Every use of the iteration binding is dominated by the scan. Until
// another complete scan, a different field or row has no such proof.
fn proveRowUses(m: const Module&, definitions: const u32[:], row: u32, field: u32, owner: u32, built: u32, budget: i64&) {
    for n, at in m.nodes {
        if budget <= 0 { return; }
        budget--;
        let id = at as u32;
        var array, index = elementRead(m, id);
        if n.tag == core::Tag.update {
            // A proof bit covers the entire update, including nested indices.
            let path = m.updateSelectors(id);
            if path.len == 0 || path[0].kind != core::UpdateKind.index { continue; }
            var nested = false;
            for step in path[1..] { if step.kind == core::UpdateKind.index { nested = true; } }
            if nested { continue; }
            array = local(m, m.updateInfo(id).root);
            index = path[0].index;
        }
        if array == 0 || !sameFieldSymbol(m, rowField(m, origin(m, definitions, index), row), field) { continue; }
        if keepsLength(m, definitions, array, built) || keepsLength(m, definitions, array, owner) {
            squid_direct_proven::markProven(m.unit, id);
        }
    }
}

recursive fn afterFieldScan(units: const Module[:], m: const Module&, definitions: const u32[:], statements: const u32[:],
                            source: u32, field: u32, owner: u32, initial: u32, depth: i64, budget: i64&) {
    if depth > 8 { return; }
    var built = initial;
    for stmt in statements {
        if budget <= 0 { return; }
        budget--;
        if m.node(stmt).tag != core::Tag.loop_ { continue; }
        let loop_ = m.loopInfo(stmt);
        if loop_.kind == core::LoopKind.array && local(m, loop_.first) == source {
            let row = loopItemBinding(m, stmt);
            if row != 0 { proveRowUses(m, definitions, row, field, owner, built, budget); }
        } else if loop_.kind == core::LoopKind.range && m.node(loop_.body).tag == core::Tag.suite {
            afterFieldScan(units, m, definitions, m.children(loop_.body), source, field, owner, built, depth + 1, budget);
        } else {
            let result = appendedRows(units, m, definitions, stmt, owner, budget);
            if result != 0 { built = result; }
        }
    }
}

recursive fn scanDisjuncts(units: const Module[:], m: const Module&, definitions: const u32[:], test: u32,
                          source: u32, row: u32, rest: const u32[:], depth: i64, budget: i64&) {
    if depth > 12 || budget <= 0 { return; }
    budget--;
    let n = m.node(test);
    if n.tag == core::Tag.logical && n.op == core::Op.or_ {
        scanDisjuncts(units, m, definitions, n.a, source, row, rest, depth + 1, budget);
        scanDisjuncts(units, m, definitions, n.b, source, row, rest, depth + 1, budget);
        return;
    }
    // Falling through a rejecting OR establishes every disjunct as false.
    let fact = guardFact(units, m, definitions, test, false);
    if fact.owner == 0 || fact.upper_only { return; }
    let field = rowField(m, if fact.comparison == core::Op.less { fact.left } else { fact.right }, row);
    if field == 0 { return; }
    afterFieldScan(units, m, definitions, rest, source, field, fact.owner, 0, 0, budget);
}

fn proveFieldScans(units: const Module[:], m: const Module&, definitions: const u32[:]) {
    if m.loops.len < 2 { return; }
    // Restrict repeated module walks even for very large projects.
    var budget: i64 = 65536;
    for body in m.bodies {
        let suite = squid_direct_function::scratchReturned(m, body.root);
        if m.node(suite).tag != core::Tag.block_ { continue; }
        let statements = m.children(suite);
        for id, at in statements {
            if m.node(id).tag != core::Tag.loop_ { continue; }
            let test, failed = scanRejection(m, id, body.root);
            if failed == 0 { continue; }
            let first = m.loopInfo(id).first;
            if !storage::arrayElement(m.types, m.typeOf(first)).present || skipsIteration(m, id, budget) { continue; }
            scanDisjuncts(units, m, definitions, test, local(m, first), loopItemBinding(m, id), statements[at + 1..], 0, budget);
        }
    }
}

// On entry to iteration t a zero-based cursor is at most t * stride.
// A merge must preserve the cursor or add the same constant on both paths.
// Check continue separately, since it can bypass the syntactic backedge.
recursive fn cursorStep(units: const Module[:], m: const Module&, definitions: const u32[:],
    binding: u32, cursor: u32, stride: u32&, budget: i64&) -> bool {
    if binding == 0 || budget <= 0 { return false; }
    budget--;
    if binding == cursor { return true; }
    let value = directDefinition(m, definitions, binding);
    if value == 0 {
        if definitions.len != tables * m.bindings.len { return false; }
        let slot = definitions[m.bindings.len + binding];
        if slot == 0 { return false; }
        let merge = m.merges[slot - 1];
        return cursorStep(units, m, definitions, merge.then_binding, cursor, stride, budget) &&
            cursorStep(units, m, definitions, merge.else_binding, cursor, stride, budget);
    }
    if local(m, value) == cursor { return true; }
    let base, amount, added = matchAddConst(units, m, definitions, value);
    if !added || amount == 0 || (stride != 0 && amount != stride) { return false; }
    if local(m, base) != cursor {
        if m.node(value).tag != core::Tag.update { return false; }
        let info = m.updateInfo(value);
        if info.self_binding == 0 || local(m, base) != info.self_binding || local(m, info.root) != cursor { return false; }
    }
    stride = amount;
    return true;
}

fn boundedCursorCarry(units: const Module[:], m: const Module&, definitions: const u32[:],
    id: u32, carry: core::LoopCarry, ordinal: i64, outgoing: bool) -> u32 {
    let zero, known = sameConstU32(m, definitions, directDefinition(m, definitions, carry.incoming));
    let is_zero = known && zero == 0;
    var stride: u32 = 0;
    var budget: i64 = 32;
    if !cursorStep(units, m, definitions, carry.backedge, carry.iteration, stride, budget) { return 0; }
    for node, idx in m.nodes {
        if node.tag != core::Tag.break_ || node.a != id || (!outgoing && node.op != core::Op.continue_) { continue; }
        let args = m.breakValues(idx as u32);
        if ordinal >= args.len || !cursorStep(units, m, definitions, local(m, args[ordinal]), carry.iteration, stride, budget) { return 0; }
    }
    if stride == 0 { return if is_zero { 1 } else { 0 }; }
    return stride;
}

// On each iteration a positive carried integer either stays unchanged or
// multiplies by a constant factor >= 1 (including constant left shifts).
recursive fn boundedScaleStep(units: const Module[:], m: const Module&, definitions: const u32[:],
    binding: u32, cursor: u32, factor: u32&, budget: i64&) -> bool {
    if binding == 0 || budget <= 0 { return false; }
    budget--;
    if binding == cursor { return true; }
    let value = directDefinition(m, definitions, binding);
    if value == 0 {
        if definitions.len != tables * m.bindings.len { return false; }
        let slot = definitions[m.bindings.len + binding];
        if slot == 0 { return false; }
        let merge = m.merges[slot - 1];
        return boundedScaleStep(units, m, definitions, merge.then_binding, cursor, factor, budget) &&
            boundedScaleStep(units, m, definitions, merge.else_binding, cursor, factor, budget);
    }
    if local(m, value) == cursor { return true; }
    var expr_id = value;
    var self_b: u32 = 0;
    if m.node(value).tag == core::Tag.update && m.updateSelectors(value).len == 0 && m.updatePath(value).len == 0 {
        let info = m.updateInfo(value);
        if info.value == 0 || local(m, info.root) != cursor { return false; }
        expr_id = info.value;
        self_b = info.self_binding;
    }
    if local(m, expr_id) == cursor || (self_b != 0 && local(m, expr_id) == self_b) { return true; }
    let n = m.node(expr_id);
    if n.ty != types::u32_type || (n.tag != core::Tag.scalar && n.tag != core::Tag.associated) { return false; }
    let op = scalarOperator(units, m, n);
    var k: u32 = 0;
    if op == core::Op.mul {
        let cb, kb = sameConstU32(m, definitions, n.b);
        let la = local(m, n.a);
        if kb && cb >= 1 && (la == cursor || (self_b != 0 && la == self_b)) {
            k = cb;
        } else {
            let ca, ka = sameConstU32(m, definitions, n.a);
            let lb = local(m, n.b);
            if ka && ca >= 1 && (lb == cursor || (self_b != 0 && lb == self_b)) { k = ca; }
        }
    } else if op == core::Op.shift_left {
        let sh, ksh = sameConstU32(m, definitions, n.b);
        let la = local(m, n.a);
        if ksh && sh <= 30 && (la == cursor || (self_b != 0 && la == self_b)) { k = (1 as u32) << sh; }
    }
    if k == 0 { return false; }
    if k > factor { factor = k; }
    return true;
}

fn boundedScaleCarry(units: const Module[:], m: const Module&, definitions: const u32[:],
    id: u32, carry: core::LoopCarry, ordinal: i64, outgoing: bool) -> u32 {
    var factor: u32 = 1;
    var budget: i64 = 32;
    if !boundedScaleStep(units, m, definitions, carry.backedge, carry.iteration, factor, budget) { return 0; }
    for node, idx in m.nodes {
        if node.tag != core::Tag.break_ || node.a != id || (!outgoing && node.op != core::Op.continue_) { continue; }
        let args = m.breakValues(idx as u32);
        if ordinal >= args.len || !boundedScaleStep(units, m, definitions, local(m, args[ordinal]), carry.iteration, factor, budget) { return 0; }
    }
    return factor;
}

// Check the endpoints together. Independently accepting both updates
// would allow [mid + 1, mid), which reverses the search interval.
recursive fn searchStep(units: const Module[:], m: const Module&, definitions: const u32[:],
    lo: u32, hi: u32, mid: u32, left: u32, right: u32, budget: i64&) -> bool {
    if left == 0 || right == 0 || budget <= 0 { return false; }
    budget--;
    if left == lo && right == hi { return true; }
    let l = definitions[m.bindings.len + left];
    let r = definitions[m.bindings.len + right];
    if l != 0 || r != 0 {
        // An unchanged endpoint may not need a merge at all.
        var then_lo = left;
        var else_lo = left;
        var then_hi = right;
        var else_hi = right;
        if l != 0 {
            let a = m.merges[l - 1];
            if m.node(a.node).tag != core::Tag.if_stmt { return false; }
            then_lo = a.then_binding;
            else_lo = a.else_binding;
        }
        if r != 0 {
            let b = m.merges[r - 1];
            if m.node(b.node).tag != core::Tag.if_stmt || (l != 0 && m.merges[l - 1].node != b.node) { return false; }
            then_hi = b.then_binding;
            else_hi = b.else_binding;
        }
        return searchStep(units, m, definitions, lo, hi, mid, then_lo, then_hi, budget) &&
            searchStep(units, m, definitions, lo, hi, mid, else_lo, else_hi, budget);
    }
    if left == lo {
        var value = definitions[right];
        if m.node(value).tag == core::Tag.update && m.updateSelectors(value).len == 0 && m.updatePath(value).len == 0 {
            value = m.updateInfo(value).value;
        }
        return right == mid || local(m, value) == mid;
    }
    if right != hi { return false; }
    let base, step, added = matchAddConst(units, m, definitions, definitions[left]);
    return added && step == 1 && local(m, base) == mid;
}

// Initially lo <= hi <= length. After the equality exit, lo < hi,
// so the difference and the midpoint sum both fit and lo <= mid < hi.
// Publish only the mid binding, which exists after the exit test.
fn searchMidpoint(units: const Module[:], m: const Module&, definitions: const u32[:],
    id: u32, facts: Fact[>..<]&) {
    let carries = m.loopCarries(id);
    if carries.len < 2 || definitions.len != tables * m.bindings.len { return; }
    let body = m.loopInfo(id).body;
    if m.node(body).tag != core::Tag.suite && m.node(body).tag != core::Tag.block_ { return; }
    let statements = m.children(body);
    if statements.len < 3 { return; }
    let stop = m.node(statements[0]);
    let mid = m.node(statements[1]);
    if stop.tag != core::Tag.if_stmt || stop.c != 0 || mid.tag != core::Tag.bind ||
        definitions[mid.a] != mid.b || m.typeOf(mid.b) != types::u32_type { return; }
    let exit = m.node(singleStatement(m, stop.b));
    if exit.tag != core::Tag.break_ || exit.a != id || exit.op == core::Op.continue_ { return; }
    let test = guardFact(units, m, definitions, stop.a, true);
    let sum = m.node(mid.b);
    if test.comparison != core::Op.equal || scalarOperator(units, m, sum) != core::Op.add { return; }
    let half = m.node(sum.b);
    let op = scalarOperator(units, m, half);
    if op != core::Op.div && op != core::Op.shift_right { return; }
    let d, fixed = sameConstU32(m, definitions, half.b);
    if !fixed || (op == core::Op.div && d != 2) || (op == core::Op.shift_right && d != 1) { return; }
    let diff = m.node(half.a);
    if scalarOperator(units, m, diff) != core::Op.sub { return; }
    let lo = local(m, sum.a);
    let hi = local(m, diff.a);
    if lo == 0 || hi == 0 || lo == hi || local(m, diff.b) != lo { return; }
    let a = local(m, test.left);
    let b = local(m, test.right);
    if !(a == lo && b == hi) && !(b == lo && a == hi) { return; }
    var low = carries.len;
    var high = carries.len;
    for carry, ordinal in carries {
        if carry.iteration == lo { low = ordinal; }
        if carry.iteration == hi { high = ordinal; }
    }
    if low == carries.len || high == carries.len { return; }
    let first = carries[low].incoming;
    let last = carries[high].incoming;
    let zero, known = sameConstU32(m, definitions, definitions[first]);
    var ordered = known && zero == 0;
    var owner = lengthOwner(units, m, origin(m, definitions, definitions[last]));
    for &f in facts[..] {
        if owner == 0 && f.index == last && f.owner != 0 { owner = f.owner; }
        if f.comparison == core::Op.none { continue; }
        let lhs = local(m, f.left);
        let rhs = local(m, f.right);
        if lhs == first && rhs == last && (f.comparison == core::Op.less_equal || f.comparison == core::Op.less) { ordered = true; }
        if rhs == first && lhs == last && (f.comparison == core::Op.greater_equal || f.comparison == core::Op.greater) { ordered = true; }
    }
    if !ordered || owner == 0 || lastOwnerInvalidation(m, definitions, owner, facts[..]) >= 0 { return; }
    var budget: i64 = 24;
    if !searchStep(units, m, definitions, lo, hi, mid.a, carries[low].backedge, carries[high].backedge, budget) { return; }
    for node, idx in m.nodes {
        if node.tag != core::Tag.break_ || node.a != id || node.op != core::Op.continue_ { continue; }
        let values = m.breakValues(idx as u32);
        if low >= values.len || high >= values.len || !searchStep(units, m, definitions, lo, hi, mid.a,
            local(m, values[low]), local(m, values[high]), budget) { return; }
    }
    facts.push(Fact {owner: owner, index: mid.a, ..});
}

// A search can leave the sentinel unchanged or exit with the current
// range index. Inspect every exit, including continue, before recording it.
fn searchResult(units: const Module[:], m: const Module&, definitions: const u32[:],
                id: u32, carry: core::LoopCarry, ordinal: i64) -> Fact {
    let none = Fact {0, 0, ..};
    let sentinel, known = sameConstU32(m, definitions, directDefinition(m, definitions, carry.incoming));
    if !known || carry.backedge != carry.iteration || m.nodes.len > 8192 { return none; }
    let owner = lengthOwner(units, m, origin(m, definitions, m.loopInfo(id).end));
    let index = loopItemBinding(m, id);
    if owner == 0 || index == 0 { return none; }
    var found = false;
    for node, i in m.nodes {
        if node.tag != core::Tag.break_ || node.a != id { continue; }
        let args = m.breakValues(i as u32);
        if ordinal >= args.len { return none; }
        let value = local(m, args[ordinal]);
        if value == carry.iteration { continue; }
        if node.op == core::Op.continue_ || (value != index && local(m, directDefinition(m, definitions, value)) != index) { return none; }
        found = true;
    }
    if !found { return none; }
    return Fact {owner: 0, index: 0, search_index: carry.outgoing, search_owner: owner, sentinel: sentinel, ..};
}

// On fallthrough every row satisfies start <= length and count <= length - start.
// Require the exact field reads here so a skipped row or wrapping sum cannot qualify.
fn checkedRowSpans(units: const Module[:], m: const Module&, id: u32, root: u32) -> Fact {
    let empty = Fact {0, 0, ..};
    let test, failed = scanRejection(m, id, root);
    if failed == 0 { return empty; }
    let reject = m.node(test);
    if reject.tag != core::Tag.logical || reject.op != core::Op.or_ { return empty; }
    let first = guardFact(units, m, [], reject.a, false);
    let second = guardFact(units, m, [], reject.b, false);
    if first.comparison != core::Op.less_equal || first.owner == 0 ||
        second.comparison != core::Op.less_equal { return empty; }
    let row = loopItemBinding(m, id);
    let start = rowField(m, first.left, row);
    let count = rowField(m, second.left, row);
    if start == 0 || count == 0 { return empty; }
    let diff = m.node(second.right);
    if diff.ty != types::u32_type || scalarOperator(units, m, diff) != core::Op.sub ||
        lengthOwner(units, m, diff.a) != first.owner ||
        !sameFieldSymbol(m, rowField(m, diff.b, row), start) { return empty; }
    return Fact {owner: 0, index: 0, element_source: local(m, m.loopInfo(id).first),
        row_target: first.owner, row_start: start, row_count: count, ..};
}

fn validatedRowOffset(m: const Module&, definitions: const u32[:], scan: const Fact&,
    base: u32, offset: u32, facts: const Fact[:]) -> bool {
    let index = local(m, offset);
    let field = origin(m, definitions, base);
    let n = m.node(field);
    if index == 0 || n.tag != core::Tag.project { return false; }
    let row = local(m, n.a);
    if row == 0 || !sameFieldSymbol(m, rowField(m, field, row), scan.row_start) ||
        elementSource(m, definitions, n.a, facts) != scan.element_source ||
        lastOwnerInvalidation(m, definitions, scan.element_source, facts) >= 0 { return false; }
    for &fact in facts {
        if fact.index == index && fact.loop_end != 0 && !fact.upper_only &&
            sameFieldSymbol(m, rowField(m, origin(m, definitions, fact.loop_end), row), scan.row_count) { return true; }
    }
    return false;
}
