// Checked Core -> three primitive graph -> Wasm. Planning is transactional:
// no code, labels, bindings or output locals are changed before seal succeeds.
// The mixed mode tries a whole function first, then total subexpressions in
// functions needing the ordinary effect, ownership or storage protocol.
namespace squid_direct_function;
namespace ops = squid_check_storage_ops;
namespace collections = squid_backend_collection_ops;
namespace err = squid_error;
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
let THREE_SIMD_f32x4_min: u32 = 232;
let THREE_SIMD_f32x4_max: u32 = 233;
let THREE_SIMD_f64x2_min: u32 = 244;
let THREE_SIMD_f64x2_max: u32 = 245;
let THREE_SIMD_i8x16_min_s: u32 = 118;
let THREE_SIMD_i8x16_max_s: u32 = 120;

struct ThreeRead {
    stream: u32,
    site: u32,
    index: u32,
    valid: u32,
    item: u32,
    invalid: u32 = 0,
    unit: u32 = 0,
    offset: u32 = 0
}
// A value that the step stored before. The step reads it back from here.
struct ThreeWritten { stream: u32, index: u32, offset: u32, ty: Ty, value: u32 }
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
    handle: Val = Val {},
    exact_push: bool = false,
    cap_16m: bool = false,
    root_stream: i32 = -1
}
// A single-use intermediate producer loop (`let tmp = #[... | x <- src, pred]`)
// fused into its downstream consumer under a runtime OOM-sufficiency guard.
struct ThreeVirtual {
    owner: u32 = 0,
    parent: i32 = -1,
    source_expr: u32 = 0,
    pattern: u32 = 0,
    body_node: u32 = 0,
    push_stmt: u32 = 0,
    element: u32 = 0,
    predicate: u32 = 0,
    arr_ty: Ty = 0,
    elem_ty: Ty = 0,
    stride: u32 = 0,
    site: u32 = 0,
    consumed: bool = false,
    root_stream: i32 = -1
}
// A function value whose target is known, with the words it captured. It is
// opened at its calls and never becomes a value of the graph's own.
struct ThreeFunction {
    word: u32,
    unit: u32,
    // A closure node, or the binding of a named function.
    id: u32,
    named: bool = false,
    env: Env = Env {},
    first: u32 = 0,
    count: u32 = 0
}
// A loop inside of a step in lanes, of which each turn takes all lanes at once.
// `stay` says which steps take a turn and `entry` which ones come to the loop.
// `changes` is true if a step can change a register on its way out, and `whole`
// if a turn has to check the elements of all steps and not just of one group.
struct ThreeInner { id: u32 = 0, more: u32 = 0, stay: u32 = 0, entry: u32 = 0, first: i64 = 0, last: i64 = 0, live: u32 = 0, goes: u32 = 0, sums: bool = false, changes: bool = false, whole: bool = false }
// A value that a turn hands to the next one. `out` is the value if this was
// the last one, and `even` says that all steps have the same value. The words
// after the loop read `last`. That is the same register, or one of its own with
// `kept` as the next value.
struct ThreeTurn { reg: u32, seed: u32, next: u32, out: u32, last: u32 = 0, kept: u32 = 0, even: bool = false }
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
    vstreams: ThreeVirtual[>..<] = [],
    vstreams_used: u32 = 0,
    sink: ThreeSink = ThreeSink {},
    reads: ThreeRead[>..<] = [],
    breaks: u32[>..<] = [],
    regs: u32[>..<] = [],
    pending: ThreeBackedge[>..<] = [],
    again: u32 = 0,
    // The steps on which a loop in lanes ends early.
    left: u32 = 0,
    // The steps on which the loop inside of a step has ended, if it has one.
    broke: u32 = 0,
    // What the loops around it have to get back, and its own values.
    kept: u32[>..<] = [],
    next: u32[>..<] = [],
    visited: u32 = 0,
    failed: u32 = 0,
    // The driver opens every source itself, so an array without a heap owner
    // can be one.
    direct_sources: bool = false,
    vectorized: bool = false,
    functions: ThreeFunction[>..<] = [],
    captured: ThreeBinding[>..<] = [],
    written: ThreeWritten[>..<] = [],
    // The writes of a step in lanes, and from how many updates they are.
    stores: ThreeStore[>..<] = [],
    updates: u32 = 0,
    // Write on the path of an update only, and not on every step.
    records: bool = false,
    // The number of reads ahead of the first write.
    settled: i64 = 0,
    inner: ThreeInner = ThreeInner {},
    turns: ThreeTurn[>..<] = [],
    // What has to hold for a turn on all steps alike.
    tests: u32[>..<] = [],
    reason: Chars = ""
}

fn threeReject(p: ThreePlan&, id: u32, why: Chars) -> u32 {
    if p.reason.len == 0 { p.failed = id; p.reason = why; }
    return 0;
}
// Name the exact operation in a decline, since one tag covers many operations.
fn threeStorageName(m: const Module&, id: u32) -> Chars {
    let n = m.node(id);
    if n.tag == core::Tag.array_op {
        match m.arrayOperation(id) { const for <N, V> in variants<collections::Op> { V => { return N; }, } }
    }
    let op, err_ = ops::opFromCode(n.c);
    if err_ != err::Error.none { return "storage"; }
    match op { const for <N, V> in variants<ops::Op> { V => { return N; }, } }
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
fn threeValType(t: Ty) -> u8 {
    if t == wasmty::f32_ { return VT_f32; }
    if t == wasmty::f64_ { return VT_f64; }
    return if three::isWide(t) { VT_i64 } else { VT_i32 };
}
fn threeUnwrapArraySink(g: Generator&, t: Ty) -> Ty {
    if t <= wasmty::never { return wasmty::never; }
    let layout, lerr = g.types.layout(t);
    if lerr != Error.none || layout.len != 2 || layout[0] != VT_i32 || layout[1] != VT_i32 {
        return wasmty::never;
    }
    var cur = t;
    for _ in 0..4 {
        if cur <= wasmty::never { return wasmty::never; }
        let info = g.types.node(cur);
        if info.tag == wasmty::Tag.array {
            if three::width(info.a) != 0 || (!wasm::threeBits() && three::isFloat(info.a)) { return cur; }
            return wasmty::never;
        }
        let boxed, berr = g.types.boxed(cur);
        if berr != Error.none || boxed { return wasmty::never; }
        if info.tag == wasmty::Tag.nominal {
            let packed, _, perr = g.types.packedBitfieldCarrier(cur);
            if packed || perr != Error.none { return wasmty::never; }
            let cases, cerr = g.types.variants(cur);
            if cerr != Error.none || cases.len != 1 || g.types.meta[cur].recursive_.present {
                return wasmty::never;
            }
            let payload = g.types.variant_payloads[cases.payloads];
            if payload == wasmty::unit || payload == wasmty::never { return wasmty::never; }
            cur = payload;
        } else if info.tag == wasmty::Tag.record {
            if info.b != 1 { return wasmty::never; }
            cur = g.types.recordField(cur, 0).ty;
        } else if info.tag == wasmty::Tag.tuple {
            if info.b != 1 { return wasmty::never; }
            cur = g.types.tupleItems(cur)[0];
        } else {
            return wasmty::never;
        }
    }
    return wasmty::never;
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
    let scalar_ok = three::width(payload) != 0 || (!wasm::threeBits() && three::isFloat(payload));
    if !scalar_ok || (a != wasmty::unit && b != wasmty::unit) { return wasmty::never, 0, 0; }
    let layout, lerr = g.types.layout(t);
    if lerr != Error.none || layout.len != 2 || layout[0] != VT_i32 ||
        layout[1] != threeValType(payload) { return wasmty::never, 0, 0; }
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
    if three::width(t) != 0 || (n.packed && three::isFloat(t)) {
        if at == v.len { return 0; }
        let loc = w(g, v, at);
        if isShadowWord(loc) || localType(g, f, loc) != threeValType(t) { return 0; }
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
fn threePlainDirect(g: const Generator&, f: const Fn&, v: Val) -> bool {
    if tagOf(g, v.ty) != wasmty::Tag.array { return false; }
    let at = findDirectArrayBySlot(f, w(g, v, 0));
    return at >= 0 && !f.direct_arrays[at].scalar_packed;
}
fn threeBind(p: ThreePlan&, binding: u32, word: u32) {
    if binding != 0 { p.bindings.push(ThreeBinding { binding, word }); }
}
fn threeLocal(g: Generator&, f: const Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, binding: u32) -> u32 {
    if binding == 0 { return threeReject(p, id, "nonlocal"); }
    var end = p.bindings.len;
    while end > p.base {
        end -= 1;
        if p.bindings[end].binding == binding {
            if p.bindings[end].word == 0 { return threeReject(p, id, "opaque-capture"); }
            return p.bindings[end].word;
        }
    }
    if p.base != 0 || m.unit != f.unit { return threeReject(p, id, "unbound"); }
    let v, known = bindGet(g, f, binding);
    let _, cell = withCellType(g, f, binding);
    if cell || !known || handlerStateRoot(g, f, m, id) != 0 { return threeReject(p, id, "port"); }
    if p.direct_sources && threePlainDirect(g, f, v) {
        let port = three::addWord(n, three::Word { form: three::Form.input, ty: v.ty, a: v.start, b: v.len, c: id });
        threeBind(p, binding, port);
        return port;
    }
    if p.direct_sources && tagOf(g, v.ty) == wasmty::Tag.function {
        let known_fn = threeKnownFunction(g, f, p, n, v, id, 0);
        if known_fn == 0 { return threeReject(p, id, "function-port"); }
        threeBind(p, binding, known_fn);
        return known_fn;
    }
    var at: u32 = 0;
    let made = threePort(g, f, n, v, v.ty, at, id, 0);
    if made == 0 || at != v.len { return threeReject(p, id, "port"); }
    threeBind(p, binding, made);
    return made;
}

// A value without storage has nothing to borrow or to give back.
recursive fn threePlain(g: Generator&, t: Ty, depth: u32) -> bool {
    if three::isScalar(t) || t == wasmty::unit { return true; }
    if t <= wasmty::never || depth > 6 { return false; }
    if g.types.node(t).tag == wasmty::Tag.function { return true; }
    let count, payload = threeShape(g, t);
    if count == 0 {
        let some, _, _ = threeOptional(g, t);
        if some != wasmty::never { return true; }
        if threeSumTagBytes(g, t) == 0 { return false; }
        let cases, err = g.types.variants(t);
        if err != Error.none { return false; }
        for i in 0..(cases.len as i64) { if !threePlain(g, g.types.variant_payloads[cases.payloads + i], depth + 1) { return false; } }
        return true;
    }
    if payload == wasmty::unit { return true; }
    if count > 16 { return false; }
    for i in 0..(count as i64) { if !threePlain(g, threeMember(g, t, payload, i), depth + 1) { return false; } }
    return true;
}
fn threeFindFunction(p: const ThreePlan&, word: u32) -> i64 {
    if word == 0 { return -1; }
    for known, at in p.functions[..] { if known.word == word { return at; } }
    return -1;
}
// Only the outermost function has to be known. A capture can go unused.
fn threeUnknownFunction(p: ThreePlan&, site: u32, depth: u32, why: Chars) -> u32 {
    return if depth == 0 { threeReject(p, site, why) } else { 0 };
}
// A closure which the surrounding function built or received by a known path.
// A capture that has no word rejects the plan only where the body reads it.
// Its evidence does not matter: no plan contains an effect.
recursive fn threeKnownFunction(g: Generator&, f: const Fn&, p: ThreePlan&, n: three::Net&, v: Val, site: u32, depth: u32) -> u32 {
    if v.len != 2 || depth > 12 || p.functions.len >= 64 { return 0; }
    let at = findKnownClosure(f, w(g, v, 0), w(g, v, 1));
    if at < 0 { return threeUnknownFunction(p, site, depth, "unknown-function"); }
    let kc = f.known_closures[at];
    if kc.caps_from_env { return threeUnknownFunction(p, site, depth, "function-environment"); }
    if kc.kind < 1 || kc.kind > 3 || !g.hasUnit(kc.unit) { return threeUnknownFunction(p, site, depth, "function-kind"); }
    var caught: u32[16] = [0; 16];
    if kc.cap_count > caught.len { return 0; }
    for ci in 0..(kc.cap_count as i64) {
        let value = knownCapture(g, kc, ci);
        if tagOf(g, value.ty) == wasmty::Tag.function { caught[ci] = threeKnownFunction(g, f, p, n, value, site, depth + 1); }
        else {
            var part: u32 = 0;
            let port = if value.len == 0 { 0 } else { threePort(g, f, n, value, value.ty, part, site, 0) };
            caught[ci] = if part == value.len { port } else { 0 };
        }
        if caught[ci] == 0 && kc.kind != 2 { return 0; }
    }
    let word = three::addWord(n, three::Word { form: three::Form.input, ty: v.ty, a: v.start, b: v.len, c: site });
    let first = p.captured.len as u32;
    for ci in 0..(kc.cap_count as i64) {
        p.captured.push(ThreeBinding { if kc.kind != 2 { 0 } else { knownCaptureBinding(g, kc, ci) }, caught[ci] });
    }
    p.functions.push(ThreeFunction { word: word, unit: kc.unit, id: kc.id, named: kc.kind != 2, env: kc.lambda_env, first: first, count: kc.cap_count });
    return word;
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
// A function in lanes starts on a path of its own, which keeps the values of
// its exits simple. It can have left the loop on some steps of the caller.
fn threeReturned(n: three::Net&, p: ThreePlan&, path: u32, left: u32) {
    p.path = path;
    if !n.lanes { return; }
    let gone = if p.left == p.no { p.no } else { threeAnd(n, p, path, p.left) };
    p.left = threeOr(n, p, left, gone);
    if gone != p.no { p.path = three::mux(n, gone, p.no, path); }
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
    if port.b == 0 {
        return threeReject(p, id, "conditional-source"), 0;
    }
    let container = Val { port.ty, port.a, port.b };
    let end = three::input(n, wasmty::u32_, three::missing);
    let position = p.streams.len as u32;
    p.streams.push(ThreeStream { source: container, site: port.c, binding: source, length: end });
    return end, position;
}
// Return the byte width (1, 2, or 4) of the leading offset-0 discriminant tag for an
// unboxed, non-recursive, non-niche, non-outlined multi-variant nominal sum, or 0.
fn threeSumTagBytes(g: Generator&, t: Ty) -> u32 {
    if t <= wasmty::never || g.types.node(t).tag != wasmty::Tag.nominal { return 0; }
    let boxed, berr = g.types.boxed(t);
    if berr != Error.none || boxed || g.types.meta[t].recursive_.present { return 0; }
    let packed, _, perr = g.types.packedBitfieldCarrier(t);
    if packed || perr != Error.none { return 0; }
    let cases, cerr = g.types.variants(t);
    if cerr != Error.none || cases.len < 2 { return 0; }
    let merr = wasmty::computeMemLayout(g.types, t);
    if merr != Error.none { return 0; }
    let oc = g.types.meta[t].outlined_computed;
    if oc == 2 || oc == 3 || oc == 4 || oc == 5 { return 0; }
    var max_tag: u32 = 0;
    var max_psize: u32 = 0;
    var max_palign: u32 = 1;
    for ci in 0..(cases.len as i64) {
        let ctag = g.types.variant_tags[cases.tags + ci];
        if ctag > max_tag { max_tag = ctag; }
        let pty = g.types.variant_payloads[cases.payloads + ci];
        let is_out = wasmty::variantOutlinedBit(g.types, t, ci);
        let psz = if is_out { 4 } else { g.types.meta[pty].flat_bytes };
        let pal = if is_out { 4 } else { g.types.meta[pty].flat_align as u32 };
        if psz > max_psize { max_psize = psz; }
        if psz > 0 && pal > max_palign { max_palign = pal; }
    }
    if max_psize == 0 || max_palign == 1 {
        if max_tag <= 0xff { return 1; }
        if max_tag <= 0xffff { return 2; }
        return 4;
    }
    if max_palign == 2 {
        if max_tag <= 0xffff { return 2; }
        return 4;
    }
    return 4;
}
// The value at `offset` of an element. Zero if an earlier store of the same
// step could have changed it in a way that is not known.
fn threeItem(p: ThreePlan&, n: three::Net&, read: ThreeRead, t: Ty) -> u32 {
    for old in p.written[..] {
        if old.stream != read.stream { continue; }
        if old.index != read.index || p.records { return threeReject(p, read.site, "written-index"); }
        if old.offset != read.offset { continue; }
        return if old.ty == t { old.value } else { threeReject(p, read.site, "written-type") };
    }
    if n.lanes && !p.records {
        // What a turn of the loop inside read is gone after that loop.
        for old, k in p.reads[..] {
            if old.stream == read.stream && old.index == read.index && old.offset == read.offset && old.valid == read.valid && old.invalid == read.invalid &&
                n.words[old.item].ty == t && (k < p.inner.first || k >= p.inner.last) { return old.item; }
        }
    }
    let item = three::input(n, t, three::missing);
    var made = read;
    made.item = item;
    p.reads.push(made);
    return item;
}
// Materialize a flat unboxed record/tuple/nominal element as per-field ThreeReads
// with demanded-field elision: unread leaves stay dead and emit zero loads.
recursive fn threeFlatRecordRead(g: Generator&, f: const Fn&, m: const Module&, p: ThreePlan&, n: three::Net&,
                                 stream: u32, site: u32, index: u32, valid: u32, invalid: u32,
                                 t: Ty, byte_off: u32, first_leaf: bool&, leaf_count: u32&, depth: u32) -> u32 {
    if depth > 6 || n.broken { return 0; }
    if three::isScalar(t) {
        if leaf_count >= 16 { return 0; }
        leaf_count += 1;
        let inv = if first_leaf { invalid } else { 0 };
        first_leaf = false;
        return threeItem(p, n, ThreeRead { stream, site, index, valid, 0, inv, m.unit, byte_off }, t);
    }
    let count, payload = threeShape(g, t);
    if count == 0 {
        // Multi-variant explicit-tag sum: load only its leading tag and attach a `never`
        // sentinel leaf so tag-only matches succeed while escaping the sum is rejected.
        let tb = threeSumTagBytes(g, t);
        if tb != 0 && leaf_count < 16 {
            leaf_count += 1;
            let raw_ty = if tb == 1 { wasmty::u8_ } else if tb == 2 { wasmty::u16_ } else { wasmty::u32_ };
            let inv = if first_leaf { invalid } else { 0 };
            first_leaf = false;
            let raw_item = threeItem(p, n, ThreeRead { stream, site, index, valid, 0, inv, m.unit, byte_off }, raw_ty);
            if raw_item == 0 { return 0; }
            let tag_word = if tb == 4 { raw_item } else { three::operation(n, core::Op.numeric_convert, wasmty::u32_, raw_item) };
            if tag_word == 0 { return 0; }
            if n.lanes {
                // All payloads can be read. The tag says which of them counts.
                let some, _, _ = threeOptional(g, t);
                let _, start, serr = g.types.sumTagInfo(t);
                let cases, cerr = g.types.variants(t);
                var slots: u32[16] = [0; 16];
                if serr != Error.none || cerr != Error.none || cases.len >= slots.len { return 0; }
                slots[0] = tag_word;
                var made: i64 = 1;
                for ci in 0..(cases.len as i64) {
                    let child = g.types.variant_payloads[cases.payloads + ci];
                    if child == wasmty::unit {
                        if some == wasmty::never { slots[made] = three::literal(n, wasmty::u32_, 0); made += 1; }
                        continue;
                    }
                    slots[made] = if wasmty::variantOutlinedBit(g.types, t, ci) { three::addWord(n, three::Word { form: three::Form.input, ty: child }) }
                        else { threeFlatRecordRead(g, f, m, p, n, stream, site, index, valid, invalid, child, byte_off + start, first_leaf, leaf_count, depth + 1) };
                    if slots[made] == 0 { return 0; }
                    made += 1;
                }
                return threeTuple(n, t, slots[..made]);
            }
            let sentinel = three::addWord(n, three::Word { form: three::Form.input, ty: wasmty::never });
            var tag_pair: u32[2] = [tag_word, sentinel];
            return threeTuple(n, t, tag_pair[..]);
        }
        if depth == 0 { return 0; }
        // Opaque placeholder for an unobserved non-scalar field inside a flat record.
        return three::addWord(n, three::Word { form: three::Form.input, ty: t });
    }
    if count > 16 { return 0; }
    if payload == wasmty::unit {
        let nb, nerr = flatBytes(g, f, t, site);
        if nerr != Error.none || (nb != 1 && nb != 2 && nb != 4) {
            if depth == 0 { return 0; }
            return three::addWord(n, three::Word { form: three::Form.input, ty: t });
        }
        if leaf_count >= 16 { return 0; }
        leaf_count += 1;
        let raw_ty = if nb == 1 { wasmty::u8_ } else if nb == 2 { wasmty::u16_ } else { wasmty::u32_ };
        let inv = if first_leaf { invalid } else { 0 };
        first_leaf = false;
        let raw_item = threeItem(p, n, ThreeRead { stream, site, index, valid, 0, inv, m.unit, byte_off }, raw_ty);
        if raw_item == 0 { return 0; }
        let tag_word = if nb == 4 { raw_item } else { three::operation(n, core::Op.numeric_convert, wasmty::u32_, raw_item) };
        if tag_word == 0 { return 0; }
        var one: u32[1] = [tag_word];
        return threeTuple(n, t, one[..]);
    }
    if payload != wasmty::never {
        let child = threeFlatRecordRead(g, f, m, p, n, stream, site, index, valid, invalid, payload, byte_off, first_leaf, leaf_count, depth + 1);
        if child == 0 { return 0; }
        var one: u32[1] = [child];
        return threeTuple(n, t, one[..]);
    }
    let is_tuple = g.types.node(t).tag == wasmty::Tag.tuple;
    var fields: u32[16] = [0; 16];
    for i in 0..(count as i64) {
        let foff, ferr = if is_tuple { g.types.tupleItemByteOffset(t, i) } else { g.types.recordFieldByteOffset(t, i) };
        if ferr != Error.none { return 0; }
        let child_ty = threeMember(g, t, payload, i);
        fields[i] = threeFlatRecordRead(g, f, m, p, n, stream, site, index, valid, invalid, child_ty, byte_off + foff, first_leaf, leaf_count, depth + 1);
        if fields[i] == 0 { return 0; }
    }
    return threeTuple(n, t, fields[..count]);
}
// A read is a pair of observations. Its payload can disappear, its error
// cannot. Address and enable are equations earlier than the payload input.
recursive fn threeRead(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&,
                       site: u32, source: u32, subscript: u32, depth: u32) -> u32 {
    let end, stream = threeStream(g, f, m, p, n, source, depth);
    if end == 0 { return 0; }
    let element = g.types.node(p.streams[stream].source.ty).a;
    if element != threeConcrete(g, m, p.env, m.typeOf(site)) { return threeReject(p, site, "stream-element"); }
    let scalar_ok = three::width(element) != 0 || (n.packed && three::isFloat(element));
    let flat_ok = !scalar_ok && n.packed && !wasm::memory64Enabled() &&
        (tagOf(g, p.streams[stream].source.ty) == wasmty::Tag.array ||
         (tagOf(g, p.streams[stream].source.ty) == wasmty::Tag.view && viewMemKind(g, f, p.streams[stream].source) <= 1));
    if !scalar_ok && !flat_ok { return threeReject(p, site, "stream-element"); }
    let index = threeWalk(g, f, m, p, n, subscript, depth + 1);
    if n.words[index].ty != wasmty::u32_ { return threeReject(p, subscript, "stream-index"); }
    let enabled = if n.clock == 0 { p.path } else { three::mux(n, n.clock, p.no, p.path) };
    let bounded = three::operation(n, core::Op.less, wasmty::boolean, index, end);
    let valid = threeAnd(n, p, enabled, bounded);
    let invalid = three::mux(n, bounded, p.no, enabled);
    if scalar_ok {
        return threeItem(p, n, ThreeRead { stream, site, index, valid, 0, invalid, m.unit, 0 }, element);
    }
    var first_leaf = true;
    var leaf_count: u32 = 0;
    let rec = threeFlatRecordRead(g, f, m, p, n, stream, site, index, valid, invalid, element, 0, first_leaf, leaf_count, 0);
    if rec == 0 || first_leaf { return threeReject(p, site, "stream-element"); }
    return rec;
}

fn threeCanFuseVirtual(g: const Generator&, f: const Fn&, p: const ThreePlan&, n: const three::Net&) -> bool {
    return p.base == 0 && p.loop_id == 0 && n.clock == 0 && p.path == p.yes && p.reads.len == 0 &&
        p.exits.len == 0 && p.vstreams.len < 4 && !wasm::threeBits() && !wasm::threeOnly() &&
        !mayFork(g, f) && !wasm::parallelStorage() && !wasm::singleShotEnabled() && !wasm::memory64Enabled();
}

fn threeFindVirtual(p: const ThreePlan&, binding: u32) -> i32 {
    if binding == 0 { return -1; }
    for vs, i in p.vstreams[..] {
        if vs.owner == binding && !vs.consumed { return i as i32; }
    }
    return -1;
}

// Check if `owner` is consumed downstream as a `LoopKind.array` source or `.length`
// receiver rather than merely returned as the function's final array sink.
recursive fn threeNodeConsumesVirtual(g: Generator&, m: const Module&, env: Env, id: u32, owner: u32, depth: u32 = 0) -> bool {
    if id == 0 || depth > 12 { return false; }
    let v = m.node(id);
    match v.tag {
        loop_ => {
            let info = m.loopInfo(id);
            return info.kind == core::LoopKind.array && localRef(m, info.first) == owner;
        },
        project => {
            return threeType(m, v.a) == wasmty::never && localRef(m, v.a) == owner &&
                readsLength(g, m, v.a, m.projection(v.b).field, env);
        },
        storage, array_op => {
            return lengthReceiver(m, id) != 0 && localRef(m, m.children(id)[0]) == owner;
        },
        bind => { return threeNodeConsumesVirtual(g, m, env, v.b, owner, depth + 1); },
        return_ => { return threeNodeConsumesVirtual(g, m, env, v.a, owner, depth + 1); },
        block_, suite => {
            for ch in m.children(id) {
                if threeNodeConsumesVirtual(g, m, env, ch, owner, depth + 1) { return true; }
            }
            return false;
        },
        _ => { return false; },
    }
}

// Try to parse a comprehension block (`c==2, b==3`) or adjacent empty-array + loop pair
// as a pure single-use virtual stream producer over an existing array/view or virtual stream.
fn threeTryRecordVirtual(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&,
                         seed_id: u32, loop_id: u32, owner: u32) -> bool {
    if seed_id == 0 || loop_id == 0 || p.vstreams.len >= 4 { return false; }
    if owner != 0 && (uses(g, f, owner) != 1 || bindingCaptured(g, f, owner)) { return false; }
    let seed = m.node(seed_id);
    if seed.tag != core::Tag.bind || seed.c != 0 || m.node(seed.b).tag != core::Tag.array ||
        m.children(seed.b).len != 0 || m.node(loop_id).tag != core::Tag.loop_ { return false; }
    let info = m.loopInfo(loop_id);
    let carries = m.loopCarries(loop_id);
    if info.kind != core::LoopKind.array || info.can_exit || carries.len != 1 ||
        carries[0].incoming != seed.a { return false; }
    let loop_body = m.node(info.body);
    if (loop_body.tag != core::Tag.suite && loop_body.tag != core::Tag.block_) || loop_body.b == 0 { return false; }
    let arr_ty = threeConcrete(g, m, p.env, m.typeOf(seed.b));
    if arr_ty <= wasmty::never || tagOf(g, arr_ty) != wasmty::Tag.array { return false; }
    let elem_ty = g.types.node(arr_ty).a;
    let shape_n, _ = threeShape(g, elem_ty);
    if !three::isScalar(elem_ty) && shape_n == 0 { return false; }
    let step, serr = stride(g, f, elem_ty, seed.b);
    if serr != Error.none || step == 0 || step > 64 { return false; }
    let push_stmt = m.children(info.body)[loop_body.b - 1];
    let elem_expr, pred_expr, why = appendStream(g, m, push_stmt, arr_ty, carries[0].iteration, carries[0].backedge);
    if why.len != 0 || elem_expr == 0 { return false; }
    let src_local = localRef(m, info.first);
    let parent_idx = threeFindVirtual(p, src_local);
    if parent_idx < 0 {
        if src_local == 0 { return false; }
        let sv, known = bindGet(g, f, src_local);
        let _, cell = withCellType(g, f, src_local);
        if cell || !known || handlerStateRoot(g, f, m, info.first) != 0 { return false; }
        if tagOf(g, sv.ty) != wasmty::Tag.array &&
            !(tagOf(g, sv.ty) == wasmty::Tag.view && viewMemKind(g, f, sv) <= 1) { return false; }
    } else {
        p.vstreams[parent_idx].consumed = true;
    }
    p.vstreams.push(ThreeVirtual {
        owner: owner,
        parent: parent_idx,
        source_expr: if parent_idx < 0 { info.first } else { 0 },
        pattern: info.pattern,
        body_node: info.body,
        push_stmt: push_stmt,
        element: elem_expr,
        predicate: pred_expr,
        arr_ty: arr_ty,
        elem_ty: elem_ty,
        stride: step,
        site: seed.b,
        consumed: false
    });
    return true;
}

// Parse an inline comprehension block `#[expr | pat <- src, pred]` into a virtual stream.
fn threeMatchCompBlockVirtual(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&,
                              block_id: u32, owner: u32) -> bool {
    let blk = m.node(block_id);
    if blk.tag != core::Tag.block_ || blk.c != 2 || blk.b != 3 { return false; }
    let bch = m.children(block_id);
    let loop_id = bch[1];
    if m.node(loop_id).tag != core::Tag.loop_ { return false; }
    let carries = m.loopCarries(loop_id);
    if carries.len != 1 { return false; }
    let ret = m.node(bch[2]);
    if ret.tag != core::Tag.return_ || ret.c != 0 || ret.b != block_id ||
        localRef(m, ret.a) != carries[0].outgoing { return false; }
    return threeTryRecordVirtual(g, f, m, p, bch[0], loop_id, owner);
}

// Evaluate `.length` on a virtual stream or inline comprehension block:
// O(1) when all stages are pure total maps, or a single fused counting loop when filtered.
recursive fn threeVirtualLength(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&,
                                id: u32, recv: u32, depth: u32) -> u32, bool {
    var vs_idx = threeFindVirtual(p, localRef(m, recv));
    if vs_idx < 0 && threeCanFuseVirtual(g, f, p, n) && m.node(recv).tag == core::Tag.block_ {
        if threeMatchCompBlockVirtual(g, f, m, p, recv, 0) {
            vs_idx = (p.vstreams.len - 1) as i32;
        }
    }
    if vs_idx < 0 { return 0, false; }
    if p.loop_id != 0 || n.clock != 0 || p.path != p.yes { return threeReject(p, id, "virtual-length-context"), true; }
    var chain: i32[4] = [-1; 4];
    var chain_len: i64 = 0;
    var cur = vs_idx;
    while cur >= 0 {
        if chain_len >= 4 { return threeReject(p, id, "virtual-depth"), true; }
        chain[chain_len] = cur;
        chain_len += 1;
        cur = p.vstreams[cur].parent;
    }
    p.vstreams[vs_idx].consumed = true;
    p.vstreams_used += chain_len as u32;
    let root_vs = p.vstreams[chain[chain_len - 1]];
    let end, source = threeStream(g, f, m, p, n, root_vs.source_expr, depth);
    if end == 0 { return 0, true; }
    for si in 0..chain_len { p.vstreams[chain[si]].root_stream = source as i32; }
    let element = g.types.node(p.streams[source].source.ty).a;
    let scalar_ok = three::width(element) != 0 || (n.packed && three::isFloat(element));
    let flat_ok = !scalar_ok && n.packed && !wasm::memory64Enabled() &&
        (tagOf(g, p.streams[source].source.ty) == wasmty::Tag.array ||
         (tagOf(g, p.streams[source].source.ty) == wasmty::Tag.view && viewMemKind(g, f, p.streams[source].source) <= 1));
    if !scalar_ok && !flat_ok { return threeReject(p, id, "stream-element"), true; }
    var has_filter = false;
    for si in 0..chain_len {
        if p.vstreams[chain[si]].predicate != 0 { has_filter = true; break; }
    }
    let zero = three::literal(n, wasmty::u32_, 0);
    let one = three::literal(n, wasmty::u32_, 1);
    let first_exit = p.exits.len;
    if !has_filter {
        // Verify every discarded map stage is pure and total (no nested loops, reads,
        // calls-with-traps, div/rem, exits) using a symbolic element word before O(1) length.
        let reads_before = p.reads.len;
        let pend_before = p.pending.len;
        let b_mark = p.bindings.len;
        var val: u32 = 0;
        if scalar_ok {
            val = three::input(n, element, three::missing);
        } else {
            return threeReject(p, id, "virtual-length-flat"), true;
        }
        p.loop_id = id;
        var si = chain_len;
        while si > 0 {
            si -= 1;
            let st = p.vstreams[chain[si]];
            if st.pattern != 0 {
                let pat = m.pattern(st.pattern);
                if pat.tag == core::PatternTag.bind { threeBind(p, pat.a, val); }
                else if pat.tag != core::PatternTag.wildcard {
                    let matched = threePattern(g, m, p, n, pat, val, true);
                    if matched != p.yes { p.loop_id = 0; return threeReject(p, id, "virtual-pattern"), true; }
                }
            }
            let bch = m.children(st.body_node);
            for bi in 0..(bch.len - 1) {
                let _ = threeWalk(g, f, m, p, n, bch[bi], depth + 1);
                if p.reason.len != 0 || n.broken { p.loop_id = 0; return 0, true; }
            }
            val = threeWalk(g, f, m, p, n, st.element, depth + 1);
            if p.reason.len != 0 || n.broken || val == 0 || n.words[val].ty != st.elem_ty ||
                p.path != p.yes || p.exits.len != first_exit || p.reads.len != reads_before ||
                n.clock != 0 || p.pending.len != pend_before {
                p.loop_id = 0;
                return threeReject(p, id, "virtual-stage"), true;
            }
        }
        p.loop_id = 0;
        p.bindings.resize(b_mark);
        return end, true;
    }
    // Filtered virtual length: emit a single counting loop over the root physical stream.
    let index, reg = three::seeded(n, zero);
    let step = three::operation(n, core::Op.add, wasmty::u32_, index, one);
    p.pending.push(ThreeBackedge { reg, index, step });
    let more = three::operation(n, core::Op.less, wasmty::boolean, index, end);
    let cnt_old, cnt_reg = three::seeded(n, zero);
    let b_mark = p.bindings.len;
    var val: u32 = 0;
    if scalar_ok {
        val = three::input(n, element, three::missing);
        p.reads.push(ThreeRead { stream: source, site: p.streams[source].site, index: index, valid: more, item: val, invalid: 0, unit: m.unit, offset: 0 });
    } else {
        var first_leaf = true;
        var leaf_count: u32 = 0;
        val = threeFlatRecordRead(g, f, m, p, n, source, p.streams[source].site, index, more, 0, element, 0, first_leaf, leaf_count, 0);
        if val == 0 || first_leaf { return threeReject(p, id, "stream-element"), true; }
    }
    let pend_before = p.pending.len;
    p.loop_id = id;
    var item_active = p.yes;
    var si = chain_len;
    while si > 0 {
        si -= 1;
        let st = p.vstreams[chain[si]];
        if st.pattern != 0 {
            let pat = m.pattern(st.pattern);
            if pat.tag == core::PatternTag.bind { threeBind(p, pat.a, val); }
            else if pat.tag != core::PatternTag.wildcard {
                let matched = threePattern(g, m, p, n, pat, val, true);
                if matched != p.yes { p.loop_id = 0; return threeReject(p, id, "virtual-pattern"), true; }
            }
        }
        let stage_path = threeAnd(n, p, more, item_active);
        p.path = stage_path;
        let bch = m.children(st.body_node);
        for bi in 0..(bch.len - 1) {
            let _ = threeWalk(g, f, m, p, n, bch[bi], depth + 1);
            if p.reason.len != 0 || n.broken { p.loop_id = 0; return 0, true; }
        }
        if st.predicate != 0 {
            let pr = threeWalk(g, f, m, p, n, st.predicate, depth + 1);
            if p.reason.len != 0 || n.broken || n.words[pr].ty != wasmty::boolean ||
                p.path != stage_path || p.exits.len != first_exit || n.clock != 0 || p.pending.len != pend_before {
                p.loop_id = 0;
                return threeReject(p, id, "virtual-pred"), true;
            }
            item_active = threeAnd(n, p, item_active, pr);
            p.path = threeAnd(n, p, more, item_active);
        }
        let elem_path = p.path;
        val = threeWalk(g, f, m, p, n, st.element, depth + 1);
        if p.reason.len != 0 || n.broken || val == 0 || n.words[val].ty != st.elem_ty ||
            p.path != elem_path || p.exits.len != first_exit || n.clock != 0 || p.pending.len != pend_before {
            p.loop_id = 0;
            return threeReject(p, id, "virtual-stage"), true;
        }
    }
    p.loop_id = 0;
    p.bindings.resize(b_mark);
    p.path = p.yes;
    let inc = three::operation(n, core::Op.add, wasmty::u32_, cnt_old, one);
    let cnt_next = three::mux(n, item_active, inc, cnt_old);
    p.pending.push(ThreeBackedge { cnt_reg, cnt_old, cnt_next });
    n.clock = more;
    return cnt_old, true;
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
    let children = m.children(id);
    var ci: i64 = 0;
    while ci < children.len {
        let child = children[ci];
        if v.c == 0 && ci + 1 < children.len && threeCanFuseVirtual(g, f, p, n) {
            let st0 = m.node(child);
            if st0.tag == core::Tag.bind && st0.c == 0 && st0.a != 0 {
                let rhs0 = m.node(st0.b);
                if rhs0.tag == core::Tag.block_ && rhs0.c == 2 && rhs0.b == 3 {
                    var consumed_later = false;
                    for cj in (ci + 1)..children.len {
                        if threeNodeConsumesVirtual(g, m, p.env, children[cj], st0.a) { consumed_later = true; break; }
                    }
                    if consumed_later && threeMatchCompBlockVirtual(g, f, m, p, st0.b, st0.a) {
                        ci += 1;
                        continue;
                    }
                }
                if ci + 2 < children.len && rhs0.tag == core::Tag.array &&
                    m.children(st0.b).len == 0 && m.node(children[ci + 1]).tag == core::Tag.loop_ {
                    let carries = m.loopCarries(children[ci + 1]);
                    if carries.len == 1 && carries[0].incoming == st0.a {
                        let owner = carries[0].outgoing;
                        var exp_consumed = false;
                        for cj in (ci + 2)..children.len {
                            if threeNodeConsumesVirtual(g, m, p.env, children[cj], owner) { exp_consumed = true; break; }
                        }
                        if exp_consumed && threeTryRecordVirtual(g, f, m, p, child, children[ci + 1], owner) {
                            ci += 2;
                            continue;
                        }
                    }
                }
            }
        }
        result = threeWalk(g, f, m, p, n, child, depth + 1);
        if p.reason.len != 0 || n.broken { return 0; }
        ci += 1;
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
        // An operand that cannot run has no result.
        if n.words[enabled].bits[0] == 0 { return cond; }
        p.path = enabled;
        let rhs = threeWalk(g, f, m, p, n, v.b, depth + 1);
        if n.words[rhs].ty != wasmty::boolean { return threeReject(p, id, "logical"); }
        if p.path == enabled { p.path = before; }
        else { p.path = threeOr(n, p, p.path, if and_op { neg } else { pos }); }
        return three::mux(n, cond, if and_op { rhs } else { p.yes }, if and_op { p.no } else { rhs });
    }
    // An arm that cannot run binds nothing and has no result.
    let taken = n.words[pos].bits[0] != 0;
    let missed = n.words[neg].bits[0] != 0;
    p.path = pos;
    let a = if taken { threeWalk(g, f, m, p, n, v.b, depth + 1) } else { 0 };
    let yes = p.path;
    p.path = neg;
    let b = if missed { threeWalk(g, f, m, p, n, v.c, depth + 1) } else { 0 };
    if p.reason.len != 0 || n.broken { return 0; }
    if yes == pos && p.path == neg { p.path = before; }
    else { p.path = threeOr(n, p, yes, p.path); }
    for merge in m.branchMerges(id) {
        let _, mc = withCellType(g, f, merge.result);
        if mc { return threeReject(p, id, "cell-merge"); }
        let left = if taken || !missed { threeLocal(g, f, m, p, n, id, merge.then_binding) } else { 0 };
        let right = if missed { threeLocal(g, f, m, p, n, id, merge.else_binding) } else { left };
        threeBind(p, merge.result, if left == 0 { right } else { three::mux(n, cond, left, right) });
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
    else if p.broke != 0 { p.broke = threeOr(n, p, p.path, p.broke); }
    else if n.lanes { p.left = threeOr(n, p, p.path, p.left); }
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
// A short counted loop inside of a step becomes a part of it. Each turn starts
// from the values of the one before, and only steps that are still in the loop
// take it.
recursive fn threeUnroll(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, depth: u32) -> u32 {
    let info = m.loopInfo(id);
    if info.kind != core::LoopKind.range || info.pattern == 0 { return laneInner(g, f, m, p, n, id, depth); }
    let first = threeWalk(g, f, m, p, n, info.first, depth + 1);
    let end = threeWalk(g, f, m, p, n, info.end, depth + 1);
    if p.reason.len != 0 { return 0; }
    if !three::isLiteral(n, first) || !three::isLiteral(n, end) || n.words[first].ty != wasmty::u32_ { return laneInner(g, f, m, p, n, id, depth); }
    let low = n.words[first].a;
    let high = n.words[end].a;
    let pattern = m.pattern(info.pattern);
    if (high > low && high - low > 16) || (pattern.tag != core::PatternTag.bind && pattern.tag != core::PatternTag.wildcard) {
        return laneInner(g, f, m, p, n, id, depth);
    }
    let carries = m.loopCarries(id);
    let kept = p.kept.len;
    let around = p.breaks.len;
    p.kept.append(p.breaks[..]);
    p.kept.append(p.next[..]);
    let values = p.kept.len;
    for carry in carries {
        let value = threeLocal(g, f, m, p, n, id, carry.incoming);
        if value == 0 { return 0; }
        p.kept.push(value);
    }
    let entry = p.path;
    let left = p.left;
    let broke = p.broke;
    let again = p.again;
    let exits = p.exits.len;
    let outer = p.loop_id;
    p.loop_id = id;
    p.broke = p.no;
    p.breaks.resize(0);
    p.breaks.append(p.kept[values..]);
    for k in low..high {
        if p.path == p.no { break; }
        if pattern.tag == core::PatternTag.bind { threeBind(p, pattern.a, three::literal(n, wasmty::u32_, k)); }
        for carry, at in carries { threeBind(p, carry.iteration, p.kept[values + at]); }
        p.again = p.no;
        p.next.resize(0);
        p.next.append(p.kept[values..]);
        let _ = threeWalk(g, f, m, p, n, info.body, depth + 1);
        if p.reason.len != 0 || n.broken { return 0; }
        for carry, at in carries {
            var back = p.kept[values + at];
            if p.path != p.no { back = threeLocal(g, f, m, p, n, id, carry.backedge); }
            if back == 0 { return threeReject(p, id, "backedge"); }
            p.kept[values + at] = if p.again == p.no { back } else { three::mux(n, p.again, p.next[at], back) };
        }
        p.path = if p.broke == p.no && p.left == left && p.exits.len == exits { entry } else { threeOr(n, p, p.path, p.again) };
    }
    for carry, at in carries {
        threeBind(p, carry.outgoing, if p.broke == p.no { p.kept[values + at] } else { three::mux(n, p.broke, p.breaks[at], p.kept[values + at]) });
    }
    if p.broke != p.no {
        p.path = if p.left == left && p.exits.len == exits { entry } else { threeOr(n, p, p.path, p.broke) };
    }
    p.loop_id = outer;
    p.again = again;
    p.broke = broke;
    p.breaks.resize(0);
    p.breaks.append(p.kept[kept..(kept + around)]);
    p.next.resize(0);
    p.next.append(p.kept[(kept + around)..values]);
    p.kept.resize(kept);
    return 0;
}
recursive fn threeLoop(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, depth: u32) -> u32 {
    let info = m.loopInfo(id);
    if n.lanes { return threeUnroll(g, f, m, p, n, id, depth); }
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
    var loop_alive: u32 = 0;
    var item_active: u32 = p.yes;
    var loop_source: i32 = -1;
    if info.kind == core::LoopKind.range || info.kind == core::LoopKind.array {
        var first: u32 = 0;
        var end: u32 = 0;
        var source: u32 = 0;
        var element: Ty = wasmty::never;
        var vchain: i32[4] = [-1; 4];
        var vchain_len: i64 = 0;
        if info.kind == core::LoopKind.array {
            let vs_idx = threeFindVirtual(p, localRef(m, info.first));
            var stream_node = info.first;
            if vs_idx >= 0 {
                if earlier != 0 || before != p.yes { return threeReject(p, id, "virtual-loop-context"); }
                var cur = vs_idx;
                while cur >= 0 {
                    if vchain_len >= 4 { return threeReject(p, id, "virtual-depth"); }
                    vchain[vchain_len] = cur;
                    vchain_len += 1;
                    cur = p.vstreams[cur].parent;
                }
                p.vstreams[vs_idx].consumed = true;
                p.vstreams_used += vchain_len as u32;
                stream_node = p.vstreams[vchain[vchain_len - 1]].source_expr;
            }
            let size, stream = threeStream(g, f, m, p, n, stream_node, depth);
            end = size;
            if end == 0 { return 0; }
            source = stream;
            loop_source = source as i32;
            for si in 0..vchain_len { p.vstreams[vchain[si]].root_stream = source as i32; }
            element = g.types.node(p.streams[source].source.ty).a;
            let scalar_ok = three::width(element) != 0 || (n.packed && three::isFloat(element));
            let flat_ok = !scalar_ok && n.packed && !wasm::memory64Enabled() &&
                (tagOf(g, p.streams[source].source.ty) == wasmty::Tag.array ||
                 (tagOf(g, p.streams[source].source.ty) == wasmty::Tag.view && viewMemKind(g, f, p.streams[source].source) <= 1));
            if !scalar_ok && !flat_ok { return threeReject(p, id, "stream-element"); }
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
        loop_alive = p.path;
        var value = index;
        if info.kind == core::LoopKind.array {
            if three::width(element) != 0 || (n.packed && three::isFloat(element)) {
                value = three::input(n, element, three::missing);
                p.reads.push(ThreeRead { stream: source, site: p.streams[source].site, index: index, valid: p.path, item: value, invalid: 0, unit: m.unit, offset: 0 });
            } else {
                var first_leaf = true;
                var leaf_count: u32 = 0;
                value = threeFlatRecordRead(g, f, m, p, n, source, p.streams[source].site, index, p.path, 0, element, 0, first_leaf, leaf_count, 0);
                if value == 0 || first_leaf { return threeReject(p, id, "stream-element"); }
            }
        }
        if vchain_len > 0 {
            var si = vchain_len;
            while si > 0 {
                si -= 1;
                let st = p.vstreams[vchain[si]];
                if st.pattern != 0 {
                    let pat = m.pattern(st.pattern);
                    if pat.tag == core::PatternTag.bind { threeBind(p, pat.a, value); }
                    else if pat.tag != core::PatternTag.wildcard {
                        let matched = threePattern(g, m, p, n, pat, value, true);
                        if matched != p.yes { return threeReject(p, id, "virtual-pattern"); }
                    }
                }
                let stage_path = threeAnd(n, p, loop_alive, item_active);
                p.path = stage_path;
                let bch = m.children(st.body_node);
                for bi in 0..(bch.len - 1) {
                    let _ = threeWalk(g, f, m, p, n, bch[bi], depth + 1);
                    if p.reason.len != 0 || n.broken { return 0; }
                }
                if st.predicate != 0 {
                    let pr = threeWalk(g, f, m, p, n, st.predicate, depth + 1);
                    if p.reason.len != 0 || n.broken || n.words[pr].ty != wasmty::boolean ||
                        p.path != stage_path || p.exits.len != first_exit || p.again != p.no {
                        return threeReject(p, id, "virtual-pred");
                    }
                    item_active = threeAnd(n, p, item_active, pr);
                    p.path = threeAnd(n, p, loop_alive, item_active);
                }
                let elem_path = p.path;
                value = threeWalk(g, f, m, p, n, st.element, depth + 1);
                if p.reason.len != 0 || n.broken || value == 0 || n.words[value].ty != st.elem_ty ||
                    p.path != elem_path || p.exits.len != first_exit || p.again != p.no {
                    return threeReject(p, id, "virtual-stage");
                }
            }
            p.path = threeAnd(n, p, loop_alive, item_active);
        }
        if info.pattern != 0 {
            let pat = m.pattern(info.pattern);
            if pat.tag == core::PatternTag.bind { threeBind(p, pat.a, value); }
            else if pat.tag != core::PatternTag.wildcard {
                let matched = threePattern(g, m, p, n, pat, value, true);
                if matched != p.yes { return threeReject(p, id, "range-pattern"); }
            }
        }
    }
    for carry in m.loopCarries(id) {
        let _, ci_cell = withCellType(g, f, carry.incoming);
        let _, ct_cell = withCellType(g, f, carry.iteration);
        let _, co_cell = withCellType(g, f, carry.outgoing);
        if ci_cell || ct_cell || co_cell { return threeReject(p, id, "cell-carry"); }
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
            let sink_elem = g.types.node(p.sink.ty).a;
            let item, predicate, why = appendStream(g, m, stmt, p.sink.ty, carry.iteration, carry.backedge);
            let uncond_ok = sink_elem == wasmty::u8_ || sink_elem == wasmty::i8_ ||
                sink_elem == wasmty::u32_ || sink_elem == wasmty::i32_ ||
                (n.packed && (sink_elem == wasmty::f32_ || sink_elem == wasmty::f64_));
            if why.len != 0 || (predicate == 0 && !uncond_ok) {
                return threeReject(p, id, "collector-step");
            }
            p.sink.stmt = stmt;
            p.sink.item = item;
            let pushed_exact = onlyPush(g, m, info.body, p.sink.ty, carry.iteration, carry.backedge);
            if pushed_exact != 0 && !info.can_exit && p.vstreams_used == 0 {
                let lcarries = m.loopCarries(id);
                if info.kind == core::LoopKind.array {
                    // Defer verbatim identity copies (`for x in xs: out := out.push x`) to
                    // stock `append_source` (`memory.copy` with zero loops).
                    if !wasm::threeOnly() && lcarries.len == 1 && info.pattern != 0 &&
                        m.pattern(info.pattern).tag == core::PatternTag.bind &&
                        localRef(m, pushed_exact) == m.pattern(info.pattern).a &&
                        threeConcrete(g, m, p.env, m.typeOf(pushed_exact)) == sink_elem {
                        return threeReject(p, id, "append-source");
                    }
                    // Stock `prepareCollect` pre-reserves unboundedly iff there is a single carry.
                    if lcarries.len == 1 {
                        p.sink.exact_push = true;
                        p.sink.cap_16m = false;
                    }
                } else if info.kind == core::LoopKind.range {
                    p.sink.exact_push = true;
                    // Stock `emitFastPushFlatBackend` and `tryEmitAppendSource` pre-reserve unboundedly
                    // on single-carry pure scalar or verbatim `0..xs.length` copy range loops;
                    // `tryEmitSingleAppendLoop` caps all other exact range loops at `max_reserved_bytes` (16 MiB).
                    var unbounded_range = false;
                    if lcarries.len == 1 && info.pattern != 0 {
                        let rpat = m.pattern(info.pattern);
                        if rpat.tag == core::PatternTag.bind || rpat.tag == core::PatternTag.wildcard {
                            let iter_b = if rpat.tag == core::PatternTag.bind { rpat.a } else { 0 };
                            if iter_b != 0 && threeIsStockAppendSource(g, f, m, p, info, iter_b, pushed_exact, sink_elem) {
                                if !wasm::threeOnly() { return threeReject(p, id, "append-source"); }
                                unbounded_range = true;
                            }
                            var pbud: i64 = 128;
                            if !unbounded_range && threeIsStockFastPushExpr(g, f, m, p, n, pushed_exact, iter_b, pbud) {
                                unbounded_range = true;
                            }
                        }
                    }
                    p.sink.cap_16m = !unbounded_range;
                }
            }
            p.sink.root_stream = loop_source;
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
    if p.sink.port != 0 && (p.exits.len != first_exit || p.again != p.no || p.sink.present == 0) {
        return threeReject(p, id, "collector-exit");
    }
    let filtered_virtual = item_active != p.yes && loop_alive != 0;
    let total_consumer = !info.can_exit && p.exits.len == first_exit && p.again == p.no;
    for carry, at in m.loopCarries(id) {
        if p.regs[at] == 0 {
            threeBind(p, carry.outgoing, p.sink.port);
            continue;
        }
        let old = threeLocal(g, f, m, p, n, id, carry.iteration);
        var next = p.next[at];
        if p.path != p.no {
            let back = threeLocal(g, f, m, p, n, id, carry.backedge);
            if back == 0 { return threeReject(p, id, "backedge"); }
            if filtered_virtual {
                let step_guard = if total_consumer { item_active } else { p.path };
                let body_next = three::mux(n, step_guard, back, old);
                next = three::mux(n, p.again, next, body_next);
            } else {
                next = three::mux(n, p.again, next, back);
            }
        } else if filtered_virtual {
            next = three::mux(n, p.again, next, old);
        }
        // Canonicalize nested `if / else if` and multi-arm `case` +1 counters and
        // monotonic boolean latches into flat 1-level `choose` nodes for all SIMD engines.
        let oty = n.words[old].ty;
        let next_form = n.words[next].form;
        if next != old && (next_form == three::Form.choose ||
            (oty == wasmty::boolean && next_form == three::Form.operation &&
             (n.words[next].op == core::Op.or_ || n.words[next].op == core::Op.and_))) {
            if threeIsFullWordInt(oty) {
                let cok, cpred = threeFFExtractCounterPred(n, p, next, old);
                if cok && cpred != p.no && cpred != p.yes {
                    let inc = three::operation(n, core::Op.add, oty, old, three::literal(n, oty, 1));
                    if inc != 0 { next = three::mux(n, cpred, inc, old); }
                }
            } else if oty == wasmty::boolean {
                let lok1, lpred1 = threeFFExtractLatchPred(n, p, next, old, 1);
                if lok1 && lpred1 != p.no && lpred1 != p.yes {
                    next = three::mux(n, lpred1, p.yes, old);
                } else {
                    let lok0, lpred0 = threeFFExtractLatchPred(n, p, next, old, 0);
                    if lok0 && lpred0 != p.no && lpred0 != p.yes {
                        next = three::mux(n, lpred0, p.no, old);
                    }
                }
            }
        }
        p.pending.push(ThreeBackedge { p.regs[at], old, next });
        threeBind(p, carry.outgoing, p.breaks[at]);
    }
    var clock = threeOr(n, p, p.path, p.again);
    if filtered_virtual {
        if total_consumer {
            clock = loop_alive;
        } else {
            let skip_tick = threeAnd(n, p, loop_alive, three::operation(n, core::Op.not_, wasmty::boolean, item_active));
            clock = threeOr(n, p, skip_tick, clock);
        }
    }
    let active = if earlier == 0 { clock } else { threeOr(n, p, earlier, clock) };
    n.clock = active;
    p.path = before;
    // At a return no backedge fires. Observe its pulse on the terminal
    // tick and suppress subsequent statements in the enclosing block.
    for exit in p.exits[first_exit..] { p.path = three::mux(n, exit.path, p.no, p.path); }
    p.loop_id = 0;
    return 0;
}

// Apply a known function to one argument after another. A closure's body sees
// its captures and its parameter, as in a frame of its own.
recursive fn threeApply(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, head: u32, supplied: const u32[:], t: Ty, depth: u32) -> u32 {
    var callee = if m.node(head).tag == core::Tag.closure { threeWalk(g, f, m, p, n, head, depth + 1) }
                 else { threeLocal(g, f, m, p, n, id, localRef(m, head)) };
    var args: u32[16] = [0; 16];
    for arg, at in supplied {
        args[at] = threeWalk(g, f, m, p, n, arg, depth + 1);
        if args[at] == 0 { return threeReject(p, id, "call-input"); }
    }
    var at: i64 = 0;
    while at < supplied.len {
        let known = threeFindFunction(p, callee);
        if known < 0 || p.calls.len >= 24 || depth > 90 { return threeReject(p, id, "callee"); }
        let func_ = p.functions[known];
        if func_.named {
            let total = func_.count as i64 + supplied.len - at;
            if total > args.len { return threeReject(p, id, "call-arity"); }
            var all: u32[16] = [0; 16];
            for ci in 0..(func_.count as i64) { all[ci] = p.captured[func_.first + ci].word; }
            for k in at..supplied.len { all[func_.count as i64 + k - at] = args[k]; }
            if (func_.id & primitive_node_bit) == 0 { g.recordInlined(func_.unit, func_.id); }
            return threeCallNamed(g, f, p, n, id, BindingRef { func_.unit, func_.id }, all[..total], t, depth);
        }
        let tm .= g.units[func_.unit - 1];
        if tm.node(func_.id).tag != core::Tag.closure { return threeReject(p, id, "callee"); }
        let closure = tm.closure(func_.id);
        let env = p.env;
        let base = p.base;
        let start = p.bindings.len;
        let exits = p.exits.len;
        let path = p.path;
        let left = p.left;
        if n.lanes { p.path = p.yes; p.left = p.no; }
        p.calls.push(BindingRef { 0, 0 });
        p.bindings.push(ThreeBinding { 0, 0 });
        p.base = start + 1;
        p.env = func_.env;
        for ci in 0..(func_.count as i64) {
            let caught = p.captured[func_.first + ci];
            threeBind(p, caught.binding, caught.word);
        }
        threeBind(p, closure.parameter.binding, args[at]);
        let value = threeWalk(g, f, tm, p, n, closure.body, depth + 1);
        p.bindings.resize(start);
        p.calls.pop();
        p.env = env;
        p.base = base;
        threeReturned(n, p, path, left);
        if p.reason.len != 0 { p.failed = id; return 0; }
        if p.exits.len != exits { return threeReject(p, id, "callee-exit"); }
        if value == 0 { return threeReject(p, id, "callee-value"); }
        callee = value;
        at += 1;
    }
    if n.words[callee].ty != t { return threeReject(p, id, "callee-result"); }
    return callee;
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
    if t <= wasmty::never && !three::isScalar(t) { return threeReject(p, id, "call-result"); }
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
            let vlen, vok = threeVirtualLength(g, f, m, p, n, id, node.a, depth);
            if vok { return vlen; }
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
    } else if p.direct_sources && (node.tag == core::Tag.reference || node.tag == core::Tag.closure) {
        return threeApply(g, f, m, p, n, id, head, supplied[start_arg..], t, depth);
    } else { return threeReject(p, id, emit::nodeTagName(node.tag)); }
    if !g.hasUnit(target.unit) || target.binding == 0 { return threeReject(p, id, "callee"); }
    g.recordInlined(target.unit, target.binding);
    let count = supplied.len - start_arg;
    if count == 0 { return threeReject(p, id, "nullary-call"); }
    var args: u32[8] = [0; 8];
    for arg, at in supplied[start_arg..] {
        args[at] = threeWalk(g, f, m, p, n, arg, depth + 1);
        if args[at] == 0 { return threeReject(p, id, "call-input"); }
    }
    return threeCallNamed(g, f, p, n, id, target, args[..count], t, depth);
}
recursive fn threeCallNamed(g: Generator&, f: Fn&, p: ThreePlan&, n: three::Net&, id: u32, target: BindingRef, args: const u32[:], t: Ty, depth: u32) -> u32 {
    let count = args.len;
    let tm .= g.units[target.unit - 1];
    let direct_node = (target.binding & primitive_node_bit) != 0;
    var alias = target.binding & ~primitive_node_bit;
    var primitive = direct_node;
    if !direct_node {
        if target.binding >= tm.bindings.len || ast::isNoInlineHint(tm.binding(target.binding).capability_parameters.inline_hint) {
            return threeReject(p, id, "separate-call");
        }
        alias, primitive = primitiveAlias(tm, target.binding);
    }
    if primitive {
        let machine = tm.primitive(alias);
        if machine.kind == core::PrimitiveKind.scalar && machine.arity == count && count <= 2 {
            let value = three::operation(n, machine.op, t, args[0], if count == 2 { args[1] } else { 0 });
            if value != 0 {
                if !direct_node { g.recordInlined(target.unit, target.binding); }
                return value;
            }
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
    let left = p.left;
    if n.lanes { p.path = p.yes; p.left = p.no; }
    p.calls.push(target);
    p.bindings.push(ThreeBinding { 0, 0 });
    p.base = start + 1;
    p.env = Env {};
    for param, at in tm.bodyParameters(body) {
        g.types.match_(tm, param.ty, n.words[args[at]].ty, p.env);
        if threeFindFunction(p, args[at]) < 0 && threeConcrete(g, tm, p.env, param.ty) != n.words[args[at]].ty {
            return threeReject(p, id, "parameter");
        }
        threeBind(p, param.binding, args[at]);
    }
    let value = threeWalk(g, f, tm, p, n, body.root, depth + 1);
    p.bindings.resize(start);
    p.calls.pop();
    p.env = env;
    p.base = base;
    threeReturned(n, p, path, left);
    if p.reason.len != 0 { p.failed = id; return 0; }
    if p.exits.len != exits || value == 0 || n.words[value].ty != t { return threeReject(p, id, "callee-result"); }
    g.recordInlined(target.unit, target.binding);
    return value;
}

// Where the value of a sum in lanes has the payload of a constructor. It starts
// with the tag, and the payloads of the others are any values.
fn threeSumSlot(g: Generator&, t: Ty, tag: u32) -> i64 {
    let cases, err = g.types.variants(t);
    if err != Error.none { return 0; }
    for i in 0..(cases.len as i64) { if g.types.variant_tags[cases.tags + i] == tag { return i + 1; } }
    return 0;
}
recursive fn threeZero(g: Generator&, n: three::Net&, t: Ty, depth: u32 = 0) -> u32 {
    if three::isScalar(t) { return three::literal(n, t, 0); }
    if depth > 6 { return 0; }
    var fields: u32[16] = [0; 16];
    let count, payload = threeShape(g, t);
    if count > fields.len { return 0; }
    for i in 0..(count as i64) {
        fields[i] = threeZero(g, n, threeMember(g, t, payload, i), depth + 1);
        if fields[i] == 0 { return 0; }
    }
    if count != 0 { return threeTuple(n, t, fields[..count]); }
    let cases, err = g.types.variants(t);
    if err != Error.none || cases.len >= fields.len || threeSumTagBytes(g, t) == 0 { return 0; }
    let some, _, _ = threeOptional(g, t);
    fields[0] = three::literal(n, wasmty::u32_, 0);
    var made: i64 = 1;
    for i in 0..(cases.len as i64) {
        let child = g.types.variant_payloads[cases.payloads + i];
        if child == wasmty::unit && some != wasmty::never { continue; }
        fields[made] = if child == wasmty::unit { fields[0] } else { threeZero(g, n, child, depth + 1) };
        if fields[made] == 0 { return 0; }
        made += 1;
    }
    return threeTuple(n, t, fields[..made]);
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
            if some == wasmty::never && !(n.lanes && threeSumTagBytes(g, t) != 0) { return threeReject(p, id, "sum-layout"); }
            fields[0] = three::literal(n, wasmty::u32_, tag);
            if some == wasmty::never {
                let empty = threeZero(g, n, t);
                let slot = threeSumSlot(g, t, tag);
                if empty == 0 { return threeReject(p, id, "sum-layout"); }
                let cases, _ = g.types.variants(t);
                for i in 1..(cases.len as i64 + 1) { fields[i] = three::field(n, empty, i); }
                if node.b != 0 {
                    fields[slot] = threeWalk(g, f, m, p, n, node.b, depth + 1);
                    if n.words[fields[slot]].ty != g.types.variant_payloads[cases.payloads + slot - 1] { return threeReject(p, id, "payload"); }
                }
                return threeTuple(n, t, fields[..(cases.len as i64 + 1)]);
            }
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
            if p.sink.port != 0 && count == 1 && fields[0] == p.sink.port && threeUnwrapArraySink(g, t) == p.sink.ty {
                return p.sink.port;
            }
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
            if p.sink.port != 0 && count == 1 && value == p.sink.port && threeUnwrapArraySink(g, t) == p.sink.ty {
                return p.sink.port;
            }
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
        let tnode = g.types.node(t);
        if tnode.tag == wasmty::Tag.tuple && tnode.b == pat.b {
            var matches = p.yes;
            for child, i in m.extra[pat.a..pat.a + pat.b] {
                let item = three::field(n, input, i);
                let bit = threePattern(g, m, p, n, m.pattern(child), item, can_bind);
                if bit == 0 { return 0; }
                matches = threeAnd(n, p, matches, bit);
            }
            return matches;
        }
        if tnode.tag == wasmty::Tag.record && tnode.b == pat.b {
            var rtid = pat.ty;
            while rtid != 0 && m.types.node(rtid).tag == types::Tag.usage { rtid = m.types.node(rtid).a; }
            let shape = m.types.node(rtid);
            if shape.tag != types::Tag.record || shape.b != pat.b { return 0; }
            var matches = p.yes;
            for child, i in m.extra[pat.a..pat.a + pat.b] {
                let name, known = g.types.fieldNameOf(m, m.types.recordField(shape, i).name, true);
                if !known { return 0; }
                let pos = g.types.findField(t, name);
                if pos < 0 { return 0; }
                let item = three::field(n, input, pos);
                let bit = threePattern(g, m, p, n, m.pattern(child), item, can_bind);
                if bit == 0 { return 0; }
                matches = threeAnd(n, p, matches, bit);
            }
            return matches;
        }
        return 0;
    }
    if pat.tag == core::PatternTag.record_payload && g.types.node(t).tag == wasmty::Tag.record {
        var rtid = pat.ty;
        while rtid != 0 && m.types.node(rtid).tag == types::Tag.usage { rtid = m.types.node(rtid).a; }
        let shape = m.types.node(rtid);
        if shape.tag != types::Tag.record || shape.b != g.types.node(t).b { return 0; }
        if shape.b == 1 {
            return threePattern(g, m, p, n, m.pattern(pat.b), three::field(n, input, 0), can_bind);
        }
        if m.pattern(pat.b).tag != core::PatternTag.product { return 0; }
        let children = m.patternChildren(pat.b);
        if children.len != (shape.b as i64) { return 0; }
        var matches = p.yes;
        for child, i in children {
            let name, known = g.types.fieldNameOf(m, m.types.recordField(shape, i).name, true);
            if !known { return 0; }
            let pos = g.types.findField(t, name);
            if pos < 0 { return 0; }
            let item = three::field(n, input, pos);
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
            if some == wasmty::never {
                if threeSumTagBytes(g, t) == 0 { return 0; }
                let wanted = m.constructor(pat.a).tag;
                let found = three::operation(n, core::Op.equal, wasmty::boolean, item, three::literal(n, wasmty::u32_, wanted));
                if pat.b == 0 || m.pattern(pat.b).tag == core::PatternTag.wildcard { return found; }
                if !n.lanes { return 0; }
                let child = threePattern(g, m, p, n, m.pattern(pat.b), three::field(n, input, threeSumSlot(g, t, wanted)), can_bind);
                if child == 0 { return 0; }
                return threeAnd(n, p, found, child);
            }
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

// A named constant is its literal, or the small expression that computes it.
// The expression gets its own frame, like a call without arguments.
recursive fn threeConstant(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, t: Ty, depth: u32) -> u32 {
    let target = recordAliasChain(g, g.resolve(m, m.reference(id)));
    if !g.hasUnit(target.unit) { return 0; }
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body || body.runtime || body.is_function || body.root == 0 || threeType(tm, body.root) != t { return 0; }
    let value = tm.node(body.root);
    if value.tag == core::Tag.constant {
        g.recordInlined(target.unit, target.binding);
        p.constants.push(ThreeLiteral { tm.unit, body.root });
        return three::literal(n, t, value.a, value.b);
    }
    var budget: i64 = 24;
    if body.exported || p.calls.len >= 24 || !canInlineConstBody(g, tm, body.root, target, budget) { return 0; }
    g.recordInlined(target.unit, target.binding);
    let env = p.env;
    let base = p.base;
    let start = p.bindings.len;
    let exits = p.exits.len;
    p.calls.push(target);
    p.bindings.push(ThreeBinding { 0, 0 });
    p.base = start + 1;
    p.env = Env {};
    let made = threeWalk(g, f, tm, p, n, body.root, depth + 1);
    p.bindings.resize(start);
    p.calls.pop();
    p.env = env;
    p.base = base;
    if p.reason.len != 0 { p.failed = id; return 0; }
    if p.exits.len != exits || n.words[made].ty != t { return threeReject(p, id, "constant"); }
    return made;
}

// Priority is part of the clock. A later arm can only fire if the earlier
// rows (including their guards) have all missed.
recursive fn threeMatch(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, depth: u32) -> u32 {
    var inputs: u32[8] = [0; 8];
    let args = m.matchInputs(id);
    let merges = m.branchMerges(id);
    let arms = m.matchArms(id);
    if args.len > inputs.len || (merges.len != 0 && arms.len != 2) { return threeReject(p, id, "match-layout"); }
    for arg, at in args {
        inputs[at] = threeWalk(g, f, m, p, n, arg, depth + 1);
        if inputs[at] == 0 { return threeReject(p, id, "match-input"); }
    }
    let before = p.path;
    var unchanged = true;
    var remaining = before;
    // Only a step that gets here needs the result, so the path is no part of it.
    var missed = p.yes;
    var resumed = p.no;
    var result: u32 = 0;
    var complete = false;
    var coverage: u32 = 0;
    var arm0_matches: u32 = 0;
    for arm, arm_idx in arms {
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
        let selects = threeAnd(n, p, missed, matches);
        if arm_idx == 0 { arm0_matches = matches; }
        remaining = three::mux(n, matches, p.no, remaining);
        missed = three::mux(n, matches, p.no, missed);
        // An arm that cannot run binds nothing and has no result.
        if n.words[chosen].bits[0] == 0 { unchanged = false; continue; }
        p.path = chosen;
        let arm_value = threeWalk(g, f, m, p, n, arm.body, depth + 1);
        if p.reason.len != 0 || n.broken { return 0; }
        if arm_value != 0 {
            if result == 0 { result = arm_value; }
            else { result = three::mux(n, selects, arm_value, result); }
        }
        if p.path != chosen { unchanged = false; }
        resumed = threeOr(n, p, resumed, p.path);
    }
    if !complete && coverage != 3 && n.words[remaining].bits[0] != 0 { return threeReject(p, id, "non-total-match"); }
    p.path = if unchanged { before } else { resumed };
    for merge in merges {
        let _, mc = withCellType(g, f, merge.result);
        if mc { return threeReject(p, id, "cell-merge"); }
        var value: u32 = 0;
        if merge.then_binding == 0 || n.words[arm0_matches].bits[0] == 0 {
            value = threeLocal(g, f, m, p, n, id, merge.else_binding);
        } else if merge.else_binding == 0 || arm0_matches == p.yes {
            value = threeLocal(g, f, m, p, n, id, merge.then_binding);
        } else {
            let left = threeLocal(g, f, m, p, n, id, merge.then_binding);
            let right = threeLocal(g, f, m, p, n, id, merge.else_binding);
            value = three::mux(n, arm0_matches, left, right);
        }
        if value == 0 { return 0; }
        threeBind(p, merge.result, value);
    }
    return if m.matchInfo(id).statement { 0 } else { result };
}
recursive fn threeWalk(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, depth: u32) -> u32 {
    if id == 0 || p.reason.len != 0 || n.broken { return 0; }
    if depth > 96 || p.visited >= 1024 { return threeReject(p, id, "budget"); }
    p.visited += 1;
    let v = m.node(id);
    if n.lanes && v.tag == core::Tag.update { return laneUpdate(g, f, m, p, n, id, depth); }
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
            if v.tag == core::Tag.if_stmt {
                let test = threeWalk(g, f, m, p, n, v.a, depth + 1);
                if n.words[test].ty != wasmty::boolean || p.path != before { return threeReject(p, id, "collector-test"); }
                p.path = threeAnd(n, p, before, test);
                p.sink.present = p.path;
                let item = threeWalk(g, f, m, p, n, p.sink.item, depth + 1);
                if item == 0 || n.words[item].ty != sink_elem || p.path != p.sink.present { return threeReject(p, id, "collector-item"); }
                p.sink.payload = item;
                p.path = before;
                return 0;
            }
            p.sink.present = before;
            let item = threeWalk(g, f, m, p, n, p.sink.item, depth + 1);
            if item == 0 || n.words[item].ty != sink_elem || p.path != before { return threeReject(p, id, "collector-item"); }
            p.sink.payload = item;
            return 0;
        }
    }
    // Leave any deferred ownership obligation to the regular checker at
    // its original site. A read-only input is never returned as storage.
    let plain = p.direct_sources && threePlain(g, threeConcrete(g, m, p.env, m.typeOf(id)), 0);
    if v.borrow != 0 && !plain && (m.freshResult(v.borrow) || v.borrow == core::read_plain ||
        (v.tag != core::Tag.reference && v.tag != core::Tag.project)) { return threeReject(p, id, "ownership"); }
    if v.tag == core::Tag.apply && p.base == 0 && !plain && keepsInput(g, f, m, id) { return threeReject(p, id, "own-function"); }
    match v.tag {
        constant => {
            if t == wasmty::unit { return 0; }
            if three::width(t) == 0 && !(n.packed && three::isFloat(t)) { return threeReject(p, id, "literal"); }
            p.constants.push(ThreeLiteral { m.unit, id });
            return three::literal(n, t, v.a, v.b);
        },
        reference => {
            let local = localRef(m, id);
            if !isLocalOrParamRef(m, id) && (three::width(t) != 0 || (n.packed && three::isFloat(t))) {
                let made = threeConstant(g, f, m, p, n, id, t, depth);
                if made != 0 || p.reason.len != 0 { return made; }
            }
            let value = threeLocal(g, f, m, p, n, id, local);
            let expected_ref = threeConcrete(g, m, p.env, m.typeOf(id));
            if n.words[value].ty != expected_ref && n.words[value].ty != g.types.carrier(expected_ref) &&
                !(p.sink.port != 0 && value == p.sink.port && threeUnwrapArraySink(g, expected_ref) == p.sink.ty) &&
                !(p.direct_sources && (tagOf(g, n.words[value].ty) == wasmty::Tag.array || threeFindFunction(p, value) >= 0)) {
                return threeReject(p, id, "local-type");
            }
            return value;
        },
        scalar, associated => {
            var machine = v.op;
            var target = BindingRef { 0, 0 };
            var from = wasmty::never;
            if v.tag == core::Tag.associated || v.c != 0 {
                // A generic callee names the operand type through its own frame.
                let operand, lowered = lowerInEnv(g, m, m.typeOf(v.a), p.env);
                // A test before this can have narrowed the operand's type.
                from = if lowered { g.types.carrier(operand) } else { wasmty::never };
                if !three::isScalar(from) { return threeReject(p, id, "dispatch"); }
                let found_op, found, known = resolveSparkScalarOp(g, m, v.op, if v.tag == core::Tag.associated { v.c } else { 0 }, true, from);
                if !known || (found_op == core::Op.none && found.unit == 0) { return threeReject(p, id, "dispatch"); }
                machine = found_op;
                target = found;
            }
            var concrete = threeConcrete(g, m, p.env, m.typeOf(id));
            if concrete == wasmty::never && v.tag == core::Tag.associated && machine != core::Op.none {
                // Only the chosen member says what a generic operator returns.
                let compares = machine == core::Op.equal || machine == core::Op.not_equal || machine == core::Op.less ||
                    machine == core::Op.less_equal || machine == core::Op.greater || machine == core::Op.greater_equal;
                g.types.match_(m, m.typeOf(id), if compares { wasmty::boolean } else { from }, p.env);
                concrete = threeConcrete(g, m, p.env, m.typeOf(id));
            }
            if machine == core::Op.none {
                var operands: u32[2] = [0; 2];
                operands[0] = threeWalk(g, f, m, p, n, v.a, depth + 1);
                operands[1] = threeWalk(g, f, m, p, n, v.b, depth + 1);
                if operands[0] == 0 || (v.b != 0 && operands[1] == 0) { return threeReject(p, id, "call-input"); }
                g.recordInlined(target.unit, target.binding);
                return threeCallNamed(g, f, p, n, id, target, operands[..(if v.b == 0 { 1 } else { 2 })], concrete, depth);
            }
            if target.unit != 0 { g.recordInlined(target.unit, target.binding); }
            // These three intrinsics return the checked subrange 0..=width
            // of U32. The equations establish that range by construction.
            let count = machine == core::Op.leading_zeros || machine == core::Op.trailing_zeros || machine == core::Op.popcnt;
            let result = if count { wasmty::u32_ } else { concrete };
            if three::width(result) == 0 && !(n.packed && three::isFloat(result)) { return threeReject(p, id, "result-type"); }
            let left = threeWalk(g, f, m, p, n, v.a, depth + 1);
            let right = threeWalk(g, f, m, p, n, v.b, depth + 1);
            let value = three::operation(n, machine, result, left, right);
            if value == 0 { return threeReject(p, id, "operation"); }
            return value;
        },
        call, apply, project, array_op, storage => {
            if v.tag != core::Tag.project {
                let read, source, index = matchArrayGetOrAt(g, m, id, p.env);
                if read { return threeRead(g, f, m, p, n, id, source, index, depth); }
            }
            if v.tag == core::Tag.storage || v.tag == core::Tag.array_op {
                if t == wasmty::u32_ && lengthReceiver(m, id) != 0 {
                    let vlen, vok = threeVirtualLength(g, f, m, p, n, id, m.children(id)[0], depth);
                    if vok { return vlen; }
                    let length, _ = threeStream(g, f, m, p, n, m.children(id)[0], depth);
                    return length;
                }
                return threeReject(p, id, threeStorageName(m, id));
            }
            return threeCall(g, f, m, p, n, id, depth);
        },
        product, record, construct => { return threeProduct(g, f, m, p, n, id, depth); },
        pattern_bind => {
            let value = threeWalk(g, f, m, p, n, v.b, depth + 1);
            let accepted = threePattern(g, m, p, n, m.pattern(v.a), value, true);
            if accepted != p.yes { return threeReject(p, id, if v.c != 0 { "refutable-bind" } else { "pattern-bind" }); }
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
            if v.c >= 2 { return threeReject(p, id, "cell-bind"); }
            let value = threeWalk(g, f, m, p, n, v.b, depth + 1);
            if value == 0 { return threeReject(p, id, "binding"); }
            threeBind(p, v.a, value);
            return 0;
        },
        closure => {
            if !p.direct_sources || p.functions.len >= 64 { return threeReject(p, id, "closure"); }
            let caught = m.closureCaptures(id);
            let first = p.captured.len as u32;
            for binding in caught {
                let word = threeLocal(g, f, m, p, n, id, binding);
                if word == 0 { return threeReject(p, id, "closure-capture"); }
                p.captured.push(ThreeBinding { binding, word });
            }
            let word = three::addWord(n, three::Word { form: three::Form.input, ty: threeConcrete(g, m, p.env, m.typeOf(id)), c: id });
            p.functions.push(ThreeFunction { word: word, unit: m.unit, id: id, env: p.env, first: first, count: caught.len as u32 });
            return word;
        },
        loop_ => { return threeLoop(g, f, m, p, n, id, depth); },
        break_ => { return threeBreak(g, f, m, p, n, id, depth); },
        panic => {
            // Lanes stop before a step that panics. The scalar loop takes it.
            if !n.lanes { return threeReject(p, id, "panic"); }
            p.left = threeOr(n, p, p.path, p.left);
            p.path = p.no;
            return 0;
        },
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
    return local(g, f, threeValType(t));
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
            if v.ty == wasmty::f32_ { f32Const(g, v.a); }
            else if v.ty == wasmty::f64_ { f64Const(g, v.a, v.b); }
            else if three::isWide(v.ty) { i64Const(g, (((v.b as u64) << 32) | v.a) as! i64); }
            else {
                var val = v.a;
                match tagOf(g, v.ty) {
                    u8_ => { val = val & 255; },
                    i8_ => { val = ((val as i8) as i32) as u32; },
                    u16_ => { val = val & 65535; },
                    i16_ => { val = ((val as i16) as i32) as u32; },
                    _ => {},
                }
                i32Const(g, val);
            }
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
            if v.op == core::Op.not_ && n.words[v.a].form == three::Form.operation &&
                n.words[v.a].local == three::missing && !three::isFloat(n.words[n.words[v.a].a].ty) {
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
            if v.op == core::Op.equal && three::isLitZero(n, v.b) && !three::isFloat(n.words[v.a].ty) {
                let from = n.words[v.a].ty;
                threeWord(g, f, n, v.a, known_true, need_bool_norm);
                op(g, if three::isWide(from) { OP_i64_eqz } else { OP_i32_eqz });
                return;
            }
            // The graph supplies the operands and their order. Reuse the
            // existing instruction selector for one validated scalar
            // abbreviation. It never visits the original Core expression.
            var code = v.op;
            var from = n.words[v.a].ty;
            let is_flt = three::isFloat(from);
            let wide = !is_flt && three::isWide(from);
            threeWord(g, f, n, v.a, known_true, need_bool_norm);
            if v.b != 0 {
                threeWord(g, f, n, v.b, known_true, need_bool_norm);
                if !is_flt {
                    if wide && !three::isWide(n.words[v.b].ty) { op(g, OP_i64_extend_i32_u); }
                    if !wide && three::isWide(n.words[v.b].ty) { op(g, OP_i32_wrap_i64); }
                }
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
            let canon = is_flt || three::isFloat(v.ty);
            let err = scalarOp(g, f, code, from, 0, canon, v.ty);
            assert(err == Error.none);
            if from == wasmty::f32_ && (code == core::Op.min || code == core::Op.max) {
                canonicalizeF32Stack(g, f);
            }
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
        input => { return wa.a != three::missing && wa.a == wb.a; },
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
fn threeEmitFastLoad(g: Generator&, stream: ThreeStream, index_local: u32, elem_ty: Ty = 0, byte_off: u32 = 0) {
    if stream.zero_base {
        lget(g, index_local);
        if stream.stride == 2 { i32Const(g, 1); op(g, OP_i32_shl); }
        else if stream.stride == 4 { i32Const(g, 2); op(g, OP_i32_shl); }
        else if stream.stride == 8 { i32Const(g, 3); op(g, OP_i32_shl); }
        else if stream.stride == 16 { i32Const(g, 4); op(g, OP_i32_shl); }
        else if stream.stride == 32 { i32Const(g, 5); op(g, OP_i32_shl); }
        else if stream.stride != 1 { i32Const(g, stream.stride); op(g, OP_i32_mul); }
    } else {
        lget(g, stream.base);
        lget(g, index_local);
        if stream.stride == 2 { i32Const(g, 1); op(g, OP_i32_shl); }
        else if stream.stride == 4 { i32Const(g, 2); op(g, OP_i32_shl); }
        else if stream.stride == 8 { i32Const(g, 3); op(g, OP_i32_shl); }
        else if stream.stride == 16 { i32Const(g, 4); op(g, OP_i32_shl); }
        else if stream.stride == 32 { i32Const(g, 5); op(g, OP_i32_shl); }
        else if stream.stride != 1 { i32Const(g, stream.stride); op(g, OP_i32_mul); }
        op(g, OP_i32_add);
    }
    let t = if elem_ty != 0 { elem_ty } else { stream.elem_ty };
    let eff: u32 = if ((byte_off | stream.stride) & 7) == 0 { 3 }
                   else if ((byte_off | stream.stride) & 3) == 0 { 2 }
                   else if ((byte_off | stream.stride) & 1) == 0 { 1 }
                   else { 0 };
    if t == wasmty::u8_ || t == wasmty::boolean { op(g, OP_i32_load8_u); emitMemArg(g, 0, byte_off, stream.mem_idx); }
    else if t == wasmty::i8_ { op(g, OP_i32_load8_s); emitMemArg(g, 0, byte_off, stream.mem_idx); }
    else if t == wasmty::u16_ { op(g, OP_i32_load16_u); emitMemArg(g, if eff < 1 { eff } else { 1 }, byte_off, stream.mem_idx); }
    else if t == wasmty::i16_ { op(g, OP_i32_load16_s); emitMemArg(g, if eff < 1 { eff } else { 1 }, byte_off, stream.mem_idx); }
    else if t == wasmty::f32_ { op(g, OP_f32_load); emitMemArg(g, if eff < 2 { eff } else { 2 }, byte_off, stream.mem_idx); }
    else if t == wasmty::f64_ { op(g, OP_f64_load); emitMemArg(g, eff, byte_off, stream.mem_idx); }
    else if three::isWide(t) { op(g, OP_i64_load); emitMemArg(g, eff, byte_off, stream.mem_idx); }
    else { op(g, OP_i32_load); emitMemArg(g, if eff < 2 { eff } else { 2 }, byte_off, stream.mem_idx); }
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
// Graph -> 4-lane i32x4 / f32x4 SIMD (scalar & flat-record streams, sinks)
// ---------------------------------------------------------------------------
fn threeSimd32SupportedOp(op: core::Op, from_ty: Ty, res_ty: Ty, rhs_preloop: bool) -> bool {
    if from_ty == wasmty::boolean {
        return op == core::Op.and_ || op == core::Op.or_ || op == core::Op.not_;
    }
    if from_ty == wasmty::f32_ {
        match op {
            add, sub, mul, div, min, max, neg, abs, sqrt, floor, ceil, trunc,
            equal, not_equal, less, less_equal, greater, greater_equal,
            convert_f32_u32, convert_f32_i32 => { return true; },
            numeric_convert => { return res_ty == wasmty::u32_ || res_ty == wasmty::i32_ || res_ty == wasmty::f32_; },
            _ => { return false; },
        }
    }
    if from_ty != wasmty::u32_ && from_ty != wasmty::i32_ { return false; }
    match op {
        add, sub, mul, neg, equal, not_equal, less, less_equal, greater, greater_equal,
        bit_and, bit_or, bit_xor, bit_not, bit_andnot,
        convert_u32_f32, convert_i32_f32 => { return true; },
        numeric_convert => { return res_ty == wasmty::u32_ || res_ty == wasmty::i32_ || res_ty == wasmty::f32_; },
        shift_left, shift_right, shift_right_signed => { return rhs_preloop; },
        _ => { return false; },
    }
}

// Division by a nonzero constant cannot trap, and has a multiply-high form.
fn threeConstDivision(n: const three::Net&, id: u32) -> bool {
    let w .= n.words[id];
    return w.form == three::Form.operation && (w.op == core::Op.div || w.op == core::Op.rem) &&
        w.ty == wasmty::u32_ && three::isLiteral(n, w.b) && n.words[w.b].a != 0;
}
recursive fn threeSimd32CheckExpr(n: const three::Net&, id: u32, idx_reg: u32,
                                  preloop: const bool[:], read_slot: const i32[:],
                                  simd_uses: u32[>..]&, checked: u8[>..]&,
                                  needs_f32_nan: bool&, depth: u32) -> bool {
    if depth > 48 || id == 0 { return false; }
    if checked[id] != 0 {
        if checked[id] == 1 { simd_uses[id] += 1; return true; }
        return false;
    }
    let w .= n.words[id];
    if w.ty != wasmty::boolean && w.ty != wasmty::u32_ && w.ty != wasmty::i32_ && w.ty != wasmty::f32_ {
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
            ok = threeSimd32CheckExpr(n, w.a, idx_reg, preloop, read_slot, simd_uses, checked, needs_f32_nan, depth + 1) &&
                threeSimd32CheckExpr(n, w.b, idx_reg, preloop, read_slot, simd_uses, checked, needs_f32_nan, depth + 1) &&
                threeSimd32CheckExpr(n, w.c, idx_reg, preloop, read_slot, simd_uses, checked, needs_f32_nan, depth + 1);
        },
        operation => {
            let from_ty = n.words[w.a].ty;
            let rhs_pre = w.b != 0 && preloop[w.b];
            if threeConstDivision(n, id) {
                ok = threeSimd32CheckExpr(n, w.a, idx_reg, preloop, read_slot, simd_uses, checked, needs_f32_nan, depth + 1);
            } else if threeSimd32SupportedOp(w.op, from_ty, w.ty, rhs_pre) {
                let is_shift = w.op == core::Op.shift_left || w.op == core::Op.shift_right || w.op == core::Op.shift_right_signed;
                ok = threeSimd32CheckExpr(n, w.a, idx_reg, preloop, read_slot, simd_uses, checked, needs_f32_nan, depth + 1) &&
                    (w.b == 0 || is_shift || threeSimd32CheckExpr(n, w.b, idx_reg, preloop, read_slot, simd_uses, checked, needs_f32_nan, depth + 1));
                if ok && w.ty == wasmty::f32_ && (isCanonicalF32Op(w.op) || w.op == core::Op.min || w.op == core::Op.max) {
                    needs_f32_nan = true;
                }
            }
        },
        _ => {},
    }
    checked[id] = if ok { 1 } else { 2 };
    if ok { simd_uses[id] += 1; }
    return ok;
}

// Mark float SIMD nodes whose canonical quiet-NaN bits can be observed at an
// escaping sink. Stops at NaN-propagating arithmetic ops (which canonicalize
// their own result) and propagates through bit-preserving `choose`/`neg`/`abs`/
// identity `numeric_convert`.
recursive fn threeMarkNeedsCanon(n: const three::Net&, id: u32, needs_canon: bool[>..]&) {
    if id == 0 || needs_canon[id] { return; }
    let w .= n.words[id];
    if w.ty != wasmty::f32_ && w.ty != wasmty::f64_ { return; }
    needs_canon[id] = true;
    if w.form == three::Form.choose {
        threeMarkNeedsCanon(n, w.b, needs_canon);
        threeMarkNeedsCanon(n, w.c, needs_canon);
    } else if w.form == three::Form.operation &&
        (w.op == core::Op.neg || w.op == core::Op.abs || w.op == core::Op.numeric_convert) {
        threeMarkNeedsCanon(n, w.a, needs_canon);
    }
}

fn threeCanonicalizeF64x2(g: Generator&, f: const Fn&, nan_vlocal: u32) {
    if !g.s.float_bits_observable { return; }
    let tmp = local(g, f, VT_v128);
    ltee(g, tmp);
    if nan_vlocal != 0xffffffff {
        lget(g, nan_vlocal);
    } else {
        v128ConstWords(g, 0, 0x7ff80000, 0, 0x7ff80000);
    }
    lget(g, tmp);
    lget(g, tmp);
    simdOp(g, SIMD_f64x2_eq);
    simdOp(g, SIMD_v128_bitselect);
}

recursive fn threeSimd32EmitExpr(g: Generator&, f: const Fn&, n: const three::Net&, id: u32,
                                 idx_reg: u32, idx_vec: u32, preloop: const bool[:],
                                 read_slot: const i32[:], stream_vecs: const u32[:],
                                 vlocals: const u32[:], nan_vloc: u32, needs_canon: const bool[:]) {
    if vlocals[id] != three::missing { lget(g, vlocals[id]); return; }
    if id == idx_reg { lget(g, idx_vec); return; }
    if read_slot[id] >= 0 { lget(g, stream_vecs[read_slot[id]]); return; }
    let w .= n.words[id];
    if preloop[id] {
        if w.ty == wasmty::f32_ {
            threeWord(g, f, n, id, 0, false);
            simdOp(g, SIMD_f32x4_splat);
            return;
        }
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
            threeSimd32EmitExpr(g, f, n, w.b, idx_reg, idx_vec, preloop, read_slot, stream_vecs, vlocals, nan_vloc, needs_canon);
            threeSimd32EmitExpr(g, f, n, w.c, idx_reg, idx_vec, preloop, read_slot, stream_vecs, vlocals, nan_vloc, needs_canon);
            threeSimd32EmitExpr(g, f, n, w.a, idx_reg, idx_vec, preloop, read_slot, stream_vecs, vlocals, nan_vloc, needs_canon);
            simdOp(g, SIMD_v128_bitselect);
        },
        operation => {
            let from_ty = n.words[w.a].ty;
            let is_flt = from_ty == wasmty::f32_;
            let signed = from_ty == wasmty::i32_;
            let is_shift = !is_flt && (w.op == core::Op.shift_left || w.op == core::Op.shift_right || w.op == core::Op.shift_right_signed);
            threeSimd32EmitExpr(g, f, n, w.a, idx_reg, idx_vec, preloop, read_slot, stream_vecs, vlocals, nan_vloc, needs_canon);
            if threeConstDivision(n, id) {
                emitSimdU32ConstDivRem(g, f, n.words[w.b].a, w.op == core::Op.rem);
                return;
            }
            if w.b != 0 {
                if is_shift {
                    threeWord(g, f, n, w.b, 0, false);
                    if three::isWide(n.words[w.b].ty) { op(g, OP_i32_wrap_i64); }
                } else {
                    threeSimd32EmitExpr(g, f, n, w.b, idx_reg, idx_vec, preloop, read_slot, stream_vecs, vlocals, nan_vloc, needs_canon);
                }
            }
            if is_flt {
                let canon = needs_canon[id];
                match w.op {
                    add => { simdOp(g, SIMD_f32x4_add); if canon { canonicalizeF32x4(g, f, nan_vloc); } },
                    sub => { simdOp(g, SIMD_f32x4_sub); if canon { canonicalizeF32x4(g, f, nan_vloc); } },
                    mul => { simdOp(g, SIMD_f32x4_mul); if canon { canonicalizeF32x4(g, f, nan_vloc); } },
                    div => { simdOp(g, SIMD_f32x4_div); if canon { canonicalizeF32x4(g, f, nan_vloc); } },
                    min => { simdOp(g, THREE_SIMD_f32x4_min); if canon { canonicalizeF32x4(g, f, nan_vloc); } },
                    max => { simdOp(g, THREE_SIMD_f32x4_max); if canon { canonicalizeF32x4(g, f, nan_vloc); } },
                    neg => { simdOp(g, SIMD_f32x4_neg); },
                    abs => { simdOp(g, SIMD_f32x4_abs); },
                    sqrt => { simdOp(g, SIMD_f32x4_sqrt); if canon { canonicalizeF32x4(g, f, nan_vloc); } },
                    floor => { simdOp(g, SIMD_f32x4_floor); if canon { canonicalizeF32x4(g, f, nan_vloc); } },
                    ceil => { simdOp(g, SIMD_f32x4_ceil); if canon { canonicalizeF32x4(g, f, nan_vloc); } },
                    trunc => { simdOp(g, SIMD_f32x4_trunc); if canon { canonicalizeF32x4(g, f, nan_vloc); } },
                    equal => { simdOp(g, SIMD_f32x4_eq); },
                    not_equal => { simdOp(g, SIMD_f32x4_ne); },
                    less => { simdOp(g, SIMD_f32x4_lt); },
                    less_equal => { simdOp(g, SIMD_f32x4_le); },
                    greater => { simdOp(g, SIMD_f32x4_gt); },
                    greater_equal => { simdOp(g, SIMD_f32x4_ge); },
                    convert_f32_u32 => { simdOp(g, SIMD_i32x4_trunc_sat_f32x4_u); },
                    convert_f32_i32 => { simdOp(g, SIMD_i32x4_trunc_sat_f32x4_s); },
                    numeric_convert => {
                        if w.ty == wasmty::u32_ { simdOp(g, SIMD_i32x4_trunc_sat_f32x4_u); }
                        else if w.ty == wasmty::i32_ { simdOp(g, SIMD_i32x4_trunc_sat_f32x4_s); }
                    },
                    _ => { assert(false); },
                }
                return;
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
                convert_u32_f32 => { simdOp(g, SIMD_f32x4_convert_i32x4_u); },
                convert_i32_f32 => { simdOp(g, SIMD_f32x4_convert_i32x4_s); },
                numeric_convert => {
                    if w.ty == wasmty::f32_ {
                        simdOp(g, if signed { SIMD_f32x4_convert_i32x4_s } else { SIMD_f32x4_convert_i32x4_u });
                    }
                },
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

// Mirror stock `isPureNonTrappingPushExpr` (closure == -1) so `--squid-three` matches
// stock's unbounded vs 16 MiB-capped pre-reserve policy on `LoopKind.range` exact push loops.
recursive fn threeIsStockFastPushExpr(
    g: Generator&,
    f: const Fn&,
    m: const Module&,
    p: const ThreePlan&,
    n: const three::Net&,
    id: u32,
    iter_b: u32,
    budget: i64&,
) -> bool {
    if id == 0 || budget <= 0 { return false; }
    budget -= 1;
    let node = m.node(id);
    match node.tag {
        constant => { return true; },
        reference, project => {
            var local = id;
            if node.tag == core::Tag.project { local = node.a; }
            let b = localRef(m, local);
            if b == 0 { return false; }
            if iter_b != 0 && b == iter_b { return local == id; }
            var vty: Ty = wasmty::never;
            var end = p.bindings.len;
            while end > p.base {
                end -= 1;
                if p.bindings[end].binding == b {
                    let w = p.bindings[end].word;
                    if w != 0 { vty = n.words[w].ty; }
                    break;
                }
            }
            if vty == wasmty::never && p.base == 0 && m.unit == f.unit {
                let _, is_cell = withCellType(g, f, b);
                if is_cell { return false; }
                let bound, found = bindGet(g, f, b);
                if !found || bound.len == 0 { return false; }
                vty = bound.ty;
            }
            if vty == wasmty::never { return false; }
            if local == id { return isScalarTag(tagOf(g, vty)); }
            let boxed, err = g.types.boxed(vty);
            if err != Error.none || boxed { return false; }
            let field, found = projectionFieldId(g, m, node.b);
            if !found { return false; }
            let _, fty, _ = physicalField(g, vty, field);
            return fty != 0 && isScalarTag(tagOf(g, fty));
        },
        scalar, associated => {
            if node.tag == core::Tag.associated && node.op == core::Op.none { return false; }
            if node.op == core::Op.div || node.op == core::Op.rem { return false; }
            if !threeIsStockFastPushExpr(g, f, m, p, n, node.a, iter_b, budget) { return false; }
            if node.b != 0 && !threeIsStockFastPushExpr(g, f, m, p, n, node.b, iter_b, budget) { return false; }
            return true;
        },
        record, product => {
            for ch in m.children(id) {
                if !threeIsStockFastPushExpr(g, f, m, p, n, ch, iter_b, budget) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}

// Mirror stock `tryEmitAppendSource` on `for i in 0u32..xs.length: out := self.push xs[i]`.
fn threeIsStockAppendSource(
    g: Generator&,
    f: const Fn&,
    m: const Module&,
    p: const ThreePlan&,
    info: core::LoopInfo,
    iter_b: u32,
    pushed_item: u32,
    sink_elem: Ty,
) -> bool {
    if m.node(info.first).tag != core::Tag.constant || !isConstIntVal(m, info.first, 0) { return false; }
    let recv_b = matchLengthReceiverNode(g, f, m, info.end);
    if recv_b == 0 { return false; }
    let ok, arr_n, idx_n = matchArrayGetOrAt(g, m, pushed_item, p.env);
    if !ok || localRef(m, arr_n) != recv_b || localRef(m, idx_n) != iter_b { return false; }
    return threeConcrete(g, m, p.env, m.typeOf(pushed_item)) == sink_elem;
}

// Ensure the active fast-append sink buffer has slack for at least `need_loc`
// (runtime u32 count) elements of `elem_size` bytes. Delegates growth policy
// to `runtime.reserve` / `push_grow` one capacity step at a time (`limit + 1`)
// so stack-to-heap transitions and doubling classes match scalar `push`
// bit-for-bit across all element widths (`1, 2, 4, 8`) and seed lengths.
fn threeEmitSinkEnsureCount(g: Generator&, f: Fn&, need_loc: u32, elem_size: u32) {
    let shift: u32 = if elem_size == 8 { 3 } else if elem_size == 4 { 2 } else if elem_size == 2 { 1 } else { 0 };
    lget(g, f.append_limit);
    lget(g, f.append_length);
    op(g, OP_i32_sub);
    lget(g, need_loc);
    op(g, OP_i32_lt_u);
    let grow_if = open(g, f, OP_if_);
    lget(g, f.append_entry);
    lget(g, f.append_length);
    storeI32(g, rt::entry_length);
    let grow_loop = open(g, f, OP_loop);
    lget(g, f.append_slot);
    lget(g, f.append_generation);
    lget(g, f.append_limit);
    i32Const(g, 1);
    op(g, OP_i32_add);
    i32Const(g, elem_size);
    callf(g, g.runtime_().reserve);
    lget(g, f.append_entry);
    loadI32(g, rt::entry_base);
    lset(g, f.append_base);
    lget(g, f.append_entry);
    loadI32(g, rt::entry_capacity);
    i32Const(g, rt::capacity_mask);
    op(g, OP_i32_and);
    if shift > 0 {
        i32Const(g, shift);
        op(g, OP_i32_shr_u);
    }
    ltee(g, f.append_limit);
    lget(g, f.append_length);
    op(g, OP_i32_sub);
    lget(g, need_loc);
    op(g, OP_i32_lt_u);
    br(g, f, OP_br_if, grow_loop);
    close(g, f);
    popCheckedArraysAt(f, grow_if);
    close(g, f);
}

// Pre-reserve exact capacity ahead of the SIMD + scalar-tail loop, matching stock's
// `prepareCollect` / `emitFastPushFlatBackend` (unbounded) and `tryEmitSingleAppendLoop`
// (`max_reserved_bytes = 16 MiB` cap) policies. Returns true iff the entire loop trip
// is unconditionally covered (so per-chunk ensure checks may be elided).
fn threeEmitSinkPreReserve(g: Generator&, f: Fn&, idx_loc: u32, end_loc: u32, elem_size: u32, cap_16m: bool) -> bool {
    let shift: u32 = if elem_size == 8 { 3 } else if elem_size == 4 { 2 } else if elem_size == 2 { 1 } else { 0 };
    lget(g, idx_loc);
    lget(g, end_loc);
    op(g, OP_i32_lt_u);
    let trip_if = open(g, f, OP_if_);
    let rem_len = local32(g, f);
    lget(g, end_loc);
    lget(g, idx_loc);
    op(g, OP_i32_sub);
    lset(g, rem_len);
    let total_loc = local32(g, f);
    lget(g, f.append_length);
    lget(g, rem_len);
    op(g, OP_i32_add);
    lset(g, total_loc);
    if !cap_16m {
        let max_count = if (rt::capacity_mask >> shift) < rt::max_elements { rt::capacity_mask >> shift } else { rt::max_elements };
        lget(g, total_loc);
        lget(g, f.append_length);
        op(g, OP_i32_lt_u);
        lget(g, total_loc);
        i32Const(g, max_count);
        op(g, OP_i32_gt_u);
        op(g, OP_i32_or);
        trap(g, f);
        lget(g, f.append_entry);
        lget(g, f.append_length);
        storeI32(g, rt::entry_length);
        lget(g, f.append_slot);
        lget(g, f.append_generation);
        lget(g, total_loc);
        i32Const(g, elem_size);
        callf(g, g.runtime_().reserve);
        lget(g, f.append_entry);
        loadI32(g, rt::entry_base);
        lset(g, f.append_base);
        lget(g, f.append_entry);
        loadI32(g, rt::entry_capacity);
        i32Const(g, rt::capacity_mask);
        op(g, OP_i32_and);
        if shift > 0 {
            i32Const(g, shift);
            op(g, OP_i32_shr_u);
        }
        lset(g, f.append_limit);
    } else {
        let cap_elems = (max_reserved_bytes as u32) >> shift;
        lget(g, total_loc);
        lget(g, f.append_length);
        op(g, OP_i32_ge_u);
        lget(g, total_loc);
        i32Const(g, cap_elems);
        op(g, OP_i32_le_u);
        op(g, OP_i32_and);
        lget(g, total_loc);
        lget(g, f.append_limit);
        op(g, OP_i32_gt_u);
        op(g, OP_i32_and);
        let res_if = open(g, f, OP_if_);
        lget(g, f.append_entry);
        lget(g, f.append_length);
        storeI32(g, rt::entry_length);
        lget(g, f.append_slot);
        lget(g, f.append_generation);
        lget(g, total_loc);
        i32Const(g, elem_size);
        callf(g, g.runtime_().reserve);
        lget(g, f.append_entry);
        loadI32(g, rt::entry_base);
        lset(g, f.append_base);
        lget(g, f.append_entry);
        loadI32(g, rt::entry_capacity);
        i32Const(g, rt::capacity_mask);
        op(g, OP_i32_and);
        if shift > 0 {
            i32Const(g, shift);
            op(g, OP_i32_shr_u);
        }
        lset(g, f.append_limit);
        popCheckedArraysAt(f, res_if);
        close(g, f);
    }
    popCheckedArraysAt(f, trip_if);
    close(g, f);
    return !cap_16m;
}
fn threeEmitSinkEnsure(g: Generator&, f: Fn&, need_elems: u32, elem_size: u32) {
    let need_loc = local32(g, f);
    i32Const(g, need_elems);
    lset(g, need_loc);
    threeEmitSinkEnsureCount(g, f, need_loc, elem_size);
}

fn threeEmitScaledIdx(g: Generator&, idx_loc: u32, stride_b: u32) {
    lget(g, idx_loc);
    if stride_b == 2 { i32Const(g, 1); op(g, OP_i32_shl); }
    else if stride_b == 4 { i32Const(g, 2); op(g, OP_i32_shl); }
    else if stride_b == 8 { i32Const(g, 3); op(g, OP_i32_shl); }
    else if stride_b == 16 { i32Const(g, 4); op(g, OP_i32_shl); }
    else if stride_b == 32 { i32Const(g, 5); op(g, OP_i32_shl); }
    else if stride_b != 1 { i32Const(g, stride_b); op(g, OP_i32_mul); }
}

// True when `end - start` is statically known to be strictly below `min_trips`.
fn threeConstTripLt(n: const three::Net&, init_w: u32, end_w: u32, min_trips: u64) -> bool {
    if !three::isLiteral(n, end_w) { return false; }
    let end_v = three::literalU64(n, end_w);
    let start_v: u64 = if init_w == 0 { 0 } else if three::isLiteral(n, init_w) { three::literalU64(n, init_w) } else { 0 };
    if end_v <= start_v { return true; }
    return (end_v - start_v) < min_trips;
}

// True when `id` is an integer affine function of `idx_reg` (`a * idx_reg + b`, mod 2^32).
recursive fn threeIsLinearInIdx(n: const three::Net&, id: u32, idx_reg: u32, preloop: const bool[:], depth: u32 = 0) -> bool {
    if depth > 24 || id == 0 { return false; }
    if preloop[id] || id == idx_reg { return true; }
    let w .= n.words[id];
    if w.form != three::Form.operation { return false; }
    match w.op {
        add, sub => {
            return threeIsLinearInIdx(n, w.a, idx_reg, preloop, depth + 1) &&
                threeIsLinearInIdx(n, w.b, idx_reg, preloop, depth + 1);
        },
        mul => {
            return (preloop[w.a] && threeIsLinearInIdx(n, w.b, idx_reg, preloop, depth + 1)) ||
                (preloop[w.b] && threeIsLinearInIdx(n, w.a, idx_reg, preloop, depth + 1));
        },
        shift_left => {
            return threeIsLinearInIdx(n, w.a, idx_reg, preloop, depth + 1) && preloop[w.b];
        },
        neg => {
            return threeIsLinearInIdx(n, w.a, idx_reg, preloop, depth + 1);
        },
        _ => { return false; },
    }
}

// True when the loop is a pure single-carry U32 affine range sum (`sum(a * i + b)`),
// which the ordinary backend lowers to an O(1) closed-form Gauss formula (`i64.mul`).
fn threeIsAffineRangeSum(n: const three::Net&, preloop: const bool[:],
                         has_live_read: bool, has_sink: bool, live_past_count: u32) -> bool {
    if has_live_read || has_sink || live_past_count != 2 || n.clock == 0 { return false; }
    let clk = n.words[n.clock];
    if clk.form != three::Form.operation || clk.op != core::Op.less ||
        n.words[clk.a].form != three::Form.past || n.words[clk.a].ty != wasmty::u32_ ||
        !preloop[clk.b] {
        return false;
    }
    let idx_reg = clk.a;
    let idx_step = n.words[n.words[idx_reg].a];
    if idx_step.form != three::Form.operation || idx_step.op != core::Op.add ||
        idx_step.a != idx_reg || !three::isLitOne(n, idx_step.b) {
        return false;
    }
    for id in 1..n.words.len {
        let w .= n.words[id];
        if !w.live || w.form != three::Form.past || id as u32 == idx_reg { continue; }
        if w.ty != wasmty::u32_ { return false; }
        let nxt = n.words[threeUnwrapUnderClock(n, w.a, n.clock)];
        if nxt.form != three::Form.operation { return false; }
        if nxt.op == core::Op.add {
            if nxt.a == id as u32 { return threeIsLinearInIdx(n, nxt.b, idx_reg, preloop); }
            if nxt.b == id as u32 { return threeIsLinearInIdx(n, nxt.a, idx_reg, preloop); }
            let wa .= n.words[nxt.a];
            if wa.form == three::Form.operation && wa.op == core::Op.add {
                if wa.a == id as u32 {
                    return threeIsLinearInIdx(n, wa.b, idx_reg, preloop) &&
                        threeIsLinearInIdx(n, nxt.b, idx_reg, preloop);
                }
                if wa.b == id as u32 {
                    return threeIsLinearInIdx(n, wa.a, idx_reg, preloop) &&
                        threeIsLinearInIdx(n, nxt.b, idx_reg, preloop);
                }
            }
        } else if nxt.op == core::Op.sub && nxt.a == id as u32 {
            return threeIsLinearInIdx(n, nxt.b, idx_reg, preloop);
        }
        return false;
    }
    return false;
}

fn threeTrySimd32(g: Generator&, f: Fn&, n: three::Net&, p: ThreePlan&,
                  preloop: const bool[:], loop_uses: const u32[:], init_seed: const u32[:],
                  top_guard: bool, failure_word: u32, need_bool_norm: bool,
                  dry_run: bool = false) -> bool, Error {
    if wasm::memory64Enabled() || !top_guard || failure_word != 0 || n.clock == 0 { return false, Error.none; }
    let has_sink = p.sink.port != 0;
    var sink_elem: Ty = wasmty::never;
    var sink_pred: u32 = 0;
    var sink_uncond = false;
    if has_sink {
        if mayFork(g, f) || (!dry_run && (f.append_slot == 0xffffffff || f.append_slot != w(g, p.sink.handle, 0))) ||
            (dry_run && f.append_slot != 0xffffffff) {
            return false, Error.none;
        }
        sink_elem = g.types.node(p.sink.ty).a;
        if sink_elem != wasmty::u32_ && sink_elem != wasmty::i32_ && sink_elem != wasmty::f32_ {
            return false, Error.none;
        }
        sink_pred = threeUnwrapUnderClock(n, p.sink.present, n.clock);
        sink_uncond = p.sink.present == n.clock || sink_pred == p.yes;
    }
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
    if threeConstTripLt(n, init_seed[idx_reg], end_word, 4) { return false, Error.none; }

    // Validate all reads (scalar 4-byte or flat-record 4-byte fields with stride in 4..=64)
    // and deduplicate unique streams and unique (stream, field_offset, type) read slots.
    var read_slot: i32[>..] = [];
    for _ in 0..count { read_slot.push(-1); }
    var stream_ids: u32[>..] = [];
    var slot_stream: u32[>..] = [];
    var slot_off: u32[>..] = [];
    var slot_ty: Ty[>..] = [];
    for read in p.reads[..] {
        let live_item = n.words[read.item].live;
        let has_inv = read.invalid != 0 && !three::isLitZero(n, read.invalid);
        if !live_item && !has_inv { continue; }
        let st = p.streams[read.stream];
        if read.index != idx_reg { return false, Error.none; }
        if !threeEndLeStream(n, end_word, st.length) { return false, Error.none; }
        if live_item && read.valid != n.clock {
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
        if has_inv {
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
        if !live_item { continue; }
        let r_ty = n.words[read.item].ty;
        if r_ty != wasmty::u32_ && r_ty != wasmty::i32_ && r_ty != wasmty::f32_ {
            return false, Error.none;
        }
        let guest_view = st.base == three::missing && tagOf(g, st.source.ty) == wasmty::Tag.view &&
            viewMemKind(g, f, st.source) == 0;
        let dry_base = dry_run && (tagOf(g, st.source.ty) == wasmty::Tag.array ||
            (tagOf(g, st.source.ty) == wasmty::Tag.view && viewMemKind(g, f, st.source) <= 1));
        if (st.base == three::missing && !guest_view && !dry_base) ||
            st.stride < 4 || st.stride > 64 || read.offset + 4 > st.stride {
            return false, Error.none;
        }
        var sidx: i32 = -1;
        for existing, i in stream_ids[..] {
            if existing == read.stream { sidx = i as i32; break; }
        }
        if sidx < 0 {
            sidx = stream_ids.len as i32;
            stream_ids.push(read.stream);
        }
        var found: i32 = -1;
        for fi in 0..slot_stream.len {
            if slot_stream[fi] == sidx as u32 && slot_off[fi] == read.offset && slot_ty[fi] == r_ty {
                found = fi as i32;
                break;
            }
        }
        if found < 0 {
            found = slot_stream.len as i32;
            slot_stream.push(sidx as u32);
            slot_off.push(read.offset);
            slot_ty.push(r_ty);
        }
        read_slot[read.item] = found;
    }

    // Classify every other live Form.past register (never reassociating F32 sums):
    //   1 = counter (+1 on pred), 2 = inv counter (+1 on !pred),
    //   3 = int sum (r + term), 4 = int diff (r - term), 5 = int xor (r ^ term),
    //   6 = bool OR latch (r || pred), 7 = bool AND latch (r && pred), 8 = bool AND-NOT latch (r && !pred).
    var acc_kind: u8[>..] = [];
    var acc_expr: u32[>..] = [];
    var acc_pred: u32[>..] = [];
    for _ in 0..count { acc_kind.push(0); acc_expr.push(0); acc_pred.push(0); }
    var acc_count: u32 = 0;
    for id in 1..count {
        let w .= n.words[id];
        if !w.live || w.form != three::Form.past || id as u32 == idx_reg { continue; }
        let nxt_id = threeUnwrapUnderClock(n, w.a, n.clock);
        let nxt = n.words[nxt_id];
        if w.ty == wasmty::boolean {
            if nxt.form == three::Form.operation && nxt.op == core::Op.or_ {
                if nxt.a == id as u32 { acc_kind[id] = 6; acc_expr[id] = nxt.b; acc_count += 1; continue; }
                if nxt.b == id as u32 { acc_kind[id] = 6; acc_expr[id] = nxt.a; acc_count += 1; continue; }
            } else if nxt.form == three::Form.operation && nxt.op == core::Op.and_ {
                if nxt.a == id as u32 { acc_kind[id] = 7; acc_expr[id] = nxt.b; acc_count += 1; continue; }
                if nxt.b == id as u32 { acc_kind[id] = 7; acc_expr[id] = nxt.a; acc_count += 1; continue; }
            } else if nxt.form == three::Form.choose {
                if nxt.c == id as u32 && three::isLitOne(n, nxt.b) {
                    acc_kind[id] = 6; acc_expr[id] = nxt.a; acc_count += 1; continue;
                }
                if nxt.b == id as u32 && three::isLitZero(n, nxt.c) {
                    acc_kind[id] = 7; acc_expr[id] = nxt.a; acc_count += 1; continue;
                }
                if nxt.c == id as u32 && three::isLitZero(n, nxt.b) {
                    acc_kind[id] = 8; acc_expr[id] = nxt.a; acc_count += 1; continue;
                }
                if nxt.a == id as u32 && three::isLitOne(n, nxt.b) {
                    acc_kind[id] = 6; acc_expr[id] = nxt.c; acc_count += 1; continue;
                }
                if nxt.a == id as u32 && three::isLitZero(n, nxt.c) {
                    acc_kind[id] = 7; acc_expr[id] = nxt.b; acc_count += 1; continue;
                }
            }
            return false, Error.none;
        }
        if w.ty != wasmty::u32_ && w.ty != wasmty::i32_ { return false, Error.none; }
        if nxt.form == three::Form.choose {
            let wb = n.words[nxt.b];
            let wc = n.words[nxt.c];
            let cpred = threeUnwrapUnderClock(n, nxt.a, n.clock);
            if nxt.c == id as u32 && wb.form == three::Form.operation && wb.op == core::Op.add {
                if wb.a == id as u32 && three::isLitOne(n, wb.b) {
                    acc_kind[id] = 1; acc_expr[id] = cpred; acc_count += 1; continue;
                }
                if wb.a == id as u32 {
                    acc_kind[id] = 9; acc_expr[id] = wb.b; acc_pred[id] = cpred; acc_count += 1; continue;
                }
                if wb.b == id as u32 {
                    acc_kind[id] = 9; acc_expr[id] = wb.a; acc_pred[id] = cpred; acc_count += 1; continue;
                }
            }
            if nxt.b == id as u32 && wc.form == three::Form.operation && wc.op == core::Op.add {
                if wc.a == id as u32 && three::isLitOne(n, wc.b) {
                    acc_kind[id] = 2; acc_expr[id] = cpred; acc_count += 1; continue;
                }
                if wc.a == id as u32 {
                    acc_kind[id] = 10; acc_expr[id] = wc.b; acc_pred[id] = cpred; acc_count += 1; continue;
                }
                if wc.b == id as u32 {
                    acc_kind[id] = 10; acc_expr[id] = wc.a; acc_pred[id] = cpred; acc_count += 1; continue;
                }
            }
            if nxt.c == id as u32 && wb.form == three::Form.operation && wb.op == core::Op.bit_xor {
                if wb.a == id as u32 {
                    acc_kind[id] = 11; acc_expr[id] = wb.b; acc_pred[id] = cpred; acc_count += 1; continue;
                }
                if wb.b == id as u32 {
                    acc_kind[id] = 11; acc_expr[id] = wb.a; acc_pred[id] = cpred; acc_count += 1; continue;
                }
            }
            if nxt.b == id as u32 && wc.form == three::Form.operation && wc.op == core::Op.bit_xor {
                if wc.a == id as u32 {
                    acc_kind[id] = 12; acc_expr[id] = wc.b; acc_pred[id] = cpred; acc_count += 1; continue;
                }
                if wc.b == id as u32 {
                    acc_kind[id] = 12; acc_expr[id] = wc.a; acc_pred[id] = cpred; acc_count += 1; continue;
                }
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
    if has_sink && acc_count != 0 { return false, Error.none; }
    if !has_sink && acc_count == 0 { return false, Error.none; }
    if !wasm::threeOnly() && !has_sink && acc_count == 1 && p.vstreams_used == 0 {
        var only_acc: i64 = -1;
        for id in 1..count {
            if acc_kind[id] != 0 { only_acc = id; break; }
        }
        if only_acc >= 0 {
            // Defer pure U32 affine range sums to stock O(1) Gauss closed form (`i64.mul`).
            if stream_ids.len == 0 && n.words[only_acc].ty == wasmty::u32_ &&
                (acc_kind[only_acc] == 3 || acc_kind[only_acc] == 4) &&
                threeIsLinearInIdx(n, acc_expr[only_acc], idx_reg, preloop) {
                return false, Error.none;
            }
            // Defer simple 1-stream raw U32 `+`/`^` reductions to stock 4x-unrolled 64B/iter SIMD.
            if stream_ids.len == 1 && slot_stream.len == 1 &&
                p.streams[stream_ids[0]].stride == 4 && slot_off[0] == 0 &&
                n.words[only_acc].ty == wasmty::u32_ &&
                (acc_kind[only_acc] == 3 || acc_kind[only_acc] == 5) &&
                read_slot[acc_expr[only_acc]] == 0 {
                return false, Error.none;
            }
        }
    }

    var simd_uses: u32[>..] = [];
    var checked: u8[>..] = [];
    for _ in 0..count { simd_uses.push(0); checked.push(0); }
    var needs_f32_nan = false;
    if has_sink {
        if !threeSimd32CheckExpr(n, p.sink.payload, idx_reg, preloop, read_slot[..], simd_uses, checked, needs_f32_nan, 0) {
            return false, Error.none;
        }
        if !sink_uncond && !threeSimd32CheckExpr(n, sink_pred, idx_reg, preloop, read_slot[..], simd_uses, checked, needs_f32_nan, 0) {
            return false, Error.none;
        }
    } else {
        for id in 1..count {
            if acc_kind[id] != 0 {
                if !threeSimd32CheckExpr(n, acc_expr[id], idx_reg, preloop, read_slot[..], simd_uses, checked, needs_f32_nan, 0) {
                    return false, Error.none;
                }
                if acc_pred[id] != 0 && !threeSimd32CheckExpr(n, acc_pred[id], idx_reg, preloop, read_slot[..], simd_uses, checked, needs_f32_nan, 0) {
                    return false, Error.none;
                }
            }
        }
    }

    // Emit 4-lane i32x4 / f32x4 main loop + exact scalar tail!
    if dry_run { return true, Error.none; }
    p.vectorized = true;
    let idx_loc = n.words[idx_reg].local;
    let end_loc = local32(g, f);
    threeWord(g, f, n, end_word, 0, need_bool_norm);
    lset(g, end_loc);

    // Pre-reserve exact capacity ahead of both SIMD and scalar tail matching stock.
    var pre_reserved = false;
    if has_sink && sink_uncond && p.sink.exact_push {
        pre_reserved = threeEmitSinkPreReserve(g, f, idx_loc, end_loc, 4, p.sink.cap_16m);
    }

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

    // Hoist canonical F32 NaN constant and preloop splats.
    var needs_canon: bool[>..] = [];
    for _ in 0..count { needs_canon.push(false); }
    if has_sink && sink_elem == wasmty::f32_ {
        threeMarkNeedsCanon(n, p.sink.payload, needs_canon);
    }
    var emit_f32_nan = false;
    if needs_f32_nan && g.s.float_bits_observable {
        for id in 1..count {
            if checked[id] == 1 && needs_canon[id] && n.words[id].form == three::Form.operation &&
                n.words[id].ty == wasmty::f32_ &&
                (isCanonicalF32Op(n.words[id].op) || n.words[id].op == core::Op.min || n.words[id].op == core::Op.max) {
                emit_f32_nan = true;
                break;
            }
        }
    }
    var nan_vloc: u32 = 0xffffffff;
    if emit_f32_nan {
        nan_vloc = local(g, f, VT_v128);
        v128Const4(g, 0x7fc00000);
        lset(g, nan_vloc);
    }
    var vlocals: u32[>..] = [];
    for _ in 0..count { vlocals.push(three::missing); }
    for id in 1..count {
        if checked[id] == 1 && preloop[id] && simd_uses[id] > 0 {
            let vloc = local(g, f, VT_v128);
            if n.words[id].ty == wasmty::f32_ {
                threeWord(g, f, n, id as u32, 0, false);
                simdOp(g, SIMD_f32x4_splat);
            } else if n.words[id].ty == wasmty::boolean {
                i32Const(g, 0);
                threeWord(g, f, n, id as u32, 0, false);
                i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_sub);
                simdOp(g, SIMD_i32x4_splat);
            } else {
                threeWord(g, f, n, id as u32, 0, false);
                simdOp(g, SIMD_i32x4_splat);
            }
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
    for sid in stream_ids[..] {
        let st = p.streams[sid];
        let ptr = local32(g, f);
        if st.base == three::missing {
            let vbase = ensureCheckedGuestView(g, f, st.source, st.stride, st.site);
            lget(g, vbase);
            threeEmitScaledIdx(g, idx_loc, st.stride);
            op(g, OP_i32_add);
        } else if st.zero_base {
            threeEmitScaledIdx(g, idx_loc, st.stride);
        } else {
            lget(g, st.base);
            threeEmitScaledIdx(g, idx_loc, st.stride);
            op(g, OP_i32_add);
        }
        lset(g, ptr);
        stream_ptrs.push(ptr);
    }
    var stream_vecs: u32[>..] = [];
    for _ in 0..slot_stream.len { stream_vecs.push(local(g, f, VT_v128)); }
    var acc_vecs: u32[>..] = [];
    for id in 0..count {
        let k = acc_kind[id];
        if k != 0 {
            let avec = local(g, f, VT_v128);
            i32Const(g, if k == 7 || k == 8 { 0xffffffff } else { 0 });
            simdOp(g, SIMD_i32x4_splat);
            lset(g, avec);
            acc_vecs.push(avec);
        } else {
            acc_vecs.push(three::missing);
        }
    }

    let sh_even: u8[16] = [0, 1, 2, 3, 8, 9, 10, 11, 16, 17, 18, 19, 24, 25, 26, 27];
    let sh_odd: u8[16] = [4, 5, 6, 7, 12, 13, 14, 15, 20, 21, 22, 23, 28, 29, 30, 31];
    let mask_loc = if has_sink && !sink_uncond { local32(g, f) } else { three::missing };
    let pv_loc = if has_sink && !sink_uncond { local(g, f, VT_v128) } else { three::missing };
    let fast_uncond = has_sink && sink_uncond;
    let out_ptr = if fast_uncond { local32(g, f) } else { three::missing };
    let chunk_start = if fast_uncond { local32(g, f) } else { three::missing };
    let chunk_limit = if fast_uncond && !pre_reserved { local32(g, f) } else { simd_limit };
    var chunk_again: u32 = 0;
    var simd_done: u32 = 0;
    var simd_again: u32 = 0;
    if fast_uncond {
        if !pre_reserved {
            chunk_again = open(g, f, OP_loop);
            threeEmitSinkEnsure(g, f, 4, 4);
            let rem_slots = local32(g, f);
            lget(g, f.append_limit);
            lget(g, f.append_length);
            op(g, OP_i32_sub);
            lset(g, rem_slots);
            let rem_trip = local32(g, f);
            lget(g, end_loc);
            lget(g, idx_loc);
            op(g, OP_i32_sub);
            lset(g, rem_trip);
            lget(g, rem_trip);
            lget(g, rem_slots);
            lget(g, rem_trip);
            lget(g, rem_slots);
            op(g, OP_i32_lt_u);
            op(g, OP_select);
            i32Const(g, 4);
            op(g, OP_i32_sub);
            lget(g, idx_loc);
            op(g, OP_i32_add);
            lset(g, chunk_limit);
        }
        lget(g, f.append_base);
        lget(g, f.append_length);
        i32Const(g, 2);
        op(g, OP_i32_shl);
        op(g, OP_i32_add);
        lset(g, out_ptr);
        lget(g, idx_loc);
        lset(g, chunk_start);
        simd_again = open(g, f, OP_loop);
    } else {
        simd_done = open(g, f, OP_block);
        simd_again = open(g, f, OP_loop);
        lget(g, idx_loc); lget(g, simd_limit); op(g, OP_i32_gt_u);
        br(g, f, OP_br_if, simd_done);
    }

    // Load 4 lanes per demanded (stream, offset) slot:
    //   stride == 4: 1x v128.load
    //   stride == 8 (offs 0/4): 2x v128.load + i8x16.shuffle deinterleave
    //   stride in 8..=64: 4-lane scalar gather (unread fields emit zero loads)
    for sid, si in stream_ids[..] {
        let st = p.streams[sid];
        if st.stride == 4 {
            for r in 0..slot_stream.len {
                if slot_stream[r] != si as u32 { continue; }
                lget(g, stream_ptrs[si]);
                simdMemOpMem(g, SIMD_v128_load, 2, 0, st.mem_idx);
                lset(g, stream_vecs[r]);
            }
        } else if st.stride == 8 {
            var all_aligned4 = true;
            for r in 0..slot_stream.len {
                if slot_stream[r] == si as u32 && slot_off[r] != 0 && slot_off[r] != 4 {
                    all_aligned4 = false;
                    break;
                }
            }
            if all_aligned4 {
                let lo = local(g, f, VT_v128);
                let hi = local(g, f, VT_v128);
                lget(g, stream_ptrs[si]);
                simdMemOpMem(g, SIMD_v128_load, 2, 0, st.mem_idx);
                lset(g, lo);
                lget(g, stream_ptrs[si]);
                simdMemOpMem(g, SIMD_v128_load, 2, 16, st.mem_idx);
                lset(g, hi);
                for r in 0..slot_stream.len {
                    if slot_stream[r] != si as u32 { continue; }
                    lget(g, lo);
                    lget(g, hi);
                    simdOp(g, SIMD_i8x16_shuffle);
                    if slot_off[r] == 0 { for b in sh_even[..] { op(g, b); } }
                    else { for b in sh_odd[..] { op(g, b); } }
                    lset(g, stream_vecs[r]);
                }
            } else {
                for r in 0..slot_stream.len {
                    if slot_stream[r] != si as u32 { continue; }
                    let is_f = slot_ty[r] == wasmty::f32_;
                    let ld_op = if is_f { OP_f32_load } else { OP_i32_load };
                    let sp_op = if is_f { SIMD_f32x4_splat } else { SIMD_i32x4_splat };
                    let rp_op = if is_f { SIMD_f32x4_replace_lane } else { SIMD_i32x4_replace_lane };
                    let align: u32 = if ((slot_off[r] | st.stride) & 3) == 0 { 2 } else if ((slot_off[r] | st.stride) & 1) == 0 { 1 } else { 0 };
                    lget(g, stream_ptrs[si]); op(g, ld_op); emitMemArg(g, align, slot_off[r], st.mem_idx); simdOp(g, sp_op);
                    for lane in 1..4 {
                        lget(g, stream_ptrs[si]); op(g, ld_op); emitMemArg(g, align, slot_off[r] + (lane as u32) * st.stride, st.mem_idx);
                        simdLaneOp(g, rp_op, lane as u8);
                    }
                    lset(g, stream_vecs[r]);
                }
            }
        } else {
            for r in 0..slot_stream.len {
                if slot_stream[r] != si as u32 { continue; }
                let is_f = slot_ty[r] == wasmty::f32_;
                let ld_op = if is_f { OP_f32_load } else { OP_i32_load };
                let sp_op = if is_f { SIMD_f32x4_splat } else { SIMD_i32x4_splat };
                let rp_op = if is_f { SIMD_f32x4_replace_lane } else { SIMD_i32x4_replace_lane };
                let align: u32 = if ((slot_off[r] | st.stride) & 3) == 0 { 2 } else if ((slot_off[r] | st.stride) & 1) == 0 { 1 } else { 0 };
                lget(g, stream_ptrs[si]); op(g, ld_op); emitMemArg(g, align, slot_off[r], st.mem_idx); simdOp(g, sp_op);
                for lane in 1..4 {
                    lget(g, stream_ptrs[si]); op(g, ld_op); emitMemArg(g, align, slot_off[r] + (lane as u32) * st.stride, st.mem_idx);
                    simdLaneOp(g, rp_op, lane as u8);
                }
                lset(g, stream_vecs[r]);
            }
        }
    }
    for id in 1..count {
        if checked[id] == 1 && vlocals[id] != three::missing && !preloop[id] &&
            id as u32 != idx_reg && read_slot[id] < 0 {
            let saved = vlocals[id];
            vlocals[id] = three::missing;
            threeSimd32EmitExpr(g, f, n, id as u32, idx_reg, idx_vec, preloop, read_slot[..], stream_vecs[..], vlocals[..], nan_vloc, needs_canon[..]);
            lset(g, saved);
            vlocals[id] = saved;
        }
    }
    if has_sink {
        if sink_uncond {
            lget(g, out_ptr);
            threeSimd32EmitExpr(g, f, n, p.sink.payload, idx_reg, idx_vec, preloop, read_slot[..], stream_vecs[..], vlocals[..], nan_vloc, needs_canon[..]);
            simdMemOp(g, SIMD_v128_store, 2, 0);
            lget(g, out_ptr);
            i32Const(g, 16);
            op(g, OP_i32_add);
            lset(g, out_ptr);
        } else {
            threeSimd32EmitExpr(g, f, n, sink_pred, idx_reg, idx_vec, preloop, read_slot[..], stream_vecs[..], vlocals[..], nan_vloc, needs_canon[..]);
            simdOp(g, SIMD_i32x4_bitmask);
            ltee(g, mask_loc);
            let has_hit = open(g, f, OP_if_);
            let need_cnt = local32(g, f);
            lget(g, mask_loc);
            op(g, OP_i32_popcnt);
            lset(g, need_cnt);
            threeEmitSinkEnsureCount(g, f, need_cnt, 4);
            threeSimd32EmitExpr(g, f, n, p.sink.payload, idx_reg, idx_vec, preloop, read_slot[..], stream_vecs[..], vlocals[..], nan_vloc, needs_canon[..]);
            lset(g, pv_loc);
            lget(g, mask_loc);
            i32Const(g, 15);
            op(g, OP_i32_eq);
            let all_if = open(g, f, OP_if_);
            lget(g, f.append_base);
            lget(g, f.append_length);
            i32Const(g, 2);
            op(g, OP_i32_shl);
            op(g, OP_i32_add);
            lget(g, pv_loc);
            simdMemOp(g, SIMD_v128_store, 2, 0);
            lget(g, f.append_length);
            i32Const(g, 4);
            op(g, OP_i32_add);
            lset(g, f.append_length);
            popCheckedArraysAt(f, all_if);
            op(g, OP_else_);
            let st_op = if sink_elem == wasmty::f32_ { OP_f32_store } else { OP_i32_store };
            let ex_op = if sink_elem == wasmty::f32_ { SIMD_f32x4_extract_lane } else { SIMD_i32x4_extract_lane };
            for lane in 0..4 {
                lget(g, mask_loc);
                i32Const(g, (1 as u32) << (lane as u32));
                op(g, OP_i32_and);
                let l_if = open(g, f, OP_if_);
                lget(g, f.append_base);
                lget(g, f.append_length);
                i32Const(g, 2);
                op(g, OP_i32_shl);
                op(g, OP_i32_add);
                lget(g, pv_loc);
                simdLaneOp(g, ex_op, lane as u8);
                memOp(g, st_op, 2, 0);
                lget(g, f.append_length);
                i32Const(g, 1);
                op(g, OP_i32_add);
                lset(g, f.append_length);
                popCheckedArraysAt(f, l_if);
                close(g, f);
            }
            close(g, f);
            popCheckedArraysAt(f, has_hit);
            close(g, f);
        }
    } else {
        for id in 1..count {
            let k = acc_kind[id];
            if k == 0 { continue; }
            lget(g, acc_vecs[id]);
            threeSimd32EmitExpr(g, f, n, acc_expr[id], idx_reg, idx_vec, preloop, read_slot[..], stream_vecs[..], vlocals[..], nan_vloc, needs_canon[..]);
            if k == 1 {
                simdOp(g, SIMD_i32x4_sub);
            } else if k == 2 {
                simdOp(g, SIMD_v128_not);
                simdOp(g, SIMD_i32x4_sub);
            } else if k == 3 {
                simdOp(g, SIMD_i32x4_add);
            } else if k == 4 {
                simdOp(g, SIMD_i32x4_sub);
            } else if k == 5 {
                simdOp(g, SIMD_v128_xor);
            } else if k == 6 {
                simdOp(g, SIMD_v128_or);
            } else if k == 7 {
                simdOp(g, SIMD_v128_and);
            } else if k == 8 {
                simdOp(g, SIMD_v128_andnot);
            } else if k == 9 || k == 10 {
                threeSimd32EmitExpr(g, f, n, acc_pred[id], idx_reg, idx_vec, preloop, read_slot[..], stream_vecs[..], vlocals[..], nan_vloc, needs_canon[..]);
                simdOp(g, if k == 9 { SIMD_v128_and } else { SIMD_v128_andnot });
                simdOp(g, SIMD_i32x4_add);
            } else {
                threeSimd32EmitExpr(g, f, n, acc_pred[id], idx_reg, idx_vec, preloop, read_slot[..], stream_vecs[..], vlocals[..], nan_vloc, needs_canon[..]);
                simdOp(g, if k == 11 { SIMD_v128_and } else { SIMD_v128_andnot });
                simdOp(g, SIMD_v128_xor);
            }
            lset(g, acc_vecs[id]);
        }
    }
    if simd_uses[idx_reg] > 0 {
        lget(g, idx_vec); lget(g, four_vec); simdOp(g, SIMD_i32x4_add); lset(g, idx_vec);
    }
    for sid, si in stream_ids[..] {
        lget(g, stream_ptrs[si]);
        i32Const(g, p.streams[sid].stride * 4);
        op(g, OP_i32_add);
        lset(g, stream_ptrs[si]);
    }
    if fast_uncond {
        lget(g, idx_loc); i32Const(g, 4); op(g, OP_i32_add); ltee(g, idx_loc);
        lget(g, chunk_limit); op(g, OP_i32_le_u);
        br(g, f, OP_br_if, simd_again);
        close(g, f);
        lget(g, f.append_length);
        lget(g, idx_loc);
        lget(g, chunk_start);
        op(g, OP_i32_sub);
        op(g, OP_i32_add);
        lset(g, f.append_length);
        if !pre_reserved {
            lget(g, idx_loc); lget(g, simd_limit); op(g, OP_i32_le_u);
            br(g, f, OP_br_if, chunk_again);
            close(g, f);
        }
    } else {
        lget(g, idx_loc); i32Const(g, 4); op(g, OP_i32_add); lset(g, idx_loc);
        br(g, f, OP_br, simd_again);
        close(g, f);
        close(g, f);
    }

    if has_sink {
        lget(g, f.append_entry);
        lget(g, f.append_length);
        storeI32(g, rt::entry_length);
    } else {
        // Horizontal reduction from 4 SIMD lanes back into scalar past registers.
        for id in 1..count {
            let k = acc_kind[id];
            if k == 0 { continue; }
            if k == 6 {
                lget(g, n.words[id].local);
                lget(g, acc_vecs[id]);
                simdOp(g, SIMD_v128_any_true);
                op(g, OP_i32_or);
                lset(g, n.words[id].local);
                continue;
            }
            if k == 7 || k == 8 {
                lget(g, n.words[id].local);
                lget(g, acc_vecs[id]);
                simdOp(g, SIMD_i32x4_all_true);
                op(g, OP_i32_and);
                lset(g, n.words[id].local);
                continue;
            }
            let reduce_op = if k == 5 || k == 11 || k == 12 { OP_i32_xor } else { OP_i32_add };
            lget(g, n.words[id].local);
            for lane in 0..4 {
                lget(g, acc_vecs[id]);
                simdLaneOp(g, SIMD_i32x4_extract_lane, lane as u8);
                op(g, reduce_op);
            }
            lset(g, n.words[id].local);
        }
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
// Graph -> 2-lane f64x2 SIMD (exact IEEE-754 F64 streams, latches, sinks)
// ---------------------------------------------------------------------------
fn threeSimdF64SupportedOp(op: core::Op, from_ty: Ty, integers: bool = false) -> bool {
    if integers && three::isWide(from_ty) {
        match op {
            add, sub, mul, neg, equal, not_equal, bit_and, bit_or, bit_xor, bit_not, bit_andnot => { return true; },
            less, less_equal, greater, greater_equal => { return three::isSigned(from_ty); },
            _ => { return false; },
        }
    }
    if from_ty == wasmty::boolean {
        return op == core::Op.and_ || op == core::Op.or_ || op == core::Op.not_;
    }
    if from_ty != wasmty::f64_ { return false; }
    match op {
        add, sub, mul, div, min, max, neg, abs, sqrt, floor, ceil, trunc,
        equal, not_equal, less, less_equal, greater, greater_equal => { return true; },
        _ => { return false; },
    }
}

recursive fn threeSimdF64CheckExpr(n: const three::Net&, id: u32,
                                   preloop: const bool[:], read_slot: const i32[:],
                                   simd_uses: u32[>..]&, checked: u8[>..]&, depth: u32, integers: bool = false) -> bool {
    if depth > 48 || id == 0 { return false; }
    if checked[id] != 0 {
        if checked[id] == 1 { simd_uses[id] += 1; return true; }
        return false;
    }
    let w .= n.words[id];
    if w.ty != wasmty::boolean && w.ty != wasmty::f64_ && !(integers && three::isWide(w.ty)) {
        checked[id] = 2;
        return false;
    }
    if read_slot[id] >= 0 || preloop[id] {
        checked[id] = 1;
        simd_uses[id] += 1;
        return true;
    }
    var ok = false;
    match w.form {
        choose => {
            ok = threeSimdF64CheckExpr(n, w.a, preloop, read_slot, simd_uses, checked, depth + 1, integers) &&
                threeSimdF64CheckExpr(n, w.b, preloop, read_slot, simd_uses, checked, depth + 1, integers) &&
                threeSimdF64CheckExpr(n, w.c, preloop, read_slot, simd_uses, checked, depth + 1, integers);
        },
        operation => {
            let from_ty = n.words[w.a].ty;
            if integers && three::isWide(from_ty) && (w.op == core::Op.shift_left || w.op == core::Op.shift_right || w.op == core::Op.shift_right_signed) {
                ok = preloop[w.b] && threeSimdF64CheckExpr(n, w.a, preloop, read_slot, simd_uses, checked, depth + 1, integers);
            } else if threeSimdF64SupportedOp(w.op, from_ty, integers) {
                ok = threeSimdF64CheckExpr(n, w.a, preloop, read_slot, simd_uses, checked, depth + 1, integers) &&
                    (w.b == 0 || threeSimdF64CheckExpr(n, w.b, preloop, read_slot, simd_uses, checked, depth + 1, integers));
            }
        },
        _ => {},
    }
    checked[id] = if ok { 1 } else { 2 };
    if ok { simd_uses[id] += 1; }
    return ok;
}

recursive fn threeSimdF64EmitExpr(g: Generator&, f: const Fn&, n: const three::Net&, id: u32,
                                  preloop: const bool[:], read_slot: const i32[:],
                                  stream_vecs: const u32[:], vlocals: const u32[:],
                                  nan_vloc: u32, needs_canon: const bool[:]) {
    if vlocals[id] != three::missing { lget(g, vlocals[id]); return; }
    if read_slot[id] >= 0 { lget(g, stream_vecs[read_slot[id]]); return; }
    let w .= n.words[id];
    if preloop[id] {
        if w.ty == wasmty::f64_ {
            threeWord(g, f, n, id, 0, false);
            simdOp(g, SIMD_f64x2_splat);
        } else if three::isWide(w.ty) {
            threeWord(g, f, n, id, 0, false);
            simdOp(g, SIMD_i64x2_splat);
        } else {
            i32Const(g, 0);
            threeWord(g, f, n, id, 0, false);
            i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_sub);
            op(g, OP_i64_extend_i32_s);
            simdOp(g, SIMD_i64x2_splat);
        }
        return;
    }
    match w.form {
        choose => {
            threeSimdF64EmitExpr(g, f, n, w.b, preloop, read_slot, stream_vecs, vlocals, nan_vloc, needs_canon);
            threeSimdF64EmitExpr(g, f, n, w.c, preloop, read_slot, stream_vecs, vlocals, nan_vloc, needs_canon);
            threeSimdF64EmitExpr(g, f, n, w.a, preloop, read_slot, stream_vecs, vlocals, nan_vloc, needs_canon);
            simdOp(g, SIMD_v128_bitselect);
        },
        operation => {
            threeSimdF64EmitExpr(g, f, n, w.a, preloop, read_slot, stream_vecs, vlocals, nan_vloc, needs_canon);
            let wide = three::isWide(n.words[w.a].ty);
            let is_shift = wide && (w.op == core::Op.shift_left || w.op == core::Op.shift_right || w.op == core::Op.shift_right_signed);
            if is_shift {
                threeWord(g, f, n, w.b, 0, false);
                if three::isWide(n.words[w.b].ty) { op(g, OP_i32_wrap_i64); }
            } else if w.b != 0 {
                threeSimdF64EmitExpr(g, f, n, w.b, preloop, read_slot, stream_vecs, vlocals, nan_vloc, needs_canon);
            }
            if wide {
                match w.op {
                    add => { simdOp(g, SIMD_i64x2_add); },
                    sub => { simdOp(g, SIMD_i64x2_sub); },
                    mul => { simdOp(g, SIMD_i64x2_mul); },
                    neg => { simdOp(g, SIMD_i64x2_neg); },
                    equal => { simdOp(g, SIMD_i64x2_eq); },
                    not_equal => { simdOp(g, SIMD_i64x2_ne); },
                    less => { simdOp(g, SIMD_i64x2_lt_s); },
                    less_equal => { simdOp(g, SIMD_i64x2_le_s); },
                    greater => { simdOp(g, SIMD_i64x2_gt_s); },
                    greater_equal => { simdOp(g, SIMD_i64x2_ge_s); },
                    bit_and => { simdOp(g, SIMD_v128_and); },
                    bit_or => { simdOp(g, SIMD_v128_or); },
                    bit_xor => { simdOp(g, SIMD_v128_xor); },
                    bit_not => { simdOp(g, SIMD_v128_not); },
                    bit_andnot => { simdOp(g, SIMD_v128_andnot); },
                    shift_left => { simdOp(g, SIMD_i64x2_shl); },
                    shift_right => { simdOp(g, if three::isSigned(w.ty) { SIMD_i64x2_shr_s } else { SIMD_i64x2_shr_u }); },
                    shift_right_signed => { simdOp(g, SIMD_i64x2_shr_s); },
                    _ => { assert(false); },
                }
                return;
            }
            let canon = needs_canon[id];
            match w.op {
                add => { simdOp(g, SIMD_f64x2_add); if canon { threeCanonicalizeF64x2(g, f, nan_vloc); } },
                sub => { simdOp(g, SIMD_f64x2_sub); if canon { threeCanonicalizeF64x2(g, f, nan_vloc); } },
                mul => { simdOp(g, SIMD_f64x2_mul); if canon { threeCanonicalizeF64x2(g, f, nan_vloc); } },
                div => { simdOp(g, SIMD_f64x2_div); if canon { threeCanonicalizeF64x2(g, f, nan_vloc); } },
                min => { simdOp(g, THREE_SIMD_f64x2_min); if canon { threeCanonicalizeF64x2(g, f, nan_vloc); } },
                max => { simdOp(g, THREE_SIMD_f64x2_max); if canon { threeCanonicalizeF64x2(g, f, nan_vloc); } },
                neg => { simdOp(g, SIMD_f64x2_neg); },
                abs => { simdOp(g, SIMD_f64x2_abs); },
                sqrt => { simdOp(g, SIMD_f64x2_sqrt); if canon { threeCanonicalizeF64x2(g, f, nan_vloc); } },
                floor => { simdOp(g, SIMD_f64x2_floor); if canon { threeCanonicalizeF64x2(g, f, nan_vloc); } },
                ceil => { simdOp(g, SIMD_f64x2_ceil); if canon { threeCanonicalizeF64x2(g, f, nan_vloc); } },
                trunc => { simdOp(g, SIMD_f64x2_trunc); if canon { threeCanonicalizeF64x2(g, f, nan_vloc); } },
                equal => { simdOp(g, SIMD_f64x2_eq); },
                not_equal => { simdOp(g, SIMD_f64x2_ne); },
                less => { simdOp(g, SIMD_f64x2_lt); },
                less_equal => { simdOp(g, SIMD_f64x2_le); },
                greater => { simdOp(g, SIMD_f64x2_gt); },
                greater_equal => { simdOp(g, SIMD_f64x2_ge); },
                and_ => { simdOp(g, SIMD_v128_and); },
                or_ => { simdOp(g, SIMD_v128_or); },
                not_ => { simdOp(g, SIMD_v128_not); },
                _ => { assert(false); },
            }
        },
        _ => { assert(false); },
    }
}

fn threeTrySimdF64(g: Generator&, f: Fn&, n: three::Net&, p: ThreePlan&,
                   preloop: const bool[:], loop_uses: const u32[:], init_seed: const u32[:],
                   top_guard: bool, failure_word: u32, need_bool_norm: bool,
                   dry_run: bool = false) -> bool, Error {
    if wasm::memory64Enabled() || !top_guard || failure_word != 0 || n.clock == 0 { return false, Error.none; }
    let has_sink = p.sink.port != 0;
    var sink_pred: u32 = 0;
    var sink_uncond = false;
    if has_sink {
        if mayFork(g, f) || (!dry_run && (f.append_slot == 0xffffffff || f.append_slot != w(g, p.sink.handle, 0))) ||
            (dry_run && f.append_slot != 0xffffffff) {
            return false, Error.none;
        }
        if g.types.node(p.sink.ty).a != wasmty::f64_ { return false, Error.none; }
        sink_pred = threeUnwrapUnderClock(n, p.sink.present, n.clock);
        sink_uncond = p.sink.present == n.clock || sink_pred == p.yes;
    }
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
    if threeConstTripLt(n, init_seed[idx_reg], end_word, 2) { return false, Error.none; }

    var read_slot: i32[>..] = [];
    for _ in 0..count { read_slot.push(-1); }
    var stream_ids: u32[>..] = [];
    var slot_stream: u32[>..] = [];
    var slot_off: u32[>..] = [];
    var any_f64_read = false;
    for read in p.reads[..] {
        let live_item = n.words[read.item].live;
        let has_inv = read.invalid != 0 && !three::isLitZero(n, read.invalid);
        if !live_item && !has_inv { continue; }
        let st = p.streams[read.stream];
        if read.index != idx_reg || !threeEndLeStream(n, end_word, st.length) { return false, Error.none; }
        if live_item && read.valid != n.clock {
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
        if has_inv {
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
        if !live_item { continue; }
        if n.words[read.item].ty != wasmty::f64_ { return false, Error.none; }
        let guest_view = st.base == three::missing && tagOf(g, st.source.ty) == wasmty::Tag.view &&
            viewMemKind(g, f, st.source) == 0;
        let dry_base = dry_run && (tagOf(g, st.source.ty) == wasmty::Tag.array ||
            (tagOf(g, st.source.ty) == wasmty::Tag.view && viewMemKind(g, f, st.source) <= 1));
        if (st.base == three::missing && !guest_view && !dry_base) ||
            st.stride < 8 || st.stride > 64 || read.offset + 8 > st.stride {
            return false, Error.none;
        }
        any_f64_read = true;
        var sidx: i32 = -1;
        for existing, i in stream_ids[..] {
            if existing == read.stream { sidx = i as i32; break; }
        }
        if sidx < 0 { sidx = stream_ids.len as i32; stream_ids.push(read.stream); }
        var found: i32 = -1;
        for fi in 0..slot_stream.len {
            if slot_stream[fi] == sidx as u32 && slot_off[fi] == read.offset { found = fi as i32; break; }
        }
        if found < 0 {
            found = slot_stream.len as i32;
            slot_stream.push(sidx as u32);
            slot_off.push(read.offset);
        }
        read_slot[read.item] = found;
    }
    if !any_f64_read && !has_sink { return false, Error.none; }

    var acc_kind: u8[>..] = [];
    var acc_expr: u32[>..] = [];
    for _ in 0..count { acc_kind.push(0); acc_expr.push(0); }
    var acc_count: u32 = 0;
    for id in 1..count {
        let w .= n.words[id];
        if !w.live || w.form != three::Form.past || id as u32 == idx_reg { continue; }
        let nxt_id = threeUnwrapUnderClock(n, w.a, n.clock);
        let nxt = n.words[nxt_id];
        if w.ty == wasmty::boolean {
            if nxt.form == three::Form.operation && nxt.op == core::Op.or_ {
                if nxt.a == id as u32 { acc_kind[id] = 6; acc_expr[id] = nxt.b; acc_count += 1; continue; }
                if nxt.b == id as u32 { acc_kind[id] = 6; acc_expr[id] = nxt.a; acc_count += 1; continue; }
            } else if nxt.form == three::Form.operation && nxt.op == core::Op.and_ {
                if nxt.a == id as u32 { acc_kind[id] = 7; acc_expr[id] = nxt.b; acc_count += 1; continue; }
                if nxt.b == id as u32 { acc_kind[id] = 7; acc_expr[id] = nxt.a; acc_count += 1; continue; }
            } else if nxt.form == three::Form.choose {
                if nxt.c == id as u32 && three::isLitOne(n, nxt.b) { acc_kind[id] = 6; acc_expr[id] = nxt.a; acc_count += 1; continue; }
                if nxt.b == id as u32 && three::isLitZero(n, nxt.c) { acc_kind[id] = 7; acc_expr[id] = nxt.a; acc_count += 1; continue; }
                if nxt.c == id as u32 && three::isLitZero(n, nxt.b) { acc_kind[id] = 8; acc_expr[id] = nxt.a; acc_count += 1; continue; }
                if nxt.a == id as u32 && three::isLitOne(n, nxt.b) { acc_kind[id] = 6; acc_expr[id] = nxt.c; acc_count += 1; continue; }
                if nxt.a == id as u32 && three::isLitZero(n, nxt.c) { acc_kind[id] = 7; acc_expr[id] = nxt.b; acc_count += 1; continue; }
            }
            return false, Error.none;
        }
        if (w.ty == wasmty::u32_ || w.ty == wasmty::i32_) && nxt.form == three::Form.choose {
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
        }
        return false, Error.none;
    }
    if has_sink && acc_count != 0 { return false, Error.none; }
    if !has_sink && acc_count == 0 { return false, Error.none; }
    if !wasm::threeOnly() && !has_sink && acc_count == 1 && p.vstreams_used == 0 {
        var only_acc: i64 = -1;
        for id in 1..count {
            if acc_kind[id] != 0 { only_acc = id; break; }
        }
        if only_acc >= 0 {
            // Defer pure U32 affine range sums to stock O(1) Gauss closed form (`i64.mul`).
            if stream_ids.len == 0 && n.words[only_acc].ty == wasmty::u32_ &&
                (acc_kind[only_acc] == 3 || acc_kind[only_acc] == 4) &&
                threeIsLinearInIdx(n, acc_expr[only_acc], idx_reg, preloop) {
                return false, Error.none;
            }
            // Defer simple 1-stream raw U32 `+`/`^` reductions to stock 4x-unrolled 64B/iter SIMD.
            if stream_ids.len == 1 && slot_stream.len == 1 &&
                p.streams[stream_ids[0]].stride == 4 && slot_off[0] == 0 &&
                n.words[only_acc].ty == wasmty::u32_ &&
                (acc_kind[only_acc] == 3 || acc_kind[only_acc] == 5) &&
                read_slot[acc_expr[only_acc]] == 0 {
                return false, Error.none;
            }
        }
    }

    var simd_uses: u32[>..] = [];
    var checked: u8[>..] = [];
    for _ in 0..count { simd_uses.push(0); checked.push(0); }
    if has_sink {
        if !threeSimdF64CheckExpr(n, p.sink.payload, preloop, read_slot[..], simd_uses, checked, 0) { return false, Error.none; }
        if !sink_uncond && !threeSimdF64CheckExpr(n, sink_pred, preloop, read_slot[..], simd_uses, checked, 0) { return false, Error.none; }
    } else {
        for id in 1..count {
            if acc_kind[id] != 0 && !threeSimdF64CheckExpr(n, acc_expr[id], preloop, read_slot[..], simd_uses, checked, 0) {
                return false, Error.none;
            }
        }
    }

    if dry_run { return true, Error.none; }
    p.vectorized = true;
    let idx_loc = n.words[idx_reg].local;
    let end_loc = local32(g, f);
    threeWord(g, f, n, end_word, 0, need_bool_norm);
    lset(g, end_loc);

    // Pre-reserve exact capacity ahead of both SIMD and scalar tail matching stock.
    var pre_reserved = false;
    if has_sink && sink_uncond && p.sink.exact_push {
        pre_reserved = threeEmitSinkPreReserve(g, f, idx_loc, end_loc, 8, p.sink.cap_16m);
    }

    lget(g, end_loc);
    i32Const(g, 2);
    op(g, OP_i32_ge_u);
    let has_two = open(g, f, OP_if_);
    let simd_limit = local32(g, f);
    lget(g, end_loc);
    i32Const(g, 2);
    op(g, OP_i32_sub);
    lset(g, simd_limit);

    lget(g, idx_loc);
    lget(g, simd_limit);
    op(g, OP_i32_le_u);
    let has_iter = open(g, f, OP_if_);

    var needs_canon: bool[>..] = [];
    for _ in 0..count { needs_canon.push(false); }
    if has_sink {
        threeMarkNeedsCanon(n, p.sink.payload, needs_canon);
    }
    var emit_f64_nan = false;
    if g.s.float_bits_observable {
        for id in 1..count {
            if checked[id] == 1 && needs_canon[id] && n.words[id].form == three::Form.operation &&
                n.words[id].ty == wasmty::f64_ {
                match n.words[id].op {
                    add, sub, mul, div, min, max, sqrt, floor, ceil, trunc => { emit_f64_nan = true; break; },
                    _ => {},
                }
            }
        }
    }
    var nan_vloc: u32 = 0xffffffff;
    if emit_f64_nan {
        nan_vloc = local(g, f, VT_v128);
        v128ConstWords(g, 0, 0x7ff80000, 0, 0x7ff80000);
        lset(g, nan_vloc);
    }

    var vlocals: u32[>..] = [];
    for _ in 0..count { vlocals.push(three::missing); }
    for id in 1..count {
        if checked[id] == 1 && preloop[id] && simd_uses[id] > 0 {
            let vloc = local(g, f, VT_v128);
            if n.words[id].ty == wasmty::f64_ {
                threeWord(g, f, n, id as u32, 0, false);
                simdOp(g, SIMD_f64x2_splat);
            } else {
                i32Const(g, 0);
                threeWord(g, f, n, id as u32, 0, false);
                i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_sub);
                op(g, OP_i64_extend_i32_s);
                simdOp(g, SIMD_i64x2_splat);
            }
            lset(g, vloc);
            vlocals[id] = vloc;
        }
    }
    for id in 1..count {
        if checked[id] == 1 && vlocals[id] == three::missing && !preloop[id] &&
            read_slot[id] < 0 && simd_uses[id] > 1 {
            vlocals[id] = local(g, f, VT_v128);
        }
    }
    var stream_ptrs: u32[>..] = [];
    for sid in stream_ids[..] {
        let st = p.streams[sid];
        let ptr = local32(g, f);
        if st.base == three::missing {
            let vbase = ensureCheckedGuestView(g, f, st.source, st.stride, st.site);
            lget(g, vbase);
            threeEmitScaledIdx(g, idx_loc, st.stride);
            op(g, OP_i32_add);
        } else if st.zero_base {
            threeEmitScaledIdx(g, idx_loc, st.stride);
        } else {
            lget(g, st.base);
            threeEmitScaledIdx(g, idx_loc, st.stride);
            op(g, OP_i32_add);
        }
        lset(g, ptr);
        stream_ptrs.push(ptr);
    }
    var stream_vecs: u32[>..] = [];
    for _ in 0..slot_stream.len { stream_vecs.push(local(g, f, VT_v128)); }
    var acc_vecs: u32[>..] = [];
    for id in 0..count {
        let k = acc_kind[id];
        if k == 6 || k == 7 || k == 8 {
            let avec = local(g, f, VT_v128);
            i64Const(g, if k == 6 { 0 } else { -1 });
            simdOp(g, SIMD_i64x2_splat);
            lset(g, avec);
            acc_vecs.push(avec);
        } else {
            acc_vecs.push(three::missing);
        }
    }
    let mask_loc = if has_sink && !sink_uncond { local32(g, f) } else { three::missing };
    let pv_loc = if has_sink && !sink_uncond { local(g, f, VT_v128) } else { three::missing };
    let fast_uncond = has_sink && sink_uncond;
    let out_ptr = if fast_uncond { local32(g, f) } else { three::missing };
    let chunk_start = if fast_uncond { local32(g, f) } else { three::missing };
    let chunk_limit = if fast_uncond && !pre_reserved { local32(g, f) } else { simd_limit };
    var chunk_again: u32 = 0;
    var simd_done: u32 = 0;
    var simd_again: u32 = 0;
    if fast_uncond {
        if !pre_reserved {
            chunk_again = open(g, f, OP_loop);
            threeEmitSinkEnsure(g, f, 2, 8);
            let rem_slots = local32(g, f);
            lget(g, f.append_limit);
            lget(g, f.append_length);
            op(g, OP_i32_sub);
            lset(g, rem_slots);
            let rem_trip = local32(g, f);
            lget(g, end_loc);
            lget(g, idx_loc);
            op(g, OP_i32_sub);
            lset(g, rem_trip);
            lget(g, rem_trip);
            lget(g, rem_slots);
            lget(g, rem_trip);
            lget(g, rem_slots);
            op(g, OP_i32_lt_u);
            op(g, OP_select);
            i32Const(g, 2);
            op(g, OP_i32_sub);
            lget(g, idx_loc);
            op(g, OP_i32_add);
            lset(g, chunk_limit);
        }
        lget(g, f.append_base);
        lget(g, f.append_length);
        i32Const(g, 3);
        op(g, OP_i32_shl);
        op(g, OP_i32_add);
        lset(g, out_ptr);
        lget(g, idx_loc);
        lset(g, chunk_start);
        simd_again = open(g, f, OP_loop);
    } else {
        simd_done = open(g, f, OP_block);
        simd_again = open(g, f, OP_loop);
        lget(g, idx_loc); lget(g, simd_limit); op(g, OP_i32_gt_u);
        br(g, f, OP_br_if, simd_done);
    }

    for sid, si in stream_ids[..] {
        let st = p.streams[sid];
        if st.stride == 8 {
            for r in 0..slot_stream.len {
                if slot_stream[r] != si as u32 { continue; }
                lget(g, stream_ptrs[si]);
                simdMemOpMem(g, SIMD_v128_load, 3, 0, st.mem_idx);
                lset(g, stream_vecs[r]);
            }
        } else {
            for r in 0..slot_stream.len {
                if slot_stream[r] != si as u32 { continue; }
                let align: u32 = if ((slot_off[r] | st.stride) & 7) == 0 { 3 } else if ((slot_off[r] | st.stride) & 3) == 0 { 2 } else { 0 };
                lget(g, stream_ptrs[si]); op(g, OP_f64_load); emitMemArg(g, align, slot_off[r], st.mem_idx); simdOp(g, SIMD_f64x2_splat);
                lget(g, stream_ptrs[si]); op(g, OP_f64_load); emitMemArg(g, align, slot_off[r] + st.stride, st.mem_idx); simdLaneOp(g, SIMD_f64x2_replace_lane, 1);
                lset(g, stream_vecs[r]);
            }
        }
    }
    for id in 1..count {
        if checked[id] == 1 && vlocals[id] != three::missing && !preloop[id] && read_slot[id] < 0 {
            let saved = vlocals[id];
            vlocals[id] = three::missing;
            threeSimdF64EmitExpr(g, f, n, id as u32, preloop, read_slot[..], stream_vecs[..], vlocals[..], nan_vloc, needs_canon[..]);
            lset(g, saved);
            vlocals[id] = saved;
        }
    }
    if has_sink {
        if sink_uncond {
            lget(g, out_ptr);
            threeSimdF64EmitExpr(g, f, n, p.sink.payload, preloop, read_slot[..], stream_vecs[..], vlocals[..], nan_vloc, needs_canon[..]);
            simdMemOp(g, SIMD_v128_store, 3, 0);
            lget(g, out_ptr);
            i32Const(g, 16);
            op(g, OP_i32_add);
            lset(g, out_ptr);
        } else {
            threeSimdF64EmitExpr(g, f, n, sink_pred, preloop, read_slot[..], stream_vecs[..], vlocals[..], nan_vloc, needs_canon[..]);
            simdOp(g, SIMD_i64x2_bitmask);
            ltee(g, mask_loc);
            let has_hit = open(g, f, OP_if_);
            let need_cnt = local32(g, f);
            lget(g, mask_loc);
            op(g, OP_i32_popcnt);
            lset(g, need_cnt);
            threeEmitSinkEnsureCount(g, f, need_cnt, 8);
            threeSimdF64EmitExpr(g, f, n, p.sink.payload, preloop, read_slot[..], stream_vecs[..], vlocals[..], nan_vloc, needs_canon[..]);
            lset(g, pv_loc);
            lget(g, mask_loc);
            i32Const(g, 3);
            op(g, OP_i32_eq);
            let all_if = open(g, f, OP_if_);
            lget(g, f.append_base);
            lget(g, f.append_length);
            i32Const(g, 3);
            op(g, OP_i32_shl);
            op(g, OP_i32_add);
            lget(g, pv_loc);
            simdMemOp(g, SIMD_v128_store, 3, 0);
            lget(g, f.append_length);
            i32Const(g, 2);
            op(g, OP_i32_add);
            lset(g, f.append_length);
            popCheckedArraysAt(f, all_if);
            op(g, OP_else_);
            for lane in 0..2 {
                lget(g, mask_loc);
                i32Const(g, (1 as u32) << (lane as u32));
                op(g, OP_i32_and);
                let l_if = open(g, f, OP_if_);
                lget(g, f.append_base);
                lget(g, f.append_length);
                i32Const(g, 3);
                op(g, OP_i32_shl);
                op(g, OP_i32_add);
                lget(g, pv_loc);
                simdLaneOp(g, SIMD_f64x2_extract_lane, lane as u8);
                memOp(g, OP_f64_store, 3, 0);
                lget(g, f.append_length);
                i32Const(g, 1);
                op(g, OP_i32_add);
                lset(g, f.append_length);
                popCheckedArraysAt(f, l_if);
                close(g, f);
            }
            close(g, f);
            popCheckedArraysAt(f, has_hit);
            close(g, f);
        }
    } else {
        for id in 1..count {
            let k = acc_kind[id];
            if k == 0 { continue; }
            if k == 1 || k == 2 {
                lget(g, n.words[id].local);
                threeSimdF64EmitExpr(g, f, n, acc_expr[id], preloop, read_slot[..], stream_vecs[..], vlocals[..], nan_vloc, needs_canon[..]);
                if k == 2 { simdOp(g, SIMD_v128_not); }
                simdOp(g, SIMD_i64x2_bitmask);
                op(g, OP_i32_popcnt);
                op(g, OP_i32_add);
                lset(g, n.words[id].local);
            } else {
                lget(g, acc_vecs[id]);
                threeSimdF64EmitExpr(g, f, n, acc_expr[id], preloop, read_slot[..], stream_vecs[..], vlocals[..], nan_vloc, needs_canon[..]);
                if k == 6 { simdOp(g, SIMD_v128_or); }
                else if k == 7 { simdOp(g, SIMD_v128_and); }
                else { simdOp(g, SIMD_v128_andnot); }
                lset(g, acc_vecs[id]);
            }
        }
    }
    for sid, si in stream_ids[..] {
        lget(g, stream_ptrs[si]);
        i32Const(g, p.streams[sid].stride * 2);
        op(g, OP_i32_add);
        lset(g, stream_ptrs[si]);
    }
    if fast_uncond {
        lget(g, idx_loc); i32Const(g, 2); op(g, OP_i32_add); ltee(g, idx_loc);
        lget(g, chunk_limit); op(g, OP_i32_le_u);
        br(g, f, OP_br_if, simd_again);
        close(g, f);
        lget(g, f.append_length);
        lget(g, idx_loc);
        lget(g, chunk_start);
        op(g, OP_i32_sub);
        op(g, OP_i32_add);
        lset(g, f.append_length);
        if !pre_reserved {
            lget(g, idx_loc); lget(g, simd_limit); op(g, OP_i32_le_u);
            br(g, f, OP_br_if, chunk_again);
            close(g, f);
        }
    } else {
        lget(g, idx_loc); i32Const(g, 2); op(g, OP_i32_add); lset(g, idx_loc);
        br(g, f, OP_br, simd_again);
        close(g, f);
        close(g, f);
    }

    if has_sink {
        lget(g, f.append_entry);
        lget(g, f.append_length);
        storeI32(g, rt::entry_length);
    } else {
        for id in 1..count {
            let k = acc_kind[id];
            if k == 6 {
                lget(g, n.words[id].local);
                lget(g, acc_vecs[id]);
                simdOp(g, SIMD_v128_any_true);
                op(g, OP_i32_or);
                lset(g, n.words[id].local);
            } else if k == 7 || k == 8 {
                lget(g, n.words[id].local);
                lget(g, acc_vecs[id]);
                simdOp(g, SIMD_i64x2_all_true);
                op(g, OP_i32_and);
                lset(g, n.words[id].local);
            }
        }
    }

    popCheckedArraysAt(f, has_iter);
    close(g, f);
    popCheckedArraysAt(f, has_two);
    close(g, f);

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

fn threeIsBoundedLen(word: u32, len_word: u32, extra_lens: const u32[:]) -> bool {
    if word == len_word { return true; }
    for el in extra_lens { if word == el { return true; } }
    return false;
}

// 3-valued abstract evaluation under the interior window invariant:
// idx >= max_behind AND idx + max_ahead < end_word (<= each extra_lens[i]), and any wide lag-k
// U8->U32/I32 history register holds a value in [0..255].
// Returns 0 = FALSE, 1 = TRUE, 2 = UNKNOWN.
fn threeEvalInterior(n: const three::Net&, idx_reg: u32, len_word: u32,
                     max_behind: i32, max_ahead: i32,
                     hist_lag_wide: const i32[:], out: u8[>..]&,
                     extra_lens: const u32[:] = []) {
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
                // Compare (idx + d) against stream_len / bounded end_word.
                let ok_l, dl = threeMatchIdxOffset(n, w.a, idx_reg);
                if ok_l && threeIsBoundedLen(w.b, len_word, extra_lens) && dl >= -max_behind && dl <= max_ahead {
                    if w.op == core::Op.less || w.op == core::Op.less_equal || w.op == core::Op.not_equal {
                        out[id] = 1;
                    } else {
                        out[id] = 0;
                    }
                    continue;
                }
                let ok_r, dr = threeMatchIdxOffset(n, w.b, idx_reg);
                if ok_r && threeIsBoundedLen(w.a, len_word, extra_lens) && dr >= -max_behind && dr <= max_ahead {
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
        return op == core::Op.and_ || op == core::Op.or_ || op == core::Op.not_ ||
            op == core::Op.equal || op == core::Op.not_equal || op == core::Op.bit_xor;
    }
    if from_ty != wasmty::u8_ && from_ty != wasmty::i8_ { return false; }
    match op {
        equal, not_equal, less, less_equal, greater, greater_equal,
        add, sub, min, max, bit_and, bit_or, bit_xor, bit_not, bit_andnot => { return true; },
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

// Find a `less(past_u32, preloop_bound)` leaf inside a loop clock expression.
recursive fn threeFindLessBound(n: const three::Net&, id: u32, preloop: const bool[:], depth: u32 = 0) -> u32 {
    if depth > 12 || id == 0 { return 0; }
    let w .= n.words[id];
    if w.form == three::Form.operation && w.op == core::Op.less && preloop[w.b] &&
        n.words[w.a].form == three::Form.past && n.words[w.a].ty == wasmty::u32_ {
        return id;
    }
    if w.form == three::Form.operation && (w.op == core::Op.and_ || w.op == core::Op.or_) {
        let a = threeFindLessBound(n, w.a, preloop, depth + 1);
        if a != 0 { return a; }
        return threeFindLessBound(n, w.b, preloop, depth + 1);
    }
    if w.form == three::Form.choose {
        if three::isLitZero(n, w.b) { return threeFindLessBound(n, w.c, preloop, depth + 1); }
        let a = threeFindLessBound(n, w.b, preloop, depth + 1);
        if a != 0 { return a; }
        return threeFindLessBound(n, w.c, preloop, depth + 1);
    }
    return 0;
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
        if w.form == three::Form.operation && w.op == core::Op.and_ {
            if threeBoolImplies(n, clock, w.a) { cur = w.b; continue; }
            if threeBoolImplies(n, clock, w.b) { cur = w.a; continue; }
            break;
        }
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
// Marks used delta slots in `used_deltas[delta + 15]` (0..30 = stream 0, 31..33 = streams 1..3, 34 = toggle)
// and counts SIMD uses in `simd_uses[id]`.
fn threeByteShift(n: const three::Net&, id: u32) -> bool {
    let w .= n.words[id];
    return w.form == three::Form.operation && (w.op == core::Op.shift_left || w.op == core::Op.shift_right) &&
        w.ty == wasmty::u8_ && n.words[w.a].ty == wasmty::u8_ && three::isLiteral(n, w.b) && n.words[w.b].a < 8;
}
recursive fn threeSimdCheckExpr(n: const three::Net&, id: u32,
                                preloop: const bool[:], interior: const u8[:],
                                read_delta: const i32[:], hist_lag: const i32[:],
                                hist_lag_wide: const i32[:],
                                used_deltas: bool[35]&, simd_uses: u32[>..]&,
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
            } else if threeByteShift(n, id) {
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
                               chunk_locs: const u32[35]&, vlocals: const u32[:],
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
            let is_bool_op = n.words[w.a].ty == wasmty::boolean;
            let signed = n.words[w.a].ty == wasmty::i8_;
            threeSimdEmitExpr(g, f, n, w.a, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
            if threeByteShift(n, id) {
                i32Const(g, n.words[w.b].a);
                simdOp(g, if w.op == core::Op.shift_left { SIMD_i8x16_shl } else { SIMD_i8x16_shr_u });
                return;
            }
            if w.b != 0 {
                threeSimdEmitExpr(g, f, n, w.b, preloop, interior, read_delta, hist_lag, hist_lag_wide, chunk_locs, vlocals, vmasks);
            }
            match w.op {
                equal => { simdOp(g, SIMD_i8x16_eq); },
                not_equal => { simdOp(g, if is_bool_op { SIMD_v128_xor } else { SIMD_i8x16_ne }); },
                less => { simdOp(g, if signed { SIMD_i8x16_lt_s } else { SIMD_i8x16_lt_u }); },
                less_equal => { simdOp(g, if signed { SIMD_i8x16_le_s } else { SIMD_i8x16_le_u }); },
                greater => { simdOp(g, if signed { SIMD_i8x16_gt_s } else { SIMD_i8x16_gt_u }); },
                greater_equal => { simdOp(g, if signed { SIMD_i8x16_ge_s } else { SIMD_i8x16_ge_u }); },
                add => { simdOp(g, SIMD_i8x16_add); },
                sub => { simdOp(g, SIMD_i8x16_sub); },
                min => { simdOp(g, if signed { THREE_SIMD_i8x16_min_s } else { SIMD_i8x16_min_u }); },
                max => { simdOp(g, if signed { THREE_SIMD_i8x16_max_s } else { SIMD_i8x16_max_u }); },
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

fn threeV128ConstBytes(g: Generator&, bytes: const u8[:], base: i64 = 0) {
    var words: u32[4] = [0; 4];
    for wi in 0..4 {
        let off = base + (wi as i64) * 4;
        words[wi] = (bytes[off] as u32) |
            ((bytes[off + 1] as u32) << 8) |
            ((bytes[off + 2] as u32) << 16) |
            ((bytes[off + 3] as u32) << 24);
    }
    v128ConstWords(g, words[0], words[1], words[2], words[3]);
}

// Classify a 256-bit byte membership table `bits[0..32]` (bit `b & 7` of `bits[b >> 3]`):
//   0 = all false (0 ops), 1 = all true (0 ops),
//   2 = b >= 128 (0 ops for bitmask, 1 op for full mask),
//   3 = b < 128  (1 op),
//   4 = ASCII-only (hi == 0, 6 ops), 5 = complement of ASCII-only (hi == 0xff, 6 ops),
//   6 = high-only (lo == 0, 7 ops), 7 = complement of high-only (lo == 0xff, 7 ops),
//   8 = arbitrary 256-bit set (9 ops).
fn threeAnalyzeByteSet256(bits: const u8[:], base: i64 = 0) -> u8, u32 {
    var lo_zero = true;
    var lo_one = true;
    var hi_zero = true;
    var hi_one = true;
    for i in 0..16 {
        let b = bits[base + i];
        if b != 0 { lo_zero = false; }
        if b != 0xff { lo_one = false; }
    }
    for i in 16..32 {
        let b = bits[base + i];
        if b != 0 { hi_zero = false; }
        if b != 0xff { hi_one = false; }
    }
    if lo_zero && hi_zero { return 0, 0; }
    if lo_one && hi_one { return 1, 0; }
    if lo_zero && hi_one { return 2, 0; }
    if lo_one && hi_zero { return 3, 1; }
    if hi_zero { return 4, 6; }
    if hi_one { return 5, 6; }
    if lo_zero { return 6, 7; }
    if lo_one { return 7, 7; }
    return 8, 9;
}

fn threeHoistByteSetShared(g: Generator&, f: Fn&, need_swizzle: bool, need_s16: bool,
                           pow2_loc: u32&, m7_loc: u32&, s16_loc: u32&) {
    if need_swizzle && pow2_loc == three::missing {
        pow2_loc = local(g, f, VT_v128);
        let pow2: u8[16] = [1, 2, 4, 8, 16, 32, 64, 128, 0, 0, 0, 0, 0, 0, 0, 0];
        threeV128ConstBytes(g, pow2[..], 0);
        lset(g, pow2_loc);
        m7_loc = local(g, f, VT_v128);
        v128Const4(g, 0x07070707);
        lset(g, m7_loc);
    }
    if need_s16 && s16_loc == three::missing {
        s16_loc = local(g, f, VT_v128);
        v128Const4(g, 0x10101010);
        lset(g, s16_loc);
    }
}

fn threeHoistByteSetTables(g: Generator&, f: Fn&, kind: u8, bits: const u8[:], base: i64,
                           lo_loc: u32&, hi_loc: u32&) {
    lo_loc = three::missing;
    hi_loc = three::missing;
    if kind == 4 || kind == 8 {
        lo_loc = local(g, f, VT_v128);
        threeV128ConstBytes(g, bits, base);
        lset(g, lo_loc);
    } else if kind == 5 {
        var inv: u8[16] = [0; 16];
        for i in 0..16 { inv[i] = ~bits[base + i]; }
        lo_loc = local(g, f, VT_v128);
        threeV128ConstBytes(g, inv[..], 0);
        lset(g, lo_loc);
    }
    if kind == 6 || kind == 8 {
        hi_loc = local(g, f, VT_v128);
        threeV128ConstBytes(g, bits, base + 16);
        lset(g, hi_loc);
    } else if kind == 7 {
        var inv: u8[16] = [0; 16];
        for i in 0..16 { inv[i] = ~bits[base + 16 + i]; }
        hi_loc = local(g, f, VT_v128);
        threeV128ConstBytes(g, inv[..], 0);
        lset(g, hi_loc);
    }
}

fn threeEmitByteSetMask(g: Generator&, f: Fn&, byte_vec: u32, kind: u8,
                        lo_loc: u32, hi_loc: u32, pow2_loc: u32, m7_loc: u32, s16_loc: u32,
                        for_bitmask: bool) {
    if kind == 0 {
        i32Const(g, 0); simdOp(g, SIMD_i8x16_splat); return;
    }
    if kind == 1 {
        i32Const(g, 0xff); simdOp(g, SIMD_i8x16_splat); return;
    }
    if kind == 2 {
        lget(g, byte_vec);
        if !for_bitmask {
            i32Const(g, 0); simdOp(g, SIMD_i8x16_splat); simdOp(g, SIMD_i8x16_lt_s);
        }
        return;
    }
    if kind == 3 {
        lget(g, byte_vec);
        if for_bitmask {
            simdOp(g, SIMD_v128_not);
        } else {
            i32Const(g, 0); simdOp(g, SIMD_i8x16_splat); simdOp(g, SIMD_i8x16_ge_s);
        }
        return;
    }
    let bit_tmp = local(g, f, VT_v128);
    if kind == 4 || kind == 5 {
        lget(g, lo_loc);
        lget(g, byte_vec); i32Const(g, 3); simdOp(g, SIMD_i8x16_shr_u);
        simdOp(g, SIMD_i8x16_swizzle);
        lget(g, pow2_loc);
        lget(g, byte_vec); lget(g, m7_loc); simdOp(g, SIMD_v128_and);
        simdOp(g, SIMD_i8x16_swizzle);
        ltee(g, bit_tmp);
        simdOp(g, SIMD_v128_and);
        lget(g, bit_tmp);
        simdOp(g, if kind == 4 { SIMD_i8x16_eq } else { SIMD_i8x16_ne });
        return;
    }
    if kind == 6 || kind == 7 {
        lget(g, hi_loc);
        lget(g, byte_vec); i32Const(g, 3); simdOp(g, SIMD_i8x16_shr_u);
        lget(g, s16_loc); simdOp(g, SIMD_i8x16_sub);
        simdOp(g, SIMD_i8x16_swizzle);
        lget(g, pow2_loc);
        lget(g, byte_vec); lget(g, m7_loc); simdOp(g, SIMD_v128_and);
        simdOp(g, SIMD_i8x16_swizzle);
        ltee(g, bit_tmp);
        simdOp(g, SIMD_v128_and);
        lget(g, bit_tmp);
        simdOp(g, if kind == 6 { SIMD_i8x16_eq } else { SIMD_i8x16_ne });
        return;
    }
    // Kind 8: arbitrary 256-bit predicate.
    let q_tmp = local(g, f, VT_v128);
    lget(g, byte_vec); i32Const(g, 3); simdOp(g, SIMD_i8x16_shr_u); lset(g, q_tmp);
    lget(g, lo_loc); lget(g, q_tmp); simdOp(g, SIMD_i8x16_swizzle);
    lget(g, hi_loc); lget(g, q_tmp); lget(g, s16_loc); simdOp(g, SIMD_i8x16_sub); simdOp(g, SIMD_i8x16_swizzle);
    simdOp(g, SIMD_v128_or);
    lget(g, pow2_loc);
    lget(g, byte_vec); lget(g, m7_loc); simdOp(g, SIMD_v128_and);
    simdOp(g, SIMD_i8x16_swizzle);
    ltee(g, bit_tmp);
    simdOp(g, SIMD_v128_and);
    lget(g, bit_tmp);
    simdOp(g, SIMD_i8x16_eq);
}

// Check if boolean word `id` is a pure function of a single byte stream slot (`0..30`)
// plus compile-time literals (and interior-proven constants), collecting marked nodes in `mark`.
recursive fn threeCollectSingleBytePred(n: const three::Net&, id: u32,
                                        interior: const u8[:], read_delta: const i32[:],
                                        hist_lag: const i32[:], hist_lag_wide: const i32[:],
                                        mark: u8[>..]&, slot_out: i32&, op_count: u32&, depth: u32) -> bool {
    if depth > 48 || id == 0 { return false; }
    if mark[id] != 0 { return true; }
    let w .= n.words[id];
    if w.ty == wasmty::boolean && interior[id] < 2 {
        mark[id] = 1;
        return true;
    }
    if w.ty != wasmty::boolean && w.ty != wasmty::u8_ && w.ty != wasmty::i8_ { return false; }
    if w.form == three::Form.literal {
        mark[id] = 1;
        return true;
    }
    if read_delta[id] != 100 {
        if read_delta[id] >= 19 { return false; }
        let s = read_delta[id] + 15;
        if slot_out >= 0 && slot_out != s { return false; }
        slot_out = s;
        mark[id] = 1;
        return true;
    }
    if hist_lag[id] > 0 {
        let s = 15 - hist_lag[id];
        if slot_out >= 0 && slot_out != s { return false; }
        slot_out = s;
        mark[id] = 1;
        return true;
    }
    match w.form {
        choose => {
            if interior[w.a] == 1 {
                if !threeCollectSingleBytePred(n, w.b, interior, read_delta, hist_lag, hist_lag_wide, mark, slot_out, op_count, depth + 1) { return false; }
                mark[id] = 1;
                return true;
            }
            if interior[w.a] == 0 {
                if !threeCollectSingleBytePred(n, w.c, interior, read_delta, hist_lag, hist_lag_wide, mark, slot_out, op_count, depth + 1) { return false; }
                mark[id] = 1;
                return true;
            }
            if !threeCollectSingleBytePred(n, w.a, interior, read_delta, hist_lag, hist_lag_wide, mark, slot_out, op_count, depth + 1) ||
                !threeCollectSingleBytePred(n, w.b, interior, read_delta, hist_lag, hist_lag_wide, mark, slot_out, op_count, depth + 1) ||
                !threeCollectSingleBytePred(n, w.c, interior, read_delta, hist_lag, hist_lag_wide, mark, slot_out, op_count, depth + 1) {
                return false;
            }
            op_count += 1;
            mark[id] = 1;
            return true;
        },
        operation => {
            let wh_ok, wh_lag, _, _ = threeMatchWideHistCmp(n, id, hist_lag_wide);
            if wh_ok {
                let s = 15 - wh_lag;
                if slot_out >= 0 && slot_out != s { return false; }
                slot_out = s;
                op_count += 1;
                mark[id] = 1;
                return true;
            }
            if w.op == core::Op.and_ && interior[w.a] == 1 {
                if !threeCollectSingleBytePred(n, w.b, interior, read_delta, hist_lag, hist_lag_wide, mark, slot_out, op_count, depth + 1) { return false; }
                mark[id] = 1;
                return true;
            }
            if w.op == core::Op.and_ && interior[w.b] == 1 {
                if !threeCollectSingleBytePred(n, w.a, interior, read_delta, hist_lag, hist_lag_wide, mark, slot_out, op_count, depth + 1) { return false; }
                mark[id] = 1;
                return true;
            }
            if w.op == core::Op.or_ && interior[w.a] == 0 {
                if !threeCollectSingleBytePred(n, w.b, interior, read_delta, hist_lag, hist_lag_wide, mark, slot_out, op_count, depth + 1) { return false; }
                mark[id] = 1;
                return true;
            }
            if w.op == core::Op.or_ && interior[w.b] == 0 {
                if !threeCollectSingleBytePred(n, w.a, interior, read_delta, hist_lag, hist_lag_wide, mark, slot_out, op_count, depth + 1) { return false; }
                mark[id] = 1;
                return true;
            }
            if !threeSimdSupportedOp(w.op, n.words[w.a].ty) { return false; }
            if !threeCollectSingleBytePred(n, w.a, interior, read_delta, hist_lag, hist_lag_wide, mark, slot_out, op_count, depth + 1) { return false; }
            if w.b != 0 && !threeCollectSingleBytePred(n, w.b, interior, read_delta, hist_lag, hist_lag_wide, mark, slot_out, op_count, depth + 1) { return false; }
            op_count += 1;
            mark[id] = 1;
            return true;
        },
        _ => { return false; },
    }
}

// Try to compress a single-byte boolean predicate into a 256-bit `i8x16.swizzle` table.
// Returns `true` only when strictly cheaper than evaluating the predicate directly.
fn threeTryCompressBytePred(n: const three::Net&, root: u32, invert: bool, for_bitmask: bool,
                            interior: const u8[:], read_delta: const i32[:],
                            hist_lag: const i32[:], hist_lag_wide: const i32[:],
                            bits_out: u8[:], base: i64, slot_out: i32&, kind_out: u8&) -> bool {
    let count = n.words.len;
    var mark: u8[>..] = [];
    for _ in 0..count { mark.push(0); }
    slot_out = -1;
    var op_count: u32 = 0;
    if !threeCollectSingleBytePred(n, root, interior, read_delta, hist_lag, hist_lag_wide, mark, slot_out, op_count, 0) {
        return false;
    }
    if slot_out < 0 { return false; }
    if invert { op_count += 1; }
    var order: u32[>..] = [];
    for id in 1..count {
        if mark[id] != 0 { order.push(id as u32); }
    }
    var vals: u64[>..] = [];
    for _ in 0..count { vals.push(0); }
    for i in 0..32 { bits_out[base + i] = 0; }
    for bv in 0..256 {
        let b = bv as u64;
        for wid in order[..] {
            let w .= n.words[wid];
            if w.ty == wasmty::boolean && interior[wid] < 2 {
                vals[wid] = interior[wid] as u64;
                continue;
            }
            if w.form == three::Form.literal {
                vals[wid] = three::literalU64(n, wid);
                continue;
            }
            if read_delta[wid] != 100 || hist_lag[wid] > 0 {
                vals[wid] = b;
                continue;
            }
            if w.form == three::Form.choose {
                if interior[w.a] == 1 { vals[wid] = vals[w.b]; }
                else if interior[w.a] == 0 { vals[wid] = vals[w.c]; }
                else { vals[wid] = if (vals[w.a] & 1) != 0 { vals[w.b] } else { vals[w.c] }; }
                continue;
            }
            let wh_ok, _, wh_op, wh_val = threeMatchWideHistCmp(n, wid, hist_lag_wide);
            if wh_ok {
                let res, ok = three::evalScalarOp(wh_op, wasmty::u8_, wasmty::boolean, b, wh_val as u64);
                if !ok { return false; }
                vals[wid] = res;
                continue;
            }
            if w.op == core::Op.and_ && interior[w.a] == 1 { vals[wid] = vals[w.b]; continue; }
            if w.op == core::Op.and_ && interior[w.b] == 1 { vals[wid] = vals[w.a]; continue; }
            if w.op == core::Op.or_ && interior[w.a] == 0 { vals[wid] = vals[w.b]; continue; }
            if w.op == core::Op.or_ && interior[w.b] == 0 { vals[wid] = vals[w.a]; continue; }
            let vb = if w.b != 0 { vals[w.b] } else { 0 };
            let res, ok = three::evalScalarOp(w.op, n.words[w.a].ty, w.ty, vals[w.a], vb);
            if !ok { return false; }
            vals[wid] = res;
        }
        var bit = (vals[root] & 1) != 0;
        if invert { bit = !bit; }
        if bit {
            bits_out[base + (bv >> 3)] |= (1 as u8) << ((bv & 7) as u8);
        }
    }
    let kind, sw_cost = threeAnalyzeByteSet256(bits_out, base);
    let eff_cost = if !for_bitmask && (kind == 2 || kind == 3) { 2 } else { sw_cost };
    if op_count <= eff_cost { return false; }
    kind_out = kind;
    return true;
}

fn threeFindSwizzle(sw_word: const u32[8]&, sw_inv: const bool[8]&, sw_count: i64, word: u32, inv: bool) -> i64 {
    for i in 0..sw_count {
        if sw_word[i] == word && sw_inv[i] == inv { return i; }
    }
    return -1;
}

// Ensure the active byte-sink fast-append buffer has at least 16 bytes of slack.
// Syncs `rt::entry_length` before calling `runtime.reserve` so relocation preserves all prior bytes.
fn threeEmitByteSinkEnsure16(g: Generator&, f: Fn&) {
    threeEmitSinkEnsure(g, f, 16, 1);
}

fn threeTrySimd(g: Generator&, f: Fn&, n: three::Net&, p: ThreePlan&,
                preloop: const bool[:], loop_uses: const u32[:],
                uses_read: const bool[:], outputs: const u32[:], result_count: i64,
                init_seed: const u32[:], top_guard: bool, failure_word: u32,
                need_bool_norm: bool, dry_run: bool = false) -> bool, Error {
    if wasm::memory64Enabled() || failure_word != 0 || p.streams.len == 0 || p.streams.len > 4 || n.clock == 0 { return false, Error.none; }
    var stream = p.streams[0];
    let guest_view = stream.base == three::missing && tagOf(g, stream.source.ty) == wasmty::Tag.view &&
        viewMemKind(g, f, stream.source) == 0;
    let dry_base = dry_run && (tagOf(g, stream.source.ty) == wasmty::Tag.array ||
        (tagOf(g, stream.source.ty) == wasmty::Tag.view && viewMemKind(g, f, stream.source) <= 1));
    if (stream.base == three::missing && !guest_view && !dry_base) || stream.stride != 1 {
        return false, Error.none;
    }
    let count = n.words.len;

    // 1. Identify the loop clock: `idx < end_word` (and optional second bound `idx < end_word2`
    //    for `while i < a.length and i < b.length`), optionally combined with an early-exit stop.
    var more_word = threeFindLessLen(n, n.clock, stream.length);
    if more_word == 0 { more_word = threeFindLessBound(n, n.clock, preloop); }
    if more_word == 0 || !threeBoolImplies(n, n.clock, more_word) { return false, Error.none; }
    let idx_reg = n.words[more_word].a;
    let end_word = n.words[more_word].b;
    var more_word2: u32 = 0;
    var end_word2: u32 = 0;
    for id in 1..count {
        let w .= n.words[id];
        if w.form == three::Form.operation && w.op == core::Op.less && w.a == idx_reg &&
            preloop[w.b] && w.b != end_word && threeBoolImplies(n, n.clock, id as u32) {
            more_word2 = id as u32;
            end_word2 = w.b;
            break;
        }
    }
    var stop_pred: u32 = 0;
    var stop_inverted = false;
    let is_two_bound_only = more_word2 != 0 && (
        (n.words[n.clock].form == three::Form.operation && n.words[n.clock].op == core::Op.and_ &&
         ((n.words[n.clock].a == more_word && n.words[n.clock].b == more_word2) ||
          (n.words[n.clock].a == more_word2 && n.words[n.clock].b == more_word))) ||
        (n.words[n.clock].form == three::Form.choose && three::isLitZero(n, n.words[n.clock].c) &&
         ((n.words[n.clock].a == more_word && n.words[n.clock].b == more_word2) ||
          (n.words[n.clock].a == more_word2 && n.words[n.clock].b == more_word)))
    );
    if n.clock != more_word && !is_two_bound_only {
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
    let zero_start = init_seed[idx_reg] == 0 || three::isLitZero(n, init_seed[idx_reg]);
    if !threeStepIncOnClock(n, n.words[idx_reg].a, idx_reg, n.clock) {
        return false, Error.none;
    }
    if threeConstTripLt(n, init_seed[idx_reg], end_word, 16) ||
        (end_word2 != 0 && threeConstTripLt(n, init_seed[idx_reg], end_word2, 16)) {
        return false, Error.none;
    }

    // 2. Classify every stream read offset:
    //    stream 0 allows delta in [-15, +15] (slots 0..30),
    //    extra streams 1..3 allow delta == 0 (slots 31..33, read_delta = 15 + stream_idx).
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
    var extra_used: bool[4] = [false; 4];
    var extra_guest: bool[4] = [false; 4];
    var stream_bounded_lens: u32[>..] = [];
    if end_word2 != 0 { stream_bounded_lens.push(end_word2); }
    for read in p.reads[..] {
        let live_item = n.words[read.item].live;
        let has_inv = read.invalid != 0 && !three::isLitZero(n, read.invalid);
        if !live_item && !has_inv { continue; }
        let sidx = read.stream;
        if sidx >= 4 || read.offset != 0 { return false, Error.none; }
        let st = p.streams[sidx];
        let s_guest = st.base == three::missing && tagOf(g, st.source.ty) == wasmty::Tag.view &&
            viewMemKind(g, f, st.source) == 0;
        let s_dry = dry_run && (tagOf(g, st.source.ty) == wasmty::Tag.array ||
            (tagOf(g, st.source.ty) == wasmty::Tag.view && viewMemKind(g, f, st.source) <= 1));
        if (st.base == three::missing && !s_guest && !s_dry) || st.stride != 1 { return false, Error.none; }
        let rty = n.words[read.item].ty;
        if live_item && rty != wasmty::u8_ && rty != wasmty::i8_ { return false, Error.none; }
        let bounded = threeEndLeStream(n, end_word, st.length) ||
            (end_word2 != 0 && threeEndLeStream(n, end_word2, st.length));
        if !bounded { return false, Error.none; }
        if !threeIsBoundedLen(st.length, end_word, stream_bounded_lens[..]) {
            stream_bounded_lens.push(st.length);
        }
        let ok, delta = threeMatchIdxOffset(n, read.index, idx_reg);
        if !ok { return false, Error.none; }
        if sidx == 0 {
            if live_item { read_delta[read.item] = delta; }
            if delta < 0 && -delta > max_behind { max_behind = -delta; }
            if delta > 0 && delta > max_ahead { max_ahead = delta; }
            if live_item && delta == 0 && (read.valid == more_word || read.valid == n.clock || threeBoolImplies(n, n.clock, read.valid)) {
                uncond_zero_item = read.item;
            }
        } else {
            if delta != 0 { return false, Error.none; }
            if live_item {
                read_delta[read.item] = 15 + (sidx as i32);
                extra_used[sidx as i64] = true;
                extra_guest[sidx as i64] = s_guest;
            }
        }
        live_reads += 1;
    }
    if live_reads == 0 { return false, Error.none; }
    if guest_view && uncond_zero_item == 0 && p.streams.len == 1 { return false, Error.none; }

    // 3. Classify all other live Form.past registers:
    //    Kind H = unconditional lag-k byte history chain from uncond_zero_item
    //             (including lag-1 zero-extended U8->U32/I32 history),
    //    Kind C = pure additive 0/1 counter (mux(pred, r + 1, r) or mux(pred, r, r + 1)),
    //    Kind L = pure monotonic boolean latch (OR-latch / AND-latch),
    //    Kind T = 1-lag boolean prefix-XOR toggle carry (`in_quote := self ^ pred`), solved via Kogge-Stone.
    var hist_count: u32 = 0;
    let stream0_item_ty = if uncond_zero_item != 0 { n.words[uncond_zero_item].ty } else { stream.elem_ty };
    if uncond_zero_item != 0 {
        var progress = true;
        while progress {
            progress = false;
            for id in 1..count {
                let w .= n.words[id];
                if !w.live || w.form != three::Form.past || id as u32 == idx_reg || hist_lag[id] > 0 || hist_lag_wide[id] > 0 { continue; }
                let step_w = threeUnwrapUnderClock(n, w.a, n.clock);
                if w.ty == stream0_item_ty {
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
                } else if stream0_item_ty == wasmty::u8_ && (w.ty == wasmty::u32_ || w.ty == wasmty::i32_) {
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
    var toggle_reg: u32 = 0;
    var toggle_nxt: u32 = 0;
    var toggle_pred: u32 = 0;
    var toggle_inv = false;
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
            // Match 1-lag boolean prefix-XOR toggle carry (`self := !self` on pred, or `self != pred`).
            if toggle_reg == 0 {
                if nxt.form == three::Form.choose {
                    if nxt.c == id as u32 && n.words[nxt.b].form == three::Form.operation &&
                        n.words[nxt.b].op == core::Op.not_ && n.words[nxt.b].a == id as u32 {
                        toggle_reg = id as u32; toggle_nxt = nxt_id; toggle_pred = nxt.a; toggle_inv = false; continue;
                    }
                    if nxt.b == id as u32 && n.words[nxt.c].form == three::Form.operation &&
                        n.words[nxt.c].op == core::Op.not_ && n.words[nxt.c].a == id as u32 {
                        toggle_reg = id as u32; toggle_nxt = nxt_id; toggle_pred = nxt.a; toggle_inv = true; continue;
                    }
                    if nxt.a == id as u32 && n.words[nxt.b].form == three::Form.operation &&
                        n.words[nxt.b].op == core::Op.not_ && n.words[nxt.b].a == nxt.c {
                        toggle_reg = id as u32; toggle_nxt = nxt_id; toggle_pred = nxt.c; toggle_inv = false; continue;
                    }
                    if nxt.a == id as u32 && n.words[nxt.c].form == three::Form.operation &&
                        n.words[nxt.c].op == core::Op.not_ && n.words[nxt.c].a == nxt.b {
                        toggle_reg = id as u32; toggle_nxt = nxt_id; toggle_pred = nxt.b; toggle_inv = true; continue;
                    }
                } else if nxt.form == three::Form.operation && (nxt.op == core::Op.not_equal || nxt.op == core::Op.bit_xor) {
                    if nxt.a == id as u32 { toggle_reg = id as u32; toggle_nxt = nxt_id; toggle_pred = nxt.b; toggle_inv = false; continue; }
                    if nxt.b == id as u32 { toggle_reg = id as u32; toggle_nxt = nxt_id; toggle_pred = nxt.a; toggle_inv = false; continue; }
                } else if nxt.form == three::Form.operation && nxt.op == core::Op.equal {
                    if nxt.a == id as u32 { toggle_reg = id as u32; toggle_nxt = nxt_id; toggle_pred = nxt.b; toggle_inv = true; continue; }
                    if nxt.b == id as u32 { toggle_reg = id as u32; toggle_nxt = nxt_id; toggle_pred = nxt.a; toggle_inv = true; continue; }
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

    // 4. Verify ThreeSink payload: either U32 position `idx + const_offset` or U8/I8 SIMD byte sink.
    var sink_offset: i32 = 0;
    var sink_is_byte = false;
    var sink_uncond = false;
    if p.sink.port != 0 {
        let sink_elem = g.types.node(p.sink.ty).a;
        if sink_elem == wasmty::u32_ {
            let ok, off = threeMatchIdxOffset(n, p.sink.payload, idx_reg);
            if !ok || off < 0 { return false, Error.none; }
            sink_offset = off;
        } else if (sink_elem == wasmty::u8_ || sink_elem == wasmty::i8_) && !mayFork(g, f) &&
            (dry_run || f.append_slot != 0xffffffff) {
            sink_is_byte = true;
        } else {
            return false, Error.none;
        }
    }

    // Must actually have at least one SIMD-observed output (counter, latch, toggle, sink, or early-exit).
    if counter_count == 0 && latch_count == 0 && toggle_reg == 0 && p.sink.port == 0 && stop_pred == 0 { return false, Error.none; }
    // Defer 1-stream pure byte-toggle or byte-history loops (without sinks or lookahead)
    // to main's 64-byte / cursor `function_memories.goose` engine unless `--squid-three-only` is set.
    if !wasm::threeOnly() && p.sink.port == 0 && !extra_used[1] && !extra_used[2] && !extra_used[3] &&
        max_ahead == 0 &&
        ((toggle_reg != 0 && stop_pred == 0 && hist_count == 0 && max_behind == 0) ||
         hist_count != 0) {
        return false, Error.none;
    }

    // 5. Prove all read.invalid traps are FALSE in the interior window [max_behind .. end - max_ahead).
    var interior: u8[>..] = [];
    threeEvalInterior(n, idx_reg, end_word, max_behind, max_ahead, hist_lag_wide[..], interior, stream_bounded_lens[..]);
    for read in p.reads[..] {
        if read.invalid != 0 && interior[read.invalid] != 0 { return false, Error.none; }
    }

    // 6. Check that every observer predicate is 100% vectorizable into i8x16 SIMD
    //    (compressing multi-op single-byte predicates into 256-bit i8x16.swizzle tables).
    var used_deltas: bool[35] = [false; 35];
    var simd_uses: u32[>..] = [];
    var checked: u8[>..] = [];
    for _ in 0..count { simd_uses.push(0); checked.push(0); }
    var sw_word: u32[8] = [0; 8];
    var sw_inv: bool[8] = [false; 8];
    var sw_slot: i32[8] = [0; 8];
    var sw_kind: u8[8] = [0; 8];
    var sw_bits: u8[256] = [0; 256];
    var sw_count: i64 = 0;

    // Validate toggle_pred BEFORE exposing toggle_reg at slot 34 (guarantees acyclicity!).
    if toggle_reg != 0 {
        var t_slot: i32 = -1;
        var t_kind: u8 = 0;
        if sw_count < 8 && threeTryCompressBytePred(n, toggle_pred, toggle_inv, false, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], sw_bits[..], sw_count * 32, t_slot, t_kind) {
            sw_word[sw_count] = toggle_pred;
            sw_inv[sw_count] = toggle_inv;
            sw_slot[sw_count] = t_slot;
            sw_kind[sw_count] = t_kind;
            sw_count += 1;
            if t_kind >= 2 { used_deltas[t_slot as i64] = true; }
        } else if !threeSimdCheckExpr(n, toggle_pred, preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], used_deltas, simd_uses, checked, 0) {
            return false, Error.none;
        }
        read_delta[toggle_reg] = 19;
        used_deltas[34] = true;
    }

    if stop_pred != 0 {
        var s_slot: i32 = -1;
        var s_kind: u8 = 0;
        if sw_count < 8 && threeTryCompressBytePred(n, stop_pred, stop_inverted, true, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], sw_bits[..], sw_count * 32, s_slot, s_kind) {
            sw_word[sw_count] = stop_pred;
            sw_inv[sw_count] = stop_inverted;
            sw_slot[sw_count] = s_slot;
            sw_kind[sw_count] = s_kind;
            sw_count += 1;
            if s_kind >= 2 { used_deltas[s_slot as i64] = true; }
        } else if !threeSimdCheckExpr(n, stop_pred, preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], used_deltas, simd_uses, checked, 0) {
            return false, Error.none;
        }
    }
    for id in 1..count {
        if is_counter[id] {
            var s_slot: i32 = -1;
            var s_kind: u8 = 0;
            if threeFindSwizzle(sw_word, sw_inv, sw_count, counter_pred[id], counter_inv[id]) >= 0 {
                // Already compressed.
            } else if sw_count < 8 && threeTryCompressBytePred(n, counter_pred[id], counter_inv[id], true, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], sw_bits[..], sw_count * 32, s_slot, s_kind) {
                sw_word[sw_count] = counter_pred[id];
                sw_inv[sw_count] = counter_inv[id];
                sw_slot[sw_count] = s_slot;
                sw_kind[sw_count] = s_kind;
                sw_count += 1;
                if s_kind >= 2 { used_deltas[s_slot as i64] = true; }
            } else if !threeSimdCheckExpr(n, counter_pred[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], used_deltas, simd_uses, checked, 0) {
                return false, Error.none;
            }
        }
        if latch_kind[id] != 0 {
            if latch_pred[id] == p.yes && latch_skip[id] != 0 {
                var s_slot: i32 = -1;
                var s_kind: u8 = 0;
                if threeFindSwizzle(sw_word, sw_inv, sw_count, latch_skip[id], true) >= 0 {
                    // Already compressed.
                } else if sw_count < 8 && threeTryCompressBytePred(n, latch_skip[id], true, true, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], sw_bits[..], sw_count * 32, s_slot, s_kind) {
                    sw_word[sw_count] = latch_skip[id];
                    sw_inv[sw_count] = true;
                    sw_slot[sw_count] = s_slot;
                    sw_kind[sw_count] = s_kind;
                    sw_count += 1;
                    if s_kind >= 2 { used_deltas[s_slot as i64] = true; }
                } else if !threeSimdCheckExpr(n, latch_skip[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], used_deltas, simd_uses, checked, 0) {
                    return false, Error.none;
                }
            } else {
                let for_bm = latch_skip[id] == 0;
                var s_slot: i32 = -1;
                var s_kind: u8 = 0;
                if threeFindSwizzle(sw_word, sw_inv, sw_count, latch_pred[id], false) >= 0 {
                    // Already compressed.
                } else if sw_count < 8 && threeTryCompressBytePred(n, latch_pred[id], false, for_bm, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], sw_bits[..], sw_count * 32, s_slot, s_kind) {
                    sw_word[sw_count] = latch_pred[id];
                    sw_inv[sw_count] = false;
                    sw_slot[sw_count] = s_slot;
                    sw_kind[sw_count] = s_kind;
                    sw_count += 1;
                    if s_kind >= 2 { used_deltas[s_slot as i64] = true; }
                } else if !threeSimdCheckExpr(n, latch_pred[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], used_deltas, simd_uses, checked, 0) {
                    return false, Error.none;
                }
                if latch_skip[id] != 0 {
                    var ks_slot: i32 = -1;
                    var ks_kind: u8 = 0;
                    if threeFindSwizzle(sw_word, sw_inv, sw_count, latch_skip[id], false) >= 0 {
                        // Already compressed.
                    } else if sw_count < 8 && threeTryCompressBytePred(n, latch_skip[id], false, false, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], sw_bits[..], sw_count * 32, ks_slot, ks_kind) {
                        sw_word[sw_count] = latch_skip[id];
                        sw_inv[sw_count] = false;
                        sw_slot[sw_count] = ks_slot;
                        sw_kind[sw_count] = ks_kind;
                        sw_count += 1;
                        if ks_kind >= 2 { used_deltas[ks_slot as i64] = true; }
                    } else if !threeSimdCheckExpr(n, latch_skip[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], used_deltas, simd_uses, checked, 0) {
                        return false, Error.none;
                    }
                }
            }
        }
    }
    if p.sink.port != 0 {
        if sink_is_byte {
            if !threeSimdCheckExpr(n, p.sink.payload, preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], used_deltas, simd_uses, checked, 0) {
                return false, Error.none;
            }
            sink_uncond = interior[p.sink.present] == 1;
        }
        if !sink_uncond {
            var s_slot: i32 = -1;
            var s_kind: u8 = 0;
            if threeFindSwizzle(sw_word, sw_inv, sw_count, p.sink.present, false) >= 0 {
                // Already compressed.
            } else if sw_count < 8 && threeTryCompressBytePred(n, p.sink.present, false, true, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], sw_bits[..], sw_count * 32, s_slot, s_kind) {
                sw_word[sw_count] = p.sink.present;
                sw_inv[sw_count] = false;
                sw_slot[sw_count] = s_slot;
                sw_kind[sw_count] = s_kind;
                sw_count += 1;
                if s_kind >= 2 { used_deltas[s_slot as i64] = true; }
            } else if !threeSimdCheckExpr(n, p.sink.present, preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], used_deltas, simd_uses, checked, 0) {
                return false, Error.none;
            }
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
    let len_loc = local32(g, f);
    threeWord(g, f, n, end_word, 0, need_bool_norm);
    lset(g, len_loc);
    if end_word2 != 0 {
        let len2_loc = local32(g, f);
        threeWord(g, f, n, end_word2, 0, need_bool_norm);
        lset(g, len2_loc);
        lget(g, len_loc);
        lget(g, len2_loc);
        lget(g, len_loc);
        lget(g, len2_loc);
        op(g, OP_i32_lt_u);
        op(g, OP_select);
        lset(g, len_loc);
    }
    let stop_is_sw = stop_pred != 0 && threeFindSwizzle(sw_word, sw_inv, sw_count, stop_pred, stop_inverted) >= 0;
    let pro_ticks: i32 = if !zero_start && stop_pred != 0 && max_behind < 2 && !stop_is_sw { 2 } else { max_behind };
    let min_len = (pro_ticks + max_ahead + 16) as u32;
    let all_done = open(g, f, OP_block);
    var body_locals: u32[>..] = [];

    // Pre-reserve exact capacity ahead of BOTH `has_simd` (7a prologue + SIMD) and the
    // scalar tail (when `len < min_len`) to match stock's single-shot reservation policy.
    var byte_pre_reserved = false;
    if sink_is_byte && sink_uncond && stop_pred == 0 && end_word2 == 0 && p.sink.exact_push {
        byte_pre_reserved = threeEmitSinkPreReserve(g, f, idx_loc, len_loc, 1, p.sink.cap_16m);
    }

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
    for si in 1..4 {
        if extra_used[si] && extra_guest[si] {
            let eb = ensureCheckedGuestView(g, f, p.streams[si].source, 1, p.streams[si].site);
            p.streams[si].base = eb;
            p.streams[si].mem_idx = 0;
        }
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
    var chunk_locs: u32[35] = [three::missing; 35];
    for slot in 0..35 {
        if used_deltas[slot] { chunk_locs[slot] = local(g, f, VT_v128); }
    }
    var uses_toggle: bool[>..] = [];
    for _ in 0..count { uses_toggle.push(false); }
    var ks_zero_vec: u32 = three::missing;
    var ks_t_vec: u32 = three::missing;
    var ks_p_vec: u32 = three::missing;
    var ks_after_vec: u32 = three::missing;
    if toggle_reg != 0 {
        uses_toggle[toggle_reg] = true;
        for id in 1..count {
            let w .= n.words[id];
            match w.form {
                choose => { if uses_toggle[w.a] || uses_toggle[w.b] || uses_toggle[w.c] { uses_toggle[id] = true; } },
                operation => { if uses_toggle[w.a] || (w.b != 0 && uses_toggle[w.b]) { uses_toggle[id] = true; } },
                _ => {},
            }
        }
        ks_zero_vec = local(g, f, VT_v128);
        v128Const4(g, 0);
        lset(g, ks_zero_vec);
        ks_t_vec = local(g, f, VT_v128);
        ks_p_vec = local(g, f, VT_v128);
        ks_after_vec = local(g, f, VT_v128);
    }
    var sw_lo: u32[8] = [three::missing; 8];
    var sw_hi: u32[8] = [three::missing; 8];
    var sw_pow2: u32 = three::missing;
    var sw_m7: u32 = three::missing;
    var sw_s16: u32 = three::missing;
    if sw_count > 0 {
        var need_sw = false;
        var need_s16 = false;
        for si in 0..sw_count {
            if sw_kind[si] >= 4 { need_sw = true; }
            if sw_kind[si] >= 6 { need_s16 = true; }
        }
        threeHoistByteSetShared(g, f, need_sw, need_s16, sw_pow2, sw_m7, sw_s16);
        for si in 0..sw_count {
            threeHoistByteSetTables(g, f, sw_kind[si], sw_bits[..], si * 32, sw_lo[si], sw_hi[si]);
        }
    }
    // Allocate v128 locals for shared interior vector subexpressions (uses > 1).
    for id in 1..count {
        if checked[id] == 1 && vlocals[id] == three::missing && !preloop[id] &&
            read_delta[id] == 100 && hist_lag[id] == 0 && simd_uses[id] > 1 &&
            !(n.words[id].ty == wasmty::boolean && interior[id] < 2) {
            vlocals[id] = local(g, f, VT_v128);
        }
    }
    if toggle_reg != 0 {
        vlocals[toggle_nxt] = ks_after_vec;
        vlocals[n.words[toggle_reg].a] = ks_after_vec;
    }

    // Hoist branchless 4-nibble i8x16.swizzle byte compaction LUTs for conditional byte sinks.
    var cmp_lut0: u32 = three::missing;
    var cmp_lut1: u32 = three::missing;
    var cmp_lut2: u32 = three::missing;
    var cmp_c3: u32 = three::missing;
    var cmp_add: u32 = three::missing;
    if sink_is_byte && !sink_uncond {
        let l0: u8[16] = [0, 0, 1, 0, 2, 0, 1, 0, 3, 0, 1, 0, 2, 0, 1, 0];
        let l1: u8[16] = [0, 0, 0, 1, 0, 2, 2, 1, 0, 3, 3, 1, 3, 2, 2, 1];
        let l2: u8[16] = [0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 3, 0, 3, 3, 2];
        let ao: u8[16] = [0, 0, 0, 0, 4, 4, 4, 4, 8, 8, 8, 8, 12, 12, 12, 12];
        cmp_lut0 = local(g, f, VT_v128); threeV128ConstBytes(g, l0[..], 0); lset(g, cmp_lut0);
        cmp_lut1 = local(g, f, VT_v128); threeV128ConstBytes(g, l1[..], 0); lset(g, cmp_lut1);
        cmp_lut2 = local(g, f, VT_v128); threeV128ConstBytes(g, l2[..], 0); lset(g, cmp_lut2);
        cmp_c3 = local(g, f, VT_v128); v128Const4(g, 0x03030303); lset(g, cmp_c3);
        cmp_add = local(g, f, VT_v128); threeV128ConstBytes(g, ao[..], 0); lset(g, cmp_add);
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
    var extra_ptrs: u32[4] = [three::missing; 4];
    for si in 1..4 {
        if !extra_used[si] { continue; }
        let ep = local32(g, f);
        let st = p.streams[si];
        if !zero_start || max_behind > 0 {
            if st.zero_base { lget(g, idx_loc); }
            else { lget(g, st.base); lget(g, idx_loc); op(g, OP_i32_add); }
        } else {
            if st.zero_base { i32Const(g, 0); } else { lget(g, st.base); }
        }
        lset(g, ep);
        extra_ptrs[si] = ep;
    }

    let hits_loc = local32(g, f);
    let simd_done = open(g, f, OP_block);
    let simd_again = open(g, f, OP_loop);
    lget(g, idx_loc);
    lget(g, simd_limit);
    op(g, OP_i32_gt_u);
    br(g, f, OP_br_if, simd_done);

    // Load each distinct byte offset chunk once per 16-byte iteration (stream 0 + extra streams 1..3).
    for slot in 0..31 {
        if !used_deltas[slot] { continue; }
        let delta = (slot as i32) - 15;
        let off = (delta + max_behind) as u32;
        lget(g, ptr_loc);
        simdMemOpMem(g, SIMD_v128_load, 0, off, stream.mem_idx);
        lset(g, chunk_locs[slot]);
    }
    for si in 1..4 {
        if !extra_used[si] || !used_deltas[30 + si] { continue; }
        lget(g, extra_ptrs[si]);
        simdMemOpMem(g, SIMD_v128_load, 0, 0, p.streams[si].mem_idx);
        lset(g, chunk_locs[30 + si]);
    }
    // Materialize shared vector subexpressions independent of toggle_reg first.
    for id in 1..count {
        if checked[id] == 1 && vlocals[id] != three::missing && !preloop[id] &&
            read_delta[id] == 100 && hist_lag[id] == 0 && !uses_toggle[id] {
            let saved = vlocals[id];
            vlocals[id] = three::missing;
            threeSimdEmitExpr(g, f, n, id as u32, preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
            lset(g, saved);
            vlocals[id] = saved;
        }
    }
    // Kogge-Stone 4-step parallel prefix-XOR for 1-lag boolean toggle carry (`in_quote` / parity).
    if toggle_reg != 0 {
        let t_sw = threeFindSwizzle(sw_word, sw_inv, sw_count, toggle_pred, toggle_inv);
        if t_sw >= 0 {
            threeEmitByteSetMask(g, f, chunk_locs[sw_slot[t_sw] as i64], sw_kind[t_sw], sw_lo[t_sw], sw_hi[t_sw], sw_pow2, sw_m7, sw_s16, false);
        } else {
            threeSimdEmitExpr(g, f, n, toggle_pred, preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
            if toggle_inv { simdOp(g, SIMD_v128_not); }
        }
        ltee(g, ks_t_vec);
        ltee(g, ks_p_vec);
        let sh1: u8[16] = [0, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30];
        let sh2: u8[16] = [0, 0, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29];
        let sh4: u8[16] = [0, 0, 0, 0, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27];
        let sh8: u8[16] = [0, 0, 0, 0, 0, 0, 0, 0, 16, 17, 18, 19, 20, 21, 22, 23];
        lget(g, ks_zero_vec); lget(g, ks_p_vec); simdOp(g, SIMD_i8x16_shuffle); for b in sh1[..] { op(g, b); } simdOp(g, SIMD_v128_xor);
        ltee(g, ks_p_vec);
        lget(g, ks_zero_vec); lget(g, ks_p_vec); simdOp(g, SIMD_i8x16_shuffle); for b in sh2[..] { op(g, b); } simdOp(g, SIMD_v128_xor);
        ltee(g, ks_p_vec);
        lget(g, ks_zero_vec); lget(g, ks_p_vec); simdOp(g, SIMD_i8x16_shuffle); for b in sh4[..] { op(g, b); } simdOp(g, SIMD_v128_xor);
        ltee(g, ks_p_vec);
        lget(g, ks_zero_vec); lget(g, ks_p_vec); simdOp(g, SIMD_i8x16_shuffle); for b in sh8[..] { op(g, b); } simdOp(g, SIMD_v128_xor);
        // XOR with scalar carry entering lane 0 -> ks_after_vec; before_vec = after_vec ^ t_vec -> chunk_locs[34].
        i32Const(g, 0);
        lget(g, n.words[toggle_reg].local);
        i32Const(g, 1); op(g, OP_i32_and);
        op(g, OP_i32_sub);
        simdOp(g, SIMD_i8x16_splat);
        simdOp(g, SIMD_v128_xor);
        lset(g, ks_after_vec);
        lget(g, ks_after_vec);
        lget(g, ks_t_vec);
        simdOp(g, SIMD_v128_xor);
        lset(g, chunk_locs[34]);
        // Materialize shared vector subexpressions that depend on toggle_reg.
        for id in 1..count {
            if checked[id] == 1 && vlocals[id] != three::missing && !preloop[id] &&
                read_delta[id] == 100 && hist_lag[id] == 0 && uses_toggle[id] &&
                id as u32 != toggle_nxt && id as u32 != n.words[toggle_reg].a {
                let saved = vlocals[id];
                vlocals[id] = three::missing;
                threeSimdEmitExpr(g, f, n, id as u32, preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
                lset(g, saved);
                vlocals[id] = saved;
            }
        }
    }
    // Early-exit search check (before updating counters/latches/sink on full block).
    if stop_pred != 0 {
        let stop_sw = threeFindSwizzle(sw_word, sw_inv, sw_count, stop_pred, stop_inverted);
        if stop_sw >= 0 {
            threeEmitByteSetMask(g, f, chunk_locs[sw_slot[stop_sw] as i64], sw_kind[stop_sw], sw_lo[stop_sw], sw_hi[stop_sw], sw_pow2, sw_m7, sw_s16, true);
        } else {
            threeSimdEmitExpr(g, f, n, stop_pred, preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
            if stop_inverted { simdOp(g, SIMD_v128_not); }
        }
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
                        let c_sw = threeFindSwizzle(sw_word, sw_inv, sw_count, counter_pred[id], counter_inv[id]);
                        if c_sw >= 0 {
                            threeEmitByteSetMask(g, f, chunk_locs[sw_slot[c_sw] as i64], sw_kind[c_sw], sw_lo[c_sw], sw_hi[c_sw], sw_pow2, sw_m7, sw_s16, true);
                        } else {
                            threeSimdEmitExpr(g, f, n, counter_pred[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
                            if counter_inv[id] { simdOp(g, SIMD_v128_not); }
                        }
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
                            let l_sw = threeFindSwizzle(sw_word, sw_inv, sw_count, latch_skip[id], true);
                            if l_sw >= 0 {
                                threeEmitByteSetMask(g, f, chunk_locs[sw_slot[l_sw] as i64], sw_kind[l_sw], sw_lo[l_sw], sw_hi[l_sw], sw_pow2, sw_m7, sw_s16, true);
                            } else {
                                threeSimdEmitExpr(g, f, n, latch_skip[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
                                simdOp(g, SIMD_v128_not);
                            }
                        } else {
                            let lp_sw = threeFindSwizzle(sw_word, sw_inv, sw_count, latch_pred[id], false);
                            if lp_sw >= 0 {
                                threeEmitByteSetMask(g, f, chunk_locs[sw_slot[lp_sw] as i64], sw_kind[lp_sw], sw_lo[lp_sw], sw_hi[lp_sw], sw_pow2, sw_m7, sw_s16, latch_skip[id] == 0);
                            } else {
                                threeSimdEmitExpr(g, f, n, latch_pred[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
                            }
                            if latch_skip[id] != 0 {
                                let ls_sw = threeFindSwizzle(sw_word, sw_inv, sw_count, latch_skip[id], false);
                                if ls_sw >= 0 {
                                    threeEmitByteSetMask(g, f, chunk_locs[sw_slot[ls_sw] as i64], sw_kind[ls_sw], sw_lo[ls_sw], sw_hi[ls_sw], sw_pow2, sw_m7, sw_s16, false);
                                } else {
                                    threeSimdEmitExpr(g, f, n, latch_skip[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
                                }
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
            if toggle_reg != 0 {
                lget(g, chunk_locs[34]);
                simdOp(g, SIMD_i8x16_bitmask);
                lget(g, hits_loc);
                op(g, OP_i32_ctz);
                op(g, OP_i32_shr_u);
                i32Const(g, 1);
                op(g, OP_i32_and);
                lset(g, n.words[toggle_reg].local);
            }
            if hist_count > 0 {
                for id in 1..count {
                    let lag = if hist_lag[id] > 0 { hist_lag[id] } else { hist_lag_wide[id] };
                    if lag <= 0 { continue; }
                    let load_idx = local32(g, f);
                    lget(g, idx_loc);
                    i32Const(g, lag as u32);
                    op(g, OP_i32_sub);
                    lset(g, load_idx);
                    threeEmitFastLoad(g, stream, load_idx, stream0_item_ty);
                    lset(g, n.words[id].local);
                }
            }
            br(g, f, OP_br, all_done);
        } else {
            if counter_count == 0 && latch_count == 0 && toggle_reg == 0 && p.sink.port == 0 {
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
        let c_sw = threeFindSwizzle(sw_word, sw_inv, sw_count, counter_pred[id], counter_inv[id]);
        if c_sw >= 0 {
            threeEmitByteSetMask(g, f, chunk_locs[sw_slot[c_sw] as i64], sw_kind[c_sw], sw_lo[c_sw], sw_hi[c_sw], sw_pow2, sw_m7, sw_s16, true);
        } else {
            threeSimdEmitExpr(g, f, n, counter_pred[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
            if counter_inv[id] { simdOp(g, SIMD_v128_not); }
        }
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
            let l_sw = threeFindSwizzle(sw_word, sw_inv, sw_count, latch_skip[id], true);
            if l_sw >= 0 {
                threeEmitByteSetMask(g, f, chunk_locs[sw_slot[l_sw] as i64], sw_kind[l_sw], sw_lo[l_sw], sw_hi[l_sw], sw_pow2, sw_m7, sw_s16, true);
            } else {
                threeSimdEmitExpr(g, f, n, latch_skip[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
                simdOp(g, SIMD_v128_not);
            }
        } else {
            let lp_sw = threeFindSwizzle(sw_word, sw_inv, sw_count, latch_pred[id], false);
            if lp_sw >= 0 {
                threeEmitByteSetMask(g, f, chunk_locs[sw_slot[lp_sw] as i64], sw_kind[lp_sw], sw_lo[lp_sw], sw_hi[lp_sw], sw_pow2, sw_m7, sw_s16, latch_skip[id] == 0);
            } else {
                threeSimdEmitExpr(g, f, n, latch_pred[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
            }
            if latch_skip[id] != 0 {
                let ls_sw = threeFindSwizzle(sw_word, sw_inv, sw_count, latch_skip[id], false);
                if ls_sw >= 0 {
                    threeEmitByteSetMask(g, f, chunk_locs[sw_slot[ls_sw] as i64], sw_kind[ls_sw], sw_lo[ls_sw], sw_hi[ls_sw], sw_pow2, sw_m7, sw_s16, false);
                } else {
                    threeSimdEmitExpr(g, f, n, latch_skip[id], preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
                }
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
    // Drain ThreeSink: either U8/I8 SIMD store / branchless 4-nibble compaction, or U32 position ctz loop.
    if p.sink.port != 0 && sink_is_byte {
        if sink_uncond {
            if !byte_pre_reserved { threeEmitByteSinkEnsure16(g, f); }
            lget(g, f.append_base);
            lget(g, f.append_length);
            op(g, OP_i32_add);
            threeSimdEmitExpr(g, f, n, p.sink.payload, preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
            simdMemOp(g, SIMD_v128_store, 0, 0);
            lget(g, f.append_length);
            i32Const(g, 16);
            op(g, OP_i32_add);
            lset(g, f.append_length);
        } else {
            let sk_sw = threeFindSwizzle(sw_word, sw_inv, sw_count, p.sink.present, false);
            if sk_sw >= 0 {
                threeEmitByteSetMask(g, f, chunk_locs[sw_slot[sk_sw] as i64], sw_kind[sk_sw], sw_lo[sk_sw], sw_hi[sk_sw], sw_pow2, sw_m7, sw_s16, true);
            } else {
                threeSimdEmitExpr(g, f, n, p.sink.present, preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
            }
            simdOp(g, SIMD_i8x16_bitmask);
            ltee(g, hits_loc);
            let has_hit = open(g, f, OP_if_);
            let exact_cnt = local32(g, f);
            lget(g, hits_loc);
            op(g, OP_i32_popcnt);
            lset(g, exact_cnt);
            threeEmitSinkEnsureCount(g, f, exact_cnt, 1);
            let vval_loc = local(g, f, VT_v128);
            threeSimdEmitExpr(g, f, n, p.sink.payload, preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
            lset(g, vval_loc);
            lget(g, hits_loc);
            i32Const(g, 0xffff);
            op(g, OP_i32_eq);
            let all_if = open(g, f, OP_if_);
            lget(g, f.append_base);
            lget(g, f.append_length);
            op(g, OP_i32_add);
            lget(g, vval_loc);
            simdMemOp(g, SIMD_v128_store, 0, 0);
            lget(g, f.append_length);
            i32Const(g, 16);
            op(g, OP_i32_add);
            lset(g, f.append_length);
            popCheckedArraysAt(f, all_if);
            op(g, OP_else_);
            lget(g, f.append_limit);
            lget(g, f.append_length);
            op(g, OP_i32_sub);
            i32Const(g, 16);
            op(g, OP_i32_ge_u);
            let slack16 = open(g, f, OP_if_);
            // Branchless 4-nibble i8x16.swizzle byte compaction into 4 unaligned i32 stores.
            let nib_vec = local(g, f, VT_v128);
            lget(g, hits_loc); i32Const(g, 0x000f); op(g, OP_i32_and);
            lget(g, hits_loc); i32Const(g, 0x00f0); op(g, OP_i32_and); i32Const(g, 4); op(g, OP_i32_shl); op(g, OP_i32_or);
            lget(g, hits_loc); i32Const(g, 0x0f00); op(g, OP_i32_and); i32Const(g, 8); op(g, OP_i32_shl); op(g, OP_i32_or);
            lget(g, hits_loc); i32Const(g, 0xf000); op(g, OP_i32_and); i32Const(g, 12); op(g, OP_i32_shl); op(g, OP_i32_or);
            simdOp(g, SIMD_i32x4_splat);
            lset(g, nib_vec);
            let t01 = local(g, f, VT_v128);
            let sh_interleave: u8[16] = [0, 16, 1, 17, 2, 18, 3, 19, 0, 16, 1, 17, 2, 18, 3, 19];
            let sh_combine: u8[16] = [0, 1, 16, 17, 2, 3, 18, 19, 4, 5, 20, 21, 6, 7, 22, 23];
            lget(g, cmp_lut0); lget(g, nib_vec); simdOp(g, SIMD_i8x16_swizzle);
            lget(g, cmp_lut1); lget(g, nib_vec); simdOp(g, SIMD_i8x16_swizzle);
            simdOp(g, SIMD_i8x16_shuffle);
            for b in sh_interleave[..] { op(g, b); }
            lset(g, t01);
            let t23 = local(g, f, VT_v128);
            lget(g, cmp_lut2); lget(g, nib_vec); simdOp(g, SIMD_i8x16_swizzle);
            lget(g, cmp_c3);
            simdOp(g, SIMD_i8x16_shuffle);
            for b in sh_interleave[..] { op(g, b); }
            lset(g, t23);
            let packed_v = local(g, f, VT_v128);
            lget(g, vval_loc);
            lget(g, t01); lget(g, t23);
            simdOp(g, SIMD_i8x16_shuffle);
            for b in sh_combine[..] { op(g, b); }
            lget(g, cmp_add);
            simdOp(g, SIMD_i8x16_add);
            simdOp(g, SIMD_i8x16_swizzle);
            lset(g, packed_v);
            let out_ptr = local32(g, f);
            lget(g, f.append_base);
            lget(g, f.append_length);
            op(g, OP_i32_add);
            lset(g, out_ptr);
            for lane in 0..4 {
                lget(g, out_ptr);
                lget(g, packed_v);
                simdLaneOp(g, SIMD_i32x4_extract_lane, lane as u8);
                memOp(g, OP_i32_store, 0, 0);
                if lane < 3 {
                    lget(g, out_ptr);
                    lget(g, hits_loc);
                    if lane > 0 { i32Const(g, (lane * 4) as u32); op(g, OP_i32_shr_u); }
                    i32Const(g, 15); op(g, OP_i32_and);
                    op(g, OP_i32_popcnt);
                    op(g, OP_i32_add);
                    lset(g, out_ptr);
                }
            }
            lget(g, f.append_length);
            lget(g, exact_cnt);
            op(g, OP_i32_add);
            lset(g, f.append_length);
            popCheckedArraysAt(f, slack16);
            op(g, OP_else_);
            // Tight heap boundary (< 16 bytes slack): exact lane-by-lane i8 stores with zero overshoot.
            for lane in 0..16 {
                lget(g, hits_loc);
                i32Const(g, (1 as u32) << (lane as u32));
                op(g, OP_i32_and);
                let l_if = open(g, f, OP_if_);
                lget(g, f.append_base);
                lget(g, f.append_length);
                op(g, OP_i32_add);
                lget(g, vval_loc);
                simdLaneOp(g, SIMD_i8x16_extract_lane_u, lane as u8);
                memOp(g, OP_i32_store8, 0, 0);
                lget(g, f.append_length);
                i32Const(g, 1);
                op(g, OP_i32_add);
                lset(g, f.append_length);
                popCheckedArraysAt(f, l_if);
                close(g, f);
            }
            close(g, f);
            close(g, f);
            popCheckedArraysAt(f, has_hit);
            close(g, f);
        }
    } else if p.sink.port != 0 {
        let sk_sw = threeFindSwizzle(sw_word, sw_inv, sw_count, p.sink.present, false);
        if sk_sw >= 0 {
            threeEmitByteSetMask(g, f, chunk_locs[sw_slot[sk_sw] as i64], sw_kind[sk_sw], sw_lo[sk_sw], sw_hi[sk_sw], sw_pow2, sw_m7, sw_s16, true);
        } else {
            threeSimdEmitExpr(g, f, n, p.sink.present, preloop, interior[..], read_delta[..], hist_lag[..], hist_lag_wide[..], chunk_locs, vlocals[..], vmasks[..]);
        }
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

    if toggle_reg != 0 {
        lget(g, ks_after_vec);
        simdLaneOp(g, SIMD_i8x16_extract_lane_u, 15);
        i32Const(g, 1);
        op(g, OP_i32_and);
        lset(g, n.words[toggle_reg].local);
    }
    lget(g, idx_loc); i32Const(g, 16); op(g, OP_i32_add); lset(g, idx_loc);
    lget(g, ptr_loc); i32Const(g, 16); op(g, OP_i32_add); lset(g, ptr_loc);
    for si in 1..4 {
        if extra_ptrs[si] != three::missing {
            lget(g, extra_ptrs[si]); i32Const(g, 16); op(g, OP_i32_add); lset(g, extra_ptrs[si]);
        }
    }
    br(g, f, OP_br, simd_again);
    close(g, f);
    close(g, f);
    if sink_is_byte {
        lget(g, f.append_entry);
        lget(g, f.append_length);
        storeI32(g, rt::entry_length);
    }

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
        threeEmitFastLoad(g, stream, load_idx, stream0_item_ty);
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
    for si in 1..4 {
        if extra_used[si] && extra_guest[si] { p.streams[si].base = three::missing; }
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
    if top_guard && p.sink.port == 0 {
        for out in outputs[..result_count] {
            if out < count && uses_read[out] { top_guard = false; break; }
        }
    }
    // 2. O(log n) algebraic powering.
    if threeTryAlgebraic(g, f, n, p, preloop, top_guard, has_live_read, failure_word, false, true) {
        return true;
    }
    // Defer pure U32 affine range sums to stock O(1) Gauss closed form (`i64.mul`).
    if !wasm::threeOnly() && failure_word == 0 &&
        threeIsAffineRangeSum(n, preloop, has_live_read, p.sink.port != 0, live_past_count) {
        return false;
    }
    // 3. v128 byte-stream SIMD, 4-lane i32x4/f32x4 SIMD, or 2-lane f64x2 SIMD.
    if failure_word == 0 {
        let ok_simd, _ = threeTrySimd(g, f, n, p, preloop, loop_uses, uses_read, outputs, result_count, init_seed, top_guard, 0, false, true);
        if ok_simd { return true; }
        let ok_simd32, _ = threeTrySimd32(g, f, n, p, preloop, loop_uses, init_seed, top_guard, 0, false, true);
        if ok_simd32 { return true; }
        let ok_simdf64, _ = threeTrySimdF64(g, f, n, p, preloop, loop_uses, init_seed, top_guard, 0, false, true);
        if ok_simdf64 { return true; }
    } else if n.words[failure_word].form == three::Form.operation &&
        n.words[failure_word].op == core::Op.and_ &&
        (preloop[n.words[failure_word].a] || preloop[n.words[failure_word].b]) {
        let ok_simd32, _ = threeTrySimd32(g, f, n, p, preloop, loop_uses, init_seed, top_guard, 0, false, true);
        if ok_simd32 { return true; }
    }
    // 4. 4x register-only integer counted loop unroll (must be a top-guarded multi-register counted loop
    //    with no reads, no division/remainder, no float ops, and trip count not statically < 4).
    if top_guard && !has_live_read && p.reads.len == 0 && live_past_count >= 2 {
        let clk_w = n.words[n.clock];
        if clk_w.form == three::Form.operation && clk_w.op == core::Op.less &&
            n.words[clk_w.a].form == three::Form.past && n.words[clk_w.a].ty == wasmty::u32_ &&
            preloop[clk_w.b] && !threeConstTripLt(n, init_seed[clk_w.a], clk_w.b, 4) {
            let idx = clk_w.a;
            let step_w = n.words[n.words[idx].a];
            var body_ops: u32 = 0;
            var has_div_or_fp = false;
            for id in 1..count {
                if loop_live[id] && !preloop[id] {
                    let w .= n.words[id];
                    if !wasm::threeOnly() && (w.ty == wasmty::f32_ || w.ty == wasmty::f64_) {
                        has_div_or_fp = true;
                        break;
                    }
                    if w.form == three::Form.operation && (w.op == core::Op.div || w.op == core::Op.rem) {
                        has_div_or_fp = true;
                        break;
                    }
                    if w.form == three::Form.operation || w.form == three::Form.choose {
                        body_ops += 1;
                    }
                }
            }
            if !has_div_or_fp && step_w.form == three::Form.operation && step_w.op == core::Op.add &&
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
            else if w.ty == wasmty::f32_ { f32Const(g, 0); }
            else if w.ty == wasmty::f64_ { f64Const(g, 0, 0); }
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
    if top_guard && p.sink.port == 0 {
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
            preloop[clk_w.b] && !threeConstTripLt(n, init_seed[clk_w.a], clk_w.b, 4) {
            let idx = clk_w.a;
            let step_w = n.words[n.words[idx].a];
            var body_ops: u32 = 0;
            var has_fp = false;
            for id in 1..count {
                if loop_live[id] && !preloop[id] {
                    let w .= n.words[id];
                    if !wasm::threeOnly() && (w.ty == wasmty::f32_ || w.ty == wasmty::f64_) {
                        has_fp = true;
                        break;
                    }
                    if w.form == three::Form.operation || w.form == three::Form.choose {
                        body_ops += 1;
                    }
                }
            }
            if !has_fp && step_w.form == three::Form.operation && step_w.op == core::Op.add &&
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
    // Try Graph -> v128 SIMD (U8 byte streams, 4-lane i32x4/f32x4, 2-lane f64x2) before scalar loop.
    var err = Error.none;
    if failure_word == 0 {
        let did_simd, serr = threeTrySimd(g, f, n, p, preloop[..], loop_uses[..], uses_read[..], outputs[..], result_count, init_seed[..], top_guard, failure_word, need_bool_norm);
        if did_simd {
            if active_append { f.append_slot = 0xffffffff; f.append_limit = 0xffffffff; }
            return serr;
        }
        let did_simd32, serr32 = threeTrySimd32(g, f, n, p, preloop[..], loop_uses[..], init_seed[..], top_guard, failure_word, need_bool_norm);
        if did_simd32 {
            if active_append { f.append_slot = 0xffffffff; f.append_limit = 0xffffffff; }
            return serr32;
        }
        let did_simdf64, serrf64 = threeTrySimdF64(g, f, n, p, preloop[..], loop_uses[..], init_seed[..], top_guard, failure_word, need_bool_norm);
        if did_simdf64 {
            if active_append { f.append_slot = 0xffffffff; f.append_limit = 0xffffffff; }
            return serrf64;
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
                let did_fast32, ferr32 = threeTrySimd32(g, f, n, p, preloop[..], loop_uses[..], init_seed[..], top_guard, 0, need_bool_norm);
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

// Materialize shared post-loop expressions once in locals so post-loop DAGs
// (including after algebraic powering, SIMD, O(1) collapse, or scalar loops)
// emit linear rather than exponential Wasm.
fn threeMaterializePostLoop(g: Generator&, f: Fn&, n: three::Net&,
                            outputs: const u32[:], result_count: i64,
                            need_bool_norm: bool) {
    let count = n.words.len;
    var post_uses: u32[>..] = [];
    for _ in 0..count { post_uses.push(0); }
    var stack: u32[>..] = [];
    for i in 0..result_count {
        let out = outputs[i];
        if out != 0 && out < count { stack.push(out); }
    }
    while stack.len > 0 {
        let id = stack[stack.len - 1];
        stack.pop();
        let w .= n.words[id];
        if w.local != three::missing { continue; }
        let first = post_uses[id] == 0;
        post_uses[id] += 1;
        if !first { continue; }
        match w.form {
            choose => { stack.push(w.a); stack.push(w.b); stack.push(w.c); },
            operation => { stack.push(w.a); if w.b != 0 { stack.push(w.b); } },
            _ => {},
        }
    }
    for id in 1..count {
        let w = n.words[id];
        if post_uses[id] > 1 && w.local == three::missing &&
            (w.form == three::Form.choose || w.form == three::Form.operation) {
            threeWord(g, f, n, id as u32, 0, need_bool_norm);
            let dst = threeLocalSlot(g, f, w.ty);
            lset(g, dst);
            n.words[id].local = dst;
        }
    }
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
    let push_if = open(g, f, OP_if_);
    let value = threeResult(g, f, n, sink.payload, known_true, need_bool_norm);
    if f.append_slot != 0xffffffff && f.append_limit != 0xffffffff && !mayFork(g, f) &&
        tagOf(g, sink.handle.ty) == wasmty::Tag.array &&
        w(g, sink.handle, 0) == f.append_slot && w(g, sink.handle, 1) == f.append_generation {
        let element, eerr = elementOf(g, f, sink.handle.ty, sink.stmt);
        if eerr != Error.none { popCheckedArraysAt(f, push_if); close(g, f); return eerr; }
        let step, serr = stride(g, f, element, sink.stmt);
        if serr != Error.none { popCheckedArraysAt(f, push_if); close(g, f); return serr; }
        if step == 1 || step == 2 || step == 4 || step == 8 {
            threeEmitSinkEnsure(g, f, 1, step);
            let saved_lim = f.append_limit;
            f.append_limit = 0xffffffff;
            let _, err = emitStoragePushVal(g, f, sink.handle, value, sink.stmt, true);
            f.append_limit = saved_lim;
            popCheckedArraysAt(f, push_if);
            close(g, f);
            return err;
        }
    }
    let _, err = emitStoragePushVal(g, f, sink.handle, value, sink.stmt, true);
    popCheckedArraysAt(f, push_if);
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
        threeEmitFastLoad(g, stream, index, item.ty, read.offset);
        lset(g, item.a);
        return Error.none;
    }
    if !always_valid {
        if item.ty == wasmty::f32_ { f32Const(g, 0); }
        else if item.ty == wasmty::f64_ { f64Const(g, 0, 0); }
        else if three::isWide(item.ty) { i64Const(g, 0); }
        else { i32Const(g, 0); }
        lset(g, item.a);
        threeObserve(g, f, n, read.valid, known_true, need_bool_norm);
        let _ = open(g, f, OP_if_);
    }
    if stream.base != three::missing {
        threeEmitFastLoad(g, stream, index, item.ty, read.offset);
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
    line.append(" offset="); appendU32Dec(line, if root == 0 { 0 } else { g.units[f.unit - 1].span(root).start });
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
    if p.vstreams_used != 0 { line.append(" fused="); appendU32Dec(line, p.vstreams_used); }
    line.append(" reason="); line.append(why);
    line.push('\n');
    wasm::emitAllocReport(line[..]);
}

// Verify every word in the unsealed graph is 100% total (no integer div/rem, no float-to-int
// trunc, no resource-budget failure, and no unchecked array read traps) so stream fusion
// cannot reorder or elide any runtime trap.
fn threeNetIsTrapFree(n: const three::Net&, p: const ThreePlan&) -> bool {
    if n.failure != 0 { return false; }
    for read in p.reads[..] {
        if read.invalid != 0 && !three::isLitZero(n, read.invalid) { return false; }
    }
    for id in 1..n.words.len {
        let w .= n.words[id];
        if w.form != three::Form.operation { continue; }
        let aty = n.words[w.a].ty;
        if (w.op == core::Op.div || w.op == core::Op.rem) && !three::isFloat(aty) { return false; }
        if w.op == core::Op.convert_f32_u32 || w.op == core::Op.convert_f32_i32 { return false; }
        if w.op == core::Op.numeric_convert && three::isFloat(aty) && !three::isFloat(w.ty) { return false; }
    }
    return true;
}

// Emit a runtime OOM-sufficiency predicate (pushes i32 1 iff the unfused materializations
// of all elided intermediate streams plus optional sink are mathematically guaranteed to fit
// within heap_live_bytes, heap_top, max_heap_block, owner_top, and max_elements).
// Evaluates each stage against its own actual root physical stream length.
fn threeEmitFusionOomGuard(g: Generator&, f: Fn&, n: const three::Net&, p: const ThreePlan&, sink_stride: u32) {
    let rt = g.runtime_();
    let layout = rt.layout;
    let heap_budget = (layout.heap_end - layout.heap_base) as u64;
    let max_blk = if heap_budget < rt::max_heap_block as u64 { heap_budget } else { rt::max_heap_block as u64 };
    var stages: u64 = p.vstreams.len as u64;
    let worst_loc = local(g, f, VT_i64);
    i64Const(g, 0);
    lset(g, worst_loc);
    let elems_ok = local32(g, f);
    i32Const(g, 1);
    lset(g, elems_ok);
    // Each growing array bumps at most sum_{k=16..C} k < 4 * (N + 1) * B + 64 bytes
    // and peaks at <= 1.5 * C live bytes.
    for vs in p.vstreams[..] {
        let len_loc = n.words[p.streams[vs.root_stream].length].a;
        let sb = vs.stride as u64;
        lget(g, worst_loc);
        lget(g, len_loc);
        op(g, OP_i64_extend_i32_u);
        i64Const(g, 1);
        op(g, OP_i64_add);
        i64Const(g, (4 * sb) as! i64);
        op(g, OP_i64_mul);
        i64Const(g, 64);
        op(g, OP_i64_add);
        op(g, OP_i64_add);
        lset(g, worst_loc);

        lget(g, elems_ok);
        lget(g, len_loc);
        op(g, OP_i64_extend_i32_u);
        i64Const(g, 1);
        op(g, OP_i64_add);
        i64Const(g, sb as! i64);
        op(g, OP_i64_mul);
        i64Const(g, rt::max_elements as u64 as! i64);
        op(g, OP_i64_le_u);
        op(g, OP_i32_and);
        lset(g, elems_ok);
    }
    if p.sink.port != 0 {
        stages += 1;
        let len_loc = n.words[p.streams[p.sink.root_stream].length].a;
        let sb = sink_stride as u64;
        lget(g, worst_loc);
        lget(g, len_loc);
        op(g, OP_i64_extend_i32_u);
        i64Const(g, 1);
        op(g, OP_i64_add);
        i64Const(g, (4 * sb) as! i64);
        op(g, OP_i64_mul);
        i64Const(g, 64);
        op(g, OP_i64_add);
        op(g, OP_i64_add);
        lset(g, worst_loc);

        lget(g, elems_ok);
        lget(g, len_loc);
        op(g, OP_i64_extend_i32_u);
        i64Const(g, 1);
        op(g, OP_i64_add);
        i64Const(g, sb as! i64);
        op(g, OP_i64_mul);
        i64Const(g, rt::max_elements as u64 as! i64);
        op(g, OP_i64_le_u);
        op(g, OP_i32_and);
        lset(g, elems_ok);
    }
    // 1. worst_bytes <= min(heap_budget, max_heap_block)
    lget(g, worst_loc);
    i64Const(g, max_blk as! i64);
    op(g, OP_i64_le_u);

    // 2. heap_live_bytes + worst_bytes <= heap_budget
    gget(g, rt.heap_live_bytes);
    op(g, OP_i64_extend_i32_u);
    lget(g, worst_loc);
    op(g, OP_i64_add);
    i64Const(g, heap_budget as! i64);
    op(g, OP_i64_le_u);
    op(g, OP_i32_and);

    // 3. heap_top + worst_bytes <= heap_budget
    gget(g, rt.heap_top);
    op(g, OP_i64_extend_i32_u);
    lget(g, worst_loc);
    op(g, OP_i64_add);
    i64Const(g, heap_budget as! i64);
    op(g, OP_i64_le_u);
    op(g, OP_i32_and);

    // 4. owner_top + stages * entry_bytes <= persistent_split
    gget(g, rt.owner_top);
    op(g, OP_i64_extend_i32_u);
    i64Const(g, (stages * (rt::entry_bytes as u64)) as! i64);
    op(g, OP_i64_add);
    i64Const(g, layout.persistent_split as u64 as! i64);
    op(g, OP_i64_le_u);
    op(g, OP_i32_and);

    // 5. All per-stage element limits
    lget(g, elems_ok);
    op(g, OP_i32_and);
}

fn threeBindStreamPort(g: Generator&, f: Fn&, n: three::Net&, stream: ThreeStream&, streams_typed: bool) -> Error {
    if !streams_typed {
        let elem_ty, eerr = elementOf(g, f, stream.source.ty, stream.site);
        if eerr != Error.none { return eerr; }
        let step, serr = stride(g, f, elem_ty, stream.site);
        if serr != Error.none { return serr; }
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
        if err != Error.none { return err; }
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
                    } else if !three::isScalar(stream.elem_ty) {
                        stream.base = ensureCheckedGuestView(g, f, stream.source, step, stream.site);
                        stream.mem_idx = 0;
                    }
                }
            }
        }
        threeSetPort(n, stream.length, length);
    }
    return Error.none;
}

// Fast zero-allocation pre-scan: in default mixed mode, `tryThree` only lowers
// bodies containing at least one Core `loop_` node (which also represents every
// comprehension). Rejecting straight-line functions up front avoids allocating
// `ThreePlan` / `three::Net` on large modules like `squid-ts`.
recursive fn threeNodeHasLoop(m: const Module&, id: u32, budget: i64&) -> bool {
    if id == 0 || budget <= 0 { return false; }
    budget -= 1;
    let v = m.node(id);
    match v.tag {
        loop_ => { return true; },
        block_, suite, product, record, array, array_op, storage => {
            for ch in m.children(id) {
                if threeNodeHasLoop(m, ch, budget) { return true; }
            }
            return false;
        },
        bind, pattern_bind, construct => { return threeNodeHasLoop(m, v.b, budget); },
        return_, project => { return threeNodeHasLoop(m, v.a, budget); },
        scalar, associated, apply, logical => {
            return threeNodeHasLoop(m, v.a, budget) || threeNodeHasLoop(m, v.b, budget);
        },
        if_value, if_stmt => {
            return threeNodeHasLoop(m, v.a, budget) || threeNodeHasLoop(m, v.b, budget) ||
                threeNodeHasLoop(m, v.c, budget);
        },
        call => {
            for arg in m.call(id).arguments {
                if threeNodeHasLoop(m, arg, budget) { return true; }
            }
            return false;
        },
        match_ => {
            for arg in m.matchInputs(id) {
                if threeNodeHasLoop(m, arg, budget) { return true; }
            }
            for arm in m.matchArms(id) {
                if threeNodeHasLoop(m, arm.guard_, budget) || threeNodeHasLoop(m, arm.body, budget) {
                    return true;
                }
            }
            return false;
        },
        _ => { return false; },
    }
}

fn tryThree(g: Generator&, f: Fn&, m: const Module&, root: u32, body: bool, eligible: bool = true) -> Val, bool, Error {
    if !wasm::threeOnly() && !wasm::threeBits() {
        if !eligible || m.loops.len == 0 { return neverVal(), false, Error.none; }
        if body {
            var lb: i64 = 1024;
            if !threeNodeHasLoop(m, root, lb) { return neverVal(), false, Error.none; }
        }
    }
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
    if body && eligible && !wasm::singleShotEnabled() {
        let out = g.s.instances[f.instance_id].result;
        let sink_arr = threeUnwrapArraySink(g, out);
        if sink_arr != wasmty::never { p.sink.ty = sink_arr; }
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
        if word != p.sink.port || p.sink.payload == 0 || n.clock == 0 || threeUnwrapArraySink(g, expected) != p.sink.ty {
            let _ = threeReject(p, root, "collector-result");
        }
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
    if p.reason.len == 0 && p.vstreams.len != 0 {
        var all_consumed = p.vstreams_used != 0;
        for vs in p.vstreams[..] {
            if !vs.consumed || vs.root_stream < 0 || (vs.root_stream as i64) >= p.streams.len {
                all_consumed = false;
                break;
            }
        }
        if p.sink.port != 0 && (p.sink.root_stream < 0 || (p.sink.root_stream as i64) >= p.streams.len) {
            all_consumed = false;
        }
        if !all_consumed || !body || p.streams.len == 0 || !threeNetIsTrapFree(n, p) ||
            wasm::threeBits() || wasm::threeOnly() || mayFork(g, f) ||
            wasm::parallelStorage() || wasm::singleShotEnabled() || wasm::memory64Enabled() {
            let _ = threeReject(p, root, "virtual-fusion");
        }
    }
    if p.reason.len == 0 && !n.broken { threeCloseLoop(p, n, true); }
    if p.reason.len == 0 && !three::seal(n, outputs[..]) { let _ = threeReject(p, root, "budget-or-invalid"); }
    // Defense in depth: reject any live Form.input word with `a == missing` that is not
    // an expected stream length, read item, or sink port (prevents unbound symbolic ICEs).
    if p.reason.len == 0 {
        for wid in 1..n.words.len {
            let w .= n.words[wid];
            if !w.live || w.form != three::Form.input || w.a != three::missing { continue; }
            var expected_port = (wid as u32 == p.sink.port);
            if !expected_port {
                for st in p.streams[..] {
                    if wid as u32 == st.length { expected_port = true; break; }
                }
            }
            if !expected_port {
                for rd in p.reads[..] {
                    if wid as u32 == rd.item { expected_port = true; break; }
                }
            }
            if !expected_port {
                let _ = threeReject(p, root, "unbound-input");
                break;
            }
        }
    }
    var prep_preloop: bool[>..] = [];
    var prep_uses_read: bool[>..] = [];
    var prep_alias: u32[>..] = [];
    var prep_init_seed: u32[>..] = [];
    var prep_loop_uses: u32[>..] = [];
    var prep_total_uses: u32[>..] = [];
    var prep_loop_live: bool[>..] = [];
    var streams_typed = false;
    if p.reason.len == 0 && !wasm::threeOnly() && !wasm::threeBits() {
        let sink_is_uncond = p.sink.port != 0 && m.node(p.sink.stmt).tag != core::Tag.if_stmt && p.vstreams_used == 0;
        let sink_elem_ty = if p.sink.port != 0 { g.types.node(p.sink.ty).a } else { wasmty::never };
        if n.clock == 0 {
            // In default `--squid-three` mode, leave straight-line bodies without
            // resource-budget observations or fused virtual streams to the direct backend.
            if n.failure == 0 && p.vstreams_used == 0 {
                let _ = threeReject(p, root, "straight-line");
            }
        } else if p.sink.port == 0 || sink_is_uncond || sink_elem_ty == wasmty::u8_ || sink_elem_ty == wasmty::i8_ ||
            sink_elem_ty == wasmty::f32_ || sink_elem_ty == wasmty::f64_ || p.vstreams_used != 0 {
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
            if p.vstreams_used == 0 && !threeLoopIsProfitable(g, f, n, p, outputs[..], result_count, prep_preloop[..], prep_uses_read[..], prep_init_seed[..], prep_loop_uses[..], prep_loop_live[..]) {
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
        } else if loop_region { threeReport(g, f, root, "declined", p.reason, p, n); }
        return neverVal(), false, Error.none;
    }
    for site in p.constants[..] { reloc::unpatchableOperand(site.unit, site.node); }
    // Guarded Wave 10 cross-loop stream fusion: emit a lightweight runtime OOM-sufficiency
    // check before the fused SIMD body and deliver directly to the function's exit label;
    // when near OOM, fall straight through to the exact unfused `stmt(g, f, root)`.
    let guarded_fusion = p.vstreams_used != 0;
    var guard_if: u32 = 0;
    var saved_checked_views: i64 = 0;
    var saved_append_slot: u32 = 0xffffffff;
    var saved_append_entry: u32 = 0xffffffff;
    var saved_append_base: u32 = 0xffffffff;
    var saved_append_length: u32 = 0xffffffff;
    var saved_append_limit: u32 = 0xffffffff;
    var prebound: bool[>..] = [];
    for _ in 0..p.streams.len { prebound.push(false); }
    if guarded_fusion {
        for vs in p.vstreams[..] {
            let rs = vs.root_stream as i64;
            if !prebound[rs] {
                let serr0 = threeBindStreamPort(g, f, n, p.streams[rs], streams_typed);
                if serr0 != Error.none { return neverVal(), true, serr0; }
                prebound[rs] = true;
            }
        }
        var sink_stride: u32 = 0;
        if p.sink.port != 0 {
            let rs = p.sink.root_stream as i64;
            if !prebound[rs] {
                let serr0 = threeBindStreamPort(g, f, n, p.streams[rs], streams_typed);
                if serr0 != Error.none { return neverVal(), true, serr0; }
                prebound[rs] = true;
            }
            let ss, sserr = stride(g, f, g.types.node(p.sink.ty).a, p.sink.seed);
            if sserr != Error.none { return neverVal(), true, sserr; }
            sink_stride = ss;
        }
        threeEmitFusionOomGuard(g, f, n, p, sink_stride);
        guard_if = open(g, f, OP_if_);
        saved_checked_views = f.checked_views_len;
        saved_append_slot = f.append_slot;
        saved_append_entry = f.append_entry;
        saved_append_base = f.append_base;
        saved_append_length = f.append_length;
        saved_append_limit = f.append_limit;
    }
    if p.sink.port != 0 {
        let sink_elem = g.types.node(p.sink.ty).a;
        let children = m.children(p.sink.seed);
        let values = g.reserveVals(children.len);
        for child, i in children {
            let cn = m.node(child);
            if sink_elem == wasmty::f32_ {
                let loc = local(g, f, VT_f32);
                f32Const(g, cn.a);
                lset(g, loc);
                g.s.vals[values.start + i] = valOf1(g, sink_elem, loc);
            } else if sink_elem == wasmty::f64_ {
                let loc = local(g, f, VT_f64);
                f64Const(g, cn.a, cn.b);
                lset(g, loc);
                g.s.vals[values.start + i] = valOf1(g, sink_elem, loc);
            } else if three::isWide(sink_elem) {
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
    for si in 0..p.streams.len {
        if prebound[si] { continue; }
        let serr = threeBindStreamPort(g, f, n, p.streams[si], streams_typed);
        if serr != Error.none { return neverVal(), true, serr; }
    }
    for read in p.reads[..] { threeSetPort(n, read.item, threeLocalSlot(g, f, n.words[read.item].ty)); }
    let need_bool_norm = body && f.exported;
    if wasm::threeBits() {
        let err = threeEmitBits(g, f, n, p);
        if err != Error.none { return neverVal(), true, err; }
    } else {
        let err = threeEmitWords(g, f, n, p, outputs, result_count, need_bool_norm, prep_preloop, prep_uses_read, prep_alias, prep_init_seed, prep_loop_uses, prep_total_uses, prep_loop_live);
        if err != Error.none { return neverVal(), true, err; }
        if n.clock != 0 && p.sink.port == 0 {
            threeMaterializePostLoop(g, f, n, outputs[..], result_count, need_bool_norm);
        }
    }
    threeReport(g, f, root, if body { "body" } else { "region" }, "ok", p, n);
    if guarded_fusion {
        let fast_val = if p.sink.port != 0 {
            Val { expected, p.sink.handle.start, p.sink.handle.len }
        } else {
            threeResult(g, f, n, word, 0, need_bool_norm)
        };
        let fn_label = g.s.labels[f.labels_base];
        let derr = deliver(g, f, fast_val, fn_label.result, root);
        if derr != Error.none { return neverVal(), true, derr; }
        br(g, f, OP_br, fn_label.depth);
        popCheckedArraysAt(f, guard_if);
        f.checked_views_len = saved_checked_views;
        f.append_slot = saved_append_slot;
        f.append_entry = saved_append_entry;
        f.append_base = saved_append_base;
        f.append_length = saved_append_length;
        f.append_limit = saved_append_limit;
        close(g, f);
        f.lead.body = 0;
        f.lead.choice = 0;
        f.direct_returns = false;
        return neverVal(), false, Error.none;
    }
    if loop_region {
        for carry, i in m.loopCarries(root) {
            let value = threeResult(g, f, n, p.breaks[i], 0, need_bool_norm);
            bindPut(g, f, carry.outgoing, value);
        }
        let info = m.loopInfo(root);
        if info.kind == core::LoopKind.forever && !info.can_exit { return neverVal(), true, Error.none; }
        return unitVal(), true, Error.none;
    }
    if p.sink.port != 0 { return Val { expected, p.sink.handle.start, p.sink.handle.len }, true, Error.none; }
    return threeResult(g, f, n, word, 0, need_bool_norm), true, Error.none;
}

// ---------------------------------------------------------------------------
// Compile-time constant byte LUT evaluation & escaping-return SIMD fast-forward
// ---------------------------------------------------------------------------

// Evaluate a pure, loop-free scalar word in `n` with a single symbolic input `in_word = in_val`.
fn threeEvalNetPure(n: const three::Net&, root: u32, in_word: u32, in_val: u64) -> bool, u64 {
    if root == 0 || root >= n.words.len || n.words.len > 512 { return false, 0; }
    var vals: u64[512] = [0; 512];
    for id in 1..((root as i64) + 1) {
        let w .= n.words[id];
        match w.form {
            literal => { vals[id] = three::literalU64(n, id as u32); },
            input => {
                if id as u32 == in_word { vals[id] = in_val; }
                else { vals[id] = 0; }
            },
            choose => {
                if w.a >= id as u32 || w.b >= id as u32 || w.c >= id as u32 { return false, 0; }
                vals[id] = if (vals[w.a] & 1) != 0 { vals[w.b] } else { vals[w.c] };
            },
            operation => {
                if w.a >= id as u32 || (w.b != 0 && w.b >= id as u32) { return false, 0; }
                let vb = if w.b != 0 { vals[w.b] } else { 0 };
                let out, ok = three::evalScalarOp(w.op, n.words[w.a].ty, w.ty, vals[w.a], vb);
                if !ok { return false, 0; }
                vals[id] = out;
            },
            _ => { vals[id] = 0; },
        }
    }
    return true, vals[root];
}

// Verify `root` depends only on literals and `in_word` (no other inputs, past registers, or pairs).
recursive fn threePureDependsOnlyOn(n: const three::Net&, id: u32, in_word: u32, seen: u8[512]&, depth: u32) -> bool {
    if depth > 48 || id == 0 || id >= 512 { return false; }
    if seen[id] != 0 { return true; }
    let w .= n.words[id];
    if three::width(w.ty) == 0 { return false; }
    match w.form {
        literal => { seen[id] = 1; return true; },
        input => {
            if id != in_word { return false; }
            seen[id] = 1;
            return true;
        },
        choose => {
            if !threePureDependsOnlyOn(n, w.a, in_word, seen, depth + 1) ||
                !threePureDependsOnlyOn(n, w.b, in_word, seen, depth + 1) ||
                !threePureDependsOnlyOn(n, w.c, in_word, seen, depth + 1) { return false; }
            seen[id] = 1;
            return true;
        },
        operation => {
            if !threePureDependsOnlyOn(n, w.a, in_word, seen, depth + 1) { return false; }
            if w.b != 0 && !threePureDependsOnlyOn(n, w.b, in_word, seen, depth + 1) { return false; }
            seen[id] = 1;
            return true;
        },
        _ => { return false; },
    }
}

// Unwrap single-statement suites, ordinary blocks, and plain returns to the inner expression.
fn threeUnwrapExprBody(m: const Module&, id: u32) -> u32 {
    var cur = id;
    for _ in 0..8 {
        if cur == 0 { return 0; }
        let n = m.node(cur);
        if (n.tag == core::Tag.suite || (n.tag == core::Tag.block_ && n.c == 0)) && n.b == 1 {
            cur = m.children(cur)[0];
        } else if n.tag == core::Tag.return_ && n.c == 0 {
            cur = n.a;
        } else { break; }
    }
    return cur;
}

fn threeIsUnitConst(m: const Module&, id: u32) -> bool {
    if id == 0 || m.typeOf(id) != types::unit { return false; }
    let n = m.node(id);
    return n.tag == core::Tag.constant || (n.tag == core::Tag.product && m.children(id).len == 0);
}

// Resolve an immutable pool-backed `#[U8]` (or full `[..]` view of one) to its exact
// compile-time byte table `lut_out[0..len]` (`1 <= len <= 256`).
// Supports literal byte arrays and pure 0..N range comprehensions (directly or via a pure
// nullary/unit-argument helper function).
fn threeResolveConstByteLut(g: Generator&, f: Fn&, container: Val,
                            consts_out: ThreeLiteral[>..]&, deps_out: BindingRef[>..]&,
                            lut_out: u8[256]&) -> bool, u32 {
    let ctag = tagOf(g, container.ty);
    if ctag != wasmty::Tag.array && ctag != wasmty::Tag.view { return false, 0; }
    if g.types.node(container.ty).a != wasmty::u8_ { return false, 0; }
    if container.len < 2 { return false, 0; }
    if ctag == wasmty::Tag.view && viewMemKind(g, f, container) != 0 { return false, 0; }
    let cp_idx = findCheckedPoolByHandle(f, w(g, container, 0), w(g, container, 1));
    if cp_idx < 0 { return false, 0; }
    let cp = f.checked_pools[cp_idx];
    if !g.hasUnit(cp.unit) || cp.binding == 0 { return false, 0; }
    let pm .= g.units[cp.unit - 1];
    let pbody .= pm.body(cp.binding);
    if !pbody || pbody.is_function || pbody.root == 0 { return false, 0; }

    var cur_unit = cp.unit;
    var root = threeUnwrapExprBody(pm, pbody.root);
    if root == 0 { return false, 0; }
    var maker_dep = BindingRef { 0, 0 };

    // Follow a single nullary/unit-argument helper call (e.g. `const tbl = make_tbl ()`).
    let rn = pm.node(root);
    var callee = BindingRef { 0, 0 };
    if rn.tag == core::Tag.call {
        let call = pm.call(root);
        if call.arguments.len == 0 || (call.arguments.len == 1 && threeIsUnitConst(pm, call.arguments[0])) {
            callee = recordAliasChain(g, g.resolve(pm, call.target));
        }
    } else if rn.tag == core::Tag.apply && threeIsUnitConst(pm, rn.b) &&
        pm.node(rn.a).tag == core::Tag.reference && localRef(pm, rn.a) == 0 {
        callee = recordAliasChain(g, g.resolve(pm, pm.reference(rn.a)));
    }
    if callee.unit != 0 && callee.binding != 0 && g.hasUnit(callee.unit) {
        let fm .= g.units[callee.unit - 1];
        if callee.binding >= fm.bindings.len ||
            ast::isNoInlineHint(fm.binding(callee.binding).capability_parameters.inline_hint) {
            g.recordInlined(cp.unit, cp.binding);
            g.recordInlined(callee.unit, callee.binding);
            return false, 0;
        }
        let fbody .= fm.body(callee.binding);
        if !fbody || !fbody.is_function || fbody.runtime || fbody.is_kernel || fbody.exported || fbody.root == 0 {
            g.recordInlined(cp.unit, cp.binding);
            g.recordInlined(callee.unit, callee.binding);
            return false, 0;
        }
        let params = fm.bodyParameters(fbody);
        if params.len > 1 || (params.len == 1 && params[0].ty != types::unit) {
            g.recordInlined(cp.unit, cp.binding);
            g.recordInlined(callee.unit, callee.binding);
            return false, 0;
        }
        cur_unit = callee.unit;
        root = threeUnwrapExprBody(fm, fbody.root);
        maker_dep = callee;
    }
    if root == 0 {
        g.recordInlined(cp.unit, cp.binding);
        if maker_dep.unit != 0 { g.recordInlined(maker_dep.unit, maker_dep.binding); }
        return false, 0;
    }

    let um .= g.units[cur_unit - 1];
    let uroot = um.node(root);

    // Case 1: Literal byte array `#[b0, b1, ...]`.
    if uroot.tag == core::Tag.array {
        let children = um.children(root);
        if children.len == 0 || children.len > 256 {
            g.recordInlined(cp.unit, cp.binding);
            if maker_dep.unit != 0 { g.recordInlined(maker_dep.unit, maker_dep.binding); }
            return false, 0;
        }
        for child, i in children {
            let cn = um.node(child);
            if cn.tag != core::Tag.constant || threeType(um, child) != wasmty::u8_ {
                g.recordInlined(cp.unit, cp.binding);
                if maker_dep.unit != 0 { g.recordInlined(maker_dep.unit, maker_dep.binding); }
                return false, 0;
            }
            lut_out[i] = (cn.a & 0xff) as u8;
        }
        for child in children { consts_out.push(ThreeLiteral { cur_unit, child }); }
        deps_out.push(BindingRef { cp.unit, cp.binding });
        if maker_dep.unit != 0 { deps_out.push(maker_dep); }
        return true, children.len as u32;
    }

    // Case 2: Pure comprehension `#[elem(i) | i <- 0..N]` (3-stmt block/suite: seed, loop, return).
    if !((uroot.tag == core::Tag.block_ && (uroot.c == 0 || uroot.c == 2)) || uroot.tag == core::Tag.suite) || uroot.b != 3 {
        g.recordInlined(cp.unit, cp.binding);
        if maker_dep.unit != 0 { g.recordInlined(maker_dep.unit, maker_dep.binding); }
        return false, 0;
    }
    let bch = um.children(root);
    let seed = um.node(bch[0]);
    let loop_id = bch[1];
    let ret = um.node(bch[2]);
    if seed.tag != core::Tag.bind || seed.c != 0 || um.node(seed.b).tag != core::Tag.array ||
        um.children(seed.b).len != 0 || um.node(loop_id).tag != core::Tag.loop_ {
        g.recordInlined(cp.unit, cp.binding);
        if maker_dep.unit != 0 { g.recordInlined(maker_dep.unit, maker_dep.binding); }
        return false, 0;
    }
    let arr_ty, arr_ok = lowerInEnv(g, um, um.typeOf(seed.b), Env {});
    if !arr_ok || tagOf(g, arr_ty) != wasmty::Tag.array || g.types.node(arr_ty).a != wasmty::u8_ {
        g.recordInlined(cp.unit, cp.binding);
        if maker_dep.unit != 0 { g.recordInlined(maker_dep.unit, maker_dep.binding); }
        return false, 0;
    }
    let linfo = um.loopInfo(loop_id);
    let lcarries = um.loopCarries(loop_id);
    if linfo.kind != core::LoopKind.range || linfo.can_exit || lcarries.len != 1 ||
        lcarries[0].incoming != seed.a || linfo.pattern == 0 ||
        um.pattern(linfo.pattern).tag != core::PatternTag.bind {
        g.recordInlined(cp.unit, cp.binding);
        if maker_dep.unit != 0 { g.recordInlined(maker_dep.unit, maker_dep.binding); }
        return false, 0;
    }
    let carry = lcarries[0];
    if ret.tag != core::Tag.return_ || ret.c != 0 || localRef(um, ret.a) != carry.outgoing {
        g.recordInlined(cp.unit, cp.binding);
        if maker_dep.unit != 0 { g.recordInlined(maker_dep.unit, maker_dep.binding); }
        return false, 0;
    }
    if um.typeOf(linfo.first) != types::u32_type || um.typeOf(linfo.end) != types::u32_type {
        g.recordInlined(cp.unit, cp.binding);
        if maker_dep.unit != 0 { g.recordInlined(maker_dep.unit, maker_dep.binding); }
        return false, 0;
    }
    let n_first = um.node(linfo.first);
    let n_end = um.node(linfo.end);
    if n_first.tag != core::Tag.constant || n_first.a != 0 || n_end.tag != core::Tag.constant ||
        n_end.a == 0 || n_end.a > 256 {
        if n_first.tag == core::Tag.constant { reloc::unpatchableOperand(cur_unit, linfo.first); }
        if n_end.tag == core::Tag.constant { reloc::unpatchableOperand(cur_unit, linfo.end); }
        g.recordInlined(cp.unit, cp.binding);
        if maker_dep.unit != 0 { g.recordInlined(maker_dep.unit, maker_dep.binding); }
        return false, 0;
    }
    let lut_len = n_end.a;
    let elem_node, pred_node, why = appendStream(g, um, um.singleLoopStatement(linfo.body), arr_ty, carry.iteration, carry.backedge, true);
    if why.len != 0 || pred_node != 0 || um.typeOf(elem_node) != types::u8_type {
        reloc::unpatchableOperand(cur_unit, linfo.first);
        reloc::unpatchableOperand(cur_unit, linfo.end);
        g.recordInlined(cp.unit, cp.binding);
        if maker_dep.unit != 0 { g.recordInlined(maker_dep.unit, maker_dep.binding); }
        return false, 0;
    }

    var lp = ThreePlan {};
    var ln = three::Net {};
    ln.packed = true;
    three::start(ln);
    lp.yes = three::literal(ln, wasmty::boolean, 1);
    lp.no = three::literal(ln, wasmty::boolean, 0);
    lp.path = lp.yes;
    let i_word = three::input(ln, wasmty::u32_, 0);
    threeBind(lp, um.pattern(linfo.pattern).a, i_word);
    let elem_word = threeWalk(g, f, um, lp, ln, elem_node, 0);
    if lp.reason.len != 0 || ln.broken || ln.clock != 0 || ln.failure != 0 ||
        lp.reads.len != 0 || lp.streams.len != 0 || lp.exits.len != 0 ||
        lp.regs.len != 0 || lp.pending.len != 0 ||
        elem_word == 0 || ln.words[elem_word].ty != wasmty::u8_ {
        reloc::unpatchableOperand(cur_unit, linfo.first);
        reloc::unpatchableOperand(cur_unit, linfo.end);
        for c in lp.constants[..] { reloc::unpatchableOperand(c.unit, c.node); }
        g.recordInlined(cp.unit, cp.binding);
        if maker_dep.unit != 0 { g.recordInlined(maker_dep.unit, maker_dep.binding); }
        return false, 0;
    }
    var seen: u8[512] = [0; 512];
    if !threePureDependsOnlyOn(ln, elem_word, i_word, seen, 0) {
        reloc::unpatchableOperand(cur_unit, linfo.first);
        reloc::unpatchableOperand(cur_unit, linfo.end);
        for c in lp.constants[..] { reloc::unpatchableOperand(c.unit, c.node); }
        g.recordInlined(cp.unit, cp.binding);
        if maker_dep.unit != 0 { g.recordInlined(maker_dep.unit, maker_dep.binding); }
        return false, 0;
    }
    for iv in 0..(lut_len as i64) {
        let ok, val = threeEvalNetPure(ln, elem_word, i_word, iv as u64);
        if !ok {
            reloc::unpatchableOperand(cur_unit, linfo.first);
            reloc::unpatchableOperand(cur_unit, linfo.end);
            for c in lp.constants[..] { reloc::unpatchableOperand(c.unit, c.node); }
            g.recordInlined(cp.unit, cp.binding);
            if maker_dep.unit != 0 { g.recordInlined(maker_dep.unit, maker_dep.binding); }
            return false, 0;
        }
        lut_out[iv] = (val & 0xff) as u8;
    }
    consts_out.push(ThreeLiteral { cur_unit, linfo.first });
    consts_out.push(ThreeLiteral { cur_unit, linfo.end });
    for c in lp.constants[..] { consts_out.push(c); }
    deps_out.push(BindingRef { cp.unit, cp.binding });
    if maker_dep.unit != 0 { deps_out.push(maker_dep); }
    return true, lut_len;
}

// Match `u8_word.to_u32` compared against a U32 literal `< 256` (which `three::operation`
// narrows to a direct U8 comparison `u8_word < lim_u8`).
fn threeUnwrapNarrowU32(n: const three::Net&, idx_w: u32, lim_w: u32) -> bool, u32, u32 {
    if idx_w == 0 || lim_w == 0 { return false, 0, 0; }
    let iw .= n.words[idx_w];
    if iw.form != three::Form.operation || iw.op != core::Op.numeric_convert || iw.ty != wasmty::u32_ {
        return false, 0, 0;
    }
    if iw.a == 0 || n.words[iw.a].ty != wasmty::u8_ || !three::isLiteral(n, lim_w) { return false, 0, 0; }
    let uv = three::literalU64(n, lim_w);
    if uv >= 256 { return false, 0, 0; }
    return true, iw.a, uv as u32;
}
fn threeIsU8Lit(n: const three::Net&, id: u32, val: u32) -> bool {
    return id != 0 && three::isLiteral(n, id) && n.words[id].ty == wasmty::u8_ && three::literalU64(n, id) == val as u64;
}

// Pure structural check that `path == true` implies `idx_w < lim_w` (never mutates `n`
// and never depends on `n.word_map` CSE population).
fn threeIsLtPair(n: const three::Net&, id: u32, idx_w: u32, lim_w: u32) -> bool {
    if id == 0 { return false; }
    let w .= n.words[id];
    if w.form != three::Form.operation { return false; }
    let has_narrow, nsrc, nlim = threeUnwrapNarrowU32(n, idx_w, lim_w);
    if w.op == core::Op.less && (
        (w.a == idx_w && w.b == lim_w) || (has_narrow && w.a == nsrc && threeIsU8Lit(n, w.b, nlim))) {
        return true;
    }
    if w.op == core::Op.greater && (
        (w.a == lim_w && w.b == idx_w) || (has_narrow && threeIsU8Lit(n, w.a, nlim) && w.b == nsrc)) {
        return true;
    }
    if w.op == core::Op.not_ && w.a != 0 {
        let iw .= n.words[w.a];
        if iw.form == three::Form.operation {
            if iw.op == core::Op.greater_equal && (
                (iw.a == idx_w && iw.b == lim_w) || (has_narrow && iw.a == nsrc && threeIsU8Lit(n, iw.b, nlim))) {
                return true;
            }
            if iw.op == core::Op.less_equal && (
                (iw.a == lim_w && iw.b == idx_w) || (has_narrow && threeIsU8Lit(n, iw.a, nlim) && iw.b == nsrc)) {
                return true;
            }
        }
    }
    return false;
}
fn threeIsGePair(n: const three::Net&, id: u32, idx_w: u32, lim_w: u32) -> bool {
    if id == 0 { return false; }
    let w .= n.words[id];
    if w.form != three::Form.operation { return false; }
    let has_narrow, nsrc, nlim = threeUnwrapNarrowU32(n, idx_w, lim_w);
    if w.op == core::Op.greater_equal && (
        (w.a == idx_w && w.b == lim_w) || (has_narrow && w.a == nsrc && threeIsU8Lit(n, w.b, nlim))) {
        return true;
    }
    if w.op == core::Op.less_equal && (
        (w.a == lim_w && w.b == idx_w) || (has_narrow && threeIsU8Lit(n, w.a, nlim) && w.b == nsrc)) {
        return true;
    }
    return false;
}
recursive fn threePathImpliesLt(n: const three::Net&, path: u32, idx_w: u32, lim_w: u32, depth: u32 = 0) -> bool {
    if depth > 12 || path == 0 || idx_w == 0 || lim_w == 0 { return false; }
    if threeIsLtPair(n, path, idx_w, lim_w) { return true; }
    let w .= n.words[path];
    if w.form == three::Form.operation && w.op == core::Op.and_ {
        return threePathImpliesLt(n, w.a, idx_w, lim_w, depth + 1) || threePathImpliesLt(n, w.b, idx_w, lim_w, depth + 1);
    }
    if w.form == three::Form.operation && w.op == core::Op.or_ {
        return threePathImpliesLt(n, w.a, idx_w, lim_w, depth + 1) && threePathImpliesLt(n, w.b, idx_w, lim_w, depth + 1);
    }
    if w.form == three::Form.choose {
        if three::isLitZero(n, w.b) {
            return threeIsGePair(n, w.a, idx_w, lim_w) || threePathImpliesLt(n, w.c, idx_w, lim_w, depth + 1);
        }
        if three::isLitZero(n, w.c) {
            return threePathImpliesLt(n, w.a, idx_w, lim_w, depth + 1) || threePathImpliesLt(n, w.b, idx_w, lim_w, depth + 1);
        }
        return threePathImpliesLt(n, w.b, idx_w, lim_w, depth + 1) && threePathImpliesLt(n, w.c, idx_w, lim_w, depth + 1);
    }
    return false;
}

// Lookup a binding in `p.bindings` first, then in `f.bindings` (for preloop scalars).
fn threeFFLocal(g: Generator&, f: const Fn&, m: const Module&, p: ThreePlan&, n: three::Net&,
                id: u32, binding: u32) -> u32 {
    if binding == 0 { return threeReject(p, id, "ff-nonlocal"); }
    var end = p.bindings.len;
    while end > p.base {
        end -= 1;
        if p.bindings[end].binding == binding { return p.bindings[end].word; }
    }
    if p.base != 0 || m.unit != f.unit { return threeReject(p, id, "ff-unbound"); }
    let v, known = bindGet(g, f, binding);
    let _, cell = withCellType(g, f, binding);
    if cell || !known || handlerStateRoot(g, f, m, id) != 0 { return threeReject(p, id, "ff-port"); }
    if three::width(v.ty) == 0 || v.len != 1 { return threeReject(p, id, "ff-nonscalar"); }
    let loc = w(g, v, 0);
    if isShadowWord(loc) || localType(g, f, loc) != (if three::isWide(v.ty) { VT_i64 } else { VT_i32 }) {
        return threeReject(p, id, "ff-local-type");
    }
    // Reuse an existing preloop input word referencing the same Wasm local.
    for wid in 1..n.words.len {
        let ew .= n.words[wid];
        if ew.form == three::Form.input && ew.ty == v.ty && ew.a == loc {
            threeBind(p, binding, wid as u32);
            return wid as u32;
        }
    }
    let made = three::input(n, v.ty, loc);
    threeBind(p, binding, made);
    return made;
}

// Resolve a local container node in `f` (checking inlined helper frames first, excluding loop carries).
fn threeFFContainer(g: Generator&, f: const Fn&, m: const Module&, p: const ThreePlan&,
                    loop_id: u32, src_node: u32,
                    ff_ctr_bind: const u32[8]&, ff_ctr_val: const Val[8]&,
                    ff_ctr_len: i64, ff_ctr_base: i64) -> bool, Val {
    let b = localRef(m, src_node);
    if b == 0 { return false, neverVal(); }
    var ci = ff_ctr_len;
    while ci > ff_ctr_base {
        ci -= 1;
        if ff_ctr_bind[ci] == b { return true, ff_ctr_val[ci]; }
    }
    if p.base != 0 || m.unit != f.unit { return false, neverVal(); }
    for carry in m.loopCarries(loop_id) {
        if carry.iteration == b { return false, neverVal(); }
    }
    let v, ok = bindGet(g, f, b);
    let _, cell = withCellType(g, f, b);
    if !ok || cell || handlerStateRoot(g, f, m, src_node) != 0 { return false, neverVal(); }
    let tag = tagOf(g, v.ty);
    if tag != wasmty::Tag.array && tag != wasmty::Tag.view { return false, neverVal(); }
    if tag == wasmty::Tag.array && findDirectArrayBySlot(f, w(g, v, 0)) >= 0 { return false, neverVal(); }
    return true, v;
}

// Resolve the existing Wasm local holding a container's length (without emitting code).
fn threeFFKnownLenLocal(g: const Generator&, f: const Fn&, v: Val) -> u32 {
    let tag = tagOf(g, v.ty);
    if tag == wasmty::Tag.view { return w(g, v, 3); }
    if tag == wasmty::Tag.array {
        let s0 = w(g, v, 0);
        let s1 = w(g, v, 1);
        let wr = findWorkerR(g, f, s0, s1);
        if wr >= 0 { return g.s.worker_facts[wr].length; }
        let cp = findCheckedPoolByHandle(f, s0, s1);
        if cp >= 0 && f.checked_pools[cp].length != 0xffffffff { return f.checked_pools[cp].length; }
        let ca = findCheckedArray(f, s0, s1);
        if ca >= 0 { return f.checked_arrays[ca].length; }
    }
    return three::missing;
}

// Ensure `stream` is registered in `p.streams[0]` (at most one byte stream).
fn threeFFRegisterStream(g: Generator&, f: const Fn&, p: ThreePlan&, n: three::Net&,
                         v: Val, site: u32, len_loc_out: u32&) -> bool, u32 {
    let tag = tagOf(g, v.ty);
    if tag != wasmty::Tag.array && tag != wasmty::Tag.view { return false, 0; }
    let elem = g.types.node(v.ty).a;
    if elem != wasmty::u8_ && elem != wasmty::i8_ { return false, 0; }
    if tag == wasmty::Tag.view && viewMemKind(g, f, v) > 1 { return false, 0; }
    if p.streams.len > 0 {
        let st = p.streams[0];
        if st.source.ty == v.ty && st.source.len == v.len &&
            w(g, st.source, 0) == w(g, v, 0) && w(g, st.source, 1) == w(g, v, 1) &&
            (tag != wasmty::Tag.view || (w(g, st.source, 2) == w(g, v, 2) && w(g, st.source, 3) == w(g, v, 3))) {
            return true, st.length;
        }
        return false, 0;
    }
    let known_len = threeFFKnownLenLocal(g, f, v);
    var len_word: u32 = 0;
    if known_len != three::missing {
        for wid in 1..n.words.len {
            let ew .= n.words[wid];
            if ew.form == three::Form.input && ew.ty == wasmty::u32_ && ew.a == known_len {
                len_word = wid as u32;
                break;
            }
        }
    }
    if len_word == 0 {
        len_word = three::input(n, wasmty::u32_, known_len);
    }
    len_loc_out = known_len;
    p.streams.push(ThreeStream { source: v, site: site, length: len_word, elem_ty: elem, stride: 1 });
    return true, len_word;
}

// Pure helper-body walker for inlined fast-forward helpers (e.g. `View.get`, `Maybe.unwrap_or`,
// `starts_with`, `byte_at`). Handles blocks/suites, binds, pure if_stmt, and early returns via `p.exits`.
recursive fn threeFFHelperBody(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&,
                               loop_id: u32, id: u32, depth: u32,
                               carry_words: const u32[8]&,
                               ff_ctr_bind: u32[8]&, ff_ctr_val: Val[8]&, ff_ctr_len: i64&, ff_ctr_base: i64,
                               stream_bytes: u32[5]&, stream_idx: u32&, stream_len_loc: u32&, scan_len_word: u32&,
                               lut_active: bool&, lut_len: u32&, lut_bytes: u8[256]&,
                               lut_word: u32&, lut_idx_word: u32&, lut_deps: BindingRef[>..]&) -> u32 {
    if id == 0 || p.path == p.no || p.reason.len != 0 || n.broken { return 0; }
    if depth > 48 || p.visited >= 512 { return threeReject(p, id, "ff-budget"); }
    let v = m.node(id);
    match v.tag {
        suite, block_ => {
            if v.tag == core::Tag.block_ && v.c != 0 { return threeReject(p, id, "ff-hblock"); }
            let first = p.exits.len;
            var res: u32 = 0;
            for child in m.children(id) {
                res = threeFFHelperBody(g, f, m, p, n, loop_id, child, depth + 1, carry_words,
                    ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                    stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                    lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
                if p.reason.len != 0 || n.broken { return 0; }
                if p.path == p.no { break; }
            }
            if v.tag == core::Tag.block_ {
                var kept = first;
                for at in first..p.exits.len {
                    let item = p.exits[at];
                    if item.target != id {
                        p.exits[kept] = item;
                        kept += 1;
                    } else {
                        if res == 0 { res = item.value; }
                        else { res = three::mux(n, item.path, item.value, res); }
                        p.path = threeOr(n, p, p.path, item.path);
                    }
                }
                p.exits.resize(kept);
            }
            return res;
        },
        bind => {
            if v.c >= 2 { return threeReject(p, id, "ff-cell-bind"); }
            let val = threeFFExpr(g, f, m, p, n, loop_id, v.b, depth + 1, carry_words,
                ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
            if val == 0 { return 0; }
            threeBind(p, v.a, val);
            return 0;
        },
        return_ => {
            if v.c != 0 || m.branchMerges(id).len != 0 { return threeReject(p, id, "ff-hret"); }
            let val = threeFFExpr(g, f, m, p, n, loop_id, v.a, depth + 1, carry_words,
                ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
            if val == 0 { return 0; }
            if p.path != p.no { p.exits.push(ThreeReturn { v.b, p.path, val }); }
            p.path = p.no;
            return 0;
        },
        if_stmt => {
            if m.branchMerges(id).len != 0 { return threeReject(p, id, "ff-hif-merge"); }
            let cond = threeFFExpr(g, f, m, p, n, loop_id, v.a, depth + 1, carry_words,
                ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
            if cond == 0 || n.words[cond].ty != wasmty::boolean { return threeReject(p, id, "ff-hcond"); }
            let before = p.path;
            let pos = threeAnd(n, p, before, cond);
            let neg = three::mux(n, cond, p.no, before);
            var then_path = p.no;
            if pos != p.no {
                p.path = pos;
                let _ = threeFFHelperBody(g, f, m, p, n, loop_id, v.b, depth + 1, carry_words,
                    ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                    stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                    lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
                if p.reason.len != 0 || n.broken { p.path = before; return 0; }
                then_path = p.path;
            }
            var else_path = neg;
            if neg != p.no && v.c != 0 {
                p.path = neg;
                let _ = threeFFHelperBody(g, f, m, p, n, loop_id, v.c, depth + 1, carry_words,
                    ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                    stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                    lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
                if p.reason.len != 0 || n.broken { p.path = before; return 0; }
                else_path = p.path;
            }
            p.path = if then_path == p.no { else_path }
                     else if else_path == p.no { then_path }
                     else { threeOr(n, p, then_path, else_path) };
            return 0;
        },
        _ => {
            return threeFFExpr(g, f, m, p, n, loop_id, id, depth + 1, carry_words,
                ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
        },
    }
}

// Pure expression walker for fast-continue loop prefix extraction.
// Supports scalars, `Maybe` optionals, expression matches, `.length`, multi-offset byte stream
// reads `stream[idx + delta]` (`delta in -1..=3`), constant 256-byte LUT reads, and inlined pure
// scalar/container helpers (e.g. `View.get`, `Maybe.unwrap_or`, `starts_with`, `byte_at`).
recursive fn threeFFExpr(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&,
                         loop_id: u32, id: u32, depth: u32,
                         carry_words: const u32[8]&,
                         ff_ctr_bind: u32[8]&, ff_ctr_val: Val[8]&, ff_ctr_len: i64&, ff_ctr_base: i64,
                         stream_bytes: u32[5]&, stream_idx: u32&, stream_len_loc: u32&, scan_len_word: u32&,
                         lut_active: bool&, lut_len: u32&, lut_bytes: u8[256]&,
                         lut_word: u32&, lut_idx_word: u32&, lut_deps: BindingRef[>..]&) -> u32 {
    if id == 0 || p.reason.len != 0 || n.broken { return 0; }
    if depth > 48 || p.visited >= 512 { return threeReject(p, id, "ff-budget"); }
    p.visited += 1;
    let v = m.node(id);
    let t = threeType(m, id);
    if v.borrow != 0 && (m.freshResult(v.borrow) || v.borrow == core::read_plain ||
        (v.tag != core::Tag.reference && v.tag != core::Tag.project)) {
        return threeReject(p, id, "ff-ownership");
    }
    match v.tag {
        constant => {
            if t == wasmty::unit { return 0; }
            if three::width(t) == 0 { return threeReject(p, id, "ff-lit"); }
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
            let value = threeFFLocal(g, f, m, p, n, id, local);
            if value == 0 || n.words[value].ty != threeConcrete(g, m, p.env, m.typeOf(id)) {
                return threeReject(p, id, "ff-ref");
            }
            return value;
        },
        construct => {
            let expected = threeConcrete(g, m, p.env, m.typeOf(id));
            let some, present, absent = threeOptional(g, expected);
            if some == wasmty::never { return threeReject(p, id, "ff-ctor"); }
            let tag = m.constructor(v.a).tag;
            if hasConstructorInvariants(g, m, m.typeOf(id), tag) { return threeReject(p, id, "ff-ctor-inv"); }
            var fields: u32[2] = [0; 2];
            fields[0] = three::literal(n, wasmty::u32_, tag);
            if tag == absent && v.b == 0 {
                fields[1] = three::literal(n, some, 0);
            } else if tag == present && v.b != 0 {
                fields[1] = threeFFExpr(g, f, m, p, n, loop_id, v.b, depth + 1, carry_words,
                    ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                    stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                    lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
                if fields[1] == 0 || n.words[fields[1]].ty != some { return threeReject(p, id, "ff-ctor-arg"); }
            } else {
                return threeReject(p, id, "ff-ctor");
            }
            return threeTuple(n, expected, fields[..2]);
        },
        suite, block_ => {
            return threeFFHelperBody(g, f, m, p, n, loop_id, id, depth + 1, carry_words,
                ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
        },
        match_ => {
            let args = m.matchInputs(id);
            if m.matchInfo(id).statement || m.branchMerges(id).len != 0 || args.len == 0 || args.len > 4 {
                return threeReject(p, id, "ff-match");
            }
            var inputs: u32[4] = [0; 4];
            for arg, at in args {
                inputs[at] = threeFFExpr(g, f, m, p, n, loop_id, arg, depth + 1, carry_words,
                    ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                    stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                    lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
                if inputs[at] == 0 { return threeReject(p, id, "ff-match-in"); }
            }
            let before = p.path;
            var remaining = before;
            var result: u32 = 0;
            var complete = false;
            var coverage: u32 = 0;
            for arm in m.matchArms(id) {
                let b_mark = p.bindings.len;
                var matches = p.no;
                let rows = m.armRows(arm);
                for row in rows {
                    if m.rowPatterns(row).len != args.len { p.bindings.resize(b_mark); p.path = before; return threeReject(p, id, "ff-row"); }
                    var accept = p.yes;
                    for pat_id, i in m.rowPatterns(row) {
                        let pat = m.pattern(pat_id);
                        let bit = threePattern(g, m, p, n, pat, inputs[i], rows.len == 1);
                        if bit == 0 { p.bindings.resize(b_mark); p.path = before; return threeReject(p, id, "ff-pat"); }
                        if args.len == 1 && arm.guard_ == 0 && pat.tag == core::PatternTag.constructor {
                            let some, present, absent = threeOptional(g, n.words[inputs[i]].ty);
                            if some != wasmty::never {
                                let ctag = m.constructor(pat.a).tag;
                                if ctag == absent { coverage |= 1; }
                                if ctag == present && pat.b != 0 &&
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
                    let test = threeFFExpr(g, f, m, p, n, loop_id, arm.guard_, depth + 1, carry_words,
                        ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                        stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                        lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
                    if test == 0 || n.words[test].ty != wasmty::boolean { p.bindings.resize(b_mark); p.path = before; return threeReject(p, id, "ff-guard"); }
                    matches = threeAnd(n, p, matches, test);
                } else if matches == p.yes { complete = true; }
                let chosen = threeAnd(n, p, remaining, matches);
                remaining = three::mux(n, matches, p.no, remaining);
                if chosen != p.no {
                    p.path = chosen;
                    let arm_val = threeFFExpr(g, f, m, p, n, loop_id, arm.body, depth + 1, carry_words,
                        ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                        stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                        lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
                    p.bindings.resize(b_mark);
                    if p.reason.len != 0 || n.broken || arm_val == 0 { p.path = before; return 0; }
                    if result == 0 { result = arm_val; }
                    else { result = three::mux(n, chosen, arm_val, result); }
                } else {
                    p.bindings.resize(b_mark);
                }
            }
            p.path = before;
            if (!complete && coverage != 3 && remaining != p.no) || result == 0 { return threeReject(p, id, "ff-match-tot"); }
            return result;
        },
        scalar, associated => {
            let machine = wirePrimitive(g, f, m, v);
            if machine == core::Op.none { return threeReject(p, id, "ff-dispatch"); }
            let count = machine == core::Op.leading_zeros || machine == core::Op.trailing_zeros || machine == core::Op.popcnt;
            let result = if count { wasmty::u32_ } else { t };
            if three::width(result) == 0 { return threeReject(p, id, "ff-res"); }
            let left = threeFFExpr(g, f, m, p, n, loop_id, v.a, depth + 1, carry_words,
                ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
            let right = if v.b != 0 {
                threeFFExpr(g, f, m, p, n, loop_id, v.b, depth + 1, carry_words,
                    ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                    stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                    lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps)
            } else { 0 };
            let value = three::operation(n, machine, result, left, right);
            if value == 0 { return threeReject(p, id, "ff-op"); }
            return value;
        },
        logical, if_value => {
            let cond = threeFFExpr(g, f, m, p, n, loop_id, v.a, depth + 1, carry_words,
                ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
            if cond == 0 || n.words[cond].ty != wasmty::boolean { return threeReject(p, id, "ff-cond"); }
            let before = p.path;
            let pos = threeAnd(n, p, before, cond);
            let neg = three::mux(n, cond, p.no, before);
            if v.tag == core::Tag.logical {
                let and_op = v.op == core::Op.and_;
                p.path = if and_op { pos } else { neg };
                let rhs = threeFFExpr(g, f, m, p, n, loop_id, v.b, depth + 1, carry_words,
                    ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                    stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                    lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
                p.path = before;
                if rhs == 0 || n.words[rhs].ty != wasmty::boolean { return threeReject(p, id, "ff-logical"); }
                return three::mux(n, cond, if and_op { rhs } else { p.yes }, if and_op { p.no } else { rhs });
            }
            var a: u32 = 0;
            if pos != p.no {
                p.path = pos;
                a = threeFFExpr(g, f, m, p, n, loop_id, v.b, depth + 1, carry_words,
                    ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                    stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                    lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
                if p.reason.len != 0 || n.broken { p.path = before; return 0; }
            }
            var b: u32 = 0;
            if neg != p.no {
                p.path = neg;
                b = threeFFExpr(g, f, m, p, n, loop_id, v.c, depth + 1, carry_words,
                    ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                    stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                    lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
                if p.reason.len != 0 || n.broken { p.path = before; return 0; }
            }
            p.path = before;
            if pos == p.no { return b; }
            if neg == p.no { return a; }
            if a == 0 || b == 0 { return threeReject(p, id, "ff-ifval"); }
            return three::mux(n, cond, a, b);
        },
        call, apply, project, array_op, storage => {
            // 1. Indexed read `arr[idx]`.
            if v.tag != core::Tag.project && (three::width(t) != 0 || v.tag == core::Tag.array_op || v.tag == core::Tag.storage) {
                let read, source, index = matchArrayGetOrAt(g, m, id, p.env);
                if read {
                    let ok_c, cval = threeFFContainer(g, f, m, p, loop_id, source, ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base);
                    if !ok_c { return threeReject(p, id, "ff-read-src"); }
                    let idx_w = threeFFExpr(g, f, m, p, n, loop_id, index, depth + 1, carry_words,
                        ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                        stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                        lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
                    if idx_w == 0 || n.words[idx_w].ty != wasmty::u32_ { return threeReject(p, id, "ff-read-idx"); }
                    // First try constant byte LUT lookup (e.g. `cls_tbl[idx]`).
                    if findCheckedPoolByHandle(f, w(g, cval, 0), w(g, cval, 1)) >= 0 {
                        var tmp_lut: u8[256] = [0; 256];
                        var tmp_consts: ThreeLiteral[>..] = [];
                        var tmp_deps: BindingRef[>..] = [];
                        let ok_lut, l_len = threeResolveConstByteLut(g, f, cval, tmp_consts, tmp_deps, tmp_lut);
                        if ok_lut {
                            let lim_lit = three::literal(n, wasmty::u32_, l_len);
                            let in_bounds = three::operation(n, core::Op.less, wasmty::boolean, idx_w, lim_lit);
                            if !three::isLitOne(n, in_bounds) && !threePathImpliesLt(n, p.path, idx_w, lim_lit) {
                                for c in p.constants[..] { reloc::unpatchableOperand(c.unit, c.node); }
                                for c in tmp_consts[..] { reloc::unpatchableOperand(c.unit, c.node); }
                                for d in lut_deps[..] { g.recordInlined(d.unit, d.binding); }
                                for d in tmp_deps[..] { g.recordInlined(d.unit, d.binding); }
                                return threeReject(p, id, "ff-lut-bounds");
                            }
                            if lut_active {
                                var lut_mismatch = lut_len != l_len || lut_idx_word != idx_w;
                                if !lut_mismatch {
                                    for k in 0..(l_len as i64) {
                                        if lut_bytes[k] != tmp_lut[k] { lut_mismatch = true; break; }
                                    }
                                }
                                if lut_mismatch {
                                    for c in p.constants[..] { reloc::unpatchableOperand(c.unit, c.node); }
                                    for c in tmp_consts[..] { reloc::unpatchableOperand(c.unit, c.node); }
                                    for d in lut_deps[..] { g.recordInlined(d.unit, d.binding); }
                                    for d in tmp_deps[..] { g.recordInlined(d.unit, d.binding); }
                                    return threeReject(p, id, "ff-multi-lut");
                                }
                                for c in tmp_consts[..] { p.constants.push(c); }
                                for d in tmp_deps[..] { lut_deps.push(d); }
                                return lut_word;
                            }
                            lut_active = true;
                            lut_len = l_len;
                            lut_bytes = tmp_lut;
                            lut_idx_word = idx_w;
                            lut_word = three::input(n, wasmty::u8_, three::missing);
                            for c in tmp_consts[..] { p.constants.push(c); }
                            for d in tmp_deps[..] { lut_deps.push(d); }
                            return lut_word;
                        }
                    }
                    // Otherwise treat as the scanned byte stream read `text[idx + delta]` (`delta in -1..=3`).
                    let ok_st, len_w = threeFFRegisterStream(g, f, p, n, cval, id, stream_len_loc);
                    if !ok_st { return threeReject(p, id, "ff-stream"); }
                    var delta: i32 = 0;
                    var cand_idx: u32 = stream_idx;
                    if cand_idx == 0 {
                        // Recognize backward `text[at - 1]` when `at` is a U32 carry word.
                        var matched_bwd = false;
                        for ci in 0..8 {
                            let cw = carry_words[ci];
                            if cw != 0 && n.words[cw].ty == wasmty::u32_ {
                                let ok_d, d = threeMatchIdxOffset(n, idx_w, cw);
                                if ok_d && d == -1 {
                                    cand_idx = cw;
                                    delta = -1;
                                    matched_bwd = true;
                                    break;
                                }
                            }
                        }
                        if !matched_bwd {
                            cand_idx = idx_w;
                            delta = 0;
                        }
                    } else {
                        let ok_d, d = threeMatchIdxOffset(n, idx_w, cand_idx);
                        if !ok_d || d < -1 || d > 3 { return threeReject(p, id, "ff-multi-idx"); }
                        if d < 0 && (stream_bytes[1] != 0 || stream_bytes[2] != 0 || stream_bytes[3] != 0 || stream_bytes[4] != 0) {
                            return threeReject(p, id, "ff-mix-dir");
                        }
                        if d >= 0 && stream_bytes[0] != 0 {
                            return threeReject(p, id, "ff-mix-dir");
                        }
                        delta = d;
                    }
                    // Bounds safety: `p.path` must imply `idx_w < len_w` (or `idx_w < lim_w` with `lim <= len`).
                    // Never overwrite `p.streams[0].length`; track narrowed scan endpoint in `scan_len_word`.
                    var bounds_ok = false;
                    if scan_len_word != 0 && threePathImpliesLt(n, p.path, idx_w, scan_len_word) {
                        bounds_ok = true;
                    } else if threePathImpliesLt(n, p.path, idx_w, len_w) {
                        if scan_len_word == 0 { scan_len_word = len_w; }
                        bounds_ok = true;
                    } else if stream_len_loc != three::missing {
                        for wid in 1..n.words.len {
                            let ew .= n.words[wid];
                            if ew.form == three::Form.input && ew.ty == wasmty::u32_ && ew.a != three::missing &&
                                provesUnsignedLe(f, ew.a, stream_len_loc) &&
                                threePathImpliesLt(n, p.path, idx_w, wid as u32) {
                                scan_len_word = wid as u32;
                                stream_len_loc = ew.a;
                                bounds_ok = true;
                                break;
                            }
                        }
                    }
                    if !bounds_ok { return threeReject(p, id, "ff-read-bounds"); }
                    stream_idx = cand_idx;
                    let bslot = (delta + 1) as i64;
                    if stream_bytes[bslot] == 0 {
                        stream_bytes[bslot] = three::input(n, p.streams[0].elem_ty, three::missing);
                    }
                    return stream_bytes[bslot];
                }
            }
            // 2. `.length` of LUT or scanned byte stream.
            var len_recv: u32 = 0;
            if (v.tag == core::Tag.storage || v.tag == core::Tag.array_op) && t == wasmty::u32_ && lengthReceiver(m, id) != 0 {
                len_recv = m.children(id)[0];
            } else if v.tag == core::Tag.project && t == wasmty::u32_ && threeType(m, v.a) == wasmty::never &&
                readsLength(g, m, v.a, m.projection(v.b).field, p.env) {
                len_recv = v.a;
            }
            if len_recv != 0 {
                let ok_c, cval = threeFFContainer(g, f, m, p, loop_id, len_recv, ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base);
                if !ok_c { return threeReject(p, id, "ff-len-src"); }
                if findCheckedPoolByHandle(f, w(g, cval, 0), w(g, cval, 1)) >= 0 {
                    var tmp_lut: u8[256] = [0; 256];
                    var tmp_consts: ThreeLiteral[>..] = [];
                    var tmp_deps: BindingRef[>..] = [];
                    let ok_lut, l_len = threeResolveConstByteLut(g, f, cval, tmp_consts, tmp_deps, tmp_lut);
                    if ok_lut {
                        for c in tmp_consts[..] { p.constants.push(c); }
                        for d in tmp_deps[..] { lut_deps.push(d); }
                        return three::literal(n, wasmty::u32_, l_len);
                    }
                }
                let ok_st, len_w = threeFFRegisterStream(g, f, p, n, cval, id, stream_len_loc);
                if !ok_st { return threeReject(p, id, "ff-len-stream"); }
                return len_w;
            }
            if v.tag == core::Tag.storage || v.tag == core::Tag.array_op {
                return threeReject(p, id, "ff-storage");
            }
            // 3. Primitive alias / pure scalar or container-taking helper call (e.g. `U8.to_u32`,
            //    `View.get`, `Maybe.unwrap_or`, `starts_with`, `byte_at`).
            let ret_ty = threeConcrete(g, m, p.env, m.typeOf(id));
            let opt_some, _, _ = threeOptional(g, ret_ty);
            if three::width(ret_ty) == 0 && opt_some == wasmty::never { return threeReject(p, id, "ff-call-ty"); }
            var target = BindingRef { 0, 0 };
            var supplied: u32[8] = [0; 8];
            var start_arg = supplied.len;
            var head = id;
            while m.node(head).tag == core::Tag.apply {
                if start_arg == 0 { return threeReject(p, id, "ff-arity"); }
                start_arg -= 1;
                supplied[start_arg] = m.node(head).b;
                head = m.node(head).a;
            }
            let hnode = m.node(head);
            if hnode.tag == core::Tag.project {
                target = threeMethod(g, m, p, head);
                if target.unit == 0 || start_arg == 0 { return threeReject(p, id, "ff-method"); }
                start_arg -= 1;
                supplied[start_arg] = hnode.a;
            } else if hnode.tag == core::Tag.call {
                let call = m.call(head);
                if call.arguments.len > start_arg { return threeReject(p, id, "ff-arity"); }
                start_arg -= call.arguments.len;
                for arg, at in call.arguments { supplied[start_arg + at] = arg; }
                target = recordAliasChain(g, g.resolve(m, call.target));
            } else if hnode.tag == core::Tag.reference && localRef(m, head) == 0 {
                target = recordAliasChain(g, g.resolve(m, m.reference(head)));
            } else { return threeReject(p, id, "ff-call"); }
            if !g.hasUnit(target.unit) || target.binding == 0 { return threeReject(p, id, "ff-callee"); }
            let argc = supplied.len - start_arg;
            if argc == 0 { return threeReject(p, id, "ff-nullary"); }
            var args: u32[8] = [0; 8];
            var ctr_ok: bool[8] = [false; 8];
            var ctr_vals: Val[8] = [Val {}; 8];
            for arg, at in supplied[start_arg..] {
                let is_c, cv = threeFFContainer(g, f, m, p, loop_id, arg, ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base);
                if is_c {
                    ctr_ok[at] = true;
                    ctr_vals[at] = cv;
                } else {
                    args[at] = threeFFExpr(g, f, m, p, n, loop_id, arg, depth + 1, carry_words,
                        ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                        stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                        lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
                    if args[at] == 0 { return threeReject(p, id, "ff-arg"); }
                }
            }
            let tm .= g.units[target.unit - 1];
            lut_deps.push(target);
            if target.binding >= tm.bindings.len || ast::isNoInlineHint(tm.binding(target.binding).capability_parameters.inline_hint) {
                return threeReject(p, id, "ff-noinline");
            }
            let alias, primitive = primitiveAlias(tm, target.binding);
            if primitive {
                let machine = tm.primitive(alias);
                if machine.kind == core::PrimitiveKind.scalar && machine.arity == argc && argc <= 2 &&
                    !ctr_ok[0] && (argc < 2 || !ctr_ok[1]) && three::width(ret_ty) != 0 {
                    let value = three::operation(n, machine.op, ret_ty, args[0], args[1]);
                    if value != 0 {
                        return value;
                    }
                }
                return threeReject(p, id, "ff-prim");
            }
            let body .= tm.body(target.binding);
            if !body || !body.is_function || body.runtime || body.is_kernel || body.exported ||
                body.root == 0 || body.parameters.len != argc || p.calls.len >= 4 {
                return threeReject(p, id, "ff-opaque");
            }
            for frame in p.calls[..] { if frame == target { return threeReject(p, id, "ff-rec"); } }
            let env = p.env;
            let base = p.base;
            let start = p.bindings.len;
            let exits = p.exits.len;
            let path = p.path;
            let saved_clen = ff_ctr_len;
            p.calls.push(target);
            p.bindings.push(ThreeBinding { 0, 0 });
            p.base = start + 1;
            p.env = Env {};
            for param, at in tm.bodyParameters(body) {
                if ctr_ok[at] {
                    if ff_ctr_len >= 8 {
                        p.bindings.resize(start); p.calls.pop(); p.env = env; p.base = base; p.path = path;
                        ff_ctr_len = saved_clen;
                        return threeReject(p, id, "ff-param-ctr");
                    }
                    g.types.match_(tm, param.ty, ctr_vals[at].ty, p.env);
                    if threeConcrete(g, tm, p.env, param.ty) != ctr_vals[at].ty {
                        p.bindings.resize(start); p.calls.pop(); p.env = env; p.base = base; p.path = path;
                        ff_ctr_len = saved_clen;
                        return threeReject(p, id, "ff-param");
                    }
                    ff_ctr_bind[ff_ctr_len] = param.binding;
                    ff_ctr_val[ff_ctr_len] = ctr_vals[at];
                    ff_ctr_len += 1;
                } else {
                    g.types.match_(tm, param.ty, n.words[args[at]].ty, p.env);
                    if threeConcrete(g, tm, p.env, param.ty) != n.words[args[at]].ty {
                        p.bindings.resize(start); p.calls.pop(); p.env = env; p.base = base; p.path = path;
                        ff_ctr_len = saved_clen;
                        return threeReject(p, id, "ff-param");
                    }
                    threeBind(p, param.binding, args[at]);
                }
            }
            let saved_clock = n.clock;
            let saved_fail = n.failure;
            let saved_regs = p.regs.len;
            let saved_pend = p.pending.len;
            let saved_rd = p.reads.len;
            var value = threeFFHelperBody(g, f, tm, p, n, loop_id, body.root, depth + 1, carry_words,
                ff_ctr_bind, ff_ctr_val, ff_ctr_len, saved_clen,
                stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
            if p.reason.len == 0 && !n.broken && p.exits.len > exits {
                var bad_exit = false;
                for at in exits..p.exits.len {
                    let item = p.exits[at];
                    if item.target != 0 || item.value == 0 { bad_exit = true; break; }
                    if value == 0 { value = item.value; }
                    else { value = three::mux(n, item.path, item.value, value); }
                }
                if bad_exit { value = 0; }
            }
            p.exits.resize(exits);
            p.bindings.resize(start);
            p.calls.pop();
            p.env = env;
            p.base = base;
            p.path = path;
            ff_ctr_len = saved_clen;
            if p.reason.len != 0 || value == 0 || n.words[value].ty != ret_ty ||
                n.clock != saved_clock || n.failure != saved_fail ||
                p.regs.len != saved_regs || p.pending.len != saved_pend || p.reads.len != saved_rd {
                n.clock = saved_clock;
                n.failure = saved_fail;
                p.regs.resize(saved_regs);
                p.pending.resize(saved_pend);
                p.reads.resize(saved_rd);
                return threeReject(p, id, "ff-callee-res");
            }
            lut_deps.push(target);
            return value;
        },
        _ => { return threeReject(p, id, "ff-expr"); },
    }
}

// Statement walker for fast-continue loop prefix extraction.
// Supports `continue` via `p.again`/`p.next` as well as fall-through backedges.
// Any branch arm that returns, breaks, or performs unsupported/side-effecting work is rolled back
// and pruned from `p.path` (treated as a STOP arm that falls through to the scalar loop).
recursive fn threeFFStmt(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&,
                         loop_id: u32, id: u32, depth: u32,
                         carry_words: const u32[8]&,
                         ff_ctr_bind: u32[8]&, ff_ctr_val: Val[8]&, ff_ctr_len: i64&, ff_ctr_base: i64,
                         stream_bytes: u32[5]&, stream_idx: u32&, stream_len_loc: u32&, scan_len_word: u32&,
                         lut_active: bool&, lut_len: u32&, lut_bytes: u8[256]&,
                         lut_word: u32&, lut_idx_word: u32&, lut_deps: BindingRef[>..]&) {
    if id == 0 || p.path == p.no || p.reason.len != 0 || n.broken { return; }
    if depth > 32 || p.visited >= 512 { let _ = threeReject(p, id, "ff-depth"); return; }
    p.visited += 1;
    let v = m.node(id);
    match v.tag {
        suite, block_ => {
            if v.tag == core::Tag.block_ && v.c != 0 { let _ = threeReject(p, id, "ff-block"); return; }
            for child in m.children(id) {
                threeFFStmt(g, f, m, p, n, loop_id, child, depth + 1, carry_words,
                    ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                    stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                    lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
                if p.path == p.no || p.reason.len != 0 || n.broken { return; }
            }
        },
        bind => {
            if v.c >= 2 { let _ = threeReject(p, id, "ff-cell-bind"); return; }
            let val = threeFFExpr(g, f, m, p, n, loop_id, v.b, depth + 1, carry_words,
                ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
            if val == 0 { return; }
            threeBind(p, v.a, val);
        },
        return_ => {
            if v.c != 0 || m.branchMerges(id).len != 0 { let _ = threeReject(p, id, "ff-named-ret"); return; }
            // Escaping return exits the loop; stop SIMD fast-forward on this path.
            p.path = p.no;
        },
        break_ => {
            if v.a == loop_id && v.op == core::Op.continue_ {
                let carries = m.loopCarries(loop_id);
                let bvs = m.breakValues(id);
                if bvs.len != carries.len { let _ = threeReject(p, id, "ff-continue"); return; }
                var next_vals: u32[8] = [0; 8];
                for src, ci in bvs {
                    if carry_words[ci] == 0 {
                        if localRef(m, src) != carries[ci].iteration {
                            let _ = threeReject(p, id, "ff-continue-nonscalar");
                            return;
                        }
                    } else {
                        let wv = threeFFExpr(g, f, m, p, n, loop_id, src, depth + 1, carry_words,
                            ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                            stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                            lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
                        if wv == 0 || n.words[wv].ty != n.words[carry_words[ci]].ty {
                            let _ = threeReject(p, id, "ff-continue-val");
                            return;
                        }
                        next_vals[ci] = wv;
                    }
                }
                for ci in 0..carries.len {
                    if carry_words[ci] != 0 {
                        p.next[ci] = three::mux(n, p.path, next_vals[ci], p.next[ci]);
                    }
                }
                p.again = threeOr(n, p, p.path, p.again);
                p.path = p.no;
                return;
            }
            // Loop break (or outer break) exits the loop; stop SIMD fast-forward on this path.
            p.path = p.no;
        },
        if_stmt => {
            let cond = threeFFExpr(g, f, m, p, n, loop_id, v.a, depth + 1, carry_words,
                ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
            if cond == 0 || n.words[cond].ty != wasmty::boolean { let _ = threeReject(p, id, "ff-ifcond"); return; }
            let before = p.path;
            let pos = threeAnd(n, p, before, cond);
            let neg = three::mux(n, cond, p.no, before);

            // Speculatively walk `then` arm; rollback to STOP if unsupported.
            let b_mark0 = p.bindings.len;
            let c_mark0 = p.constants.len;
            let s_mark0 = p.streams.len;
            let slw0 = scan_len_word;
            let d_mark0 = lut_deps.len;
            let sb0 = stream_bytes; let si0 = stream_idx; let sl0 = stream_len_loc;
            let la0 = lut_active; let ll0 = lut_len; let lw0 = lut_word; let li0 = lut_idx_word;
            let ag0 = p.again;
            var nx0: u32[8] = [0; 8];
            for ci in 0..p.next.len { nx0[ci] = p.next[ci]; }
            var then_path = p.no;
            if pos != p.no {
                p.path = pos;
                threeFFStmt(g, f, m, p, n, loop_id, v.b, depth + 1, carry_words,
                    ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                    stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                    lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
                if n.broken { return; }
                if p.reason.len != 0 {
                    for c in p.constants[c_mark0..] { reloc::unpatchableOperand(c.unit, c.node); }
                    for d in lut_deps[d_mark0..] { g.recordInlined(d.unit, d.binding); }
                    p.reason = ""; p.failed = 0;
                    p.bindings.resize(b_mark0);
                    p.constants.resize(c_mark0);
                    p.streams.resize(s_mark0);
                    scan_len_word = slw0;
                    lut_deps.resize(d_mark0);
                    stream_bytes = sb0; stream_idx = si0; stream_len_loc = sl0;
                    lut_active = la0; lut_len = ll0; lut_word = lw0; lut_idx_word = li0;
                    p.again = ag0;
                    for ci in 0..p.next.len { p.next[ci] = nx0[ci]; }
                    then_path = p.no;
                } else {
                    then_path = p.path;
                }
            }

            // Speculatively walk `else` arm; rollback to STOP if unsupported.
            let b_mark1 = p.bindings.len;
            let c_mark1 = p.constants.len;
            let s_mark1 = p.streams.len;
            let slw1 = scan_len_word;
            let d_mark1 = lut_deps.len;
            let sb1 = stream_bytes; let si1 = stream_idx; let sl1 = stream_len_loc;
            let la1 = lut_active; let ll1 = lut_len; let lw1 = lut_word; let li1 = lut_idx_word;
            let ag1 = p.again;
            var nx1: u32[8] = [0; 8];
            for ci in 0..p.next.len { nx1[ci] = p.next[ci]; }
            var else_path = neg;
            if neg != p.no && v.c != 0 {
                p.path = neg;
                threeFFStmt(g, f, m, p, n, loop_id, v.c, depth + 1, carry_words,
                    ff_ctr_bind, ff_ctr_val, ff_ctr_len, ff_ctr_base,
                    stream_bytes, stream_idx, stream_len_loc, scan_len_word,
                    lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);
                if n.broken { return; }
                if p.reason.len != 0 {
                    for c in p.constants[c_mark1..] { reloc::unpatchableOperand(c.unit, c.node); }
                    for d in lut_deps[d_mark1..] { g.recordInlined(d.unit, d.binding); }
                    p.reason = ""; p.failed = 0;
                    p.bindings.resize(b_mark1);
                    p.constants.resize(c_mark1);
                    p.streams.resize(s_mark1);
                    scan_len_word = slw1;
                    lut_deps.resize(d_mark1);
                    stream_bytes = sb1; stream_idx = si1; stream_len_loc = sl1;
                    lut_active = la1; lut_len = ll1; lut_word = lw1; lut_idx_word = li1;
                    p.again = ag1;
                    for ci in 0..p.next.len { p.next[ci] = nx1[ci]; }
                    else_path = p.no;
                } else {
                    else_path = p.path;
                }
            }

            if then_path == p.no && else_path == p.no {
                p.path = p.no;
                return;
            }
            p.path = if then_path == p.no { else_path }
                     else if else_path == p.no { then_path }
                     else { threeOr(n, p, then_path, else_path) };
            for merge in m.branchMerges(id) {
                let _, mc = withCellType(g, f, merge.result);
                if mc { let _ = threeReject(p, id, "ff-cell-merge"); return; }
                if then_path != p.no && else_path == p.no {
                    let left = threeFFLocal(g, f, m, p, n, id, merge.then_binding);
                    if left == 0 { return; }
                    threeBind(p, merge.result, left);
                } else if else_path != p.no && then_path == p.no {
                    let right = threeFFLocal(g, f, m, p, n, id, merge.else_binding);
                    if right == 0 { return; }
                    threeBind(p, merge.result, right);
                } else {
                    let left = threeFFLocal(g, f, m, p, n, id, merge.then_binding);
                    let right = threeFFLocal(g, f, m, p, n, id, merge.else_binding);
                    if left == 0 || right == 0 { return; }
                    threeBind(p, merge.result, three::mux(n, cond, left, right));
                }
            }
        },
        _ => { let _ = threeReject(p, id, "ff-stmt"); },
    }
}

fn threeIsSubOne(n: const three::Net&, id: u32, idx_reg: u32) -> bool {
    let w .= n.words[id];
    return w.form == three::Form.operation && w.op == core::Op.sub &&
        w.a == idx_reg && three::isLitOne(n, w.b);
}
recursive fn threeStepDecOnClock(n: const three::Net&, step: u32, idx_reg: u32, clock: u32, depth: u32 = 0) -> bool {
    if depth > 12 || step == 0 { return false; }
    let cur = threeUnwrapUnderClock(n, step, clock);
    if threeIsSubOne(n, cur, idx_reg) { return true; }
    let w .= n.words[cur];
    if w.form != three::Form.choose { return false; }
    if threeIsSubOne(n, w.b, idx_reg) && w.c == idx_reg { return threeBoolImplies(n, clock, w.a); }
    if threeIsSubOne(n, w.c, idx_reg) && w.b == idx_reg { return threeBoolImpliesNot(n, clock, w.a); }
    return threeStepDecOnClock(n, w.b, idx_reg, clock, depth + 1) &&
        threeStepDecOnClock(n, w.c, idx_reg, clock, depth + 1);
}

// Extract a condition under which `word` equals `idx_word + 1` or `idx_word - 1`.
fn threeFFExtractIncCond(n: const three::Net&, word: u32, idx_word: u32, clock: u32) -> bool, u32 {
    let cur = threeUnwrapUnderClock(n, word, clock);
    if threeIsAddOne(n, cur, idx_word) { return true, 0; }
    let w .= n.words[cur];
    if w.form == three::Form.choose {
        if threeIsAddOne(n, w.b, idx_word) { return true, w.a; }
        if threeIsAddOne(n, w.c, idx_word) { return true, 0xffffffff; }
    }
    return false, 0;
}
fn threeFFExtractDecCond(n: const three::Net&, word: u32, idx_word: u32, clock: u32) -> bool, u32 {
    let cur = threeUnwrapUnderClock(n, word, clock);
    if threeIsSubOne(n, cur, idx_word) { return true, 0; }
    let w .= n.words[cur];
    if w.form == three::Form.choose {
        if threeIsSubOne(n, w.b, idx_word) { return true, w.a; }
        if threeIsSubOne(n, w.c, idx_word) { return true, 0xffffffff; }
    }
    return false, 0;
}

// Match `idx_w > low_w` where `low_w` is a preloop U32 literal or input word.
fn threeIsGtPreloop(n: const three::Net&, id: u32, idx_w: u32) -> u32 {
    if id == 0 { return 0; }
    let w .= n.words[id];
    if w.form != three::Form.operation { return 0; }
    var low: u32 = 0;
    if w.op == core::Op.greater && w.a == idx_w { low = w.b; }
    else if w.op == core::Op.less && w.b == idx_w { low = w.a; }
    else if w.op == core::Op.not_ && w.a != 0 {
        let iw .= n.words[w.a];
        if iw.form == three::Form.operation {
            if iw.op == core::Op.less_equal && iw.a == idx_w { low = iw.b; }
            else if iw.op == core::Op.greater_equal && iw.b == idx_w { low = iw.a; }
        }
    }
    if low == 0 || n.words[low].ty != wasmty::u32_ { return 0; }
    let lw .= n.words[low];
    if lw.form == three::Form.literal || (lw.form == three::Form.input && lw.a != three::missing) {
        return low;
    }
    return 0;
}
fn threeIsLePreloop(n: const three::Net&, id: u32, idx_w: u32) -> u32 {
    if id == 0 { return 0; }
    let w .= n.words[id];
    if w.form != three::Form.operation { return 0; }
    var low: u32 = 0;
    if w.op == core::Op.less_equal && w.a == idx_w { low = w.b; }
    else if w.op == core::Op.greater_equal && w.b == idx_w { low = w.a; }
    if low == 0 || n.words[low].ty != wasmty::u32_ { return 0; }
    let lw .= n.words[low];
    if lw.form == three::Form.literal || (lw.form == three::Form.input && lw.a != three::missing) {
        return low;
    }
    return 0;
}
recursive fn threeFFFindLowerBound(n: const three::Net&, path: u32, idx_w: u32, depth: u32 = 0) -> u32 {
    if depth > 12 || path == 0 { return 0; }
    let hit = threeIsGtPreloop(n, path, idx_w);
    if hit != 0 { return hit; }
    let w .= n.words[path];
    if w.form == three::Form.operation && w.op == core::Op.and_ {
        let a = threeFFFindLowerBound(n, w.a, idx_w, depth + 1);
        if a != 0 { return a; }
        return threeFFFindLowerBound(n, w.b, idx_w, depth + 1);
    }
    if w.form == three::Form.choose && three::isLitZero(n, w.c) {
        let a = threeFFFindLowerBound(n, w.a, idx_w, depth + 1);
        if a != 0 { return a; }
        return threeFFFindLowerBound(n, w.b, idx_w, depth + 1);
    }
    if w.form == three::Form.choose && three::isLitZero(n, w.b) {
        let a = threeIsLePreloop(n, w.a, idx_w);
        if a != 0 { return a; }
        return threeFFFindLowerBound(n, w.c, idx_w, depth + 1);
    }
    return 0;
}
fn threeIsGtPair(n: const three::Net&, id: u32, idx_w: u32, low_w: u32) -> bool {
    if id == 0 { return false; }
    let w .= n.words[id];
    if w.form != three::Form.operation { return false; }
    if (w.op == core::Op.greater && w.a == idx_w && w.b == low_w) ||
        (w.op == core::Op.less && w.a == low_w && w.b == idx_w) { return true; }
    if w.op == core::Op.not_ && w.a != 0 {
        let iw .= n.words[w.a];
        if iw.form == three::Form.operation &&
            ((iw.op == core::Op.less_equal && iw.a == idx_w && iw.b == low_w) ||
             (iw.op == core::Op.greater_equal && iw.a == low_w && iw.b == idx_w)) { return true; }
    }
    return false;
}
fn threeIsLePair(n: const three::Net&, id: u32, idx_w: u32, low_w: u32) -> bool {
    if id == 0 { return false; }
    let w .= n.words[id];
    return w.form == three::Form.operation &&
        ((w.op == core::Op.less_equal && w.a == idx_w && w.b == low_w) ||
         (w.op == core::Op.greater_equal && w.a == low_w && w.b == idx_w));
}
recursive fn threePathImpliesGt(n: const three::Net&, path: u32, idx_w: u32, low_w: u32, depth: u32 = 0) -> bool {
    if depth > 12 || path == 0 || idx_w == 0 || low_w == 0 { return false; }
    if threeIsGtPair(n, path, idx_w, low_w) { return true; }
    let w .= n.words[path];
    if w.form == three::Form.operation && w.op == core::Op.and_ {
        return threePathImpliesGt(n, w.a, idx_w, low_w, depth + 1) || threePathImpliesGt(n, w.b, idx_w, low_w, depth + 1);
    }
    if w.form == three::Form.operation && w.op == core::Op.or_ {
        return threePathImpliesGt(n, w.a, idx_w, low_w, depth + 1) && threePathImpliesGt(n, w.b, idx_w, low_w, depth + 1);
    }
    if w.form == three::Form.choose {
        if three::isLitZero(n, w.b) {
            return threeIsLePair(n, w.a, idx_w, low_w) || threePathImpliesGt(n, w.c, idx_w, low_w, depth + 1);
        }
        if three::isLitZero(n, w.c) {
            return threePathImpliesGt(n, w.a, idx_w, low_w, depth + 1) || threePathImpliesGt(n, w.b, idx_w, low_w, depth + 1);
        }
        return threePathImpliesGt(n, w.b, idx_w, low_w, depth + 1) && threePathImpliesGt(n, w.c, idx_w, low_w, depth + 1);
    }
    return false;
}

// Extract the exact trigger predicate for a monotonic OR-latch (`target_bit == 1`)
// or AND-latch (`target_bit == 0`) over arbitrary nested `choose` / `or` / `and` trees.
recursive fn threeFFExtractLatchPred(n: three::Net&, p: const ThreePlan&, id: u32, cw: u32,
                                     target_bit: u32, depth: u32 = 0) -> bool, u32 {
    if depth > 16 || id == 0 { return false, 0; }
    if id == cw { return true, p.no; }
    if target_bit == 1 && three::isLitOne(n, id) { return true, p.yes; }
    if target_bit == 0 && three::isLitZero(n, id) { return true, p.yes; }
    let wform = n.words[id].form;
    let wop = n.words[id].op;
    let wa = n.words[id].a;
    let wb = n.words[id].b;
    let wc = n.words[id].c;
    if wform == three::Form.operation {
        if target_bit == 1 && wop == core::Op.or_ {
            if wa == cw { return true, wb; }
            if wb == cw { return true, wa; }
            let oka, pa = threeFFExtractLatchPred(n, p, wa, cw, target_bit, depth + 1);
            if oka { return true, threeOr(n, p, pa, wb); }
            let okb, pb = threeFFExtractLatchPred(n, p, wb, cw, target_bit, depth + 1);
            if okb { return true, threeOr(n, p, wa, pb); }
        }
        if target_bit == 0 && wop == core::Op.and_ {
            if wa == cw { return true, three::operation(n, core::Op.not_, wasmty::boolean, wb); }
            if wb == cw { return true, three::operation(n, core::Op.not_, wasmty::boolean, wa); }
            let oka, pa = threeFFExtractLatchPred(n, p, wa, cw, target_bit, depth + 1);
            if oka { return true, threeOr(n, p, pa, three::operation(n, core::Op.not_, wasmty::boolean, wb)); }
            let okb, pb = threeFFExtractLatchPred(n, p, wb, cw, target_bit, depth + 1);
            if okb { return true, threeOr(n, p, three::operation(n, core::Op.not_, wasmty::boolean, wa), pb); }
        }
        return false, 0;
    }
    if wform == three::Form.choose {
        let ok_b, pb = threeFFExtractLatchPred(n, p, wb, cw, target_bit, depth + 1);
        if !ok_b { return false, 0; }
        let ok_c, pc = threeFFExtractLatchPred(n, p, wc, cw, target_bit, depth + 1);
        if !ok_c { return false, 0; }
        return true, three::mux(n, wa, pb, pc);
    }
    return false, 0;
}

// Extract the exact increment predicate for a `+1` additive counter over nested `choose` trees.
recursive fn threeFFExtractCounterPred(n: three::Net&, p: const ThreePlan&, id: u32, cw: u32,
                                       depth: u32 = 0) -> bool, u32 {
    if depth > 16 || id == 0 { return false, 0; }
    if id == cw { return true, p.no; }
    if threeIsAddOne(n, id, cw) { return true, p.yes; }
    let wform = n.words[id].form;
    let wa = n.words[id].a;
    let wb = n.words[id].b;
    let wc = n.words[id].c;
    if wform == three::Form.choose {
        let ok_b, pb = threeFFExtractCounterPred(n, p, wb, cw, depth + 1);
        if !ok_b { return false, 0; }
        let ok_c, pc = threeFFExtractCounterPred(n, p, wc, cw, depth + 1);
        if !ok_c { return false, 0; }
        return true, three::mux(n, wa, pb, pc);
    }
    return false, 0;
}

// Verify `id` (evaluated under `interior`) does not depend on any carry word (ensuring lane independence).
recursive fn threeFFUsesAnyCarry(n: const three::Net&, id: u32, interior: const u8[:],
                                 carry_words: const u32[8]&, seen: u8[>..]&, depth: u32 = 0) -> bool {
    if depth > 48 || id == 0 { return true; }
    if seen[id] != 0 { return seen[id] == 2; }
    let w .= n.words[id];
    if w.ty == wasmty::boolean && interior[id] < 2 { seen[id] = 1; return false; }
    for ci in 0..8 {
        if carry_words[ci] == id { seen[id] = 2; return true; }
    }
    seen[id] = 1;
    var bad = false;
    match w.form {
        choose => {
            if interior[w.a] == 1 {
                bad = threeFFUsesAnyCarry(n, w.b, interior, carry_words, seen, depth + 1);
            } else if interior[w.a] == 0 {
                bad = threeFFUsesAnyCarry(n, w.c, interior, carry_words, seen, depth + 1);
            } else {
                bad = threeFFUsesAnyCarry(n, w.a, interior, carry_words, seen, depth + 1) ||
                    threeFFUsesAnyCarry(n, w.b, interior, carry_words, seen, depth + 1) ||
                    threeFFUsesAnyCarry(n, w.c, interior, carry_words, seen, depth + 1);
            }
        },
        operation => {
            if w.op == core::Op.and_ && interior[w.a] == 1 {
                bad = threeFFUsesAnyCarry(n, w.b, interior, carry_words, seen, depth + 1);
            } else if w.op == core::Op.and_ && interior[w.b] == 1 {
                bad = threeFFUsesAnyCarry(n, w.a, interior, carry_words, seen, depth + 1);
            } else if w.op == core::Op.or_ && interior[w.a] == 0 {
                bad = threeFFUsesAnyCarry(n, w.b, interior, carry_words, seen, depth + 1);
            } else if w.op == core::Op.or_ && interior[w.b] == 0 {
                bad = threeFFUsesAnyCarry(n, w.a, interior, carry_words, seen, depth + 1);
            } else {
                bad = threeFFUsesAnyCarry(n, w.a, interior, carry_words, seen, depth + 1) ||
                    (w.b != 0 && threeFFUsesAnyCarry(n, w.b, interior, carry_words, seen, depth + 1));
            }
        },
        _ => {},
    }
    if bad { seen[id] = 2; }
    return bad;
}

// Collect marked nodes of `root` for fast-forward 256-bit single-byte evaluation.
recursive fn threeFFCollectPred(n: const three::Net&, id: u32, interior: const u8[:],
                                stream_byte: u32, lut_active: bool, lut_word: u32, lut_idx_word: u32,
                                mark: u8[>..]&, depth: u32) -> bool {
    if depth > 48 || id == 0 { return false; }
    if mark[id] != 0 { return true; }
    let w .= n.words[id];
    if w.ty == wasmty::boolean && interior[id] < 2 {
        mark[id] = 1;
        return true;
    }
    if three::width(w.ty) == 0 { return false; }
    if w.form == three::Form.literal || id == stream_byte {
        mark[id] = 1;
        return true;
    }
    if lut_active && id == lut_word {
        if !threeFFCollectPred(n, lut_idx_word, interior, stream_byte, false, 0, 0, mark, depth + 1) { return false; }
        mark[id] = 1;
        return true;
    }
    match w.form {
        choose => {
            if interior[w.a] == 1 {
                if !threeFFCollectPred(n, w.b, interior, stream_byte, lut_active, lut_word, lut_idx_word, mark, depth + 1) { return false; }
                mark[id] = 1;
                return true;
            }
            if interior[w.a] == 0 {
                if !threeFFCollectPred(n, w.c, interior, stream_byte, lut_active, lut_word, lut_idx_word, mark, depth + 1) { return false; }
                mark[id] = 1;
                return true;
            }
            if !threeFFCollectPred(n, w.a, interior, stream_byte, lut_active, lut_word, lut_idx_word, mark, depth + 1) ||
                !threeFFCollectPred(n, w.b, interior, stream_byte, lut_active, lut_word, lut_idx_word, mark, depth + 1) ||
                !threeFFCollectPred(n, w.c, interior, stream_byte, lut_active, lut_word, lut_idx_word, mark, depth + 1) {
                return false;
            }
            mark[id] = 1;
            return true;
        },
        operation => {
            if w.op == core::Op.and_ && interior[w.a] == 1 {
                if !threeFFCollectPred(n, w.b, interior, stream_byte, lut_active, lut_word, lut_idx_word, mark, depth + 1) { return false; }
                mark[id] = 1;
                return true;
            }
            if w.op == core::Op.and_ && interior[w.b] == 1 {
                if !threeFFCollectPred(n, w.a, interior, stream_byte, lut_active, lut_word, lut_idx_word, mark, depth + 1) { return false; }
                mark[id] = 1;
                return true;
            }
            if w.op == core::Op.or_ && interior[w.a] == 0 {
                if !threeFFCollectPred(n, w.b, interior, stream_byte, lut_active, lut_word, lut_idx_word, mark, depth + 1) { return false; }
                mark[id] = 1;
                return true;
            }
            if w.op == core::Op.or_ && interior[w.b] == 0 {
                if !threeFFCollectPred(n, w.a, interior, stream_byte, lut_active, lut_word, lut_idx_word, mark, depth + 1) { return false; }
                mark[id] = 1;
                return true;
            }
            if !threeFFCollectPred(n, w.a, interior, stream_byte, lut_active, lut_word, lut_idx_word, mark, depth + 1) { return false; }
            if w.b != 0 && !threeFFCollectPred(n, w.b, interior, stream_byte, lut_active, lut_word, lut_idx_word, mark, depth + 1) { return false; }
            mark[id] = 1;
            return true;
        },
        _ => { return false; },
    }
}

// Evaluate a single-byte boolean root over all 256 bytes into `bits_out[base..base+32]`.
// If `invert` is true, sets bits where root evaluates to FALSE (stop bits).
fn threeFFEvalByteTable(n: const three::Net&, root: u32, invert: bool, interior: const u8[:],
                        stream_byte: u32, lut_active: bool, lut_len: u32, lut_bytes: const u8[256]&,
                        lut_word: u32, lut_idx_word: u32,
                        bits_out: u8[:], base: i64, any_false_out: bool&) -> bool {
    let count = n.words.len;
    var mark: u8[>..] = [];
    for _ in 0..count { mark.push(0); }
    if !threeFFCollectPred(n, root, interior, stream_byte, lut_active, lut_word, lut_idx_word, mark, 0) {
        return false;
    }
    var order: u32[>..] = [];
    for wid in 1..count {
        if mark[wid] != 0 { order.push(wid as u32); }
    }
    var vals: u64[>..] = [];
    for _ in 0..count { vals.push(0); }
    for i in 0..32 { bits_out[base + i] = 0; }
    any_false_out = false;
    for bv in 0..256 {
        let b = bv as u64;
        for wid in order[..] {
            let w .= n.words[wid];
            if w.ty == wasmty::boolean && interior[wid] < 2 {
                vals[wid] = interior[wid] as u64;
                continue;
            }
            if w.form == three::Form.literal {
                vals[wid] = three::literalU64(n, wid);
                continue;
            }
            if wid == stream_byte {
                vals[wid] = b;
                continue;
            }
            if lut_active && wid == lut_word {
                let lidx = vals[lut_idx_word];
                vals[wid] = if lidx < lut_len as u64 { lut_bytes[lidx as i64] as u64 } else { 0 };
                continue;
            }
            if w.form == three::Form.choose {
                if interior[w.a] == 1 { vals[wid] = vals[w.b]; }
                else if interior[w.a] == 0 { vals[wid] = vals[w.c]; }
                else { vals[wid] = if (vals[w.a] & 1) != 0 { vals[w.b] } else { vals[w.c] }; }
                continue;
            }
            if w.op == core::Op.and_ && interior[w.a] == 1 { vals[wid] = vals[w.b]; continue; }
            if w.op == core::Op.and_ && interior[w.b] == 1 { vals[wid] = vals[w.a]; continue; }
            if w.op == core::Op.or_ && interior[w.a] == 0 { vals[wid] = vals[w.b]; continue; }
            if w.op == core::Op.or_ && interior[w.b] == 0 { vals[wid] = vals[w.a]; continue; }
            let vb = if w.b != 0 { vals[w.b] } else { 0 };
            let res, ok = three::evalScalarOp(w.op, n.words[w.a].ty, w.ty, vals[w.a], vb);
            if !ok { return false; }
            vals[wid] = res;
        }
        let bit = (vals[root] & 1) != 0;
        let set_it = if invert { !bit } else { bit };
        if set_it {
            bits_out[base + (bv >> 3)] |= (1 as u8) << ((bv & 7) as u8);
        } else {
            any_false_out = true;
        }
    }
    return true;
}

// Apply a 16-bit lane bitmask (already on Wasm stack) to update a latch or additive counter carry.
fn threeFFApplyCarryBitmask(g: Generator&, kind: u8, ty: Ty, c_loc: u32, lane_mask_loc: u32) {
    if lane_mask_loc != three::missing {
        lget(g, lane_mask_loc);
        op(g, OP_i32_and);
    }
    if kind == 1 {
        i32Const(g, 0); op(g, OP_i32_ne);
        lget(g, c_loc); i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_or);
    } else if kind == 2 {
        op(g, OP_i32_eqz);
        lget(g, c_loc); i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_and);
    } else {
        op(g, OP_i32_popcnt);
        if three::isWide(ty) {
            op(g, OP_i64_extend_i32_u); lget(g, c_loc); op(g, OP_i64_add);
        } else {
            lget(g, c_loc); op(g, OP_i32_add);
        }
    }
    lset(g, c_loc);
}

// Record literals and bindings consulted during fast-forward analysis so incremental
// `serve-project` builds recompile whenever an eligibility-determining constant or helper changes.
fn threeRecordFFDeps(g: Generator&, p: const ThreePlan&, lut_deps: const BindingRef[:]) {
    for site in p.constants[..] { reloc::unpatchableOperand(site.unit, site.node); }
    for dep in lut_deps[..] { g.recordInlined(dep.unit, dep.binding); }
}

// Emit a 16-byte v128 SIMD fast-forward prefix before an ordinary `LoopKind.forever` loop
// when its fast-continue path advances a U32 byte cursor by +1 (forward) or -1 (backward)
// under a pure byte predicate (with optional 256-byte LUTs, 1..3-byte lookahead, dynamic
// preloop byte comparisons, `continue`, `View.get`/`Maybe`, monotonic latches, and `+1` counters).
// Halts strictly before the first non-matching byte (or <16-byte tail) and falls through to
// `emitLoopCore` with updated carry locals.
fn tryThreeLoopFastForward(g: Generator&, f: Fn&, id: u32, info: core::LoopInfo,
                           iteration: Vals, incoming: Vals, has_mem_cursor: bool = false) -> Error {
    let m .= g.units[f.unit - 1];
    let carries = m.loopCarries(id);
    if carries.len == 0 || carries.len > 8 { return Error.none; }
    var u32_carries: u32 = 0;
    for carry, ci in carries {
        let _, ci_cell = withCellType(g, f, carry.incoming);
        let _, ct_cell = withCellType(g, f, carry.iteration);
        let _, co_cell = withCellType(g, f, carry.outgoing);
        if ci_cell || ct_cell || co_cell { return Error.none; }
        let itv = g.s.vals[iteration.start + ci];
        if itv.len == 1 && itv.ty == wasmty::u32_ { u32_carries += 1; }
    }
    if u32_carries == 0 { return Error.none; }

    var p = ThreePlan { env: f.env };
    var n = three::Net {};
    n.packed = true;
    three::start(n);
    p.yes = three::literal(n, wasmty::boolean, 1);
    p.no = three::literal(n, wasmty::boolean, 0);
    p.path = p.yes;
    p.again = p.no;

    var carry_words: u32[8] = [0; 8];
    for carry, ci in carries {
        let itv = g.s.vals[iteration.start + ci];
        if itv.len == 1 && three::width(itv.ty) != 0 {
            // Distinct sentinel `a` so preloop locals never alias loop carries.
            let cw = three::input(n, itv.ty, three::missing);
            carry_words[ci] = cw;
            threeBind(p, carry.iteration, cw);
            p.next.push(cw);
        } else {
            p.next.push(0);
        }
    }

    var ff_ctr_bind: u32[8] = [0; 8];
    var ff_ctr_val: Val[8] = [Val {}; 8];
    var ff_ctr_len: i64 = 0;
    var stream_bytes: u32[5] = [0; 5];
    var stream_idx: u32 = 0;
    var stream_len_loc: u32 = three::missing;
    var scan_len_word: u32 = 0;
    var lut_active = false;
    var lut_len: u32 = 0;
    var lut_bytes: u8[256] = [0; 256];
    var lut_word: u32 = 0;
    var lut_idx_word: u32 = 0;
    var lut_deps: BindingRef[>..] = [];

    threeFFStmt(g, f, m, p, n, id, info.body, 0, carry_words,
        ff_ctr_bind, ff_ctr_val, ff_ctr_len, 0,
        stream_bytes, stream_idx, stream_len_loc, scan_len_word,
        lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, lut_deps);

    let has_any_byte = stream_bytes[0] != 0 || stream_bytes[1] != 0 || stream_bytes[2] != 0 ||
        stream_bytes[3] != 0 || stream_bytes[4] != 0;
    var cont_path = threeOr(n, p, p.path, p.again);
    if p.reason.len != 0 || n.broken || cont_path == p.no || p.streams.len != 1 || !has_any_byte || stream_idx == 0 ||
        n.clock != 0 || n.failure != 0 || p.regs.len != 0 || p.pending.len != 0 || p.reads.len != 0 {
        threeRecordFFDeps(g, p, lut_deps[..]);
        return Error.none;
    }

    let is_bwd = stream_bytes[0] != 0;
    var max_ahead: u32 = 0;
    if !is_bwd {
        if stream_bytes[1] == 0 { threeRecordFFDeps(g, p, lut_deps[..]); return Error.none; }
        for d in 1..4 {
            if stream_bytes[d + 1] != 0 { max_ahead = d as u32; }
        }
    } else if stream_bytes[1] != 0 || stream_bytes[2] != 0 || stream_bytes[3] != 0 || stream_bytes[4] != 0 {
        threeRecordFFDeps(g, p, lut_deps[..]);
        return Error.none;
    }

    // Identify which U32 carry is `stream_idx`.
    var idx_ci: i64 = -1;
    for carry, ci in carries {
        if carry_words[ci] == stream_idx && g.s.vals[iteration.start + ci].ty == wasmty::u32_ {
            idx_ci = ci;
            break;
        }
    }
    if idx_ci < 0 { threeRecordFFDeps(g, p, lut_deps[..]); return Error.none; }
    let idx_itv = g.s.vals[iteration.start + idx_ci];
    let idx_inv = g.s.vals[incoming.start + idx_ci];
    let idx_loc = w(g, idx_itv, 0);
    if idx_itv.len != 1 || idx_loc == w(g, idx_inv, 0) || isAnyConstU32(f, idx_loc) {
        threeRecordFFDeps(g, p, lut_deps[..]);
        return Error.none;
    }
    for ci in 0..carries.len {
        if ci != idx_ci && hasWord(g, g.s.vals[iteration.start + ci], idx_loc) {
            threeRecordFFDeps(g, p, lut_deps[..]);
            return Error.none;
        }
    }

    // Try combined (continue + fall-through) first; if slow fall-through mutates carries
    // arbitrarily while a fast `continue` path exists (e.g. `count_lines`), retry on `p.again` only.
    let len_word = if scan_len_word != 0 { scan_len_word } else { p.streams[0].length };
    var low_word: u32 = 0;
    var mod_kind: u8[8] = [0; 8];
    var mod_pred: u32[8] = [0; 8];
    var mod_loc: u32[8] = [three::missing; 8];
    var mod_ty: Ty[8] = [0; 8];
    var mod_count: u32 = 0;
    var pass_ok = false;
    let max_pass: i64 = if p.again != p.no && p.path != p.no { 2 } else { 1 };
    for pass in 0..max_pass {
        let only_again = pass == 1;
        var cand_path = if only_again { p.again } else { threeOr(n, p, p.path, p.again) };
        if cand_path == p.no { continue; }
        var back_words: u32[8] = [0; 8];
        var backs_ok = true;
        for carry, ci in carries {
            if carry_words[ci] == 0 {
                if !only_again && p.path != p.no && carry.backedge != carry.iteration {
                    backs_ok = false;
                    break;
                }
                continue;
            }
            if only_again || p.path == p.no {
                back_words[ci] = p.next[ci];
            } else {
                let fall = threeFFLocal(g, f, m, p, n, id, carry.backedge);
                if fall == 0 || p.reason.len != 0 { p.reason = ""; p.failed = 0; backs_ok = false; break; }
                back_words[ci] = if p.again == p.no { fall } else { three::mux(n, p.again, p.next[ci], fall) };
            }
        }
        if !backs_ok { continue; }

        let idx_back = back_words[idx_ci];
        if !is_bwd {
            let inc_ok, extra_cond = threeFFExtractIncCond(n, idx_back, stream_idx, cand_path);
            if !inc_ok { continue; }
            if extra_cond == 0xffffffff {
                let cur_b = threeUnwrapUnderClock(n, idx_back, cand_path);
                cand_path = three::mux(n, n.words[cur_b].a, p.no, cand_path);
            } else if extra_cond != 0 {
                cand_path = threeAnd(n, p, cand_path, extra_cond);
            }
            if cand_path == p.no || !threeStepIncOnClock(n, idx_back, stream_idx, cand_path) { continue; }
        } else {
            let dec_ok, extra_cond = threeFFExtractDecCond(n, idx_back, stream_idx, cand_path);
            if !dec_ok { continue; }
            if extra_cond == 0xffffffff {
                let cur_b = threeUnwrapUnderClock(n, idx_back, cand_path);
                cand_path = three::mux(n, n.words[cur_b].a, p.no, cand_path);
            } else if extra_cond != 0 {
                cand_path = threeAnd(n, p, cand_path, extra_cond);
            }
            if cand_path == p.no || !threeStepDecOnClock(n, idx_back, stream_idx, cand_path) { continue; }
        }

        var cand_low: u32 = 0;
        var bnd_ok = true;
        if !is_bwd {
            if !threePathImpliesLt(n, cand_path, stream_idx, len_word) { bnd_ok = false; }
            for d in 1..4 {
                if bnd_ok && stream_bytes[d + 1] != 0 {
                    let idx_d = three::operation(n, core::Op.add, wasmty::u32_, stream_idx, three::literal(n, wasmty::u32_, d as u32));
                    if !threePathImpliesLt(n, cand_path, idx_d, len_word) { bnd_ok = false; }
                }
            }
        } else {
            cand_low = threeFFFindLowerBound(n, cand_path, stream_idx);
            let idx_m1 = three::operation(n, core::Op.sub, wasmty::u32_, stream_idx, three::literal(n, wasmty::u32_, 1));
            if cand_low == 0 || !threePathImpliesGt(n, cand_path, stream_idx, cand_low) ||
                !threePathImpliesLt(n, cand_path, idx_m1, len_word) { bnd_ok = false; }
        }
        if !bnd_ok { continue; }

        var ck: u8[8] = [0; 8];
        var cp: u32[8] = [0; 8];
        var cl: u32[8] = [three::missing; 8];
        var ct: Ty[8] = [0; 8];
        var mc: u32 = 0;
        var carries_ok = true;
        for carry, ci in carries {
            if ci == idx_ci || carry_words[ci] == 0 { continue; }
            let cw = carry_words[ci];
            let back = threeUnwrapUnderClock(n, back_words[ci], cand_path);
            if back == cw { continue; }
            let itv = g.s.vals[iteration.start + ci];
            let inv = g.s.vals[incoming.start + ci];
            let cloc = w(g, itv, 0);
            if itv.len != 1 || cloc == w(g, inv, 0) || cloc == idx_loc || isAnyConstU32(f, cloc) {
                carries_ok = false; break;
            }
            for oc in 0..carries.len {
                if oc != ci && hasWord(g, g.s.vals[iteration.start + oc], cloc) {
                    carries_ok = false; break;
                }
            }
            if !carries_ok { break; }
            if itv.ty == wasmty::boolean {
                let ok1, pr1 = threeFFExtractLatchPred(n, p, back, cw, 1);
                if ok1 { ck[ci] = 1; cp[ci] = pr1; cl[ci] = cloc; ct[ci] = itv.ty; mc += 1; continue; }
                let ok0, pr0 = threeFFExtractLatchPred(n, p, back, cw, 0);
                if ok0 { ck[ci] = 2; cp[ci] = pr0; cl[ci] = cloc; ct[ci] = itv.ty; mc += 1; continue; }
            } else if threeIsFullWordInt(itv.ty) {
                let okc, prc = threeFFExtractCounterPred(n, p, back, cw);
                if okc { ck[ci] = 3; cp[ci] = prc; cl[ci] = cloc; ct[ci] = itv.ty; mc += 1; continue; }
            }
            carries_ok = false; break;
        }
        if !carries_ok || mc > 4 { continue; }
        cont_path = cand_path;
        low_word = cand_low;
        mod_kind = ck;
        mod_pred = cp;
        mod_loc = cl;
        mod_ty = ct;
        mod_count = mc;
        pass_ok = true;
        break;
    }
    if !pass_ok {
        threeRecordFFDeps(g, p, lut_deps[..]);
        return Error.none;
    }

    // Create `stop_word = !cont_path` before sizing interior/preloop tables so Mode B can emit it.
    let stop_word = three::operation(n, core::Op.not_, wasmty::boolean, cont_path);
    if stop_word == 0 || n.broken { threeRecordFFDeps(g, p, lut_deps[..]); return Error.none; }

    let count = n.words.len;
    var empty_wide: i32[>..] = [];
    for _ in 0..count { empty_wide.push(0); }
    var interior: u8[>..] = [];
    if !is_bwd {
        threeEvalInterior(n, stream_idx, len_word, 0, max_ahead as i32, empty_wide[..], interior);
    } else {
        // Backward SIMD guard admits `stream_idx == len_word` (where `stream_idx - 1 < len_word`),
        // so only `dl == -1` is guaranteed `< len_word`, NOT `stream_idx < len_word`.
        threeEvalInterior(n, stream_idx, len_word, 1, -1, empty_wide[..], interior);
        // Propagate `stream_idx > low_word` and `stream_idx >= 1` (`> 0`) into `interior`.
        for wid in 1..count {
            let w .= n.words[wid];
            if w.ty != wasmty::boolean { continue; }
            if threeIsGtPair(n, wid as u32, stream_idx, low_word) { interior[wid] = 1; continue; }
            if threeIsLePair(n, wid as u32, stream_idx, low_word) { interior[wid] = 0; continue; }
            if w.form == three::Form.operation && w.a == stream_idx && n.words[w.a].ty == wasmty::u32_ && three::isLiteral(n, w.b) {
                let cv = three::literalU64(n, w.b);
                if (w.op == core::Op.greater_equal && cv <= 1) ||
                    ((w.op == core::Op.greater || w.op == core::Op.not_equal) && cv == 0) {
                    interior[wid] = 1; continue;
                }
                if (w.op == core::Op.less && cv <= 1) ||
                    ((w.op == core::Op.less_equal || w.op == core::Op.equal) && cv == 0) {
                    interior[wid] = 0; continue;
                }
            }
            if w.form == three::Form.choose {
                let vc = interior[w.a]; let vy = interior[w.b]; let vn = interior[w.c];
                if vc == 1 { interior[wid] = vy; }
                else if vc == 0 { interior[wid] = vn; }
                else if vy == vn && vy < 2 { interior[wid] = vy; }
            } else if w.form == three::Form.operation {
                if w.op == core::Op.not_ && interior[w.a] < 2 { interior[wid] = 1 - interior[w.a]; }
                else if w.op == core::Op.and_ {
                    let va = interior[w.a]; let vb = interior[w.b];
                    if va == 0 || vb == 0 { interior[wid] = 0; }
                    else if va == 1 { interior[wid] = vb; }
                    else if vb == 1 { interior[wid] = va; }
                } else if w.op == core::Op.or_ {
                    let va = interior[w.a]; let vb = interior[w.b];
                    if va == 1 || vb == 1 { interior[wid] = 1; }
                    else if va == 0 { interior[wid] = vb; }
                    else if vb == 0 { interior[wid] = va; }
                }
            }
        }
    }

    // Verify all latch/counter predicates are independent of carry words (safe for 16-lane SIMD).
    for ci in 0..carries.len {
        if mod_kind[ci] == 0 { continue; }
        var seen_c: u8[>..] = [];
        for _ in 0..count { seen_c.push(0); }
        if threeFFUsesAnyCarry(n, mod_pred[ci], interior[..], carry_words, seen_c) {
            threeRecordFFDeps(g, p, lut_deps[..]);
            return Error.none;
        }
    }

    // Try Mode A (exact 256-bit single-byte table / i8x16.swizzle, supporting LUTs) first.
    let main_byte = if is_bwd { stream_bytes[0] } else { stream_bytes[1] };
    var use_table_mode = false;
    var stop_bits: u8[32] = [0; 32];
    var mod_bits: u8[256] = [0; 256];
    var mod_tbl_idx: i64[8] = [-1; 8];
    var mod_tbl_kind: u8[8] = [0; 8];
    var stop_kind: u8 = 0;
    if max_ahead == 0 {
        var any_cont = false;
        if threeFFEvalByteTable(n, cont_path, true, interior[..], main_byte, lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, stop_bits[..], 0, any_cont) {
            if !any_cont {
                threeRecordFFDeps(g, p, lut_deps[..]);
                return Error.none;
            }
            var mods_ok = true;
            var next_mt: i64 = 0;
            for ci in 0..carries.len {
                if mod_kind[ci] == 0 { continue; }
                var dummy_f = false;
                if !threeFFEvalByteTable(n, mod_pred[ci], false, interior[..], main_byte, lut_active, lut_len, lut_bytes, lut_word, lut_idx_word, mod_bits[..], next_mt * 32, dummy_f) {
                    mods_ok = false;
                    break;
                }
                let mk, _ = threeAnalyzeByteSet256(mod_bits[..], next_mt * 32);
                mod_tbl_idx[ci] = next_mt;
                mod_tbl_kind[ci] = mk;
                next_mt += 1;
            }
            if mods_ok {
                let sk, _ = threeAnalyzeByteSet256(stop_bits[..], 0);
                stop_kind = sk;
                use_table_mode = true;
            }
        }
    }
    // Defer to `cursor-memories` when it already vectorizes this loop, keeping only
    // 0/1-op ASCII sign-bit fast-forwards (e.g. `utf8_view_valid`) that beat block setup.
    if has_mem_cursor && !(use_table_mode && stop_kind <= 3 && mod_count == 0) {
        threeRecordFFDeps(g, p, lut_deps[..]);
        return Error.none;
    }

    // Fallback Mode B (general v128 vector predicates: multi-byte lookahead and/or dynamic preloop bytes).
    var preloop: bool[>..] = [];
    var read_delta: i32[>..] = [];
    var hist_lag: i32[>..] = [];
    var used_deltas: bool[35] = [false; 35];
    var simd_uses: u32[>..] = [];
    var checked: u8[>..] = [];
    var sw_word: u32[8] = [0; 8];
    var sw_inv: bool[8] = [false; 8];
    var sw_slot: i32[8] = [0; 8];
    var sw_kind: u8[8] = [0; 8];
    var sw_bits: u8[256] = [0; 256];
    var sw_count: i64 = 0;
    if !use_table_mode {
        if lut_active {
            threeRecordFFDeps(g, p, lut_deps[..]);
            return Error.none;
        }
        for _ in 0..count {
            preloop.push(false);
            read_delta.push(100);
            hist_lag.push(0);
            simd_uses.push(0);
            checked.push(0);
        }
        for wid in 1..count {
            let w .= n.words[wid];
            match w.form {
                literal => { preloop[wid] = true; },
                input => { preloop[wid] = w.a != three::missing; },
                choose => { preloop[wid] = preloop[w.a] && preloop[w.b] && preloop[w.c]; },
                operation => { preloop[wid] = preloop[w.a] && (w.b == 0 || preloop[w.b]); },
                _ => {},
            }
        }
        if is_bwd {
            read_delta[stream_bytes[0]] = 0;
        } else {
            for d in 0..4 {
                if stream_bytes[d + 1] != 0 { read_delta[stream_bytes[d + 1]] = d as i32; }
            }
        }
        // Check stop predicate + all latch/counter predicates with threeSimdCheckExpr / swizzle.
        var s_slot: i32 = -1;
        var s_kind: u8 = 0;
        if threeTryCompressBytePred(n, stop_word, false, true, interior[..], read_delta[..], hist_lag[..], empty_wide[..], sw_bits[..], 0, s_slot, s_kind) {
            sw_word[0] = stop_word; sw_inv[0] = false; sw_slot[0] = s_slot; sw_kind[0] = s_kind; sw_count = 1;
            if s_kind >= 2 { used_deltas[s_slot as i64] = true; }
        } else if !threeSimdCheckExpr(n, stop_word, preloop[..], interior[..], read_delta[..], hist_lag[..], empty_wide[..], used_deltas, simd_uses, checked, 0) {
            threeRecordFFDeps(g, p, lut_deps[..]);
            return Error.none;
        }
        for ci in 0..carries.len {
            if mod_kind[ci] == 0 { continue; }
            var m_slot: i32 = -1;
            var m_kind: u8 = 0;
            if threeFindSwizzle(sw_word, sw_inv, sw_count, mod_pred[ci], false) >= 0 {
                // Already compressed.
            } else if sw_count < 8 && threeTryCompressBytePred(n, mod_pred[ci], false, true, interior[..], read_delta[..], hist_lag[..], empty_wide[..], sw_bits[..], sw_count * 32, m_slot, m_kind) {
                sw_word[sw_count] = mod_pred[ci]; sw_inv[sw_count] = false; sw_slot[sw_count] = m_slot; sw_kind[sw_count] = m_kind; sw_count += 1;
                if m_kind >= 2 { used_deltas[m_slot as i64] = true; }
            } else if !threeSimdCheckExpr(n, mod_pred[ci], preloop[..], interior[..], read_delta[..], hist_lag[..], empty_wide[..], used_deltas, simd_uses, checked, 0) {
                threeRecordFFDeps(g, p, lut_deps[..]);
                return Error.none;
            }
        }
    }

    // Validate stream addressing mode and local non-aliasing BEFORE emitting Wasm or recording deps.
    var stream = p.streams[0];
    var len_loc = stream_len_loc;
    var low_loc: u32 = three::missing;
    if is_bwd && n.words[low_word].form == three::Form.input {
        low_loc = n.words[low_word].a;
        if low_loc == idx_loc { threeRecordFFDeps(g, p, lut_deps[..]); return Error.none; }
        for ci in 0..carries.len {
            if mod_kind[ci] != 0 && mod_loc[ci] == low_loc {
                threeRecordFFDeps(g, p, lut_deps[..]);
                return Error.none;
            }
        }
    }
    var guest_view = false;
    let is_arr = tagOf(g, stream.source.ty) == wasmty::Tag.array;
    if len_loc == idx_loc { threeRecordFFDeps(g, p, lut_deps[..]); return Error.none; }
    for ci in 0..carries.len {
        if mod_kind[ci] != 0 && len_loc == mod_loc[ci] {
            threeRecordFFDeps(g, p, lut_deps[..]);
            return Error.none;
        }
    }
    var vm: u32 = 0;
    if !is_arr {
        vm = viewMemKind(g, f, stream.source);
        if vm > 1 { threeRecordFFDeps(g, p, lut_deps[..]); return Error.none; }
        if vm == 0 {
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
                } else {
                    guest_view = true;
                }
            }
        }
    } else {
        let s0 = w(g, stream.source, 0);
        let s1 = w(g, stream.source, 1);
        let wr = findWorkerR(g, f, s0, s1);
        if wr >= 0 {
            let wb = g.s.worker_facts[wr].base;
            let wl = g.s.worker_facts[wr].length;
            if wb == idx_loc || (len_loc == three::missing && wl == idx_loc) {
                threeRecordFFDeps(g, p, lut_deps[..]);
                return Error.none;
            }
            for ci in 0..carries.len {
                if mod_kind[ci] != 0 && (wb == mod_loc[ci] || (len_loc == three::missing && wl == mod_loc[ci])) {
                    threeRecordFFDeps(g, p, lut_deps[..]);
                    return Error.none;
                }
            }
        }
        let ca = findCheckedArray(f, s0, s1);
        if ca >= 0 {
            let cb = f.checked_arrays[ca].base;
            let cl = f.checked_arrays[ca].length;
            if cb == idx_loc || (len_loc == three::missing && cl == idx_loc) {
                threeRecordFFDeps(g, p, lut_deps[..]);
                return Error.none;
            }
            for ci in 0..carries.len {
                if mod_kind[ci] != 0 && (cb == mod_loc[ci] || (len_loc == three::missing && cl == mod_loc[ci])) {
                    threeRecordFFDeps(g, p, lut_deps[..]);
                    return Error.none;
                }
            }
        }
    }
    if stream.base != three::missing {
        if stream.base == idx_loc { threeRecordFFDeps(g, p, lut_deps[..]); return Error.none; }
        for ci in 0..carries.len {
            if mod_kind[ci] != 0 && stream.base == mod_loc[ci] {
                threeRecordFFDeps(g, p, lut_deps[..]);
                return Error.none;
            }
        }
    }

    // Commit constant/dependency records and materialize stream length + base.
    threeRecordFFDeps(g, p, lut_deps[..]);

    let saved_ca_len = f.checked_arrays_len;
    if is_arr {
        let base, arr_len = ensureCheckedArray(g, f, stream.source);
        let _ = recordStorageLengthLimit(g, f, stream.source, arr_len);
        stream.base = base;
        stream.mem_idx = 0;
        if len_loc == three::missing { len_loc = arr_len; }
        if f.checked_arrays_len > saved_ca_len { f.checked_arrays_len = saved_ca_len; }
    } else {
        if len_loc == three::missing {
            let l, lerr = lengthOf(g, f, stream.source, stream.site);
            if lerr != Error.none { return lerr; }
            len_loc = l;
        }
        if vm == 1 {
            let base_bytes, is_zero = hostRoViewBaseBytes(g, f, w(g, stream.source, 2), 1);
            stream.base = base_bytes;
            stream.zero_base = is_zero;
            stream.mem_idx = 1;
        }
    }
    if len_loc == idx_loc || (stream.base != three::missing && stream.base == idx_loc) { return Error.none; }
    for ci in 0..carries.len {
        if mod_kind[ci] != 0 && (len_loc == mod_loc[ci] || (stream.base != three::missing && stream.base == mod_loc[ci])) {
            return Error.none;
        }
    }

    // Emit 16-byte SIMD fast-forward prefix updating `idx_loc` (and any latch/counter carries) in place.
    p.vectorized = true;
    n.clock = cont_path;
    threeReport(g, f, id, "fastforward", "ok", p, n);

    var has_simd: u32 = 0;
    var has_rem: u32 = 0;
    var simd_limit: u32 = three::missing;
    var simd_low: u32 = three::missing;
    if !is_bwd {
        let min_len = 16 + max_ahead;
        lget(g, len_loc);
        i32Const(g, min_len);
        op(g, OP_i32_ge_u);
        has_simd = open(g, f, OP_if_);

        simd_limit = local32(g, f);
        lget(g, len_loc);
        i32Const(g, min_len);
        op(g, OP_i32_sub);
        lset(g, simd_limit);

        lget(g, idx_loc);
        lget(g, simd_limit);
        op(g, OP_i32_le_u);
        has_rem = open(g, f, OP_if_);
    } else {
        if low_loc == three::missing {
            low_loc = local32(g, f);
            i32Const(g, three::literalU64(n, low_word) as u32);
            lset(g, low_loc);
        }
        // Guard: idx <= len && idx >= low && (idx - low) >= 16.
        lget(g, idx_loc); lget(g, len_loc); op(g, OP_i32_le_u);
        lget(g, idx_loc); lget(g, low_loc); op(g, OP_i32_ge_u);
        op(g, OP_i32_and);
        has_simd = open(g, f, OP_if_);

        lget(g, idx_loc); lget(g, low_loc); op(g, OP_i32_sub);
        i32Const(g, 16); op(g, OP_i32_ge_u);
        has_rem = open(g, f, OP_if_);

        simd_low = local32(g, f);
        lget(g, low_loc);
        i32Const(g, 16);
        op(g, OP_i32_add);
        lset(g, simd_low);
    }

    if use_table_mode && stop_kind == 0 && mod_count == 0 {
        if !is_bwd {
            lget(g, idx_loc);
            lget(g, len_loc);
            lget(g, idx_loc);
            op(g, OP_i32_sub);
            i32Const(g, 0xfffffff0);
            op(g, OP_i32_and);
            op(g, OP_i32_add);
            lset(g, idx_loc);
        } else {
            lget(g, idx_loc);
            lget(g, idx_loc);
            lget(g, low_loc);
            op(g, OP_i32_sub);
            i32Const(g, 0xfffffff0);
            op(g, OP_i32_and);
            op(g, OP_i32_sub);
            lset(g, idx_loc);
        }
    } else {
        if guest_view {
            stream.base = ensureCheckedGuestView(g, f, stream.source, 1, stream.site);
            stream.mem_idx = 0;
        }

        // Hoist vector constants/splats for Mode A or Mode B.
        var lo_loc: u32 = three::missing;
        var hi_loc: u32 = three::missing;
        var mod_lo: u32[8] = [three::missing; 8];
        var mod_hi: u32[8] = [three::missing; 8];
        var pow2_loc: u32 = three::missing;
        var m7_loc: u32 = three::missing;
        var s16_loc: u32 = three::missing;
        var vlocals: u32[>..] = [];
        var vmasks: u32[>..] = [];
        var chunk_locs: u32[35] = [three::missing; 35];
        var sw_lo: u32[8] = [three::missing; 8];
        var sw_hi: u32[8] = [three::missing; 8];

        if use_table_mode {
            var need_sw = stop_kind >= 4;
            var need_s16 = stop_kind >= 6;
            for ci in 0..carries.len {
                if mod_kind[ci] != 0 {
                    if mod_tbl_kind[ci] >= 4 { need_sw = true; }
                    if mod_tbl_kind[ci] >= 6 { need_s16 = true; }
                }
            }
            threeHoistByteSetShared(g, f, need_sw, need_s16, pow2_loc, m7_loc, s16_loc);
            threeHoistByteSetTables(g, f, stop_kind, stop_bits[..], 0, lo_loc, hi_loc);
            for ci in 0..carries.len {
                if mod_kind[ci] != 0 {
                    threeHoistByteSetTables(g, f, mod_tbl_kind[ci], mod_bits[..], mod_tbl_idx[ci] * 32, mod_lo[ci], mod_hi[ci]);
                }
            }
        } else {
            for _ in 0..count { vlocals.push(three::missing); vmasks.push(three::missing); }
            for wid in 1..count {
                if preloop[wid] && simd_uses[wid] > 0 && checked[wid] == 1 &&
                    !(n.words[wid].ty == wasmty::boolean && interior[wid] < 2) {
                    let vloc = local(g, f, VT_v128);
                    if n.words[wid].ty == wasmty::boolean {
                        i32Const(g, 0);
                        threeWord(g, f, n, wid as u32, 0, false);
                        i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_sub);
                    } else {
                        threeWord(g, f, n, wid as u32, 0, false);
                    }
                    simdOp(g, SIMD_i8x16_splat);
                    lset(g, vloc);
                    vlocals[wid] = vloc;
                } else if preloop[wid] && simd_uses[wid] > 0 && checked[wid] != 1 &&
                    (n.words[wid].ty == wasmty::u32_ || n.words[wid].ty == wasmty::i32_) {
                    let q_loc = local32(g, f);
                    let vloc = local(g, f, VT_v128);
                    threeWord(g, f, n, wid as u32, 0, false);
                    ltee(g, q_loc);
                    simdOp(g, SIMD_i8x16_splat);
                    lset(g, vloc);
                    vlocals[wid] = vloc;
                    let mloc = local(g, f, VT_v128);
                    i32Const(g, 0);
                    lget(g, q_loc); i32Const(g, 256); op(g, OP_i32_lt_u); op(g, OP_i32_sub);
                    simdOp(g, SIMD_i8x16_splat);
                    lset(g, mloc);
                    vmasks[wid] = mloc;
                }
            }
            for slot in 0..31 {
                if used_deltas[slot] { chunk_locs[slot] = local(g, f, VT_v128); }
            }
            if sw_count > 0 {
                var need_sw = false;
                var need_s16 = false;
                for si in 0..sw_count {
                    if sw_kind[si] >= 4 { need_sw = true; }
                    if sw_kind[si] >= 6 { need_s16 = true; }
                }
                threeHoistByteSetShared(g, f, need_sw, need_s16, pow2_loc, m7_loc, s16_loc);
                for si in 0..sw_count {
                    threeHoistByteSetTables(g, f, sw_kind[si], sw_bits[..], si * 32, sw_lo[si], sw_hi[si]);
                }
            }
            for wid in 1..count {
                if checked[wid] == 1 && vlocals[wid] == three::missing && !preloop[wid] &&
                    read_delta[wid] == 100 && simd_uses[wid] > 1 &&
                    !(n.words[wid].ty == wasmty::boolean && interior[wid] < 2) {
                    vlocals[wid] = local(g, f, VT_v128);
                }
            }
        }

        let ptr_loc = local32(g, f);
        if !is_bwd {
            if stream.zero_base {
                lget(g, idx_loc);
            } else {
                lget(g, stream.base);
                lget(g, idx_loc);
                op(g, OP_i32_add);
            }
        } else {
            if stream.zero_base {
                lget(g, idx_loc); i32Const(g, 16); op(g, OP_i32_sub);
            } else {
                lget(g, stream.base);
                lget(g, idx_loc); i32Const(g, 16); op(g, OP_i32_sub);
                op(g, OP_i32_add);
            }
        }
        lset(g, ptr_loc);

        let chunk_loc = if use_table_mode { local(g, f, VT_v128) } else { three::missing };
        let hits_loc = local32(g, f);
        let ff_done = open(g, f, OP_block);
        let ff_again = open(g, f, OP_loop);

        if use_table_mode {
            lget(g, ptr_loc);
            simdMemOpMem(g, SIMD_v128_load, 0, 0, stream.mem_idx);
            lset(g, chunk_loc);
        } else {
            for slot in 0..31 {
                if !used_deltas[slot] { continue; }
                let off = (slot - 15) as u32;
                lget(g, ptr_loc);
                simdMemOpMem(g, SIMD_v128_load, 0, off, stream.mem_idx);
                lset(g, chunk_locs[slot]);
            }
            for wid in 1..count {
                if checked[wid] == 1 && vlocals[wid] != three::missing && !preloop[wid] && read_delta[wid] == 100 {
                    let saved = vlocals[wid];
                    vlocals[wid] = three::missing;
                    threeSimdEmitExpr(g, f, n, wid as u32, preloop[..], interior[..], read_delta[..], hist_lag[..], empty_wide[..], chunk_locs, vlocals[..], vmasks[..]);
                    lset(g, saved);
                    vlocals[wid] = saved;
                }
            }
        }

        // Stop check (skip completely when Mode A proved stop_kind == 0).
        if !(use_table_mode && stop_kind == 0) {
            if use_table_mode {
                threeEmitByteSetMask(g, f, chunk_loc, stop_kind, lo_loc, hi_loc, pow2_loc, m7_loc, s16_loc, true);
            } else {
                let s_sw = threeFindSwizzle(sw_word, sw_inv, sw_count, stop_word, false);
                if s_sw >= 0 {
                    threeEmitByteSetMask(g, f, chunk_locs[sw_slot[s_sw] as i64], sw_kind[s_sw], sw_lo[s_sw], sw_hi[s_sw], pow2_loc, m7_loc, s16_loc, true);
                } else {
                    threeSimdEmitExpr(g, f, n, stop_word, preloop[..], interior[..], read_delta[..], hist_lag[..], empty_wide[..], chunk_locs, vlocals[..], vmasks[..]);
                }
            }
            simdOp(g, SIMD_i8x16_bitmask);
            ltee(g, hits_loc);
            let hit_if = open(g, f, OP_if_);
            if !is_bwd {
                if mod_count > 0 {
                    lget(g, hits_loc); i32Const(g, 1); op(g, OP_i32_and); op(g, OP_i32_eqz);
                    let has_pref = open(g, f, OP_if_);
                    let pref_loc = local32(g, f);
                    lget(g, hits_loc); i32Const(g, 0); lget(g, hits_loc); op(g, OP_i32_sub); op(g, OP_i32_and);
                    i32Const(g, 1); op(g, OP_i32_sub);
                    lset(g, pref_loc);
                    for ci in 0..carries.len {
                        if mod_kind[ci] == 0 { continue; }
                        if use_table_mode {
                            threeEmitByteSetMask(g, f, chunk_loc, mod_tbl_kind[ci], mod_lo[ci], mod_hi[ci], pow2_loc, m7_loc, s16_loc, true);
                        } else {
                            let m_sw = threeFindSwizzle(sw_word, sw_inv, sw_count, mod_pred[ci], false);
                            if m_sw >= 0 {
                                threeEmitByteSetMask(g, f, chunk_locs[sw_slot[m_sw] as i64], sw_kind[m_sw], sw_lo[m_sw], sw_hi[m_sw], pow2_loc, m7_loc, s16_loc, true);
                            } else {
                                threeSimdEmitExpr(g, f, n, mod_pred[ci], preloop[..], interior[..], read_delta[..], hist_lag[..], empty_wide[..], chunk_locs, vlocals[..], vmasks[..]);
                            }
                        }
                        simdOp(g, SIMD_i8x16_bitmask);
                        threeFFApplyCarryBitmask(g, mod_kind[ci], mod_ty[ci], mod_loc[ci], pref_loc);
                    }
                    popCheckedArraysAt(f, has_pref);
                    close(g, f);
                }
                lget(g, idx_loc);
                lget(g, hits_loc);
                op(g, OP_i32_ctz);
                op(g, OP_i32_add);
                lset(g, idx_loc);
            } else {
                let consumed_loc = local32(g, f);
                lget(g, hits_loc); i32Const(g, 16); op(g, OP_i32_shl); op(g, OP_i32_clz);
                lset(g, consumed_loc);
                if mod_count > 0 {
                    lget(g, consumed_loc);
                    let has_suf = open(g, f, OP_if_);
                    let suf_loc = local32(g, f);
                    i32Const(g, 0xffff);
                    i32Const(g, 1); i32Const(g, 16); lget(g, consumed_loc); op(g, OP_i32_sub); op(g, OP_i32_shl);
                    i32Const(g, 1); op(g, OP_i32_sub);
                    op(g, OP_i32_xor);
                    lset(g, suf_loc);
                    for ci in 0..carries.len {
                        if mod_kind[ci] == 0 { continue; }
                        if use_table_mode {
                            threeEmitByteSetMask(g, f, chunk_loc, mod_tbl_kind[ci], mod_lo[ci], mod_hi[ci], pow2_loc, m7_loc, s16_loc, true);
                        } else {
                            let m_sw = threeFindSwizzle(sw_word, sw_inv, sw_count, mod_pred[ci], false);
                            if m_sw >= 0 {
                                threeEmitByteSetMask(g, f, chunk_locs[sw_slot[m_sw] as i64], sw_kind[m_sw], sw_lo[m_sw], sw_hi[m_sw], pow2_loc, m7_loc, s16_loc, true);
                            } else {
                                threeSimdEmitExpr(g, f, n, mod_pred[ci], preloop[..], interior[..], read_delta[..], hist_lag[..], empty_wide[..], chunk_locs, vlocals[..], vmasks[..]);
                            }
                        }
                        simdOp(g, SIMD_i8x16_bitmask);
                        threeFFApplyCarryBitmask(g, mod_kind[ci], mod_ty[ci], mod_loc[ci], suf_loc);
                    }
                    popCheckedArraysAt(f, has_suf);
                    close(g, f);
                }
                lget(g, idx_loc);
                lget(g, consumed_loc);
                op(g, OP_i32_sub);
                lset(g, idx_loc);
            }
            br(g, f, OP_br, ff_done);
            popCheckedArraysAt(f, hit_if);
            close(g, f);
        }

        // Full 16-byte chunk latch/counter updates.
        for ci in 0..carries.len {
            if mod_kind[ci] == 0 { continue; }
            if use_table_mode {
                threeEmitByteSetMask(g, f, chunk_loc, mod_tbl_kind[ci], mod_lo[ci], mod_hi[ci], pow2_loc, m7_loc, s16_loc, true);
            } else {
                let m_sw = threeFindSwizzle(sw_word, sw_inv, sw_count, mod_pred[ci], false);
                if m_sw >= 0 {
                    threeEmitByteSetMask(g, f, chunk_locs[sw_slot[m_sw] as i64], sw_kind[m_sw], sw_lo[m_sw], sw_hi[m_sw], pow2_loc, m7_loc, s16_loc, true);
                } else {
                    threeSimdEmitExpr(g, f, n, mod_pred[ci], preloop[..], interior[..], read_delta[..], hist_lag[..], empty_wide[..], chunk_locs, vlocals[..], vmasks[..]);
                }
            }
            simdOp(g, SIMD_i8x16_bitmask);
            threeFFApplyCarryBitmask(g, mod_kind[ci], mod_ty[ci], mod_loc[ci], three::missing);
        }

        if !is_bwd {
            lget(g, ptr_loc); i32Const(g, 16); op(g, OP_i32_add); lset(g, ptr_loc);
            lget(g, idx_loc); i32Const(g, 16); op(g, OP_i32_add); ltee(g, idx_loc);
            lget(g, simd_limit);
            op(g, OP_i32_le_u);
            br(g, f, OP_br_if, ff_again);
        } else {
            lget(g, ptr_loc); i32Const(g, 16); op(g, OP_i32_sub); lset(g, ptr_loc);
            lget(g, idx_loc); i32Const(g, 16); op(g, OP_i32_sub); ltee(g, idx_loc);
            lget(g, simd_low);
            op(g, OP_i32_ge_u);
            br(g, f, OP_br_if, ff_again);
        }
        close(g, f);
        close(g, f);
    }

    popCheckedArraysAt(f, has_rem);
    close(g, f);
    popCheckedArraysAt(f, has_simd);
    close(g, f);
    return Error.none;
}

// An in-place write of a scalar at `offset` of the element `index`, in a
// counted loop. A stored record is one such write for each of its fields.
struct ThreeStore { stream: u32, index: u32, offset: u32, elem: Ty, value: u32, port: u32 = 0, at: u32 = 0, path: u32 = 0 }
// Split a stored value into its scalars, as `threeFlatRecordRead` reads them.
recursive fn threeStoreLeaves(g: Generator&, f: const Fn&, n: three::Net&, stream: u32, index: u32, t: Ty, value: u32, offset: u32, site: u32, out: ThreeStore[>..]&, depth: u32 = 0) -> bool {
    if value == 0 || depth > 6 || out.len >= 16 { return false; }
    if three::isScalar(t) {
        out.push(ThreeStore { stream: stream, index: index, offset: offset, elem: t, value: value });
        return n.words[value].ty == t;
    }
    if n.words[value].form != three::Form.pair { return false; }
    let count, payload = threeShape(g, t);
    if count > 16 { return false; }
    if count == 0 {
        let bytes = threeSumTagBytes(g, t);
        let _, start, serr = g.types.sumTagInfo(t);
        let cases, cerr = g.types.variants(t);
        if !n.lanes || bytes == 0 || serr != Error.none || cerr != Error.none { return false; }
        let some, _, _ = threeOptional(g, t);
        let raw: Ty = if bytes == 1 { wasmty::u8_ } else if bytes == 2 { wasmty::u16_ } else { wasmty::u32_ };
        let tag = three::field(n, value, 0);
        let small = if bytes == 4 || tag == 0 { tag } else { three::operation(n, core::Op.numeric_convert, raw, tag) };
        if !threeStoreLeaves(g, f, n, stream, index, raw, small, offset, site, out, depth + 1) { return false; }
        // Two payloads have the same place.
        var full = false;
        for i in 0..(cases.len as i64) {
            let child = g.types.variant_payloads[cases.payloads + i];
            if child == wasmty::unit { continue; }
            if full || wasmty::variantOutlinedBit(g.types, t, i) { return false; }
            full = true;
            if !threeStoreLeaves(g, f, n, stream, index, child, three::field(n, value, if some != wasmty::never { 1 } else { i + 1 }), offset + start, site, out, depth + 1) { return false; }
        }
        return true;
    }
    if payload == wasmty::unit {
        let bytes, err = flatBytes(g, f, t, site);
        if err != Error.none || (bytes != 1 && bytes != 2 && bytes != 4) { return false; }
        let tag = three::field(n, value, 0);
        let raw: Ty = if bytes == 1 { wasmty::u8_ } else if bytes == 2 { wasmty::u16_ } else { wasmty::u32_ };
        let small = if bytes == 4 || tag == 0 { tag } else { three::operation(n, core::Op.numeric_convert, raw, tag) };
        return threeStoreLeaves(g, f, n, stream, index, raw, small, offset, site, out, depth + 1);
    }
    if payload != wasmty::never { return threeStoreLeaves(g, f, n, stream, index, payload, three::field(n, value, 0), offset, site, out, depth + 1); }
    let is_tuple = g.types.node(t).tag == wasmty::Tag.tuple;
    for i in 0..(count as i64) {
        let at, err = if is_tuple { g.types.tupleItemByteOffset(t, i) } else { g.types.recordFieldByteOffset(t, i) };
        if err != Error.none || !threeStoreLeaves(g, f, n, stream, index, threeMember(g, t, payload, i), three::field(n, value, i), offset + at, site, out, depth + 1) { return false; }
    }
    return true;
}
// The type and place of the field that an update of an element replaces.
fn threeStorePlace(g: Generator&, m: const Module&, elem: Ty, path: const core::UpdateStep[:]) -> Ty, u32, bool {
    var t = elem;
    var offset: u32 = 0;
    for step in path {
        let name, known = updateStepFieldId(g, m, step);
        var count, payload = threeShape(g, t);
        if known && count == 1 && payload > wasmty::never && invariantOwner(g, t).unit == 0 { t = payload; count, payload = threeShape(g, t); }
        if !known || count == 0 || invariantOwner(g, t).unit != 0 { return wasmty::never, 0, false; }
        let pos = g.types.findField(t, name);
        if pos < 0 { return wasmty::never, 0, false; }
        let at, err = g.types.recordFieldByteOffset(t, pos);
        if err != Error.none { return wasmty::never, 0, false; }
        offset += at;
        t = g.types.recordField(t, pos).ty;
    }
    return t, offset, true;
}
// The array to which a loop appends one element on every step. It has room for
// all of them, so that its elements stay at `base` while `length` grows.
struct ThreeAppend { array: Val = Val {}, owner: u32 = 0, backedge: u32 = 0, entry: u32 = 0, base: u32 = 0, length: u32 = 0 }
