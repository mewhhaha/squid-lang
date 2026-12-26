// Lambda set inference (docs/compiler/LAMBDA_SETS.md).
//
// A whole-program, unification-based analysis over typed Core that finds,
// for every node (and global / composite field) producing a function value,
// the finite set of lambdas the value may be: closure literals, named
// functions partially applied to `k` arguments, primitives and constructor
// functions. Named functions are solved per strongly connected component
// and generalized: every call or reference instantiates a copy of the
// callee's summary graph, as LSS instantiates generalized lambda-set
// variables. Values that reach forms the pass does not model are `top`
// (unknown lambdas). Compact results are extracted into `g.s.ls_*` and the
// temporary graph is freed when `analyze` returns.
namespace squid_direct_lambda_sets;
namespace collections = squid_backend_collection_ops;
namespace core = squid_check_core;
namespace storage = squid_check_storage_types;
namespace types = squid_check_types;
namespace emit = squid_direct_emit;
namespace wasmty = squid_direct_types;
namespace iface = squid_reuse_principal_interface;
import std;
import phase_profile;
import check.core;
import check.types;
import check.storage_ops;
import check.storage_types;
import backend.collection_ops;
import reuse.principal_interface;
import support.native;
import direct.emit;
import direct.types;
import direct.map;
import direct.writer;

type Generator = emit::Generator;
type Module = core::Module;
type BindingRef = core::BindingRef;
type TId = types::Id;
type Ty = u32;
type LambdaMember = emit::LambdaMember;
type U64Map = squid_direct_map::U64Map;

// Structural selectors. A record field uses its global field name, a
// product item its index.
let SEL_FIELD: u32 = 0x10000000;
let SEL_INDEX: u32 = 0x20000000;
let SEL_ELEM: u32 = 0x30000000;
let SEL_PARAM: u32 = 0x40000000;
let SEL_RESULT: u32 = 0x50000000;

let FLAG_TOP: u8 = 1;
let FLAG_GLOBAL: u8 = 2;
let FLAG_RECEIVER: u8 = 4;

let KIND_CLOSURE: u8 = 1;
let KIND_NAMED: u8 = 2;
let KIND_PRIMITIVE: u8 = 3;
let KIND_CONSTRUCTOR: u8 = 4;

// A lambda that the backend must not rebuild outside its creation context.
let LAMBDA_UNSAFE: u8 = 1;

let GLOBAL_FUNCTION: u8 = 1;
let GLOBAL_CONST: u8 = 2;
let GLOBAL_PRIMITIVE: u8 = 3;

// Sets larger than this are not dispatched.
let DISPATCH_LIMIT: u32 = 8;
// Retain closed membership independently of the size of emitted switches.
let FACT_LIMIT: u32 = 32;
let VERTEX_BUDGET: i64 = 16000000;

// Packed union-find vertex, ring nodes, touched-node list, and final-set entry.
struct Vertex {
    parent: u32 = 0,
    size: u32 = 1,
    members: u32 = 0,
    edges: u32 = 0,
    copies: u32 = 0,
    epoch: u32 = 0,
    copy: u32 = 0,
    fin: u32 = 0,
    flags: u8 = 0,
}
struct MemberNode { next: u32 = 0, lambda: u32 = 0 }
struct EdgeNode { next: u32 = 0, sel: u32 = 0, target: u32 = 0 }
struct CopyNode { next: u32 = 0, vertex: u32 = 0 }
struct TouchedNode { key: u64 = 0, vertex: u32 = 0 }
struct FinEntry {
    state: u8 = 0,
    top: bool = false,
    count: u32 = 0,
    out_off: u32 = 0,
    members: u32[32] = [0; 32],
    loss: u8 = 0,
}

struct Global {
    unit: u32 = 0,
    binding: u32 = 0,
    body_at: u32 = 0,
    root: u32 = 0,
    result: u32 = 0,
    component: u32 = 0,
    edge_start: u32 = 0,
    edge_len: u32 = 0,
    visit_index: u32 = 0,
    low_link: u32 = 0,
    kind: u8 = 0,
    param_count: u16 = 0,
    done: bool = false,
    reachable: bool = false,
    has_higher_order: bool = false,
    signature_holds: bool = false,
    on_stack: bool = false,
}

// Per-unit pre-scan tables populated incrementally on MAIN during gatherPersistent
// while check workers are still running.
let PRE_EV_REF_LOCAL: u8 = 1;
let PRE_EV_REF_EXT: u8 = 2;
let PRE_EV_CALL: u8 = 3;
let PRE_EV_METHOD_PROJ: u8 = 4;
let PRE_EV_ASSOC: u8 = 5;
let PRE_EV_RESULT_ASSOC: u8 = 6;
let PRE_EV_CONTRACT_METHOD: u8 = 7;
let PRE_EV_SCALAR_OP: u8 = 8;
let PRE_EV_HOLDS_TY: u8 = 9;

struct PreEvent {
    tag: u8 = 0,
    flags: u8 = 0,
    a: u32 = 0,
    b: u32 = 0,
    c: u32 = 0,
}
struct PreBody {
    ev_start: u32 = 0,
    ev_len: u32 = 0,
    ho: bool = false,
    sig_holds: u8 = 0,
}
struct PreUnit {
    scanned: bool = false,
    types_alloc: bool = false,
    types_done: bool = false,
    nodes_len: i64 = 0,
    bodies_len: i64 = 0,
    projs_len: i64 = 0,
    types_len: i64 = 0,
    proj_start: u32 = 0,
    type_start: u32 = 0,
    body_start: u32 = 0,
    tag_ev_start: u32 = 0,
    tag_ev_len: u32 = 0,
}

var pre_lss_token: u64 = 0;
var pre_active_token: u64 = 0;
var pre_units: PreUnit[>..<] = [];
var pre_bodies: PreBody[>..<] = [];
var pre_events: PreEvent[>..<] = [];
var pre_proj_is_field: u8[>..<] = [];
var pre_type_memo: u8[>..<] = [];
var pre_nom_index: U64Map = U64Map {};
var pre_nom_unit: u32[>..<] = [];
var pre_nom_idx: u32[>..<] = [];
var pre_nom_memo: u8[>..<] = [];
var pre_work: u32[>..<] = [];
var pre_pat_work: u32[>..<] = [];

// Temporary whole-program analysis state, freed automatically when `analyze` returns.
root struct Analyzer {
    // ---- Lambdas ----
    lambdas: LambdaMember[>..] = [],
    lam_index: U64Map = U64Map {},

    // ---- Value graph (union-find) ----
    verts: Vertex[>..] = [],
    epoch: u32 = 0,

    // Circular member, edge, and copy rings.
    members: MemberNode[>..] = [],
    edges: EdgeNode[>..] = [],
    copies: CopyNode[>..] = [],

    // Flat unit-offset dense tables replacing U64Maps for nodes, bindings, globals, and types.
    unit_node_off: u32[>..] = [],
    node_v: u32[>..<] = [],
    touched_nodes: TouchedNode[>..] = [],
    unit_bind_off: u32[>..] = [],
    unit_bind_len: u32[>..] = [],
    binding_v: u32[>..<] = [],
    global_idx: u32[>..<] = [],
    unit_type_off: u32[>..] = [],
    type_memo_buf: u8[>..<] = [],
    unit_proj_off: u32[>..] = [],
    proj_is_field: u8[>..<] = [],

    nom_index: U64Map = U64Map {},
    nom_unit: u32[>..] = [],
    nom_idx: u32[>..] = [],
    nom_memo: u8[>..] = [],
    with_cells: U64Map = U64Map {},

    // Unresolved dynamic dispatch observers (for sound markUnknownCallers).
    unresolved_members: U64Map = U64Map {},
    unresolved_member_list: u32[>..] = [],
    unresolved_contracts: U64Map = U64Map {},
    unresolved_contract_list: u64[>..] = [],
    entry_target_gis: u32[>..] = [],
    all_associated_ops: bool = false,
    all_members_unresolved: bool = false,

    // Reachability & dynamic-dispatch expansion indexes (unit-owned).
    assoc_name_heads: U64Map = U64Map {},
    assoc_name_gi: u32[>..] = [],
    assoc_name_next: u32[>..] = [],
    assoc_op_gis: u32[>..] = [],
    impl_contract_heads: U64Map = U64Map {},
    impl_contract_gi: u32[>..] = [],
    impl_contract_next: u32[>..] = [],
    impl_member_heads: U64Map = U64Map {},
    impl_member_gi: u32[>..] = [],
    impl_member_next: u32[>..] = [],
    all_dispatch_gis: u32[>..] = [],
    expanded_members: U64Map = U64Map {},
    expanded_contracts: U64Map = U64Map {},
    expanded_ops: bool = false,
    expanded_all_dispatch: bool = false,
    reach_q: u32[>..<] = [],

    // Lazy name index for labeled returns.
    gl_name_indexed: bool = false,
    gl_name_heads: U64Map = U64Map {},
    gl_name_next: u32[>..] = [],

    // ---- Globals and components ----
    globals: Global[>..] = [],
    gl_edges: u32[>..] = [],
    current_component: u32 = 0,

    // ---- Tarjan SCC ----
    tj_stack: u32[>..<] = [],
    tj_call: u32[>..<] = [],
    tj_next: u32[>..<] = [],
    components: u32[>..<] = [],
    component_start: u32[>..<] = [],

    // ---- Scratch ----
    pending_a: u32[>..<] = [],
    pending_b: u32[>..<] = [],
    scratch_edges: u32[>..<] = [],
    work: u32[>..<] = [],
    arg_stack: u32[>..<] = [],
    do_blocks: u32[>..<] = [],
    open_closures: u32[>..<] = [],
    current_result: u32 = 0,
    current_owner_unit: u32 = 0,
    current_owner: u32 = 0,
    with_depth: u32 = 0,
    poly_depth: u32 = 0,
    comptime_depth: u32 = 0,
    over_budget: bool = false,

    // ---- Final set memoization ----
    fins: FinEntry[>..] = [],
}

inline fn key(high: u32, low: u32) -> u64 { return ((high as u64) << 32) | (low as u64); }

// ---- Backend queries (read-only over g.s.ls_*) --------------------------

inline fn active(g: const Generator&) -> bool { return g.s.ls_ready; }

inline fn setOfMap(g: const Generator&, map: const U64Map&, k: u64) -> u32, u32 {
    if !g.s.ls_ready { return 0, 0; }
    let code, found = squid_direct_map::get(map, k);
    if !found || code == 0 { return 0, 0; }
    let at = (code - 1) as i64;
    return (at + 1) as u32, g.s.ls_sets[at];
}
inline fn setOf(g: const Generator&, unit: u32, node: u32, known: u32 = 0) -> u32, u32 {
    if known != 0 { return known, setLength(g, known); }
    return setOfMap(g, g.s.ls_nodes, key(unit, node));
}
inline fn setOfGlobal(g: const Generator&, unit: u32, binding: u32) -> u32, u32 {
    return setOfMap(g, g.s.ls_globals, key(unit, binding));
}
inline fn setOfGlobalResult(g: const Generator&, unit: u32, binding: u32) -> u32, u32 {
    return setOfMap(g, g.s.ls_global_results, key(unit, binding));
}
inline fn setLength(g: const Generator&, offset: u32) -> u32 {
    return g.s.ls_sets[offset - 1];
}
inline fn setMember(g: const Generator&, offset: u32, index: u32) -> u32 {
    return g.s.ls_sets[(offset + index) as i64];
}
inline fn nodeFieldsOf(g: const Generator&, unit: u32, node: u32) -> u32, u32 {
    if !g.s.ls_ready { return 0, 0; }
    let code, found = squid_direct_map::get(g.s.ls_node_fields, key(unit, node));
    if !found || code == 0 { return 0, 0; }
    let at = (code - 1) as i64;
    return (at + 1) as u32, g.s.ls_field_entries[at];
}
inline fn fieldEntrySel(g: const Generator&, offset: u32, index: u32) -> u32 {
    return g.s.ls_field_entries[(offset + index * 3) as i64];
}
inline fn fieldEntrySetOff(g: const Generator&, offset: u32, index: u32) -> u32 {
    return g.s.ls_field_entries[(offset + index * 3 + 1) as i64];
}
inline fn fieldEntrySetLen(g: const Generator&, offset: u32, index: u32) -> u32 {
    return g.s.ls_field_entries[(offset + index * 3 + 2) as i64];
}
inline fn isCanonicalClosure(g: const Generator&, unit: u32, node: u32) -> bool {
    if !g.s.ls_ready { return false; }
    let code, found = squid_direct_map::get(g.s.ls_canonical_closures, key(unit, node));
    return found && code != 0;
}
inline fn lambdaKind(g: const Generator&, lambda: u32) -> u8 { return g.s.ls_lambdas[lambda as i64].kind; }
inline fn lambdaFlags(g: const Generator&, lambda: u32) -> u8 { return g.s.ls_lambdas[lambda as i64].flags; }
inline fn lambdaUnit(g: const Generator&, lambda: u32) -> u32 { return g.s.ls_lambdas[lambda as i64].unit; }
inline fn lambdaId(g: const Generator&, lambda: u32) -> u32 { return g.s.ls_lambdas[lambda as i64].id; }
inline fn lambdaArity(g: const Generator&, lambda: u32) -> u32 { return g.s.ls_lambdas[lambda as i64].arity; }
inline fn lambdaOwner(g: const Generator&, lambda: u32) -> BindingRef {
    return g.s.ls_lambdas[lambda as i64].owner;
}

// ---- Lambdas --------------------------------------------------------------

fn lambdaOf(a: Analyzer&, kind: u8, unit: u32, id: u32, k: u32) -> u32 {
    let lkey = ((kind as u64) << 60) | (((k & 0xfff) as u64) << 48) | (((unit & 0xffff) as u64) << 32) | (id as u64);
    let found, present = squid_direct_map::get(a.lam_index, lkey);
    if present { return found; }
    if a.lambdas.len == 0 { a.lambdas.push(LambdaMember {}); }
    let lambda = a.lambdas.len as u32;
    a.lambdas.push(LambdaMember {
        kind: kind, unit: unit, id: id, arity: k,
        owner: BindingRef { a.current_owner_unit, a.current_owner },
    });
    squid_direct_map::put(a.lam_index, lkey, lambda);
    return lambda;
}

// ---- Union-find -----------------------------------------------------------

fn newVertex(a: Analyzer&) -> u32 {
    if a.verts.len == 0 {
        a.verts.push(Vertex { size: 0 });
        a.members.push(MemberNode {});
        a.edges.push(EdgeNode {});
        a.copies.push(CopyNode {});
    }
    let v = a.verts.len as u32;
    if a.verts.len >= VERTEX_BUDGET { a.over_budget = true; }
    a.verts.push(Vertex { parent: v, size: 1 });
    return v;
}
fn topVertex(a: Analyzer&) -> u32 {
    let v = newVertex(a);
    a.verts[v as i64].flags = FLAG_TOP;
    return v;
}
inline fn find(a: Analyzer&, vertex: u32) -> u32 {
    let verts = a.verts[..];
    var x = vertex;
    while verts[x as i64].parent != x {
        let p = verts[x as i64].parent;
        let grand = verts[p as i64].parent;
        verts[x as i64].parent = grand;
        x = grand;
    }
    return x;
}
inline fn isGlobal(a: const Analyzer&, root: u32) -> bool { return (a.verts[root as i64].flags & FLAG_GLOBAL) != 0; }
fn setTop(a: Analyzer&, vertex: u32) {
    if vertex == 0 { return; }
    let r = find(a, vertex);
    a.verts[r as i64].flags = a.verts[r as i64].flags | FLAG_TOP;
}
inline fn spliceMember(nodes: MemberNode[>..]&, ring: u32, item: u32) -> u32 {
    if ring == 0 { nodes[item as i64].next = item; return item; }
    nodes[item as i64].next = nodes[ring as i64].next;
    nodes[ring as i64].next = item;
    return ring;
}
inline fn concatMember(nodes: MemberNode[>..]&, x: u32, y: u32) -> u32 {
    if x == 0 { return y; }
    if y == 0 { return x; }
    let xn = nodes[x as i64].next;
    nodes[x as i64].next = nodes[y as i64].next;
    nodes[y as i64].next = xn;
    return x;
}
inline fn spliceEdge(nodes: EdgeNode[>..]&, ring: u32, item: u32) -> u32 {
    if ring == 0 { nodes[item as i64].next = item; return item; }
    nodes[item as i64].next = nodes[ring as i64].next;
    nodes[ring as i64].next = item;
    return ring;
}
inline fn spliceCopy(nodes: CopyNode[>..]&, ring: u32, item: u32) -> u32 {
    if ring == 0 { nodes[item as i64].next = item; return item; }
    nodes[item as i64].next = nodes[ring as i64].next;
    nodes[ring as i64].next = item;
    return ring;
}
inline fn concatCopy(nodes: CopyNode[>..]&, x: u32, y: u32) -> u32 {
    if x == 0 { return y; }
    if y == 0 { return x; }
    let xn = nodes[x as i64].next;
    nodes[x as i64].next = nodes[y as i64].next;
    nodes[y as i64].next = xn;
    return x;
}
fn addMember(a: Analyzer&, vertex: u32, lambda: u32) {
    let r = find(a, vertex);
    let item = a.members.len as u32;
    a.members.push(MemberNode { next: 0, lambda: lambda });
    a.verts[r as i64].members = spliceMember(a.members, a.verts[r as i64].members, item);
}
fn addCopy(a: Analyzer&, root: u32, copy: u32) {
    let item = a.copies.len as u32;
    a.copies.push(CopyNode { next: 0, vertex: copy });
    a.verts[root as i64].copies = spliceCopy(a.copies, a.verts[root as i64].copies, item);
}
fn edgeOf(a: const Analyzer&, root: u32, sel: u32) -> u32 {
    let ring = a.verts[root as i64].edges;
    if ring == 0 { return 0; }
    let edges = a.edges[..];
    var e = ring;
    loop {
        let node .= edges[e as i64];
        if node.sel == sel { return node.target; }
        e = node.next;
        if e == ring { break; }
    }
    return 0;
}
fn addEdge(a: Analyzer&, root: u32, sel: u32, target: u32) {
    let item = a.edges.len as u32;
    a.edges.push(EdgeNode { next: 0, sel: sel, target: target });
    a.verts[root as i64].edges = spliceEdge(a.edges, a.verts[root as i64].edges, item);
}
fn child(a: Analyzer&, vertex: u32, sel: u32) -> u32 {
    if vertex == 0 { return 0; }
    let r = find(a, vertex);
    let existing = edgeOf(a, r, sel);
    if existing != 0 { return existing; }
    let c = newVertex(a);
    if isGlobal(a, r) { a.verts[c as i64].flags = FLAG_GLOBAL; }
    addEdge(a, r, sel, c);
    return c;
}
fn markGlobal(a: Analyzer&, vertex: u32) {
    let base = a.work.len;
    a.work.push(find(a, vertex));
    var first = true;
    while a.work.len > base {
        let r = find(a, a.work.pop());
        if isGlobal(a, r) && !first { continue; }
        first = false;
        a.verts[r as i64].flags = a.verts[r as i64].flags | FLAG_GLOBAL;
        let ring = a.verts[r as i64].edges;
        if ring == 0 { continue; }
        var e = ring;
        loop {
            let node = a.edges[e as i64];
            let t = find(a, node.target);
            if !isGlobal(a, t) { a.work.push(t); }
            e = node.next;
            if e == ring { break; }
        }
    }
}
fn unify(a: Analyzer&, left: u32, right: u32) {
    if left == 0 || right == 0 { return; }
    let base = a.pending_a.len;
    a.pending_a.push(left); a.pending_b.push(right);
    while a.pending_a.len > base {
        let x = a.pending_a.pop();
        let y = a.pending_b.pop();
        var ra = find(a, x);
        var rb = find(a, y);
        if ra == rb { continue; }
        if a.verts[ra as i64].size < a.verts[rb as i64].size { let t = ra; ra = rb; rb = t; }
        a.verts[rb as i64].parent = ra;
        a.verts[ra as i64].size += a.verts[rb as i64].size;
        let fa = a.verts[ra as i64].flags;
        let fb = a.verts[rb as i64].flags;
        a.verts[ra as i64].flags = fa | fb;
        let remark = ((fa ^ fb) & FLAG_GLOBAL) != 0;
        a.verts[ra as i64].members = concatMember(a.members, a.verts[ra as i64].members, a.verts[rb as i64].members);
        a.verts[rb as i64].members = 0;
        a.verts[ra as i64].copies = concatCopy(a.copies, a.verts[ra as i64].copies, a.verts[rb as i64].copies);
        a.verts[rb as i64].copies = 0;
        let ring = a.verts[rb as i64].edges;
        a.verts[rb as i64].edges = 0;
        if ring != 0 {
            let sbase = a.scratch_edges.len;
            var e = ring;
            loop {
                a.scratch_edges.push(e);
                e = a.edges[e as i64].next;
                if e == ring { break; }
            }
            var at = sbase;
            while at < a.scratch_edges.len {
                let item = a.scratch_edges[at];
                at += 1;
                let enode = a.edges[item as i64];
                let existing = edgeOf(a, ra, enode.sel);
                if existing != 0 {
                    a.pending_a.push(existing); a.pending_b.push(enode.target);
                } else {
                    a.verts[ra as i64].edges = spliceEdge(a.edges, a.verts[ra as i64].edges, item);
                }
            }
            a.scratch_edges.resize(sbase, 0);
        }
        if remark { markGlobal(a, ra); }
    }
}

// A fresh copy of everything reachable from `vertex` that is not global:
// the instantiation of a generalized summary.
fn instantiate(a: Analyzer&, vertex: u32) -> u32 {
    if vertex == 0 { return 0; }
    let r = find(a, vertex);
    if isGlobal(a, r) { return r; }
    a.epoch += 1;
    let base = a.work.len;
    let top = copyVertex(a, r);
    while a.work.len > base {
        let source = a.work.pop();
        let target = a.verts[source as i64].copy;
        let ring = a.verts[source as i64].edges;
        if ring == 0 { continue; }
        var e = ring;
        loop {
            let enode = a.edges[e as i64];
            let t = find(a, enode.target);
            var tc = t;
            if !isGlobal(a, t) {
                if a.verts[t as i64].epoch == a.epoch { tc = a.verts[t as i64].copy; } else { tc = copyVertex(a, t); }
            }
            addEdge(a, target, enode.sel, tc);
            e = enode.next;
            if e == ring { break; }
        }
    }
    return top;
}
fn copyVertex(a: Analyzer&, root: u32) -> u32 {
    let c = newVertex(a);
    a.verts[c as i64].flags = a.verts[root as i64].flags & (FLAG_TOP | FLAG_RECEIVER);
    addCopy(a, root, c);
    a.verts[root as i64].epoch = a.epoch;
    a.verts[root as i64].copy = c;
    let ring = a.verts[root as i64].members;
    if ring != 0 {
        var item = ring;
        loop {
            let mnode = a.members[item as i64];
            let copied = a.members.len as u32;
            a.members.push(MemberNode { next: 0, lambda: mnode.lambda });
            a.verts[c as i64].members = spliceMember(a.members, a.verts[c as i64].members, copied);
            item = mnode.next;
            if item == ring { break; }
        }
    }
    a.work.push(root);
    return c;
}

// ---- Types that may hold a function -------------------------------------

recursive fn holdsDepth(a: Analyzer&, g: const Generator&, m: const Module&, ty: TId, depth: i64) -> bool {
    if ty == 0 { return true; }
    if ty <= types::never { return false; }
    if depth > 48 { return true; }
    let tidx = (a.unit_type_off[(m.unit - 1) as i64] as i64) + (ty as i64);
    let memo = a.type_memo_buf[tidx];
    if memo != 0 { return memo == 2; }
    let n = m.types.node(ty);
    match n.tag {
        absent, unit, boolean, unsigned32, floating32, never, unsigned8, signed32, unsigned64, signed64, floating64, signed8, unsigned16, signed16, erased_proof, type_constructor => {
            a.type_memo_buf[tidx] = 1;
            return false;
        },
        _ => {},
    }
    var res = true;
    match n.tag {
        forall, usage, array, list, cursor => { res = holdsDepth(a, g, m, n.a, depth + 1); },
        product => {
            res = false;
            for item in m.types.extra[n.a..n.a + n.b] {
                if holdsDepth(a, g, m, item, depth + 1) { res = true; break; }
            }
        },
        record => {
            res = false;
            for at in 0..(n.b as i64) {
                if holdsDepth(a, g, m, m.types.recordField(n, at).ty, depth + 1) { res = true; break; }
            }
        },
        nominal => {
            res = false;
            for argument in m.types.nominalArguments(n) {
                if holdsDepth(a, g, m, argument, depth + 1) { res = true; break; }
            }
            if !res { res = nominalHolds(a, g, m, types::NominalIdentity { n.a, n.b }, depth); }
        },
        _ => { res = true; },
    }
    a.type_memo_buf[tidx] = if res { 2 } else { 1 };
    return res;
}
recursive fn nominalHolds(a: Analyzer&, g: const Generator&, m: const Module&, identity: types::NominalIdentity, depth: i64) -> bool {
    if identity.unit == 0 || identity.unit == 0xffffffff { return false; }
    let nkey = key(identity.unit, identity.decl);
    let entry, indexed = squid_direct_map::get(a.nom_index, nkey);
    if !indexed { return true; }
    let ei = entry as i64;
    let memo = a.nom_memo[ei];
    if memo != 0 { return memo == 2; }
    a.nom_memo[ei] = 2;
    let owner_unit = a.nom_unit[ei];
    let ni = a.nom_idx[ei];
    let om .= g.units[owner_unit - 1];
    let nom = om.nominals[ni as i64];
    let ctors = om.nominalConstructors(ni);
    var res = true;
    if !(nom.is_opaque && ctors.len == 0) {
        res = false;
        for ci in ctors {
            let payload = om.constructors[ci].payload;
            if payload != 0 && payloadHolds(a, g, om, payload, depth + 1) { res = true; break; }
        }
    }
    a.nom_memo[ei] = if res { 2 } else { 1 };
    return res;
}
recursive fn payloadHolds(a: Analyzer&, g: const Generator&, m: const Module&, ty: TId, depth: i64) -> bool {
    if depth > 48 { return true; }
    let n = m.types.node(ty);
    match n.tag {
        variable, bound, rigid => { return false; },
        forall, usage => { return payloadHolds(a, g, m, n.a, depth + 1); },
        array, list, cursor => { return payloadHolds(a, g, m, n.a, depth + 1); },
        product => {
            for item in m.types.extra[n.a..n.a + n.b] {
                if payloadHolds(a, g, m, item, depth + 1) { return true; }
            }
            return false;
        },
        record => {
            for at in 0..(n.b as i64) {
                if payloadHolds(a, g, m, m.types.recordField(n, at).ty, depth + 1) { return true; }
            }
            return false;
        },
        nominal => {
            for argument in m.types.nominalArguments(n) {
                if payloadHolds(a, g, m, argument, depth + 1) { return true; }
            }
            return nominalHolds(a, g, m, types::NominalIdentity { n.a, n.b }, depth + 1);
        },
        _ => { return holdsDepth(a, g, m, ty, depth + 1); },
    }
}
inline fn holds(a: Analyzer&, g: const Generator&, m: const Module&, ty: TId) -> bool {
    if ty == 0 { return true; }
    if ty <= types::never { return false; }
    let memo = a.type_memo_buf[(a.unit_type_off[(m.unit - 1) as i64] as i64) + (ty as i64)];
    if memo != 0 { return memo == 2; }
    return holdsDepth(a, g, m, ty, 0);
}

// ---- Vertices of nodes and bindings -------------------------------------

fn nodeVertex(a: Analyzer&, unit: u32, node: u32) -> u32 {
    let idx = (a.unit_node_off[(unit - 1) as i64] as i64) + (node as i64);
    let found = a.node_v[idx];
    if found != 0 { return found; }
    let v = newVertex(a);
    a.node_v[idx] = v;
    a.touched_nodes.push(TouchedNode { key: key(unit, node), vertex: v });
    return v;
}
fn bindingVertex(a: Analyzer&, unit: u32, binding: u32) -> u32 {
    if binding == 0 { return 0; }
    let idx = (a.unit_bind_off[(unit - 1) as i64] as i64) + (binding as i64);
    let found = a.binding_v[idx];
    if found != 0 { return found; }
    let v = newVertex(a);
    a.binding_v[idx] = v;
    return v;
}
fn localVertex(a: Analyzer&, g: const Generator&, m: const Module&, binding: u32) -> u32 {
    if binding == 0 || binding >= (m.bindings.len as u32) { return 0; }
    if !holds(a, g, m, m.binding(binding).ty) { return 0; }
    return bindingVertex(a, m.unit, binding);
}
fn result(a: Analyzer&, m: const Module&, id: u32, value: u32) -> u32 {
    if value == 0 { return 0; }
    let v = nodeVertex(a, m.unit, id);
    unify(a, v, value);
    return v;
}
fn escape(a: Analyzer&, vertex: u32) { setTop(a, vertex); }

// ---- Field selectors & static method dispatch ---------------------------

fn fieldSel(g: Generator&, m: const Module&, symbol: u32) -> u32 {
    let name, ok = g.types.fieldNameOf(m, symbol, true);
    if !ok || name >= 0x0fffffff { return 0; }
    return SEL_FIELD | name;
}
fn noteUnresolvedMember(a: Analyzer&, g: Generator&, m: const Module&, symbol: u32) {
    if symbol == 0 { a.all_members_unresolved = true; return; }
    let name, ok = g.types.fieldNameOf(m, symbol, true);
    if !ok { a.all_members_unresolved = true; return; }
    let mk = name as u64;
    if !squid_direct_map::contains(a.unresolved_members, mk) {
        squid_direct_map::put(a.unresolved_members, mk, 1);
        a.unresolved_member_list.push(name);
    }
}
fn noteUnresolvedContract(a: Analyzer&, ck: u64) {
    if !squid_direct_map::contains(a.unresolved_contracts, ck) {
        squid_direct_map::put(a.unresolved_contracts, ck, 1);
        a.unresolved_contract_list.push(ck);
    }
}
fn stripped(m: const Module&, ty: TId) -> TId {
    let value, error = m.types.withoutForall(ty);
    if error != squid_error::Error.none { return 0; }
    return storage::unwrapShared(m.types, value);
}
fn recordFieldSel(g: Generator&, m: const Module&, ty: TId, index: u32) -> u32 {
    let rt = stripped(m, ty);
    if rt == 0 { return 0; }
    let n = m.types.node(rt);
    if n.tag != types::Tag.record || index >= n.b { return 0; }
    return fieldSel(g, m, m.types.recordField(n, index as i64).name);
}
fn recordHasField(m: const Module&, ty: TId, symbol: u32) -> bool {
    let rt = stripped(m, ty);
    if rt == 0 { return false; }
    let n = m.types.node(rt);
    if n.tag != types::Tag.record { return false; }
    for at in 0..(n.b as i64) {
        if m.types.recordField(n, at).name == symbol { return true; }
    }
    return false;
}
fn projectionSel(a: const Analyzer&, g: Generator&, m: const Module&, index: u32) -> u32 {
    let projection = m.projection(index);
    let variants = m.projectionVariants(index);
    let source = stripped(m, projection.source_type);
    if variants.len == 1 && projection.nominal.decl == 0 {
        if source != 0 && m.types.node(source).tag == types::Tag.product {
            return SEL_INDEX | variants[0].field;
        }
    }
    if variants.len != 0 && projection.nominal.decl != 0 {
        let entry, indexed = squid_direct_map::get(a.nom_index, key(projection.nominal.unit, projection.nominal.decl));
        if indexed {
            let om .= g.units[a.nom_unit[entry as i64] - 1];
            let ni = a.nom_idx[entry as i64];
            for ci in om.nominalConstructors(ni) {
                let constructor = om.constructors[ci];
                if constructor.tag != variants[0].tag { continue; }
                let payload = om.types.node(constructor.payload);
                if payload.tag != types::Tag.record || variants[0].field >= payload.b { return 0; }
                return fieldSel(g, om, om.types.recordField(payload, variants[0].field as i64).name);
            }
            return 0;
        }
        for nom, ni in m.nominals {
            if nom.identity.unit != projection.nominal.unit || nom.identity.decl != projection.nominal.decl { continue; }
            for ci in m.nominalConstructors(ni as u32) {
                let constructor = m.constructors[ci];
                if constructor.tag != variants[0].tag { continue; }
                let payload = m.types.node(constructor.payload);
                if payload.tag != types::Tag.record || variants[0].field >= payload.b { return 0; }
                return fieldSel(g, m, m.types.recordField(payload, variants[0].field as i64).name);
            }
            return 0;
        }
        return 0;
    }
    if recordHasField(m, projection.source_type, projection.field) {
        return fieldSel(g, m, projection.field);
    }
    return 0;
}
// A chain such as `world.code.length` gets a dispatch signature on every step before
// the checker knows which steps are fields. A step that was resolved to a field has
// variants, and the backend reads the field then (`projectFieldOrMethod`).
fn mayDispatch(m: const Module&, id: u32) -> bool {
    return m.dispatchSignature(id) != 0 && m.projectionVariants(m.node(id).b).len == 0;
}
fn isFieldProjection(a: Analyzer&, g: const Generator&, m: const Module&, index: u32) -> bool {
    let pidx = (a.unit_proj_off[(m.unit - 1) as i64] as i64) + (index as i64);
    let cached = a.proj_is_field[pidx];
    if cached != 0 { return cached == 2; }
    let res = isFieldProjectionSlow(a, g, m, index);
    a.proj_is_field[pidx] = if res { 2 } else { 1 };
    return res;
}
fn isFieldProjectionSlow(a: const Analyzer&, g: const Generator&, m: const Module&, index: u32) -> bool {
    let projection = m.projection(index);
    let variants = m.projectionVariants(index);
    let source = stripped(m, projection.source_type);
    if variants.len == 1 && projection.nominal.decl == 0 {
        if source != 0 && m.types.node(source).tag == types::Tag.product {
            return true;
        }
    }
    if variants.len != 0 && projection.nominal.decl != 0 {
        // Checked nominal projections with constructor variants always refer to record fields.
        return true;
    }
    return recordHasField(m, projection.source_type, projection.field);
}

// Static receiver identity of a Core type for method projection resolution.
recursive fn coreReceiverIdentity(m: const Module&, ty: TId, depth: i64 = 0) -> types::NominalIdentity, bool {
    if depth > 16 { return types::NominalIdentity { 0, 0 }, false; }
    let st = stripped(m, ty);
    if st == 0 || st >= (m.types.nodes.len as u32) { return types::NominalIdentity { 0, 0 }, false; }
    let si = storage::info(m.types, st);
    if si.present {
        if storage::isMinArray(si.value.kind) {
            return types::NominalIdentity { 0xffffffff, storage::min_length_array }, true;
        }
        if storage::isFixedOrShaped(si.value.kind) {
            return types::NominalIdentity { 0xffffffff, storage::sized_array }, true;
        }
        if si.value.kind == storage::packed {
            return types::NominalIdentity { 0xffffffff, storage::packed }, true;
        }
        if si.value.kind == storage::seq {
            return types::NominalIdentity { 0xffffffff, storage::seq }, true;
        }
        if si.value.kind == storage::ref {
            return types::NominalIdentity { 0xffffffff, storage::ref }, true;
        }
        if si.value.kind == storage::view || si.value.kind == storage::sized_view {
            return types::NominalIdentity { 0xffffffff, storage::view }, true;
        }
        if si.value.kind == storage::link {
            return types::NominalIdentity { 0xffffffff, storage::link }, true;
        }
        if si.value.kind == storage::shared {
            return coreReceiverIdentity(m, si.value.element, depth + 1);
        }
    }
    let n = m.types.node(st);
    match n.tag {
        nominal => { return types::NominalIdentity { n.a, n.b }, true; },
        array => { return types::NominalIdentity { 0, 0xffffffff }, true; },
        unsigned32 => { return types::NominalIdentity { 0, types::u32_type }, true; },
        floating32 => { return types::NominalIdentity { 0, types::f32_type }, true; },
        unsigned8 => { return types::NominalIdentity { 0, types::u8_type }, true; },
        signed32 => { return types::NominalIdentity { 0, types::i32_type }, true; },
        unsigned64 => { return types::NominalIdentity { 0, types::u64_type }, true; },
        signed64 => { return types::NominalIdentity { 0, types::i64_type }, true; },
        floating64 => { return types::NominalIdentity { 0, types::f64_type }, true; },
        signed8 => { return types::NominalIdentity { 0, types::i8_type }, true; },
        unsigned16 => { return types::NominalIdentity { 0, types::u16_type }, true; },
        signed16 => { return types::NominalIdentity { 0, types::i16_type }, true; },
        boolean => { return types::NominalIdentity { 0, types::boolean }, true; },
        unit => { return types::NominalIdentity { 0, types::unit }, true; },
        function => { return types::NominalIdentity { 0, 0xfffffffc }, true; },
        _ => { return types::NominalIdentity { 0, 0 }, false; },
    }
}

// The selector of field `member` when the receiver is a record, or a nominal type whose
// only constructor has that field. The checker can leave such a step without variants, as
// in `items.get 0 |> Maybe.map (func one => one.size)`, where the type of `one` is known
// only after the step was seen. The backend looks for the field before any method.
fn receiverFieldSel(a: const Analyzer&, g: Generator&, m: const Module&, recv_ty: TId, member: u32) -> u32 {
    if recordHasField(m, recv_ty, member) { return fieldSel(g, m, member); }
    let identity, known = coreReceiverIdentity(m, recv_ty);
    if !known { return 0; }
    let entry, indexed = squid_direct_map::get(a.nom_index, key(identity.unit, identity.decl));
    if !indexed { return 0; }
    let om .= g.units[a.nom_unit[entry as i64] - 1];
    let constructors = om.nominalConstructors(a.nom_idx[entry as i64]);
    if constructors.len != 1 { return 0; }
    let payload = om.types.node(om.constructors[constructors[0]].payload);
    if payload.tag != types::Tag.record { return 0; }
    let name, named = g.types.fieldNameOf(m, member, true);
    if !named { return 0; }
    for at in 0..(payload.b as i64) {
        let symbol = om.types.recordField(payload, at).name;
        let other, other_named = g.types.fieldNameOf(om, symbol, true);
        if other_named && other == name { return fieldSel(g, om, symbol); }
    }
    return 0;
}
fn resolveMethodTarget(g: Generator&, m: const Module&, recv_ty: TId, member: u32) -> BindingRef, bool {
    let identity, has_id = coreReceiverIdentity(m, recv_ty);
    if !has_id { return BindingRef { 0, 0 }, false; }
    let t, ok = g.dispatchTarget(m, identity, member, types::Operator.none);
    if ok { return t, true; }
    if identity.unit == 0 && identity.decl == 0xffffffff {
        let mt, mok = g.dispatchTarget(m, types::NominalIdentity { 0xffffffff, storage::min_length_array }, member, types::Operator.none);
        if mok { return mt, true; }
        let st, sok = g.dispatchTarget(m, types::NominalIdentity { 0xffffffff, storage::sized_array }, member, types::Operator.none);
        if sok { return st, true; }
    }
    if identity.unit == 0xffffffff && (identity.decl == storage::min_length_array || identity.decl == storage::sized_array) {
        let at, aok = g.dispatchTarget(m, types::NominalIdentity { 0, 0xffffffff }, member, types::Operator.none);
        if aok { return at, true; }
    }
    return BindingRef { 0, 0 }, false;
}

// ---- Globals --------------------------------------------------------------

inline fn globalOf(a: const Analyzer&, unit: u32, binding: u32) -> i64 {
    if unit == 0 || (unit as i64) > a.unit_bind_off.len { return -1; }
    let u = (unit - 1) as i64;
    if binding >= a.unit_bind_len[u] { return -1; }
    let idx = a.global_idx[(a.unit_bind_off[u] as i64) + (binding as i64)];
    if idx == 0 { return -1; }
    return (idx - 1) as i64;
}
fn buildPureScalarSummary(a: Analyzer&, g: const Generator&, gi: i64) {
    let unit = a.globals[gi].unit;
    let binding = a.globals[gi].binding;
    let m .= g.units[unit - 1];
    let body .= m.body(binding);
    if !body { return; }
    let parameters = m.bodyParameters(body);
    let result_vertex = newVertex(a);
    a.globals[gi].result = result_vertex;
    var next = result_vertex;
    let saved_unit = a.current_owner_unit;
    let saved_owner = a.current_owner;
    a.current_owner_unit = unit;
    a.current_owner = binding;
    var k = parameters.len;
    while k > 0 {
        k -= 1;
        let partial = newVertex(a);
        addMember(a, partial, lambdaOf(a, KIND_NAMED, unit, binding, k as u32));
        unify(a, child(a, partial, SEL_RESULT), next);
        next = partial;
    }
    a.current_owner_unit = saved_unit;
    a.current_owner = saved_owner;
    a.globals[gi].root = next;
}
fn globalValue(a: Analyzer&, g: const Generator&, gi: i64) -> u32 {
    let kind = a.globals[gi].kind;
    if kind == GLOBAL_PRIMITIVE {
        let v = newVertex(a);
        addMember(a, v, lambdaOf(a, KIND_PRIMITIVE, a.globals[gi].unit, a.globals[gi].binding, 0));
        setTop(a, child(a, v, SEL_PARAM));
        setTop(a, child(a, v, SEL_RESULT));
        return v;
    }
    if a.globals[gi].component == a.current_component { return a.globals[gi].root; }
    if !a.globals[gi].done { return topVertex(a); }
    if kind == GLOBAL_FUNCTION {
        if a.globals[gi].root == 0 { buildPureScalarSummary(a, g, gi); }
        return instantiate(a, a.globals[gi].root);
    }
    return a.globals[gi].root;
}
fn resolvedGlobal(a: const Analyzer&, g: const Generator&, m: const Module&, target: BindingRef) -> i64 {
    let resolved = g.resolve(m, target);
    if !g.hasUnit(resolved.unit) { return -1; }
    let um .= g.units[resolved.unit - 1];
    if resolved.binding == 0 || resolved.binding >= (um.bindings.len as u32) { return -1; }
    if um.binding(resolved.binding).kind != iface::Kind.global { return -1; }
    return globalOf(a, resolved.unit, resolved.binding);
}

// ---- The visitor ----------------------------------------------------------

recursive fn visit(a: Analyzer&, g: Generator&, unit: u32, id: u32) -> u32 {
    if id == 0 || a.over_budget { return 0; }
    let m .= g.units[unit - 1];
    let n = m.node(id);
    match n.tag {
        invalid, constant, panic, type_constructor => { return 0; },
        trace => { visit(a, g, unit, n.a); return 0; },
        effect_reflection => {
            if n.a == 2 || n.a == 3 || n.a == 4 { escape(a, visit(a, g, unit, n.b)); }
            if n.c != 0 { escape(a, visit(a, g, unit, n.c)); }
            return 0;
        },
        flat_op => {
            if core::flatOpHasOperand(n.c) { escape(a, visit(a, g, unit, n.a)); }
            if holds(a, g, m, n.ty) { return result(a, m, id, topVertex(a)); }
            return 0;
        },
        logical, type_same => { escape(a, visit(a, g, unit, n.a)); escape(a, visit(a, g, unit, n.b)); return 0; },
        reference => {
            if !holds(a, g, m, n.ty) { return 0; }
            return result(a, m, id, referenceValue(a, g, unit, id));
        },
        scalar => {
            let left = visit(a, g, unit, n.a);
            let right = visit(a, g, unit, n.b);
            if n.c == 1 { a.all_associated_ops = true; }
            escape(a, left); escape(a, right);
            if holds(a, g, m, n.ty) { return result(a, m, id, topVertex(a)); }
            return 0;
        },
        call => { return callNode(a, g, unit, id, holds(a, g, m, n.ty)); },
        if_value, comptime_if => {
            visit(a, g, unit, n.a);
            let then_v = visit(a, g, unit, n.b);
            let else_v = visit(a, g, unit, n.c);
            merges(a, g, unit, id);
            if !holds(a, g, m, n.ty) { escape(a, then_v); escape(a, else_v); return 0; }
            let v = nodeVertex(a, unit, id);
            unify(a, v, then_v); unify(a, v, else_v);
            return v;
        },
        if_stmt => {
            visit(a, g, unit, n.a); visit(a, g, unit, n.b); visit(a, g, unit, n.c);
            merges(a, g, unit, id);
            return 0;
        },
        block_ => {
            if n.c == 2 { a.do_blocks.push(id); }
            for statement in m.children(id) { visit(a, g, unit, statement); }
            if n.c == 2 { a.do_blocks.pop(); }
            if !holds(a, g, m, n.ty) { return 0; }
            return nodeVertex(a, unit, id);
        },
        suite, use_batch => {
            for statement in m.children(id) { visit(a, g, unit, statement); }
            return 0;
        },
        bind => {
            let is_poly_local = n.a < (m.bindings.len as u32) && m.binding(n.a).scheme.variables.len != 0;
            if is_poly_local { a.poly_depth += 1; }
            let value = visit(a, g, unit, n.b);
            if is_poly_local { a.poly_depth -= 1; }
            if n.c >= 2 { squid_direct_map::put(a.with_cells, key(unit, n.c - 2), 1); }
            if value != 0 {
                unify(a, bindingVertex(a, unit, n.a), value);
                if n.c >= 2 { unify(a, bindingVertex(a, unit, n.c - 2), value); }
            }
            return 0;
        },
        return_ => {
            let value = visit(a, g, unit, n.a);
            for merge in m.branchMerges(id) { setTop(a, localVertex(a, g, m, merge.result)); }
            if value == 0 { return 0; }
            if n.c == 0 { unify(a, nodeVertex(a, unit, n.b), value); return 0; }
            let spelling = m.fieldSpelling(n.b);
            if spelling.present && spelling.value == "do" && a.do_blocks.len > 0 {
                unify(a, nodeVertex(a, unit, a.do_blocks[a.do_blocks.len - 1]), value);
                return 0;
            }
            escape(a, value);
            setTop(a, a.current_result);
            for closure in a.open_closures { setTop(a, child(a, closure, SEL_RESULT)); }
            if spelling.present {
                if !a.gl_name_indexed {
                    a.gl_name_indexed = true;
                    a.gl_name_next.resize(a.globals.len, 0);
                    for gi in 0..a.globals.len {
                        if !a.globals[gi].reachable { continue; }
                        let gm .= g.units[a.globals[gi].unit - 1];
                        let gb .= gm.body(a.globals[gi].binding);
                        if !gb { continue; }
                        let h = hashBytes(gm.name(gb.declaration_name));
                        let prev, found = squid_direct_map::get(a.gl_name_heads, h);
                        a.gl_name_next[gi] = if found { prev } else { 0 };
                        squid_direct_map::put(a.gl_name_heads, h, (gi as u32) + 1);
                    }
                }
                let h = hashBytes(spelling.value);
                var cur, found = squid_direct_map::get(a.gl_name_heads, h);
                while found && cur != 0 {
                    let gi = (cur - 1) as i64;
                    let gm .= g.units[a.globals[gi].unit - 1];
                    let gb .= gm.body(a.globals[gi].binding);
                    if gb && gm.name(gb.declaration_name) == spelling.value && a.globals[gi].result != 0 {
                        setTop(a, a.globals[gi].result);
                    }
                    cur = a.gl_name_next[gi];
                }
            }
            return 0;
        },
        product => {
            let v = if holds(a, g, m, n.ty) { nodeVertex(a, unit, id) } else { 0 };
            for item, at in m.children(id) {
                let value = visit(a, g, unit, item);
                if v == 0 { escape(a, value); continue; }
                unify(a, child(a, v, SEL_INDEX | (at as u32)), value);
            }
            return v;
        },
        record => {
            let v = if holds(a, g, m, n.ty) { nodeVertex(a, unit, id) } else { 0 };
            let destinations = m.recordDestinations(id);
            for item, at in m.children(id) {
                let value = visit(a, g, unit, item);
                if v == 0 || value == 0 { escape(a, value); continue; }
                let sel = recordFieldSel(g, m, n.ty, destinations[at]);
                if sel == 0 { escape(a, value); setTop(a, v); continue; }
                unify(a, child(a, v, sel), value);
            }
            return v;
        },
        construct => {
            let payload = visit(a, g, unit, n.b);
            if !holds(a, g, m, n.ty) { escape(a, payload); return 0; }
            let v = nodeVertex(a, unit, id);
            unify(a, v, payload);
            return v;
        },
        project => { return projectNode(a, g, unit, id, holds(a, g, m, n.ty)); },
        match_ => { return matchNode(a, g, unit, id, holds(a, g, m, n.ty)); },
        pattern_bind => {
            let value = visit(a, g, unit, n.b);
            bindPattern(a, g, unit, n.a, value);
            visit(a, g, unit, n.c);
            return 0;
        },
        update => { return updateNode(a, g, unit, id, holds(a, g, m, n.ty)); },
        array => {
            let v = if holds(a, g, m, n.ty) { nodeVertex(a, unit, id) } else { 0 };
            let element = child(a, v, SEL_ELEM);
            for item in m.children(id) {
                let value = visit(a, g, unit, item);
                if v == 0 { escape(a, value); continue; }
                unify(a, element, value);
            }
            return v;
        },
        array_op => { return arrayOpNode(a, g, unit, id, holds(a, g, m, n.ty)); },
        storage => { return storageOpNode(a, g, unit, id, holds(a, g, m, n.ty)); },
        closure => { return closureNode(a, g, unit, id); },
        apply => {
            var head = visit(a, g, unit, n.a);
            let argument = visit(a, g, unit, n.b);
            if head == 0 { head = topVertex(a); }
            unify(a, child(a, head, SEL_PARAM), argument);
            let value = child(a, head, SEL_RESULT);
            if !holds(a, g, m, n.ty) { return 0; }
            return result(a, m, id, value);
        },
        constructor_function => {
            let v = nodeVertex(a, unit, id);
            addMember(a, v, lambdaOf(a, KIND_CONSTRUCTOR, unit, n.a, 0));
            unify(a, child(a, v, SEL_RESULT), child(a, v, SEL_PARAM));
            return v;
        },
        primitive_function => {
            let v = nodeVertex(a, unit, id);
            addMember(a, v, lambdaOf(a, KIND_PRIMITIVE, unit, id | 0x80000000, 0));
            if m.primitive(id).kind != core::PrimitiveKind.scalar {
                setTop(a, child(a, v, SEL_PARAM)); setTop(a, child(a, v, SEL_RESULT));
            }
            return v;
        },
        loop_ => { loopNode(a, g, unit, id); return 0; },
        break_ => {
            let carries = m.loopCarries(n.a);
            for item, at in m.breakValues(id) {
                let value = visit(a, g, unit, item);
                if at < carries.len { unify(a, localVertex(a, g, m, carries[at].iteration), value); }
                else { escape(a, value); }
            }
            return 0;
        },
        fork_ => {
            let value = visit(a, g, unit, n.a);
            if !holds(a, g, m, n.ty) { escape(a, value); return 0; }
            return result(a, m, id, value);
        },
        with_handle => {
            a.with_depth += 1;
            for item in m.children(id) {
                let cn = m.node(item);
                if cn.tag == core::Tag.bind && m.node(cn.b).tag == core::Tag.reference {
                    let outer = m.reference(cn.b);
                    squid_direct_map::put(a.with_cells, key(unit, outer.binding), 1);
                    unify(a, localVertex(a, g, m, cn.a), localVertex(a, g, m, outer.binding));
                } else {
                    escape(a, visit(a, g, unit, item));
                }
            }
            let value = visit(a, g, unit, n.a);
            a.with_depth -= 1;
            if !holds(a, g, m, n.ty) { escape(a, value); return 0; }
            return result(a, m, id, value);
        },
        effect_provider, handle => {
            escape(a, visit(a, g, unit, n.a)); escape(a, visit(a, g, unit, n.b));
            if holds(a, g, m, n.ty) { return result(a, m, id, topVertex(a)); }
            return 0;
        },
        state_provider => {
            escape(a, visit(a, g, unit, n.a)); escape(a, visit(a, g, unit, n.b)); escape(a, visit(a, g, unit, n.c));
            if holds(a, g, m, n.ty) { return result(a, m, id, topVertex(a)); }
            return 0;
        },
        operation_value => {
            if holds(a, g, m, n.ty) { return result(a, m, id, topVertex(a)); }
            return 0;
        },
        _ => { return opaqueNode(a, g, unit, id, holds(a, g, m, n.ty)); },
    }
}

recursive fn opaqueNode(a: Analyzer&, g: Generator&, unit: u32, id: u32, want: bool) -> u32 {
    let m .= g.units[unit - 1];
    let n = m.node(id);
    match n.tag {
        associated => {
            if n.op != core::Op.none { a.all_associated_ops = true; }
            if n.c != 0 { noteUnresolvedMember(a, g, m, n.c); }
            escape(a, visit(a, g, unit, n.a)); escape(a, visit(a, g, unit, n.b));
        },
        result_associated => {
            noteUnresolvedMember(a, g, m, n.b);
            escape(a, visit(a, g, unit, n.a));
        },
        staging => { escape(a, visit(a, g, unit, n.a)); escape(a, visit(a, g, unit, n.b)); },
        contract_method => {
            if n.a < (m.member_templates.len as u32) {
                let contract = m.member_templates[n.a].contract;
                noteUnresolvedContract(a, key(contract.unit, contract.decl));
            } else {
                a.all_members_unresolved = true;
            }
            for item in m.children(id) { escape(a, visit(a, g, unit, item)); }
        },
        comptime_for => {
            setTop(a, localVertex(a, g, m, n.a));
            let carry_start = m.extra[n.c];
            let carry_len = m.extra[n.c + 1];
            for carry in m.loop_carries[carry_start..carry_start + carry_len] {
                setTop(a, localVertex(a, g, m, carry.incoming)); setTop(a, localVertex(a, g, m, carry.iteration));
                setTop(a, localVertex(a, g, m, carry.backedge)); setTop(a, localVertex(a, g, m, carry.outgoing));
            }
            if m.extra[n.c + 2] == 4 { escape(a, visit(a, g, unit, m.extra[n.c + 3])); escape(a, visit(a, g, unit, m.extra[n.c + 4])); }
            a.comptime_depth += 1;
            escape(a, visit(a, g, unit, n.b));
            a.comptime_depth -= 1;
            if (m.extra[n.c + 2] == 2 || m.extra[n.c + 2] == 3) { setTop(a, nodeVertex(a, unit, n.b)); }
        },
        comptime_meta => {
            if n.c == 0 { escape(a, visit(a, g, unit, n.a)); }
            else if n.c == 8 || n.c == 9 { escape(a, visit(a, g, unit, n.b)); }
        },
        spark => {
            let info = m.sparkInfo(id);
            escape(a, visit(a, g, unit, info.source));
            escape(a, visit(a, g, unit, info.end));
            bindPatternTop(a, g, unit, info.pattern);
            let dims = m.sparkExtraDimCount(id);
            for dim in 0..dims {
                escape(a, visit(a, g, unit, m.sparkExtraDimStart(id, dim)));
                escape(a, visit(a, g, unit, m.sparkExtraDimEnd(id, dim)));
                bindPatternTop(a, g, unit, m.sparkExtraDimPattern(id, dim));
            }
            escape(a, visit(a, g, unit, info.init));
            escape(a, visit(a, g, unit, info.combine));
            escape(a, visit(a, g, unit, info.body));
        },
        _ => {
            if want { return result(a, m, id, topVertex(a)); }
            return 0;
        },
    }
    if want { return result(a, m, id, topVertex(a)); }
    return 0;
}

recursive fn referenceValue(a: Analyzer&, g: Generator&, unit: u32, id: u32) -> u32 {
    let m .= g.units[unit - 1];
    let target = g.resolve(m, m.reference(id));
    if !g.hasUnit(target.unit) { return topVertex(a); }
    let um .= g.units[target.unit - 1];
    if target.binding == 0 || target.binding >= (um.bindings.len as u32) { return topVertex(a); }
    let kind = um.binding(target.binding).kind;
    if kind == iface::Kind.local || kind == iface::Kind.parameter {
        return bindingVertex(a, target.unit, target.binding);
    }
    let gi = globalOf(a, target.unit, target.binding);
    if gi < 0 { return topVertex(a); }
    return globalValue(a, g, gi);
}

recursive fn callNode(a: Analyzer&, g: Generator&, unit: u32, id: u32, want: bool) -> u32 {
    let m .= g.units[unit - 1];
    let info = m.call(id);
    let base = a.arg_stack.len;
    var any = false;
    for argument in info.arguments {
        let value = visit(a, g, unit, argument);
        if value != 0 { any = true; }
        a.arg_stack.push(value);
    }
    if !any && !want { a.arg_stack.resize(base, 0); return 0; }
    let gi = resolvedGlobal(a, g, m, info.target);
    var current = if gi < 0 { topVertex(a) } else { globalValue(a, g, gi) };
    var at = base;
    while at < a.arg_stack.len {
        unify(a, child(a, current, SEL_PARAM), a.arg_stack[at]);
        current = child(a, current, SEL_RESULT);
        at += 1;
    }
    a.arg_stack.resize(base, 0);
    if !want { return 0; }
    return result(a, m, id, current);
}

recursive fn projectNode(a: Analyzer&, g: Generator&, unit: u32, id: u32, want: bool) -> u32 {
    let m .= g.units[unit - 1];
    let n = m.node(id);
    let receiver = visit(a, g, unit, n.a);
    let has_dispatch = mayDispatch(m, id);
    if !want && !has_dispatch && isFieldProjection(a, g, m, n.b) {
        return 0;
    }
    var sel: u32 = 0;
    if !has_dispatch { sel = projectionSel(a, g, m, n.b); }
    if sel == 0 { sel = receiverFieldSel(a, g, m, m.typeOf(n.a), m.projection(n.b).field); }
    if sel != 0 {
        if !want { return 0; }
        if receiver == 0 { return result(a, m, id, topVertex(a)); }
        return result(a, m, id, child(a, receiver, sel));
    }
    let field = m.projection(n.b).field;
    let target, ok = resolveMethodTarget(g, m, m.typeOf(n.a), field);
    if ok {
        let gi = resolvedGlobal(a, g, m, target);
        if gi >= 0 {
            let fv = globalValue(a, g, gi);
            unify(a, child(a, fv, SEL_PARAM), receiver);
            let res_v = child(a, fv, SEL_RESULT);
            if !want { return 0; }
            return result(a, m, id, res_v);
        }
    }
    noteUnresolvedMember(a, g, m, field);
    // A dynamic method can call a function receiver with unknown
    // arguments. Keep its known identity. All children still escape.
    if receiver != 0 {
        let v = find(a, receiver);
        a.verts[v as i64].flags = a.verts[v as i64].flags | FLAG_RECEIVER;
    }
    if want { return result(a, m, id, topVertex(a)); }
    return 0;
}

recursive fn matchNode(a: Analyzer&, g: Generator&, unit: u32, id: u32, want: bool) -> u32 {
    let m .= g.units[unit - 1];
    let info = m.matchInfo(id);
    let base = a.arg_stack.len;
    for input in m.matchInputs(id) { a.arg_stack.push(visit(a, g, unit, input)); }
    let v = if want && !info.statement { nodeVertex(a, unit, id) } else { 0 };
    for arm in m.matchArms(id) {
        for row in m.armRows(arm) {
            for pattern, column in m.rowPatterns(row) {
                let scrutinee = if base + column < a.arg_stack.len { a.arg_stack[base + column] } else { 0 };
                bindPattern(a, g, unit, pattern, scrutinee);
            }
        }
        visit(a, g, unit, arm.guard_);
        let body = visit(a, g, unit, arm.body);
        if v == 0 { escape(a, body); } else { unify(a, v, body); }
    }
    a.arg_stack.resize(base, 0);
    merges(a, g, unit, id);
    return v;
}

fn merges(a: Analyzer&, g: Generator&, unit: u32, id: u32) {
    let m .= g.units[unit - 1];
    for merge in m.branchMerges(id) {
        let r = localVertex(a, g, m, merge.result);
        if r == 0 { continue; }
        unify(a, r, localVertex(a, g, m, merge.then_binding));
        unify(a, r, localVertex(a, g, m, merge.else_binding));
    }
}

recursive fn bindPattern(a: Analyzer&, g: Generator&, unit: u32, pattern: u32, value: u32) {
    if pattern == 0 { return; }
    let m .= g.units[unit - 1];
    let p = m.pattern(pattern);
    match p.tag {
        bind => { if value != 0 { unify(a, bindingVertex(a, unit, p.a), value); } },
        value => { visit(a, g, unit, p.a); },
        constructor => { bindPattern(a, g, unit, p.b, value); },
        product => {
            let children = m.patternChildren(pattern);
            let ty = stripped(m, p.ty);
            let tag = if ty == 0 { types::Tag.absent } else { m.types.node(ty).tag };
            for item, at in children {
                if value == 0 { bindPattern(a, g, unit, item, 0); continue; }
                if tag == types::Tag.product {
                    bindPattern(a, g, unit, item, child(a, value, SEL_INDEX | (at as u32)));
                } else if tag == types::Tag.record {
                    let sel = recordFieldSel(g, m, ty, at as u32);
                    if sel == 0 { bindPatternTop(a, g, unit, item); } else { bindPattern(a, g, unit, item, child(a, value, sel)); }
                } else {
                    bindPatternTop(a, g, unit, item);
                }
            }
        },
        record_payload => {
            if value == 0 { bindPattern(a, g, unit, p.b, 0); return; }
            if p.a == 1 {
                let sel = recordFieldSel(g, m, p.ty, 0);
                if sel == 0 { bindPatternTop(a, g, unit, p.b); } else { bindPattern(a, g, unit, p.b, child(a, value, sel)); }
                return;
            }
            let inner = m.pattern(p.b);
            if inner.tag != core::PatternTag.product { bindPatternTop(a, g, unit, p.b); return; }
            for item, at in m.patternChildren(p.b) {
                let sel = recordFieldSel(g, m, p.ty, at as u32);
                if sel == 0 { bindPatternTop(a, g, unit, item); } else { bindPattern(a, g, unit, item, child(a, value, sel)); }
            }
        },
        collection => {
            for item, at in m.patternChildren(pattern) {
                if p.c != 0 && (at as u32) == p.c - 1 { bindPattern(a, g, unit, item, value); }
                else { bindPattern(a, g, unit, item, child(a, value, SEL_ELEM)); }
            }
        },
        _ => {},
    }
}
recursive fn bindPatternTop(a: Analyzer&, g: Generator&, unit: u32, pattern: u32) {
    if pattern == 0 { return; }
    let m .= g.units[unit - 1];
    let p = m.pattern(pattern);
    match p.tag {
        bind => { setTop(a, localVertex(a, g, m, p.a)); },
        value => { escape(a, visit(a, g, unit, p.a)); },
        constructor, record_payload => { bindPatternTop(a, g, unit, p.b); },
        product, collection => { for item in m.patternChildren(pattern) { bindPatternTop(a, g, unit, item); } },
        _ => {},
    }
}

recursive fn updateNode(a: Analyzer&, g: Generator&, unit: u32, id: u32, want: bool) -> u32 {
    let m .= g.units[unit - 1];
    let info = m.updateInfo(id);
    let root = visit(a, g, unit, info.root);
    for selector in m.updateSelectors(id) {
        if selector.kind == core::UpdateKind.index { visit(a, g, unit, selector.index); }
    }
    if !want {
        escape(a, root);
        escape(a, visit(a, g, unit, info.value));
        setTop(a, localVertex(a, g, m, info.self_binding));
        return 0;
    }
    let v = nodeVertex(a, unit, id);
    unify(a, v, root);
    var location = v;
    var known = true;
    let path = m.updatePath(id);
    if path.len != 0 {
        for projection in path {
            let sel = projectionSel(a, g, m, projection);
            if sel == 0 { known = false; break; }
            location = child(a, location, sel);
        }
    } else {
        for selector in m.updateSelectors(id) {
            if selector.kind == core::UpdateKind.field {
                let sel = projectionSel(a, g, m, selector.projection);
                if sel == 0 { known = false; break; }
                location = child(a, location, sel);
            } else if selector.kind == core::UpdateKind.index {
                location = child(a, location, SEL_ELEM);
            } else {
                known = false; break;
            }
        }
    }
    let value = visit(a, g, unit, info.value);
    if !known {
        setTop(a, v);
        escape(a, value);
        setTop(a, localVertex(a, g, m, info.self_binding));
        return v;
    }
    unify(a, location, value);
    unify(a, localVertex(a, g, m, info.self_binding), location);
    return v;
}

recursive fn arrayOpNode(a: Analyzer&, g: Generator&, unit: u32, id: u32, want: bool) -> u32 {
    let m .= g.units[unit - 1];
    let op = m.arrayOperation(id);
    let children = m.children(id);
    let base = a.arg_stack.len;
    for item in children { a.arg_stack.push(visit(a, g, unit, item)); }
    let count = a.arg_stack.len - base;
    var v: u32 = 0;
    if want { v = nodeVertex(a, unit, id); }
    var handled = true;
    if op == collections::Op.get && count == 2 {
        let array = a.arg_stack[base];
        if v != 0 { if array == 0 { setTop(a, v); } else { unify(a, v, child(a, array, SEL_ELEM)); } }
    } else if op == collections::Op.set && count == 3 {
        if v != 0 { unify(a, v, a.arg_stack[base]); unify(a, child(a, v, SEL_ELEM), a.arg_stack[base + 2]); }
        else { escape(a, a.arg_stack[base]); escape(a, a.arg_stack[base + 2]); }
    } else if op == collections::Op.fill && count == 2 {
        if v != 0 { unify(a, child(a, v, SEL_ELEM), a.arg_stack[base + 1]); } else { escape(a, a.arg_stack[base + 1]); }
    } else if op == collections::Op.generate && count == 2 {
        var fv = a.arg_stack[base + 1];
        if fv == 0 { fv = topVertex(a); }
        if v != 0 { unify(a, child(a, v, SEL_ELEM), child(a, fv, SEL_RESULT)); } else { setTop(a, child(a, fv, SEL_RESULT)); }
    } else if (op == collections::Op.append || op == collections::Op.prepend) && count == 2 {
        if v != 0 { unify(a, v, a.arg_stack[base]); unify(a, child(a, v, SEL_ELEM), a.arg_stack[base + 1]); }
        else { escape(a, a.arg_stack[base]); escape(a, a.arg_stack[base + 1]); }
    } else if (op == collections::Op.identity || op == collections::Op.slice) && count >= 1 {
        if v != 0 { unify(a, v, a.arg_stack[base]); } else { escape(a, a.arg_stack[base]); }
    } else if op == collections::Op.concat && count == 2 {
        if v != 0 { unify(a, v, a.arg_stack[base]); unify(a, v, a.arg_stack[base + 1]); }
        else { escape(a, a.arg_stack[base]); escape(a, a.arg_stack[base + 1]); }
    } else if op == collections::Op.flatten && count == 1 {
        if v != 0 { if a.arg_stack[base] == 0 { setTop(a, v); } else { unify(a, v, child(a, a.arg_stack[base], SEL_ELEM)); } }
    } else if op == collections::Op.length {
    } else {
        handled = false;
    }
    if !handled {
        for at in base..a.arg_stack.len { escape(a, a.arg_stack[at]); }
        setTop(a, v);
    }
    a.arg_stack.resize(base, 0);
    return v;
}

recursive fn storageOpNode(a: Analyzer&, g: Generator&, unit: u32, id: u32, want: bool) -> u32 {
    let m .= g.units[unit - 1];
    let n = m.node(id);
    let op, decoded = squid_check_storage_ops::opFromCode(n.c);
    let children = m.children(id);
    let base = a.arg_stack.len;
    for item in children { a.arg_stack.push(visit(a, g, unit, item)); }
    let count = a.arg_stack.len - base;
    var v: u32 = 0;
    if want { v = nodeVertex(a, unit, id); }
    var handled = decoded == squid_error::Error.none;
    if handled {
        match op {
            length, indices, index, index_value, ramp, zeroize, zip_length => {},
            with_capacity => {},
            zip_start, zip_step, share, copy, from_frozen, reverse, full_view, suffix_view, view, slice, truncate, reserve, ref, load, swap => {
                if count >= 1 {
                    if v != 0 { unify(a, v, a.arg_stack[base]); } else { escape(a, a.arg_stack[base]); }
                } else { handled = false; }
            },
            read, at, link, pop => {
                if count >= 1 {
                    let container = a.arg_stack[base];
                    if v != 0 {
                        if container == 0 { setTop(a, v); } else { unify(a, v, child(a, container, SEL_ELEM)); }
                    }
                } else { handled = false; }
            },
            pop_sized => {
                if count == 1 {
                    let container = a.arg_stack[base];
                    if v != 0 {
                        if container == 0 { setTop(a, v); }
                        else {
                            unify(a, child(a, v, SEL_INDEX | 0), container);
                            unify(a, child(a, v, SEL_INDEX | 1), child(a, container, SEL_ELEM));
                        }
                    } else { escape(a, container); }
                } else { handled = false; }
            },
            replace_at => {
                if count == 3 {
                    let container = a.arg_stack[base];
                    let elem_in = a.arg_stack[base + 2];
                    if v != 0 {
                        if container == 0 { setTop(a, v); escape(a, elem_in); }
                        else {
                            unify(a, child(a, v, SEL_INDEX | 0), container);
                            unify(a, child(a, v, SEL_INDEX | 1), child(a, container, SEL_ELEM));
                            unify(a, child(a, container, SEL_ELEM), elem_in);
                        }
                    } else { escape(a, container); escape(a, elem_in); }
                } else { handled = false; }
            },
            push, push_sized, push_front => {
                if count == 2 {
                    if v != 0 { unify(a, v, a.arg_stack[base]); unify(a, child(a, v, SEL_ELEM), a.arg_stack[base + 1]); }
                    else { escape(a, a.arg_stack[base]); escape(a, a.arg_stack[base + 1]); }
                } else { handled = false; }
            },
            insert => {
                if count == 3 {
                    if v != 0 { unify(a, v, a.arg_stack[base]); unify(a, child(a, v, SEL_ELEM), a.arg_stack[base + 2]); }
                    else { escape(a, a.arg_stack[base]); escape(a, a.arg_stack[base + 2]); }
                } else { handled = false; }
            },
            extend, concat => {
                if count == 2 {
                    if v != 0 { unify(a, v, a.arg_stack[base]); unify(a, v, a.arg_stack[base + 1]); }
                    else { escape(a, a.arg_stack[base]); escape(a, a.arg_stack[base + 1]); }
                } else { handled = false; }
            },
            repeat => {
                if count == 2 {
                    if v != 0 { unify(a, child(a, v, SEL_ELEM), a.arg_stack[base + 1]); }
                    else { escape(a, a.arg_stack[base + 1]); }
                } else { handled = false; }
            },
            with_indices => {
                if count == 2 {
                    var cb = a.arg_stack[base + 1];
                    if cb == 0 { cb = topVertex(a); }
                    unify(a, child(a, cb, SEL_PARAM), a.arg_stack[base]);
                    if v != 0 { unify(a, v, child(a, cb, SEL_RESULT)); }
                } else { handled = false; }
            },
            _ => { handled = false; },
        }
    }
    if !handled {
        for at in base..a.arg_stack.len { escape(a, a.arg_stack[at]); }
        setTop(a, v);
    }
    a.arg_stack.resize(base, 0);
    return v;
}

recursive fn closureNode(a: Analyzer&, g: Generator&, unit: u32, id: u32) -> u32 {
    let m .= g.units[unit - 1];
    let info = m.closure(id);
    let v = nodeVertex(a, unit, id);
    let lambda = lambdaOf(a, KIND_CLOSURE, unit, id, 0);
    if a.with_depth > 0 || a.poly_depth > 0 || a.comptime_depth > 0 {
        a.lambdas[lambda as i64].flags = a.lambdas[lambda as i64].flags | LAMBDA_UNSAFE;
    }
    for capture in m.closureCaptures(id) {
        if capture < (m.bindings.len as u32) {
            let b = m.binding(capture);
            let is_cell = a.with_cells.count != 0 && squid_direct_map::contains(a.with_cells, key(unit, capture));
            if is_cell || b.scheme.variables.len != 0 || (b.ty != 0 && m.types.node(b.ty).tag == types::Tag.forall) {
                a.lambdas[lambda as i64].flags = a.lambdas[lambda as i64].flags | LAMBDA_UNSAFE;
            }
        }
    }
    addMember(a, v, lambda);
    let parameter = localVertex(a, g, m, info.parameter.binding);
    unify(a, child(a, v, SEL_PARAM), parameter);
    a.open_closures.push(v);
    let body = visit(a, g, unit, info.body);
    a.open_closures.pop();
    unify(a, child(a, v, SEL_RESULT), body);
    return v;
}

recursive fn loopNode(a: Analyzer&, g: Generator&, unit: u32, id: u32) {
    let m .= g.units[unit - 1];
    let info = m.loopInfo(id);
    let first = visit(a, g, unit, info.first);
    escape(a, visit(a, g, unit, info.end));
    if info.kind == core::LoopKind.array || info.kind == core::LoopKind.update_ {
        bindPattern(a, g, unit, info.pattern, child(a, first, SEL_ELEM));
        if info.kind == core::LoopKind.update_ {
            let carries = m.loopCarries(id);
            if carries.len > 0 {
                unify(a, first, localVertex(a, g, m, carries[0].incoming));
                unify(a, first, localVertex(a, g, m, carries[0].iteration));
                unify(a, first, localVertex(a, g, m, carries[0].outgoing));
            }
            if info.end != 0 {
                for wb_ref in m.children(info.end) {
                    escape(a, visit(a, g, unit, wb_ref));
                }
            }
        }
    } else {
        escape(a, first);
        bindPattern(a, g, unit, info.pattern, 0);
    }
    for carry in m.loopCarries(id) {
        let iteration = localVertex(a, g, m, carry.iteration);
        if iteration == 0 { continue; }
        unify(a, iteration, localVertex(a, g, m, carry.incoming));
        unify(a, iteration, localVertex(a, g, m, carry.backedge));
        unify(a, iteration, localVertex(a, g, m, carry.outgoing));
    }
    visit(a, g, unit, info.body);
}

// ---- Reference graph and components -------------------------------------

fn hashBytes(s: const u8[:]) -> u64 {
    var h: u64 = 0xcbf29ce484222325;
    for b in s { h = (h ^ (b as u64)) * 0x100000001b3; }
    if h == 0 { h = 1; }
    return h;
}
inline fn markReachable(a: Analyzer&, gi: i64) {
    if gi < 0 || gi >= a.globals.len || a.globals[gi].reachable { return; }
    a.globals[gi].reachable = true;
    a.reach_q.push(gi as u32);
}
fn expandAllDispatch(a: Analyzer&) {
    if a.expanded_all_dispatch { return; }
    a.expanded_all_dispatch = true;
    for tgi in a.all_dispatch_gis { markReachable(a, tgi as i64); }
}
fn expandAssocOps(a: Analyzer&) {
    if a.expanded_ops { return; }
    a.expanded_ops = true;
    for tgi in a.assoc_op_gis { markReachable(a, tgi as i64); }
}
fn expandMemberSymbol(a: Analyzer&, g: Generator&, m: const Module&, symbol: u32) {
    if symbol == 0 { expandAllDispatch(a); return; }
    let fname, ok = g.types.fieldNameOf(m, symbol, true);
    if !ok { expandAllDispatch(a); return; }
    let mk = fname as u64;
    if squid_direct_map::contains(a.expanded_members, mk) { return; }
    squid_direct_map::put(a.expanded_members, mk, 1);
    var cur, found = squid_direct_map::get(a.assoc_name_heads, mk);
    while found && cur != 0 {
        let idx = (cur - 1) as i64;
        markReachable(a, a.assoc_name_gi[idx] as i64);
        cur = a.assoc_name_next[idx];
    }
    var icur, ifound = squid_direct_map::get(a.impl_member_heads, mk);
    while ifound && icur != 0 {
        let idx = (icur - 1) as i64;
        markReachable(a, a.impl_member_gi[idx] as i64);
        icur = a.impl_member_next[idx];
    }
}
fn expandContract(a: Analyzer&, unit: u32, decl: u32) {
    let ck = key(unit, decl);
    if squid_direct_map::contains(a.expanded_contracts, ck) { return; }
    squid_direct_map::put(a.expanded_contracts, ck, 1);
    var cur, found = squid_direct_map::get(a.impl_contract_heads, ck);
    while found && cur != 0 {
        let idx = (cur - 1) as i64;
        markReachable(a, a.impl_contract_gi[idx] as i64);
        cur = a.impl_contract_next[idx];
    }
}

fn collectEdges(a: Analyzer&, g: Generator&, m: const Module&, root: u32, owner_gi: i64) {
    let record_edges = owner_gi >= 0;
    let base = a.work.len;
    a.work.push(root);
    while a.work.len > base {
        let id = a.work.pop();
        if id == 0 { continue; }
        let n = m.node(id);
        match n.tag {
            reference => {
                let target = m.reference(id);
                var gi: i64 = -1;
                if target.unit == 0 {
                    if target.binding < (m.bindings.len as u32) {
                        let bk = m.binding(target.binding).kind;
                        if bk == iface::Kind.global {
                            gi = globalOf(a, m.unit, target.binding);
                        } else if bk == iface::Kind.external {
                            let resolved = g.resolve(m, target);
                            gi = globalOf(a, resolved.unit, resolved.binding);
                        }
                    }
                } else {
                    let resolved = g.resolve(m, target);
                    gi = globalOf(a, resolved.unit, resolved.binding);
                }
                if gi >= 0 {
                    markReachable(a, gi);
                    if record_edges {
                        a.gl_edges.push(gi as u32);
                        if a.globals[gi].kind == GLOBAL_FUNCTION || a.globals[gi].kind == GLOBAL_PRIMITIVE {
                            a.globals[owner_gi].has_higher_order = true;
                        }
                    }
                }
            },
            call => {
                let info = m.call(id);
                var gi: i64 = -1;
                if info.target.unit == 0 && info.target.binding < (m.bindings.len as u32) &&
                    m.binding(info.target.binding).kind == iface::Kind.global {
                    gi = globalOf(a, m.unit, info.target.binding);
                } else {
                    let resolved = g.resolve(m, info.target);
                    gi = globalOf(a, resolved.unit, resolved.binding);
                }
                if gi >= 0 {
                    markReachable(a, gi);
                    if record_edges {
                        a.gl_edges.push(gi as u32);
                        if a.globals[gi].kind == GLOBAL_PRIMITIVE {
                            a.globals[owner_gi].has_higher_order = true;
                        } else if a.globals[gi].kind == GLOBAL_FUNCTION {
                            if info.arguments.len != (a.globals[gi].param_count as i64) {
                                a.globals[owner_gi].has_higher_order = true;
                            }
                        }
                    }
                } else if record_edges {
                    a.globals[owner_gi].has_higher_order = true;
                }
                for item in info.arguments { a.work.push(item); }
            },
            project => {
                a.work.push(n.a);
                var need_method = mayDispatch(m, id);
                if !need_method && !isFieldProjection(a, g, m, n.b) { need_method = true; }
                if need_method && receiverFieldSel(a, g, m, m.typeOf(n.a), m.projection(n.b).field) != 0 { need_method = false; }
                if need_method {
                    let field = m.projection(n.b).field;
                    let target, ok = resolveMethodTarget(g, m, m.typeOf(n.a), field);
                    if ok {
                        let gi = resolvedGlobal(a, g, m, target);
                        if gi >= 0 {
                            markReachable(a, gi);
                            if record_edges {
                                a.gl_edges.push(gi as u32);
                                if a.globals[gi].kind == GLOBAL_PRIMITIVE {
                                    a.globals[owner_gi].has_higher_order = true;
                                } else if a.globals[gi].kind == GLOBAL_FUNCTION {
                                    if a.globals[gi].param_count != 1 { a.globals[owner_gi].has_higher_order = true; }
                                }
                            }
                        } else {
                            noteUnresolvedMember(a, g, m, field);
                            if record_edges && !a.globals[owner_gi].has_higher_order && (holds(a, g, m, n.ty) || holds(a, g, m, m.typeOf(n.a))) { a.globals[owner_gi].has_higher_order = true; }
                            expandMemberSymbol(a, g, m, field);
                        }
                    } else {
                        noteUnresolvedMember(a, g, m, field);
                        if record_edges && !a.globals[owner_gi].has_higher_order && (holds(a, g, m, n.ty) || holds(a, g, m, m.typeOf(n.a))) { a.globals[owner_gi].has_higher_order = true; }
                        expandMemberSymbol(a, g, m, field);
                    }
                }
            },
            closure => {
                if record_edges { a.globals[owner_gi].has_higher_order = true; }
                a.work.push(m.closure(id).body);
            },
            constructor_function, primitive_function, operation_value => {
                if record_edges { a.globals[owner_gi].has_higher_order = true; }
            },
            apply => {
                if record_edges { a.globals[owner_gi].has_higher_order = true; }
                a.work.push(n.a); a.work.push(n.b);
            },
            fork_ => {
                if record_edges && !a.globals[owner_gi].has_higher_order && holds(a, g, m, n.ty) { a.globals[owner_gi].has_higher_order = true; }
                a.work.push(n.a);
            },
            with_handle => {
                if record_edges { a.globals[owner_gi].has_higher_order = true; }
                for item in m.children(id) { a.work.push(item); }
                a.work.push(n.a);
            },
            effect_provider, handle => {
                if record_edges { a.globals[owner_gi].has_higher_order = true; }
                a.work.push(n.a); a.work.push(n.b);
            },
            state_provider => {
                if record_edges { a.globals[owner_gi].has_higher_order = true; }
                a.work.push(n.a); a.work.push(n.b); a.work.push(n.c);
            },
            associated => {
                if n.op != core::Op.none { a.all_associated_ops = true; expandAssocOps(a); }
                if n.c != 0 { noteUnresolvedMember(a, g, m, n.c); expandMemberSymbol(a, g, m, n.c); }
                if record_edges && !a.globals[owner_gi].has_higher_order && (holds(a, g, m, n.ty) || holds(a, g, m, m.typeOf(n.a)) || (n.b != 0 && holds(a, g, m, m.typeOf(n.b)))) { a.globals[owner_gi].has_higher_order = true; }
                a.work.push(n.a); a.work.push(n.b);
            },
            result_associated => {
                noteUnresolvedMember(a, g, m, n.b);
                expandMemberSymbol(a, g, m, n.b);
                if record_edges && !a.globals[owner_gi].has_higher_order && (holds(a, g, m, n.ty) || holds(a, g, m, m.typeOf(n.a))) { a.globals[owner_gi].has_higher_order = true; }
                a.work.push(n.a);
            },
            contract_method => {
                if n.a < (m.member_templates.len as u32) {
                    let contract = m.member_templates[n.a].contract;
                    noteUnresolvedContract(a, key(contract.unit, contract.decl));
                    expandContract(a, contract.unit, contract.decl);
                } else {
                    a.all_members_unresolved = true;
                    expandAllDispatch(a);
                }
                if record_edges && !a.globals[owner_gi].has_higher_order && holds(a, g, m, n.ty) { a.globals[owner_gi].has_higher_order = true; }
                for item in m.children(id) {
                    if record_edges && !a.globals[owner_gi].has_higher_order && holds(a, g, m, m.typeOf(item)) { a.globals[owner_gi].has_higher_order = true; }
                    a.work.push(item);
                }
            },
            scalar => {
                if n.c == 1 {
                    a.all_associated_ops = true;
                    expandAssocOps(a);
                    if record_edges && !a.globals[owner_gi].has_higher_order && (holds(a, g, m, n.ty) || holds(a, g, m, m.typeOf(n.a)) || (n.b != 0 && holds(a, g, m, m.typeOf(n.b)))) { a.globals[owner_gi].has_higher_order = true; }
                }
                a.work.push(n.a); a.work.push(n.b);
            },
            comptime_for => {
                if record_edges { a.globals[owner_gi].has_higher_order = true; }
                if m.extra[n.c + 2] == 4 { a.work.push(m.extra[n.c + 3]); a.work.push(m.extra[n.c + 4]); }
                a.work.push(n.b);
            },
            comptime_if => {
                if record_edges && !a.globals[owner_gi].has_higher_order && holds(a, g, m, n.ty) { a.globals[owner_gi].has_higher_order = true; }
                a.work.push(n.a); a.work.push(n.b); a.work.push(n.c);
            },
            if_value, if_stmt => { a.work.push(n.a); a.work.push(n.b); a.work.push(n.c); },
            comptime_meta => {
                if record_edges && !a.globals[owner_gi].has_higher_order && holds(a, g, m, n.ty) { a.globals[owner_gi].has_higher_order = true; }
                if n.c == 0 { a.work.push(n.a); } else if n.c == 8 || n.c == 9 { a.work.push(n.b); }
            },
            staging => {
                if record_edges && !a.globals[owner_gi].has_higher_order && holds(a, g, m, n.ty) { a.globals[owner_gi].has_higher_order = true; }
                a.work.push(n.a); a.work.push(n.b);
            },
            logical, type_same => { a.work.push(n.a); a.work.push(n.b); },
            block_, suite, use_batch, product, record, array, array_op, storage => { for item in m.children(id) { a.work.push(item); } },
            bind => {
                if record_edges && n.c >= 2 { a.globals[owner_gi].has_higher_order = true; }
                a.work.push(n.b);
            },
            construct => { a.work.push(n.b); },
            return_, trace => { a.work.push(n.a); },
            pattern_bind => { a.work.push(n.b); a.work.push(n.c); collectPatternEdges(a, m, n.a); },
            match_ => {
                for item in m.matchInputs(id) { a.work.push(item); }
                for arm in m.matchArms(id) {
                    a.work.push(arm.guard_); a.work.push(arm.body);
                    for row in m.armRows(arm) { for pattern in m.rowPatterns(row) { collectPatternEdges(a, m, pattern); } }
                }
            },
            loop_ => {
                let info = m.loopInfo(id);
                a.work.push(info.first); a.work.push(info.end); a.work.push(info.body);
                collectPatternEdges(a, m, info.pattern);
            },
            break_ => { for item in m.breakValues(id) { a.work.push(item); } },
            update => {
                let info = m.updateInfo(id);
                a.work.push(info.root); a.work.push(info.value);
                for selector in m.updateSelectors(id) { if selector.kind == core::UpdateKind.index { a.work.push(selector.index); } }
            },
            effect_reflection => {
                if record_edges && !a.globals[owner_gi].has_higher_order && holds(a, g, m, n.ty) { a.globals[owner_gi].has_higher_order = true; }
                if n.a == 2 || n.a == 3 || n.a == 4 { a.work.push(n.b); }
                if n.c != 0 { a.work.push(n.c); }
            },
            spark => {
                if record_edges && !a.globals[owner_gi].has_higher_order && holds(a, g, m, n.ty) { a.globals[owner_gi].has_higher_order = true; }
                let info = m.sparkInfo(id);
                a.work.push(info.source); a.work.push(info.end); a.work.push(info.init); a.work.push(info.combine); a.work.push(info.body);
                let dims = m.sparkExtraDimCount(id);
                for dim in 0..dims { a.work.push(m.sparkExtraDimStart(id, dim)); a.work.push(m.sparkExtraDimEnd(id, dim)); }
            },
            flat_op => {
                if record_edges && !a.globals[owner_gi].has_higher_order && holds(a, g, m, n.ty) { a.globals[owner_gi].has_higher_order = true; }
                if core::flatOpHasOperand(n.c) { a.work.push(n.a); }
            },
            _ => {},
        }
    }
}
fn collectPatternEdges(a: Analyzer&, m: const Module&, pattern: u32) {
    if pattern == 0 { return; }
    let base = a.scratch_edges.len;
    a.scratch_edges.push(pattern);
    while a.scratch_edges.len > base {
        let current = a.scratch_edges.pop();
        if current == 0 { continue; }
        let p = m.pattern(current);
        match p.tag {
            value => { a.work.push(p.a); },
            constructor, record_payload => { a.scratch_edges.push(p.b); },
            product, collection => { for item in m.patternChildren(current) { a.scratch_edges.push(item); } },
            _ => {},
        }
    }
}

fn components_(a: Analyzer&) {
    let count = a.globals.len;
    var counter: u32 = 1;
    for start in 0..count {
        if !a.globals[start].reachable || a.globals[start].visit_index != 0 { continue; }
        a.tj_call.push(start as u32); a.tj_next.push(0);
        a.globals[start].visit_index = counter; a.globals[start].low_link = counter; counter += 1;
        a.tj_stack.push(start as u32); a.globals[start].on_stack = true;
        while a.tj_call.len > 0 {
            let v = a.tj_call[a.tj_call.len - 1] as i64;
            let at = a.tj_next[a.tj_next.len - 1];
            if at < a.globals[v].edge_len {
                a.tj_next[a.tj_next.len - 1] = at + 1;
                let w = a.gl_edges[(a.globals[v].edge_start + at) as i64] as i64;
                if a.globals[w].visit_index == 0 {
                    a.globals[w].visit_index = counter; a.globals[w].low_link = counter; counter += 1;
                    a.tj_stack.push(w as u32); a.globals[w].on_stack = true;
                    a.tj_call.push(w as u32); a.tj_next.push(0);
                } else if a.globals[w].on_stack {
                    a.globals[v].low_link = min(a.globals[v].low_link, a.globals[w].visit_index);
                }
                continue;
            }
            a.tj_call.pop(); a.tj_next.pop();
            if a.tj_call.len > 0 {
                let parent = a.tj_call[a.tj_call.len - 1] as i64;
                a.globals[parent].low_link = min(a.globals[parent].low_link, a.globals[v].low_link);
            }
            if a.globals[v].low_link == a.globals[v].visit_index {
                a.component_start.push(a.components.len as u32);
                loop {
                    let w = a.tj_stack.pop();
                    a.globals[w as i64].on_stack = false;
                    a.components.push(w);
                    if (w as i64) == v { break; }
                }
            }
        }
    }
    a.component_start.push(a.components.len as u32);
}

// ---- Driver ---------------------------------------------------------------

fn disabledByEnvironment() -> bool {
    let name = "SQUID_NO_LSS\0";
    return squid_native::environment_size(name[0]) >= 0;
}
fn tracing() -> bool {
    let name = "SQUID_LSS_TRACE\0";
    return squid_native::environment_size(name[0]) >= 0;
}

fn clearStateResults(g: Generator&) {
    g.s.ls_ready = false;
    squid_direct_map::clear(g.s.ls_nodes);
    squid_direct_map::clear(g.s.ls_globals);
    squid_direct_map::clear(g.s.ls_global_results);
    squid_direct_map::clear(g.s.ls_node_fields);
    squid_direct_map::clear(g.s.ls_canonical_closures);
    squid_direct_map::clear(g.s.recursive_globals);
    // Note: ls_sets/ls_field_entries/ls_lambdas are grow-only on State;
    // fresh State starts empty and resetUnitCaches only sets ls_ready = false.
}

// ---- Incremental pre-scan overlapped with persistent checking -------------

fn isFieldProjectionLocal(m: const Module&, index: u32) -> bool {
    let projection = m.projection(index);
    let variants = m.projectionVariants(index);
    let source = stripped(m, projection.source_type);
    if variants.len == 1 && projection.nominal.decl == 0 {
        if source != 0 && m.types.node(source).tag == types::Tag.product {
            return true;
        }
    }
    if variants.len != 0 && projection.nominal.decl != 0 {
        return true;
    }
    return recordHasField(m, projection.source_type, projection.field);
}

fn preCollectPatternEdges(m: const Module&, pattern: u32) {
    if pattern == 0 { return; }
    let base = pre_pat_work.len;
    pre_pat_work.push(pattern);
    while pre_pat_work.len > base {
        let current = pre_pat_work.pop();
        if current == 0 { continue; }
        let p = m.pattern(current);
        match p.tag {
            value => { pre_work.push(p.a); },
            constructor, record_payload => { pre_pat_work.push(p.b); },
            product, collection => { for item in m.patternChildren(current) { pre_pat_work.push(item); } },
            _ => {},
        }
    }
}

fn preScanRoot(m: const Module&, root: u32, proj_start: u32, record_edges: bool, out_ho: bool&) {
    let base = pre_work.len;
    pre_work.push(root);
    while pre_work.len > base {
        let id = pre_work.pop();
        if id == 0 { continue; }
        let n = m.node(id);
        match n.tag {
            reference => {
                let target = m.reference(id);
                if target.unit == 0 {
                    if target.binding < (m.bindings.len as u32) {
                        let bk = m.binding(target.binding).kind;
                        if bk == iface::Kind.global {
                            pre_events.push(PreEvent { tag: PRE_EV_REF_LOCAL, a: target.binding });
                        } else if bk == iface::Kind.external {
                            pre_events.push(PreEvent { tag: PRE_EV_REF_EXT, a: target.unit, b: target.binding });
                        }
                    }
                } else {
                    pre_events.push(PreEvent { tag: PRE_EV_REF_EXT, a: target.unit, b: target.binding });
                }
            },
            call => {
                let info = m.call(id);
                pre_events.push(PreEvent { tag: PRE_EV_CALL, a: info.target.unit, b: info.target.binding, c: info.arguments.len as u32 });
                for item in info.arguments { pre_work.push(item); }
            },
            project => {
                pre_work.push(n.a);
                var need_method = mayDispatch(m, id);
                if !need_method && pre_proj_is_field[(proj_start + n.b) as i64] != 2 { need_method = true; }
                if need_method {
                    pre_events.push(PreEvent { tag: PRE_EV_METHOD_PROJ, a: n.b, b: n.ty, c: m.typeOf(n.a) });
                }
            },
            closure => {
                if record_edges { out_ho = true; }
                pre_work.push(m.closure(id).body);
            },
            constructor_function, primitive_function, operation_value => {
                if record_edges { out_ho = true; }
            },
            apply => {
                if record_edges { out_ho = true; }
                pre_work.push(n.a); pre_work.push(n.b);
            },
            fork_ => {
                if record_edges && !out_ho {
                    if n.ty == 0 { out_ho = true; }
                    else if n.ty > types::never { pre_events.push(PreEvent { tag: PRE_EV_HOLDS_TY, a: n.ty }); }
                }
                pre_work.push(n.a);
            },
            with_handle => {
                if record_edges { out_ho = true; }
                for item in m.children(id) { pre_work.push(item); }
                pre_work.push(n.a);
            },
            effect_provider, handle => {
                if record_edges { out_ho = true; }
                pre_work.push(n.a); pre_work.push(n.b);
            },
            state_provider => {
                if record_edges { out_ho = true; }
                pre_work.push(n.a); pre_work.push(n.b); pre_work.push(n.c);
            },
            associated => {
                let fl: u8 = if n.op != core::Op.none { 1 } else { 0 };
                pre_events.push(PreEvent { tag: PRE_EV_ASSOC, flags: fl, a: n.c, b: n.ty, c: m.typeOf(n.a) });
                if record_edges && !out_ho && n.b != 0 {
                    let bty = m.typeOf(n.b);
                    if bty == 0 { out_ho = true; }
                    else if bty > types::never { pre_events.push(PreEvent { tag: PRE_EV_HOLDS_TY, a: bty }); }
                }
                pre_work.push(n.a); pre_work.push(n.b);
            },
            result_associated => {
                pre_events.push(PreEvent { tag: PRE_EV_RESULT_ASSOC, a: n.b, b: n.ty, c: m.typeOf(n.a) });
                pre_work.push(n.a);
            },
            contract_method => {
                pre_events.push(PreEvent { tag: PRE_EV_CONTRACT_METHOD, a: n.a, b: n.ty });
                for item in m.children(id) {
                    if record_edges && !out_ho {
                        let ity = m.typeOf(item);
                        if ity == 0 { out_ho = true; }
                        else if ity > types::never { pre_events.push(PreEvent { tag: PRE_EV_HOLDS_TY, a: ity }); }
                    }
                    pre_work.push(item);
                }
            },
            scalar => {
                if n.c == 1 {
                    let bty = if n.b != 0 { m.typeOf(n.b) } else { types::unit };
                    let has_b: u8 = if n.b != 0 { 1 } else { 0 };
                    pre_events.push(PreEvent { tag: PRE_EV_SCALAR_OP, flags: has_b, a: n.ty, b: m.typeOf(n.a), c: bty });
                }
                pre_work.push(n.a); pre_work.push(n.b);
            },
            comptime_for => {
                if record_edges { out_ho = true; }
                if m.extra[n.c + 2] == 4 { pre_work.push(m.extra[n.c + 3]); pre_work.push(m.extra[n.c + 4]); }
                pre_work.push(n.b);
            },
            comptime_if => {
                if record_edges && !out_ho {
                    if n.ty == 0 { out_ho = true; }
                    else if n.ty > types::never { pre_events.push(PreEvent { tag: PRE_EV_HOLDS_TY, a: n.ty }); }
                }
                pre_work.push(n.a); pre_work.push(n.b); pre_work.push(n.c);
            },
            if_value, if_stmt => { pre_work.push(n.a); pre_work.push(n.b); pre_work.push(n.c); },
            comptime_meta => {
                if record_edges && !out_ho {
                    if n.ty == 0 { out_ho = true; }
                    else if n.ty > types::never { pre_events.push(PreEvent { tag: PRE_EV_HOLDS_TY, a: n.ty }); }
                }
                if n.c == 0 { pre_work.push(n.a); } else if n.c == 8 || n.c == 9 { pre_work.push(n.b); }
            },
            staging => {
                if record_edges && !out_ho {
                    if n.ty == 0 { out_ho = true; }
                    else if n.ty > types::never { pre_events.push(PreEvent { tag: PRE_EV_HOLDS_TY, a: n.ty }); }
                }
                pre_work.push(n.a); pre_work.push(n.b);
            },
            logical, type_same => { pre_work.push(n.a); pre_work.push(n.b); },
            block_, suite, use_batch, product, record, array, array_op, storage => { for item in m.children(id) { pre_work.push(item); } },
            bind => {
                if record_edges && n.c >= 2 { out_ho = true; }
                pre_work.push(n.b);
            },
            construct => { pre_work.push(n.b); },
            return_, trace => { pre_work.push(n.a); },
            pattern_bind => { pre_work.push(n.b); pre_work.push(n.c); preCollectPatternEdges(m, n.a); },
            match_ => {
                for item in m.matchInputs(id) { pre_work.push(item); }
                for arm in m.matchArms(id) {
                    pre_work.push(arm.guard_); pre_work.push(arm.body);
                    for row in m.armRows(arm) { for pattern in m.rowPatterns(row) { preCollectPatternEdges(m, pattern); } }
                }
            },
            loop_ => {
                let info = m.loopInfo(id);
                pre_work.push(info.first); pre_work.push(info.end); pre_work.push(info.body);
                preCollectPatternEdges(m, info.pattern);
            },
            break_ => { for item in m.breakValues(id) { pre_work.push(item); } },
            update => {
                let info = m.updateInfo(id);
                pre_work.push(info.root); pre_work.push(info.value);
                for selector in m.updateSelectors(id) { if selector.kind == core::UpdateKind.index { pre_work.push(selector.index); } }
            },
            effect_reflection => {
                if record_edges && !out_ho {
                    if n.ty == 0 { out_ho = true; }
                    else if n.ty > types::never { pre_events.push(PreEvent { tag: PRE_EV_HOLDS_TY, a: n.ty }); }
                }
                if n.a == 2 || n.a == 3 || n.a == 4 { pre_work.push(n.b); }
                if n.c != 0 { pre_work.push(n.c); }
            },
            spark => {
                if record_edges && !out_ho {
                    if n.ty == 0 { out_ho = true; }
                    else if n.ty > types::never { pre_events.push(PreEvent { tag: PRE_EV_HOLDS_TY, a: n.ty }); }
                }
                let info = m.sparkInfo(id);
                pre_work.push(info.source); pre_work.push(info.end); pre_work.push(info.init); pre_work.push(info.combine); pre_work.push(info.body);
                let dims = m.sparkExtraDimCount(id);
                for dim in 0..dims { pre_work.push(m.sparkExtraDimStart(id, dim)); pre_work.push(m.sparkExtraDimEnd(id, dim)); }
            },
            flat_op => {
                if record_edges && !out_ho {
                    if n.ty == 0 { out_ho = true; }
                    else if n.ty > types::never { pre_events.push(PreEvent { tag: PRE_EV_HOLDS_TY, a: n.ty }); }
                }
                if core::flatOpHasOperand(n.c) { pre_work.push(n.a); }
            },
            _ => {},
        }
    }
}

recursive fn preHoldsDepth(units: const Module[:], m: const Module&, type_start: u32, ty: TId, depth: i64, valid: bool&) -> bool {
    if ty == 0 { return true; }
    if ty <= types::never { return false; }
    if depth > 48 { valid = false; return true; }
    let tidx = (type_start as i64) + (ty as i64);
    let memo = pre_type_memo[tidx];
    if memo != 0 { return memo == 2; }
    let n = m.types.node(ty);
    match n.tag {
        absent, unit, boolean, unsigned32, floating32, never, unsigned8, signed32, unsigned64, signed64, floating64, signed8, unsigned16, signed16, erased_proof, type_constructor => {
            pre_type_memo[tidx] = 1;
            return false;
        },
        _ => {},
    }
    var sub_valid = true;
    var res = true;
    match n.tag {
        forall, usage, array, list, cursor => { res = preHoldsDepth(units, m, type_start, n.a, depth + 1, sub_valid); },
        product => {
            res = false;
            for item in m.types.extra[n.a..n.a + n.b] {
                if preHoldsDepth(units, m, type_start, item, depth + 1, sub_valid) { res = true; break; }
            }
        },
        record => {
            res = false;
            for at in 0..(n.b as i64) {
                if preHoldsDepth(units, m, type_start, m.types.recordField(n, at).ty, depth + 1, sub_valid) { res = true; break; }
            }
        },
        nominal => {
            res = false;
            for argument in m.types.nominalArguments(n) {
                if preHoldsDepth(units, m, type_start, argument, depth + 1, sub_valid) { res = true; break; }
            }
            if !res { res = preNominalHolds(units, types::NominalIdentity { n.a, n.b }, depth, sub_valid); }
        },
        _ => { res = true; },
    }
    if sub_valid {
        pre_type_memo[tidx] = if res { 2 } else { 1 };
    } else {
        valid = false;
    }
    return res;
}

recursive fn preNominalHolds(units: const Module[:], identity: types::NominalIdentity, depth: i64, valid: bool&) -> bool {
    if identity.unit == 0 || identity.unit == 0xffffffff { return false; }
    let nkey = key(identity.unit, identity.decl);
    let entry, indexed = squid_direct_map::get(pre_nom_index, nkey);
    if !indexed {
        if (identity.unit as i64) <= pre_units.len && !pre_units[(identity.unit - 1) as i64].scanned {
            valid = false;
        }
        return true;
    }
    let ei = entry as i64;
    let memo = pre_nom_memo[ei];
    if memo != 0 { return memo == 2; }
    pre_nom_memo[ei] = 2;
    let owner_unit = pre_nom_unit[ei];
    let ni = pre_nom_idx[ei];
    let om .= units[owner_unit - 1];
    let nom = om.nominals[ni as i64];
    let ctors = om.nominalConstructors(ni);
    var sub_valid = true;
    var res = true;
    if !(nom.is_opaque && ctors.len == 0) {
        res = false;
        for ci in ctors {
            let payload = om.constructors[ci].payload;
            if payload != 0 && prePayloadHolds(units, om, payload, depth + 1, sub_valid) { res = true; break; }
        }
    }
    if sub_valid {
        pre_nom_memo[ei] = if res { 2 } else { 1 };
    } else {
        pre_nom_memo[ei] = 0;
        valid = false;
    }
    return res;
}

recursive fn prePayloadHolds(units: const Module[:], m: const Module&, ty: TId, depth: i64, valid: bool&) -> bool {
    if depth > 48 { valid = false; return true; }
    let n = m.types.node(ty);
    match n.tag {
        variable, bound, rigid => { return false; },
        forall, usage, array, list, cursor => { return prePayloadHolds(units, m, n.a, depth + 1, valid); },
        product => {
            for item in m.types.extra[n.a..n.a + n.b] {
                if prePayloadHolds(units, m, item, depth + 1, valid) { return true; }
            }
            return false;
        },
        record => {
            for at in 0..(n.b as i64) {
                if prePayloadHolds(units, m, m.types.recordField(n, at).ty, depth + 1, valid) { return true; }
            }
            return false;
        },
        nominal => {
            for argument in m.types.nominalArguments(n) {
                if prePayloadHolds(units, m, argument, depth + 1, valid) { return true; }
            }
            return preNominalHolds(units, types::NominalIdentity { n.a, n.b }, depth + 1, valid);
        },
        _ => {
            let pu = pre_units[(m.unit - 1) as i64];
            if !pu.types_alloc {
                // Target unit hasn't allocated its type_memo slice yet; evaluate directly.
                if ty == 0 { return true; }
                if ty <= types::never { return false; }
                match n.tag {
                    absent, unit, boolean, unsigned32, floating32, never, unsigned8, signed32, unsigned64, signed64, floating64, signed8, unsigned16, signed16, erased_proof, type_constructor => { return false; },
                    _ => { return true; },
                }
            }
            return preHoldsDepth(units, m, pu.type_start, ty, depth + 1, valid);
        },
    }
}

fn beginPreLss(unit_count: i64) -> u64 {
    if unit_count < 16 || disabledByEnvironment() { return 0; }
    pre_lss_token = squid_native::fresh_owner_id();
    pre_active_token = 0;
    pre_units.clear();
    pre_units.resize(unit_count, PreUnit {});
    pre_bodies.clear();
    pre_events.clear();
    pre_proj_is_field.clear();
    pre_type_memo.clear();
    pre_nom_unit.clear();
    pre_nom_idx.clear();
    pre_nom_memo.clear();
    pre_work.clear();
    pre_pat_work.clear();
    squid_direct_map::clear(pre_nom_index);
    squid_direct_map::reserve(pre_nom_index, min(unit_count * 12, 4096));
    return pre_lss_token;
}

fn releasePreLss(token: u64) {
    if token == 0 || token != pre_lss_token { return; }
    pre_lss_token = 0;
    pre_active_token = 0;
    pre_units.clear();
    pre_bodies.clear();
    pre_events.clear();
    pre_proj_is_field.clear();
    pre_type_memo.clear();
    pre_nom_unit.clear();
    pre_nom_idx.clear();
    pre_nom_memo.clear();
    pre_work.clear();
    pre_pat_work.clear();
    squid_direct_map::clear(pre_nom_index);
}

fn setActivePreLss(token: u64) {
    pre_active_token = token;
}

fn preScanUnit(token: u64, units: const Module[:], unit: u32) {
    if token == 0 || token != pre_lss_token || unit == 0 || (unit as i64) > pre_units.len { return; }
    let u_idx = (unit - 1) as i64;
    if pre_units[u_idx].scanned { return; }
    let m .= units[u_idx];
    let unit_count = pre_units.len as u32;
    for nom, ni in m.nominals {
        if ni == 0 || nom.identity.decl == 0 { continue; }
        if nom.identity.unit != unit && nom.identity.unit >= 1 && nom.identity.unit <= unit_count { continue; }
        let nkey = key(nom.identity.unit, nom.identity.decl);
        if !squid_direct_map::contains(pre_nom_index, nkey) {
            let idx = pre_nom_unit.len as u32;
            pre_nom_unit.push(unit);
            pre_nom_idx.push(ni as u32);
            pre_nom_memo.push(0);
            squid_direct_map::put(pre_nom_index, nkey, idx);
        }
    }
    let proj_start = pre_proj_is_field.len as u32;
    for pi in 0..m.projections.len {
        pre_proj_is_field.push(if isFieldProjectionLocal(m, pi as u32) { 2 } else { 1 });
    }
    let body_start = pre_bodies.len as u32;
    pre_bodies.resize(pre_bodies.len + m.bodies.len, PreBody {});
    for body, at in m.bodies {
        if at == 0 || body.root == 0 || body.binding == 0 { continue; }
        if body.binding >= (m.bindings.len as u32) { continue; }
        let ev_start = pre_events.len as u32;
        var ho = false;
        preScanRoot(m, body.root, proj_start, true, ho);
        let ev_len = (pre_events.len as u32) - ev_start;
        pre_bodies[(body_start as i64) + at] = PreBody { ev_start: ev_start, ev_len: ev_len, ho: ho, sig_holds: 0 };
    }
    let tag_ev_start = pre_events.len as u32;
    var dummy_ho = false;
    for tag in m.type_tags {
        if tag.has_default && tag.value != 0 {
            preScanRoot(m, tag.value, proj_start, false, dummy_ho);
        }
    }
    let tag_ev_len = (pre_events.len as u32) - tag_ev_start;
    pre_units[u_idx] = PreUnit {
        scanned: true,
        types_alloc: false,
        types_done: false,
        nodes_len: m.nodes.len,
        bodies_len: m.bodies.len,
        projs_len: m.projections.len,
        types_len: m.types.nodes.len,
        proj_start: proj_start,
        type_start: 0,
        body_start: body_start,
        tag_ev_start: tag_ev_start,
        tag_ev_len: tag_ev_len,
    };
}

fn preScanUnitTypes(token: u64, units: const Module[:], unit: u32) {
    if token == 0 || token != pre_lss_token || unit == 0 || (unit as i64) > pre_units.len { return; }
    let u_idx = (unit - 1) as i64;
    if !pre_units[u_idx].scanned || pre_units[u_idx].types_done { return; }
    let m .= units[u_idx];
    let type_start = pre_type_memo.len as u32;
    pre_type_memo.resize(pre_type_memo.len + m.types.nodes.len, 0);
    pre_units[u_idx].type_start = type_start;
    pre_units[u_idx].types_alloc = true;
    for ty in 1..m.types.nodes.len {
        var valid = true;
        preHoldsDepth(units, m, type_start, ty as u32, 0, valid);
    }
    let body_start = pre_units[u_idx].body_start as i64;
    for body, at in m.bodies {
        if at == 0 || body.root == 0 || body.binding == 0 { continue; }
        if body.binding >= (m.bindings.len as u32) { continue; }
        let rty = m.typeOf(body.root);
        var ok = true;
        var sh = false;
        if rty == 0 { sh = true; }
        else if rty > types::never {
            let rm = pre_type_memo[(type_start as i64) + (rty as i64)];
            if rm == 0 { ok = false; } else if rm == 2 { sh = true; }
        }
        if ok && !sh && body.is_function {
            for param in m.bodyParameters(body) {
                let pty = param.ty;
                if pty == 0 { sh = true; break; }
                if pty > types::never {
                    let pm = pre_type_memo[(type_start as i64) + (pty as i64)];
                    if pm == 0 { ok = false; break; }
                    if pm == 2 { sh = true; break; }
                }
            }
        }
        if ok { pre_bodies[body_start + at].sig_holds = if sh { 2 } else { 1 }; }
    }
    pre_units[u_idx].types_done = true;
}

fn replayPreEvents(a: Analyzer&, g: Generator&, m: const Module&, ev_start: u32, ev_len: u32, owner_gi: i64) {
    let record_edges = owner_gi >= 0;
    let first = ev_start as i64;
    let last = first + (ev_len as i64);
    for idx in first..last {
        let ev = pre_events[idx];
        let tag = ev.tag;
        if tag == PRE_EV_REF_LOCAL {
            let gi = globalOf(a, m.unit, ev.a);
            if gi >= 0 {
                markReachable(a, gi);
                if record_edges {
                    a.gl_edges.push(gi as u32);
                    if a.globals[gi].kind == GLOBAL_FUNCTION || a.globals[gi].kind == GLOBAL_PRIMITIVE {
                        a.globals[owner_gi].has_higher_order = true;
                    }
                }
            }
        } else if tag == PRE_EV_REF_EXT {
            let resolved = g.resolve(m, BindingRef { ev.a, ev.b });
            let gi = globalOf(a, resolved.unit, resolved.binding);
            if gi >= 0 {
                markReachable(a, gi);
                if record_edges {
                    a.gl_edges.push(gi as u32);
                    if a.globals[gi].kind == GLOBAL_FUNCTION || a.globals[gi].kind == GLOBAL_PRIMITIVE {
                        a.globals[owner_gi].has_higher_order = true;
                    }
                }
            }
        } else if tag == PRE_EV_CALL {
            var gi: i64 = -1;
            if ev.a == 0 && ev.b < (m.bindings.len as u32) && m.binding(ev.b).kind == iface::Kind.global {
                gi = globalOf(a, m.unit, ev.b);
            } else {
                let resolved = g.resolve(m, BindingRef { ev.a, ev.b });
                gi = globalOf(a, resolved.unit, resolved.binding);
            }
            if gi >= 0 {
                markReachable(a, gi);
                if record_edges {
                    a.gl_edges.push(gi as u32);
                    if a.globals[gi].kind == GLOBAL_PRIMITIVE {
                        a.globals[owner_gi].has_higher_order = true;
                    } else if a.globals[gi].kind == GLOBAL_FUNCTION {
                        if (ev.c as i64) != (a.globals[gi].param_count as i64) {
                            a.globals[owner_gi].has_higher_order = true;
                        }
                    }
                }
            } else if record_edges {
                a.globals[owner_gi].has_higher_order = true;
            }
        } else if tag == PRE_EV_METHOD_PROJ {
            let field = m.projection(ev.a).field;
            if receiverFieldSel(a, g, m, ev.c, field) != 0 { continue; }
            let target, ok = resolveMethodTarget(g, m, ev.c, field);
            if ok {
                let gi = resolvedGlobal(a, g, m, target);
                if gi >= 0 {
                    markReachable(a, gi);
                    if record_edges {
                        a.gl_edges.push(gi as u32);
                        if a.globals[gi].kind == GLOBAL_PRIMITIVE {
                            a.globals[owner_gi].has_higher_order = true;
                        } else if a.globals[gi].kind == GLOBAL_FUNCTION {
                            if a.globals[gi].param_count != 1 { a.globals[owner_gi].has_higher_order = true; }
                        }
                    }
                } else {
                    noteUnresolvedMember(a, g, m, field);
                    if record_edges && !a.globals[owner_gi].has_higher_order && (holds(a, g, m, ev.b) || holds(a, g, m, ev.c)) { a.globals[owner_gi].has_higher_order = true; }
                    expandMemberSymbol(a, g, m, field);
                }
            } else {
                noteUnresolvedMember(a, g, m, field);
                if record_edges && !a.globals[owner_gi].has_higher_order && (holds(a, g, m, ev.b) || holds(a, g, m, ev.c)) { a.globals[owner_gi].has_higher_order = true; }
                expandMemberSymbol(a, g, m, field);
            }
        } else if tag == PRE_EV_HOLDS_TY {
            if record_edges && !a.globals[owner_gi].has_higher_order && holds(a, g, m, ev.a) {
                a.globals[owner_gi].has_higher_order = true;
            }
        } else if tag == PRE_EV_ASSOC {
            if ev.flags != 0 { a.all_associated_ops = true; expandAssocOps(a); }
            if ev.a != 0 { noteUnresolvedMember(a, g, m, ev.a); expandMemberSymbol(a, g, m, ev.a); }
            if record_edges && !a.globals[owner_gi].has_higher_order && (holds(a, g, m, ev.b) || holds(a, g, m, ev.c)) {
                a.globals[owner_gi].has_higher_order = true;
            }
        } else if tag == PRE_EV_RESULT_ASSOC {
            noteUnresolvedMember(a, g, m, ev.a);
            expandMemberSymbol(a, g, m, ev.a);
            if record_edges && !a.globals[owner_gi].has_higher_order && (holds(a, g, m, ev.b) || holds(a, g, m, ev.c)) {
                a.globals[owner_gi].has_higher_order = true;
            }
        } else if tag == PRE_EV_CONTRACT_METHOD {
            if ev.a < (m.member_templates.len as u32) {
                let contract = m.member_templates[ev.a].contract;
                noteUnresolvedContract(a, key(contract.unit, contract.decl));
                expandContract(a, contract.unit, contract.decl);
            } else {
                a.all_members_unresolved = true;
                expandAllDispatch(a);
            }
            if record_edges && !a.globals[owner_gi].has_higher_order && holds(a, g, m, ev.b) {
                a.globals[owner_gi].has_higher_order = true;
            }
        } else if tag == PRE_EV_SCALAR_OP {
            a.all_associated_ops = true;
            expandAssocOps(a);
            if record_edges && !a.globals[owner_gi].has_higher_order && (holds(a, g, m, ev.a) || holds(a, g, m, ev.b) || (ev.flags != 0 && holds(a, g, m, ev.c))) {
                a.globals[owner_gi].has_higher_order = true;
            }
        }
    }
}

fn analyze(g: Generator&, entry: u32) {
    clearStateResults(g);
    if disabledByEnvironment() { return; }
    if g.s.ls_sets.len != 0 || g.s.ls_lambdas.len != 0 { return; }
    let region = squid_phase_profile::region("direct.lambda_sets", entry, 0, 0);
    let do_trace = tracing();
    let t0 = if do_trace { squid_native::clock_ns() } else { 0 };
    var use_pre = pre_active_token != 0 && pre_active_token == pre_lss_token && pre_units.len == g.units.len;
    if use_pre {
        for u in 0..g.units.len {
            let pu = pre_units[u];
            let m .= g.units[u];
            if !pu.scanned || pu.nodes_len != m.nodes.len || pu.bodies_len != m.bodies.len ||
               pu.projs_len != m.projections.len || pu.types_len != m.types.nodes.len {
                use_pre = false;
                break;
            }
        }
    }
    var a = Analyzer {};
    a.verts.push(Vertex { size: 0 });
    a.members.push(MemberNode {});
    a.edges.push(EdgeNode {});
    a.copies.push(CopyNode {});
    var total_nodes: i64 = 0;
    var total_binds: i64 = 0;
    var total_types: i64 = 0;
    var total_projs: i64 = 0;
    var total_noms: i64 = 0;
    for unit in 1..(g.units.len as u32 + 1) {
        let m .= g.units[unit - 1];
        a.unit_node_off.push(total_nodes as u32);
        total_nodes += m.nodes.len;
        a.unit_bind_off.push(total_binds as u32);
        a.unit_bind_len.push(m.bindings.len as u32);
        total_binds += m.bindings.len;
        a.unit_type_off.push(total_types as u32);
        total_types += m.types.nodes.len;
        a.unit_proj_off.push(total_projs as u32);
        total_projs += m.projections.len;
        total_noms += m.nominals.len;
    }
    a.node_v.resize(total_nodes, 0);
    a.binding_v.resize(total_binds, 0);
    a.global_idx.resize(total_binds, 0);
    a.type_memo_buf.resize(total_types, 0);
    a.proj_is_field.resize(total_projs, 0);
    squid_direct_map::reserve(a.nom_index, min(total_noms, 4096));
    squid_direct_map::reserve(a.lam_index, 8192);
    squid_direct_map::reserve(a.assoc_name_heads, 512);
    squid_direct_map::reserve(a.impl_contract_heads, 256);
    squid_direct_map::reserve(a.impl_member_heads, 256);
    squid_direct_map::reserve(a.unresolved_members, 256);
    squid_direct_map::reserve(a.expanded_members, 256);
    for unit in 1..(g.units.len as u32 + 1) {
        let u_idx = (unit - 1) as i64;
        let m .= g.units[u_idx];
        let boff = a.unit_bind_off[u_idx] as i64;
        if use_pre {
            let pu = pre_units[u_idx];
            if pu.projs_len != 0 {
                let poff = a.unit_proj_off[u_idx] as i64;
                let ps = pu.proj_start as i64;
                squid_native::copy_u8(a.proj_is_field[poff], pre_proj_is_field[ps], pu.projs_len as u64);
            }
            if pu.types_done && pu.types_len != 0 {
                let toff = a.unit_type_off[u_idx] as i64;
                let ts = pu.type_start as i64;
                squid_native::copy_u8(a.type_memo_buf[toff], pre_type_memo[ts], pu.types_len as u64);
            }
        }
        for nom, ni in m.nominals {
            if ni == 0 || nom.identity.decl == 0 { continue; }
            if nom.identity.unit != unit && g.hasUnit(nom.identity.unit) { continue; }
            let nkey = key(nom.identity.unit, nom.identity.decl);
            if !squid_direct_map::contains(a.nom_index, nkey) {
                let idx = a.nom_unit.len as u32;
                a.nom_unit.push(unit);
                a.nom_idx.push(ni as u32);
                a.nom_memo.push(0);
                squid_direct_map::put(a.nom_index, nkey, idx);
            }
        }
        for body, at in m.bodies {
            if at == 0 || body.root == 0 || body.binding == 0 { continue; }
            if body.binding >= (m.bindings.len as u32) { continue; }
            let gi = a.globals.len as u32;
            var kind = GLOBAL_CONST;
            var pcnt: u16 = 0;
            if body.is_function {
                let plen = m.bodyParameters(body).len;
                if plen > 0 {
                    kind = GLOBAL_FUNCTION;
                    pcnt = if plen > 65535 { 65535 } else { plen as u16 };
                }
            } else if m.node(body.root).tag == core::Tag.primitive_function { kind = GLOBAL_PRIMITIVE; }
            a.globals.push(Global { unit: unit, binding: body.binding, body_at: at as u32, kind: kind, param_count: pcnt });
            a.global_idx[boff + (body.binding as i64)] = gi + 1;
            if body.exported || body.test_kind != 0 {
                markReachable(a, gi as i64);
                a.entry_target_gis.push(gi);
            }
        }
    }
    let t1 = if do_trace { squid_native::clock_ns() } else { 0 };
    // Build unit-owned dynamic-dispatch indexes and seed kernels, processes, and field defaults.
    let unit_count = g.units.len as u32;
    for unit in 1..(unit_count + 1) {
        let u_idx = (unit - 1) as i64;
        let m .= g.units[u_idx];
        for associated in m.associated {
            if associated.target.unit != 0 && associated.target.unit != unit && associated.target.unit <= unit_count { continue; }
            var target = associated.target;
            if target.unit == 0 { target.unit = unit; }
            let tgi = resolvedGlobal(a, g, m, target);
            if tgi < 0 { continue; }
            let tgi_u = tgi as u32;
            a.all_dispatch_gis.push(tgi_u);
            var is_op = associated.operator != types::Operator.none;
            if !is_op && associated.member != 0 {
                let sp = m.fieldSpelling(associated.member);
                if sp.present && isReverseOpName(sp.value) { is_op = true; }
            }
            if is_op { a.assoc_op_gis.push(tgi_u); }
            if associated.member != 0 {
                let fname, ok = g.types.fieldNameOf(m, associated.member, true);
                if ok {
                    let mk = fname as u64;
                    let prev, found = squid_direct_map::get(a.assoc_name_heads, mk);
                    let idx = (a.assoc_name_gi.len as u32) + 1;
                    a.assoc_name_gi.push(tgi_u);
                    a.assoc_name_next.push(if found { prev } else { 0 });
                    squid_direct_map::put(a.assoc_name_heads, mk, idx);
                }
            }
        }
        for impl_ in m.implementations {
            if impl_.identity.unit != 0 && impl_.identity.unit != unit && impl_.identity.unit <= unit_count { continue; }
            let ck = key(impl_.contract.unit, impl_.contract.decl);
            for member in m.implementation_members[impl_.members.start..impl_.members.start + impl_.members.len] {
                var target = BindingRef { member.target.unit, member.target.binding };
                if target.unit == 0 { target.unit = unit; }
                let tgi = resolvedGlobal(a, g, m, target);
                if tgi < 0 { continue; }
                let tgi_u = tgi as u32;
                a.all_dispatch_gis.push(tgi_u);
                let cprev, cfound = squid_direct_map::get(a.impl_contract_heads, ck);
                let cidx = (a.impl_contract_gi.len as u32) + 1;
                a.impl_contract_gi.push(tgi_u);
                a.impl_contract_next.push(if cfound { cprev } else { 0 });
                squid_direct_map::put(a.impl_contract_heads, ck, cidx);
                if member.name != 0 {
                    let fname, ok = g.types.fieldNameOf(m, member.name, true);
                    if ok {
                        let mk = fname as u64;
                        let mprev, mfound = squid_direct_map::get(a.impl_member_heads, mk);
                        let midx = (a.impl_member_gi.len as u32) + 1;
                        a.impl_member_gi.push(tgi_u);
                        a.impl_member_next.push(if mfound { mprev } else { 0 });
                        squid_direct_map::put(a.impl_member_heads, mk, midx);
                    }
                }
            }
        }
        for kernel in m.kernels {
            if kernel.prepare_target.binding != 0 {
                let tgi = resolvedGlobal(a, g, m, kernel.prepare_target);
                if tgi >= 0 { markReachable(a, tgi); a.entry_target_gis.push(tgi as u32); }
            }
            if kernel.run_target.binding != 0 {
                let tgi = resolvedGlobal(a, g, m, kernel.run_target);
                if tgi >= 0 { markReachable(a, tgi); a.entry_target_gis.push(tgi as u32); }
            }
        }
        for process in m.processes {
            if process.init_target.binding != 0 {
                let tgi = resolvedGlobal(a, g, m, process.init_target);
                if tgi >= 0 { markReachable(a, tgi); a.entry_target_gis.push(tgi as u32); }
            }
            if process.step_target.binding != 0 {
                let tgi = resolvedGlobal(a, g, m, process.step_target);
                if tgi >= 0 { markReachable(a, tgi); a.entry_target_gis.push(tgi as u32); }
            }
        }
        if use_pre {
            let pu = pre_units[u_idx];
            if pu.tag_ev_len != 0 {
                replayPreEvents(a, g, m, pu.tag_ev_start, pu.tag_ev_len, -1);
            }
        } else {
            for tag in m.type_tags {
                if tag.has_default && tag.value != 0 { collectEdges(a, g, m, tag.value, -1); }
            }
        }
    }
    let t2 = if do_trace { squid_native::clock_ns() } else { 0 };
    var rhead: i64 = 0;
    while rhead < a.reach_q.len {
        let gi = a.reach_q[rhead] as i64;
        rhead += 1;
        let u_idx = (a.globals[gi].unit - 1) as i64;
        let m .= g.units[u_idx];
        a.globals[gi].edge_start = a.gl_edges.len as u32;
        if use_pre {
            let pb = pre_bodies[(pre_units[u_idx].body_start + a.globals[gi].body_at) as i64];
            if pb.ho { a.globals[gi].has_higher_order = true; }
            if pb.ev_len != 0 {
                replayPreEvents(a, g, m, pb.ev_start, pb.ev_len, gi);
            }
        } else {
            let body .= m.body(a.globals[gi].binding);
            if body { collectEdges(a, g, m, body.root, gi); }
        }
        a.globals[gi].edge_len = (a.gl_edges.len as u32) - a.globals[gi].edge_start;
    }
    let t3 = if do_trace { squid_native::clock_ns() } else { 0 };
    components_(a);
    for ci in 0..(a.component_start.len - 1) {
        let first = a.component_start[ci] as i64;
        let last = a.component_start[ci + 1] as i64;
        if last - first > 1 {
            for at in first..last {
                let gi = a.components[at] as i64;
                squid_direct_map::put(g.s.recursive_globals, key(a.globals[gi].unit, a.globals[gi].binding), 1);
            }
        } else if last - first == 1 {
            let gi = a.components[first] as i64;
            let estart = a.globals[gi].edge_start as i64;
            let elen = a.globals[gi].edge_len as i64;
            for ei in estart..(estart + elen) {
                if (a.gl_edges[ei] as i64) == gi {
                    squid_direct_map::put(g.s.recursive_globals, key(a.globals[gi].unit, a.globals[gi].binding), 1);
                    break;
                }
            }
        }
    }
    let t4 = if do_trace { squid_native::clock_ns() } else { 0 };
    for ci in 0..(a.component_start.len - 1) {
        if a.over_budget { break; }
        let first = a.component_start[ci] as i64;
        let last = a.component_start[ci + 1] as i64;
        a.current_component = (ci + 1) as u32;
        for at in first..last { a.globals[a.components[at] as i64].component = a.current_component; }
        var comp_flow = false;
        for at in first..last {
            let gi = a.components[at] as i64;
            var sig_holds = a.globals[gi].kind == GLOBAL_PRIMITIVE;
            if !sig_holds {
                let u_idx = (a.globals[gi].unit - 1) as i64;
                var pre_sh: u8 = 0;
                if use_pre {
                    pre_sh = pre_bodies[(pre_units[u_idx].body_start + a.globals[gi].body_at) as i64].sig_holds;
                }
                if pre_sh != 0 {
                    sig_holds = pre_sh == 2;
                } else {
                    let m .= g.units[u_idx];
                    let body .= m.body(a.globals[gi].binding);
                    if body {
                        if holds(a, g, m, m.typeOf(body.root)) { sig_holds = true; }
                        else if a.globals[gi].kind == GLOBAL_FUNCTION {
                            for param in m.bodyParameters(body) {
                                if holds(a, g, m, param.ty) { sig_holds = true; break; }
                            }
                        }
                    }
                }
            }
            a.globals[gi].signature_holds = sig_holds;
            if sig_holds || a.globals[gi].has_higher_order { comp_flow = true; }
        }
        if !comp_flow {
            for at in first..last {
                let gi = a.components[at] as i64;
                let estart = a.globals[gi].edge_start as i64;
                let elen = a.globals[gi].edge_len as i64;
                for ei in estart..(estart + elen) {
                    let w = a.gl_edges[ei] as i64;
                    if a.globals[w].component != a.current_component && a.globals[w].signature_holds { comp_flow = true; break; }
                }
                if comp_flow { break; }
            }
        }
        if !comp_flow {
            for at in first..last {
                a.globals[a.components[at] as i64].done = true;
            }
            continue;
        }
        for at in first..last {
            let gi = a.components[at] as i64;
            let m .= g.units[a.globals[gi].unit - 1];
            let body .= m.body(a.globals[gi].binding);
            if !body { continue; }
            if a.globals[gi].kind == GLOBAL_FUNCTION {
                let parameters = m.bodyParameters(body);
                let result_vertex = newVertex(a);
                a.globals[gi].result = result_vertex;
                var next = result_vertex;
                var k = parameters.len;
                while k > 0 {
                    k -= 1;
                    let partial = newVertex(a);
                    a.current_owner_unit = a.globals[gi].unit; a.current_owner = a.globals[gi].binding;
                    addMember(a, partial, lambdaOf(a, KIND_NAMED, a.globals[gi].unit, a.globals[gi].binding, k as u32));
                    unify(a, child(a, partial, SEL_PARAM), localVertex(a, g, m, parameters[k].binding));
                    unify(a, child(a, partial, SEL_RESULT), next);
                    next = partial;
                }
                a.globals[gi].root = next;
            } else if a.globals[gi].kind == GLOBAL_CONST {
                let value = newVertex(a);
                a.globals[gi].root = value;
                a.globals[gi].result = value;
            }
        }
        var has_const = false;
        for at in first..last {
            let gi = a.components[at] as i64;
            if a.globals[gi].kind == GLOBAL_PRIMITIVE { continue; }
            let unit = a.globals[gi].unit;
            let m .= g.units[unit - 1];
            let body .= m.body(a.globals[gi].binding);
            if !body { continue; }
            a.current_owner_unit = unit; a.current_owner = a.globals[gi].binding;
            a.current_result = a.globals[gi].result;
            a.do_blocks.clear(); a.open_closures.clear();
            a.with_depth = 0; a.poly_depth = 0; a.comptime_depth = 0;
            let value = visit(a, g, unit, body.root);
            unify(a, a.globals[gi].result, value);
            if a.globals[gi].kind == GLOBAL_CONST { has_const = true; }
        }
        for at in first..last {
            let gi = a.components[at] as i64;
            if has_const && a.globals[gi].root != 0 { markGlobal(a, a.globals[gi].root); }
            a.globals[gi].done = true;
        }
    }
    // Visit field-default expressions outside bodies.
    a.current_component = 0xffffffff;
    for unit in 1..(g.units.len as u32 + 1) {
        if a.over_budget { break; }
        let m .= g.units[unit - 1];
        for tag in m.type_tags {
            if tag.has_default && tag.value != 0 {
                a.current_owner_unit = unit; a.current_owner = 0; a.current_result = 0;
                a.with_depth = 0; a.poly_depth = 0; a.comptime_depth = 0;
                escape(a, visit(a, g, unit, tag.value));
            }
        }
    }
    if a.over_budget {
        if do_trace { squid_native::debug_write("lss: vertex budget exceeded; disabled\n"); }
        if squid_direct_writer::reportAllocEnabled() { squid_direct_writer::emitAllocReport("target-sets: unknown=vertex-budget\n"); }
        region.exit();
        return;
    }
    let t5 = if do_trace { squid_native::clock_ns() } else { 0 };
    markUnknownCallers(a, g, entry);
    propagateTop(a);
    let t6 = if do_trace { squid_native::clock_ns() } else { 0 };
    extract(a, g);
    let t7 = if do_trace { squid_native::clock_ns() } else { 0 };
    if squid_direct_writer::reportAllocEnabled() {
        var line: u8[>..] = [];
        var counts: u64[6] = [0; 6];
        for entry in a.fins {
            var reason = entry.loss;
            if reason == 0 && entry.count > 0 {
                reason = if entry.count > DISPATCH_LIMIT { 5 } else { 4 };
            }
            counts[reason] += 1;
        }
        line.append("target-sets: empty="); emit::putInt(line, counts[0]);
        line.append(" open_or_opaque="); emit::putInt(line, counts[1]);
        line.append(" budget="); emit::putInt(line, counts[2]);
        line.append(" cycle="); emit::putInt(line, counts[3]);
        line.append(" closed_small="); emit::putInt(line, counts[4]);
        line.append(" closed_large="); emit::putInt(line, counts[5]);
        line.append(" membership_bytes="); emit::putInt(line, (g.s.ls_sets.len as u64) * 4);
        line.push('\n');
        squid_direct_writer::emitAllocReport(line[..]);
    }
    if do_trace {
        var line: u8[>..] = [];
        line.append("lss: vertices=");
        emit::putInt(line, a.verts.len as u64);
        line.append(" globals=");
        emit::putInt(line, a.globals.len as u64);
        line.append(" lambdas=");
        emit::putInt(line, g.s.ls_lambdas.len as u64);
        line.append(" nodes=");
        emit::putInt(line, g.s.ls_nodes.count as u64);
        line.append(" fields=");
        emit::putInt(line, g.s.ls_node_fields.count as u64);
        line.append(" canon=");
        emit::putInt(line, g.s.ls_canonical_closures.count as u64);
        line.append(" pre=");
        emit::putInt(line, if use_pre { 1 } else { 0 });
        line.append(" us=[");
        emit::putInt(line, (t1 - t0) / 1000); line.push(',');
        emit::putInt(line, (t2 - t1) / 1000); line.push(',');
        emit::putInt(line, (t3 - t2) / 1000); line.push(',');
        emit::putInt(line, (t4 - t3) / 1000); line.push(',');
        emit::putInt(line, (t5 - t4) / 1000); line.push(',');
        emit::putInt(line, (t6 - t5) / 1000); line.push(',');
        emit::putInt(line, (t7 - t6) / 1000);
        line.append("]\n");
        squid_native::debug_write(line[..]);
    }
    g.s.ls_ready = true;
    region.exit();
}

fn isReverseOpName(spelling: const u8[:]) -> bool {
    return spelling == "radd" || spelling == "rsub" || spelling == "rmul" || spelling == "rdiv" || spelling == "rrem";
}

fn markUnknownCallers(a: Analyzer&, g: Generator&, entry: u32) {
    for tgi in a.entry_target_gis {
        let gi = tgi as i64;
        if a.globals[gi].root != 0 { setTop(a, a.globals[gi].root); }
    }
    if a.all_members_unresolved {
        for tgi in a.all_dispatch_gis {
            let gi = tgi as i64;
            if a.globals[gi].root != 0 { setTop(a, a.globals[gi].root); }
        }
        return;
    }
    if a.all_associated_ops {
        for tgi in a.assoc_op_gis {
            let gi = tgi as i64;
            if a.globals[gi].root != 0 { setTop(a, a.globals[gi].root); }
        }
    }
    for name in a.unresolved_member_list {
        let mk = name as u64;
        var cur, found = squid_direct_map::get(a.assoc_name_heads, mk);
        while found && cur != 0 {
            let idx = (cur - 1) as i64;
            let gi = a.assoc_name_gi[idx] as i64;
            if a.globals[gi].root != 0 { setTop(a, a.globals[gi].root); }
            cur = a.assoc_name_next[idx];
        }
        var icur, ifound = squid_direct_map::get(a.impl_member_heads, mk);
        while ifound && icur != 0 {
            let idx = (icur - 1) as i64;
            let gi = a.impl_member_gi[idx] as i64;
            if a.globals[gi].root != 0 { setTop(a, a.globals[gi].root); }
            icur = a.impl_member_next[idx];
        }
    }
    for ck in a.unresolved_contract_list {
        var cur, found = squid_direct_map::get(a.impl_contract_heads, ck);
        while found && cur != 0 {
            let idx = (cur - 1) as i64;
            let gi = a.impl_contract_gi[idx] as i64;
            if a.globals[gi].root != 0 { setTop(a, a.globals[gi].root); }
            cur = a.impl_contract_next[idx];
        }
    }
}

fn propagateTop(a: Analyzer&) {
    a.work.clear();
    for v in 1..a.verts.len {
        if a.verts[v].parent == (v as u32) && (a.verts[v].flags & (FLAG_TOP | FLAG_RECEIVER)) != 0 { a.work.push(v as u32); }
    }
    while a.work.len > 0 {
        let r = find(a, a.work.pop());
        let ring = a.verts[r as i64].edges;
        if ring == 0 { continue; }
        var e = ring;
        loop {
            let enode = a.edges[e as i64];
            let t = find(a, enode.target);
            if (a.verts[t as i64].flags & FLAG_TOP) == 0 {
                a.verts[t as i64].flags = a.verts[t as i64].flags | FLAG_TOP;
                a.work.push(t);
            }
            e = enode.next;
            if e == ring { break; }
        }
    }
}

recursive fn finalOf(a: Analyzer&, root: u32, depth: i64) -> i64 {
    let existing = a.verts[root as i64].fin;
    if existing != 0 { return (existing - 1) as i64; }
    let index = a.fins.len;
    a.fins.push(FinEntry { state: 1 });
    a.verts[root as i64].fin = (index as u32) + 1;
    if depth > 256 || (a.verts[root as i64].flags & FLAG_TOP) != 0 {
        a.fins[index].loss = if depth > 256 { 2 } else { 1 };
        a.fins[index].top = true; a.fins[index].state = 2; return index;
    }
    let mring = a.verts[root as i64].members;
    if mring != 0 {
        var item = mring;
        loop {
            let mnode = a.members[item as i64];
            finAdd(a, index, mnode.lambda);
            if a.fins[index].top { a.fins[index].state = 2; return index; }
            item = mnode.next;
            if item == mring { break; }
        }
    }
    let cring = a.verts[root as i64].copies;
    if cring != 0 {
        var citem = cring;
        loop {
            let cnode = a.copies[citem as i64];
            let copy_root = find(a, cnode.vertex);
            if copy_root != root {
                let other = finalOf(a, copy_root, depth + 1);
                if a.fins[other].state == 1 || a.fins[other].top {
                    a.fins[index].loss = if a.fins[other].state == 1 { 3 } else { a.fins[other].loss };
                    a.fins[index].top = true; a.fins[index].state = 2; return index;
                }
                let ocnt = a.fins[other].count as i64;
                for at in 0..ocnt {
                    finAdd(a, index, a.fins[other].members[at]);
                    if a.fins[index].top { a.fins[index].state = 2; return index; }
                }
            }
            citem = cnode.next;
            if citem == cring { break; }
        }
    }
    a.fins[index].state = 2;
    return index;
}
fn finAdd(a: Analyzer&, index: i64, lambda: u32) {
    let count = a.fins[index].count;
    for at in 0..(count as i64) { if a.fins[index].members[at] == lambda { return; } }
    if count >= FACT_LIMIT { a.fins[index].top = true; a.fins[index].loss = 2; return; }
    a.fins[index].members[count as i64] = lambda;
    a.fins[index].count = count + 1;
}

// Emits a deduplicated `[count, lam0, ...]` record in `g.s.ls_sets` for `index`.
// Returns 1-based offset (`code`), or 0 if top/empty.
fn emitFinalSet(a: Analyzer&, g: Generator&, index: i64) -> u32 {
    if a.fins[index].top || a.fins[index].count == 0 { return 0; }
    if a.fins[index].out_off != 0 { return a.fins[index].out_off; }
    let offset = g.s.ls_sets.len as u32;
    let count = a.fins[index].count;
    g.s.ls_sets.push(count);
    for at in 0..(count as i64) { g.s.ls_sets.push(a.fins[index].members[at]); }
    a.fins[index].out_off = offset + 1;
    return offset + 1;
}

// Conservative check matching `function_lambda_sets::lambdaPlainCapture`:
// rejects `view` (memory-bank tagged), `cell` (`with` handler cell),
// providers, `never`, and recursive nominals.
recursive fn captureTypePlain(g: Generator&, ty: Ty, depth: i64) -> bool {
    if depth > 16 || !g.types.concrete(ty, 0) { return false; }
    let n = g.types.node(ty);
    match n.tag {
        unit, boolean, u32_, f32_, u8_, i32_, u64_, i64_, f64_, i8_, u16_, i16_, domain, function => { return true; },
        array, packed, seq, ref, link => { return captureTypePlain(g, n.a, depth + 1); },
        tuple => {
            for item in g.types.tupleItems(ty) {
                if !captureTypePlain(g, item, depth + 1) { return false; }
            }
            return true;
        },
        record => {
            for at in 0..(n.b as i64) {
                if !captureTypePlain(g, g.types.recordField(ty, at).ty, depth + 1) { return false; }
            }
            return true;
        },
        nominal => {
            let is_rec, rerr = g.types.isRecursive(ty);
            if rerr != wasmty::Error.none || is_rec { return false; }
            let cases, cerr = g.types.variants(ty);
            if cerr != wasmty::Error.none { return false; }
            for payload in g.types.variantPayloads(cases) {
                if !captureTypePlain(g, payload, depth + 1) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}

fn bodyHasContractObligations(m: const Module&, binding: u32) -> bool {
    if binding == 0 || binding >= (m.bindings.len as u32) { return true; }
    let body .= m.body(binding);
    if !body { return true; }
    if m.node(body.root).tag == core::Tag.contract_method { return true; }
    if body.scheme.variables.len != 0 || body.scheme.obligations.len != 0 { return true; }
    return false;
}

fn tryMarkCanonical(g: Generator&, lambda: u32) {
    if g.s.ls_lambdas[lambda as i64].kind != KIND_CLOSURE { return; }
    if (g.s.ls_lambdas[lambda as i64].flags & LAMBDA_UNSAFE) != 0 { return; }
    let unit = g.s.ls_lambdas[lambda as i64].unit;
    let node = g.s.ls_lambdas[lambda as i64].id;
    let owner_unit = g.s.ls_lambdas[lambda as i64].owner.unit;
    let owner_binding = g.s.ls_lambdas[lambda as i64].owner.binding;
    if !g.hasUnit(unit) || !g.hasUnit(owner_unit) || owner_binding == 0 { return; }
    let ckey = key(unit, node);
    if squid_direct_map::contains(g.s.ls_canonical_closures, ckey) { return; }
    let om .= g.units[owner_unit - 1];
    if bodyHasContractObligations(om, owner_binding) { return; }
    let cm .= g.units[unit - 1];
    let captures = cm.closureCaptures(node);
    if captures.len > 4 { return; }
    let cty, cerr = g.types.lower(cm, cm.typeOf(node), wasmty::Env {});
    if cerr != wasmty::Error.none { g.dropFailure(); return; }
    if !g.types.concrete(cty, 0) || g.types.node(cty).tag != wasmty::Tag.function { return; }
    for b in captures {
        if b == 0 || b >= (cm.bindings.len as u32) { return; }
        let cap_ty, berr = g.types.lower(cm, cm.binding(b).ty, wasmty::Env {});
        if berr != wasmty::Error.none { g.dropFailure(); return; }
        if !captureTypePlain(g, cap_ty, 0) { return; }
    }
    squid_direct_map::put(g.s.ls_canonical_closures, ckey, 1);
}

fn extract(a: Analyzer&, g: Generator&) {
    g.s.ls_lambdas.append(a.lambdas[..]);
    if a.touched_nodes.len > 64 {
        squid_direct_map::reserve(g.s.ls_nodes, min(a.touched_nodes.len, 8192));
    }

    var field_sels: u32[>..<] = [];
    var field_offs: u32[>..<] = [];
    var field_lens: u32[>..<] = [];

    for tn in a.touched_nodes {
        let root = find(a, tn.vertex);
        let index = finalOf(a, root, 0);
        let code = emitFinalSet(a, g, index);
        if code != 0 {
            squid_direct_map::put(g.s.ls_nodes, tn.key, code);
            let cnt = a.fins[index].count;
            for at in 0..(cnt as i64) {
                tryMarkCanonical(g, a.fins[index].members[at]);
            }
            continue;
        }
        // Composite values (records / tuples / single-ctor nominals): extract
        // field-level singleton sets so embedded functions (e.g. Codec records)
        // flow into `KnownClosure` and `CallSpec` specialization.
        if (a.verts[root as i64].flags & FLAG_TOP) != 0 { continue; }
        let ring = a.verts[root as i64].edges;
        if ring == 0 { continue; }
        field_sels.clear(); field_offs.clear(); field_lens.clear();
        var e = ring;
        loop {
            let enode = a.edges[e as i64];
            let sel = enode.sel;
            let kind_bits = sel & 0xf0000000;
            if kind_bits == SEL_FIELD || kind_bits == SEL_INDEX {
                let target_root = find(a, enode.target);
                let t_idx = finalOf(a, target_root, 0);
                let t_code = emitFinalSet(a, g, t_idx);
                if t_code != 0 && a.fins[t_idx].count == 1 {
                    field_sels.push(sel);
                    field_offs.push(t_code);
                    field_lens.push(a.fins[t_idx].count);
                    tryMarkCanonical(g, a.fins[t_idx].members[0]);
                }
            }
            e = enode.next;
            if e == ring { break; }
        }
        if field_sels.len > 0 && field_sels.len <= 8 {
            let entry_off = g.s.ls_field_entries.len as u32;
            g.s.ls_field_entries.push(field_sels.len as u32);
            for fi in 0..field_sels.len {
                g.s.ls_field_entries.push(field_sels[fi]);
                g.s.ls_field_entries.push(field_offs[fi]);
                g.s.ls_field_entries.push(field_lens[fi]);
            }
            squid_direct_map::put(g.s.ls_node_fields, tn.key, entry_off + 1);
        }
    }
    for gi in 0..a.globals.len {
        let gkey = key(a.globals[gi].unit, a.globals[gi].binding);
        if a.globals[gi].kind == GLOBAL_CONST && a.globals[gi].root != 0 {
            let index = finalOf(a, find(a, a.globals[gi].root), 0);
            let code = emitFinalSet(a, g, index);
            if code != 0 {
                squid_direct_map::put(g.s.ls_globals, gkey, code);
                let cnt = a.fins[index].count;
                for at in 0..(cnt as i64) { tryMarkCanonical(g, a.fins[index].members[at]); }
            }
        } else if a.globals[gi].kind == GLOBAL_FUNCTION && a.globals[gi].result != 0 {
            let index = finalOf(a, find(a, a.globals[gi].result), 0);
            let code = emitFinalSet(a, g, index);
            if code != 0 {
                squid_direct_map::put(g.s.ls_global_results, gkey, code);
                let cnt = a.fins[index].count;
                for at in 0..(cnt as i64) { tryMarkCanonical(g, a.fins[index].members[at]); }
            }
        }
    }
}
