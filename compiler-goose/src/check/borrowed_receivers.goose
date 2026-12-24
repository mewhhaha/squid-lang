// Finds the members that a function selects on a value it only borrows,
// while only its caller knows the value's type:
//
//     func add xs => xs.push 9
//
// The ownership pass checks `add` once, before anything says that `push`
// takes its receiver over. This pass leaves a mark on such a member, and the
// backend refuses an `own` receiver there when it knows the method.
//
// Whether `x.part` is a field inside `x` or a value that a method returned
// can also depend on the type. The mark then lists such members, and the
// backend asks whether they are fields first.
namespace squid_check_borrowed_receivers;
namespace core = squid_check_core;
namespace types = squid_check_types;
namespace storage = squid_check_storage_types;
namespace collections = squid_backend_collection_ops;
namespace payload = squid_reuse_dependency_payload;
import std;
import dictionary;
import check.core;
import check.types;
import check.storage_types;
import check.uniqueness;
import backend.collection_ops;
import parse.ast;
import reuse.dependency_payload;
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
// Deeper parts are not followed. A loop can ask for ever deeper ones.
let step_limit: u32 = 32;
let too_deep: u32 = 0xffffffff;
enum Origin { parameter, binding, node }
// One value that a binding may hold: the part of `target` that `prefix`
// leads to.
struct Source {
    origin: Origin,
    target: u32 = 0,
    prefix: core::List = core::List {..},
    next: u32 = 0
}
// Asks where the part `path` of `target` comes from, if every member in
// `fields` is a field.
struct Query {
    origin: Origin,
    target: u32,
    path: u32,
    fields: u32
}
fn hash(query: Query) -> u64 {
    let target = ::hash_combine(::hash(query.target), if query.origin == Origin.node { 1 } else { 0 });
    return ::hash_combine(target, ::hash_combine(::hash(query.path), ::hash(query.fields)));
}
// Past this many ways a value only counts as borrowed for the ways found.
let alternative_limit: i64 = 64;
// A chain of conditional updates can be read in too many ways to try all.
// The ones found within this many questions count.
let query_limit: i64 = 1024;
let finished: u32 = 0xffffffff;
root struct Pass {
    // Paths, and lists of members, which share the same form.
    steps: Step[>..<] = [],
    step_ids: dictionary<u64, u32> = dictionary<u64, u32> {},
    // Sources of each binding, as a list through `next`. 0 ends a list.
    first_sources: u32[>..<] = [],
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
    // The value is borrowed if all members in one of these lists are fields.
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
    let receiver = squid_check_uniqueness::unwrapUsage(m, m.typeOf(m.node(id).a));
    let _, known = squid_check_uniqueness::receiverIdentity(m, storage::unwrapShared(m.types, receiver));
    return !known;
}
fn stepKey(part: u32, value: u32) -> u32 { return value * 4 + part; }
fn stepPart(key: u32) -> u32 { return key & 3; }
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
fn updateKeys(m: const Module&, id: u32, keys: u32[>..<]&) {
    let selectors = m.updateSelectors(id);
    for step in selectors {
        keys.push(if step.kind == core::UpdateKind.field { projectionKey(m, step.projection) } else { stepKey(element, 0) });
    }
    if selectors.len == 0 { for projection in m.updatePath(id) { keys.push(projectionKey(m, projection)); } }
}
fn collect(self_: Pass&, m: const Module&) {
    for body, index in m.bodies {
        if index == 0 || body.root == 0 || !body.is_function { continue; }
        let own = m.bindings[body.binding].capability_parameters.own;
        for parameter, position in m.bodyParameters(body) {
            if position < 32 && (own >> (position as! u32)) & 1 != 0 { continue; }
            define(self_, parameter.binding, Origin.parameter, 0);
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
            },
            bind => { define(self_, node.a, Origin.node, node.b); },
            pattern_bind => { definePattern(self_, m, node.a, node.b, prefix, 0); },
            return_ => {
                let first .= self_.results.get(node.b);
                if first { let earlier: u32 = first; self_.next_results.insert(id, earlier); }
                self_.results.insert(node.b, id);
            },
            // `self` in `r.items := self.push 1` is a part of `r`.
            update => {
                let info = m.updateInfo(id);
                updateKeys(m, id, prefix);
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
        define(self_, merge.result, Origin.binding, merge.else_binding);
    }
    for carry in m.loop_carries {
        define(self_, carry.iteration, Origin.binding, carry.incoming);
        define(self_, carry.iteration, Origin.binding, carry.backedge);
        define(self_, carry.outgoing, Origin.binding, carry.iteration);
        // A loop over a range can leave this one out of `iteration`.
        define(self_, carry.outgoing, Origin.binding, carry.backedge);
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
    let receiver = storage::unwrapShared(m.types, squid_check_uniqueness::unwrapUsage(m, m.typeOf(m.node(id).a)));
    if hasField(m, receiver, name) { return Selection.field; }
    let identity, known = squid_check_uniqueness::receiverIdentity(m, receiver);
    if !known { return Selection.unknown; }
    for nominal, index in m.nominals {
        if nominal.identity != identity || nominal.constructors.len != 1 { continue; }
        let payload = m.constructor(m.nominalConstructors(index as! u32)[0]).payload;
        if payload != 0 && hasField(m, payload, name) { return Selection.field; }
    }
    return Selection.method;
}
fn lists(self_: const Pass&, fields: u32, member: u32) -> bool {
    var at = fields;
    while at != 0 { if self_.steps[at].key == member { return true; } at = self_.steps[at].next; }
    return false;
}
fn ask(self_: Pass&, origin: Origin, target: u32, path: u32, fields: u32) {
    if target == 0 || path == too_deep || fields == too_deep { return; }
    let query = Query { origin, target, path, fields };
    let earlier .= self_.asked.get(query);
    if earlier { let search: u32 = earlier; if search == finished || search == self_.search { return; } }
    self_.asked.insert(query, self_.search);
    self_.visited.push(query);
    self_.pending.push(query);
}
fn askUpdated(self_: Pass&, m: const Module&, id: u32, path: u32, fields: u32) {
    let info = m.updateInfo(id);
    var keys: u32[>..<] = [];
    updateKeys(m, id, keys);
    var rest = path;
    for key in keys {
        // A pattern names the constructor, an update goes straight to the field.
        while rest != 0 && stepPart(self_.steps[rest].key) == payload_of { rest = self_.steps[rest].next; }
        if rest == 0 || self_.steps[rest].key != key { ask(self_, Origin.node, info.root, path, fields); return; }
        // This may be another element than the one that changed.
        if stepPart(key) == element { ask(self_, Origin.node, info.root, path, fields); }
        rest = self_.steps[rest].next;
    }
    ask(self_, Origin.node, info.value, rest, fields);
}
// Asks on for the values that the part `path` of node `id` may come from.
fn askNode(self_: Pass&, m: const Module&, id: u32, path: u32, fields: u32) {
    let n = m.node(id);
    let step = self_.steps[path];
    match n.tag {
        reference => { ask(self_, Origin.binding, m.localBinding(id), path, fields); },
        project => {
            let selection = selected(m, id);
            if selection == Selection.method { return; }
            var needed = fields;
            if selection == Selection.unknown && !lists(self_, fields, id) { needed = prepend(self_, id, fields); }
            ask(self_, Origin.node, n.a, prepend(self_, projectionKey(m, n.b), path), needed);
        },
        array_op => { if m.arrayOperation(id) == collections::Op.get { ask(self_, Origin.node, m.children(id)[0], prepend(self_, stepKey(element, 0), path), fields); } },
        array => { if path != 0 && stepPart(step.key) == element { for value in m.children(id) { ask(self_, Origin.node, value, step.next, fields); } } },
        product => {
            if path == 0 || stepPart(step.key) != position { return; }
            let values = m.children(id);
            if step.key / 4 < values.len { ask(self_, Origin.node, values[step.key / 4], step.next, fields); }
        },
        record => {
            let shape = m.types.node(m.typeOf(id));
            let values = m.children(id);
            if path == 0 || shape.tag != types::Tag.record || values.len != shape.b { return; }
            // The values are in source order, the type sorts its fields.
            let destinations = m.extra[n.c..n.c + n.b];
            for value, index in values {
                if stepKey(field, m.types.recordField(shape, destinations[index]).name) == step.key { ask(self_, Origin.node, value, step.next, fields); }
            }
        },
        construct => {
            if path == 0 { return; }
            // `c.items` reads the payload of a type with one constructor.
            if stepPart(step.key) == field { ask(self_, Origin.node, n.b, path, fields); } else if step.key == stepKey(payload_of, n.a) { ask(self_, Origin.node, n.b, step.next, fields); }
        },
        update => { askUpdated(self_, m, id, path, fields); },
        if_value => { ask(self_, Origin.node, n.b, path, fields); ask(self_, Origin.node, n.c, path, fields); },
        match_ => { for arm in m.matchArms(id) { ask(self_, Origin.node, arm.body, path, fields); } },
        block_ => {
            var at .= self_.results.get(id);
            while at {
                let exit: u32 = at;
                ask(self_, Origin.node, m.node(exit).a, path, fields);
                at .= self_.next_results.get(exit);
            }
        },
        _ => {},
    }
}
// Whether every member in `fields` is also in `others`.
fn within(self_: const Pass&, fields: u32, others: u32) -> bool {
    var at = fields;
    while at != 0 { if !lists(self_, others, self_.steps[at].key) { return false; } at = self_.steps[at].next; }
    return true;
}
fn addAlternative(self_: Pass&, fields: u32) {
    var kept: u32[>..<] = [];
    for earlier in self_.alternatives {
        if within(self_, earlier, fields) { return; }
        if !within(self_, fields, earlier) { kept.push(earlier); }
    }
    if kept.len < alternative_limit { kept.push(fields); }
    self_.alternatives.clear();
    self_.alternatives.append(kept[..]);
}
// Whether node `id` holds a borrowed value whatever type the caller has. If
// that depends on a type, `alternatives` has the members that decide.
fn isBorrowed(self_: Pass&, m: const Module&, id: u32) -> bool {
    self_.search += 1;
    self_.pending.clear();
    self_.visited.clear();
    self_.alternatives.clear();
    ask(self_, Origin.node, id, 0, 0);
    while self_.pending.len != 0 {
        let query = self_.pending[self_.pending.len - 1];
        self_.pending.pop();
        if self_.visited.len > query_limit { return false; }
        if query.origin == Origin.node { askNode(self_, m, query.target, query.path, query.fields); continue; }
        if query.target >= self_.first_sources.len { continue; }
        var at = self_.first_sources[query.target];
        while at != 0 {
            let source = self_.sources[at];
            at = source.next;
            if source.origin == Origin.parameter {
                if query.fields == 0 { return true; }
                addAlternative(self_, query.fields);
                continue;
            }
            var path = query.path;
            var left = source.prefix.len;
            while left > 0 { left -= 1; path = prepend(self_, self_.prefixes[source.prefix.start + left], path); }
            ask(self_, source.origin, source.target, path, query.fields);
        }
    }
    if self_.alternatives.len == 0 { for visited in self_.visited { self_.asked.insert(visited, finished); } }
    return false;
}
// The prelude's `try value => value.try` gives `value` away when the method
// takes it over. The ownership pass checks its callers for that instead.
fn isAdapterTry(m: const Module&, id: u32) -> bool {
    let name = m.fieldSpelling(m.projection(m.node(id).b).field);
    if !name.present || name.value != "try" { return false; }
    for nominal in m.nominals {
        if nominal.identity.unit == m.unit && squid_check_uniqueness::isPreludeString(m, nominal) { return true; }
    }
    return false;
}
// A build that keeps most of a module runs this again. The same answer then
// keeps its place, so an unchanged function stays equal to its old self.
fn saveAlternatives(self_: Pass&, m: const Module&, previous: u32) -> u32 {
    var words: u32[>..<] = [];
    for fields in self_.alternatives {
        var at = fields;
        while at != 0 { words.push(self_.steps[at].key); at = self_.steps[at].next; }
        words.push(0);
    }
    let earlier = m.borrowedIf(previous);
    var same = earlier.len == words.len;
    if same { for word, index in words { if earlier[index] != word { same = false; break; } } }
    if same { return previous; }
    if self_.extra.len == 0 { self_.extra.append(m.extra); }
    let start = self_.extra.len as! u32;
    self_.extra.push(words.len as! u32);
    self_.extra.append(words[..]);
    return core::borrowed_if_field + start;
}
fn mark(owner: payload::Owner&, m: Module&) -> Error {
    var needed = false;
    for node, index in m.nodes { if node.tag == core::Tag.project && selectedLater(m, index as! u32) { needed = true; break; } }
    if !needed { return Error.none; }
    var pass = Pass { .. };
    pass.steps.push(Step {..});
    pass.sources.push(Source { origin: Origin.parameter, .. });
    pass.first_sources.resize(m.bindings.len, 0);
    collect(pass, m);
    for index in 0..m.nodes.len {
        let node = m.nodes[index];
        if node.tag != core::Tag.project || !selectedLater(m, index as! u32) { continue; }
        var lender = if isBorrowed(pass, m, node.a) { core::is_borrowed } else if pass.alternatives.len == 0 { core::not_borrowed } else { saveAlternatives(pass, m, node.c) };
        if lender != core::not_borrowed && isAdapterTry(m, index as! u32) { lender = core::not_borrowed; }
        m.nodes[index].c = lender;
    }
    if pass.extra.len != 0 {
        let extra, error = payload::copy<u32>(owner, pass.extra[..]);
        if error != Error.none { return error; }
        m.extra = extra;
    }
    return Error.none;
}
