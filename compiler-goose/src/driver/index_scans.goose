// Prove indexed reads and writes in later passes over validated records.
// The scan, optional array build and consumers must be ordered siblings
// in the function body. A consumer can repeat inside a counted loop.
namespace squid_index_proofs;
namespace collections = squid_backend_collection_ops;
namespace core = squid_check_core;
namespace ops = squid_check_storage_ops;
namespace storage = squid_check_storage_types;
namespace types = squid_check_types;
import .index_proofs;
import backend.collection_ops;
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
    let stmt = m.singleLoopStatement(loop_.body);
    if stmt == 0 { return 0; }
    let step = m.collectionStep(stmt, carry.iteration, carry.backedge);
    var budget: i64 = 64;
    if step.operation == 0 || step.predicate != 0 || !simpleOperand(m, step.operation, budget) ||
        !pushStep(units, m, carry, step.operation) { return 0; }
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
    for node, idx in jumpCandidates(m, definitions, carry.iteration, outgoing) {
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
    for node, idx in jumpCandidates(m, definitions, carry.iteration, outgoing) {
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
    for node, idx in jumpCandidates(m, definitions, carries[low].iteration, false) {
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
    for node, i in jumpCandidates(m, definitions, carry.iteration, true) {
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

// A complete traversal checks one immutable source. Keep Core expressions
// for both fields so nested projections retain every component of their path.
fn checkedRowSpans(units: const Module[:], m: const Module&, id: u32, root: u32) -> Fact {
    let empty = Fact {0, 0, ..};
    let scan = m.loopInfo(id);
    let row = loopItemBinding(m, id);
    if row == 0 || scan.can_exit || m.loopCarries(id).len != 0 { return empty; }
    let source = projectedOwner(m, scan.first);
    if source.binding == 0 || source.open_fields { return empty; }
    let stmt = singleStatement(m, scan.body);
    if stmt == 0 { return empty; }
    var guards: Fact[16] = [Fact {0, 0, ..}; 16];
    var count: i64 = 0;
    var budget: i64 = 96;
    if m.node(stmt).tag == core::Tag.call {
        // No hidden continue in an argument. Only assertions common to
        // every normal return of the actual callee reach the next row.
        if !simpleOperand(m, stmt, budget) { return empty; }
        collectValidationFacts(units, m, [], stmt, Outcome.normal, guards[..], count, 0);
    } else {
        let test, failed = scanRejection(m, id, root);
        if failed == 0 || !simpleOperand(m, test, budget) { return empty; }
        collectGuardFacts(units, m, [], test, false, guards[..], count);
    }
    for &first in guards[..count] {
        if first.comparison != core::Op.less_equal || m.typeOf(first.left) != types::u32_type { continue; }
        let start = projectedOwner(m, first.left);
        if start.binding != row || start.open_fields || start.field1 == 0 { continue; }
        let target = lengthTargetNode(units, m, first.right);
        let path = projectedOwner(m, target);
        if path.binding == 0 || path.binding == row || path.open_fields || !isCollectionType(m, m.typeOf(target)) { continue; }
        for &second in guards[..count] {
            if second.comparison != core::Op.less_equal || m.typeOf(second.left) != types::u32_type { continue; }
            let size = projectedOwner(m, second.left);
            if size.binding != row || size.open_fields || size.field1 == 0 { continue; }
            let diff = m.node(second.right);
            if scalarOperator(units, m, diff) != core::Op.sub ||
                !sameTerm(units, m, [], diff.b, first.left) { continue; }
            let other = projectedOwner(m, lengthTargetNode(units, m, diff.a));
            if other.binding != path.binding || other.open_fields || !sameOwnerPath(m, [], path, other) { continue; }
            var jumps = m.nodes.len;
            if skipsIteration(m, id, jumps) { return empty; }
            return Fact {owner: 0, index: 0, witness: scan.first, row_target: target,
                row_start: first.left, row_count: second.left, ..};
        }
    }
    return empty;
}

// Length equality alone never identifies the rows. Follow only direct
// aliases to a field or local, never a synthetic definition for a merge.
fn scanPath(m: const Module&, definitions: const u32[:], id: u32) -> OwnerPath {
    let init = directDefinition(m, definitions, local(m, id));
    if init != 0 && (local(m, init) != 0 || m.node(init).tag == core::Tag.project) {
        return projectedOwner(m, init);
    }
    return projectedOwner(m, id);
}

fn sameScanPath(m: const Module&, definitions: const u32[:], a: u32, b: u32, facts: const Fact[:]) -> bool {
    let x = scanPath(m, definitions, a);
    let y = scanPath(m, definitions, b);
    return x.binding != 0 && x.binding == y.binding && !x.open_fields && !y.open_fields &&
        sameOwnerPath(m, definitions, x, y) && lastPathInvalidation(m, definitions, x, facts) < 0 &&
        lastPathInvalidation(m, definitions, projectedOwner(m, a), facts) < 0 &&
        lastPathInvalidation(m, definitions, projectedOwner(m, b), facts) < 0;
}

// A row can come from an array loop or a separately checked indexed read.
// Retain the receiver node so different fields of one record stay distinct.
fn rowSource(m: const Module&, definitions: const u32[:], binding: u32, facts: const Fact[:]) -> u32 {
    let receiver, _ = readOperands(m, directDefinition(m, definitions, binding));
    if receiver != 0 { return receiver; }
    for &item in facts {
        if item.element_binding == binding { return item.witness; }
    }
    return 0;
}

fn validatedRowSpan(m: const Module&, definitions: const u32[:], owner: u32,
    base: u32, size: u32, facts: const Fact[:]) -> bool {
    let start = projectedOwner(m, origin(m, definitions, base));
    if start.binding == 0 || start.field1 == 0 || start.open_fields { return false; }
    let count = projectedOwner(m, origin(m, definitions, size));
    if count.binding != start.binding || count.open_fields { return false; }
    let source = rowSource(m, definitions, start.binding, facts);
    if source == 0 { return false; }
    for &scan in facts {
        if scan.row_target == 0 || !sameScanPath(m, definitions, source, scan.witness, facts) ||
            !sameScanPath(m, definitions, owner, scan.row_target, facts) { continue; }
        var a = projectedOwner(m, scan.row_start);
        var b = projectedOwner(m, scan.row_count);
        a.binding = start.binding;
        b.binding = start.binding;
        if sameOwnerPath(m, definitions, start, a) && sameOwnerPath(m, definitions, count, b) { return true; }
    }
    return false;
}

fn validatedRowSum(units: const Module[:], m: const Module&, definitions: const u32[:],
    owner: u32, start: u32, sum: u32, facts: const Fact[:]) -> bool {
    let n = m.node(origin(m, definitions, sum));
    if n.ty != types::u32_type || scalarOperator(units, m, n) != core::Op.add { return false; }
    if start != 0 {
        return sameTerm(units, m, definitions, start, n.a) &&
            validatedRowSpan(m, definitions, owner, start, n.b, facts);
    }
    let index = local(m, n.b);
    if index == 0 { return false; }
    for &fact in facts {
        if fact.index == index && fact.loop_end != 0 && !fact.upper_only &&
            validatedRowSpan(m, definitions, owner, n.a, fact.loop_end, facts) { return true; }
    }
    return false;
}

// A rejecting conjunction proves the disjunction only after the whole
// traversal. Neither the marker nor the bound may depend on the row.
fn guardedScan(units: const Module[:], m: const Module&, test: core::Node, source: u32, row: u32) -> Fact {
    for flipped in [false, true] {
        let test_marker = guardFact(units, m, [], if flipped { test.b } else { test.a }, true);
        let bound = guardFact(units, m, [], if flipped { test.a } else { test.b }, false);
        if test_marker.comparison != core::Op.not_equal || bound.index != row || bound.upper_only { continue; }
        let marker = if local(m, test_marker.left) == row { test_marker.right }
            else if local(m, test_marker.right) == row { test_marker.left } else { 0 };
        let limit = if bound.comparison == core::Op.less { bound.right } else { bound.left };
        if marker == 0 || local(m, marker) == row || local(m, limit) == row { continue; }
        let _, constant = sameConstU32(m, [], marker);
        if !constant && local(m, marker) == 0 { continue; }
        if local(m, limit) == 0 && lengthOwner(units, m, limit) == 0 { continue; }
        return Fact {owner: 0, index: 0, element_source: source, guarded_limit: limit, element_marker: marker, ..};
    }
    return Fact {0, 0, ..};
}

fn excludesMarker(units: const Module[:], m: const Module&, definitions: const u32[:],
    value: u32, marker: u32, facts: const Fact[:]) -> bool {
    if value == 0 || marker == 0 { return false; }
    for &test in facts {
        if test.comparison != core::Op.not_equal && test.comparison != core::Op.less &&
            test.comparison != core::Op.greater { continue; }
        if (sameTerm(units, m, definitions, test.left, value) && sameTerm(units, m, definitions, test.right, marker)) ||
            (sameTerm(units, m, definitions, test.right, value) && sameTerm(units, m, definitions, test.left, marker)) {
            return true;
        }
    }
    return false;
}

fn domainFits(units: const Module[:], m: const Module&, definitions: const u32[:],
    owner: u32, limit: u32, facts: const Fact[:]) -> bool {
    if owner == 0 || limit == 0 || lastOwnerInvalidation(m, definitions, owner, facts) >= 0 { return false; }
    let measured = indexBoundOwner(units, m, definitions, limit);
    if measured != 0 {
        if lastOwnerInvalidation(m, definitions, measured, facts) >= 0 {
            // A primitive append consumes the scanned length. Resume from
            // its result only when that very append is the sole change.
            for &growth in facts {
                if growth.grow_prev == measured && growth.grow_min > 0 && growth.grow_owner != 0 &&
                    growthHistory(m, definitions, measured, definitions[growth.grow_owner], facts) >= 0 &&
                    growsOrKeepsLength(units, m, definitions, owner, growth.grow_owner) { return true; }
            }
            return false;
        }
        if growsOrKeepsLength(units, m, definitions, owner, measured) { return true; }
    }
    if m.typeOf(limit) != types::u32_type { return false; }
    if hasLeOwnerLen(units, m, definitions, owner, limit, facts) { return true; }
    for &size in facts {
        if size.exact_len_owner != 0 && size.exact_len_start == 0 &&
            sameTerm(units, m, definitions, limit, size.exact_len_node) &&
            growsOrKeepsLength(units, m, definitions, owner, size.exact_len_owner) { return true; }
    }
    return false;
}

fn contentLimit(fact: const Fact&) -> u32 {
    if fact.element_marker != 0 { return fact.guarded_limit; }
    return fact.element_limit;
}

fn contentEvidence(facts: const Fact[:], binding: u32) -> Fact {
    var candidate = Fact {0, 0, ..};
    for &fact in facts {
        if fact.element_source != binding { continue; }
        if fact.element_limit != 0 { return fact; }
        if fact.guarded_limit != 0 { candidate = fact; }
    }
    return candidate;
}

fn copyContent(fact: const Fact&, binding: u32) -> Fact {
    return Fact {owner: 0, index: 0, element_source: binding, element_limit: fact.element_limit,
        guarded_limit: fact.guarded_limit, element_marker: fact.element_marker, element_other: fact.element_other, ..};
}

// A second state can be represented by the next U32 after the end.
// Compare the exact stored bits, even if computing that state wraps.
// This widens the proposed invariant, so every read must exclude both.
fn storedMarker(units: const Module[:], m: const Module&, definitions: const u32[:],
    value: u32, domain: Fact&) -> bool {
    if domain.element_marker == 0 { return false; }
    if sameTerm(units, m, definitions, value, domain.element_marker) { return true; }
    if domain.element_other != 0 { return sameTerm(units, m, definitions, value, domain.element_other); }
    let base, step, added = matchAddConst(units, m, definitions, value);
    if !added || step != 1 || !sameTerm(units, m, definitions, base, domain.guarded_limit) ||
        !sameTerm(units, m, definitions, base, domain.element_marker) { return false; }
    domain.element_other = value;
    return true;
}

fn compatibleContent(units: const Module[:], m: const Module&, definitions: const u32[:],
    source: u32, domain: const Fact&, value: u32, facts: const Fact[:]) -> bool {
    let bound = contentEvidence(facts, source);
    if !sameIndexBound(units, m, definitions, contentLimit(bound), contentLimit(domain)) { return false; }
    for marker in [bound.element_marker, bound.element_other] {
        if marker != 0 && !sameTerm(units, m, definitions, marker, domain.element_marker) &&
            !sameTerm(units, m, definitions, marker, domain.element_other) &&
            !excludesMarker(units, m, definitions, value, marker, facts) { return false; }
    }
    return true;
}

fn hasLengthShrink(m: const Module&, definitions: const u32[:]) -> bool {
    return definitions.len != tables * m.bindings.len || m.bindings.len == 0 ||
        (definitions[4 * m.bindings.len] & length_shrunk) != 0;
}

// Propose the domain of one predecessor, then check every write on
// both paths. A length-only merge is never a certificate of membership.
fn joinContent(units: const Module[:], m: const Module&, definitions: const u32[:],
    result: u32, input: u32, facts: Fact[>..<]&) {
    var root = input;
    for _ in 0..16 {
        if root == 0 { return; }
        let bound = contentEvidence(facts[..], root);
        let limit = contentLimit(bound);
        if limit != 0 {
            var budget: i64 = 64;
            var joined = copyContent(bound, result);
            if preservesIndexBound(units, m, definitions, result, [root], joined, facts, budget) {
                facts.push(joined);
            }
            return;
        }
        let init = directDefinition(m, definitions, root);
        if init == 0 { return; }
        if m.node(init).tag == core::Tag.update {
            root = local(m, m.updateInfo(init).root);
        } else {
            root = local(m, init);
        }
    }
}

// A two-statement forwarding wrapper is allowed to bypass its append
// exactly when the requested width is zero.
fn zeroGrowthExit(units: const Module[:], m: const Module&, root: u32,
    params: const u32[:], summary: ReturnLenSummary) -> bool {
    if summary.param_idx >= params.len || summary.const_len >= params.len { return false; }
    let body = squid_direct_function::scratchReturned(m, root);
    if m.node(body).tag != core::Tag.block_ && m.node(body).tag != core::Tag.suite { return false; }
    let stmts = m.children(body);
    if stmts.len != 2 { return false; }
    let branch = m.node(stmts[0]);
    if branch.tag != core::Tag.if_stmt || branch.c != 0 { return false; }
    let exit = m.node(singleStatement(m, branch.b));
    if exit.tag != core::Tag.return_ || local(m, exit.a) != params[summary.param_idx] { return false; }
    let test = m.node(branch.a);
    if scalarOperator(units, m, test) != core::Op.equal || local(m, test.a) != params[summary.const_len] { return false; }
    let zero, literal = sameConstU32(m, [], test.b);
    let tail = squid_direct_function::scratchReturned(m, stmts[1]);
    var budget: i64 = 64;
    return literal && zero == 0 && m.node(tail).tag == core::Tag.call && appendOperand(m, tail, budget);
}

fn returnedGrowth(units: const Module[:], m: const Module&, definitions: const u32[:],
    result: u32, expr: u32, facts: const Fact[:]) -> Fact {
    let empty = Fact {0, 0, ..};
    var call = expr;
    var receiver: u32 = 0;
    var self_b: u32 = 0;
    if m.node(expr).tag == core::Tag.update {
        if m.updatePath(expr).len != 0 { return empty; }
        let info = m.updateInfo(expr);
        receiver = local(m, info.root);
        self_b = info.self_binding;
        call = info.value;
    }
    if call == 0 || (m.node(call).tag != core::Tag.call && m.node(call).tag != core::Tag.apply) { return empty; }
    let target, arity = lengthCallTarget(units, m, call);
    if target.binding == 0 || arity == 0 || arity > 64 { return empty; }
    // A constructor from scalar inputs cannot append to an existing owner.
    var has_input = false;
    for i in 0..arity {
        let arg = applicationArgument(m, call, arity, i);
        if local(m, arg) != 0 && isCollectionType(m, m.typeOf(arg)) { has_input = true; break; }
    }
    if !has_input { return empty; }
    let summary = summarizeCalleeReturnLength(units, m, call, target, arity);
    if summary.param_idx >= arity || (summary.kind != 6 && (summary.kind != 1 || summary.add_const == 0)) { return empty; }
    let input = applicationArgument(m, call, arity, summary.param_idx);
    if !isCollectionType(m, m.typeOf(input)) { return empty; }
    var prior = local(m, input);
    if prior != 0 && prior == self_b { prior = receiver; }
    if prior == 0 || lastOwnerInvalidation(m, definitions, prior, facts) >= 0 { return empty; }
    var result_fact = Fact {owner: 0, index: 0, grow_owner: result, grow_prev: prior, grow_min: summary.add_const, ..};
    if summary.kind == 6 {
        let amount = applicationArgument(m, call, arity, summary.const_len);
        if amount == 0 || m.typeOf(amount) != types::u32_type { return empty; }
        result_fact.grow_count = amount;
        var budget: i64 = 48;
        result_fact.grow_min = numberRange(units, m, definitions, amount, facts, [], budget).lo as u32;
    }
    return result_fact;
}

// Each successful append establishes a non-wrapping mathematical sum.
// Follow only earlier appends on the same length chain, in reverse order.
fn growthBase(units: const Module[:], m: const Module&, definitions: const u32[:],
    prior: u32, base: u32, facts: const Fact[:], before: i64) -> bool {
    var owner = prior;
    var term = base;
    var end = before;
    for _ in 0..8 {
        if owner == 0 || lastOwnerInvalidation(m, definitions, owner, facts) >= 0 { return false; }
        let measured = lengthOwner(units, m, origin(m, definitions, term));
        if measured != 0 && growsOrKeepsLength(units, m, definitions, owner, measured) { return true; }
        let sum = m.node(origin(m, definitions, term));
        if sum.ty != types::u32_type || scalarOperator(units, m, sum) != core::Op.add { return false; }
        var matched = false;
        while end > 0 {
            end--;
            let growth = facts[end];
            if growth.grow_count == 0 || !sameTerm(units, m, definitions, sum.b, growth.grow_count) ||
                !growsOrKeepsLength(units, m, definitions, owner, growth.grow_owner) { continue; }
            owner = growth.grow_prev;
            term = sum.a;
            matched = true;
            break;
        }
        if !matched { return false; }
    }
    return false;
}

fn growthContains(units: const Module[:], m: const Module&, definitions: const u32[:], growth: const Fact&,
    owner: u32, index: u32, facts: const Fact[:], before: i64) -> bool {
    let n = m.node(origin(m, definitions, index));
    if n.ty != types::u32_type || scalarOperator(units, m, n) != core::Op.add ||
        !growsOrKeepsLength(units, m, definitions, owner, growth.grow_owner) { return false; }
    for flipped in [false, true] {
        let base = if flipped { n.b } else { n.a };
        let offset = if flipped { n.a } else { n.b };
        if growthBase(units, m, definitions, growth.grow_prev, base, facts, before) &&
            isStrictlyLessThanNode(units, m, definitions, offset, growth.grow_count, facts) { return true; }
    }
    // A single append of first + second reserves two adjacent spans
    // only after proving the width computation itself did not wrap.
    let width = m.node(origin(m, definitions, growth.grow_count));
    if width.ty != types::u32_type || scalarOperator(units, m, width) != core::Op.add { return false; }
    var budget: i64 = 64;
    let first = numberRange(units, m, definitions, width.a, facts, [], budget);
    let second = numberRange(units, m, definitions, width.b, facts, [], budget);
    if first.hi + second.hi > 0xffffffff {
        var checked = false;
        for &fact in facts {
            if factProvesLe(units, m, definitions, fact, width.a, growth.grow_count) ||
                factProvesLe(units, m, definitions, fact, width.b, growth.grow_count) { checked = true; break; }
        }
        if !checked { return false; }
    }
    if growthBase(units, m, definitions, growth.grow_prev, n.a, facts, before) &&
        isStrictlyLessThanNode(units, m, definitions, n.b, width.a, facts) { return true; }
    let prefix = m.node(origin(m, definitions, n.a));
    return prefix.ty == types::u32_type && scalarOperator(units, m, prefix) == core::Op.add &&
        sameTerm(units, m, definitions, prefix.b, width.a) &&
        growthBase(units, m, definitions, growth.grow_prev, prefix.a, facts, before) &&
        isStrictlyLessThanNode(units, m, definitions, n.b, width.b, facts);
}

// Normalize the rejecting OR and accepting AND to the same two facts.
// Matching the length receiver and the subtrahend prevents both a
// cross-owner proof and a wrapping subtraction.
fn parameterSpan(units: const Module[:], m: const Module&, params: const core::Parameter[:],
    condition: u32, truth: bool) -> Validation {
    let n = m.node(condition);
    if n.tag != core::Tag.logical || (truth && n.op != core::Op.and_) ||
        (!truth && n.op != core::Op.or_) { return Validation {}; }
    let lower = guardFact(units, m, [], n.a, truth);
    let upper = guardFact(units, m, [], n.b, truth);
    if lower.comparison != core::Op.less_equal || upper.comparison != core::Op.less_equal ||
        lower.owner == 0 || lower.index == 0 || upper.index == 0 { return Validation {}; }
    let diff = m.node(upper.right);
    if diff.ty != types::u32_type || scalarOperator(units, m, diff) != core::Op.sub ||
        local(m, diff.b) != lower.index || lengthOwner(units, m, diff.a) != lower.owner { return Validation {}; }
    let collection = findParamOrdinal(params, lower.owner);
    let start = findParamOrdinal(params, lower.index);
    let count = findParamOrdinal(params, upper.index);
    if collection < 0 || start < 0 || count < 0 { return Validation {}; }
    return Validation {collection: collection, start: start, count: count, ..};
}

// A checked pair must be returned unchanged on every normal exit.
// Restrict the body to a single rejecting panic and the tuple return.
fn returnedSpan(units: const Module[:], caller: const Module&, pattern: u32, id: u32) -> Fact {
    let empty = Fact {0, 0, ..};
    if caller.pattern(pattern).tag != core::PatternTag.product { return empty; }
    let parts = caller.patternChildren(pattern);
    if parts.len != 2 { return empty; }
    let start = caller.pattern(parts[0]);
    let count = caller.pattern(parts[1]);
    if start.tag != core::PatternTag.bind || count.tag != core::PatternTag.bind ||
        start.a == 0 || count.a == 0 || caller.binding(start.a).ty != types::u32_type ||
        caller.binding(count.a).ty != types::u32_type { return empty; }
    let call = caller.call(id);
    let target = referenceTarget(units, caller, call.target);
    if target.binding == 0 || call.own != 0 { return empty; }
    let m .= units[target.unit - 1];
    let body .= m.body(target.binding);
    if !body || !body.is_function || body.runtime || body.is_kernel { return empty; }
    let params = m.bodyParameters(body);
    if params.len != call.arguments.len { return empty; }
    let suite = squid_direct_function::scratchReturned(m, body.root);
    if m.node(suite).tag != core::Tag.block_ && m.node(suite).tag != core::Tag.suite { return empty; }
    let stmts = m.children(suite);
    if stmts.len != 2 { return empty; }
    let branch = m.node(stmts[0]);
    if branch.tag != core::Tag.if_stmt || branch.c != 0 { return empty; }
    let reject = singleStatement(m, branch.b);
    if reject == 0 || m.node(squid_direct_function::scratchReturned(m, reject)).tag != core::Tag.panic { return empty; }
    let span = parameterSpan(units, m, params, branch.a, false);
    if span.collection < 0 { return empty; }
    let ret = squid_direct_function::scratchReturned(m, stmts[1]);
    if m.node(ret).tag != core::Tag.product { return empty; }
    let pair = m.children(ret);
    if pair.len != 2 || local(m, pair[0]) != params[span.start].binding ||
        local(m, pair[1]) != params[span.count].binding { return empty; }
    let owner = local(caller, fullViewReceiver(caller, call.arguments[span.collection]));
    if owner == 0 { return empty; }
    // Use references to the new tuple bindings, never aliases in definitions.
    var result = Fact {owner: 0, index: 0, span_owner: owner, ..};
    for node, i in caller.nodes {
        if node.tag != core::Tag.reference { continue; }
        let binding = local(caller, i as u32);
        if binding == start.a { result.span_start = i as u32; }
        if binding == count.a { result.span_len = i as u32; }
        if result.span_start != 0 && result.span_len != 0 { return result; }
    }
    return empty;
}

// Recover a bound on a value stored under a comparison that already
// indexed another array of the same size. Only a fixed scalar allocation
// size can be carried backwards through the loop induction.
fn testedPositions(units: const Module[:], m: const Module&, definitions: const u32[:],
    condition: u32, facts: Fact[>..<]&) {
    var test = condition;
    for _ in 0..8 {
        let n = m.node(test);
        if n.tag != core::Tag.logical {
            if n.tag != core::Tag.scalar && n.tag != core::Tag.associated { return; }
            for child in [n.a, n.b] {
                let array, index = readOperands(m, child);
                if local(m, array) == 0 || local(m, index) == 0 || m.typeOf(index) != types::u32_type { continue; }
                let size, _ = arrayConstructor(units, m, origin(m, definitions, array), collections::Op.fill);
                if local(m, size) != 0 && (definitions[4 * m.bindings.len] & length_resized) == 0 {
                    facts.push(Fact {owner: 0, index: local(m, index), loop_end: size, ..});
                }
            }
            return;
        }
        // The left operand is always evaluated. Do not follow a saved
        // Boolean back into an earlier iteration or another branch.
        test = n.a;
    }
}

// Prove each predecessor using its own comparison. An assignment may
// itself be a conditional merge (e.g. picking one of two children).
recursive fn mergedBelow(units: const Module[:], m: const Module&, definitions: const u32[:],
    binding: u32, limit: u32, facts: Fact[>..<]&, budget: i64&) -> bool {
    if binding == 0 || budget <= 0 { return false; }
    budget--;
    let value = directDefinition(m, definitions, binding);
    if value != 0 {
        if isStrictlyLessThanNode(units, m, definitions, value, limit, facts[..]) { return true; }
        let source = elementSource(m, definitions, value, facts[..]);
        if source != 0 {
            let domain = contentEvidence(facts[..], source);
            if sameIndexBound(units, m, definitions, contentLimit(domain), limit) &&
                (domain.element_marker == 0 || excludesMarker(units, m, definitions, value, domain.element_marker, facts[..])) &&
                (domain.element_other == 0 || excludesMarker(units, m, definitions, value, domain.element_other, facts[..])) {
                return true;
            }
        }
        let ref = local(m, origin(m, definitions, value));
        if ref != 0 { return mergedBelow(units, m, definitions, ref, limit, facts, budget); }
    }
    for &fact in facts[..] {
        if fact.index == binding && !fact.upper_only && fact.loop_end != 0 &&
            sameTerm(units, m, definitions, limit, fact.loop_end) { return true; }
        if fact.comparison == core::Op.less && local(m, fact.left) == binding &&
            sameTerm(units, m, definitions, limit, fact.right) { return true; }
    }
    let left, right, branch, found = carryMerge(m, definitions, binding);
    if !found || branch == 0 { return false; }
    for yes in [true, false] {
        var added: Fact[8] = [Fact {0, 0, ..}; 8];
        var count: i64 = 0;
        collectGuardFacts(units, m, definitions, m.node(branch).a, yes, added[..], count);
        let saved = facts.len;
        facts.append(added[..count]);
        let ok = mergedBelow(units, m, definitions, if yes { left } else { right }, limit, facts, budget);
        facts.resize(saved, Fact {0, 0, ..});
        if !ok { return false; }
    }
    return true;
}

fn joinIndexBound(units: const Module[:], m: const Module&, definitions: const u32[:],
    binding: u32, facts: Fact[>..<]&) {
    if hasLengthShrink(m, definitions) || (definitions[4 * m.bindings.len] & length_resized) != 0 { return; }
    var budget: i64 = 24;
    var at = facts.len;
    while at > 0 && budget > 0 {
        at--;
        let fact = facts[at];
        var limit = fact.guarded_limit;
        if fact.comparison == core::Op.less { limit = fact.right; }
        if fact.comparison == core::Op.greater { limit = fact.left; }
        if limit == 0 || m.typeOf(limit) != types::u32_type { continue; }
        if mergedBelow(units, m, definitions, binding, limit, facts, budget) {
            facts.push(Fact {owner: 0, index: binding, loop_end: limit, ..});
            return;
        }
    }
}
