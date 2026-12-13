// Prove the write of a stable counting pass. A pass starts with a
// permutation of the key positions. The exclusive prefix sum reserves
// one interval per bucket. Scattering the same permutation consumes
// exactly those intervals and produces a permutation for the next pass.
namespace squid_index_proofs;
namespace core = squid_check_core;
namespace ops = squid_check_storage_ops;
namespace types = squid_check_types;
namespace collections = squid_backend_collection_ops;
import .index_proofs;
import .index_ranges;
import direct.proven;
import check.core;
import check.storage_ops;
import check.types;
import backend.collection_ops;

fn bucketBinding(m: const Module&, loop_id: u32) -> u32 {
    let pattern = m.loopInfo(loop_id).pattern;
    if pattern == 0 || m.pattern(pattern).tag != core::PatternTag.bind { return 0; }
    return m.pattern(pattern).a;
}

fn zeroBased(m: const Module&, definitions: const u32[:], id: u32) -> bool {
    let loop_ = m.loopInfo(id);
    if loop_.kind != core::LoopKind.range { return false; }
    let first, known = sameConstU32(m, definitions, loop_.first);
    return known && first == 0;
}

// Never follow synthetic length-only definitions for array contents.
fn bucketDefinition(m: const Module&, definitions: const u32[:], binding: u32) -> u32 {
    if binding == 0 || definitions[binding] != m.binding(binding).initializer { return 0; }
    return definitions[binding];
}

fn bucketWrite(m: const Module&, definitions: const u32[:], result: u32) -> u32, u32 {
    let id = bucketDefinition(m, definitions, result);
    if id == 0 || m.node(id).tag != core::Tag.update { return 0, 0; }
    let path = m.updateSelectors(id);
    if path.len != 1 || path[0].kind != core::UpdateKind.index { return 0, 0; }
    return id, path[0].index;
}

fn bucketStep(units: const Module[:], m: const Module&, definitions: const u32[:],
    value: u32, prior: u32) -> bool {
    let step = m.node(value);
    if prior == 0 || scalarOperator(units, m, step) != core::Op.add || local(m, step.a) != prior { return false; }
    let amount, known = sameConstU32(m, definitions, step.b);
    return known && amount == 1;
}

// A digit selects one bank of counters. Its offset is digit * width,
// and the prefix loop reads and writes exactly base + bucket.
fn digitScale(units: const Module[:], m: const Module&, definitions: const u32[:],
    expr: u32, digit: u32) -> u32 {
    let op = m.node(origin(m, definitions, expr));
    if scalarOperator(units, m, op) != core::Op.mul || local(m, op.a) != digit { return 0; }
    let scale, known = sameConstU32(m, definitions, op.b);
    return if known { scale } else { 0 };
}

fn bankOffset(units: const Module[:], m: const Module&, definitions: const u32[:],
    expr: u32, digit: u32, width: u32) -> u32 {
    let op = m.node(origin(m, definitions, expr));
    if scalarOperator(units, m, op) != core::Op.add ||
        digitScale(units, m, definitions, op.a, digit) != width { return 0; }
    return op.b;
}

// The count pass may omit the mask when shifting already leaves
// exactly one digit. Match the same key value or pure projection.
fn countedKey(units: const Module[:], m: const Module&, definitions: const u32[:],
    expr: u32, ordinal: u32, width: u32, shift: u32) -> u32 {
    var value = origin(m, definitions, expr);
    if ordinal != 0 {
        let add = m.node(value);
        if scalarOperator(units, m, add) != core::Op.add { return 0; }
        let base, known = sameConstU32(m, definitions, add.a);
        if !known || base != ordinal * width { return 0; }
        value = origin(m, definitions, add.b);
    }
    let mask = m.node(value);
    if scalarOperator(units, m, mask) == core::Op.bit_and {
        let amount, known = sameConstU32(m, definitions, mask.b);
        if !known || amount != width - 1 { return 0; }
        value = origin(m, definitions, mask.a);
    } else if (0xffffffff as u32) >> shift != width - 1 { return 0; }
    if shift != 0 {
        let shr = m.node(value);
        if scalarOperator(units, m, shr) != core::Op.shift_right { return 0; }
        let bits, known = sameConstU32(m, definitions, shr.b);
        if !known || bits != shift { return 0; }
        value = origin(m, definitions, shr.a);
    }
    return value;
}

fn projectedKey(m: const Module&, expr: u32, projection: u32) -> u32 {
    if projection == 0 { return expr; }
    let op = m.node(expr);
    if op.tag != core::Tag.apply || local(m, op.a) != projection { return 0; }
    // Both traversals must compute the same digit for the same key.
    // In particular, an open effect row supplies no such guarantee.
    let arrow = m.types.node(m.typeOf(op.a));
    if arrow.tag != types::Tag.function || arrow.c != 0 { return 0; }
    return op.b;
}

// Check all the increments backwards from the counter loop's backedge.
// Every key contributes one unit to exactly one slot in each bank.
fn countsMatch(units: const Module[:], m: const Module&, definitions: const u32[:],
    id: u32, keys: u32, projection: u32, banks: u32, width: u32, bits: u32) -> bool {
    if m.loopCarries(id).len != 1 { return false; }
    let loop_ = m.loopInfo(id);
    let item = bucketBinding(m, id);
    if loop_.can_exit || item == 0 { return false; }
    if loop_.kind == core::LoopKind.array {
        if local(m, loop_.first) != keys { return false; }
    } else if !zeroBased(m, definitions, id) || lengthOwner(units, m, origin(m, definitions, loop_.end)) != keys { return false; }
    let carry = m.loopCarries(id)[0];
    let init = bucketDefinition(m, definitions, carry.incoming);
    if init == 0 { return false; }
    let count, seed = arrayConstructor(units, m, init, collections::Op.fill);
    let size, known = sameConstU32(m, definitions, count);
    let zero, filled = sameConstU32(m, definitions, seed);
    if !known || size != banks * width || !filled || zero != 0 { return false; }
    var cursor = carry.backedge;
    var ordinal = banks;
    while ordinal > 0 {
        ordinal--;
        let write, slot = bucketWrite(m, definitions, cursor);
        if write == 0 { return false; }
        let update = m.updateInfo(write);
        if !bucketStep(units, m, definitions, update.value, update.self_binding) { return false; }
        let word = countedKey(units, m, definitions, slot, ordinal, width, ordinal * bits);
        if word == 0 || m.typeOf(word) != types::u32_type { return false; }
        let key = projectedKey(m, word, projection);
        if key == 0 { return false; }
        if loop_.kind == core::LoopKind.array {
            if local(m, key) != item { return false; }
        } else {
            let array, index = elementRead(m, key);
            if array != keys || local(m, index) != item { return false; }
        }
        cursor = local(m, update.root);
    }
    return cursor == carry.iteration;
}

// A partial pass would invalidate the counts or the next permutation.
// A continue of the outer loop is safe only with all inputs unchanged.
fn completePasses(m: const Module&, outer: u32, histogram: u32, prefix: u32, scatter: u32) -> bool {
    for node, idx in m.nodes {
        if node.tag != core::Tag.break_ { continue; }
        if node.a == histogram || node.a == prefix || node.a == scatter { return false; }
        if node.a != outer || node.op != core::Op.continue_ { continue; }
        let values = m.breakValues(idx as u32);
        let carries = m.loopCarries(outer);
        if values.len != carries.len { return false; }
        for carry, ordinal in carries {
            if local(m, values[ordinal]) != carry.iteration { return false; }
        }
    }
    return true;
}

// The count at the old slot must be read before replacing it with
// the running total. The same total advances by precisely that count.
fn prefixBank(units: const Module[:], m: const Module&, definitions: const u32[:],
    prefix: u32, digit: u32, width: u32, counters: core::LoopCarry, total: core::LoopCarry) -> bool {
    let zero, known = sameConstU32(m, definitions, bucketDefinition(m, definitions, total.incoming));
    if !known || zero != 0 { return false; }
    let write, slot = bucketWrite(m, definitions, counters.backedge);
    if write == 0 { return false; }
    let update = m.updateInfo(write);
    if local(m, update.root) != counters.iteration || local(m, update.value) != total.iteration { return false; }
    let bucket = bucketBinding(m, prefix);
    if bucket == 0 || local(m, bankOffset(units, m, definitions, slot, digit, width)) != bucket { return false; }
    let add = m.node(bucketDefinition(m, definitions, total.backedge));
    if scalarOperator(units, m, add) != core::Op.add || local(m, add.a) != total.iteration { return false; }
    let source, read = elementRead(m, origin(m, definitions, add.b));
    return source == counters.iteration && sameTerm(units, m, definitions, read, slot);
}

// A bounded list alone can contain duplicates. Require the complete
// position sequence and an equally long destination before the first pass.
fn permutationInputs(units: const Module[:], m: const Module&, definitions: const u32[:],
    keys: u32, ids: u32, next: u32) -> bool {
    let order = bucketDefinition(m, definitions, ids);
    let dest = bucketDefinition(m, definitions, next);
    if order == 0 || dest == 0 { return false; }
    let op = m.node(order);
    if op.tag == core::Tag.storage && op.c == ops::opCode(ops::Op.indices) {
        if local(m, m.children(order)[0]) != keys { return false; }
    } else {
        var budget: i64 = 128;
        var count = positionCount(units, m, order);
        if count == 0 { count = returnedPermutationLimit(units, m, order, budget, 0); }
        if indexBoundOwner(units, m, definitions, count) != keys { return false; }
    }
    let out = m.node(dest);
    if out.tag == core::Tag.storage && out.c == ops::opCode(ops::Op.copy) {
        return local(m, m.children(dest)[0]) == ids;
    }
    let size, _ = arrayConstructor(units, m, dest, collections::Op.fill);
    return lengthOwner(units, m, origin(m, definitions, size)) == keys;
}

fn scatterWrite(units: const Module[:], m: const Module&, definitions: const u32[:],
    scatter: u32, ids: u32, dest: core::LoopCarry, offsets: core::LoopCarry,
    digit: u32, width: u32) -> u32, u32, u32, u32 {
    let write, at = bucketWrite(m, definitions, dest.backedge);
    let step, slot = bucketWrite(m, definitions, offsets.backedge);
    if write == 0 || step == 0 { return 0, 0, 0, 0; }
    let copy = m.updateInfo(write);
    let bump = m.updateInfo(step);
    let table, read = elementRead(m, origin(m, definitions, at));
    if local(m, copy.root) != dest.iteration || local(m, bump.root) != offsets.iteration ||
        table != offsets.iteration || !sameTerm(units, m, definitions, read, slot) ||
        !bucketStep(units, m, definitions, bump.value, local(m, at)) { return 0, 0, 0, 0; }
    let mask = m.node(origin(m, definitions, bankOffset(units, m, definitions, slot, digit, width)));
    if scalarOperator(units, m, mask) != core::Op.bit_and { return 0, 0, 0, 0; }
    let amount, known = sameConstU32(m, definitions, mask.b);
    if !known || amount != width - 1 { return 0, 0, 0, 0; }
    let shr = m.node(origin(m, definitions, mask.a));
    if scalarOperator(units, m, shr) != core::Op.shift_right { return 0, 0, 0, 0; }
    let bits = digitScale(units, m, definitions, shr.b, digit);
    let word = origin(m, definitions, shr.a);
    if bits == 0 || m.typeOf(word) != types::u32_type { return 0, 0, 0, 0; }
    let projection = if m.node(word).tag == core::Tag.apply { local(m, m.node(word).a) } else { 0 };
    let keys, index = elementRead(m, projectedKey(m, word, projection));
    let item = bucketBinding(m, scatter);
    if keys == 0 || item == 0 || local(m, index) == 0 || local(m, index) != local(m, copy.value) { return 0, 0, 0, 0; }
    let loop_ = m.loopInfo(scatter);
    if loop_.kind == core::LoopKind.array {
        if local(m, loop_.first) != ids || local(m, index) != item { return 0, 0, 0, 0; }
    } else {
        let source, pos = elementRead(m, origin(m, definitions, index));
        if !zeroBased(m, definitions, scatter) || lengthOwner(units, m, origin(m, definitions, loop_.end)) != keys ||
            source != ids || local(m, pos) != item { return 0, 0, 0, 0; }
    }
    return write, keys, projection, bits;
}

// Recognize the two ordered loops of a counting pass by their SSA
// connections. Only the single destination update gets a proof.
fn histogramWrite(units: const Module[:], m: const Module&, definitions: const u32[:], id: u32) -> u32 {
    let carries = m.loopCarries(id);
    if carries.len != 3 || !zeroBased(m, definitions, id) { return 0; }
    let loop_ = m.loopInfo(id);
    let digit = bucketBinding(m, id);
    let banks, known = sameConstU32(m, definitions, loop_.end);
    if digit == 0 || !known || banks == 0 || banks > 8 || m.node(loop_.body).tag != core::Tag.suite { return 0; }
    var prefix: u32 = 0;
    var scatter: u32 = 0;
    for stmt in m.children(loop_.body) {
        let n = m.node(stmt);
        if n.tag == core::Tag.bind { continue; }
        if n.tag == core::Tag.if_stmt && n.c == 0 && prefix == 0 {
            let jump = singleStatement(m, n.b);
            if jump == 0 || m.node(jump).tag != core::Tag.break_ || m.node(jump).a != id { return 0; }
            continue;
        }
        if n.tag != core::Tag.loop_ || m.loopCarries(stmt).len != 2 || scatter != 0 { return 0; }
        if prefix == 0 { prefix = stmt; } else { scatter = stmt; }
    }
    if scatter == 0 || !zeroBased(m, definitions, prefix) { return 0; }
    let width, fixed = sameConstU32(m, definitions, m.loopInfo(prefix).end);
    if !fixed || width < 2 || width > 65536 || (width & (width - 1)) != 0 { return 0; }
    let sums = m.loopCarries(prefix);
    let ci: i64 = if m.binding(sums[0].iteration).ty == types::u32_type { 1 } else { 0 };
    let counters = sums[ci];
    if !prefixBank(units, m, definitions, prefix, digit, width, counters, sums[1-ci]) { return 0; }
    let writes = m.loopCarries(scatter);
    let oi: i64 = if writes[0].incoming == counters.outgoing { 0 } else { 1 };
    let offsets = writes[oi];
    let dest = writes[1-oi];
    if offsets.incoming != counters.outgoing { return 0; }
    var counts: u32 = 0;
    var next: u32 = 0;
    var ids: u32 = 0;
    var source: u32 = 0;
    var swapped: u32 = 0;
    for carry in carries {
        if carry.iteration == counters.incoming {
            if carry.backedge != offsets.outgoing { return 0; }
            counts = carry.incoming;
        } else if carry.iteration == dest.incoming {
            next = carry.incoming;
            swapped = local(m, bucketDefinition(m, definitions, carry.backedge));
        } else {
            if local(m, bucketDefinition(m, definitions, carry.backedge)) != dest.outgoing { return 0; }
            ids = carry.incoming;
            source = carry.iteration;
        }
    }
    if counts == 0 || ids == 0 || next == 0 ||
        local(m, bucketDefinition(m, definitions, swapped)) != source { return 0; }
    let write, keys, projection, bits = scatterWrite(units, m, definitions, scatter, source, dest, offsets, digit, width);
    if write == 0 || bits > 32 / banks || !permutationInputs(units, m, definitions, keys, ids, next) { return 0; }
    let histogram, _, found = findLoopCarryOutgoing(m, counts);
    if !found || !completePasses(m, id, histogram, prefix, scatter) ||
        !countsMatch(units, m, definitions, histogram, keys, projection, banks, width, bits) { return 0; }
    return write;
}

// Inspect loop headers before building a module-wide definition table.
fn hasCountingPass(m: const Module&) -> bool {
    if m.loops.len < 4 { return false; }
    for loop_ in m.loops {
        if loop_.kind != core::LoopKind.range || loop_.pattern == 0 || loop_.carries.len != 3 ||
            m.node(loop_.body).tag != core::Tag.suite { continue; }
        var inner = 0;
        for stmt in m.children(loop_.body) {
            if m.node(stmt).tag == core::Tag.loop_ && m.loopCarries(stmt).len == 2 { inner++; }
        }
        if inner == 2 { return true; }
    }
    return false;
}

fn proveHistogramWrites(units: const Module[:], m: const Module&, definitions: const u32[:]) {
    for node, idx in m.nodes {
        if node.tag != core::Tag.loop_ { continue; }
        let write = histogramWrite(units, m, definitions, idx as u32);
        if write != 0 { squid_direct_proven::markProven(m.unit, write); }
    }
}
