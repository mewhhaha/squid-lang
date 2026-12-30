// Functions that never run while a `fork` may roll back.
//
// A module that uses `fork` journals writes and gives up optimizations that
// reuse or resize storage. A function needs that treatment only when a fork
// body can reach it, or when it can reach a fork itself: every other
// activation starts and ends with no journal open. This whole-program walk
// over typed Core finds the functions outside both sets.
//
// Calls whose target the walk cannot name go through the `unknown` vertex,
// which leads to every function that can be called without being named.
namespace squid_direct_fork_reach;
namespace core = squid_check_core;
namespace types = squid_check_types;
namespace map = squid_direct_map;
namespace iface = squid_reuse_principal_interface;
namespace receivers = squid_check_borrowed_receivers;
import std;
import check.borrowed_receivers;
import check.core;
import check.types;
import check.uniqueness;
import direct.map;
import reuse.principal_interface;

type Module = core::Module;
type BindingRef = core::BindingRef;

let unknown: u32 = 0;
// Reaches the implementation of every overloaded operator. Operators can be
// applied to elements inside an array comparison, so every body leads here.
let operators: u32 = 1;
let first_body: u32 = 2;

struct Edge { from: u32, to: u32 }
root struct Graph {
    vertices: map::U64Map = map::U64Map {},
    members: map::U64Map = map::U64Map {},
    member_arity: map::U64Map = map::U64Map {},
    called: map::U64Map = map::U64Map {},
    edges: Edge[>..] = [],
    has_fork: u8[>..] = [],
    count: u32 = 2
}

inline fn key(unit: u32, id: u32) -> u64 { return ((unit as u64) << 32) | id; }
// Closures share the table with bindings. Neither index reaches the top bit.
inline fn closureKey(unit: u32, node: u32) -> u64 { return key(unit, node | 0x80000000); }

fn spellingKey(name: const u8[:]) -> u64 {
    var h: u64 = 0xcbf29ce484222325;
    for byte in name { h = (h ^ byte) * 0x100000001b3; }
    return h;
}
fn resolve(units: const Module[:], unit: u32, target: BindingRef) -> BindingRef, bool {
    var current = BindingRef { if target.unit == 0 { unit } else { target.unit }, target.binding };
    for step in 0..64 {
        if current.unit == 0 || current.unit > units.len { return current, false; }
        let binding = units[current.unit - 1].binding(current.binding);
        if binding.kind != iface::Kind.external { return current, true; }
        current = BindingRef { if binding.target.unit == 0 { current.unit } else { binding.target.unit }, binding.target.binding };
    }
    return current, false;
}
fn vertexOf(graph: const Graph&, units: const Module[:], unit: u32, target: BindingRef) -> u32, bool {
    let found, known = resolve(units, unit, target);
    if !known { return unknown, false; }
    return graph.vertices.get(key(found.unit, found.binding));
}
fn link(graph: Graph&, from: u32, to: u32) { if from != to { graph.edges.push(Edge { from, to }); } }

fn memberVertex(graph: Graph&, name: const u8[:]) -> u32 {
    let spelling = spellingKey(name);
    let found, known = graph.members.get(spelling);
    if known { return found; }
    let vertex = graph.count;
    graph.count += 1;
    graph.members.put(spelling, vertex);
    return vertex;
}
fn bodyArity(units: const Module[:], unit: u32, target: BindingRef) -> u32, bool {
    let found, known = resolve(units, unit, target);
    if !known { return 0, false; }
    let body .= units[found.unit - 1].body(found.binding);
    if !body || body.root == 0 || !body.is_function { return 0, false; }
    return body.parameters.len, true;
}
fn recordMemberArity(graph: Graph&, units: const Module[:], unit: u32, mv: u32, target: BindingRef) {
    let arity, ok = bodyArity(units, unit, target);
    let effective = if ok { arity } else { 0 };
    let prev, has = graph.member_arity.get(mv as u64);
    if !has || effective < prev { graph.member_arity.put(mv as u64, effective); }
}
fn linkMember(graph: Graph&, m: const Module&, from: u32, field: u32) {
    let name = m.fieldSpelling(field);
    if name.present {
        link(graph, from, memberVertex(graph, name.value));
        // Default iterable dispatch in `emit.goose` can resolve `drive_steps`
        // through `drive_suffix` / `stream_from` / `iter` and `stream_from`
        // through `drive_steps` / `iter`.
        if name.value == "drive_steps" {
            link(graph, from, memberVertex(graph, "drive_suffix"));
            link(graph, from, memberVertex(graph, "stream_from"));
            link(graph, from, memberVertex(graph, "iter"));
        } else if name.value == "stream_from" {
            link(graph, from, memberVertex(graph, "drive_steps"));
            link(graph, from, memberVertex(graph, "iter"));
        }
    }
    else { link(graph, from, unknown); }
}

fn holdsFunction(m: const Module&, id: u32) -> bool { return m.types.node(m.typeOf(id)).tag == types::Tag.function; }

fn isReverseOperator(name: const char[:]) -> bool {
    return name == "radd" || name == "rsub" || name == "rmul" || name == "rdiv" || name == "rrem";
}

fn memberMinArity(graph: const Graph&, m: const Module&, field: u32) -> u32, bool {
    let name = m.fieldSpelling(field);
    if !name.present { return 0, false; }
    if name.value == "drive_steps" || name.value == "stream_from" { return 0, false; }
    let mv, has_mv = graph.members.get(spellingKey(name.value));
    if !has_mv { return 0, false; }
    return graph.member_arity.get(mv as u64);
}

// Whether the scan links every function that applying one more argument to
// `callee` can invoke. Extra arguments beyond the head's declared parameters
// invoke a returned function and must keep the `unknown` edge.
fn namedCallee(graph: const Graph&, units: const Module[:], m: const Module&, callee: u32) -> bool {
    var args: u32 = 1;
    var id = callee;
    while m.node(id).tag == core::Tag.apply { args += 1; id = m.node(id).a; }
    let n = m.node(id);
    match n.tag {
        closure => {
            var cap: u32 = 1;
            var cur = m.closure(id).body;
            while cur != 0 && m.node(cur).tag == core::Tag.closure { cap += 1; cur = m.closure(cur).body; }
            return args <= cap;
        },
        primitive_function, constructor_function => { return true; },
        reference => {
            let ref = m.reference(id);
            if ref.unit == 0 {
                let kind = m.binding(ref.binding).kind;
                if kind == iface::Kind.local || kind == iface::Kind.parameter { return false; }
            }
            let arity, ok = bodyArity(units, m.unit, ref);
            return ok && args <= arity;
        },
        // Without a dispatch signature this reads a field that holds a function.
        project => {
            if m.dispatchSignature(id) == 0 || receivers::selected(m, id) != receivers::Selection.method { return false; }
            let arity, ok = memberMinArity(graph, m, m.projection(n.b).field);
            return ok && (1 + args) <= arity;
        },
        // `associated` already carries two arguments (`n.a` and `n.b`).
        associated => {
            if n.c == 0 { return false; }
            let arity, ok = memberMinArity(graph, m, n.c);
            return ok && (2 + args) <= arity;
        },
        _ => { return false; },
    }
}

// The member that an application calls within its declared parameters, when
// its receiver has no field with that name. Every associated and trait member
// with the name is behind its vertex, so calling it directly leads nowhere else.
fn calledMember(graph: const Graph&, m: const Module&, callee: u32) -> u32 {
    var args: u32 = 1;
    var id = callee;
    while m.node(id).tag == core::Tag.apply { args += 1; id = m.node(id).a; }
    let n = m.node(id);
    if n.tag != core::Tag.project || m.dispatchSignature(id) == 0 || receivers::selected(m, id) != receivers::Selection.method { return 0; }
    let arity, ok = memberMinArity(graph, m, m.projection(n.b).field);
    return if ok && (1 + args) <= arity { id } else { 0 };
}

fn scanBody(graph: Graph&, units: const Module[:], m: const Module&, root: u32, vertex: u32, pending: u32[>..<]&) {
    pending.clear();
    pending.push(root);
    while pending.len != 0 {
        let id = pending.pop();
        if id == 0 { continue; }
        let n = m.node(id);
        match n.tag {
            constant, primitive_function, constructor_function, type_same, type_constructor, panic,
            scalar, logical, if_value, block_, suite, bind, return_, if_stmt, product, record, construct,
            match_, pattern_bind, update, array, loop_, break_, storage, spark, trace => {},
            reference => {
                let ref = m.reference(id);
                let target, known = vertexOf(graph, units, m.unit, ref);
                if known {
                    // A function used as a value can be called from anywhere.
                    link(graph, vertex, target);
                    link(graph, unknown, target);
                } else if holdsFunction(m, id) {
                    // A callback in a local, a field or an array can go straight
                    // to a primitive.
                    link(graph, vertex, unknown);
                }
            },
            call => {
                let target, known = vertexOf(graph, units, m.unit, m.call(id).target);
                link(graph, vertex, if known { target } else { unknown });
            },
            project => {
                let receiver = m.types.node(m.typeOf(n.a)).tag;
                if receiver != types::Tag.record && receiver != types::Tag.product { linkMember(graph, m, vertex, m.projection(n.b).field); }
                // The application of a called member was scanned before it.
                if map::contains(graph.called, key(m.unit, id)) { linkMember(graph, m, vertex, m.projection(n.b).field); }
                else if holdsFunction(m, id) { link(graph, vertex, unknown); }
            },
            array_op => { if holdsFunction(m, id) { link(graph, vertex, unknown); } },
            associated => { if n.c != 0 { linkMember(graph, m, vertex, n.c); } },
            apply => {
                if !namedCallee(graph, units, m, n.a) { link(graph, vertex, unknown); }
                let member = calledMember(graph, m, n.a);
                if member != 0 { graph.called.put(key(m.unit, member), 1); }
            },
            closure => {
                link(graph, unknown, vertex);
                pending.push(m.closure(id).body);
                graph.vertices.put(closureKey(m.unit, id), vertex);
            },
            fork_ => { graph.has_fork[vertex] = 1; },
            // Handlers, providers and reflection run code the walk does not name.
            _ => { link(graph, vertex, unknown); link(graph, unknown, vertex); },
        }
        squid_check_uniqueness::appendChildren(pending, m, id);
    }
}

// Marks every vertex that `marks` leads to, following edges backwards when
// `reverse` is set.
fn spread(edges: const Edge[:], count: u32, marks: u8[>..]&, reverse: bool) {
    var starts: u32[>..<] = [];
    starts.resize((count as i64) + 1, 0);
    for edge in edges { starts[(if reverse { edge.to } else { edge.from }) + 1] += 1; }
    for at in 0..(count as i64) { starts[at + 1] += starts[at]; }
    var next: u32[>..<] = [];
    next.append(starts[..]);
    var targets: u32[>..<] = [];
    targets.resize(edges.len, 0);
    for edge in edges {
        let from = if reverse { edge.to } else { edge.from };
        targets[next[from]] = if reverse { edge.from } else { edge.to };
        next[from] += 1;
    }
    var pending: u32[>..<] = [];
    for at in 0..(count as i64) { if marks[at] != 0 { pending.push(at as u32); } }
    while pending.len != 0 {
        let vertex = pending.pop();
        for target in targets[starts[vertex]..starts[vertex + 1]] {
            if marks[target] == 0 { marks[target] = 1; pending.push(target); }
        }
    }
}

// Fills `free` with the bindings and closures that no fork can affect.
// Returns a digest of the bindings for comparing two versions of a program.
fn analyze(units: const Module[:], free: map::U64Map&) -> u64 {
    free.clear();
    var graph = Graph {};
    for m in units {
        for body in m.bodies {
            if body.root == 0 { continue; }
            graph.vertices.put(key(m.unit, body.binding), graph.count);
            graph.count += 1;
        }
    }
    let bodies = graph.count;
    graph.has_fork.resize(bodies, 0);
    // Index every associated method and trait value implementation before
    // scanning bodies so arity bounds are complete for every member spelling.
    for m in units {
        for method in m.associated {
            let target, known = vertexOf(graph, units, m.unit, method.target);
            var is_rev = false;
            if method.member != 0 {
                let name = m.fieldSpelling(method.member);
                if name.present {
                    let mv = memberVertex(graph, name.value);
                    recordMemberArity(graph, units, m.unit, mv, method.target);
                    if known { link(graph, mv, target); }
                    is_rev = isReverseOperator(name.value);
                }
            }
            if !known { continue; }
            link(graph, unknown, target);
            if method.operator != types::Operator.none || method.member == 0 || is_rev { link(graph, operators, target); }
        }
        for impl_ in m.implementations {
            for member in m.implementation_members[impl_.members.start..impl_.members.start + impl_.members.len] {
                if member.kind != iface::ImplementationMemberKind.value { continue; }
                let target_ref = BindingRef { if member.target.unit == 0 { m.unit } else { member.target.unit }, member.target.binding };
                let target, known = vertexOf(graph, units, m.unit, target_ref);
                if member.name != 0 {
                    let name = m.fieldSpelling(member.name);
                    if name.present {
                        let mv = memberVertex(graph, name.value);
                        recordMemberArity(graph, units, m.unit, mv, target_ref);
                        if known { link(graph, mv, target); }
                    }
                }
                if !known { continue; }
                link(graph, unknown, target);
            }
        }
    }
    var pending: u32[>..<] = [];
    for m in units {
        for body in m.bodies {
            if body.root == 0 { continue; }
            let vertex, _ = graph.vertices.get(key(m.unit, body.binding));
            link(graph, vertex, operators);
            // The host can call an export while it runs an import.
            if body.exported { link(graph, unknown, vertex); }
            scanBody(graph, units, m, body.root, vertex, pending);
        }
    }
    let count = graph.count;
    var before: u8[>..] = [];
    var after: u8[>..] = [];
    before.append(graph.has_fork[..]);
    before.resize(count, 0);
    after.append(before[..]);
    spread(graph.edges[..], count, before, true);
    spread(graph.edges[..], count, after, false);
    var digest: u64 = 0;
    for m in units {
        for body in m.bodies {
            if body.root == 0 { continue; }
            let id = key(m.unit, body.binding);
            let vertex, _ = graph.vertices.get(id);
            if before[vertex] != 0 || after[vertex] != 0 { continue; }
            free.put(id, 1);
            digest += map::mixed(id);
        }
        for node, at in m.nodes {
            if node.tag != core::Tag.closure { continue; }
            let id = closureKey(m.unit, at as u32);
            let vertex, known = graph.vertices.get(id);
            if known && before[vertex] == 0 && after[vertex] == 0 { free.put(id, 1); }
        }
    }
    return digest;
}
