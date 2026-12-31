// Checked Core -> three primitive graph -> Wasm. Planning is transactional:
// no code, labels, bindings or output locals are changed before seal succeeds.
// The mixed mode tries a whole function first, then total subexpressions in
// functions needing the ordinary effect, ownership or storage protocol.
namespace squid_direct_function;
namespace ast = squid_parse_ast;
namespace three = squid_three;
namespace core = squid_check_core;
namespace types = squid_check_types;
namespace emit = squid_direct_emit;
namespace reloc = squid_direct_relocations;
namespace wasmty = squid_direct_types;
namespace wasm = squid_direct_writer;
import .function;
import .three;

struct ThreeBinding { binding: u32, word: u32 }
struct ThreeReturn { target: u32, path: u32, value: u32 }
struct ThreeLiteral { unit: u32, node: u32 }
struct ThreeBackedge { reg: u32, old: u32, next: u32 }
// The environment of an array fold supplies a length and, on each enabled
// tick, a scalar element. The index and its valid bit come from the graph.
struct ThreeStream {
    source: Val = Val {},
    site: u32 = 0,
    binding: u32 = 0,
    length: u32 = 0
}
struct ThreeRead {
    stream: u32,
    site: u32,
    index: u32,
    valid: u32,
    item: u32,
    invalid: u32 = 0,
    unit: u32 = 0
}
// A collected stream has a private output protocol. Only its initial
// literal and the driver can touch storage. Each tick observes at most
// one event and one payload. The port itself is never a scalar wire.
struct ThreeSink {
    ty: Ty = 0,
    port: u32 = 0,
    seed: u32 = 0,
    stmt: u32 = 0,
    item: u32 = 0,
    present: u32 = 0,
    payload: u32 = 0,
    handle: Val = Val {}
}
root struct ThreePlan {
    bindings: ThreeBinding[>..<] = [],
    exits: ThreeReturn[>..<] = [],
    constants: ThreeLiteral[>..<] = [],
    calls: BindingRef[>..<] = [],
    env: Env = Env {},
    base: i64 = 0,
    path: u32 = 0,
    yes: u32 = 0,
    no: u32 = 0,
    loop_id: u32 = 0,
    streams: ThreeStream[>..<] = [],
    sink: ThreeSink = ThreeSink {},
    reads: ThreeRead[>..<] = [],
    breaks: u32[>..<] = [],
    regs: u32[>..<] = [],
    pending: ThreeBackedge[>..<] = [],
    again: u32 = 0,
    next: u32[>..<] = [],
    visited: u32 = 0,
    failed: u32 = 0,
    reason: Chars = ""
}

fn threeReject(p: ThreePlan&, id: u32, why: Chars) -> u32 {
    if p.reason.len == 0 { p.failed = id; p.reason = why; }
    return 0;
}
fn threeType(m: const Module&, id: u32) -> Ty {
    if id == 0 { return wasmty::unit; }
    let t = m.typeOf(id);
    if t >= types::unit && t <= types::i16_type { return wasmty::lowerBuiltin(t); }
    return wasmty::never;
}
// Restrict the boundary to concrete register layouts. A pointer, packed
// field or an unresolved type is not a product of the declared fields.
fn threeConcrete(g: Generator&, m: const Module&, env: Env, tid: TId) -> Ty {
    if tid == 0 { return wasmty::never; }
    if tid <= types::i16_type { return wasmty::lowerBuiltin(tid); }
    let tag = m.types.node(tid).tag;
    if tag != types::Tag.product && tag != types::Tag.record && tag != types::Tag.nominal &&
        tag != types::Tag.variable && tag != types::Tag.bound && tag != types::Tag.usage &&
        tag != types::Tag.array && tag != types::Tag.rigid { return wasmty::never; }
    let t, ok = lowerInEnv(g, m, tid, env);
    if !ok { return wasmty::never; }
    return t;
}
// Return the arity and (for a single-constructor type) the payload.
// Multiple nullary constructors give just a U32 discriminant.
fn threeShape(g: Generator&, t: Ty) -> u32, Ty {
    if t <= wasmty::never { return 0, wasmty::never; }
    let info = g.types.node(t);
    let boxed, err = g.types.boxed(t);
    if err != Error.none || boxed { return 0, wasmty::never; }
    if info.tag == wasmty::Tag.tuple || info.tag == wasmty::Tag.record {
        return info.b, wasmty::never;
    }
    if info.tag == wasmty::Tag.nominal {
        let packed, _, perr = g.types.packedBitfieldCarrier(t);
        if packed || perr != Error.none { return 0, wasmty::never; }
        let cases, cerr = g.types.variants(t);
        if cerr != Error.none || cases.len == 0 || g.types.meta[t].recursive_.present { return 0, wasmty::never; }
        if cases.len == 1 {
            let payload = g.types.variant_payloads[cases.payloads];
            if payload != wasmty::unit { return 1, payload; }
            return 0, wasmty::never;
        }
        for i in 0..(cases.len as i64) {
            if g.types.variant_payloads[cases.payloads + i] != wasmty::unit { return 0, wasmty::never; }
        }
        return 1, wasmty::unit;
    }
    return 0, wasmty::never;
}
// A two-way sum with one nullary alternative is presence plus payload.
// Only admit the explicit tag layout, never a pointer or a niche encoding.
fn threeOptional(g: Generator&, t: Ty) -> Ty, u32, u32 {
    if t <= wasmty::never || g.types.node(t).tag != wasmty::Tag.nominal { return wasmty::never, 0, 0; }
    let cases, err = g.types.variants(t);
    if err != Error.none || cases.len != 2 { return wasmty::never, 0, 0; }
    let a = g.types.variant_payloads[cases.payloads];
    let b = g.types.variant_payloads[cases.payloads + 1];
    let payload = if a == wasmty::unit { b } else { a };
    if three::width(payload) == 0 || (a != wasmty::unit && b != wasmty::unit) { return wasmty::never, 0, 0; }
    let layout, lerr = g.types.layout(t);
    if lerr != Error.none || layout.len != 2 || layout[0] != VT_i32 ||
        layout[1] != (if three::isWide(payload) { VT_i64 } else { VT_i32 }) { return wasmty::never, 0, 0; }
    let first = g.types.variant_tags[cases.tags];
    let second = g.types.variant_tags[cases.tags + 1];
    if a == wasmty::unit { return payload, second, first; }
    return payload, first, second;
}
fn threeMember(g: const Generator&, t: Ty, payload: Ty, i: i64) -> Ty {
    if payload == wasmty::unit { return wasmty::u32_; }
    if payload != wasmty::never { return payload; }
    if g.types.node(t).tag == wasmty::Tag.tuple { return g.types.tupleItems(t)[i]; }
    return g.types.recordField(t, i).ty;
}
fn threeTuple(n: three::Net&, t: Ty, fields: const u32[:]) -> u32 {
    var cursor: u32 = 0;
    var at = fields.len;
    while at > 0 {
        at -= 1;
        if fields[at] == 0 { return 0; }
        cursor = three::pair(n, if at == 0 { t } else { wasmty::unit }, fields[at], cursor);
    }
    return cursor;
}
recursive fn threePort(g: Generator&, f: const Fn&, n: three::Net&, v: Val, t: Ty, at: u32&, site: u32, depth: u32) -> u32 {
    if depth > 12 || n.broken || at > v.len { return 0; }
    if three::width(t) != 0 {
        if at == v.len { return 0; }
        let loc = w(g, v, at);
        if isShadowWord(loc) || localType(g, f, loc) != (if three::isWide(t) { VT_i64 } else { VT_i32 }) { return 0; }
        at += 1;
        return three::input(n, t, loc);
    }
    let tag = g.types.node(t).tag;
    if tag == wasmty::Tag.array || tag == wasmty::Tag.view {
        // An immutable input may be passed through a static product.
        // Its storage stays outside the graph. It cannot be selected,
        // returned or delayed, only observed via length and indexed reads.
        let layout, err = g.types.layout(t);
        if err != Error.none || layout.len == 0 || at + layout.len > v.len ||
            (tag == wasmty::Tag.array && findDirectArrayBySlot(f, w(g, v, at)) >= 0) { return 0; }
        let start = v.start + at;
        at += layout.len as u32;
        return three::addWord(n, three::Word { form: three::Form.input, ty: t, a: start, b: layout.len as u32, c: site });
    }
    var fields: u32[16] = [0; 16];
    let count, payload = threeShape(g, t);
    if count == 0 {
        let some, _, _ = threeOptional(g, t);
        if some == wasmty::never {
            // An unobserved field does not need a representation. Skip
            // its *declared* ABI slice and leave an opaque, zero-width
            // port. No gate may inspect it or let it escape as a result.
            if depth == 0 { return 0; }
            let layout, err = g.types.layout(t);
            if err != Error.none || at + layout.len > v.len { return 0; }
            at += layout.len as u32;
            return three::addWord(n, three::Word { form: three::Form.input, ty: t });
        }
        fields[0] = threePort(g, f, n, v, wasmty::u32_, at, site, depth + 1);
        fields[1] = threePort(g, f, n, v, some, at, site, depth + 1);
        return threeTuple(n, t, fields[..2]);
    }
    if count > fields.len { return 0; }
    for i in 0..(count as i64) {
        let child = threeMember(g, t, payload, i);
        fields[i] = threePort(g, f, n, v, child, at, site, depth + 1);
        if fields[i] == 0 { return 0; }
    }
    return threeTuple(n, t, fields[..count]);
}
fn threeBind(p: ThreePlan&, binding: u32, word: u32) {
    if binding != 0 { p.bindings.push(ThreeBinding { binding, word }); }
}
fn threeLocal(g: Generator&, f: const Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, binding: u32) -> u32 {
    if binding == 0 { return threeReject(p, id, "nonlocal"); }
    var end = p.bindings.len;
    while end > p.base {
        end -= 1;
        if p.bindings[end].binding == binding { return p.bindings[end].word; }
    }
    if p.base != 0 || m.unit != f.unit { return threeReject(p, id, "unbound"); }
    let v, known = bindGet(g, f, binding);
    let _, cell = withCellType(g, f, binding);
    if cell || !known || handlerStateRoot(g, f, m, id) != 0 { return threeReject(p, id, "port"); }
    var at: u32 = 0;
    let made = threePort(g, f, n, v, v.ty, at, id, 0);
    if made == 0 || at != v.len { return threeReject(p, id, "port"); }
    threeBind(p, binding, made);
    return made;
}

fn threeAnd(n: three::Net&, p: const ThreePlan&, a: u32, b: u32) -> u32 {
    if a == p.yes { return b; }
    if b == p.yes || a == b { return a; }
    return three::mux(n, a, b, p.no);
}
fn threeOr(n: three::Net&, p: const ThreePlan&, a: u32, b: u32) -> u32 {
    if a == p.no { return b; }
    if b == p.no || a == b { return a; }
    return three::mux(n, a, p.yes, b);
}
// Hoist a length only when the source has to be opened unconditionally.
// All other observations of that same immutable input share this port.
recursive fn threeStream(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, depth: u32) -> u32, u32 {
    let source = threeWalk(g, f, m, p, n, id, depth + 1);
    let port = n.words[source];
    if source == p.sink.port || port.form != three::Form.input ||
        (tagOf(g, port.ty) != wasmty::Tag.array && tagOf(g, port.ty) != wasmty::Tag.view) {
        return threeReject(p, id, "stream-source"), 0;
    }
    for existing, i in p.streams[..] {
        if existing.binding == source { return existing.length, i as u32; }
    }
    if p.path != p.yes || n.clock != 0 || p.reads.len != 0 {
        return threeReject(p, id, "conditional-source"), 0;
    }
    let container = Val { port.ty, port.a, port.b };
    let end = three::input(n, wasmty::u32_, three::missing);
    let position = p.streams.len as u32;
    p.streams.push(ThreeStream { source: container, site: port.c, binding: source, length: end });
    return end, position;
}
// A read is a pair of observations. Its payload can disappear, its error
// cannot. Address and enable are equations earlier than the payload input.
recursive fn threeRead(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&,
                       site: u32, source: u32, subscript: u32, depth: u32) -> u32 {
    let end, stream = threeStream(g, f, m, p, n, source, depth);
    if end == 0 { return 0; }
    let element = g.types.node(p.streams[stream].source.ty).a;
    if three::width(element) == 0 || element != threeConcrete(g, m, p.env, m.typeOf(site)) { return threeReject(p, site, "stream-element"); }
    let index = threeWalk(g, f, m, p, n, subscript, depth + 1);
    if n.words[index].ty != wasmty::u32_ { return threeReject(p, subscript, "stream-index"); }
    let enabled = if n.clock == 0 { p.path } else { three::mux(n, n.clock, p.no, p.path) };
    let bounded = three::operation(n, core::Op.less, wasmty::boolean, index, end);
    let valid = threeAnd(n, p, enabled, bounded);
    let invalid = three::mux(n, bounded, p.no, enabled);
    let item = three::input(n, element, three::missing);
    p.reads.push(ThreeRead { stream, site, index, valid, item, invalid, m.unit });
    return item;
}

// An early return is a pulse carrying a value. A block consumes its own
// pulses only. Outer returns stay pending and disable the rest of the arm.
recursive fn threeBlock(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, depth: u32) -> u32 {
    let v = m.node(id);
    if v.c != 0 && !(p.sink.ty != 0 && p.base == 0 && v.c == 2 && v.b == 3 && v.tag == core::Tag.block_) {
        return threeReject(p, id, "special-block");
    }
    let first = p.exits.len;
    var result: u32 = 0;
    for child in m.children(id) {
        result = threeWalk(g, f, m, p, n, child, depth + 1);
        if p.reason.len != 0 || n.broken { return 0; }
    }
    if v.tag == core::Tag.block_ {
        var kept = first;
        for at in first..p.exits.len {
            let item = p.exits[at];
            if item.target != id {
                p.exits[kept] = item;
                kept += 1;
            } else {
                if result == 0 { result = item.value; }
                else { result = three::mux(n, item.path, item.value, result); }
                p.path = threeOr(n, p, p.path, item.path);
            }
        }
        p.exits.resize(kept);
    }
    return result;
}
recursive fn threeBranch(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, depth: u32) -> u32 {
    let v = m.node(id);
    let cond = threeWalk(g, f, m, p, n, v.a, depth + 1);
    if n.words[cond].ty != wasmty::boolean { return threeReject(p, id, "condition"); }
    let before = p.path;
    let pos = threeAnd(n, p, before, cond);
    let neg = three::mux(n, cond, p.no, before);
    if v.tag == core::Tag.logical {
        let and_op = v.op == core::Op.and_;
        let enabled = if and_op { pos } else { neg };
        p.path = enabled;
        let rhs = threeWalk(g, f, m, p, n, v.b, depth + 1);
        if n.words[rhs].ty != wasmty::boolean { return threeReject(p, id, "logical"); }
        if p.path == enabled { p.path = before; }
        else { p.path = threeOr(n, p, p.path, if and_op { neg } else { pos }); }
        return three::mux(n, cond, if and_op { rhs } else { p.yes }, if and_op { p.no } else { rhs });
    }
    p.path = pos;
    let a = threeWalk(g, f, m, p, n, v.b, depth + 1);
    let yes = p.path;
    p.path = neg;
    let b = threeWalk(g, f, m, p, n, v.c, depth + 1);
    if p.reason.len != 0 || n.broken { return 0; }
    if yes == pos && p.path == neg { p.path = before; }
    else { p.path = threeOr(n, p, yes, p.path); }
    for merge in m.branchMerges(id) {
        let left = threeLocal(g, f, m, p, n, id, merge.then_binding);
        let right = threeLocal(g, f, m, p, n, id, merge.else_binding);
        let value = three::mux(n, cond, left, right);
        threeBind(p, merge.result, value);
    }
    if v.tag == core::Tag.if_stmt { return 0; }
    if a == 0 { return b; }
    if b == 0 { return a; }
    return three::mux(n, cond, a, b);
}

// A tick computes one total transition. Observe the first disabled tick.
// A continue pulse selects its own backedge tuple, a break pulse its result
// tuple. Neither mutates a register read by another successor on this tick.
recursive fn threeBreak(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, depth: u32) -> u32 {
    let v = m.node(id);
    if p.loop_id == 0 || p.loop_id != v.a || m.breakValues(id).len != p.breaks.len {
        return threeReject(p, id, "outer-break");
    }
    let more = v.op == core::Op.continue_;
    for src, at in m.breakValues(id) {
        let word = threeWalk(g, f, m, p, n, src, depth + 1);
        if word == 0 { return threeReject(p, id, "break-value"); }
        if more { p.next[at] = three::mux(n, p.path, word, p.next[at]); }
        else { p.breaks[at] = three::mux(n, p.path, word, p.breaks[at]); }
    }
    if more { p.again = threeOr(n, p, p.path, p.again); }
    p.path = p.no;
    return 0;
}
// A later loop may need many ticks. Hold the preceding loop's final
// vector throughout those ticks. The last vector needs no hold because
// the driver stops at its first disabled tick.
fn threeCloseLoop(p: ThreePlan&, n: three::Net&, last: bool) {
    let active = n.clock;
    for edge in p.pending[..] {
        let next = if last { edge.next } else { three::mux(n, active, edge.next, edge.old) };
        three::connect(n, edge.reg, next);
    }
    p.pending.resize(0);
}
recursive fn threeLoop(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, depth: u32) -> u32 {
    let info = m.loopInfo(id);
    if p.loop_id != 0 { return threeReject(p, id, "nested-loop"); }
    if info.kind == core::LoopKind.update_ {
        return threeReject(p, id, "collection-loop");
    }
    let before = p.path;
    let earlier = n.clock;
    if p.sink.port != 0 && (p.base != 0 || info.can_exit || earlier != 0 || before != p.yes) {
        return threeReject(p, id, "collector-control");
    }
    if earlier != 0 {
        threeCloseLoop(p, n, false);
        p.regs.resize(0);
        p.next.resize(0);
        p.breaks.resize(0);
        // While an earlier loop is running the new seed may still be
        // changing. Read it on the first tick with all earlier clocks off.
        let begin = three::mux(n, earlier, p.no, p.yes);
        let ready = three::past(n, wasmty::boolean);
        three::connect(n, ready, begin);
        n.ready = ready;
        p.path = threeAnd(n, p, begin, before);
    }
    let first_exit = p.exits.len;
    p.loop_id = id;
    p.again = p.no;
    if info.kind == core::LoopKind.range || info.kind == core::LoopKind.array {
        var first: u32 = 0;
        var end: u32 = 0;
        var source: u32 = 0;
        var element: Ty = wasmty::never;
        if info.kind == core::LoopKind.array {
            let size, stream = threeStream(g, f, m, p, n, info.first, depth);
            end = size;
            if end == 0 { return 0; }
            source = stream;
            element = g.types.node(p.streams[source].source.ty).a;
            if three::width(element) == 0 { return threeReject(p, id, "stream-element"); }
            first = three::literal(n, wasmty::u32_, 0);
        } else {
            first = threeWalk(g, f, m, p, n, info.first, depth + 1);
            end = threeWalk(g, f, m, p, n, info.end, depth + 1);
        }
        if n.words[first].ty != wasmty::u32_ || n.words[end].ty != wasmty::u32_ || p.exits.len != first_exit {
            return threeReject(p, id, "range");
        }
        let index, reg = three::seeded(n, first);
        let one = three::literal(n, wasmty::u32_, 1);
        let step = three::operation(n, core::Op.add, wasmty::u32_, index, one);
        p.pending.push(ThreeBackedge { reg, index, step });
        let more = three::operation(n, core::Op.less, wasmty::boolean, index, end);
        p.path = threeAnd(n, p, p.path, more);
        var value = index;
        if info.kind == core::LoopKind.array {
            value = three::input(n, element, three::missing);
            p.reads.push(ThreeRead { stream: source, site: p.streams[source].site, index: index, valid: p.path, item: value });
        }
        if info.pattern != 0 {
            let pat = m.pattern(info.pattern);
            if pat.tag == core::PatternTag.bind { threeBind(p, pat.a, value); }
            else if pat.tag != core::PatternTag.wildcard { return threeReject(p, id, "range-pattern"); }
        }
    }
    for carry in m.loopCarries(id) {
        let seed = threeLocal(g, f, m, p, n, id, carry.incoming);
        if seed == 0 { return threeReject(p, id, "loop-seed"); }
        if seed == p.sink.port {
            // Only an isolated, final conditional append owns the output.
            // Exact builders may reserve the entire array up front. Leave
            // that different resource protocol to the ordinary backend.
            let loop_body = m.node(info.body);
            if p.sink.stmt != 0 || (loop_body.tag != core::Tag.suite && loop_body.tag != core::Tag.block_) ||
                loop_body.b == 0 || info.kind == core::LoopKind.forever {
                return threeReject(p, id, "collector-body");
            }
            let stmt = m.children(info.body)[loop_body.b - 1];
            let item, predicate, why = appendStream(g, m, stmt, p.sink.ty, carry.iteration, carry.backedge);
            if why.len != 0 || predicate == 0 { return threeReject(p, id, "collector-step"); }
            p.sink.stmt = stmt;
            p.sink.item = item;
            p.regs.push(0);
            p.next.push(0);
            p.breaks.push(seed);
            continue;
        }
        let old, reg = three::seeded(n, seed);
        threeBind(p, carry.iteration, old);
        p.breaks.push(old);
        p.next.push(old);
        p.regs.push(reg);
    }
    let _ = threeWalk(g, f, m, p, n, info.body, depth + 1);
    if p.reason.len != 0 || n.broken { return 0; }
    if p.sink.port != 0 && (p.exits.len != first_exit || p.again != p.no) {
        return threeReject(p, id, "collector-exit");
    }
    for carry, at in m.loopCarries(id) {
        if p.regs[at] == 0 {
            threeBind(p, carry.outgoing, p.sink.port);
            continue;
        }
        var next = p.next[at];
        if p.path != p.no {
            let back = threeLocal(g, f, m, p, n, id, carry.backedge);
            if back == 0 { return threeReject(p, id, "backedge"); }
            next = three::mux(n, p.again, next, back);
        }
        let old = threeLocal(g, f, m, p, n, id, carry.iteration);
        p.pending.push(ThreeBackedge { p.regs[at], old, next });
        threeBind(p, carry.outgoing, p.breaks[at]);
    }
    let clock = threeOr(n, p, p.path, p.again);
    let active = if earlier == 0 { clock } else { threeOr(n, p, earlier, clock) };
    n.clock = active;
    p.path = before;
    // At a return no backedge fires. Observe its pulse on the terminal
    // tick and suppress subsequent statements in the enclosing block.
    for exit in p.exits[first_exit..] { p.path = three::mux(n, exit.path, p.no, p.path); }
    p.loop_id = 0;
    return 0;
}

// Only method projections with a statically resolved target can expand.
// Actual fields and callbacks keep their own semantics.
fn threeMethod(g: Generator&, m: const Module&, p: const ThreePlan&, id: u32) -> BindingRef {
    let node = m.node(id);
    if node.tag != core::Tag.project || m.projectionVariants(node.b).len != 0 { return BindingRef { 0, 0 }; }
    let t = threeConcrete(g, m, p.env, m.typeOf(node.a));
    if t <= wasmty::never { return scalarProjectTarget(g, m, id); }
    let kind = g.types.node(t).tag;
    if kind == wasmty::Tag.nominal || kind == wasmty::Tag.array || kind == wasmty::Tag.view {
        let target, ok, _ = g.dispatchTargetForReceiver(m, m.typeOf(node.a), t, m.projection(node.b).field, types::Operator.none);
        if ok && g.hasUnit(target.unit) { return target; }
    }
    return BindingRef { 0, 0 };
}
// Static calls expand to shared wires. An explicit frame boundary separates
// the binding namespaces, even when the callee lives in the same module.
recursive fn threeCall(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, depth: u32) -> u32 {
    let t = threeConcrete(g, m, p.env, m.typeOf(id));
    if t <= wasmty::never && three::width(t) == 0 { return threeReject(p, id, "call-result"); }
    // A pipeline can supply the last argument to an otherwise static
    // partial application. Collect all arguments before requiring saturation.
    var target = BindingRef { 0, 0 };
    var supplied: u32[8] = [0; 8];
    var start_arg = supplied.len;
    var head = id;
    while m.node(head).tag == core::Tag.apply {
        if start_arg == 0 { return threeReject(p, id, "call-arity"); }
        start_arg -= 1;
        supplied[start_arg] = m.node(head).b;
        head = m.node(head).a;
    }
    let node = m.node(head);
    if node.tag == core::Tag.project {
        if head == id && t == wasmty::u32_ && threeType(m, node.a) == wasmty::never &&
            readsLength(g, m, node.a, m.projection(node.b).field, p.env) {
            let length, _ = threeStream(g, f, m, p, n, node.a, depth);
            return length;
        }
        target = threeMethod(g, m, p, head);
        if target.unit == 0 && head == id { return threeField(g, f, m, p, n, id, depth, t); }
        if start_arg == 0 { return threeReject(p, id, "method-arity"); }
        start_arg -= 1;
        supplied[start_arg] = node.a;
    } else if node.tag == core::Tag.call {
        let call = m.call(head);
        if call.arguments.len > start_arg { return threeReject(p, id, "call-arity"); }
        start_arg -= call.arguments.len;
        for arg, at in call.arguments { supplied[start_arg + at] = arg; }
        target = recordAliasChain(g, g.resolve(m, call.target));
    } else if node.tag == core::Tag.reference && localRef(m, head) == 0 {
        target = recordAliasChain(g, g.resolve(m, m.reference(head)));
    } else { return threeReject(p, id, emit::nodeTagName(node.tag)); }
    if !g.hasUnit(target.unit) || target.binding == 0 { return threeReject(p, id, "callee"); }
    let count = supplied.len - start_arg;
    if count == 0 { return threeReject(p, id, "nullary-call"); }
    var args: u32[8] = [0; 8];
    for arg, at in supplied[start_arg..] {
        args[at] = threeWalk(g, f, m, p, n, arg, depth + 1);
        if args[at] == 0 { return threeReject(p, id, "call-input"); }
    }
    let tm .= g.units[target.unit - 1];
    if target.binding >= tm.bindings.len || ast::isNoInlineHint(tm.binding(target.binding).capability_parameters.inline_hint) {
        return threeReject(p, id, "separate-call");
    }
    let alias, primitive = primitiveAlias(tm, target.binding);
    if primitive {
        let machine = tm.primitive(alias);
        if machine.kind == core::PrimitiveKind.scalar && machine.arity == count && count <= 2 {
            let value = three::operation(n, machine.op, t, args[0], args[1]);
            if value != 0 { g.recordInlined(target.unit, target.binding); return value; }
        }
        return threeReject(p, id, "primitive");
    }
    let body .= tm.body(target.binding);
    if !body || !body.is_function || body.runtime || body.is_kernel || body.exported ||
        body.root == 0 || body.parameters.len != count || p.calls.len >= 8 {
        return threeReject(p, id, "opaque-call");
    }
    for frame in p.calls[..] { if frame == target { return threeReject(p, id, "recursion"); } }
    let env = p.env;
    let base = p.base;
    let start = p.bindings.len;
    let exits = p.exits.len;
    let path = p.path;
    p.calls.push(target);
    p.bindings.push(ThreeBinding { 0, 0 });
    p.base = start + 1;
    p.env = Env {};
    for param, at in tm.bodyParameters(body) {
        g.types.match_(tm, param.ty, n.words[args[at]].ty, p.env);
        if threeConcrete(g, tm, p.env, param.ty) != n.words[args[at]].ty {
            return threeReject(p, id, "parameter");
        }
        threeBind(p, param.binding, args[at]);
    }
    let value = threeWalk(g, f, tm, p, n, body.root, depth + 1);
    p.bindings.resize(start);
    p.calls.pop();
    p.env = env;
    p.base = base;
    p.path = path;
    if p.reason.len != 0 { p.failed = id; return 0; }
    if p.exits.len != exits || value == 0 || n.words[value].ty != t { return threeReject(p, id, "callee-result"); }
    g.recordInlined(target.unit, target.binding);
    return value;
}

recursive fn threeProduct(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, depth: u32) -> u32 {
    let node = m.node(id);
    let t = threeConcrete(g, m, p.env, m.typeOf(id));
    let count, payload = threeShape(g, t);
    var fields: u32[16] = [0; 16];
    if count > fields.len { return threeReject(p, id, "product-layout"); }
    if node.tag == core::Tag.construct {
        let tag = m.constructor(node.a).tag;
        if hasConstructorInvariants(g, m, m.typeOf(id), tag) { return threeReject(p, id, "invariant"); }
        if count == 0 {
            let some, present, absent = threeOptional(g, t);
            if some == wasmty::never { return threeReject(p, id, "sum-layout"); }
            fields[0] = three::literal(n, wasmty::u32_, tag);
            if tag == absent && node.b == 0 { fields[1] = three::literal(n, some, 0); }
            else if tag == present {
                fields[1] = threeWalk(g, f, m, p, n, node.b, depth + 1);
                if n.words[fields[1]].ty != some { return threeReject(p, id, "optional-payload"); }
            } else { return threeReject(p, id, "sum-tag"); }
            return threeTuple(n, t, fields[..2]);
        }
        if payload == wasmty::never { return threeReject(p, id, "constructor"); }
        if payload == wasmty::unit {
            if node.b != 0 { return threeReject(p, id, "nullary"); }
            fields[0] = three::literal(n, wasmty::u32_, tag);
        } else {
            fields[0] = threeWalk(g, f, m, p, n, node.b, depth + 1);
            if n.words[fields[0]].ty != payload { return threeReject(p, id, "payload"); }
        }
    } else {
        if count == 0 || m.children(id).len != count || payload != wasmty::never { return threeReject(p, id, "product-arity"); }
        let source = m.types.node(m.typeOf(id));
        for child, i in m.children(id) {
            var pos = i;
            if source.tag == types::Tag.record {
                let at = if node.tag == core::Tag.record { m.recordDestinations(id)[i] as i64 } else { i };
                let field = m.types.recordField(source, at);
                let name, ok = g.types.fieldNameOf(m, field.name, true);
                if !ok { return threeReject(p, id, "field-name"); }
                pos = g.types.findField(t, name);
            }
            if pos < 0 || pos >= count || fields[pos] != 0 { return threeReject(p, id, "field-order"); }
            let value = threeWalk(g, f, m, p, n, child, depth + 1);
            if value == 0 || n.words[value].ty != threeMember(g, t, payload, pos) { return threeReject(p, id, "product-field"); }
            fields[pos] = value;
        }
    }
    return threeTuple(n, t, fields[..count]);
}
recursive fn threeField(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, depth: u32, t: Ty) -> u32 {
    let node = m.node(id);
    var value = threeWalk(g, f, m, p, n, node.a, depth + 1);
    if value == 0 || n.words[value].form != three::Form.pair { return threeReject(p, id, "projection"); }
    let variants = m.projectionVariants(node.b);
    if g.types.node(n.words[value].ty).tag == wasmty::Tag.nominal {
        if variants.len != 1 { return threeReject(p, id, "shared-field"); }
        value = n.words[value].a;
    }
    let receiver = n.words[value].ty;
    var index: i64 = -1;
    if g.types.node(receiver).tag == wasmty::Tag.tuple && variants.len == 1 {
        index = variants[0].field;
    } else if g.types.node(receiver).tag == wasmty::Tag.record {
        let name, ok = projectionFieldId(g, m, node.b);
        if ok { index = g.types.findField(receiver, name); }
    }
    let result = three::field(n, value, index);
    if result == 0 || n.words[result].ty != t { return threeReject(p, id, "field"); }
    return result;
}
recursive fn threePattern(g: Generator&, m: const Module&, p: ThreePlan&, n: three::Net&, pat: core::Pattern, input: u32, can_bind: bool) -> u32 {
    let t = n.words[input].ty;
    if input == 0 { return 0; }
    if pat.tag == core::PatternTag.wildcard { return p.yes; }
    if pat.tag == core::PatternTag.bind && can_bind {
        threeBind(p, pat.a, input);
        return p.yes;
    }
    if pat.tag == core::PatternTag.product {
        if g.types.node(t).tag != wasmty::Tag.tuple || g.types.node(t).b != pat.b { return 0; }
        var matches = p.yes;
        for child, i in m.extra[pat.a..pat.a + pat.b] {
            let item = three::field(n, input, i);
            let bit = threePattern(g, m, p, n, m.pattern(child), item, can_bind);
            if bit == 0 { return 0; }
            matches = threeAnd(n, p, matches, bit);
        }
        return matches;
    }
    if pat.tag == core::PatternTag.constructor && g.types.node(t).tag == wasmty::Tag.nominal {
        let count, payload = threeShape(g, t);
        let item = three::field(n, input, 0);
        if count == 0 {
            let some, present, absent = threeOptional(g, t);
            if some == wasmty::never { return 0; }
            let tag = m.constructor(pat.a).tag;
            let value = three::literal(n, wasmty::u32_, tag);
            let matches = three::operation(n, core::Op.equal, wasmty::boolean, item, value);
            if tag == absent && pat.b == 0 { return matches; }
            if tag != present || pat.b == 0 { return 0; }
            let field = three::field(n, input, 1);
            let child = threePattern(g, m, p, n, m.pattern(pat.b), field, can_bind);
            if child == 0 { return 0; }
            return threeAnd(n, p, matches, child);
        }
        if payload == wasmty::unit && pat.b == 0 {
            let tag = three::literal(n, wasmty::u32_, m.constructor(pat.a).tag);
            return three::operation(n, core::Op.equal, wasmty::boolean, item, tag);
        }
        if payload != wasmty::unit && pat.b != 0 { return threePattern(g, m, p, n, m.pattern(pat.b), item, can_bind); }
        return 0;
    }
    if pat.tag != core::PatternTag.constant || three::width(t) == 0 { return 0; }
    if pat.c == 0 {
        let lit = three::literal(n, t, pat.a, pat.b);
        return three::operation(n, core::Op.equal, wasmty::boolean, input, lit);
    }
    var low: u32 = 0;
    var high: u32 = 0;
    if pat.c == 2 {
        low = three::literal(n, t, m.extra[pat.a], m.extra[pat.a + 1]);
        high = three::literal(n, t, m.extra[pat.a + 2], m.extra[pat.a + 3]);
    } else {
        low = three::literal(n, t, pat.a);
        high = three::literal(n, t, pat.b);
    }
    let left = three::operation(n, core::Op.greater_equal, wasmty::boolean, input, low);
    let right = three::operation(n, core::Op.less_equal, wasmty::boolean, input, high);
    return threeAnd(n, p, left, right);
}

// Priority is part of the clock. A later arm can only fire if the earlier
// rows (including their guards) have all missed.
recursive fn threeMatch(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, depth: u32) -> u32 {
    var inputs: u32[8] = [0; 8];
    let args = m.matchInputs(id);
    if args.len > inputs.len || m.branchMerges(id).len != 0 { return threeReject(p, id, "match-layout"); }
    for arg, at in args {
        inputs[at] = threeWalk(g, f, m, p, n, arg, depth + 1);
        if inputs[at] == 0 { return threeReject(p, id, "match-input"); }
    }
    let before = p.path;
    var unchanged = true;
    var remaining = before;
    var resumed = p.no;
    var result: u32 = 0;
    var complete = false;
    var coverage: u32 = 0;
    for arm in m.matchArms(id) {
        var matches = p.no;
        let rows = m.armRows(arm);
        for row in rows {
            if m.rowPatterns(row).len != args.len { return threeReject(p, id, "row-arity"); }
            var accept = p.yes;
            for pat_id, i in m.rowPatterns(row) {
                let pat = m.pattern(pat_id);
                let bit = threePattern(g, m, p, n, pat, inputs[i], rows.len == 1);
                if bit == 0 { return threeReject(p, id, "pattern"); }
                if args.len == 1 && arm.guard_ == 0 && pat.tag == core::PatternTag.constructor {
                    let some, present, absent = threeOptional(g, n.words[inputs[i]].ty);
                    if some != wasmty::never {
                        let tag = m.constructor(pat.a).tag;
                        if tag == absent { coverage |= 1; }
                        if tag == present && pat.b != 0 &&
                            (m.pattern(pat.b).tag == core::PatternTag.bind || m.pattern(pat.b).tag == core::PatternTag.wildcard) {
                            coverage |= 2;
                        }
                    }
                }
                accept = threeAnd(n, p, accept, bit);
            }
            matches = threeOr(n, p, matches, accept);
        }
        if arm.guard_ != 0 {
            let guard_path = threeAnd(n, p, remaining, matches);
            p.path = guard_path;
            let test = threeWalk(g, f, m, p, n, arm.guard_, depth + 1);
            if n.words[test].ty != wasmty::boolean || p.path != guard_path { return threeReject(p, id, "guard"); }
            matches = threeAnd(n, p, matches, test);
        } else if matches == p.yes { complete = true; }
        let chosen = threeAnd(n, p, remaining, matches);
        remaining = three::mux(n, matches, p.no, remaining);
        p.path = chosen;
        let arm_value = threeWalk(g, f, m, p, n, arm.body, depth + 1);
        if p.reason.len != 0 || n.broken { return 0; }
        if arm_value != 0 {
            if result == 0 { result = arm_value; }
            else { result = three::mux(n, chosen, arm_value, result); }
        }
        if p.path != chosen { unchanged = false; }
        resumed = threeOr(n, p, resumed, p.path);
    }
    if !complete && coverage != 3 && n.words[remaining].bits[0] != 0 { return threeReject(p, id, "non-total-match"); }
    p.path = if unchanged { before } else { resumed };
    return if m.matchInfo(id).statement { 0 } else { result };
}
recursive fn threeWalk(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, depth: u32) -> u32 {
    if id == 0 || p.reason.len != 0 || n.broken { return 0; }
    if depth > 96 || p.visited >= 1024 { return threeReject(p, id, "budget"); }
    p.visited += 1;
    let v = m.node(id);
    let t = threeType(m, id);
    if p.base == 0 && p.sink.ty != 0 {
        if v.tag == core::Tag.array && p.sink.port == 0 && p.path == p.yes && p.loop_id == 0 &&
            n.clock == 0 && p.reads.len == 0 && m.children(id).len <= 1 &&
            threeConcrete(g, m, p.env, m.typeOf(id)) == p.sink.ty {
            for child in m.children(id) {
                if m.node(child).tag != core::Tag.constant || threeType(m, child) != wasmty::u32_ {
                    return threeReject(p, child, "collector-seed");
                }
                p.constants.push(ThreeLiteral { m.unit, child });
            }
            p.sink.seed = id;
            p.sink.port = three::addWord(n, three::Word { form: three::Form.input, ty: p.sink.ty });
            return p.sink.port;
        }
        if id == p.sink.stmt && p.loop_id != 0 {
            let before = p.path;
            let test = threeWalk(g, f, m, p, n, v.a, depth + 1);
            if n.words[test].ty != wasmty::boolean || p.path != before { return threeReject(p, id, "collector-test"); }
            p.path = threeAnd(n, p, before, test);
            p.sink.present = p.path;
            let item = threeWalk(g, f, m, p, n, p.sink.item, depth + 1);
            if n.words[item].ty != wasmty::u32_ || p.path != p.sink.present { return threeReject(p, id, "collector-item"); }
            p.sink.payload = item;
            p.path = before;
            return 0;
        }
    }
    // Leave any deferred ownership obligation to the regular checker at
    // its original site. A read-only input is never returned as storage.
    if v.borrow != 0 && (m.freshResult(v.borrow) || v.borrow == core::read_plain ||
        (v.tag != core::Tag.reference && v.tag != core::Tag.project)) { return threeReject(p, id, "ownership"); }
    if v.tag == core::Tag.apply && p.base == 0 && keepsInput(g, f, m, id) { return threeReject(p, id, "own-function"); }
    match v.tag {
        constant => {
            if t == wasmty::unit { return 0; }
            if three::width(t) == 0 { return threeReject(p, id, "literal"); }
            p.constants.push(ThreeLiteral { m.unit, id });
            return three::literal(n, t, v.a, v.b);
        },
        reference => {
            let local = localRef(m, id);
            if local == 0 && three::width(t) != 0 {
                let target = recordAliasChain(g, g.resolve(m, m.reference(id)));
                if g.hasUnit(target.unit) {
                    let tm .= g.units[target.unit - 1];
                    let body .= tm.body(target.binding);
                    if body && !body.runtime && !body.is_function && body.root != 0 &&
                        tm.node(body.root).tag == core::Tag.constant && threeType(tm, body.root) == t {
                        g.recordInlined(target.unit, target.binding);
                        p.constants.push(ThreeLiteral { tm.unit, body.root });
                        return three::literal(n, t, tm.node(body.root).a, tm.node(body.root).b);
                    }
                }
            }
            let value = threeLocal(g, f, m, p, n, id, local);
            if n.words[value].ty != threeConcrete(g, m, p.env, m.typeOf(id)) { return threeReject(p, id, "local-type"); }
            return value;
        },
        scalar, associated => {
            let machine = wirePrimitive(g, f, m, v);
            if machine == core::Op.none { return threeReject(p, id, "dispatch"); }
            // These three intrinsics return the checked subrange 0..=width
            // of U32. The equations establish that range by construction.
            let count = machine == core::Op.leading_zeros || machine == core::Op.trailing_zeros || machine == core::Op.popcnt;
            let result = if count { wasmty::u32_ } else { t };
            if three::width(result) == 0 { return threeReject(p, id, "result-type"); }
            let left = threeWalk(g, f, m, p, n, v.a, depth + 1);
            let right = threeWalk(g, f, m, p, n, v.b, depth + 1);
            let value = three::operation(n, machine, result, left, right);
            if value == 0 { return threeReject(p, id, "operation"); }
            return value;
        },
        call, apply, project, array_op, storage => {
            if v.tag != core::Tag.project && (three::width(t) != 0 || v.tag == core::Tag.array_op || v.tag == core::Tag.storage) {
                let read, source, index = matchArrayGetOrAt(g, m, id, p.env);
                if read { return threeRead(g, f, m, p, n, id, source, index, depth); }
            }
            if v.tag == core::Tag.storage || v.tag == core::Tag.array_op {
                if t == wasmty::u32_ && lengthReceiver(m, id) != 0 {
                    let length, _ = threeStream(g, f, m, p, n, m.children(id)[0], depth);
                    return length;
                }
                return threeReject(p, id, "storage");
            }
            return threeCall(g, f, m, p, n, id, depth);
        },
        product, record, construct => { return threeProduct(g, f, m, p, n, id, depth); },
        pattern_bind => {
            if v.c != 0 { return threeReject(p, id, "refutable-bind"); }
            let value = threeWalk(g, f, m, p, n, v.b, depth + 1);
            let accepted = threePattern(g, m, p, n, m.pattern(v.a), value, true);
            if accepted != p.yes { return threeReject(p, id, "pattern-bind"); }
            return 0;
        },
        match_ => { return threeMatch(g, f, m, p, n, id, depth); },
        logical, if_value, if_stmt => { return threeBranch(g, f, m, p, n, id, depth); },
        block_, suite => { return threeBlock(g, f, m, p, n, id, depth); },
        return_ => {
            if v.c != 0 || m.branchMerges(id).len != 0 { return threeReject(p, id, "named-return"); }
            let value = threeWalk(g, f, m, p, n, v.a, depth + 1);
            // A synthetic completion can wrap an inner block which always
            // exits to the enclosing function. It never has a payload.
            if n.words[p.path].bits[0] != 0 { p.exits.push(ThreeReturn { v.b, p.path, value }); }
            p.path = p.no;
            return 0;
        },
        bind => {
            let value = threeWalk(g, f, m, p, n, v.b, depth + 1);
            if value == 0 { return threeReject(p, id, "binding"); }
            threeBind(p, v.a, value);
            return 0;
        },
        loop_ => { return threeLoop(g, f, m, p, n, id, depth); },
        break_ => { return threeBreak(g, f, m, p, n, id, depth); },
        _ => { return threeReject(p, id, emit::nodeTagName(v.tag)); },
    }
}

// The storage proof supplies the budget of the original materialization.
// Failure is its own observation. Erasing a total map's payload cannot
// erase the fact that its array would have exceeded that budget.
fn threeReduction(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, plan: ReductionPlan) -> u32 {
    let first = plan.first;
    let end = threeWalk(g, f, m, p, n, first.end, 0);
    if end == 0 { return threeReject(p, first.end, "range-length"); }
    let limit = three::literal(n, wasmty::u32_, plan.limit);
    if first.predicate == 0 {
        let failed = three::operation(n, core::Op.greater, wasmty::boolean, end, limit);
        n.failure = failed;
        if plan.count { return end; }
    }
    let zero = three::literal(n, wasmty::u32_, 0);
    let one = three::literal(n, wasmty::u32_, 1);
    let index, cursor = three::seeded(n, zero);
    let more = three::operation(n, core::Op.less, wasmty::boolean, index, end);
    let inc = three::operation(n, core::Op.add, wasmty::u32_, index, one);
    three::connect(n, cursor, inc);
    threeBind(p, first.item, index);
    let old, state = three::seeded(n, zero);
    n.clock = more;
    var next: u32 = 0;
    if plan.count {
        let enabled = threeWalk(g, f, m, p, n, first.predicate, 0);
        if enabled == 0 { return threeReject(p, first.predicate, "filter"); }
        let count = three::operation(n, core::Op.add, wasmty::u32_, old, one);
        next = three::mux(n, enabled, count, old);
        let overflow = three::operation(n, core::Op.greater, wasmty::boolean, next, limit);
        let failed = threeAnd(n, p, more, overflow);
        n.failure = failed;
    } else {
        var term = threeWalk(g, f, m, p, n, first.element, 0);
        if plan.second.site != 0 {
            threeBind(p, plan.second.item, term);
            term = threeWalk(g, f, m, p, n, plan.second.element, 0);
        }
        next = three::operation(n, core::Op.add, wasmty::u32_, old, term);
    }
    three::connect(n, state, next);
    return old;
}

// Target 1. Emit the tree equations literally, with a Boolean represented
// by its constructor bit. Arithmetic appears only at the ABI pack/unpack.
fn threeBit(g: Generator&, n: const three::Net&, id: u32) {
    if id < 2 { i32Const(g, id); }
    else { lget(g, n.cells[id].local); }
}
fn threeLocalSlot(g: Generator&, f: Fn&, t: Ty) -> u32 {
    return local(g, f, if three::isWide(t) { VT_i64 } else { VT_i32 });
}
fn threeReadBit(g: Generator&, v: three::Cell) {
    lget(g, v.a);
    if v.c == wasmty::boolean { op(g, OP_i32_eqz); op(g, OP_i32_eqz); }
    else {
        if three::isWide(v.c) {
            if v.b != 0 { i64Const(g, v.b); op(g, OP_i64_shr_u); }
            op(g, OP_i32_wrap_i64);
        } else if v.b != 0 { i32Const(g, v.b); op(g, OP_i32_shr_u); }
        i32Const(g, 1); op(g, OP_i32_and);
    }
    lset(g, v.local);
}
fn threeEmitBits(g: Generator&, f: Fn&, n: three::Net&, p: const ThreePlan&) -> Error {
    for &v, id in n.cells[..] {
        if id < 2 || !v.live { continue; }
        v.local = local32(g, f);
        if v.gate == three::Gate.past {
            i32Const(g, 0);
            lset(g, v.local);
        }
    }
    var done: u32 = 0;
    var again: u32 = 0;
    if n.clock != 0 {
        done = open(g, f, OP_block);
        again = open(g, f, OP_loop);
    }
    var cursor: i64 = 0;
    for v, id in n.cells[..] {
        if cursor < p.reads.len && id == n.words[p.reads[cursor].item].bits[0] {
            let err = threeSample(g, f, n, p.streams[p.reads[cursor].stream], p.reads[cursor]);
            if err != Error.none { return err; }
            cursor += 1;
        }
        if v.live && v.gate == three::Gate.input { threeReadBit(g, v); }
        if !v.live || v.gate != three::Gate.case_ { continue; }
        threeBit(g, n, v.b);
        threeBit(g, n, v.c);
        threeBit(g, n, v.a);
        op(g, OP_select);
        lset(g, v.local);
    }
    let err = threePublish(g, f, n, p.sink);
    if err != Error.none { return err; }
    if n.failure != 0 { threeBit(g, n, n.words[n.failure].bits[0]); trap(g, f); }
    if n.clock == 0 { return Error.none; }
    threeBit(g, n, n.words[n.clock].bits[0]);
    op(g, OP_i32_eqz);
    br(g, f, OP_br_if, done);
    // Keep every successor on the Wasm stack until the last old value
    // has been read. The reverse stores implement simultaneous advance.
    for v, id in n.cells[..] {
        if id != 0 && v.live && v.gate == three::Gate.past { threeBit(g, n, v.a); }
    }
    var at = n.cells.len;
    while at > 1 {
        at -= 1;
        let v = n.cells[at];
        if v.live && v.gate == three::Gate.past { lset(g, v.local); }
    }
    br(g, f, OP_br, again);
    close(g, f);
    close(g, f);
    return Error.none;
}
fn threePack(g: Generator&, n: const three::Net&, id: u32) {
    let v .= n.words[id];
    threeBit(g, n, v.bits[0]);
    if three::isWide(v.ty) { op(g, OP_i64_extend_i32_u); }
    for k in 1..three::width(v.ty) {
        if v.bits[k] == 0 { continue; }
        threeBit(g, n, v.bits[k]);
        if three::isWide(v.ty) {
            op(g, OP_i64_extend_i32_u); i64Const(g, k); op(g, OP_i64_shl); op(g, OP_i64_or);
        } else {
            i32Const(g, k); op(g, OP_i32_shl); op(g, OP_i32_or);
        }
    }
    if three::isSigned(v.ty) { normalizeNarrow(g, tagOf(g, v.ty)); }
}


// Target 2. Word selection is downstream of the same graph construction,
// simplification and validation. A recipe exists only after its full set
// of Boolean equations has been built successfully.
recursive fn threeWord(g: Generator&, f: const Fn&, n: const three::Net&, id: u32) {
    let v .= n.words[id];
    if v.local != three::missing { lget(g, v.local); return; }
    match v.form {
        literal => {
            if three::isWide(v.ty) { i64Const(g, (((v.b as u64) << 32) | v.a) as! i64); }
            else { i32Const(g, v.a); normalizeNarrow(g, tagOf(g, v.ty)); }
        },
        input => {
            lget(g, v.a);
            if v.ty == wasmty::boolean { op(g, OP_i32_eqz); op(g, OP_i32_eqz); }
            else { normalizeNarrow(g, tagOf(g, v.ty)); }
        },
        choose => {
            threeWord(g, f, n, v.b);
            threeWord(g, f, n, v.c);
            threeWord(g, f, n, v.a);
            op(g, OP_select);
        },
        operation => {
            // The graph supplies the operands and their order. Reuse the
            // existing instruction selector for one validated integer
            // abbreviation. It never visits the original Core expression.
            var code = v.op;
            var from = n.words[v.a].ty;
            let wide = three::isWide(from);
            threeWord(g, f, n, v.a);
            if v.b != 0 {
                threeWord(g, f, n, v.b);
                if wide && !three::isWide(n.words[v.b].ty) { op(g, OP_i64_extend_i32_u); }
                if !wide && three::isWide(n.words[v.b].ty) { op(g, OP_i32_wrap_i64); }
            }
            if code == core::Op.and_ { code = core::Op.bit_and; }
            if code == core::Op.or_ { code = core::Op.bit_or; }
            if wide && code == core::Op.bit_andnot {
                i64Const(g, -1);
                op(g, OP_i64_xor);
                code = core::Op.bit_and;
            }
            if wide && code == core::Op.shift_right_signed {
                from = wasmty::i64_;
                code = core::Op.shift_right;
            }
            let err = scalarOp(g, f, code, from, 0, false, v.ty);
            assert(err == Error.none);
        },
        past, pair => { assert(false); },
    }
}
fn threeEmitWords(g: Generator&, f: Fn&, n: three::Net&, p: const ThreePlan&) -> Error {
    for &v in n.words[..] {
        if v.live && v.form == three::Form.past {
            v.local = threeLocalSlot(g, f, v.ty);
            if three::isWide(v.ty) { i64Const(g, 0); } else { i32Const(g, 0); }
            lset(g, v.local);
        }
    }
    var done: u32 = 0;
    var again: u32 = 0;
    if n.clock != 0 {
        done = open(g, f, OP_block);
        again = open(g, f, OP_loop);
    }
    var cursor: i64 = 0;
    for id in 1..n.words.len {
        if cursor < p.reads.len && id == p.reads[cursor].item {
            let err = threeSample(g, f, n, p.streams[p.reads[cursor].stream], p.reads[cursor]);
            if err != Error.none { return err; }
            cursor += 1;
        }
        let v = n.words[id];
        if v.uses > 1 && (v.form == three::Form.choose || v.form == three::Form.operation) {
            threeWord(g, f, n, id as u32);
            let dst = threeLocalSlot(g, f, v.ty);
            lset(g, dst);
            n.words[id].local = dst;
        }
    }
    let err = threePublish(g, f, n, p.sink);
    if err != Error.none { return err; }
    if n.failure != 0 { threeWord(g, f, n, n.failure); trap(g, f); }
    if n.clock == 0 { return Error.none; }
    threeWord(g, f, n, n.clock);
    op(g, OP_i32_eqz);
    br(g, f, OP_br_if, done);
    for v in n.words[..] {
        if v.live && v.form == three::Form.past { threeWord(g, f, n, v.a); }
    }
    var at = n.words.len;
    while at > 1 {
        at -= 1;
        let v .= n.words[at];
        if v.live && v.form == three::Form.past { lset(g, v.local); }
    }
    br(g, f, OP_br, again);
    close(g, f);
    close(g, f);
    return Error.none;
}

fn threeSetPort(n: three::Net&, id: u32, local: u32) {
    let w .= n.words[id];
    w.a = local;
    for k in 0..three::width(w.ty) { n.cells[w.bits[k]].a = local; }
}
fn threeObserve(g: Generator&, f: const Fn&, n: const three::Net&, word: u32) {
    if wasm::threeBits() { threePack(g, n, word); }
    else { threeWord(g, f, n, word); }
}
recursive fn threeLeaves(n: const three::Net&, word: u32, out: u32[>..]&) {
    let v .= n.words[word];
    if v.form != three::Form.pair { out.push(word); return; }
    threeLeaves(n, v.a, out);
    if v.b != 0 { threeLeaves(n, v.b, out); }
}
fn threeResult(g: Generator&, f: Fn&, n: const three::Net&, word: u32) -> Val {
    var leaves: u32[>..] = [];
    threeLeaves(n, word, leaves);
    let start = g.s.words.len as u32;
    for leaf in leaves[..] {
        threeObserve(g, f, n, leaf);
        let dest = threeLocalSlot(g, f, n.words[leaf].ty);
        lset(g, dest);
        g.s.words.push(dest);
    }
    return Val { n.words[word].ty, start, leaves.len as u32 };
}
fn threePublish(g: Generator&, f: Fn&, n: const three::Net&, sink: ThreeSink) -> Error {
    if sink.port == 0 { return Error.none; }
    threeObserve(g, f, n, sink.present);
    let _ = open(g, f, OP_if_);
    let value = threeResult(g, f, n, sink.payload);
    let _, err = emitStoragePushVal(g, f, sink.handle, value, sink.stmt, true);
    close(g, f);
    return err;
}
fn threeSample(g: Generator&, f: Fn&, n: const three::Net&, stream: ThreeStream, read: ThreeRead) -> Error {
    // At EOF the driver supplies a zero product, without touching storage.
    // Skip the load entirely if the payload is outside the observation.
    if read.invalid != 0 {
        threeObserve(g, f, n, read.invalid);
        trapBounds(g, f, read.site, read.unit);
    }
    let item = n.words[read.item];
    if !item.live { return Error.none; }
    let index = local32(g, f);
    threeObserve(g, f, n, read.index);
    lset(g, index);
    if three::isWide(item.ty) { i64Const(g, 0); } else { i32Const(g, 0); }
    lset(g, item.a);
    threeObserve(g, f, n, read.valid);
    let _ = open(g, f, OP_if_);
    let v, err = readElement(g, f, stream.source, index, stream.site, 0, false, true);
    if err != Error.none { return err; }
    lget(g, w(g, v, 0));
    lset(g, item.a);
    close(g, f);
    return Error.none;
}

fn threeReport(g: const Generator&, f: const Fn&, root: u32, kind: Chars, why: Chars, p: const ThreePlan&, n: const three::Net&) {
    if !wasm::reportAllocEnabled() || g.s.parallel_readonly || f.instance_id >= g.s.instances.len { return; }
    var line: u8[>..] = [];
    line.append("three: ");
    line.append(kind);
    line.append(" unit="); appendU32Dec(line, f.unit);
    line.append(" instance="); appendU32Dec(line, f.instance_id);
    let function = if f.worker_spec < 0 { g.s.instances[f.instance_id].function }
                   else { g.s.worker_specs[f.worker_spec].scc_fns[f.worker_scc_idx] };
    line.append(" function="); appendU32Dec(line, function);
    line.append(" node="); appendU32Dec(line, root);
    line.append(" visits="); appendU32Dec(line, p.visited);
    line.append(" cells="); appendU32Dec(line, n.cells.len as u32);
    line.append(" cases="); appendU32Dec(line, n.live_cases);
    line.append(" past="); appendU32Dec(line, n.live_regs);
    line.append(" loop="); appendU32Dec(line, if n.clock != 0 { 1 } else { 0 });
    line.append(" stream="); appendU32Dec(line, p.streams.len as u32);
    line.append(" collect="); appendU32Dec(line, if p.sink.payload != 0 { 1 } else { 0 });
    line.append(" reads="); appendU32Dec(line, p.reads.len as u32);
    line.append(" budget="); appendU32Dec(line, if n.failure != 0 { 1 } else { 0 });
    line.append(" reason="); line.append(why);
    line.push('\n');
    wasm::emitAllocReport(line[..]);
}

fn tryThree(g: Generator&, f: Fn&, m: const Module&, root: u32, body: bool, eligible: bool = true) -> Val, bool, Error {
    var p = ThreePlan { env: f.env };
    var n = three::Net {};
    three::start(n);
    p.yes = three::literal(n, wasmty::boolean, 1);
    p.no = three::literal(n, wasmty::boolean, 0);
    p.path = p.yes;
    var word: u32 = 0;
    var reduction = ReductionPlan {};
    let loop_region = !body && m.node(root).tag == core::Tag.loop_;
    if body && eligible && f.exported && !mayFork(g, f) && !wasm::parallelStorage() && !wasm::singleShotEnabled() {
        let out = g.s.instances[f.instance_id].result;
        if tagOf(g, out) == wasmty::Tag.array && g.types.node(out).a == wasmty::u32_ { p.sink.ty = out; }
    }
    if body && eligible && matchCollection(g, f, m, root, reduction, true) {
        word = threeReduction(g, f, m, p, n, reduction);
    } else if eligible { word = threeWalk(g, f, m, p, n, root, 0); }
    else { let _ = threeReject(p, root, "calling-convention"); }
    if body && p.exits.len == 1 && p.exits[0].target == 0 && p.exits[0].path == p.yes {
        word = p.exits[0].value;
        p.exits.pop();
    }
    let expected = if body { g.s.instances[f.instance_id].result } else { threeConcrete(g, m, p.env, m.typeOf(root)) };
    if p.exits.len != 0 { let _ = threeReject(p, root, "escaping-return"); }
    var outputs: u32[>..] = [];
    if loop_region {
        if n.clock == 0 || p.breaks.len != m.loopCarries(root).len { let _ = threeReject(p, root, "loop-result"); }
        for value in p.breaks[..] { threeLeaves(n, value, outputs); }
    } else if p.sink.port != 0 {
        if word != p.sink.port || p.sink.payload == 0 || n.clock == 0 { let _ = threeReject(p, root, "collector-result"); }
        outputs.push(p.sink.present);
        outputs.push(p.sink.payload);
    } else {
        if word == 0 { let _ = threeReject(p, root, "empty-result"); }
        else if expected != n.words[word].ty { let _ = threeReject(p, root, "result-shape"); }
        if !body && n.clock != 0 { let _ = threeReject(p, root, "region-clock"); }
        threeLeaves(n, word, outputs);
    }
    for read in p.reads[..] {
        outputs.push(read.index);
        outputs.push(read.valid);
        if read.invalid != 0 { outputs.push(read.invalid); }
    }
    if p.reason.len == 0 && !n.broken { threeCloseLoop(p, n, true); }
    if p.reason.len == 0 && !three::seal(n, outputs[..]) { let _ = threeReject(p, root, "budget-or-invalid"); }
    if wasm::threeBits() && g.s.locals.len - f.locals_base + n.cells.len >= 48000 {
        let _ = threeReject(p, root, "locals-budget");
    }
    if p.reason.len != 0 {
        if body {
            threeReport(g, f, root, "residual", p.reason, p, n);
            if wasm::threeOnly() {
                g.failOpen(m, p.failed);
                g.put("squid-three-only cannot lower ");
                g.put(p.reason);
                return neverVal(), false, g.failClose();
            }
        }
        return neverVal(), false, Error.none;
    }
    for site in p.constants[..] { reloc::unpatchableOperand(site.unit, site.node); }
    if p.sink.port != 0 {
        let children = m.children(p.sink.seed);
        let values = g.reserveVals(children.len);
        for child, i in children {
            let loc = constLocal(g, f, m.node(child).a);
            g.s.vals[values.start + i] = valOf1(g, wasmty::u32_, loc);
        }
        let handle, err = arrayFromValues(g, f, p.sink.ty, values, p.sink.seed);
        if err != Error.none { return neverVal(), true, err; }
        p.sink.handle = handle;
    }
    for stream in p.streams[..] {
        let length, err = lengthOf(g, f, stream.source, stream.site);
        if err != Error.none { return neverVal(), true, err; }
        threeSetPort(n, stream.length, length);
    }
    for read in p.reads[..] { threeSetPort(n, read.item, threeLocalSlot(g, f, n.words[read.item].ty)); }
    if wasm::threeBits() {
        let err = threeEmitBits(g, f, n, p);
        if err != Error.none { return neverVal(), true, err; }
    } else {
        let err = threeEmitWords(g, f, n, p);
        if err != Error.none { return neverVal(), true, err; }
    }
    threeReport(g, f, root, if body { "body" } else { "region" }, "ok", p, n);
    if loop_region {
        for carry, i in m.loopCarries(root) {
            let value = threeResult(g, f, n, p.breaks[i]);
            bindPut(g, f, carry.outgoing, value);
        }
        let info = m.loopInfo(root);
        if info.kind == core::LoopKind.forever && !info.can_exit { return neverVal(), true, Error.none; }
        return unitVal(), true, Error.none;
    }
    if p.sink.port != 0 { return p.sink.handle, true, Error.none; }
    return threeResult(g, f, n, word), true, Error.none;
}
