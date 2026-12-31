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
namespace rt = squid_direct_runtime;
namespace wasmty = squid_direct_types;
namespace wasm = squid_direct_writer;
import .function;
import .runtime;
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
    length: u32 = 0,
    base: u32 = three::missing,
    mem_idx: u32 = 0,
    stride: u32 = 0,
    elem_ty: Ty = 0,
    zero_base: bool = false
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
    vectorized: bool = false,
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
        let sink_elem = g.types.node(p.sink.ty).a;
        if v.tag == core::Tag.array && p.sink.port == 0 && p.path == p.yes && p.loop_id == 0 &&
            n.clock == 0 && p.reads.len == 0 && m.children(id).len <= 1 &&
            threeConcrete(g, m, p.env, m.typeOf(id)) == p.sink.ty {
            for child in m.children(id) {
                if m.node(child).tag != core::Tag.constant || threeType(m, child) != sink_elem {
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
            if n.words[item].ty != sink_elem || p.path != p.sink.present { return threeReject(p, id, "collector-item"); }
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
        let might_overflow = three::operation(n, core::Op.greater, wasmty::boolean, end, limit);
        let failed = threeAnd(n, p, might_overflow, threeAnd(n, p, more, overflow));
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


fn threeInvertCompare(op: core::Op) -> core::Op {
    match op {
        equal => { return core::Op.not_equal; },
        not_equal => { return core::Op.equal; },
        less => { return core::Op.greater_equal; },
        greater_equal => { return core::Op.less; },
        less_equal => { return core::Op.greater; },
        greater => { return core::Op.less_equal; },
        _ => { return core::Op.none; },
    }
}
fn threeIsFullWordInt(t: Ty) -> bool {
    return t == wasmty::u32_ || t == wasmty::i32_ || t == wasmty::u64_ || t == wasmty::i64_;
}

// Target 2. Word selection is downstream of the same graph construction,
// simplification and validation. A recipe exists only after its full set
// of Boolean equations has been built successfully.
recursive fn threeWord(g: Generator&, f: const Fn&, n: const three::Net&, id: u32, known_true: u32 = 0, need_bool_norm: bool = false) {
    if known_true != 0 && id == known_true { i32Const(g, 1); return; }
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
        },
        choose => {
            if known_true != 0 && v.a == known_true {
                threeWord(g, f, n, v.b, known_true, need_bool_norm);
                return;
            }
            if three::isLitOne(n, v.b) && three::isLitZero(n, v.c) {
                threeWord(g, f, n, v.a, known_true, need_bool_norm);
                if three::isWide(v.ty) { op(g, OP_i64_extend_i32_u); }
                return;
            }
            if three::isLitZero(n, v.b) && three::isLitOne(n, v.c) {
                threeWord(g, f, n, v.a, known_true, need_bool_norm);
                op(g, OP_i32_eqz);
                if three::isWide(v.ty) { op(g, OP_i64_extend_i32_u); }
                return;
            }
            if v.ty == wasmty::boolean {
                if three::isLitZero(n, v.b) {
                    threeWord(g, f, n, v.c, known_true, need_bool_norm);
                    threeWord(g, f, n, v.a, known_true, need_bool_norm);
                    op(g, OP_i32_eqz);
                    op(g, OP_i32_and);
                    return;
                }
                if three::isLitOne(n, v.c) {
                    threeWord(g, f, n, v.b, known_true, need_bool_norm);
                    threeWord(g, f, n, v.a, known_true, need_bool_norm);
                    op(g, OP_i32_eqz);
                    op(g, OP_i32_or);
                    return;
                }
            }
            // Fold conditional unit increment/decrement: mux(c, x + 1, x) -> x + c.
            if threeIsFullWordInt(v.ty) {
                let wb = n.words[v.b];
                if wb.form == three::Form.operation && wb.local == three::missing && wb.a == v.c && three::isLitOne(n, wb.b) {
                    if wb.op == core::Op.add || wb.op == core::Op.sub {
                        threeWord(g, f, n, v.c, known_true, need_bool_norm);
                        threeWord(g, f, n, v.a, known_true, need_bool_norm);
                        if three::isWide(v.ty) {
                            op(g, OP_i64_extend_i32_u);
                            op(g, if wb.op == core::Op.add { OP_i64_add } else { OP_i64_sub });
                        } else {
                            op(g, if wb.op == core::Op.add { OP_i32_add } else { OP_i32_sub });
                        }
                        return;
                    }
                }
                let wc = n.words[v.c];
                if wc.form == three::Form.operation && wc.local == three::missing && wc.a == v.b && three::isLitOne(n, wc.b) {
                    if wc.op == core::Op.add || wc.op == core::Op.sub {
                        threeWord(g, f, n, v.b, known_true, need_bool_norm);
                        threeWord(g, f, n, v.a, known_true, need_bool_norm);
                        op(g, OP_i32_eqz);
                        if three::isWide(v.ty) {
                            op(g, OP_i64_extend_i32_u);
                            op(g, if wc.op == core::Op.add { OP_i64_add } else { OP_i64_sub });
                        } else {
                            op(g, if wc.op == core::Op.add { OP_i32_add } else { OP_i32_sub });
                        }
                        return;
                    }
                }
            }
            threeWord(g, f, n, v.b, known_true, need_bool_norm);
            threeWord(g, f, n, v.c, known_true, need_bool_norm);
            threeWord(g, f, n, v.a, known_true, need_bool_norm);
            op(g, OP_select);
        },
        operation => {
            if known_true != 0 && v.op == core::Op.and_ {
                if v.a == known_true { threeWord(g, f, n, v.b, known_true, need_bool_norm); return; }
                if v.b == known_true { threeWord(g, f, n, v.a, known_true, need_bool_norm); return; }
            }
            if v.op == core::Op.not_ && n.words[v.a].form == three::Form.operation && n.words[v.a].local == three::missing {
                let inv = threeInvertCompare(n.words[v.a].op);
                if inv != core::Op.none {
                    let inner = n.words[v.a];
                    threeWord(g, f, n, inner.a, known_true, need_bool_norm);
                    threeWord(g, f, n, inner.b, known_true, need_bool_norm);
                    let err = scalarOp(g, f, inv, n.words[inner.a].ty, 0, false, wasmty::boolean);
                    assert(err == Error.none);
                    return;
                }
            }
            if v.op == core::Op.equal && three::isLitZero(n, v.b) {
                let from = n.words[v.a].ty;
                threeWord(g, f, n, v.a, known_true, need_bool_norm);
                op(g, if three::isWide(from) { OP_i64_eqz } else { OP_i32_eqz });
                return;
            }
            // The graph supplies the operands and their order. Reuse the
            // existing instruction selector for one validated integer
            // abbreviation. It never visits the original Core expression.
            var code = v.op;
            var from = n.words[v.a].ty;
            let wide = three::isWide(from);
            threeWord(g, f, n, v.a, known_true, need_bool_norm);
            if v.b != 0 {
                threeWord(g, f, n, v.b, known_true, need_bool_norm);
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

fn threeResolveAlias(alias: const u32[:], id: u32) -> u32 {
    var cur = id;
    var steps: u32 = 0;
    while cur != 0 && cur < alias.len && alias[cur] != cur && steps < 32 {
        cur = alias[cur];
        steps += 1;
    }
    return cur;
}
recursive fn threeSameUnderReg(n: const three::Net&, a: u32, b: u32, r1: u32, r2: u32, depth: u32) -> bool {
    if depth > 16 { return false; }
    if a == b { return true; }
    if (a == r1 && b == r2) || (a == r2 && b == r1) { return true; }
    if a == 0 || b == 0 { return false; }
    let wa .= n.words[a];
    let wb .= n.words[b];
    if wa.form != wb.form || wa.ty != wb.ty || wa.op != wb.op { return false; }
    match wa.form {
        literal => { return wa.a == wb.a && wa.b == wb.b; },
        input => { return wa.a == wb.a; },
        choose => {
            return threeSameUnderReg(n, wa.a, wb.a, r1, r2, depth + 1) &&
                threeSameUnderReg(n, wa.b, wb.b, r1, r2, depth + 1) &&
                threeSameUnderReg(n, wa.c, wb.c, r1, r2, depth + 1);
        },
        operation => {
            return threeSameUnderReg(n, wa.a, wb.a, r1, r2, depth + 1) &&
                threeSameUnderReg(n, wa.b, wb.b, r1, r2, depth + 1);
        },
        _ => { return false; },
    }
}
recursive fn threeImpliesClock(n: const three::Net&, id: u32, clock: u32, depth: u32 = 0) -> bool {
    if id == 0 || clock == 0 || depth > 12 { return false; }
    if id == clock { return true; }
    let w .= n.words[id];
    if w.form == three::Form.operation && w.op == core::Op.and_ {
        return threeImpliesClock(n, w.a, clock, depth + 1) || threeImpliesClock(n, w.b, clock, depth + 1);
    }
    if w.form == three::Form.choose && three::isLitZero(n, w.c) {
        return threeImpliesClock(n, w.a, clock, depth + 1) || threeImpliesClock(n, w.b, clock, depth + 1);
    }
    if w.form == three::Form.choose && three::isLitZero(n, w.b) {
        return threeImpliesClock(n, w.c, clock, depth + 1);
    }
    return false;
}
fn threeEmitFastLoad(g: Generator&, stream: ThreeStream, index_local: u32) {
    if stream.zero_base {
        lget(g, index_local);
        if stream.stride == 2 { i32Const(g, 1); op(g, OP_i32_shl); }
        else if stream.stride == 4 { i32Const(g, 2); op(g, OP_i32_shl); }
        else if stream.stride == 8 { i32Const(g, 3); op(g, OP_i32_shl); }
    } else {
        lget(g, stream.base);
        lget(g, index_local);
        if stream.stride == 2 { i32Const(g, 1); op(g, OP_i32_shl); }
        else if stream.stride == 4 { i32Const(g, 2); op(g, OP_i32_shl); }
        else if stream.stride == 8 { i32Const(g, 3); op(g, OP_i32_shl); }
        op(g, OP_i32_add);
    }
    let t = stream.elem_ty;
    if t == wasmty::u8_ || t == wasmty::boolean { op(g, OP_i32_load8_u); emitMemArg(g, 0, 0, stream.mem_idx); }
    else if t == wasmty::i8_ { op(g, OP_i32_load8_s); emitMemArg(g, 0, 0, stream.mem_idx); }
    else if t == wasmty::u16_ { op(g, OP_i32_load16_u); emitMemArg(g, 1, 0, stream.mem_idx); }
    else if t == wasmty::i16_ { op(g, OP_i32_load16_s); emitMemArg(g, 1, 0, stream.mem_idx); }
    else if three::isWide(t) { op(g, OP_i64_load); emitMemArg(g, 3, 0, stream.mem_idx); }
    else { op(g, OP_i32_load); emitMemArg(g, 2, 0, stream.mem_idx); }
}

fn threeEmitLoopStep(g: Generator&, f: Fn&, n: three::Net&, p: const ThreePlan&,
                     preloop: const bool[:], loop_uses: const u32[:],
                     known_true: u32, failure_word: u32, need_bool_norm: bool,
                     body_locals: u32[>..]&) -> Error {
    var cursor: i64 = 0;
    for id in 1..n.words.len {
        if cursor < p.reads.len && id == p.reads[cursor].item {
            let err = threeSample(g, f, n, p.streams[p.reads[cursor].stream], p.reads[cursor], known_true, need_bool_norm);
            if err != Error.none { return err; }
            cursor += 1;
        }
        let v = n.words[id];
        if v.local == three::missing && !preloop[id] && loop_uses[id] > 1 &&
            (v.form == three::Form.choose || v.form == three::Form.operation) {
            threeWord(g, f, n, id as u32, known_true, need_bool_norm);
            let dst = threeLocalSlot(g, f, v.ty);
            lset(g, dst);
            n.words[id].local = dst;
            body_locals.push(id as u32);
        }
    }
    let err = threePublish(g, f, n, p.sink, known_true, need_bool_norm);
    if err != Error.none { return err; }
    if failure_word != 0 { threeWord(g, f, n, failure_word, known_true, need_bool_norm); trap(g, f); }
    return Error.none;
}
fn threeAdvancePast(g: Generator&, f: const Fn&, n: const three::Net&, known_true: u32, need_bool_norm: bool) {
    for v in n.words[..] {
        if v.live && v.form == three::Form.past { threeWord(g, f, n, v.a, known_true, need_bool_norm); }
    }
    var at = n.words.len;
    while at > 1 {
        at -= 1;
        let v .= n.words[at];
        if v.live && v.form == three::Form.past { lset(g, v.local); }
    }
}
fn threeClearBodyLocals(n: three::Net&, body_locals: u32[>..]&) {
    for id in body_locals[..] { n.words[id].local = three::missing; }
    body_locals.resize(0);
}
fn threeEmitCheckedLoop(g: Generator&, f: Fn&, n: three::Net&, p: const ThreePlan&,
                        preloop: const bool[:], loop_uses: const u32[:],
                        top_guard: bool, failure_word: u32, need_bool_norm: bool,
                        unroll_idx: u32, unroll_end: u32) -> Error {
    var body_locals: u32[>..] = [];
    // 4x unroll small pure register-only counting loops (no reads, no sink, no traps).
    if top_guard && unroll_idx != 0 && unroll_end != 0 && failure_word == 0 && p.sink.port == 0 {
        let limit = local32(g, f);
        threeWord(g, f, n, unroll_end, 0, need_bool_norm);
        i32Const(g, 4);
        op(g, OP_i32_ge_u);
        let has_four = open(g, f, OP_if_);
        threeWord(g, f, n, unroll_end, 0, need_bool_norm);
        i32Const(g, 4);
        op(g, OP_i32_sub);
        lset(g, limit);
        let u_done = open(g, f, OP_block);
        let u_again = open(g, f, OP_loop);
        lget(g, n.words[unroll_idx].local);
        lget(g, limit);
        op(g, OP_i32_gt_u);
        br(g, f, OP_br_if, u_done);
        for _ in 0..4 {
            let serr = threeEmitLoopStep(g, f, n, p, preloop, loop_uses, n.clock, 0, need_bool_norm, body_locals);
            if serr != Error.none { return serr; }
            threeAdvancePast(g, f, n, n.clock, need_bool_norm);
            threeClearBodyLocals(n, body_locals);
        }
        br(g, f, OP_br, u_again);
        close(g, f);
        close(g, f);
        popCheckedArraysAt(f, has_four);
        close(g, f);
    }
    let done = open(g, f, OP_block);
    let again = open(g, f, OP_loop);
    if top_guard {
        threeWord(g, f, n, n.clock, 0, need_bool_norm);
        op(g, OP_i32_eqz);
        br(g, f, OP_br_if, done);
        let serr = threeEmitLoopStep(g, f, n, p, preloop, loop_uses, n.clock, failure_word, need_bool_norm, body_locals);
        if serr != Error.none { return serr; }
        threeAdvancePast(g, f, n, n.clock, need_bool_norm);
        br(g, f, OP_br, again);
        close(g, f);
        close(g, f);
        threeClearBodyLocals(n, body_locals);
        return Error.none;
    }
    let serr = threeEmitLoopStep(g, f, n, p, preloop, loop_uses, 0, failure_word, need_bool_norm, body_locals);
    if serr != Error.none { return serr; }
    threeWord(g, f, n, n.clock, 0, need_bool_norm);
    op(g, OP_i32_eqz);
    br(g, f, OP_br_if, done);
    threeAdvancePast(g, f, n, 0, need_bool_norm);
    br(g, f, OP_br, again);
    close(g, f);
    close(g, f);
    threeClearBodyLocals(n, body_locals);
    return Error.none;
}

// ---------------------------------------------------------------------------
// Graph -> O(log n) algebraic ring powering for linear & affine recurrences
// ---------------------------------------------------------------------------
recursive fn threeMatchLinear2(n: const three::Net&, id: u32, x: u32, y: u32, depth: u32) -> bool, u64, u64 {
    if depth > 16 || id == 0 { return false, 0, 0; }
    if id == x { return true, 1, 0; }
    if id == y { return true, 0, 1; }
    if three::isLitZero(n, id) { return true, 0, 0; }
    let w .= n.words[id];
    if w.form != three::Form.operation { return false, 0, 0; }
    match w.op {
        add => {
            let oka, a0, a1 = threeMatchLinear2(n, w.a, x, y, depth + 1);
            let okb, b0, b1 = threeMatchLinear2(n, w.b, x, y, depth + 1);
            if oka && okb { return true, a0 + b0, a1 + b1; }
        },
        sub => {
            let oka, a0, a1 = threeMatchLinear2(n, w.a, x, y, depth + 1);
            let okb, b0, b1 = threeMatchLinear2(n, w.b, x, y, depth + 1);
            if oka && okb { return true, a0 - b0, a1 - b1; }
        },
        neg => {
            let oka, a0, a1 = threeMatchLinear2(n, w.a, x, y, depth + 1);
            if oka { return true, 0 - a0, 0 - a1; }
        },
        mul => {
            if three::isLiteral(n, w.b) {
                let oka, a0, a1 = threeMatchLinear2(n, w.a, x, y, depth + 1);
                let k = three::literalU64(n, w.b);
                if oka { return true, a0 * k, a1 * k; }
            }
        },
        shift_left => {
            if three::isLiteral(n, w.b) {
                let oka, a0, a1 = threeMatchLinear2(n, w.a, x, y, depth + 1);
                let sh = (three::literalU64(n, w.b) as u32) & (three::width(w.ty) - 1);
                if oka { return true, a0 << sh, a1 << sh; }
            }
        },
        _ => {},
    }
    return false, 0, 0;
}

// Match x' = A * x + C where A and C are loop-invariant (preloop) words of x's type.
// Returns (ok, a_word, c_word, a_const_one, c_negated).
// When a_word == 0 && a_const_one, A = 1. When c_word == 0, C = 0.
fn threeMatchAffine1(n: const three::Net&, id: u32, x: u32, preloop: const bool[:]) -> bool, u32, u32, bool, bool {
    if id == x { return true, 0, 0, true, false; }
    let w .= n.words[id];
    if w.form != three::Form.operation { return false, 0, 0, false, false; }
    if w.op == core::Op.add || w.op == core::Op.sub {
        let neg_c = w.op == core::Op.sub;
        if w.a == x && preloop[w.b] { return true, 0, w.b, true, neg_c; }
        if !neg_c && w.b == x && preloop[w.a] { return true, 0, w.a, true, false; }
        let wa = n.words[w.a];
        if wa.form == three::Form.operation && wa.op == core::Op.mul && preloop[w.b] {
            if wa.a == x && preloop[wa.b] { return true, wa.b, w.b, false, neg_c; }
            if wa.b == x && preloop[wa.a] { return true, wa.a, w.b, false, neg_c; }
        }
        if !neg_c {
            let wb = n.words[w.b];
            if wb.form == three::Form.operation && wb.op == core::Op.mul && preloop[w.a] {
                if wb.a == x && preloop[wb.b] { return true, wb.b, w.a, false, false; }
                if wb.b == x && preloop[wb.a] { return true, wb.a, w.a, false, false; }
            }
        }
    } else if w.op == core::Op.mul {
        if w.a == x && preloop[w.b] { return true, w.b, 0, false, false; }
        if w.b == x && preloop[w.a] { return true, w.a, 0, false, false; }
    }
    return false, 0, 0, false, false;
}

fn threeTryAlgebraic(g: Generator&, f: Fn&, n: const three::Net&, p: const ThreePlan&,
                     preloop: const bool[:], top_guard: bool, has_live_read: bool,
                     failure_word: u32, need_bool_norm: bool, dry_run: bool = false) -> bool {
    if !top_guard || has_live_read || p.sink.port != 0 || failure_word != 0 || n.clock == 0 {
        return false;
    }
    let count = n.words.len;
    let clk = n.words[n.clock];
    if clk.form != three::Form.operation { return false; }

    // Recognize counted loop index:
    //   Form A: idx < end with idx' = idx + 1  (trips = max(0, end - idx))
    //   Form B: idx != 0  with idx' = idx - 1  (trips = idx)
    var idx_reg: u32 = 0;
    var end_word: u32 = 0;
    var is_countdown = false;
    if clk.op == core::Op.less && n.words[clk.a].form == three::Form.past &&
        n.words[clk.a].ty == wasmty::u32_ && preloop[clk.b] {
        let step = n.words[n.words[clk.a].a];
        if step.form == three::Form.operation && step.op == core::Op.add &&
            step.a == clk.a && three::isLitOne(n, step.b) {
            idx_reg = clk.a;
            end_word = clk.b;
        }
    } else if clk.op == core::Op.not_equal && n.words[clk.a].form == three::Form.past &&
        n.words[clk.a].ty == wasmty::u32_ && three::isLitZero(n, clk.b) {
        let step = n.words[n.words[clk.a].a];
        if step.form == three::Form.operation && step.op == core::Op.sub &&
            step.a == clk.a && three::isLitOne(n, step.b) {
            idx_reg = clk.a;
            is_countdown = true;
        }
    }
    if idx_reg == 0 { return false; }

    // Collect all other live past registers (1 or 2).
    var others: u32[3] = [0; 3];
    var other_count: i64 = 0;
    for id in 1..count {
        if n.words[id].live && n.words[id].form == three::Form.past && id as u32 != idx_reg {
            if other_count >= 2 { return false; }
            others[other_count] = id as u32;
            other_count += 1;
        }
    }
    if other_count == 0 { return false; }

    // Check 1D affine recurrence: x' = A * x + C.
    if other_count == 1 {
        let x = others[0];
        let xty = n.words[x].ty;
        if !threeIsFullWordInt(xty) { return false; }
        let ok, a_w, c_w, a_one, c_neg = threeMatchAffine1(n, n.words[x].a, x, preloop);
        if !ok { return false; }
        if dry_run { return true; }
        let wide = three::isWide(xty);
        let idx_loc = n.words[idx_reg].local;
        let x_loc = n.words[x].local;
        let k_loc = local32(g, f);
        if is_countdown {
            lget(g, idx_loc);
            lset(g, k_loc);
            i32Const(g, 0);
            lset(g, idx_loc);
        } else {
            let end_loc = local32(g, f);
            threeWord(g, f, n, end_word, 0, need_bool_norm);
            lset(g, end_loc);
            lget(g, end_loc);
            lget(g, idx_loc);
            op(g, OP_i32_sub);
            i32Const(g, 0);
            lget(g, idx_loc);
            lget(g, end_loc);
            op(g, OP_i32_lt_u);
            op(g, OP_select);
            lset(g, k_loc);
            lget(g, end_loc);
            lget(g, idx_loc);
            lget(g, idx_loc);
            lget(g, end_loc);
            op(g, OP_i32_lt_u);
            op(g, OP_select);
            lset(g, idx_loc);
        }
        if a_one {
            // x_final = x +/- k * C in O(1).
            if c_w != 0 {
                lget(g, x_loc);
                lget(g, k_loc);
                if wide { op(g, OP_i64_extend_i32_u); }
                threeWord(g, f, n, c_w, 0, need_bool_norm);
                op(g, if wide { OP_i64_mul } else { OP_i32_mul });
                op(g, if wide { if c_neg { OP_i64_sub } else { OP_i64_add } }
                      else { if c_neg { OP_i32_sub } else { OP_i32_add } });
                lset(g, x_loc);
            }
            return true;
        }
        // General affine O(log k) binary powering over Z / 2^W Z.
        let m_loc = threeLocalSlot(g, f, xty);
        let c_loc = threeLocalSlot(g, f, xty);
        threeWord(g, f, n, a_w, 0, need_bool_norm);
        lset(g, m_loc);
        if c_w == 0 {
            if wide { i64Const(g, 0); } else { i32Const(g, 0); }
        } else if c_neg {
            if wide { i64Const(g, 0); } else { i32Const(g, 0); }
            threeWord(g, f, n, c_w, 0, need_bool_norm);
            op(g, if wide { OP_i64_sub } else { OP_i32_sub });
        } else {
            threeWord(g, f, n, c_w, 0, need_bool_norm);
        }
        lset(g, c_loc);
        let done = open(g, f, OP_block);
        let again = open(g, f, OP_loop);
        lget(g, k_loc);
        op(g, OP_i32_eqz);
        br(g, f, OP_br_if, done);
        lget(g, k_loc);
        i32Const(g, 1);
        op(g, OP_i32_and);
        let odd_if = open(g, f, OP_if_);
        lget(g, x_loc);
        lget(g, m_loc);
        op(g, if wide { OP_i64_mul } else { OP_i32_mul });
        lget(g, c_loc);
        op(g, if wide { OP_i64_add } else { OP_i32_add });
        lset(g, x_loc);
        popCheckedArraysAt(f, odd_if);
        close(g, f);
        lget(g, c_loc);
        lget(g, m_loc);
        if wide { i64Const(g, 1); op(g, OP_i64_add); op(g, OP_i64_mul); }
        else { i32Const(g, 1); op(g, OP_i32_add); op(g, OP_i32_mul); }
        lset(g, c_loc);
        lget(g, m_loc);
        lget(g, m_loc);
        op(g, if wide { OP_i64_mul } else { OP_i32_mul });
        lset(g, m_loc);
        lget(g, k_loc);
        i32Const(g, 1);
        op(g, OP_i32_shr_u);
        lset(g, k_loc);
        br(g, f, OP_br, again);
        close(g, f);
        close(g, f);
        return true;
    }

    // Check 2x2 constant linear system: [x', y'] = [[m00, m01], [m10, m11]] * [x, y].
    let x = others[0];
    let y = others[1];
    let xty = n.words[x].ty;
    if !threeIsFullWordInt(xty) || n.words[y].ty != xty { return false; }
    let ok0, m00, m01 = threeMatchLinear2(n, n.words[x].a, x, y, 0);
    let ok1, m10, m11 = threeMatchLinear2(n, n.words[y].a, x, y, 0);
    if !ok0 || !ok1 { return false; }
    if dry_run { return true; }
    let wide = three::isWide(xty);
    let idx_loc = n.words[idx_reg].local;
    let x_loc = n.words[x].local;
    let y_loc = n.words[y].local;
    let k_loc = local32(g, f);
    if is_countdown {
        lget(g, idx_loc);
        lset(g, k_loc);
        i32Const(g, 0);
        lset(g, idx_loc);
    } else {
        let end_loc = local32(g, f);
        threeWord(g, f, n, end_word, 0, need_bool_norm);
        lset(g, end_loc);
        lget(g, end_loc);
        lget(g, idx_loc);
        op(g, OP_i32_sub);
        i32Const(g, 0);
        lget(g, idx_loc);
        lget(g, end_loc);
        op(g, OP_i32_lt_u);
        op(g, OP_select);
        lset(g, k_loc);
        lget(g, end_loc);
        lget(g, idx_loc);
        lget(g, idx_loc);
        lget(g, end_loc);
        op(g, OP_i32_lt_u);
        op(g, OP_select);
        lset(g, idx_loc);
    }
    let a00 = threeLocalSlot(g, f, xty);
    let a01 = threeLocalSlot(g, f, xty);
    let a10 = threeLocalSlot(g, f, xty);
    let a11 = threeLocalSlot(g, f, xty);
    let t0 = threeLocalSlot(g, f, xty);
    let t1 = threeLocalSlot(g, f, xty);
    let t2 = threeLocalSlot(g, f, xty);
    let t3 = threeLocalSlot(g, f, xty);
    if wide {
        i64Const(g, m00 as! i64); lset(g, a00);
        i64Const(g, m01 as! i64); lset(g, a01);
        i64Const(g, m10 as! i64); lset(g, a10);
        i64Const(g, m11 as! i64); lset(g, a11);
    } else {
        i32Const(g, (m00 & 0xffffffff) as u32); lset(g, a00);
        i32Const(g, (m01 & 0xffffffff) as u32); lset(g, a01);
        i32Const(g, (m10 & 0xffffffff) as u32); lset(g, a10);
        i32Const(g, (m11 & 0xffffffff) as u32); lset(g, a11);
    }
    let mul_op = if wide { OP_i64_mul } else { OP_i32_mul };
    let add_op = if wide { OP_i64_add } else { OP_i32_add };
    let done = open(g, f, OP_block);
    let again = open(g, f, OP_loop);
    lget(g, k_loc);
    op(g, OP_i32_eqz);
    br(g, f, OP_br_if, done);
    lget(g, k_loc);
    i32Const(g, 1);
    op(g, OP_i32_and);
    let odd_if = open(g, f, OP_if_);
    lget(g, a00); lget(g, x_loc); op(g, mul_op); lget(g, a01); lget(g, y_loc); op(g, mul_op); op(g, add_op); lset(g, t0);
    lget(g, a10); lget(g, x_loc); op(g, mul_op); lget(g, a11); lget(g, y_loc); op(g, mul_op); op(g, add_op); lset(g, y_loc);
    lget(g, t0); lset(g, x_loc);
    popCheckedArraysAt(f, odd_if);
    close(g, f);
    // Square 2x2 matrix A = A * A.
    lget(g, a00); lget(g, a00); op(g, mul_op); lget(g, a01); lget(g, a10); op(g, mul_op); op(g, add_op); lset(g, t0);
    lget(g, a00); lget(g, a01); op(g, mul_op); lget(g, a01); lget(g, a11); op(g, mul_op); op(g, add_op); lset(g, t1);
    lget(g, a10); lget(g, a00); op(g, mul_op); lget(g, a11); lget(g, a10); op(g, mul_op); op(g, add_op); lset(g, t2);
    lget(g, a10); lget(g, a01); op(g, mul_op); lget(g, a11); lget(g, a11); op(g, mul_op); op(g, add_op); lset(g, t3);
    lget(g, t0); lset(g, a00);
    lget(g, t1); lset(g, a01);
    lget(g, t2); lset(g, a10);
    lget(g, t3); lset(g, a11);
    lget(g, k_loc);
    i32Const(g, 1);
    op(g, OP_i32_shr_u);
    lset(g, k_loc);
    br(g, f, OP_br, again);
    close(g, f);
    close(g, f);
    return true;
}

// ---------------------------------------------------------------------------
// Graph -> 4-lane i32x4 SIMD for U32/I32 range & stream reductions
// ---------------------------------------------------------------------------
fn threeSimd32SupportedOp(op: core::Op, from_ty: Ty, rhs_preloop: bool) -> bool {
    if from_ty == wasmty::boolean {
        return op == core::Op.and_ || op == core::Op.or_ || op == core::Op.not_;
    }
    if from_ty != wasmty::u32_ && from_ty != wasmty::i32_ { return false; }
    match op {
        add, sub, mul, neg, equal, not_equal, less, less_equal, greater, greater_equal,
        bit_and, bit_or, bit_xor, bit_not, bit_andnot => { return true; },
        shift_left, shift_right, shift_right_signed => { return rhs_preloop; },
        _ => { return false; },
    }
}

recursive fn threeSimd32CheckExpr(n: const three::Net&, id: u32, idx_reg: u32,
                                  preloop: const bool[:], read_slot: const i32[:],
                                  simd_uses: u32[>..]&, checked: u8[>..]&, depth: u32) -> bool {
    if depth > 48 || id == 0 { return false; }
    if checked[id] != 0 {
        if checked[id] == 1 { simd_uses[id] += 1; return true; }
        return false;
    }
    let w .= n.words[id];
    if w.ty != wasmty::boolean && w.ty != wasmty::u32_ && w.ty != wasmty::i32_ {
        checked[id] = 2;
        return false;
    }
    if id == idx_reg || read_slot[id] >= 0 || preloop[id] {
        checked[id] = 1;
        simd_uses[id] += 1;
        return true;
    }
    var ok = false;
    match w.form {
        choose => {
            ok = threeSimd32CheckExpr(n, w.a, idx_reg, preloop, read_slot, simd_uses, checked, depth + 1) &&
                threeSimd32CheckExpr(n, w.b, idx_reg, preloop, read_slot, simd_uses, checked, depth + 1) &&
                threeSimd32CheckExpr(n, w.c, idx_reg, preloop, read_slot, simd_uses, checked, depth + 1);
        },
        operation => {
            let from_ty = n.words[w.a].ty;
            let rhs_pre = w.b != 0 && preloop[w.b];
            if threeSimd32SupportedOp(w.op, from_ty, rhs_pre) {
                let is_shift = w.op == core::Op.shift_left || w.op == core::Op.shift_right || w.op == core::Op.shift_right_signed;
                ok = threeSimd32CheckExpr(n, w.a, idx_reg, preloop, read_slot, simd_uses, checked, depth + 1) &&
                    (w.b == 0 || is_shift || threeSimd32CheckExpr(n, w.b, idx_reg, preloop, read_slot, simd_uses, checked, depth + 1));
            }
        },
        _ => {},
    }
    checked[id] = if ok { 1 } else { 2 };
    if ok { simd_uses[id] += 1; }
    return ok;
}

recursive fn threeSimd32EmitExpr(g: Generator&, f: const Fn&, n: const three::Net&, id: u32,
                                 idx_reg: u32, idx_vec: u32, preloop: const bool[:],
                                 read_slot: const i32[:], stream_vecs: const u32[:],
                                 vlocals: const u32[:]) {
    if vlocals[id] != three::missing { lget(g, vlocals[id]); return; }
    if id == idx_reg { lget(g, idx_vec); return; }
    if read_slot[id] >= 0 { lget(g, stream_vecs[read_slot[id]]); return; }
    let w .= n.words[id];
    if preloop[id] {
        if w.ty == wasmty::boolean {
            i32Const(g, 0);
            threeWord(g, f, n, id, 0, false);
            i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_sub);
        } else {
            threeWord(g, f, n, id, 0, false);
        }
        simdOp(g, SIMD_i32x4_splat);
        return;
    }
    match w.form {
        choose => {
            threeSimd32EmitExpr(g, f, n, w.b, idx_reg, idx_vec, preloop, read_slot, stream_vecs, vlocals);
            threeSimd32EmitExpr(g, f, n, w.c, idx_reg, idx_vec, preloop, read_slot, stream_vecs, vlocals);
            threeSimd32EmitExpr(g, f, n, w.a, idx_reg, idx_vec, preloop, read_slot, stream_vecs, vlocals);
            simdOp(g, SIMD_v128_bitselect);
        },
        operation => {
            let signed = n.words[w.a].ty == wasmty::i32_;
            let is_shift = w.op == core::Op.shift_left || w.op == core::Op.shift_right || w.op == core::Op.shift_right_signed;
            threeSimd32EmitExpr(g, f, n, w.a, idx_reg, idx_vec, preloop, read_slot, stream_vecs, vlocals);
            if w.b != 0 {
                if is_shift {
                    threeWord(g, f, n, w.b, 0, false);
                    if three::isWide(n.words[w.b].ty) { op(g, OP_i32_wrap_i64); }
                } else {
                    threeSimd32EmitExpr(g, f, n, w.b, idx_reg, idx_vec, preloop, read_slot, stream_vecs, vlocals);
                }
            }
            match w.op {
                add => { simdOp(g, SIMD_i32x4_add); },
                sub => { simdOp(g, SIMD_i32x4_sub); },
                mul => { simdOp(g, SIMD_i32x4_mul); },
                neg => { simdOp(g, SIMD_i32x4_neg); },
                equal => { simdOp(g, SIMD_i32x4_eq); },
                not_equal => { simdOp(g, SIMD_i32x4_ne); },
                less => { simdOp(g, if signed { SIMD_i32x4_lt_s } else { SIMD_i32x4_lt_u }); },
                less_equal => { simdOp(g, if signed { SIMD_i32x4_le_s } else { SIMD_i32x4_le_u }); },
                greater => { simdOp(g, if signed { SIMD_i32x4_gt_s } else { SIMD_i32x4_gt_u }); },
                greater_equal => { simdOp(g, if signed { SIMD_i32x4_ge_s } else { SIMD_i32x4_ge_u }); },
                bit_and, and_ => { simdOp(g, SIMD_v128_and); },
                bit_or, or_ => { simdOp(g, SIMD_v128_or); },
                bit_xor => { simdOp(g, SIMD_v128_xor); },
                bit_not, not_ => { simdOp(g, SIMD_v128_not); },
                bit_andnot => { simdOp(g, SIMD_v128_andnot); },
                shift_left => { simdOp(g, SIMD_i32x4_shl); },
                shift_right => { simdOp(g, if signed { SIMD_i32x4_shr_s } else { SIMD_i32x4_shr_u }); },
                shift_right_signed => { simdOp(g, SIMD_i32x4_shr_s); },
                _ => { assert(false); },
            }
        },
        _ => { assert(false); },
    }
}

// True when `end_w <= target_len` is guaranteed by `end_w == target_len` or `min(...)`.
recursive fn threeEndLeStream(n: const three::Net&, end_w: u32, target_len: u32, depth: u32 = 0) -> bool {
    if depth > 8 || end_w == 0 { return false; }
    if end_w == target_len { return true; }
    let w .= n.words[end_w];
    if w.form != three::Form.choose || w.ty != wasmty::u32_ { return false; }
    let c .= n.words[w.a];
    if c.form != three::Form.operation { return false; }
    if (c.op == core::Op.less || c.op == core::Op.less_equal) && c.a == w.b && c.b == w.c {
        return threeEndLeStream(n, w.b, target_len, depth + 1) || threeEndLeStream(n, w.c, target_len, depth + 1);
    }
    if (c.op == core::Op.greater || c.op == core::Op.greater_equal) && c.a == w.c && c.b == w.b {
        return threeEndLeStream(n, w.b, target_len, depth + 1) || threeEndLeStream(n, w.c, target_len, depth + 1);
    }
    return false;
}

fn threeTrySimd32(g: Generator&, f: Fn&, n: three::Net&, p: ThreePlan&,
                  preloop: const bool[:], loop_uses: const u32[:],
                  top_guard: bool, failure_word: u32, need_bool_norm: bool,
                  dry_run: bool = false) -> bool, Error {
    if wasm::memory64Enabled() || !top_guard || failure_word != 0 || p.sink.port != 0 || n.clock == 0 { return false, Error.none; }
    let count = n.words.len;
    let clk = n.words[n.clock];
    if clk.form != three::Form.operation || clk.op != core::Op.less ||
        n.words[clk.a].form != three::Form.past || n.words[clk.a].ty != wasmty::u32_ ||
        !preloop[clk.b] {
        return false, Error.none;
    }
    let idx_reg = clk.a;
    let end_word = clk.b;
    let idx_step = n.words[n.words[idx_reg].a];
    if idx_step.form != three::Form.operation || idx_step.op != core::Op.add ||
        idx_step.a != idx_reg || !three::isLitOne(n, idx_step.b) {
        return false, Error.none;
    }

    // Check all live reads are contiguous 4-byte (U32/I32) reads at `idx_reg`
    // with `end_word <= stream.length` (directly or via `min(...)`).
    var read_slot: i32[>..] = [];
    for _ in 0..count { read_slot.push(-1); }
    var stream_ids: u32[>..] = [];
    for read in p.reads[..] {
        if !n.words[read.item].live && (read.invalid == 0 || three::isLitZero(n, read.invalid)) { continue; }
        let st = p.streams[read.stream];
        let guest_view = st.base == three::missing && tagOf(g, st.source.ty) == wasmty::Tag.view &&
            viewMemKind(g, f, st.source) == 0;
        let dry_base = dry_run && (tagOf(g, st.source.ty) == wasmty::Tag.array ||
            (tagOf(g, st.source.ty) == wasmty::Tag.view && viewMemKind(g, f, st.source) <= 1));
        if (st.base == three::missing && !guest_view && !dry_base) || st.stride != 4 ||
            (st.elem_ty != wasmty::u32_ && st.elem_ty != wasmty::i32_) {
            return false, Error.none;
        }
        if read.index != idx_reg { return false, Error.none; }
        let bounded = threeEndLeStream(n, end_word, st.length);
        if !bounded { return false, Error.none; }
        if read.valid != n.clock {
            // Allow `valid == (idx < end) && (idx < st.length)` since `end <= st.length`.
            let vw = n.words[read.valid];
            var ok_valid = false;
            if vw.form == three::Form.operation && vw.op == core::Op.and_ {
                let other = if vw.a == n.clock { vw.b } else if vw.b == n.clock { vw.a } else { 0 };
                if other != 0 && n.words[other].form == three::Form.operation &&
                    n.words[other].op == core::Op.less && n.words[other].a == idx_reg &&
                    n.words[other].b == st.length {
                    ok_valid = true;
                }
            }
            if !ok_valid { return false, Error.none; }
        }
        if read.invalid != 0 && !three::isLitZero(n, read.invalid) {
            // Allow `invalid == mux(idx < st.length, false, idx < end)` since `end <= st.length`.
            let iw = n.words[read.invalid];
            var ok_inv = false;
            if iw.form == three::Form.choose && three::isLitZero(n, iw.b) && iw.c == n.clock {
                let cond = n.words[iw.a];
                if cond.form == three::Form.operation && cond.op == core::Op.less &&
                    cond.a == idx_reg && cond.b == st.length {
                    ok_inv = true;
                }
            }
            if !ok_inv { return false, Error.none; }
        }
        var found: i32 = -1;
        for existing, i in stream_ids[..] {
            if existing == read.stream { found = i as i32; break; }
        }
        if found < 0 {
            found = stream_ids.len as i32;
            stream_ids.push(read.stream);
        }
        read_slot[read.item] = found;
    }

    // Classify every other live Form.past register:
    //   kind 1 = counter (mux(pred, r+1, r)), kind 2 = inv counter (mux(pred, r, r+1)),
    //   kind 3 = additive sum (r + term), kind 4 = subtractive (r - term), kind 5 = xor (r ^ term).
    var acc_kind: u8[>..] = [];
    var acc_expr: u32[>..] = [];
    for _ in 0..count { acc_kind.push(0); acc_expr.push(0); }
    var acc_count: u32 = 0;
    for id in 1..count {
        let w .= n.words[id];
        if !w.live || w.form != three::Form.past || id as u32 == idx_reg { continue; }
        if w.ty != wasmty::u32_ && w.ty != wasmty::i32_ { return false, Error.none; }
        let nxt = n.words[w.a];
        if nxt.form == three::Form.choose {
            let wb = n.words[nxt.b];
            let wc = n.words[nxt.c];
            if nxt.c == id as u32 && wb.form == three::Form.operation && wb.op == core::Op.add &&
                wb.a == id as u32 && three::isLitOne(n, wb.b) {
                acc_kind[id] = 1; acc_expr[id] = nxt.a; acc_count += 1; continue;
            }
            if nxt.b == id as u32 && wc.form == three::Form.operation && wc.op == core::Op.add &&
                wc.a == id as u32 && three::isLitOne(n, wc.b) {
                acc_kind[id] = 2; acc_expr[id] = nxt.a; acc_count += 1; continue;
            }
            return false, Error.none;
        }
        if nxt.form == three::Form.operation {
            if nxt.op == core::Op.add && nxt.a == id as u32 {
                acc_kind[id] = 3; acc_expr[id] = nxt.b; acc_count += 1; continue;
            }
            if nxt.op == core::Op.add && nxt.b == id as u32 {
                acc_kind[id] = 3; acc_expr[id] = nxt.a; acc_count += 1; continue;
            }
            if nxt.op == core::Op.sub && nxt.a == id as u32 {
                acc_kind[id] = 4; acc_expr[id] = nxt.b; acc_count += 1; continue;
            }
            if nxt.op == core::Op.bit_xor && nxt.a == id as u32 {
                acc_kind[id] = 5; acc_expr[id] = nxt.b; acc_count += 1; continue;
            }
            if nxt.op == core::Op.bit_xor && nxt.b == id as u32 {
                acc_kind[id] = 5; acc_expr[id] = nxt.a; acc_count += 1; continue;
            }
        }
        return false, Error.none;
    }
    if acc_count == 0 { return false, Error.none; }

    var simd_uses: u32[>..] = [];
    var checked: u8[>..] = [];
    for _ in 0..count { simd_uses.push(0); checked.push(0); }
    for id in 1..count {
        if acc_kind[id] != 0 {
            if !threeSimd32CheckExpr(n, acc_expr[id], idx_reg, preloop, read_slot[..], simd_uses, checked, 0) {
                return false, Error.none;
            }
        }
    }

    // Emit 4-lane i32x4 main loop + exact scalar tail!
    if dry_run { return true, Error.none; }
    p.vectorized = true;
    let idx_loc = n.words[idx_reg].local;
    let end_loc = local32(g, f);
    threeWord(g, f, n, end_word, 0, need_bool_norm);
    lset(g, end_loc);

    lget(g, end_loc);
    i32Const(g, 4);
    op(g, OP_i32_ge_u);
    let has_four = open(g, f, OP_if_);
    let simd_limit = local32(g, f);
    lget(g, end_loc);
    i32Const(g, 4);
    op(g, OP_i32_sub);
    lset(g, simd_limit);

    lget(g, idx_loc);
    lget(g, simd_limit);
    op(g, OP_i32_le_u);
    let has_iter = open(g, f, OP_if_);

    // Hoist preloop splats and initialize [idx, idx+1, idx+2, idx+3] + stream ptrs + zero acc_vecs.
    var vlocals: u32[>..] = [];
    for _ in 0..count { vlocals.push(three::missing); }
    for id in 1..count {
        if checked[id] == 1 && preloop[id] && simd_uses[id] > 0 {
            let vloc = local(g, f, VT_v128);
            if n.words[id].ty == wasmty::boolean {
                i32Const(g, 0);
                threeWord(g, f, n, id as u32, 0, false);
                i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_sub);
            } else {
                threeWord(g, f, n, id as u32, 0, false);
            }
            simdOp(g, SIMD_i32x4_splat);
            lset(g, vloc);
            vlocals[id] = vloc;
        }
    }
    for id in 1..count {
        if checked[id] == 1 && vlocals[id] == three::missing && !preloop[id] &&
            id as u32 != idx_reg && read_slot[id] < 0 && simd_uses[id] > 1 {
            vlocals[id] = local(g, f, VT_v128);
        }
    }
    let idx_vec = local(g, f, VT_v128);
    let four_vec = local(g, f, VT_v128);
    if simd_uses[idx_reg] > 0 {
        lget(g, idx_loc); simdOp(g, SIMD_i32x4_splat);
        lget(g, idx_loc); i32Const(g, 1); op(g, OP_i32_add); simdLaneOp(g, SIMD_i32x4_replace_lane, 1);
        lget(g, idx_loc); i32Const(g, 2); op(g, OP_i32_add); simdLaneOp(g, SIMD_i32x4_replace_lane, 2);
        lget(g, idx_loc); i32Const(g, 3); op(g, OP_i32_add); simdLaneOp(g, SIMD_i32x4_replace_lane, 3);
        lset(g, idx_vec);
        i32Const(g, 4); simdOp(g, SIMD_i32x4_splat); lset(g, four_vec);
    }
    var stream_ptrs: u32[>..] = [];
    var stream_vecs: u32[>..] = [];
    for sid in stream_ids[..] {
        let st = p.streams[sid];
        let ptr = local32(g, f);
        if st.base == three::missing {
            let vbase = ensureCheckedGuestView(g, f, st.source, st.stride, st.site);
            lget(g, vbase);
            lget(g, idx_loc); i32Const(g, 2); op(g, OP_i32_shl);
            op(g, OP_i32_add);
        } else if st.zero_base {
            lget(g, idx_loc); i32Const(g, 2); op(g, OP_i32_shl);
        } else {
            lget(g, st.base);
            lget(g, idx_loc); i32Const(g, 2); op(g, OP_i32_shl);
            op(g, OP_i32_add);
        }
        lset(g, ptr);
        stream_ptrs.push(ptr);
        stream_vecs.push(local(g, f, VT_v128));
    }
    var acc_vecs: u32[>..] = [];
    for id in 0..count {
        if acc_kind[id] != 0 {
            let avec = local(g, f, VT_v128);
            i32Const(g, 0); simdOp(g, SIMD_i32x4_splat); lset(g, avec);
            acc_vecs.push(avec);
        } else {
            acc_vecs.push(three::missing);
        }
    }

    let simd_done = open(g, f, OP_block);
    let simd_again = open(g, f, OP_loop);
    lget(g, idx_loc); lget(g, simd_limit); op(g, OP_i32_gt_u);
    br(g, f, OP_br_if, simd_done);

    for sid, si in stream_ids[..] {
        lget(g, stream_ptrs[si]);
        simdMemOpMem(g, SIMD_v128_load, 2, 0, p.streams[sid].mem_idx);
        lset(g, stream_vecs[si]);
    }
    for id in 1..count {
        if checked[id] == 1 && vlocals[id] != three::missing && !preloop[id] &&
            id as u32 != idx_reg && read_slot[id] < 0 {
            let saved = vlocals[id];
            vlocals[id] = three::missing;
            threeSimd32EmitExpr(g, f, n, id as u32, idx_reg, idx_vec, preloop, read_slot[..], stream_vecs[..], vlocals[..]);
            lset(g, saved);
            vlocals[id] = saved;
        }
    }
    for id in 1..count {
        let k = acc_kind[id];
        if k == 0 { continue; }
        lget(g, acc_vecs[id]);
        threeSimd32EmitExpr(g, f, n, acc_expr[id], idx_reg, idx_vec, preloop, read_slot[..], stream_vecs[..], vlocals[..]);
        if k == 1 {
            // Matching lane is -1 (0xffffffff), so subtracting adds +1 per match!
            simdOp(g, SIMD_i32x4_sub);
        } else if k == 2 {
            simdOp(g, SIMD_v128_not);
            simdOp(g, SIMD_i32x4_sub);
        } else if k == 3 {
            simdOp(g, SIMD_i32x4_add);
        } else if k == 4 {
            simdOp(g, SIMD_i32x4_sub);
        } else {
            simdOp(g, SIMD_v128_xor);
        }
        lset(g, acc_vecs[id]);
    }
    if simd_uses[idx_reg] > 0 {
        lget(g, idx_vec); lget(g, four_vec); simdOp(g, SIMD_i32x4_add); lset(g, idx_vec);
    }
    for si in 0..stream_ptrs.len {
        lget(g, stream_ptrs[si]); i32Const(g, 16); op(g, OP_i32_add); lset(g, stream_ptrs[si]);
    }
    lget(g, idx_loc); i32Const(g, 4); op(g, OP_i32_add); lset(g, idx_loc);
    br(g, f, OP_br, simd_again);
    close(g, f);
    close(g, f);

    // Horizontal reduction from 4 SIMD lanes back into scalar past registers.
    for id in 1..count {
        let k = acc_kind[id];
        if k == 0 { continue; }
        let reduce_op = if k == 5 { OP_i32_xor } else { OP_i32_add };
        lget(g, n.words[id].local);
        for lane in 0..4 {
            lget(g, acc_vecs[id]);
            simdLaneOp(g, SIMD_i32x4_extract_lane, lane as u8);
            op(g, reduce_op);
        }
        lset(g, n.words[id].local);
    }

    popCheckedArraysAt(f, has_iter);
    close(g, f);
    popCheckedArraysAt(f, has_four);
    close(g, f);

    // Exact scalar epilogue for the remaining < 4 iterations.
    let serr = threeEmitCheckedLoop(g, f, n, p, preloop, loop_uses, top_guard, 0, need_bool_norm, 0, 0);
    return true, serr;
}

// ---------------------------------------------------------------------------
// Graph -> v128 SIMD stream vectorization (U8/I8 byte streams)
// ---------------------------------------------------------------------------
fn threeMatchIdxOffset(n: const three::Net&, word: u32, idx_reg: u32) -> bool, i32 {
    if word == idx_reg { return true, 0; }
    let w .= n.words[word];
    if w.form != three::Form.operation { return false, 0; }
    if w.op == core::Op.add && w.a == idx_reg && three::isLiteral(n, w.b) {
        let k = three::literalU64(n, w.b);
        if k <= 15 { return true, k as i32; }
    }
    if w.op == core::Op.sub && w.a == idx_reg && three::isLiteral(n, w.b) {
        let k = three::literalU64(n, w.b);
        if k <= 15 { return true, -(k as i32); }
    }
    return false, 0;
}

// 3-valued abstract evaluation under the interior window invariant:
// idx >= max_behind AND idx + max_ahead < stream_len, and any wide lag-k
// U8->U32/I32 history register holds a value in [0..255].
// Returns 0 = FALSE, 1 = TRUE, 2 = UNKNOWN.
fn threeEvalInterior(n: const three::Net&, idx_reg: u32, len_word: u32,
                     max_behind: i32, max_ahead: i32,
                     hist_lag_wide: const i32[:], out: u8[>..]&) {
    let count = n.words.len;
    out.resize(0);
    for _ in 0..count { out.push(2); }
    for id in 1..count {
        let w .= n.words[id];
        if w.ty != wasmty::boolean { continue; }
        if w.form == three::Form.literal {
            out[id] = if w.a != 0 { 1 } else { 0 };
            continue;
        }
        if w.form == three::Form.choose {
            let vc = out[w.a];
            let vy = out[w.b];
            let vn = out[w.c];
            if vc == 1 { out[id] = vy; }
            else if vc == 0 { out[id] = vn; }
            else if vy == vn && vy < 2 { out[id] = vy; }
            continue;
        }
        if w.form != three::Form.operation { continue; }
        match w.op {
            not_ => {
                if out[w.a] < 2 { out[id] = 1 - out[w.a]; }
            },
            and_ => {
                let va = out[w.a]; let vb = out[w.b];
                if va == 0 || vb == 0 { out[id] = 0; }
                else if va == 1 { out[id] = vb; }
                else if vb == 1 { out[id] = va; }
            },
            or_ => {
                let va = out[w.a]; let vb = out[w.b];
                if va == 1 || vb == 1 { out[id] = 1; }
                else if va == 0 { out[id] = vb; }
                else if vb == 0 { out[id] = va; }
            },
            equal, not_equal, less, less_equal, greater, greater_equal => {
                let lhs_ty = n.words[w.a].ty;
                // Wide U8->U32/I32 history register compared against out-of-byte-range literal.
                if (lhs_ty == wasmty::u32_ || lhs_ty == wasmty::i32_) &&
                    hist_lag_wide[w.a] > 0 && three::isLiteral(n, w.b) {
                    if lhs_ty == wasmty::i32_ {
                        let sv = three::literalI64(n, w.b);
                        if sv < 0 {
                            out[id] = if w.op == core::Op.not_equal || w.op == core::Op.greater || w.op == core::Op.greater_equal { 1 } else { 0 };
                            continue;
                        }
                        if sv >= 256 {
                            out[id] = if w.op == core::Op.not_equal || w.op == core::Op.less || w.op == core::Op.less_equal { 1 } else { 0 };
                            continue;
                        }
                    } else {
                        let uv = three::literalU64(n, w.b);
                        if uv >= 256 {
                            out[id] = if w.op == core::Op.not_equal || w.op == core::Op.less || w.op == core::Op.less_equal { 1 } else { 0 };
                            continue;
                        }
                    }
                }
                if lhs_ty != wasmty::u32_ { continue; }
                // Compare (idx + d) against stream_len.
                let ok_l, dl = threeMatchIdxOffset(n, w.a, idx_reg);
                if ok_l && w.b == len_word && dl >= -max_behind && dl <= max_ahead {
                    if w.op == core::Op.less || w.op == core::Op.less_equal || w.op == core::Op.not_equal {
                        out[id] = 1;
                    } else {
                        out[id] = 0;
                    }
                    continue;
                }
                let ok_r, dr = threeMatchIdxOffset(n, w.b, idx_reg);
                if ok_r && w.a == len_word && dr >= -max_behind && dr <= max_ahead {
                    if w.op == core::Op.greater || w.op == core::Op.greater_equal || w.op == core::Op.not_equal {
                        out[id] = 1;
                    } else {
                        out[id] = 0;
                    }
                    continue;
                }
                // Compare (idx + d) against a constant c (canonicalized on rhs).
                if ok_l && dl >= -max_behind && dl <= max_ahead && three::isLiteral(n, w.b) {
                    let c = three::literalU64(n, w.b);
                    let min_val = (max_behind + dl) as u64;
                    if w.op == core::Op.greater_equal && c <= min_val { out[id] = 1; }
                    else if w.op == core::Op.greater && c < min_val { out[id] = 1; }
                    else if w.op == core::Op.not_equal && c < min_val { out[id] = 1; }
                    else if w.op == core::Op.less && c <= min_val { out[id] = 0; }
                    else if w.op == core::Op.less_equal && c < min_val { out[id] = 0; }
                    else if w.op == core::Op.equal && c < min_val { out[id] = 0; }
                }
            },
            _ => {},
        }
    }
}

fn threeSimdSupportedOp(op: core::Op, from_ty: Ty) -> bool {
    if from_ty == wasmty::boolean {
        return op == core::Op.and_ || op == core::Op.or_ || op == core::Op.not_;
    }
    if from_ty != wasmty::u8_ && from_ty != wasmty::i8_ { return false; }
    match op {
        equal, not_equal, less, less_equal, greater, greater_equal,
        add, sub, bit_and, bit_or, bit_xor, bit_not, bit_andnot => { return true; },
        _ => { return false; },
    }
}

// Match comparison between a wide lag-k U8->U32/I32 history register and a byte-range literal [0..255].
fn threeMatchWideHistCmp(n: const three::Net&, id: u32, hist_lag_wide: const i32[:]) -> bool, i32, core::Op, u32 {
    let w .= n.words[id];
    if w.form != three::Form.operation { return false, 0, core::Op.none, 0; }
    if w.op != core::Op.equal && w.op != core::Op.not_equal &&
        w.op != core::Op.less && w.op != core::Op.less_equal &&
        w.op != core::Op.greater && w.op != core::Op.greater_equal {
        return false, 0, core::Op.none, 0;
    }
    let ty = n.words[w.a].ty;
    if (ty != wasmty::u32_ && ty != wasmty::i32_) || hist_lag_wide[w.a] <= 0 || !three::isLiteral(n, w.b) {
        return false, 0, core::Op.none, 0;
    }
    if ty == wasmty::i32_ {
        let sv = three::literalI64(n, w.b);
        if sv < 0 || sv >= 256 { return false, 0, core::Op.none, 0; }
        return true, hist_lag_wide[w.a], w.op, sv as u32;
    }
    let uv = three::literalU64(n, w.b);
    if uv >= 256 { return false, 0, core::Op.none, 0; }
    return true, hist_lag_wide[w.a], w.op, uv as u32;
}

// Match equality/inequality between a zero-extended U8 and a preloop U32/I32 (e.g. `ch != quote`).
fn threeMatchNarrowEq(n: const three::Net&, id: u32, preloop: const bool[:]) -> bool, u32, u32, bool {
    let w .= n.words[id];
    if w.form != three::Form.operation || (w.op != core::Op.equal && w.op != core::Op.not_equal) {
        return false, 0, 0, false;
    }
    let ty = n.words[w.a].ty;
    if ty != wasmty::u32_ && ty != wasmty::i32_ { return false, 0, 0, false; }
    let wa = n.words[w.a];
    let wb = n.words[w.b];
    if wa.form == three::Form.operation && wa.op == core::Op.numeric_convert &&
        n.words[wa.a].ty == wasmty::u8_ && preloop[w.b] {
        return true, wa.a, w.b, w.op == core::Op.not_equal;
    }
    if wb.form == three::Form.operation && wb.op == core::Op.numeric_convert &&
        n.words[wb.a].ty == wasmty::u8_ && preloop[w.a] {
        return true, wb.a, w.a, w.op == core::Op.not_equal;
    }
    return false, 0, 0, false;
}

// Find a `less(past_u32, len_word)` leaf inside a loop clock expression.
recursive fn threeFindLessLen(n: const three::Net&, id: u32, len_word: u32, depth: u32 = 0) -> u32 {
    if depth > 12 || id == 0 { return 0; }
    let w .= n.words[id];
    if w.form == three::Form.operation && w.op == core::Op.less && w.b == len_word &&
        n.words[w.a].form == three::Form.past && n.words[w.a].ty == wasmty::u32_ {
        return id;
    }
    if w.form == three::Form.operation && (w.op == core::Op.and_ || w.op == core::Op.or_) {
        let a = threeFindLessLen(n, w.a, len_word, depth + 1);
        if a != 0 { return a; }
        return threeFindLessLen(n, w.b, len_word, depth + 1);
    }
    if w.form == three::Form.choose {
        if three::isLitZero(n, w.b) { return threeFindLessLen(n, w.c, len_word, depth + 1); }
        let a = threeFindLessLen(n, w.b, len_word, depth + 1);
        if a != 0 { return a; }
        return threeFindLessLen(n, w.c, len_word, depth + 1);
    }
    return 0;
}

fn threeOppositeCmp(a: core::Op, b: core::Op) -> bool {
    return (a == core::Op.equal && b == core::Op.not_equal) ||
        (a == core::Op.not_equal && b == core::Op.equal) ||
        (a == core::Op.less && b == core::Op.greater_equal) ||
        (a == core::Op.greater_equal && b == core::Op.less) ||
        (a == core::Op.less_equal && b == core::Op.greater) ||
        (a == core::Op.greater && b == core::Op.less_equal);
}

// Sound proof that `id == true` implies `target == true`.
recursive fn threeBoolImplies(n: const three::Net&, id: u32, target: u32, depth: u32 = 0) -> bool {
    if depth > 12 || id == 0 || target == 0 { return false; }
    if id == target { return true; }
    let w .= n.words[id];
    if w.form == three::Form.operation && w.op == core::Op.and_ {
        return threeBoolImplies(n, w.a, target, depth + 1) || threeBoolImplies(n, w.b, target, depth + 1);
    }
    if w.form == three::Form.operation && w.op == core::Op.or_ {
        return threeBoolImplies(n, w.a, target, depth + 1) && threeBoolImplies(n, w.b, target, depth + 1);
    }
    if w.form == three::Form.choose {
        if three::isLitZero(n, w.b) { return threeBoolImplies(n, w.c, target, depth + 1); }
        if three::isLitZero(n, w.c) {
            return threeBoolImplies(n, w.a, target, depth + 1) || threeBoolImplies(n, w.b, target, depth + 1);
        }
        return threeBoolImplies(n, w.b, target, depth + 1) && threeBoolImplies(n, w.c, target, depth + 1);
    }
    return false;
}

// Sound proof that `id == true` implies `target == false`.
recursive fn threeBoolImpliesNot(n: const three::Net&, id: u32, target: u32, depth: u32 = 0) -> bool {
    if depth > 12 || id == 0 || target == 0 || id == target { return false; }
    let w .= n.words[id];
    let wt .= n.words[target];
    if w.form == three::Form.operation && w.op == core::Op.not_ && w.a == target { return true; }
    if wt.form == three::Form.operation && wt.op == core::Op.not_ {
        if threeBoolImplies(n, id, wt.a, depth + 1) { return true; }
    }
    if w.form == three::Form.operation && wt.form == three::Form.operation &&
        w.a == wt.a && w.b == wt.b && threeOppositeCmp(w.op, wt.op) {
        return true;
    }
    if w.form == three::Form.operation && w.op == core::Op.and_ {
        return threeBoolImpliesNot(n, w.a, target, depth + 1) || threeBoolImpliesNot(n, w.b, target, depth + 1);
    }
    if w.form == three::Form.operation && w.op == core::Op.or_ {
        return threeBoolImpliesNot(n, w.a, target, depth + 1) && threeBoolImpliesNot(n, w.b, target, depth + 1);
    }
    if w.form == three::Form.choose {
        if three::isLitZero(n, w.b) {
            return w.a == target || threeBoolImpliesNot(n, w.c, target, depth + 1);
        }
        if three::isLitZero(n, w.c) {
            return threeBoolImpliesNot(n, w.a, target, depth + 1) || threeBoolImpliesNot(n, w.b, target, depth + 1);
        }
        return threeBoolImpliesNot(n, w.b, target, depth + 1) && threeBoolImpliesNot(n, w.c, target, depth + 1);
    }
    return false;
}

// Simplify a register backedge expression under the invariant `clock == true`.
fn threeUnwrapUnderClock(n: const three::Net&, word: u32, clock: u32) -> u32 {
    var cur = word;
    for _ in 0..16 {
        let w .= n.words[cur];
        if w.form != three::Form.choose { break; }
        if threeBoolImplies(n, clock, w.a) { cur = w.b; }
        else if threeBoolImpliesNot(n, clock, w.a) { cur = w.c; }
        else { break; }
    }
    return cur;
}

// Sound proof that `id == true` implies `(t1 == true || t2 == true)`.
recursive fn threeBoolImpliesOr2(n: const three::Net&, id: u32, t1: u32, t2: u32, depth: u32 = 0) -> bool {
    if depth > 12 || id == 0 { return false; }
    if threeBoolImplies(n, id, t1, depth) || threeBoolImplies(n, id, t2, depth) { return true; }
    let w .= n.words[id];
    if w.form == three::Form.operation && w.op == core::Op.or_ {
        return threeBoolImpliesOr2(n, w.a, t1, t2, depth + 1) && threeBoolImpliesOr2(n, w.b, t1, t2, depth + 1);
    }
    return false;
}

fn threeIsAddOne(n: const three::Net&, id: u32, idx_reg: u32) -> bool {
    let w .= n.words[id];
    return w.form == three::Form.operation && w.op == core::Op.add &&
        w.a == idx_reg && three::isLitOne(n, w.b);
}

// Check that `step` always evaluates to `idx_reg + 1` whenever `clock` is true.
recursive fn threeStepIncOnClock(n: const three::Net&, step: u32, idx_reg: u32, clock: u32, depth: u32 = 0) -> bool {
    if depth > 12 || step == 0 { return false; }
    let cur = threeUnwrapUnderClock(n, step, clock);
    if threeIsAddOne(n, cur, idx_reg) { return true; }
    let w .= n.words[cur];
    if w.form != three::Form.choose { return false; }
    if threeIsAddOne(n, w.b, idx_reg) {
        if w.c == idx_reg { return threeBoolImplies(n, clock, w.a); }
        let wc .= n.words[w.c];
        if wc.form == three::Form.choose && threeIsAddOne(n, wc.b, idx_reg) && wc.c == idx_reg {
            return threeBoolImpliesOr2(n, clock, w.a, wc.a);
        }
    }
    if threeIsAddOne(n, w.c, idx_reg) && w.b == idx_reg {
        return threeBoolImpliesNot(n, clock, w.a);
    }
    return threeStepIncOnClock(n, w.b, idx_reg, clock, depth + 1) &&
        threeStepIncOnClock(n, w.c, idx_reg, clock, depth + 1);
}

// Check if word `id` can be evaluated as a 16-lane i8x16 / Bool-mask vector inside the SIMD loop.
// Marks used delta slots in `used_deltas[delta + 15]` and counts SIMD uses in `simd_uses[id]`.
recursive fn threeSimdCheckExpr(n: const three::Net&, id: u32,
                                preloop: const bool[:], interior: const u8[:],
                                read_delta: const i32[:], hist_lag: const i32[:],
                                hist_lag_wide: const i32[:],
                                used_deltas: bool[31]&, simd_uses: u32[>..]&,
                                checked: u8[>..]&, depth: u32) -> bool {
    if depth > 48 || id == 0 { return false; }
    if checked[id] != 0 {
        if checked[id] == 1 { simd_uses[id] += 1; return true; }
        return false;
    }
    let w .= n.words[id];
    if w.ty == wasmty::boolean && interior[id] < 2 {
        checked[id] = 1;
        return true;
    }
    if w.ty != wasmty::boolean && w.ty != wasmty::u8_ && w.ty != wasmty::i8_ {
        checked[id] = 2;
        return false;
    }
    if read_delta[id] != 100 {
        used_deltas[(read_delta[id] + 15) as i64] = true;
        checked[id] = 1;
        simd_uses[id] += 1;
        return true;
    }
    if hist_lag[id] > 0 {
        used_deltas[(15 - hist_lag[id]) as i64] = true;
        checked[id] = 1;
        simd_uses[id] += 1;
        return true;
    }
    if preloop[id] {
        // Constant or loop-invariant U8/I8/Bool splat before loop.
        checked[id] = 1;
        simd_uses[id] += 1;
        return true;
    }
    var ok = false;
    match w.form {
        choose => {
            if interior[w.a] == 1 {
                ok = threeSimdCheckExpr(n, w.b, preloop, interior, read_delta, hist_lag, hist_lag_wide, used_deltas, simd_uses, checked, depth + 1);
            } else if interior[w.a] == 0 {
                ok = threeSimdCheckExpr(n, w.c, preloop, interior, read_delta, hist_lag, hist_lag_wide, used_deltas, simd_uses, checked, depth + 1);
            } else {
                ok = threeSimdCheckExpr(n, w.a, preloop, interior, read_delta, hist_lag, hist_lag_wide, used_deltas, simd_uses, checked, depth + 1) &&
                    threeSimdCheckExpr(n, w.b, preloop, interior, read_delta, hist_lag, hist_lag_wide, used_deltas, simd_uses, checked, depth + 1) &&
                    threeSimdCheckExpr(n, w.c, preloop, interior, read_delta, hist_lag, hist_lag_wide, used_deltas, simd_uses, checked, depth + 1);
            }
        },
        operation => {
            let from_ty = n.words[w.a].ty;
            let wh_ok, wh_lag, _, _ = threeMatchWideHistCmp(n, id, hist_lag_wide);
            let neq_ok, neq_u8, neq_wide, _ = threeMatchNarrowEq(n, id, preloop);
            if wh_ok {
                used_deltas[(15 - wh_lag) as i64] = true;
                ok = true;
            } else if neq_ok {
                ok = threeSimdCheckExpr(n, neq_u8, preloop, interior, read_delta, hist_lag, hist_lag_wide, used_deltas, simd_uses, checked, depth + 1);
                if ok { simd_uses[neq_wide] += 1; }
            } else if w.op == core::Op.and_ && interior[w.a] == 1 {
                ok = threeSimdCheckExpr(n, w.b, preloop, interior, read_delta, hist_lag, hist_lag_wide, used_deltas, simd_uses, checked, depth + 1);
            } else if w.op == core::Op.and_ && interior[w.b] == 1 {
                ok = threeSimdCheckExpr(n, w.a, preloop, interior, read_delta, hist_lag, hist_lag_wide, used_deltas, simd_uses, checked, depth + 1);
            } else if w.op == core::Op.or_ && interior[w.a] == 0 {
                ok = threeSimdCheckExpr(n, w.b, preloop, interior, read_delta, hist_lag, hist_lag_wide, used_deltas, simd_uses, checked, depth + 1);
            } else if w.op == core::Op.or_ && interior[w.b] == 0 {
                ok = threeSimdCheckExpr(n, w.a, preloop, interior, read_delta, hist_lag, hist_lag_wide, used_deltas, simd_uses, checked, depth + 1);
            } else if threeSimdSupportedOp(w.op, from_ty) {
                ok = threeSimdCheckExpr(n, w.a, preloop, interior, read_delta, hist_lag, hist_lag_wide, used_deltas, simd_uses, checked, depth + 1) &&
                    (w.b == 0 || threeSimdCheckExpr(n, w.b, preloop, interior, read_delta, hist_lag, hist_lag_wide, used_deltas, simd_uses, checked, depth + 1));
            }
        },
        _ => {},
    }
    checked[id] = if ok { 1 } else { 2 };
    if ok { simd_uses[id] += 1; }
    return ok;
}

recursive fn threeSimdEmitExpr(g: Generator&, f: const Fn&, n: const three::Net&, id: u32,
                               preloop: const bool[:], interior: const u8[:],
                               read_delta: const i32[:], hist_lag: const i32[:],
                               hist_lag_wide: const i32[:],
                               chunk_locs: const u32[31]&, vlocals: const u32[:],
                               vmasks: const u32[:]) {
    if vlocals[id] != three::missing {
        lget(g, vlocals[id]);
        return;
    }
    let w .= n.words[id];
    if w.ty == wasmty::boolean && interior[id] < 2 {
        i32Const(g, if interior[id] == 1 { 0xff } else { 0 });
        simdOp(g, SIMD_i8x16_splat);
        return;
    }
    if read_delta[id] != 100 {
        lget(g, chunk_locs[(read_delta[id] + 15) as i64]);
        return;
    }
    if hist_lag[id] > 0 {
        lget(g, chunk_locs[(15 - hist_lag[id]) as i64]);
        return;
    }
    if preloop[id] {
        if w.ty == wasmty::boolean {
            i32Const(g, 0);
            threeWord(g, f, n, id, 0, false);
            i32Const(g, 0);
            op(g, OP_i32_ne);
            op(g, OP_i32_sub);
        } else {
            threeWord(g, f, n, id, 0, false);
        }
        simdOp(g, SIMD_i8x16_splat);
        return;
    }
    match w.form {
        choose => {
            if interior[w.a] == 1 {
                threeSimdEmitExpr(g, f, n, w.b, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
                return;
            }
            if interior[w.a] == 0 {
                threeSimdEmitExpr(g, f, n, w.c, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
                return;
            }
            if w.ty == wasmty::boolean {
                if interior[w.b] == 0 {
                    // !cond && no = v128.andnot(no, cond)
                    threeSimdEmitExpr(g, f, n, w.c, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
                    threeSimdEmitExpr(g, f, n, w.a, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
                    simdOp(g, SIMD_v128_andnot);
                    return;
                }
                if interior[w.c] == 0 {
                    threeSimdEmitExpr(g, f, n, w.a, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
                    threeSimdEmitExpr(g, f, n, w.b, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
                    simdOp(g, SIMD_v128_and);
                    return;
                }
                if interior[w.b] == 1 {
                    threeSimdEmitExpr(g, f, n, w.a, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
                    threeSimdEmitExpr(g, f, n, w.c, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
                    simdOp(g, SIMD_v128_or);
                    return;
                }
                if interior[w.c] == 1 {
                    threeSimdEmitExpr(g, f, n, w.b, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
                    threeSimdEmitExpr(g, f, n, w.a, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
                    simdOp(g, SIMD_v128_not);
                    simdOp(g, SIMD_v128_or);
                    return;
                }
            }
            threeSimdEmitExpr(g, f, n, w.b, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
            threeSimdEmitExpr(g, f, n, w.c, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
            threeSimdEmitExpr(g, f, n, w.a, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
            simdOp(g, SIMD_v128_bitselect);
        },
        operation => {
            let wh_ok, wh_lag, wh_op, wh_val = threeMatchWideHistCmp(n, id, hist_lag_wide);
            if wh_ok {
                lget(g, chunk_locs[(15 - wh_lag) as i64]);
                i32Const(g, wh_val);
                simdOp(g, SIMD_i8x16_splat);
                match wh_op {
                    equal => { simdOp(g, SIMD_i8x16_eq); },
                    not_equal => { simdOp(g, SIMD_i8x16_ne); },
                    less => { simdOp(g, SIMD_i8x16_lt_u); },
                    less_equal => { simdOp(g, SIMD_i8x16_le_u); },
                    greater => { simdOp(g, SIMD_i8x16_gt_u); },
                    greater_equal => { simdOp(g, SIMD_i8x16_ge_u); },
                    _ => { assert(false); },
                }
                return;
            }
            let neq_ok, neq_u8, neq_wide, neq_inv = threeMatchNarrowEq(n, id, preloop);
            if neq_ok {
                threeSimdEmitExpr(g, f, n, neq_u8, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
                if vlocals[neq_wide] != three::missing {
                    lget(g, vlocals[neq_wide]);
                } else {
                    threeWord(g, f, n, neq_wide, 0, false);
                    simdOp(g, SIMD_i8x16_splat);
                }
                simdOp(g, SIMD_i8x16_eq);
                if vmasks[neq_wide] != three::missing {
                    lget(g, vmasks[neq_wide]);
                } else {
                    i32Const(g, 0);
                    threeWord(g, f, n, neq_wide, 0, false);
                    i32Const(g, 256);
                    op(g, OP_i32_lt_u);
                    op(g, OP_i32_sub);
                    simdOp(g, SIMD_i8x16_splat);
                }
                simdOp(g, SIMD_v128_and);
                if neq_inv { simdOp(g, SIMD_v128_not); }
                return;
            }
            if w.op == core::Op.and_ && interior[w.a] == 1 {
                threeSimdEmitExpr(g, f, n, w.b, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
                return;
            }
            if w.op == core::Op.and_ && interior[w.b] == 1 {
                threeSimdEmitExpr(g, f, n, w.a, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
                return;
            }
            if w.op == core::Op.or_ && interior[w.a] == 0 {
                threeSimdEmitExpr(g, f, n, w.b, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
                return;
            }
            if w.op == core::Op.or_ && interior[w.b] == 0 {
                threeSimdEmitExpr(g, f, n, w.a, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
                return;
            }
            let signed = n.words[w.a].ty == wasmty::i8_;
            threeSimdEmitExpr(g, f, n, w.a, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
            if w.b != 0 {
                threeSimdEmitExpr(g, f, n, w.b, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
            }
            match w.op {
                equal => { simdOp(g, SIMD_i8x16_eq); },
                not_equal => { simdOp(g, SIMD_i8x16_ne); },
                less => { simdOp(g, if signed { SIMD_i8x16_lt_s } else { SIMD_i8x16_lt_u }); },
                less_equal => { simdOp(g, if signed { SIMD_i8x16_le_s } else { SIMD_i8x16_le_u }); },
                greater => { simdOp(g, if signed { SIMD_i8x16_gt_s } else { SIMD_i8x16_gt_u }); },
                greater_equal => { simdOp(g, if signed { SIMD_i8x16_ge_s } else { SIMD_i8x16_ge_u }); },
                add => { simdOp(g, SIMD_i8x16_add); },
                sub => { simdOp(g, SIMD_i8x16_sub); },
                bit_and, and_ => { simdOp(g, SIMD_v128_and); },
                bit_or, or_ => { simdOp(g, SIMD_v128_or); },
                bit_xor => { simdOp(g, SIMD_v128_xor); },
                bit_not, not_ => { simdOp(g, SIMD_v128_not); },
                bit_andnot => { simdOp(g, SIMD_v128_andnot); },
                _ => { assert(false); },
            }
        },
        _ => { assert(false); },
    }
}

fn threeTrySimd(g: Generator&, f: Fn&, n: three::Net&, p: ThreePlan&,
                preloop: const bool[:], loop_uses: const u32[:],
                uses_read: const bool[:], outputs: const u32[:], result_count: i64,
                init_seed: const u32[:], top_guard: bool, failure_word: u32,
                need_bool_norm: bool, dry_run: bool = false) -> bool, Error {
    if wasm::memory64Enabled() || failure_word != 0 || p.streams.len != 1 || n.clock == 0 { return false, Error.none; }
    var stream = p.streams[0];
    let guest_view = stream.base == three::missing && tagOf(g, stream.source.ty) == wasmty::Tag.view &&
        viewMemKind(g, f, stream.source) == 0;
    let dry_base = dry_run && (tagOf(g, stream.source.ty) == wasmty::Tag.array ||
        (tagOf(g, stream.source.ty) == wasmty::Tag.view && viewMemKind(g, f, stream.source) <= 1));
    if (stream.base == three::missing && !guest_view && !dry_base) || stream.stride != 1 ||
        (stream.elem_ty != wasmty::u8_ && stream.elem_ty != wasmty::i8_) {
        return false, Error.none;
    }
    let count = n.words.len;
    let len_word = stream.length;

    // 1. Identify the loop clock: either `idx < len` (full scan) or an early-exit
    //    clock that implies `more_word = (idx < len)`.
    let more_word = threeFindLessLen(n, n.clock, len_word);
    if more_word == 0 || !threeBoolImplies(n, n.clock, more_word) { return false, Error.none; }
    var stop_pred: u32 = 0;
    var stop_inverted = false;
    if n.clock != more_word {
        let clk = n.words[n.clock];
        if clk.form == three::Form.choose && three::isLitZero(n, clk.b) && clk.c == more_word {
            stop_pred = clk.a;
        } else if clk.form == three::Form.operation && clk.op == core::Op.and_ {
            let other = if clk.a == more_word { clk.b } else if clk.b == more_word { clk.a } else { 0 };
            if other != 0 && n.words[other].form == three::Form.operation && n.words[other].op == core::Op.not_ {
                stop_pred = n.words[other].a;
            } else {
                stop_pred = n.clock;
                stop_inverted = true;
            }
        } else {
            stop_pred = n.clock;
            stop_inverted = true;
        }
    }
    let idx_reg = n.words[more_word].a;
    let zero_start = init_seed[idx_reg] == 0 || three::isLitZero(n, init_seed[idx_reg]);
    if !threeStepIncOnClock(n, n.words[idx_reg].a, idx_reg, n.clock) {
        return false, Error.none;
    }

    // 2. Classify every stream read offset `delta` in [-15, +15].
    var read_delta: i32[>..] = [];
    var hist_lag: i32[>..] = [];
    var hist_lag_wide: i32[>..] = [];
    var is_counter: bool[>..] = [];
    var counter_pred: u32[>..] = [];
    var counter_inv: bool[>..] = [];
    var latch_kind: u8[>..] = [];
    var latch_pred: u32[>..] = [];
    var latch_skip: u32[>..] = [];
    for _ in 0..count {
        read_delta.push(100);
        hist_lag.push(0);
        hist_lag_wide.push(0);
        is_counter.push(false);
        counter_pred.push(0);
        counter_inv.push(false);
        latch_kind.push(0);
        latch_pred.push(0);
        latch_skip.push(0);
    }
    var max_behind: i32 = 0;
    var max_ahead: i32 = 0;
    var uncond_zero_item: u32 = 0;
    var live_reads: u32 = 0;
    for read in p.reads[..] {
        if !n.words[read.item].live && (read.invalid == 0 || three::isLitZero(n, read.invalid)) { continue; }
        if read.stream != 0 { return false, Error.none; }
        let ok, delta = threeMatchIdxOffset(n, read.index, idx_reg);
        if !ok { return false, Error.none; }
        read_delta[read.item] = delta;
        if delta < 0 && -delta > max_behind { max_behind = -delta; }
        if delta > 0 && delta > max_ahead { max_ahead = delta; }
        if delta == 0 && read.valid == more_word {
            uncond_zero_item = read.item;
        }
        live_reads += 1;
    }
    if live_reads == 0 { return false, Error.none; }
    if guest_view && uncond_zero_item == 0 { return false, Error.none; }

    // 3. Classify all other live Form.past registers:
    //    Kind H = unconditional lag-k byte history chain from uncond_zero_item
    //             (including lag-1 zero-extended U8->U32/I32 history),
    //    Kind C = pure additive 0/1 counter (mux(pred, r + 1, r) or mux(pred, r, r + 1)),
    //    Kind L = pure monotonic boolean latch (OR-latch / AND-latch).
    var hist_count: u32 = 0;
    if uncond_zero_item != 0 {
        var progress = true;
        while progress {
            progress = false;
            for id in 1..count {
                let w .= n.words[id];
                if !w.live || w.form != three::Form.past || id as u32 == idx_reg || hist_lag[id] > 0 || hist_lag_wide[id] > 0 { continue; }
                let step_w = threeUnwrapUnderClock(n, w.a, n.clock);
                if w.ty == stream.elem_ty {
                    if step_w == uncond_zero_item {
                        hist_lag[id] = 1;
                        hist_count += 1;
                        if 1 > max_behind { max_behind = 1; }
                        progress = true;
                    } else if hist_lag[step_w] > 0 && hist_lag[step_w] < 15 {
                        let lag = hist_lag[step_w] + 1;
                        hist_lag[id] = lag;
                        hist_count += 1;
                        if lag > max_behind { max_behind = lag; }
                        progress = true;
                    }
                } else if stream.elem_ty == wasmty::u8_ && (w.ty == wasmty::u32_ || w.ty == wasmty::i32_) {
                    let sw .= n.words[step_w];
                    if sw.form == three::Form.operation && sw.op == core::Op.numeric_convert && sw.a == uncond_zero_item {
                        hist_lag_wide[id] = 1;
                        hist_count += 1;
                        if 1 > max_behind { max_behind = 1; }
                        progress = true;
                    }
                }
            }
        }
    }

    var counter_count: u32 = 0;
    var latch_count: u32 = 0;
    for id in 1..count {
        let w .= n.words[id];
        if !w.live || w.form != three::Form.past || id as u32 == idx_reg || hist_lag[id] > 0 || hist_lag_wide[id] > 0 { continue; }
        let nxt_id = threeUnwrapUnderClock(n, w.a, n.clock);
        let nxt = n.words[nxt_id];
        if w.ty == wasmty::boolean {
            // Match monotonic OR-latch (`flag := self or pred`, `if !skip and pred: flag := true`)
            // or AND-latch (`if pred: flag := false`).
            if nxt.form == three::Form.operation && nxt.op == core::Op.or_ {
                if nxt.a == id as u32 { latch_kind[id] = 1; latch_pred[id] = nxt.b; latch_count += 1; continue; }
                if nxt.b == id as u32 { latch_kind[id] = 1; latch_pred[id] = nxt.a; latch_count += 1; continue; }
            } else if nxt.form == three::Form.choose && nxt.c == id as u32 && three::isLitOne(n, nxt.b) {
                latch_kind[id] = 1; latch_pred[id] = nxt.a; latch_count += 1; continue;
            } else if nxt.form == three::Form.choose && nxt.c == id as u32 && three::isLitZero(n, nxt.b) {
                latch_kind[id] = 2; latch_pred[id] = nxt.a; latch_count += 1; continue;
            } else if nxt.form == three::Form.choose && nxt.b == id as u32 {
                if three::isLitOne(n, nxt.c) {
                    latch_kind[id] = 1; latch_pred[id] = p.yes; latch_skip[id] = nxt.a; latch_count += 1; continue;
                }
                if three::isLitZero(n, nxt.c) {
                    latch_kind[id] = 2; latch_pred[id] = p.yes; latch_skip[id] = nxt.a; latch_count += 1; continue;
                }
                let inner = n.words[nxt.c];
                if inner.form == three::Form.operation && inner.op == core::Op.or_ {
                    if inner.a == id as u32 {
                        latch_kind[id] = 1; latch_pred[id] = inner.b; latch_skip[id] = nxt.a; latch_count += 1; continue;
                    }
                    if inner.b == id as u32 {
                        latch_kind[id] = 1; latch_pred[id] = inner.a; latch_skip[id] = nxt.a; latch_count += 1; continue;
                    }
                } else if inner.form == three::Form.choose && inner.c == id as u32 && three::isLitOne(n, inner.b) {
                    latch_kind[id] = 1; latch_pred[id] = inner.a; latch_skip[id] = nxt.a; latch_count += 1; continue;
                } else if inner.form == three::Form.choose && inner.c == id as u32 && three::isLitZero(n, inner.b) {
                    latch_kind[id] = 2; latch_pred[id] = inner.a; latch_skip[id] = nxt.a; latch_count += 1; continue;
                }
            }
            return false, Error.none;
        }
        if !threeIsFullWordInt(w.ty) { return false, Error.none; }
        if nxt.form != three::Form.choose { return false, Error.none; }
        let wb = n.words[nxt.b];
        let wc = n.words[nxt.c];
        if nxt.c == id as u32 && wb.form == three::Form.operation && wb.op == core::Op.add &&
            wb.a == id as u32 && three::isLitOne(n, wb.b) {
            is_counter[id] = true;
            counter_pred[id] = nxt.a;
            counter_inv[id] = false;
            counter_count += 1;
        } else if nxt.b == id as u32 && wc.form == three::Form.operation && wc.op == core::Op.add &&
            wc.a == id as u32 && three::isLitOne(n, wc.b) {
            is_counter[id] = true;
            counter_pred[id] = nxt.a;
            counter_inv[id] = true;
            counter_count += 1;
        } else {
            return false, Error.none;
        }
    }

    // 4. Verify ThreeSink payload is `idx + const_offset` (if present, U32 positions only).
    var sink_offset: i32 = 0;
    if p.sink.port != 0 {
        if g.types.node(p.sink.ty).a != wasmty::u32_ { return false, Error.none; }
        let ok, off = threeMatchIdxOffset(n, p.sink.payload, idx_reg);
        if !ok || off < 0 { return false, Error.none; }
        sink_offset = off;
    }

    // Must actually have at least one SIMD-observed output (counter, latch, sink, or early-exit).
    if counter_count == 0 && latch_count == 0 && p.sink.port == 0 && stop_pred == 0 { return false, Error.none; }

    // 5. Prove all read.invalid traps are FALSE in the interior window [max_behind .. len - max_ahead).
    var interior: u8[>..] = [];
    threeEvalInterior(n, idx_reg, len_word, max_behind, max_ahead, hist_lag_wide[..], interior);
    for read in p.reads[..] {
        if read.invalid != 0 && interior[read.invalid] != 0 { return false, Error.none; }
    }

    // 6. Check that every observer predicate is 100% vectorizable into i8x16 SIMD.
    var used_deltas: bool[31] = [false; 31];
    var simd_uses: u32[>..] = [];
    var checked: u8[>..] = [];
    for _ in 0..count { simd_uses.push(0); checked.push(0); }
    if stop_pred != 0 {
        if !threeSimdCheckExpr(n, stop_pred, preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], used_deltas, simd_uses, checked, 0) {
            return false, Error.none;
        }
    }
    for id in 1..count {
        if is_counter[id] {
            if !threeSimdCheckExpr(n, counter_pred[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], used_deltas, simd_uses, checked, 0) {
                return false, Error.none;
            }
        }
        if latch_kind[id] != 0 {
            if !threeSimdCheckExpr(n, latch_pred[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], used_deltas, simd_uses, checked, 0) {
                return false, Error.none;
            }
            if latch_skip[id] != 0 &&
                !threeSimdCheckExpr(n, latch_skip[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], used_deltas, simd_uses, checked, 0) {
                return false, Error.none;
            }
        }
    }
    if p.sink.port != 0 {
        if !threeSimdCheckExpr(n, p.sink.present, preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], used_deltas, simd_uses, checked, 0) {
            return false, Error.none;
        }
    }

    // Direct exit skips the scalar epilogue on stop_hits != 0 when all outputs
    // are past registers or preloop values (no ThreeRead.item / break-mutated mux / sink).
    if dry_run { return true, Error.none; }
    var all_outs_past_or_preloop = true;
    for out in outputs[..result_count] {
        if out < count && n.words[out].form != three::Form.past && !preloop[out] {
            all_outs_past_or_preloop = false;
            break;
        }
    }
    let direct_exit = stop_pred != 0 && p.sink.port == 0 && all_outs_past_or_preloop;

    // 7. Emit Prologue -> SIMD 16-byte Main Loop -> History Restore -> Scalar Epilogue!
    // For non-zero-start early-exit scans (e.g. token whitespace), peel 2 scalar ticks
    // before hoisting v128 splats so 0–1-byte runs exit without vector setup overhead.
    p.vectorized = true;
    let idx_loc = n.words[idx_reg].local;
    let len_loc = n.words[len_word].a;
    let pro_ticks: i32 = if !zero_start && stop_pred != 0 && max_behind < 2 { 2 } else { max_behind };
    let min_len = (pro_ticks + max_ahead + 16) as u32;
    let all_done = open(g, f, OP_block);
    var body_locals: u32[>..] = [];

    // Guard: len >= pro_ticks + max_ahead + 16 (and if !zero_start, idx <= len - min_len).
    lget(g, len_loc);
    i32Const(g, min_len);
    op(g, OP_i32_ge_u);
    let has_simd = open(g, f, OP_if_);

    let simd_limit = local32(g, f);
    lget(g, len_loc);
    i32Const(g, (max_ahead + 16) as u32);
    op(g, OP_i32_sub);
    lset(g, simd_limit);

    var has_rem: u32 = 0;
    if !zero_start {
        lget(g, idx_loc);
        lget(g, len_loc);
        i32Const(g, min_len);
        op(g, OP_i32_sub);
        op(g, OP_i32_le_u);
        has_rem = open(g, f, OP_if_);
    }

    if guest_view {
        stream.base = ensureCheckedGuestView(g, f, stream.source, 1, stream.site);
        stream.mem_idx = 0;
        p.streams[0].base = stream.base;
        p.streams[0].mem_idx = 0;
    }

    // 7a. Scalar prologue for first `pro_ticks` bytes from entry `idx_loc`.
    if pro_ticks > 0 {
        let pro_end = local32(g, f);
        if zero_start {
            i32Const(g, pro_ticks as u32);
        } else {
            lget(g, idx_loc);
            i32Const(g, pro_ticks as u32);
            op(g, OP_i32_add);
        }
        lset(g, pro_end);
        let pro_done = open(g, f, OP_block);
        let pro_again = open(g, f, OP_loop);
        lget(g, idx_loc);
        lget(g, pro_end);
        op(g, OP_i32_ge_u);
        br(g, f, OP_br_if, pro_done);
        let kt = if stop_pred == 0 && top_guard { n.clock } else { 0 };
        let perr = threeEmitLoopStep(g, f, n, p, preloop, loop_uses, kt, 0, need_bool_norm, body_locals);
        if perr != Error.none { return true, perr; }
        if stop_pred != 0 {
            threeWord(g, f, n, n.clock, 0, need_bool_norm);
            op(g, OP_i32_eqz);
            br(g, f, OP_br_if, all_done);
        }
        threeAdvancePast(g, f, n, kt, need_bool_norm);
        threeClearBodyLocals(n, body_locals);
        br(g, f, OP_br, pro_again);
        close(g, f);
        close(g, f);
    }

    // 7b. Hoist constant / preloop v128 splats before the SIMD main loop.
    var vlocals: u32[>..] = [];
    var vmasks: u32[>..] = [];
    for _ in 0..count { vlocals.push(three::missing); vmasks.push(three::missing); }
    for id in 1..count {
        if preloop[id] && simd_uses[id] > 0 && checked[id] == 1 &&
            !(n.words[id].ty == wasmty::boolean && interior[id] < 2) {
            let vloc = local(g, f, VT_v128);
            if n.words[id].ty == wasmty::boolean {
                i32Const(g, 0);
                threeWord(g, f, n, id as u32, 0, false);
                i32Const(g, 0);
                op(g, OP_i32_ne);
                op(g, OP_i32_sub);
            } else {
                threeWord(g, f, n, id as u32, 0, false);
            }
            simdOp(g, SIMD_i8x16_splat);
            lset(g, vloc);
            vlocals[id] = vloc;
        } else if preloop[id] && simd_uses[id] > 0 && checked[id] != 1 &&
            (n.words[id].ty == wasmty::u32_ || n.words[id].ty == wasmty::i32_) {
            // Hoist narrow-eq splat + in-byte-range mask for `ch == quote`.
            let q_loc = local32(g, f);
            let vloc = local(g, f, VT_v128);
            threeWord(g, f, n, id as u32, 0, false);
            ltee(g, q_loc);
            simdOp(g, SIMD_i8x16_splat);
            lset(g, vloc);
            vlocals[id] = vloc;
            let mloc = local(g, f, VT_v128);
            i32Const(g, 0);
            lget(g, q_loc);
            i32Const(g, 256);
            op(g, OP_i32_lt_u);
            op(g, OP_i32_sub);
            simdOp(g, SIMD_i8x16_splat);
            lset(g, mloc);
            vmasks[id] = mloc;
        }
    }
    var chunk_locs: u32[31] = [three::missing; 31];
    for slot in 0..31 {
        if used_deltas[slot] { chunk_locs[slot] = local(g, f, VT_v128); }
    }
    // Allocate v128 locals for shared interior vector subexpressions (uses > 1).
    for id in 1..count {
        if checked[id] == 1 && vlocals[id] == three::missing && !preloop[id] &&
            read_delta[id] == 100 && hist_lag[id] == 0 && simd_uses[id] > 1 &&
            !(n.words[id].ty == wasmty::boolean && interior[id] < 2) {
            vlocals[id] = local(g, f, VT_v128);
        }
    }

    // 7c. SIMD main loop:
    //     ptr_loc points to `stream.base + idx - max_behind`, so `v128.load(offset = delta + max_behind)`
    //     reads `stream[idx + delta]` with zero underflow (after prologue idx >= max_behind).
    let ptr_loc = local32(g, f);
    if !zero_start {
        if stream.zero_base {
            lget(g, idx_loc);
            if max_behind > 0 { i32Const(g, max_behind as u32); op(g, OP_i32_sub); }
        } else {
            lget(g, stream.base);
            lget(g, idx_loc);
            if max_behind > 0 { i32Const(g, max_behind as u32); op(g, OP_i32_sub); }
            op(g, OP_i32_add);
        }
    } else {
        if stream.zero_base { i32Const(g, 0); } else { lget(g, stream.base); }
    }
    lset(g, ptr_loc);

    let hits_loc = local32(g, f);
    let simd_done = open(g, f, OP_block);
    let simd_again = open(g, f, OP_loop);
    lget(g, idx_loc);
    lget(g, simd_limit);
    op(g, OP_i32_gt_u);
    br(g, f, OP_br_if, simd_done);

    // Load each distinct byte offset chunk once per 16-byte iteration.
    for slot in 0..31 {
        if !used_deltas[slot] { continue; }
        let delta = (slot as i32) - 15;
        let off = (delta + max_behind) as u32;
        lget(g, ptr_loc);
        simdMemOpMem(g, SIMD_v128_load, 0, off, stream.mem_idx);
        lset(g, chunk_locs[slot]);
    }
    // Materialize shared vector subexpressions in topological order.
    for id in 1..count {
        if checked[id] == 1 && vlocals[id] != three::missing && !preloop[id] &&
            read_delta[id] == 100 && hist_lag[id] == 0 {
            let saved = vlocals[id];
            vlocals[id] = three::missing;
            threeSimdEmitExpr(g, f, n, id as u32, preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
            lset(g, saved);
            vlocals[id] = saved;
        }
    }
    // Early-exit search check (before updating counters/latches/sink on full block).
    if stop_pred != 0 {
        threeSimdEmitExpr(g, f, n, stop_pred, preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
        if stop_inverted { simdOp(g, SIMD_v128_not); }
        simdOp(g, SIMD_i8x16_bitmask);
        ltee(g, hits_loc);
        let hit_if = open(g, f, OP_if_);
        if direct_exit {
            if counter_count > 0 || latch_count > 0 {
                // Skip prefix updates when lane 0 stops immediately (hits & 1 != 0).
                lget(g, hits_loc);
                i32Const(g, 1);
                op(g, OP_i32_and);
                op(g, OP_i32_eqz);
                let has_pref = open(g, f, OP_if_);
                // Prefix mask of lanes strictly before ctz(hits_loc): (hits & -hits) - 1.
                let pref_loc = local32(g, f);
                lget(g, hits_loc);
                i32Const(g, 0);
                lget(g, hits_loc);
                op(g, OP_i32_sub);
                op(g, OP_i32_and);
                i32Const(g, 1);
                op(g, OP_i32_sub);
                lset(g, pref_loc);
                for id in 1..count {
                    if is_counter[id] {
                        threeSimdEmitExpr(g, f, n, counter_pred[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
                        if counter_inv[id] { simdOp(g, SIMD_v128_not); }
                        simdOp(g, SIMD_i8x16_bitmask);
                        lget(g, pref_loc);
                        op(g, OP_i32_and);
                        op(g, OP_i32_popcnt);
                        let c_loc = n.words[id].local;
                        if three::isWide(n.words[id].ty) {
                            op(g, OP_i64_extend_i32_u); lget(g, c_loc); op(g, OP_i64_add);
                        } else {
                            lget(g, c_loc); op(g, OP_i32_add);
                        }
                        lset(g, c_loc);
                    }
                    if latch_kind[id] != 0 {
                        if latch_pred[id] == p.yes && latch_skip[id] != 0 {
                            threeSimdEmitExpr(g, f, n, latch_skip[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
                            simdOp(g, SIMD_v128_not);
                        } else {
                            threeSimdEmitExpr(g, f, n, latch_pred[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
                            if latch_skip[id] != 0 {
                                threeSimdEmitExpr(g, f, n, latch_skip[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
                                simdOp(g, SIMD_v128_andnot);
                            }
                        }
                        simdOp(g, SIMD_i8x16_bitmask);
                        lget(g, pref_loc);
                        op(g, OP_i32_and);
                        let f_loc = n.words[id].local;
                        if latch_kind[id] == 1 {
                            i32Const(g, 0); op(g, OP_i32_ne);
                            lget(g, f_loc); op(g, OP_i32_or);
                        } else {
                            op(g, OP_i32_eqz);
                            lget(g, f_loc); op(g, OP_i32_and);
                        }
                        lset(g, f_loc);
                    }
                }
                popCheckedArraysAt(f, has_pref);
                close(g, f);
            }
            lget(g, idx_loc);
            lget(g, hits_loc);
            op(g, OP_i32_ctz);
            op(g, OP_i32_add);
            lset(g, idx_loc);
            if hist_count > 0 {
                for id in 1..count {
                    let lag = if hist_lag[id] > 0 { hist_lag[id] } else { hist_lag_wide[id] };
                    if lag <= 0 { continue; }
                    let load_idx = local32(g, f);
                    lget(g, idx_loc);
                    i32Const(g, lag as u32);
                    op(g, OP_i32_sub);
                    lset(g, load_idx);
                    threeEmitFastLoad(g, stream, load_idx);
                    lset(g, n.words[id].local);
                }
            }
            br(g, f, OP_br, all_done);
        } else {
            if counter_count == 0 && latch_count == 0 && p.sink.port == 0 {
                lget(g, idx_loc);
                lget(g, hits_loc);
                op(g, OP_i32_ctz);
                op(g, OP_i32_add);
                lset(g, idx_loc);
            }
            br(g, f, OP_br, simd_done);
        }
        popCheckedArraysAt(f, hit_if);
        close(g, f);
    }
    // Update Kind-C additive counters via i8x16.bitmask + i32.popcnt.
    for id in 1..count {
        if !is_counter[id] { continue; }
        threeSimdEmitExpr(g, f, n, counter_pred[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
        if counter_inv[id] { simdOp(g, SIMD_v128_not); }
        simdOp(g, SIMD_i8x16_bitmask);
        op(g, OP_i32_popcnt);
        let c_loc = n.words[id].local;
        if three::isWide(n.words[id].ty) {
            op(g, OP_i64_extend_i32_u);
            lget(g, c_loc);
            op(g, OP_i64_add);
        } else {
            lget(g, c_loc);
            op(g, OP_i32_add);
        }
        lset(g, c_loc);
    }
    // Update Kind-L monotonic boolean latches (branchless).
    for id in 1..count {
        if latch_kind[id] == 0 { continue; }
        if latch_pred[id] == p.yes && latch_skip[id] != 0 {
            threeSimdEmitExpr(g, f, n, latch_skip[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
            simdOp(g, SIMD_v128_not);
        } else {
            threeSimdEmitExpr(g, f, n, latch_pred[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
            if latch_skip[id] != 0 {
                threeSimdEmitExpr(g, f, n, latch_skip[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
                simdOp(g, SIMD_v128_andnot);
            }
        }
        simdOp(g, SIMD_i8x16_bitmask);
        let f_loc = n.words[id].local;
        if latch_kind[id] == 1 {
            i32Const(g, 0); op(g, OP_i32_ne);
            lget(g, f_loc); op(g, OP_i32_or);
        } else {
            op(g, OP_i32_eqz);
            lget(g, f_loc); op(g, OP_i32_and);
        }
        lset(g, f_loc);
    }
    // Drain ThreeSink conditional position pushes via bitmask + ctz loop.
    if p.sink.port != 0 {
        threeSimdEmitExpr(g, f, n, p.sink.present, preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
        simdOp(g, SIMD_i8x16_bitmask);
        ltee(g, hits_loc);
        let has_hit = open(g, f, OP_if_);
        let val_loc = local32(g, f);
        let drain_loop = open(g, f, OP_loop);
        lget(g, idx_loc);
        lget(g, hits_loc);
        op(g, OP_i32_ctz);
        op(g, OP_i32_add);
        if sink_offset != 0 {
            i32Const(g, sink_offset as u32);
            op(g, OP_i32_add);
        }
        lset(g, val_loc);
        let _, perr = emitStoragePushVal(g, f, p.sink.handle, valOf1(g, wasmty::u32_, val_loc), p.sink.stmt, true);
        if perr != Error.none { return true, perr; }
        lget(g, hits_loc);
        lget(g, hits_loc);
        i32Const(g, 1);
        op(g, OP_i32_sub);
        op(g, OP_i32_and);
        ltee(g, hits_loc);
        br(g, f, OP_br_if, drain_loop);
        close(g, f);
        popCheckedArraysAt(f, has_hit);
        close(g, f);
    }

    lget(g, idx_loc); i32Const(g, 16); op(g, OP_i32_add); lset(g, idx_loc);
    lget(g, ptr_loc); i32Const(g, 16); op(g, OP_i32_add); lset(g, ptr_loc);
    br(g, f, OP_br, simd_again);
    close(g, f);
    close(g, f);

    // 7d. Restore Kind-H lag-k byte history registers from memory at `idx - lag`
    //     (guaranteed valid: idx >= max_behind >= lag).
    for id in 1..count {
        let lag = if hist_lag[id] > 0 { hist_lag[id] } else { hist_lag_wide[id] };
        if lag <= 0 { continue; }
        let load_idx = local32(g, f);
        lget(g, idx_loc);
        i32Const(g, lag as u32);
        op(g, OP_i32_sub);
        lset(g, load_idx);
        threeEmitFastLoad(g, stream, load_idx);
        lset(g, n.words[id].local);
    }

    if !zero_start {
        popCheckedArraysAt(f, has_rem);
        close(g, f);
    }
    popCheckedArraysAt(f, has_simd);
    close(g, f);
    if guest_view {
        p.streams[0].base = three::missing;
    }

    // 7e. Exact scalar epilogue handles the remaining bytes (and all short inputs).
    let serr = threeEmitCheckedLoop(g, f, n, p, preloop, loop_uses, top_guard, 0, need_bool_norm, 0, 0);
    if serr != Error.none { return true, serr; }
    close(g, f);
    return true, Error.none;
}

// Pure loop preparation: direct root-clock seed init, duplicate past register merging,
// and liveness / preloop / loop-use classification (emits no Wasm).
fn threePrepLoop(n: three::Net&, p: ThreePlan&, outputs: u32[>..]&,
                 preloop: bool[>..]&, uses_read: bool[>..]&,
                 alias: u32[>..]&, init_seed: u32[>..]&,
                 loop_uses: u32[>..]&, total_uses: u32[>..]&,
                 loop_live: bool[>..]&) {
    let count = n.words.len;
    var is_read: bool[>..] = [];
    var reg_uses: u32[>..] = [];
    preloop.resize(0);
    uses_read.resize(0);
    alias.resize(0);
    init_seed.resize(0);
    loop_uses.resize(0);
    total_uses.resize(0);
    loop_live.resize(0);
    for id in 0..count {
        is_read.push(false);
        preloop.push(false);
        uses_read.push(false);
        alias.push(id as u32);
        init_seed.push(0);
        reg_uses.push(0);
        loop_uses.push(0);
        total_uses.push(0);
        loop_live.push(false);
    }
    for read in p.reads[..] {
        if read.item < count { is_read[read.item] = true; }
    }
    // Classify preloop (loop-invariant) and read-dependent words.
    for id in 1..count {
        let w .= n.words[id];
        match w.form {
            literal => { preloop[id] = true; },
            input => {
                preloop[id] = !is_read[id];
                uses_read[id] = is_read[id];
            },
            choose => {
                preloop[id] = preloop[w.a] && preloop[w.b] && preloop[w.c];
                uses_read[id] = uses_read[w.a] || uses_read[w.b] || uses_read[w.c];
            },
            operation => {
                preloop[id] = preloop[w.a] && (w.b == 0 || preloop[w.b]);
                uses_read[id] = uses_read[w.a] || (w.b != 0 && uses_read[w.b]);
            },
            _ => {},
        }
    }
    // Direct seed initialization for root-clock past(1) ready muxes.
    if n.clock != 0 && n.ready != 0 && n.ready < count &&
        n.words[n.ready].form == three::Form.past &&
        three::isLitOne(n, n.words[n.ready].a) {
        for id in 1..count {
            let w .= n.words[id];
            if !w.live { continue; }
            match w.form {
                choose => { reg_uses[w.a] += 1; reg_uses[w.b] += 1; reg_uses[w.c] += 1; },
                operation => { reg_uses[w.a] += 1; if w.b != 0 { reg_uses[w.b] += 1; } },
                past => { reg_uses[w.a] += 1; },
                _ => {},
            }
        }
        for out in outputs[..] { if out < count { reg_uses[out] += 1; } }
        if n.clock < count { reg_uses[n.clock] += 1; }
        if n.failure != 0 && n.failure < count { reg_uses[n.failure] += 1; }
        for id in 1..count {
            let w .= n.words[id];
            if !w.live || w.form != three::Form.choose || w.a != n.ready { continue; }
            let reg = w.b;
            let seed = w.c;
            if reg < count && n.words[reg].form == three::Form.past &&
                preloop[seed] && reg_uses[reg] == 1 && init_seed[reg] == 0 {
                init_seed[reg] = seed;
                alias[id] = reg;
            }
        }
    }
    // Rewrite operands through direct-seed aliases first, then merge duplicate past registers.
    for id in 1..count {
        let w .= n.words[id];
        match w.form {
            choose => {
                w.a = threeResolveAlias(alias[..], w.a);
                w.b = threeResolveAlias(alias[..], w.b);
                w.c = threeResolveAlias(alias[..], w.c);
            },
            operation => {
                w.a = threeResolveAlias(alias[..], w.a);
                if w.b != 0 { w.b = threeResolveAlias(alias[..], w.b); }
            },
            past => {
                w.a = threeResolveAlias(alias[..], w.a);
            },
            _ => {},
        }
    }
    // Merge identical live past registers (same type, same seed, structurally identical step).
    if n.clock != 0 {
        for r2 in 2..count {
            if !n.words[r2].live || n.words[r2].form != three::Form.past || alias[r2] != r2 as u32 { continue; }
            for r1 in 1..r2 {
                if !n.words[r1].live || n.words[r1].form != three::Form.past || alias[r1] != r1 as u32 { continue; }
                if n.words[r1].ty != n.words[r2].ty { continue; }
                let s1 = init_seed[r1];
                let s2 = init_seed[r2];
                let same_seed = s1 == s2 || (s1 == 0 && three::isLitZero(n, s2)) || (s2 == 0 && three::isLitZero(n, s1));
                if !same_seed { continue; }
                if threeSameUnderReg(n, n.words[r1].a, n.words[r2].a, r1 as u32, r2 as u32, 0) {
                    alias[r2] = r1 as u32;
                    break;
                }
            }
        }
        for id in 1..count {
            let w .= n.words[id];
            match w.form {
                choose => {
                    w.a = threeResolveAlias(alias[..], w.a);
                    w.b = threeResolveAlias(alias[..], w.b);
                    w.c = threeResolveAlias(alias[..], w.c);
                },
                operation => {
                    w.a = threeResolveAlias(alias[..], w.a);
                    if w.b != 0 { w.b = threeResolveAlias(alias[..], w.b); }
                },
                past => {
                    w.a = threeResolveAlias(alias[..], w.a);
                },
                _ => {},
            }
        }
    }
    n.clock = threeResolveAlias(alias[..], n.clock);
    if n.failure != 0 { n.failure = threeResolveAlias(alias[..], n.failure); }
    for &read in p.reads[..] {
        read.index = threeResolveAlias(alias[..], read.index);
        read.valid = threeResolveAlias(alias[..], read.valid);
        if read.invalid != 0 { read.invalid = threeResolveAlias(alias[..], read.invalid); }
    }
    if p.sink.port != 0 {
        p.sink.present = threeResolveAlias(alias[..], p.sink.present);
        p.sink.payload = threeResolveAlias(alias[..], p.sink.payload);
    }
    for &out in outputs[..] { out = threeResolveAlias(alias[..], out); }

    // Recompute live sets and separate loop-body vs total uses after aliasing.
    for id in 0..count {
        n.words[id].live = false;
        n.words[id].uses = 0;
    }
    var pending: u32[>..] = [];
    for out in outputs[..] { if out != 0 { pending.push(out); } }
    if n.clock != 0 { pending.push(n.clock); }
    if n.failure != 0 { pending.push(n.failure); }
    while pending.len > 0 {
        let id = pending[pending.len - 1];
        pending.pop();
        total_uses[id] += 1;
        let w .= n.words[id];
        if w.live { continue; }
        w.live = true;
        match w.form {
            choose => { pending.push(w.a); pending.push(w.b); pending.push(w.c); },
            operation => { pending.push(w.a); if w.b != 0 { pending.push(w.b); } },
            past => {
                pending.push(w.a);
                if init_seed[id] != 0 { pending.push(init_seed[id]); }
            },
            _ => {},
        }
    }
    if n.clock != 0 {
        pending.push(n.clock);
        if n.failure != 0 { pending.push(n.failure); }
        for read in p.reads[..] {
            if n.words[read.item].live {
                pending.push(read.index);
                pending.push(read.valid);
            }
            if read.invalid != 0 && !three::isLitZero(n, read.invalid) { pending.push(read.invalid); }
        }
        if p.sink.port != 0 {
            pending.push(p.sink.present);
            pending.push(p.sink.payload);
        }
        for id in 1..count {
            if n.words[id].live && n.words[id].form == three::Form.past { pending.push(n.words[id].a); }
        }
        while pending.len > 0 {
            let id = pending[pending.len - 1];
            pending.pop();
            loop_uses[id] += 1;
            if loop_live[id] { continue; }
            loop_live[id] = true;
            let w .= n.words[id];
            match w.form {
                choose => { pending.push(w.a); pending.push(w.b); pending.push(w.c); },
                operation => { pending.push(w.a); if w.b != 0 { pending.push(w.b); } },
                _ => {},
            }
        }
    } else {
        for id in 1..count { loop_uses[id] = total_uses[id]; }
    }
    for id in 1..count { n.words[id].uses = total_uses[id]; }
}

// Pure profitability check for default `--squid-three` loops (emits no Wasm).
// Accepts loops that trigger SIMD, SIMD32, algebraic/O(1) collapse, 4x register unroll,
// or small branchless register loops; declines control-heavy / unvectorized stream loops
// so the ordinary short-circuiting backend emits them without eager-branch penalties.
fn threeLoopIsProfitable(g: Generator&, f: Fn&, n: three::Net&, p: ThreePlan&,
                         outputs: const u32[:], result_count: i64,
                         preloop: const bool[:], uses_read: const bool[:],
                         init_seed: const u32[:], loop_uses: const u32[:],
                         loop_live: const bool[:]) -> bool {
    let count = n.words.len;
    var failure_word = n.failure;
    if failure_word != 0 && preloop[failure_word] { failure_word = 0; }
    var live_past_count: u32 = 0;
    var only_past: u32 = 0;
    for id in 1..count {
        if n.words[id].live && n.words[id].form == three::Form.past {
            live_past_count += 1;
            only_past = id as u32;
        }
    }
    var has_live_read = false;
    for read in p.reads[..] {
        if n.words[read.item].live || (read.invalid != 0 && !three::isLitZero(n, read.invalid)) {
            has_live_read = true;
            break;
        }
    }
    // 1. O(1) pure counting loop collapse.
    if live_past_count == 1 && !has_live_read && p.sink.port == 0 && failure_word == 0 {
        let idx = only_past;
        let step_w = n.words[n.words[idx].a];
        let clk_w = n.words[n.clock];
        if n.words[idx].ty == wasmty::u32_ &&
            step_w.form == three::Form.operation && step_w.op == core::Op.add &&
            step_w.a == idx && three::isLitOne(n, step_w.b) &&
            clk_w.form == three::Form.operation && clk_w.op == core::Op.less &&
            clk_w.a == idx && preloop[clk_w.b] {
            return true;
        }
    }
    var top_guard = !uses_read[n.clock];
    if top_guard {
        for read in p.reads[..] {
            if n.words[read.item].live && !threeImpliesClock(n, read.valid, n.clock) { top_guard = false; break; }
            if read.invalid != 0 && !three::isLitZero(n, read.invalid) && !threeImpliesClock(n, read.invalid, n.clock) {
                top_guard = false;
                break;
            }
        }
    }
    if top_guard && p.sink.port != 0 && !threeImpliesClock(n, p.sink.present, n.clock) { top_guard = false; }
    if top_guard && failure_word != 0 && !threeImpliesClock(n, failure_word, n.clock) { top_guard = false; }
    if top_guard {
        for out in outputs[..result_count] {
            if out < count && uses_read[out] { top_guard = false; break; }
        }
    }
    // 2. O(log n) algebraic powering.
    if threeTryAlgebraic(g, f, n, p, preloop, top_guard, has_live_read, failure_word, false, true) {
        return true;
    }
    // 3. v128 byte-stream SIMD or 4-lane i32x4 SIMD (directly or after preloop failure split).
    if failure_word == 0 {
        let ok_simd, _ = threeTrySimd(g, f, n, p, preloop, loop_uses, uses_read, outputs, result_count, init_seed, top_guard, 0, false, true);
        if ok_simd { return true; }
        let ok_simd32, _ = threeTrySimd32(g, f, n, p, preloop, loop_uses, top_guard, 0, false, true);
        if ok_simd32 { return true; }
    } else if n.words[failure_word].form == three::Form.operation &&
        n.words[failure_word].op == core::Op.and_ &&
        (preloop[n.words[failure_word].a] || preloop[n.words[failure_word].b]) {
        let ok_simd32, _ = threeTrySimd32(g, f, n, p, preloop, loop_uses, top_guard, 0, false, true);
        if ok_simd32 { return true; }
    }
    // 4. 4x register-only counted loop unroll (must be a top-guarded counted loop with no reads).
    if top_guard && !has_live_read && p.reads.len == 0 {
        let clk_w = n.words[n.clock];
        if clk_w.form == three::Form.operation && clk_w.op == core::Op.less &&
            n.words[clk_w.a].form == three::Form.past && n.words[clk_w.a].ty == wasmty::u32_ &&
            preloop[clk_w.b] {
            let idx = clk_w.a;
            let step_w = n.words[n.words[idx].a];
            var body_ops: u32 = 0;
            for id in 1..count {
                if loop_live[id] && !preloop[id] &&
                    (n.words[id].form == three::Form.operation || n.words[id].form == three::Form.choose) {
                    body_ops += 1;
                }
            }
            if step_w.form == three::Form.operation && step_w.op == core::Op.add &&
                step_w.a == idx && three::isLitOne(n, step_w.b) && body_ops <= 24 {
                return true;
            }
        }
    }
    return false;
}

fn threeEmitWords(g: Generator&, f: Fn&, n: three::Net&, p: ThreePlan&, outputs: u32[>..]&, result_count: i64, need_bool_norm: bool,
                  preloop_in: bool[>..]&, uses_read_in: bool[>..]&, alias_in: u32[>..]&,
                  init_seed_in: u32[>..]&, loop_uses_in: u32[>..]&, total_uses_in: u32[>..]&,
                  loop_live_in: bool[>..]&) -> Error {
    let count = n.words.len;
    // Fast zero-allocation path for straight-line (non-loop) graphs and regions.
    if n.clock == 0 {
        var cursor: i64 = 0;
        for id in 1..count {
            if cursor < p.reads.len && id == p.reads[cursor].item {
                let err = threeSample(g, f, n, p.streams[p.reads[cursor].stream], p.reads[cursor], 0, need_bool_norm);
                if err != Error.none { return err; }
                cursor += 1;
            }
            let v = n.words[id];
            if v.uses > 1 && (v.form == three::Form.choose || v.form == three::Form.operation) {
                threeWord(g, f, n, id as u32, 0, need_bool_norm);
                let dst = threeLocalSlot(g, f, v.ty);
                lset(g, dst);
                n.words[id].local = dst;
            }
        }
        let err = threePublish(g, f, n, p.sink, 0, need_bool_norm);
        if err != Error.none { return err; }
        if n.failure != 0 { threeWord(g, f, n, n.failure, 0, need_bool_norm); trap(g, f); }
        return Error.none;
    }
    if preloop_in.len != count {
        threePrepLoop(n, p, outputs, preloop_in, uses_read_in, alias_in, init_seed_in, loop_uses_in, total_uses_in, loop_live_in);
    }
    let preloop = preloop_in[..];
    let uses_read = uses_read_in[..];
    let alias = alias_in[..];
    let init_seed = init_seed_in[..];
    let loop_uses = loop_uses_in[..];
    let total_uses = total_uses_in[..];
    let loop_live = loop_live_in[..];

    // Hoist multi-use preloop expressions (and preloop expressions used inside a loop) before OP_loop.
    for id in 1..count {
        let w = n.words[id];
        if !w.live || !preloop[id] { continue; }
        if (w.form == three::Form.choose || w.form == three::Form.operation) &&
            (total_uses[id] > 1 || (n.clock != 0 && loop_uses[id] > 0)) {
            threeWord(g, f, n, id as u32, 0, need_bool_norm);
            let dst = threeLocalSlot(g, f, w.ty);
            lset(g, dst);
            n.words[id].local = dst;
        }
    }
    // Initialize live past registers directly to their preloop seeds!
    for id in 1..count {
        let w .= n.words[id];
        if w.live && w.form == three::Form.past {
            w.local = threeLocalSlot(g, f, w.ty);
            if init_seed[id] != 0 { threeWord(g, f, n, init_seed[id], 0, need_bool_norm); }
            else if three::isWide(w.ty) { i64Const(g, 0); }
            else { i32Const(g, 0); }
            lset(g, w.local);
        }
    }
    // Expose aliased register locals so post-loop threeResult sees the exact register directly.
    for id in 1..count {
        let target = threeResolveAlias(alias[..], id as u32);
        if target != id as u32 && n.words[target].local != three::missing {
            n.words[id].local = n.words[target].local;
        }
    }
    if n.clock == 0 {
        var body_locals: u32[>..] = [];
        let err = threeEmitLoopStep(g, f, n, p, preloop[..], loop_uses[..], 0, n.failure, need_bool_norm, body_locals);
        return err;
    }
    // Hoist a loop-invariant failure check (e.g. mapped_sum end > limit) out of the loop!
    var failure_word = n.failure;
    if failure_word != 0 && preloop[failure_word] {
        threeWord(g, f, n, failure_word, 0, need_bool_norm);
        trap(g, f);
        failure_word = 0;
    }
    // Check O(1) pure counting loop collapse (e.g. count_only: single register idx = 0..end, no reads/sink/traps).
    var live_past_count: u32 = 0;
    var only_past: u32 = 0;
    for id in 1..count {
        if n.words[id].live && n.words[id].form == three::Form.past {
            live_past_count += 1;
            only_past = id as u32;
        }
    }
    var has_live_read = false;
    for read in p.reads[..] {
        if n.words[read.item].live || (read.invalid != 0 && !three::isLitZero(n, read.invalid)) {
            has_live_read = true;
            break;
        }
    }
    if live_past_count == 1 && !has_live_read && p.sink.port == 0 && failure_word == 0 {
        let idx = only_past;
        let step_w = n.words[n.words[idx].a];
        let clk_w = n.words[n.clock];
        if n.words[idx].ty == wasmty::u32_ &&
            step_w.form == three::Form.operation && step_w.op == core::Op.add &&
            step_w.a == idx && three::isLitOne(n, step_w.b) &&
            clk_w.form == three::Form.operation && clk_w.op == core::Op.less &&
            clk_w.a == idx && preloop[clk_w.b] {
            let end_w = clk_w.b;
            if init_seed[idx] == 0 || three::isLitZero(n, init_seed[idx]) {
                threeWord(g, f, n, end_w, 0, need_bool_norm);
                lset(g, n.words[idx].local);
            } else {
                threeWord(g, f, n, end_w, 0, need_bool_norm);
                lget(g, n.words[idx].local);
                lget(g, n.words[idx].local);
                threeWord(g, f, n, end_w, 0, need_bool_norm);
                op(g, OP_i32_lt_u);
                op(g, OP_select);
                lset(g, n.words[idx].local);
            }
            return Error.none;
        }
    }
    // Check whether top-guarded loop emission is sound.
    var top_guard = !uses_read[n.clock];
    if top_guard {
        for read in p.reads[..] {
            if n.words[read.item].live && !threeImpliesClock(n, read.valid, n.clock) { top_guard = false; break; }
            if read.invalid != 0 && !three::isLitZero(n, read.invalid) && !threeImpliesClock(n, read.invalid, n.clock) {
                top_guard = false;
                break;
            }
        }
    }
    if top_guard && p.sink.port != 0 && !threeImpliesClock(n, p.sink.present, n.clock) { top_guard = false; }
    if top_guard && failure_word != 0 && !threeImpliesClock(n, failure_word, n.clock) { top_guard = false; }
    if top_guard {
        for out in outputs[..result_count] {
            if out < count && uses_read[out] { top_guard = false; break; }
        }
    }
    // Try O(log n) algebraic powering for 1D affine & 2x2 linear recurrences.
    if threeTryAlgebraic(g, f, n, p, preloop[..], top_guard, has_live_read, failure_word, need_bool_norm) {
        return Error.none;
    }
    // Check pure register-only 4x unroll eligibility.
    var unroll_idx: u32 = 0;
    var unroll_end: u32 = 0;
    if top_guard && !has_live_read && p.sink.port == 0 {
        let clk_w = n.words[n.clock];
        if clk_w.form == three::Form.operation && clk_w.op == core::Op.less &&
            n.words[clk_w.a].form == three::Form.past && n.words[clk_w.a].ty == wasmty::u32_ &&
            preloop[clk_w.b] {
            let idx = clk_w.a;
            let step_w = n.words[n.words[idx].a];
            var body_ops: u32 = 0;
            for id in 1..count {
                if loop_live[id] && !preloop[id] &&
                    (n.words[id].form == three::Form.operation || n.words[id].form == three::Form.choose) {
                    body_ops += 1;
                }
            }
            if step_w.form == three::Form.operation && step_w.op == core::Op.add &&
                step_w.a == idx && three::isLitOne(n, step_w.b) && body_ops <= 24 {
                unroll_idx = idx;
                unroll_end = clk_w.b;
            }
        }
    }
    // Set up local-cached fast append for ThreeSink across the loop.
    var active_append = false;
    if p.sink.port != 0 && !mayFork(g, f) && f.append_slot == 0xffffffff {
        let sink_elem = g.types.node(p.sink.ty).a;
        let step, serr = stride(g, f, sink_elem, p.sink.stmt);
        if serr != Error.none { return serr; }
        let entry = ensureCheckedGrow(g, f, p.sink.handle);
        let base_loc = local32(g, f);
        let len_loc = local32(g, f);
        let lim_loc = local32(g, f);
        lget(g, entry); loadI32(g, rt::entry_base); lset(g, base_loc);
        lget(g, entry); loadI32(g, rt::entry_length); lset(g, len_loc);
        lget(g, entry); loadI32(g, rt::entry_capacity);
        i32Const(g, rt::capacity_mask); op(g, OP_i32_and);
        if step == 2 { i32Const(g, 1); op(g, OP_i32_shr_u); }
        else if step == 4 { i32Const(g, 2); op(g, OP_i32_shr_u); }
        else if step == 8 { i32Const(g, 3); op(g, OP_i32_shr_u); }
        lset(g, lim_loc);
        f.append_slot = w(g, p.sink.handle, 0);
        f.append_generation = w(g, p.sink.handle, 1);
        f.append_entry = entry;
        f.append_base = base_loc;
        f.append_length = len_loc;
        f.append_limit = lim_loc;
        active_append = true;
    }
    // Try Graph -> v128 SIMD (U8 byte streams, then U32/I32 4-lane reductions) before scalar loop.
    var err = Error.none;
    if failure_word == 0 {
        let did_simd, serr = threeTrySimd(g, f, n, p, preloop[..], loop_uses[..], uses_read[..], outputs[..], result_count, init_seed[..], top_guard, failure_word, need_bool_norm);
        if did_simd {
            if active_append { f.append_slot = 0xffffffff; f.append_limit = 0xffffffff; }
            return serr;
        }
        let did_simd32, serr32 = threeTrySimd32(g, f, n, p, preloop[..], loop_uses[..], top_guard, failure_word, need_bool_norm);
        if did_simd32 {
            if active_append { f.append_slot = 0xffffffff; f.append_limit = 0xffffffff; }
            return serr32;
        }
    }
    // Split loop on loop-invariant failure guard (e.g. filtered_count / selected end > limit).
    if failure_word != 0 && n.words[failure_word].form == three::Form.operation &&
        n.words[failure_word].op == core::Op.and_ {
        let fa = n.words[failure_word].a;
        let fb = n.words[failure_word].b;
        var guard_w: u32 = 0;
        var rest_w: u32 = 0;
        if preloop[fa] { guard_w = fa; rest_w = fb; }
        else if preloop[fb] { guard_w = fb; rest_w = fa; }
        if guard_w != 0 {
            threeWord(g, f, n, guard_w, 0, need_bool_norm);
            let split_if = open(g, f, OP_if_);
            err = threeEmitCheckedLoop(g, f, n, p, preloop[..], loop_uses[..], top_guard, rest_w, need_bool_norm, 0, 0);
            if err == Error.none {
                popCheckedArraysAt(f, split_if);
                op(g, OP_else_);
                let did_fast32, ferr32 = threeTrySimd32(g, f, n, p, preloop[..], loop_uses[..], top_guard, 0, need_bool_norm);
                if did_fast32 { err = ferr32; }
                else { err = threeEmitCheckedLoop(g, f, n, p, preloop[..], loop_uses[..], top_guard, 0, need_bool_norm, unroll_idx, unroll_end); }
            }
            close(g, f);
            if active_append { f.append_slot = 0xffffffff; f.append_limit = 0xffffffff; }
            return err;
        }
    }
    err = threeEmitCheckedLoop(g, f, n, p, preloop[..], loop_uses[..], top_guard, failure_word, need_bool_norm, unroll_idx, unroll_end);
    if active_append { f.append_slot = 0xffffffff; f.append_limit = 0xffffffff; }
    return err;
}

fn threeSetPort(n: three::Net&, id: u32, local: u32) {
    let w .= n.words[id];
    w.a = local;
    if !n.packed {
        for k in 0..three::width(w.ty) { n.cells[w.bits[k]].a = local; }
    }
}
fn threeObserve(g: Generator&, f: const Fn&, n: const three::Net&, word: u32, known_true: u32 = 0, need_bool_norm: bool = false) {
    if wasm::threeBits() { threePack(g, n, word); }
    else { threeWord(g, f, n, word, known_true, need_bool_norm); }
}
recursive fn threeLeaves(n: const three::Net&, word: u32, out: u32[>..]&) {
    let v .= n.words[word];
    if v.form != three::Form.pair { out.push(word); return; }
    threeLeaves(n, v.a, out);
    if v.b != 0 { threeLeaves(n, v.b, out); }
}
fn threeResult(g: Generator&, f: Fn&, n: const three::Net&, word: u32, known_true: u32 = 0, need_bool_norm: bool = false) -> Val {
    var leaves: u32[>..] = [];
    threeLeaves(n, word, leaves);
    if leaves.len == 1 && !wasm::threeBits() {
        let leaf = leaves[0];
        if n.words[leaf].local != three::missing {
            return valOf1(g, n.words[word].ty, n.words[leaf].local);
        }
    }
    let start = g.s.words.len as u32;
    for leaf in leaves[..] {
        threeObserve(g, f, n, leaf, known_true, need_bool_norm);
        let dest = threeLocalSlot(g, f, n.words[leaf].ty);
        lset(g, dest);
        g.s.words.push(dest);
    }
    return Val { n.words[word].ty, start, leaves.len as u32 };
}
fn threePublish(g: Generator&, f: Fn&, n: const three::Net&, sink: ThreeSink, known_true: u32 = 0, need_bool_norm: bool = false) -> Error {
    if sink.port == 0 { return Error.none; }
    threeObserve(g, f, n, sink.present, known_true, need_bool_norm);
    let _ = open(g, f, OP_if_);
    let value = threeResult(g, f, n, sink.payload, known_true, need_bool_norm);
    let _, err = emitStoragePushVal(g, f, sink.handle, value, sink.stmt, true);
    close(g, f);
    return err;
}
fn threeSample(g: Generator&, f: Fn&, n: const three::Net&, stream: ThreeStream, read: ThreeRead,
               known_true: u32 = 0, need_bool_norm: bool = false) -> Error {
    // At EOF the driver supplies a zero product, without touching storage.
    // Skip the load entirely if the payload is outside the observation.
    if read.invalid != 0 && !three::isLitZero(n, read.invalid) {
        threeObserve(g, f, n, read.invalid, known_true, need_bool_norm);
        trapBounds(g, f, read.site, read.unit);
    }
    let item = n.words[read.item];
    if !item.live { return Error.none; }
    let always_valid = known_true != 0 && read.valid == known_true;
    let index = local32(g, f);
    threeObserve(g, f, n, read.index, known_true, need_bool_norm);
    lset(g, index);
    if always_valid && stream.base != three::missing {
        threeEmitFastLoad(g, stream, index);
        lset(g, item.a);
        return Error.none;
    }
    if !always_valid {
        if three::isWide(item.ty) { i64Const(g, 0); } else { i32Const(g, 0); }
        lset(g, item.a);
        threeObserve(g, f, n, read.valid, known_true, need_bool_norm);
        let _ = open(g, f, OP_if_);
    }
    if stream.base != three::missing {
        threeEmitFastLoad(g, stream, index);
        lset(g, item.a);
    } else {
        let v, err = readElement(g, f, stream.source, index, stream.site, 0, false, true);
        if err != Error.none { return err; }
        lget(g, w(g, v, 0));
        lset(g, item.a);
    }
    if !always_valid { close(g, f); }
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
    line.append(" simd="); appendU32Dec(line, if p.vectorized { 1 } else { 0 });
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
    n.packed = !wasm::threeBits();
    three::start(n);
    p.yes = three::literal(n, wasmty::boolean, 1);
    p.no = three::literal(n, wasmty::boolean, 0);
    p.path = p.yes;
    var word: u32 = 0;
    var reduction = ReductionPlan {};
    let loop_region = !body && m.node(root).tag == core::Tag.loop_;
    if body && eligible && !mayFork(g, f) && !wasm::parallelStorage() && !wasm::singleShotEnabled() {
        let out = g.s.instances[f.instance_id].result;
        if tagOf(g, out) == wasmty::Tag.array && three::width(g.types.node(out).a) != 0 { p.sink.ty = out; }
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
    let result_count = outputs.len;
    for read in p.reads[..] {
        outputs.push(read.index);
        outputs.push(read.valid);
        if read.invalid != 0 { outputs.push(read.invalid); }
    }
    if p.reason.len == 0 && !n.broken { threeCloseLoop(p, n, true); }
    if p.reason.len == 0 && !three::seal(n, outputs[..]) { let _ = threeReject(p, root, "budget-or-invalid"); }
    var prep_preloop: bool[>..] = [];
    var prep_uses_read: bool[>..] = [];
    var prep_alias: u32[>..] = [];
    var prep_init_seed: u32[>..] = [];
    var prep_loop_uses: u32[>..] = [];
    var prep_total_uses: u32[>..] = [];
    var prep_loop_live: bool[>..] = [];
    var streams_typed = false;
    if p.reason.len == 0 && !wasm::threeOnly() && !wasm::threeBits() {
        if n.clock == 0 {
            var choose_count: u32 = 0;
            var cmp_count: u32 = 0;
            for w in n.words[..] {
                if !w.live { continue; }
                if w.form == three::Form.choose { choose_count += 1; }
                else if w.form == three::Form.operation &&
                    (w.op == core::Op.equal || w.op == core::Op.not_equal ||
                     w.op == core::Op.less || w.op == core::Op.less_equal ||
                     w.op == core::Op.greater || w.op == core::Op.greater_equal) {
                    cmp_count += 1;
                }
            }
            let max_choose: u32 = if body { 3 } else { 2 };
            if choose_count > max_choose || cmp_count > 4 {
                let _ = threeReject(p, root, "branch-cost");
            }
        } else if p.sink.port == 0 {
            for &stream in p.streams[..] {
                let elem_ty, eerr = elementOf(g, f, stream.source.ty, stream.site);
                if eerr != Error.none { return neverVal(), true, eerr; }
                let step, serr = stride(g, f, elem_ty, stream.site);
                if serr != Error.none { return neverVal(), true, serr; }
                stream.elem_ty = elem_ty;
                stream.stride = step;
            }
            streams_typed = true;
            threePrepLoop(n, p, outputs, prep_preloop, prep_uses_read, prep_alias, prep_init_seed, prep_loop_uses, prep_total_uses, prep_loop_live);
            if !threeLoopIsProfitable(g, f, n, p, outputs[..], result_count, prep_preloop[..], prep_uses_read[..], prep_init_seed[..], prep_loop_uses[..], prep_loop_live[..]) {
                let _ = threeReject(p, root, "loop-branch-cost");
            }
        }
    }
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
        let sink_elem = g.types.node(p.sink.ty).a;
        let children = m.children(p.sink.seed);
        let values = g.reserveVals(children.len);
        for child, i in children {
            let cn = m.node(child);
            if three::isWide(sink_elem) {
                let loc = local(g, f, VT_i64);
                i64Const(g, (((cn.b as u64) << 32) | cn.a) as! i64);
                lset(g, loc);
                g.s.vals[values.start + i] = valOf1(g, sink_elem, loc);
            } else {
                let loc = local32(g, f);
                i32Const(g, cn.a);
                normalizeNarrow(g, tagOf(g, sink_elem));
                lset(g, loc);
                g.s.vals[values.start + i] = valOf1(g, sink_elem, loc);
            }
        }
        let handle, err = arrayFromValues(g, f, p.sink.ty, values, p.sink.seed);
        if err != Error.none { return neverVal(), true, err; }
        p.sink.handle = handle;
    }
    for &stream in p.streams[..] {
        if !streams_typed {
            let elem_ty, eerr = elementOf(g, f, stream.source.ty, stream.site);
            if eerr != Error.none { return neverVal(), true, eerr; }
            let step, serr = stride(g, f, elem_ty, stream.site);
            if serr != Error.none { return neverVal(), true, serr; }
            stream.elem_ty = elem_ty;
            stream.stride = step;
        }
        let step = stream.stride;
        if tagOf(g, stream.source.ty) == wasmty::Tag.array {
            let base, length = ensureCheckedArray(g, f, stream.source);
            let _ = recordStorageLengthLimit(g, f, stream.source, length);
            if !wasm::memory64Enabled() {
                stream.base = base;
                stream.mem_idx = 0;
            }
            threeSetPort(n, stream.length, length);
        } else {
            let length, err = lengthOf(g, f, stream.source, stream.site);
            if err != Error.none { return neverVal(), true, err; }
            if !wasm::memory64Enabled() && tagOf(g, stream.source.ty) == wasmty::Tag.view {
                let vm = viewMemKind(g, f, stream.source);
                if vm == 1 {
                    let base_bytes, is_zero = hostRoViewBaseBytes(g, f, w(g, stream.source, 2), step);
                    stream.base = base_bytes;
                    stream.zero_base = is_zero;
                    stream.mem_idx = 1;
                } else if vm == 0 {
                    let slot = w(g, stream.source, 0);
                    let gen = w(g, stream.source, 1);
                    let worker = findWorkerV(g, f, slot, gen);
                    if worker >= 0 {
                        stream.base = g.s.worker_facts[worker].base;
                        stream.mem_idx = 0;
                    } else {
                        let cv = findCheckedView(f, slot, gen, w(g, stream.source, 2), w(g, stream.source, 3));
                        if cv >= 0 {
                            stream.base = f.checked_views[cv].base;
                            stream.mem_idx = 0;
                        }
                    }
                }
            }
            threeSetPort(n, stream.length, length);
        }
    }
    for read in p.reads[..] { threeSetPort(n, read.item, threeLocalSlot(g, f, n.words[read.item].ty)); }
    let need_bool_norm = body && f.exported;
    if wasm::threeBits() {
        let err = threeEmitBits(g, f, n, p);
        if err != Error.none { return neverVal(), true, err; }
    } else {
        let err = threeEmitWords(g, f, n, p, outputs, result_count, need_bool_norm, prep_preloop, prep_uses_read, prep_alias, prep_init_seed, prep_loop_uses, prep_total_uses, prep_loop_live);
        if err != Error.none { return neverVal(), true, err; }
    }
    threeReport(g, f, root, if body { "body" } else { "region" }, "ok", p, n);
    if loop_region {
        for carry, i in m.loopCarries(root) {
            let value = threeResult(g, f, n, p.breaks[i], 0, need_bool_norm);
            bindPut(g, f, carry.outgoing, value);
        }
        let info = m.loopInfo(root);
        if info.kind == core::LoopKind.forever && !info.can_exit { return neverVal(), true, Error.none; }
        return unitVal(), true, Error.none;
    }
    if p.sink.port != 0 { return p.sink.handle, true, Error.none; }
    let out_val = threeResult(g, f, n, word, 0, need_bool_norm);
    // Preserve scalar range/mask/constant facts for enclosing ordinary bounds proofs.
    if !body && !loop_region && !wasm::threeBits() && out_val.len == 1 && out_val.ty == wasmty::u32_ {
        let rw .= n.words[word];
        let dst_loc = w(g, out_val, 0);
        if rw.form == three::Form.literal {
            recordConstU32(f, dst_loc, rw.a);
        } else if rw.form == three::Form.operation && three::isLiteral(n, rw.b) {
            if rw.op == core::Op.bit_and {
                recordCheckedMask(f, dst_loc, 0xffffffff, n.words[rw.b].a, true);
            } else if (rw.op == core::Op.add || rw.op == core::Op.sub) && n.words[rw.a].form == three::Form.input {
                let c = n.words[rw.b].a;
                if c > 0 && c <= 65536 {
                    recordCheckedAdd(f, dst_loc, 0xffffffff, n.words[rw.a].a, c, rw.op == core::Op.sub);
                }
            }
        }
    }
    return out_val, true, Error.none;
}
