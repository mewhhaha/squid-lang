// Finds the members that a function selects on a value it only borrows,
// while only its caller knows the value's type:
//
//     func add xs => xs.push 9
//
// The ownership pass checks `add` once, before anything says that `push`
// takes its receiver over. This pass leaves a mark on such a member, and the
// backend refuses an `own` receiver there when it knows the method.
//
// In `grow (first rows)` the method that `first` calls may return a
// borrowed row or a fresh copy. A conditional mark lists the calls and
// selections that must all preserve the loan for that input to be shared.
namespace squid_check_borrowed_receivers;
namespace core = squid_check_core;
namespace iface = squid_reuse_principal_interface;
namespace uniq = squid_check_uniqueness;
namespace types = squid_check_types;
namespace storage = squid_check_storage_types;
namespace ops = squid_check_storage_ops;
namespace collections = squid_backend_collection_ops;
namespace payload = squid_reuse_dependency_payload;
import std;
import dictionary;
import check.core;
import check.types;
import check.storage_types;
import check.storage_ops;
import check.uniqueness;
import backend.collection_ops;
import parse.ast;
import reuse.dependency_payload;
import reuse.principal_interface;
import support.error;

type Module = core::Module;
type Error = squid_error::Error;

// One step into a value, and the steps after it. Step 0 is the value itself.
struct Step {
    key: u32 = 0,
    next: u32 = 0,
    length: u32 = 0
}
// What a step selects, in the two low bits of its key.
let field: u32 = 0;
let position: u32 = 1;
let element: u32 = 2;
let payload_of: u32 = 3;
// A loop can ask for ever deeper parts. Exhaustion keeps the loan.
let step_limit: u32 = 32;
let too_deep: u32 = 0xffffffff;
enum Origin { parameter, binding, node }
// One value that a binding may hold: the part of `target` that `prefix`
// leads to.
struct Source {
    origin: Origin,
    target: u32 = 0,
    prefix: core::List = core::List {..},
    next: u32 = 0,
    // The value of another round of a loop.
    earlier: bool = false,
    // The target is somewhere inside the value.
    inside: bool = false,
    // For another name of the value: where that takes over. See `Read`.
    place: u32 = 0,
    side: u32 = 0
}
// Ask where part `path` of `target` comes from if every step in
// `conditions` preserves its input's loan.
struct Query {
    origin: Origin,
    target: u32,
    path: u32,
    conditions: u32
}
fn hash(query: Query) -> u64 {
    let target = ::hash_combine(::hash(query.target), if query.origin == Origin.node { 1 } else { 0 });
    return ::hash_combine(target, ::hash_combine(::hash(query.path), ::hash(query.conditions)));
}
// An unresolved path still has to be safe when a method consumes it.
let alternative_limit: i64 = 64;
// A chain of conditional updates can be read in too many ways to try all.
let query_limit: i64 = 1024;
let finished: u32 = 0xffffffff;
let state_limit: u32 = 0x10000;
let part_limit: u32 = 32;
// A read of `binding`'s part `path` at `node`, which is a state of the graph.
// `side` is for one without a reference: 1 and 2 where the branch or loop
// `node` ends and another name takes over the value, after its first or second
// branch or after any round, and 3 where loop `node` starts.
struct Read { binding: u32, node: u32, path: u32, state: u32, side: u32 = 0 }
// `part` of what goes to a handler is a value that something else still holds,
// or `call` in it can give a part of `input`, which something else holds. The
// calls around that one, each with its input, are at `around` in `kept_around`.
struct KeptPart { part: u32, call: u32, input: u32, around: i64 = 0, around_len: i64 = 0 }
let most_kept: i64 = 4096;
let no_binding: u32 = 0xffffffff;
root struct Pass {
    cells: u32[>..<] = [],
    // Paths, and lists of members, which share the same form.
    steps: Step[>..<] = [],
    step_ids: dictionary<u64, u32> = dictionary<u64, u32> {},
    // Sources of each binding, as a list through `next`. 0 ends a list.
    first_sources: u32[>..<] = [],
    declarations: dictionary<core::BindingRef, u32> = dictionary<core::BindingRef, u32> {},
    sources: Source[>..<] = [],
    prefixes: u32[>..<] = [],
    // The first value a block returns, by the block's node.
    results: dictionary<u32, u32> = dictionary<u32, u32> {},
    next_results: dictionary<u32, u32> = dictionary<u32, u32> {},
    pending: Query[>..<] = [],
    // The search that last asked a query, or `finished` when a whole search
    // through it found nothing borrowed.
    asked: dictionary<Query, u32> = dictionary<Query, u32> {},
    visited: Query[>..<] = [],
    search: u32 = 0,
    exhausted: bool = false,
    closure: u32 = 0,
    // The function that is judged, or `no_binding` for a closure. Its own
    // calls can only return a part of an input if its other results do.
    member: u32 = 0,
    // Whether to look into what a callee takes over, and to leave out what
    // parameters lend.
    follow: bool = false,
    captured_only: bool = false,
    // Whether the question is what the function gives away twice, instead of
    // which part of an input it lends.
    twice: bool = false,
    // The reads that the result can hold, while `twice`.
    reads: Read[>..<] = [],
    parents: u32[>..<] = [],
    // Fresh values that a function gets which can return them many times.
    lent: dictionary<u32, u32> = dictionary<u32, u32> {},
    // Values that are given to a handler while something else holds them.
    kept: KeptPart[>..<] = [],
    kept_around: u32[>..<] = [],
    calls: u32[>..<] = [],
    // The part of the given value in question, whether only a piece of the
    // value that is looked at gets into it, and whether that is the input of a
    // call.
    kept_part: u32 = 0,
    piece: bool = false,
    of_call: bool = false,
    kept_steps: i64 = 0,
    // The prelude's `stop_with`.
    stop: core::BindingRef = core::BindingRef { .. },
    // The node that gives each name its value.
    makers: u32[>..<] = [],
    // The nodes that contain the read or the name in question.
    around: u32[>..<] = [],
    round: u32 = 0,
    // The place of each node and of the last one in it, and all jumps.
    starts: u32[>..<] = [],
    ends: u32[>..<] = [],
    jumps: u32[>..<] = [],
    // The reads of each name.
    uses: u32[>..<] = [],
    next_uses: u32[>..<] = [],
    // What each type can hold: 1 for no arrays, 2 for some, 0 if nobody asked.
    kinds: u8[>..<] = [],
    // The closure whose body is this closure.
    outer: dictionary<u32, u32> = dictionary<u32, u32> {},
    // The calls of a producer's hidden step, by the step's binding.
    yields: dictionary<u32, u32> = dictionary<u32, u32> {},
    next_yields: dictionary<u32, u32> = dictionary<u32, u32> {},
    // The stream that an item comes from, by the parameter that gets it.
    streams: dictionary<u32, u32> = dictionary<u32, u32> {},
    // While a member is judged, each query is a state of a graph instead of
    // carrying its conditions along: a loop with many pushes has many ways
    // to combine them, but only a few states.
    states: dictionary<Query, u32> = dictionary<Query, u32> {},
    // How many parts of each value have a state.
    parts: dictionary<Query, u32> = dictionary<Query, u32> {},
    state: u32 = 0,
    state_count: u32 = 0,
    edges: core::LoanEdge[>..<] = [],
    tails: dictionary<u32, u32> = dictionary<u32, u32> {},
    // Any complete path of borrowing steps makes the result shared.
    alternatives: u32[>..<] = [],
    extra: u32[>..<] = [],
}
fn takesOver(m: const Module&, ty: u32) -> bool {
    if ty == 0 || ty >= m.types.nodes.len { return false; }
    let shape = m.types.node(ty);
    if shape.tag != types::Tag.function { return false; }
    let first = m.types.node(shape.a);
    return first.tag == types::Tag.usage && first.b == types::usageCode(squid_parse_ast::usagekind_own);
}
// A receiver whose type is known here is the ownership pass's to judge.
fn selectedLater(m: const Module&, id: u32) -> bool {
    let signature = m.dispatchSignature(id);
    if signature == 0 || takesOver(m, signature) { return false; }
    let receiver = uniq::unwrapUsage(m, m.typeOf(m.node(id).a));
    let _, known = uniq::receiverIdentity(m, storage::unwrapShared(m.types, receiver));
    return !known;
}
fn stepKey(part: u32, value: u32) -> u32 { return value * 4 + part; }
fn stepPart(key: u32) -> u32 { return key & 3; }
// While `twice`, a path can say what is missing: `a.x := …` leaves all of the
// old `a` but its `x`. Such steps stand before `contained`, sorted.
let missing: u32 = 0x80000000;
fn isWhole(self_: const Pass&, path: u32) -> bool { return path != 0 && self_.steps[path].key >= missing; }
fn lacks(self_: const Pass&, path: u32, key: u32) -> bool {
    var at = path;
    while at != 0 {
        let step = self_.steps[at].key;
        if step == contained || step < missing { return false; }
        if step == (key | missing) { return true; }
        at = self_.steps[at].next;
    }
    return false;
}
recursive fn without(self_: Pass&, path: u32, key: u32) -> u32 {
    let step = self_.steps[path];
    if key == stepKey(element, 0) || step.key == (key | missing) { return path; }
    if step.key == contained || step.key > (key | missing) { return prepend(self_, key | missing, path); }
    return prepend(self_, step.key, without(self_, step.next, key));
}
// The step to the element at `index`. A name or a number is the same element
// wherever it is used in one round of a loop.
fn elementKey(self_: const Pass&, m: const Module&, index: u32) -> u32 {
    if !self_.twice { return stepKey(element, 0); }
    let name = m.localBinding(index);
    var identity: u32 = 0;
    if name != 0 && name < 0x08000000 && !self_.cells.contains(name) { identity = name * 2 + 1; }
    else if m.node(index).tag == core::Tag.constant && m.typeOf(index) == types::u32_type && m.node(index).a < 0x07ffffff { identity = m.node(index).a * 2 + 2; }
    return stepKey(element, identity);
}
// Another round of a loop has other values for the names in its body.
recursive fn otherRound(self_: Pass&, path: u32) -> u32 {
    if path == 0 { return 0; }
    let step = self_.steps[path];
    let rest = otherRound(self_, step.next);
    if step.key == contained || stepPart(step.key) != element { return prepend(self_, step.key, rest); }
    if step.key >= missing { return rest; }
    return prepend(self_, stepKey(element, 0), rest);
}
fn prepend(self_: Pass&, key: u32, next: u32) -> u32 {
    if next == too_deep || self_.steps[next].length >= step_limit { return too_deep; }
    let id = ((key as u64) << 32) | (next as u64);
    let known .= self_.step_ids.get(id);
    if known { let step: u32 = known; return step; }
    let step = self_.steps.len as! u32;
    self_.steps.push(Step { key: key, next: next, length: self_.steps[next].length + 1 });
    self_.step_ids.insert(id, step);
    return step;
}
fn define(self_: Pass&, binding: u32, origin: Origin, target: u32, prefix: const u32[:] = default<const u32[:]>()) {
    if binding == 0 || binding >= self_.first_sources.len { return; }
    let start = self_.prefixes.len as! u32;
    for key in prefix { self_.prefixes.push(key); }
    self_.sources.push(Source { origin: origin, target: target, prefix: core::List { start, prefix.len as! u32 }, next: self_.first_sources[binding] });
    self_.first_sources[binding] = (self_.sources.len - 1) as! u32;
}
fn placeSource(self_: Pass&, place: u32, side: u32) {
    let last = self_.sources.len - 1;
    self_.sources[last].place = place;
    self_.sources[last].side = side;
}
// The names in `pattern` are parts of the part `prefix` of `node`.
recursive fn definePattern(self_: Pass&, m: const Module&, pattern: u32, node: u32, prefix: u32[>..<]&, depth: i64) {
    if pattern == 0 || pattern >= m.patterns.len || depth > 64 { return; }
    let shape = m.pattern(pattern);
    match shape.tag {
        bind => { define(self_, shape.a, Origin.node, node, prefix[..]); },
        product => {
            let record = m.types.node(shape.ty);
            for child, index in m.patternChildren(pattern) {
                let named = record.tag == types::Tag.record && index < record.b;
                prefix.push(if named { stepKey(field, m.types.recordField(record, index).name) } else { stepKey(position, index as! u32) });
                definePattern(self_, m, child, node, prefix, depth + 1);
                prefix.pop();
            }
        },
        collection => {
            for child, index in m.patternChildren(pattern) {
                let rest = shape.c != 0 && (index as! u32) + 1 == shape.c;
                // The rest of a `~[T]` is a new sequence.
                if rest && storage::isOwnedSeq(m.types, m.pattern(child).ty) { continue; }
                if !rest { prefix.push(stepKey(element, 0)); }
                definePattern(self_, m, child, node, prefix, depth + 1);
                if !rest { prefix.pop(); }
            }
        },
        constructor => {
            prefix.push(stepKey(payload_of, shape.a));
            definePattern(self_, m, shape.b, node, prefix, depth + 1);
            prefix.pop();
        },
        record_payload => { definePattern(self_, m, shape.b, node, prefix, depth + 1); },
        _ => {},
    }
}
fn projectionKey(m: const Module&, projection: u32) -> u32 { return stepKey(field, m.projection(projection).field); }
// The part of the old value that update `id` replaces.
fn updateKeys(self_: const Pass&, m: const Module&, id: u32, keys: u32[>..<]&) {
    let selectors = m.updateSelectors(id);
    for step in selectors {
        keys.push(if step.kind == core::UpdateKind.field { projectionKey(m, step.projection) } else { elementKey(self_, m, step.index) });
    }
    if selectors.len == 0 { for projection in m.updatePath(id) { keys.push(projectionKey(m, projection)); } }
}
// `step` takes the state and then an item of `stream`: a stream, or the call
// that also gives it `step`.
fn defineItem(self_: Pass&, m: const Module&, stream: u32, step: u32) {
    let callback = closureOf(m, step);
    if callback == 0 || m.node(m.closure(callback).body).tag != core::Tag.closure { return; }
    self_.streams.insert(m.closure(m.closure(callback).body).parameter.binding, stream);
}
fn collect(self_: Pass&, m: const Module&) {
    self_.steps.push(Step {..});
    self_.sources.push(Source { origin: Origin.parameter, .. });
    self_.first_sources.resize(m.bindings.len, 0);
    for body, index in m.bodies {
        if index == 0 || body.root == 0 || !body.is_function { continue; }
        let own = m.bindings[body.binding].capability_parameters.own;
        var tail = uniq::patternTail(m, body);
        while tail != 0 && m.node(tail).tag == core::Tag.closure {
            self_.tails.insert(tail, 1);
            tail = m.closure(tail).body;
        }
        for parameter, position in m.bodyParameters(body) {
            if position < 32 && (own >> (position as! u32)) & 1 != 0 { continue; }
            define(self_, parameter.binding, Origin.parameter, 0);
        }
    }
    // The variables of a handler that its operations change.
    for node, index in m.nodes {
        if node.tag != core::Tag.with_handle { continue; }
        for child in m.children(index as! u32) {
            let cell = m.node(child);
            if cell.tag == core::Tag.bind && cell.c == 1 && m.localBinding(cell.b) != 0 { self_.cells.push(m.localBinding(cell.b)); }
        }
    }
    var prefix: u32[>..<] = [];
    for node, index in m.nodes {
        let id = index as! u32;
        prefix.clear();
        match node.tag {
            closure => {
                let info = m.closure(id);
                if !takesOver(m, info.function_type) && !takesOver(m, node.ty) { define(self_, info.parameter.binding, Origin.parameter, 0); }
                if m.node(info.body).tag == core::Tag.closure { self_.outer.insert(info.body, id); }
            },
            bind => {
                define(self_, node.a, Origin.node, node.b);
                // An operation gives the handler's own variable a new value.
                if node.c >= 2 && self_.cells.contains(node.c - 2) {
                    define(self_, node.c - 2, Origin.binding, node.a);
                    self_.sources[self_.sources.len - 1].earlier = true;
                }
            },
            // The step takes the accumulator and then the item.
            apply => {
                let inner = m.node(node.a);
                if inner.tag == core::Tag.apply && uniq::isProducer(m, m.typeOf(inner.a)) { defineItem(self_, m, inner.a, inner.b); }
                if inner.tag != core::Tag.apply || m.node(inner.a).tag != core::Tag.reference { continue; }
                let step = m.localBinding(inner.a);
                if step == 0 || m.binding(step).kind != iface::Kind.parameter { continue; }
                let first = exitFor(self_.yields, step);
                if first != 0 { self_.next_yields.insert(id, first); }
                self_.yields.insert(step, id);
            },
            call => {
                // `for row in items_of box` is one call: `items_of box step state`.
                let arguments = m.call(id).arguments;
                if arguments.len >= 2 && uniq::isProducer(m, uniq::typeAfter(m, m.call(id).callee_type, arguments.len - 2)) { defineItem(self_, m, id, arguments[arguments.len - 2]); }
            },
            pattern_bind => { definePattern(self_, m, node.a, node.b, prefix, 0); },
            return_ => {
                let first .= self_.results.get(node.b);
                if first { let earlier: u32 = first; self_.next_results.insert(id, earlier); }
                self_.results.insert(node.b, id);
            },
            // `self` in `r.items := self.push 1` is a part of `r`.
            update => {
                let info = m.updateInfo(id);
                updateKeys(self_, m, id, prefix);
                define(self_, info.self_binding, Origin.node, info.root, prefix[..]);
            },
            match_ => {
                let inputs = m.matchInputs(id);
                for arm in m.matchArms(id) {
                    for row in m.armRows(arm) {
                        for pattern, at in m.rowPatterns(row) { if at < inputs.len { definePattern(self_, m, pattern, inputs[at], prefix, 0); } }
                    }
                }
            },
            loop_ => {
                let info = m.loopInfo(id);
                if info.kind == core::LoopKind.array {
                    prefix.push(stepKey(element, 0));
                    definePattern(self_, m, info.pattern, info.first, prefix, 0);
                }
                // `for x := in rows` writes the last value of each name back.
                if info.kind == core::LoopKind.update_ && info.end != 0 {
                    prefix.push(stepKey(element, 0));
                    definePattern(self_, m, info.pattern, info.first, prefix, 0);
                    let carry = m.loopCarries(id)[0];
                    for value in m.children(info.end) {
                        for name in [carry.iteration, carry.outgoing] {
                            define(self_, name, Origin.node, value);
                            self_.sources[self_.sources.len - 1].inside = true;
                        }
                    }
                }
            },
            // `break` and `continue` pass on the current values of the loop.
            break_ => {
                if m.node(node.a).tag != core::Tag.loop_ { continue; }
                let carries = m.loopCarries(node.a);
                for value, at in m.children(id) {
                    if at >= carries.len { break; }
                    define(self_, if node.op == core::Op.continue_ { carries[at].iteration } else { carries[at].outgoing }, Origin.node, value);
                }
            },
            _ => {},
        }
    }
    for merge in m.merges {
        define(self_, merge.result, Origin.binding, merge.then_binding);
        placeSource(self_, merge.node, 1);
        define(self_, merge.result, Origin.binding, merge.else_binding);
        placeSource(self_, merge.node, 2);
    }
    for node, index in m.nodes {
        if node.tag != core::Tag.loop_ { continue; }
        let id = index as! u32;
        for carry in m.loopCarries(id) {
            define(self_, carry.iteration, Origin.binding, carry.incoming);
            placeSource(self_, id, 3);
            define(self_, carry.iteration, Origin.binding, carry.backedge);
            self_.sources[self_.sources.len - 1].earlier = true;
            placeSource(self_, id, 1);
            define(self_, carry.outgoing, Origin.binding, carry.iteration);
            placeSource(self_, id, 1);
            // A loop over a range can leave this one out of `iteration`.
            define(self_, carry.outgoing, Origin.binding, carry.backedge);
            self_.sources[self_.sources.len - 1].earlier = true;
            placeSource(self_, id, 1);
        }
    }
}
enum Selection { field, method, unknown }
fn hasField(m: const Module&, ty: u32, name: u32) -> bool {
    let shape = m.types.node(ty);
    if shape.tag != types::Tag.record { return false; }
    for index in 0..shape.b { if m.types.recordField(shape, index as! u32).name == name { return true; } }
    return false;
}
// What member `id` is, as far as this module knows the type of its receiver.
fn selected(m: const Module&, id: u32) -> Selection {
    // A field that is known here can still carry a signature.
    if m.dispatchSignature(id) == 0 || m.projectionVariants(m.node(id).b).len != 0 { return Selection.field; }
    let name = m.projection(m.node(id).b).field;
    let receiver = storage::unwrapShared(m.types, uniq::unwrapUsage(m, m.typeOf(m.node(id).a)));
    if hasField(m, receiver, name) { return Selection.field; }
    let identity, known = uniq::receiverIdentity(m, receiver);
    if !known { return Selection.unknown; }
    for nominal, index in m.nominals {
        if nominal.identity != identity || nominal.constructors.len != 1 { continue; }
        let payload = m.constructor(m.nominalConstructors(index as! u32)[0]).payload;
        if payload != 0 && hasField(m, payload, name) { return Selection.field; }
    }
    return Selection.method;
}
fn lists(self_: const Pass&, conditions: u32, member: u32) -> bool {
    var at = conditions;
    while at != 0 { if self_.steps[at].key == member { return true; } at = self_.steps[at].next; }
    return false;
}
// Intern each condition as its own short path. Calls need the argument
// as well as the callee. Only that input can carry this particular loan.
fn condition(self_: Pass&, conditions: u32, node: u32, argument: u32 = 0) -> u32 {
    let test = prepend(self_, node, prepend(self_, argument, 0));
    if lists(self_, conditions, test) { return conditions; }
    return prepend(self_, test, conditions);
}
fn ask(self_: Pass&, origin: Origin, target: u32, path: u32, conditions: u32) {
    if target == 0 { return; }
    if self_.member != 0 {
        askState(self_, Query { origin: origin, target: target, path: if path == too_deep { prepend(self_, contained, 0) } else { path }, conditions: 0 }, conditions);
        return;
    }
    if path == too_deep || conditions == too_deep { self_.exhausted = true; return; }
    let query = Query { origin, target, path, conditions };
    let earlier .= self_.asked.get(query);
    if earlier { let search: u32 = earlier; if (search == finished && self_.closure == 0) || search == self_.search { return; } }
    self_.asked.insert(query, self_.search);
    self_.visited.push(query);
    self_.pending.push(query);
}
// The state of `query` follows from the current one if every test in
// `conditions` preserves the loan.
//
// Too deep a part counts as any part, and so does one more part of a value
// that is asked for many. A loop that walks a tree along two fields would
// otherwise ask for every way down.
fn askState(self_: Pass&, asked: Query, conditions: u32) {
    if conditions == too_deep { self_.exhausted = true; return; }
    var query = asked;
    if !self_.states.get(query) {
        let value = Query { origin: query.origin, target: query.target, path: 0, conditions: 0 };
        var parts: u32 = 0;
        let earlier .= self_.parts.get(value);
        if earlier { parts = earlier; }
        if parts >= part_limit || self_.state_count > state_limit / 2 { query.path = prepend(self_, contained, 0); }
        else { self_.parts.insert(value, parts + 1); }
    }
    let known .= self_.states.get(query);
    if known { let state: u32 = known; addEdge(self_, state, conditions); return; }
    let state = newState(self_);
    self_.states.insert(query, state);
    self_.pending.push(query);
    addEdge(self_, state, conditions);
}
fn newState(self_: Pass&) -> u32 { self_.state_count += 1; return self_.state_count - 1; }
fn addEdge(self_: Pass&, to: u32, conditions: u32) {
    var from = self_.state;
    var at = conditions;
    while at != 0 {
        let test = self_.steps[at].key;
        at = self_.steps[at].next;
        let next = if at == 0 { to } else { newState(self_) };
        self_.edges.push(core::LoanEdge { from: from, to: next, test: self_.steps[test].key, argument: self_.steps[self_.steps[test].next].key });
        from = next;
    }
    if conditions == 0 { self_.edges.push(core::LoanEdge { from: from, to: to, .. }); }
}
fn askUpdated(self_: Pass&, m: const Module&, id: u32, path: u32, conditions: u32) {
    let info = m.updateInfo(id);
    var keys: u32[>..<] = [];
    updateKeys(self_, m, id, keys);
    if self_.twice { askReplaced(self_, m, id, info.root, info.value, keys[..], path, conditions); return; }
    var rest = path;
    for key in keys {
        // A pattern names the constructor, an update goes straight to the field.
        while rest != 0 && stepPart(self_.steps[rest].key) == payload_of { rest = self_.steps[rest].next; }
        if self_.follow && rest != 0 && self_.steps[rest].key == contained {
            ask(self_, Origin.node, info.root, path, conditions);
            ask(self_, Origin.node, info.value, rest, partConditions(self_, m, id, info.value, conditions));
            return;
        }
        if rest == 0 || self_.steps[rest].key != key { ask(self_, Origin.node, info.root, path, conditions); return; }
        // This may be another element than the one that changed.
        if stepPart(key) == element { ask(self_, Origin.node, info.root, path, conditions); }
        rest = self_.steps[rest].next;
    }
    ask(self_, Origin.node, info.value, rest, conditions);
}
// The same while `twice`: the new value has nothing left of the part of the
// old one that it replaces.
fn askReplaced(self_: Pass&, m: const Module&, id: u32, root: u32, value: u32, keys: const u32[:], path: u32, conditions: u32) {
    var rest = path;
    for key, depth in keys {
        while rest != 0 && stepPart(self_.steps[rest].key) == payload_of && self_.steps[rest].key < missing { rest = self_.steps[rest].next; }
        var old = path;
        if isWhole(self_, rest) {
            if lacks(self_, rest, key) { ask(self_, Origin.node, root, path, conditions); return; }
            old = without(self_, rest, key);
            var at = depth;
            while at > 0 { at -= 1; old = prepend(self_, keys[at], old); }
            ask(self_, Origin.node, root, old, conditions);
            rest = prepend(self_, contained, 0);
            continue;
        }
        if rest == 0 { ask(self_, Origin.node, root, path, conditions); return; }
        let step = self_.steps[rest].key;
        if step != key && (stepPart(step) != element || stepPart(key) != element) { ask(self_, Origin.node, root, path, conditions); return; }
        // This may be another element than the one that changed.
        if step != key || key == stepKey(element, 0) { ask(self_, Origin.node, root, path, conditions); }
        rest = self_.steps[rest].next;
    }
    ask(self_, Origin.node, value, rest, partConditions(self_, m, id, value, conditions));
}
// replace_at returns (updated array, old element). The new element
// only enters the first part, and the old one only the second.
fn askExchanged(self_: Pass&, m: const Module&, id: u32, path: u32, conditions: u32) {
    if path == 0 { return; }
    let inputs = m.children(id);
    let slot = elementKey(self_, m, inputs[1]);
    let array_part = stepKey(position, 0);
    let item_part = stepKey(position, 1);
    let step = self_.steps[path];
    var part = step.next;
    let both = isWhole(self_, path);
    if both { part = prepend(self_, contained, 0); }
    if step.key == array_part || (both && !lacks(self_, path, array_part)) {
        askReplaced(self_, m, id, inputs[0], inputs[2], [slot], part, conditions);
    }
    if step.key == item_part || (both && !lacks(self_, path, item_part)) {
        ask(self_, Origin.node, inputs[0], prepend(self_, slot, part), conditions);
    }
}
fn declaration(self_: Pass&, m: const Module&, target: core::BindingRef) -> u32 {
    if target.unit == 0 || target.unit == m.unit {
        if target.binding >= m.bindings.len { return 0; }
        return target.binding;
    }
    if self_.declarations.count == 0 {
        for b, i in m.bindings { if b.target.unit != 0 { self_.declarations.insert(b.target, i as! u32); } }
    }
    let found .= self_.declarations.get(target);
    if found { return found; }
    return 0;
}
// A resolved consuming method already checked the move. Following
// its receiver again would repeatedly walk the loop behind every push.
fn consumesReceiver(self_: Pass&, m: const Module&, head: u32) -> bool {
    if takesOver(m, m.dispatchSignature(head)) { return true; }
    let binding = methodOf(self_, m, head);
    return binding != 0 && (uniq::readerOwnMask(m, binding) & 1) != 0;
}
// The function that member `head` is, if this module knows it, or 0.
fn methodOf(self_: Pass&, m: const Module&, head: u32) -> u32 {
    let p = m.node(head);
    let source = uniq::unwrapUsage(m, m.typeOf(p.a));
    let identity, known = uniq::receiverIdentity(m, source);
    if !known || selected(m, head) != Selection.method { return 0; }
    let name = m.projection(p.b).field;
    for method in m.associated { if method.member == name && method.identity == identity { return declaration(self_, m, method.target); } }
    return 0;
}
// A returned value may come from any part of the argument. This one
// wildcard subsumes all later steps, including on a loop backedge.
let contained: u32 = 0xfffffffe;
fn askArgument(self_: Pass&, m: const Module&, id: u32, binding: u32, index: i64, child: u32, path: u32, conditions: u32) {
    // What an input that the callee takes over holds can be in the result.
    // A callback cannot lend the others: that is refused where it is made.
    if self_.twice && m.binding(binding).kind == iface::Kind.parameter {
        if index >= 32 || (uniq::typeTaking(m, m.binding(binding).ty) >> (index as! u32)) & 1 == 0 { return; }
        ask(self_, Origin.node, child, prepend(self_, contained, 0), condition(self_, conditions, id, child));
        return;
    }
    if self_.follow && m.binding(binding).kind != iface::Kind.parameter && index < 32 && (uniq::readerOwnMask(m, binding) >> (index as! u32)) & 1 != 0 {
        ask(self_, Origin.node, child, prepend(self_, contained, 0), condition(self_, conditions, id, child));
        return;
    }
    // Who calls a closure knows what the producers that it is given lend.
    if self_.follow && (self_.twice || self_.member != no_binding) && m.types.node(m.typeOf(child)).tag == types::Tag.function { askCallback(self_, m, id, child, conditions); }
    // A read-only input or deep copy keeps no writable element of
    // this argument. Views still participate in the ordinary loan check.
    if self_.twice && index < 32 && (m.binding(binding).capability_parameters.unstored_inputs >> (index as! u32)) & 1 != 0 { return; }
    if self_.member != 0 && binding == self_.member { return; }
    // A declared array result owns its outer storage. An indexed
    // write to that array need not own the elements it replaces.
    if path == 0 && m.binding(binding).capability_parameters.owned_results &&
        storage::isArray(m.types, uniq::finalType(m, m.binding(binding).scheme.root)) { return; }
    if uniq::borrowedResult(m, binding, index) {
        // The result of a trait's member belongs to its caller. The backend
        // knows whether this is one.
        let tests = if self_.closure != 0 { condition(self_, conditions, id, child) } else { conditions };
        ask(self_, Origin.node, child, prepend(self_, contained, 0), tests);
    } else if uniq::inferredReader(m, binding, index) {
        ask(self_, Origin.node, child, prepend(self_, contained, 0), condition(self_, conditions, id, child));
    }
}
// A part of a collection or a record that has a type variable can be a number
// at the caller. The backend asks for the type of `child` there.
fn partConditions(self_: Pass&, m: const Module&, id: u32, child: u32, conditions: u32) -> u32 {
    if self_.closure == 0 || !uniq::borrowVariable(m, m.typeOf(child)) { return conditions; }
    return condition(self_, conditions, id, child);
}
// The closure that `id` is or names.
fn closureOf(m: const Module&, id: u32) -> u32 {
    var at = id;
    for _ in 0..8 {
        let tag = m.node(at).tag;
        if tag == core::Tag.closure { return at; }
        if tag != core::Tag.reference { return 0; }
        let binding = m.localBinding(at);
        if binding == 0 || m.binding(binding).initializer == 0 { return 0; }
        at = m.binding(binding).initializer;
    }
    return 0;
}
// A collection that is made from a producer holds what the producer yields.
// What a callback returns can end up in the result too.
recursive fn askCallback(self_: Pass&, m: const Module&, id: u32, child: u32, conditions: u32, depth: u32 = 0) {
    if depth > 16 { self_.exhausted = true; return; }
    let callback = closureOf(m, child);
    if callback != 0 && m.node(callback).b == 0 {
        let result = closureResult(m, callback);
        ask(self_, Origin.node, result, prepend(self_, contained, 0), partConditions(self_, m, id, result, conditions));
        return;
    }
    if callback != 0 {
        var at = exitFor(self_.yields, m.closure(callback).parameter.binding);
        while at != 0 {
            let item = m.node(at).b;
            ask(self_, Origin.node, item, prepend(self_, contained, 0), partConditions(self_, m, at, item, conditions));
            at = exitFor(self_.next_yields, at);
        }
        return;
    }
    // `iter.from_array rows` or `items_of box`: only the types say what it
    // yields, so every input counts.
    if !uniq::isProducer(m, m.typeOf(child)) {
        // `hold x` can give `x` each time that it is called.
        if self_.twice { ask(self_, Origin.node, child, prepend(self_, contained, 0), condition(self_, conditions, id)); }
        return;
    }
    var made = child;
    for _ in 0..8 {
        if m.node(made).tag != core::Tag.reference { break; }
        let binding = m.localBinding(made);
        if binding == 0 || m.binding(binding).initializer == 0 { return; }
        made = m.binding(binding).initializer;
    }
    let tests = condition(self_, conditions, id, child);
    if m.node(made).tag == core::Tag.call {
        for input in m.call(made).arguments { askInput(self_, m, made, input, tests, depth + 1); }
        return;
    }
    while m.node(made).tag == core::Tag.apply {
        askInput(self_, m, made, m.node(made).b, tests, depth + 1);
        made = m.node(made).a;
    }
    if m.node(made).tag == core::Tag.project { ask(self_, Origin.node, m.node(made).a, prepend(self_, contained, 0), tests); }
}
// Asks on for the values that `stream` of `defineItem` can yield.
fn askStream(self_: Pass&, m: const Module&, stream: u32) {
    if m.node(stream).tag != core::Tag.call || uniq::isProducer(m, m.typeOf(stream)) { askCallback(self_, m, stream, stream, 0); return; }
    let binding = declaration(self_, m, m.call(stream).target);
    let initializer = m.binding(binding).initializer;
    if initializer != 0 { askCallback(self_, m, initializer, initializer, 0); }
    let inputs = m.call(stream).arguments;
    for input in inputs[..inputs.len - 2] { askInput(self_, m, stream, input, 0, 1); }
}
recursive fn askInput(self_: Pass&, m: const Module&, id: u32, input: u32, conditions: u32, depth: u32) {
    if m.types.node(m.typeOf(input)).tag == types::Tag.function { askCallback(self_, m, id, input, conditions, depth); }
    else { ask(self_, Origin.node, input, prepend(self_, contained, 0), conditions); }
}
// A zero-payload constructor such as $Nothing has no storage to
// share, even when the element type has other variants with a payload.
fn repeatedFill(m: const Module&, id: u32) -> bool {
    if m.node(id).tag != core::Tag.array_op || m.arrayOperation(id) != core::ArrayOp.fill { return false; }
    let seed = m.node(m.children(id)[1]);
    return seed.tag != core::Tag.construct || seed.b != 0;
}
// Any other operation can take over elements of its operands.
fn askOperands(self_: Pass&, m: const Module&, id: u32, path: u32, conditions: u32) {
    if !self_.follow || path == 0 { return; }
    // `@array.fill 3 row` puts one row in three places.
    if self_.twice && repeatedFill(m, id) {
        self_.edges.push(core::LoanEdge { from: self_.state, to: self_.state, test: 0, argument: m.children(id)[1] });
    }
    for child in m.children(id) {
        let callback = closureOf(m, child);
        // `@array.generate 3 (hold x)`
        if self_.twice && callback == 0 && m.types.node(m.typeOf(child)).tag == types::Tag.function { askCallback(self_, m, id, child, conditions); continue; }
        let part = if callback != 0 { closureResult(m, callback) } else { child };
        ask(self_, Origin.node, part, prepend(self_, contained, 0), condition(self_, conditions, id, part));
    }
}
// A comprehension owns its accumulator. Its elements can still be borrowed.
fn askPush(self_: Pass&, m: const Module&, id: u32, path: u32, conditions: u32) {
    if path == 0 { return; }
    let step = self_.steps[path];
    if stepPart(step.key) != element && step.key != contained { return; }
    let children = m.children(id);
    // Only elements stay shared, also when `#[...values, item]` copies `values`.
    let earlier = if self_.closure != 0 && step.key == contained { condition(self_, conditions, id, children[0]) } else { conditions };
    ask(self_, Origin.node, children[0], path, earlier);
    var part = step.next;
    if step.key == contained { part = path; }
    ask(self_, Origin.node, children[1], part, partConditions(self_, m, id, children[1], conditions));
}
fn shares(self_: Pass&, m: const Module&, ty: u32) -> bool {
    if ty == 0 || ty >= self_.kinds.len { return true; }
    if self_.kinds[ty] == 0 { self_.kinds[ty] = if uniq::sharesArray(m, ty) { 2 } else { 1 }; }
    return self_.kinds[ty] != 1;
}
fn readsPart(m: const Module&, id: u32) -> bool {
    let n = m.node(id);
    if n.tag == core::Tag.array_op { return m.arrayOperation(id) == core::ArrayOp.get; }
    if n.tag != core::Tag.storage { return false; }
    let op, error = ops::opFromCode(n.c);
    return error == Error.none && op == ops::Op.read;
}
// The step to component `at` of a tuple or a record.
fn componentKey(m: const Module&, id: u32, at: i64) -> u32 {
    let n = m.node(id);
    let shape = m.types.node(n.ty);
    if n.tag == core::Tag.product || shape.tag != types::Tag.record { return stepKey(position, at as! u32); }
    return stepKey(field, m.types.recordField(shape, m.extra[n.c + at]).name);
}
// After `let f = hold x` each call of `f` can give `x`. A closure that is
// written there is followed by its result.
fn askHeld(self_: Pass&, m: const Module&, id: u32, binding: u32, conditions: u32) {
    if !self_.twice || binding >= self_.first_sources.len { return; }
    var at = self_.first_sources[binding];
    while at != 0 {
        let source = self_.sources[at];
        at = source.next;
        if source.origin == Origin.node && m.node(source.target).tag != core::Tag.closure && m.types.node(m.typeOf(source.target)).tag == types::Tag.function {
            ask(self_, Origin.node, source.target, prepend(self_, contained, 0), condition(self_, conditions, id));
        }
    }
}
// The call that `id`, or a part of it, is given to.
fn callOf(self_: Pass&, m: const Module&, id: u32) -> u32 {
    var at = id;
    var up = parentOf(self_, m, at);
    while (m.node(up).tag == core::Tag.project && selected(m, up) == Selection.field) || readsPart(m, up) { at = up; up = parentOf(self_, m, at); }
    if m.node(up).tag != core::Tag.apply && m.node(up).tag != core::Tag.project { return if m.node(up).tag == core::Tag.call { up } else { 0 as u32 }; }
    // The whole of `f x y`.
    at = parentOf(self_, m, up);
    while m.node(at).tag == core::Tag.apply && m.node(at).a == up { up = at; at = parentOf(self_, m, up); }
    return up;
}
// Asks on for the values that the part `path` of node `id` may come from.
recursive fn askNode(self_: Pass&, m: const Module&, id: u32, path: u32, conditions: u32) {
    let n = m.node(id);
    // A scalar used to build a row cannot lend it storage.
    if n.ty != 0 && n.ty <= types::never { return; }
    if (self_.twice || self_.member != no_binding) && !shares(self_, m, n.ty) { return; }
    if self_.twice && self_.lent.get(id) { self_.edges.push(core::LoanEdge { from: self_.state, to: self_.state, test: callOf(self_, m, id), argument: id }); }
    let step = self_.steps[path];
    if isWhole(self_, path) {
        if n.tag == core::Tag.array || n.tag == core::Tag.record || n.tag == core::Tag.product {
            for child, at in m.children(id) {
                if step.key != contained && n.tag != core::Tag.array && lacks(self_, path, componentKey(m, id, at)) { continue; }
                ask(self_, Origin.node, child, prepend(self_, contained, 0), partConditions(self_, m, id, child, conditions));
            }
            return;
        }
        if n.tag == core::Tag.construct { ask(self_, Origin.node, n.b, path, conditions); return; }
        // Any other value is made from the whole of its inputs.
        let passes = n.tag == core::Tag.reference || n.tag == core::Tag.project || n.tag == core::Tag.return_ || n.tag == core::Tag.update ||
            n.tag == core::Tag.if_value || n.tag == core::Tag.match_ || n.tag == core::Tag.block_ || readsPart(m, id) ||
            (n.tag == core::Tag.storage && n.c == ops::opCode(ops::Op.replace_at));
        if step.key != contained && !passes { askNode(self_, m, id, prepend(self_, contained, 0), conditions); return; }
    }
    match n.tag {
        reference => {
            if self_.twice {
                if n.borrow == core::read_lent { self_.edges.push(core::LoanEdge { from: self_.state, to: self_.state, test: callOf(self_, m, id), argument: id }); }
                if (n.borrow == core::read_repeatedly || n.borrow == core::read_again) && reaches(self_, m, id, Read { binding: m.localBinding(id), node: id, path: path, state: self_.state }) { self_.edges.push(core::LoanEdge { from: self_.state, to: self_.state, test: 0, argument: id }); }
                self_.reads.push(Read { binding: m.localBinding(id), node: id, path: path, state: self_.state });
            }
            ask(self_, Origin.binding, m.localBinding(id), path, conditions);
        },
        project => {
            let selection = selected(m, id);
            var needed = conditions;
            if selection != Selection.field {
                let taken = self_.follow && consumesReceiver(self_, m, id);
                needed = condition(self_, conditions, id, if taken { n.a } else { 0 });
            }
            var part = prepend(self_, contained, 0);
            if selection != Selection.method { part = prepend(self_, projectionKey(m, n.b), path); }
            ask(self_, Origin.node, n.a, part, needed);
        },
        apply => {
            var head = n.a;
            var count: i64 = 1;
            while m.node(head).tag == core::Tag.apply { head = m.node(head).a; count += 1; }
            if m.node(head).tag == core::Tag.project {
                if consumesReceiver(self_, m, head) {
                    // What the receiver holds can still be in the result.
                    if self_.follow {
                        let receiver = m.node(head).a;
                        ask(self_, Origin.node, receiver, prepend(self_, contained, 0), condition(self_, conditions, id, receiver));
                    }
                } else {
                    let needed = condition(self_, conditions, id);
                    ask(self_, Origin.node, m.node(head).a, prepend(self_, contained, 0), needed);
                }
                // A method can return one of its other arguments too.
                let method = methodOf(self_, m, head);
                var at = id;
                while at != head {
                    let child = m.node(at).b;
                    let index = count;
                    count -= 1;
                    if self_.twice && method != 0 && index < 32 && m.types.node(m.typeOf(child)).tag != types::Tag.function &&
                        (m.binding(method).capability_parameters.unstored_inputs >> (index as! u32)) & 1 != 0 {
                        at = m.node(at).a;
                        continue;
                    }
                    if m.typeOf(child) > types::never && m.types.node(m.typeOf(child)).tag != types::Tag.function {
                        ask(self_, Origin.node, child, prepend(self_, contained, 0), condition(self_, conditions, id, child));
                    } else if self_.twice && m.types.node(m.typeOf(child)).tag == types::Tag.function { askCallback(self_, m, id, child, conditions); }
                    at = m.node(at).a;
                }
            } else if m.node(head).tag == core::Tag.reference {
                let binding = declaration(self_, m, m.reference(head));
                if binding == 0 { return; }
                askHeld(self_, m, id, binding, conditions);
                var at = id;
                while count > 0 {
                    count -= 1;
                    askArgument(self_, m, id, binding, count, m.node(at).b, path, conditions);
                    at = m.node(at).a;
                }
            } else if self_.twice {
                // `for row in [x | _ <- 0..3]` calls the stream where it is
                // written. What its step returns ends up in the result.
                var at = id;
                while at != head {
                    askInput(self_, m, id, m.node(at).b, conditions, 0);
                    at = m.node(at).a;
                }
                if m.node(head).tag == core::Tag.closure && m.node(head).b == 0 { askCallback(self_, m, id, head, conditions); }
            }
        },
        call => {
            let call = m.call(id);
            let binding = declaration(self_, m, call.target);
            if binding == 0 { return; }
            askHeld(self_, m, id, binding, conditions);
            for child, i in call.arguments { askArgument(self_, m, id, binding, i, child, path, conditions); }
        },
        // An operator can return one of its operands.
        associated => {
            for child in [n.a, n.b] {
                if child != 0 && m.types.node(m.typeOf(child)).tag != types::Tag.function { ask(self_, Origin.node, child, prepend(self_, contained, 0), condition(self_, conditions, id, child)); }
            }
        },
        storage => {
            let op, err = ops::opFromCode(n.c);
            if err != Error.none { return; }
            match op {
                read => { ask(self_, Origin.node, m.children(id)[0], prepend(self_, elementKey(self_, m, m.children(id)[1]), path), conditions); },
                // Row 0 of `rows[2..]` is another row of `rows`.
                view, full_view, suffix_view => { if self_.twice { ask(self_, Origin.node, m.children(id)[0], otherRound(self_, path), conditions); } },
                swap => { ask(self_, Origin.node, m.children(id)[0], otherRound(self_, path), conditions); },
                replace_at => { askExchanged(self_, m, id, path, conditions); },
                push, push_front, push_sized => { askPush(self_, m, id, path, conditions); },
                extend => {
                    if self_.twice { ask(self_, Origin.node, m.children(id)[0], path, conditions); }
                    else { askOperands(self_, m, id, path, conditions); }
                },
                insert, split, concat, slice, reverse, repeat, reserve, truncate, unzip, map_tuple => { askOperands(self_, m, id, path, conditions); },
                zip => {
                    if path == 0 { return; }
                    // Field k of a zipped row is an element of input k.
                    let sources = m.children(id)[0];
                    let column = self_.steps[step.next];
                    if stepPart(step.key) == element && step.next != 0 && stepPart(column.key) == position {
                        let item = prepend(self_, step.key, column.next);
                        ask(self_, Origin.node, sources, prepend(self_, column.key, item), conditions);
                    } else {
                        ask(self_, Origin.node, sources, prepend(self_, contained, 0), conditions);
                    }
                },
                _ => {},
            }
        },
        array_op => {
            match m.arrayOperation(id) {
                get => { ask(self_, Origin.node, m.children(id)[0], prepend(self_, elementKey(self_, m, m.children(id)[1]), path), conditions); },
                append, prepend => { askPush(self_, m, id, path, conditions); },
                set, fill, generate, identity, concat, slice, flatten => { askOperands(self_, m, id, path, conditions); },
                _ => {},
            }
        },
        array => { if path != 0 && stepPart(step.key) == element { for value in m.children(id) { ask(self_, Origin.node, value, step.next, conditions); } } },
        product => {
            if path == 0 || stepPart(step.key) != position { return; }
            let values = m.children(id);
            if step.key / 4 < values.len { ask(self_, Origin.node, values[step.key / 4], step.next, conditions); }
        },
        record => {
            let shape = m.types.node(m.typeOf(id));
            let values = m.children(id);
            if path == 0 || shape.tag != types::Tag.record || values.len != shape.b { return; }
            // The values are in source order, the type sorts its conditions.
            let destinations = m.extra[n.c..n.c + n.b];
            for value, index in values {
                if stepKey(field, m.types.recordField(shape, destinations[index]).name) == step.key { ask(self_, Origin.node, value, step.next, conditions); }
            }
        },
        construct => {
            if path == 0 { return; }
            // `c.items` reads the payload of a type with one constructor.
            if stepPart(step.key) == field { ask(self_, Origin.node, n.b, path, conditions); } else if step.key == stepKey(payload_of, n.a) { ask(self_, Origin.node, n.b, step.next, conditions); }
        },
        return_, with_handle => { ask(self_, Origin.node, n.a, path, conditions); },
        update => { askUpdated(self_, m, id, path, conditions); },
        if_value => { ask(self_, Origin.node, n.b, path, conditions); ask(self_, Origin.node, n.c, path, conditions); },
        match_ => { for arm in m.matchArms(id) { ask(self_, Origin.node, arm.body, path, conditions); } },
        block_ => {
            var exit = exitFor(self_.results, id);
            while exit != 0 {
                ask(self_, Origin.node, m.node(exit).a, path, conditions);
                exit = exitFor(self_.next_results, exit);
            }
        },
        _ => {},
    }
}
// Whether every member in `conditions` is also in `others`.
fn within(self_: const Pass&, conditions: u32, others: u32) -> bool {
    var at = conditions;
    while at != 0 { if !lists(self_, others, self_.steps[at].key) { return false; } at = self_.steps[at].next; }
    return true;
}
fn addAlternative(self_: Pass&, conditions: u32) {
    var kept: u32[>..<] = [];
    for earlier in self_.alternatives {
        if within(self_, earlier, conditions) { return; }
        if !within(self_, conditions, earlier) { kept.push(earlier); }
    }
    if kept.len >= alternative_limit { self_.exhausted = true; return; }
    kept.push(conditions);
    self_.alternatives.clear();
    self_.alternatives.append(kept[..]);
}
fn numbered(key: u32) -> bool { return key != stepKey(element, 0) && (key / 4) % 2 == 0; }
// Two names can address the same element. Use the same comparison
// proof as an indexed write, within one branch and one iteration.
fn distinctElements(self_: Pass&, m: const Module&, left: u32, right: u32, a: u32, b: u32) -> bool {
    if left == stepKey(element, 0) || right == stepKey(element, 0) { return false; }
    let i = readIndex(self_, m, a);
    let j = readIndex(self_, m, b);
    if i == 0 || j == 0 || elementKey(self_, m, i) != left || elementKey(self_, m, j) != right { return false; }
    var at = a;
    for _ in 0..32 {
        let up = parentOf(self_, m, at);
        if up == 0 { return false; }
        let n = m.node(up);
        if n.tag == core::Tag.loop_ || n.tag == core::Tag.closure { return false; }
        if n.tag == core::Tag.if_stmt || n.tag == core::Tag.if_value {
            let branch = branchWith(m, up, at);
            if branch != 0 && uniq::separates(m, n.a, branch == 1, i, j, 0, false, 0, self_.cells[..]) {
                var other = b;
                for _ in 0..32 {
                    if other == at { return true; }
                    if other == 0 || m.node(other).tag == core::Tag.loop_ || m.node(other).tag == core::Tag.closure { return false; }
                    other = parentOf(self_, m, other);
                }
                return false;
            }
        }
        at = up;
    }
    return false;
}
// Whether parts `left` and `right` of one value have a part in common.
fn overlap(self_: Pass&, m: const Module&, first: Read, second: Read) -> bool {
    let left = first.path;
    let right = second.path;
    var a = left;
    var b = right;
    while a != 0 && b != 0 {
        let x = self_.steps[a].key;
        let y = self_.steps[b].key;
        // `c.items` reads the payload of a type with one constructor.
        if x < missing && stepPart(x) == payload_of && (y >= missing || stepPart(y) == field) { a = self_.steps[a].next; continue; }
        if y < missing && stepPart(y) == payload_of && (x >= missing || stepPart(x) == field) { b = self_.steps[b].next; continue; }
        if x >= missing { return y >= missing || !lacks(self_, a, y); }
        if y >= missing { return !lacks(self_, b, x); }
        if x != y && (stepPart(x) != element || stepPart(y) != element || (numbered(x) && numbered(y)) || distinctElements(self_, m, x, y, first.node, second.node)) { return false; }
        a = self_.steps[a].next;
        b = self_.steps[b].next;
    }
    return true;
}
recursive fn makePattern(self_: Pass&, m: const Module&, pattern: u32, maker: u32, depth: i64) {
    if pattern == 0 || pattern >= m.patterns.len || depth > 64 { return; }
    let shape = m.pattern(pattern);
    match shape.tag {
        bind => { if shape.a < self_.makers.len { self_.makers[shape.a] = maker; } },
        product, collection => { for child in m.patternChildren(pattern) { makePattern(self_, m, child, maker, depth + 1); } },
        constructor, record_payload => { makePattern(self_, m, shape.b, maker, depth + 1); },
        _ => {},
    }
}
fn makeNames(self_: Pass&, m: const Module&, id: u32) {
    let n = m.node(id);
    match n.tag {
        bind => { if n.a < self_.makers.len { self_.makers[n.a] = id; } },
        pattern_bind => { makePattern(self_, m, n.a, id, 0); },
        closure => { let name = m.closure(id).parameter.binding; if name < self_.makers.len { self_.makers[name] = id; } },
        loop_ => {
            makePattern(self_, m, m.loopInfo(id).pattern, id, 0);
            for carry in m.loopCarries(id) { for name in [carry.iteration, carry.outgoing] { if name < self_.makers.len { self_.makers[name] = id; } } }
        },
        match_ => { for arm in m.matchArms(id) { for row in m.armRows(arm) { for pattern in m.rowPatterns(row) { makePattern(self_, m, pattern, id, 0); } } } },
        update => { let name = m.updateInfo(id).self_binding; if name < self_.makers.len { self_.makers[name] = id; } },
        _ => {},
    }
    if n.tag != core::Tag.loop_ { for merge in m.branchMerges(id) { if merge.result < self_.makers.len { self_.makers[merge.result] = id; } } }
}
// Where the function goes on after a loop over a stream that `exit`, a call of
// `stop_with`, ends: the value of `$Just x => return x` for this slot, or 0.
fn afterLoop(self_: Pass&, m: const Module&, exit: u32, slot: i64) -> u32 {
    var at = exit;
    while at != 0 && m.node(at).tag != core::Tag.closure { at = parentOf(self_, m, at); }
    // `source.drive (item -> state -> …) state`
    while at != 0 && (m.node(at).tag == core::Tag.closure || m.node(at).tag == core::Tag.apply) { at = parentOf(self_, m, at); }
    if m.node(at).tag != core::Tag.bind { return 0; }
    let result = m.node(at).a;
    let suite = parentOf(self_, m, at);
    if m.node(suite).tag != core::Tag.suite { return 0; }
    var part: u32 = 0;
    for child in m.children(suite) {
        let n = m.node(child);
        if n.tag == core::Tag.pattern_bind && m.node(n.b).tag == core::Tag.reference && m.localBinding(n.b) == result {
            // `let Step (go_on, (state, returned)) = result`
            if m.pattern(n.a).tag != core::PatternTag.constructor || m.pattern(m.pattern(n.a).b).tag != core::PatternTag.product { return 0; }
            let step = m.patternChildren(m.pattern(n.a).b);
            if step.len != 2 || m.pattern(step[1]).tag != core::PatternTag.product { return 0; }
            let slots = m.patternChildren(step[1]);
            if slot < slots.len && m.pattern(slots[slot]).tag == core::PatternTag.bind { part = m.pattern(slots[slot]).a; }
        }
        if part == 0 || n.tag != core::Tag.match_ { continue; }
        let inputs = m.matchInputs(child);
        if inputs.len != 1 || m.node(inputs[0]).tag != core::Tag.reference || m.localBinding(inputs[0]) != part { continue; }
        for arm in m.matchArms(child) {
            if m.node(arm.body).tag != core::Tag.suite { continue; }
            let body = m.children(arm.body);
            if body.len != 1 || m.node(body[0]).tag != core::Tag.return_ { continue; }
            var value = m.node(body[0]).a;
            if m.node(value).tag == core::Tag.call {
                let state = m.call(value).arguments;
                if state.len != 1 || m.node(state[0]).tag != core::Tag.product { continue; }
                value = 0;
                for item in m.children(state[0]) { if m.node(item).tag == core::Tag.construct && m.node(item).b != 0 { value = m.node(item).b; } }
            }
            if m.node(value).tag == core::Tag.reference && m.localBinding(value) != 0 && self_.makers[m.localBinding(value)] == child { return value; }
        }
    }
    return 0;
}
fn parentOf(self_: Pass&, m: const Module&, id: u32) -> u32 {
    if self_.parents.len == 0 {
        self_.parents.resize(m.nodes.len, 0);
        self_.makers.resize(m.bindings.len, 0);
        // The builder leaves suites behind that share their statements with
        // the one in use. Nothing contains them.
        var inside: u8[>..<] = [];
        inside.resize(m.nodes.len, 0);
        for round in 0..2 {
            var children: u32[>..<] = [];
            for node, index in m.nodes {
                if index == 0 || (round == 1 && node.tag == core::Tag.suite && inside[index] == 0) { continue; }
                children.clear();
                if node.tag == core::Tag.closure { children.push(m.closure(index as! u32).body); }
                else { uniq::appendChildren(children, m, index as! u32); }
                for child in children { if round == 0 { inside[child] = 1; } else { self_.parents[child] = index as! u32; } }
                if round == 1 { makeNames(self_, m, index as! u32); }
            }
        }
        self_.parents[0] = 0;
    }
    return self_.parents[id];
}
// The branch of `id` that has child `at`, or 0.
fn branchWith(m: const Module&, id: u32, at: u32) -> u32 {
    let n = m.node(id);
    if n.tag == core::Tag.if_value || n.tag == core::Tag.if_stmt { return if at == n.b { 1 } else if at == n.c { 2 } else { 0 }; }
    if n.tag == core::Tag.match_ { for arm, index in m.matchArms(id) { if at == arm.body { return (index as! u32) + 1; } } }
    return 0;
}
// Where the function goes on after `jump`, a return, a break or a panic: at
// the end of the node that this gives, or 0 if the function ends.
fn landing(self_: Pass&, m: const Module&, jump: u32) -> u32 {
    let n = m.node(jump);
    if n.tag == core::Tag.panic { return 0; }
    if n.tag == core::Tag.break_ {
        if n.op != core::Op.continue_ { return n.a; }
        var at = jump;
        while at != 0 && parentOf(self_, m, at) != n.a { at = parentOf(self_, m, at); }
        return at;
    }
    // `return[name]` leaves the whole declaration.
    if n.b >= m.nodes.len { return 0; }
    if self_.stop.unit == 0 || m.node(n.a).tag != core::Tag.call || m.call(n.a).target != self_.stop || m.call(n.a).arguments.len != 1 { return n.b; }
    // The step of a loop over a stream ends it.
    let state = m.call(n.a).arguments[0];
    if m.node(state).tag == core::Tag.product {
        for child, slot in m.children(state) {
            if slot == 0 || m.node(child).tag != core::Tag.construct || m.node(child).b == 0 { continue; }
            let value = afterLoop(self_, m, jump, slot);
            if value != 0 { return value; }
        }
    }
    var at = jump;
    while at != 0 && m.node(at).tag != core::Tag.closure { at = parentOf(self_, m, at); }
    while at != 0 && (m.node(at).tag == core::Tag.closure || m.node(at).tag == core::Tag.apply || m.node(at).tag == core::Tag.call) { at = parentOf(self_, m, at); }
    return at;
}
fn isJump(m: const Module&, id: u32) -> bool {
    let tag = m.node(id).tag;
    return tag == core::Tag.return_ || tag == core::Tag.break_ || tag == core::Tag.panic;
}
fn stamp(self_: Pass&, m: const Module&, id: u32) -> u32 {
    parentOf(self_, m, id);
    if self_.around.len == 0 { self_.around.resize(m.nodes.len, 0); }
    self_.round += 1;
    var at = id;
    while at != 0 { self_.around[at] = self_.round; at = parentOf(self_, m, at); }
    return self_.round;
}
// Adds the places where the jumps inside node `id` go on.
fn jumpsWithin(self_: Pass&, m: const Module&, id: u32, open: u32[>..<]&) {
    numberNodes(self_, m);
    // The first jump from where `id` starts.
    var low: i64 = 0;
    var high = self_.jumps.len;
    while low < high {
        let middle = (low + high) / 2;
        if self_.starts[self_.jumps[middle]] < self_.starts[id] { low = middle + 1; } else { high = middle; }
    }
    while low < self_.jumps.len && self_.starts[self_.jumps[low]] <= self_.ends[id] {
        let next = landing(self_, m, self_.jumps[low]);
        if next != 0 && !open.contains(next) { open.push(next); }
        low += 1;
    }
}
// Numbers the nodes so that those inside a node come right after it, and lists
// the jumps in that order.
fn numberNodes(self_: Pass&, m: const Module&) {
    if self_.starts.len != 0 { return; }
    parentOf(self_, m, 0);
    var first: u32[>..<] = [];
    var next: u32[>..<] = [];
    first.resize(m.nodes.len, 0);
    next.resize(m.nodes.len, 0);
    for index in 1..m.nodes.len { let up = self_.parents[index]; next[index] = first[up]; first[up] = index as! u32; }
    self_.starts.resize(m.nodes.len, 0);
    self_.ends.resize(m.nodes.len, 0);
    var count: u32 = 0;
    var at = first[0];
    while at != 0 {
        count += 1;
        self_.starts[at] = count;
        if isJump(m, at) { self_.jumps.push(at); }
        if first[at] != 0 { at = first[at]; continue; }
        self_.ends[at] = count;
        while at != 0 && next[at] == 0 { at = self_.parents[at]; self_.ends[at] = count; }
        at = next[at];
    }
}
// Whether `id` reads `rows[i]` in loop `up`, which counts `i` up.
fn countedBy(self_: Pass&, m: const Module&, id: u32, up: u32) -> bool {
    if m.node(up).tag != core::Tag.loop_ || m.loopInfo(up).kind != core::LoopKind.range { return false; }
    var part = id;
    var at = parentOf(self_, m, id);
    while m.node(at).tag == core::Tag.project { part = at; at = parentOf(self_, m, at); }
    if !readsPart(m, at) || m.children(at)[0] != part { return false; }
    let index = m.localBinding(m.children(at)[1]);
    if index == 0 || self_.makers[index] != up { return false; }
    let shape = m.pattern(m.loopInfo(up).pattern);
    return shape.tag == core::PatternTag.bind && shape.a == index;
}
fn indexOf(self_: Pass&, m: const Module&, id: u32) -> u32 {
    return m.localBinding(readIndex(self_, m, id));
}
fn readIndex(self_: Pass&, m: const Module&, id: u32) -> u32 {
    var part = id;
    var at = parentOf(self_, m, id);
    while m.node(at).tag == core::Tag.project { part = at; at = parentOf(self_, m, at); }
    if readsPart(m, at) && m.children(at)[0] == part { return m.children(at)[1]; }
    return 0;
}
// Whether the next round of loop `up` can start with the value that its
// variable `name` has at `from`.
// `skipped` is for a round that ends with a `continue`.
fn persists(self_: Pass&, m: const Module&, up: u32, name: u32, from: u32, skipped: bool) -> bool {
    let info = m.loopInfo(up);
    // `for row := in rows` writes the last value back. A round that gives
    // `row` no other value has no statement for that.
    if info.kind == core::LoopKind.update_ && info.end != 0 {
        for value in m.children(info.end) {
            let last = m.localBinding(value);
            if last == 0 || last >= self_.first_sources.len || self_.first_sources[last] == 0 { return true; }
            if skipped && !setBefore(self_, m, up, last) { return true; }
        }
    }
    // `continue` names the values that it passes on.
    if skipped { return false; }
    for carry in m.loopCarries(up) { if keeps(self_, m, carry.backedge, name, from) { return true; } }
    for merge in m.branchMerges(up) { if keeps(self_, m, merge.then_binding, name, from) { return true; } }
    return false;
}
// Whether each `continue` of loop `up` comes after a statement that sets `last`.
fn setBefore(self_: Pass&, m: const Module&, up: u32, last: u32) -> bool {
    numberNodes(self_, m);
    for jump in self_.jumps {
        let n = m.node(jump);
        if n.tag != core::Tag.break_ || n.op != core::Op.continue_ || n.a != up { continue; }
        let suite = parentOf(self_, m, jump);
        var found = false;
        if m.node(suite).tag == core::Tag.suite { for child in m.children(suite) { if m.node(child).tag == core::Tag.bind && m.node(child).a == last { found = true; } } }
        if !found { return false; }
    }
    return true;
}
// Whether `later` can be another name for the value that `name` has at `from`.
fn keeps(self_: Pass&, m: const Module&, later: u32, name: u32, from: u32) -> bool {
    var open: u32[>..<] = [later];
    var at: i64 = 0;
    while at < open.len {
        let binding = open[at];
        at += 1;
        if binding == name { return true; }
        if at > 256 { return true; }
        if binding == 0 || binding >= self_.first_sources.len { continue; }
        var next = self_.first_sources[binding];
        while next != 0 {
            let source = self_.sources[next];
            next = source.next;
            if source.place == 0 || open.contains(source.target) { continue; }
            if m.node(source.place).tag != core::Tag.loop_ {
                let side = sideOf(self_, m, source.place, from);
                if side != 0 && side != source.side { continue; }
            }
            open.push(source.target);
        }
    }
    return false;
}
// The branch of `id` that contains `at`: 1 for the first, 2 for another, 0 if
// it is before or outside of them.
fn sideOf(self_: Pass&, m: const Module&, id: u32, at: u32) -> u32 {
    var child = at;
    var up = parentOf(self_, m, child);
    while up != 0 && up != id { child = up; up = parentOf(self_, m, child); }
    if up == 0 { return 0; }
    let branch = branchWith(m, id, child);
    return if branch > 2 { 2 } else { branch };
}
let most_steps: i64 = 20000;
// A half-open range with literal bounds may have no path back to
// its body. A consuming read inside it can still reach later statements.
fn mayRepeat(m: const Module&, id: u32) -> bool {
    if m.node(id).tag != core::Tag.loop_ { return true; }
    let info = m.loopInfo(id);
    if info.kind != core::LoopKind.range { return true; }
    let start = m.node(info.first);
    let end = m.node(info.end);
    if start.tag != core::Tag.constant || end.tag != core::Tag.constant ||
       start.ty != types::u32_type || end.ty != types::u32_type { return true; }
    return end.a > start.a && end.a - start.a > 1;
}
// Whether the function can get from read `from` to read `to` of one name while
// that has the same value: what comes after `from` where it stands, and where
// each jump after it goes, and all of a loop or function around it again.
fn reaches(self_: Pass&, m: const Module&, from: u32, to: Read) -> bool {
    parentOf(self_, m, from);
    let made = self_.makers[to.binding];
    var makes: u32[>..<] = [];
    if made != 0 { var at = parentOf(self_, m, made); while at != 0 { makes.push(at); at = parentOf(self_, m, at); } }
    let target = stamp(self_, m, to.node);
    let same_index = to.side == 0 && indexOf(self_, m, from) != 0 && indexOf(self_, m, from) == indexOf(self_, m, to.node);
    var open: u32[>..<] = [from];
    var steps: i64 = 0;
    var next: i64 = 0;
    var children: u32[>..<] = [];
    while next < open.len {
        var at = open[next];
        next += 1;
        // The last place where a jump goes on.
        var landed = at;
        while at != 0 && at != made {
            steps += 1;
            if steps > most_steps { return true; }
            let up = parentOf(self_, m, at);
            if up == 0 { break; }
            let n = m.node(up);
            if n.tag == core::Tag.closure || (n.tag == core::Tag.loop_ && at == m.loopInfo(up).body) {
                // Every round or call makes the name anew.
                if up == made || makes.contains(up) {
                    if up == made && n.tag == core::Tag.loop_ && self_.around[up] == target && persists(self_, m, up, to.binding, from, landed == at) { return true; }
                    if up != made && to.node == up && to.side != 0 { return true; }
                    break;
                }
                if self_.around[up] == target && mayRepeat(m, up) && !(same_index && countedBy(self_, m, from, up)) { return true; }
                jumpsWithin(self_, m, up, open);
                at = up;
                continue;
            }
            // Where a branch ends, the names after it take over.
            if up == to.node && to.side != 0 && n.tag != core::Tag.loop_ {
                let side = branchWith(m, up, at);
                if side == 0 || (if side > 2 { 2 as u32 } else { side }) == to.side { return true; }
                at = up;
                continue;
            }
            if branchWith(m, up, at) == 0 {
                children.clear();
                uniq::appendChildren(children, m, up);
                var after = false;
                for child in children {
                    if child == at { after = true; continue; }
                    if !after || child == 0 { continue; }
                    if self_.around[child] == target { return true; }
                    jumpsWithin(self_, m, child, open);
                }
                // It does not get past a list of statements that ends with a jump.
                let last = if children.len != 0 { children[children.len - 1] } else { 0 as u32 };
                if (n.tag == core::Tag.suite || n.tag == core::Tag.block_) && at != last && isJump(m, last) { break; }
            }
            if isJump(m, up) {
                landed = landing(self_, m, up);
                if landed == 0 { break; }
                at = landed;
                continue;
            }
            at = up;
        }
    }
    return false;
}
let most_reads: u32 = 1024;
let most_pairs: u32 = 64;
let most_tries: u32 = 1024;
// Two reads that put the same part of a value of the function's own into the
// result. The checker says after which reads the value is read again; only
// those can come together with another one.
fn pairReads(self_: Pass&, m: const Module&) {
    var first: dictionary<u32, u32> = dictionary<u32, u32> {};
    var next: u32[>..<] = [];
    var counts: dictionary<u32, u32> = dictionary<u32, u32> {};
    for read, index in self_.reads {
        counts.insert(read.binding, exitFor(counts, read.binding) + 1);
        next.push(exitFor(first, read.binding));
        first.insert(read.binding, (index as! u32) + 1);
    }
    for read in self_.reads {
        if read.side != 0 { continue; }
        let mark = m.node(read.node).borrow;
        if mark < core::read_again || mark > core::read_lent { continue; }
        // Too many to compare: any two can come together.
        if exitFor(counts, read.binding) > most_reads {
            self_.edges.push(core::LoanEdge { from: read.state, to: read.state, test: 0, argument: read.node });
            continue;
        }
        var at = exitFor(first, read.binding);
        var pairs: u32 = 0;
        var tries: u32 = 0;
        while at != 0 {
            let other = self_.reads[at - 1];
            at = next[at - 1];
            if (other.side == 0 && other.node == read.node) || !overlap(self_, m, read, other) { continue; }
            if other.side == 0 && m.node(other.node).borrow >= core::read_again && other.node < read.node { continue; }
            tries += 1;
            if pairs == most_pairs || tries > most_tries {
                self_.edges.push(core::LoanEdge { from: read.state, to: read.state, test: 0, argument: read.node });
                break;
            }
            if !reaches(self_, m, read.node, other) && (other.side != 0 || !reaches(self_, m, other.node, read)) { continue; }
            pairs += 1;
            self_.edges.push(core::LoanEdge { from: read.state, to: other.state, test: 0, argument: read.node });
        }
    }
}
// Writes how a part of an input can get into `result`: the node, the number
// of edges and the edges. State 0 is the result and state 1 is an input.
fn writeLoans(self_: Pass&, m: const Module&, result: u32, words: u32[>..<]&) {
    self_.exhausted = false;
    self_.pending.clear();
    self_.states.clear();
    self_.parts.clear();
    self_.edges.clear();
    self_.reads.clear();
    self_.state_count = 2;
    self_.state = 0;
    ask(self_, Origin.node, result, prepend(self_, contained, 0), 0);
    while self_.pending.len != 0 {
        let query = self_.pending[self_.pending.len - 1];
        self_.pending.pop();
        if self_.exhausted || self_.state_count > state_limit { self_.exhausted = true; break; }
        let state .= self_.states.get(query);
        if !state { continue; }
        self_.state = state;
        if query.origin == Origin.node { askNode(self_, m, query.target, query.path, 0); continue; }
        if query.target >= self_.first_sources.len { continue; }
        if self_.twice {
            let stream .= self_.streams.get(query.target);
            if stream { let made: u32 = stream; askStream(self_, m, made); }
        }
        // Each invocation borrows captured data again, including a
        // fresh array that was allocated before creating the closure.
        if captures(self_, m, query.target) {
            if !self_.twice { addEdge(self_, 1, 0); }
            continue;
        }
        var at = self_.first_sources[query.target];
        while at != 0 {
            let source = self_.sources[at];
            at = source.next;
            if self_.twice && source.place != 0 { self_.reads.push(Read { binding: source.target, node: source.place, path: query.path, state: self_.state, side: source.side }); }
            if source.origin == Origin.parameter { if !self_.twice && !self_.captured_only { addEdge(self_, 1, 0); } continue; }
            var path = if self_.twice && source.earlier { otherRound(self_, query.path) } else { query.path };
            if source.inside { if path == 0 { continue; } path = prepend(self_, contained, 0); }
            var left = source.prefix.len;
            while left > 0 { left -= 1; path = prepend(self_, self_.prefixes[source.prefix.start + left], path); }
            ask(self_, source.origin, source.target, path, 0);
        }
    }
    if self_.exhausted {
        for word in [result, 1, 0, if self_.twice { 0 } else { 1 }, 0, if self_.twice { result } else { 0 }] { words.push(word); }
        return;
    }
    if self_.twice { pairReads(self_, m); }
    // Keep the edges that lead to an input or to such a pair.
    var first: u32[>..<] = [];
    first.resize(self_.state_count as i64, 0);
    var next: u32[>..<] = [];
    for edge, index in self_.edges {
        next.push(first[edge.to]);
        first[edge.to] = (index as! u32) + 1;
    }
    var leads: bool[>..<] = [];
    leads.resize(self_.state_count as i64, false);
    var open: u32[>..<] = [];
    open.push(1);
    leads[1] = true;
    for edge in self_.edges {
        if (edge.test != 0 && edge.from != edge.to) || edge.argument == 0 { continue; }
        for state in [edge.from, edge.to] { if !leads[state] { leads[state] = true; open.push(state); } }
    }
    while open.len != 0 {
        let state = open[open.len - 1];
        open.pop();
        var at = first[state];
        while at != 0 {
            let from = self_.edges[at - 1].from;
            if !leads[from] { leads[from] = true; open.push(from); }
            at = next[at - 1];
        }
    }
    if !leads[0] { return; }
    words.push(result);
    let count = words.len;
    words.push(0);
    for edge in self_.edges {
        if !leads[edge.to] { continue; }
        for word in [edge.from, edge.to, edge.test, edge.argument] { words.push(word); }
    }
    words[count] = ((words.len - count - 1) / 4) as! u32;
}
// Whether the closure that is judged captures `binding`.
fn captures(self_: const Pass&, m: const Module&, binding: u32) -> bool {
    if self_.closure == 0 || self_.tails.get(self_.closure) { return false; }
    for held in m.closureCaptures(self_.closure) { if held == binding { return !tookOver(self_, m, self_.closure, held); } }
    return false;
}
// Whether `binding` is an input that an earlier arrow of the curried closure
// `id` takes over: `state` in `func (state: own S) -> x => …`. A call gives
// all its arguments at once, so each run has a `state` of its own.
fn tookOver(self_: const Pass&, m: const Module&, id: u32, binding: u32) -> bool {
    var at = exitFor(self_.outer, id);
    while at != 0 {
        let info = m.closure(at);
        if info.parameter.binding == binding { return takesOver(m, info.function_type) || takesOver(m, m.node(at).ty); }
        at = exitFor(self_.outer, at);
    }
    return false;
}
// Whether node `id` holds a borrowed value whatever type the caller has. If
// that depends on a type, `alternatives` has the members that decide.
fn isBorrowed(self_: Pass&, m: const Module&, id: u32) -> bool {
    self_.search += 1;
    self_.exhausted = false;
    self_.pending.clear();
    self_.visited.clear();
    self_.alternatives.clear();
    ask(self_, Origin.node, id, 0, 0);
    while self_.pending.len != 0 {
        let query = self_.pending[self_.pending.len - 1];
        self_.pending.pop();
        if self_.exhausted || self_.visited.len > query_limit { return true; }
        if query.origin == Origin.node { askNode(self_, m, query.target, query.path, query.conditions); continue; }
        if query.target >= self_.first_sources.len { continue; }
        var at = self_.first_sources[query.target];
        while at != 0 {
            let source = self_.sources[at];
            at = source.next;
            if source.origin == Origin.parameter {
                if query.conditions == 0 { return true; }
                addAlternative(self_, query.conditions);
                continue;
            }
            var path = query.path;
            if source.inside { if path == 0 { continue; } path = prepend(self_, contained, 0); }
            var left = source.prefix.len;
            while left > 0 { left -= 1; path = prepend(self_, self_.prefixes[source.prefix.start + left], path); }
            ask(self_, source.origin, source.target, path, query.conditions);
        }
    }
    if self_.exhausted { return true; }
    if self_.alternatives.len == 0 { for visited in self_.visited { self_.asked.insert(visited, finished); } }
    return false;
}
// The prelude's `try value => value.try` gives `value` away when the method
// takes it over. The ownership pass checks its callers for that instead.
fn isAdapterTry(m: const Module&, id: u32) -> bool {
    let name = m.fieldSpelling(m.projection(m.node(id).b).field);
    if !name.present || name.value != "try" { return false; }
    for nominal in m.nominals {
        if nominal.identity.unit == m.unit && uniq::isPreludeString(m, nominal) { return true; }
    }
    return false;
}
fn writeAlternatives(self_: Pass&, words: u32[>..<]&, argument: u32) {
    for conditions in self_.alternatives {
        if argument != 0 { words.push(argument); }
        var at = conditions;
        while at != 0 {
            var test = self_.steps[at].key;
            while test != 0 { words.push(self_.steps[test].key); test = self_.steps[test].next; }
            at = self_.steps[at].next;
        }
        words.push(0);
    }
}
// Reuse existing marks when splicing edited bodies into a module.
fn save(self_: Pass&, m: const Module&, previous: u32, words: const u32[:]) -> u32 {
    if m.borrowedIf(previous) == words { return previous; }
    if self_.extra.len == 0 { self_.extra.append(m.extra); }
    let start = self_.extra.len as! u32;
    self_.extra.push(words.len as! u32);
    self_.extra.append(words[..]);
    return core::conditional_borrow + start;
}
// A call may already say which arguments it takes over without knowing
// whether a parameter or an intermediate member holds an array.
fn openArgument(m: const Module&, call: core::Call, index: i64) -> bool {
    if index >= 32 || (call.own >> (index as! u32)) & 1 == 0 { return false; }
    let ty = uniq::unwrapUsage(m, m.typeOf(call.arguments[index]));
    return uniq::borrowVariable(m, ty);
}
fn closureResult(m: const Module&, id: u32) -> u32 {
    var body = m.closure(id).body;
    while m.node(body).tag == core::Tag.closure { body = m.closure(body).body; }
    return body;
}
fn needsMark(m: const Module&, id: u32) -> bool {
    let n = m.node(id);
    // Compiler-created producer closures forward a step and an owned
    // accumulator. Their template already checks those transfers.
    if n.tag == core::Tag.closure && n.b == 0 {
        let body = closureResult(m, id);
        var memo = uniq::WalkMemo {};
        return uniq::openTypeMemo(m, m.typeOf(body), 0, memo);
    }
    if n.tag == core::Tag.project { return selectedLater(m, id); }
    if n.tag == core::Tag.apply {
        return takesOver(m, m.typeOf(n.a)) && uniq::borrowVariable(m, m.typeOf(n.b));
    }
    if n.tag == core::Tag.update {
        let steps = m.updateSelectors(id);
        if steps.len == 0 || steps[0].kind != core::UpdateKind.index { return false; }
        let root = m.localBinding(m.updateInfo(id).root);
        if root == 0 || m.binding(root).initializer == 0 { return false; }
        let tag = m.node(m.binding(root).initializer).tag;
        return tag == core::Tag.apply || tag == core::Tag.call || tag == core::Tag.project;
    }
    if n.tag != core::Tag.call || m.calls[n.a].own == 0 { return false; }
    let call = m.call(id);
    for index in 0..call.arguments.len { if openArgument(m, call, index) { return true; } }
    return false;
}
fn writeInput(self_: Pass&, m: const Module&, child: u32, words: u32[>..<]&, deferred: bool) {
    if deferred {
        let made = uniq::deferredInput(m, child);
        if made != 0 { words.push(child); words.push(made); words.push(0); words.push(0); return; }
    }
    if isBorrowed(self_, m, child) { words.push(child); words.push(0); }
    else { writeAlternatives(self_, words, child); }
}
fn exitFor(results: const dictionary<u32, u32>&, node: u32) -> u32 {
    let found .= results.get(node);
    if found { return found; }
    return 0;
}
// Judge each result component on its own. A borrowed scalar in a pair
// does not take ownership away from its freshly allocated sibling.
recursive fn writeResult(self_: Pass&, m: const Module&, result: u32, words: u32[>..<]&, depth: u32 = 0) {
    if result == 0 { return; }
    let n = m.node(result);
    if depth < 64 {
        match n.tag {
            record, product, array => {
                for child in m.children(result) { writeResult(self_, m, child, words, depth + 1); }
                return;
            },
            construct => { writeResult(self_, m, n.b, words, depth + 1); return; },
            return_ => { writeResult(self_, m, n.a, words, depth + 1); return; },
            if_value => {
                writeResult(self_, m, n.b, words, depth + 1);
                writeResult(self_, m, n.c, words, depth + 1);
                return;
            },
            match_ => {
                for arm in m.matchArms(result) { writeResult(self_, m, arm.body, words, depth + 1); }
                return;
            },
            block_ => {
                var exit = exitFor(self_.results, result);
                while exit != 0 {
                    writeResult(self_, m, m.node(exit).a, words, depth + 1);
                    exit = exitFor(self_.next_results, exit);
                }
                return;
            },
            _ => {},
        }
    }
    if m.typeOf(result) <= types::never { return; }
    writeLoans(self_, m, result, words);
}
// Whether one of the reads `shown` is in the source text at `span`.
fn readsWithin(m: const Module&, span: core::Span, shown: const u32[:]) -> bool {
    for id in shown { let at = m.span(id).start; if at >= span.start && at < span.end { return true; } }
    return false;
}
// What a function lends to its caller, and what it gives away twice: only
// the caller knows whether these are arrays.
fn judge(self_: Pass&, m: const Module&, result: u32, span: core::Span, shown: const u32[:], words: u32[>..<]&, lends: bool = true) {
    if lends { writeResult(self_, m, result, words); }
    if m.typeOf(result) == types::never || !readsWithin(m, span, shown) { return; }
    self_.twice = true;
    writeLoans(self_, m, result, words);
    self_.twice = false;
}
// Whether a value of type `ty` can hold an array that only the caller knows of.
fn isOpen(m: const Module&, ty: u32) -> bool {
    var memo = uniq::WalkMemo {};
    return uniq::openTypeMemo(m, ty, 0, memo);
}
// Whether node `id` has a value in it that is not only lent to the function:
// one that it makes, or a part of one that it has.
recursive fn givesOwn(self_: Pass&, m: const Module&, id: u32, depth: i64 = 0) -> bool {
    let n = m.node(id);
    if depth > 16 || !isOpen(m, n.ty) { return false; }
    match n.tag {
        array, product, record => {
            for child in m.children(id) { if givesOwn(self_, m, child, depth + 1) { return true; } }
            return false;
        },
        construct => { return givesOwn(self_, m, n.b, depth + 1); },
        block_ => {
            if self_.first_sources.len == 0 { collect(self_, m); }
            var exit = exitFor(self_.results, id);
            while exit != 0 {
                if givesOwn(self_, m, m.node(exit).a, depth + 1) { return true; }
                exit = exitFor(self_.next_results, exit);
            }
            return false;
        },
        if_value => { return givesOwn(self_, m, n.b, depth + 1) || givesOwn(self_, m, n.c, depth + 1); },
        match_ => {
            for arm in m.matchArms(id) { if givesOwn(self_, m, arm.body, depth + 1) { return true; } }
            return false;
        },
        storage => {
            let op, error = ops::opFromCode(n.c);
            if error == Error.none && op == ops::Op.copy { return true; }
        },
        _ => {},
    }
    if self_.first_sources.len == 0 { collect(self_, m); }
    return !isBorrowed(self_, m, id);
}
// Finds the values of a function's own that get into a result many times at
// one place: `@array.fill 3 row`, or `twice (make ())` with `func twice x =>
// (x, x)`.
fn showLent(self_: Pass&, m: const Module&, id: u32, shown: u32[>..<]&) {
    let n = m.node(id);
    if repeatedFill(m, id) {
        if isOpen(m, m.typeOf(m.children(id)[1])) { shown.push(id); }
        return;
    }
    if n.tag == core::Tag.call {
        let binding = declaration(self_, m, m.call(id).target);
        for child, index in m.call(id).arguments { showFresh(self_, m, id, child, binding, index, m.call(id).arguments.len, shown); }
        return;
    }
    var child = n.a;
    if n.tag == core::Tag.apply { child = n.b; } else if n.tag != core::Tag.project { return; }
    var head = id;
    var index: i64 = -1;
    while m.node(head).tag == core::Tag.apply { head = m.node(head).a; index += 1; }
    // The receiver is the first input of a method.
    let member = m.node(head).tag == core::Tag.project;
    if !member && m.node(head).tag != core::Tag.reference { return; }
    let binding = if member { methodOf(self_, m, head) } else { declaration(self_, m, m.reference(head)) };
    if binding == 0 { return; }
    if member { index += 1; }
    var count = index + 1;
    var top = id;
    var up = parentOf(self_, m, top);
    while m.node(up).tag == core::Tag.apply && m.node(up).a == top { top = up; count += 1; up = parentOf(self_, m, top); }
    showFresh(self_, m, id, child, binding, index, count, shown);
}
// `run_state x body`: whether `body`, another input of call `id`, can get
// `child` as the answer of an operation and give it back too.
fn answers(self_: Pass&, m: const Module&, id: u32, child: u32) -> bool {
    let wanted = m.typeOf(child);
    if m.node(id).tag == core::Tag.call {
        for other in m.call(id).arguments { if other != child && givesAnswer(self_, m, other, wanted) { return true; } }
        return false;
    }
    var at = id;
    var up = parentOf(self_, m, at);
    while m.node(up).tag == core::Tag.apply && m.node(up).a == at { at = up; up = parentOf(self_, m, at); }
    while m.node(at).tag == core::Tag.apply {
        if m.node(at).b != child && givesAnswer(self_, m, m.node(at).b, wanted) { return true; }
        at = m.node(at).a;
    }
    return false;
}
fn givesAnswer(self_: Pass&, m: const Module&, function: u32, wanted: u32) -> bool {
    let shape = m.types.node(uniq::unwrapUsage(m, m.typeOf(function)));
    if shape.tag != types::Tag.function || uniq::isPure(m, shape) || !isOpen(m, shape.b) { return false; }
    let made = closureOf(m, function);
    if made == 0 { return uniq::occurs(m, wanted, shape.b, true, 0); }
    let span = m.span(made);
    for node, index in m.nodes {
        let id = index as! u32;
        if node.tag != core::Tag.apply || node.ty != wanted || m.span(id).start < span.start || m.span(id).end > span.end { continue; }
        if m.node(operationOf(m, id)).tag == core::Tag.operation_value && !onlyCopied(self_, m, id) { return true; }
    }
    return false;
}
fn operationOf(m: const Module&, id: u32) -> u32 {
    var head = id;
    while m.node(head).tag == core::Tag.apply { head = m.node(head).a; }
    return head;
}
fn isCopy(m: const Module&, id: u32) -> bool {
    let n = m.node(id);
    return n.tag == core::Tag.storage && n.c == ops::opCode(ops::Op.copy);
}
// Whether value `id`, or the name that it gets, is only read to copy it.
fn onlyCopied(self_: Pass&, m: const Module&, id: u32) -> bool {
    let up = parentOf(self_, m, id);
    if m.node(up).tag != core::Tag.bind { return isCopy(m, up); }
    let name = m.node(up).a;
    for index in 1..m.nodes.len {
        let read = index as! u32;
        if m.node(read).tag == core::Tag.reference && m.localBinding(read) == name && !isCopy(m, parentOf(self_, m, read)) { return false; }
    }
    return true;
}
// Whether the name that `from` reads, or a part of it, is read after that while
// it has the same value.
fn staysRead(self_: Pass&, m: const Module&, from: u32) -> bool {
    let name = m.localBinding(from);
    if self_.uses.len == 0 {
        self_.uses.resize(m.bindings.len, 0);
        self_.next_uses.resize(m.nodes.len, 0);
        for index in 1..m.nodes.len {
            let id = index as! u32;
            if m.node(id).tag != core::Tag.reference { continue; }
            self_.next_uses[id] = self_.uses[m.localBinding(id)];
            self_.uses[m.localBinding(id)] = id;
        }
    }
    var use_ = self_.uses[name];
    while use_ != 0 {
        let read = use_;
        use_ = self_.next_uses[use_];
        // `rows.length` and `rows.count x` give nothing of the value away.
        var top = read;
        var up = parentOf(self_, m, top);
        while m.node(up).tag == core::Tag.project || (m.node(up).tag == core::Tag.apply && m.node(up).a == top) || (readsPart(m, up) && m.children(up)[0] == top) { top = up; up = parentOf(self_, m, top); }
        if !isOpen(m, m.typeOf(top)) || isCopy(m, top) || isCopy(m, up) { continue; }
        if reaches(self_, m, from, Read { binding: name, node: read, path: 0, state: 0 }) { return true; }
    }
    return false;
}
// Whether `target` is a function of this module or an imported one.
fn isDeclared(self_: Pass&, m: const Module&, target: core::BindingRef) -> bool {
    let binding = declaration(self_, m, target);
    if binding == 0 { return false; }
    if target.unit != 0 && target.unit != m.unit { return true; }
    let body .= m.body(binding);
    return body && body.is_function;
}
// Notes that call `call` can give a part of its input `child`, which something
// else still holds. The types tell.
recursive fn lendsShared(self_: Pass&, m: const Module&, call: u32, child: u32, depth: i64) {
    let piece = self_.piece;
    let of_call = self_.of_call;
    self_.piece = true;
    self_.of_call = true;
    self_.calls.push(call);
    self_.calls.push(child);
    let shared = staysShared(self_, m, child, depth + 1);
    self_.calls.resize(self_.calls.len - 2);
    self_.piece = piece;
    self_.of_call = of_call;
    if shared { noteKept(self_, KeptPart { part: self_.kept_part, call: call, input: child }); }
}
fn noteKept(self_: Pass&, kept: KeptPart) {
    for known in self_.kept {
        if known.part == kept.part && known.call == kept.call && known.input == kept.input && self_.kept_around[known.around..known.around + known.around_len] == self_.calls[..] { return; }
    }
    let around = self_.kept_around.len;
    self_.kept_around.append(self_.calls[..]);
    self_.kept.push(KeptPart { part: kept.part, call: kept.call, input: kept.input, around: around, around_len: self_.calls.len });
}
// What `child` gives is the value that is looked at, or a part of it.
recursive fn partShared(self_: Pass&, m: const Module&, child: u32, depth: i64) -> bool {
    let part = self_.kept_part;
    if !self_.piece { self_.kept_part = child; }
    let shared = staysShared(self_, m, child, depth + 1);
    self_.kept_part = part;
    return shared;
}
// Whether the part `path` of `id` is a copy: `row` in `(name, @copy row)`.
recursive fn isCopiedPart(self_: const Pass&, m: const Module&, id: u32, path: u32, depth: i64 = 0) -> bool {
    if isCopy(m, id) { return true; }
    if path == 0 || depth > 16 { return false; }
    let n = m.node(id);
    let step = self_.steps[path];
    match n.tag {
        product => {
            let values = m.children(id);
            return stepPart(step.key) == position && step.key / 4 < values.len && isCopiedPart(self_, m, values[step.key / 4], step.next, depth + 1);
        },
        record => {
            let values = m.children(id);
            let shape = m.types.node(m.typeOf(id));
            if shape.tag != types::Tag.record || values.len != shape.b { return false; }
            let destinations = m.extra[n.c..n.c + n.b];
            for value, index in values {
                if stepKey(field, m.types.recordField(shape, destinations[index]).name) == step.key { return isCopiedPart(self_, m, value, step.next, depth + 1); }
            }
        },
        construct => {
            if stepPart(step.key) == field { return isCopiedPart(self_, m, n.b, path, depth + 1); }
            return step.key == stepKey(payload_of, n.a) && isCopiedPart(self_, m, n.b, step.next, depth + 1);
        },
        if_value => { return isCopiedPart(self_, m, n.b, path, depth + 1) && isCopiedPart(self_, m, n.c, path, depth + 1); },
        match_ => {
            for arm in m.matchArms(id) { if !isCopiedPart(self_, m, arm.body, path, depth + 1) { return false; } }
            return true;
        },
        block_ => {
            var exit = exitFor(self_.results, id);
            if exit == 0 { return false; }
            while exit != 0 {
                if !isCopiedPart(self_, m, m.node(exit).a, path, depth + 1) { return false; }
                exit = exitFor(self_.next_results, exit);
            }
            return true;
        },
        return_ => { return isCopiedPart(self_, m, n.a, path, depth + 1); },
        _ => {},
    }
    return false;
}
// Looks for what something else still holds of value `id` after it is given to
// a handler, which can keep it: the caller, or a name that is read again. Notes
// each such part. For the input of a call it says whether there is one.
recursive fn staysShared(self_: Pass&, m: const Module&, id: u32, depth: i64 = 0) -> bool {
    let n = m.node(id);
    if depth > 16 || !isOpen(m, n.ty) || isCopy(m, id) { return false; }
    self_.kept_steps += 1;
    if self_.kept_steps > most_kept { return heldPart(self_, id); }
    var shared = false;
    match n.tag {
        array, product, record => {
            for child in m.children(id) { if partShared(self_, m, child, depth) { shared = true; } }
            return shared;
        },
        construct => { return partShared(self_, m, n.b, depth); },
        if_value => {
            shared = partShared(self_, m, n.b, depth);
            return partShared(self_, m, n.c, depth) || shared;
        },
        match_ => {
            for arm in m.matchArms(id) { if partShared(self_, m, arm.body, depth) { shared = true; } }
            return shared;
        },
        call => {
            if declaration(self_, m, m.call(id).target) == 0 { return false; }
            for child in m.call(id).arguments { lendsShared(self_, m, id, child, depth); }
            return false;
        },
        block_ => {
            var exit = exitFor(self_.results, id);
            while exit != 0 {
                if partShared(self_, m, m.node(exit).a, depth) { shared = true; }
                exit = exitFor(self_.next_results, exit);
            }
            return shared;
        },
        return_ => { return partShared(self_, m, n.a, depth); },
        // Whether `rows.at i` gives a part of `rows` depends on the types.
        apply => {
            let head = operationOf(m, id);
            let tag = m.node(head).tag;
            // What a callback gives is the function's own.
            if tag == core::Tag.project || tag == core::Tag.call || (tag == core::Tag.reference && isDeclared(self_, m, m.reference(head))) {
                var at = id;
                while at != head { lendsShared(self_, m, id, m.node(at).b, depth); at = m.node(at).a; }
                if tag == core::Tag.project { lendsShared(self_, m, id, m.node(head).a, depth); }
                if tag == core::Tag.call { for child in m.call(head).arguments { lendsShared(self_, m, id, child, depth); } }
            }
        },
        _ => {},
    }
    let piece = self_.piece;
    var root = id;
    // The fields that are read first, from the name on.
    var path: u32 = 0;
    while root != 0 && m.node(root).tag != core::Tag.reference {
        if m.node(root).tag == core::Tag.project {
            // A method can return fresh storage or share its receiver.
            // Test the selected body, including in `row.snapshot.items`.
            if selected(m, root) != Selection.field {
                lendsShared(self_, m, root, m.node(root).a, depth);
                self_.piece = piece;
                return false;
            }
            path = prepend(self_, projectionKey(m, m.node(root).b), path);
        } else { path = 0; }
        if root != id {
            self_.piece = true;
            // `(rows.at i).name`
            if (m.node(root).tag == core::Tag.apply || m.node(root).tag == core::Tag.call) && staysShared(self_, m, root, depth + 1) { shared = true; }
        }
        root = if m.node(root).tag == core::Tag.project { m.node(root).a } else { uniq::readBase(m, root) };
    }
    if root != 0 {
        if root != id { self_.piece = true; }
        let mark = m.node(root).borrow;
        if mark == core::read_again || (mark == core::read_repeatedly && staysRead(self_, m, root)) { self_.piece = piece; return heldPart(self_, root); }
        // `let y = x`, or a row of `rows`: the other name holds it as well.
        let name = m.localBinding(root);
        var at = if name < self_.first_sources.len { self_.first_sources[name] } else { 0 };
        while at != 0 {
            let source = self_.sources[at];
            at = source.next;
            if source.origin != Origin.node || source.inside || source.target == root { continue; }
            let whole = self_.piece;
            var part = path;
            var left = source.prefix.len;
            while left > 0 { left -= 1; part = prepend(self_, self_.prefixes[source.prefix.start + left], part); }
            // In `let (a, b) = (name, @copy row)` nothing else holds `b`.
            if part != 0 && part != too_deep && isCopiedPart(self_, m, source.target, part) { continue; }
            if source.prefix.len != 0 { self_.piece = true; }
            if staysShared(self_, m, source.target, depth + 4) { shared = true; }
            self_.piece = whole;
        }
    }
    self_.piece = piece;
    if isBorrowed(self_, m, id) { return heldPart(self_, id); }
    return shared;
}
// Something else holds the part in question, or the value `held` that it is in.
fn heldPart(self_: Pass&, held: u32) -> bool {
    if self_.of_call { return true; }
    noteKept(self_, KeptPart { part: self_.kept_part, call: 0, input: held });
    return false;
}
// The values that a function gives to operations, or answers one with, while
// something else still holds them. Each has two equal edges, and one for each
// call around it.
fn judgeKept(self_: Pass&, m: const Module&, span: core::Span, words: u32[>..<]&) {
    for kept in self_.kept {
        let at = m.span(kept.part).start;
        if at < span.start || at >= span.end { continue; }
        let count = (2 + kept.around_len / 2) as! u32;
        for word in [kept.part, count, 1, 1, kept.call, kept.input, 1, 1, kept.call, kept.input] { words.push(word); }
        for index in 0..kept.around_len / 2 {
            words.push(1);
            words.push(1);
            words.push(self_.kept_around[kept.around + index * 2]);
            words.push(self_.kept_around[kept.around + index * 2 + 1]);
        }
    }
}
fn giveToHandler(self_: Pass&, m: const Module&, value: u32) {
    if self_.first_sources.len == 0 { collect(self_, m); }
    self_.kept_part = value;
    self_.kept_steps = 0;
    staysShared(self_, m, value);
}
fn showKept(self_: Pass&, m: const Module&, id: u32) {
    let n = m.node(id);
    if n.tag == core::Tag.effect_provider {
        if m.node(n.b).tag != core::Tag.closure { return; }
        let result = closureResult(m, n.b);
        if !isOpen(m, m.typeOf(result)) { return; }
        giveToHandler(self_, m, result);
        return;
    }
    if n.tag != core::Tag.apply || m.node(operationOf(m, id)).tag != core::Tag.operation_value || !isOpen(m, m.typeOf(n.b)) { return; }
    giveToHandler(self_, m, n.b);
}
fn showFresh(self_: Pass&, m: const Module&, id: u32, child: u32, binding: u32, index: i64, count: i64, shown: u32[>..<]&) {
    if binding == 0 || m.binding(binding).kind == iface::Kind.parameter || !isOpen(m, m.typeOf(child)) { return; }
    if !uniq::holdsTwice(m, binding, index, count) && !answers(self_, m, id, child) { return; }
    if !givesOwn(self_, m, child) { return; }
    if uniq::givesOnce(m, binding, index, count) { return; }
    let n = m.node(child);
    // The checker has marked names and their parts.
    if n.tag == core::Tag.reference && n.borrow > core::is_borrowed { return; }
    self_.lent.insert(child, 1);
    shown.push(child);
}
// The method is allowed to take its receiver only when the earlier
// observation no longer holds it. Encode that test like any other loan.
fn writeObservation(pass: Pass&, m: const Module&, id: u32, words: u32[>..<]&) {
    let call = m.node(parentOf(pass, m, id));
    if call.tag != core::Tag.apply || call.a != id { words.push(0); return; }
    let owner = m.localBinding(m.node(id).a);
    var input, selector, holder = uniq::observation(m, call.b, owner);
    if holder != 0 && m.node(holder).borrow == core::read_again {
        let source, made, _ = uniq::observation(m, holder, owner);
        input = source;
        selector = made;
    }
    if input == 0 { words.push(0); return; }
    let tag = m.node(selector).tag;
    var argument: u32 = 0;
    if tag == core::Tag.array_op || tag == core::Tag.storage { argument = input; }
    words.append([selector, argument, 0]);
}
fn mark(owner: payload::Owner&, m: Module&, stop: core::BindingRef) -> Error {
    var needed = false;
    for node, index in m.nodes { if m.freshResult(node.borrow) || needsMark(m, index as! u32) { needed = true; break; } }
    // A trait's caller takes the result for its own. A result of a type that
    // only the caller knows is judged there.
    var members: u32[>..<] = [];
    for member in m.implementation_members {
        if (member.target.unit != 0 && member.target.unit != m.unit) || member.target.binding == 0 || member.target.binding >= m.bindings.len { continue; }
        var id = m.bindings[member.target.binding].body_id;
        // The member can name another function: `{ get: Box.part }`.
        for _ in 0..8 {
            if id == 0 || m.bodies[id].is_function || m.node(m.bodies[id].root).tag != core::Tag.reference { break; }
            id = m.bindings[m.localBinding(m.bodies[id].root)].body_id;
        }
        if id == 0 || !m.bodies[id].is_function || m.bodies[id].scheme.variables.len == 0 { continue; }
        members.push(id);
    }
    // A function that takes over one of its inputs can give it back with a
    // part of another. Who gives it a value of its own looks at this too.
    for index in 1..m.bodies.len {
        let body = m.bodies[index];
        if body.root == 0 || !body.is_function || body.scheme.variables.len == 0 || uniq::readerOwnMask(m, body.binding) == 0 || members.contains(index as! u32) { continue; }
        members.push(index as! u32);
    }
    var shown: u32[>..<] = [];
    for node, index in m.nodes { if node.tag == core::Tag.reference && node.borrow > core::is_borrowed { shown.push(index as! u32); } }
    for index in 1..m.bodies.len {
        if m.bodies[index].lent_result == core::not_borrowed || members.contains(index as! u32) { continue; }
        m.bodies[index].lent_result = core::not_borrowed;
    }
    var pass = Pass { stop: stop, .. };
    for index in 1..m.nodes.len { showLent(pass, m, index as! u32, shown); showKept(pass, m, index as! u32); }
    for kept in pass.kept { shown.push(kept.part); }
    if !needed && shown.len == 0 && members.len == 0 { return Error.none; }
    if shown.len != 0 || members.len != 0 { pass.kinds.resize(m.types.nodes.len, 0); }
    if pass.first_sources.len == 0 { collect(pass, m); }
    var words: u32[>..<] = [];
    for index in 0..m.nodes.len {
        let node = m.nodes[index];
        let id = index as! u32;
        let fresh = m.freshResult(node.borrow);
        if !fresh && !needsMark(m, id) { continue; }
        words.clear();
        if fresh { words.push(core::fresh_word); }
        var lender = core::not_borrowed;
        if node.tag == core::Tag.project {
            if node.borrow == core::unavailable_receiver { continue; }
            // `try` takes over the value of the `do` block that it adapts.
            if isAdapterTry(m, id) { m.nodes[index].borrow = core::not_borrowed; continue; }
            // An empty condition always holds.
            if node.borrow == core::fresh_unavailable { words.push(0); }
            else if isBorrowed(pass, m, node.a) { if fresh { words.push(0); } else { lender = core::is_borrowed; } }
            else {
                writeAlternatives(pass, words, 0);
                if m.node(node.a).borrow == core::read_again && selectedLater(m, id) {
                    writeObservation(pass, m, id, words);
                }
            }
        } else if node.tag == core::Tag.call {
            let call = m.call(id);
            for child, i in call.arguments {
                if call.own != 0 && openArgument(m, call, i) { writeInput(pass, m, child, words, true); }
            }
        } else if node.tag == core::Tag.closure {
            pass.closure = id;
            pass.member = no_binding;
            let result = closureResult(m, id);
            // The step of a loop over a stream has the span of the loop. Who
            // reads its result knows what the stream lends.
            let written = m.span(result) != m.span(id);
            writeResult(pass, m, result, words);
            if written {
                pass.follow = true;
                pass.captured_only = true;
                judge(pass, m, result, m.span(id), shown[..], words);
                pass.captured_only = false;
                pass.follow = false;
            }
            pass.closure = 0;
            pass.member = 0;
        } else if node.tag == core::Tag.apply {
            if needsMark(m, id) { writeInput(pass, m, node.b, words, false); }
        } else if node.tag == core::Tag.update {
            writeInput(pass, m, m.updateInfo(id).root, words, true);
        }
        if words.len != 0 { lender = save(pass, m, node.borrow, words[..]); }
        m.nodes[index].borrow = lender;
    }
    let own_members = members.len;
    if shown.len != 0 {
        for index in 1..m.bodies.len {
            let body = m.bodies[index];
            if body.root == 0 || !body.is_function || body.scheme.variables.len == 0 || members[..own_members].contains(index as! u32) { continue; }
            if readsWithin(m, body.span, shown[..]) { members.push(index as! u32); }
        }
    }
    for id, at in members {
        let body = m.bodies[id];
        var root = body.root;
        while m.node(root).tag == core::Tag.closure { root = m.closure(root).body; }
        words.clear();
        pass.closure = body.root;
        pass.tails.insert(body.root, 1);
        pass.member = body.binding;
        pass.follow = true;
        judge(pass, m, root, body.span, shown[..], words, at < own_members);
        judgeKept(pass, m, body.span, words);
        pass.follow = false;
        pass.closure = 0;
        pass.member = 0;
        m.bodies[id].lent_result = if words.len != 0 { save(pass, m, body.lent_result, words[..]) } else { core::not_borrowed };
    }
    if pass.extra.len != 0 {
        let extra, error = payload::copy<u32>(owner, pass.extra[..]);
        if error != Error.none { return error; }
        m.extra = extra;
    }
    return Error.none;
}
