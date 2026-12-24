// Closures whose body can jump to a named function with `return[name]`.
//
// The jump needs the label of the function it names, so such a closure only
// works where the backend copies its body into that function. A closure that
// captures another one of them counts too: its copy calls the other.
namespace squid_direct_leaving_closures;
namespace core = squid_check_core;
namespace types = squid_check_types;
namespace map = squid_direct_map;
import std;
import check.core;
import check.types;
import check.uniqueness;
import direct.map;

type Module = core::Module;

inline fn key(unit: u32, node: u32) -> u64 { return ((unit as u64) << 32) | node; }

// `return[do]` ends a block of the same function.
fn leaves(m: const Module&, id: u32) -> bool {
    let n = m.node(id);
    if n.tag != core::Tag.return_ || n.c != 1 { return false; }
    let target = m.fieldSpelling(n.b);
    return target.present && target.value != "do";
}

fn hasJump(m: const Module&, body: u32, pending: u32[>..<]&) -> bool {
    pending.clear();
    pending.push(body);
    while pending.len != 0 {
        let id = pending.pop();
        if id == 0 { continue; }
        if leaves(m, id) { return true; }
        if m.node(id).tag == core::Tag.closure { pending.push(m.closure(id).body); }
        else { squid_check_uniqueness::appendChildren(pending, m, id); }
    }
    return false;
}

// Whether the type shows a function, on its own or in a tuple, a record, a
// type of this module or an argument such as `Maybe (U32 -> U32)`.
fn canHoldFunction(m: const Module&, ty: types::Id) -> bool {
    var seen = map::U64Map {};
    var pending: types::Id[>..<] = [];
    pending.push(ty);
    var steps: i64 = 0;
    while pending.len != 0 {
        let at = pending.pop();
        if seen.contains(at as u64) { continue; }
        seen.put(at as u64, 1);
        // A type can contain itself with an ever larger argument.
        steps += 1;
        if steps > 4096 { return true; }
        let n = m.types.node(at);
        match n.tag {
            function => { return true; },
            usage, forall, array, list => { pending.push(n.a); },
            product => { for item in m.types.extra[n.a..n.a + n.b] { pending.push(item); } },
            record => { for field in 0..(n.b as i64) { pending.push(m.types.recordField(n, field).ty); } },
            nominal => {
                for item in m.types.nominalArguments(n) { pending.push(item); }
                for nominal, i in m.nominals {
                    if nominal.identity.unit != n.a || nominal.identity.decl != n.b { continue; }
                    for constructor in m.nominalConstructors(i as u32) {
                        let payload = m.constructor(constructor).payload;
                        if payload != 0 { pending.push(payload); }
                    }
                    break;
                }
            },
            _ => {},
        }
    }
    return false;
}

fn givesValue(tag: core::Tag) -> bool {
    match tag {
        call, apply, associated, contract_method, scalar, logical, storage, array_op, project => { return true; },
        _ => { return false; },
    }
}

// Whether a value can be, or hold, one of the closures found so far, such as
// `if ready then stop else next` or a partial application of `stop`.
fn holdsLeaving(m: const Module&, value: u32, found: const map::U64Map&, bindings: const map::U64Map&, pending: u32[>..<]&) -> bool {
    pending.clear();
    pending.push(value);
    while pending.len != 0 {
        let id = pending.pop();
        if id == 0 { continue; }
        let tag = m.node(id).tag;
        // `stop n` can only leave while it runs, not through its result.
        if givesValue(tag) && !canHoldFunction(m, m.typeOf(id)) { continue; }
        if tag == core::Tag.closure {
            if found.contains(key(m.unit, id)) { return true; }
        } else if tag == core::Tag.reference {
            let target = m.reference(id);
            if target.unit == 0 && bindings.contains(target.binding) { return true; }
        } else { squid_check_uniqueness::appendChildren(pending, m, id); }
    }
    return false;
}

fn analyze(units: const Module[:], found: map::U64Map&) {
    var pending: u32[>..<] = [];
    for m in units {
        var closures: u32[>..<] = [];
        var binds: u32[>..<] = [];
        var jumps = false;
        for at in 1..m.nodes.len {
            let id = at as u32;
            let tag = m.node(id).tag;
            if tag == core::Tag.closure { closures.push(id); }
            else if tag == core::Tag.bind {
                if m.node(id).b != 0 { binds.push(id); }
            }
            else { jumps = jumps || leaves(m, id); }
        }
        if !jumps { continue; }
        var holders: u32[>..<] = [];
        for id in binds {
            if canHoldFunction(m, m.typeOf(m.node(id).b)) { holders.push(id); }
        }
        for id in closures {
            if hasJump(m, m.closure(id).body, pending) { found.put(key(m.unit, id), 1); }
        }
        // Bindings that hold one, and closures that capture such a binding.
        var bindings = map::U64Map {};
        var changed = true;
        while changed {
            changed = false;
            for id in holders {
                let n = m.node(id);
                if bindings.contains(n.a) || !holdsLeaving(m, n.b, found, bindings, pending) { continue; }
                bindings.put(n.a, 1);
                changed = true;
            }
            if !changed { break; }
            for id in closures {
                if found.contains(key(m.unit, id)) { continue; }
                for captured in m.closureCaptures(id) {
                    if bindings.contains(captured) { found.put(key(m.unit, id), 1); break; }
                }
            }
        }
    }
}
