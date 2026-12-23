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
// can also depend on the type. The mark then names that member, and the
// backend asks about it first.
namespace squid_check_borrowed_receivers;
namespace core = squid_check_core;
namespace types = squid_check_types;
namespace storage = squid_check_storage_types;
namespace collections = squid_backend_collection_ops;
import std;
import dictionary;
import check.core;
import check.types;
import check.storage_types;
import check.uniqueness;
import backend.collection_ops;
import parse.ast;

type Module = core::Module;

// Lenders are `core::not_borrowed`, `core::is_borrowed`, or the member that
// has to be a field, as `core::borrowed_if_field` plus its node.
enum Source {
    none,
    parameter,
    value { node: u32 },
    // One of two values, by control flow.
    either { left: u32, right: u32 }
}
root struct Pass {
    sources: Source[>..<] = [],
    lenders: u32[>..<] = [],
    // 0 not asked, 1 being answered, 2 answered.
    states: u8[>..<] = [],
    // The first value a block returns, by the block's node.
    results: dictionary<u32, u32> = dictionary<u32, u32> {},
    next_results: dictionary<u32, u32> = dictionary<u32, u32> {},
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
fn define(self_: Pass&, binding: u32, source: Source) {
    if binding != 0 && binding < self_.sources.len { self_.sources[binding] = source; }
}
// The names in `pattern` are parts of `node`.
recursive fn definePattern(self_: Pass&, m: const Module&, pattern: u32, node: u32, depth: i64) {
    if pattern == 0 || pattern >= m.patterns.len || depth > 64 { return; }
    let shape = m.pattern(pattern);
    if shape.tag == core::PatternTag.bind { define(self_, shape.a, Source.value { node }); return; }
    if shape.tag == core::PatternTag.product {
        let children = m.patternChildren(pattern);
        let parts = m.node(node).tag == core::Tag.product && m.children(node).len == children.len;
        for child, index in children { definePattern(self_, m, child, if parts { m.children(node)[index] } else { node }, depth + 1); }
        return;
    }
    if shape.tag == core::PatternTag.collection {
        for child, index in m.patternChildren(pattern) {
            // The rest of a `~[T]` is a new sequence.
            if shape.c != 0 && (index as! u32) + 1 == shape.c && storage::isOwnedSeq(m.types, m.pattern(child).ty) { continue; }
            definePattern(self_, m, child, node, depth + 1);
        }
        return;
    }
    if shape.tag == core::PatternTag.constructor || shape.tag == core::PatternTag.record_payload {
        definePattern(self_, m, shape.b, node, depth + 1);
    }
}
fn collect(self_: Pass&, m: const Module&) {
    for body, index in m.bodies {
        if index == 0 || body.root == 0 || !body.is_function { continue; }
        let own = m.bindings[body.binding].capability_parameters.own;
        for parameter, position in m.bodyParameters(body) {
            if position < 32 && (own >> (position as! u32)) & 1 != 0 { continue; }
            define(self_, parameter.binding, Source.parameter);
        }
    }
    for node, index in m.nodes {
        let id = index as! u32;
        match node.tag {
            closure => {
                let info = m.closure(id);
                if !takesOver(m, info.function_type) && !takesOver(m, node.ty) { define(self_, info.parameter.binding, Source.parameter); }
            },
            bind => { if node.a != 0 { define(self_, node.a, Source.value { node.b }); } },
            pattern_bind => { definePattern(self_, m, node.a, node.b, 0); },
            return_ => {
                let first .= self_.results.get(node.b);
                if first { let earlier: u32 = first; self_.next_results.insert(id, earlier); }
                self_.results.insert(node.b, id);
            },
            // `self` in `r.items := self.push 1` is a part of `r`.
            update => { let info = m.updateInfo(id); define(self_, info.self_binding, Source.value { info.root }); },
            match_ => {
                let inputs = m.matchInputs(id);
                for arm in m.matchArms(id) {
                    for row in m.armRows(arm) {
                        for pattern, at in m.rowPatterns(row) { if at < inputs.len { definePattern(self_, m, pattern, inputs[at], 0); } }
                    }
                }
            },
            _ => {},
        }
    }
    for merge in m.merges { define(self_, merge.result, Source.either { merge.then_binding, merge.else_binding }); }
    for carry in m.loop_carries {
        define(self_, carry.iteration, Source.either { carry.incoming, carry.backedge });
        define(self_, carry.outgoing, Source.either { carry.incoming, carry.backedge });
    }
}
fn joined(left: u32, right: u32) -> u32 {
    if left == core::is_borrowed || right == core::not_borrowed { return left; }
    return if right == core::is_borrowed || left == core::not_borrowed { right } else { left };
}
recursive fn lenderOfBinding(self_: Pass&, m: const Module&, binding: u32, depth: i64) -> u32 {
    if binding == 0 || binding >= self_.sources.len || depth > 512 { return core::not_borrowed; }
    if self_.states[binding] != 0 { return self_.lenders[binding]; }
    self_.states[binding] = 1;
    var result = core::not_borrowed;
    match self_.sources[binding] {
        none => {},
        parameter => { result = core::is_borrowed; },
        value s => { result = lenderOf(self_, m, s.node, depth + 1); },
        either s => { result = joined(lenderOfBinding(self_, m, s.left, depth + 1), lenderOfBinding(self_, m, s.right, depth + 1)); },
    }
    self_.states[binding] = 2;
    self_.lenders[binding] = result;
    return result;
}
// The value that field access `id` reads out of a record written in this
// function, or 0.
fn recordPart(self_: const Pass&, m: const Module&, id: u32) -> u32 {
    let access = m.node(id);
    var node = access.a;
    for hop in 0..32 {
        let binding = m.localBinding(node);
        if binding == 0 || binding >= self_.sources.len { break; }
        match self_.sources[binding] { value s => { node = s.node; }, _ => { return 0; }, }
    }
    if m.node(node).tag != core::Tag.record { return 0; }
    let shape = m.types.node(m.typeOf(node));
    let values = m.children(node);
    if shape.tag != types::Tag.record || values.len != shape.b { return 0; }
    for value, index in values { if m.types.recordField(shape, index as! u32).name == m.projection(access.b).field { return value; } }
    return 0;
}
recursive fn lenderOf(self_: Pass&, m: const Module&, id: u32, depth: i64) -> u32 {
    if id == 0 || depth > 512 { return core::not_borrowed; }
    let n = m.node(id);
    match n.tag {
        reference => { return lenderOfBinding(self_, m, m.localBinding(id), depth + 1); },
        project => {
            let part = recordPart(self_, m, id);
            if part != 0 { return lenderOf(self_, m, part, depth + 1); }
            let receiver = lenderOf(self_, m, n.a, depth + 1);
            // A field that is known here can still carry a signature.
            if receiver == core::not_borrowed || m.dispatchSignature(id) == 0 || m.projectionVariants(n.b).len != 0 { return receiver; }
            return if selectedLater(m, id) { core::borrowed_if_field + id } else { core::not_borrowed };
        },
        array_op => { return if m.arrayOperation(id) == collections::Op.get { lenderOf(self_, m, m.children(id)[0], depth + 1) } else { core::not_borrowed }; },
        if_value => { return joined(lenderOf(self_, m, n.b, depth + 1), lenderOf(self_, m, n.c, depth + 1)); },
        match_ => {
            var result = core::not_borrowed;
            for arm in m.matchArms(id) { result = joined(result, lenderOf(self_, m, arm.body, depth + 1)); }
            return result;
        },
        block_ => {
            var result = core::not_borrowed;
            var at .= self_.results.get(id);
            while at {
                let exit: u32 = at;
                result = joined(result, lenderOf(self_, m, m.node(exit).a, depth + 1));
                at .= self_.next_results.get(exit);
            }
            return result;
        },
        _ => { return core::not_borrowed; },
    }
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
fn mark(m: Module&) {
    var needed = false;
    for node, index in m.nodes { if node.tag == core::Tag.project && selectedLater(m, index as! u32) { needed = true; break; } }
    if !needed { return; }
    var pass = Pass { .. };
    pass.sources.resize(m.bindings.len, Source.none);
    pass.lenders.resize(m.bindings.len, core::not_borrowed);
    pass.states.resize(m.bindings.len, 0);
    collect(pass, m);
    for index in 0..m.nodes.len {
        let node = m.nodes[index];
        if node.tag != core::Tag.project || !selectedLater(m, index as! u32) { continue; }
        let lender = lenderOf(pass, m, node.a, 0);
        m.nodes[index].c = if lender != core::not_borrowed && isAdapterTry(m, index as! u32) { core::not_borrowed } else { lender };
    }
}
