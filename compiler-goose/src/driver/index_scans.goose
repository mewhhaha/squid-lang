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
    let value = directDefinition(m, definitions, carry.backedge);
    if value == 0 || !storage::arrayElement(m.types, m.binding(carry.iteration).ty).present { return 0; }
    let n = m.node(value);
    if n.tag == core::Tag.storage && n.c == ops::opCode(ops::Op.push) {
        if local(m, m.children(value)[0]) != carry.iteration { return 0; }
    } else {
        var args: u32[3] = [0; 3];
        var argc: i64 = 0;
        var target, field = unwrapCallTarget(units, m, value, args[..], argc);
        if argc != 2 || local(m, args[0]) != carry.iteration { return 0; }
        if field != 0 { target = methodTarget(units, m, 0xffffffff, field, types::Operator.none); }
        if target.unit == 0 || target.unit > units.len || target.binding == 0 { return 0; }
        let defining .= units[target.unit - 1];
        let body .= defining.body(target.binding);
        if !body || !squid_direct_function::isTwoParamPushForwarder(defining, body) { return 0; }
    }
    return if skipsIteration(m, id, budget) { 0 } else { carry.outgoing };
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
