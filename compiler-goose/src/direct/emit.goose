// Direct backend: each `(binding, concrete type)` instance becomes one Wasm
// function, emitted once in a single pass over its Core body. Values live in
// Wasm locals laid out by their concrete type; nothing flows between
// functions except arguments and results.
// Direct backend module emitter.
//
// The type table, the Wasm module and the
// generator state are three root structs owned by direct.compile; Generator
// is a struct of references to them. Arena slices are spans
// of grow-only pools in State, and the function emitter's per-body lists are
// stacks in State that each body truncates to its own mark.
namespace squid_direct_emit;
namespace ast = squid_parse_ast;
namespace core = squid_check_core;
namespace storage = squid_check_storage_types;
namespace types = squid_check_types;
namespace reloc = squid_direct_relocations;
namespace rt = squid_direct_runtime;
namespace wasmty = squid_direct_types;
namespace wasm = squid_direct_writer;
namespace iface = squid_reuse_principal_interface;
import std;
import parse.ast;
import support.bytes;
import support.native;
import check.core;
import check.uniqueness;
namespace uniq = squid_check_uniqueness;
import check.types;
import check.diagnostic_code;
import check.storage_types;
import check.wire_schema;
import direct.writer;
import direct.relocations;
import direct.types;
import direct.runtime;
import direct.map;
import support.intmap;
import direct.function;

type Ty = u32;
type Error = wasmty::Error;
type Env = wasmty::Env;
type Module = core::Module;
type Code = squid_check_diagnostic_code::Code;
type Span = core::Span;
type BindingRef = core::BindingRef;
type TId = types::Id;
type NominalIdentity = types::NominalIdentity;
type Operator = types::Operator;
type ValType = wasm::ValType;
type U64Map = squid_direct_map::U64Map;
type Runtime = rt::Runtime;
type Chars = const u8[:];

// Bytes in State.text.
struct Text { start: u32 = 0, len: u32 = 0 }
// `code` is storage_unsupported for a form the direct backend lacks; any
// other code is an error in the program itself.
struct Failure { unit: u32 = 0, span: Span = Span { 0, 0 }, message: Text = Text {}, code: Code = squid_check_diagnostic_code::Code.storage_unsupported }

// A value: one Wasm local per word of its type's layout. The locals are
// `len` words at `start` in State.words.
struct Val {
    ty: Ty = 0,
    start: u32 = 0,
    len: u32 = 0,
    // A closed set of possible functions on this value. This follows
    // captures and aliases, never fresh locals at control-flow joins.
    targets: u32 = 0,
}
// Values in State.vals, types in State.tys, words in State.words.
struct Vals { start: u32 = 0, len: u32 = 0 }
// A zipped loop pulls the next leaf only after consuming the previous
// one. Each input has its own leaf boundaries and reversal flag.
struct ZipSeq {
    root: u32 = 0,
    edge: u32 = 0,
    offset: u32 = 0,
    length: u32 = 0,
    next: u32 = 0,
    get: u32 = 0,
    flat: u32 = 0xffffffff,
    bytes: u32 = 0,
}
// A base is usable for random reads only on a flat input. In particular,
// a failed row pattern still has to advance all sequential cursors.
struct ZipColumn {
    base: u32 = 0xffffffff,
    packed: u32[16] = [0; 16],
    seq: ZipSeq = ZipSeq {},
}

// Fields captured on entry to a record iteration, scoped to the emitting
// function instance. Inlined bodies may reuse the same binding number.
struct ProjectedRow {
    serial: u32 = 0,
    binding: u32 = 0,
    record: Ty = 0,
    nominal: bool = false,
    mask: u32 = 0,
    fields: Vals = Vals {},
}

struct Tys { start: u32 = 0, len: u32 = 0 }
struct Words { start: u32 = 0, len: u32 = 0 }
// Optional label result slot, allocated by the first
// value that reaches it.
struct Slot {
    present: bool = false,
    value: Val = Val {},
    deliver_count: u32 = 0,
    last_src: Val = Val {},
    mask_valid: bool = false,
    mask_local: u32 = 0xffffffff,
    mask_const: u32 = 0,
    mask_has_const: bool = false,
    bound_valid: bool = false,
    bound_len: u32 = 0xffffffff,
    view_mem: u8 = 0xff,
    view_mems: u8[8] = [0xff; 8],
    in_place: bool = false,
    writable_words: u64 = 0,
    validated_words: u64 = 0,
    word_limits: u32 = 0xffffffff,
}

// named: a function or constant binding; lambda: a closure node of the
// `parent` instance; partial: a named function applied to its first
// `parent` arguments; primitive: the same for a primitive alias binding;
// constructor: a constructor (catalog index `id`) as a function value.
// host: a Foreign callback adapter calling import `id`; pool: the
// lazily initialized persistent owner of a global array constant.
// trap: a closure of a type no use determines, which traps if called.
// operation: an effect operation's trampoline (id = operation id, ty = its
// signature); state_get / state_set: a state provider's cell accessors.
enum InstanceKind { named, lambda, partial, primitive, constructor, host, pool, trap, operation, state_get, state_set }
fn kindCode(kind: InstanceKind) -> u32 {
    match kind {
        named => { return 0; }, lambda => { return 1; }, partial => { return 2; }, primitive => { return 3; }, constructor => { return 4; },
        host => { return 5; }, pool => { return 6; }, trap => { return 7; }, operation => { return 8; }, state_get => { return 9; }, state_set => { return 10; },
    }
}
fn kindName(kind: InstanceKind) -> Chars {
    match kind {
        named => { return "named"; }, lambda => { return "lambda"; }, partial => { return "partial"; }, primitive => { return "primitive"; },
        constructor => { return "constructor"; }, host => { return "host"; }, pool => { return "pool"; }, trap => { return "trap"; },
        operation => { return "operation"; }, state_get => { return "state_get"; }, state_set => { return "state_set"; },
    }
}
struct LambdaMember {
    unit: u32 = 0,
    id: u32 = 0,
    arity: u32 = 0,
    owner: BindingRef = BindingRef { 0, 0 },
    kind: u8 = 0,
    flags: u8 = 0,
}
struct InstanceKey { kind: InstanceKind, unit: u32, id: u32, ty: Ty, parent: u32 = 0, evidence_context: u32 = 0 }
fn sameKey(left: InstanceKey, right: InstanceKey) -> bool {
    return left.kind == right.kind && left.unit == right.unit && left.id == right.id && left.ty == right.ty && left.parent == right.parent && left.evidence_context == right.evidence_context;
}
fn hashKey(key: InstanceKey) -> u64 {
    var h: u64 = ((kindCode(key.kind) as u64) << 32) | (key.unit as u64);
    h = (h ^ (h >> 30)) * 0xbf58476d1ce4e5b9;
    h ^= ((key.id as u64) << 32) | (key.ty as u64);
    h = (h ^ (h >> 27)) * 0x94d049bb133111eb;
    if key.parent != 0 || key.evidence_context != 0 {
        h ^= ((key.parent as u64) << 32) | (key.evidence_context as u64);
        h = (h ^ (h >> 27)) * 0x94d049bb133111eb;
    }
    return h ^ (h >> 31);
}
struct Instance {
    key: InstanceKey,
    env: Env = Env {},
    function: u32 = 0,
    parameters: Tys = Tys {},
    result: Ty = 0,
    // Closure convention: the environment pointer is the first parameter.
    // Captures are its contents, and slot is the function's table index.
    closure: bool = false,
    captures: Tys = Tys {},
    slot: u32 = 0,
    // Being emitted to learn its result type; already emitted.
    inferring: bool = false,
    emitted: bool = false,
    // Every hole (`never`) of the key is a part no use reaches, so the
    // instance's unbound scheme variables are unused too.
    unused_holes: bool = false,
    // The unit of the module that created a compiler-owned instance (unit
    // zero: effect operations and state accessors), or 0.
    site: u32 = 0,
    // Offset into State.pool_words for pool instances (0xffffffff otherwise).
    pool_offset: u32 = 0xffffffff,
    // Replay metadata: whether result was inferred from body, and first-seen
    // instance lookup order during body emission.
    was_inferred: bool = false,
    deps_start: u32 = 0,
    deps_len: u32 = 0,
}
struct IndexNode { key: InstanceKey, value: u32, next: u32 }
struct DispatchNode { unit: u32, identity: NominalIdentity, member: u32, operator: Operator, found: bool, target: BindingRef, next: u32 }
struct AssocEntry {
    catalog_unit: u32 = 0,
    identity_unit: u32 = 0,
    identity_decl: u32 = 0,
    key_part: u32 = 0,
    has_member: bool = false,
    defining_unit: u32 = 0,
    is_private: bool = false,
    target: BindingRef = BindingRef { 0, 0 },
    next: u32 = 0,
}
struct Recorded { failure: Failure, count: u32 = 1, sample_starts: u32[48] = [0; 48], sample_units: u32[48] = [0; 48] }

// A Core block or loop that `return_`/`break_` can leave, at a Wasm depth.
enum LabelKind { block_, loop_, function }
struct Label {
    target: u32,
    depth: u32,
    // A slot in State.slots, allocated by the first value that leaves the block.
    result: u32,
    // function: the body's own exit, the target of every unmatched return.
    kind: LabelKind = LabelKind.block_,
    escape_barrier: bool = false,
    named_unit: u32 = 0,
    named_declaration: core::Name = core::Name {..},
    named_result: wasmty::Ty = 0,
    is_do_block: bool = false,
    // Loops: the backedge target depth, current iteration and exit values.
    top: u32 = 0,
    iteration: Vals = Vals {},
    outgoing: Vals = Vals {},
    // Owner and stack mark locals an iteration releases to, and whether a
    // `continue` already released to them.
    has_release: bool = false,
    // A local that is 1 while every boxed carry came out of the iteration
    // as it went in (0xffffffff: the loop carries none).
    unchanged: u32 = 0xffffffff,
    release_owner: u32 = 0,
    release_stack: u32 = 0,
    allocations: u32 = 0,
    used: bool = false,
    // The local holding the enclosing scope's saved `rt.escape_min_slot`,
    // and the carried owner slots that must predate the iteration for a release to be safe.
    saved_esc: u32 = 0,
    // `saved_esc` is taken once before the loop. A pass only touches the
    // escape mark if something escaped in it.
    steady: bool = false,
    guards: Words = Words {},
    // Carries held in loop slots (boxed values copied in place): one word
    // per carry, nonzero when held.
    slots: Words = Words {},
    // For LoopKind.update_: block depth of the single iteration write-back site,
    // and i32 local set to 1 on `break` before branching there.
    update_iter_end: u32 = 0,
    update_did_break: u32 = 0,
    // Loops whose carried arrays can be replaced: how a backedge frees what
    // earlier iterations left behind.
    compaction: Compaction = Compaction {},
    trace: Trace = Trace {},
    // The carries hold storage of every pass, so a pass is never released.
    keeps_passes: bool = false,
}
// Marks taken before the loop, the lowest slot any iteration escaped, and the
// carried owners: three words per plain array (slot, generation, element
// stride) and one slot per owner that has to predate the loop.
struct Compaction {
    possible: bool = false,
    used: bool = false,
    owner: u32 = 0,
    stack: u32 = 0,
    low: u32 = 0,
    arrays: Words = Words {},
    others: Words = Words {},
}
// A loop that copies what its carries still reach once it has added `limit`
// bytes to `base`. `carries` has a type and a carry's number for each one.
struct Trace {
    possible: bool = false,
    used: bool = false,
    owner: u32 = 0,
    stack: u32 = 0,
    low: u32 = 0,
    base: u32 = 0,
    limit: u32 = 0,
    // An empty array opened just before the marks, or 0xffffffff. Nothing is
    // stored in it, so its slot in `rt.escape_min_slot` stands for a write to
    // a carry's own block: no pass may be released, but a trace may run.
    fence: u32 = 0xffffffff,
    marked: bool = false,
    carries: Words = Words {},
}
// A shadowed outer local cell owned by a `with` handler: restored into `outer`
// on early `break`/`continue`/`return` out of the `with` suite.
struct HandleCell { cell: u32, outer: Val, ty: Ty, outer_is_cell: bool = false }
// An installed provider: the local holding the effect context from before
// it, and the block depth it was installed at.
struct Handle { saved: u32, depth: u32, cells_start: u32 = 0, cells_len: u32 = 0 }

struct DepEntry { id: u32 }
struct TrapEntry { kind: u8 = 0, unit: u32 = 0, start: u32 = 0, end: u32 = 0, message_start: u32 = 0, message_len: u32 = 0 }
struct RodataEntry {
    addr: u32 = 0,
    data_start: u32 = 0,
    count: u32 = 0,
    byte_len: u32 = 0,
    elem_ty: Ty = 0,
    step: u32 = 0,
}
struct RodataFieldEntry {
    unit: u32 = 0,
    binding: u32 = 0,
    field_name: u32 = 0,
    entry_idx: u32 = 0,
}
struct StaticStringEntry {
    slot: u32 = 0,
    addr: u32 = 0,
    data_start: u32 = 0,
    byte_len: u32 = 0,
    next: u32 = 0,
}
// Sparse summaries use Core paths, so open records and different concrete
// layouts of the same function share a single immutable description.
struct FieldEffect {
    unit: u32 = 0,
    binding: u32 = 0,
    update: u32 = 0,
    preserved: u8 = 0,
}
struct FieldReturn {
    parameter: u32,
    start: u32,
    len: u32,
}
struct CheckedLeaf {
    param_idx: u8 = 0,
    word_off: u16 = 0, // byte offset for a boxed field (kind 4)
    kind: u8 = 0, // 1 array entry, 2 previously validated entry, 3 guest view base, 4 boxed handle + entry
    step: u32 = 0,
}
// Specialized recursive worker descriptor for a 1..4 function SCC.
// param_modes[i]: 0 = normal, 1 = Mode R read-only (base, len),
// 2 = Mode R mutable own non-resizing (base, len), 3 = Mode M own resizing (entry),
// 4 = wide all-F32 aggregate packed into v128 lanes (N/4 x v128), 5 = borrowed guest view (base, len).
struct WorkerSpec {
    unit: u32 = 0,
    scc_len: u32 = 0,
    scc_bindings: u32[4] = [0; 4],
    scc_insts: u32[4] = [0; 4],
    scc_fns: u32[4] = [0; 4],
    param_count: u32 = 0,
    param_modes: u8[16] = [0; 16],
    leaves: CheckedLeaf[24] = [CheckedLeaf {}; 24],
    leaf_tys: Ty[24] = [0; 24],
    leaves_len: u8 = 0,
    checked_return: bool = false,
    is_recursive: bool = false,
    keep_ordinary_body: bool = false,
    drop_param: u8 = 0xff,
    drop_ret_pos: i8 = -2,
    drop_word_start: u32 = 0,
    no_scope_alloc: bool = false,
}
// One statically known closure argument (or flat record/tuple field holding a
// closure) passed into a closure-specialized `named` instance.
struct ClosureSpecSlot {
    param_idx: u8 = 0,
    word_off: u8 = 0,
    kind: u8 = 0,
    cap_count: u8 = 0,
    unit: u32 = 0,
    id: u32 = 0,
    full_ty: Ty = 0,
    cap_tys: Ty[4] = [0; 4],
    cap_bindings: u32[4] = [0; 4],
    lambda_env: Env = Env {},
}
struct ConstantArgument {
    param_idx: u8 = 0,
    value: u32 = 0,
}
struct ConstRecordArgument {
    param_idx: u8 = 0,
    unit: u32 = 0,
    binding: u32 = 0,
}
// The contiguous suffix of the runtime handler chain visible at a call.
// Instance zero means the frame is known but its callback is dynamic.
struct HandlerTarget { operation: Ty = 0, instance: u32 = 0 }
// An uninstalled handler is part of the private calling convention.
// Only scalar builtin type IDs cross the coordinator/worker boundary here.
struct StateCall {
    unit: u32 = 0,
    arm: u32 = 0,
    state: Ty = 0,
    payload: Ty = 0,
}
struct CallSpec {
    threaded: StateCall = StateCall {},
    handlers_len: u8 = 0,
    handlers: HandlerTarget[16] = [HandlerTarget {}; 16],
    len: u8 = 0,
    depth: u8 = 0,
    // A flat argument can carry 16 words, i.e. eight callable pairs.
    slots: ClosureSpecSlot[8] = [ClosureSpecSlot {}; 8],
    constants_len: u8 = 0,
    constants: ConstantArgument[4] = [ConstantArgument {}; 4],
    const_recs_len: u8 = 0,
    const_recs: ConstRecordArgument[4] = [ConstRecordArgument {}; 4],
    host_ro_mask: u32 = 0,
    guest_view_mask: u32 = 0,
    effect_vars_len: u8 = 0,
    effect_var_ids: u32[8] = [0; 8],
    effect_var_tys: Ty[8] = [0; 8],
}
// Four consecutive scalar locals start at w0. A tagged word indexes this
// entry and encodes its lane in the low two bits.
struct V128Shadow {
    w0: u32,
    vloc: u32,
    is_float: bool,
    is_wide: bool = false,
    depth: u32,
    materialized_at: u64 = 0,
    materialized_lanes: u32 = 0,
    has_const: bool = false,
    const_lo: u64 = 0,
    const_hi: u64 = 0,
}
// Only plain scalar locals are eligible. A control boundary or a write
// to either source ends the lifetime of the cached vector.
struct PackedPair {
    epoch: u64 = 0,
    serial: u32 = 0,
    first: u32 = 0,
    second: u32 = 0,
    vloc: u32 = 0,
}
// Outlined pure chunk worker queued for a `par_spark` or `par_reduce`.
struct ParWorkerTask {
    // Whether the worker has slots and memory of its own, and whether its results hold arrays.
    has_storage: bool = false,
    keeps: bool = false,
    unit: u32 = 0,
    node_id: u32 = 0,
    function: u32 = 0,
    slot: u32 = 0,
    env: Env = Env {},
    is_range: bool = false,
    is_reduce: bool = false,
    source_ty: Ty = 0,
    out_ty: Ty = 0,
    elem_ty: Ty = 0,
    in_place_reuse: bool = false,
    extra_dim_count: u32 = 0,
    source_is_host_ro: bool = false,
    source_is_guest_view: bool = false,
    host_ro_cap_mask: u32 = 0,
    guest_view_cap_mask: u32 = 0,
    captures: Tys = Tys {},
    cap_bindings_start: i64 = 0,
    cap_bindings_len: i64 = 0,
    fused_consumer: u32 = 0,
    fused_init_stmt: u32 = 0,
    fused_row_binding: u32 = 0,
    fused_stage2: bool = false,
    dps_fixed_row: bool = false,
}

// Outlined heterogeneous pure worker queued for a `<~` `Tag.use_batch`.
struct ParBatchTask {
    unit: u32 = 0,
    node_id: u32 = 0,
    function: u32 = 0,
    slot: u32 = 0,
    env: Env = Env {},
    items_start: i64 = 0,
    items_len: i64 = 0,
    host_ro_cap_mask: u32 = 0,
    guest_view_cap_mask: u32 = 0,
    captures: Tys = Tys {},
    cap_bindings_start: i64 = 0,
    cap_bindings_len: i64 = 0,
    res_tys: Tys = Tys {},
    res_offs_start: i64 = 0,
}

// Outlined split encoder/decoder for a `with_sys`-style effect handler arm
// (`prefix -> sys_wire.call / Sys.call -> suffix`) enabling concurrent `OP_BATCH`.
struct SysSplitTask {
    unit: u32 = 0,
    closure_node: u32 = 0,
    block_node: u32 = 0,
    call_index: u32 = 0,
    is_sys_wire_call: bool = false,
    is_encoder: bool = false,
    function: u32 = 0,
    slot: u32 = 0,
    env: Env = Env {},
    param_ty: Ty = 0,
    result_ty: Ty = 0,
    resp_binding: u32 = 0,
    resp_ty: Ty = 0,
    captures: Tys = Tys {},
}

struct StorageFacts {
    unit: u32 = 0,
    node: u32 = 0,
    reads: bool = false,
    writes: bool = false,
    may_allocate: bool = false,
    unknown: bool = false,
    exhausted: bool = false,
    division: bool = false,
    indirect: bool = false,
    grows: bool = false,
    may_trap: bool = false,
    effectful: bool = false,
    open_row: bool = false,
    callback: bool = false,
    owner_allocation: bool = false,
    shared_allocation: bool = false,
}
struct StorageSummary {
    instance: u32,
    facts: StorageFacts,
    targets: BindingRef[32],
    count: i64,
}

struct SoaArray {
    rec_ty: Ty = 0,
    is_nominal: bool = false,
    field_count: u32 = 0,
    col_base: u32[8] = [0; 8],
    col_step: u32[8] = [0; 8],
    col_ty: Ty[8] = [0; 8],
    col_name: u32[8] = [0; 8],
    total_step: u32 = 0,
}

struct DirectArray {
    unit: u32 = 0,
    binding: u32 = 0,
    slot_local: u32 = 0xffffffff,
    base: u32 = 0,
    len_local: u32 = 0,
    length: u32 = 0,
    elem_ty: Ty = 0,
    step: u32 = 0,
    depth: u32 = 0,
    // Scalar-packed register mode for tiny <= 16-byte U8/Bool non-escaping buffers.
    scalar_packed: bool = false,
    pack_lo: u32 = 0xffffffff,
    pack_hi: u32 = 0xffffffff,
    // Non-zero constant byte base for single-shot static .bss arrays (survives loop const_u32 resets).
    static_addr: u32 = 0,
    // Index into Fn.soa_arrays when promoted to column-major SoA layout (-1 = AoS / scalar-packed).
    soa_idx: i32 = -1,
}
// An array that a worker got in another form than a slot and a generation: as a
// base and a length to read, or as an entry to change. `next` is an older fact.
struct WorkerFact {
    slot: u32 = 0xffffffff,
    generation: u32 = 0,
    base: u32 = 0,
    length: u32 = 0,
    entry: u32 = 0,
    next: i64 = -1,
}
root struct State {
    instances: Instance[>..] = [],
    // Hash of a key to its newest index node (id + 1).
    instance_index: U64Map = U64Map {},
    index_nodes: IndexNode[>..] = [],
    queue: u32[>..] = [],
    has_failure: bool = false,
    failure: Failure = Failure {},
    // A failure message being written: where it starts in `text`.
    composing: bool = false,
    compose_start: u32 = 0,
    compose_failure: Failure = Failure {},
    solve_depth: u32 = 0,
    // Closures built for function values no use determines (they trap).
    trap_closures: u32 = 0,
    // `dispatchTarget` results by catalog unit, receiver and member.
    dispatch_cache: U64Map = U64Map {},
    dispatch_nodes: DispatchNode[>..] = [],
    // O(1) index of all `catalog.associated` entries by `(catalog_unit?, identity, member/op)`.
    assoc_indexed: bool = false,
    assoc_unit_heads: U64Map = U64Map {},
    assoc_unit_entries: AssocEntry[>..] = [],
    assoc_global_heads: U64Map = U64Map {},
    assoc_global_entries: AssocEntry[>..] = [],
    // 0 = unknown, 1 = false, 2 = true, indexed by Ty.
    contents_memory: u8[>..] = [],
    // Effects, by the lowered type of their first operation, and their place in the table of providers from 1 on.
    effect_ids: U64Map = U64Map {},
    // Per effect index (0-based): 0=unseen, 1=every installation supplies all ops with one shared env, 2=non-uniform.
    effect_env_kind: u8[>..] = [],
    // The closures installed for each operation. An instance of 0 stands for one that is not known.
    operation_providers: OperationProvider[>..] = [],
    operation_provider_set: U64Map = U64Map {},
    // The installations that functions are preparing.
    provider_entries: ProviderEntry[>..] = [],
    provider_entry_count: u32 = 0,
    // Type variables some scheme quantifies, per unit (built on demand).
    quantified_base: u32[>..] = [],
    quantified_vals: u8[>..] = [],
    failures: Recorded[>..] = [],
    // The storage runtime, emitted on first use.
    has_rt: bool = false,
    rt_flags_known: bool = false,
    rt_has_fork: bool = false,
    // Bindings and closures no fork can affect, when the program has a fork.
    fork_free: U64Map = U64Map {},
    fork_free_digest: u64 = 0,
    // Closures that jump to a named function around them.
    leaving_closures: U64Map = U64Map {},
    rt_has_persistent: bool = false,
    // Whether a host call returns an array that can be written where it stays, see `answer` in the runtime.
    rt_has_answers: bool = false,
    // Whether workers of a parallel spark can create arrays, see `emitParallel` in the runtime.
    par_storage: bool = false,
    // Whether `deepCopyValue` copies what a worker made: all storage, but not what is older than the worker.
    copies_from_worker: bool = false,
    copies_frozen: bool = false,
    rt: Runtime = Runtime { layout: rt::Layout {} },
    // Host callback imports by (parameter, result) ABI kinds.
    host_imports: U64Map = U64Map {},
    exported_storage: bool = false,
    exported_host_ro: bool = false,
    // Deterministic parallel worker dispatch (`squid:par`.`dispatch`) and queued workers.
    par_dispatch_import: u32 = 0xffffffff,
    trace_import: u32 = 0xffffffff,
    exported_par_table: bool = false,
    par_workers: ParWorkerTask[>..] = [],
    par_cap_bindings: u32[>..] = [],
    par_batch_workers: ParBatchTask[>..] = [],
    par_batch_nodes: u32[>..] = [],
    par_batch_res_offs: u32[>..] = [],
    sys_split_workers: SysSplitTask[>..] = [],
    // Discovered `std/sys_wire` bindings for automatic `SSYS1` `OP_BATCH` dispatch.
    has_use_batch: bool = false,
    sys_wire_unit: u32 = 0,
    sys_call_decl: u32 = 0,
    sys_call_op_id: u32 = 0xffffffff,
    sys_wire_call_binding: u32 = 0,
    sys_wire_pack_request: u32 = 0,
    sys_wire_unpack_response_pkt: u32 = 0,
    sys_wire_pack_batch_packets: u32 = 0,
    sys_wire_unpack_batch_packets: u32 = 0,
    sys_split_cache: U64Map = U64Map {},
    // Pool instance globals: (slot, generation, state) stored in `pool_words`
    // at Instance.pool_offset; `pool_order` lists instances for direct.goose.
    pool_words: u32[>..] = [],
    pool_order: u32[>..] = [],
    holds_memory: u8[>..] = [],

    // Pools that only grow.
    text: u8[>..] = [],
    words: u32[>..] = [],
    vals: Val[>..] = [],
    zip_columns: ZipColumn[>..] = [],
    tys: Ty[>..] = [],
    slots: Slot[>..] = [],
    worker_facts: WorkerFact[>..] = [],

    // The function emitter's state. Bodies nest (an instance emitted to
    // infer its result), so each owns the top of these stacks from its mark.
    code: u8[>..<] = [],
    locals: ValType[>..<] = [],
    v128_shadows: V128Shadow[>..<] = [],
    shadow_epoch: u64 = 1,
    packed_pair: PackedPair = PackedPair {},
    labels: Label[>..<] = [],
    projected_rows: ProjectedRow[>..<] = [],
    handles: Handle[>..<] = [],
    held_arrays: DirectArray[>..<] = [],
    handle_cells: HandleCell[>..] = [],
    handle_cells_len: i64 = 0,
    // Binding tables (intmap) of every body.
    map_pool: u32[>..] = [],
    // Generalized local function values: (body serial, binding) to node.
    polymorphic: U64Map = U64Map {},
    // Reference counts of local bindings per unit (built on demand).
    use_count_base: u32[>..] = [],
    use_count_vals: u32[>..] = [],
    // Whether a local binding is captured by a closure, per unit (built on demand).
    captured_base: u32[>..] = [],
    captured_vals: u8[>..] = [],
    // Cached canInlineBody eligibility per (unit, binding):
    // Bits 0..2 select budgets 240/224/32. Bit 3 admits cold calls.
    // Bits 4..5 admit wide leaves at 384/232. Bits 6 and 7 mark the
    // wide and ordinary computations complete, respectively.
    inline_ok_base: u32[>..] = [],
    inline_ok_vals: u8[>..] = [],
    // Per-unit linked list of local Tag.reference node ids per binding (built on demand for usesType).
    local_refs_base: u32[>..] = [],
    local_refs_head: u32[>..] = [],
    local_refs_node: u32[>..] = [],
    local_refs_next: u32[>..] = [],
    // Per-unit AST parent node id per Core node (built on demand for mutually-exclusive arm checks).
    node_parent_base: u32[>..] = [],
    node_parent_vals: u32[>..] = [],
    // Cached interned field name ID per (unit, projection_index):
    // 0xffffffff = uncached, 0xfffffffe = uncached/error fallback.
    proj_field_base: u32[>..] = [],
    proj_field_vals: u32[>..] = [],
    serial: u32 = 0,
    scratch: u32[>..<] = [],
    scratch_bytes: u8[>..<] = [],
    scratch_types: ValType[>..<] = [],
    // Instance dependency tracking for structural per-body replay.
    track_deps: bool = false,
    replaying: bool = false,
    active_instance: u32 = 0xffffffff,
    dep_list: u32[>..] = [],
    dep_scratch: DepEntry[>..<] = [],
    dep_frame_mark: i64 = 0,
    dep_seen_epoch: u32[>..] = [],
    dep_epoch: u32 = 0,
    dep_epoch_next: u32 = 0,
    dep_match: bool = true,
    inlined_callees: U64Map = U64Map {},
    inline_edge_pairs: U64Map = U64Map {},
    inline_edge_head: U64Map = U64Map {},
    inline_edges: InlineEdge[>..] = [],
    replay_lambdas: u32[32] = [0; 32],
    replay_lambdas_len: i64 = 0,
    replay_lambda_pos: i64 = 0,
    replay_lambda_queue: u32[32] = [0; 32],
    replay_lambda_queue_len: i64 = 0,
    replay_trap_pos: i64 = 0,
    // Traps that a rejected packet already recorded for this instance. Its
    // serial emission takes them over in the same order.
    retry_trap_owner: u32 = 0xffffffff,
    retry_trap_pos: i64 = 0,
    retry_trap_end: i64 = 0,
    // The packet of a specialized worker also got as far as its wrapper.
    retry_wrapped: bool = false,
    persist_rec_helpers: U64Map = U64Map {},
    deep_copy_helpers: U64Map = U64Map {},
    kernels: squid_check_wire_schema::KernelInfo[>..] = [],
    processes: squid_check_wire_schema::ProcessInfo[>..] = [],
    wire_word_tags: u8[>..] = [],
    sparks_vectorized: i64 = 0,
    sparks_scalar_fallback: i64 = 0,
    // Unconditional #run staging dependency & value digest tracking (§4.1 item 3).
    staged_dep_units_valid: bool = false,
    staged_dep_units: u32[>..] = [],
    staged_value_digest: u64 = 0xcbf29ce484222325,
    // Recorded runtime trap sites for the optional `squid:traps` v1 custom section.
    traps: TrapEntry[>..<] = [],
    trap_owner: u32[>..<] = [],
    trap_text: u8[>..<] = [],
    // Direct .rodata constant scalar array tables: (unit, binding) -> 1-based index into rodata_entries.
    rodata_map: U64Map = U64Map {},
    rodata_entries: RodataEntry[>..] = [],
    rodata_fields: RodataFieldEntry[>..] = [],
    // Interned immutable String literals backed by .rodata + pre-opened state_static persistent slots.
    static_string_map: U64Map = U64Map {},
    static_strings: StaticStringEntry[>..] = [],
    rodata_started: bool = false,
    rodata_base: u32 = 0,
    // Single-shot static .bss scratch and unified static bump cursor (.bss + .rodata).
    ss_bss_bytes: u32 = 0,
    ss_static_cursor: u32 = 0,
    // Lazy Design H Seq (~[T]) runtime globals, slab allocator, and per-type helpers.
    seq_rt_ready: bool = false,
    seq_slab_head: u32 = 0,
    seq_bump_ptr: u32 = 0,
    seq_bump_end: u32 = 0,
    seq_epoch: u32 = 0,
    seq_min_mutable_epoch: u32 = 0,
    seq_alloc_fn: u32 = 0,
    seq_release_fn: u32 = 0,
    seq_simd_find_fn: u32 = 0,
    seq_helpers: U64Map = U64Map {},
    // Resolved function uses, capped at two before parallel emission.
    direct_call_sites: U64Map = U64Map {},
    field_summaries: U64Map = U64Map {},
    field_returns: FieldReturn[>..<] = [],
    field_effects: FieldEffect[>..<] = [],
    // Specialized worker specs: instance_id -> 1-based index into worker_specs.
    worker_map: U64Map = U64Map {},
    worker_specs: WorkerSpec[>..] = [],
    // Cross-function argument specializations (1-based index stored in InstanceKey.parent).
    call_specs: CallSpec[>..] = [],
    call_spec_heads: U64Map = U64Map {},
    call_spec_next: u32[>..] = [],
    call_spec_counts: U64Map = U64Map {},
    // Whole-program proof: false iff no NaN payload or NaN sign bit is observable
    // (no F32/F64/v128 `.bits`, no `@flat.*`, no float-bearing export/host/kernel ABI).
    float_bits_observable: bool = true,
    // Whole-program proof: true iff scalar `.to_bits` is the sole float-bit observer
    // (no `from_bits`, no host float ABI, no variable `neg`/`abs`, no `v128` `.bits`),
    // so NaN canonicalization can run once at `.to_bits` instead of after every float op.
    float_bits_canon_at_bits: bool = false,
    // Whole-program lambda-set inference results (populated before emission,
    // read-only during emission and parallel workers, invalidated on cache reset).
    reported_proven: u32 = 0,
    reported_dynamic: u32 = 0,
    reported_known: u32 = 0,
    reported_declined: u32 = 0,
    reported_budget: u32 = 0,
    reuse_analysis: bool = false,
    storage_summaries: StorageSummary[>..] = [],
    storage_hits: u32 = 0,
    storage_count: i64 = 0,
    storage_invalidated: i64 = 0,
    storage_walks: i64 = 0,
    replayed_instances: i64 = 0,
    ls_ready: bool = false,
    ls_nodes: U64Map = U64Map {},
    ls_globals: U64Map = U64Map {},
    ls_global_results: U64Map = U64Map {},
    ls_node_fields: U64Map = U64Map {},
    ls_canonical_closures: U64Map = U64Map {},
    ls_sets: u32[>..] = [],
    ls_field_entries: u32[>..] = [],
    ls_lambdas: LambdaMember[>..] = [],
    // Reachable global bindings belonging to a recursive SCC (populated by lambda_sets).
    recursive_globals: U64Map = U64Map {},
    // Speculative parallel wave emission flags (never serialized).
    parallel_readonly: bool = false,
    parallel_aborted: bool = false,
}

var parallel_inlined: u64[>..] = [];
var par_job_inl_base: i64 = 0;
var par_stage_deps: u32[>..<] = [];

fn recordStagedDepUnit(g: Generator&, unit: u32) {
    if unit == 0 { return; }
    if g.s.parallel_readonly {
        for existing in par_stage_deps { if existing == unit { return; } }
        par_stage_deps.push(unit);
        parallelStage(g, PAR_EV_STAGE_DEP, unit as u64);
        return;
    }
    for existing in g.s.staged_dep_units { if existing == unit { return; } }
    g.s.staged_dep_units.push(unit);
}

fn mixStagedDigest(g: Generator&, v: u64) {
    if g.s.parallel_readonly { parallelStage(g, PAR_EV_STAGE_DIGEST, v); return; }
    g.s.staged_value_digest = (g.s.staged_value_digest ^ v) * 0x100000001b3;
}

fn recordDep(g: Generator&, id: u32) {
    if !g.s.track_deps || g.s.active_instance == 0xffffffff { return; }
    let idx = id as i64;
    while g.s.dep_seen_epoch.len <= idx { g.s.dep_seen_epoch.push(0); }
    if g.s.dep_seen_epoch[idx] == g.s.dep_epoch { return; }
    g.s.dep_seen_epoch[idx] = g.s.dep_epoch;
    g.s.dep_scratch.push(DepEntry { id });
}
struct InlineEdge { callee: u64, caller_inst: u32, next: u32 = 0 }

fn recordInlineEdge(s: State&, callee: u64, caller_inst: u32) {
    // Give each callee a dense ID so the exact callee/caller pair fits in
    // one word, even when the callee has many reverse dependencies.
    var callee_id, found = s.inlined_callees.get(callee);
    if !found {
        callee_id = s.inlined_callees.count;
        s.inlined_callees.put(callee, callee_id);
    }
    if !s.inline_edge_pairs.put(key64(callee_id, caller_inst), 1) { return; }
    let head, _ = s.inline_edge_head.get(callee);
    let idx = (s.inline_edges.len as u32) + 1;
    s.inline_edges.push(InlineEdge { callee: callee, caller_inst: caller_inst, next: head });
    s.inline_edge_head.put(callee, idx);
}

fn recordInlined(g: Generator&, unit: u32, binding: u32) {
    if g.s.track_deps {
        let ck = key64(unit, binding);
        if g.s.parallel_readonly {
            for i in par_job_inl_base..parallel_inlined.len {
                if parallel_inlined[i] == ck { return; }
            }
            parallel_inlined.push(ck);
            return;
        }
        recordInlineEdge(g.s, ck, g.s.active_instance);
    }
}

fn resetUnitCaches(s: State&, unit_id: u32) {
    let idx = (unit_id - 1) as i64;
    if idx < s.use_count_base.len { s.use_count_base[idx] = 0xffffffff; }
    if idx < s.quantified_base.len { s.quantified_base[idx] = 0xffffffff; }
    if idx < s.captured_base.len { s.captured_base[idx] = 0xffffffff; }
    if idx < s.inline_ok_base.len { s.inline_ok_base[idx] = 0xffffffff; }
    if idx < s.local_refs_base.len { s.local_refs_base[idx] = 0xffffffff; }
    if idx < s.node_parent_base.len { s.node_parent_base[idx] = 0xffffffff; }
    if idx < s.proj_field_base.len { s.proj_field_base[idx] = 0xffffffff; }
    s.dispatch_cache.clear();
    s.assoc_indexed = false;
    s.assoc_unit_heads.clear();
    s.assoc_global_heads.clear();
    if !s.reuse_analysis {
        s.ls_ready = false;
        s.recursive_globals.clear();
    }
    s.sys_split_cache.clear();
}


// `units` is the caller's slice. Emitter code reads modules as
// `g.units[unit - 1]` in place: a module reference returned by a helper is
// bounded by `g` for the lifetime checker and then conflicts with every
// stack truncation (Goose spec 5.2).
struct Generator { types: wasmty::Types&, module: wasm::Module&, s: State&, units: const Module[:], build_inputs:i64 = -1 }

inline fn key64(high: u32, low: u32) -> u64 { let wide: u64 = high; return (wide << 32) | low; }

// --- Pools --------------------------------------------------------------

inline fn word(g: const Generator&, value: Val, at: i64) -> u32 { return g.s.words[value.start + at]; }
inline fn val(g: const Generator&, values: Vals, at: i64) -> Val { return g.s.vals[values.start + at]; }
inline fn tysOf(g: const Generator&, values: Tys) -> const Ty[:] { return g.s.tys[values.start..values.start + values.len]; }
// `count` default values, to be filled in.
let emit_zeros_u8: u8[4096] = [0; 4096];
let emit_zeros_u32: u32[1024] = [0; 1024];
fn growZerosU8(buf: u8[>..]&, count: i64) {
    var rem = count;
    while rem >= 4096 { buf.append(emit_zeros_u8[..]); rem -= 4096; }
    if rem > 0 { buf.append(emit_zeros_u8[..rem]); }
}
fn growZerosU32(buf: u32[>..]&, count: i64) {
    var rem = count;
    while rem >= 1024 { buf.append(emit_zeros_u32[..]); rem -= 1024; }
    if rem > 0 { buf.append(emit_zeros_u32[..rem]); }
}
fn reserveVals(g: Generator&, count: i64) -> Vals {
    let start = g.s.vals.len as u32;
    for at in 0..count { g.s.vals.push(Val {}); }
    return Vals { start, count as u32 };
}
fn saveVals(g: Generator&, values: const Val[:]) -> Vals {
    let start = g.s.vals.len as u32;
    g.s.vals.append(values);
    return Vals { start, values.len as u32 };
}
fn saveTys(g: Generator&, values: const Ty[:]) -> Tys {
    let start = g.s.tys.len as u32;
    g.s.tys.append(values);
    return Tys { start, values.len as u32 };
}
fn saveWords(g: Generator&, values: const u32[:]) -> Words {
    let start = g.s.words.len as u32;
    g.s.words.append(values);
    return Words { start, values.len as u32 };
}
fn newSlot(g: Generator&) -> u32 {
    g.s.slots.push(Slot {});
    return (g.s.slots.len - 1) as u32;
}

// --- Failures -----------------------------------------------------------

fn putInt(out: u8[>..]&, value: u64) {
    var digits: u8[20] = [0; 20];
    var count = 0;
    var rest = value;
    loop {
        digits[count] = ('0' + (rest % 10)) as! u8;
        count += 1;
        rest = rest / 10;
        if rest == 0 { break; }
    }
    while count != 0 { count -= 1; out.push(digits[count]); }
}
fn putIntStack(out: u8[>..<]&, value: u64) {
    var digits: u8[20] = [0; 20];
    var count = 0;
    var rest = value;
    loop {
        digits[count] = ('0' + (rest % 10)) as! u8;
        count += 1;
        rest = rest / 10;
        if rest == 0 { break; }
    }
    while count != 0 { count -= 1; out.push(digits[count]); }
}
fn spanOf(m: const Module&, id: u32) -> Span {
    if id < m.spans.len { return m.span(id); }
    return Span { 0, 0 };
}
// Starts a failure message at node `id` of `m`. The first
// failure wins: when one is already recorded, the message is discarded.
fn failOpen(g: Generator&, m: const Module&, id: u32) {
    g.s.composing = !g.s.has_failure;
    if !g.s.composing { return; }
    g.s.compose_start = g.s.text.len as u32;
    g.s.compose_failure = Failure { unit: m.unit, span: spanOf(m, id) };
    g.s.text.append("Direct backend: ");
}
// An error in the program, reported with its own diagnostic code.
fn failOpenCode(g: Generator&, m: const Module&, id: u32, code: Code) {
    g.s.composing = !g.s.has_failure;
    if !g.s.composing { return; }
    g.s.compose_start = g.s.text.len as u32;
    g.s.compose_failure = Failure { unit: m.unit, span: spanOf(m, id), code: code };
}
fn failOpenSpanCode(g: Generator&, unit: u32, span: Span, code: Code) {
    g.s.composing = !g.s.has_failure;
    if !g.s.composing { return; }
    g.s.compose_start = g.s.text.len as u32;
    g.s.compose_failure = Failure { unit: unit, span: span, code: code };
}
fn put(g: Generator&, text: Chars) { if g.s.composing { g.s.text.append(text); } }
fn putNumber(g: Generator&, value: u64) { if g.s.composing { putInt(g.s.text, value); } }
// Appends an earlier message of the text pool.
fn putText(g: Generator&, text: Text) {
    if !g.s.composing { return; }
    for at in 0..(text.len as i64) { let byte = g.s.text[text.start + at]; g.s.text.push(byte); }
}
fn failClose(g: Generator&) -> Error {
    if g.s.composing {
        g.s.composing = false;
        g.s.failure = g.s.compose_failure;
        g.s.failure.message = Text { g.s.compose_start, (g.s.text.len as u32) - g.s.compose_start };
        g.s.has_failure = true;
    }
    return Error.unsupported;
}
fn fail(g: Generator&, m: const Module&, id: u32, text: Chars) -> Error {
    failOpen(g, m, id);
    put(g, text);
    return failClose(g);
}
fn failCode(g: Generator&, m: const Module&, id: u32, code: Code, text: Chars) -> Error {
    failOpenCode(g, m, id, code);
    put(g, text);
    return failClose(g);
}
fn failSpanCode(g: Generator&, unit: u32, span: Span, code: Code, text: Chars) -> Error {
    if !g.s.has_failure {
        let start = g.s.text.len as u32;
        g.s.text.append(text);
        g.s.failure = Failure { unit: unit, span: span, message: Text { start, (g.s.text.len as u32) - start }, code: code };
        g.s.has_failure = true;
    }
    return Error.unsupported;
}
// Diagnostic spelling of a Core node tag.
fn nodeTagName(tag: core::Tag) -> Chars {
    if tag == core::Tag.block_ { return "block"; }
    if tag == core::Tag.match_ { return "match"; }
    if tag == core::Tag.loop_ { return "loop"; }
    match tag { const for <N, V> in variants<core::Tag> { V => { return N; }, } }
}
fn typeFailure(g: Generator&, m: const Module&, id: u32) -> Error {
    failOpen(g, m, id);
    put(g, "unsupported type (");
    put(g, g.types.failure_reason);
    put(g, ") at a ");
    if id != 0 && id < m.nodes.len { put(g, nodeTagName(m.node(id).tag)); } else { put(g, "declaration"); }
    return failClose(g);
}
fn sameText(g: const Generator&, left: Text, right: Text) -> bool {
    if left.len != right.len { return false; }
    for at in 0..(left.len as i64) { if g.s.text[left.start + at] != g.s.text[right.start + at] { return false; } }
    return true;
}
// Moves the current failure into the build's list, counting repeats.
fn recordFailure(g: Generator&, m: const Module&, id: u32) {
    if g.s.parallel_readonly { g.s.parallel_aborted = true; return; }
    var failure = g.s.failure;
    if !g.s.has_failure {
        let start = g.s.text.len as u32;
        g.s.text.append("Direct backend: unsupported form");
        failure = Failure { unit: m.unit, span: spanOf(m, id), message: Text { start, (g.s.text.len as u32) - start } };
    }
    g.s.has_failure = false;
    for at in 0..g.s.failures.len {
        if sameText(g, g.s.failures[at].failure.message, failure.message) {
            let count = g.s.failures[at].count;
            if count < 48 {
                g.s.failures[at].sample_starts[count] = failure.span.start;
                g.s.failures[at].sample_units[count] = failure.unit;
            }
            g.s.failures[at].count = count + 1;
            return;
        }
    }
    var added = Recorded { failure: failure };
    added.sample_starts[0] = failure.span.start;
    added.sample_units[0] = failure.unit;
    g.s.failures.push(added);
}
// One failure summarizing every distinct unsupported form, if any.
fn summary(g: Generator&) -> Failure, bool {
    if g.s.failures.len == 0 { return Failure {}, false; }
    // An error in the program outranks forms the backend lacks.
    for at in 0..g.s.failures.len {
        let item = g.s.failures[at].failure;
        if item.code != squid_check_diagnostic_code::Code.storage_unsupported { return item, true; }
    }
    let start = g.s.text.len as u32;
    g.s.text.append("Direct backend: ");
    putInt(g.s.text, g.s.failures.len as u64);
    g.s.text.append(" unsupported form(s): ");
    let prefix: Chars = "Direct backend: ";
    for index in 0..g.s.failures.len {
        if index == 24 { g.s.text.append("; ..."); break; }
        if index != 0 { g.s.text.append("; "); }
        let message = g.s.failures[index].failure.message;
        var skip: u32 = 0;
        if message.len >= prefix.len && g.s.text[message.start..message.start + prefix.len] == prefix { skip = prefix.len as u32; }
        for at in (skip as i64)..(message.len as i64) { let byte = g.s.text[message.start + at]; g.s.text.push(byte); }
        g.s.text.append(" (");
        putInt(g.s.text, g.s.failures[index].count);
        g.s.text.append("x at");
        for sample in 0..min(g.s.failures[index].count as i64, 48) {
            g.s.text.push(' ');
            putInt(g.s.text, g.s.failures[index].sample_units[sample]);
            g.s.text.push(':');
            putInt(g.s.text, g.s.failures[index].sample_starts[sample]);
        }
        g.s.text.append(")");
    }
    let first = g.s.failures[0].failure;
    return Failure { unit: first.unit, span: first.span, message: Text { start, (g.s.text.len as u32) - start } }, true;
}
// Discards a failure an optional attempt recorded.
fn dropFailure(g: Generator&) { g.s.has_failure = false; }

// --- Units and dispatch -------------------------------------------------

fn unitModule(g: const Generator&, unit_id: u32) -> const Module& {
    assert(unit_id != 0 && unit_id <= g.units.len);
    return g.units[unit_id - 1];
}
fn hasUnit(g: const Generator&, unit_id: u32) -> bool { return unit_id != 0 && unit_id <= g.units.len; }
// Follows external bindings to their defining declaration. Unit zero in a
// reference means the referring unit `m`.
fn resolve(g: const Generator&, m: const Module&, target: BindingRef) -> BindingRef {
    var current = BindingRef { target.unit, target.binding };
    if target.unit == 0 { current.unit = m.unit; }
    for step in 0..64 {
        if !hasUnit(g, current.unit) { return current; }
        let binding = unitModule(g, current.unit).binding(current.binding);
        if binding.kind != iface::Kind.external { return current; }
        var next_unit = binding.target.unit;
        if next_unit == 0 { next_unit = current.unit; }
        current = BindingRef { next_unit, binding.target.binding };
    }
    return current;
}

let function_receiver: NominalIdentity = NominalIdentity { 0, 0xfffffffc };

// The associated-function family of a concrete receiver type.
fn receiverIdentity(g: const Generator&, ty: Ty) -> NominalIdentity, bool {
    let n = g.types.node(g.types.carrier(ty));
    match n.tag {
        nominal => { return g.types.nominalIdentity(ty), true; },
        u32_ => { return NominalIdentity { 0, types::u32_type }, true; },
        f32_ => { return NominalIdentity { 0, types::f32_type }, true; },
        u8_ => { return NominalIdentity { 0, types::u8_type }, true; },
        i32_ => { return NominalIdentity { 0, types::i32_type }, true; },
        u64_ => { return NominalIdentity { 0, types::u64_type }, true; },
        i64_ => { return NominalIdentity { 0, types::i64_type }, true; },
        f64_ => { return NominalIdentity { 0, types::f64_type }, true; },
        i8_ => { return NominalIdentity { 0, types::i8_type }, true; },
        u16_ => { return NominalIdentity { 0, types::u16_type }, true; },
        i16_ => { return NominalIdentity { 0, types::i16_type }, true; },
        boolean => { return NominalIdentity { 0, types::boolean }, true; },
        unit => { return NominalIdentity { 0, types::unit }, true; },
        array => { return NominalIdentity { 0, 0xffffffff }, true; },
        packed => { return NominalIdentity { 0xffffffff, storage::packed }, true; },
        seq => { return NominalIdentity { 0xffffffff, storage::seq }, true; },
        function => { return function_receiver, true; },
        // Storage capabilities are compiler-owned nominal identities.
        ref => { return NominalIdentity { 0xffffffff, storage::ref }, true; },
        view => { return NominalIdentity { 0xffffffff, storage::view }, true; },
        link => { return NominalIdentity { 0xffffffff, storage::link }, true; },
        _ => { return NominalIdentity { 0, 0 }, false; },
    }
}
fn operatorCode(operator: Operator) -> u32 {
    match operator {
        none => { return 0; }, add => { return 1; }, sub => { return 2; }, mul => { return 3; }, div => { return 4; }, rem => { return 5; },
        equal => { return 6; }, not_equal => { return 7; }, less => { return 8; }, less_equal => { return 9; }, greater => { return 10; },
        greater_equal => { return 11; }, bit_and => { return 12; }, bit_or => { return 13; }, bit_xor => { return 14; }, shift_left => { return 15; },
        shift_right => { return 16; },
    }
}
// The associated member `member` (a symbol of `m`) for `identity`: the
// referring unit's catalog first, then the nominal's own unit.
fn dispatchTarget(g: Generator&, m: const Module&, identity: NominalIdentity, member: u32, operator: Operator) -> BindingRef, bool {
    var hashed = ::hash_combine(::hash(m.unit), ::hash(identity.unit));
    hashed = ::hash_combine(hashed, ::hash(identity.decl));
    hashed = ::hash_combine(hashed, ::hash(member));
    hashed = ::hash_combine(hashed, ::hash(operatorCode(operator)));
    let head, known = g.s.dispatch_cache.get(hashed);
    var at = head;
    while at != 0 {
        let entry = g.s.dispatch_nodes[at - 1];
        if entry.unit == m.unit && entry.identity.unit == identity.unit && entry.identity.decl == identity.decl && entry.member == member && entry.operator == operator {
            return entry.target, entry.found;
        }
        at = entry.next;
    }
    let target, found = findDispatchTarget(g, m, identity, member, operator);
    g.s.dispatch_nodes.push(DispatchNode { m.unit, identity, member, operator, found, target, head });
    g.s.dispatch_cache.put(hashed, g.s.dispatch_nodes.len as u32);
    return target, found;
}
fn copyKeepsLoan(g: Generator&, m: const Module&, ty: u32) -> bool {
    return squid_direct_function::holdsBorrow(g, ty);
}
fn elementHolds(g: Generator&, m: const Module&, ty: u32) -> bool {
    return squid_direct_function::holdsRows(g, ty);
}
fn holdsOwner(g: Generator&, m: const Module&, ty: u32) -> bool {
    var walked: Ty[>..<] = [];
    return squid_direct_function::ownsArray(g, ty, walked);
}
fn borrowedElement(g: Generator&, m: const Module&, receiver: u32, goal: core::Obligation) -> u32 {
    let n = g.types.node(receiver);
    match n.tag {
        array, packed, seq, view => { return n.a; },
        function => {
            let step = g.types.node(n.a);
            if step.tag != wasmty::Tag.function { return uniq::unknown_borrow; }
            let receive = g.types.node(step.b);
            if receive.tag == wasmty::Tag.function { return receive.a; }
        },
        _ => {},
    }
    if goal.kind != types::ObligationKind.field { return uniq::unknown_borrow; }
    let target, found, _ = g.dispatchTargetForReceiver(m, goal.ty, receiver, goal.name, types::Operator.none);
    if !found || !g.hasUnit(target.unit) { return uniq::unknown_borrow; }
    g.recordInlined(target.unit, target.binding);
    return uniq::drivenItem(g, g.units[target.unit - 1], target.binding, receiver);
}
fn inputVariable(g: Generator&, m: const Module&, input: u32, variable: u32, receiver: u32) -> u32 {
    var env = Env {};
    g.types.match_(m, input, receiver, env);
    let ty, found = g.types.envGet(env, m.unit, variable);
    if found { return ty; }
    return uniq::unknown_borrow;
}
recursive fn reverseMember(g: Generator&, m: const Module&, receiver: u32, name: u32, budget: i64&) -> u32 {
    let spelling = m.fieldSpelling(name);
    let identity, known = receiverIdentity(g, receiver);
    if !known || !spelling.present { return 0; }
    var reversed = core::Op.none;
    for op in [core::Op.add, core::Op.sub, core::Op.mul, core::Op.div, core::Op.rem] {
        if uniq::isReverse(reverseOpMethodName(op), spelling.value) { reversed = op; }
    }
    let target, found = findReverseDispatchTarget(g, m, identity, reversed);
    if !found || !g.hasUnit(target.unit) { return 0; }
    g.recordInlined(target.unit, target.binding);
    let owner .= g.units[target.unit - 1];
    return uniq::argumentLoan(g, owner, target.binding, 1, receiver, budget);
}
recursive fn borrowedMember(g: Generator&, m: const Module&, receiver: u32, field: u32, raw: u32, applied: bool, budget: i64&, argument: uniq::MemberArgument = uniq::MemberArgument {}) -> u32 {
    let name, known = g.types.fieldNameOf(m, field, true);
    if known {
        var record = receiver;
        if g.types.node(record).tag == wasmty::Tag.nominal {
            let cases, error = g.types.variants(record);
            if error != Error.none { g.dropFailure(); return uniq::unknown_borrow; }
            if cases.len == 1 { record = g.types.variant_payloads[cases.payloads]; }
        }
        if g.types.node(record).tag == wasmty::Tag.record {
            let index = g.types.findField(record, name);
            if index >= 0 {
                // A stored function borrows its captures. Its result has
                // the ordinary function result contract.
                if applied { return 0; }
                return g.types.recordField(record, index).ty;
            }
        }
    }
    let target, found, _ = g.dispatchTargetForReceiver(m, raw, receiver, field, types::Operator.none);
    if !found || !g.hasUnit(target.unit) { return uniq::unknown_borrow; }
    g.recordInlined(target.unit, target.binding);
    let owner .= g.units[target.unit - 1];
    if argument.position == 0 { return uniq::argumentLoan(g, owner, target.binding, 0, receiver, budget); }
    return uniq::memberArgument(g, owner, target.binding, argument, budget);
}
fn dispatchTargetForReceiver(g: Generator&, m: const Module&, core_ty: u32, lowered_ty: Ty, member: u32, operator: Operator) -> BindingRef, bool, bool {
    if core_ty != 0 && core_ty < m.types.nodes.len {
        let si = storage::info(m.types, core_ty);
        if si.present {
            if storage::isMinArray(si.value.kind) {
                let t, ok = dispatchTarget(g, m, NominalIdentity { 0xffffffff, storage::min_length_array }, member, operator);
                if ok { return t, true, true; }
            } else if storage::isFixedOrShaped(si.value.kind) {
                let t, ok = dispatchTarget(g, m, NominalIdentity { 0xffffffff, storage::sized_array }, member, operator);
                if ok { return t, true, true; }
            }
        }
    }
    let identity, has_identity = receiverIdentity(g, lowered_ty);
    if !has_identity { return BindingRef { 0, 0 }, false, false; }
    let t, ok = dispatchTarget(g, m, identity, member, operator);
    if ok { return t, true, true; }
    if g.types.node(g.types.carrier(lowered_ty)).tag == wasmty::Tag.array {
        let mt, mok = dispatchTarget(g, m, NominalIdentity { 0xffffffff, storage::min_length_array }, member, operator);
        if mok { return mt, true, true; }
        let st, sok = dispatchTarget(g, m, NominalIdentity { 0xffffffff, storage::sized_array }, member, operator);
        if sok { return st, true, true; }
    }
    return BindingRef { 0, 0 }, false, true;
}
inline fn assocGlobalKey(id_u: u32, id_d: u32, kp: u32) -> u64 {
    var h: u64 = ((id_u as u64) << 32) | (id_d as u64);
    h = (h ^ (h >> 30)) * 0xbf58476d1ce4e5b9;
    h ^= ((kp as u64) + 1) * 0x9e3779b97f4a7c15;
    return h ^ (h >> 31);
}
inline fn assocUnitKey(cu: u32, id_u: u32, id_d: u32, kp: u32) -> u64 {
    var h: u64 = ((cu as u64) << 32) | (kp as u64);
    h = (h ^ (h >> 30)) * 0xbf58476d1ce4e5b9;
    h ^= ((id_u as u64) << 32) | (id_d as u64);
    h = (h ^ (h >> 27)) * 0x94d049bb133111eb;
    return h ^ (h >> 31);
}
fn recordAssocGlobal(g: Generator&, conflict_keys: U64Map&, cu: u32, id_u: u32, id_d: u32, kp: u32, has_member: bool, def_u: u32, is_private: bool, resolved: BindingRef) {
    let gk = assocGlobalKey(id_u, id_d, kp);
    if is_private { conflict_keys.put(gk, 1); }
    var gat, _ = g.s.assoc_global_heads.get(gk);
    var g_skip = false;
    var g_tail: u32 = 0;
    while gat != 0 {
        let ge = g.s.assoc_global_entries[gat - 1];
        if ge.identity_unit == id_u && ge.identity_decl == id_d && ge.key_part == kp {
            if ge.is_private || ge.target.unit != resolved.unit || ge.target.binding != resolved.binding || ge.has_member != has_member {
                conflict_keys.put(gk, 1);
            }
            if !ge.is_private || (is_private && ge.defining_unit == def_u) { g_skip = true; break; }
        }
        g_tail = gat;
        gat = ge.next;
    }
    if !g_skip {
        let gidx = (g.s.assoc_global_entries.len as u32) + 1;
        g.s.assoc_global_entries.push(AssocEntry {
            catalog_unit: cu,
            identity_unit: id_u,
            identity_decl: id_d,
            key_part: kp,
            has_member: has_member,
            defining_unit: def_u,
            is_private: is_private,
            target: resolved,
            next: 0,
        });
        if g_tail == 0 { g.s.assoc_global_heads.put(gk, gidx); }
        else { g.s.assoc_global_entries[g_tail - 1].next = gidx; }
    }
}
fn insertAssocUnit(g: Generator&, cu: u32, id_u: u32, id_d: u32, kp: u32, has_member: bool, def_u: u32, is_private: bool, resolved: BindingRef) {
    let uk = assocUnitKey(cu, id_u, id_d, kp);
    var uat, _ = g.s.assoc_unit_heads.get(uk);
    var u_skip = false;
    var u_tail: u32 = 0;
    while uat != 0 {
        let ue = g.s.assoc_unit_entries[uat - 1];
        if ue.catalog_unit == cu && ue.identity_unit == id_u && ue.identity_decl == id_d && ue.key_part == kp {
            if !ue.is_private || (is_private && ue.defining_unit == def_u) { u_skip = true; break; }
        }
        u_tail = uat;
        uat = ue.next;
    }
    if !u_skip {
        let uidx = (g.s.assoc_unit_entries.len as u32) + 1;
        g.s.assoc_unit_entries.push(AssocEntry {
            catalog_unit: cu,
            identity_unit: id_u,
            identity_decl: id_d,
            key_part: kp,
            has_member: has_member,
            defining_unit: def_u,
            is_private: is_private,
            target: resolved,
            next: 0,
        });
        if u_tail == 0 { g.s.assoc_unit_heads.put(uk, uidx); }
        else { g.s.assoc_unit_entries[u_tail - 1].next = uidx; }
    }
}
fn ensureAssociatedIndex(g: Generator&) {
    if g.s.assoc_indexed { return; }
    g.s.assoc_indexed = true;
    g.s.assoc_unit_heads.clear();
    g.s.assoc_global_heads.clear();
    // Pass 1: build the global index and detect keys that are private or have
    // unit-dependent targets. Uniform public keys resolve straight from the
    // global table without duplicating ~100k per-unit entries.
    var conflict_keys = U64Map {};
    for u_idx in 0..g.units.len {
        let catalog .= g.units[u_idx];
        let cu = catalog.unit;
        for method in catalog.associated {
            var target = method.target;
            if target.unit == 0 { target.unit = cu; }
            if !hasUnit(g, target.unit) { continue; }
            let defining .= unitModule(g, target.unit);
            let def_bind = defining.binding(target.binding);
            let is_private = def_bind.private;
            let resolved = if def_bind.kind == iface::Kind.external {
                resolve(g, catalog, target)
            } else {
                target
            };
            let id_u = method.identity.unit;
            let id_d = method.identity.decl;
            let def_u = defining.unit;
            if method.member != 0 {
                let fid, ok = g.types.fieldNameOf(catalog, method.member, true);
                let mkp = if ok { fid } else { 0x40000000 | method.member };
                recordAssocGlobal(g, conflict_keys, cu, id_u, id_d, mkp, true, def_u, is_private, resolved);
            }
            if method.operator != types::Operator.none || method.member == 0 {
                let okp = 0x80000000 | operatorCode(method.operator);
                recordAssocGlobal(g, conflict_keys, cu, id_u, id_d, okp, false, def_u, is_private, resolved);
            }
        }
    }
    // Pass 2: populate per-unit entries only for keys that actually need
    // caller/owner precedence or visibility filtering.
    if conflict_keys.count != 0 {
        for u_idx in 0..g.units.len {
            let catalog .= g.units[u_idx];
            let cu = catalog.unit;
            for method in catalog.associated {
                let id_u = method.identity.unit;
                let id_d = method.identity.decl;
                var mkp: u32 = 0;
                var need_m = false;
                if method.member != 0 {
                    let fid, ok = g.types.fieldNameOf(catalog, method.member, true);
                    mkp = if ok { fid } else { 0x40000000 | method.member };
                    need_m = conflict_keys.contains(assocGlobalKey(id_u, id_d, mkp));
                }
                var okp: u32 = 0;
                var need_o = false;
                if method.operator != types::Operator.none || method.member == 0 {
                    okp = 0x80000000 | operatorCode(method.operator);
                    need_o = conflict_keys.contains(assocGlobalKey(id_u, id_d, okp));
                }
                if !need_m && !need_o { continue; }
                var target = method.target;
                if target.unit == 0 { target.unit = cu; }
                if !hasUnit(g, target.unit) { continue; }
                let defining .= unitModule(g, target.unit);
                let def_bind = defining.binding(target.binding);
                let is_private = def_bind.private;
                let resolved = if def_bind.kind == iface::Kind.external {
                    resolve(g, catalog, target)
                } else {
                    target
                };
                let def_u = defining.unit;
                if need_m { insertAssocUnit(g, cu, id_u, id_d, mkp, true, def_u, is_private, resolved); }
                if need_o { insertAssocUnit(g, cu, id_u, id_d, okp, false, def_u, is_private, resolved); }
            }
        }
    }
}
inline fn lookupAssocUnit(g: const Generator&, caller_unit: u32, catalog_unit: u32, id_u: u32, id_d: u32, kp: u32, require_member: bool) -> BindingRef, bool {
    var at, has = g.s.assoc_unit_heads.get(assocUnitKey(catalog_unit, id_u, id_d, kp));
    if !has { return BindingRef { 0, 0 }, false; }
    while at != 0 {
        let entry = g.s.assoc_unit_entries[at - 1];
        if entry.catalog_unit == catalog_unit && entry.identity_unit == id_u && entry.identity_decl == id_d && entry.key_part == kp {
            if (!require_member || entry.has_member) && (!entry.is_private || entry.defining_unit == caller_unit) {
                return entry.target, true;
            }
        }
        at = entry.next;
    }
    return BindingRef { 0, 0 }, false;
}
inline fn lookupAssocGlobal(g: const Generator&, caller_unit: u32, id_u: u32, id_d: u32, kp: u32, require_member: bool) -> BindingRef, bool {
    var at, has = g.s.assoc_global_heads.get(assocGlobalKey(id_u, id_d, kp));
    if !has { return BindingRef { 0, 0 }, false; }
    while at != 0 {
        let entry = g.s.assoc_global_entries[at - 1];
        if entry.identity_unit == id_u && entry.identity_decl == id_d && entry.key_part == kp {
            if (!require_member || entry.has_member) && (!entry.is_private || entry.defining_unit == caller_unit) {
                return entry.target, true;
            }
        }
        at = entry.next;
    }
    return BindingRef { 0, 0 }, false;
}
fn findDispatchTarget(g: Generator&, m: const Module&, identity: NominalIdentity, member: u32, operator: Operator) -> BindingRef, bool {
    if !g.s.assoc_indexed {
        assert(!g.s.parallel_readonly);
        ensureAssociatedIndex(g);
    }
    var kp: u32 = 0;
    if member != 0 {
        let fid, ok = g.types.fieldNameOf(m, member, false);
        kp = if ok { fid } else { 0x40000000 | member };
    } else {
        kp = 0x80000000 | operatorCode(operator);
    }
    let id_u = identity.unit;
    let id_d = identity.decl;
    if g.s.assoc_unit_heads.count != 0 {
        let t0, ok0 = lookupAssocUnit(g, m.unit, m.unit, id_u, id_d, kp, false);
        if ok0 { return t0, true; }
        var owner_unit = m.unit;
        if id_u != 0 && id_u != 0xffffffff && hasUnit(g, id_u) { owner_unit = id_u; }
        if owner_unit != m.unit {
            let t1, ok1 = lookupAssocUnit(g, m.unit, owner_unit, id_u, id_d, kp, false);
            if ok1 { return t1, true; }
        }
    }
    let target, ok = lookupAssocGlobal(g, m.unit, id_u, id_d, kp, false);
    if !ok && member != 0 {
        let name = m.fieldSpelling(member);
        if name.present && (name.value == "drive_steps" || name.value == "stream_from") {
            // Look up declared members only. Defaults must never supply
            // the evidence for one another.
            let _, cursor = findNamedDispatchTarget(g, m, identity, "iter");
            if !cursor {
                if name.value == "drive_steps" {
                    let _, seekable = findNamedDispatchTarget(g, m, identity, "stream_from");
                    let suffix, has_suffix = g.types.findName("drive_suffix");
                    if !has_suffix || !seekable { return target, false; }
                    kp = suffix;
                } else {
                    let _, driver = findNamedDispatchTarget(g, m, identity, "drive_steps");
                    if !driver { return target, false; }
                }
            }
            return lookupAssocGlobal(g, m.unit, 0, types::iterable_receiver, kp, false);
        }
    }
    return target, ok;
}
fn reverseOpMethodName(op: core::Op) -> const u8[:] {
    match op {
        add => { return "radd"; },
        sub => { return "rsub"; },
        mul => { return "rmul"; },
        div => { return "rdiv"; },
        rem => { return "rrem"; },
        _ => { return ""; },
    }
}
fn findReverseDispatchTarget(g: Generator&, m: const Module&, identity: NominalIdentity, op: core::Op) -> BindingRef, bool {
    return findNamedDispatchTarget(g, m, identity, reverseOpMethodName(op));
}
fn findNamedDispatchTarget(g: Generator&, m: const Module&, identity: NominalIdentity, rname: const u8[:]) -> BindingRef, bool {
    if rname.len == 0 { return BindingRef { 0, 0 }, false; }
    if !g.s.assoc_indexed {
        assert(!g.s.parallel_readonly);
        ensureAssociatedIndex(g);
    }
    let want_id, known = g.types.findName(rname);
    if !known { return BindingRef { 0, 0 }, false; }
    let id_u = identity.unit;
    let id_d = identity.decl;
    if g.s.assoc_unit_heads.count != 0 {
        let t0, ok0 = lookupAssocUnit(g, m.unit, m.unit, id_u, id_d, want_id, true);
        if ok0 { return t0, true; }
        var owner_unit = m.unit;
        if id_u != 0 && id_u != 0xffffffff && hasUnit(g, id_u) { owner_unit = id_u; }
        if owner_unit != m.unit {
            let t1, ok1 = lookupAssocUnit(g, m.unit, owner_unit, id_u, id_d, want_id, true);
            if ok1 { return t1, true; }
        }
    }
    return lookupAssocGlobal(g, m.unit, id_u, id_d, want_id, true);
}

// `(env, parameter words) -> result words`, the call_indirect type of every
// closure of type `parameter -> result`.
fn closureSignature(g: Generator&, parameter: Ty, result: Ty) -> u32, Error {
    if !g.s.parallel_readonly { g.module.needs_table = true; }
    let parameter_words, error = g.types.layout(parameter);
    if error != Error.none { return 0, error; }
    let result_words, error = g.types.layout(result);
    if error != Error.none { return 0, error; }
    if parameter_words.len < 32 {
        var small: ValType[32] = [0; 32];
        small[0] = wasm::VT_i32;
        for w, i in parameter_words { small[i + 1] = w; }
        if g.s.parallel_readonly { return recordParallelSig(g, small[..parameter_words.len + 1], result_words), Error.none; }
        return g.module.signature(small[..parameter_words.len + 1], result_words), Error.none;
    }
    var words: ValType[>..<] = [];
    words.push(wasm::VT_i32);
    words.append(parameter_words);
    if g.s.parallel_readonly { return recordParallelSig(g, words[..], result_words), Error.none; }
    return g.module.signature(words[..], result_words), Error.none;
}
// Inlining can put two instantiations of a generic lambda under the
// same parent with identical arrows but different captured layouts.
fn sameCaptures(g: const Generator&, a: Tys, b: Tys) -> bool {
    if a.len != b.len { return false; }
    for i in 0..(a.len as i64) {
        if g.s.tys[a.start + i] != g.s.tys[b.start + i] { return false; }
    }
    return true;
}
fn find(g: Generator&, key: InstanceKey) -> u32, bool {
    assert(key.kind != InstanceKind.lambda);
    return findWithCaptures(g, key, Tys {});
}
fn findWithCaptures(g: Generator&, key: InstanceKey, captures: Tys) -> u32, bool {
    let head, known = g.s.instance_index.get(hashKey(key));
    var at = head;
    while at != 0 {
        let entry = g.s.index_nodes[at - 1];
        if sameKey(entry.key, key) {
            if g.s.parallel_readonly && (entry.value as i64) >= par_base_insts {
                let ep = par_inst_epoch[(entry.value as i64) - par_base_insts];
                if ep != 0xffffffff && ep != par_job_epoch {
                    at = entry.next;
                    continue;
                }
            }
            if key.kind == InstanceKind.lambda && !sameCaptures(g, captures, g.s.instances[entry.value].captures) {
                at = entry.next;
                continue;
            }
            recordDep(g, entry.value);
            return entry.value, true;
        }
        at = entry.next;
    }
    return 0, false;
}
// Record `key -> id` in instance_index.
fn indexPut(g: Generator&, key: InstanceKey, id: u32) {
    let hashed = hashKey(key);
    let head, known = g.s.instance_index.get(hashed);
    var at = head;
    while at != 0 {
        let entry = g.s.index_nodes[at - 1];
        if sameKey(entry.key, key) && (key.kind != InstanceKind.lambda ||
            sameCaptures(g, g.s.instances[entry.value].captures, g.s.instances[id].captures)) {
            g.s.index_nodes[at - 1].value = id;
            return;
        }
        at = g.s.index_nodes[at - 1].next;
    }
    g.s.index_nodes.push(IndexNode { key, id, head });
    g.s.instance_index.put(hashed, g.s.index_nodes.len as u32);
}
fn unitsHaveFork(units: const Module[:]) -> bool {
    for m in units {
        for node in m.nodes {
            if node.tag == core::Tag.fork_ { return true; }
        }
    }
    return false;
}
fn unitsHaveAborts(units: const Module[:]) -> bool {
    for m in units {
        for node in m.nodes {
            if node.tag==core::Tag.panic && node.c==core::abort_transfer {return true;}
        }
    }
    return false;
}
fn unitsHavePersistentState(units: const Module[:]) -> bool {
    for m in units {
        if m.kernels.len != 0 || m.processes.len != 0 { return true; }
    }
    return false;
}
fn unitsHaveProviders(units: const Module[:]) -> bool {
    for unit in units {
        for node in unit.nodes {
            if node.tag == core::Tag.effect_provider || node.tag == core::Tag.state_provider { return true; }
        }
    }
    return false;
}
fn runtime_(g: Generator&) -> const Runtime& {
    if !g.s.has_rt {
        if g.s.parallel_readonly { g.s.parallel_aborted = true; return g.s.rt; }
        var hf = g.s.rt_has_fork;
        var hp = g.s.rt_has_persistent;
        if !g.s.rt_flags_known {
            hf = unitsHaveFork(g.units);
            hp = unitsHavePersistentState(g.units);
        }
        let budgets = rt::Budgets {
            stack: wasm::stackBudget(),
            heap: wasm::heapBudget(),
            transport: wasm::transportBudget(),
            ..
        };
        g.s.rt = rt::emitWithOptions(g.module, budgets, hf, hp, g.s.par_dispatch_import, g.s.rt_has_answers);
        if unitsHaveAborts(g.units) {
            g.s.rt.abort_pending=wasm::addGlobal(g.module,wasm::VT_i32,true,0);
        }
        if unitsHaveProviders(g.units) { rt::declareEffectOpen(g.module, g.s.rt); }
        g.s.has_rt = true;
    }
    return g.s.rt;
}
// Whether the flat contents of `ty` refer to scope memory: an owner, view or
// closure, inline or nested. Boxing is ignored, since a stored or slot-held
// value is copied flat.
recursive fn contentsHoldMemory(g: Generator&, ty: Ty) -> bool, Error {
    if (ty as i64) < g.s.contents_memory.len {
        let hit = g.s.contents_memory[ty];
        if hit != 0 { return hit == 2, Error.none; }
    } else {
        growZerosU8(g.s.contents_memory, g.types.nodes.len - g.s.contents_memory.len);
    }
    // A recursive type's flat form (or an outlined sum's variant) holds a pointer into scope memory.
    let is_recursive, recursive_error = g.types.isRecursive(ty);
    if recursive_error == Error.none && is_recursive { return true, Error.none; }
    let has_out, out_error = g.types.hasOutlinedVariants(ty);
    if out_error == Error.none && has_out { return true, Error.none; }
    let n = g.types.node(ty);
    var result = false;
    match n.tag {
        unit, boolean, u32_, f32_, u8_, i32_, u64_, i64_, f64_, i8_, u16_, i16_, never, domain => {},
        function, provider, array, packed, seq, ref, view, link, cell => { result = true; },
        state_provider => {
            let held, error = contentsHoldMemory(g, g.types.words[n.a + 2]);
            if error != Error.none { return false, error; }
            result = held;
        },
        tuple => {
            for at in 0..(n.b as i64) {
                let held, error = contentsHoldMemory(g, g.types.words[n.a + at]);
                if error != Error.none { return false, error; }
                if held { result = true; break; }
            }
        },
        record => {
            for index in 0..(n.b as i64) {
                let held, error = contentsHoldMemory(g, g.types.recordField(ty, index).ty);
                if error != Error.none { return false, error; }
                if held { result = true; break; }
            }
        },
        nominal => {
            g.s.contents_memory[ty] = 1; // recursion guard
            let cases, error = g.types.variants(ty);
            if error != Error.none { return false, error; }
            for at in 0..(cases.len as i64) {
                let held, error = contentsHoldMemory(g, g.types.variant_payloads[cases.payloads + at]);
                if error != Error.none { return false, error; }
                if held { result = true; break; }
            }
        },
    }
    if result { g.s.contents_memory[ty] = 2; } else { g.s.contents_memory[ty] = 1; }
    return result, Error.none;
}
// Whether a value of `ty` can refer to scope-allocated memory.
recursive fn holdsMemory(g: Generator&, ty: Ty) -> bool, Error {
    if (ty as i64) < g.s.holds_memory.len {
        let hit = g.s.holds_memory[ty];
        if hit != 0 { return hit == 2, Error.none; }
    } else {
        growZerosU8(g.s.holds_memory, g.types.nodes.len - g.s.holds_memory.len);
    }
    // A boxed value is a pointer into scope memory.
    let is_boxed, boxed_error = g.types.boxed(ty);
    if boxed_error == Error.none && is_boxed {
        g.s.holds_memory[ty] = 2;
        return true, Error.none;
    }
    let n = g.types.node(ty);
    var result = false;
    match n.tag {
        unit, boolean, u32_, f32_, u8_, i32_, u64_, i64_, f64_, i8_, u16_, i16_, never, domain => {},
        function, provider, array, packed, seq, ref, view, link, cell => { result = true; },
        state_provider => {
            let held, error = holdsMemory(g, g.types.words[n.a + 2]);
            if error != Error.none { return false, error; }
            result = held;
        },
        tuple => {
            for at in 0..(n.b as i64) {
                let held, error = holdsMemory(g, g.types.words[n.a + at]);
                if error != Error.none { return false, error; }
                if held { result = true; break; }
            }
        },
        record => {
            for index in 0..(n.b as i64) {
                let held, error = holdsMemory(g, g.types.recordField(ty, index).ty);
                if error != Error.none { return false, error; }
                if held { result = true; break; }
            }
        },
        nominal => {
            g.s.holds_memory[ty] = 1; // recursion guard
            let cases, error = g.types.variants(ty);
            if error != Error.none { return false, error; }
            for at in 0..(cases.len as i64) {
                let held, error = holdsMemory(g, g.types.variant_payloads[cases.payloads + at]);
                if error != Error.none { return false, error; }
                if held { result = true; break; }
            }
        },
    }
    if result { g.s.holds_memory[ty] = 2; } else { g.s.holds_memory[ty] = 1; }
    return result, Error.none;
}

fn signatureOf(g: Generator&, parameters: const Ty[:], result: Ty) -> u32, Error {
    var small: ValType[32] = [0; 32];
    var small_len: i64 = 0;
    var overflow = false;
    var words: ValType[>..<] = [];
    for parameter in parameters {
        let layout, error = g.types.layout(parameter);
        if error != Error.none { return 0, error; }
        if !overflow && small_len + layout.len <= 32 {
            for w in layout { small[small_len] = w; small_len += 1; }
        } else {
            if !overflow { words.append(small[..small_len]); overflow = true; }
            words.append(layout);
        }
    }
    let result_words, error = g.types.layout(result);
    if error != Error.none { return 0, error; }
    if !overflow { return g.module.signature(small[..small_len], result_words), Error.none; }
    return g.module.signature(words[..], result_words), Error.none;
}

// What an installation supplies for an operation. `slot` and `environment` are locals.
struct ProviderEntry {
    operation: Ty = 0,
    slot: u32 = 0,
    environment: u32 = 0,
    // Source Wasm local holding the runtime environment address in the current
    // function when known (e.g. a shared handler cell); defaults to `environment`.
    env_origin: u32 = 0,
    // The adapters of a `Sys` handler, only if `std/sys_wire` is loaded.
    enc_slot: u32 = 0,
    dec_slot: u32 = 0,
    // The instance of the closure if it is known.
    target: u32 = 0,
}
struct OperationProvider { operation: u32 = 0, instance: u32 = 0 }
// Where an operation is: `effect` in the table of providers, and `index` in the
// frame there, which has `count` entries.
struct OperationSlot { effect: u32 = 0, index: u32 = 0, count: u32 = 1 }
// A larger effect takes several places, so that its frames stay small.
let max_frame_entries: u32 = 256;
fn operationNumber(slot: OperationSlot) -> u32 { return slot.effect * max_frame_entries + slot.index; }
fn numberedOperation(number: u32) -> OperationSlot {
    return OperationSlot { effect: number / max_frame_entries, index: number % max_frame_entries };
}
fn operationSlot(g: Generator&, operation: Ty) -> OperationSlot {
    let identity = g.types.nominalIdentity(operation);
    var first = identity.decl;
    var count: u32 = 1;
    if g.hasUnit(identity.unit) {
        for entry in g.units[identity.unit - 1].operation_names {
            if entry.identity != identity { continue; }
            first = entry.family_first;
            count = entry.family_len;
            break;
        }
    }
    var index = identity.decl - first;
    let skipped = index - index % max_frame_entries;
    first += skipped;
    index -= skipped;
    count = min(count - skipped, max_frame_entries);
    var leader = operation;
    if index != 0 {
        let arguments = g.types.nominalArguments(operation);
        let start = g.s.words.len;
        g.s.words.push(identity.unit);
        g.s.words.push(first);
        for argument in arguments { g.s.words.push(argument); }
        let made, error = g.types.intern(wasmty::Tag.nominal, g.s.words[start..]);
        assert(error == Error.none);
        leader = made;
    }
    let id = effectId(g, leader);
    return OperationSlot { effect: if id == 0 { 0 } else { id - 1 }, index: index, count: count };
}
// Notes the closure that a frame gets for an operation. `finishOperations` needs all of them.
fn recordProvider(g: Generator&, operation: u32, instance: u32) {
    if g.s.parallel_readonly {
        parallelStage(g, PAR_EV_PROVIDER, key64(operation, workerInstanceRef(instance)));
        return;
    }
    if !g.s.operation_provider_set.put(key64(operation, instance), 1) { return; }
    g.s.operation_providers.push(OperationProvider { operation, instance });
}
fn recordEffectEnv(g: Generator&, effect: u32, uniform: bool) {
    if g.s.parallel_readonly {
        parallelStage(g, PAR_EV_EFFECT_ENV, key64(effect, if uniform { 1 } else { 0 }));
        return;
    }
    let idx = effect as i64;
    while g.s.effect_env_kind.len <= idx { g.s.effect_env_kind.push(0); }
    if !uniform { g.s.effect_env_kind[idx] = 2; }
    else if g.s.effect_env_kind[idx] == 0 { g.s.effect_env_kind[idx] = 1; }
}
// The place of the effect whose first operation is `operation` in the table of providers, from 1 on.
fn effectId(g: Generator&, operation: Ty) -> u32 {
    let found, present = g.s.effect_ids.get(operation);
    if present { return found; }
    if g.s.parallel_readonly { abortParallel(g, 7); return 0; }
    // The table of providers has its size already.
    if g.s.replaying { g.s.dep_match = false; }
    let id = g.s.effect_ids.count + 1;
    g.s.effect_ids.put(operation, id);
    recordParentAux(1, operation, id);
    return id;
}
recursive fn propagateObligations(g: Generator&, m: const Module&, obligations: const types::List[:], mark: i64, depth: i64) {
    var total_obs: i64 = 0;
    for span in obligations { total_obs += span.len as i64; }
    if total_obs == 0 { return; }
    let s .= g.s;
    var done: u64[2] = [0, 0];
    var grew = true;
    while grew {
        grew = false;
        for span, si in obligations {
            for at in 0..(span.len as i64) {
                if si < 2 && at < 64 && ((done[si] >> (at as u64)) & 1) != 0 { continue; }
                let goal = m.obligations[span.start + at];
                // Exactly what solveObligations can derive: a field,
                // element, update, type equality, or shared callee use of a
                // reachable receiver.
                if goal.kind == types::ObligationKind.type_eq {
                    let has_l = within(g, m, goal.ty, mark);
                    let has_r = within(g, m, goal.other, mark);
                    if !has_l && !has_r { continue; }
                    let before = s.scratch.len;
                    if has_l { mentions(g, m, goal.other, mark, 0); }
                    if has_r { mentions(g, m, goal.ty, mark, 0); }
                    if s.scratch.len != before { grew = true; }
                    if si < 2 && at < 64 { done[si] |= ((1 as u64) << (at as u64)); }
                    continue;
                }
                if goal.kind == types::ObligationKind.callee_use {
                    if depth >= 16 { continue; }
                    let decl = goal.identity.decl;
                    if decl == 0 || decl >= m.bindings.len { if si < 2 && at < 64 { done[si] |= ((1 as u64) << (at as u64)); } continue; }
                    let pn = m.types.node(goal.ty);
                    if pn.tag != types::Tag.product { if si < 2 && at < 64 { done[si] |= ((1 as u64) << (at as u64)); } continue; }
                    let cb = m.binding(decl);
                    var arg_ids: u32[64] = [0; 64];
                    var pvar_ids: u32[64] = [0; 64];
                    var count_p: i64 = 0;
                    {
                        let args = m.types.list(types::List { pn.a, pn.b });
                        let pvars = m.types.list(cb.public_variables);
                        count_p = args.len;
                        if pvars.len < count_p { count_p = pvars.len; }
                        if count_p > 64 { count_p = 64; }
                        for pi in 0..count_p {
                            arg_ids[pi] = args[pi];
                            pvar_ids[pi] = pvars[pi];
                        }
                    }
                    if count_p == 0 { if si < 2 && at < 64 { done[si] |= ((1 as u64) << (at as u64)); } continue; }
                    var known: bool[64] = [false; 64];
                    var any_known = false;
                    for pi in 0..count_p {
                        let k = within(g, m, arg_ids[pi], mark);
                        known[pi] = k;
                        if k { any_known = true; }
                    }
                    if !any_known { continue; }
                    let cmark = s.scratch.len;
                    for pi in 0..count_p {
                        if known[pi] { mentions(g, m, pvar_ids[pi], cmark, 0); }
                    }
                    var cobs: types::List[2] = [cb.scheme.obligations, types::List {}];
                    let cbody .= m.body(decl);
                    if cbody && (cbody.scheme.obligations.start != cb.scheme.obligations.start || cbody.scheme.obligations.len != cb.scheme.obligations.len) {
                        cobs[1] = cbody.scheme.obligations;
                    }
                    propagateObligations(g, m, cobs[..], cmark, depth + 1);
                    var reached: bool[64] = [false; 64];
                    var all_reached = true;
                    for pi in 0..count_p {
                        let r = within(g, m, pvar_ids[pi], cmark);
                        reached[pi] = r;
                        if !r { all_reached = false; }
                    }
                    s.scratch.resize(cmark);
                    let before = s.scratch.len;
                    for pi in 0..count_p {
                        if reached[pi] { mentions(g, m, arg_ids[pi], mark, 0); }
                    }
                    if s.scratch.len != before { grew = true; }
                    if all_reached && si < 2 && at < 64 { done[si] |= ((1 as u64) << (at as u64)); }
                    continue;
                }
                if goal.result == 0 || (goal.kind != types::ObligationKind.field && goal.kind != types::ObligationKind.writable_field && goal.kind != types::ObligationKind.collection && goal.kind != types::ObligationKind.update) {
                    if si < 2 && at < 64 { done[si] |= ((1 as u64) << (at as u64)); }
                    continue;
                }
                if !within(g, m, goal.ty, mark) { continue; }
                let before = s.scratch.len;
                mentions(g, m, goal.result, mark, 0);
                mentions(g, m, goal.other, mark, 0);
                mentions(g, m, goal.signature, mark, 0);
                if s.scratch.len != before { grew = true; }
                if si < 2 && at < 64 { done[si] |= ((1 as u64) << (at as u64)); }
            }
        }
    }
}
// Whether a scheme of `m` quantifies variable `ty`. A variable none
// quantifies is one the checker left ambiguous: no use fixes it.
// Only variables an instance key can reach count: ones the binding's type
// mentions, or obligations on reachable variables determine. A scheme may
// also quantify variables its body alone leaves open.
fn isQuantified(g: Generator&, m: const Module&, ty: TId) -> bool {
    let uid = (m.unit - 1) as i64;
    while g.s.quantified_base.len < g.units.len { g.s.quantified_base.push(0xffffffff); }
    var base = g.s.quantified_base[uid];
    if base == 0xffffffff {
        base = g.s.quantified_vals.len as u32;
        g.s.quantified_base[uid] = base;
        growZerosU8(g.s.quantified_vals, m.types.nodes.len);
        let s .= g.s;
        let mark = s.scratch.len;
        for index in 0..m.bindings.len {
            let binding = m.bindings[index];
            let body .= m.body(index as u32);
            if binding.scheme.variables.len == 0 && (!body || body.scheme.variables.len == 0) { continue; }
            s.scratch.resize(mark);
            mentions(g, m, binding.ty, mark, 0);
            var obligations: types::List[2] = [binding.scheme.obligations, types::List {}];
            if body && (body.scheme.obligations.start != binding.scheme.obligations.start || body.scheme.obligations.len != binding.scheme.obligations.len) {
                obligations[1] = body.scheme.obligations;
            }
            // Obligations on reachable receivers reach their results.
            propagateObligations(g, m, obligations[..], mark, 0);
            var schemes: types::List[2] = [binding.scheme.variables, types::List {}];
            if body && (body.scheme.variables.start != binding.scheme.variables.start || body.scheme.variables.len != binding.scheme.variables.len) {
                schemes[1] = body.scheme.variables;
            }
            for span in schemes {
                for variable in m.types.list(span) {
                    if inScratch(g, mark, s.scratch.len, variable) { g.s.quantified_vals[(base as i64) + (variable as i64)] = 1; }
                }
            }
        }
        s.scratch.resize(mark);
    }
    return g.s.quantified_vals[(base as i64) + (ty as i64)] != 0;
}
fn inScratch(g: const Generator&, from: i64, to: i64, value: u32) -> bool {
    for at in from..to { if g.s.scratch[at] == value { return true; } }
    return false;
}
// Adds the variables of `ty` to the set that starts at `from` on the scratch
// stack and ends at its top.
recursive fn mentions(g: Generator&, m: const Module&, ty: TId, from: i64, depth: i64) {
    if ty <= types::never || depth > 64 { return; }
    if g.types.isNoVars(m.unit, ty) { return; }
    let n = m.types.node(ty);
    match n.tag {
        variable, bound => { if !inScratch(g, from, g.s.scratch.len, ty) { g.s.scratch.push(ty); } },
        usage, forall, array => { mentions(g, m, n.a, from, depth + 1); },
        function => {
            mentions(g, m, n.a, from, depth + 1);
            mentions(g, m, n.b, from, depth + 1);
        },
        product => { for child in m.types.list(types::List { n.a, n.b }) { mentions(g, m, child, from, depth + 1); } },
        record => { for index in 0..(n.b as i64) { mentions(g, m, m.types.recordField(n, index).ty, from, depth + 1); } },
        nominal => { for argument in m.types.nominalArguments(n) { mentions(g, m, argument, from, depth + 1); } },
        _ => {},
    }
}
// Whether every variable of `ty` is in the set at `reach` on the scratch
// stack (the set ends where this call's own set begins).
fn within(g: Generator&, m: const Module&, ty: TId, reach: i64) -> bool {
    if ty <= types::never || g.types.isNoVars(m.unit, ty) { return true; }
    let s .= g.s;
    let found = s.scratch.len;
    mentions(g, m, ty, found, 0);
    var all = true;
    for at in found..s.scratch.len { if !inScratch(g, reach, found, s.scratch[at]) { all = false; break; } }
    s.scratch.resize(found);
    return all;
}

// --- Instances ----------------------------------------------------------

// The instance of a named function at concrete function type `ty`.
recursive fn named(g: Generator&, target: BindingRef, ty: Ty, site: const Module&, site_id: u32) -> u32, Error { return namedWith(g, target, ty, false, site, site_id, 0); }
// `named`, where `unused_holes` says every hole of `ty` is unused.
recursive fn namedWith(g: Generator&, target: BindingRef, ty: Ty, unused_holes: bool, site: const Module&, site_id: u32, evidence_context: u32) -> u32, Error {
    return namedWithSpec(g, target, ty, 0, unused_holes, site, site_id, evidence_context);
}
fn sameEnv(types: const wasmty::Types&, a: u32, b: u32) -> bool {
    var ca = a;
    var cb = b;
    while ca != cb {
        if ca == 0 || cb == 0 { return false; }
        let na = types.env_nodes[ca];
        let nb = types.env_nodes[cb];
        if na.unit != nb.unit || na.ty != nb.ty || na.value != nb.value { return false; }
        ca = na.next;
        cb = nb.next;
    }
    return true;
}
fn sameCallSpec(types: const wasmty::Types&, a: CallSpec, b: CallSpec) -> bool {
    if a.threaded != b.threaded || a.len != b.len || a.constants_len != b.constants_len ||
        a.const_recs_len != b.const_recs_len ||
        a.host_ro_mask != b.host_ro_mask || a.guest_view_mask != b.guest_view_mask ||
        a.effect_vars_len != b.effect_vars_len || a.handlers_len != b.handlers_len {
        return false;
    }
    for i in 0..(a.const_recs_len as i64) {
        let ra = a.const_recs[i];
        let rb = b.const_recs[i];
        if ra.param_idx != rb.param_idx || ra.unit != rb.unit || ra.binding != rb.binding { return false; }
    }
    for i in 0..a.handlers_len {
        if a.handlers[i] != b.handlers[i] { return false; }
    }
    for i in 0..(a.effect_vars_len as i64) {
        if a.effect_var_ids[i] != b.effect_var_ids[i] || a.effect_var_tys[i] != b.effect_var_tys[i] {
            return false;
        }
    }
    for i in 0..(a.constants_len as i64) {
        let ca = a.constants[i];
        let cb = b.constants[i];
        if ca.param_idx != cb.param_idx || ca.value != cb.value { return false; }
    }
    for i in 0..(a.len as i64) {
        let sa = a.slots[i];
        let sb = b.slots[i];
        if sa.param_idx != sb.param_idx || sa.word_off != sb.word_off ||
            sa.kind != sb.kind || sa.cap_count != sb.cap_count ||
            sa.unit != sb.unit || sa.id != sb.id ||
            sa.full_ty != sb.full_ty || !sameEnv(types, sa.lambda_env.head, sb.lambda_env.head) {
            return false;
        }
        for ci in 0..(sa.cap_count as i64) {
            if sa.cap_tys[ci] != sb.cap_tys[ci] || sa.cap_bindings[ci] != sb.cap_bindings[ci] {
                return false;
            }
        }
    }
    return true;
}
fn hashCallSpec(types: const wasmty::Types&, a: CallSpec) -> u64 {
    var h: u64 = 0xcbf29ce484222325;
    h = (h ^ (a.len as u64)) * 0x100000001b3;
    h = (h ^ (a.constants_len as u64)) * 0x100000001b3;
    h = (h ^ (a.const_recs_len as u64)) * 0x100000001b3;
    h = (h ^ (a.host_ro_mask as u64)) * 0x100000001b3;
    h = (h ^ (a.guest_view_mask as u64)) * 0x100000001b3;
    h = (h ^ (a.effect_vars_len as u64)) * 0x100000001b3;
    if a.threaded.unit != 0 {
        h = (h ^ key64(a.threaded.unit, a.threaded.arm)) * 0x100000001b3;
        h = (h ^ key64(a.threaded.state, a.threaded.payload)) * 0x100000001b3;
    }
    for i in 0..a.handlers_len {
        let target = a.handlers[i];
        h = (h ^ key64(target.operation, target.instance)) * 0x100000001b3;
    }
    for i in 0..(a.effect_vars_len as i64) {
        h = (h ^ (a.effect_var_ids[i] as u64)) * 0x100000001b3;
        h = (h ^ (a.effect_var_tys[i] as u64)) * 0x100000001b3;
    }
    for i in 0..(a.constants_len as i64) {
        let c = a.constants[i];
        h = (h ^ (c.param_idx as u64)) * 0x100000001b3;
        h = (h ^ c.value) * 0x100000001b3;
    }
    for i in 0..(a.const_recs_len as i64) {
        let cr = a.const_recs[i];
        h = (h ^ (cr.param_idx as u64)) * 0x100000001b3;
        h = (h ^ key64(cr.unit, cr.binding)) * 0x100000001b3;
    }
    for i in 0..(a.len as i64) {
        let s = a.slots[i];
        h = (h ^ ((s.param_idx as u64) | ((s.word_off as u64) << 8) | ((s.kind as u64) << 16) | ((s.cap_count as u64) << 24))) * 0x100000001b3;
        h = (h ^ (((s.unit as u64) << 32) | (s.id as u64))) * 0x100000001b3;
        h = (h ^ (s.full_ty as u64)) * 0x100000001b3;
        var cur_e = s.lambda_env.head;
        while cur_e != 0 {
            let en = types.env_nodes[cur_e];
            h = (h ^ (((en.unit as u64) << 32) | (en.ty as u64))) * 0x100000001b3;
            h = (h ^ (en.value as u64)) * 0x100000001b3;
            cur_e = en.next;
        }
        for ci in 0..(s.cap_count as i64) {
            h = (h ^ (((s.cap_tys[ci] as u64) << 32) | (s.cap_bindings[ci] as u64))) * 0x100000001b3;
        }
    }
    if h == 0 { h = 1; }
    return h;
}
fn findCallSpec(g: const Generator&, spec: CallSpec) -> u32 {
    let h = hashCallSpec(g.types, spec);
    var cur, found = g.s.call_spec_heads.get(h);
    if !found { return 0; }
    while cur != 0 {
        let idx = (cur - 1) as i64;
        if sameCallSpec(g.types, g.s.call_specs[idx], spec) { return cur; }
        cur = g.s.call_spec_next[idx];
    }
    return 0;
}
fn internCallSpec(g: Generator&, spec: CallSpec) -> u32 {
    let h = hashCallSpec(g.types, spec);
    var cur, found = g.s.call_spec_heads.get(h);
    let head = if found { cur } else { 0 as u32 };
    while cur != 0 {
        let idx = (cur - 1) as i64;
        if sameCallSpec(g.types, g.s.call_specs[idx], spec) { return cur; }
        cur = g.s.call_spec_next[idx];
    }
    g.s.call_specs.push(spec);
    g.s.call_spec_next.push(head);
    let id = g.s.call_specs.len as u32;
    g.s.call_spec_heads.put(h, id);
    return id;
}
// Only the coordinator consumes the per-function budget, in emission order.
// Workers send the limit selected at the call site alongside the proposed spec.
fn allocateCallSpec(g: Generator&, target: BindingRef, spec: CallSpec, limit: u8) -> u32, bool {
    let key = key64(target.unit, target.binding);
    let count, _ = g.s.call_spec_counts.get(key);
    if count < limit {
        let id = internCallSpec(g, spec);
        g.s.call_spec_counts.put(key, count + 1);
        if par_track_aux { par_parent_spec_targets.push(key); }
        noteSpecOutcome(target, spec, 2);
        return id, true;
    }
    noteSpecOutcome(target, spec, 1);
    if spec.effect_vars_len == 0 { return 0, false; }
    let effects = CallSpec {
        effect_vars_len: spec.effect_vars_len,
        effect_var_ids: spec.effect_var_ids,
        effect_var_tys: spec.effect_var_tys,
    };
    return internCallSpec(g, effects), false;
}
fn callSpecBudgetSpent(g: const Generator&, target: BindingRef, limit: u8) -> bool {
    let count, _ = g.s.call_spec_counts.get(key64(target.unit, target.binding));
    return count >= limit;
}
// Whether a worker should expect the coordinator to refuse `spec`: nothing is
// left, or the previous build of this process ended up without it.
fn expectRefusedSpec(g: const Generator&, target: BindingRef, spec: CallSpec, limit: u8) -> bool {
    if callSpecBudgetSpent(g, target, limit) { return true; }
    let outcome, known = last_spec_outcomes.get(outlineCallSpec(target, spec));
    return known && outcome == 1;
}
// Notes how a proposal ended: 1 refused, 2 taken, 3 both, for proposals that
// share an outline.
fn noteSpecOutcome(target: BindingRef, spec: CallSpec, outcome: u32) {
    let key = outlineCallSpec(target, spec);
    let before, _ = spec_outcomes.get(key);
    spec_outcomes.put(key, before | outcome);
}
// `spec` without its types, whose numbers differ between processes.
fn outlineCallSpec(target: BindingRef, spec: CallSpec) -> u64 {
    var h = key64(target.unit, target.binding) * 0x9e3779b97f4a7c15;
    for word in [spec.host_ro_mask, spec.guest_view_mask, spec.threaded.unit, spec.threaded.arm,
        (spec.len as u32) | ((spec.constants_len as u32) << 8) | ((spec.effect_vars_len as u32) << 16) | ((spec.handlers_len as u32) << 24)] {
        h = (h ^ (word as u64)) * 0x100000001b3;
    }
    for constant in spec.constants[..spec.constants_len] {
        h = (h ^ key64(constant.param_idx as u32, constant.value)) * 0x100000001b3;
    }
    for slot in spec.slots[..spec.len] {
        h = (h ^ key64(slot.unit, slot.id)) * 0x100000001b3;
        h = (h ^ ((slot.param_idx as u64) | ((slot.word_off as u64) << 8) | ((slot.kind as u64) << 16))) * 0x100000001b3;
    }
    return h;
}
fn appendSyncedCallSpec(g: Generator&, spec: CallSpec) {
    let h = hashCallSpec(g.types, spec);
    let cur, found = g.s.call_spec_heads.get(h);
    let head = if found { cur } else { 0 as u32 };
    g.s.call_specs.push(spec);
    g.s.call_spec_next.push(head);
    let id = g.s.call_specs.len as u32;
    g.s.call_spec_heads.put(h, id);
}
recursive fn namedWithParallelSpec(g: Generator&, target: BindingRef, ty: Ty, call_spec: CallSpec, limit: u8, unused_holes: bool, site: const Module&, site_id: u32, evidence_context: u32) -> u32, Error {
    let m .= unitModule(g, target.unit);
    let body .= m.body(target.binding);
    if !body { return 0, fail(g, site, site_id, "call target has no body"); }
    let binding = m.binding(target.binding);
    var env = Env {};
    g.types.match_(m, binding.ty, ty, env);
    for ei in 0..(call_spec.effect_vars_len as i64) {
        g.types.match_(m, call_spec.effect_var_ids[ei], call_spec.effect_var_tys[ei], env);
    }
    let solved = solveObligations(g, m, body.scheme.obligations, env);
    if solved != Error.none { return 0, solved; }
    let parameters = m.bodyParameters(body);
    let lowered = Tys { g.s.tys.len as u32, parameters.len as u32 };
    for parameter in parameters { g.s.tys.push(0); }
    for parameter, at in parameters {
        let parameter_ty, error = g.types.lower(m, parameter.ty, env);
        if error != Error.none { return 0, typeFailure(g, site, site_id); }
        g.s.tys[lowered.start + at] = parameter_ty;
    }
    let peeled, has_peeled = peeledResult(g, ty, parameters.len);
    var result, error = g.types.lower(m, m.typeOf(body.root), env);
    if error != Error.none {
        if !has_peeled {
            abortParallel(g, 8);
            return 0, Error.unsupported;
        }
        result = peeled;
    }
    if result == wasmty::never && has_peeled { result = peeled; }
    let base_key = InstanceKey { InstanceKind.named, target.unit, target.binding, ty, 0, evidence_context };
    return addParallelNamedSpec(g, base_key, call_spec, limit, env, lowered, result, unused_holes, site.unit), Error.none;
}
recursive fn namedWithSpec(g: Generator&, target: BindingRef, ty: Ty, spec_id: u32, unused_holes: bool, site: const Module&, site_id: u32, evidence_context: u32) -> u32, Error {
    let key = InstanceKey { InstanceKind.named, target.unit, target.binding, ty, spec_id, evidence_context };
    let found, present = find(g, key);
    if present { return found, Error.none; }
    let m .= unitModule(g, target.unit);
    let body .= m.body(target.binding);
    if !body { return 0, fail(g, site, site_id, "call target has no body"); }
    let binding = m.binding(target.binding);
    var env = Env {};
    g.types.match_(m, binding.ty, ty, env);
    if spec_id != 0 && ((spec_id - 1) as i64) < g.s.call_specs.len {
        let cspec = g.s.call_specs[(spec_id - 1) as i64];
        for ei in 0..(cspec.effect_vars_len as i64) {
            g.types.match_(m, cspec.effect_var_ids[ei], cspec.effect_var_tys[ei], env);
        }
    }
    let solved = solveObligations(g, m, body.scheme.obligations, env);
    if solved != Error.none { return 0, solved; }
    let parameters = m.bodyParameters(body);
    let lowered = Tys { g.s.tys.len as u32, parameters.len as u32 };
    for parameter in parameters { g.s.tys.push(0); }
    for parameter, at in parameters {
        let parameter_ty, error = g.types.lower(m, parameter.ty, env);
        if error != Error.none { return 0, typeFailure(g, site, site_id); }
        g.s.tys[lowered.start + at] = parameter_ty;
    }
    // A body such as `@panic` leaves its own type open or `never`; a complete
    // instance type still fixes the result.
    let peeled, has_peeled = peeledResult(g, ty, parameters.len);
    var result, error = g.types.lower(m, m.typeOf(body.root), env);
    if error != Error.none {
        // Otherwise the body determines its result type: emit it now.
        if !has_peeled {
            // Constant reads use the type requested at the reference. Only
            // the definition needs its inferred result, so the worker can
            // finish the caller before the coordinator emits the constant.
            if g.s.parallel_readonly && !body.is_function && parameters.len == 0 && spec_id == 0 {
                return requestConstant(g, key, env, unused_holes, site.unit, site_id), Error.none;
            }
            return inferResultWith(g, key, env, lowered, unused_holes, site, site_id);
        }
        result = peeled;
    }
    if result == wasmty::never && has_peeled { result = peeled; }
    if g.s.parallel_readonly {
        return addParallelNamed(g, key, env, lowered, result, unused_holes, site.unit), Error.none;
    }
    let id, error = addInstance(g, key, env, lowered, result, site, site_id);
    if error != Error.none { return 0, error; }
    g.s.instances[id].unused_holes = unused_holes;
    return id, Error.none;
}
// The result of `ty` after `count` parameters, when it has no holes.
fn peeledResult(g: const Generator&, ty: Ty, count: i64) -> Ty, bool {
    var result = ty;
    for step in 0..count {
        let n = g.types.node(result);
        if n.tag != wasmty::Tag.function { return 0, false; }
        result = n.b;
    }
    if g.types.concrete(result, 0) { return result, true; }
    return 0, false;
}
// An instance whose result type only its body determines: emitted
// immediately, with its signature fixed once the result is known.
fn inferResult(g: Generator&, key: InstanceKey, env: Env, parameters: Tys, site: const Module&, site_id: u32) -> u32, Error {
    return inferResultWith(g, key, env, parameters, false, site, site_id);
}
recursive fn inferResultWith(g: Generator&, key: InstanceKey, env: Env, parameters: Tys, unused_holes: bool, site: const Module&, site_id: u32) -> u32, Error {
    if g.s.parallel_readonly { abortParallel(g, 8); return 0, Error.unsupported; }
    let function = g.module.addFunction(g.module.signature([], []));
    let id = g.s.instances.len as u32;
    g.s.instances.push(Instance { key: key, env: env, function: function, parameters: parameters, result: wasmty::never, inferring: true, emitted: true, unused_holes: unused_holes, was_inferred: true });
    nameFunction(g, function, key);
    indexPut(g, key, id);
    recordDep(g, id);
    let emitted = squid_direct_function::emitInstance(g, id);
    if emitted != Error.none { return 0, emitted; }
    g.s.instances[id].inferring = false;
    let signature, error = signatureOf(g, tysOf(g, parameters), g.s.instances[id].result);
    if error != Error.none { return 0, typeFailure(g, site, site_id); }
    g.module.functions[function - g.module.imports.len].signature = signature;
    return id, Error.none;
}
fn addInstance(g: Generator&, key: InstanceKey, env: Env, parameters: Tys, result: Ty, site: const Module&, site_id: u32) -> u32, Error {
    return addInstanceWith(g, key, env, parameters, result, false, Tys {}, site, site_id);
}
fn addInstanceWith(g: Generator&, key: InstanceKey, env: Env, parameters: Tys, result: Ty, closure: bool, captures: Tys, site: const Module&, site_id: u32) -> u32, Error {
    if g.s.parallel_readonly { abortParallel(g, 9); return 0, Error.unsupported; }
    var signature: u32 = 0;
    if closure {
        if parameters.len != 1 { return 0, fail(g, site, site_id, "closures take one parameter"); }
        let made, error = closureSignature(g, g.s.tys[parameters.start], result);
        if error != Error.none { return 0, typeFailure(g, site, site_id); }
        signature = made;
    } else {
        // Keep the source type and arity for ordinary body lowering. The
        // physical signature also carries the state and optional abort word.
        var params = parameters;
        var output = result;
        if key.kind == InstanceKind.named && key.parent != 0 {
            let plan = g.s.call_specs[key.parent - 1].threaded;
            if plan.unit != 0 {
                let input = g.s.tys[parameters.start];
                params = saveTys(g, [input, plan.state]);
                let tuple, err = g.types.tuple([result, plan.state, plan.payload]);
                if err != Error.none { return 0, typeFailure(g, site, site_id); }
                output = tuple;
            }
        }
        let made, error = signatureOf(g, tysOf(g, params), output);
        if error != Error.none { return 0, typeFailure(g, site, site_id); }
        signature = made;
    }
    let function = g.module.addFunction(signature);
    let id = g.s.instances.len as u32;
    var slot: u32 = 0;
    if closure { slot = g.module.tableSlot(function); }
    g.s.instances.push(Instance { key: key, env: env, function: function, parameters: parameters, result: result, closure: closure, captures: captures, slot: slot, site: site.unit });
    nameFunction(g, function, key);
    indexPut(g, key, id);
    recordDep(g, id);
    g.s.queue.push(id);
    return id, Error.none;
}

var name_scratch: u8[>..<] = [];

// Names the function after its source binding, for the name section.
fn nameFunction(g: Generator&, function: u32, key: InstanceKey) {
    if !hasUnit(g, key.unit) { return; }
    let m .= unitModule(g, key.unit);
    if key.kind == InstanceKind.named && ast::isNoInlineHint(m.binding(key.id).capability_parameters.inline_hint) {
        g.module.functions[function - g.module.imports.len].separate = true;
    }
    if key.kind == InstanceKind.pool { g.module.functions[function - g.module.imports.len].is_constant = true; }
    let mark = name_scratch.len;
    name_scratch.append(kindName(key.kind));
    name_scratch.push('.');
    match key.kind {
        named, partial, pool => {
            let body .= m.body(key.id);
            if body { name_scratch.append(m.name(body.declaration_name)); } else { name_scratch.append("binding"); }
        },
        lambda => { name_scratch.append("lambda"); },
        primitive => { name_scratch.append("primitive"); },
        constructor => { name_scratch.append("constructor"); },
        host => { name_scratch.append("host"); },
        trap => { name_scratch.append("trap"); },
        operation => { name_scratch.append("operation"); },
        state_get => { name_scratch.append("state_get"); },
        state_set => { name_scratch.append("state_set"); },
    }
    name_scratch.push('#');
    putIntStack(name_scratch, function);
    wasm::setName(g.module, function, name_scratch[mark..]);
    name_scratch.resize(mark);
}
// The concrete type of `target` when applied to arguments of the types
// `arguments`: its parameter types fix its variables, obligations the
// dependent ones.
recursive fn calleeFromArguments(g: Generator&, target: BindingRef, arguments: Tys, site: const Module&, site_id: u32, evidence_context: u32) -> Ty, Error {
    var env = Env {};
    return inferCallee(g, target, arguments, site, site_id, evidence_context, env);
}
recursive fn inferCallee(g: Generator&, target: BindingRef, arguments: Tys, site: const Module&, site_id: u32, evidence_context: u32, env: Env&, defer_function_result: bool = false) -> Ty, Error {
    let m .= unitModule(g, target.unit);
    let binding = m.binding(target.binding);
    var arrow = binding.ty;
    for argument_at in 0..(arguments.len as i64) {
        let argument = g.s.tys[arguments.start + argument_at];
        var n = m.types.node(arrow);
        while n.tag == types::Tag.forall || n.tag == types::Tag.usage {
            arrow = n.a;
            n = m.types.node(arrow);
        }
        if n.tag != types::Tag.function { break; }
        g.types.match_(m, n.a, argument, env);
        arrow = n.b;
    }
    let body .= m.body(target.binding);
    if body {
        let solved = solveObligations(g, m, body.scheme.obligations, env);
        if solved != Error.none { return 0, solved; }
    }
    let solved = solveObligations(g, m, binding.scheme.obligations, env);
    if solved != Error.none { return 0, solved; }
    let ty, error = g.types.lower(m, binding.ty, env);
    if error == Error.none { return ty, Error.none; }
    // A receiver alone does not determine the accumulator of a
    // returned stream. A field constraint can use the known parts and
    // specialize the method when the consumer supplies the rest.
    if defer_function_result && m.types.node(arrow).tag == types::Tag.function { return 0, Error.unsupported; }
    // Only the body determines the result: key the instance by its parameter
    // types, infer the result, and alias the full type.
    if !body { return 0, typeFailure(g, site, site_id); }
    let parameters = m.bodyParameters(body);
    if !body.is_function || arguments.len < parameters.len { return 0, typeFailure(g, site, site_id); }
    let instance_id, error = namedByParameters(g, target, Tys { arguments.start, parameters.len as u32 }, site, site_id, evidence_context);
    if error != Error.none { return 0, error; }
    var full = g.s.instances[instance_id].result;
    var at = parameters.len;
    while at != 0 {
        at -= 1;
        let wrapped, error = g.types.function(g.s.tys[arguments.start + at], full);
        if error != Error.none { return 0, error; }
        full = wrapped;
    }
    indexPut(g, InstanceKey { InstanceKind.named, target.unit, target.binding, full, 0, evidence_context }, instance_id);
    return full, Error.none;
}
recursive fn namedByParameters(g: Generator&, target: BindingRef, arguments: Tys, site: const Module&, site_id: u32, evidence_context: u32) -> u32, Error {
    var marker = wasmty::never;
    var at = arguments.len as i64;
    while at != 0 {
        at -= 1;
        let wrapped, error = g.types.function(g.s.tys[arguments.start + at], marker);
        if error != Error.none { return 0, error; }
        marker = wrapped;
    }
    let key = InstanceKey { InstanceKind.named, target.unit, target.binding, marker, 0, evidence_context };
    let found, present = find(g, key);
    if present { return found, Error.none; }
    let m .= unitModule(g, target.unit);
    let body .= m.body(target.binding);
    assert(body);
    var env = Env {};
    let parameters = m.bodyParameters(body);
    let lowered = Tys { g.s.tys.len as u32, parameters.len as u32 };
    for parameter, index in parameters {
        let argument = g.s.tys[arguments.start + index];
        g.types.match_(m, parameter.ty, argument, env);
        g.s.tys.push(argument);
    }
    let solved = solveObligations(g, m, body.scheme.obligations, env);
    if solved != Error.none { return 0, solved; }
    let result, error = g.types.lower(m, m.typeOf(body.root), env);
    if error != Error.none { return inferResult(g, key, env, lowered, site, site_id); }
    return addInstance(g, key, env, lowered, result, site, site_id);
}

recursive fn solveObligationsPublic(g: Generator&, m: const Module&, goals_span: types::List, env: Env&) -> Error { return solveObligations(g, m, goals_span, env); }
// A lambda instance whose result type its body determines.
recursive fn inferClosure(g: Generator&, key: InstanceKey, env: Env, parameters: Tys, captures: Tys, site: const Module&, site_id: u32) -> u32, Error {
    if g.s.parallel_readonly { g.s.parallel_aborted = true; return 0, Error.unsupported; }
    let function = g.module.addFunction(g.module.signature([], []));
    let id = g.s.instances.len as u32;
    let slot = g.module.tableSlot(function);
    g.s.instances.push(Instance { key: key, env: env, function: function, parameters: parameters, result: wasmty::never, closure: true, captures: captures, slot: slot, inferring: true, emitted: true, was_inferred: true });
    nameFunction(g, function, key);
    indexPut(g, key, id);
    recordDep(g, id);
    let emitted = squid_direct_function::emitInstance(g, id);
    if emitted != Error.none { return 0, emitted; }
    g.s.instances[id].inferring = false;
    if parameters.len != 1 { return 0, fail(g, site, site_id, "closures take one parameter"); }
    let signature, error = closureSignature(g, g.s.tys[parameters.start], g.s.instances[id].result);
    if error != Error.none { return 0, typeFailure(g, site, site_id); }
    g.module.functions[function - g.module.imports.len].signature = signature;
    return id, Error.none;
}
// Dependent type variables (field and element results) follow from the
// receivers the instance's parameters already fixed.
// A curried method can determine some callback parameters from its
// receiver while the caller supplies the rest. Propagate those parts
// before requiring a concrete type for the entire partial application.
recursive fn matchMethodParts(g: Generator&, caller: const Module&, wanted: u32, env: Env&, owner: const Module&, supplied: u32, method_env: Env&, depth: i64) {
    if depth > 16 || wanted == 0 || supplied == 0 { return; }
    let input = owner.types.node(supplied);
    let output = caller.types.node(wanted);
    if input.tag == types::Tag.function && output.tag == types::Tag.function {
        matchMethodParts(g, caller, output.a, env, owner, input.a, method_env, depth + 1);
        matchMethodParts(g, caller, output.b, env, owner, input.b, method_env, depth + 1);
        return;
    }
    let known, err = g.types.lower(owner, supplied, method_env);
    if err == Error.none { g.types.match_(caller, wanted, known, env); }
}

// A selected method can determine a conversion's input. When that input
// is a producer the method's own obligations also fix its accumulator.
recursive fn matchSelectedInput(g: Generator&, m: const Module&, goal: core::Obligation, env: Env&,
    owner: const Module&, supplied: u32, partial: Env&, depth: u32) {
    let destination, err = g.types.lower(m, goal.result, env);
    if err != Error.none { return; }
    let identity, ok = receiverIdentity(g, destination);
    if !ok { return; }
    let target, found = dispatchTarget(g, m, identity, goal.name, Operator.none);
    if !found || !g.hasUnit(target.unit) { return; }
    let tm .= g.units[target.unit - 1];
    let selected = tm.binding(target.binding);
    let method = tm.types.node(selected.ty);
    if method.tag != types::Tag.function { return; }
    var use_env = Env {};
    g.types.match_(tm, method.b, destination, use_env);
    if owner.types.node(supplied).tag == types::Tag.function {
        matchFunctionUse(g, tm, selected.scheme.obligations, method.a, use_env, owner, supplied, partial, depth + 1);
    }
    matchMethodParts(g, owner, supplied, partial, tm, method.a, use_env, 0);
}

// A method may return a producer whose accumulator is chosen by its
// consumer. Match the actual function member in both directions. The
// producer fixes the item, and the consumer supplies the state.
recursive fn matchFunctionUse(g: Generator&, m: const Module&, span: types::List, source: u32, env: Env&,
    owner: const Module&, supplied: u32, partial: Env&, depth: u32 = 0) {
    if depth >= 32 { return; }
    for goal in m.obligations[span.start..span.start + span.len] {
        if goal.kind == types::ObligationKind.result_dispatch && goal.ty == source {
            matchSelectedInput(g, m, goal, env, owner, supplied, partial, depth);
            continue;
        }
        if goal.kind == types::ObligationKind.field && goal.ty == source && goal.result != 0 {
            let target, ok = dispatchTarget(g, m, function_receiver, goal.name, Operator.none);
            if !ok || !g.hasUnit(target.unit) { continue; }
            let tm .= g.units[target.unit - 1];
            let method = tm.types.node(tm.binding(target.binding).ty);
            if method.tag != types::Tag.function || tm.types.node(method.a).tag != types::Tag.function { continue; }
            var use_env = Env {};
            matchMethodParts(g, tm, method.a, use_env, owner, supplied, partial, 0);
            if goal.result != source && m.types.node(goal.result).tag == types::Tag.variable && tm.types.node(method.b).tag == types::Tag.function {
                matchFunctionUse(g, m, span, goal.result, env, tm, method.b, use_env, depth + 1);
            }
            matchMethodParts(g, tm, method.b, use_env, m, goal.result, env, 0);
            matchMethodParts(g, owner, supplied, partial, tm, method.a, use_env, 0);
            continue;
        }
        if goal.kind != types::ObligationKind.callee_use { continue; }
        let decl = goal.identity.decl;
        if decl == 0 || decl >= m.bindings.len { continue; }
        let signature = m.binding(decl);
        let product = m.types.node(goal.ty);
        if product.tag != types::Tag.product { continue; }
        let args = m.types.list(types::List { product.a, product.b });
        let vars = m.types.list(signature.public_variables);
        for variable, i in vars {
            if i >= args.len || args[i] != source { continue; }
            var use_env = Env {};
            for arg, j in args {
                if j >= vars.len { break; }
                let actual, err = g.types.lower(m, arg, env);
                if err == Error.none { g.types.match_(m, vars[j], actual, use_env); }
            }
            matchFunctionUse(g, m, signature.scheme.obligations, variable, use_env, owner, supplied, partial, depth + 1);
        }
    }
}

// A conversion can appear directly or through a shared scheme (e.g. from).
// Its output can stay local to the function, absent from its public type.
recursive fn resultSelected(m: const Module&, span: types::List, output: u32, depth: u32 = 0) -> bool {
    if depth >= 32 { return false; }
    for goal in m.obligations[span.start..span.start + span.len] {
        if goal.kind == types::ObligationKind.result_dispatch && goal.result == output { return true; }
        if goal.kind != types::ObligationKind.callee_use { continue; }
        let decl = goal.identity.decl;
        if decl == 0 || decl >= m.bindings.len { continue; }
        let signature = m.binding(decl);
        let uses = signature.scheme.obligations;
        if uses.len != 1 { continue; }
        let product = m.types.node(goal.ty);
        if product.tag != types::Tag.product { continue; }
        let args = m.types.list(types::List { product.a, product.b });
        for variable, i in m.types.list(signature.public_variables) {
            if i < args.len && args[i] == output && resultSelected(m, uses, variable, depth + 1) { return true; }
        }
    }
    return false;
}

recursive fn solveObligations(g: Generator&, m: const Module&, goals_span: types::List, env: Env&) -> Error {
    let count = goals_span.len as i64;
    if count == 0 { return Error.none; }
    var done: u64 = 0;
    var pass: i64 = 0;
    while pass <= count {
        let before = env.count;
        var unresolved_receiver = false;
        for at in 0..count {
            if at < 64 && ((done >> (at as u64)) & 1) != 0 { continue; }
            let goal = m.obligations[goals_span.start + at];
            if goal.kind == types::ObligationKind.type_eq {
                let left, lerr = g.types.lower(m, goal.ty, env);
                if lerr == Error.none {
                    g.types.match_(m, goal.other, left, env);
                    if at < 64 { done |= ((1 as u64) << (at as u64)); }
                } else {
                    let right, rerr = g.types.lower(m, goal.other, env);
                    if rerr == Error.none {
                        g.types.match_(m, goal.ty, right, env);
                        if at < 64 { done |= ((1 as u64) << (at as u64)); }
                    }
                }
                continue;
            }
            if goal.kind == types::ObligationKind.callee_use {
                if g.s.solve_depth >= 32 { continue; }
                let decl = goal.identity.decl;
                if decl == 0 || decl >= m.bindings.len { continue; }
                let pn = m.types.node(goal.ty);
                if pn.tag != types::Tag.product { continue; }
                let cb = m.binding(decl);
                var arg_ids: u32[64] = [0; 64];
                var pvar_ids: u32[64] = [0; 64];
                var count_p: i64 = 0;
                {
                    let args = m.types.list(types::List { pn.a, pn.b });
                    let pvars = m.types.list(cb.public_variables);
                    count_p = args.len;
                    if pvars.len < count_p { count_p = pvars.len; }
                    if count_p > 64 { count_p = 64; }
                    for pi in 0..count_p {
                        arg_ids[pi] = args[pi];
                        pvar_ids[pi] = pvars[pi];
                    }
                }
                if count_p == 0 { continue; }
                var cenv = Env {};
                var any_known = false;
                var all_known = true;
                for pi in 0..count_p {
                    let cty, cerr = g.types.lower(m, arg_ids[pi], env);
                    if cerr == Error.none {
                        g.types.match_(m, pvar_ids[pi], cty, cenv);
                        any_known = true;
                    } else {
                        all_known = false;
                    }
                }
                if all_known {
                    if at < 64 { done |= ((1 as u64) << (at as u64)); }
                    continue;
                }
                if !any_known { continue; }
                g.s.solve_depth += 1;
                let cerr1 = solveObligations(g, m, cb.scheme.obligations, cenv);
                if cerr1 != Error.none { g.s.solve_depth -= 1; return cerr1; }
                var all_derived = true;
                for pi in 0..count_p {
                    let _, derr = g.types.lower(m, pvar_ids[pi], cenv);
                    if derr != Error.none { all_derived = false; break; }
                }
                let cbody .= m.body(decl);
                if !all_derived && cbody && (cbody.scheme.obligations.start != cb.scheme.obligations.start || cbody.scheme.obligations.len != cb.scheme.obligations.len) {
                    let cerr2 = solveObligations(g, m, cbody.scheme.obligations, cenv);
                    if cerr2 != Error.none { g.s.solve_depth -= 1; return cerr2; }
                }
                g.s.solve_depth -= 1;
                all_derived = true;
                for pi in 0..count_p {
                    let derived, derr = g.types.lower(m, pvar_ids[pi], cenv);
                    if derr == Error.none {
                        g.types.match_(m, arg_ids[pi], derived, env);
                    } else if m.types.node(arg_ids[pi]).tag == types::Tag.function {
                        matchFunctionUse(g, m, cb.scheme.obligations, pvar_ids[pi], cenv, m, arg_ids[pi], env);
                        all_derived = false;
                    } else {
                        all_derived = false;
                    }
                }
                if all_derived && at < 64 { done |= ((1 as u64) << (at as u64)); }
                continue;
            }
            if goal.result == 0 { continue; }
            if goal.kind == types::ObligationKind.update {
                let receiver, error = g.types.lower(m, goal.ty, env);
                if error != Error.none { continue; }
                let n = g.types.node(receiver);
                let name, has_name = g.types.fieldNameOf(m, goal.name, true);
                if !has_name { continue; }
                if n.tag == wasmty::Tag.nominal {
                    var record = receiver;
                    let cases, verr = g.types.variants(receiver);
                    if verr == Error.none && cases.len == 1 { record = g.types.variant_payloads[cases.payloads]; }
                    let position = g.types.findField(record, name);
                    if position >= 0 {
                        let old_ty = g.types.recordField(record, position).ty;
                        let assigned, aerr = g.types.lower(m, goal.other, env);
                        if n.b == 0 {
                            g.types.match_(m, goal.other, old_ty, env);
                            g.types.match_(m, goal.result, receiver, env);
                        } else if aerr == Error.none {
                            if assigned == old_ty {
                                g.types.match_(m, goal.result, receiver, env);
                            } else {
                                let owner_unit = g.types.words[n.a];
                                if g.hasUnit(owner_unit) {
                                    let owner .= g.units[owner_unit - 1];
                                    let identity = types::NominalIdentity { owner_unit, g.types.words[n.a + 1] };
                                    let ordinal, oerr = g.types.nominalOrdinal(owner, identity);
                                    if oerr == Error.none {
                                        let ctors = owner.nominalConstructors(ordinal);
                                        if ctors.len == 1 {
                                            let ctor = owner.constructor(ctors[0]);
                                            let payload = owner.types.node(ctor.payload);
                                            if payload.tag == types::Tag.record {
                                                var penv = Env {};
                                                for fi in 0..(payload.b as i64) {
                                                    let pf = owner.types.recordField(payload, fi);
                                                    let fn_id, fn_ok = g.types.fieldNameOf(owner, pf.name, true);
                                                    if !fn_ok { continue; }
                                                    if fn_id == name {
                                                        g.types.match_(owner, pf.ty, assigned, penv);
                                                    } else {
                                                        let pos = g.types.findField(record, fn_id);
                                                        if pos >= 0 { g.types.match_(owner, pf.ty, g.types.recordField(record, pos).ty, penv); }
                                                    }
                                                }
                                                let sig = owner.types.node(ctor.scheme.root);
                                                var ret = ctor.scheme.root;
                                                if sig.tag == types::Tag.function { ret = sig.b; }
                                                let updated, uerr = g.types.lower(owner, ret, penv);
                                                if uerr == Error.none { g.types.match_(m, goal.result, updated, env); }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    continue;
                }
                if n.tag == wasmty::Tag.record {
                    let position = g.types.findField(receiver, name);
                    if position >= 0 {
                        let old_ty = g.types.recordField(receiver, position).ty;
                        let assigned, aerr = g.types.lower(m, goal.other, env);
                        if aerr == Error.none {
                            if assigned == old_ty {
                                g.types.match_(m, goal.result, receiver, env);
                            } else {
                                var fields: wasmty::Field[>..<] = [];
                                for fi in 0..(n.b as i64) {
                                    var fld = g.types.recordField(receiver, fi);
                                    if fi == position { fld.ty = assigned; }
                                    fields.push(fld);
                                }
                                let updated, uerr = g.types.record(fields[..]);
                                if uerr == Error.none { g.types.match_(m, goal.result, updated, env); }
                            }
                        }
                    }
                    continue;
                }
                continue;
            }
            if goal.kind == types::ObligationKind.result_dispatch {
                let _, known = g.types.lower(m, goal.ty, env);
                if known != Error.none { matchSelectedInput(g, m, goal, env, m, goal.ty, env, 0); }
                continue;
            }
            if goal.kind == types::ObligationKind.dispatch {
                let receiver, rerr = g.types.lower(m, goal.ty, env);
                if rerr != Error.none { unresolved_receiver = true; continue; }
                let target, has_target, has_id = dispatchTargetForReceiver(g, m, goal.ty, receiver, goal.name, goal.operator);
                if !has_id || !has_target || !g.hasUnit(target.unit) { continue; }
                let tm_d .= g.units[target.unit - 1];
                let t_sig = tm_d.binding(target.binding).ty;
                let t_fn = tm_d.types.node(t_sig);
                if t_fn.tag == types::Tag.function {
                    var tenv = Env {};
                    g.types.match_(tm_d, t_fn.a, receiver, tenv);
                    if goal.other == 0 {
                        let ret_d, rderr = g.types.lower(tm_d, t_fn.b, tenv);
                        if rderr == Error.none {
                            g.types.match_(m, goal.result, ret_d, env);
                            if at < 64 { done |= ((1 as u64) << (at as u64)); }
                        }
                    } else {
                        let t_rest = tm_d.types.node(t_fn.b);
                        if t_rest.tag == types::Tag.function {
                            let rhs_ty, rhserr = g.types.lower(m, goal.other, env);
                            if rhserr == Error.none {
                                g.types.match_(tm_d, t_rest.a, rhs_ty, tenv);
                            }
                            let p2, p2err = g.types.lower(tm_d, t_rest.a, tenv);
                            let ret_d, rderr = g.types.lower(tm_d, t_rest.b, tenv);
                            if p2err == Error.none && rderr == Error.none {
                                g.types.match_(m, goal.other, p2, env);
                                g.types.match_(m, goal.result, ret_d, env);
                                if at < 64 { done |= ((1 as u64) << (at as u64)); }
                            }
                        }
                    }
                }
                continue;
            }
            if goal.kind != types::ObligationKind.field && goal.kind != types::ObligationKind.writable_field && goal.kind != types::ObligationKind.collection {
                if at < 64 { done |= ((1 as u64) << (at as u64)); }
                continue;
            }
            let receiver, error = g.types.lower(m, goal.ty, env);
            if error != Error.none { continue; }
            let n = g.types.node(receiver);
            if goal.kind == types::ObligationKind.collection {
                match n.tag {
                    array, packed, seq, view => { g.types.match_(m, goal.result, n.a, env); },
                    _ => {},
                }
                if at < 64 { done |= ((1 as u64) << (at as u64)); }
                continue;
            }
            let name, has_name = g.types.fieldNameOf(m, goal.name, true);
            if !has_name { continue; }
            var record = receiver;
            if n.tag == wasmty::Tag.nominal {
                let cases, error = g.types.variants(receiver);
                if error == Error.none && cases.len == 1 { record = g.types.variant_payloads[cases.payloads]; }
            }
            let position = g.types.findField(record, name);
            if position >= 0 {
                g.types.match_(m, goal.result, g.types.recordField(record, position).ty, env);
                if at < 64 { done |= ((1 as u64) << (at as u64)); }
                continue;
            }
            // A receiver member: its result at this receiver.
            if g.s.solve_depth >= 32 { continue; }
            let target, has_target, has_identity = dispatchTargetForReceiver(g, m, goal.ty, receiver, goal.name, types::Operator.none);
            if !has_identity || !has_target { continue; }
            g.s.solve_depth += 1;
            var partial = Env {};
            let result_tag = m.types.node(goal.result).tag;
            let wants_function = result_tag == types::Tag.function || result_tag == types::Tag.variable;
            let callee, error = inferCallee(g, target, saveTys(g, [receiver]), m, 0, 0, partial, wants_function);
            g.s.solve_depth -= 1;
            if error != Error.none {
                if error == Error.unsupported {
                    dropFailure(g);
                    if g.hasUnit(target.unit) && wants_function {
                        let owner .= g.units[target.unit - 1];
                        let method = owner.types.node(owner.binding(target.binding).ty);
                        if method.tag == types::Tag.function {
                            if result_tag == types::Tag.variable && owner.types.node(method.b).tag == types::Tag.function {
                                matchFunctionUse(g, m, goals_span, goal.result, env, owner, method.b, partial);
                            }
                            matchMethodParts(g, m, goal.result, env, owner, method.b, partial, 0);
                        }
                    }
                    continue;
                }
                return error;
            }
            let arrow = g.types.node(callee);
            if arrow.tag == wasmty::Tag.function {
                g.types.match_(m, goal.result, arrow.b, env);
                if at < 64 { done |= ((1 as u64) << (at as u64)); }
            }
        }
        // The checker already resolved the concrete call. Replay the
        // homogeneous scalar hint only after ordinary inference stalls.
        if env.count == before && unresolved_receiver {
            for goal in m.obligations[goals_span.start..goals_span.start + goals_span.len] {
                if goal.kind != types::ObligationKind.dispatch || goal.other == 0 || goal.operator == Operator.none { continue; }
                if m.types.node(goal.ty).tag != types::Tag.variable { continue; }
                let _, known = g.types.lower(m, goal.ty, env);
                if known == Error.none { continue; }
                let rhs, err = g.types.lower(m, goal.other, env);
                if err != Error.none { continue; }
                let identity, ok = receiverIdentity(g, rhs);
                if !ok || identity.unit != 0 || !types::isNumericId(identity.decl) { continue; }
                if !resultSelected(m, goals_span, goal.ty) { continue; }
                let target, found = dispatchTarget(g, m, identity, goal.name, goal.operator);
                if !found || !g.hasUnit(target.unit) { continue; }
                let tm .= g.units[target.unit - 1];
                let first = tm.types.node(tm.binding(target.binding).ty);
                if first.tag != types::Tag.function || first.a != identity.decl { continue; }
                let second = tm.types.node(first.b);
                if second.tag != types::Tag.function || second.a != identity.decl { continue; }
                g.types.match_(m, goal.ty, g.types.carrier(rhs), env);
            }
        }
        if env.count == before { return Error.none; }
        if count <= 63 && done == (((1 as u64) << (count as u64)) - 1) { return Error.none; }
        pass += 1;
    }
    return Error.none;
}

let PAR_EV_TRAP: u8 = 1;
let PAR_EV_NAMED: u8 = 2;
let PAR_EV_SIG: u8 = 3;
let PAR_EV_PARTIAL: u8 = 4;
let PAR_EV_POOL: u8 = 5;
let PAR_EV_LAMBDA: u8 = 6;
let PAR_EV_NAMED_SPEC: u8 = 7;
let PAR_EV_INFER_CONSTANT: u8 = 8;
let PAR_EV_STAGE_DEP: u8 = 9;
let PAR_EV_STAGE_DIGEST: u8 = 10;
let PAR_EV_STAGE_READ: u8 = 11;
let PAR_EV_TABLE: u8 = 12;
let PAR_EV_WORKER: u8 = 13;
let PAR_EV_WORKER_PEER: u8 = 14;
let PAR_EV_TRACE: u8 = 15;
let PAR_EV_REFUSED_SPEC: u8 = 16;
let PAR_EV_USUAL_WIDTHS: u8 = 17;
let PAR_EV_PROVIDER: u8 = 18;
let PAR_EV_EFFECT_ENV: u8 = 19;
let PAR_BODY: u8 = 1;
let PAR_WORKER_BODY: u8 = 2;
// The job itself found that its instance needs a specialized worker.
let PAR_NEW_WORKER_BODY: u8 = 3;
// Marks a replayed event whose value is a function without an instance.
let PAR_NO_INSTANCE: u32 = 0xffffffff;
let PAR_HEADER_BYTES: i64 = 49;
let PAR_TABLE_BYTES: i64 = 16;

// A table address can become a folded element index, a view offset or a
// load immediate. Predict concrete addresses from the wave's cursor and
// check the entire plan before committing any events. A conflicting
// earlier allocation sends just the affected caller through serial emission.
var par_stage_count: u32 = 0;
var par_table_probe: bool = false;
var par_table_keys: u64[>..] = [];
var par_table_base: i64 = 0;
var par_tables: RodataEntry[>..] = [];
var par_small_rodata: u8[>..] = [];
// Where the previous build of this process placed its tables. An edit rarely
// moves them, and `tablesMatch` still checks every address.
var last_tables: U64Map = U64Map {};
// Which specializations fitted in a function's budget, in this build and in the
// previous one. Replay checks what a worker concludes from them.
var spec_outcomes: U64Map = U64Map {};
var last_spec_outcomes: U64Map = U64Map {};
var nan_param_cache: U64Map = U64Map {};
var par_infer: bool = false;
// How many patches of this job the coordinator already checks.
var par_checked_patches: i64 = 0;

fn saveSmallRodata(small_bytes: const u8[:]) -> u32 {
    let off = par_small_rodata.len as u32;
    par_small_rodata.append(small_bytes);
    return 0x80000000 | off;
}

fn proposeTableAt(g: Generator&, key: u64, elem_ty: Ty, step: u32, count: u32, data_start: u32) -> RodataEntry {
    var cursor = g.s.ss_static_cursor;
    if par_tables.len > par_table_base {
        let last = par_tables[par_tables.len - 1];
        cursor = last.addr + last.byte_len;
    }
    let last_addr, known = last_tables.get(key);
    let addr = if known { last_addr } else { tableAddress(cursor) };
    let table = RodataEntry { addr: addr, data_start: data_start, count: count,
                              byte_len: count * step, elem_ty: elem_ty, step: step };
    par_tables.push(table);
    par_table_keys.push(key);
    par_job_ev_count += 1;
    par_ev_bytes.push(PAR_EV_TABLE);
    return table;
}

fn proposeTable(g: Generator&, key: u64, elem_ty: Ty, step: u32, count: u32) -> RodataEntry {
    return proposeTableAt(g, key, elem_ty, step, count, 0xffffffff);
}

fn proposeTableSmall(g: Generator&, key: u64, elem_ty: Ty, step: u32, count: u32, small_bytes: const u8[:]) -> RodataEntry {
    return proposeTableAt(g, key, elem_ty, step, count, saveSmallRodata(small_bytes));
}

fn tableAddress(cursor: u32) -> u32 {
    let start = if cursor < rt::arenaStart() { rt::arenaStart() } else { cursor };
    return (start + 7) & 0xfffffff8;
}

fn tableFits(data_len: i64, size: u32) -> bool {
    return data_len + (size as i64) + 16 <= 262144;
}

fn tablesMatch(g: const Generator&, plans: const u8[:]) -> bool {
    var cursor = g.s.ss_static_cursor;
    var limit = g.module.data.len;
    for i in 0..(plans.len / PAR_TABLE_BYTES) {
        let key = squid_bytes::get_u64(plans, i * PAR_TABLE_BYTES);
        let addr = squid_bytes::get_u32(plans, i * PAR_TABLE_BYTES + 8);
        let size = squid_bytes::get_u32(plans, i * PAR_TABLE_BYTES + 12);
        let cached, found = g.s.rodata_map.get(key);
        if found && cached != 0 {
            let entry = g.s.rodata_entries[(cached - 1) as i64];
            if entry.addr != addr || entry.byte_len != size { return false; }
        } else {
            if tableAddress(cursor) != addr || !tableFits(limit, size) { return false; }
            cursor = addr + size;
            // A merged data segment can include up to seven padding bytes.
            limit += (size as i64) + 7;
        }
    }
    return true;
}

fn parallelStage(g: Generator&, kind: u8, value: u64) {
    // A worker evaluates a staged table for its shape only. The first
    // real allocation owns its reads and digest, even for shared tables.
    if par_table_probe { return; }
    // Bound the event stream for large staged aggregates and asset reads.
    if g.s.parallel_aborted { return; }
    if par_stage_count >= 65536 {
        abortParallel(g, 14);
        return;
    }
    par_stage_count += 1;
    par_job_ev_count += 1;
    par_ev_bytes.push(kind);
    packU32Grow(par_ev_bytes, value as! u32);
    packU32Grow(par_ev_bytes, (value >> 32) as u32);
}

var par_stage_read_keys: u64[>..<] = [];
var par_stage_read_epochs: u32[>..<] = [];
var par_stage_read_count: i64 = 0;

fn parMarkStageRead(key: u64) -> bool {
    let ep = par_job_epoch;
    if par_stage_read_keys.len == 0 || (par_stage_read_count + 1) * 3 > par_stage_read_keys.len * 2 {
        let cap = if par_stage_read_keys.len == 0 { 128 } else { par_stage_read_keys.len * 2 };
        var old_keys: u64[>..<] = [];
        for i in 0..par_stage_read_keys.len {
            if par_stage_read_epochs[i] == ep { old_keys.push(par_stage_read_keys[i]); }
        }
        par_stage_read_keys.resize(cap, 0);
        par_stage_read_epochs.resize(cap, 0);
        for i in 0..cap { par_stage_read_epochs[i] = 0; }
        let mask = (cap - 1) as u64;
        for old in old_keys {
            let h = old * 0x9e3779b97f4a7c15;
            var s = ((h ^ (h >> 32)) & mask) as i64;
            while par_stage_read_epochs[s] == ep { s = (s + 1) & (mask as i64); }
            par_stage_read_keys[s] = old;
            par_stage_read_epochs[s] = ep;
        }
    }
    let mask = (par_stage_read_keys.len - 1) as u64;
    let h = key * 0x9e3779b97f4a7c15;
    var s = ((h ^ (h >> 32)) & mask) as i64;
    loop {
        if par_stage_read_epochs[s] != ep {
            par_stage_read_epochs[s] = ep;
            par_stage_read_keys[s] = key;
            par_stage_read_count += 1;
            return true;
        }
        if par_stage_read_keys[s] == key { return false; }
        s = (s + 1) & (mask as i64);
    }
}

fn recordStageRead(g: Generator&, unit: u32, node: u32) {
    if g.s.parallel_readonly {
        if !reloc::isRecording() { return; }
        let k = key64(unit, node);
        if !parMarkStageRead(k) { return; }
        parallelStage(g, PAR_EV_STAGE_READ, k);
        return;
    }
    reloc::stagedRead(unit, node);
}

let PAR_PATCH_CALL: u8 = 1;
let PAR_PATCH_SIG: u8 = 2;
let PAR_PATCH_TRAP: u8 = 3;
let PAR_PATCH_SLOT: u8 = 4;

let PAR_PROV_BIT: u32 = 0x40000000;
let PAR_PROV_MASK: u32 = 0x3fffffff;

struct ParPatch { kind: u8 = 0, code_off: u32 = 0, ev_idx: u32 = 0 }
struct ParProvSig { pstart: u32 = 0, plen: u32 = 0, rstart: u32 = 0, rlen: u32 = 0 }
struct ParAuxEntry { kind: u8 = 0, ty: Ty = 0, val: u32 = 0 }
struct ParPolyEntry { target_inst: u32 = 0, binding: u32 = 0, init_node: u32 = 0 }

var par_base_types: i64 = 0;
var par_base_spellings: i64 = 0;
var par_base_insts: i64 = 0;
var par_job_epoch: u32 = 0;
var par_job_ev_count: u32 = 0;
var par_job_patch_base: i64 = 0;
var par_job_fn_base: i64 = 0;
var par_job_slot_base: i64 = 0;
var par_job_sig_base: i64 = 0;
var par_body_start: i64 = 0;
var par_body_len: i64 = 0;
var par_last_header_len: i64 = 0;
var par_body_buf: u8[>..] = [];
var par_ev_bytes: u8[>..] = [];
var par_patches: ParPatch[>..] = [];
var par_inst_epoch: u32[>..] = [];
var par_inst_ev: u32[>..] = [];
var par_w2p: u32[>..] = [];
var par_p2w: u32[>..] = [];
var par_p2w_sp: u32[>..] = [];
var par_w2p_sp: u32[>..] = [];
var par_p2w_ty: u32[>..] = [];
var par_w2p_ty: u32[>..] = [];
var par_fn_ev: u32[>..] = [];
var par_slot_ev: u32[>..] = [];
var par_prov_sigs: ParProvSig[>..] = [];
var par_prov_sig_bytes: u8[>..] = [];
var par_prov_sig_ev: u32[>..] = [];
var par_track_aux: bool = false;
var par_parent_aux: ParAuxEntry[>..] = [];
var par_parent_poly: ParPolyEntry[>..] = [];
var par_parent_rodata_keys: u64[>..] = [];
var par_parent_rodata_vals: u32[>..] = [];
var par_parent_spec_targets: u64[>..] = [];

var par_abort_reason: u8 = 0;
fn abortParallel(g: Generator&, reason: u8) {
    g.s.parallel_aborted = true;
    if par_abort_reason == 0 { par_abort_reason = reason; }
}
fn emitTracing() -> bool {
    let name = "SQUID_EMIT_TRACE\0";
    return squid_native::environment_size(name[0]) >= 0;
}
fn recordParentAux(kind: u8, ty: Ty, val: u32) {
    if par_track_aux { par_parent_aux.push(ParAuxEntry { kind: kind, ty: ty, val: val }); }
}
fn recordParentPoly(target_inst: u32, binding: u32, init_node: u32) {
    if par_track_aux { par_parent_poly.push(ParPolyEntry { target_inst: target_inst, binding: binding, init_node: init_node }); }
}
fn recordParentRodataMap(key: u64, val: u32) {
    if par_track_aux {
        par_parent_rodata_keys.push(key);
        par_parent_rodata_vals.push(val);
    }
}

// A closure emitted earlier in this job has an event number until the
// coordinator creates its instance. Previously synced instances have IDs.
fn workerInstanceRef(id: u32) -> u32 {
    if (id as i64) < par_base_insts { return id; }
    let rel = (id as i64) - par_base_insts;
    if par_inst_epoch[rel] == 0xffffffff { return par_w2p[rel]; }
    return 0x80000000 | par_inst_ev[rel];
}

fn workerToParentInst(w_id: u32) -> u32 {
    if (w_id as i64) < par_base_insts { return w_id; }
    return par_w2p[(w_id as i64) - par_base_insts];
}
fn parentToWorkerInst(p_id: u32) -> u32 {
    if (p_id as i64) < par_base_insts { return p_id; }
    return par_p2w[(p_id as i64) - par_base_insts];
}

fn recordSyncedSp(p_sp: u32, w_sp: u32) {
    par_p2w_sp.push(w_sp);
    if (w_sp as i64) >= par_base_spellings {
        let rel = (w_sp as i64) - par_base_spellings;
        while par_w2p_sp.len <= rel { par_w2p_sp.push(0xffffffff); }
        par_w2p_sp[rel] = p_sp;
    }
}
fn recordSyncedTy(p_ty: u32, w_ty: u32) {
    par_p2w_ty.push(w_ty);
    if (w_ty as i64) >= par_base_types {
        let rel = (w_ty as i64) - par_base_types;
        while par_w2p_ty.len <= rel { par_w2p_ty.push(0xffffffff); }
        par_w2p_ty[rel] = p_ty;
    }
}
fn workerToParentSp(w_sp: u32) -> u32 {
    if (w_sp as i64) < par_base_spellings { return w_sp; }
    let rel = (w_sp as i64) - par_base_spellings;
    if rel < par_w2p_sp.len { return par_w2p_sp[rel]; }
    return 0xffffffff;
}
fn workerToParentTy(w_ty: u32) -> u32 {
    if (w_ty as i64) < par_base_types { return w_ty; }
    let rel = (w_ty as i64) - par_base_types;
    if rel < par_w2p_ty.len { return par_w2p_ty[rel]; }
    return 0xffffffff;
}
fn readSyncTy(sync: const u8[:], pos: i64&, ok: bool&) -> Ty {
    if !ok || pos + 4 > sync.len { ok = false; return 0; }
    let p_ty = squid_bytes::get_u32(sync, pos);
    pos += 4;
    if (p_ty as i64) < par_base_types { return p_ty; }
    let rel = (p_ty as i64) - par_base_types;
    if rel >= par_p2w_ty.len { ok = false; return 0; }
    return par_p2w_ty[rel];
}
fn readSyncSp(sync: const u8[:], pos: i64&, ok: bool&) -> u32 {
    if !ok || pos + 4 > sync.len { ok = false; return 0; }
    let p_sp = squid_bytes::get_u32(sync, pos);
    pos += 4;
    if (p_sp as i64) < par_base_spellings { return p_sp; }
    let rel = (p_sp as i64) - par_base_spellings;
    if rel >= par_p2w_sp.len { ok = false; return 0; }
    return par_p2w_sp[rel];
}

fn setParallelBody(header: const u8[:], code: const u8[:], code_base: i64) {
    par_body_start = par_body_buf.len;
    par_body_buf.append(header);
    par_body_buf.append(code);
    par_body_len = par_body_buf.len - par_body_start;
    par_last_header_len = header.len - code_base;
}
fn shiftParallelPatches(mark_at: i64, delta: i64) {
    var i = par_patches.len;
    while i > par_job_patch_base {
        i -= 1;
        if (par_patches[i].code_off as i64) < mark_at { break; }
        par_patches[i].code_off += delta as u32;
    }
}

fn compactParallelPatches(ends: const i64[:], removed: const i64[:]) {
    for i in par_job_patch_base..par_patches.len {
        let offset = par_patches[i].code_off as i64;
        par_patches[i].code_off = reloc::compactedOffset(offset, ends, removed) as! u32;
    }
}

fn packU32(out: u8[>..<]&, v: u32) {
    out.push(v as! u8);
    out.push((v >> 8) as! u8);
    out.push((v >> 16) as! u8);
    out.push((v >> 24) as! u8);
}

fn packU32Grow(out: u8[>..]&, v: u32) {
    out.push(v as! u8);
    out.push((v >> 8) as! u8);
    out.push((v >> 16) as! u8);
    out.push((v >> 24) as! u8);
}

fn packU64Grow(out: u8[>..]&, v: u64) {
    packU32Grow(out, v as! u32);
    packU32Grow(out, (v >> 32) as! u32);
}

fn packU64(out: u8[>..<]&, v: u64) {
    packU32(out, v as! u32);
    packU32(out, (v >> 32) as! u32);
}

recursive fn packTyGrow(types: const wasmty::Types&, ty: Ty, out: u8[>..]&) {
    let p_ty = workerToParentTy(ty);
    if p_ty != 0xffffffff {
        out.push(0);
        packU32Grow(out, p_ty);
        return;
    }
    let n = types.node(ty);
    out.push((wasmty::tagCode(n.tag) + 1) as! u8);
    match n.tag {
        unit, boolean, u32_, f32_, u8_, i32_, u64_, i64_, f64_, i8_, u16_, i16_, never => {},
        domain => {
            packU32Grow(out, types.words[n.a]);
            packU32Grow(out, types.words[n.a + 1]);
            packU32Grow(out, types.words[n.a + 2]);
            packU32Grow(out, types.words[n.a + 3]);
            packU32Grow(out, types.words[n.a + 4]);
            packU32Grow(out, types.words[n.a + 5]);
            packU32Grow(out, types.words[n.a + 6]);
        },
        array, view => {
            packU32Grow(out, n.b);
            packTyGrow(types, n.a, out);
        },
        packed, seq, ref, link, provider, cell => {
            packTyGrow(types, n.a, out);
        },
        function => {
            packTyGrow(types, n.a, out);
            packTyGrow(types, n.b, out);
        },
        tuple => {
            packU32Grow(out, n.b);
            for i in 0..(n.b as i64) { packTyGrow(types, types.words[n.a + i], out); }
        },
        state_provider => {
            packTyGrow(types, types.words[n.a], out);
            packTyGrow(types, types.words[n.a + 1], out);
            packTyGrow(types, types.words[n.a + 2], out);
        },
        nominal => {
            packU32Grow(out, types.words[n.a]);
            packU32Grow(out, types.words[n.a + 1]);
            packU32Grow(out, n.b);
            for i in 0..(n.b as i64) { packTyGrow(types, types.words[n.a + 2 + i], out); }
        },
        record => {
            packU32Grow(out, n.b);
            for i in 0..(n.b as i64) {
                let fld = types.recordField(ty, i);
                let p_sp = workerToParentSp(fld.name);
                if p_sp != 0xffffffff {
                    out.push(0);
                    packU32Grow(out, p_sp);
                } else {
                    let sp = types.spelling(fld.name);
                    out.push(1);
                    packU32Grow(out, sp.len as u32);
                    out.append(sp);
                }
                packTyGrow(types, fld.ty, out);
            }
        },
    }
}

fn pushUnpackU32(buf: u32[>..]&, len: i64&, value: u32) {
    if len < buf.len { buf[len] = value; } else { buf.push(value); }
    len += 1;
}
fn pushUnpackField(buf: wasmty::Field[>..]&, len: i64&, value: wasmty::Field) {
    if len < buf.len { buf[len] = value; } else { buf.push(value); }
    len += 1;
}

recursive fn unpackTy(
    types: wasmty::Types&,
    pkt: const u8[:],
    pos: i64&,
    ok: bool&,
    u32_buf: u32[>..]&,
    u32_len: i64&,
    fld_buf: wasmty::Field[>..]&,
    fld_len: i64&,
) -> Ty {
    if !ok || pos >= pkt.len { ok = false; return 0; }
    let tag_b = pkt[pos];
    pos += 1;
    if tag_b == 0 {
        if pos + 4 > pkt.len { ok = false; return 0; }
        let id = squid_bytes::get_u32(pkt, pos);
        pos += 4;
        return id;
    }
    let code = (tag_b - 1) as u32;
    if code == 26 { return wasmty::i8_; }
    if code == 27 { return wasmty::u16_; }
    if code == 28 { return wasmty::i16_; }
    if code == 25 {
        if pos + 28 > pkt.len { ok = false; return 0; }
        let w0 = squid_bytes::get_u32(pkt, pos);
        let w1 = squid_bytes::get_u32(pkt, pos + 4);
        let w2 = squid_bytes::get_u32(pkt, pos + 8);
        let w3 = squid_bytes::get_u32(pkt, pos + 12);
        let w4 = squid_bytes::get_u32(pkt, pos + 16);
        let w5 = squid_bytes::get_u32(pkt, pos + 20);
        let w6 = squid_bytes::get_u32(pkt, pos + 24);
        pos += 28;
        let res, err = types.intern(wasmty::Tag.domain, [w0, w1, w2, w3, w4, w5, w6]);
        if err != Error.none { ok = false; return 0; }
        return res;
    }
    if code == 8 {
        let a = unpackTy(types, pkt, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
        let b = unpackTy(types, pkt, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
        if !ok { return 0; }
        let res, err = types.function(a, b);
        if err != Error.none { ok = false; return 0; }
        return res;
    }
    if code == 9 || code == 13 {
        if pos + 4 > pkt.len { ok = false; return 0; }
        let meta = squid_bytes::get_u32(pkt, pos);
        pos += 4;
        let a = unpackTy(types, pkt, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
        if !ok { return 0; }
        let tag = if code == 9 { wasmty::Tag.array } else { wasmty::Tag.view };
        let res, err = if meta != 0 { types.intern(tag, [a, meta]) } else { types.intern(tag, [a]) };
        if err != Error.none { ok = false; return 0; }
        return res;
    }
    if code == 12 || code == 14 || code == 15 || code == 17 || code == 23 || code == 24 {
        let a = unpackTy(types, pkt, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
        if !ok { return 0; }
        var tag = wasmty::Tag.ref;
        if code == 14 { tag = wasmty::Tag.link; }
        else if code == 15 { tag = wasmty::Tag.provider; }
        else if code == 17 { tag = wasmty::Tag.cell; }
        else if code == 23 { tag = wasmty::Tag.packed; }
        else if code == 24 { tag = wasmty::Tag.seq; }
        let res, err = types.intern(tag, [a]);
        if err != Error.none { ok = false; return 0; }
        return res;
    }
    if code == 5 {
        if pos + 4 > pkt.len { ok = false; return 0; }
        let count = squid_bytes::get_u32(pkt, pos) as i64;
        pos += 4;
        let mark = u32_len;
        for i in 0..count { pushUnpackU32(u32_buf, u32_len, 0); }
        for i in 0..count {
            let item = unpackTy(types, pkt, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
            if !ok { u32_len = mark; return 0; }
            u32_buf[mark + i] = item;
        }
        let res, err = types.tuple(u32_buf[mark..mark + count]);
        u32_len = mark;
        if err != Error.none { ok = false; return 0; }
        return res;
    }
    if code == 16 {
        let a = unpackTy(types, pkt, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
        let b = unpackTy(types, pkt, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
        let c = unpackTy(types, pkt, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
        if !ok { return 0; }
        let res, err = types.intern(wasmty::Tag.state_provider, [a, b, c]);
        if err != Error.none { ok = false; return 0; }
        return res;
    }
    if code == 7 {
        if pos + 12 > pkt.len { ok = false; return 0; }
        let u = squid_bytes::get_u32(pkt, pos);
        let d = squid_bytes::get_u32(pkt, pos + 4);
        let count = squid_bytes::get_u32(pkt, pos + 8) as i64;
        pos += 12;
        let mark = u32_len;
        pushUnpackU32(u32_buf, u32_len, u);
        pushUnpackU32(u32_buf, u32_len, d);
        for i in 0..count { pushUnpackU32(u32_buf, u32_len, 0); }
        for i in 0..count {
            let item = unpackTy(types, pkt, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
            if !ok { u32_len = mark; return 0; }
            u32_buf[mark + 2 + i] = item;
        }
        let res, err = types.intern(wasmty::Tag.nominal, u32_buf[mark..mark + 2 + count]);
        u32_len = mark;
        if err != Error.none { ok = false; return 0; }
        return res;
    }
    if code == 6 {
        if pos + 4 > pkt.len { ok = false; return 0; }
        let count = squid_bytes::get_u32(pkt, pos) as i64;
        pos += 4;
        let mark = fld_len;
        for i in 0..count { pushUnpackField(fld_buf, fld_len, wasmty::Field { 0, 0 }); }
        for i in 0..count {
            if pos >= pkt.len { fld_len = mark; ok = false; return 0; }
            let nmode = pkt[pos];
            pos += 1;
            var name_id: u32 = 0;
            if nmode == 0 {
                if pos + 4 > pkt.len { fld_len = mark; ok = false; return 0; }
                name_id = squid_bytes::get_u32(pkt, pos);
                pos += 4;
            } else {
                if pos + 4 > pkt.len { fld_len = mark; ok = false; return 0; }
                let slen = squid_bytes::get_u32(pkt, pos) as i64;
                pos += 4;
                if pos + slen > pkt.len { fld_len = mark; ok = false; return 0; }
                name_id = types.fieldName(pkt[pos..pos + slen]);
                pos += slen;
            }
            let fty = unpackTy(types, pkt, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
            if !ok { fld_len = mark; return 0; }
            fld_buf[mark + i] = wasmty::Field { name_id, fty };
        }
        let res, err = types.record(fld_buf[mark..mark + count]);
        fld_len = mark;
        if err != Error.none { ok = false; return 0; }
        return res;
    }
    ok = false;
    return 0;
}

fn sameBytes(a: const u8[:], b: const u8[:]) -> bool {
    if a.len != b.len { return false; }
    for v, i in a { if v != b[i] { return false; } }
    return true;
}

fn recordParallelSig(g: Generator&, params: const ValType[:], results: const ValType[:]) -> u32 {
    let existing, found = g.module.findSignature(params, results);
    // A direct call may already have registered this type. Replay the first
    // closure use as well so the coordinator knows it must emit table 0.
    if found && g.module.needs_table { return existing; }
    for i in par_job_sig_base..par_prov_sigs.len {
        let s = par_prov_sigs[i];
        let ps = par_prov_sig_bytes[(s.pstart as i64)..(s.pstart as i64) + (s.plen as i64)];
        let rs = par_prov_sig_bytes[(s.rstart as i64)..(s.rstart as i64) + (s.rlen as i64)];
        if sameBytes(ps, params) && sameBytes(rs, results) {
            return PAR_PROV_BIT | ((i - par_job_sig_base) as u32);
        }
    }
    let ev_idx = par_job_ev_count;
    par_job_ev_count += 1;
    par_ev_bytes.push(PAR_EV_SIG);
    packU32Grow(par_ev_bytes, params.len as u32);
    par_ev_bytes.append(params);
    packU32Grow(par_ev_bytes, results.len as u32);
    par_ev_bytes.append(results);
    let rel = (par_prov_sigs.len - par_job_sig_base) as u32;
    let pstart = par_prov_sig_bytes.len as u32;
    par_prov_sig_bytes.append(params);
    let rstart = par_prov_sig_bytes.len as u32;
    par_prov_sig_bytes.append(results);
    par_prov_sigs.push(ParProvSig { pstart: pstart, plen: params.len as u32, rstart: rstart, rlen: results.len as u32 });
    par_prov_sig_ev.push(ev_idx);
    return PAR_PROV_BIT | rel;
}

fn recordParallelTrap(kind: u8, unit: u32, sp_start: u32, sp_end: u32, message: Chars) -> u32 {
    let ev_idx = par_job_ev_count;
    par_job_ev_count += 1;
    par_ev_bytes.push(PAR_EV_TRAP);
    par_ev_bytes.push(kind);
    packU32Grow(par_ev_bytes, unit);
    packU32Grow(par_ev_bytes, sp_start);
    packU32Grow(par_ev_bytes, sp_end);
    packU32Grow(par_ev_bytes, message.len as u32);
    par_ev_bytes.append(message);
    return ev_idx;
}

fn recordParallelTrapPatch(code_off: u32, ev_idx: u32) {
    par_patches.push(ParPatch { kind: PAR_PATCH_TRAP, code_off: code_off, ev_idx: ev_idx });
}

// Workers reserve one byte per unresolved LEB. A final size on the other side
// of `limit` would change an inline choice. Calls normally take two bytes and
// the rest at most three. A job that relies on this has the coordinator check it
// before anything that follows the choice.
fn checkInlineLimit(g: Generator&, size: i64, limit: i64) {
    if !g.s.parallel_readonly || size > limit { return; }
    let pending = par_patches.len - par_job_patch_base;
    if size + 4 * pending <= limit { return; }
    var usual = size;
    for patch in par_patches[par_job_patch_base..] { usual += patchBytes(patch.kind) - 1; }
    if usual > limit { abortParallel(g, 15); return; }
    if pending == par_checked_patches { return; }
    par_checked_patches = pending;
    par_job_ev_count += 1;
    par_ev_bytes.push(PAR_EV_USUAL_WIDTHS);
    packU32Grow(par_ev_bytes, pending as u32);
}

fn patchBytes(kind: u8) -> i64 { return if kind == PAR_PATCH_CALL { 2 } else { 3 }; }

fn tryPatchCall(g: Generator&, fn_id: u32) -> bool {
    if (fn_id & PAR_PROV_BIT) == 0 { return false; }
    let idx = par_job_fn_base + ((fn_id & PAR_PROV_MASK) as i64);
    if idx >= par_fn_ev.len { g.s.parallel_aborted = true; return false; }
    par_patches.push(ParPatch { kind: PAR_PATCH_CALL, code_off: g.s.code.len as u32, ev_idx: par_fn_ev[idx] });
    g.s.code.push(0);
    return true;
}

fn tryPatchSig(g: Generator&, sig_id: u32) -> bool {
    if (sig_id & PAR_PROV_BIT) == 0 { return false; }
    let idx = par_job_sig_base + ((sig_id & PAR_PROV_MASK) as i64);
    if idx >= par_prov_sig_ev.len { g.s.parallel_aborted = true; return false; }
    par_patches.push(ParPatch { kind: PAR_PATCH_SIG, code_off: g.s.code.len as u32, ev_idx: par_prov_sig_ev[idx] });
    g.s.code.push(0);
    return true;
}

fn tryPatchSlot(g: Generator&, slot: u32) -> bool {
    if (slot & PAR_PROV_BIT) == 0 { return false; }
    let idx = par_job_slot_base + ((slot & PAR_PROV_MASK) as i64);
    if idx >= par_slot_ev.len { g.s.parallel_aborted = true; return false; }
    g.s.code.push(wasm::OP_i32_const);
    par_patches.push(ParPatch { kind: PAR_PATCH_SLOT, code_off: g.s.code.len as u32, ev_idx: par_slot_ev[idx] });
    g.s.code.push(0);
    return true;
}

fn pushProvisionalInstance(g: Generator&, key: InstanceKey, env: Env, parameters: Tys, result: Ty, closure: bool, captures: Tys, unused_holes: bool, site_unit: u32, ev_idx: u32) -> u32 {
    let fn_id = PAR_PROV_BIT | ((par_fn_ev.len - par_job_fn_base) as u32);
    par_fn_ev.push(ev_idx);
    var slot: u32 = 0;
    if closure {
        slot = PAR_PROV_BIT | ((par_slot_ev.len - par_job_slot_base) as u32);
        par_slot_ev.push(ev_idx);
    }
    let id = g.s.instances.len as u32;
    g.s.instances.push(Instance { key: key, env: env, function: fn_id, parameters: parameters, result: result, closure: closure, captures: captures, slot: slot, unused_holes: unused_holes, site: site_unit });
    par_inst_epoch.push(par_job_epoch);
    par_inst_ev.push(ev_idx);
    par_w2p.push(0xffffffff);
    indexPut(g, key, id);
    recordDep(g, id);
    return id;
}

// Registers a specialized worker for this job only and asks the coordinator
// for the real functions, one event for each member. Replay creates them at
// the point where serial emission would have. The request carries the whole
// analysis, so that the coordinator does not repeat it.
fn addParallelWorkerSpec(g: Generator&, id: u32, spec: WorkerSpec, from_external: bool) -> i64 {
    var local_spec = spec;
    for si in 0..(spec.scc_len as i64) {
        local_spec.scc_fns[si] = PAR_PROV_BIT | ((par_fn_ev.len - par_job_fn_base) as u32);
        par_fn_ev.push(par_job_ev_count);
        par_job_ev_count += 1;
        if si != 0 {
            par_ev_bytes.push(PAR_EV_WORKER_PEER);
            packU32Grow(par_ev_bytes, workerInstanceRef(spec.scc_insts[si]));
            continue;
        }
        par_ev_bytes.push(PAR_EV_WORKER);
        par_ev_bytes.push(if from_external { 1 } else { 0 });
        packU32Grow(par_ev_bytes, spec.unit);
        packU32Grow(par_ev_bytes, spec.scc_len);
        packU32Grow(par_ev_bytes, spec.param_count);
        packU32Grow(par_ev_bytes, spec.drop_word_start);
        par_ev_bytes.push(spec.drop_param);
        par_ev_bytes.push(spec.drop_ret_pos as! u8);
        par_ev_bytes.push(if spec.no_scope_alloc { 1 } else { 0 });
        par_ev_bytes.push(if spec.checked_return { 1 } else { 0 });
        par_ev_bytes.push(if spec.is_recursive { 1 } else { 0 });
        par_ev_bytes.push(if spec.keep_ordinary_body { 1 } else { 0 });
        par_ev_bytes.push(spec.leaves_len);
        for mode in spec.param_modes { par_ev_bytes.push(mode); }
        for member in 0..(spec.scc_len as i64) {
            packU32Grow(par_ev_bytes, spec.scc_bindings[member]);
            packU32Grow(par_ev_bytes, workerInstanceRef(spec.scc_insts[member]));
        }
        for leaf, at in spec.leaves[..spec.leaves_len] {
            par_ev_bytes.push(leaf.param_idx);
            par_ev_bytes.push(leaf.kind);
            packU32Grow(par_ev_bytes, leaf.word_off as u32);
            packU32Grow(par_ev_bytes, leaf.step);
            packTyGrow(g.types, spec.leaf_tys[at], par_ev_bytes);
        }
    }
    let spec_idx = g.s.worker_specs.len;
    g.s.worker_specs.push(local_spec);
    for si in 0..(spec.scc_len as i64) {
        g.s.worker_map.put(spec.scc_insts[si] as u64, (spec_idx + 1) as u32);
    }
    return spec_idx;
}

// Reads what `addParallelWorkerSpec` wrote and returns the internal function,
// or zero when serial emission would have decided otherwise.
fn replayWorkerSpec(g: Generator&, bytes: const u8[:], pos: i64&, ev_insts: const u32[:], u32_buf: u32[>..]&, u32_len: i64&, fld_buf: wasmty::Field[>..]&, fld_len: i64&) -> u32 {
    if pos + 40 > bytes.len { return 0; }
    let from_external = bytes[pos] != 0;
    var spec = WorkerSpec {
        unit: squid_bytes::get_u32(bytes, pos + 1),
        scc_len: squid_bytes::get_u32(bytes, pos + 5),
        param_count: squid_bytes::get_u32(bytes, pos + 9),
        leaves_len: bytes[pos + 23],
        checked_return: bytes[pos + 20] != 0,
        is_recursive: bytes[pos + 21] != 0,
        keep_ordinary_body: bytes[pos + 22] != 0,
        drop_param: bytes[pos + 17],
        drop_ret_pos: bytes[pos + 18] as! i8,
        drop_word_start: squid_bytes::get_u32(bytes, pos + 13),
        no_scope_alloc: bytes[pos + 19] != 0,
        ..
    };
    for i in 0..16 { spec.param_modes[i] = bytes[pos + 24 + i]; }
    pos += 40;
    if spec.scc_len == 0 || spec.scc_len > 4 || spec.param_count > 16 || spec.leaves_len > 24 ||
        pos + (spec.scc_len as i64) * 8 > bytes.len { return 0; }
    for si in 0..(spec.scc_len as i64) {
        spec.scc_bindings[si] = squid_bytes::get_u32(bytes, pos);
        let instance, known = replayedInstance(ev_insts, squid_bytes::get_u32(bytes, pos + 4));
        if !known { return 0; }
        spec.scc_insts[si] = instance;
        pos += 8;
    }
    for i in 0..(spec.leaves_len as i64) {
        if pos + 10 > bytes.len { return 0; }
        let offset = squid_bytes::get_u32(bytes, pos + 2);
        if offset > 65535 { return 0; }
        spec.leaves[i] = CheckedLeaf { bytes[pos], offset as u16, bytes[pos + 1], squid_bytes::get_u32(bytes, pos + 6) };
        pos += 10;
        var ok = true;
        spec.leaf_tys[i] = unpackTy(g.types, bytes, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
        if !ok { return 0; }
    }
    let id = spec.scc_insts[0];
    if hasWorkerSpec(g, id) {
        // An earlier caller was first. A member of the same group may have
        // started the analysis, which must not have come out differently.
        let spec_idx, si = squid_direct_function::findWorkerSpec(g, id);
        if spec_idx < 0 || workerSpecDigest(g.s.worker_specs[spec_idx]) != workerSpecDigest(spec) { return 0; }
        return g.s.worker_specs[spec_idx].scc_fns[si];
    }
    if from_external && g.s.instances[id].emitted { return 0; }
    for si in 1..(spec.scc_len as i64) {
        let peer .= g.s.instances[spec.scc_insts[si]];
        if peer.inferring || peer.emitted || peer.key.parent != 0 || hasWorkerSpec(g, spec.scc_insts[si]) { return 0; }
    }
    let spec_idx, si = squid_direct_function::registerWorkerSpec(g, id, spec, from_external);
    if spec_idx < 0 { return 0; }
    return g.s.worker_specs[spec_idx].scc_fns[si];
}

// The coordinator's ID for a `workerInstanceRef`.
fn replayedInstance(ev_insts: const u32[:], instance_ref: u32) -> u32, bool {
    if (instance_ref & 0x80000000) == 0 { return instance_ref, true; }
    let index = (instance_ref & 0x7fffffff) as i64;
    if index >= ev_insts.len || ev_insts[index] == PAR_NO_INSTANCE { return 0, false; }
    return ev_insts[index], true;
}

// The function that starts a trace, or with `evacuate` the one that moves
// what a tuple of carries still reaches. The coordinator creates both.
fn requestTraceFn(g: Generator&, root: Ty, evacuate: bool) -> u32 {
    let function = PAR_PROV_BIT | ((par_fn_ev.len - par_job_fn_base) as u32);
    par_fn_ev.push(par_job_ev_count);
    par_job_ev_count += 1;
    par_ev_bytes.push(PAR_EV_TRACE);
    par_ev_bytes.push(if evacuate { 1 } else { 0 });
    packTyGrow(g.types, root, par_ev_bytes);
    return function;
}

// Forgets the registrations of the finished job. Zero means no worker. The
// table keeps its entries, because only this process uses their positions.
fn forgetParallelWorkerSpecs(g: Generator&, first: i64) {
    for at in first..g.s.worker_specs.len {
        let spec = g.s.worker_specs[at];
        for si in 0..(spec.scc_len as i64) { g.s.worker_map.put(spec.scc_insts[si] as u64, 0); }
    }
}

fn hasWorkerSpec(g: const Generator&, id: u32) -> bool {
    let index, known = g.s.worker_map.get(id as u64);
    return known && index != 0;
}

// Everything a caller or body reads from a specialization, without IDs that
// belong to one process. Leaf types follow from the parameter and offset.
fn workerSpecDigest(spec: const WorkerSpec&) -> u64 {
    var hash: u64 = 0xcbf29ce484222325;
    for word in [spec.unit, spec.scc_len, spec.param_count, spec.drop_word_start, spec.drop_param as u32,
        (spec.drop_ret_pos as i32) as! u32, spec.leaves_len as u32, if spec.no_scope_alloc { 1 } else { 0 },
        if spec.checked_return { 1 } else { 0 }, if spec.is_recursive { 1 } else { 0 },
        if spec.keep_ordinary_body { 1 } else { 0 }] {
        hash = (hash ^ (word as u64)) * 0x100000001b3;
    }
    for mode in spec.param_modes { hash = (hash ^ (mode as u64)) * 0x100000001b3; }
    for leaf in spec.leaves[..spec.leaves_len] {
        for word in [leaf.param_idx as u32, leaf.word_off as u32, leaf.kind as u32, leaf.step] {
            hash = (hash ^ (word as u64)) * 0x100000001b3;
        }
    }
    return hash;
}

fn packEnv(types: const wasmty::Types&, head: u32, stop_head: u32, out: u8[>..<]&, full_out: u8&) {
    var nodes: u32[>..<] = [];
    var at = head;
    while at != stop_head && at != 0 {
        nodes.push(at);
        at = types.env_nodes[at].next;
    }
    full_out = if at != stop_head { 1 } else { 0 };
    packU32(out, nodes.len as u32);
    for idx in nodes {
        let en = types.env_nodes[idx];
        packU32(out, en.unit);
        packU32(out, en.ty);
        packU32(out, en.value);
    }
}

fn packEnvGrow(types: const wasmty::Types&, head: u32, stop_head: u32, out: u8[>..]&, full_out: u8&) {
    var nodes: u32[>..<] = [];
    var at = head;
    while at != stop_head && at != 0 {
        nodes.push(at);
        at = types.env_nodes[at].next;
    }
    full_out = if at != stop_head { 1 } else { 0 };
    packU32Grow(out, nodes.len as u32);
    for idx in nodes {
        let en = types.env_nodes[idx];
        packU32Grow(out, en.unit);
        packU32Grow(out, en.ty);
        packTyGrow(types, en.value, out);
    }
}

fn packCallSpec(types: const wasmty::Types&, cs: CallSpec, out: u8[>..<]&) {
    out.push(cs.len);
    out.push(cs.depth);
    out.push(cs.constants_len);
    out.push(cs.effect_vars_len);
    packU32(out, cs.host_ro_mask);
    packU32(out, cs.guest_view_mask);
    packU32(out, cs.threaded.unit);
    if cs.threaded.unit != 0 {
        packU32(out, cs.threaded.arm);
        out.push(cs.threaded.state as u8);
        out.push(cs.threaded.payload as u8);
    }
    out.push(cs.handlers_len);
    for i in 0..cs.handlers_len {
        packU32(out, cs.handlers[i].operation);
        packU32(out, cs.handlers[i].instance);
    }
    for si in 0..(cs.len as i64) {
        let sl = cs.slots[si];
        out.push(sl.param_idx);
        out.push(sl.word_off);
        out.push(sl.kind);
        out.push(sl.cap_count);
        packU32(out, sl.unit);
        packU32(out, sl.id);
        packU32(out, sl.full_ty);
        for ci in 0..(sl.cap_count as i64) {
            packU32(out, sl.cap_tys[ci]);
            packU32(out, sl.cap_bindings[ci]);
        }
        var dummy_full: u8 = 0;
        packEnv(types, sl.lambda_env.head, 0, out, dummy_full);
    }
    for ci in 0..(cs.constants_len as i64) {
        out.push(cs.constants[ci].param_idx);
        packU32(out, cs.constants[ci].value);
    }
    out.push(cs.const_recs_len);
    for ri in 0..(cs.const_recs_len as i64) {
        out.push(cs.const_recs[ri].param_idx);
        packU32(out, cs.const_recs[ri].unit);
        packU32(out, cs.const_recs[ri].binding);
    }
    for ei in 0..(cs.effect_vars_len as i64) {
        packU32(out, cs.effect_var_ids[ei]);
        packU32(out, cs.effect_var_tys[ei]);
    }
}

fn packCallSpecGrow(types: const wasmty::Types&, cs: CallSpec, out: u8[>..]&) {
    out.push(cs.len);
    out.push(cs.depth);
    out.push(cs.constants_len);
    out.push(cs.effect_vars_len);
    packU32Grow(out, cs.host_ro_mask);
    packU32Grow(out, cs.guest_view_mask);
    packU32Grow(out, cs.threaded.unit);
    if cs.threaded.unit != 0 {
        packU32Grow(out, cs.threaded.arm);
        out.push(cs.threaded.state as u8);
        out.push(cs.threaded.payload as u8);
    }
    out.push(cs.handlers_len);
    for i in 0..cs.handlers_len {
        packTyGrow(types, cs.handlers[i].operation, out);
        packU32Grow(out, workerInstanceRef(cs.handlers[i].instance));
    }
    for si in 0..(cs.len as i64) {
        let sl = cs.slots[si];
        out.push(sl.param_idx);
        out.push(sl.word_off);
        out.push(sl.kind);
        out.push(sl.cap_count);
        packU32Grow(out, sl.unit);
        packU32Grow(out, sl.id);
        packTyGrow(types, sl.full_ty, out);
        for ci in 0..(sl.cap_count as i64) {
            packTyGrow(types, sl.cap_tys[ci], out);
            packU32Grow(out, sl.cap_bindings[ci]);
        }
        var dummy_full: u8 = 0;
        packEnvGrow(types, sl.lambda_env.head, 0, out, dummy_full);
    }
    for ci in 0..(cs.constants_len as i64) {
        out.push(cs.constants[ci].param_idx);
        packU32Grow(out, cs.constants[ci].value);
    }
    out.push(cs.const_recs_len);
    for ri in 0..(cs.const_recs_len as i64) {
        out.push(cs.const_recs[ri].param_idx);
        packU32Grow(out, cs.const_recs[ri].unit);
        packU32Grow(out, cs.const_recs[ri].binding);
    }
    for ei in 0..(cs.effect_vars_len as i64) {
        packU32Grow(out, cs.effect_var_ids[ei]);
        packTyGrow(types, cs.effect_var_tys[ei], out);
    }
}

fn unpackCallSpec(
    types: wasmty::Types&,
    pkt: const u8[:],
    pos: i64&,
    ok: bool&,
    u32_buf: u32[>..]&,
    u32_len: i64&,
    fld_buf: wasmty::Field[>..]&,
    fld_len: i64&,
    eu: u32[>..<]&,
    et: u32[>..<]&,
    ev: Ty[>..<]&,
    synced_ids: bool,
) -> CallSpec {
    var cs = CallSpec {};
    if pos + 12 > pkt.len { ok = false; return cs; }
    cs.len = pkt[pos];
    cs.depth = pkt[pos + 1];
    cs.constants_len = pkt[pos + 2];
    cs.effect_vars_len = pkt[pos + 3];
    cs.host_ro_mask = squid_bytes::get_u32(pkt, pos + 4);
    cs.guest_view_mask = squid_bytes::get_u32(pkt, pos + 8);
    pos += 12;
    if pos + 4 > pkt.len { ok = false; return cs; }
    cs.threaded.unit = squid_bytes::get_u32(pkt, pos);
    pos += 4;
    if cs.threaded.unit != 0 {
        if pos + 6 > pkt.len { ok = false; return cs; }
        cs.threaded.arm = squid_bytes::get_u32(pkt, pos);
        cs.threaded.state = pkt[pos + 4];
        cs.threaded.payload = pkt[pos + 5];
        pos += 6;
        if cs.threaded.arm == 0 || cs.threaded.state == 0 || cs.threaded.state >= wasmty::never ||
            cs.threaded.payload >= wasmty::never { ok = false; return cs; }
    }
    if pos >= pkt.len { ok = false; return cs; }
    cs.handlers_len = pkt[pos];
    pos += 1;
    if cs.len > 8 || cs.constants_len > 4 || cs.effect_vars_len > 8 || cs.handlers_len > 16 { ok = false; return cs; }
    for i in 0..cs.handlers_len {
        let operation = if synced_ids { readSyncTy(pkt, pos, ok) } else { unpackTy(types, pkt, pos, ok, u32_buf, u32_len, fld_buf, fld_len) };
        if !ok || pos + 4 > pkt.len { ok = false; return cs; }
        var instance = squid_bytes::get_u32(pkt, pos);
        if synced_ids { instance = parentToWorkerInst(instance); }
        cs.handlers[i] = HandlerTarget { operation, instance };
        pos += 4;
    }
    for si in 0..(cs.len as i64) {
        if pos + 12 > pkt.len { ok = false; return cs; }
        var sl = ClosureSpecSlot {
            param_idx: pkt[pos],
            word_off: pkt[pos + 1],
            kind: pkt[pos + 2],
            cap_count: pkt[pos + 3],
            unit: squid_bytes::get_u32(pkt, pos + 4),
            id: squid_bytes::get_u32(pkt, pos + 8),
        };
        pos += 12;
        if sl.cap_count > 4 { ok = false; return cs; }
        sl.full_ty = if synced_ids { readSyncTy(pkt, pos, ok) } else { unpackTy(types, pkt, pos, ok, u32_buf, u32_len, fld_buf, fld_len) };
        if !ok { return cs; }
        for ci in 0..(sl.cap_count as i64) {
            sl.cap_tys[ci] = if synced_ids { readSyncTy(pkt, pos, ok) } else { unpackTy(types, pkt, pos, ok, u32_buf, u32_len, fld_buf, fld_len) };
            if !ok || pos + 4 > pkt.len { ok = false; return cs; }
            sl.cap_bindings[ci] = squid_bytes::get_u32(pkt, pos);
            pos += 4;
        }
        if pos + 4 > pkt.len { ok = false; return cs; }
        let elen = squid_bytes::get_u32(pkt, pos) as i64;
        pos += 4;
        eu.clear();
        et.clear();
        ev.clear();
        for ei in 0..elen {
            if pos + 8 > pkt.len { ok = false; return cs; }
            eu.push(squid_bytes::get_u32(pkt, pos));
            et.push(squid_bytes::get_u32(pkt, pos + 4));
            pos += 8;
            let v = if synced_ids { readSyncTy(pkt, pos, ok) } else { unpackTy(types, pkt, pos, ok, u32_buf, u32_len, fld_buf, fld_len) };
            if !ok { return cs; }
            ev.push(v);
        }
        var lenv = Env {};
        var ri = elen;
        while ri > 0 {
            ri -= 1;
            types.envPut(lenv, eu[ri], et[ri], ev[ri]);
        }
        sl.lambda_env = lenv;
        cs.slots[si] = sl;
    }
    for ci in 0..(cs.constants_len as i64) {
        if pos + 5 > pkt.len { ok = false; return cs; }
        cs.constants[ci] = ConstantArgument { param_idx: pkt[pos], value: squid_bytes::get_u32(pkt, pos + 1) };
        pos += 5;
    }
    if pos >= pkt.len { ok = false; return cs; }
    cs.const_recs_len = pkt[pos];
    pos += 1;
    if cs.const_recs_len > 4 { ok = false; return cs; }
    for ri in 0..(cs.const_recs_len as i64) {
        if pos + 9 > pkt.len { ok = false; return cs; }
        cs.const_recs[ri] = ConstRecordArgument {
            param_idx: pkt[pos],
            unit: squid_bytes::get_u32(pkt, pos + 1),
            binding: squid_bytes::get_u32(pkt, pos + 5),
        };
        pos += 9;
    }
    for ei in 0..(cs.effect_vars_len as i64) {
        if pos + 4 > pkt.len { ok = false; return cs; }
        cs.effect_var_ids[ei] = squid_bytes::get_u32(pkt, pos);
        pos += 4;
        cs.effect_var_tys[ei] = if synced_ids { readSyncTy(pkt, pos, ok) } else { unpackTy(types, pkt, pos, ok, u32_buf, u32_len, fld_buf, fld_len) };
        if !ok { return cs; }
    }
    return cs;
}

// Only send the concrete request. Rebuild the environment when replay
// first encounters it, after any earlier request for the same key.
fn requestConstant(g: Generator&, key: InstanceKey, env: Env, unused_holes: bool, site_unit: u32, site_id: u32) -> u32 {
    let ev_idx = par_job_ev_count;
    par_job_ev_count += 1;
    par_infer = true;
    par_ev_bytes.push(PAR_EV_INFER_CONSTANT);
    packU32Grow(par_ev_bytes, key.unit);
    packU32Grow(par_ev_bytes, key.id);
    packU32Grow(par_ev_bytes, key.evidence_context);
    packU32Grow(par_ev_bytes, site_unit);
    packU32Grow(par_ev_bytes, site_id);
    par_ev_bytes.push(if unused_holes { 1 } else { 0 });
    packTyGrow(g.types, key.ty, par_ev_bytes);
    return pushProvisionalInstance(g, key, env, Tys {}, key.ty, false, Tys {}, unused_holes, site_unit, ev_idx);
}

fn addParallelNamed(g: Generator&, key: InstanceKey, env: Env, parameters: Tys, result: Ty, unused_holes: bool, site_unit: u32) -> u32 {
    let ev_idx = par_job_ev_count;
    par_job_ev_count += 1;
    par_ev_bytes.push(PAR_EV_NAMED);
    packU32Grow(par_ev_bytes, key.unit);
    packU32Grow(par_ev_bytes, key.id);
    packTyGrow(g.types, key.ty, par_ev_bytes);
    par_ev_bytes.push(if unused_holes { 1 } else { 0 });
    packU32Grow(par_ev_bytes, site_unit);
    packU32Grow(par_ev_bytes, key.parent);
    packU32Grow(par_ev_bytes, key.evidence_context);
    var dummy_full: u8 = 0;
    packEnvGrow(g.types, env.head, 0, par_ev_bytes, dummy_full);
    packU32Grow(par_ev_bytes, parameters.len);
    for pi in 0..(parameters.len as i64) {
        packTyGrow(g.types, g.s.tys[parameters.start + pi], par_ev_bytes);
    }
    packTyGrow(g.types, result, par_ev_bytes);
    return pushProvisionalInstance(g, key, env, parameters, result, false, Tys {}, unused_holes, site_unit, ev_idx);
}

fn addParallelNamedSpec(g: Generator&, base_key: InstanceKey, call_spec: CallSpec, limit: u8, env: Env, parameters: Tys, result: Ty, unused_holes: bool, site_unit: u32) -> u32 {
    let ev_idx = par_job_ev_count;
    par_job_ev_count += 1;
    par_ev_bytes.push(PAR_EV_NAMED_SPEC);
    packU32Grow(par_ev_bytes, base_key.unit);
    packU32Grow(par_ev_bytes, base_key.id);
    packTyGrow(g.types, base_key.ty, par_ev_bytes);
    par_ev_bytes.push(if unused_holes { 1 } else { 0 });
    par_ev_bytes.push(limit);
    packU32Grow(par_ev_bytes, site_unit);
    packU32Grow(par_ev_bytes, base_key.evidence_context);
    packCallSpecGrow(g.types, call_spec, par_ev_bytes);
    let prov_key = InstanceKey { InstanceKind.named, base_key.unit, base_key.id, base_key.ty, 0x80000000 | ev_idx, base_key.evidence_context };
    return pushProvisionalInstance(g, prov_key, env, parameters, result, false, Tys {}, unused_holes, site_unit, ev_idx);
}

// The worker calls the ordinary instance, because `target` has no
// specializations left. Replay checks that serial emission would do the same.
fn recordRefusedSpec(g: Generator&, target: BindingRef, ty: Ty, call_spec: CallSpec, limit: u8, evidence_context: u32) {
    par_job_ev_count += 1;
    par_ev_bytes.push(PAR_EV_REFUSED_SPEC);
    packU32Grow(par_ev_bytes, target.unit);
    packU32Grow(par_ev_bytes, target.binding);
    packTyGrow(g.types, ty, par_ev_bytes);
    par_ev_bytes.push(limit);
    packU32Grow(par_ev_bytes, evidence_context);
    packCallSpecGrow(g.types, call_spec, par_ev_bytes);
}

fn addParallelPartial(g: Generator&, key: InstanceKey, parameters: Tys, result: Ty, captures: Tys, site_unit: u32) -> u32 {
    let ev_idx = par_job_ev_count;
    par_job_ev_count += 1;
    par_ev_bytes.push(PAR_EV_PARTIAL);
    par_ev_bytes.push(kindCode(key.kind) as! u8);
    packU32Grow(par_ev_bytes, key.unit);
    packU32Grow(par_ev_bytes, key.id);
    packTyGrow(g.types, key.ty, par_ev_bytes);
    packU32Grow(par_ev_bytes, key.parent);
    packU32Grow(par_ev_bytes, key.evidence_context);
    packU32Grow(par_ev_bytes, site_unit);
    return pushProvisionalInstance(g, key, Env {}, parameters, result, true, captures, false, site_unit, ev_idx);
}

// Whether values of a type with this tag are owners of an array.
fn isOwnerTag(tag: wasmty::Tag) -> bool { return tag == wasmty::Tag.array || tag == wasmty::Tag.packed || tag == wasmty::Tag.seq; }

fn addParallelPool(g: Generator&, key: InstanceKey, ty: Ty, site_unit: u32) -> u32 {
    let ev_idx = par_job_ev_count;
    par_job_ev_count += 1;
    par_ev_bytes.push(PAR_EV_POOL);
    packU32Grow(par_ev_bytes, key.unit);
    packU32Grow(par_ev_bytes, key.id);
    packTyGrow(g.types, ty, par_ev_bytes);
    packU32Grow(par_ev_bytes, site_unit);
    return pushProvisionalInstance(g, key, Env {}, Tys {}, ty, false, Tys {}, false, site_unit, ev_idx);
}

// A worker may inline code from another unit. The site names the unit
// owning the closure, while the parent supplies the base type environment.
// A provisional parent has no coordinator ID yet, so retry that body there.
fn addParallelLambda(g: Generator&, key: InstanceKey, env: Env, parameters: Tys, result: Ty,
                     captures: Tys, site_unit: u32, poly_start: i64) -> u32 {
    var parent = key.parent;
    var orig_head: u32 = 0;
    if parent != 0xffffffff {
        orig_head = g.s.instances[parent].env.head;
        parent = workerToParentInst(parent);
        if parent == 0xffffffff { g.s.parallel_aborted = true; }
    }
    let ev_idx = par_job_ev_count;
    par_job_ev_count += 1;
    par_ev_bytes.push(PAR_EV_LAMBDA);
    packU32Grow(par_ev_bytes, key.unit);
    packU32Grow(par_ev_bytes, key.id);
    packTyGrow(g.types, key.ty, par_ev_bytes);
    packU32Grow(par_ev_bytes, parent);
    packU32Grow(par_ev_bytes, key.evidence_context);
    packU32Grow(par_ev_bytes, site_unit);
    var full_env: u8 = 0;
    var env_nodes: u32[>..<] = [];
    var at = env.head;
    while at != orig_head && at != 0 {
        env_nodes.push(at);
        at = g.types.env_nodes[at].next;
    }
    if at != orig_head { full_env = 1; }
    par_ev_bytes.push(full_env);
    packU32Grow(par_ev_bytes, env_nodes.len as u32);
    for idx in env_nodes {
        let en = g.types.env_nodes[idx];
        packU32Grow(par_ev_bytes, en.unit);
        packU32Grow(par_ev_bytes, en.ty);
        packTyGrow(g.types, en.value, par_ev_bytes);
    }
    packU32Grow(par_ev_bytes, captures.len);
    for ci in 0..(captures.len as i64) {
        packTyGrow(g.types, g.s.tys[captures.start + ci], par_ev_bytes);
    }
    packU32Grow(par_ev_bytes, (par_parent_poly.len - poly_start) as u32);
    for pi in poly_start..par_parent_poly.len {
        let captured = par_parent_poly[pi];
        packU32Grow(par_ev_bytes, captured.binding);
        packU32Grow(par_ev_bytes, captured.init_node);
    }
    return pushProvisionalInstance(g, key, env, parameters, result, true, captures, false, site_unit, ev_idx);
}

struct SharedSnapshot {
    imports_len: i64 = 0,
    globals_len: i64 = 0,
    exports_len: i64 = 0,
    host_slots: u32 = 0,
    has_memory: bool = false,
    data_len: i64 = 0,
    customs_len: i64 = 0,
    queue_len: i64 = 0,
    traps_len: i64 = 0,
    effect_ids_count: u32 = 0,
    host_imports_count: u32 = 0,
    pool_order_len: i64 = 0,
    static_strings_len: i64 = 0,
    persist_rec_count: u32 = 0,
    deep_copy_count: u32 = 0,
    failures_len: i64 = 0,
    staged_dep_len: i64 = 0,
    staged_digest: u64 = 0,
    has_rt: bool = false,
    exported_storage: bool = false,
    trap_closures: u32 = 0,
    reloc_staged: bool = false,
    call_specs_len: i64 = 0,
    par_workers_len: i64 = 0,
    par_batch_workers_len: i64 = 0,
    sys_split_workers_len: i64 = 0,
}

fn takeSnapshot(g: const Generator&) -> SharedSnapshot {
    return SharedSnapshot {
        imports_len: g.module.imports.len,
        globals_len: g.module.globals.len,
        exports_len: g.module.exports.len,
        host_slots: g.module.host_slots,
        has_memory: g.module.has_memory,
        data_len: g.module.data.len,
        customs_len: g.module.customs.len,
        queue_len: g.s.queue.len,
        traps_len: g.s.traps.len,
        effect_ids_count: g.s.effect_ids.count,
        host_imports_count: g.s.host_imports.count,
        pool_order_len: g.s.pool_order.len,
        static_strings_len: g.s.static_strings.len,
        persist_rec_count: g.s.persist_rec_helpers.count,
        deep_copy_count: g.s.deep_copy_helpers.count,
        failures_len: g.s.failures.len,
        staged_dep_len: g.s.staged_dep_units.len,
        staged_digest: g.s.staged_value_digest,
        has_rt: g.s.has_rt,
        exported_storage: g.s.exported_storage,
        trap_closures: g.s.trap_closures,
        reloc_staged: reloc::hasStagedFlag(),
        call_specs_len: g.s.call_specs.len,
        par_workers_len: g.s.par_workers.len,
        par_batch_workers_len: g.s.par_batch_workers.len,
        sys_split_workers_len: g.s.sys_split_workers.len,
    };
}

fn sameSnapshot(a: SharedSnapshot, b: SharedSnapshot) -> bool {
    return a.imports_len == b.imports_len &&
        a.globals_len == b.globals_len &&
        a.exports_len == b.exports_len &&
        a.host_slots == b.host_slots &&
        a.has_memory == b.has_memory &&
        a.data_len == b.data_len &&
        a.customs_len == b.customs_len &&
        a.queue_len == b.queue_len &&
        a.traps_len == b.traps_len &&
        a.effect_ids_count == b.effect_ids_count &&
        a.host_imports_count == b.host_imports_count &&
        a.pool_order_len == b.pool_order_len &&
        a.static_strings_len == b.static_strings_len &&
        a.persist_rec_count == b.persist_rec_count &&
        a.deep_copy_count == b.deep_copy_count &&
        a.failures_len == b.failures_len &&
        a.staged_dep_len == b.staged_dep_len &&
        a.staged_digest == b.staged_digest &&
        a.has_rt == b.has_rt &&
        a.exported_storage == b.exported_storage &&
        a.trap_closures == b.trap_closures &&
        a.reloc_staged == b.reloc_staged &&
        a.call_specs_len == b.call_specs_len &&
        a.par_workers_len == b.par_workers_len &&
        a.par_batch_workers_len == b.par_batch_workers_len &&
        a.sys_split_workers_len == b.sys_split_workers_len;
}

fn allKindFromCode(code: u8) -> InstanceKind, bool {
    if code == 0 { return InstanceKind.named, true; }
    if code == 1 { return InstanceKind.lambda, true; }
    if code == 2 { return InstanceKind.partial, true; }
    if code == 3 { return InstanceKind.primitive, true; }
    if code == 4 { return InstanceKind.constructor, true; }
    if code == 5 { return InstanceKind.host, true; }
    if code == 6 { return InstanceKind.pool, true; }
    if code == 7 { return InstanceKind.trap, true; }
    if code == 8 { return InstanceKind.operation, true; }
    if code == 9 { return InstanceKind.state_get, true; }
    if code == 10 { return InstanceKind.state_set, true; }
    return InstanceKind.named, false;
}

fn kindFromCode(code: u8) -> InstanceKind, bool {
    if code == 2 { return InstanceKind.partial, true; }
    if code == 3 { return InstanceKind.primitive, true; }
    if code == 4 { return InstanceKind.constructor, true; }
    if code == 8 { return InstanceKind.operation, true; }
    return InstanceKind.named, false;
}

struct EmitPool {
    handle: u64 = 0,
    width: i64 = 0,
    leader_count: i64 = 0,
    pids: u32[16] = [0; 16],
    stream_base: i64 = 0,
    base_types: i64 = 0,
    base_spellings: i64 = 0,
    base_insts: i64 = 0,
    synced_types: i64 = 0,
    synced_spellings: i64 = 0,
    synced_sigs: i64 = 0,
    synced_pool_words: i64 = 0,
    synced_insts: i64 = 0,
    synced_index_nodes: i64 = 0,
    synced_aux: i64 = 0,
    synced_poly: i64 = 0,
    synced_call_specs: i64 = 0,
    synced_rodata_entries: i64 = 0,
    synced_rodata_map: i64 = 0,
    synced_rodata_fields: i64 = 0,
    synced_static_strings: i64 = 0,
    synced_spec_targets: i64 = 0,
    synced_worker_specs: i64 = 0,
    has_rt: bool = false,
    has_memory: bool = false,
    host_slots: u32 = 0,
    exported_storage: bool = false,
}

var deferred_emit_pool = EmitPool {};

fn stopEmitPoolAsync(pool: EmitPool&) {
    if pool.handle == 0 { return; }
    reapDeferredEmitPool();
    squid_native::emit_pool_stop(pool.handle);
    deferred_emit_pool = pool;
    pool = EmitPool {};
    par_track_aux = false;
}

fn reapDeferredEmitPool() {
    if deferred_emit_pool.handle == 0 { return; }
    closeEmitPool(deferred_emit_pool);
}

fn closeEmitPool(pool: EmitPool&) {
    if pool.handle == 0 { return; }
    squid_native::emit_pool_stop(pool.handle);
    for i in 0..pool.leader_count {
        let pid = pool.pids[i];
        if pid != 0 {
            if !squid_native::wait_success(pid) {
                squid_native::persist_kill_child(pid);
                squid_native::wait_success(pid);
            }
            pool.pids[i] = 0;
        }
    }
    squid_native::emit_pool_close(pool.handle);
    pool.handle = 0;
    pool.width = 0;
    pool.leader_count = 0;
    pool.stream_base = 0;
    par_track_aux = false;
}

fn packSyncDelta(g: const Generator&, pool: EmitPool&, out: u8[>..<]&) {
    out.clear();
    par_base_types = pool.base_types;
    par_base_spellings = pool.base_spellings;
    // 0a. New field name spellings (deduplicated once per wave).
    let sp_count = g.types.spellings.len - pool.synced_spellings;
    packU32(out, sp_count as u32);
    for si in pool.synced_spellings..g.types.spellings.len {
        let sp = g.types.spelling(si as u32);
        packU32(out, sp.len as u32);
        out.append(sp);
    }
    pool.synced_spellings = g.types.spellings.len;
    // 0b. New type nodes in topological order (deduplicated once per wave).
    let ty_count = g.types.nodes.len - pool.synced_types;
    packU32(out, ty_count as u32);
    for ti in pool.synced_types..g.types.nodes.len {
        let n = g.types.node(ti as u32);
        out.push(wasmty::tagCode(n.tag) as! u8);
        match n.tag {
            unit, boolean, u32_, f32_, u8_, i32_, u64_, i64_, f64_, i8_, u16_, i16_, never => {},
            domain => {
                for wi in 0..7 { packU32(out, g.types.words[n.a + wi]); }
            },
            array, view => {
                packU32(out, n.b);
                packU32(out, n.a);
            },
            packed, seq, ref, link, provider, cell => {
                packU32(out, n.a);
            },
            function => {
                packU32(out, n.a);
                packU32(out, n.b);
            },
            tuple => {
                packU32(out, n.b);
                for wi in 0..(n.b as i64) { packU32(out, g.types.words[n.a + wi]); }
            },
            state_provider => {
                packU32(out, g.types.words[n.a]);
                packU32(out, g.types.words[n.a + 1]);
                packU32(out, g.types.words[n.a + 2]);
            },
            nominal => {
                packU32(out, g.types.words[n.a]);
                packU32(out, g.types.words[n.a + 1]);
                packU32(out, n.b);
                for wi in 0..(n.b as i64) { packU32(out, g.types.words[n.a + 2 + wi]); }
            },
            record => {
                packU32(out, n.b);
                for wi in 0..(n.b as i64) {
                    let fld = g.types.recordField(ti as u32, wi);
                    packU32(out, fld.name);
                    packU32(out, fld.ty);
                }
            },
        }
    }
    pool.synced_types = g.types.nodes.len;
    // 1. New signatures.
    let sig_count = g.module.signatures.len - pool.synced_sigs;
    packU32(out, sig_count as u32);
    for si in pool.synced_sigs..g.module.signatures.len {
        let s = g.module.signatures[si];
        let ps = wasm::types(g.module, s.params);
        let rs = wasm::types(g.module, s.results);
        packU32(out, ps.len as u32);
        out.append(ps);
        packU32(out, rs.len as u32);
        out.append(rs);
    }
    pool.synced_sigs = g.module.signatures.len;
    // 2. New pool_words.
    let pw_count = g.s.pool_words.len - pool.synced_pool_words;
    packU32(out, pw_count as u32);
    for pi in pool.synced_pool_words..g.s.pool_words.len {
        packU32(out, g.s.pool_words[pi]);
    }
    pool.synced_pool_words = g.s.pool_words.len;
    // 3. New instances.
    let old_insts = pool.synced_insts;
    let inst_count = g.s.instances.len - old_insts;
    packU32(out, inst_count as u32);
    for p_id in old_insts..g.s.instances.len {
        let inst = g.s.instances[p_id];
        out.push(kindCode(inst.key.kind) as! u8);
        packU32(out, inst.key.unit);
        packU32(out, inst.key.id);
        packU32(out, inst.key.ty);
        packU32(out, inst.key.parent);
        packU32(out, inst.key.evidence_context);
        packU32(out, inst.function);
        packU32(out, inst.slot);
        packU32(out, inst.site);
        packU32(out, inst.pool_offset);
        var flags: u8 = 0;
        if inst.closure { flags |= 1; }
        if inst.unused_holes { flags |= 2; }
        if inst.emitted { flags |= 4; }
        out.push(flags);
        packU32(out, inst.result);
        packU32(out, inst.parameters.len);
        for ti in 0..(inst.parameters.len as i64) {
            packU32(out, g.s.tys[inst.parameters.start + ti]);
        }
        packU32(out, inst.captures.len);
        for ci in 0..(inst.captures.len as i64) {
            packU32(out, g.s.tys[inst.captures.start + ci]);
        }
        var dummy_full: u8 = 0;
        packEnv(g.types, inst.env.head, 0, out, dummy_full);
    }
    pool.synced_insts = g.s.instances.len;
    // 4. Extra alias index_nodes (e.g. from inferResult).
    let alias_count_pos = out.len;
    packU32(out, 0);
    var alias_count: u32 = 0;
    for ii in pool.synced_index_nodes..g.s.index_nodes.len {
        let node = g.s.index_nodes[ii];
        if (node.value as i64) < old_insts || !sameKey(node.key, g.s.instances[node.value].key) {
            out.push(kindCode(node.key.kind) as! u8);
            packU32(out, node.key.unit);
            packU32(out, node.key.id);
            packU32(out, node.key.ty);
            packU32(out, node.key.parent);
            packU32(out, node.key.evidence_context);
            packU32(out, node.value);
            alias_count += 1;
        }
    }
    out[alias_count_pos] = alias_count as! u8;
    out[alias_count_pos + 1] = (alias_count >> 8) as! u8;
    out[alias_count_pos + 2] = (alias_count >> 16) as! u8;
    out[alias_count_pos + 3] = (alias_count >> 24) as! u8;
    pool.synced_index_nodes = g.s.index_nodes.len;
    // 5. Aux maps (effect_ids, deep_copy_helpers, persist_rec_helpers).
    let aux_count = par_parent_aux.len - pool.synced_aux;
    packU32(out, aux_count as u32);
    for ai in pool.synced_aux..par_parent_aux.len {
        let a = par_parent_aux[ai];
        out.push(a.kind);
        packU32(out, a.ty);
        packU32(out, a.val);
    }
    pool.synced_aux = par_parent_aux.len;
    // 6. Poly captures.
    let poly_count = par_parent_poly.len - pool.synced_poly;
    packU32(out, poly_count as u32);
    for pi in pool.synced_poly..par_parent_poly.len {
        let p = par_parent_poly[pi];
        packU32(out, p.target_inst);
        packU32(out, p.binding);
        packU32(out, p.init_node);
    }
    pool.synced_poly = par_parent_poly.len;
    // 7. New CallSpecs.
    let cs_count = g.s.call_specs.len - pool.synced_call_specs;
    packU32(out, cs_count as u32);
    for ci in pool.synced_call_specs..g.s.call_specs.len {
        packCallSpec(g.types, g.s.call_specs[ci], out);
    }
    pool.synced_call_specs = g.s.call_specs.len;
    // 8. New rodata entries, rodata_map delta, and rodata_fields delta.
    let ro_count = g.s.rodata_entries.len - pool.synced_rodata_entries;
    packU32(out, g.s.ss_static_cursor);
    packU32(out, ro_count as u32);
    for ri in pool.synced_rodata_entries..g.s.rodata_entries.len {
        let re = g.s.rodata_entries[ri];
        packU32(out, re.addr);
        packU32(out, re.count);
        packU32(out, re.byte_len);
        packU32(out, re.elem_ty);
        packU32(out, re.step);
        let has_bytes = re.byte_len <= 16 && re.data_start != 0xffffffff &&
            ((re.data_start as i64) + (re.byte_len as i64) <= g.module.data.len);
        out.push(if has_bytes { 1 } else { 0 });
        if has_bytes {
            let ds = re.data_start as i64;
            out.append(g.module.data[ds..ds + (re.byte_len as i64)]);
        }
    }
    pool.synced_rodata_entries = g.s.rodata_entries.len;
    let rm_count = par_parent_rodata_keys.len - pool.synced_rodata_map;
    packU32(out, rm_count as u32);
    for rmi in pool.synced_rodata_map..par_parent_rodata_keys.len {
        packU64(out, par_parent_rodata_keys[rmi]);
        packU32(out, par_parent_rodata_vals[rmi]);
    }
    pool.synced_rodata_map = par_parent_rodata_keys.len;
    let rf_count = g.s.rodata_fields.len - pool.synced_rodata_fields;
    packU32(out, rf_count as u32);
    for rfi in pool.synced_rodata_fields..g.s.rodata_fields.len {
        let rf = g.s.rodata_fields[rfi];
        packU32(out, rf.unit);
        packU32(out, rf.binding);
        packU32(out, rf.field_name);
        packU32(out, rf.entry_idx);
    }
    pool.synced_rodata_fields = g.s.rodata_fields.len;
    // 8s. New interned static strings.
    let ss_count = g.s.static_strings.len - pool.synced_static_strings;
    packU32(out, ss_count as u32);
    for ssi in pool.synced_static_strings..g.s.static_strings.len {
        let sse = g.s.static_strings[ssi];
        packU32(out, sse.slot);
        packU32(out, sse.addr);
        packU32(out, sse.byte_len);
        if sse.byte_len > 0 {
            let ds = sse.data_start as i64;
            out.append(g.module.data[ds..ds + (sse.byte_len as i64)]);
        }
    }
    pool.synced_static_strings = g.s.static_strings.len;
    // 8a. One entry for each specialization taken from a function's budget.
    packU32(out, (par_parent_spec_targets.len - pool.synced_spec_targets) as u32);
    for target in par_parent_spec_targets[pool.synced_spec_targets..] { packU64(out, target); }
    pool.synced_spec_targets = par_parent_spec_targets.len;
    // 8b. New WorkerSpecs.
    let ws_count = g.s.worker_specs.len - pool.synced_worker_specs;
    packU32(out, ws_count as u32);
    for wsi in pool.synced_worker_specs..g.s.worker_specs.len {
        let ws = g.s.worker_specs[wsi];
        packU32(out, ws.unit);
        packU32(out, ws.scc_len);
        packU32(out, ws.param_count);
        packU32(out, ws.drop_word_start);
        out.push(ws.drop_param);
        out.push(ws.drop_ret_pos as! u8);
        out.push(if ws.no_scope_alloc { 1 } else { 0 });
        for si in 0..(ws.scc_len as i64) {
            packU32(out, ws.scc_bindings[si]);
            packU32(out, ws.scc_insts[si]);
            packU32(out, ws.scc_fns[si]);
        }
        for mode in ws.param_modes { out.push(mode); }
        out.push(if ws.checked_return { 1 } else { 0 });
        out.push(if ws.is_recursive { 1 } else { 0 });
        out.push(if ws.keep_ordinary_body { 1 } else { 0 });
        out.push(ws.leaves_len);
        for leaf, i in ws.leaves[..ws.leaves_len] {
            out.push(leaf.param_idx);
            out.push(leaf.kind);
            packU32(out, leaf.word_off);
            packU32(out, leaf.step);
            packU32(out, ws.leaf_tys[i]);
        }
    }
    pool.synced_worker_specs = g.s.worker_specs.len;
}

fn pushStreamChunk(
    g: const Generator&,
    pool: EmitPool&,
    chunk_start: i64,
    chunk_end: i64,
    need_head: bool,
    sync_buf: u8[>..<]&,
    q_slots: u32[>..<]&,
    p_insts: u32[>..<]&,
) -> bool {
    let wcount = chunk_end - chunk_start;
    if wcount <= 0 { return true; }
    q_slots.clear();
    p_insts.clear();
    // When the coordinator is waiting on chunk_start, dispatch it first so one
    // worker immediately unblocks the in-order replay loop, followed by up to
    // (width - 1) heaviest outliers. Otherwise prioritize up to `width` heavy
    // outliers first so large bodies start as early as possible.
    let start_wi: i64 = if need_head { 1 } else { 0 };
    let max_heavy = if need_head { pool.width - 1 } else { pool.width };
    let heavy_cap = min(24, max(0, min(wcount - start_wi, max_heavy)));
    var heavy_q: u32[24] = [0; 24];
    var heavy_w: u32[24] = [0; 24];
    var heavy_n: i64 = 0;
    if heavy_cap > 0 && wcount > pool.width {
        for wi in start_wi..wcount {
            let w = bodyWeight(g, g.s.queue[chunk_start + wi]);
            if w < 1024 { continue; }
            if heavy_n < heavy_cap || w > heavy_w[heavy_n - 1] {
                var pos = if heavy_n < heavy_cap { heavy_n } else { heavy_n - 1 };
                if heavy_n < heavy_cap { heavy_n += 1; }
                while pos > 0 && w > heavy_w[pos - 1] {
                    heavy_w[pos] = heavy_w[pos - 1];
                    heavy_q[pos] = heavy_q[pos - 1];
                    pos -= 1;
                }
                heavy_w[pos] = w;
                heavy_q[pos] = wi as u32;
            }
        }
    }
    var is_heavy: bool[>..<] = [];
    if heavy_n > 0 {
        is_heavy.resize(wcount, false);
        for hi in 0..heavy_n { is_heavy[heavy_q[hi] as i64] = true; }
    }
    if need_head {
        q_slots.push((chunk_start - pool.stream_base) as u32);
        p_insts.push(g.s.queue[chunk_start]);
    }
    for hi in 0..heavy_n {
        let wi = heavy_q[hi] as i64;
        q_slots.push((chunk_start + wi - pool.stream_base) as u32);
        p_insts.push(g.s.queue[chunk_start + wi]);
    }
    for wi in start_wi..wcount {
        if heavy_n > 0 && is_heavy[wi] { continue; }
        q_slots.push((chunk_start + wi - pool.stream_base) as u32);
        p_insts.push(g.s.queue[chunk_start + wi]);
    }
    packSyncDelta(g, pool, sync_buf);
    var empty_sync: u8[1] = [0];
    if sync_buf.len != 0 {
        return squid_native::emit_pool_push_chunk(pool.handle, sync_buf[0], sync_buf.len as u64, q_slots[0], p_insts[0], wcount as u32);
    }
    return squid_native::emit_pool_push_chunk(pool.handle, empty_sync[0], 0, q_slots[0], p_insts[0], wcount as u32);
}

fn bodyWeight(g: const Generator&, id: u32) -> u32 {
    let inst = g.s.instances[id];
    if !g.hasUnit(inst.key.unit) { return 1; }
    let m .= g.units[inst.key.unit - 1];
    if inst.key.kind == InstanceKind.named {
        let body .= m.body(inst.key.id);
        if body && body.span.end > body.span.start { return body.span.end - body.span.start; }
    } else if inst.key.kind == InstanceKind.lambda {
        let sp = m.span(inst.key.id);
        if sp.end > sp.start { return sp.end - sp.start; }
    }
    return 1;
}

fn applySyncDelta(
    g: Generator&,
    sync: const u8[:],
    u32_buf: u32[>..]&,
    fld_buf: wasmty::Field[>..]&,
    eu: u32[>..<]&,
    et: u32[>..<]&,
    ev: Ty[>..<]&,
) -> bool {
    var pos: i64 = 0;
    var ok = true;
    var u32_len: i64 = 0;
    var fld_len: i64 = 0;
    // 0a. New field name spellings.
    if pos + 4 > sync.len { return false; }
    let sp_count = squid_bytes::get_u32(sync, pos) as i64;
    pos += 4;
    for si in 0..sp_count {
        if pos + 4 > sync.len { return false; }
        let slen = squid_bytes::get_u32(sync, pos) as i64;
        pos += 4;
        if pos + slen > sync.len { return false; }
        let p_sp = (par_base_spellings + par_p2w_sp.len) as u32;
        let w_sp = g.types.fieldName(sync[pos..pos + slen]);
        pos += slen;
        recordSyncedSp(p_sp, w_sp);
    }
    // 0b. New type nodes in topological order.
    if pos + 4 > sync.len { return false; }
    let ty_count = squid_bytes::get_u32(sync, pos) as i64;
    pos += 4;
    for ti in 0..ty_count {
        if pos >= sync.len { return false; }
        let code = sync[pos] as u32;
        pos += 1;
        let p_ty = (par_base_types + par_p2w_ty.len) as u32;
        var w_ty: Ty = 0;
        if code == 8 {
            let a = readSyncTy(sync, pos, ok);
            let b = readSyncTy(sync, pos, ok);
            if !ok { return false; }
            let res, err = g.types.function(a, b);
            if err != Error.none { return false; }
            w_ty = res;
        } else if code == 9 || code == 13 {
            if pos + 4 > sync.len { return false; }
            let meta = squid_bytes::get_u32(sync, pos);
            pos += 4;
            let a = readSyncTy(sync, pos, ok);
            if !ok { return false; }
            let tag = if code == 9 { wasmty::Tag.array } else { wasmty::Tag.view };
            let res, err = if meta != 0 { g.types.intern(tag, [a, meta]) } else { g.types.intern(tag, [a]) };
            if err != Error.none { return false; }
            w_ty = res;
        } else if code == 12 || code == 14 || code == 15 || code == 17 || code == 23 || code == 24 {
            let a = readSyncTy(sync, pos, ok);
            if !ok { return false; }
            var tag = wasmty::Tag.ref;
            if code == 14 { tag = wasmty::Tag.link; }
            else if code == 15 { tag = wasmty::Tag.provider; }
            else if code == 17 { tag = wasmty::Tag.cell; }
            else if code == 23 { tag = wasmty::Tag.packed; }
            else if code == 24 { tag = wasmty::Tag.seq; }
            let res, err = g.types.intern(tag, [a]);
            if err != Error.none { return false; }
            w_ty = res;
        } else if code == 5 {
            if pos + 4 > sync.len { return false; }
            let cnt = squid_bytes::get_u32(sync, pos) as i64;
            pos += 4;
            u32_len = 0;
            for wi in 0..cnt {
                let item = readSyncTy(sync, pos, ok);
                if !ok { return false; }
                pushUnpackU32(u32_buf, u32_len, item);
            }
            let res, err = g.types.tuple(u32_buf[0..cnt]);
            if err != Error.none { return false; }
            w_ty = res;
        } else if code == 16 {
            let a = readSyncTy(sync, pos, ok);
            let b = readSyncTy(sync, pos, ok);
            let c = readSyncTy(sync, pos, ok);
            if !ok { return false; }
            let res, err = g.types.intern(wasmty::Tag.state_provider, [a, b, c]);
            if err != Error.none { return false; }
            w_ty = res;
        } else if code == 7 {
            if pos + 12 > sync.len { return false; }
            let u = squid_bytes::get_u32(sync, pos);
            let d = squid_bytes::get_u32(sync, pos + 4);
            let cnt = squid_bytes::get_u32(sync, pos + 8) as i64;
            pos += 12;
            u32_len = 0;
            pushUnpackU32(u32_buf, u32_len, u);
            pushUnpackU32(u32_buf, u32_len, d);
            for wi in 0..cnt {
                let item = readSyncTy(sync, pos, ok);
                if !ok { return false; }
                pushUnpackU32(u32_buf, u32_len, item);
            }
            let res, err = g.types.intern(wasmty::Tag.nominal, u32_buf[0..2 + cnt]);
            if err != Error.none { return false; }
            w_ty = res;
        } else if code == 6 {
            if pos + 4 > sync.len { return false; }
            let cnt = squid_bytes::get_u32(sync, pos) as i64;
            pos += 4;
            u32_len = 0;
            for wi in 0..cnt {
                let nm = readSyncSp(sync, pos, ok);
                let ft = readSyncTy(sync, pos, ok);
                if !ok { return false; }
                pushUnpackU32(u32_buf, u32_len, nm);
                pushUnpackU32(u32_buf, u32_len, ft);
            }
            let res, err = g.types.intern(wasmty::Tag.record, u32_buf[0..cnt * 2]);
            if err != Error.none { return false; }
            w_ty = res;
        } else if code == 25 {
            if pos + 28 > sync.len { return false; }
            let w0 = readSyncTy(sync, pos, ok);
            if !ok { return false; }
            let w1 = squid_bytes::get_u32(sync, pos);
            let w2 = squid_bytes::get_u32(sync, pos + 4);
            let w3 = squid_bytes::get_u32(sync, pos + 8);
            let w4 = squid_bytes::get_u32(sync, pos + 12);
            let w5 = squid_bytes::get_u32(sync, pos + 16);
            let w6 = squid_bytes::get_u32(sync, pos + 20);
            pos += 24;
            let res, err = g.types.intern(wasmty::Tag.domain, [w0, w1, w2, w3, w4, w5, w6]);
            if err != Error.none { return false; }
            w_ty = res;
        } else {
            return false;
        }
        recordSyncedTy(p_ty, w_ty);
    }
    u32_len = 0;
    // 1. New signatures.
    if pos + 4 > sync.len { return false; }
    let sig_count = squid_bytes::get_u32(sync, pos) as i64;
    pos += 4;
    for si in 0..sig_count {
        if pos + 4 > sync.len { return false; }
        let plen = squid_bytes::get_u32(sync, pos) as i64;
        pos += 4;
        if pos + plen + 4 > sync.len { return false; }
        let pstart = pos;
        pos += plen;
        let rlen = squid_bytes::get_u32(sync, pos) as i64;
        pos += 4;
        if pos + rlen > sync.len { return false; }
        let rstart = pos;
        pos += rlen;
        g.module.signature(sync[pstart..pstart + plen], sync[rstart..rstart + rlen]);
    }
    // 2. New pool_words.
    if pos + 4 > sync.len { return false; }
    let pw_count = squid_bytes::get_u32(sync, pos) as i64;
    pos += 4;
    if pos + pw_count * 4 > sync.len { return false; }
    for pi in 0..pw_count {
        g.s.pool_words.push(squid_bytes::get_u32(sync, pos));
        pos += 4;
    }
    // 3. New instances.
    if pos + 4 > sync.len { return false; }
    let inst_count = squid_bytes::get_u32(sync, pos) as i64;
    pos += 4;
    for ii in 0..inst_count {
        if pos + 9 > sync.len { return false; }
        let kcode = sync[pos];
        let unit = squid_bytes::get_u32(sync, pos + 1);
        let item_id = squid_bytes::get_u32(sync, pos + 5);
        pos += 9;
        let kind, kok = allKindFromCode(kcode);
        if !kok { return false; }
        let kty = readSyncTy(sync, pos, ok);
        if !ok || pos + 25 > sync.len { return false; }
        var parent = squid_bytes::get_u32(sync, pos);
        if kind == InstanceKind.lambda && parent != 0xffffffff { parent = parentToWorkerInst(parent); }
        let ev_ctx = squid_bytes::get_u32(sync, pos + 4);
        let fn_id = squid_bytes::get_u32(sync, pos + 8);
        let slot = squid_bytes::get_u32(sync, pos + 12);
        let site = squid_bytes::get_u32(sync, pos + 16);
        let pool_off = squid_bytes::get_u32(sync, pos + 20);
        let flags = sync[pos + 24];
        pos += 25;
        let res_ty = readSyncTy(sync, pos, ok);
        if !ok || pos + 4 > sync.len { return false; }
        let plen = squid_bytes::get_u32(sync, pos) as i64;
        pos += 4;
        let pstart = g.s.tys.len as u32;
        for ti in 0..plen {
            let pt = readSyncTy(sync, pos, ok);
            if !ok { return false; }
            g.s.tys.push(pt);
        }
        if pos + 4 > sync.len { return false; }
        let clen = squid_bytes::get_u32(sync, pos) as i64;
        pos += 4;
        let cstart = g.s.tys.len as u32;
        for ci in 0..clen {
            let ct = readSyncTy(sync, pos, ok);
            if !ok { return false; }
            g.s.tys.push(ct);
        }
        if pos + 4 > sync.len { return false; }
        let elen = squid_bytes::get_u32(sync, pos) as i64;
        pos += 4;
        eu.clear();
        et.clear();
        ev.clear();
        for ei in 0..elen {
            if pos + 8 > sync.len { return false; }
            eu.push(squid_bytes::get_u32(sync, pos));
            et.push(squid_bytes::get_u32(sync, pos + 4));
            pos += 8;
            let v = readSyncTy(sync, pos, ok);
            if !ok { return false; }
            ev.push(v);
        }
        var env = Env {};
        var ri = elen;
        while ri > 0 {
            ri -= 1;
            g.types.envPut(env, eu[ri], et[ri], ev[ri]);
        }
        let key = InstanceKey { kind, unit, item_id, kty, parent, ev_ctx };
        let p_id = (par_base_insts + par_p2w.len) as u32;
        let w_id = g.s.instances.len as u32;
        g.s.instances.push(Instance {
            key: key,
            env: env,
            function: fn_id,
            parameters: Tys { pstart, plen as u32 },
            result: res_ty,
            closure: (flags & 1) != 0,
            captures: Tys { cstart, clen as u32 },
            slot: slot,
            emitted: (flags & 4) != 0,
            unused_holes: (flags & 2) != 0,
            site: site,
            pool_offset: pool_off,
        });
        par_inst_epoch.push(0xffffffff);
        par_inst_ev.push(0);
        par_w2p.push(p_id);
        par_p2w.push(w_id);
        indexPut(g, key, w_id);
    }
    // 4. Extra alias index_nodes.
    if pos + 4 > sync.len { return false; }
    let alias_count = squid_bytes::get_u32(sync, pos) as i64;
    pos += 4;
    for ai in 0..alias_count {
        if pos + 9 > sync.len { return false; }
        let kcode = sync[pos];
        let unit = squid_bytes::get_u32(sync, pos + 1);
        let item_id = squid_bytes::get_u32(sync, pos + 5);
        pos += 9;
        let kind, kok = allKindFromCode(kcode);
        if !kok { return false; }
        let kty = readSyncTy(sync, pos, ok);
        if !ok || pos + 12 > sync.len { return false; }
        var parent = squid_bytes::get_u32(sync, pos);
        if kind == InstanceKind.lambda && parent != 0xffffffff { parent = parentToWorkerInst(parent); }
        let ev_ctx = squid_bytes::get_u32(sync, pos + 4);
        let val = parentToWorkerInst(squid_bytes::get_u32(sync, pos + 8));
        pos += 12;
        indexPut(g, InstanceKey { kind, unit, item_id, kty, parent, ev_ctx }, val);
    }
    // 5. Aux maps.
    if pos + 4 > sync.len { return false; }
    let aux_count = squid_bytes::get_u32(sync, pos) as i64;
    pos += 4;
    for ai in 0..aux_count {
        if pos >= sync.len { return false; }
        let akind = sync[pos];
        pos += 1;
        let aty = readSyncTy(sync, pos, ok);
        if !ok || pos + 4 > sync.len { return false; }
        let aval = squid_bytes::get_u32(sync, pos);
        pos += 4;
        if akind == 1 { g.s.effect_ids.put(aty, aval); }
        else if akind == 2 { g.s.deep_copy_helpers.put(key64(aty, 1), aval); }
        else if akind == 3 { g.s.persist_rec_helpers.put(key64(aty, 1), aval); }
        else if akind == 4 { g.s.deep_copy_helpers.put(key64(aty, 2), aval); }
    }
    // 6. Poly captures.
    if pos + 4 > sync.len { return false; }
    let poly_count = squid_bytes::get_u32(sync, pos) as i64;
    pos += 4;
    if pos + poly_count * 12 > sync.len { return false; }
    for pi in 0..poly_count {
        let target_inst = parentToWorkerInst(squid_bytes::get_u32(sync, pos));
        let binding = squid_bytes::get_u32(sync, pos + 4);
        let init_node = squid_bytes::get_u32(sync, pos + 8);
        pos += 12;
        g.s.polymorphic.put(key64(0x80000000 | target_inst, binding), init_node);
    }
    // 7. New CallSpecs.
    if pos + 4 > sync.len { return false; }
    let cs_count = squid_bytes::get_u32(sync, pos) as i64;
    pos += 4;
    for ci in 0..cs_count {
        let cs = unpackCallSpec(g.types, sync, pos, ok, u32_buf, u32_len, fld_buf, fld_len, eu, et, ev, true);
        if !ok { return false; }
        appendSyncedCallSpec(g, cs);
    }
    // 8. New rodata entries, rodata_map delta, and rodata_fields delta.
    if pos + 8 > sync.len { return false; }
    g.s.ss_static_cursor = squid_bytes::get_u32(sync, pos);
    let ro_count = squid_bytes::get_u32(sync, pos + 4) as i64;
    pos += 8;
    for ri in 0..ro_count {
        if pos + 12 > sync.len { return false; }
        let r_addr = squid_bytes::get_u32(sync, pos);
        let r_cnt = squid_bytes::get_u32(sync, pos + 4);
        let r_blen = squid_bytes::get_u32(sync, pos + 8);
        pos += 12;
        let r_ety = readSyncTy(sync, pos, ok);
        if !ok || pos + 4 > sync.len { return false; }
        let r_step = squid_bytes::get_u32(sync, pos);
        pos += 4;
        if pos + 1 > sync.len { return false; }
        let has_bytes = sync[pos];
        pos += 1;
        var r_dstart: u32 = 0xffffffff;
        if has_bytes != 0 {
            if pos + (r_blen as i64) > sync.len { return false; }
            r_dstart = g.module.data.len as u32;
            g.module.data.append(sync[pos..pos + (r_blen as i64)]);
            pos += r_blen as i64;
        }
        g.s.rodata_entries.push(RodataEntry { addr: r_addr, data_start: r_dstart, count: r_cnt, byte_len: r_blen, elem_ty: r_ety, step: r_step });
    }
    if pos + 4 > sync.len { return false; }
    let rm_count = squid_bytes::get_u32(sync, pos) as i64;
    pos += 4;
    if pos + rm_count * 12 > sync.len { return false; }
    for rmi in 0..rm_count {
        let rk = squid_bytes::get_u64(sync, pos);
        let rv = squid_bytes::get_u32(sync, pos + 8);
        pos += 12;
        g.s.rodata_map.put(rk, rv);
    }
    if pos + 4 > sync.len { return false; }
    let rf_count = squid_bytes::get_u32(sync, pos) as i64;
    pos += 4;
    if pos + rf_count * 16 > sync.len { return false; }
    for rfi in 0..rf_count {
        let rf_u = squid_bytes::get_u32(sync, pos);
        let rf_b = squid_bytes::get_u32(sync, pos + 4);
        let rf_f = squid_bytes::get_u32(sync, pos + 8);
        let rf_e = squid_bytes::get_u32(sync, pos + 12);
        pos += 16;
        g.s.rodata_fields.push(RodataFieldEntry { unit: rf_u, binding: rf_b, field_name: rf_f, entry_idx: rf_e });
    }
    // 8s. New interned static strings.
    if pos + 4 > sync.len { return false; }
    let ss_count = squid_bytes::get_u32(sync, pos) as i64;
    pos += 4;
    for _ in 0..ss_count {
        if pos + 12 > sync.len { return false; }
        let s_slot = squid_bytes::get_u32(sync, pos);
        let s_addr = squid_bytes::get_u32(sync, pos + 4);
        let s_len = squid_bytes::get_u32(sync, pos + 8);
        pos += 12;
        if pos + (s_len as i64) > sync.len { return false; }
        var s_dstart: u32 = 0;
        var h: u64 = 14695981039346656037;
        if s_len > 0 {
            s_dstart = g.module.data.len as u32;
            let raw = sync[pos..pos + (s_len as i64)];
            g.module.data.append(raw);
            for b in raw { h = (h ^ (b as u64)) * 1099511628211; }
            pos += s_len as i64;
        }
        let prev, found = g.s.static_string_map.get(h);
        let next_idx = if found { prev } else { 0 };
        let new_idx = (g.s.static_strings.len + 1) as u32;
        g.s.static_strings.push(StaticStringEntry { slot: s_slot, addr: s_addr, data_start: s_dstart, byte_len: s_len, next: next_idx });
        g.s.static_string_map.put(h, new_idx);
    }
    // 8a. One entry for each specialization taken from a function's budget.
    if pos + 4 > sync.len { return false; }
    let target_count = squid_bytes::get_u32(sync, pos) as i64;
    pos += 4;
    if pos + target_count * 8 > sync.len { return false; }
    for _ in 0..target_count {
        let target = squid_bytes::get_u64(sync, pos);
        pos += 8;
        let taken, _ = g.s.call_spec_counts.get(target);
        g.s.call_spec_counts.put(target, taken + 1);
    }
    // 8b. New WorkerSpecs.
    if pos + 4 > sync.len { return false; }
    let ws_count = squid_bytes::get_u32(sync, pos) as i64;
    pos += 4;
    for wsi in 0..ws_count {
        if pos + 19 > sync.len { return false; }
        let ws_unit = squid_bytes::get_u32(sync, pos);
        let ws_scc_len = squid_bytes::get_u32(sync, pos + 4);
        let ws_param_count = squid_bytes::get_u32(sync, pos + 8);
        let ws_drop_word = squid_bytes::get_u32(sync, pos + 12);
        let ws_drop_param = sync[pos + 16];
        let ws_drop_ret = sync[pos + 17] as! i8;
        let ws_no_scope = sync[pos + 18] != 0;
        var ws = WorkerSpec {
            unit: ws_unit,
            scc_len: ws_scc_len,
            param_count: ws_param_count,
            drop_param: ws_drop_param,
            drop_ret_pos: ws_drop_ret,
            drop_word_start: ws_drop_word,
            no_scope_alloc: ws_no_scope,
        };
        pos += 19;
        if ws.scc_len > 4 || ws.param_count > 16 || pos + (ws.scc_len as i64) * 12 + 20 > sync.len { return false; }
        for si in 0..(ws.scc_len as i64) {
            ws.scc_bindings[si] = squid_bytes::get_u32(sync, pos);
            ws.scc_insts[si] = parentToWorkerInst(squid_bytes::get_u32(sync, pos + 4));
            ws.scc_fns[si] = squid_bytes::get_u32(sync, pos + 8);
            pos += 12;
        }
        for pi in 0..16 {
            ws.param_modes[pi] = sync[pos];
            pos += 1;
        }
        ws.checked_return = sync[pos] != 0;
        ws.is_recursive = sync[pos + 1] != 0;
        ws.keep_ordinary_body = sync[pos + 2] != 0;
        ws.leaves_len = sync[pos + 3];
        pos += 4;
        if ws.leaves_len > 24 || pos + (ws.leaves_len as i64) * 14 > sync.len { return false; }
        for i in 0..(ws.leaves_len as i64) {
            let off = squid_bytes::get_u32(sync, pos + 2);
            if sync[pos] >= ws.param_count || (sync[pos + 1] != 1 && sync[pos + 1] != 3) || off > 65535 { return false; }
            ws.leaves[i] = CheckedLeaf { sync[pos], off as u16, sync[pos + 1], squid_bytes::get_u32(sync, pos + 6) };
            pos += 10;
            ws.leaf_tys[i] = readSyncTy(sync, pos, ok);
            if !ok { return false; }
        }
        let spec_idx = g.s.worker_specs.len;
        g.s.worker_specs.push(ws);
        for si in 0..(ws.scc_len as i64) {
            g.s.worker_map.put(ws.scc_insts[si] as u64, (spec_idx + 1) as u32);
        }
    }
    return pos == sync.len;
}

fn runEmitPoolWorker(g: Generator&, handle: u64, lane: u32) {
    squid_native::emit_pool_register(handle, lane);
    par_base_types = g.types.nodes.len;
    par_base_spellings = g.types.spellings.len;
    par_base_insts = g.s.instances.len;
    par_job_epoch = 0;
    let recording = reloc::isRecording();
    let do_trace = emitTracing();
    var sync_buf: u8[>..<] = [];
    var pkt: u8[>..<] = [];
    var u32_buf: u32[>..] = [];
    var fld_buf: wasmty::Field[>..] = [];
    var eu: u32[>..<] = [];
    var et: u32[>..<] = [];
    var ev: Ty[>..<] = [];
    var applied_chunks: u32 = 0;
    g.s.parallel_readonly = true;
    g.module.readonly = true;
    var base_snap = takeSnapshot(g);
    let empty: u8[1] = [0];
    loop {
        var q_idx: u32 = 0;
        var p_id: u32 = 0;
        var pub_chunks: u32 = 0;
        let idx = squid_native::emit_pool_claim_stream(handle, q_idx, p_id, pub_chunks);
        if idx < 0 { return; }
        if applied_chunks < pub_chunks {
            g.s.parallel_readonly = false;
            g.module.readonly = false;
            while applied_chunks < pub_chunks {
                let slen = squid_native::emit_pool_chunk_len(handle, applied_chunks) as i64;
                if slen > sync_buf.len { sync_buf.resize(max(slen, sync_buf.len * 2), 0); }
                if slen == 0 || !squid_native::emit_pool_chunk_read(handle, applied_chunks, sync_buf[0], slen as u64) {
                    squid_native::emit_pool_worker_fail(handle);
                    return;
                }
                if !applySyncDelta(g, sync_buf[..slen], u32_buf, fld_buf, eu, et, ev) {
                    squid_native::emit_pool_worker_fail(handle);
                    return;
                }
                applied_chunks += 1;
            }
            g.s.parallel_readonly = true;
            g.module.readonly = true;
            base_snap = takeSnapshot(g);
        }
        let w_id = parentToWorkerInst(p_id);
        if g.s.instances[w_id].emitted {
            if do_trace {
                let fail_p: u8[2] = [0, 17];
                squid_native::emit_pool_publish_job(handle, lane, q_idx, fail_p[0], 2);
            } else {
                squid_native::emit_pool_publish_job(handle, lane, q_idx, empty[0], 0);
            }
            continue;
        }
        par_job_epoch += 1;
        par_job_ev_count = 0;
        par_stage_count = 0;
        par_stage_deps.clear();
        par_stage_read_count = 0;
        par_table_base = par_tables.len;
        par_infer = false;
        par_checked_patches = 0;
        par_body_start = par_body_buf.len;
        par_body_len = 0;
        par_last_header_len = 0;
        let before_ev_bytes = par_ev_bytes.len;
        par_job_patch_base = par_patches.len;
        par_job_fn_base = par_fn_ev.len;
        par_job_slot_base = par_slot_ev.len;
        par_job_sig_base = par_prov_sigs.len;
        let before_inl = parallel_inlined.len;
        par_job_inl_base = before_inl;
        g.s.parallel_aborted = false;
        par_abort_reason = 0;
        g.module.readonly_hit = false;
        g.s.has_failure = false;
        g.s.composing = false;
        let before_vec = g.s.sparks_vectorized;
        let before_fb = g.s.sparks_scalar_fallback;
        let before_deps = g.s.dep_list.len;
        let save_code = g.s.code.len;
        let save_locals = g.s.locals.len;
        let save_labels = g.s.labels.len;
        let save_handles = g.s.handles.len;
        let save_hcells = g.s.handle_cells_len;
        let save_scratch = g.s.scratch.len;
        let save_sbytes = g.s.scratch_bytes.len;
        let save_stypes = g.s.scratch_types.len;
        let save_depscratch = g.s.dep_scratch.len;
        let save_reloc_mark = reloc::mark();
        let before_bodies = reloc::bodyCount();
        let before_specs = g.s.worker_specs.len;
        let had_worker = hasWorkerSpec(g, w_id);
        g.s.instances[w_id].emitted = true;
        let err = squid_direct_function::emitInstance(g, w_id);
        // Later jobs can precede this one in the queue. Only the coordinator
        // knows which instances serial emission would have finished by then.
        g.s.instances[w_id].emitted = false;
        let has_worker = hasWorkerSpec(g, w_id);
        forgetParallelWorkerSpecs(g, before_specs);
        let unchanged = sameSnapshot(base_snap, takeSnapshot(g));
        // Inference can itself emit a body and allocate unplanned data.
        if par_infer && par_tables.len != par_table_base { abortParallel(g, 6); }
        let clean = err == Error.none && !g.s.parallel_aborted && !g.module.readonly_hit && !g.s.has_failure && unchanged;
        if clean {
            pkt.clear();
            let sv = (g.s.sparks_vectorized - before_vec) as! u64;
            let sf = (g.s.sparks_scalar_fallback - before_fb) as! u64;
            let body_len = par_body_len as u32;
            let deps_len = if g.s.track_deps { (g.s.dep_list.len - before_deps) as u32 } else { 0 };
            let inl_len = if g.s.track_deps { (parallel_inlined.len - before_inl) as u32 } else { 0 };
            let sites_len = if recording { (reloc::bodyCount() - before_bodies) as u32 } else { 0 };
            let ev_count = par_job_ev_count;
            let ev_bytes_len = (par_ev_bytes.len - before_ev_bytes) as u32;
            let patches_len = (par_patches.len - par_job_patch_base) as u32;
            // The coordinator may have specialized this instance since dispatch.
            let kind = if had_worker { PAR_WORKER_BODY } else if has_worker { PAR_NEW_WORKER_BODY } else { PAR_BODY };
            pkt.push(kind);
            packU64(pkt, sv);
            packU64(pkt, sf);
            packU32(pkt, body_len);
            packU32(pkt, deps_len);
            packU32(pkt, inl_len);
            packU32(pkt, sites_len);
            packU32(pkt, ev_count);
            packU32(pkt, ev_bytes_len);
            packU32(pkt, patches_len);
            packU32(pkt, (par_tables.len - par_table_base) as u32);
            for i in par_table_base..par_tables.len {
                packU64(pkt, par_table_keys[i]);
                packU32(pkt, par_tables[i].addr);
                packU32(pkt, par_tables[i].byte_len);
            }
            if par_body_len != 0 { pkt.append(par_body_buf[par_body_start..par_body_start + par_body_len]); }
            if deps_len != 0 {
                for di in 0..(deps_len as i64) {
                    packU32(pkt, workerInstanceRef(g.s.dep_list[before_deps + di]));
                }
            }
            if inl_len != 0 {
                for ii in 0..(inl_len as i64) { packU64(pkt, parallel_inlined[before_inl + ii]); }
            }
            if sites_len != 0 {
                for si in 0..(sites_len as i64) {
                    let rec = reloc::bodyAt(before_bodies + si);
                    packU32(pkt, rec.site.unit);
                    packU32(pkt, rec.site.node);
                    packU64(pkt, rec.site.offset as! u64);
                }
            }
            if ev_bytes_len != 0 {
                pkt.append(par_ev_bytes[before_ev_bytes..par_ev_bytes.len]);
            }
            if patches_len != 0 {
                let hdr = par_last_header_len as u32;
                for pi in 0..(patches_len as i64) {
                    let p = par_patches[par_job_patch_base + pi];
                    pkt.push(p.kind);
                    packU32(pkt, hdr + p.code_off);
                    packU32(pkt, p.ev_idx);
                }
            }
            squid_native::emit_pool_publish_job(handle, lane, q_idx, pkt[0], pkt.len as u64);
        } else {
            if do_trace {
                var rcode: u8 = par_abort_reason;
                if rcode == 0 {
                    if g.module.readonly_hit { rcode = 12; }
                    else if !unchanged { rcode = 13; }
                    else if g.s.parallel_aborted { rcode = 14; }
                    else { rcode = 15; }
                }
                let fail_pkt: u8[2] = [0, rcode];
                squid_native::emit_pool_publish_job(handle, lane, q_idx, fail_pkt[0], 2);
            } else {
                squid_native::emit_pool_publish_job(handle, lane, q_idx, empty[0], 0);
            }
        }
        g.s.sparks_vectorized = before_vec;
        g.s.sparks_scalar_fallback = before_fb;
        g.s.code.resize(save_code);
        g.s.locals.resize(save_locals);
        g.s.labels.resize(save_labels);
        g.s.handles.resize(save_handles);
        g.s.handle_cells_len = save_hcells;
        g.s.scratch.resize(save_scratch);
        g.s.scratch_bytes.resize(save_sbytes);
        g.s.scratch_types.resize(save_stypes);
        g.s.dep_scratch.resize(save_depscratch);
        reloc::rewind(save_reloc_mark);
        reloc::rewindBodies(before_bodies);
        if !sameSnapshot(base_snap, takeSnapshot(g)) {
            squid_native::emit_pool_worker_fail(handle);
            return;
        }
    }
}

fn openEmitPool(g: Generator&, pool: EmitPool&, width: i64) -> bool {
    reapDeferredEmitPool();
    let handle = squid_native::emit_pool_open(width as u32);
    if handle == 0 { return false; }
    pool.handle = handle;
    pool.width = width;
    pool.leader_count = 0;
    pool.stream_base = 0;
    pool.base_types = g.types.nodes.len;
    pool.base_spellings = g.types.spellings.len;
    pool.base_insts = g.s.instances.len;
    pool.synced_types = g.types.nodes.len;
    pool.synced_spellings = g.types.spellings.len;
    pool.synced_sigs = g.module.signatures.len;
    pool.synced_pool_words = g.s.pool_words.len;
    pool.synced_insts = g.s.instances.len;
    pool.synced_index_nodes = g.s.index_nodes.len;
    pool.synced_aux = par_parent_aux.len;
    pool.synced_poly = par_parent_poly.len;
    pool.synced_call_specs = g.s.call_specs.len;
    pool.synced_rodata_entries = g.s.rodata_entries.len;
    pool.synced_rodata_map = par_parent_rodata_keys.len;
    pool.synced_rodata_fields = g.s.rodata_fields.len;
    pool.synced_static_strings = g.s.static_strings.len;
    pool.synced_spec_targets = par_parent_spec_targets.len;
    pool.synced_worker_specs = g.s.worker_specs.len;
    pool.has_rt = g.s.has_rt;
    pool.has_memory = g.module.has_memory;
    pool.host_slots = g.module.host_slots;
    pool.exported_storage = g.s.exported_storage;
    // Two-level parallel fork cuts serial parent fork() latency across large COW heaps.
    let leaders = if width >= 10 { 3 } else if width >= 4 { 2 } else { width };
    var spawned_leaders: i64 = 0;
    for li in 0..leaders {
        let start_lane = (li * width) / leaders;
        let end_lane = ((li + 1) * width) / leaders;
        let pid = squid_native::fork_process();
        if pid == 0 {
            var sub_pids: u32[8] = [0; 8];
            var sub_n: i64 = 0;
            var fork_ok = true;
            for sub in (start_lane + 1)..end_lane {
                let spid = squid_native::fork_process();
                if spid == 0 {
                    runEmitPoolWorker(g, handle, sub as u32);
                    squid_native::job_exit(0);
                }
                if spid > 0 {
                    sub_pids[sub_n] = spid as u32;
                    sub_n += 1;
                } else {
                    fork_ok = false;
                    break;
                }
            }
            if fork_ok {
                runEmitPoolWorker(g, handle, start_lane as u32);
            } else {
                squid_native::emit_pool_worker_fail(handle);
            }
            for si in 0..sub_n {
                if !squid_native::wait_success(sub_pids[si]) {
                    squid_native::persist_kill_child(sub_pids[si]);
                    squid_native::wait_success(sub_pids[si]);
                }
            }
            squid_native::job_exit(if fork_ok { 0 } else { 1 });
        }
        if pid > 0 {
            pool.pids[li] = pid as u32;
            spawned_leaders += 1;
        } else {
            break;
        }
    }
    pool.leader_count = spawned_leaders;
    if spawned_leaders != leaders {
        closeEmitPool(pool);
        return false;
    }
    par_track_aux = true;
    return true;
}

fn replayHandlers(call_spec: CallSpec&, ev_insts: const u32[:]) -> bool {
    for i in 0..call_spec.handlers_len {
        let instance, known = replayedInstance(ev_insts, call_spec.handlers[i].instance);
        if !known { return false; }
        call_spec.handlers[i].instance = instance;
    }
    return true;
}

fn replayParallelEvents(
    g: Generator&,
    owner_inst: u32,
    new_worker: bool,
    ev_slice: const u8[:],
    ev_count: i64,
    plans: const u8[:],
    patches: const u8[:],
    ev_vals: u32[>..<]&,
    ev_insts: u32[>..<]&,
    u32_buf: u32[>..]&,
    fld_buf: wasmty::Field[>..]&,
    eu: u32[>..<]&,
    et: u32[>..<]&,
    ev: Ty[>..<]&,
    ptmp: Ty[>..<]&,
) -> bool, Error {
    ev_vals.clear();
    ev_insts.clear();
    var u32_len: i64 = 0;
    var fld_len: i64 = 0;
    var pos: i64 = 0;
    var table_pos: i64 = 0;
    for ei in 0..ev_count {
        if pos >= ev_slice.len { return false, Error.none; }
        let tag = ev_slice[pos];
        pos += 1;
        if tag == PAR_EV_TRAP {
            if pos + 17 > ev_slice.len { return false, Error.none; }
            let kind = ev_slice[pos];
            let unit = squid_bytes::get_u32(ev_slice, pos + 1);
            let sp_start = squid_bytes::get_u32(ev_slice, pos + 5);
            let sp_end = squid_bytes::get_u32(ev_slice, pos + 9);
            let mlen = squid_bytes::get_u32(ev_slice, pos + 13) as i64;
            pos += 17;
            if pos + mlen > ev_slice.len { return false, Error.none; }
            let msg_start = g.s.trap_text.len as u32;
            if mlen != 0 { g.s.trap_text.append(ev_slice[pos..pos + mlen]); }
            pos += mlen;
            g.s.traps.push(TrapEntry { kind: kind, unit: unit, start: sp_start, end: sp_end, message_start: msg_start, message_len: mlen as u32 });
            g.s.trap_owner.push(owner_inst);
            ev_vals.push(g.s.traps.len as u32);
            ev_insts.push(0);
        } else if tag == PAR_EV_STAGE_DEP || tag == PAR_EV_STAGE_DIGEST || tag == PAR_EV_STAGE_READ {
            if pos + 8 > ev_slice.len { return false, Error.none; }
            let value = squid_bytes::get_u64(ev_slice, pos);
            pos += 8;
            if tag == PAR_EV_STAGE_DEP { g.recordStagedDepUnit(value as u32); }
            else if tag == PAR_EV_STAGE_DIGEST { g.mixStagedDigest(value); }
            else { reloc::stagedRead((value >> 32) as u32, value as! u32); }
            ev_vals.push(0);
            ev_insts.push(0);
        } else if tag == PAR_EV_PROVIDER {
            if pos + 8 > ev_slice.len { return false, Error.none; }
            let value = squid_bytes::get_u64(ev_slice, pos);
            pos += 8;
            let instance, known = replayedInstance(ev_insts[..], value as! u32);
            if !known { return false, Error.none; }
            recordProvider(g, (value >> 32) as u32, instance);
            ev_vals.push(0);
            ev_insts.push(0);
        } else if tag == PAR_EV_EFFECT_ENV {
            if pos + 8 > ev_slice.len { return false, Error.none; }
            let value = squid_bytes::get_u64(ev_slice, pos);
            pos += 8;
            recordEffectEnv(g, (value >> 32) as u32, (value as! u32) != 0);
            ev_vals.push(0);
            ev_insts.push(0);
        } else if tag == PAR_EV_TABLE {
            if table_pos + PAR_TABLE_BYTES > plans.len { return false, Error.none; }
            let key = squid_bytes::get_u64(plans, table_pos);
            table_pos += PAR_TABLE_BYTES;
            let target = BindingRef { (key >> 32) as u32, key as! u32 };
            let _, valid = squid_direct_function::resolveDirectTable(g, target, true);
            if !valid { return false, Error.none; }
            ev_vals.push(0);
            ev_insts.push(0);
        } else if tag == PAR_EV_WORKER {
            let function = replayWorkerSpec(g, ev_slice, pos, ev_insts[..], u32_buf, u32_len, fld_buf, fld_len);
            if function == 0 { return false, Error.none; }
            if new_worker && !g.s.retry_wrapped && hasWorkerSpec(g, owner_inst) {
                let err = emitReplayedWrapper(g, owner_inst);
                if err != Error.none { return false, err; }
            }
            ev_vals.push(function);
            ev_insts.push(PAR_NO_INSTANCE);
        } else if tag == PAR_EV_WORKER_PEER {
            if pos + 4 > ev_slice.len { return false, Error.none; }
            let peer, known = replayedInstance(ev_insts[..], squid_bytes::get_u32(ev_slice, pos));
            pos += 4;
            if !known { return false, Error.none; }
            let spec_idx, si = squid_direct_function::findWorkerSpec(g, peer);
            if spec_idx < 0 { return false, Error.none; }
            ev_vals.push(g.s.worker_specs[spec_idx].scc_fns[si]);
            ev_insts.push(PAR_NO_INSTANCE);
        } else if tag == PAR_EV_USUAL_WIDTHS {
            if pos + 4 > ev_slice.len { return false, Error.none; }
            let count = squid_bytes::get_u32(ev_slice, pos) as i64;
            pos += 4;
            if count * 9 > patches.len || !usualWidths(g, patches[..count * 9], ev_vals[..], ev_insts[..]) { return false, Error.none; }
            ev_vals.push(0);
            ev_insts.push(PAR_NO_INSTANCE);
        } else if tag == PAR_EV_TRACE {
            if pos + 1 > ev_slice.len { return false, Error.none; }
            let evacuate = ev_slice[pos] != 0;
            pos += 1;
            var ok = true;
            let root = unpackTy(g.types, ev_slice, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
            if !ok { return false, Error.none; }
            let function, err = squid_direct_function::traceEntryPoint(g, root, evacuate);
            if err != Error.none { return false, err; }
            ev_vals.push(function);
            ev_insts.push(PAR_NO_INSTANCE);
        } else if tag == PAR_EV_INFER_CONSTANT {
            if pos + 21 > ev_slice.len { return false, Error.none; }
            let unit = squid_bytes::get_u32(ev_slice, pos);
            let binding = squid_bytes::get_u32(ev_slice, pos + 4);
            let ev_ctx = squid_bytes::get_u32(ev_slice, pos + 8);
            let site_unit = squid_bytes::get_u32(ev_slice, pos + 12);
            let site_id = squid_bytes::get_u32(ev_slice, pos + 16);
            let unused_holes = ev_slice[pos + 20] != 0;
            pos += 21;
            var ok = true;
            let ty = unpackTy(g.types, ev_slice, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
            if !ok { return false, Error.none; }
            let real_id, err = namedWith(g, BindingRef { unit, binding }, ty, unused_holes, g.units[site_unit - 1], site_id, ev_ctx);
            if err != Error.none { return false, err; }
            ev_vals.push(g.s.instances[real_id].function);
            ev_insts.push(real_id);
        } else if tag == PAR_EV_NAMED {
            if pos + 8 > ev_slice.len { return false, Error.none; }
            let unit = squid_bytes::get_u32(ev_slice, pos);
            let binding = squid_bytes::get_u32(ev_slice, pos + 4);
            pos += 8;
            var ok = true;
            let ty = unpackTy(g.types, ev_slice, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
            if !ok || pos + 17 > ev_slice.len { return false, Error.none; }
            let unused_holes = ev_slice[pos] != 0;
            let site_unit = squid_bytes::get_u32(ev_slice, pos + 1);
            let parent_spec = squid_bytes::get_u32(ev_slice, pos + 5);
            let ev_ctx = squid_bytes::get_u32(ev_slice, pos + 9);
            let env_len = squid_bytes::get_u32(ev_slice, pos + 13) as i64;
            pos += 17;
            eu.clear();
            et.clear();
            ev.clear();
            for i in 0..env_len {
                if pos + 8 > ev_slice.len { return false, Error.none; }
                eu.push(squid_bytes::get_u32(ev_slice, pos));
                et.push(squid_bytes::get_u32(ev_slice, pos + 4));
                pos += 8;
                let v = unpackTy(g.types, ev_slice, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
                if !ok { return false, Error.none; }
                ev.push(v);
            }
            if pos + 4 > ev_slice.len { return false, Error.none; }
            let param_len = squid_bytes::get_u32(ev_slice, pos) as i64;
            pos += 4;
            ptmp.clear();
            for i in 0..param_len {
                let pt = unpackTy(g.types, ev_slice, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
                if !ok { return false, Error.none; }
                ptmp.push(pt);
            }
            let result_ty = unpackTy(g.types, ev_slice, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
            if !ok { return false, Error.none; }
            let key = InstanceKey { InstanceKind.named, unit, binding, ty, parent_spec, ev_ctx };
            var real_id, present = find(g, key);
            if !present {
                var env = Env {};
                var ri = env_len;
                while ri > 0 {
                    ri -= 1;
                    g.types.envPut(env, eu[ri], et[ri], ev[ri]);
                }
                let pstart = g.s.tys.len as u32;
                for pt in ptmp { g.s.tys.push(pt); }
                let made, err = addInstance(g, key, env, Tys { pstart, param_len as u32 }, result_ty, g.units[site_unit - 1], 0);
                if err != Error.none { return false, err; }
                g.s.instances[made].unused_holes = unused_holes;
                real_id = made;
            }
            ev_vals.push(g.s.instances[real_id].function);
            ev_insts.push(real_id);
        } else if tag == PAR_EV_NAMED_SPEC {
            if pos + 8 > ev_slice.len { return false, Error.none; }
            let unit = squid_bytes::get_u32(ev_slice, pos);
            let binding = squid_bytes::get_u32(ev_slice, pos + 4);
            pos += 8;
            var ok = true;
            let ty = unpackTy(g.types, ev_slice, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
            if !ok || pos + 10 > ev_slice.len { return false, Error.none; }
            let unused_holes = ev_slice[pos] != 0;
            let limit = ev_slice[pos + 1];
            let site_unit = squid_bytes::get_u32(ev_slice, pos + 2);
            let ev_ctx = squid_bytes::get_u32(ev_slice, pos + 6);
            pos += 10;
            var call_spec = unpackCallSpec(g.types, ev_slice, pos, ok, u32_buf, u32_len, fld_buf, fld_len, eu, et, ev, false);
            if !ok { return false, Error.none; }
            if !replayHandlers(call_spec, ev_insts[..]) { return false, Error.none; }
            var spec_id: u32 = 0;
            var refused = false;
            let existing_spec = findCallSpec(g, call_spec);
            var reused_inst = false;
            if existing_spec != 0 {
                let probe_key = InstanceKey { InstanceKind.named, unit, binding, ty, existing_spec, ev_ctx };
                let _, found_inst = find(g, probe_key);
                if found_inst {
                    spec_id = existing_spec;
                    reused_inst = true;
                }
            }
            if !reused_inst {
                let chosen, accepted = allocateCallSpec(g, BindingRef { unit, binding }, call_spec, limit);
                // The refused function never takes the extra words of a
                // threaded specialization.
                if !accepted && call_spec.threaded.unit != 0 { return false, Error.none; }
                refused = !accepted;
                spec_id = chosen;
            }
            let real_id, err = namedWithSpec(g, BindingRef { unit, binding }, ty, spec_id, unused_holes, g.units[site_unit - 1], 0, ev_ctx);
            if err != Error.none { return false, err; }
            // Serial emission may call a specialized worker's internal entry
            // instead, which this caller doesn't know.
            if refused && squid_direct_function::mayHaveWorkerSpec(g, real_id) { return false, Error.none; }
            ev_vals.push(g.s.instances[real_id].function);
            ev_insts.push(real_id);
        } else if tag == PAR_EV_REFUSED_SPEC {
            if pos + 8 > ev_slice.len { return false, Error.none; }
            let target = BindingRef { squid_bytes::get_u32(ev_slice, pos), squid_bytes::get_u32(ev_slice, pos + 4) };
            pos += 8;
            var ok = true;
            let ty = unpackTy(g.types, ev_slice, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
            if !ok || pos + 5 > ev_slice.len { return false, Error.none; }
            let limit = ev_slice[pos];
            let ev_ctx = squid_bytes::get_u32(ev_slice, pos + 1);
            pos += 5;
            var call_spec = unpackCallSpec(g.types, ev_slice, pos, ok, u32_buf, u32_len, fld_buf, fld_len, eu, et, ev, false);
            if !ok || !replayHandlers(call_spec, ev_insts[..]) || !callSpecBudgetSpent(g, target, limit) { return false, Error.none; }
            let existing_spec = findCallSpec(g, call_spec);
            if existing_spec != 0 {
                let _, reused = find(g, InstanceKey { InstanceKind.named, target.unit, target.binding, ty, existing_spec, ev_ctx });
                if reused { return false, Error.none; }
            }
            noteSpecOutcome(target, call_spec, 1);
            ev_vals.push(0);
            ev_insts.push(PAR_NO_INSTANCE);
        } else if tag == PAR_EV_SIG {
            g.module.needs_table = true;
            if pos + 4 > ev_slice.len { return false, Error.none; }
            let plen = squid_bytes::get_u32(ev_slice, pos) as i64;
            pos += 4;
            if pos + plen + 4 > ev_slice.len { return false, Error.none; }
            let pstart = pos;
            pos += plen;
            let rlen = squid_bytes::get_u32(ev_slice, pos) as i64;
            pos += 4;
            if pos + rlen > ev_slice.len { return false, Error.none; }
            let rstart = pos;
            pos += rlen;
            let real_sig = g.module.signature(ev_slice[pstart..pstart + plen], ev_slice[rstart..rstart + rlen]);
            ev_vals.push(real_sig);
            ev_insts.push(0);
        } else if tag == PAR_EV_PARTIAL {
            if pos + 9 > ev_slice.len { return false, Error.none; }
            let kcode = ev_slice[pos];
            let unit = squid_bytes::get_u32(ev_slice, pos + 1);
            let item_id = squid_bytes::get_u32(ev_slice, pos + 5);
            pos += 9;
            let kind, kok = kindFromCode(kcode);
            if !kok { return false, Error.none; }
            var ok = true;
            let full_ty = unpackTy(g.types, ev_slice, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
            if !ok || pos + 12 > ev_slice.len { return false, Error.none; }
            let count = squid_bytes::get_u32(ev_slice, pos);
            let ev_ctx = squid_bytes::get_u32(ev_slice, pos + 4);
            let site_unit = squid_bytes::get_u32(ev_slice, pos + 8);
            pos += 12;
            if kind == InstanceKind.operation && (unit != 0 || count != 0 || ev_ctx != 0) { return false, Error.none; }
            let key = InstanceKey { kind, unit, item_id, full_ty, count, ev_ctx };
            var real_id, present = find(g, key);
            if !present {
                let captures = Tys { g.s.tys.len as u32, count };
                var rest = full_ty;
                for step in 0..(count as i64) {
                    let arrow = g.types.node(rest);
                    g.s.tys.push(arrow.a);
                    rest = arrow.b;
                }
                let arrow = g.types.node(rest);
                let parameters = saveTys(g, [arrow.a]);
                let made, err = addInstanceWith(g, key, Env {}, parameters, arrow.b, true, captures, g.units[site_unit - 1], 0);
                if err != Error.none { return false, err; }
                real_id = made;
            }
            ev_vals.push(g.s.instances[real_id].slot);
            ev_insts.push(real_id);
        } else if tag == PAR_EV_POOL {
            if pos + 8 > ev_slice.len { return false, Error.none; }
            let unit = squid_bytes::get_u32(ev_slice, pos);
            let binding = squid_bytes::get_u32(ev_slice, pos + 4);
            pos += 8;
            var ok = true;
            let ty = unpackTy(g.types, ev_slice, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
            if !ok || pos + 4 > ev_slice.len { return false, Error.none; }
            let site_unit = squid_bytes::get_u32(ev_slice, pos);
            pos += 4;
            let key = InstanceKey { InstanceKind.pool, unit, binding, ty, 0, 0 };
            var real_id, present = find(g, key);
            if !present {
                let created, err = addInstanceWith(g, key, Env {}, Tys {}, ty, false, Tys {}, g.units[site_unit - 1], 0);
                if err != Error.none { return false, err; }
                let at = g.s.pool_words.len as u32;
                let first = g.module.addGlobal(wasm::VT_i32, true, 0);
                let second = g.module.addGlobal(wasm::VT_i32, true, 0);
                let third = g.module.addGlobal(wasm::VT_i32, true, 0);
                g.s.pool_words.push(first);
                g.s.pool_words.push(second);
                g.s.pool_words.push(third);
                g.s.instances[created].pool_offset = at;
                if isOwnerTag(g.types.node(g.types.carrier(ty)).tag) { g.s.pool_order.push(created); }
                real_id = created;
            }
            ev_vals.push(g.s.instances[real_id].function);
            ev_insts.push(real_id);
        } else if tag == PAR_EV_LAMBDA {
            if pos + 8 > ev_slice.len { return false, Error.none; }
            let unit = squid_bytes::get_u32(ev_slice, pos);
            let node_id = squid_bytes::get_u32(ev_slice, pos + 4);
            pos += 8;
            var ok = true;
            let ty = unpackTy(g.types, ev_slice, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
            if !ok || pos + 17 > ev_slice.len { return false, Error.none; }
            let parent_id = squid_bytes::get_u32(ev_slice, pos);
            let ev_ctx = squid_bytes::get_u32(ev_slice, pos + 4);
            let site_unit = squid_bytes::get_u32(ev_slice, pos + 8);
            let full_env = ev_slice[pos + 12];
            let env_len = squid_bytes::get_u32(ev_slice, pos + 13) as i64;
            pos += 17;
            eu.clear();
            et.clear();
            ev.clear();
            for i in 0..env_len {
                if pos + 8 > ev_slice.len { return false, Error.none; }
                eu.push(squid_bytes::get_u32(ev_slice, pos));
                et.push(squid_bytes::get_u32(ev_slice, pos + 4));
                pos += 8;
                let v = unpackTy(g.types, ev_slice, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
                if !ok { return false, Error.none; }
                ev.push(v);
            }
            if pos + 4 > ev_slice.len { return false, Error.none; }
            let cap_len = squid_bytes::get_u32(ev_slice, pos) as i64;
            pos += 4;
            ptmp.clear();
            for i in 0..cap_len {
                let ct = unpackTy(g.types, ev_slice, pos, ok, u32_buf, u32_len, fld_buf, fld_len);
                if !ok { return false, Error.none; }
                ptmp.push(ct);
            }
            if pos + 4 > ev_slice.len { return false, Error.none; }
            let poly_count = squid_bytes::get_u32(ev_slice, pos) as i64;
            pos += 4;
            if pos + poly_count * 8 > ev_slice.len { return false, Error.none; }
            let key = InstanceKey { InstanceKind.lambda, unit, node_id, ty, parent_id, ev_ctx };
            let cap_start = g.s.tys.len as u32;
            for ct in ptmp { g.s.tys.push(ct); }
            var real_id, present = findWithCaptures(g, key, Tys { cap_start, cap_len as u32 });
            if !present {
                var env = Env {};
                if full_env == 0 && parent_id != 0xffffffff { env = g.s.instances[parent_id].env; }
                var ei2 = env_len;
                while ei2 > 0 {
                    ei2 -= 1;
                    g.types.envPut(env, eu[ei2], et[ei2], ev[ei2]);
                }
                let arrow = g.types.node(ty);
                let parameters = saveTys(g, [arrow.a]);
                let made, err = addInstanceWith(g, key, env, parameters, arrow.b, true, Tys { cap_start, cap_len as u32 }, g.units[site_unit - 1], 0);
                if err != Error.none { return false, err; }
                real_id = made;
                for pi in 0..poly_count {
                    let binding = squid_bytes::get_u32(ev_slice, pos + pi * 8);
                    let init_node = squid_bytes::get_u32(ev_slice, pos + pi * 8 + 4);
                    g.s.polymorphic.put(key64(0x80000000 | real_id, binding), init_node);
                    recordParentPoly(real_id, binding, init_node);
                }
            }
            pos += poly_count * 8;
            ev_vals.push(g.s.instances[real_id].slot);
            ev_insts.push(real_id);
        } else {
            return false, Error.none;
        }
    }
    return pos == ev_slice.len && table_pos == plans.len, Error.none;
}

// What a patch refers to. The same closure event can supply a table slot for
// its value and a function index for a direct call.
fn patchValue(g: const Generator&, kind: u8, event: i64, ev_vals: const u32[:], ev_insts: const u32[:]) -> u32 {
    if kind == PAR_PATCH_CALL && ev_insts[event] != PAR_NO_INSTANCE { return g.s.instances[ev_insts[event]].function; }
    return ev_vals[event];
}

// Whether each of these patches fits in the bytes that `patchBytes` counts for it.
fn usualWidths(g: const Generator&, patches: const u8[:], ev_vals: const u32[:], ev_insts: const u32[:]) -> bool {
    for pi in 0..(patches.len / 9) {
        let kind = patches[pi * 9];
        let value = patchValue(g, kind, squid_bytes::get_u32(patches, pi * 9 + 5) as i64, ev_vals, ev_insts);
        if value >= (if kind == PAR_PATCH_CALL { 1 << 14 } else { 1 << 20 }) { return false; }
    }
    return true;
}

// Emits the public function of a specialized worker, whose body the packet
// holds. Serial emission does this before anything in the body, so the events
// of the body come after it.
fn emitReplayedWrapper(g: Generator&, id: u32) -> Error {
    let spec_idx, si = squid_direct_function::resolveWorkerSpec(g, id, false);
    assert(spec_idx >= 0 && si >= 0);
    let active = g.s.active_instance;
    let deps = g.s.dep_scratch.len;
    g.s.active_instance = id;
    let err = if g.s.worker_specs[spec_idx].keep_ordinary_body {
        squid_direct_function::emitOrdinaryWrapper(g, id)
    } else {
        squid_direct_function::emitWorkerWrapper(g, id, spec_idx, si)
    };
    g.s.active_instance = active;
    for at in deps..g.s.dep_scratch.len { g.s.dep_seen_epoch[g.s.dep_scratch[at].id] = 0; }
    g.s.dep_scratch.resize(deps);
    g.s.retry_wrapped = true;
    g.s.retry_trap_pos = g.s.traps.len;
    return err;
}

fn applyStreamJob(
    g: Generator&,
    id: u32,
    pkt: const u8[:],
    recording: bool,
    ev_vals: u32[>..<]&,
    ev_insts: u32[>..<]&,
    u32_buf: u32[>..]&,
    fld_buf: wasmty::Field[>..]&,
    eu: u32[>..<]&,
    et: u32[>..<]&,
    ev: Ty[>..<]&,
    ptmp: Ty[>..<]&,
    patch_offs: i64[>..<]&,
    patch_deltas: i64[>..<]&,
) -> bool, Error {
    // Reject stale jobs before replay changes the parent's tables.
    let kind = pkt[0];
    let specialized = kind != PAR_BODY;
    if kind != PAR_NEW_WORKER_BODY && specialized != hasWorkerSpec(g, id) { return false, Error.none; }
    let sv = squid_bytes::get_u64(pkt, 1) as! i64;
    let sf = squid_bytes::get_u64(pkt, 9) as! i64;
    let body_len = squid_bytes::get_u32(pkt, 17) as i64;
    let deps_len = squid_bytes::get_u32(pkt, 21) as i64;
    let inl_len = squid_bytes::get_u32(pkt, 25) as i64;
    let sites_len = squid_bytes::get_u32(pkt, 29) as i64;
    let ev_count = squid_bytes::get_u32(pkt, 33) as i64;
    let ev_bytes_len = squid_bytes::get_u32(pkt, 37) as i64;
    let patches_len = squid_bytes::get_u32(pkt, 41) as i64;
    let body_pos = PAR_HEADER_BYTES + (squid_bytes::get_u32(pkt, 45) as i64) * PAR_TABLE_BYTES;
    let expected = body_pos + body_len + deps_len * 4 + inl_len * 8 + sites_len * 16 + ev_bytes_len + patches_len * 9;
    if expected != pkt.len || (body_pos != PAR_HEADER_BYTES && !tablesMatch(g, pkt[PAR_HEADER_BYTES..body_pos])) {
        return false, Error.none;
    }
    let deps_pos = body_pos + body_len;
    let inl_pos = deps_pos + deps_len * 4;
    let sites_pos = inl_pos + inl_len * 8;
    let ev_pos = sites_pos + sites_len * 16;
    let patches_pos = ev_pos + ev_bytes_len;
    g.s.retry_wrapped = false;
    g.s.retry_trap_pos = g.s.traps.len;
    if specialized && kind != PAR_NEW_WORKER_BODY {
        let err = emitReplayedWrapper(g, id);
        if err != Error.none { return false, err; }
    }
    if ev_count != 0 {
        let rok, rerr = replayParallelEvents(g, id, kind == PAR_NEW_WORKER_BODY, pkt[ev_pos..ev_pos + ev_bytes_len], ev_count, pkt[PAR_HEADER_BYTES..body_pos], pkt[patches_pos..], ev_vals, ev_insts, u32_buf, fld_buf, eu, et, ev, ptmp);
        if rerr != Error.none { return false, rerr; }
        if !rok {
            // Serial emission finds what the replayed events created, traps
            // included. Constants among them can already refer to later traps.
            g.s.retry_trap_owner = id;
            g.s.retry_trap_end = g.s.traps.len;
            return false, Error.none;
        }
    } else {
        ev_vals.clear();
        ev_insts.clear();
    }
    // A synchronized specialization has two bodies. The parent owns the
    // public wrapper and the worker returns only the internal function.
    var target_fn = g.s.instances[id].function;
    if specialized {
        let spec_idx, si = squid_direct_function::findWorkerSpec(g, id);
        assert(spec_idx >= 0 && si >= 0 && g.s.retry_wrapped);
        target_fn = g.s.worker_specs[spec_idx].scc_fns[si];
    }
    g.s.sparks_vectorized += sv;
    g.s.sparks_scalar_fallback += sf;
    let body_start = g.module.text.len;
    patch_offs.clear();
    patch_deltas.clear();
    if patches_len == 0 {
        if body_len != 0 { g.module.text.append(pkt[body_pos..body_pos + body_len]); }
    } else {
        var cursor: i64 = 0;
        for pi in 0..patches_len {
            let pbase = patches_pos + pi * 9;
            let pkind = pkt[pbase];
            let poff = squid_bytes::get_u32(pkt, pbase + 1) as i64;
            let pev = squid_bytes::get_u32(pkt, pbase + 5) as i64;
            if poff > cursor { g.module.text.append(pkt[body_pos + cursor..body_pos + poff]); }
            let pval = patchValue(g, pkind, pev, ev_vals[..], ev_insts[..]);
            var ebuf: u8[8] = [0; 8];
            var elen: i64 = 0;
            if pkind == PAR_PATCH_CALL || pkind == PAR_PATCH_SIG {
                var v = pval as u64;
                while v >= 128 { ebuf[elen] = (v as! u8) | 128; elen += 1; v >>= 7; }
                ebuf[elen] = v as u8; elen += 1;
            } else {
                var rest = (pval as! i32) as i64;
                while rest < -64 || rest >= 64 { ebuf[elen] = (rest as! u8) | 128; elen += 1; rest >>= 7; }
                ebuf[elen] = (rest as! u8) & 127; elen += 1;
            }
            g.module.text.append(ebuf[..elen]);
            let d = elen - 1;
            if d != 0 {
                patch_offs.push(poff);
                patch_deltas.push(d);
            }
            cursor = poff + 1;
        }
        if cursor < body_len { g.module.text.append(pkt[body_pos + cursor..body_pos + body_len]); }
    }
    let final_body_len = g.module.text.len - body_start;
    let fn_idx = target_fn - (g.module.imports.len as u32);
    g.module.functions[fn_idx].body = wasm::Range { start: body_start, len: final_body_len };
    if g.s.track_deps {
        let dep_start = g.s.dep_list.len as u32;
        var dpos = deps_pos;
        for di in 0..deps_len {
            var dep_id = squid_bytes::get_u32(pkt, dpos);
            dpos += 4;
            if (dep_id & 0x80000000) != 0 {
                dep_id = ev_insts[(dep_id & 0x7fffffff) as i64];
            }
            g.s.dep_list.push(dep_id);
        }
        g.s.instances[id].deps_start = dep_start;
        g.s.instances[id].deps_len = deps_len as u32;
        var ipos = inl_pos;
        for ii in 0..inl_len {
            let ck = squid_bytes::get_u64(pkt, ipos);
            recordInlineEdge(g.s, ck, id);
            ipos += 8;
        }
    }
    if recording {
        var spos = sites_pos;
        for si in 0..sites_len {
            let sunit = squid_bytes::get_u32(pkt, spos);
            let snode = squid_bytes::get_u32(pkt, spos + 4);
            var soff = squid_bytes::get_u64(pkt, spos + 8) as! i64;
            spos += 16;
            if soff >= 0 && patch_offs.len != 0 {
                var adj: i64 = 0;
                for pdi in 0..patch_offs.len {
                    if patch_offs[pdi] < soff { adj += patch_deltas[pdi]; }
                    else { break; }
                }
                soff += adj;
            }
            reloc::pushBodySite(reloc::Site { sunit, snode, soff }, fn_idx, body_start);
        }
    }
    g.s.instances[id].emitted = true;
    return true, Error.none;
}

fn recordFunctionUse(g: Generator&, m: const Module&, ref: BindingRef, dispatched: bool = false) {
    if ref.binding == 0 { return; }
    if ref.unit == 0 {
        let kind = m.bindings[ref.binding].kind;
        if kind == iface::Kind.local || kind == iface::Kind.parameter { return; }
    }
    let target = g.resolve(m, ref);
    if target.binding == 0 || !g.hasUnit(target.unit) { return; }
    let owner .= g.units[target.unit - 1];
    let body .= owner.body(target.binding);
    if !body || !body.is_function || body.root == 0 { return; }
    let k = key64(target.unit, target.binding);
    let count, _ = g.s.direct_call_sites.get(k);
    let low = count & 0xffff;
    let disp = count & 0x10000;
    if dispatched || owner.node(body.root).tag == core::Tag.contract_method {
        if disp == 0 { g.s.direct_call_sites.put(k, 0x10000 | low); }
    } else if low < 1024 {
        g.s.direct_call_sites.put(k, disp | (low + 1));
    }
}

// Lets the workers of the next build predict what emission order decides.
fn rememberOutcome(g: const Generator&) {
    last_spec_outcomes.clear();
    for slot in spec_outcomes.slots { if slot.key != 0 { last_spec_outcomes.put(slot.key, slot.value); } }
    last_tables.clear();
    for slot in g.s.rodata_map.slots {
        if slot.key == 0 || slot.value == 0 { continue; }
        last_tables.put(slot.key, g.s.rodata_entries[(slot.value - 1) as i64].addr);
    }
}

fn emitAll(g: Generator&) -> Error {
    spec_outcomes.clear();
    nan_param_cache.clear();
    squid_direct_function::summarizeFieldReturns(g);
    // Frozen before openEmitPool forks. Count a curried apply chain once
    // at its head, including imported references and function values.
    g.s.direct_call_sites.clear();
    for m in g.units {
        for node, nid in m.nodes {
            if node.tag == core::Tag.call {
                recordFunctionUse(g, m, m.calls[node.a].target);
            } else if node.tag == core::Tag.reference {
                recordFunctionUse(g, m, m.reference(nid as u32));
            }
        }
        // Associated operators and projections select their target from
        // the concrete receiver. No syntactic count proves a unique use.
        for method in m.associated { recordFunctionUse(g, m, method.target, true); }
        for member in m.implementation_members {
            if member.kind == iface::ImplementationMemberKind.value {
                recordFunctionUse(g, m, BindingRef { member.target.unit, member.target.binding }, true);
            }
        }
    }
    var next: i64 = 0;
    var dispatched: i64 = 0;
    var pool_draining = false;
    let workers = wasm::emitWorkers();
    var allow_parallel = workers > 1 && squid_native::platform_is_linux() != 0 && !g.s.replaying;
    var pool_width: i64 = 0;
    var total_core_nodes: i64 = 0;
    if allow_parallel {
        for u in g.units { total_core_nodes += u.nodes.len; }
        if total_core_nodes < 75000 {
            allow_parallel = false;
        } else {
            var max_width: i64 = 12;
            if total_core_nodes < 200000 { max_width = 8; }
            pool_width = min(workers as i64, max_width);
            if pool_width <= 1 { allow_parallel = false; }
        }
    }
    var parallel_reserved = false;
    var pool = EmitPool {};
    var tr_chunk_sizes: u32[>..] = [];
    var sync_buf: u8[>..<] = [];
    var packet: u8[>..<] = [];
    var q_slots: u32[>..<] = [];
    var p_insts: u32[>..<] = [];
    var ev_vals: u32[>..<] = [];
    var ev_insts: u32[>..<] = [];
    var u32_buf: u32[>..] = [];
    var fld_buf: wasmty::Field[>..] = [];
    var eu: u32[>..<] = [];
    var et: u32[>..<] = [];
    var ev: Ty[>..<] = [];
    var ptmp: Ty[>..<] = [];
    var patch_offs: i64[>..<] = [];
    var patch_deltas: i64[>..<] = [];
    var result_err = Error.none;
    let recording = reloc::isRecording();
    var tr_serial_pre: u64 = 0;
    var tr_serial_between: u64 = 0;
    var tr_chunks: u64 = 0;
    var tr_pool_opens: u64 = 0;
    var tr_applied: u64 = 0;
    var tr_fallback: u64 = 0;
    var tr_reasons: u64[20] = [0; 20];
    let do_trace = emitTracing();
    var next_par: i64 = 0;
    var next_par_batch: i64 = 0;
    var next_sys_split: i64 = 0;
    while next < g.s.queue.len || next_par < g.s.par_workers.len || next_par_batch < g.s.par_batch_workers.len || next_sys_split < g.s.sys_split_workers.len {
        if next >= g.s.queue.len {
            if next_par < g.s.par_workers.len {
                let pid = next_par;
                next_par += 1;
                let error = squid_direct_function::emitParWorker(g, pid);
                if error != Error.none { result_err = error; break; }
                continue;
            }
            if next_par_batch < g.s.par_batch_workers.len {
                let bid = next_par_batch;
                next_par_batch += 1;
                let error = squid_direct_function::emitParBatchWorker(g, bid);
                if error != Error.none { result_err = error; break; }
                continue;
            }
            let sid = next_sys_split;
            next_sys_split += 1;
            let error = squid_direct_function::emitSysSplitWorker(g, sid);
            if error != Error.none { result_err = error; break; }
            continue;
        }
        if g.s.instances[g.s.queue[next]].emitted {
            next += 1;
            if next > dispatched { dispatched = next; }
            if pool.handle != 0 && pool_draining && next == dispatched {
                closeEmitPool(pool);
                pool_draining = false;
            }
            continue;
        }
        if allow_parallel {
            if pool.handle != 0 && (
                pool.has_rt != g.s.has_rt ||
                pool.has_memory != g.module.has_memory ||
                pool.host_slots != g.module.host_slots ||
                pool.exported_storage != g.s.exported_storage
            ) {
                closeEmitPool(pool);
                dispatched = next;
                pool_draining = false;
            }
            // A wide first call can expose a whole small program at once.
            // For medium inputs require both breadth and a live backlog.
            let large = total_core_nodes >= 200000;
            if pool.handle == 0 && g.s.queue.len - next >= 24 && (large || g.s.queue.len >= 64) {
                if !parallel_reserved {
                    parallel_reserved = true;
                    g.s.instance_index.reserve(if large { 8192 } else { 2048 });
                    if g.s.track_deps {
                        g.s.inlined_callees.reserve(if large { 2048 } else { 512 });
                        g.s.inline_edge_pairs.reserve(if large { 16384 } else { 4096 });
                        g.s.inline_edge_head.reserve(if large { 2048 } else { 512 });
                    }
                    g.s.polymorphic.reserve(if large { 1024 } else { 256 });
                    sync_buf.resize(if large { 262144 } else { 65536 }, 0);
                    sync_buf.clear();
                    packet.resize(if large { 65536 } else { 32768 }, 0);
                    packet.clear();
                }
                ensureAssociatedIndex(g);
                if !openEmitPool(g, pool, pool_width) {
                    allow_parallel = false;
                } else {
                    pool.stream_base = next;
                    dispatched = next;
                    pool_draining = false;
                    tr_pool_opens += 1;
                }
            }
            if pool.handle != 0 {
                if !pool_draining && dispatched < g.s.queue.len {
                    let avail = g.s.queue.len - dispatched;
                    let need_head = dispatched == next;
                    var should_push = false;
                    if need_head {
                        should_push = avail >= 2;
                    } else if avail >= 256 {
                        should_push = true;
                    } else {
                        let backlog = squid_native::emit_pool_backlog(pool.handle);
                        if avail >= 16 && backlog <= (pool.width as u32) * 2 {
                            should_push = true;
                        } else if avail >= 4 && backlog == 0 && !squid_native::emit_pool_job_ready(pool.handle, (next - pool.stream_base) as u32) {
                            should_push = true;
                        }
                    }
                    if should_push {
                        if pushStreamChunk(g, pool, dispatched, g.s.queue.len, need_head, sync_buf, q_slots, p_insts) {
                            dispatched = g.s.queue.len;
                            tr_chunks += 1;
                            if do_trace { tr_chunk_sizes.push(avail as u32); }
                        } else {
                            pool_draining = true;
                        }
                    }
                }
                if next < dispatched {
                    let id = g.s.queue[next];
                    let q_slot = (next - pool.stream_base) as u32;
                    next += 1;
                    let size = squid_native::emit_pool_wait_job(pool.handle, q_slot, pool.pids[0], pool.leader_count as u32);
                    var applied = false;
                    if size < 0 {
                        closeEmitPool(pool);
                        dispatched = next;
                        pool_draining = false;
                        tr_reasons[19] += 1;
                    } else {
                        var read_ok = true;
                        if size > 0 {
                            if size > packet.len { packet.resize(max(size, packet.len * 2), 0); }
                            read_ok = squid_native::emit_pool_read_job(pool.handle, q_slot, packet[0], size as u64);
                        }
                        if !read_ok {
                            closeEmitPool(pool);
                            dispatched = next;
                            pool_draining = false;
                            tr_reasons[19] += 1;
                        } else if size >= PAR_HEADER_BYTES {
                            let ok, aerr = applyStreamJob(
                                g, id, packet[..size], recording,
                                ev_vals, ev_insts, u32_buf, fld_buf, eu, et, ev, ptmp,
                                patch_offs, patch_deltas
                            );
                            if aerr != Error.none { result_err = aerr; break; }
                            applied = ok;
                        }
                        if !applied && read_ok {
                            if size == 2 && packet[0] == 0 && (packet[1] as i64) < 20 {
                                tr_reasons[packet[1] as i64] += 1;
                            } else if g.s.worker_map.contains(id as u64) {
                                tr_reasons[1] += 1;
                            } else if size >= PAR_HEADER_BYTES {
                                tr_reasons[18] += 1;
                            } else {
                                tr_reasons[0] += 1;
                            }
                        }
                    }
                    if applied {
                        tr_applied += 1;
                    } else {
                        tr_fallback += 1;
                        g.s.instances[id].emitted = true;
                        let error = squid_direct_function::emitInstance(g, id);
                        g.s.retry_trap_owner = 0xffffffff;
                        if error != Error.none { result_err = error; break; }
                    }
                    if pool.handle != 0 && pool_draining && next == dispatched {
                        closeEmitPool(pool);
                        pool_draining = false;
                    }
                    continue;
                }
                if pool_draining {
                    closeEmitPool(pool);
                    pool_draining = false;
                }
            }
        }
        let id = g.s.queue[next];
        next += 1;
        if next > dispatched { dispatched = next; }
        if tr_pool_opens == 0 { tr_serial_pre += 1; } else { tr_serial_between += 1; }
        g.s.instances[id].emitted = true;
        let error = squid_direct_function::emitInstance(g, id);
        if error != Error.none { result_err = error; break; }
    }
    if result_err == Error.none {
        if pool_width > 1 { rememberOutcome(g); }
        stopEmitPoolAsync(pool);
    } else {
        closeEmitPool(pool);
    }
    if do_trace {
        var line: u8[>..] = [];
        line.append("emit_trace: total_q="); putInt(line, g.s.queue.len as u64);
        line.append(" opens="); putInt(line, tr_pool_opens);
        line.append(" chunks="); putInt(line, tr_chunks);
        line.append(" pre="); putInt(line, tr_serial_pre);
        line.append(" between="); putInt(line, tr_serial_between);
        line.append(" applied="); putInt(line, tr_applied);
        line.append(" fallback="); putInt(line, tr_fallback);
        line.append(" reasons=[");
        for ri in 0..20 {
            if ri != 0 { line.push(','); }
            putInt(line, tr_reasons[ri]);
        }
        line.append("] cs=[");
        for wi in 0..tr_chunk_sizes.len {
            if wi != 0 { line.push(','); }
            putInt(line, tr_chunk_sizes[wi] as u64);
        }
        line.append("]\n");
        squid_native::debug_write(line[..]);
    }
    return result_err;
}
