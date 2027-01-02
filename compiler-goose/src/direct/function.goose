// One instance's Wasm body. A single pass over its Core body; every value is a
// list of Wasm locals in its type's layout, so projections share locals.
// Direct backend function emitter. The namespace continues in
// function_*.goose.
//
// `Fn` holds per-function lowering state. Inside this recursive
// code Goose lets references only be passed down, so every function takes
// the generator `g` and the body state `f`, `f` names its module by unit,
// and the lists are the tops of the stacks in emit.State from `f`'s marks.
namespace squid_direct_function;
namespace core = squid_check_core;
namespace ops = squid_check_storage_ops;
namespace types = squid_check_types;
namespace emit = squid_direct_emit;
namespace reloc = squid_direct_relocations;
namespace rt = squid_direct_runtime;
namespace wasmty = squid_direct_types;
namespace wasm = squid_direct_writer;
namespace iface = squid_reuse_principal_interface;
namespace intmap = squid_support_intmap;
import std;
import check.core;
import check.effects;
import check.types;
import check.storage_ops;
import check.storage_types;
import check.diagnostic_code;
import check.wire_schema;
import reuse.principal_interface;
import direct.writer;
import direct.types;
import direct.emit;
import direct.fork_reach;
import direct.leaving_closures;
import direct.runtime;
import direct.map;
import support.intmap;
import .function_ops;
import .function_values;
import .function_calls;
import .function_data;
import .function_control;
import .function_storage;
import .function_packed;
import .function_seq;
import .function_effects;
import .function_entry;
import .function_staging;
import .function_spark;
import .function_persist;
import .function_trace;
import .function_kernels;
import .function_lambda_sets;
import .function_batch;
import .function_memories;
import .function_three;
import .function_lanes;
import .function_record;

type Ty = u32;
type Error = wasmty::Error;
type Env = wasmty::Env;
type Module = core::Module;
type Generator = emit::Generator;
type Val = emit::Val;
type Vals = emit::Vals;
type Tys = emit::Tys;
type Words = emit::Words;
type InstanceKey = emit::InstanceKey;
type InstanceKind = emit::InstanceKind;
type BindingRef = core::BindingRef;
type TId = types::Id;
type ValType = wasm::ValType;
type Chars = const u8[:];

struct ScratchCut { target: u32 = 0, owner: u32 = 0, stack: u32 = 0 }
struct CheckedArray {
    slot: u32 = 0xffffffff,
    generation: u32 = 0,
    base: u32 = 0,
    length: u32 = 0,
    depth: u32 = 0
}
struct CheckedGrow {
    slot: u32 = 0xffffffff,
    generation: u32 = 0,
    entry: u32 = 0,
    depth: u32 = 0
}
let max_checked_views = 64;
let max_owner_facts = 128;
let max_scalar_masks = 128;
struct CheckedView {
    slot: u32 = 0xffffffff,
    generation: u32 = 0,
    start: u32 = 0,
    length: u32 = 0,
    base: u32 = 0,
    depth: u32 = 0
}
struct CheckedElem {
    slot: u32 = 0xffffffff,
    generation: u32 = 0,
    index: u32 = 0,
    step: u32 = 0,
    address: u32 = 0,
    val_local: u32 = 0xffffffff,
    val_ty: Ty = 0,
    known_tag: u32 = 0xffffffff,
    depth: u32 = 0
}
struct CheckedFieldVal {
    ptr: u32 = 0xffffffff,
    offset: u32 = 0,
    val: Val = Val {},
    depth: u32 = 0
}
struct CheckedBound {
    index: u32 = 0,
    bound: u32 = 0,
    sized_len_ty: TId = 0,
    depth: u32 = 0
}
struct CheckedLeBound {
    a: u32 = 0,
    b: u32 = 0,
    depth: u32 = 0
}
struct ConstTag { local: u32 = 0, tag: u32 = 0, depth: u32 = 0 }
struct CheckedRange {
    slot: u32 = 0xffffffff,
    generation: u32 = 0,
    index: u32 = 0,
    base: u32 = 0,
    length_ty: TId = 0,
    end_local: u32 = 0xffffffff,
    is_view: bool = false,
    trusted_view: bool = false,
    view_start: u32 = 0,
    host_ro_mem: u8 = 0
}
struct ComptimeFrame {
    binder: u32 = 0,
    is_variants: bool = false,
    is_range: bool = false,
    target_ty: Ty = 0,
    nominal_unit: u32 = 0,
    nominal_decl: u32 = 0,
    index: u32 = 0,
    ctor_tag: u32 = 0,
    name_id: u32 = 0,
    field_ty: Ty = 0,
    serial: u32 = 0,
    block_: u32 = 0,
    loop_node: u32 = 0,
    carry_slots: Vals = Vals {},
}
// Literal operands that an emitted instruction depends on through constant folding.
// Keep ordinary scalar operands relocatable until a code-generation decision uses them.
struct ConstOrigin { unit: u32 = 0, node: u32 = 0 }
struct FoldOrigins { literals: ConstOrigin[4] = [ConstOrigin {}; 4], count: i64 = 0 }
struct ConstU32 {
    local_id: u32 = 0,
    value: u32 = 0,
    unit: u32 = 0,
    node: u32 = 0,
    folded: FoldOrigins = FoldOrigins {},
}
struct ConstU64 {
    local_id: u32 = 0,
    value: u64 = 0,
    unit: u32 = 0,
    node: u32 = 0,
    folded: FoldOrigins = FoldOrigins {},
}
struct ExtU32U64 {
    u64_local: u32 = 0,
    u32_local: u32 = 0,
}
struct MutableOwner {
    slot: u32 = 0,
    generation: u32 = 0,
    depth: u32 = 0,
}
struct LoopInvariant {
    bindings_end: u32 = 0,
    serial: u32 = 0,
    node: u32 = 0,
    const_unit: u32 = 0,
    const_binding: u32 = 0,
    elide_nan: bool = false,
    value: Val = Val {},
}
struct LoopReciprocal {
    divisor: u32 = 0,
    multiplier: u32 = 0,
    shift: u32 = 0,
    check_at_use: bool = true,
    iv_local: u32 = 0xffffffff,
    iv_rem: u32 = 0xffffffff,
}
struct LoopReciprocalU64 {
    divisor: u32 = 0,
    from_u32: bool = false,
    m_lo: u32 = 0,
    m_hi: u32 = 0,
    sh1: u32 = 0,
    sh2: u32 = 0,
    check_at_use: bool = true,
}
struct CheckedMask {
    index: u32 = 0,
    max_local: u32 = 0xffffffff,
    max_const: u32 = 0,
    has_const: bool = false,
    depth: u32 = 0,
}
struct CheckedAdd {
    res: u32 = 0,
    base: u32 = 0xffffffff,
    idx: u32 = 0,
    c: u32 = 0,
    neg: bool = false,
    depth: u32 = 0,
}
struct CheckedSimdWindow {
    slot: u32 = 0,
    generation: u32 = 0,
    base_local: u32 = 0xffffffff,
    idx_local: u32 = 0,
    min_delta: i32 = 0,
    max_end_delta: i32 = 0,
    depth: u32 = 0,
}
struct CheckedAffineBound {
    base: u32 = 0xffffffff,
    end_local: u32 = 0,
    c: u32 = 0,
    bound: u32 = 0,
    depth: u32 = 0,
}
struct CheckedSub1 {
    res: u32 = 0,
    src: u32 = 0,
    depth: u32 = 0,
}
struct CheckedGeConst {
    local: u32 = 0,
    min_const: u32 = 0,
    origin_unit: u32 = 0,
    origin_node: u32 = 0,
    depth: u32 = 0,
}
struct PackedF32x4 {
    w0: u32 = 0,
    w1: u32 = 0,
    w2: u32 = 0,
    w3: u32 = 0,
    vloc: u32 = 0,
    depth: u32 = 0,
    is_float: bool = true,
    epoch: u64 = 0,
    written: u64 = 0,
}
struct CheckedPool {
    unit: u32 = 0,
    binding: u32 = 0,
    ty: Ty = 0,
    slot: u32 = 0,
    generation: u32 = 0,
    base: u32 = 0xffffffff,
    length: u32 = 0xffffffff,
    exact_length: u32 = 0xffffffff,
    depth: u32 = 0,
}
struct ProvenView {
    slot: u32 = 0,
    generation: u32 = 0,
    start: u32 = 0,
    length: u32 = 0,
    // A guarded check establishes an implication, never an owner for an empty view.
    nonempty_only: bool = false,
    guard_index: u32 = 0xffffffff,
    borrowed_param: bool = false,
    depth: u32 = 0,
}
let known_closure_host_view: u8 = 4;

// Statically known closure value within the current Wasm function (surviving
// inlineSmall boundaries via word-level propagation).
// kind: 1 = partial of named function, 2 = closure literal, 3 = partial of primitive.
// known_closure_host_view records that the callback returns a host-backed view.
struct KnownClosure {
    fn_local: u32 = 0,
    env_local: u32 = 0,
    kind: u8 = 0,
    unit: u32 = 0,
    id: u32 = 0,
    instance_id: u32 = 0,
    full_ty: Ty = 0,
    cap_count: u8 = 0,
    caps: Val[4] = [Val {}; 4],
    // Larger callback tuples reuse the literal's existing capture range.
    wide_caps: Vals = Vals {},
    cap_bindings: u32[4] = [0; 4],
    lambda_env: Env = Env {},
    depth: u32 = 0,
    evidence_context: u32 = 0,
    deferred: bool = false,
    materialized: bool = false,
    site_id: u32 = 0,
    site_unit: u32 = 0,
    parent_instance: u32 = 0,
    closure_ty: Ty = 0,
    caps_from_env: bool = false,
    cap_tys: Ty[4] = [0; 4],
}
// Flat local destination for an immediately-matched 2-variant sum (nullable-niche
// or flat nominal with a unit variant), avoiding arena allocation, stores, reloads,
// and (with `has_fail_branch`) even the discriminant tag local and branch test.
struct FlatSumDest {
    active: bool = false,
    slot: u32 = 0xffffffff,
    sum_ty: Ty = 0,
    null_tag: u32 = 0,
    some_tag: u32 = 0,
    payload_ty: Ty = 0,
    tag_local: u32 = 0,
    payload: Val = Val {},
    view_mems: u8[8] = [0xff; 8],
    some_deliveries: u32 = 0,
    has_fail_branch: bool = false,
    fail_depth: u32 = 0,
    returned_null: bool = false,
    is_flat_nominal: bool = false,
}
// An entry names the actual frame local, never the source binding that
// supplied it. Beyond the depth limit use the existing dynamic lookup.
struct LexicalFrame { operation: Ty = 0, address: u32 = 0, offset: u32 = 0, instance: u32 = 0 }
struct LoopCell {
    site: u32 = 0,
    address: u32 = 0xffffffff,
    value: Val = Val {},
    // Four local instructions with up to five bytes per index, and
    // two loads with single-byte alignments and offsets.
    prefix: u8[32] = [0; 32],
    len: i64 = 0,
}
struct HandlerStorage {
    base: u32 = 0,
    bytes: u32 = 0,
    size_at: i64 = 0,
    body_at: i64 = 0,
    active: bool = false,
}
let max_exit_merges = 64;
struct ExitMerge {
    count: i64 = 0,
    saved: u32[max_exit_merges] = [0; max_exit_merges],
    starts: i64[max_exit_merges] = [0; max_exit_merges],
    ends: i64[max_exit_merges] = [0; max_exit_merges],
}

struct SparkBuffer {
    serial: u32 = 0,
    node: u32 = 0,
    base: u32 = 0,
    length: u32 = 0,
}

struct CondSnap {
    valid: bool = false,
    for_true: bool = false,
    unit: u32 = 0,
    node: u32 = 0,
    depth: u32 = 0,
    arrays: CheckedArray[16] = [CheckedArray {}; 16],
    arrays_len: i64 = 0,
    grows: CheckedGrow[16] = [CheckedGrow {}; 16],
    grows_len: i64 = 0,
    views: CheckedView[8] = [CheckedView {}; 8],
    views_len: i64 = 0,
    pviews: ProvenView[16] = [ProvenView {}; 16],
    pviews_len: i64 = 0,
    pools: CheckedPool[8] = [CheckedPool {}; 8],
    pools_len: i64 = 0,
    fields: CheckedFieldVal[16] = [CheckedFieldVal {}; 16],
    fields_len: i64 = 0,
    bounds: CheckedBound[16] = [CheckedBound {}; 16],
    bounds_len: i64 = 0,
    le: CheckedLeBound[8] = [CheckedLeBound {}; 8],
    le_len: i64 = 0,
    ge: CheckedGeConst[8] = [CheckedGeConst {}; 8],
    ge_len: i64 = 0,
    mutables: MutableOwner[16] = [MutableOwner {}; 16],
    mutables_len: i64 = 0,
}

// `Fn.shared_blocks`.
let SHARED_BLOCKS_UNKNOWN: u8 = 0;
let SHARED_BLOCKS_NONE: u8 = 1;
let SHARED_BLOCKS_SOME: u8 = 2;
struct Fn {
    // Whether a fork may be open, or open a journal, while this function
    // runs. Helpers shared between instances keep the default.
    may_fork: bool = true,
    exit_merge: ExitMerge = ExitMerge {},
    spark_buffer: SparkBuffer = SparkBuffer {},
    handler_state: Val = Val {},
    handler_payload: Val = Val {},
    loop_cell: LoopCell = LoopCell {},
    handler_storage: HandlerStorage = HandlerStorage {},
    abort_depth: u32 = 0,
    // Snapshot around an expression to include inlined bodies and all
    // specialized dispatch arms. A capture consumes its own sources.
    abort_sources: u64 = 0,
    lexical: LexicalFrame[16] = [LexicalFrame {}; 16],
    lexical_len: i64 = 0,
    inline_operation_frame: u32 = 0xffffffff,
    inline_operation_offset: u32 = 0,
    response_allocation: u32 = 0,
    // While an empty array is made that the next statement fills to its capacity.
    exact_fill: bool = false,
    // Scoped to an append loop. A proven reservation needs no limit
    // local. Open-ended streams refill through runtime.push instead.
    // The last loop that starts with an array that was just made, and is empty.
    fresh_loop: u64 = 0,
    append_slot: u32 = 0xffffffff,
    append_generation: u32 = 0xffffffff,
    append_entry: u32 = 0,
    append_base: u32 = 0,
    append_length: u32 = 0,
    append_limit: u32 = 0xffffffff,
    append_columns: u32[16] = [0; 16],

    // Only stable value locals have facts. Loop-carried copies and mutable
    // counters start out unknown. An in-place array carry keeps its handle.
    const_u32: ConstU32[128] = [ConstU32 {}; 128],
    const_u32_len: i64 = 0,
    const_u64: ConstU64[24] = [ConstU64 {}; 24],
    const_u64_len: i64 = 0,
    ext_u32_u64: ExtU32U64[16] = [ExtU32U64 {}; 16],
    ext_u32_u64_len: i64 = 0,
    known_mutable: MutableOwner[max_owner_facts] = [MutableOwner {}; max_owner_facts],
    known_mutable_len: i64 = 0,
    invariants: LoopInvariant[8] = [LoopInvariant {}; 8],
    invariants_len: i64 = 0,
    loop_reciprocals: LoopReciprocal[8] = [LoopReciprocal {}; 8],
    loop_reciprocals_len: i64 = 0,
    loop_reciprocals_u64: LoopReciprocalU64[8] = [LoopReciprocalU64 {}; 8],
    loop_reciprocals_u64_len: i64 = 0,
    read_ramp_base: u32 = 0xffffffff,
    read_ramp_start: u32 = 0,
    read_ramp_step: u32 = 0,
    checked_range: CheckedRange = CheckedRange {},
    checked_arrays: CheckedArray[128] = [CheckedArray {}; 128],
    checked_arrays_len: i64 = 0,
    checked_grows: CheckedGrow[max_owner_facts] = [CheckedGrow {}; max_owner_facts],
    checked_grows_len: i64 = 0,
    checked_views: CheckedView[max_checked_views] = [CheckedView {}; max_checked_views],
    checked_views_len: i64 = 0,
    proven_views: ProvenView[64] = [ProvenView {}; 64],
    proven_views_len: i64 = 0,
    checked_pools: CheckedPool[32] = [CheckedPool {}; 32],
    checked_pools_len: i64 = 0,
    exported: bool = false,
    // Statically known backing memory of Tag.view locals (by word-0 slot local):
    // 0 = guest memory 0, 1 = host read-only memory 1, 2 = dynamic (check slot == host_ro_view_slot).
    view_mem_locals: u32[64] = [0; 64],
    view_mem_kinds: u8[64] = [0; 64],
    view_mem_len: i64 = 0,
    checked_elems: CheckedElem[8] = [CheckedElem {}; 8],
    checked_elems_len: i64 = 0,
    checked_field_vals: CheckedFieldVal[max_owner_facts] = [CheckedFieldVal {}; max_owner_facts],
    checked_field_vals_len: i64 = 0,
    cond_snap: CondSnap = CondSnap {},
    checked_bounds: CheckedBound[64] = [CheckedBound {}; 64],
    checked_bounds_len: i64 = 0,
    checked_le: CheckedLeBound[32] = [CheckedLeBound {}; 32],
    checked_le_len: i64 = 0,
    checked_ge_const: CheckedGeConst[16] = [CheckedGeConst {}; 16],
    checked_ge_const_len: i64 = 0,
    checked_masks: CheckedMask[max_scalar_masks] = [CheckedMask {}; max_scalar_masks],
    checked_masks_len: i64 = 0,
    checked_adds: CheckedAdd[32] = [CheckedAdd {}; 32],
    checked_adds_len: i64 = 0,
    checked_simd: CheckedSimdWindow[32] = [CheckedSimdWindow {}; 32],
    checked_simd_len: i64 = 0,
    checked_affines: CheckedAffineBound[16] = [CheckedAffineBound {}; 16],
    checked_affines_len: i64 = 0,
    checked_sub1: CheckedSub1[16] = [CheckedSub1 {}; 16],
    checked_sub1_len: i64 = 0,
    packed_f32x4: PackedF32x4[16] = [PackedF32x4 {}; 16],
    packed_f32x4_len: i64 = 0,
    comptime_frames: ComptimeFrame[16] = [ComptimeFrame {}; 16],
    comptime_len: i64 = 0,
    sites_base:i64=0,
    scratch_body: u32 = 0,
    scratch_cut: ScratchCut = ScratchCut {},
    // Uniquely-owned boxed bindings eligible for FBIP same-shape reuse.
    unique_boxed: intmap::Map = intmap::Map {},
    // Non-escaping, non-boxed field projection references already emitted on unique_boxed bindings.
    unique_boxed_safe_refs: intmap::Map = intmap::Map {},
    // Mutually-exclusive sibling branch merge uses of bindings at the active loop depth.
    excl_merge_bindings: u32[64] = [0; 64],
    excl_merge_depths: u32[64] = [0; 64],
    excl_merge_base: i64 = 0,
    excl_merge_len: i64 = 0,
    // Active mutually-exclusive if/match arms at the active loop depth.
    excl_arm_ctrl: u32[32] = [0; 32],
    excl_arm_active: u32[32] = [0; 32],
    excl_arm_depth: u32[32] = [0; 32],
    excl_arm_idx: u32[32] = [0; 32],
    excl_arm_base: i64 = 0,
    excl_arm_len: i64 = 0,
    // Already-finished diverging if/match arm subtrees that cannot have run on the continuing path.
    dead_subtrees: u32[64] = [0; 64],
    dead_subtrees_depth: u32[64] = [0; 64],
    dead_subtrees_base: i64 = 0,
    dead_subtrees_len: i64 = 0,
    // Currently-active if/match arms whose every path exits the function (return/panic).
    exiting_arm_ctrl: u32[16] = [0; 16],
    exiting_arm_body: u32[16] = [0; 16],
    exiting_arm_depth: u32[16] = [0; 16],
    exiting_arm_base: i64 = 0,
    exiting_arm_len: i64 = 0,
    // Current project node whose copiedBox pointer is consumed immediately without escaping.
    non_escaping_project_node: u32 = 0,
    // Most recent project node that snapshotted a pure-data copiedBox into a fresh stack block.
    last_snapshot_box_node: u32 = 0,
    // Outer curried parameters of an inlined multi-arg lambda proven not captured in its peeled body.
    inlined_uncaptured: u32[8] = [0; 8],
    inlined_uncaptured_len: i64 = 0,
    // Transitive depth of cross-function KnownClosure specialization for this body.
    call_spec_depth: u8 = 0,
    // Parameters specialized to pure module-level `const` function-records via CallSpec.
    const_rec_bindings: u32[4] = [0; 4],
    const_rec_units: u32[4] = [0; 4],
    const_rec_targets: u32[4] = [0; 4],
    const_rec_len: i64 = 0,
    const_rec_local_ids: u32[8] = [0; 8],
    const_rec_local_tys: Ty[8] = [0; 8],
    const_rec_local_units: u32[8] = [0; 8],
    const_rec_local_targets: u32[8] = [0; 8],
    const_rec_local_len: i64 = 0,
    // Binding depth, optionally tagged WRITABLE_ONLY to exclude in-place reuse.
    unique_owned: intmap::Map = intmap::Map {},
    loop_depth: u32 = 0,
    promote_tail_return_depth: u32 = 0,
    indirect_bound_binding: u32 = 0,
    indirect_bound_len: u32 = 0,
    owned_uses_computed: bool = false,
    owned_uses: intmap::Map = intmap::Map {},
    owned_flows: intmap::Map = intmap::Map {},
    // Reads that may keep the value past the expression they are in. The last
    // read in evaluation order, lengths included: twice its node, plus one
    // when it is among the kept ones.
    owned_kept: intmap::Map = intmap::Map {},
    owned_last: intmap::Map = intmap::Map {},
    owned_passing: bool = false,
    reuse_nodes: u32[4] = [0; 4],
    reuse_nodes_len: i64 = 0,
    reuse_block: u32 = 0,
    reuse_ty: Ty = 0,
    reuse_preexisting: bool = false,
    reuse_check_path: bool = false,
    // The local of the block `newBlock` made last, unless it is a slot.
    newest_block: u32 = 0xffffffff,
    // Whether a block this function reads can be written by others, once known.
    shared_blocks: u8 = SHARED_BLOCKS_UNKNOWN,
    // A reference to handler state whose reader only wants a part of it.
    place_read: u32 = 0,
    boxed_noop_alias: bool = false,
    boxed_update_copied: bool = false,
    boxed_update_rhs_node: u32 = 0,
    // The module of this body, as `g.units[unit - 1]`.
    unit: u32,
    // The instance's type variables, refined as emission learns the concrete
    // type of each expression (dependent field/element results).
    env: Env = Env {},
    instance_id: u32 = 0,
    evidence_context: u32 = 0,
    // Distinguishes this body's entries in the generator's shared tables.
    serial: u32 = 0,
    // The call node whose arguments are being typed.
    current_call: u32 = 0,
    // Set while evaluating a direct field value of a record literal.
    field_value: bool = false,
    // Nested forwarding / inlining resolutions in progress (bounded against cycles).
    forward_depth: u32 = 0,
    inline_depth: u32 = 0,
    inline_steps: u32 = 0,
    enclosing_loop: bool = false,
    inlined_proven_all: bool = false,
    const_tags: ConstTag[8] = [ConstTag {}; 8],
    const_tags_len: i64 = 0,
    // Stores of memory-holding values into untracked cells/effects: a loop body
    // or function that makes one cannot release its allocations.
    memory_stores: u32 = 0,
    // Where this body's part of each generator stack begins. Installed
    // providers are the first `handles_len` entries from `handles_base`:
    // Pop without restoring after a failed operand, so the
    // count is kept here and the stack itself is only cut when the body ends.
    handles_base: i64 = 0,
    handles_len: u32 = 0,
    handle_cells_base: i64 = 0,
    code_base: i64 = 0,
    locals_base: i64 = 0,
    shadows_base: i64 = 0,
    labels_base: i64 = 0,
    physical_labels_base: i64 = 0,
    parameter_words: u32 = 0,
    bindings: intmap::Map = intmap::Map {},
    with_cells: intmap::Map = intmap::Map {},
    depth: u32 = 0,
    // Set when this body allocates environment memory or receives a value
    // that may refer to it; such a body restores the stack on exit unless
    // its result can hold that memory.
    allocates: bool = false,
    // Allocation events so far, so a loop can tell whether its body allocated.
    allocations: u32 = 0,
    // How many of them are calls that only handed on what this body returns
    // as well, like the state that a function changes for its caller.
    handed_on: u32 = 0,
    // Direct child Core node eligible to elide F32 NaN canonicalization because
    // its immediate parent is itself a canonicalizing consumer.
    elide_f32_nan_node: u32 = 0,
    elide_narrow_mask_node: u32 = 0,
    // Immediately-matched nullable-niche sum flattened into Wasm locals (no heap outline).
    pending_flat_sum: FlatSumDest = FlatSumDest {},
    pending_flat_sum_node: u32 = 0,
    pending_flat_sum_used: bool = false,
    active_flat_sum: FlatSumDest = FlatSumDest {},
    // In-place flat multi-word return destination for inlineSmall (loop-carry coalescing).
    pending_dest_val: Val = Val {},
    pending_dest_node: u32 = 0,
    pending_dest_used: bool = false,
    // Terminal loop-carry binding eligible to write straight into its carry.iteration locals.
    inplace_carry_bind: u32 = 0,
    // Whether the current loop's in-place `if` arm allocated a replacement value for its carry.
    inplace_carry_replaced: bool = false,
    inplace_carry_val: Val = Val {},
    // Iterator loop pattern_bind eligible to write its updated cursor straight into carry.iteration locals.
    iter_carry_pat_bind: u32 = 0,
    iter_carry_val: Val = Val {},
    // Lazily computed per-body map of local F32 bindings whose NaN payload may be observed.
    nan_elide_computed: bool = false,
    nan_observed: intmap::Map = intmap::Map {},
    // True when emitting an inlined body whose caller ignores NaN payloads on the return value.
    return_ignores_nan: bool = false,
    // Active block node whose result consumer ignores NaN payloads.
    elide_nan_block: u32 = 0,
    // Immutable let bindings and arm-local refinements, newest first on lookup.
    finite_f32: F32Fact[32] = [F32Fact {}; 32],
    finite_f32_len: i64 = 0,
    f32_branch: u32 = 0,
    f32_scope: u64 = 0,
    // Set on prefix iterations 0..end-2 of a pure-FP counted loop whose final
    // iteration canonicalizes all overwritten F32 outputs to exact 0x7fc00000.
    defer_f32_nan: bool = false,
    // The body of a loop whose steps each write some elements.
    record_body: u32 = 0,
    // A loop of which lanes have done the first steps, for all the steps of the
    // loop around it, and the local with the step that it goes on from.
    resume_loop: u32 = 0,
    resume_unit: u32 = 0,
    resume_at: u32 = 0,
    // Non-zero while emitting an inlined function body via `inlineSmall`.
    inlined_body_binding: u32 = 0,
    // Source of arguments for this exact inline expansion.
    inline_call_unit: u32 = 0,
    inline_call_node: u32 = 0,
    // Facts belong to this emitted instance. No node ids survive an edit.
    storage_facts: StorageFacts[16] = [StorageFacts {}; 16],
    storage_facts_len: i64 = 0,
    // Non-zero while emitting an inlined lambda/const body root in `f.unit`.
    inlined_body_root: u32 = 0,
    // A pipeline may keep a named target, a mapper, a partial and
    // a forwarding step live for each entry of inlining_targets.
    known_closures: KnownClosure[128] = [KnownClosure {}; 128],
    known_closures_len: i64 = 0,
    has_deferred_closures: bool = false,
    // Active targets currently being inlined by `inlineSmall` (cycle guard for `@[inline]`).
    inlining_targets: BindingRef[32] = [BindingRef { 0, 0 }; 32],
    inlining_targets_len: i64 = 0,
    inlining_targets_base: i64 = 0,
    // A verified single traversal can pass a skip through a lambda without
    // relaxing the separate recursion guard for inlining.
    stream_seek_base: i64 = 0,
    // Prevents recursive loop-specialization cloning.
    in_specialized_loop: bool = false,
    // The loop whose index a pass before it has already moved ahead.
    scanned_loop: u32 = 0,
    spec_loop_depth: u32 = 0,
    // 6A: Local holding 1 iff the pre-scanned indirect index array is strictly increasing.
    indirect_bound_distinct_local: u32 = 0xffffffff,
    // Tail-call optimization state:
    // `fn_return_block`: outermost Core block of a named body (returns targeting it exit the fn).
    // `self_tco_loop`: Wasm loop depth for MVP self-tail-call-to-loop lowering (0xffffffff if none).
    // `self_tco_inputs`: parameter value slots rebound on each self-tail-call backedge.
    // `tail_call_node`: exact Core `Tag.call` node currently being emitted in function tail position.
    // `tco_inhibit`: > 0 inside `fork`, `inlineSmall`, etc. where tail jumps must not fire.
    // `emitted_return_call`: true if Wasm 3.0 `return_call` fired (suppresses entry/exit release wrap).
    fn_return_block: u32 = 0,
    self_tco_loop: u32 = 0xffffffff,
    self_tco_inputs: Vals = Vals {},
    tail_call_node: u32 = 0,
    direct_returns: bool = false,
    // Where the body of the function records its marks. The statements before it open no storage, so what they
    // return leaves the function at once.
    lead: Lead = Lead {},
    assoc_tco_local: u32 = 0xffffffff,
    assoc_tco_opcode: u8 = 0,
    assoc_tco_ty: Ty = 0,
    tco_inhibit: u32 = 0,
    emitted_return_call: bool = false,
    // 7B: `@array.fill` node IDs proved completely overwritten by an immediately following 0..n loop.
    skip_fill_nodes: u32[8] = [0; 8],
    skip_fill_len: i64 = 0,
    // Backend-only stack-inlined small fixed local arrays (skip owner table open/check/release).
    direct_arrays: emit::DirectArray[192] = [emit::DirectArray {}; 192],
    direct_arrays_len: i64 = 0,
    soa_arrays: emit::SoaArray[32] = [emit::SoaArray {}; 32],
    soa_arrays_len: i64 = 0,
    // The innermost `if` or `case`: its depth, and how many arms went on so far.
    arms_depth: u32 = 0,
    arms_falling: u32 = 0,
    // Active specialized recursive worker state (never cleared by invalidateCheckedContainers).
    worker_spec: i64 = -1,
    worker_scc_idx: i64 = -1,
    // The newest facts in `g.s.worker_facts`: arrays that this function got as a
    // base and a length, and arrays that it got as an entry.
    worker_r: i64 = -1,
    worker_m: i64 = -1,
    worker_v: i64 = -1,
    // 1-level small-leaf peeling state inside a self-recursive worker.
    peel_active: bool = false,
    peel_d_idx: i64 = -1,
    peel_prefix_parent: u32 = 0,
    peel_if_pos: i64 = -1,
    peel_force_leaf: bool = false,
    // 1-level terminal-arm peeling for non-TCO tagged-sum recursive workers.
    tag_peel_active: bool = false,
    tag_peel_in_progress: bool = false,
    tag_peel_pool_idx: i64 = -1,
    tag_peel_idx_param: i64 = -1,
    tag_peel_match_node: u32 = 0,
    tag_peel_arm_idx: i64 = -1,
    tag_peel_ctor_tag: u32 = 0,
    tag_peel_elem_ty: Ty = 0,
    tag_peel_elem_step: u32 = 0,
    tag_peel_payload_off: u32 = 0,
    // Set while emitting a `par_spark` / `use_batch` parallel worker (no nested par dispatch).
    in_par_worker: bool = false,
    // Intercepts a hoisted pure row consumer during the serial outer fold loop (#290).
    par_fused_node: u32 = 0,
    par_fused_unit: u32 = 0,
    par_fused_depth: u32 = 0,
    par_fused_val: Val = Val {},
}

fn recordSkipFillNode(f: Fn&, id: u32) {
    if id == 0 || f.skip_fill_len >= 8 { return; }
    for i in 0..f.skip_fill_len {
        if f.skip_fill_nodes[i] == id { return; }
    }
    f.skip_fill_nodes[f.skip_fill_len] = id;
    f.skip_fill_len += 1;
}
fn findDirectArray(f: const Fn&, binding: u32) -> i64 {
    if binding == 0 { return -1; }
    var at = f.direct_arrays_len;
    while at > 0 {
        at -= 1;
        if f.direct_arrays[at].unit == f.unit && f.direct_arrays[at].binding == binding { return at; }
    }
    return -1;
}
fn findDirectArrayBySlot(f: const Fn&, slot_local: u32) -> i64 {
    if isShadowWord(slot_local) { return -1; }
    var at = f.direct_arrays_len;
    while at > 0 {
        at -= 1;
        if f.direct_arrays[at].slot_local == slot_local { return at; }
    }
    return -1;
}
recursive fn collectDirectArrayWordOffsets(g: Generator&, ty: Ty, base_off: i64, out_off: i64[16]&, out_len: i64&, depth: i64 = 0) {
    if depth > 6 || out_len >= 16 { return; }
    let n = g.types.node(ty);
    match n.tag {
        array, view => {
            out_off[out_len] = base_off;
            out_len += 1;
        },
        tuple => {
            let boxed, berr = g.types.boxed(ty);
            if berr != Error.none || boxed { return; }
            var off = base_off;
            for item in g.types.tupleItems(ty) {
                let lay, lerr = g.types.layout(item);
                if lerr != Error.none { return; }
                collectDirectArrayWordOffsets(g, item, off, out_off, out_len, depth + 1);
                off += lay.len;
            }
        },
        record => {
            let boxed, berr = g.types.boxed(ty);
            if berr != Error.none || boxed { return; }
            var off = base_off;
            for fi in 0..(n.b as i64) {
                let fty = g.types.recordField(ty, fi).ty;
                let lay, lerr = g.types.layout(fty);
                if lerr != Error.none { return; }
                collectDirectArrayWordOffsets(g, fty, off, out_off, out_len, depth + 1);
                off += lay.len;
            }
        },
        nominal => {
            let boxed, berr = g.types.boxed(ty);
            if berr != Error.none || boxed { return; }
            let cases, cerr = g.types.variants(ty);
            if cerr != Error.none || cases.len != 1 { return; }
            let pty = g.types.variant_payloads[cases.payloads];
            collectDirectArrayWordOffsets(g, pty, base_off, out_off, out_len, depth + 1);
        },
        _ => {},
    }
}
fn valHasDirectArray(g: Generator&, f: const Fn&, value: Val) -> bool {
    if f.direct_arrays_len == 0 || value.len < 2 { return false; }
    let tag = tagOf(g, value.ty);
    if tag == wasmty::Tag.array || tag == wasmty::Tag.view {
        return findDirectArrayBySlot(f, w(g, value, 0)) >= 0;
    }
    if tag != wasmty::Tag.tuple && tag != wasmty::Tag.record && tag != wasmty::Tag.nominal {
        return false;
    }
    var offs: i64[16] = [0; 16];
    var olen: i64 = 0;
    collectDirectArrayWordOffsets(g, value.ty, 0, offs, olen, 0);
    for oi in 0..olen {
        let pos = offs[oi];
        if pos + 1 < (value.len as i64) && findDirectArrayBySlot(f, w(g, value, pos)) >= 0 {
            return true;
        }
    }
    return false;
}
fn makePreservingDirectVal(g: Generator&, f: Fn&, ty: Ty, template: Val, id: u32) -> Val, Error {
    let words, err = g.types.layout(ty);
    if err != Error.none { return neverVal(), g.typeFailure(g.units[f.unit - 1], id); }
    if words.len != (template.len as i64) { return fresh(g, f, ty, id); }
    var offs: i64[16] = [0; 16];
    var olen: i64 = 0;
    collectDirectArrayWordOffsets(g, ty, 0, offs, olen, 0);
    let start = g.s.words.len as u32;
    for wi in 0..words.len {
        var keep = false;
        for oi in 0..olen {
            let p = offs[oi];
            if (wi == p || wi == p + 1) && p + 1 < (template.len as i64) && findDirectArrayBySlot(f, w(g, template, p)) >= 0 {
                keep = true;
                break;
            }
        }
        if keep {
            g.s.words.push(w(g, template, wi));
        } else {
            g.s.words.push(local(g, f, words[wi]));
        }
    }
    return Val { ty, start, words.len as u32 }, Error.none;
}
fn isDirectNonAos(da: const emit::DirectArray&) -> bool {
    return da.scalar_packed || da.soa_idx >= 0;
}
fn recordDirectArray(f: Fn&, binding: u32, slot_local: u32, base: u32, len_local: u32, length: u32, elem_ty: Ty, step: u32, scalar_packed: bool = false, pack_lo: u32 = 0xffffffff, pack_hi: u32 = 0xffffffff, static_addr: u32 = 0, soa_idx: i32 = -1) {
    if binding == 0 { return; }
    let entry = emit::DirectArray { f.unit, binding, slot_local, base, len_local, length, elem_ty, step, f.depth, scalar_packed, pack_lo, pack_hi, static_addr, soa_idx };
    var at = f.direct_arrays_len;
    while at > 0 {
        at -= 1;
        if f.direct_arrays[at].depth < f.depth { break; }
        if binding != 0xffffffff && f.direct_arrays[at].unit == f.unit && f.direct_arrays[at].binding == binding {
            f.direct_arrays[at] = entry;
            return;
        }
    }
    if f.direct_arrays_len >= 192 { return; }
    f.direct_arrays[f.direct_arrays_len] = entry;
    f.direct_arrays_len += 1;
}
// Saves the direct arrays made deeper than `depth` for `restoreArrays`.
fn holdArrays(g: Generator&, f: const Fn&, depth: u32) {
    for at in 0..f.direct_arrays_len {
        if f.direct_arrays[at].depth > depth { g.s.held_arrays.push(f.direct_arrays[at]); }
    }
}
// Makes the arrays saved since `mark` known again at this depth.
fn restoreArrays(g: Generator&, f: Fn&, mark: i64) {
    for at in mark..g.s.held_arrays.len {
        if f.direct_arrays_len >= 192 { break; }
        var entry = g.s.held_arrays[at];
        entry.depth = f.depth;
        f.direct_arrays[f.direct_arrays_len] = entry;
        f.direct_arrays_len += 1;
    }
    g.s.held_arrays.resize(mark);
}
// Called where an arm of the innermost `if` or `case` goes on after it.
fn armFalls(g: Generator&, f: Fn&) {
    f.arms_falling += 1;
    if f.arms_falling == 1 { holdArrays(g, f, f.arms_depth); }
}
// An `if` or `case`. Where only one arm goes on, the names it binds are the
// names after it, so the direct arrays it made stay known.
recursive fn branch(g: Generator&, f: Fn&, id: u32, is_if: bool, elide_nan: bool = false) -> Val, Error {
    let depth = f.arms_depth;
    let falling = f.arms_falling;
    let mark = g.s.held_arrays.len;
    f.arms_depth = f.depth;
    f.arms_falling = 0;
    let saved_branch = f.f32_branch;
    if is_if { f.f32_branch = id; }
    let value, error = if is_if { ifNode(g, f, id, elide_nan) } else { match_(g, f, id) };
    f.f32_branch = saved_branch;
    if error != Error.none || f.arms_falling != 1 { g.s.held_arrays.resize(mark); }
    restoreArrays(g, f, mark);
    f.arms_depth = depth;
    f.arms_falling = falling;
    return value, error;
}
// The words of a worker's array are no slot and generation, so every value
// that holds one must be known here.
fn findWorkerFact(g: const Generator&, newest: i64, slot: u32, generation: u32) -> i64 {
    var at = newest;
    while at >= 0 {
        let fact = g.s.worker_facts[at];
        if fact.slot == slot && fact.generation == generation { return at; }
        at = fact.next;
    }
    return -1;
}
fn findWorkerR(g: const Generator&, f: const Fn&, slot: u32, generation: u32) -> i64 {
    return findWorkerFact(g, f.worker_r, slot, generation);
}
fn recordWorkerR(g: Generator&, f: Fn&, slot: u32, generation: u32, base: u32, length: u32) {
    if findWorkerR(g, f, slot, generation) >= 0 { return; }
    g.s.worker_facts.push(emit::WorkerFact { slot: slot, generation: generation, base: base, length: length, next: f.worker_r });
    f.worker_r = (g.s.worker_facts.len as i64) - 1;
}
// Unlike a cache entry, the private two-word ABI must survive cache
// eviction and calls. Only immutable view locals are registered here.
fn findWorkerV(g: const Generator&, f: const Fn&, slot: u32, generation: u32) -> i64 {
    return findWorkerFact(g, f.worker_v, slot, generation);
}
fn recordWorkerV(g: Generator&, f: Fn&, view: Val, base: u32, length: u32) {
    let slot = w(g, view, 0);
    let gen = w(g, view, 1);
    g.s.worker_facts.push(emit::WorkerFact { slot: slot, generation: gen, base: base, length: length, next: f.worker_v });
    f.worker_v = g.s.worker_facts.len - 1;
    recordViewMem(f, slot, 0);
    recordCheckedView(f, slot, gen, w(g, view, 2), length, base);
}
fn findWorkerM(g: const Generator&, f: const Fn&, slot: u32, generation: u32) -> i64 {
    return findWorkerFact(g, f.worker_m, slot, generation);
}
fn recordWorkerM(g: Generator&, f: Fn&, slot: u32, generation: u32, entry: u32) {
    if findWorkerM(g, f, slot, generation) >= 0 { return; }
    g.s.worker_facts.push(emit::WorkerFact { slot: slot, generation: generation, entry: entry, next: f.worker_m });
    f.worker_m = (g.s.worker_facts.len as i64) - 1;
}
fn forgetWorkerFact(g: Generator&, at: i64) {
    g.s.worker_facts[at].slot = 0xffffffff;
    g.s.worker_facts[at].generation = 0xffffffff;
}
fn consumeSkipFillNode(f: Fn&, id: u32) -> bool {
    if id == 0 || f.skip_fill_len == 0 { return false; }
    for i in 0..f.skip_fill_len {
        if f.skip_fill_nodes[i] == id {
            f.skip_fill_nodes[i] = 0;
            return true;
        }
    }
    return false;
}

fn addConstOrigin(out: FoldOrigins&, unit: u32, node: u32) -> bool {
    if node == 0 { return true; }
    for i in 0..out.count {
        if out.literals[i].unit == unit && out.literals[i].node == node { return true; }
    }
    if out.count == 4 { return false; }
    out.literals[out.count] = ConstOrigin { unit, node };
    out.count += 1;
    return true;
}
fn mergeConstOrigins(out: FoldOrigins&, unit: u32, node: u32, folded: const FoldOrigins&) -> bool {
    if !addConstOrigin(out, unit, node) { return false; }
    for i in 0..folded.count {
        let origin = folded.literals[i];
        if !addConstOrigin(out, origin.unit, origin.node) { return false; }
    }
    return true;
}
fn useConstOrigins(unit: u32, node: u32, folded: const FoldOrigins&) {
    if node != 0 { reloc::unpatchableOperand(unit, node); }
    for i in 0..folded.count {
        let origin = folded.literals[i];
        reloc::unpatchableOperand(origin.unit, origin.node);
    }
}
fn constU32(f: const Fn&, local_id: u32, allow_folded: bool = false) -> ConstU32, bool {
    for at in 0..f.const_u32_len {
        let fact = f.const_u32[at];
        if fact.local_id == local_id && fact.unit != 0xffffffff && (allow_folded || fact.folded.count == 0) { return fact, true; }
    }
    return ConstU32 {}, false;
}
fn isAnyConstU32(f: const Fn&, local_id: u32) -> bool {
    for at in 0..f.const_u32_len {
        if f.const_u32[at].local_id == local_id { return true; }
    }
    return false;
}
fn recordConstU32(f: Fn&, local_id: u32, value: u32, unit: u32 = 0, node: u32 = 0, folded: FoldOrigins = FoldOrigins {}) {
    if f.const_u32_len >= 128 {
        for i in 1..128 { f.const_u32[i - 1] = f.const_u32[i]; }
        f.const_u32_len = 127;
    }
    f.const_u32[f.const_u32_len] = ConstU32 { local_id, value, unit, node, folded };
    f.const_u32_len += 1;
}
fn useConstU32(fact: ConstU32) {
    useConstOrigins(fact.unit, fact.node, fact.folded);
}
fn constU64(f: const Fn&, local_id: u32, allow_folded: bool = false) -> ConstU64, bool {
    for at in 0..f.const_u64_len {
        let fact = f.const_u64[at];
        if fact.local_id == local_id && fact.unit != 0xffffffff && (allow_folded || fact.folded.count == 0) { return fact, true; }
    }
    return ConstU64 {}, false;
}
fn isAnyConstU64(f: const Fn&, local_id: u32) -> bool {
    for at in 0..f.const_u64_len {
        if f.const_u64[at].local_id == local_id { return true; }
    }
    return false;
}
fn recordConstU64(f: Fn&, local_id: u32, value: u64, unit: u32 = 0, node: u32 = 0, folded: FoldOrigins = FoldOrigins {}) {
    if f.const_u64_len >= 24 { return; }
    f.const_u64[f.const_u64_len] = ConstU64 { local_id, value, unit, node, folded };
    f.const_u64_len += 1;
}
fn useConstU64(fact: ConstU64) {
    useConstOrigins(fact.unit, fact.node, fact.folded);
}
fn recordExtU32U64(f: Fn&, u64_local: u32, u32_local: u32) {
    if f.ext_u32_u64_len >= 16 { return; }
    f.ext_u32_u64[f.ext_u32_u64_len] = ExtU32U64 { u64_local, u32_local };
    f.ext_u32_u64_len += 1;
}
fn findExtU32U64(f: const Fn&, u64_local: u32) -> u32, bool {
    var i = f.ext_u32_u64_len;
    while i > 0 {
        i -= 1;
        if f.ext_u32_u64[i].u64_local == u64_local { return f.ext_u32_u64[i].u32_local, true; }
    }
    return 0, false;
}
fn recordCheckedMask(f: Fn&, index: u32, max_local: u32, max_const: u32, has_const: bool) {
    if f.checked_masks_len >= max_scalar_masks { return; }
    f.checked_masks[f.checked_masks_len] = CheckedMask { index, max_local, max_const, has_const, f.depth };
    f.checked_masks_len += 1;
}
fn findCheckedMask(f: const Fn&, index: u32) -> i64 {
    var i = f.checked_masks_len;
    while i > 0 {
        i -= 1;
        if f.checked_masks[i].index == index { return i; }
    }
    return -1;
}
fn recordDomainMask(g: const Generator&, f: Fn&, val: Val) {
    if val.len != 1 { return; }
    let loc = w(g, val, 0);
    if isShadowWord(loc) { return; }
    let ok, lo, hi, is_signed = g.types.domainBounds32(val.ty);
    if ok && !is_signed {
        if findCheckedMask(f, loc) < 0 {
            recordCheckedMask(f, loc, 0xffffffff, hi, true);
        }
        if lo >= 1 {
            recordCheckedBound(f, 0xfffffffe, loc);
            recordCheckedGeConst(f, loc, lo, 0, 0);
        }
    }
}
fn recordCheckedAdd(f: Fn&, res: u32, base: u32, idx: u32, c: u32, neg: bool = false) {
    if f.checked_adds_len >= 32 { return; }
    f.checked_adds[f.checked_adds_len] = CheckedAdd { res, base, idx, c, neg, f.depth };
    f.checked_adds_len += 1;
}
fn findCheckedAdd(f: const Fn&, res: u32) -> i64 {
    var i = f.checked_adds_len;
    while i > 0 {
        i -= 1;
        if f.checked_adds[i].res == res { return i; }
    }
    return -1;
}
fn recordCheckedSimdWindow(f: Fn&, slot: u32, generation: u32, base_local: u32, idx_local: u32, min_delta: i32, max_end_delta: i32) {
    if f.checked_simd_len >= 32 { return; }
    f.checked_simd[f.checked_simd_len] = CheckedSimdWindow { slot, generation, base_local, idx_local, min_delta, max_end_delta, f.depth };
    f.checked_simd_len += 1;
}
fn findCheckedSimdWindow(f: const Fn&, slot: u32, generation: u32, base_local: u32, idx_local: u32, delta: i32, end_delta: i32) -> i64 {
    var i = f.checked_simd_len;
    while i > 0 {
        i -= 1;
        let e = f.checked_simd[i];
        let match_arr = if slot == 0xffffffff {
            e.slot == 0xffffffff && (e.generation == generation || findCheckedLe(f, e.generation, generation) >= 0)
        } else {
            e.slot == slot && e.generation == generation
        };
        if match_arr && e.base_local == base_local && e.idx_local == idx_local &&
            delta >= e.min_delta && end_delta <= e.max_end_delta {
            return i;
        }
    }
    return -1;
}
fn hasCheckedSimdIdx(f: const Fn&, idx_local: u32) -> bool {
    for i in 0..f.checked_simd_len {
        if f.checked_simd[i].idx_local == idx_local { return true; }
    }
    return false;
}
fn recordCheckedAffine(f: Fn&, base: u32, end_local: u32, c: u32, bound: u32) {
    if f.checked_affines_len >= 16 { return; }
    f.checked_affines[f.checked_affines_len] = CheckedAffineBound { base, end_local, c, bound, f.depth };
    f.checked_affines_len += 1;
}
fn findCheckedAffine(f: const Fn&, base: u32, end_local: u32, c: u32, bound: u32) -> i64 {
    var i = f.checked_affines_len;
    while i > 0 {
        i -= 1;
        let e = f.checked_affines[i];
        if e.base != base { continue; }
        if e.bound != bound && findCheckedLe(f, e.bound, bound) < 0 && findCheckedBound(f, e.bound, bound) < 0 { continue; }
        if (e.end_local == end_local || findCheckedLe(f, end_local, e.end_local) >= 0 || findCheckedBound(f, end_local, e.end_local) >= 0) && c <= e.c {
            return i;
        }
        if c == 1 && e.c == 0 && findCheckedSub1(f, end_local, e.end_local) >= 0 && findCheckedBound(f, end_local, e.end_local) >= 0 {
            return i;
        }
    }
    return -1;
}
fn recordCheckedSub1(f: Fn&, res: u32, src: u32) {
    if f.checked_sub1_len >= 16 { return; }
    f.checked_sub1[f.checked_sub1_len] = CheckedSub1 { res, src, f.depth };
    f.checked_sub1_len += 1;
}
fn findCheckedSub1(f: const Fn&, res: u32, src: u32) -> i64 {
    var i = f.checked_sub1_len;
    while i > 0 {
        i -= 1;
        let e = f.checked_sub1[i];
        if e.res == res && e.src == src { return i; }
    }
    return -1;
}
// The local writers have no Fn. Keep a small per-emitter-thread write
// history, including writes inside an inline frame whose cache is later
// discarded. Bucket collisions only discard a possible hit. Both entry
// unpacking and ordinary packing record immediately after their last set.
var pack_write_clock: u64 = 0;
var pack_write_epoch: u64 = 0;
var pack_last_write: u64[1024] = [0; 1024];

fn packWordUnchanged(g: const Generator&, word: u32, since: u64) -> bool {
    var lid = word;
    if isShadowWord(word) { lid = g.s.v128_shadows[shadowIndex(word)].vloc; }
    return pack_last_write[lid & 1023] <= since;
}
fn recordPackedF32x4(f: Fn&, w0: u32, w1: u32, w2: u32, w3: u32, vloc: u32, is_float: bool = true) {
    if f.packed_f32x4_len != 0 && f.packed_f32x4[0].epoch != pack_write_epoch { f.packed_f32x4_len = 0; }
    if f.packed_f32x4_len >= f.packed_f32x4.len { return; }
    f.packed_f32x4[f.packed_f32x4_len] = PackedF32x4 { w0, w1, w2, w3, vloc, f.depth, is_float, pack_write_epoch, pack_write_clock };
    f.packed_f32x4_len += 1;
}
fn packF32x4Cached(g: Generator&, f: Fn&, w0: u32, w1: u32, w2: u32, w3: u32, is_float: bool = true) -> u32 {
    var i = f.packed_f32x4_len;
    while i > 0 {
        i -= 1;
        let e = f.packed_f32x4[i];
        if e.epoch != g.s.shadow_epoch { break; }
        if e.depth > f.depth || e.is_float != is_float ||
            e.w0 != w0 || e.w1 != w1 || e.w2 != w2 || e.w3 != w3 { continue; }
        if packWordUnchanged(g, w0, e.written) && packWordUnchanged(g, w1, e.written) &&
            packWordUnchanged(g, w2, e.written) && packWordUnchanged(g, w3, e.written) &&
            packWordUnchanged(g, e.vloc, e.written) { return e.vloc; }
        break;
    }
    let vloc = local(g, f, VT_v128);
    lget(g, w0);
    simdOp(g, if is_float { SIMD_f32x4_splat } else { SIMD_i32x4_splat });
    let replace = if is_float { SIMD_f32x4_replace_lane } else { SIMD_i32x4_replace_lane };
    if w1 != w0 { lget(g, w1); simdLaneOp(g, replace, 1); }
    if w2 != w0 { lget(g, w2); simdLaneOp(g, replace, 2); }
    if w3 != w0 { lget(g, w3); simdLaneOp(g, replace, 3); }
    lset(g, vloc);
    recordPackedF32x4(f, w0, w1, w2, w3, vloc, is_float);
    return vloc;
}
fn isMutableOwnerTag(tag: wasmty::Tag) -> bool {
    return tag == wasmty::Tag.array || tag == wasmty::Tag.packed || tag == wasmty::Tag.seq;
}
fn knownMutable(g: const Generator&, f: const Fn&, owner: Val) -> bool {
    if !isMutableOwnerTag(tagOf(g, owner.ty)) || g.types.arrayFrozen(owner.ty) { return false; }
    let slot = w(g, owner, 0);
    let generation = w(g, owner, 1);
    for at in 0..f.known_mutable_len {
        let fact = f.known_mutable[at];
        if fact.slot == slot && fact.generation == generation { return true; }
    }
    return false;
}
fn recordMutableAtDepth(g: const Generator&, f: Fn&, owner: Val, depth: u32) {
    if !isMutableOwnerTag(tagOf(g, owner.ty)) || g.types.arrayFrozen(owner.ty) || knownMutable(g, f, owner) { return; }
    if f.known_mutable_len >= max_owner_facts {
        evictCheckedFact(f.known_mutable[..], depth);
        f.known_mutable_len -= 1;
    }
    f.known_mutable[f.known_mutable_len] = MutableOwner { w(g, owner, 0), w(g, owner, 1), depth };
    f.known_mutable_len += 1;
}
fn recordMutable(g: const Generator&, f: Fn&, owner: Val) {
    recordMutableAtDepth(g, f, owner, 0);
}
fn recordMutableScoped(g: const Generator&, f: Fn&, owner: Val) {
    recordMutableAtDepth(g, f, owner, f.depth);
}

// Some lowering paths temporarily switch units or compile a field default
// with different bindings. Neither node IDs nor binding IDs cross frames.
fn activeF32(f: const Fn&) -> bool { return f.f32_scope == emit::key64(f.unit, f.serial); }
fn hasFiniteF32(f: const Fn&, binding: u32) -> bool {
    if !activeF32(f) || binding == 0 { return false; }
    var i = f.finite_f32_len;
    while i > 0 {
        i -= 1;
        if f.finite_f32[i].binding == binding { return f.finite_f32[i].spark_leaf; }
    }
    return false;
}
fn recordFiniteF32(g: const Generator&, f: Fn&, binding: u32, r: F32Range) {
    if binding == 0 || !activeF32(f) || !r.ordered || f.finite_f32_len >= f.finite_f32.len { return; }
    // Spark's leaf query supplies only a binding ID, even inside helpers
    // from another unit. Only expose unambiguous IDs and its original bound.
    var leaf = magnitudeF32(r) <= f32_one + 33;
    if leaf {
        for unit in g.units {
            if unit.unit != f.unit && binding < unit.bindings.len { leaf = false; break; }
        }
    }
    f.finite_f32[f.finite_f32_len] = F32Fact { binding, r, leaf };
    f.finite_f32_len += 1;
}

// Materialization is reusable within straight-line code. An extraction in
// one arm of a branch (or in a possibly empty loop) does not dominate its exit.
inline fn op(g: Generator&, value: u8) {
    if value == OP_else_ || value == OP_end || value == OP_if_ || value == OP_block || value == OP_loop {
        g.s.shadow_epoch += 1;
    }
    g.s.code.push(value);
}
inline fn noteLocalWrite(g: Generator&, index: u32) {
    pack_write_clock += 1;
    pack_write_epoch = g.s.shadow_epoch;
    pack_last_write[index & 1023] = pack_write_clock;
    if g.s.packed_pair.epoch != 0 && (index == g.s.packed_pair.first ||
        index == g.s.packed_pair.second || index == g.s.packed_pair.vloc) {
        g.s.packed_pair.epoch = 0;
    }
}
fn opIndex(g: Generator&, value: u8, index: u32) {
    if value == OP_local_set || value == OP_local_tee { noteLocalWrite(g, index); }
    if value == OP_local_get && isShadowWord(index) { lget(g, index); return; }
    g.s.code.push(value);
    if g.s.parallel_readonly {
        if (value == OP_call || value == OP_return_call) && emit::tryPatchCall(g, index) { return; }
        if (value == OP_call_indirect || value == OP_return_call_indirect) && emit::tryPatchSig(g, index) { return; }
    }
    if index < 128 { g.s.code.push(index as u8); } else { wasm::uleb(g.s.code, index); }
}
inline fn uleb(g: Generator&, value: u32) {
    if value < 128 { g.s.code.push(value as u8); } else { wasm::uleb(g.s.code, value); }
}
inline fn opIndexRaw(g: Generator&, value: u8, index: u32) {
    if value == OP_local_set || value == OP_local_tee { noteLocalWrite(g, index); }
    g.s.code.push(value);
    if index < 128 { g.s.code.push(index as u8); } else { wasm::uleb(g.s.code, index); }
}
// Shadow words can be projected, flattened or passed around like ordinary
// immutable words. All scalar machine reads converge here, including reads
// from only part of a tuple or from a larger product containing one.
let shadow_word_bit: u32 = 0x80000000;
inline fn isShadowWord(word: u32) -> bool { return (word & shadow_word_bit) != 0; }
inline fn shadowIndex(word: u32) -> u32 { return (word & ~shadow_word_bit) >> 2; }
fn lget(g: Generator&, id: u32) {
    if !isShadowWord(id) {
        opIndexRaw(g, OP_local_get, id);
        return;
    }
    let at = shadowIndex(id);
    let shadow = g.s.v128_shadows[at];
    let lane = id & 3;
    let bit: u32 = 1 << lane;
    let available = if shadow.materialized_at == g.s.shadow_epoch { shadow.materialized_lanes } else { 0 };
    if (available & bit) == 0 {
        var opcode = if shadow.is_float { SIMD_f32x4_extract_lane } else { SIMD_i32x4_extract_lane };
        if shadow.is_wide {
            opcode = if shadow.is_float { SIMD_f64x2_extract_lane } else { SIMD_i64x2_extract_lane };
        }
        opIndexRaw(g, OP_local_get, shadow.vloc);
        simdLaneOp(g, opcode, lane as u8);
        lset(g, shadow.w0 + lane);
        g.s.v128_shadows[at].materialized_at = g.s.shadow_epoch;
        g.s.v128_shadows[at].materialized_lanes = available | bit;
    }
    opIndexRaw(g, OP_local_get, shadow.w0 + lane);
}
fn lset(g: Generator&, id: u32) { opIndexRaw(g, OP_local_set, id); }
fn ltee(g: Generator&, id: u32) { opIndexRaw(g, OP_local_tee, id); }
fn gget(g: Generator&, id: u32) { opIndexRaw(g, OP_global_get, id); }
fn gset(g: Generator&, id: u32) { opIndexRaw(g, OP_global_set, id); }
fn callf(g: Generator&, function: u32) { opIndex(g, OP_call, function); }
fn i32Const(g: Generator&, value: u32) {
    g.s.code.push(OP_i32_const);
    if value < 64 { g.s.code.push(value as u8); return; }
    wasm::sleb(g.s.code, (value as! i32));
}
fn i64Const(g: Generator&, value: i64) {
    op(g, OP_i64_const);
    wasm::sleb(g.s.code, value);
}
fn f32Const(g: Generator&, bits: u32) {
    g.s.code.push(OP_f32_const);
    wasm::word(g.s.code, bits);
}
fn f64Const(g: Generator&, low: u32, high: u32) {
    op(g, OP_f64_const);
    wasm::word(g.s.code, low);
    wasm::word(g.s.code, high);
}
fn pushConstant(g: Generator&, ty: Ty, low: u32, high: u32 = 0) {
    match tagOf(g, ty) {
        f32_ => { f32Const(g, low); },
        f64_ => { f64Const(g, low, high); },
        i64_, u64_ => { i64Const(g, ((low as u64) | ((high as u64) << 32)) as! i64); },
        i8_ => { i32Const(g, ((low as! i8) as i32) as! u32); },
        i16_ => { i32Const(g, ((low as! i16) as i32) as! u32); },
        _ => { i32Const(g, low); },
    }
}
fn pushZero(g: Generator&, kind: ValType) {
    match kind {
        VT_i64 => { i64Const(g, 0); },
        VT_f64 => { f64Const(g, 0, 0); },
        VT_f32 => { f32Const(g, 0); },
        _ => { i32Const(g, 0); },
    }
}
// Opens a structured block (void by default) and returns its depth.
fn open(g: Generator&, f: Fn&, kind: u8, result: u8 = 0x40) -> u32 {
    op(g, kind);
    g.s.code.push(result);
    f.depth += 1;
    return f.depth;
}
fn close(g: Generator&, f: Fn&) {
    op(g, OP_end);
    f.depth -= 1;
    popCheckedArrays(f, f.depth);
}
fn popCheckedArrays(f: Fn&, max_depth: u32) {
    while f.checked_arrays_len > 0 && f.checked_arrays[f.checked_arrays_len - 1].depth > max_depth {
        f.checked_arrays_len -= 1;
    }
    while f.checked_grows_len > 0 && f.checked_grows[f.checked_grows_len - 1].depth > max_depth {
        f.checked_grows_len -= 1;
    }
    while f.checked_views_len > 0 && f.checked_views[f.checked_views_len - 1].depth > max_depth {
        f.checked_views_len -= 1;
    }
    while f.checked_elems_len > 0 && f.checked_elems[f.checked_elems_len - 1].depth > max_depth {
        f.checked_elems_len -= 1;
    }
    while f.checked_field_vals_len > 0 && f.checked_field_vals[f.checked_field_vals_len - 1].depth > max_depth {
        f.checked_field_vals_len -= 1;
    }
    while f.checked_bounds_len > 0 && f.checked_bounds[f.checked_bounds_len - 1].depth > max_depth {
        f.checked_bounds_len -= 1;
    }
    while f.checked_le_len > 0 && f.checked_le[f.checked_le_len - 1].depth > max_depth {
        f.checked_le_len -= 1;
    }
    while f.checked_ge_const_len > 0 && f.checked_ge_const[f.checked_ge_const_len - 1].depth > max_depth {
        f.checked_ge_const_len -= 1;
    }
    while f.const_tags_len > 0 && f.const_tags[f.const_tags_len - 1].depth > max_depth {
        f.const_tags_len -= 1;
    }
    while f.checked_masks_len > 0 && f.checked_masks[f.checked_masks_len - 1].depth > max_depth {
        f.checked_masks_len -= 1;
    }
    while f.checked_adds_len > 0 && f.checked_adds[f.checked_adds_len - 1].depth > max_depth {
        f.checked_adds_len -= 1;
    }
    while f.checked_simd_len > 0 && f.checked_simd[f.checked_simd_len - 1].depth > max_depth {
        f.checked_simd_len -= 1;
    }
    while f.checked_affines_len > 0 && f.checked_affines[f.checked_affines_len - 1].depth > max_depth {
        f.checked_affines_len -= 1;
    }
    while f.checked_sub1_len > 0 && f.checked_sub1[f.checked_sub1_len - 1].depth > max_depth {
        f.checked_sub1_len -= 1;
    }
    while f.proven_views_len > 0 && f.proven_views[f.proven_views_len - 1].depth > max_depth {
        f.proven_views_len -= 1;
    }
    while f.checked_pools_len > 0 && f.checked_pools[f.checked_pools_len - 1].depth > max_depth {
        f.checked_pools_len -= 1;
    }
    while f.packed_f32x4_len > 0 && f.packed_f32x4[f.packed_f32x4_len - 1].depth > max_depth {
        f.packed_f32x4_len -= 1;
    }
    while f.direct_arrays_len > 0 && f.direct_arrays[f.direct_arrays_len - 1].depth > max_depth {
        f.direct_arrays_len -= 1;
    }
    while f.known_closures_len > 0 && f.known_closures[f.known_closures_len - 1].depth > max_depth {
        f.known_closures_len -= 1;
    }
    if f.known_mutable_len != 0 {
        var mout: i64 = 0;
        for mi in 0..f.known_mutable_len {
            let entry = f.known_mutable[mi];
            if entry.depth == 0 || entry.depth <= max_depth {
                f.known_mutable[mout] = entry;
                mout += 1;
            }
        }
        f.known_mutable_len = mout;
    }
}
fn popCheckedArraysAt(f: Fn&, depth: u32) {
    while f.checked_arrays_len > 0 && f.checked_arrays[f.checked_arrays_len - 1].depth >= depth {
        f.checked_arrays_len -= 1;
    }
    while f.checked_grows_len > 0 && f.checked_grows[f.checked_grows_len - 1].depth >= depth {
        f.checked_grows_len -= 1;
    }
    while f.checked_views_len > 0 && f.checked_views[f.checked_views_len - 1].depth >= depth {
        f.checked_views_len -= 1;
    }
    while f.proven_views_len > 0 && f.proven_views[f.proven_views_len - 1].depth >= depth {
        f.proven_views_len -= 1;
    }
    while f.checked_pools_len > 0 && f.checked_pools[f.checked_pools_len - 1].depth >= depth {
        f.checked_pools_len -= 1;
    }
    while f.checked_elems_len > 0 && f.checked_elems[f.checked_elems_len - 1].depth >= depth {
        f.checked_elems_len -= 1;
    }
    while f.checked_field_vals_len > 0 && f.checked_field_vals[f.checked_field_vals_len - 1].depth >= depth {
        f.checked_field_vals_len -= 1;
    }
    while f.checked_bounds_len > 0 && f.checked_bounds[f.checked_bounds_len - 1].depth >= depth {
        f.checked_bounds_len -= 1;
    }
    while f.checked_le_len > 0 && f.checked_le[f.checked_le_len - 1].depth >= depth {
        f.checked_le_len -= 1;
    }
    while f.checked_ge_const_len > 0 && f.checked_ge_const[f.checked_ge_const_len - 1].depth >= depth {
        f.checked_ge_const_len -= 1;
    }
    while f.const_tags_len > 0 && f.const_tags[f.const_tags_len - 1].depth >= depth {
        f.const_tags_len -= 1;
    }
    while f.checked_masks_len > 0 && f.checked_masks[f.checked_masks_len - 1].depth >= depth {
        f.checked_masks_len -= 1;
    }
    while f.checked_adds_len > 0 && f.checked_adds[f.checked_adds_len - 1].depth >= depth {
        f.checked_adds_len -= 1;
    }
    while f.checked_simd_len > 0 && f.checked_simd[f.checked_simd_len - 1].depth >= depth {
        f.checked_simd_len -= 1;
    }
    while f.checked_affines_len > 0 && f.checked_affines[f.checked_affines_len - 1].depth >= depth {
        f.checked_affines_len -= 1;
    }
    while f.checked_sub1_len > 0 && f.checked_sub1[f.checked_sub1_len - 1].depth >= depth {
        f.checked_sub1_len -= 1;
    }
    while f.packed_f32x4_len > 0 && f.packed_f32x4[f.packed_f32x4_len - 1].depth >= depth {
        f.packed_f32x4_len -= 1;
    }
    while f.direct_arrays_len > 0 && f.direct_arrays[f.direct_arrays_len - 1].depth >= depth {
        f.direct_arrays_len -= 1;
    }
    while f.known_closures_len > 0 && f.known_closures[f.known_closures_len - 1].depth >= depth {
        f.known_closures_len -= 1;
    }
    if f.known_mutable_len != 0 {
        var mout: i64 = 0;
        for mi in 0..f.known_mutable_len {
            let entry = f.known_mutable[mi];
            if entry.depth == 0 || entry.depth < depth {
                f.known_mutable[mout] = entry;
                mout += 1;
            }
        }
        f.known_mutable_len = mout;
    }
}
fn findCheckedPool(f: const Fn&, unit: u32, binding: u32, ty: Ty) -> i64 {
    var i = f.checked_pools_len;
    while i > 0 {
        i -= 1;
        let e = f.checked_pools[i];
        if e.unit == unit && e.binding == binding && e.ty == ty { return i; }
    }
    return -1;
}
fn findCheckedPoolByHandle(f: const Fn&, slot: u32, generation: u32) -> i64 {
    var i = f.checked_pools_len;
    while i > 0 {
        i -= 1;
        let e = f.checked_pools[i];
        if e.slot == slot && e.generation == generation { return i; }
    }
    return -1;
}
fn recordCheckedPool(f: Fn&, unit: u32, binding: u32, ty: Ty, slot: u32, generation: u32, exact_length: u32) {
    if findCheckedPool(f, unit, binding, ty) >= 0 || f.checked_pools_len >= 32 { return; }
    f.checked_pools[f.checked_pools_len] = CheckedPool { unit: unit, binding: binding, ty: ty, slot: slot, generation: generation, exact_length: exact_length, depth: f.depth };
    f.checked_pools_len += 1;
}
fn findProvenView(f: const Fn&, slot: u32, generation: u32, start: u32, length: u32, nonempty: bool = false) -> i64 {
    var i = f.proven_views_len;
    while i > 0 {
        i -= 1;
        let e = f.proven_views[i];
        if e.slot != slot || e.generation != generation || e.start != start || e.length != length { continue; }
        if e.nonempty_only && !nonempty { continue; }
        if e.guard_index != 0xffffffff && findCheckedBound(f, e.guard_index, length) < 0 { continue; }
        return i;
    }
    return -1;
}
// Keep insertion order so popping a block still removes a suffix. Prefer
// to evict a fact from this scope before dropping a dominating proof.
fn evictCheckedFact<T>(facts: T[:], depth: u32) {
    var first: i64 = 0;
    while first < facts.len && facts[first].depth < depth { first += 1; }
    if first == facts.len { first = 0; }
    for i in first..(facts.len - 1) { facts[i] = facts[i + 1]; }
}
fn recordProvenView(f: Fn&, slot: u32, generation: u32, start: u32, length: u32,
    nonempty_only: bool = false, borrowed_param: bool = false, guard_index: u32 = 0xffffffff) {
    if findProvenView(f, slot, generation, start, length, nonempty_only) >= 0 { return; }
    if f.proven_views_len == f.proven_views.len {
        evictCheckedFact(f.proven_views[..], f.depth);
        f.proven_views_len -= 1;
    }
    f.proven_views[f.proven_views_len] = ProvenView { slot: slot, generation: generation, start: start, length: length,
        nonempty_only: nonempty_only, borrowed_param: borrowed_param, guard_index: guard_index, depth: f.depth };
    f.proven_views_len += 1;
}
// Move only handle and descriptor proofs to the pending intersection. An
// entry computed in just one arm cannot be read on another arm.
fn promoteHandleProofs(f: Fn&, depth: u32) {
    for i in 0..f.checked_grows_len {
        if f.checked_grows[i].depth > depth { f.checked_grows[i].depth = depth; }
    }
    for i in 0..f.proven_views_len {
        if f.proven_views[i].depth > depth { f.proven_views[i].depth = depth; }
    }
}
fn intersectHandleProofs(f: Fn&, grows: const CheckedGrow[:], views: const ProvenView[:]) {
    var kept: i64 = 0;
    for i in 0..f.checked_grows_len {
        var right = f.checked_grows[i];
        let at = findGrowIn(grows, right.slot, right.generation);
        if at < 0 { continue; }
        if grows[at].entry != right.entry {
            if right.slot == right.generation { continue; }
            // A shadow from just one arm adds nothing to the outer proof.
            if findGrowIn(f.checked_grows[..kept], right.slot, right.generation) >= 0 { continue; }
            right.entry = 0xffffffff;
        }
        f.checked_grows[kept] = right;
        kept += 1;
    }
    f.checked_grows_len = kept;
    kept = 0;
    for i in 0..f.proven_views_len {
        var right = f.proven_views[i];
        for left in views {
            if left.slot != right.slot || left.generation != right.generation || left.start != right.start ||
                left.length != right.length || left.guard_index != right.guard_index { continue; }
            right.nonempty_only = left.nonempty_only || right.nonempty_only;
            right.borrowed_param = left.borrowed_param && right.borrowed_param;
            f.proven_views[kept] = right;
            kept += 1;
            break;
        }
    }
    f.proven_views_len = kept;
}
fn promoteCheckedFactsTo(f: Fn&, min_depth: u32, to_depth: u32) {
    if min_depth == 0 { return; }
    for i in 0..f.checked_arrays_len { if f.checked_arrays[i].depth >= min_depth { f.checked_arrays[i].depth = to_depth; } }
    for i in 0..f.checked_grows_len { if f.checked_grows[i].depth >= min_depth { f.checked_grows[i].depth = to_depth; } }
    for i in 0..f.checked_views_len { if f.checked_views[i].depth >= min_depth { f.checked_views[i].depth = to_depth; } }
    for i in 0..f.proven_views_len { if f.proven_views[i].depth >= min_depth { f.proven_views[i].depth = to_depth; } }
    for i in 0..f.checked_pools_len { if f.checked_pools[i].depth >= min_depth { f.checked_pools[i].depth = to_depth; } }
    for i in 0..f.checked_field_vals_len { if f.checked_field_vals[i].depth >= min_depth { f.checked_field_vals[i].depth = to_depth; } }
    for i in 0..f.checked_bounds_len { if f.checked_bounds[i].depth >= min_depth { f.checked_bounds[i].depth = to_depth; } }
    for i in 0..f.checked_le_len { if f.checked_le[i].depth >= min_depth { f.checked_le[i].depth = to_depth; } }
    for i in 0..f.checked_ge_const_len { if f.checked_ge_const[i].depth >= min_depth { f.checked_ge_const[i].depth = to_depth; } }
    for i in 0..f.checked_masks_len { if f.checked_masks[i].depth >= min_depth { f.checked_masks[i].depth = to_depth; } }
    for i in 0..f.checked_adds_len { if f.checked_adds[i].depth >= min_depth { f.checked_adds[i].depth = to_depth; } }
    for i in 0..f.checked_simd_len { if f.checked_simd[i].depth >= min_depth { f.checked_simd[i].depth = to_depth; } }
    for i in 0..f.checked_affines_len { if f.checked_affines[i].depth >= min_depth { f.checked_affines[i].depth = to_depth; } }
    for i in 0..f.checked_sub1_len { if f.checked_sub1[i].depth >= min_depth { f.checked_sub1[i].depth = to_depth; } }
    for i in 0..f.known_mutable_len { if f.known_mutable[i].depth >= min_depth { f.known_mutable[i].depth = to_depth; } }
}
// Straight-line inlined calls with no early return execute every depth==exit
// check unconditionally before returning, so those facts dominate the caller.
fn promoteCheckedFacts(f: Fn&, from_depth: u32) {
    if from_depth == 0 { return; }
    promoteCheckedFactsTo(f, from_depth, from_depth - 1);
}
// Captures dominating checks recorded at `depth >= min_depth` on the executed
// RHS of a short-circuit `and` / `or` so an enclosing `if` or chained logical
// can reuse them in the branch that only executes when that RHS succeeded.
fn saveCondSnap(f: Fn&, unit: u32, node: u32, min_depth: u32, for_true: bool, merge_existing: bool) {
    if !merge_existing {
        f.cond_snap.arrays_len = 0;
        f.cond_snap.grows_len = 0;
        f.cond_snap.views_len = 0;
        f.cond_snap.pviews_len = 0;
        f.cond_snap.pools_len = 0;
        f.cond_snap.fields_len = 0;
        f.cond_snap.bounds_len = 0;
        f.cond_snap.le_len = 0;
        f.cond_snap.ge_len = 0;
        f.cond_snap.mutables_len = 0;
    }
    for i in 0..f.checked_arrays_len {
        let e = f.checked_arrays[i];
        if e.depth >= min_depth && f.cond_snap.arrays_len < 16 {
            f.cond_snap.arrays[f.cond_snap.arrays_len] = e;
            f.cond_snap.arrays_len += 1;
        }
    }
    for i in 0..f.checked_grows_len {
        let e = f.checked_grows[i];
        if e.depth >= min_depth && f.cond_snap.grows_len < 16 {
            f.cond_snap.grows[f.cond_snap.grows_len] = e;
            f.cond_snap.grows_len += 1;
        }
    }
    for i in 0..f.checked_views_len {
        let e = f.checked_views[i];
        if e.depth >= min_depth && f.cond_snap.views_len < 8 {
            f.cond_snap.views[f.cond_snap.views_len] = e;
            f.cond_snap.views_len += 1;
        }
    }
    for i in 0..f.proven_views_len {
        let e = f.proven_views[i];
        if e.depth >= min_depth && f.cond_snap.pviews_len < 16 {
            f.cond_snap.pviews[f.cond_snap.pviews_len] = e;
            f.cond_snap.pviews_len += 1;
        }
    }
    for i in 0..f.checked_pools_len {
        let e = f.checked_pools[i];
        if e.depth >= min_depth && f.cond_snap.pools_len < 8 {
            f.cond_snap.pools[f.cond_snap.pools_len] = e;
            f.cond_snap.pools_len += 1;
        }
    }
    for i in 0..f.checked_field_vals_len {
        let e = f.checked_field_vals[i];
        if e.depth >= min_depth && f.cond_snap.fields_len < 16 {
            f.cond_snap.fields[f.cond_snap.fields_len] = e;
            f.cond_snap.fields_len += 1;
        }
    }
    for i in 0..f.checked_bounds_len {
        let e = f.checked_bounds[i];
        if e.depth >= min_depth && f.cond_snap.bounds_len < 16 {
            f.cond_snap.bounds[f.cond_snap.bounds_len] = e;
            f.cond_snap.bounds_len += 1;
        }
    }
    for i in 0..f.checked_le_len {
        let e = f.checked_le[i];
        if e.depth >= min_depth && f.cond_snap.le_len < 8 {
            f.cond_snap.le[f.cond_snap.le_len] = e;
            f.cond_snap.le_len += 1;
        }
    }
    for i in 0..f.checked_ge_const_len {
        let e = f.checked_ge_const[i];
        if e.depth >= min_depth && f.cond_snap.ge_len < 8 {
            f.cond_snap.ge[f.cond_snap.ge_len] = e;
            f.cond_snap.ge_len += 1;
        }
    }
    for i in 0..f.known_mutable_len {
        let e = f.known_mutable[i];
        if e.depth != 0 && e.depth >= min_depth && f.cond_snap.mutables_len < 16 {
            f.cond_snap.mutables[f.cond_snap.mutables_len] = e;
            f.cond_snap.mutables_len += 1;
        }
    }
    let has_any = f.cond_snap.arrays_len != 0 || f.cond_snap.grows_len != 0 || f.cond_snap.views_len != 0 ||
        f.cond_snap.pviews_len != 0 || f.cond_snap.pools_len != 0 || f.cond_snap.fields_len != 0 ||
        f.cond_snap.bounds_len != 0 || f.cond_snap.le_len != 0 || f.cond_snap.ge_len != 0 ||
        f.cond_snap.mutables_len != 0;
    f.cond_snap.valid = has_any;
    f.cond_snap.unit = unit;
    f.cond_snap.node = node;
    f.cond_snap.depth = min_depth - 1;
    f.cond_snap.for_true = for_true;
}
fn applyCondSnap(f: Fn&, snap: const CondSnap&) {
    for i in 0..snap.arrays_len {
        let e = snap.arrays[i];
        recordCheckedArray(f, e.slot, e.generation, e.base, e.length);
    }
    for i in 0..snap.grows_len {
        let e = snap.grows[i];
        recordCheckedGrow(f, e.slot, e.generation, e.entry);
    }
    for i in 0..snap.views_len {
        let e = snap.views[i];
        recordCheckedView(f, e.slot, e.generation, e.start, e.length, e.base);
    }
    for i in 0..snap.pviews_len {
        let e = snap.pviews[i];
        recordProvenView(f, e.slot, e.generation, e.start, e.length, e.nonempty_only, e.borrowed_param, e.guard_index);
    }
    for i in 0..snap.pools_len {
        var e = snap.pools[i];
        if findCheckedPool(f, e.unit, e.binding, e.ty) < 0 && f.checked_pools_len < 32 {
            e.depth = f.depth;
            f.checked_pools[f.checked_pools_len] = e;
            f.checked_pools_len += 1;
        }
    }
    for i in 0..snap.fields_len {
        let e = snap.fields[i];
        recordCheckedFieldVal(f, e.ptr, e.offset, e.val);
    }
    for i in 0..snap.bounds_len {
        let e = snap.bounds[i];
        recordCheckedBoundSized(f, e.index, e.bound, e.sized_len_ty);
    }
    for i in 0..snap.le_len {
        let e = snap.le[i];
        recordCheckedLe(f, e.a, e.b);
    }
    for i in 0..snap.ge_len {
        let e = snap.ge[i];
        recordCheckedGeConst(f, e.local, e.min_const, e.origin_unit, e.origin_node);
    }
    for i in 0..snap.mutables_len {
        let e = snap.mutables[i];
        var exists = false;
        for j in 0..f.known_mutable_len {
            let cur = f.known_mutable[j];
            if cur.slot == e.slot && cur.generation == e.generation { exists = true; break; }
        }
        if !exists && f.known_mutable_len < max_owner_facts {
            f.known_mutable[f.known_mutable_len] = MutableOwner { e.slot, e.generation, f.depth };
            f.known_mutable_len += 1;
        }
    }
}
fn findKnownClosure(f: const Fn&, fn_local: u32, env_local: u32) -> i64 {
    var i = f.known_closures_len;
    while i > 0 {
        i -= 1;
        if f.known_closures[i].fn_local == fn_local && f.known_closures[i].env_local == env_local {
            return i;
        }
    }
    return -1;
}
fn knownCapture(g: const Generator&, kc: const KnownClosure&, at: i64) -> Val {
    if kc.wide_caps.len != 0 { return g.s.vals[kc.wide_caps.start + at]; }
    return kc.caps[at];
}
fn knownCaptureBinding(g: const Generator&, kc: const KnownClosure&, at: i64) -> u32 {
    if kc.wide_caps.len != 0 { return g.units[kc.unit - 1].closureCaptures(kc.id)[at]; }
    return kc.cap_bindings[at];
}
fn recordKnownClosure(f: Fn&, kc: KnownClosure) {
    if f.known_closures_len >= f.known_closures.len { return; }
    f.known_closures[f.known_closures_len] = kc;
    f.known_closures_len += 1;
}
fn propagateKnownClosures(g: const Generator&, f: Fn&, src: Val, dst: Val, out_depth: u32) {
    if src.len != dst.len || src.len < 2 || f.known_closures_len == 0 { return; }
    var moved: KnownClosure[8] = [KnownClosure {}; 8];
    var moved_len: i64 = 0;
    var off: i64 = 0;
    while off + 1 < (src.len as i64) {
        let s0 = w(g, src, off);
        let s1 = w(g, src, off + 1);
        let idx = findKnownClosure(f, s0, s1);
        if idx >= 0 {
            if moved_len < 8 {
                var copied = f.known_closures[idx];
                copied.fn_local = w(g, dst, off);
                copied.env_local = w(g, dst, off + 1);
                copied.depth = out_depth;
                copied.deferred = false;
                copied.materialized = true;
                moved[moved_len] = copied;
                moved_len += 1;
            }
            off += 2;
        } else {
            off += 1;
        }
    }
    if moved_len == 0 { return; }
    while f.known_closures_len > 0 && f.known_closures[f.known_closures_len - 1].depth > out_depth {
        f.known_closures_len -= 1;
    }
    for mi in 0..moved_len {
        recordKnownClosure(f, moved[mi]);
    }
}
fn findConstTag(f: const Fn&, local_id: u32) -> u32, bool {
    var i = f.const_tags_len;
    while i > 0 {
        i -= 1;
        if f.const_tags[i].local == local_id { return f.const_tags[i].tag, true; }
    }
    return 0, false;
}
fn recordConstTag(f: Fn&, local_id: u32, tag: u32) {
    let _, exists = findConstTag(f, local_id);
    if exists || f.const_tags_len >= 8 { return; }
    f.const_tags[f.const_tags_len] = ConstTag { local: local_id, tag: tag, depth: f.depth };
    f.const_tags_len += 1;
}
fn findCheckedArray(f: const Fn&, slot: u32, generation: u32) -> i64 {
    var i = f.checked_arrays_len;
    while i > 0 {
        i -= 1;
        let entry = f.checked_arrays[i];
        if entry.slot == slot && entry.generation == generation { return i; }
    }
    return -1;
}
fn recordCheckedArrayAtDepth(f: Fn&, slot: u32, generation: u32, base: u32, length: u32, depth: u32) {
    if findCheckedArray(f, slot, generation) >= 0 { return; }
    if f.checked_arrays_len == f.checked_arrays.len {
        evictCheckedFact(f.checked_arrays[..], f.depth);
        f.checked_arrays_len -= 1;
    }
    f.checked_arrays[f.checked_arrays_len] = CheckedArray { slot: slot, generation: generation, base: base, length: length, depth: depth };
    f.checked_arrays_len += 1;
}
fn recordCheckedArray(f: Fn&, slot: u32, generation: u32, base: u32, length: u32) {
    recordCheckedArrayAtDepth(f, slot, generation, base, length, f.depth);
}
fn findGrowIn(grows: const CheckedGrow[:], slot: u32, generation: u32) -> i64 {
    var i = grows.len;
    while i > 0 {
        i -= 1;
        let entry = grows[i];
        if entry.slot == slot && entry.generation == generation { return i; }
    }
    return -1;
}
fn findCheckedGrow(f: const Fn&, slot: u32, generation: u32) -> i64 {
    return findGrowIn(f.checked_grows[..f.checked_grows_len], slot, generation);
}
fn recordCheckedGrow(f: Fn&, slot: u32, generation: u32, entry: u32) {
    let at = findCheckedGrow(f, slot, generation);
    if at >= 0 {
        if entry == 0xffffffff || f.checked_grows[at].entry != 0xffffffff { return; }
        if f.checked_grows[at].depth == f.depth {
            f.checked_grows[at].entry = entry;
            return;
        }
        // Shadow the outer generation proof only where the new local dominates.
        // Popping the scope restores the lazy proof for sibling paths.
    }
    if f.checked_grows_len == f.checked_grows.len {
        evictCheckedFact(f.checked_grows[..], f.depth);
        f.checked_grows_len -= 1;
    }
    f.checked_grows[f.checked_grows_len] = CheckedGrow { slot: slot, generation: generation, entry: entry, depth: f.depth };
    f.checked_grows_len += 1;
}
// Sentinel owner slot for read-only host-backed views (`squid:host_ro`, memory 1).
let host_ro_view_slot: u32 = 0xffffff01;

fn recordViewMem(f: Fn&, slot_loc: u32, kind: u8) {
    for i in 0..f.view_mem_len {
        if f.view_mem_locals[i] == slot_loc {
            f.view_mem_kinds[i] = kind;
            return;
        }
    }
    if f.view_mem_len >= 64 { return; }
    f.view_mem_locals[f.view_mem_len] = slot_loc;
    f.view_mem_kinds[f.view_mem_len] = kind;
    f.view_mem_len += 1;
}
fn mergeViewMem(f: Fn&, slot_loc: u32, kind: u8) {
    for i in 0..f.view_mem_len {
        if f.view_mem_locals[i] == slot_loc {
            if f.view_mem_kinds[i] != kind { f.view_mem_kinds[i] = 2; }
            return;
        }
    }
    recordViewMem(f, slot_loc, kind);
}
fn viewMemKindAt(f: const Fn&, slot_loc: u32) -> u8 {
    for i in 0..f.view_mem_len {
        if f.view_mem_locals[i] == slot_loc { return f.view_mem_kinds[i]; }
    }
    return 2;
}
// Returns 0 = guest memory 0, 1 = host read-only memory 1, 2 = dynamic.
fn viewMemKind(g: const Generator&, f: const Fn&, container: Val) -> u8 {
    if !g.module.has_host_ro || tagOf(g, container.ty) != wasmty::Tag.view { return 0; }
    return viewMemKindAt(f, w(g, container, 0));
}
// Collects word offsets of all unboxed Tag.view fields inside `ty` (up to 8).
recursive fn collectViewWordOffsets(g: Generator&, ty: Ty, base_off: u32, out: u32[8]&, len: i64&, overflow: bool&, depth: i64) {
    if depth > 8 || overflow { overflow = true; return; }
    let tag = tagOf(g, ty);
    if tag == wasmty::Tag.view {
        if len >= 8 { overflow = true; return; }
        out[len] = base_off;
        len += 1;
        return;
    }
    if tag != wasmty::Tag.tuple && tag != wasmty::Tag.record && tag != wasmty::Tag.nominal {
        return;
    }
    let boxed, berr = g.types.boxed(ty);
    if berr != Error.none || boxed { return; }
    if tag == wasmty::Tag.tuple {
        let n = g.types.node(ty);
        var off = base_off;
        for i in 0..(n.b as i64) {
            let item_ty = g.types.words[n.a + i];
            let iw, iwerr = g.types.layout(item_ty);
            if iwerr != Error.none { overflow = true; return; }
            collectViewWordOffsets(g, item_ty, off, out, len, overflow, depth + 1);
            off += iw.len as u32;
        }
        return;
    }
    if tag == wasmty::Tag.record {
        let n = g.types.node(ty);
        var off = base_off;
        for i in 0..(n.b as i64) {
            let fty = g.types.recordField(ty, i).ty;
            let fw, fwerr = g.types.layout(fty);
            if fwerr != Error.none { overflow = true; return; }
            collectViewWordOffsets(g, fty, off, out, len, overflow, depth + 1);
            off += fw.len as u32;
        }
        return;
    }
    // Unboxed 1-constructor nominal (e.g. `Lines = $Lines { source: &[U8], index: U32 }`),
    // field-niche 2-constructor sum (e.g. `Maybe (&[U8], Lines)`), or
    // unboxed 2-constructor flat nominal with one unit variant (e.g. `Maybe &[U8]`).
    let is_fn, fn_null_tag, _, _, _, _, fn_err = g.types.fieldNiche(ty);
    if fn_err == Error.none && is_fn {
        let cases, cerr = g.types.variants(ty);
        if cerr == Error.none && cases.len == 2 {
            let ppos: i64 = if g.types.variant_tags[cases.tags] == fn_null_tag { 1 } else { 0 };
            let pty = g.types.variant_payloads[cases.payloads + ppos];
            collectViewWordOffsets(g, pty, base_off, out, len, overflow, depth + 1);
        }
        return;
    }
    let is_niche, nerr = g.types.anyNiche(ty);
    if nerr != Error.none || is_niche { return; }
    let cases, cerr = g.types.variants(ty);
    if cerr != Error.none { return; }
    if cases.len == 1 {
        let pty = g.types.variant_payloads[cases.payloads];
        collectViewWordOffsets(g, pty, base_off, out, len, overflow, depth + 1);
        return;
    }
    if cases.len == 2 {
        let p0 = g.types.variant_payloads[cases.payloads];
        let p1 = g.types.variant_payloads[cases.payloads + 1];
        let w0, e0 = g.types.layout(p0);
        let w1, e1 = g.types.layout(p1);
        if e0 != Error.none || e1 != Error.none { return; }
        var ppos: i64 = -1;
        var pty: Ty = 0;
        if w0.len == 0 && w1.len > 0 { ppos = 1; pty = p1; }
        else if w1.len == 0 && w0.len > 0 { ppos = 0; pty = p0; }
        if ppos < 0 { return; }
        let is_out, oerr = g.types.variantOutlined(ty, ppos);
        if oerr != Error.none || is_out { return; }
        let slots, serr = g.types.layout(ty);
        let pwords, perr = g.types.layout(pty);
        if serr != Error.none || perr != Error.none { return; }
        if (pwords.len as i64) + 1 > (slots.len as i64) { return; }
        for idx in 0..(pwords.len as i64) {
            if pwords[idx] != slots[idx + 1] { return; }
        }
        collectViewWordOffsets(g, pty, base_off + 1, out, len, overflow, depth + 1);
    }
}
fn mergeViewMemsIntoArray(g: Generator&, f: const Fn&, val: Val, dst: u8[8]&, first: bool) {
    if !g.module.has_host_ro || val.len == 0 { return; }
    var offs: u32[8] = [0; 8];
    var len: i64 = 0;
    var overflow = false;
    collectViewWordOffsets(g, val.ty, 0, offs, len, overflow, 0);
    if overflow {
        for k in 0..8 { dst[k] = 2; }
        return;
    }
    for k in 0..len {
        let vm = viewMemKindAt(f, w(g, val, offs[k] as i64));
        if first || dst[k] == 0xff { dst[k] = vm; }
        else if dst[k] != vm { dst[k] = 2; }
    }
}
fn applyViewMemsFromArray(g: Generator&, f: Fn&, val: Val, src: u8[8]) {
    if !g.module.has_host_ro || val.len == 0 { return; }
    var offs: u32[8] = [0; 8];
    var len: i64 = 0;
    var overflow = false;
    collectViewWordOffsets(g, val.ty, 0, offs, len, overflow, 0);
    if overflow { return; }
    for k in 0..len {
        if src[k] != 0xff {
            recordViewMem(f, w(g, val, offs[k] as i64), src[k]);
        }
    }
}
fn flatFailBarrierClear(g: const Generator&, f: const Fn&, fail_depth: u32) -> bool {
    var hi = f.handles_len as i64;
    while hi > 0 {
        hi -= 1;
        if g.s.handles[f.handles_base + hi].depth >= fail_depth { return false; }
    }
    var li = g.s.labels.len;
    while li > 0 {
        li -= 1;
        let lbl = g.s.labels[li];
        if lbl.depth < fail_depth { break; }
        if lbl.kind == emit::LabelKind.loop_ && lbl.has_release { return false; }
    }
    return true;
}
fn canFlattenNullableNiche(g: Generator&, f: const Fn&, sum_ty: Ty, id: u32) -> bool, u32, u32, Ty {
    let is_niche, null_tag, some_tag, payload_ty, nerr = g.types.nullableNiche(sum_ty);
    if nerr != Error.none || !is_niche { return false, 0, 0, 0; }
    let p_boxed, pberr = isBoxed(g, f, payload_ty, id);
    if pberr != Error.none || p_boxed { return false, 0, 0, 0; }
    let p_words, pwerr = g.types.layout(payload_ty);
    if pwerr != Error.none || p_words.len == 0 || p_words.len > 16 { return false, 0, 0, 0; }
    return true, null_tag, some_tag, payload_ty;
}
fn canFlatten2VariantUnitSum(g: Generator&, f: const Fn&, sum_ty: Ty, id: u32) -> bool, u32, u32, Ty, bool {
    let is_nn, nn_null, nn_some, nn_pay = canFlattenNullableNiche(g, f, sum_ty, id);
    if is_nn { return true, nn_null, nn_some, nn_pay, false; }
    if tagOf(g, sum_ty) != wasmty::Tag.nominal { return false, 0, 0, 0, false; }
    let boxed, berr = isBoxed(g, f, sum_ty, id);
    if berr != Error.none || boxed { return false, 0, 0, 0, false; }
    let is_niche, nerr = g.types.anyNiche(sum_ty);
    if nerr != Error.none || is_niche { return false, 0, 0, 0, false; }
    let cases, cerr = g.types.variants(sum_ty);
    if cerr != Error.none || cases.len != 2 { return false, 0, 0, 0, false; }
    let v0_out, vo0 = g.types.variantOutlined(sum_ty, 0);
    let v1_out, vo1 = g.types.variantOutlined(sum_ty, 1);
    if vo0 != Error.none || vo1 != Error.none || v0_out || v1_out {
        return false, 0, 0, 0, false;
    }
    let t0 = g.types.variant_tags[cases.tags];
    let t1 = g.types.variant_tags[cases.tags + 1];
    let p0 = g.types.variant_payloads[cases.payloads];
    let p1 = g.types.variant_payloads[cases.payloads + 1];
    let w0, w0e = g.types.layout(p0);
    let w1, w1e = g.types.layout(p1);
    if w0e != Error.none || w1e != Error.none {
        return false, 0, 0, 0, false;
    }
    if w0.len == 0 && w1.len > 0 && w1.len <= 16 {
        return true, t0, t1, p1, true;
    }
    if w1.len == 0 && w0.len > 0 && w0.len <= 16 {
        return true, t1, t0, p0, true;
    }
    return false, 0, 0, 0, false;
}
fn emitUnpackNullableToFlat(g: Generator&, f: Fn&, value: Val, dest: FlatSumDest&, id: u32) -> Error {
    if dest.is_flat_nominal {
        if dest.has_fail_branch {
            lget(g, w(g, value, 0));
            if dest.null_tag == 0 {
                op(g, OP_i32_eqz);
            } else {
                i32Const(g, dest.null_tag);
                op(g, OP_i32_eq);
            }
            br(g, f, OP_br_if, dest.fail_depth);
            let unwrapped, uerr = unwrapVariant(g, f, value, dest.some_tag, id);
            if uerr != Error.none { return uerr; }
            let cerr = copyParallel(g, f, unwrapped, dest.payload, id);
            if cerr != Error.none { return cerr; }
            mergeViewMemsIntoArray(g, f, unwrapped, dest.view_mems, dest.some_deliveries == 0);
            dest.some_deliveries += 1;
            return Error.none;
        }
        lget(g, w(g, value, 0));
        i32Const(g, dest.null_tag);
        op(g, OP_i32_ne);
        let non_null = open(g, f, OP_if_);
        i32Const(g, dest.some_tag);
        lset(g, dest.tag_local);
        let unwrapped, uerr = unwrapVariant(g, f, value, dest.some_tag, id);
        if uerr != Error.none { return uerr; }
        let cerr = copyParallel(g, f, unwrapped, dest.payload, id);
        if cerr != Error.none { return cerr; }
        mergeViewMemsIntoArray(g, f, unwrapped, dest.view_mems, dest.some_deliveries == 0);
        dest.some_deliveries += 1;
        popCheckedArraysAt(f, non_null);
        op(g, OP_else_);
        i32Const(g, dest.null_tag);
        lset(g, dest.tag_local);
        close(g, f);
        return Error.none;
    }
    if dest.has_fail_branch {
        lget(g, w(g, value, 0));
        op(g, OP_i32_eqz);
        br(g, f, OP_br_if, dest.fail_depth);
        let loaded, lerr = readOutlinedPayload(g, f, w(g, value, 0), dest.payload_ty, id);
        if lerr != Error.none { return lerr; }
        let cerr = copyParallel(g, f, loaded, dest.payload, id);
        if cerr != Error.none { return cerr; }
        if g.module.has_host_ro {
            for k in 0..8 { dest.view_mems[k] = 2; }
        }
        dest.some_deliveries += 1;
        return Error.none;
    }
    lget(g, w(g, value, 0));
    let non_null = open(g, f, OP_if_);
    i32Const(g, dest.some_tag);
    lset(g, dest.tag_local);
    let loaded, lerr = readOutlinedPayload(g, f, w(g, value, 0), dest.payload_ty, id);
    if lerr != Error.none { return lerr; }
    let cerr = copyParallel(g, f, loaded, dest.payload, id);
    if cerr != Error.none { return cerr; }
    if g.module.has_host_ro {
        for k in 0..8 { dest.view_mems[k] = 2; }
    }
    dest.some_deliveries += 1;
    popCheckedArraysAt(f, non_null);
    op(g, OP_else_);
    i32Const(g, dest.null_tag);
    lset(g, dest.tag_local);
    close(g, f);
    return Error.none;
}
fn emitMemArg(g: Generator&, align: u32, offset: u32, mem_idx: u32 = 0) {
    if mem_idx == 0 || wasm::singleShotEnabled() {
        uleb(g, align);
        uleb(g, offset);
    } else {
        uleb(g, align | 64);
        uleb(g, mem_idx);
        uleb(g, offset);
    }
}
fn memOp(g: Generator&, opcode: u8, align: u32, offset: u32) {
    op(g, opcode);
    emitMemArg(g, align, offset);
}
fn loadI32(g: Generator&, offset: u32 = 0) { memOp(g, OP_i32_load, 2, offset); }
fn storeI32(g: Generator&, offset: u32 = 0) { memOp(g, OP_i32_store, 2, offset); }
fn memoryCopyMemOp(g: Generator&, dst_mem: u32, src_mem: u32) {
    op(g, OP_prefix_fc);
    uleb(g, 10);
    if wasm::singleShotEnabled() {
        uleb(g, 0);
        uleb(g, 0);
    } else {
        uleb(g, dst_mem);
        uleb(g, src_mem);
    }
}
fn simdMemOpMem(g: Generator&, sub: u32, align: u32, offset: u32, mem_idx: u32 = 0) {
    op(g, OP_prefix_fd);
    uleb(g, sub);
    emitMemArg(g, align, offset, mem_idx);
}
fn findCheckedView(f: const Fn&, slot: u32, generation: u32, start: u32, length: u32) -> i64 {
    var i = f.checked_views_len;
    while i > 0 {
        i -= 1;
        let entry = f.checked_views[i];
        if entry.slot == slot && entry.generation == generation && entry.start == start && entry.length == length { return i; }
    }
    return -1;
}
fn recordCheckedView(f: Fn&, slot: u32, generation: u32, start: u32, length: u32, base: u32) {
    if findCheckedView(f, slot, generation, start, length) >= 0 { return; }
    if f.checked_views_len == f.checked_views.len {
        evictCheckedFact(f.checked_views[..], f.depth);
        f.checked_views_len -= 1;
    }
    f.checked_views[f.checked_views_len] = CheckedView { slot: slot, generation: generation, start: start, length: length, base: base, depth: f.depth };
    f.checked_views_len += 1;
}
let whole_box_writable_offset: u32 = 0xffffffff;
let immutable_box_offset: u32 = 0xfffffffe;

fn findCheckedFieldVal(f: const Fn&, ptr: u32, offset: u32, ty: Ty) -> i64 {
    var i = f.checked_field_vals_len;
    while i > 0 {
        i -= 1;
        let entry = f.checked_field_vals[i];
        if entry.ptr == ptr && entry.offset == offset && entry.val.ty == ty { return i; }
    }
    return -1;
}
fn hasWholeBoxWritable(f: const Fn&, ptr: u32) -> bool {
    var i = f.checked_field_vals_len;
    while i > 0 {
        i -= 1;
        let entry = f.checked_field_vals[i];
        if entry.ptr == ptr && entry.offset == whole_box_writable_offset && entry.val.len == 0 { return true; }
    }
    return false;
}
fn boxHasWritableFacts(f: const Fn&, ptr: u32) -> bool {
    var i = f.checked_field_vals_len;
    while i > 0 {
        i -= 1;
        let entry = f.checked_field_vals[i];
        if entry.ptr == ptr && entry.val.len == 0 && entry.offset != immutable_box_offset { return true; }
    }
    return false;
}
fn isImmutableBoxPtr(f: const Fn&, ptr: u32) -> bool {
    var i = f.checked_field_vals_len;
    while i > 0 {
        i -= 1;
        let entry = f.checked_field_vals[i];
        if entry.ptr == ptr && entry.offset == immutable_box_offset && entry.val.len == 0 { return true; }
    }
    return false;
}
fn recordWholeBoxWritable(f: Fn&, ptr: u32, box_ty: Ty) {
    if hasWholeBoxWritable(f, ptr) { return; }
    recordCheckedFieldVal(f, ptr, whole_box_writable_offset, Val { ty: box_ty });
}
fn recordImmutableBoxPtr(f: Fn&, ptr: u32, box_ty: Ty) {
    if isImmutableBoxPtr(f, ptr) { return; }
    recordCheckedFieldVal(f, ptr, immutable_box_offset, Val { ty: box_ty });
}
fn recordCheckedFieldVal(f: Fn&, ptr: u32, offset: u32, val: Val) {
    if val.len == 0 && offset != whole_box_writable_offset && offset != immutable_box_offset &&
        hasWholeBoxWritable(f, ptr) { return; }
    let prior = findCheckedFieldVal(f, ptr, offset, val.ty);
    // A materialized load can shadow a writable-only fact, never overwrite
    // it in place. The load may be in a conditional scope.
    if prior >= 0 && (val.len == 0 || f.checked_field_vals[prior].val.len != 0) { return; }
    if f.checked_field_vals_len >= max_owner_facts {
        var victim: i64 = -1;
        if val.len == 0 {
            // Prefer evicting stale per-field writable sentinels from other box
            // pointers before touching live materialized loads.
            for i in 0..f.checked_field_vals_len {
                let e = f.checked_field_vals[i];
                if e.val.len == 0 && e.offset != immutable_box_offset &&
                    e.offset != whole_box_writable_offset && e.ptr != ptr {
                    victim = i;
                    break;
                }
            }
            if victim < 0 {
                for i in 0..f.checked_field_vals_len {
                    let e = f.checked_field_vals[i];
                    if e.val.len == 0 || e.ptr == ptr { continue; }
                    if victim < 0 || e.depth > f.checked_field_vals[victim].depth {
                        victim = i;
                    }
                }
            }
            if victim < 0 {
                for i in 0..f.checked_field_vals_len {
                    let e = f.checked_field_vals[i];
                    if e.val.len == 0 && e.offset != immutable_box_offset && e.ptr != ptr {
                        victim = i;
                        break;
                    }
                }
            }
            if victim < 0 {
                for i in 0..f.checked_field_vals_len {
                    if f.checked_field_vals[i].val.len == 0 { continue; }
                    if victim < 0 || f.checked_field_vals[i].depth > f.checked_field_vals[victim].depth {
                        victim = i;
                    }
                }
            }
        } else {
            // Prefer evicting materialized loads from other box pointers, then
            // stale per-field sentinels from other box pointers, then deepest
            // materialized loads on the same pointer.
            for i in 0..f.checked_field_vals_len {
                let e = f.checked_field_vals[i];
                if e.val.len == 0 || e.ptr == ptr { continue; }
                if victim < 0 || e.depth > f.checked_field_vals[victim].depth {
                    victim = i;
                }
            }
            if victim < 0 {
                for i in 0..f.checked_field_vals_len {
                    let e = f.checked_field_vals[i];
                    if e.val.len == 0 && e.offset != immutable_box_offset &&
                        e.offset != whole_box_writable_offset && e.ptr != ptr {
                        victim = i;
                        break;
                    }
                }
            }
            if victim < 0 {
                for i in 0..f.checked_field_vals_len {
                    if f.checked_field_vals[i].val.len == 0 { continue; }
                    if victim < 0 || f.checked_field_vals[i].depth > f.checked_field_vals[victim].depth {
                        victim = i;
                    }
                }
            }
            if victim < 0 {
                for i in 0..f.checked_field_vals_len {
                    let e = f.checked_field_vals[i];
                    if e.val.len == 0 && e.offset != immutable_box_offset && e.ptr != ptr {
                        victim = i;
                        break;
                    }
                }
            }
        }
        if victim < 0 { return; }
        for j in victim..(f.checked_field_vals_len - 1) {
            f.checked_field_vals[j] = f.checked_field_vals[j + 1];
        }
        f.checked_field_vals_len -= 1;
    }
    f.checked_field_vals[f.checked_field_vals_len] = CheckedFieldVal { ptr: ptr, offset: offset, val: val, depth: f.depth };
    f.checked_field_vals_len += 1;
}
fn findCheckedElem(f: const Fn&, slot: u32, generation: u32, index: u32, step: u32) -> i64 {
    var i = f.checked_elems_len;
    while i > 0 {
        i -= 1;
        let entry = f.checked_elems[i];
        if entry.slot == slot && entry.generation == generation && entry.index == index && entry.step == step { return i; }
    }
    return -1;
}
fn recordCheckedElem(f: Fn&, slot: u32, generation: u32, index: u32, step: u32, address: u32) {
    if findCheckedElem(f, slot, generation, index, step) >= 0 { return; }
    if f.checked_elems_len >= 8 { return; }
    f.checked_elems[f.checked_elems_len] = CheckedElem { slot: slot, generation: generation, index: index, step: step, address: address, val_local: 0xffffffff, val_ty: 0, known_tag: 0xffffffff, depth: f.depth };
    f.checked_elems_len += 1;
}
fn recordCheckedElemVal(f: Fn&, slot: u32, generation: u32, index: u32, step: u32, val_local: u32, val_ty: Ty) {
    let at = findCheckedElem(f, slot, generation, index, step);
    if at >= 0 {
        f.checked_elems[at].val_local = val_local;
        f.checked_elems[at].val_ty = val_ty;
    }
}
fn recordCheckedElemTag(f: Fn&, slot: u32, generation: u32, index: u32, step: u32, tag: u32) -> i64, u32 {
    let at = findCheckedElem(f, slot, generation, index, step);
    if at < 0 { return -1, 0xffffffff; }
    let prev = f.checked_elems[at].known_tag;
    f.checked_elems[at].known_tag = tag;
    return at, prev;
}
fn invalidateCheckedSlot(f: Fn&, slot: u32, gen: u32, no_shrink: bool = false) {
    if f.checked_arrays_len != 0 {
        var out: i64 = 0;
        for i in 0..f.checked_arrays_len {
            let entry = f.checked_arrays[i];
            if entry.slot == slot && entry.generation == gen {
                // Also drop any CheckedBound/CheckedLe referencing this owner's old cached length local.
                if f.checked_bounds_len != 0 {
                    var bout: i64 = 0;
                    for bi in 0..f.checked_bounds_len {
                        let bentry = f.checked_bounds[bi];
                        if bentry.bound != entry.length && bentry.bound != 0xffffffff && bentry.index != entry.length {
                            f.checked_bounds[bout] = bentry;
                            bout += 1;
                        }
                    }
                    f.checked_bounds_len = bout;
                }
                if f.checked_le_len != 0 {
                    var lout: i64 = 0;
                    for li in 0..f.checked_le_len {
                        let lentry = f.checked_le[li];
                        if lentry.a != entry.length && lentry.b != entry.length {
                            f.checked_le[lout] = lentry;
                            lout += 1;
                        }
                    }
                    f.checked_le_len = lout;
                }
                if f.checked_ge_const_len != 0 {
                    var gout: i64 = 0;
                    for gi in 0..f.checked_ge_const_len {
                        let gentry = f.checked_ge_const[gi];
                        if gentry.local != entry.length {
                            f.checked_ge_const[gout] = gentry;
                            gout += 1;
                        }
                    }
                    f.checked_ge_const_len = gout;
                }
            } else {
                f.checked_arrays[out] = entry;
                out += 1;
            }
        }
        f.checked_arrays_len = out;
    }
    if f.checked_views_len != 0 {
        var vout: i64 = 0;
        for i in 0..f.checked_views_len {
            let entry = f.checked_views[i];
            if !(entry.slot == slot && entry.generation == gen) {
                f.checked_views[vout] = entry;
                vout += 1;
            }
        }
        f.checked_views_len = vout;
    }
    if !no_shrink && f.proven_views_len != 0 {
        var pout: i64 = 0;
        for i in 0..f.proven_views_len {
            let entry = f.proven_views[i];
            if !(entry.slot == slot && entry.generation == gen) {
                f.proven_views[pout] = entry;
                pout += 1;
            }
        }
        f.proven_views_len = pout;
    }
    if f.checked_elems_len != 0 {
        var eout: i64 = 0;
        for i in 0..f.checked_elems_len {
            let entry = f.checked_elems[i];
            if !(entry.slot == slot && entry.generation == gen) {
                f.checked_elems[eout] = entry;
                eout += 1;
            }
        }
        f.checked_elems_len = eout;
    }
    if f.checked_simd_len != 0 {
        var sout: i64 = 0;
        for i in 0..f.checked_simd_len {
            let entry = f.checked_simd[i];
            if !(entry.slot == slot && entry.generation == gen) {
                f.checked_simd[sout] = entry;
                sout += 1;
            }
        }
        f.checked_simd_len = sout;
    }
}
fn invalidateCheckedOwner(g: const Generator&, f: Fn&, container: Val, no_shrink: bool = false) {
    invalidateCheckedSlot(f, w(g, container, 0), w(g, container, 1), no_shrink);
}
fn findCheckedLe(f: const Fn&, a: u32, b: u32) -> i64 {
    var i = f.checked_le_len;
    while i > 0 {
        i -= 1;
        let entry = f.checked_le[i];
        if entry.a == a && entry.b == b { return i; }
    }
    return -1;
}
fn recordCheckedLe(f: Fn&, a: u32, b: u32) {
    if a == b || findCheckedLe(f, a, b) >= 0 { return; }
    if f.checked_le_len >= 32 { return; }
    f.checked_le[f.checked_le_len] = CheckedLeBound { a: a, b: b, depth: f.depth };
    f.checked_le_len += 1;
}
fn findCheckedGeConst(f: const Fn&, loc: u32, min_c: u32) -> bool {
    var i = f.checked_ge_const_len;
    while i > 0 {
        i -= 1;
        let entry = f.checked_ge_const[i];
        if entry.local == loc && entry.min_const >= min_c {
            // A fixed-width edit of the guard can invalidate this use.
            if entry.origin_node != 0 { reloc::unpatchableOperand(entry.origin_unit, entry.origin_node); }
            return true;
        }
    }
    return false;
}
fn recordCheckedGeConst(f: Fn&, loc: u32, min_c: u32, unit: u32, node: u32) {
    if min_c == 0 || findCheckedGeConst(f, loc, min_c) { return; }
    if f.checked_ge_const_len >= 16 { return; }
    f.checked_ge_const[f.checked_ge_const_len] = CheckedGeConst { local: loc, min_const: min_c, origin_unit: unit, origin_node: node, depth: f.depth };
    f.checked_ge_const_len += 1;
}
fn provesUnsignedLe(f: const Fn&, a: u32, b: u32) -> bool {
    if a == b || findCheckedLe(f, a, b) >= 0 { return true; }
    if a == 0xffffffff || b == 0xffffffff || f.checked_le_len < 2 { return false; }
    // Monotone reachability in the live unsigned inequalities. Each of
    // the 32 edges can fire once, including in cyclic packs.
    var reached: u32[33] = [0; 33];
    reached[0] = a;
    var queued: i64 = 1;
    var cursor: i64 = 0;
    var used: u32 = 0;
    while cursor < queued {
        let from_local = reached[cursor];
        cursor += 1;
        for i in 0..f.checked_le_len {
            let edge = f.checked_le[i];
            if edge.a != from_local || edge.b == 0xffffffff { continue; }
            if edge.b == b { return true; }
            let mask = (1 as u32) << (i as u32);
            if (used & mask) != 0 { continue; }
            used = used | mask;
            reached[queued] = edge.b;
            queued += 1;
        }
    }
    return false;
}
fn findCheckedBound(f: const Fn&, index: u32, bound: u32) -> i64 {
    if bound == 0xffffffff { return -1; }
    var i = f.checked_bounds_len;
    while i > 0 {
        i -= 1;
        let entry = f.checked_bounds[i];
        if entry.index == index && entry.bound != 0xffffffff && provesUnsignedLe(f, entry.bound, bound) { return i; }
    }
    return -1;
}
fn findCheckedSizedBound(m: const Module&, f: const Fn&, index: u32, len_ty: TId) -> bool {
    if len_ty == 0 { return false; }
    var i = f.checked_bounds_len;
    while i > 0 {
        i -= 1;
        let entry = f.checked_bounds[i];
        if entry.index == index && entry.sized_len_ty != 0 && sameSizedLength(m, entry.sized_len_ty, len_ty) { return true; }
    }
    return false;
}
fn recordCheckedBoundSized(f: Fn&, index: u32, bound: u32, sized_len_ty: TId) {
    if bound != 0xffffffff { recordCheckedLe(f, index, bound); }
    var i = f.checked_bounds_len;
    while i > 0 {
        i -= 1;
        let entry = f.checked_bounds[i];
        if entry.index == index && entry.bound == bound && entry.sized_len_ty == sized_len_ty { return; }
    }
    if f.checked_bounds_len >= 64 { return; }
    f.checked_bounds[f.checked_bounds_len] = CheckedBound { index: index, bound: bound, sized_len_ty: sized_len_ty, depth: f.depth };
    f.checked_bounds_len += 1;
}
fn recordCheckedBound(f: Fn&, index: u32, bound: u32) {
    if findCheckedBound(f, index, bound) >= 0 { return; }
    recordCheckedBoundSized(f, index, bound, 0);
}
fn invalidateCheckedArrayState(f: Fn&, no_shrink: bool = false, keep_borrows: bool = false) {
    f.checked_arrays_len = 0;
    if !keep_borrows {
        f.checked_views_len = 0;
        if !no_shrink {
            f.proven_views_len = 0;
        }
    }
    f.checked_elems_len = 0;
    f.checked_bounds_len = 0;
    f.checked_le_len = 0;
    f.checked_ge_const_len = 0;
    f.checked_affines_len = 0;
    f.checked_simd_len = 0;
}
// A release, rollback or opaque call can invalidate the handle itself.
// Immutable pool identities outlive ordinary invocation-local owners.
fn dropCachedFieldVals(f: Fn&, keep_writable: bool) {
    var imm_ptrs: u32[32] = [0; 32];
    var imm_len: i64 = 0;
    for i in 0..f.checked_field_vals_len {
        let e = f.checked_field_vals[i];
        if e.offset == immutable_box_offset && e.val.len == 0 && imm_len < 32 {
            imm_ptrs[imm_len] = e.ptr;
            imm_len += 1;
        }
    }
    if !keep_writable && imm_len == 0 {
        f.checked_field_vals_len = 0;
        return;
    }
    var out: i64 = 0;
    for i in 0..f.checked_field_vals_len {
        let entry = f.checked_field_vals[i];
        var keep = keep_writable && entry.val.len == 0 && entry.offset != immutable_box_offset;
        if !keep && imm_len != 0 {
            for k in 0..imm_len {
                if imm_ptrs[k] == entry.ptr { keep = true; break; }
            }
        }
        if keep {
            f.checked_field_vals[out] = entry;
            out += 1;
        }
    }
    f.checked_field_vals_len = out;
}
fn dropBoxFieldVals(f: Fn&, ptr: u32, keep_writable: bool = false) {
    if f.checked_field_vals_len == 0 { return; }
    var out: i64 = 0;
    for i in 0..f.checked_field_vals_len {
        let entry = f.checked_field_vals[i];
        let keep = entry.ptr != ptr ||
            (keep_writable && (entry.offset == whole_box_writable_offset ||
                (entry.offset != immutable_box_offset && entry.val.len == 0)));
        if keep {
            f.checked_field_vals[out] = entry;
            out += 1;
        }
    }
    f.checked_field_vals_len = out;
}
fn invalidateOwnerLifetime(f: Fn&) {
    invalidateCheckedContainers(f);
    f.checked_field_vals_len = 0;
    f.checked_grows_len = 0;
    f.known_mutable_len = 0;
    f.cond_snap.valid = false;
}
fn invalidateCheckedContainers(f: Fn&, keep_borrows: bool = false, keep_writable: bool = false) {
    invalidateCheckedArrayState(f, false, keep_borrows);
    dropCachedFieldVals(f, keep_writable);
}
fn invalidateCheckedArrayVal(g: const Generator&, f: Fn&, value: Val) {
    if value.len == 0 { return; }
    var constants: i64 = 0;
    for at in 0..f.const_u32_len {
        let fact = f.const_u32[at];
        if !hasWord(g, value, fact.local_id) {
            f.const_u32[constants] = fact;
            constants += 1;
        }
    }
    f.const_u32_len = constants;
    var constants64: i64 = 0;
    for at in 0..f.const_u64_len {
        let fact = f.const_u64[at];
        if !hasWord(g, value, fact.local_id) {
            f.const_u64[constants64] = fact;
            constants64 += 1;
        }
    }
    f.const_u64_len = constants64;
    var owners: i64 = 0;
    for at in 0..f.known_mutable_len {
        let fact = f.known_mutable[at];
        if !hasWord(g, value, fact.slot) && !hasWord(g, value, fact.generation) {
            f.known_mutable[owners] = fact;
            owners += 1;
        }
    }
    f.known_mutable_len = owners;
    var proofs: i64 = 0;
    for i in 0..f.proven_views_len {
        let e = f.proven_views[i];
        if hasWord(g, value, e.slot) || hasWord(g, value, e.generation) || hasWord(g, value, e.start) ||
            hasWord(g, value, e.length) || hasWord(g, value, e.guard_index) { continue; }
        f.proven_views[proofs] = e;
        proofs += 1;
    }
    f.proven_views_len = proofs;
    var pools: i64 = 0;
    for i in 0..f.checked_pools_len {
        let e = f.checked_pools[i];
        if hasWord(g, value, e.slot) || hasWord(g, value, e.generation) || hasWord(g, value, e.base) || hasWord(g, value, e.length) { continue; }
        f.checked_pools[pools] = e;
        pools += 1;
    }
    f.checked_pools_len = pools;
    if f.checked_arrays_len != 0 {
        var out: i64 = 0;
        for i in 0..f.checked_arrays_len {
            let entry = f.checked_arrays[i];
            var hit = false;
            for at in 0..(value.len as i64) {
                let local_id = g.s.words[value.start + at];
                if local_id == entry.slot || local_id == entry.generation || local_id == entry.base || local_id == entry.length {
                    hit = true;
                    break;
                }
            }
            if !hit {
                f.checked_arrays[out] = entry;
                out += 1;
            }
        }
        f.checked_arrays_len = out;
    }
    if f.checked_grows_len != 0 {
        var out: i64 = 0;
        for i in 0..f.checked_grows_len {
            let entry = f.checked_grows[i];
            var hit = false;
            for at in 0..(value.len as i64) {
                let local_id = g.s.words[value.start + at];
                if local_id == entry.slot || local_id == entry.generation || local_id == entry.entry {
                    hit = true;
                    break;
                }
            }
            if !hit {
                f.checked_grows[out] = entry;
                out += 1;
            }
        }
        f.checked_grows_len = out;
    }
    if f.checked_views_len != 0 {
        var out: i64 = 0;
        for i in 0..f.checked_views_len {
            let entry = f.checked_views[i];
            var hit = false;
            for at in 0..(value.len as i64) {
                let local_id = g.s.words[value.start + at];
                if local_id == entry.slot || local_id == entry.generation || local_id == entry.start || local_id == entry.length || local_id == entry.base {
                    hit = true;
                    break;
                }
            }
            if !hit {
                f.checked_views[out] = entry;
                out += 1;
            }
        }
        f.checked_views_len = out;
    }
    if f.checked_elems_len != 0 {
        var out: i64 = 0;
        for i in 0..f.checked_elems_len {
            let entry = f.checked_elems[i];
            var hit = false;
            for at in 0..(value.len as i64) {
                let local_id = g.s.words[value.start + at];
                if local_id == entry.slot || local_id == entry.generation || local_id == entry.index || local_id == entry.address {
                    hit = true;
                    break;
                }
            }
            if !hit {
                f.checked_elems[out] = entry;
                out += 1;
            }
        }
        f.checked_elems_len = out;
    }
    if f.checked_field_vals_len != 0 {
        var out: i64 = 0;
        for i in 0..f.checked_field_vals_len {
            let entry = f.checked_field_vals[i];
            var hit = false;
            for at in 0..(value.len as i64) {
                let local_id = g.s.words[value.start + at];
                if local_id == entry.ptr || hasWord(g, entry.val, local_id) {
                    hit = true;
                    break;
                }
            }
            if !hit {
                f.checked_field_vals[out] = entry;
                out += 1;
            }
        }
        f.checked_field_vals_len = out;
    }
    if f.checked_bounds_len != 0 {
        var out: i64 = 0;
        for i in 0..f.checked_bounds_len {
            let entry = f.checked_bounds[i];
            var hit = false;
            for at in 0..(value.len as i64) {
                let local_id = g.s.words[value.start + at];
                if local_id == entry.index || local_id == entry.bound {
                    hit = true;
                    break;
                }
            }
            if !hit {
                f.checked_bounds[out] = entry;
                out += 1;
            }
        }
        f.checked_bounds_len = out;
    }
    if f.checked_le_len != 0 {
        var out: i64 = 0;
        for i in 0..f.checked_le_len {
            let entry = f.checked_le[i];
            var hit = false;
            for at in 0..(value.len as i64) {
                let local_id = g.s.words[value.start + at];
                if local_id == entry.a || local_id == entry.b {
                    hit = true;
                    break;
                }
            }
            if !hit {
                f.checked_le[out] = entry;
                out += 1;
            }
        }
        f.checked_le_len = out;
    }
    if f.checked_ge_const_len != 0 {
        var out: i64 = 0;
        for i in 0..f.checked_ge_const_len {
            let entry = f.checked_ge_const[i];
            var hit = false;
            for at in 0..(value.len as i64) {
                if g.s.words[value.start + at] == entry.local {
                    hit = true;
                    break;
                }
            }
            if !hit {
                f.checked_ge_const[out] = entry;
                out += 1;
            }
        }
        f.checked_ge_const_len = out;
    }
    if f.const_tags_len != 0 {
        var out: i64 = 0;
        for i in 0..f.const_tags_len {
            let entry = f.const_tags[i];
            var hit = false;
            for at in 0..(value.len as i64) {
                if g.s.words[value.start + at] == entry.local {
                    hit = true;
                    break;
                }
            }
            if !hit {
                f.const_tags[out] = entry;
                out += 1;
            }
        }
        f.const_tags_len = out;
    }
    if f.checked_masks_len != 0 {
        var out: i64 = 0;
        for i in 0..f.checked_masks_len {
            let entry = f.checked_masks[i];
            var hit = false;
            for at in 0..(value.len as i64) {
                let lid = g.s.words[value.start + at];
                if lid == entry.index || lid == entry.max_local { hit = true; break; }
            }
            if !hit { f.checked_masks[out] = entry; out += 1; }
        }
        f.checked_masks_len = out;
    }
    if f.checked_adds_len != 0 {
        var out: i64 = 0;
        for i in 0..f.checked_adds_len {
            let entry = f.checked_adds[i];
            var hit = false;
            for at in 0..(value.len as i64) {
                let lid = g.s.words[value.start + at];
                if lid == entry.res || lid == entry.base || lid == entry.idx { hit = true; break; }
            }
            if !hit { f.checked_adds[out] = entry; out += 1; }
        }
        f.checked_adds_len = out;
    }
    if f.checked_affines_len != 0 {
        var out: i64 = 0;
        for i in 0..f.checked_affines_len {
            let entry = f.checked_affines[i];
            var hit = false;
            for at in 0..(value.len as i64) {
                let lid = g.s.words[value.start + at];
                if lid == entry.base || lid == entry.end_local || lid == entry.bound { hit = true; break; }
            }
            if !hit { f.checked_affines[out] = entry; out += 1; }
        }
        f.checked_affines_len = out;
    }
    if f.checked_sub1_len != 0 {
        var out: i64 = 0;
        for i in 0..f.checked_sub1_len {
            let entry = f.checked_sub1[i];
            var hit = false;
            for at in 0..(value.len as i64) {
                let lid = g.s.words[value.start + at];
                if lid == entry.res || lid == entry.src { hit = true; break; }
            }
            if !hit { f.checked_sub1[out] = entry; out += 1; }
        }
        f.checked_sub1_len = out;
    }
    if f.checked_simd_len != 0 {
        var out: i64 = 0;
        for i in 0..f.checked_simd_len {
            let entry = f.checked_simd[i];
            var hit = false;
            for at in 0..(value.len as i64) {
                let lid = g.s.words[value.start + at];
                if lid == entry.slot || lid == entry.generation || lid == entry.base_local || lid == entry.idx_local { hit = true; break; }
            }
            if !hit { f.checked_simd[out] = entry; out += 1; }
        }
        f.checked_simd_len = out;
    }
    if f.packed_f32x4_len != 0 {
        var out: i64 = 0;
        for i in 0..f.packed_f32x4_len {
            let entry = f.packed_f32x4[i];
            var hit = false;
            for at in 0..(value.len as i64) {
                let lid = g.s.words[value.start + at];
                if lid == entry.w0 || lid == entry.w1 || lid == entry.w2 || lid == entry.w3 || lid == entry.vloc { hit = true; break; }
            }
            if !hit { f.packed_f32x4[out] = entry; out += 1; }
        }
        f.packed_f32x4_len = out;
    }
}
fn br(g: Generator&, f: const Fn&, value: u8, depth: u32) { opIndex(g, value, f.depth - depth); }

fn local(g: Generator&, f: const Fn&, ty: ValType) -> u32 {
    let id = (g.s.locals.len - f.locals_base) as u32;
    g.s.locals.push(ty);
    return id;
}
fn local32(g: Generator&, f: const Fn&) -> u32 { return local(g, f, VT_i32); }
fn localType(g: const Generator&, f: const Fn&, id: u32) -> ValType {
    if isShadowWord(id) {
        let shadow = g.s.v128_shadows[shadowIndex(id)];
        if shadow.is_wide {
            if shadow.is_float { return VT_f64; }
            return VT_i64;
        }
        if shadow.is_float { return VT_f32; }
        return VT_i32;
    }
    return g.s.locals[f.locals_base + id];
}
fn localCount(g: const Generator&, f: const Fn&) -> u32 { return (g.s.locals.len - f.locals_base) as u32; }
fn tagOf(g: const Generator&, ty: Ty) -> wasmty::Tag { return g.types.carrierTag(ty); }
fn unitVal() -> Val { return Val { ty: wasmty::unit }; }
fn neverVal() -> Val { return Val { ty: wasmty::never }; }
// A value of one word that is local `id`.
fn wordVal(g: Generator&, ty: Ty, id: u32) -> Val {
    g.s.words.push(id);
    return Val { ty, (g.s.words.len - 1) as u32, 1 };
}
// A value of type `ty` whose words are `count` words from `start`.
fn valOf1(g: Generator&, ty: Ty, a: u32) -> Val { return wordVal(g, ty, a); }
fn valOf2(g: Generator&, ty: Ty, a: u32, b: u32) -> Val {
    g.s.words.push(a);
    g.s.words.push(b);
    return Val { ty, (g.s.words.len - 2) as u32, 2 };
}
fn valOf4(g: Generator&, ty: Ty, a: u32, b: u32, c: u32, d: u32) -> Val {
    g.s.words.push(a);
    g.s.words.push(b);
    g.s.words.push(c);
    g.s.words.push(d);
    return Val { ty, (g.s.words.len - 4) as u32, 4 };
}
// The flat-word length of a value's layout.
fn layoutLen(g: Generator&, f: const Fn&, ty: Ty, id: u32) -> u32, Error {
    let words, error = g.types.layout(ty);
    if error != Error.none { return 0, g.typeFailure(g.units[f.unit - 1], id); }
    return words.len as u32, Error.none;
}
fn w(g: const Generator&, value: Val, at: i64) -> u32 { return g.s.words[value.start + at]; }

fn bindPut(g: Generator&, f: Fn&, binding: u32, value: Val) {
    // Unrolling can emit the same Core binder again with different inputs.
    if value.ty == wasmty::f32_ && activeF32(f) {
        for i in 0..f.finite_f32_len {
            if f.finite_f32[i].binding == binding { f.finite_f32[i].binding = 0; }
        }
    }
    g.s.vals.push(value);
    intmap::put(g.s.map_pool, f.bindings, binding, (g.s.vals.len - 1) as u32);
    if g.types.isDomain(value.ty) { recordDomainMask(g, f, value); }
}
fn bindGet(g: const Generator&, f: const Fn&, binding: u32) -> Val, bool {
    let at, present = intmap::get(g.s.map_pool, f.bindings, binding);
    if !present { return Val {}, false; }
    return g.s.vals[at], true;
}
fn polyKey(f: const Fn&, binding: u32) -> u64 { return emit::key64(f.serial, binding); }

fn fresh(g: Generator&, f: const Fn&, ty: Ty, id: u32) -> Val, Error {
    if ty == wasmty::u32_ || ty == wasmty::boolean {
        let start = g.s.words.len as u32;
        let base_local = (g.s.locals.len - f.locals_base) as u32;
        g.s.locals.push(wasm::VT_i32);
        g.s.words.push(base_local);
        return Val { ty, start, 1 }, Error.none;
    }
    if ty == wasmty::f32_ {
        let start = g.s.words.len as u32;
        let base_local = (g.s.locals.len - f.locals_base) as u32;
        g.s.locals.push(wasm::VT_f32);
        g.s.words.push(base_local);
        return Val { ty, start, 1 }, Error.none;
    }
    if ty == wasmty::unit { return Val { ty, 0, 0 }, Error.none; }
    let words, error = g.types.layout(ty);
    if error != Error.none { return Val {}, g.typeFailure(g.units[f.unit - 1], id); }
    let n = words.len;
    if n == 0 { return Val { ty, 0, 0 }, Error.none; }
    let start = g.s.words.len as u32;
    let base_local = (g.s.locals.len - f.locals_base) as u32;
    if n == 1 {
        g.s.locals.push(words[0]);
        g.s.words.push(base_local);
        return Val { ty, start, 1 }, Error.none;
    }
    g.s.locals.append(words);
    for i in 0..n { g.s.words.push(base_local + (i as u32)); }
    return Val { ty, start, n as u32 }, Error.none;
}
fn lower(g: Generator&, f: Fn&, ty: TId, id: u32) -> Ty, Error {
    if ty >= types::unit && ty <= types::never {
        return wasmty::lowerBuiltin(ty), Error.none;
    }
    let m .= g.units[f.unit - 1];
    let lowered, error = g.types.lower(m, ty, f.env);
    if error == Error.none { return lowered, Error.none; }
    // Values refined since the instance began may now decide the enclosing
    // body's obligations (a collection's element).
    let body .= enclosingBody(g, f);
    if body {
        let before = f.env.count;
        let solved = g.solveObligationsPublic(m, body.scheme.obligations, f.env);
        if solved != Error.none { return 0, solved; }
        if f.env.count != before {
            let found, error = g.types.lower(m, ty, f.env);
            if error == Error.none { g.dropFailure(); return found, Error.none; }
        }
    }
    // Variables no use can reach take Unit, consistently for the rest of this
    // instance: no value of such a part exists.
    if holesUnused(g, f, ty, 0) {
        defaultUnused(g, f, ty, 0);
        let found, error = g.types.lower(m, ty, f.env);
        if error == Error.none { g.dropFailure(); return found, Error.none; }
    }
    return 0, g.typeFailure(m, id);
}
// The named body this instance's code belongs to (a lambda's enclosing named
// instance), in this unit.
fn enclosingBody(g: const Generator&, f: const Fn&) -> const core::Body? {
    if f.inlined_body_binding != 0 { return g.units[f.unit - 1].body(f.inlined_body_binding); }
    var key = g.s.instances[f.instance_id].key;
    for step in 0..64 {
        if key.unit != f.unit { return null; }
        if key.kind == emit::InstanceKind.lambda {
            if key.parent == 0xffffffff { return null; }
            key = g.s.instances[key.parent].key;
        }
        else if key.kind == emit::InstanceKind.named { return g.units[f.unit - 1].body(key.id); }
        else { return null; }
    }
    return null;
}
// The active AST body root for this instance (inlined named body, named body,
// or the lambda's own closure body — never walking up to an outer named body).
fn currentBodyRoot(g: const Generator&, f: const Fn&) -> u32 {
    if f.inlined_body_root != 0 { return f.inlined_body_root; }
    if f.inlined_body_binding != 0 {
        let body .= g.units[f.unit - 1].body(f.inlined_body_binding);
        if body { return body.root; }
        return 0;
    }
    let key = g.s.instances[f.instance_id].key;
    if key.unit != f.unit { return 0; }
    if key.kind == emit::InstanceKind.named {
        let body .= g.units[f.unit - 1].body(key.id);
        if body { return body.root; }
        return 0;
    }
    if key.kind == emit::InstanceKind.lambda {
        return g.units[f.unit - 1].closure(key.id).body;
    }
    return 0;
}
fn typeOf(g: Generator&, f: Fn&, id: u32) -> Ty, Error { return lower(g, f, g.units[f.unit - 1].typeOf(id), id); }
fn push(g: Generator&, value: Val) {
    for at in 0..(value.len as i64) { opIndex(g, OP_local_get, g.s.words[value.start + at]); }
}
// Pops a value of type `ty` from the operand stack into fresh locals.
fn pop(g: Generator&, f: const Fn&, ty: Ty, id: u32) -> Val, Error {
    let value, error = fresh(g, f, ty, id);
    if error != Error.none { return value, error; }
    var at = value.len as i64;
    while at != 0 {
        at -= 1;
        opIndex(g, OP_local_set, g.s.words[value.start + at]);
    }
    return value, Error.none;
}
fn isShadowVal(g: const Generator&, value: Val) -> bool {
    if value.len != 2 && value.len != 4 { return false; }
    let first = g.s.words[value.start];
    if !isShadowWord(first) || (first & 3) != 0 { return false; }
    for i in 1..(value.len as i64) {
        if g.s.words[value.start + i] != first + (i as u32) { return false; }
    }
    return true;
}
fn isSimdTupleType(g: const Generator&, ty: Ty) -> bool {
    let n = g.types.node(ty);
    if n.tag != wasmty::Tag.tuple { return false; }
    if n.b == 2 {
        let e0 = g.types.words[n.a];
        let e1 = g.types.words[n.a + 1];
        return e0 == e1 && (e0 == wasmty::f64_ || e0 == wasmty::u64_ || e0 == wasmty::i64_);
    }
    if n.b == 4 {
        let e0 = g.types.words[n.a];
        if e0 != wasmty::f32_ && e0 != wasmty::u32_ && e0 != wasmty::i32_ { return false; }
        for i in 1..4 {
            if g.types.words[n.a + i] != e0 { return false; }
        }
        return true;
    }
    return false;
}
fn freshV128Shadow(g: Generator&, f: const Fn&, ty: Ty, depth: u32 = 0xffffffff) -> Val {
    let vloc = local(g, f, VT_v128);
    return shadowV128(g, f, ty, vloc, depth);
}
fn copy(g: Generator&, f: Fn&, from: Val, to: Val, id: u32) -> Error {
    if from.ty == wasmty::never { return Error.none; }
    let merr = materializeVal(g, f, from);
    if merr != Error.none { return merr; }
    if from.len != to.len {
        g.failOpen(g.units[f.unit - 1], id);
        g.put("value layout mismatch (");
        g.put(wasmty::tagName(tagOf(g, from.ty)));
        g.put(" of ");
        g.putNumber(from.len);
        g.put(" words into ");
        g.put(wasmty::tagName(tagOf(g, to.ty)));
        g.put(" of ");
        g.putNumber(to.len);
        g.put(")");
        return g.failClose();
    }
    for at in 0..(from.len as i64) {
        let source = g.s.words[from.start + at];
        let target = g.s.words[to.start + at];
        if isShadowWord(target) {
            if (target & 3) != 0 { continue; }
            let dst_at = shadowIndex(target);
            let dst_shadow = g.s.v128_shadows[dst_at];
            let width: u32 = if dst_shadow.is_wide { 2 } else { 4 };
            assert(at + width <= to.len && isShadowVal(g, Val { to.ty, to.start + (at as u32), width }));
            let src_vloc = ensureV128(g, f, Val { from.ty, from.start + (at as u32), width });
            g.s.v128_shadows[dst_at].has_const = false;
            if src_vloc != dst_shadow.vloc {
                lget(g, src_vloc);
                lset(g, dst_shadow.vloc);
                g.s.shadow_epoch += 1;
            }
            continue;
        }
        if source == target { continue; }
        opIndex(g, OP_local_get, source);
        opIndex(g, OP_local_set, target);
    }
    return Error.none;
}
// Parallel-safe word copy when `from` and `to` may share Wasm locals (e.g.
// in-place tuple rotation `(item, a, b) -> (a, b, c)`). Emits zero moves for
// unchanged words and uses a temporary local only to break true cycles.
fn copyParallel(g: Generator&, f: Fn&, from: Val, to: Val, id: u32) -> Error {
    if from.ty == wasmty::never { return Error.none; }
    let merr = materializeVal(g, f, from);
    if merr != Error.none { return merr; }
    if from.len != to.len || isShadowVal(g, to) || from.len <= 1 || from.len > 16 {
        return copy(g, f, from, to, id);
    }
    let count = from.len as i64;
    var src: u32[16] = [0; 16];
    var dst: u32[16] = [0; 16];
    var done: bool[16] = [false; 16];
    var remaining: i64 = 0;
    for at in 0..count {
        src[at] = g.s.words[from.start + at];
        dst[at] = g.s.words[to.start + at];
        if src[at] == dst[at] { done[at] = true; }
        else { remaining += 1; }
    }
    while remaining > 0 {
        var progressed = false;
        for at in 0..count {
            if done[at] { continue; }
            var clobbers = false;
            for other in 0..count {
                if !done[other] && other != at && src[other] == dst[at] {
                    clobbers = true;
                    break;
                }
            }
            if !clobbers {
                opIndex(g, OP_local_get, src[at]);
                opIndex(g, OP_local_set, dst[at]);
                done[at] = true;
                remaining -= 1;
                progressed = true;
            }
        }
        if !progressed {
            // Break one cycle by spilling its first destination into a fresh temp local.
            var pick: i64 = 0;
            for at in 0..count { if !done[at] { pick = at; break; } }
            let saved = local(g, f, localType(g, f, dst[pick]));
            opIndex(g, OP_local_get, dst[pick]);
            opIndex(g, OP_local_set, saved);
            let old_dst = dst[pick];
            for other in 0..count {
                if !done[other] && src[other] == old_dst { src[other] = saved; }
            }
        }
    }
    return Error.none;
}

// An operand: if it diverges, so does the expression using it.
recursive fn expr(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let value, error = stmt(g, f, id);
    if error != Error.none { return value, error; }
    if value.ty == wasmty::never { return value, Error.diverged; }
    return value, Error.none;
}
// A value that may diverge (statements, branches, bodies). An unsupported
// form is recorded and compiled as a trap, so one build reports every missing
// form; the compilation still fails.
recursive fn stmt(g: Generator&, f: Fn&, id: u32, first_statement_done: bool = false) -> Val, Error {
    if builder_fuse_node != 0 && id == builder_fuse_node && f.unit == builder_fuse_unit {
        return emitFusedBuilderAppend(g, f, id);
    }
    let m .= g.units[f.unit - 1];
    // Only the field's own reference node may see the field flag.
    let field_value = f.field_value;
    if id == 0 || m.node(id).tag != core::Tag.reference { f.field_value = false; }
    let depth = f.depth;
    let s .= g.s;
    let labels = s.labels.len;
    let before = f.abort_sources;
    var abort_checked = false;
    // Both structured branches and select lowering enter the arm via stmt.
    let facts = f.finite_f32_len;
    var guarded = false;
    if f.f32_scope == 0 { f.f32_scope = emit::key64(f.unit, f.serial); }
    if f.f32_branch != 0 && id != 0 && g.s.float_bits_observable && activeF32(f) {
        let choice = m.node(f.f32_branch);
        if id == choice.b && choice.b != choice.c {
            guarded = true;
            guardF32(g, f, m, choice.a);
        }
    }
    var value, error = exprInner(g, f, id, first_statement_done, abort_checked);
    if guarded { f.finite_f32_len = facts; }
    if error != Error.none {
        if error == Error.unsupported { g.recordFailure(m, id); }
        // The rest is unreachable; close what the operand left open.
        while f.depth > depth { close(g, f); }
        s.labels.resize(labels);
        op(g, OP_unreachable_);
        f.field_value = field_value;
        return neverVal(), Error.none;
    }
    if value.ty != wasmty::never && id != 0 {
        if !abort_checked && f.abort_sources != before {
            match m.node(id).tag {
                call, apply, with_handle, associated => { abortExit(g, f, true); },
                _ => {},
            }
        }
        let rty = m.typeOf(id);
        if rty > types::never { refine(g, f, rty, value.ty); }
        if value.len >= 2 && value.len <= 16 && squid_direct_lambda_sets::active(g) { noteLambdaSet(g, f, id, value); }
    }
    f.field_value = field_value;
    return value, Error.none;
}
// Binds the variables of Core type `ty` that `actual` determines.
fn refine(g: Generator&, f: Fn&, ty: TId, actual: Ty) {
    if ty <= types::never { return; }
    if g.types.isNoVars(f.unit, ty) { return; }
    g.types.match_(g.units[f.unit - 1], ty, actual, f.env);
}
recursive fn exprInner(g: Generator&, f: Fn&, id: u32, first_statement_done: bool, abort_checked: bool&) -> Val, Error {
    // Node zero is an absent value, such as a bare `return ()`.
    let elide_f32_nan = id != 0 && f.elide_f32_nan_node == id;
    f.elide_f32_nan_node = 0;
    let elide_narrow = id != 0 && f.elide_narrow_mask_node == id;
    f.elide_narrow_mask_node = 0;
    let flat_sum_here = id != 0 && f.pending_flat_sum_node == id;
    f.pending_flat_sum_node = 0;
    let dest_here = id != 0 && f.pending_dest_node == id;
    f.pending_dest_node = 0;
    if id != 0 && f.par_fused_node == id && f.par_fused_unit == f.unit && f.inline_depth == f.par_fused_depth {
        return f.par_fused_val, Error.none;
    }
    if id == 0 { return unitVal(), Error.none; }
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    // An operator is judged where its method is found.
    if n.borrow != 0 && m.freshResult(n.borrow) && n.tag != core::Tag.associated && n.tag != core::Tag.result_associated {
        if squid_check_uniqueness::functionLater(m, n.ty) {
            if memberLends(g, f, m, id) { return neverVal(), g.failCode(m, id, squid_check_diagnostic_code::Code.lent_result_value, ""); }
        } else if borrowsResult(g, f, m, id) {
            return neverVal(), g.failCode(m, id, squid_check_diagnostic_code::Code.own_argument, "");
        }
    }
    if n.tag == core::Tag.update && n.borrow == core::read_plain {
        if leadsToArray(g, f, m, m.updateInfo(id).value) {
            return neverVal(), g.failCode(m, id, squid_check_diagnostic_code::Code.aliased_update, "");
        }
    } else if n.tag == core::Tag.reference {
        if n.borrow == core::read_plain && leadsToArray(g, f, m, id) {
            return neverVal(), g.failCode(m, id, squid_check_diagnostic_code::Code.own_argument, "");
        }
        if n.borrow == core::is_borrowed && returnsLoan(g, f, m, id) { return neverVal(), g.failCode(m, id, squid_check_diagnostic_code::Code.lent_result_value, ""); }
    } else if n.tag == core::Tag.closure && n.borrow != core::not_borrowed {
        var part = lentPart(g, f, m, n.borrow);
        if part == 0 {
            part = heldTwice(g, f, m, n.borrow);
            if part != 0 { return neverVal(), g.failCode(m, part, squid_check_diagnostic_code::Code.result_not_owned, held_twice); }
        }
        if part != 0 { return neverVal(), g.failCode(m, part, squid_check_diagnostic_code::Code.result_not_owned, ""); }
    } else if n.borrow != 0 && n.tag != core::Tag.project {
        let input = borrowedInput(g, f, m, n.borrow, 0);
        if input != 0 {
            var code = squid_check_diagnostic_code::Code.own_argument;
            if n.tag == core::Tag.update { code = squid_check_diagnostic_code::Code.aliased_update; }
            return neverVal(), g.failCode(m, input, code, "");
        }
    }
    if n.tag == core::Tag.apply && keepsInput(g, f, m, id) { return neverVal(), g.failCode(m, id, squid_check_diagnostic_code::Code.own_function_value, ""); }
    if !first_statement_done && !flat_sum_here && !dest_here &&
        (n.tag == core::Tag.loop_ ||
         (wasm::threeBits() && (n.tag == core::Tag.scalar || n.tag == core::Tag.associated ||
                                n.tag == core::Tag.logical || n.tag == core::Tag.if_value ||
                                (n.tag == core::Tag.match_ && !m.matchInfo(id).statement)))) {
        let made, ok, err = tryThree(g, f, m, id, false);
        if ok || err != Error.none { return made, err; }
    }
    if n.tag == core::Tag.match_ || n.tag == core::Tag.if_stmt || n.tag == core::Tag.update || (id == f.record_body && f.record_body != 0) {
        let made, ok, err = tryThreeRecord(g, f, id);
        if ok || err != Error.none { return made, err; }
    }
    match n.tag {
        constant => { return constant(g, f, id, n.a, true, n.b); },
        staging, effect_reflection => { return stagedConstant(g, f, id); },
        type_same => {
            let _, left_error = expr(g, f, n.a);
            if left_error != Error.none { return Val {}, left_error; }
            let _, right_error = expr(g, f, n.b);
            if right_error != Error.none { return Val {}, right_error; }
            let equal, error = compareTypes(g, f, m, id);
            if error != Error.none {
                return Val {}, g.fail(m, id, "type comparison requires concrete types");
            }
            return constant(g, f, id, if equal {1} else {0}, true);
        },
        reference => { return reference(g, f, id, elide_f32_nan); },
        scalar => { return scalar(g, f, id, elide_f32_nan, false, elide_narrow); },
        logical => { return logical(g, f, id); },
        call => {
            if flat_sum_here { f.pending_flat_sum_node = id; }
            if dest_here { f.pending_dest_node = id; }
            if f.inline_operation_frame != 0xffffffff {
                if f.handler_state.len != 0 {
                    // The proof accepted only the forwarding call immediately
                    // before an abort transfer. The transfer still owns the
                    // pending bit and the branch to the function exit.
                    let payload, err = expr(g, f, m.call(id).arguments[0]);
                    if err != Error.none { return neverVal(), err; }
                    let noted = noteStore(g, f, payload);
                    if noted != Error.none { return neverVal(), noted; }
                    return unitVal(), copy(g, f, payload, f.handler_payload, id);
                }
                // In a scalar arm only the abort signal can observe the
                // outer context. Restore it before stmt tests the pending bit.
                let frame = f.inline_operation_frame;
                f.inline_operation_frame = 0xffffffff;
                // The signal may immediately leave the loop through recovery.
                flushLoopCell(g, f, f.loop_cell);
                let saved = enterOperation(g, f, frame, f.inline_operation_offset);
                let result, err = call(g, f, id, elide_f32_nan, elide_narrow);
                lget(g, saved); gset(g, g.runtime_().effect_context);
                f.inline_operation_frame = frame;
                return result, err;
            }
            // The closed consumer proof admits only direct operation
            // forwarders outside the arm itself.
            if f.handler_state.len != 0 { return threadedOperation(g, f, id, abort_checked); }
            return call(g, f, id, elide_f32_nan, elide_narrow);
        },
        associated => {
            if flat_sum_here { f.pending_flat_sum_node = id; }
            if dest_here { f.pending_dest_node = id; }
            return associated(g, f, id, elide_f32_nan, elide_narrow);
        },
        if_value, if_stmt => { return branch(g, f, id, true, elide_f32_nan && n.tag == core::Tag.if_value); },
        block_ => {
            if n.c==core::capture_block || n.c==core::ensure_block {return protectedBlock(g,f,id);}
            if flat_sum_here { f.pending_flat_sum_node = id; }
            if dest_here { f.pending_dest_node = id; }
            return block_(g, f, id, elide_f32_nan);
        },
        fork_ => { return forkNode(g, f, id); },
        with_handle => { return withHandleNode(g, f, id); },
        comptime_for => { return comptimeForNode(g, f, id); },
        comptime_if => { return comptimeIfNode(g, f, id); },
        comptime_meta => { return comptimeMetaNode(g, f, id); },
        suite => {
            let children = m.children(id);
            if n.c != 0 && !first_statement_done && children.len == 2 {
                let info, indexed = indexedIteration(g, f, m, children[0], children[1], n.c);
                if indexed { return emitLoop(g, f, children[1], info); }
            }
            let saved_skip = f.skip_fill_len;
            scanDeadFills(g, f, m, children);
            var last = unitVal();
            var at: i64 = if first_statement_done { 1 } else { 0 };
            var guarded_until = at;
            // Like a block, a suite ends when its previous statement
            // diverges. A never-returning initializer binds no value.
            while at < children.len && last.ty != wasmty::never {
                if f.lead.body == id { leadStatement(g, f, m, id, at, NO_LEAD_BLOCK); }
                let pfval, pfcount, pferr = tryFuseParSparkConsumer(g, f, children, at);
                if pferr != Error.none { f.skip_fill_len = saved_skip; return pfval, pferr; }
                if pfcount > 0 {
                    last = pfval;
                    at += pfcount;
                    continue;
                }
                let bval, bcount, berr = tryBatch(g, f, children, at);
                if berr != Error.none { f.skip_fill_len = saved_skip; return bval, berr; }
                if bcount > 0 {
                    last = bval;
                    at += bcount;
                    continue;
                }
                if at >= guarded_until { guarded_until = at + guardAccessRun(g, f, m, children[at..]); }
                if at + 1 < children.len {
                    let fval, fused, ferr = tryFuseBinding(g, f, children[at], children[at + 1]);
                    if ferr != Error.none { f.skip_fill_len = saved_skip; return fval, ferr; }
                    if fused {
                        last = fval;
                        at += 2;
                        continue;
                    }
                }
                let outer_fill = f.exact_fill;
                f.exact_fill = at + 1 < children.len && fillsCapacity(g, f, m, children[at], children[at + 1]) &&
                    staysFilled(g, f, m, children[at + 2..], m.loopCarries(children[at + 1])[0].outgoing);
                let value, error = stmt(g, f, children[at]);
                f.exact_fill = outer_fill;
                if error != Error.none { f.skip_fill_len = saved_skip; return value, error; }
                last = value;
                at += 1;
            }
            f.skip_fill_len = saved_skip;
            if last.ty == wasmty::never { return last, Error.none; }
            return unitVal(), Error.none;
        },
        use_batch => { return useBatchNode(g, f, id); },
        bind => { return bind(g, f, id); },
        return_ => { return returnNode(g, f, id); },
        product, record => { return product(g, f, id, elide_f32_nan); },
        construct => {
            if flat_sum_here { f.pending_flat_sum_node = id; }
            return construct(g, f, id, elide_f32_nan);
        },
        project => {
            if flat_sum_here { f.pending_flat_sum_node = id; }
            if dest_here { f.pending_dest_node = id; }
            let pv, perr = project(g, f, id, elide_narrow, elide_f32_nan);
            if perr == Error.none { recordDomainMask(g, f, pv); }
            return pv, perr;
        },
        match_ => { return branch(g, f, id, false); },
        pattern_bind => { return patternBind(g, f, id); },
        loop_ => {
            let resumed = [f.resume_loop, f.resume_unit, f.resume_at];
            let done, err = emitLoop(g, f, id, m.loopInfo(id));
            f.resume_loop = resumed[0]; f.resume_unit = resumed[1]; f.resume_at = resumed[2];
            return done, err;
        },
        closure => {
            var unused: u32 = 0;
            var unused_origin: u32 = 0xffffffff;
            return closureNode(g, f, id, unused, unused_origin);
        },
        apply => { return apply(g, f, id, abort_checked, elide_f32_nan); },
        constructor_function => { return constructorFunction(g, f, id); },
        primitive_function => { return primitiveFunction(g, f, id); },
        update => { return update(g, f, id); },
        array => { return arrayLiteral(g, f, id); },
        array_op => { return arrayOp(g, f, id); },
        storage => { return storageOp(g, f, id); },
        result_associated => { return resultAssociated(g, f, id); },
        contract_method => {
            if flat_sum_here { f.pending_flat_sum_node = id; }
            return staticContractMethod(g, f, id);
        },
        operation_value => { return operationValue(g, f, id); },
        effect_provider => {
            var unused: u32 = 0;
            var unused_origin: u32 = 0xffffffff;
            return effectProvider(g, f, id, unused, unused_origin);
        },
        state_provider => { return stateProvider(g, f, id); },
        handle => { return handleNode(g, f, id); },
        break_ => { return breakNode(g, f, id); },
        panic => {
            if n.c == core::abort_transfer {
                f.abort_sources += 1;
                i32Const(g, 1);
                gset(g, g.runtime_().abort_pending);
                abortExit(g, f, false);
                return neverVal(), Error.none;
            }
            emitPanicTrap(g, f, id);
            op(g, OP_unreachable_);
            return neverVal(), Error.none;
        },
        trace => {
            let message, error = expr(g, f, n.a);
            if error != Error.none { return message, error; }
            let base, length = ensureCheckedArray(g, f, message);
            lget(g, base);
            lget(g, length);
            callf(g, g.s.trace_import);
            return unitVal(), Error.none;
        },
        spark => { return sparkNode(g, f, id); },
        flat_op => { return flatOpNode(g, f, id); },
        _ => {
            g.failOpen(m, id);
            g.put(emit::nodeTagName(n.tag));
            g.put(" expressions are not supported yet");
            return neverVal(), g.failClose();
        },
    }
}
fn withCellType(g: const Generator&, f: const Fn&, binding: u32) -> Ty, bool {
    let val, present = intmap::get(g.s.map_pool, f.with_cells, binding);
    return val, present && val != 0;
}
fn readBindingVal(g: Generator&, f: Fn&, binding: u32, id: u32) -> Val, bool, Error {
    let bound, present = bindGet(g, f, binding);
    if !present { return neverVal(), false, Error.none; }
    let elem_ty, is_cell = withCellType(g, f, binding);
    if !is_cell { return bound, true, Error.none; }
    if w(g, bound, 0) == f.loop_cell.address {
        // A named snapshot of the old state must survive later writes.
        let state = w(g, f.loop_cell.value, 0);
        let copy = local(g, f, localType(g, f, state));
        lget(g, state); lset(g, copy);
        return valOf1(g, elem_ty, copy), true, Error.none;
    }
    f.shared_blocks = SHARED_BLOCKS_SOME;
    let loaded, error = readFlat(g, f, w(g, bound, 0), 0, elem_ty, id);
    return loaded, true, error;
}
// The value of a name that the caller binds or carries on. Handler state is
// copied out of its cell, so later writes leave the value alone.
fn readBindingValue(g: Generator&, f: Fn&, binding: u32, id: u32) -> Val, bool, Error {
    let bound, present, error = readBindingVal(g, f, binding, id);
    if error != Error.none || !present { return bound, present, error; }
    let _, is_cell = withCellType(g, f, binding);
    if !is_cell { return bound, true, Error.none; }
    let copied, copy_error = snapshotBox(g, f, bound, id);
    return copied, true, copy_error;
}
// Records a write into the cell of a handler's state, over what it holds. The
// cell can be older than every array. State that is changed in place, as in
// `items := self.push item`, stores nothing new in it.
fn noteCellWrite(g: Generator&, f: Fn&, cell_addr: u32, value: Val) -> Error {
    if value.ty == wasmty::never { return Error.none; }
    let holds, error = g.contentsHoldMemory(value.ty);
    if error != Error.none || !holds { return error; }
    return noteElementWrite(g, f, constLocal(g, f, 0), cell_addr, 0, value);
}
fn writeWithCell(g: Generator&, f: Fn&, cell_addr: u32, elem_ty: Ty, value: Val, id: u32) -> Error {
    if cell_addr == f.loop_cell.address {
        let kept = noteStore(g, f, value);
        if kept != Error.none { return kept; }
        lget(g, w(g, value, 0)); lset(g, w(g, f.loop_cell.value, 0));
        return Error.none;
    }
    let noted = noteCellWrite(g, f, cell_addr, value);
    if noted != Error.none { return noted; }
    let bytes, berr = g.types.flatBytes(elem_ty);
    if berr != Error.none { return berr; }
    if bytes == 0 { return Error.none; }
    if g.s.has_rt && mayFork(g, f) {
        gget(g, g.s.rt.fork_depth);
        op(g, OP_if_);
        op(g, 0x40);
        lget(g, cell_addr);
        i32Const(g, bytes);
        callf(g, g.s.rt.undo_record);
        op(g, OP_end);
    }
    return writeFlat(g, f, cell_addr, 0, value, id);
}
struct UpdateWbFrame {
    pat_count: i64 = 0,
    pat_bindings: u32[32] = [0; 32],
    wb_bindings: u32[32] = [0; 32],
    wb_vals: Val[32] = [Val {}; 32],
    wb_used: bool[32] = [false; 32],
    dirty_loc: u32 = 0,
    field_dirty_locs: u32[32] = [0xffffffff; 32],
}
var update_wb_stack: UpdateWbFrame[16] = [UpdateWbFrame {}; 16];
var update_wb_depth: i64 = 0;

fn tryWriteUpdateWb(g: Generator&, f: Fn&, binding: u32, value: Val, id: u32) -> bool, Error {
    var d = update_wb_depth;
    while d > 0 {
        d -= 1;
        let frame = update_wb_stack[d];
        for pi in 0..frame.pat_count {
            if frame.wb_bindings[pi] == binding {
                if value.ty != wasmty::never {
                    let cerr = copy(g, f, value, frame.wb_vals[pi], id);
                    if cerr != Error.none { return true, cerr; }
                    i32Const(g, 1);
                    lset(g, frame.dirty_loc);
                    if frame.field_dirty_locs[pi] != 0xffffffff {
                        i32Const(g, 1);
                        lset(g, frame.field_dirty_locs[pi]);
                    }
                }
                return true, Error.none;
            }
        }
    }
    return false, Error.none;
}
recursive fn bind(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    if n.borrow == core::read_plain && leadsToArray(g, f, m, n.b) {
        return neverVal(), g.failCode(m, id, squid_check_diagnostic_code::Code.own_argument, "");
    }
    // A generalized local closure is built at each use, at that use's types;
    // its captures are already immutable values.
    let rhs_tag = m.node(n.b).tag;
    // A closure with no reader has no call site to determine its
    // accumulator. Its captures were already evaluated. Include exits,
    // which the use count deliberately skips for other optimizations.
    if rhs_tag == core::Tag.closure && n.c == 0 && uses(g, f, n.a) == 0 {
        let root = currentBodyRoot(g, f);
        if root != 0 && !nodeReadsBinding(m, root, n.a, 0) { return unitVal(), Error.none; }
    }
    var deferred = false;
    match rhs_tag {
        closure, constructor_function, primitive_function, reference => { deferred = true; },
        // A pure partial application, rebuilt at each use's types.
        call => { deferred = partialCall(g, f, n.b); },
        apply => { deferred = partialApply(g, f, n.b); },
        _ => {},
    }
    if deferred && n.c < 2 && m.binding(n.a).scheme.variables.len != 0 {
        g.s.polymorphic.put(polyKey(f, n.a), n.b);
        return unitVal(), Error.none;
    }
    var value = neverVal();
    var has_grown = false;
    var has_direct = false;
    // The runtime can still be lazy at the first binding in a forked body.
    if n.c < 2 && m.binding(n.a).scheme.variables.len == 0 && f.direct_arrays_len < 192 &&
        f.tco_inhibit == 0 &&
        ((g.s.rt_flags_known && !g.s.rt_has_fork) || !mayFork(g, f)) {
        if bindingCaptured(g, f, n.a) {
            if wasm::reportAllocEnabled() {
                let count, _, _ = matchArrayInit(g, m, n.b);
                if count != 0 || rhs_tag == core::Tag.array {
                    reportAllocNote(g, f, n.a, "runtime-heap", 0, "captured");
                }
            }
        } else if rhs_tag == core::Tag.array || rhs_tag == core::Tag.array_op || rhs_tag == core::Tag.call {
            let direct_val, ok_direct, derr = tryEmitDirectLocalArray(g, f, n.a, n.b, id);
            if derr != Error.none { return direct_val, derr; }
            if ok_direct {
                value = direct_val;
                has_direct = true;
            }
        } else if rhs_tag == core::Tag.record || rhs_tag == core::Tag.construct {
            let rec_val, ok_rec, rerr = tryEmitDirectRecordBind(g, f, n.a, n.b, id);
            if rerr != Error.none { return rec_val, rerr; }
            if ok_rec {
                value = rec_val;
                has_direct = true;
            }
        }
    }
    if !has_direct && rhs_tag == core::Tag.array_op {
        let grown, ok_grown, error = linearAppend(g, f, n.b);
        if error != Error.none { return grown, error; }
        value = grown;
        has_grown = ok_grown;
    }
    var had_noop = false;
    var had_copied = false;
    if !has_grown && !has_direct {
        // A generalized local value is computed once: its uses decide the one
        // type it is computed at.
        let bnd = m.binding(n.a);
        if bnd.scheme.variables.len != 0 {
            let typed = typeByUses(g, f, n.a, n.b);
            if typed != Error.none { return neverVal(), typed; }
            // Nothing reads an unused local, so its open types are Unit.
            if uses(g, f, n.a) == 0 { defaultUnused(g, f, bnd.ty, 0); }
        }
        if n.c < 2 && g.s.float_bits_observable && isFloatOrAggCoreType(g, f, m, bnd.ty) && bindingIgnoresNanPayload(g, f, n.a) {
            f.elide_f32_nan_node = n.b;
        }
        let prev_noop = f.boxed_noop_alias;
        let prev_copied = f.boxed_update_copied;
        f.boxed_noop_alias = false;
        f.boxed_update_copied = false;
        let use_carry_dest = n.c < 2 && f.inplace_carry_bind != 0 && n.a == f.inplace_carry_bind &&
            f.inplace_carry_val.len >= 2 && !isShadowVal(g, f.inplace_carry_val) &&
            (rhs_tag == core::Tag.call || rhs_tag == core::Tag.associated);
        var saved_dv = Val {};
        var saved_dn: u32 = 0;
        var saved_du = false;
        if use_carry_dest {
            saved_dv = f.pending_dest_val;
            saved_dn = f.pending_dest_node;
            saved_du = f.pending_dest_used;
            f.pending_dest_val = f.inplace_carry_val;
            f.pending_dest_node = n.b;
            f.pending_dest_used = false;
            f.inplace_carry_bind = 0;
        }
        var prev_non_esc = f.non_escaping_project_node;
        if n.c < 2 && m.node(n.b).tag == core::Tag.project && handlerStateRoot(g, f, m, n.b) == 0 &&
            localBoxBindingNeverEscapes(g, f, m, n.a, n.b) {
            f.non_escaping_project_node = n.b;
        }
        let evaluated, eval_err = stmt(g, f, n.b);
        f.non_escaping_project_node = prev_non_esc;
        if use_carry_dest {
            f.pending_dest_val = saved_dv;
            f.pending_dest_node = saved_dn;
            f.pending_dest_used = saved_du;
        }
        had_noop = f.boxed_noop_alias;
        had_copied = f.boxed_update_copied;
        f.boxed_noop_alias = prev_noop;
        f.boxed_update_copied = prev_copied;
        f.elide_f32_nan_node = 0;
        if eval_err != Error.none { return evaluated, eval_err; }
        value = evaluated;
    }
    return finishBind(g, f, id, value, has_grown, has_direct, had_noop, had_copied);
}

// Store batches already have the result handle. Keep the same binding,
// direct-array and ownership bookkeeping as an individually emitted RHS.
fn finishBind(g: Generator&, f: Fn&, id: u32, value: Val, has_grown: bool = false,
    has_direct: bool = false, had_noop: bool = false, had_copied: bool = false) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let n = m.node(id);
    let rhs_tag = m.node(n.b).tag;
    if update_wb_depth > 0 {
        let hit_wb, wb_err = tryWriteUpdateWb(g, f, n.a, value, id);
        if wb_err != Error.none { return neverVal(), wb_err; }
        if hit_wb { return unitVal(), Error.none; }
    }
    if n.c >= 2 {
        let outer_b = n.c - 2;
        let cell_val, has_cell = bindGet(g, f, outer_b);
        let elem_ty, is_cell = withCellType(g, f, outer_b);
        if has_cell && is_cell && value.ty != wasmty::never {
            refine(g, f, m.binding(n.a).ty, value.ty);
            let werr = writeWithCell(g, f, w(g, cell_val, 0), elem_ty, value, id);
            if werr != Error.none { return neverVal(), werr; }
            bindPut(g, f, n.a, cell_val);
            intmap::put(g.s.map_pool, f.with_cells, n.a, elem_ty);
            return unitVal(), Error.none;
        }
    }
    if has_grown && value.ty != wasmty::never {
        intmap::put(g.s.map_pool, f.unique_owned, n.a, f.loop_depth + 1);
    }
    if !has_grown && value.ty != wasmty::never {
        let bty = m.binding(n.a).ty;
        if bty > types::never { refine(g, f, bty, value.ty); }
        if value.ty > wasmty::never {
            if !had_noop && n.b != 0 && n.b == f.last_snapshot_box_node && value.len == 1 && !bindingCaptured(g, f, n.a) {
                intmap::put(g.s.map_pool, f.unique_boxed, n.a, f.loop_depth + 1);
            } else if !had_noop && isFreshBoxedRhs(g, f, m, n.b, value.ty) {
                let bflags: u32 = if m.node(n.b).tag == core::Tag.update && had_copied {
                    0
                } else {
                    rhsBoxedFlags(g, f, m, n.b)
                };
                intmap::put(g.s.map_pool, f.unique_boxed, n.a, (f.loop_depth + 1) | bflags);
            } else if !had_noop && !f.exported && value.len == 1 && !bindingCaptured(g, f, n.a) &&
                bty > types::never && !squid_check_storage_types::isShared(m.types, bty) {
                let is_cb, cberr = copiedBox(g, f, value.ty, id);
                let call_rhs = if m.node(n.b).tag == core::Tag.update && m.updateSelectors(n.b).len == 0 && m.updatePath(n.b).len == 0 {
                    m.updateInfo(n.b).value
                } else { n.b };
                if cberr == Error.none && is_cb && checkedOwnerResult(g, f, m, call_rhs) {
                    let cp_flag: u32 = if directSubfieldsOwnSafe(g, f, value.ty, false, 0) || directTypeMayHoldOwned(g, value.ty, 0) { 0 } else { UNIQUE_BOXED_CHECK_PATH };
                    intmap::put(g.s.map_pool, f.unique_boxed, n.a, (f.loop_depth + 1) | UNIQUE_BOXED_PREEXISTING | cp_flag);
                }
            }
            let boxed = ownedBoxCandidate(g, f, value);
            let agg_cand = ownedAggregateCandidate(g, f, value);
            var mark_agg_writable = false;
            if isFreshOwnedArrayRhs(g, f, m, n.b, value.ty) || (agg_cand && freshOwnedBox(g, f, m, n.b)) {
                intmap::put(g.s.map_pool, f.unique_owned, n.a, f.loop_depth + 1);
                mark_agg_writable = agg_cand;
            } else if agg_cand || m.node(n.b).tag == core::Tag.update {
                let read = if m.node(n.b).tag == core::Tag.update { m.updateInfo(n.b).root } else { n.b };
                // Replacing an array field with a pool handle weakens
                // ownership even when the record is passed in locals.
                let tag = tagOf(g, value.ty);
                let aggregate = tag == wasmty::Tag.record || tag == wasmty::Tag.tuple || tag == wasmty::Tag.nominal;
                let source = if aggregate { ownedBoxSource(g, f, m, n.b) } else { localRef(m, read) };
                if source != 0 && hasWritableFieldsAt(g, f, source, f.loop_depth) && !bindingCaptured(g, f, source) {
                    if isUniqueOwned(g, f, source) && (ownedTotalUses(g, f, source) == 1 || lastOwnedRead(g, f, source, read)) {
                        intmap::put(g.s.map_pool, f.unique_owned, n.a, f.loop_depth + 1);
                    } else if agg_cand {
                        intmap::put(g.s.map_pool, f.unique_owned, n.a, WRITABLE_ONLY | (f.loop_depth + 1));
                    }
                    mark_agg_writable = agg_cand;
                } else if agg_cand {
                    var proot = n.b;
                    var is_proj = false;
                    var shared_step = false;
                    while proot != 0 && m.node(proot).tag == core::Tag.project {
                        if squid_check_storage_types::isShared(m.types, m.typeOf(proot)) { shared_step = true; break; }
                        is_proj = true;
                        proot = m.node(proot).a;
                    }
                    let psrc = if is_proj && !shared_step { localRef(m, proot) } else { 0 };
                    if (psrc != 0 && hasWritableFieldsAt(g, f, psrc, f.loop_depth) && !bindingCaptured(g, f, psrc) &&
                        !squid_check_storage_types::isShared(m.types, m.binding(psrc).ty)) ||
                        writableBoxResult(g, f, m, n.b) {
                        intmap::put(g.s.map_pool, f.unique_owned, n.a, WRITABLE_ONLY | (f.loop_depth + 1));
                        mark_agg_writable = true;
                    }
                }
            }
            if mark_agg_writable && !f.exported && bty > types::never && !squid_check_storage_types::isShared(m.types, bty) {
                seedWritableLeaves(g, f, m, bty, value);
            }
        }
    }
    bindPut(g, f, n.a, value);
    if n.c == 0 && value.ty == wasmty::f32_ && f.finite_f32_len < f.finite_f32.len && g.s.float_bits_observable {
        let bounds = rangeF32(g, f, m, n.b);
        recordFiniteF32(g, f, n.a, bounds);
    }
    if !has_direct && n.c < 2 && value.ty != wasmty::never {
        var src_da: i64 = -1;
        let rhs_u = unwrapDirectBindRhs(m, n.b);
        let rhs_u_tag = if rhs_u != 0 { m.node(rhs_u).tag } else { rhs_tag };
        if rhs_u_tag == core::Tag.reference {
            src_da = findDirectArray(f, localRef(m, rhs_u));
        } else if rhs_u_tag == core::Tag.update {
            let uinfo = m.updateInfo(rhs_u);
            src_da = findDirectArray(f, localRef(m, uinfo.root));
        } else if rhs_u_tag == core::Tag.array_op && isDirectArraySimdStoreOp(m.arrayOperation(rhs_u)) {
            let ch = m.children(rhs_u);
            if ch.len >= 3 { src_da = findDirectArray(f, localRef(m, ch[0])); }
        } else if tagOf(g, value.ty) == wasmty::Tag.array && value.len >= 2 {
            src_da = findDirectArrayBySlot(f, w(g, value, 0));
        }
        if src_da >= 0 {
            let da = f.direct_arrays[src_da];
            recordDirectArray(f, n.a, da.slot_local, da.base, da.len_local, da.length, da.elem_ty, da.step, da.scalar_packed, da.pack_lo, da.pack_hi, da.static_addr, da.soa_idx);
        }
    }
    if f.indirect_bound_binding != 0 && n.a == f.indirect_bound_binding && tagOf(g, value.ty) == wasmty::Tag.u32_ {
        recordCheckedBound(f, w(g, value, 0), f.indirect_bound_len);
    }
    if value.ty == wasmty::never { return value, Error.none; }
    return unitVal(), Error.none;
}
fn bindingCaptured(g: Generator&, f: const Fn&, binding: u32) -> bool {
    for ui in 0..f.inlined_uncaptured_len {
        if f.inlined_uncaptured[ui] == binding { return false; }
    }
    let m .= g.units[f.unit - 1];
    let uid = (m.unit - 1) as i64;
    while g.s.captured_base.len < g.units.len { g.s.captured_base.push(0xffffffff); }
    var base = g.s.captured_base[uid];
    if base == 0xffffffff {
        base = g.s.captured_vals.len as u32;
        g.s.captured_base[uid] = base;
        emit::growZerosU8(g.s.captured_vals, m.bindings.len);
        for closure in m.closures {
            for captured in m.extra[closure.captures.start..closure.captures.start + closure.captures.len] {
                if (captured as i64) < m.bindings.len { g.s.captured_vals[(base as i64) + (captured as i64)] = 1; }
            }
        }
    }
    return g.s.captured_vals[(base as i64) + (binding as i64)] != 0;
}
let UNIQUE_BOXED_PREEXISTING: u32 = 0x80000000;
let UNIQUE_BOXED_CHECK_PATH: u32 = 0x40000000;
let UNIQUE_BOXED_FLAGS: u32 = UNIQUE_BOXED_PREEXISTING | UNIQUE_BOXED_CHECK_PATH;
fn isUniqueBoxedAt(g: const Generator&, f: const Fn&, binding: u32, loop_depth: u32) -> bool {
    let val, present = intmap::get(g.s.map_pool, f.unique_boxed, binding);
    return present && (val & ~UNIQUE_BOXED_FLAGS) == loop_depth + 1;
}
fn isUniqueBoxed(g: const Generator&, f: const Fn&, binding: u32) -> bool {
    return isUniqueBoxedAt(g, f, binding, f.loop_depth);
}
fn isUniqueBoxedAnyDepth(g: const Generator&, f: const Fn&, binding: u32) -> bool {
    let val, present = intmap::get(g.s.map_pool, f.unique_boxed, binding);
    return present && (val & ~UNIQUE_BOXED_FLAGS) > 0 && (val & ~UNIQUE_BOXED_FLAGS) <= f.loop_depth + 1;
}
fn exclMergeUses(f: const Fn&, binding: u32) -> u32 {
    var count: u32 = 0;
    for i in f.excl_merge_base..f.excl_merge_len {
        if f.excl_merge_bindings[i] == binding && f.excl_merge_depths[i] == f.loop_depth {
            count += 1;
        }
    }
    return count;
}
fn uniqueBoxedFlags(g: const Generator&, f: const Fn&, binding: u32) -> u32 {
    let val, present = intmap::get(g.s.map_pool, f.unique_boxed, binding);
    return if present { val & UNIQUE_BOXED_FLAGS } else { 0 };
}
fn isUniqueBoxedPreexisting(g: const Generator&, f: const Fn&, binding: u32) -> bool {
    return (uniqueBoxedFlags(g, f, binding) & UNIQUE_BOXED_PREEXISTING) != 0;
}
fn isUniqueBoxedCheckPath(g: const Generator&, f: const Fn&, binding: u32) -> bool {
    return (uniqueBoxedFlags(g, f, binding) & UNIQUE_BOXED_CHECK_PATH) != 0;
}
fn markUniqueBoxedCheckPath(g: Generator&, f: Fn&, binding: u32) {
    let val, present = intmap::get(g.s.map_pool, f.unique_boxed, binding);
    if !present { return; }
    if (val & UNIQUE_BOXED_CHECK_PATH) == 0 {
        intmap::put(g.s.map_pool, f.unique_boxed, binding, val | UNIQUE_BOXED_CHECK_PATH);
    }
    if f.reuse_block != 0 && !f.reuse_check_path {
        let bv, bok = bindGet(g, f, binding);
        if bok && bv.len == 1 && w(g, bv, 0) == f.reuse_block {
            f.reuse_check_path = true;
        }
    }
}
fn rhsBoxedFlags(g: const Generator&, f: const Fn&, m: const Module&, id: u32) -> u32 {
    if id == 0 { return 0; }
    let n = m.node(id);
    match n.tag {
        reference => {
            let local_id = localRef(m, id);
            return if local_id != 0 { uniqueBoxedFlags(g, f, local_id) } else { 0 };
        },
        update => {
            let rb = localRef(m, m.updateInfo(id).root);
            return if rb != 0 { uniqueBoxedFlags(g, f, rb) } else { 0 };
        },
        match_ => {
            var flags: u32 = 0;
            let inputs = m.matchInputs(id);
            if inputs.len == 1 {
                let mb = localRef(m, inputs[0]);
                if mb != 0 { flags |= uniqueBoxedFlags(g, f, mb); }
            }
            if f.reuse_preexisting { flags |= UNIQUE_BOXED_PREEXISTING; }
            if f.reuse_check_path { flags |= UNIQUE_BOXED_CHECK_PATH; }
            return flags;
        },
        suite, use_batch, block_, if_value => {
            var flags: u32 = 0;
            if f.reuse_preexisting { flags |= UNIQUE_BOXED_PREEXISTING; }
            if f.reuse_check_path { flags |= UNIQUE_BOXED_CHECK_PATH; }
            return flags;
        },
        _ => { return 0; },
    }
}
fn rhsBoxedPreexisting(g: const Generator&, f: const Fn&, m: const Module&, id: u32) -> bool {
    return (rhsBoxedFlags(g, f, m, id) & UNIQUE_BOXED_PREEXISTING) != 0;
}
fn isOpaqueOutsideUnit(g: const Generator&, m: const Module&, ty: Ty) -> bool {
    if tagOf(g, ty) != wasmty::Tag.nominal { return false; }
    let nom_id = g.types.nominalIdentity(ty);
    if nom_id.unit == 0 || nom_id.unit == 0xffffffff || nom_id.unit == m.unit || !g.hasUnit(nom_id.unit) { return false; }
    let owner .= g.units[nom_id.unit - 1];
    for nom in owner.nominals {
        if nom.identity.unit == nom_id.unit && nom.identity.decl == nom_id.decl {
            return nom.is_opaque;
        }
    }
    return false;
}
fn recordTrapEntry(g: Generator&, kind: u8, unit: u32, sp_start: u32, sp_end: u32, message: Chars) -> u32 {
    if g.s.replaying {
        let owner = g.s.active_instance;
        if owner != 0xffffffff && g.s.trap_owner.len == g.s.traps.len {
            for i in g.s.replay_trap_pos..g.s.traps.len {
                if g.s.trap_owner[i] != owner { continue; }
                let entry = g.s.traps[i];
                if entry.kind == kind && entry.unit == unit && entry.start == sp_start && entry.end == sp_end && (entry.message_len as i64) == message.len {
                    let ms = entry.message_start as i64;
                    if g.s.trap_text[ms..ms + (entry.message_len as i64)] == message {
                        g.s.replay_trap_pos = i + 1;
                        return (i + 1) as u32;
                    }
                }
            }
        }
        for entry, i in g.s.traps {
            if entry.kind == kind && entry.unit == unit && entry.start == sp_start && entry.end == sp_end && (entry.message_len as i64) == message.len {
                let ms = entry.message_start as i64;
                if g.s.trap_text[ms..ms + (entry.message_len as i64)] == message {
                    return (i + 1) as u32;
                }
            }
        }
    }
    if g.s.retry_trap_owner == g.s.active_instance {
        for i in g.s.retry_trap_pos..g.s.retry_trap_end {
            if g.s.trap_owner[i] != g.s.active_instance { continue; }
            let entry = g.s.traps[i];
            let ms = entry.message_start as i64;
            if entry.kind != kind || entry.unit != unit || entry.start != sp_start || entry.end != sp_end ||
                g.s.trap_text[ms..ms + (entry.message_len as i64)] != message { break; }
            g.s.retry_trap_pos = i + 1;
            return (i + 1) as u32;
        }
        g.s.retry_trap_pos = g.s.retry_trap_end;
    }
    let msg_start = g.s.trap_text.len as u32;
    g.s.trap_text.append(message);
    let msg_len = (g.s.trap_text.len as u32) - msg_start;
    g.s.traps.push(emit::TrapEntry { kind: kind, unit: unit, start: sp_start, end: sp_end, message_start: msg_start, message_len: msg_len });
    g.s.trap_owner.push(g.s.active_instance);
    return g.s.traps.len as u32;
}
fn emitTrapSite(g: Generator&, f: Fn&, kind: u8, id: u32, message: Chars, source_unit: u32 = 0) {
    if !g.module.has_memory {
        if g.s.parallel_readonly { g.s.parallel_aborted = true; return; }
        g.module.has_memory = true;
        g.module.memory_pages = 1;
        g.module.memory_max_pages = 1;
    }
    let unit = if source_unit == 0 { f.unit } else { source_unit };
    var sp_start: u32 = 0;
    var sp_end: u32 = 0;
    if wasm::testModeEnabled() {
        let sp = emit::spanOf(g.units[unit - 1], id);
        sp_start = sp.start;
        sp_end = sp.end;
    }
    if g.s.parallel_readonly {
        let ev_idx = emit::recordParallelTrap(kind, g.units[unit - 1].unit, sp_start, sp_end, message);
        i32Const(g, rt::trap_site_offset);
        op(g, OP_i32_const);
        emit::recordParallelTrapPatch(g.s.code.len as u32, ev_idx);
        op(g, 0);
        storeI32(g);
        return;
    }
    let trap_id = recordTrapEntry(g, kind, g.units[unit - 1].unit, sp_start, sp_end, message);
    i32Const(g, rt::trap_site_offset);
    i32Const(g, trap_id);
    storeI32(g);
}
fn emitPanicTrap(g: Generator&, f: Fn&, id: u32) {
    if !g.module.has_memory {
        if g.s.parallel_readonly { g.s.parallel_aborted = true; return; }
        g.module.has_memory = true;
        g.module.memory_pages = 1;
        g.module.memory_max_pages = 1;
    }
    var sp_start: u32 = 0;
    var sp_end: u32 = 0;
    if wasm::testModeEnabled() {
        let sp = emit::spanOf(g.units[f.unit - 1], id);
        sp_start = sp.start;
        sp_end = sp.end;
    }
    if g.s.parallel_readonly {
        let ev_idx = emit::recordParallelTrap(1, g.units[f.unit - 1].unit, sp_start, sp_end, g.units[f.unit - 1].panicMessage(id));
        i32Const(g, rt::trap_site_offset);
        op(g, OP_i32_const);
        emit::recordParallelTrapPatch(g.s.code.len as u32, ev_idx);
        op(g, 0);
        storeI32(g);
        return;
    }
    let trap_id = recordTrapEntry(g, 1, g.units[f.unit - 1].unit, sp_start, sp_end, g.units[f.unit - 1].panicMessage(id));
    i32Const(g, rt::trap_site_offset);
    i32Const(g, trap_id);
    storeI32(g);
}
// A prior read can rule out destructive reuse without changing any
// owner's mutable bit. Only field projections may accept this weaker
// fact. Uniqueness still requires an exact, unflagged depth match.
let WRITABLE_ONLY: u32 = 0x80000000;
fn hasWritableFieldsAt(g: const Generator&, f: const Fn&, binding: u32, loop_depth: u32) -> bool {
    let val, present = intmap::get(g.s.map_pool, f.unique_owned, binding);
    let depth = val & ~WRITABLE_ONLY;
    return present && depth != 0 && depth <= loop_depth + 1;
}
fn isUniqueOwnedAt(g: const Generator&, f: const Fn&, binding: u32, loop_depth: u32) -> bool {
    let val, present = intmap::get(g.s.map_pool, f.unique_owned, binding);
    return present && val == loop_depth + 1;
}
fn isUniqueOwned(g: const Generator&, f: const Fn&, binding: u32) -> bool {
    return isUniqueOwnedAt(g, f, binding, f.loop_depth);
}
fn incOwnedMap(g: Generator&, map: intmap::Map&, b: u32) {
    if b == 0 { return; }
    let prev, ok = intmap::get(g.s.map_pool, map, b);
    var next: u32 = 1;
    if ok { next = prev + 1; }
    intmap::put(g.s.map_pool, map, b, next);
}
// Whether the scan has already met a use of `b` other than its length.
fn ownedUsed(g: Generator&, f: Fn&, b: u32) -> bool {
    for map in [f.owned_uses, f.owned_flows] {
        let count, known = intmap::get(g.s.map_pool, map, b);
        if known && count != 0 { return true; }
    }
    return false;
}
// Whether an operation is done with the arrays it reads once it has its
// result: a scalar computed from names, literals and arithmetic on them.
fn passesReads(m: const Module&, id: u32, children: const u32[:]) -> bool {
    if !isCoreScalar(m, id) { return false; }
    var budget: i64 = 32;
    for child in children {
        if !plainOperand(m, child, budget) { return false; }
    }
    return true;
}
recursive fn plainOperand(m: const Module&, id: u32, budget: i64&) -> bool {
    budget -= 1;
    if id == 0 || budget < 0 { return id == 0; }
    let n = m.node(id);
    match n.tag {
        constant, reference => { return true; },
        scalar => { return plainOperand(m, n.a, budget) && plainOperand(m, n.b, budget); },
        project => { return m.dispatchSignature(id) == 0 && plainOperand(m, n.a, budget); },
        _ => { return false; },
    }
}
// Whether the read of `binding` at `node` is its last one and no earlier read
// can still reach the value.
fn lastOwnedRead(g: Generator&, f: Fn&, binding: u32, node: u32) -> bool {
    if ownedFlowUses(g, f, binding) != 0 { return false; }
    let last, has_last = intmap::get(g.s.map_pool, f.owned_last, binding);
    if !has_last || last >> 1 != node { return false; }
    let kept, has_kept = intmap::get(g.s.map_pool, f.owned_kept, binding);
    // The last read may count as a kept one itself.
    return (if has_kept { kept } else { 0 as u32 }) == (last & 1);
}
recursive fn scanOwnedUses(
    g: Generator&,
    f: Fn&,
    m: const Module&,
    id: u32,
    length_only: bool,
    overflow: bool&,
    left: i64&,
) {
    if id == 0 || overflow { return; }
    if left <= 0 { overflow = true; return; }
    left -= 1;
    let n = m.node(id);
    let inherited = f.owned_passing;
    if n.tag != core::Tag.reference { f.owned_passing = false; }
    match n.tag {
        constant, panic => {},
        reference => {
            let b = localRef(m, id);
            if b != 0 {
                let keeps = !length_only && !f.owned_passing;
                // A length read ahead of the only use costs nothing. One after it
                // still sees the array, so it counts as another use.
                if !length_only || ownedUsed(g, f, b) { incOwnedMap(g, f.owned_uses, b); }
                if keeps { incOwnedMap(g, f.owned_kept, b); }
                intmap::put(g.s.map_pool, f.owned_last, b, (id << 1) | (if keeps { 1 as u32 } else { 0 as u32 }));
            }
        },
        suite, use_batch, block_, product, record, array => {
            for child in m.children(id) { scanOwnedUses(g, f, m, child, false, overflow, left); }
        },
        bind => {
            if n.c >= 2 {
                incOwnedMap(g, f.owned_flows, n.a);
                incOwnedMap(g, f.owned_flows, n.c - 2);
            }
            scanOwnedUses(g, f, m, n.b, false, overflow, left);
        },
        pattern_bind => {
            scanOwnedUses(g, f, m, n.b, false, overflow, left);
            scanOwnedUses(g, f, m, n.c, false, overflow, left);
        },
        if_stmt, if_value => {
            scanOwnedUses(g, f, m, n.a, false, overflow, left);
            scanOwnedUses(g, f, m, n.b, false, overflow, left);
            scanOwnedUses(g, f, m, n.c, false, overflow, left);
            for merge in m.branchMerges(id) {
                incOwnedMap(g, f.owned_flows, merge.then_binding);
                incOwnedMap(g, f.owned_flows, merge.else_binding);
            }
        },
        match_ => {
            for inp in m.matchInputs(id) { scanOwnedUses(g, f, m, inp, false, overflow, left); }
            for arm in m.matchArms(id) {
                scanOwnedUses(g, f, m, arm.guard_, false, overflow, left);
                scanOwnedUses(g, f, m, arm.body, false, overflow, left);
            }
            for merge in m.branchMerges(id) {
                incOwnedMap(g, f.owned_flows, merge.then_binding);
                incOwnedMap(g, f.owned_flows, merge.else_binding);
            }
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            scanOwnedUses(g, f, m, linfo.first, false, overflow, left);
            scanOwnedUses(g, f, m, linfo.end, false, overflow, left);
            for carry in m.loopCarries(id) { incOwnedMap(g, f.owned_flows, carry.incoming); }
            scanOwnedUses(g, f, m, linfo.body, false, overflow, left);
            for carry in m.loopCarries(id) { incOwnedMap(g, f.owned_flows, carry.backedge); }
        },
        break_ => {
            for child in m.breakValues(id) { scanOwnedUses(g, f, m, child, false, overflow, left); }
        },
        return_, result_associated, fork_ => {
            scanOwnedUses(g, f, m, n.a, false, overflow, left);
        },
        project => {
            let proj = m.projection(n.b);
            var is_len = false;
            if m.projectionVariants(n.b).len == 0 && proj.field != 0 {
                let sp = m.fieldSpelling(proj.field);
                is_len = sp.present && sp.value == "length";
            }
            f.owned_passing = inherited || isCoreScalar(m, id);
            scanOwnedUses(g, f, m, n.a, is_len, overflow, left);
        },
        construct => {
            scanOwnedUses(g, f, m, n.b, false, overflow, left);
        },
        array_op => {
            let ch = m.children(id);
            let is_len = m.arrayOperation(id) == squid_backend_collection_ops::Op.length && ch.len == 1;
            let passing = passesReads(m, id, ch);
            for child in ch { f.owned_passing = passing; scanOwnedUses(g, f, m, child, is_len, overflow, left); }
        },
        storage => {
            let ch = m.children(id);
            let op_kind, ok = ops::opFromCode(n.c);
            let is_len = ok == squid_error::Error.none && op_kind == ops::Op.length && ch.len == 1;
            let passing = passesReads(m, id, ch);
            for child in ch { f.owned_passing = passing; scanOwnedUses(g, f, m, child, is_len, overflow, left); }
        },
        update => {
            let change = m.updateInfo(id);
            scanOwnedUses(g, f, m, change.root, false, overflow, left);
            for sel in m.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index {
                    scanOwnedUses(g, f, m, sel.index, false, overflow, left);
                }
            }
            // The write evaluates its value after the place.
            scanOwnedUses(g, f, m, change.value, false, overflow, left);
        },
        apply => {
            // `xs.at i` applies a member to one argument at a time.
            var budget: i64 = 32;
            f.owned_passing = (inherited || isCoreScalar(m, id)) && plainOperand(m, n.b, budget);
            scanOwnedUses(g, f, m, n.a, false, overflow, left);
            scanOwnedUses(g, f, m, n.b, false, overflow, left);
        },
        scalar, logical => {
            scanOwnedUses(g, f, m, n.a, false, overflow, left);
            scanOwnedUses(g, f, m, n.b, false, overflow, left);
        },
        associated => {
            var is_len = false;
            if n.b == 0 && n.c != 0 {
                let sp = m.fieldSpelling(n.c);
                is_len = sp.present && sp.value == "length";
            }
            var budget: i64 = 32;
            let passing = passesReads(m, id, [n.a, n.b]) || (inherited && plainOperand(m, n.b, budget));
            f.owned_passing = passing;
            scanOwnedUses(g, f, m, n.a, is_len, overflow, left);
            f.owned_passing = passing;
            scanOwnedUses(g, f, m, n.b, false, overflow, left);
        },
        call => {
            let passing = passesReads(m, id, m.call(id).arguments);
            if callsLaneOperation(g, m, id) { intmap::put(g.s.map_pool, f.owned_flows, lane_calls_key, 1); }
            for arg in m.call(id).arguments { f.owned_passing = passing; scanOwnedUses(g, f, m, arg, false, overflow, left); }
        },
        closure => {
            for cap in m.closureCaptures(id) { incOwnedMap(g, f.owned_flows, cap); }
        },
        spark => {
            let sinfo = m.sparkInfo(id);
            scanOwnedUses(g, f, m, sinfo.source, false, overflow, left);
            scanOwnedUses(g, f, m, sinfo.end, false, overflow, left);
            let edims = m.sparkExtraDimCount(id);
            for dim in 0..edims {
                scanOwnedUses(g, f, m, m.sparkExtraDimStart(id, dim), false, overflow, left);
                scanOwnedUses(g, f, m, m.sparkExtraDimEnd(id, dim), false, overflow, left);
            }
            scanOwnedUses(g, f, m, sinfo.init, false, overflow, left);
            scanOwnedUses(g, f, m, sinfo.combine, false, overflow, left);
            scanOwnedUses(g, f, m, sinfo.body, false, overflow, left);
        },
        _ => { overflow = true; },
    }
    // The next operand must not inherit what this one set.
    f.owned_passing = inherited;
}
fn ensureOwnedUses(g: Generator&, f: Fn&) -> bool {
    if !f.owned_uses_computed {
        f.owned_uses_computed = true;
        let m .= g.units[f.unit - 1];
        let root = currentBodyRoot(g, f);
        if root == 0 {
            intmap::put(g.s.map_pool, f.owned_flows, 0xffffffff, 1);
            return false;
        }
        var overflow = false;
        var budget: i64 = 8192;
        scanOwnedUses(g, f, m, root, false, overflow, budget);
        if overflow {
            intmap::put(g.s.map_pool, f.owned_flows, 0xffffffff, 1);
            return false;
        }
    }
    let bad, present = intmap::get(g.s.map_pool, f.owned_flows, 0xffffffff);
    return !(present && bad != 0);
}
// Not a binding: records in `owned_flows` that the body works on lanes.
let lane_calls_key: u32 = 0xfffffffe;
// Whether the call is a std/simd wrapper around one operation on lanes.
fn callsLaneOperation(g: Generator&, m: const Module&, id: u32) -> bool {
    let arguments = m.call(id).arguments;
    if arguments.len == 0 || forwardedLaneOp(g, m, id) == core::Op.none { return false; }
    for arg in arguments {
        let ty = m.types.node(m.typeOf(arg));
        if ty.tag != types::Tag.product || (ty.b != 2 && ty.b != 4) { continue; }
        let first = m.types.extra[ty.a];
        let tag = m.types.node(first).tag;
        let wide = tag == types::Tag.floating64 || tag == types::Tag.unsigned64;
        if !wide && tag != types::Tag.floating32 && tag != types::Tag.unsigned32 { continue; }
        if ty.b != (if wide { 2 } else { 4 }) { continue; }
        var same = true;
        for lane in 1..(ty.b as i64) { if m.types.extra[ty.a + lane] != first { same = false; } }
        if same { return true; }
    }
    return false;
}
fn bodyUsesLanes(g: Generator&, f: Fn&) -> bool {
    if !ensureOwnedUses(g, f) { return false; }
    let _, found = intmap::get(g.s.map_pool, f.owned_flows, lane_calls_key);
    return found;
}
fn ownedRefUses(g: Generator&, f: Fn&, binding: u32) -> u32 {
    if !ensureOwnedUses(g, f) { return 0xffffffff; }
    let v, ok = intmap::get(g.s.map_pool, f.owned_uses, binding);
    if ok { return v; }
    return 0;
}
fn ownedFlowUses(g: Generator&, f: Fn&, binding: u32) -> u32 {
    if !ensureOwnedUses(g, f) { return 0xffffffff; }
    let v, ok = intmap::get(g.s.map_pool, f.owned_flows, binding);
    if ok { return v; }
    return 0;
}
fn ownedTotalUses(g: Generator&, f: Fn&, binding: u32) -> u32 {
    let r = ownedRefUses(g, f, binding);
    let fl = ownedFlowUses(g, f, binding);
    if r == 0xffffffff || fl == 0xffffffff { return 0xffffffff; }
    return r + fl;
}
recursive fn isFreshOwnedArrayRhs(g: Generator&, f: Fn&, m: const Module&, id: u32, ty: Ty) -> bool {
    if id == 0 || (tagOf(g, ty) != wasmty::Tag.array && tagOf(g, ty) != wasmty::Tag.packed) { return false; }
    let n = m.node(id);
    match n.tag {
        array, spark => { return true; },
        array_op => {
            match m.arrayOperation(id) {
                fill, generate, slice, append, prepend, concat, flatten => { return true; },
                set, simd_store, simd_store_u8x16, simd_store_f64x2, simd_store_u16x8, simd_store_u64x2, store_u32_le, store_u64_le => {
                    let ch = m.children(id);
                    return ch.len >= 1 && isFreshOwnedArrayRhs(g, f, m, ch[0], ty);
                },
                _ => { return false; },
            }
        },
        update => {
            let uinfo = m.updateInfo(id);
            let urb = localRef(m, uinfo.root);
            if urb != 0 && isUniqueOwned(g, f, urb) && !bindingCaptured(g, f, urb) &&
                (ownedTotalUses(g, f, urb) == 1 || lastOwnedRead(g, f, urb, uinfo.root)) {
                return true;
            }
            return isFreshOwnedArrayRhs(g, f, m, uinfo.root, ty);
        },
        storage => {
            let op_kind, ok = ops::opFromCode(n.c);
            if ok != squid_error::Error.none { return false; }
            if op_kind == ops::Op.copy || op_kind == ops::Op.with_capacity { return true; }
            if op_kind == ops::Op.push || op_kind == ops::Op.push_sized || op_kind == ops::Op.push_front ||
                op_kind == ops::Op.pop || op_kind == ops::Op.pop_sized || op_kind == ops::Op.pop_front ||
                op_kind == ops::Op.truncate || op_kind == ops::Op.reserve || op_kind == ops::Op.extend ||
                op_kind == ops::Op.insert || op_kind == ops::Op.remove || op_kind == ops::Op.reverse ||
                op_kind == ops::Op.swap || op_kind == ops::Op.replace_at {
                let ch = m.children(id);
                return ch.len >= 1 && isFreshOwnedArrayRhs(g, f, m, ch[0], ty);
            }
            return false;
        },
        reference => {
            let local_id = localRef(m, id);
            return local_id != 0 && isUniqueOwned(g, f, local_id) && ownedTotalUses(g, f, local_id) == 1 && !bindingCaptured(g, f, local_id);
        },
        call => {
            let call = m.call(id);
            return summarizeOwnerReturn(g, g.resolve(m, call.target), call.arguments.len) == owner_fresh;
        },
        _ => { return false; },
    }
}

// Conservative per-body analysis: marks every local F32 binding whose NaN
// payload could ever be observed (outside canonical F32 consumers or pure
// register propagation). Bindings NOT marked observed can elide per-op NaN
// canonicalization while preserving bit-exact 0x7fc00000 semantics everywhere.
fn markNanObserved(g: Generator&, f: Fn&, b: u32) {
    if b != 0 { intmap::put(g.s.map_pool, f.nan_observed, b, 1); }
}
fn isNanObserved(g: const Generator&, f: const Fn&, b: u32) -> bool {
    let v, ok = intmap::get(g.s.map_pool, f.nan_observed, b);
    return ok && v != 0;
}
fn isFloatOrVecCoreType(m: const Module&, ty: TId) -> bool {
    if ty == types::f32_type || ty == types::f64_type { return true; }
    if ty <= types::never { return false; }
    let n = m.types.node(ty);
    if n.tag == types::Tag.floating32 || n.tag == types::Tag.floating64 { return true; }
    if n.tag == types::Tag.product {
        if n.b == 2 {
            return m.types.extra[n.a] == types::f64_type && m.types.extra[n.a + 1] == types::f64_type;
        }
        if n.b == 4 {
            for lane in 0..4 {
                if m.types.extra[n.a + lane] != types::f32_type { return false; }
            }
            return true;
        }
    }
    return false;
}
fn callIsCanonicalFloatConsumer(g: const Generator&, m: const Module&, call_id: u32, allow_body: bool, result_safe: bool = false) -> bool {
    let info = m.call(call_id);
    let arguments = info.arguments;
    if arguments.len == 0 || arguments.len > 4 { return false; }
    let target = g.resolve(m, info.target);
    if !g.hasUnit(target.unit) { return false; }
    let resolved = followAliasTarget(g, target);
    if !g.hasUnit(resolved.unit) { return false; }
    let rtm .= g.units[resolved.unit - 1];
    let palias, has_palias = primitiveAlias(rtm, resolved.binding);
    if has_palias {
        let pinfo = rtm.primitive(palias);
        if pinfo.kind == core::PrimitiveKind.scalar && (pinfo.arity as i64) == arguments.len && isCanonicalF32Consumer(pinfo.op) {
            let atag = m.types.node(m.typeOf(arguments[0])).tag;
            if atag == types::Tag.floating32 || atag == types::Tag.floating64 { return true; }
        }
    }
    let body .= rtm.body(resolved.binding);
    if !body || !body.is_function || rtm.bodyParameters(body).len != arguments.len { return false; }
    let root = forwardingRoot(rtm, body.root);
    let node = rtm.node(root);
    // abs and neg preserve payload bits. Only pass through them when
    // the enclosing consumer already discards those bits.
    if node.tag == core::Tag.scalar && node.c == 0 &&
        (isF32x4CoreExpr(rtm, node.a) || isF64x2CoreExpr(rtm, node.a)) &&
        (isCanonicalF32Consumer(node.op) || canonicalV128Producer(node.op) ||
            (result_safe && (node.op == core::Op.abs || node.op == core::Op.neg))) &&
        simdForwardingOperands(rtm, body, node.a, node.b) {
        return true;
    }
    if allow_body && !body.exported {
        var budget: i64 = 96;
        return bodyOnlyCanonicalFloatOps(g, rtm, body.root, false, budget);
    }
    return false;
}
// True when `id` contains only pure canonical float/SIMD arithmetic/rounding/
// comparison/conversion operations and never exposes any reference's raw NaN
// bits (no `bits`, memory stores, closures, or pass-through returns).
recursive fn bodyOnlyCanonicalFloatOps(g: const Generator&, m: const Module&, id: u32, safe_ref: bool, left: i64&) -> bool {
    if id == 0 { return true; }
    if left <= 0 { return false; }
    left -= 1;
    let n = m.node(id);
    match n.tag {
        constant => { return true; },
        reference => { return safe_ref; },
        suite, use_batch, block_ => {
            for child in m.children(id) {
                if !bodyOnlyCanonicalFloatOps(g, m, child, false, left) { return false; }
            }
            return true;
        },
        return_ => { return bodyOnlyCanonicalFloatOps(g, m, n.a, false, left); },
        bind => { return n.c < 2 && bodyOnlyCanonicalFloatOps(g, m, n.b, false, left); },
        product => {
            if !safe_ref { return false; }
            for child in m.children(id) {
                if !bodyOnlyCanonicalFloatOps(g, m, child, true, left) { return false; }
            }
            return true;
        },
        scalar => {
            let t = m.types.node(m.typeOf(n.a)).tag;
            let is_f = t == types::Tag.floating32 || t == types::Tag.floating64;
            let is_v = isF32x4CoreExpr(m, n.a) || isF64x2CoreExpr(m, n.a);
            let ok = (is_f && isCanonicalF32Consumer(n.op)) || (is_v && (isCanonicalF32Consumer(n.op) || canonicalV128Producer(n.op)));
            if !ok { return false; }
            return bodyOnlyCanonicalFloatOps(g, m, n.a, true, left) && (n.b == 0 || bodyOnlyCanonicalFloatOps(g, m, n.b, true, left));
        },
        associated => {
            let t = m.types.node(m.typeOf(n.a)).tag;
            let is_f = t == types::Tag.floating32 || t == types::Tag.floating64;
            if n.op == core::Op.none || !is_f || !isCanonicalF32Consumer(n.op) { return false; }
            return bodyOnlyCanonicalFloatOps(g, m, n.a, true, left) && (n.b == 0 || bodyOnlyCanonicalFloatOps(g, m, n.b, true, left));
        },
        call => {
            if !callIsCanonicalFloatConsumer(g, m, id, false) { return false; }
            for arg in m.call(id).arguments {
                if !bodyOnlyCanonicalFloatOps(g, m, arg, true, left) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}
fn isFloatOrAggCoreType(g: Generator&, f: const Fn&, m: const Module&, ty: TId) -> bool {
    if isFloatOrVecCoreType(m, ty) { return true; }
    if ty <= types::never { return false; }
    var n = m.types.node(ty);
    if n.tag == types::Tag.usage { n = m.types.node(n.a); }
    if n.tag == types::Tag.product || n.tag == types::Tag.record || n.tag == types::Tag.nominal { return true; }
    if n.tag == types::Tag.variable {
        let lowered, ok = lowerInEnv(g, m, ty, f.env);
        if ok {
            let ltag = tagOf(g, lowered);
            return ltag == wasmty::Tag.f32_ || ltag == wasmty::Tag.f64_ ||
                ltag == wasmty::Tag.tuple || ltag == wasmty::Tag.record || ltag == wasmty::Tag.nominal;
        }
    }
    return false;
}
fn isPhysicalNanProjectionEnv(g: Generator&, m: const Module&, id: u32, env: const Env&) -> bool {
    let n = m.node(id);
    if n.tag != core::Tag.project { return false; }
    if m.projectionVariants(n.b).len != 0 { return true; }
    let rty_id = m.typeOf(n.a);
    if rty_id <= types::never { return false; }
    var rn = m.types.node(rty_id);
    if rn.tag == types::Tag.usage { rn = m.types.node(rn.a); }
    if rn.tag == types::Tag.record || rn.tag == types::Tag.product { return true; }
    if rn.tag != types::Tag.nominal && rn.tag != types::Tag.variable { return false; }
    let lowered, ok = lowerInEnv(g, m, rty_id, env);
    if !ok || tagOf(g, lowered) != wasmty::Tag.nominal { return false; }
    let cases, cerr = g.types.variants(lowered);
    if cerr != Error.none { g.dropFailure(); return false; }
    if cases.len != 1 { return false; }
    let payload = g.types.variant_payloads[cases.payloads];
    let fname, has_fn = g.types.fieldNameOf(m, m.projection(n.b).field, true);
    return has_fn && tagOf(g, payload) == wasmty::Tag.record && g.types.findField(payload, fname) >= 0;
}
fn nanScalarOpTargetEnv(g: Generator&, m: const Module&, id: u32, env: const Env&) -> BindingRef, bool {
    let n = m.node(id);
    if n.tag != core::Tag.scalar || n.c != 1 { return BindingRef { 0, 0 }, false; }
    let lowered, ok = lowerInEnv(g, m, m.typeOf(n.a), env);
    if !ok { return BindingRef { 0, 0 }, false; }
    let tag = tagOf(g, lowered);
    if isScalarTag(tag) || tag == wasmty::Tag.tuple { return BindingRef { 0, 0 }, false; }
    let operator, has_op = operatorOf(n.op);
    if !has_op { return BindingRef { 0, 0 }, false; }
    let identity, has_id = g.receiverIdentity(lowered);
    if !has_id { return BindingRef { 0, 0 }, false; }
    return g.dispatchTarget(m, identity, 0, operator);
}
fn nanScalarOpTarget(g: Generator&, f: const Fn&, m: const Module&, id: u32, use_env: bool) -> BindingRef, bool {
    let empty_env = Env {};
    return nanScalarOpTargetEnv(g, m, id, if use_env { f.env } else { empty_env });
}
fn nanObsHas(obs: const u32[128]&, obs_len: i64, b: u32) -> bool {
    for i in 0..obs_len {
        if obs[i] == b { return true; }
    }
    return false;
}
fn nanObsAdd(obs: u32[128]&, obs_len: i64&, b: u32, overflow: bool&) {
    if b == 0 || overflow { return; }
    if nanObsHas(obs, obs_len, b) { return; }
    if obs_len >= 128 { overflow = true; return; }
    obs[obs_len] = b;
    obs_len += 1;
}
fn nanSmallEdgeAdd(src_arr: u32[128]&, dst_arr: u32[128]&, len: i64&, src: u32, dst: u32, overflow: bool&) {
    if src == 0 || dst == 0 || src == dst || overflow { return; }
    if len >= 128 { overflow = true; return; }
    src_arr[len] = src;
    dst_arr[len] = dst;
    len += 1;
}
fn isCalleeFloatExpr(m: const Module&, id: u32, float_tids: const TId[16]&, float_tids_len: i64) -> bool {
    if id == 0 { return false; }
    var tid = m.typeOf(id);
    if tid == types::f32_type || tid == types::f64_type { return true; }
    if tid <= types::never { return false; }
    var n = m.types.node(tid);
    if n.tag == types::Tag.usage { tid = n.a; if tid == types::f32_type || tid == types::f64_type { return true; } if tid <= types::never { return false; } n = m.types.node(tid); }
    let tag = n.tag;
    if tag == types::Tag.floating32 || tag == types::Tag.floating64 { return true; }
    if tag == types::Tag.variable {
        for i in 0..float_tids_len {
            if float_tids[i] == tid { return true; }
        }
    }
    return false;
}
fn nanAssocOpTargetEnv(g: Generator&, m: const Module&, id: u32, env: const Env&) -> BindingRef, bool {
    let n = m.node(id);
    if n.tag != core::Tag.associated { return BindingRef { 0, 0 }, false; }
    let lty, lok = lowerInEnv(g, m, m.typeOf(n.a), env);
    if !lok { return BindingRef { 0, 0 }, false; }
    var rty: Ty = wasmty::never;
    let has_right = n.b != 0;
    if has_right {
        let rt, rok = lowerInEnv(g, m, m.typeOf(n.b), env);
        if !rok { return BindingRef { 0, 0 }, false; }
        rty = rt;
    }
    if n.op != core::Op.none && isScalarTag(tagOf(g, lty)) && (!has_right || isScalarTag(tagOf(g, rty))) {
        return BindingRef { 0, 0 }, false;
    }
    let target, has_target, _ = operatorTarget(g, m, n, lty, rty, has_right);
    return target, has_target;
}
fn followNanAlias(g: const Generator&, start: BindingRef) -> BindingRef {
    var cur = start;
    for step in 0..8 {
        if !g.hasUnit(cur.unit) { return cur; }
        let tm .= g.units[cur.unit - 1];
        var value = tm.binding(cur.binding).initializer;
        let body .= tm.body(cur.binding);
        if body {
            if body.is_function { return cur; }
            value = body.root;
        }
        let inner = scratchReturned(tm, unwrapSingleBody(tm, value));
        if inner == 0 || tm.node(inner).tag != core::Tag.reference { return cur; }
        let next = g.resolve(tm, tm.reference(inner));
        if next == cur { return cur; }
        cur = next;
    }
    return cur;
}
recursive fn collectPatternBinds(m: const Module&, pat_id: u32, out: u32[16]&, len: i64&, depth: i64) -> bool {
    if pat_id == 0 || depth > 6 { return false; }
    let pat = m.pattern(pat_id);
    match pat.tag {
        wildcard => { return true; },
        bind => {
            if pat.a == 0 { return true; }
            if len >= 16 { return false; }
            out[len] = pat.a;
            len += 1;
            return true;
        },
        product => {
            for ch in m.patternChildren(pat_id) {
                if !collectPatternBinds(m, ch, out, len, depth + 1) { return false; }
            }
            return true;
        },
        record_payload => {
            if pat.b == 0 { return true; }
            return collectPatternBinds(m, pat.b, out, len, depth + 1);
        },
        constructor => {
            if pat.b == 0 { return true; }
            return collectPatternBinds(m, pat.b, out, len, depth + 1);
        },
        _ => { return false; },
    }
}
var nan_active: u64[16] = [0; 16];
var nan_active_len: i64 = 0;

recursive fn scanCalleeNanUses(
    g: Generator&,
    m: const Module&,
    id: u32,
    safe_ref: bool,
    dest_bind: u32,
    root_id: u32,
    block_id: u32,
    block_safe: bool,
    block_dest: u32,
    float_tids: const TId[16]&,
    float_tids_len: i64,
    obs: u32[128]&,
    obs_len: i64&,
    edge_src: u32[128]&,
    edge_dst: u32[128]&,
    edge_len: i64&,
    overflow: bool&,
    left: i64&,
    depth: i64,
    min_cycle: i64&,
    hit_limit: bool&,
) {
    if id == 0 || overflow { return; }
    if left <= 0 { overflow = true; return; }
    left -= 1;
    let n = m.node(id);
    match n.tag {
        constant, panic => {},
        reference => {
            let b = localRef(m, id);
            if b != 0 && !safe_ref {
                if dest_bind != 0 {
                    nanSmallEdgeAdd(edge_src, edge_dst, edge_len, b, dest_bind, overflow);
                } else {
                    nanObsAdd(obs, obs_len, b, overflow);
                }
            }
        },
        scalar => {
            let is_f = isCalleeFloatExpr(m, n.a, float_tids, float_tids_len);
            let is_v = isF32x4CoreExpr(m, n.a) || isF64x2CoreExpr(m, n.a);
            if (is_f || is_v) && (n.op == core::Op.neg || n.op == core::Op.abs) {
                scanCalleeNanUses(g, m, n.a, safe_ref, dest_bind, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
                return;
            }
            let consumer = (is_f && isCanonicalF32Consumer(n.op)) || (is_v && (isCanonicalF32Consumer(n.op) || canonicalV128Producer(n.op)));
            if consumer {
                scanCalleeNanUses(g, m, n.a, true, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
                if n.b != 0 { scanCalleeNanUses(g, m, n.b, true, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit); }
                return;
            }
            if n.c == 1 {
                let empty_env = Env {};
                let op_t, has_op_t = nanScalarOpTargetEnv(g, m, id, empty_env);
                if has_op_t {
                    let arity: i64 = if n.b != 0 { 2 } else { 1 };
                    var fmask: u32 = 0;
                    if isCalleeFloatExpr(m, n.a, float_tids, float_tids_len) { fmask |= 1; }
                    if n.b != 0 && isCalleeFloatExpr(m, n.b, float_tids, float_tids_len) { fmask |= 2; }
                    let always_m, ret_safe_m = calleeNanParamSummaryRec(g, op_t, arity, fmask, depth + 1, min_cycle, hit_limit);
                    let a_safe = (always_m & 1) != 0 || (safe_ref && (ret_safe_m & 1) != 0);
                    let a_dest: u32 = if !a_safe && (ret_safe_m & 1) != 0 { dest_bind } else { 0 };
                    scanCalleeNanUses(g, m, n.a, a_safe, a_dest, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
                    if n.b != 0 {
                        let b_safe = (always_m & 2) != 0 || (safe_ref && (ret_safe_m & 2) != 0);
                        let b_dest: u32 = if !b_safe && (ret_safe_m & 2) != 0 { dest_bind } else { 0 };
                        scanCalleeNanUses(g, m, n.b, b_safe, b_dest, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
                    }
                    return;
                }
            }
            scanCalleeNanUses(g, m, n.a, false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            if n.b != 0 { scanCalleeNanUses(g, m, n.b, false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit); }
        },
        associated => {
            let is_f = isCalleeFloatExpr(m, n.a, float_tids, float_tids_len);
            if is_f && (n.op == core::Op.neg || n.op == core::Op.abs) {
                scanCalleeNanUses(g, m, n.a, safe_ref, dest_bind, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
                return;
            }
            let consumer = n.op != core::Op.none && is_f && isCanonicalF32Consumer(n.op);
            if consumer {
                scanCalleeNanUses(g, m, n.a, true, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
                if n.b != 0 { scanCalleeNanUses(g, m, n.b, true, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit); }
                return;
            }
            {
                let empty_env = Env {};
                let op_t, has_op_t = nanAssocOpTargetEnv(g, m, id, empty_env);
                if has_op_t {
                    let arity: i64 = if n.b != 0 { 2 } else { 1 };
                    var fmask: u32 = 0;
                    if is_f { fmask |= 1; }
                    if n.b != 0 && isCalleeFloatExpr(m, n.b, float_tids, float_tids_len) { fmask |= 2; }
                    let always_m, ret_safe_m = calleeNanParamSummaryRec(g, op_t, arity, fmask, depth + 1, min_cycle, hit_limit);
                    let a_safe = (always_m & 1) != 0 || (safe_ref && (ret_safe_m & 1) != 0);
                    let a_dest: u32 = if !a_safe && (ret_safe_m & 1) != 0 { dest_bind } else { 0 };
                    scanCalleeNanUses(g, m, n.a, a_safe, a_dest, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
                    if n.b != 0 {
                        let b_safe = (always_m & 2) != 0 || (safe_ref && (ret_safe_m & 2) != 0);
                        let b_dest: u32 = if !b_safe && (ret_safe_m & 2) != 0 { dest_bind } else { 0 };
                        scanCalleeNanUses(g, m, n.b, b_safe, b_dest, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
                    }
                    return;
                }
            }
            scanCalleeNanUses(g, m, n.a, false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            if n.b != 0 { scanCalleeNanUses(g, m, n.b, false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit); }
        },
        bind => {
            if n.c >= 2 {
                nanObsAdd(obs, obs_len, n.a, overflow);
                scanCalleeNanUses(g, m, n.b, false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            } else {
                scanCalleeNanUses(g, m, n.b, false, n.a, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            }
        },
        suite, use_batch => {
            let ch = m.children(id);
            for child, ci in ch {
                if overflow { return; }
                let is_last = ci + 1 == ch.len;
                scanCalleeNanUses(g, m, child, if is_last { safe_ref } else { false }, if is_last { dest_bind } else { 0 }, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            }
        },
        block_ => {
            let ch = m.children(id);
            let nb = if n.c == 0 { id } else { 0 };
            for child, ci in ch {
                if overflow { return; }
                let is_last = ci + 1 == ch.len && n.c == 0;
                scanCalleeNanUses(g, m, child, if is_last { safe_ref } else { false }, if is_last { dest_bind } else { 0 }, root_id, nb, safe_ref, dest_bind, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            }
        },
        return_ => {
            if n.c == 0 && (n.b == root_id || n.b == 0) {
                scanCalleeNanUses(g, m, n.a, false, 0xfffffffe, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            } else if n.c == 0 && block_id != 0 && n.b == block_id {
                scanCalleeNanUses(g, m, n.a, block_safe, block_dest, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            } else {
                scanCalleeNanUses(g, m, n.a, false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            }
        },
        if_stmt, if_value => {
            scanCalleeNanUses(g, m, n.a, false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            let is_val = n.tag == core::Tag.if_value;
            scanCalleeNanUses(g, m, n.b, if is_val { safe_ref } else { false }, if is_val { dest_bind } else { 0 }, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            scanCalleeNanUses(g, m, n.c, if is_val { safe_ref } else { false }, if is_val { dest_bind } else { 0 }, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            for merge in m.branchMerges(id) {
                nanSmallEdgeAdd(edge_src, edge_dst, edge_len, merge.then_binding, merge.result, overflow);
                nanSmallEdgeAdd(edge_src, edge_dst, edge_len, merge.else_binding, merge.result, overflow);
            }
        },
        match_ => {
            for inp in m.matchInputs(id) {
                if overflow { return; }
                scanCalleeNanUses(g, m, inp, false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            }
            for arm in m.matchArms(id) {
                if overflow { return; }
                scanCalleeNanUses(g, m, arm.guard_, false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
                scanCalleeNanUses(g, m, arm.body, safe_ref, dest_bind, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            }
            for merge in m.branchMerges(id) {
                nanSmallEdgeAdd(edge_src, edge_dst, edge_len, merge.then_binding, merge.result, overflow);
                nanSmallEdgeAdd(edge_src, edge_dst, edge_len, merge.else_binding, merge.result, overflow);
            }
        },
        pattern_bind => {
            let src_b = localRef(m, n.b);
            if n.c == 0 && src_b != 0 {
                var pbs: u32[16] = [0; 16];
                var plen: i64 = 0;
                if collectPatternBinds(m, n.a, pbs, plen, 0) {
                    for pi in 0..plen { nanSmallEdgeAdd(edge_src, edge_dst, edge_len, src_b, pbs[pi], overflow); }
                    return;
                }
            }
            scanCalleeNanUses(g, m, n.b, false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            scanCalleeNanUses(g, m, n.c, false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
        },
        product, record => {
            for child in m.children(id) {
                if overflow { return; }
                scanCalleeNanUses(g, m, child, safe_ref, dest_bind, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            }
        },
        construct => {
            scanCalleeNanUses(g, m, n.b, safe_ref, dest_bind, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
        },
        project => {
            let empty_env = Env {};
            if isPhysicalNanProjectionEnv(g, m, id, empty_env) {
                scanCalleeNanUses(g, m, n.a, safe_ref, dest_bind, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
                return;
            }
            let is_f = isCalleeFloatExpr(m, n.a, float_tids, float_tids_len);
            if is_f {
                let sp = m.fieldSpelling(m.projection(n.b).field);
                if sp.present {
                    if sp.value == "abs" || sp.value == "neg" {
                        scanCalleeNanUses(g, m, n.a, safe_ref, dest_bind, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
                        return;
                    }
                    if sp.value == "sqrt" || sp.value == "floor" || sp.value == "ceil" || sp.value == "trunc" {
                        scanCalleeNanUses(g, m, n.a, true, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
                        return;
                    }
                }
            }
            {
                let lowered, ok = lowerInEnv(g, m, m.typeOf(n.a), empty_env);
                if ok {
                    let identity, has_id = g.receiverIdentity(lowered);
                    if has_id {
                        let target, has_t = g.dispatchTarget(m, identity, m.projection(n.b).field, types::Operator.none);
                        if has_t {
                            let fmask: u32 = if is_f { 1 } else { 0 };
                            let always_m, ret_safe_m = calleeNanParamSummaryRec(g, target, 1, fmask, depth + 1, min_cycle, hit_limit);
                            let p_safe = (always_m & 1) != 0 || (safe_ref && (ret_safe_m & 1) != 0);
                            let p_dest: u32 = if !p_safe && (ret_safe_m & 1) != 0 { dest_bind } else { 0 };
                            scanCalleeNanUses(g, m, n.a, p_safe, p_dest, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
                            return;
                        }
                    }
                }
            }
            scanCalleeNanUses(g, m, n.a, false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
        },
        call => {
            let info = m.call(id);
            let args = info.arguments;
            var always_m: u32 = 0;
            var ret_safe_m: u32 = 0;
            if args.len >= 1 && args.len <= 16 {
                var fmask: u32 = 0;
                for arg, ai in args {
                    if isCalleeFloatExpr(m, arg, float_tids, float_tids_len) { fmask |= ((1 as u32) << (ai as u32)); }
                }
                let raw_target = g.resolve(m, info.target);
                let resolved = followNanAlias(g, raw_target);
                var is_prim = false;
                if g.hasUnit(resolved.unit) {
                    let rtm .= g.units[resolved.unit - 1];
                    let palias, has_palias = primitiveAlias(rtm, resolved.binding);
                    if has_palias {
                        is_prim = true;
                        let pinfo = rtm.primitive(palias);
                        if pinfo.kind == core::PrimitiveKind.scalar && (pinfo.arity as i64) == args.len {
                            if isCanonicalF32Consumer(pinfo.op) && (fmask & 1) != 0 {
                                let all_bits: u32 = ((1 as u32) << (args.len as u32)) - 1;
                                always_m = all_bits;
                                ret_safe_m = all_bits;
                            } else if (pinfo.op == core::Op.neg || pinfo.op == core::Op.abs) && (fmask & 1) != 0 {
                                ret_safe_m = 1;
                            }
                        }
                    }
                }
                if !is_prim {
                    always_m, ret_safe_m = calleeNanParamSummaryRec(g, resolved, args.len, fmask, depth + 1, min_cycle, hit_limit);
                }
            }
            for arg, ai in args {
                if overflow { return; }
                let is_alw = ai < 16 && ((always_m >> (ai as u32)) & 1) != 0;
                let is_ret = ai < 16 && ((ret_safe_m >> (ai as u32)) & 1) != 0;
                let a_safe = is_alw || (safe_ref && is_ret);
                let a_dest: u32 = if !a_safe && is_ret { dest_bind } else { 0 };
                scanCalleeNanUses(g, m, arg, a_safe, a_dest, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            }
        },
        logical => {
            scanCalleeNanUses(g, m, n.a, false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            scanCalleeNanUses(g, m, n.b, false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
        },
        apply => {
            var cargs: u32[8] = [0; 8];
            var clen: i64 = 0;
            var cur = id;
            while m.node(cur).tag == core::Tag.apply && clen < 8 {
                cargs[clen] = m.node(cur).b;
                clen += 1;
                cur = m.node(cur).a;
            }
            let hn = m.node(cur);
            if hn.tag == core::Tag.reference && localRef(m, cur) == 0 && clen > 0 {
                var fmask: u32 = 0;
                for step in 0..clen {
                    if isCalleeFloatExpr(m, cargs[clen - 1 - step], float_tids, float_tids_len) { fmask |= ((1 as u32) << (step as u32)); }
                }
                let raw_t = g.resolve(m, m.reference(cur));
                let resolved = followNanAlias(g, raw_t);
                var always_m: u32 = 0;
                var ret_safe_m: u32 = 0;
                var is_prim = false;
                if g.hasUnit(resolved.unit) {
                    let rtm .= g.units[resolved.unit - 1];
                    let palias, has_palias = primitiveAlias(rtm, resolved.binding);
                    if has_palias {
                        is_prim = true;
                        let pinfo = rtm.primitive(palias);
                        if pinfo.kind == core::PrimitiveKind.scalar && (pinfo.arity as i64) == clen {
                            if isCanonicalF32Consumer(pinfo.op) && (fmask & 1) != 0 {
                                let all_bits: u32 = ((1 as u32) << (clen as u32)) - 1;
                                always_m = all_bits;
                                ret_safe_m = all_bits;
                            } else if (pinfo.op == core::Op.neg || pinfo.op == core::Op.abs) && (fmask & 1) != 0 {
                                ret_safe_m = 1;
                            }
                        }
                    }
                }
                if !is_prim {
                    always_m, ret_safe_m = calleeNanParamSummaryRec(g, resolved, clen, fmask, depth + 1, min_cycle, hit_limit);
                }
                for step in 0..clen {
                    if overflow { return; }
                    let arg = cargs[clen - 1 - step];
                    let is_alw = ((always_m >> (step as u32)) & 1) != 0;
                    let is_ret = ((ret_safe_m >> (step as u32)) & 1) != 0;
                    let a_safe = is_alw || (safe_ref && is_ret);
                    let a_dest: u32 = if !a_safe && is_ret { dest_bind } else { 0 };
                    scanCalleeNanUses(g, m, arg, a_safe, a_dest, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
                }
                return;
            }
            if hn.tag == core::Tag.project && clen > 0 {
                let empty_env = Env {};
                let lowered, ok = lowerInEnv(g, m, m.typeOf(hn.a), empty_env);
                if ok {
                    let identity, has_id = g.receiverIdentity(lowered);
                    if has_id {
                        let target, has_t = g.dispatchTarget(m, identity, m.projection(hn.b).field, types::Operator.none);
                        if has_t {
                            var fmask: u32 = 0;
                            if isCalleeFloatExpr(m, hn.a, float_tids, float_tids_len) { fmask |= 1; }
                            for step in 0..clen {
                                if isCalleeFloatExpr(m, cargs[clen - 1 - step], float_tids, float_tids_len) { fmask |= ((1 as u32) << ((1 + step) as u32)); }
                            }
                            let always_m, ret_safe_m = calleeNanParamSummaryRec(g, target, 1 + clen, fmask, depth + 1, min_cycle, hit_limit);
                            let r_safe = (always_m & 1) != 0 || (safe_ref && (ret_safe_m & 1) != 0);
                            let r_dest: u32 = if !r_safe && (ret_safe_m & 1) != 0 { dest_bind } else { 0 };
                            scanCalleeNanUses(g, m, hn.a, r_safe, r_dest, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
                            for step in 0..clen {
                                if overflow { return; }
                                let arg = cargs[clen - 1 - step];
                                let bit = (1 + step) as u32;
                                let is_alw = ((always_m >> bit) & 1) != 0;
                                let is_ret = ((ret_safe_m >> bit) & 1) != 0;
                                let a_safe = is_alw || (safe_ref && is_ret);
                                let a_dest: u32 = if !a_safe && is_ret { dest_bind } else { 0 };
                                scanCalleeNanUses(g, m, arg, a_safe, a_dest, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
                            }
                            return;
                        }
                    }
                }
            }
            scanCalleeNanUses(g, m, cur, false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            for step in 0..clen {
                if overflow { return; }
                scanCalleeNanUses(g, m, cargs[clen - 1 - step], false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            }
        },
        closure => {
            for cap in m.closureCaptures(id) { nanObsAdd(obs, obs_len, cap, overflow); }
        },
        constructor_function, primitive_function, type_constructor, operation_value, effect_provider, state_provider, effect_reflection, contract_method, staging, comptime_meta => {},
        type_same => {
            scanCalleeNanUses(g, m, n.a, false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
            scanCalleeNanUses(g, m, n.b, false, 0, root_id, block_id, block_safe, block_dest, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, left, depth, min_cycle, hit_limit);
        },
        _ => { overflow = true; },
    }
}
// A return bound depends on actual argument magnitudes. Evaluate only
// small, pure, single-result bodies with a fresh binding environment.
// Do not cache these facts in the payload-observation mask cache.
recursive fn calleeRangeF32(g: Generator&, m: const Module&, id: u32, facts: const F32Fact[:], budget: i64&, depth: i64) -> F32Range {
    let ci = m.call(id);
    if ci.arguments.len > 8 || depth >= 12 { return F32Range {}; }
    let target = recordAliasChain(g, g.resolve(m, ci.target));
    if !g.hasUnit(target.unit) { return F32Range {}; }
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    // The original binding can still have open effect variables. Check
    // each applied arrow of the finalized scheme, as for direct calls.
    if !body || !body.is_function || body.runtime || body.exported ||
        !coreCallTypeIsPure(tm, body.scheme.root, ci.arguments.len) { return F32Range {}; }
    let params = tm.bodyParameters(body);
    if params.len != ci.arguments.len { return F32Range {}; }
    var check: i64 = 64;
    if returnsEarlyOrRegion(tm, body.root, true, check) { return F32Range {}; }
    g.recordInlined(target.unit, target.binding);
    var locals: F32Fact[16] = [F32Fact {}; 16];
    var count: i64 = 0;
    for arg, at in ci.arguments {
        let r = exprRangeF32(g, m, arg, facts, budget, depth + 1);
        if r.ordered {
            locals[count] = F32Fact { params[at].binding, r, false };
            count += 1;
        }
    }
    var result = forwardingRoot(tm, body.root);
    if result == 0 { return F32Range {}; }
    let root = tm.node(result);
    if root.tag == core::Tag.suite || root.tag == core::Tag.block_ {
        let items = tm.children(result);
        if items.len == 0 || count + items.len > locals.len + 1 { return F32Range {}; }
        for item, at in items {
            if at + 1 == items.len { result = forwardingRoot(tm, item); break; }
            let n = tm.node(item);
            if n.tag != core::Tag.bind || n.c != 0 { return F32Range {}; }
            let r = exprRangeF32(g, tm, n.b, locals[..count], budget, depth + 1);
            locals[count] = F32Fact { n.a, r, false };
            count += 1;
        }
    }
    return exprRangeF32(g, tm, result, locals[..count], budget, depth + 1);
}
recursive fn calleeNanParamSummaryRec(g: Generator&, target: BindingRef, arity: i64, float_arg_mask: u32, depth: i64, min_cycle: i64&, hit_limit: bool&) -> u32, u32 {
    if arity <= 0 || arity > 16 || !g.hasUnit(target.unit) { return 0, 0; }
    let resolved = followNanAlias(g, target);
    if !g.hasUnit(resolved.unit) { return 0, 0; }
    let rtm .= g.units[resolved.unit - 1];
    let palias, has_palias = primitiveAlias(rtm, resolved.binding);
    if has_palias {
        let pinfo = rtm.primitive(palias);
        if pinfo.kind == core::PrimitiveKind.scalar && (pinfo.arity as i64) == arity {
            if isCanonicalF32Consumer(pinfo.op) && (float_arg_mask & 1) != 0 {
                let all_bits: u32 = ((1 as u32) << (arity as u32)) - 1;
                return all_bits, all_bits;
            }
            if (pinfo.op == core::Op.neg || pinfo.op == core::Op.abs) && (float_arg_mask & 1) != 0 {
                return 0, 1;
            }
        }
        return 0, 0;
    }
    let can_key = arity <= 15 && resolved.binding < 0x100000;
    let cache_key: u64 = ((resolved.unit as u64) << 44) | (((resolved.binding as u64) & 0xfffff) << 24) | (((arity as u64) & 0xf) << 16) | ((float_arg_mask as u64) & 0xffff);
    if can_key {
        let cached_val, hit_cache = emit::nan_param_cache.get(cache_key);
        if hit_cache {
            return (cached_val >> 1) & 0x7fff, (cached_val >> 16) & 0x7fff;
        }
        for ai in 0..nan_active_len {
            if nan_active[ai] == cache_key {
                if ai < min_cycle { min_cycle = ai; }
                return 0, 0;
            }
        }
    }
    if depth >= 6 || nan_active_len >= 16 {
        hit_limit = true;
        return 0, 0;
    }
    let body .= rtm.body(resolved.binding);
    if body && body.exported {
        if can_key { emit::nan_param_cache.put(cache_key, 1); }
        return 0, 0;
    }
    let pushed_slot = nan_active_len;
    if can_key {
        nan_active[nan_active_len] = cache_key;
        nan_active_len += 1;
    }
    var sub_cycle: i64 = 99;
    var sub_limit = false;
    var out_am: u32 = 0;
    var out_rm: u32 = 0;
    // Const partial application (e.g. `const saturate = clamp 0.0 1.0`).
    if !body || !body.is_function {
        let raw_val = if body { body.root } else { rtm.binding(resolved.binding).initializer };
        let inner = scratchReturned(rtm, unwrapSingleBody(rtm, raw_val));
        if inner != 0 && rtm.node(inner).tag == core::Tag.call {
            let ci = rtm.call(inner);
            let pre_n = ci.arguments.len;
            if pre_n >= 1 && pre_n + arity <= 16 {
                var full_fmask: u32 = (float_arg_mask << (pre_n as u32)) & 0xffff;
                for pa, pi in ci.arguments {
                    let pt = rtm.typeOf(pa);
                    if pt == types::f32_type || pt == types::f64_type {
                        full_fmask |= ((1 as u32) << (pi as u32));
                    } else if pt > types::never {
                        var pn = rtm.types.node(pt);
                        if pn.tag == types::Tag.usage {
                            if pn.a == types::f32_type || pn.a == types::f64_type { full_fmask |= ((1 as u32) << (pi as u32)); continue; }
                            if pn.a <= types::never { continue; }
                            pn = rtm.types.node(pn.a);
                        }
                        if pn.tag == types::Tag.floating32 || pn.tag == types::Tag.floating64 {
                            full_fmask |= ((1 as u32) << (pi as u32));
                        }
                    }
                }
                let am, rm = calleeNanParamSummaryRec(g, g.resolve(rtm, ci.target), pre_n + arity, full_fmask, depth + 1, sub_cycle, sub_limit);
                out_am = am >> (pre_n as u32);
                out_rm = rm >> (pre_n as u32);
            }
        } else if inner != 0 && rtm.node(inner).tag == core::Tag.apply {
            var pargs: u32[8] = [0; 8];
            var pre_n: i64 = 0;
            var cur_a = inner;
            while rtm.node(cur_a).tag == core::Tag.apply && pre_n < 8 {
                pargs[pre_n] = rtm.node(cur_a).b;
                pre_n += 1;
                cur_a = rtm.node(cur_a).a;
            }
            if pre_n >= 1 && pre_n + arity <= 16 && rtm.node(cur_a).tag == core::Tag.reference && localRef(rtm, cur_a) == 0 {
                var full_fmask: u32 = (float_arg_mask << (pre_n as u32)) & 0xffff;
                for step in 0..pre_n {
                    let pa = pargs[pre_n - 1 - step];
                    let pt = rtm.typeOf(pa);
                    if pt == types::f32_type || pt == types::f64_type {
                        full_fmask |= ((1 as u32) << (step as u32));
                    } else if pt > types::never {
                        var pn = rtm.types.node(pt);
                        if pn.tag == types::Tag.usage {
                            if pn.a == types::f32_type || pn.a == types::f64_type { full_fmask |= ((1 as u32) << (step as u32)); continue; }
                            if pn.a <= types::never { continue; }
                            pn = rtm.types.node(pn.a);
                        }
                        if pn.tag == types::Tag.floating32 || pn.tag == types::Tag.floating64 {
                            full_fmask |= ((1 as u32) << (step as u32));
                        }
                    }
                }
                let am, rm = calleeNanParamSummaryRec(g, g.resolve(rtm, rtm.reference(cur_a)), pre_n + arity, full_fmask, depth + 1, sub_cycle, sub_limit);
                out_am = am >> (pre_n as u32);
                out_rm = rm >> (pre_n as u32);
            }
        }
    } else {
        let params = rtm.bodyParameters(body);
        if params.len == arity {
            var float_tids: TId[16] = [0; 16];
            var float_tids_len: i64 = 0;
            for p, pi in params {
                if ((float_arg_mask >> (pi as u32)) & 1) != 0 {
                    let pty = rtm.binding(p.binding).ty;
                    if pty > types::never && rtm.types.node(pty).tag == types::Tag.variable {
                        var seen = false;
                        for fi in 0..float_tids_len { if float_tids[fi] == pty { seen = true; break; } }
                        if !seen { float_tids[float_tids_len] = pty; float_tids_len += 1; }
                    }
                }
            }
            var obs: u32[128] = [0; 128];
            var obs_len: i64 = 0;
            var edge_src: u32[128] = [0; 128];
            var edge_dst: u32[128] = [0; 128];
            var edge_len: i64 = 0;
            var overflow = false;
            var budget: i64 = 256;
            scanCalleeNanUses(g, rtm, body.root, false, 0xfffffffe, body.root, 0, false, 0, float_tids, float_tids_len, obs, obs_len, edge_src, edge_dst, edge_len, overflow, budget, depth, sub_cycle, sub_limit);
            if !overflow {
                // Pass 1: return value IS NaN-observed -> compute safe_always_mask.
                var obs1: u32[128] = obs;
                var obs1_len = obs_len;
                nanObsAdd(obs1, obs1_len, 0xfffffffe, overflow);
                var changed = !overflow;
                var pass: i64 = 0;
                while changed && pass < 16 {
                    changed = false;
                    pass += 1;
                    for ei in 0..edge_len {
                        if nanObsHas(obs1, obs1_len, edge_dst[ei]) && !nanObsHas(obs1, obs1_len, edge_src[ei]) {
                            nanObsAdd(obs1, obs1_len, edge_src[ei], overflow);
                            if overflow { break; }
                            changed = true;
                        }
                    }
                    if overflow { break; }
                }
                if !overflow && !changed {
                    // Pass 2: return value is NOT NaN-observed -> compute safe_if_ret_safe_mask.
                    var obs2: u32[128] = obs;
                    var obs2_len = obs_len;
                    changed = true;
                    pass = 0;
                    while changed && pass < 16 {
                        changed = false;
                        pass += 1;
                        for ei in 0..edge_len {
                            if nanObsHas(obs2, obs2_len, edge_dst[ei]) && !nanObsHas(obs2, obs2_len, edge_src[ei]) {
                                nanObsAdd(obs2, obs2_len, edge_src[ei], overflow);
                                if overflow { break; }
                                changed = true;
                            }
                        }
                        if overflow { break; }
                    }
                    if !overflow && !changed {
                        for p, pi in params {
                            if !nanObsHas(obs1, obs1_len, p.binding) { out_am |= ((1 as u32) << (pi as u32)); }
                            if !nanObsHas(obs2, obs2_len, p.binding) { out_rm |= ((1 as u32) << (pi as u32)); }
                        }
                    }
                }
            }
        }
    }
    if can_key {
        nan_active_len = pushed_slot;
        if depth == 0 || (!sub_limit && sub_cycle >= pushed_slot) {
            let packed: u32 = 1 | ((out_am & 0x7fff) << 1) | ((out_rm & 0x7fff) << 16);
            emit::nan_param_cache.put(cache_key, packed);
        }
    }
    if sub_cycle < min_cycle { min_cycle = sub_cycle; }
    if sub_limit { hit_limit = true; }
    return out_am, out_rm;
}
fn calleeNanParamSummary(g: Generator&, target: BindingRef, arity: i64, float_arg_mask: u32, depth: i64) -> u32, u32 {
    var min_cycle: i64 = 99;
    var hit_limit = false;
    return calleeNanParamSummaryRec(g, target, arity, float_arg_mask, depth, min_cycle, hit_limit);
}
fn nanProjectReceiverMasks(g: Generator&, f: const Fn&, m: const Module&, id: u32, use_env: bool) -> u32, u32 {
    let n = m.node(id);
    if n.tag != core::Tag.project { return 0, 0; }
    let empty_env = Env {};
    if isPhysicalNanProjectionEnv(g, m, id, if use_env { f.env } else { empty_env }) { return 0, 1; }
    let rty_id = m.typeOf(n.a);
    let is_f = if use_env { isFloatCoreExpr(g, f, m, n.a) } else {
        rty_id == types::f32_type || rty_id == types::f64_type ||
            (rty_id > types::never && (m.types.node(rty_id).tag == types::Tag.floating32 || m.types.node(rty_id).tag == types::Tag.floating64))
    };
    if is_f {
        let sp = m.fieldSpelling(m.projection(n.b).field);
        if sp.present {
            if sp.value == "abs" || sp.value == "neg" { return 0, 1; }
            if sp.value == "sqrt" || sp.value == "floor" || sp.value == "ceil" || sp.value == "trunc" { return 1, 1; }
            if sp.value == "to_bits" { return 0, 0; }
        }
    }
    let lowered, ok = if use_env { lowerInEnv(g, m, rty_id, f.env) } else { lowerInEnv(g, m, rty_id, Env {}) };
    if !ok { return 0, 0; }
    let identity, has_id = g.receiverIdentity(lowered);
    if !has_id { return 0, 0; }
    let target, has_t = g.dispatchTarget(m, identity, m.projection(n.b).field, types::Operator.none);
    if !has_t { return 0, 0; }
    let fmask: u32 = if is_f { 1 } else { 0 };
    return calleeNanParamSummary(g, target, 1, fmask, 0);
}
fn addNanEdge(src_arr: u32[2048]&, dst_arr: u32[2048]&, len: i64&, src: u32, dst: u32) -> bool {
    if src == 0 || dst == 0 || src == dst { return true; }
    if len >= 2048 { return false; }
    src_arr[len] = src;
    dst_arr[len] = dst;
    len += 1;
    return true;
}
recursive fn scanNanUses(
    g: Generator&,
    f: Fn&,
    m: const Module&,
    id: u32,
    safe_ref: bool,
    dest_bind: u32,
    root_id: u32,
    block_id: u32,
    block_safe: bool,
    block_dest: u32,
    edge_src: u32[2048]&,
    edge_dst: u32[2048]&,
    edge_len: i64&,
    overflow: bool&,
    left: i64&,
) {
    if id == 0 || overflow { return; }
    if left <= 0 { overflow = true; return; }
    left -= 1;
    let n = m.node(id);
    match n.tag {
        constant, panic => {},
        reference => {
            let b = localRef(m, id);
            if b != 0 && !safe_ref {
                if dest_bind != 0 {
                    if !addNanEdge(edge_src, edge_dst, edge_len, b, dest_bind) { overflow = true; }
                } else {
                    markNanObserved(g, f, b);
                }
            }
        },
        scalar => {
            let is_f = isFloatCoreExpr(g, f, m, n.a);
            let is_v = isF32x4CoreExpr(m, n.a) || isF64x2CoreExpr(m, n.a);
            if (is_f || is_v) && (n.op == core::Op.neg || n.op == core::Op.abs) {
                scanNanUses(g, f, m, n.a, safe_ref, dest_bind, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                return;
            }
            let consumer = (is_f && isCanonicalF32Consumer(n.op)) || (is_v && (isCanonicalF32Consumer(n.op) || canonicalV128Producer(n.op)));
            if consumer {
                scanNanUses(g, f, m, n.a, true, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                if n.b != 0 { scanNanUses(g, f, m, n.b, true, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left); }
                return;
            }
            if n.c == 1 {
                let op_t, has_op_t = nanScalarOpTarget(g, f, m, id, true);
                if has_op_t {
                    let arity: i64 = if n.b != 0 { 2 } else { 1 };
                    var fmask: u32 = 0;
                    if is_f { fmask |= 1; }
                    if n.b != 0 && isFloatCoreExpr(g, f, m, n.b) { fmask |= 2; }
                    let always_m, ret_safe_m = calleeNanParamSummary(g, op_t, arity, fmask, 0);
                    let a_safe = (always_m & 1) != 0 || (safe_ref && (ret_safe_m & 1) != 0);
                    let a_dest: u32 = if !a_safe && (ret_safe_m & 1) != 0 { dest_bind } else { 0 };
                    scanNanUses(g, f, m, n.a, a_safe, a_dest, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                    if n.b != 0 {
                        let b_safe = (always_m & 2) != 0 || (safe_ref && (ret_safe_m & 2) != 0);
                        let b_dest: u32 = if !b_safe && (ret_safe_m & 2) != 0 { dest_bind } else { 0 };
                        scanNanUses(g, f, m, n.b, b_safe, b_dest, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                    }
                    return;
                }
            }
            scanNanUses(g, f, m, n.a, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            if n.b != 0 { scanNanUses(g, f, m, n.b, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left); }
        },
        bind => {
            if n.c >= 2 {
                markNanObserved(g, f, n.a);
                scanNanUses(g, f, m, n.b, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            } else {
                scanNanUses(g, f, m, n.b, false, n.a, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            }
        },
        suite, use_batch => {
            let ch = m.children(id);
            for child, ci in ch {
                let is_last = ci + 1 == ch.len;
                scanNanUses(g, f, m, child, if is_last { safe_ref } else { false }, if is_last { dest_bind } else { 0 }, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            }
        },
        block_ => {
            let ch = m.children(id);
            let nb = if n.c == 0 { id } else { 0 };
            for child, ci in ch {
                let is_last = ci + 1 == ch.len && n.c == 0;
                scanNanUses(g, f, m, child, if is_last { safe_ref } else { false }, if is_last { dest_bind } else { 0 }, root_id, nb, safe_ref, dest_bind, edge_src, edge_dst, edge_len, overflow, left);
            }
        },
        if_stmt, if_value => {
            scanNanUses(g, f, m, n.a, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            let is_val = n.tag == core::Tag.if_value;
            scanNanUses(g, f, m, n.b, if is_val { safe_ref } else { false }, if is_val { dest_bind } else { 0 }, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            scanNanUses(g, f, m, n.c, if is_val { safe_ref } else { false }, if is_val { dest_bind } else { 0 }, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            for merge in m.branchMerges(id) {
                if !addNanEdge(edge_src, edge_dst, edge_len, merge.then_binding, merge.result) { overflow = true; }
                if !addNanEdge(edge_src, edge_dst, edge_len, merge.else_binding, merge.result) { overflow = true; }
            }
        },
        match_ => {
            for inp in m.matchInputs(id) {
                scanNanUses(g, f, m, inp, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            }
            for arm in m.matchArms(id) {
                scanNanUses(g, f, m, arm.guard_, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                scanNanUses(g, f, m, arm.body, safe_ref, dest_bind, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            }
            for merge in m.branchMerges(id) {
                if !addNanEdge(edge_src, edge_dst, edge_len, merge.then_binding, merge.result) { overflow = true; }
                if !addNanEdge(edge_src, edge_dst, edge_len, merge.else_binding, merge.result) { overflow = true; }
            }
        },
        pattern_bind => {
            let src_b = localRef(m, n.b);
            if n.c == 0 && src_b != 0 {
                var pbs: u32[16] = [0; 16];
                var plen: i64 = 0;
                if collectPatternBinds(m, n.a, pbs, plen, 0) {
                    for pi in 0..plen {
                        if !addNanEdge(edge_src, edge_dst, edge_len, src_b, pbs[pi]) { overflow = true; }
                    }
                    return;
                }
            }
            if n.c == 0 && m.pattern(n.a).tag == core::PatternTag.product && m.node(n.b).tag == core::Tag.product {
                let pchs = m.patternChildren(n.a);
                let vchs = m.children(n.b);
                if pchs.len == vchs.len {
                    for pci in 0..pchs.len {
                        let cp = m.pattern(pchs[pci]);
                        if cp.tag == core::PatternTag.bind {
                            scanNanUses(g, f, m, vchs[pci], false, cp.a, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                        } else if cp.tag == core::PatternTag.wildcard {
                            scanNanUses(g, f, m, vchs[pci], true, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                        } else {
                            scanNanUses(g, f, m, vchs[pci], false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                        }
                    }
                    return;
                }
            }
            scanNanUses(g, f, m, n.b, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            scanNanUses(g, f, m, n.c, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
        },
        loop_ => {
            let linfo = m.loopInfo(id);
            scanNanUses(g, f, m, linfo.first, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            scanNanUses(g, f, m, linfo.end, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            for carry in m.loopCarries(id) {
                if !addNanEdge(edge_src, edge_dst, edge_len, carry.incoming, carry.iteration) { overflow = true; }
                if !addNanEdge(edge_src, edge_dst, edge_len, carry.incoming, carry.outgoing) { overflow = true; }
                if !addNanEdge(edge_src, edge_dst, edge_len, carry.backedge, carry.iteration) { overflow = true; }
                if !addNanEdge(edge_src, edge_dst, edge_len, carry.iteration, carry.outgoing) { overflow = true; }
            }
            scanNanUses(g, f, m, linfo.body, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
        },
        break_ => {
            let vals = m.breakValues(id);
            if n.a != 0 && m.node(n.a).tag == core::Tag.loop_ {
                let carries = m.loopCarries(n.a);
                for child, ci in vals {
                    let vb = localRef(m, child);
                    if vb != 0 && ci < carries.len {
                        if n.op == core::Op.continue_ {
                            if !addNanEdge(edge_src, edge_dst, edge_len, vb, carries[ci].iteration) { overflow = true; }
                        } else {
                            if !addNanEdge(edge_src, edge_dst, edge_len, vb, carries[ci].outgoing) { overflow = true; }
                        }
                    } else {
                        scanNanUses(g, f, m, child, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                    }
                }
            } else {
                for child in vals {
                    scanNanUses(g, f, m, child, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                }
            }
        },
        return_ => {
            if n.c == 0 && (n.b == root_id || n.b == 0) {
                scanNanUses(g, f, m, n.a, f.return_ignores_nan, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            } else if n.c == 0 && block_id != 0 && n.b == block_id {
                scanNanUses(g, f, m, n.a, block_safe, block_dest, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            } else {
                scanNanUses(g, f, m, n.a, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            }
        },
        project => {
            let always_m, ret_safe_m = nanProjectReceiverMasks(g, f, m, id, true);
            let p_safe = (always_m & 1) != 0 || (safe_ref && (ret_safe_m & 1) != 0);
            let p_dest: u32 = if !p_safe && (ret_safe_m & 1) != 0 { dest_bind } else { 0 };
            scanNanUses(g, f, m, n.a, p_safe, p_dest, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
        },
        result_associated, fork_, trace => {
            scanNanUses(g, f, m, n.a, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
        },
        construct => {
            scanNanUses(g, f, m, n.b, safe_ref, dest_bind, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
        },
        product, record => {
            for child in m.children(id) {
                scanNanUses(g, f, m, child, safe_ref, dest_bind, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            }
        },
        array, array_op, storage => {
            for child in m.children(id) {
                scanNanUses(g, f, m, child, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            }
        },
        update => {
            let change = m.updateInfo(id);
            scanNanUses(g, f, m, change.root, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            scanNanUses(g, f, m, change.value, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            for sel in m.updateSelectors(id) {
                if sel.kind == core::UpdateKind.index {
                    scanNanUses(g, f, m, sel.index, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                }
            }
        },
        associated => {
            let is_f = isFloatCoreExpr(g, f, m, n.a);
            if is_f && (n.op == core::Op.neg || n.op == core::Op.abs) {
                scanNanUses(g, f, m, n.a, safe_ref, dest_bind, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                return;
            }
            let consumer = n.op != core::Op.none && is_f && isCanonicalF32Consumer(n.op);
            if consumer {
                scanNanUses(g, f, m, n.a, true, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                if n.b != 0 { scanNanUses(g, f, m, n.b, true, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left); }
                return;
            }
            let op_t, has_op_t = nanAssocOpTargetEnv(g, m, id, f.env);
            if has_op_t {
                let arity: i64 = if n.b != 0 { 2 } else { 1 };
                var fmask: u32 = 0;
                if is_f { fmask |= 1; }
                if n.b != 0 && isFloatCoreExpr(g, f, m, n.b) { fmask |= 2; }
                let always_m, ret_safe_m = calleeNanParamSummary(g, op_t, arity, fmask, 0);
                let a_safe = (always_m & 1) != 0 || (safe_ref && (ret_safe_m & 1) != 0);
                let a_dest: u32 = if !a_safe && (ret_safe_m & 1) != 0 { dest_bind } else { 0 };
                scanNanUses(g, f, m, n.a, a_safe, a_dest, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                if n.b != 0 {
                    let b_safe = (always_m & 2) != 0 || (safe_ref && (ret_safe_m & 2) != 0);
                    let b_dest: u32 = if !b_safe && (ret_safe_m & 2) != 0 { dest_bind } else { 0 };
                    scanNanUses(g, f, m, n.b, b_safe, b_dest, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                }
                return;
            }
            scanNanUses(g, f, m, n.a, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            scanNanUses(g, f, m, n.b, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
        },
        logical => {
            scanNanUses(g, f, m, n.a, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            scanNanUses(g, f, m, n.b, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
        },
        apply => {
            var cargs: u32[8] = [0; 8];
            var clen: i64 = 0;
            var cur = id;
            while m.node(cur).tag == core::Tag.apply && clen < 8 {
                cargs[clen] = m.node(cur).b;
                clen += 1;
                cur = m.node(cur).a;
            }
            let hn = m.node(cur);
            if hn.tag == core::Tag.reference && localRef(m, cur) == 0 && clen > 0 {
                var fmask: u32 = 0;
                for step in 0..clen {
                    if isFloatCoreExpr(g, f, m, cargs[clen - 1 - step]) { fmask |= ((1 as u32) << (step as u32)); }
                }
                let always_m, ret_safe_m = calleeNanParamSummary(g, g.resolve(m, m.reference(cur)), clen, fmask, 0);
                for step in 0..clen {
                    let arg = cargs[clen - 1 - step];
                    let is_alw = ((always_m >> (step as u32)) & 1) != 0;
                    let is_ret = ((ret_safe_m >> (step as u32)) & 1) != 0;
                    let a_safe = is_alw || (safe_ref && is_ret);
                    let a_dest: u32 = if !a_safe && is_ret { dest_bind } else { 0 };
                    scanNanUses(g, f, m, arg, a_safe, a_dest, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                }
                return;
            }
            if hn.tag == core::Tag.project && clen > 0 {
                let lowered, ok = lowerInEnv(g, m, m.typeOf(hn.a), f.env);
                if ok {
                    let identity, has_id = g.receiverIdentity(lowered);
                    if has_id {
                        let target, has_t = g.dispatchTarget(m, identity, m.projection(hn.b).field, types::Operator.none);
                        if has_t {
                            var fmask: u32 = 0;
                            if isFloatCoreExpr(g, f, m, hn.a) { fmask |= 1; }
                            for step in 0..clen {
                                if isFloatCoreExpr(g, f, m, cargs[clen - 1 - step]) { fmask |= ((1 as u32) << ((1 + step) as u32)); }
                            }
                            let always_m, ret_safe_m = calleeNanParamSummary(g, target, 1 + clen, fmask, 0);
                            let r_safe = (always_m & 1) != 0 || (safe_ref && (ret_safe_m & 1) != 0);
                            let r_dest: u32 = if !r_safe && (ret_safe_m & 1) != 0 { dest_bind } else { 0 };
                            scanNanUses(g, f, m, hn.a, r_safe, r_dest, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                            for step in 0..clen {
                                let arg = cargs[clen - 1 - step];
                                let bit = (1 + step) as u32;
                                let is_alw = ((always_m >> bit) & 1) != 0;
                                let is_ret = ((ret_safe_m >> bit) & 1) != 0;
                                let a_safe = is_alw || (safe_ref && is_ret);
                                let a_dest: u32 = if !a_safe && is_ret { dest_bind } else { 0 };
                                scanNanUses(g, f, m, arg, a_safe, a_dest, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                            }
                            return;
                        }
                    }
                }
            }
            scanNanUses(g, f, m, cur, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            for step in 0..clen {
                scanNanUses(g, f, m, cargs[clen - 1 - step], false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            }
        },
        call => {
            let info = m.call(id);
            let args = info.arguments;
            let consumer = callIsCanonicalFloatConsumer(g, m, id, true, safe_ref);
            var always_m: u32 = 0;
            var ret_safe_m: u32 = 0;
            if !consumer && args.len >= 1 && args.len <= 16 {
                var fmask: u32 = 0;
                for arg, ai in args {
                    if isFloatCoreExpr(g, f, m, arg) { fmask |= ((1 as u32) << (ai as u32)); }
                }
                always_m, ret_safe_m = calleeNanParamSummary(g, g.resolve(m, info.target), args.len, fmask, 0);
            }
            for arg, ai in args {
                let is_alw = consumer || (ai < 16 && ((always_m >> (ai as u32)) & 1) != 0);
                let is_ret = ai < 16 && ((ret_safe_m >> (ai as u32)) & 1) != 0;
                let a_safe = is_alw || (safe_ref && is_ret);
                let a_dest: u32 = if !a_safe && is_ret { dest_bind } else { 0 };
                scanNanUses(g, f, m, arg, a_safe, a_dest, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            }
        },
        closure => {
            for cap in m.closureCaptures(id) { markNanObserved(g, f, cap); }
        },
        spark => {
            let sinfo = m.sparkInfo(id);
            scanNanUses(g, f, m, sinfo.source, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            scanNanUses(g, f, m, sinfo.end, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            let edims = m.sparkExtraDimCount(id);
            for dim in 0..edims {
                scanNanUses(g, f, m, m.sparkExtraDimStart(id, dim), false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
                scanNanUses(g, f, m, m.sparkExtraDimEnd(id, dim), false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            }
            scanNanUses(g, f, m, sinfo.body, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
        },
        constructor_function, primitive_function, type_constructor, operation_value, effect_provider, state_provider, effect_reflection, contract_method, staging, comptime_meta => {},
        type_same => {
            scanNanUses(g, f, m, n.a, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
            scanNanUses(g, f, m, n.b, false, 0, root_id, block_id, block_safe, block_dest, edge_src, edge_dst, edge_len, overflow, left);
        },
        _ => { overflow = true; },
    }
}
fn bindingIgnoresNanPayload(g: Generator&, f: Fn&, binding: u32) -> bool {
    if !g.s.float_bits_observable || binding == 0 || bindingCaptured(g, f, binding) { return false; }
    if !f.nan_elide_computed {
        f.nan_elide_computed = true;
        let m .= g.units[f.unit - 1];
        let root = currentBodyRoot(g, f);
        if root == 0 {
            // Sentinel 0xffffffff marks analysis unavailable (conservative).
            markNanObserved(g, f, 0xffffffff);
            return false;
        }
        var edge_src: u32[2048] = [0; 2048];
        var edge_dst: u32[2048] = [0; 2048];
        var edge_len: i64 = 0;
        var overflow = false;
        var budget: i64 = 16384;
        scanNanUses(g, f, m, root, f.return_ignores_nan, 0, root, 0, false, 0, edge_src, edge_dst, edge_len, overflow, budget);
        if overflow {
            markNanObserved(g, f, 0xffffffff);
            return false;
        }
        // Backwards fixed-point propagation along binding/carry/merge edges.
        var changed = true;
        var pass: i64 = 0;
        while changed && pass < 32 {
            changed = false;
            pass += 1;
            for ei in 0..edge_len {
                if isNanObserved(g, f, edge_dst[ei]) && !isNanObserved(g, f, edge_src[ei]) {
                    markNanObserved(g, f, edge_src[ei]);
                    changed = true;
                }
            }
        }
        if changed {
            markNanObserved(g, f, 0xffffffff);
            return false;
        }
    }
    if isNanObserved(g, f, 0xffffffff) { return false; }
    return !isNanObserved(g, f, binding);
}
recursive fn patternBindingsIgnoreNan(g: Generator&, f: Fn&, m: const Module&, pat_id: u32, depth: i64) -> bool {
    if pat_id == 0 || depth > 6 { return false; }
    let pat = m.pattern(pat_id);
    match pat.tag {
        wildcard => { return true; },
        bind => {
            if !isFloatOrAggCoreType(g, f, m, m.binding(pat.a).ty) { return true; }
            return bindingIgnoresNanPayload(g, f, pat.a);
        },
        product => {
            for ch in m.patternChildren(pat_id) {
                if !patternBindingsIgnoreNan(g, f, m, ch, depth + 1) { return false; }
            }
            return true;
        },
        record_payload => {
            if pat.b == 0 { return true; }
            return patternBindingsIgnoreNan(g, f, m, pat.b, depth + 1);
        },
        constructor => {
            if pat.b == 0 { return true; }
            return patternBindingsIgnoreNan(g, f, m, pat.b, depth + 1);
        },
        _ => { return false; },
    }
}
recursive fn nodeReturnsBinding(m: const Module&, id: u32, binding: u32, depth: i64) -> bool {
    if id == 0 || binding == 0 || depth > 16 { return false; }
    let n = m.node(id);
    match n.tag {
        reference => { return localRef(m, id) == binding; },
        suite, use_batch => {
            let items = m.children(id);
            if items.len == 0 { return false; }
            return nodeReturnsBinding(m, items[items.len - 1], binding, depth + 1);
        },
        block_ => {
            let items = m.children(id);
            if items.len == 0 { return false; }
            let ln = m.node(items[items.len - 1]);
            return ln.tag == core::Tag.return_ && ln.b == id && nodeReturnsBinding(m, ln.a, binding, depth + 1);
        },
        update => {
            let uinfo = m.updateInfo(id);
            return nodeReturnsBinding(m, uinfo.root, binding, depth + 1) && updateCanNoopAlias(m, id, depth + 1);
        },
        _ => { return false; },
    }
}
recursive fn updateCanNoopAlias(m: const Module&, id: u32, depth: i64) -> bool {
    if depth > 16 { return true; }
    let uinfo = m.updateInfo(id);
    for sel in m.updateSelectors(id) {
        if sel.kind == core::UpdateKind.index { return true; }
    }
    if uinfo.self_binding != 0 && uinfo.value != 0 {
        if nodeReturnsBinding(m, uinfo.value, uinfo.self_binding, depth + 1) { return true; }
    }
    return false;
}
fn isFreshBoxedRhs(g: Generator&, f: const Fn&, m: const Module&, id: u32, ty: Ty) -> bool {
    if id == 0 { return false; }
    let boxed, error = g.types.boxed(ty);
    if error != Error.none || !boxed { return false; }
    let n = m.node(id);
    match n.tag {
        construct, record => { return true; },
        update => {
            if m.updateSelectors(id).len != 0 || m.updatePath(id).len != 0 { return true; }
            return !updateCanNoopAlias(m, id, 0);
        },
        reference => {
            let local_id = localRef(m, id);
            return local_id != 0 && isUniqueBoxed(g, f, local_id) && uses(g, f, local_id) == 1 && !bindingCaptured(g, f, local_id);
        },
        suite, use_batch, block_ => { return isFreshBoxedNode(m, id, 0); },
        if_value => {
            return isFreshBoxedNode(m, n.b, 0) && isFreshBoxedNode(m, n.c, 0);
        },
        match_ => {
            for arm in m.matchArms(id) {
                if !isFreshBoxedNode(m, arm.body, 0) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}
recursive fn isFreshBoxedNode(m: const Module&, id: u32, depth: i64) -> bool {
    if id == 0 || depth > 16 { return false; }
    let n = m.node(id);
    match n.tag {
        construct, record => { return true; },
        update => { return !updateCanNoopAlias(m, id, 0); },
        suite, use_batch => {
            let items = m.children(id);
            if items.len == 0 { return false; }
            return isFreshBoxedNode(m, items[items.len - 1], depth + 1);
        },
        block_ => {
            let items = m.children(id);
            if items.len == 0 { return false; }
            for i in 0..items.len - 1 {
                if m.node(items[i]).tag != core::Tag.bind { return false; }
            }
            let ln = m.node(items[items.len - 1]);
            return ln.tag == core::Tag.return_ && ln.b == id && ln.a != 0 && isFreshBoxedNode(m, ln.a, depth + 1);
        },
        if_value => { return isFreshBoxedNode(m, n.b, depth + 1) && isFreshBoxedNode(m, n.c, depth + 1); },
        match_ => {
            for arm in m.matchArms(id) { if !isFreshBoxedNode(m, arm.body, depth + 1) { return false; } }
            return true;
        },
        _ => { return false; },
    }
}
fn consumeReuseNode(f: Fn&, id: u32) -> bool {
    for i in 0..f.reuse_nodes_len {
        if f.reuse_nodes[i] == id {
            f.reuse_nodes[i] = 0;
            return true;
        }
    }
    return false;
}
recursive fn collectTailConstructs(
    m: const Module&,
    id: u32,
    allow_bind: bool,
    out: u32[4]&,
    out_len: i64&,
    depth: i64 = 0,
) -> bool {
    if id == 0 || depth > 8 { return true; }
    let n = m.node(id);
    match n.tag {
        construct => {
            if out_len >= 4 { return false; }
            out[out_len] = id;
            out_len += 1;
            return true;
        },
        suite, use_batch => {
            let items = m.children(id);
            if items.len == 0 { return true; }
            return collectTailConstructs(m, items[items.len - 1], allow_bind, out, out_len, depth + 1);
        },
        return_ => {
            return collectTailConstructs(m, n.a, false, out, out_len, depth + 1);
        },
        block_ => {
            let items = m.children(id);
            if items.len == 0 { return true; }
            let ln = m.node(items[items.len - 1]);
            if ln.tag == core::Tag.return_ && ln.b == id && ln.a != 0 {
                return collectTailConstructs(m, ln.a, false, out, out_len, depth + 1);
            }
            return true;
        },
        bind => {
            if allow_bind && n.c < 2 && n.b != 0 {
                return collectTailConstructs(m, n.b, false, out, out_len, depth + 1);
            }
            return true;
        },
        if_value => {
            return collectTailConstructs(m, n.b, false, out, out_len, depth + 1) &&
                collectTailConstructs(m, n.c, false, out, out_len, depth + 1);
        },
        if_stmt => {
            if !allow_bind { return true; }
            if n.c != 0 {
                return collectTailConstructs(m, n.b, true, out, out_len, depth + 1) &&
                    collectTailConstructs(m, n.c, true, out, out_len, depth + 1);
            }
            return collectTailConstructs(m, n.b, true, out, out_len, depth + 1);
        },
        _ => { return true; },
    }
}

fn constant(g: Generator&, f: Fn&, id: u32, bits: u32, literal:bool=false, high:u32=0) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let ty, error = typeOf(g, f, id);
    if error != Error.none { return neverVal(), error; }
    if literal && ty!=wasmty::unit { reloc::operand(m.unit,id,g.s.code.len); }
    if ty == wasmty::unit { return unitVal(), Error.none; }
    if tagOf(g, ty) == wasmty::Tag.nominal {
        let cases, err = g.types.variants(ty);
        if err == Error.none && cases.len == 1 {
            let payload_ty = g.types.variantPayloads(cases)[0];
            if isScalarTag(tagOf(g, payload_ty)) {
                pushConstant(g, payload_ty, bits, high);
                let value, verr = pop(g, f, payload_ty, id);
                if verr != Error.none { return value, verr; }
                return wrapVariant(g, f, ty, g.types.variantTags(cases)[0], value, id);
            }
        }
    }
    if !isScalarTag(tagOf(g, ty)) { return neverVal(), g.fail(m, id, "constant of a composite type"); }
    pushConstant(g, ty, bits, high);
    let value, err = pop(g, f, ty, id);
    let cty = g.types.carrier(ty);
    if err == Error.none && (cty == wasmty::u32_ || cty == wasmty::i32_) {
        if literal { recordConstU32(f, w(g, value, 0), bits, m.unit, id); }
        // Staging records its dependencies while evaluating the value.
        else { recordConstU32(f, w(g, value, 0), bits); }
    } else if err == Error.none && (cty == wasmty::u64_ || cty == wasmty::i64_) {
        let v64 = (bits as u64) | ((high as u64) << 32);
        if literal { recordConstU64(f, w(g, value, 0), v64, m.unit, id); }
        else { recordConstU64(f, w(g, value, 0), v64); }
    }
    return value, err;
}

fn containsText(haystack: Chars, needle: Chars) -> bool {
    if needle.len > haystack.len { return false; }
    for at in 0..haystack.len - needle.len + 1 {
        if haystack[at..at + needle.len] == needle { return true; }
    }
    return false;
}
fn recordConstRecLocal(g: const Generator&, f: Fn&, val: Val, unit: u32, target: u32) {
    if val.len != 1 || unit == 0 || f.const_rec_local_len >= 8 { return; }
    let loc = w(g, val, 0);
    for i in 0..f.const_rec_local_len {
        if f.const_rec_local_ids[i] == loc && f.const_rec_local_tys[i] == val.ty { return; }
    }
    f.const_rec_local_ids[f.const_rec_local_len] = loc;
    f.const_rec_local_tys[f.const_rec_local_len] = val.ty;
    f.const_rec_local_units[f.const_rec_local_len] = unit;
    f.const_rec_local_targets[f.const_rec_local_len] = target;
    f.const_rec_local_len += 1;
}
fn findConstRecLocal(g: const Generator&, f: const Fn&, val: Val) -> u32, u32, bool {
    if val.len != 1 || f.const_rec_local_len == 0 { return 0, 0, false; }
    let loc = w(g, val, 0);
    for i in 0..f.const_rec_local_len {
        if f.const_rec_local_ids[i] == loc && f.const_rec_local_tys[i] == val.ty {
            return f.const_rec_local_units[i], f.const_rec_local_targets[i], true;
        }
    }
    return 0, 0, false;
}
fn bindingKindName(kind: iface::Kind) -> Chars {
    match kind { const for <N, V> in variants<iface::Kind> { V => { return N; }, } }
}
recursive fn reference(g: Generator&, f: Fn&, id: u32, elide_nan: bool = false) -> Val, Error {
    let value, error = referenceInner(g, f, id, elide_nan);
    if error != Error.unsupported { return value, error; }
    // Name the binding: a generic function value needs annotations.
    let m .= g.units[f.unit - 1];
    let target = g.resolve(m, m.reference(id));
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if body && g.s.has_failure && containsText(g.s.text[g.s.failure.message.start..g.s.failure.message.start + g.s.failure.message.len], "unresolved type variable") {
        let cause = g.s.failure.message;
        g.dropFailure();
        g.failOpen(m, id);
        g.put("value of `");
        g.put(tm.name(body.declaration_name));
        g.put("` (unit ");
        g.putNumber(target.unit);
        g.put(") has a type its uses leave open [");
        g.putText(cause);
        g.put("]");
        return neverVal(), g.failClose();
    }
    return value, error;
}
recursive fn referenceInner(g: Generator&, f: Fn&, id: u32, elide_nan: bool = false) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let ref = m.reference(id);
    if ref.unit == 0 || ref.unit == m.unit {
        var bound, present, rerr = readBindingVal(g, f, ref.binding, id);
        if rerr != Error.none { return neverVal(), rerr; }
        if present {
            // Later writes to handler state must not show in this value.
            let _, is_cell = withCellType(g, f, ref.binding);
            if is_cell && f.place_read != id {
                let copied, error = snapshotBox(g, f, bound, id);
                if error != Error.none { return neverVal(), error; }
                bound = copied;
            }
            if !g.types.isDomain(bound.ty) {
                let uty, uerr = g.types.lower(m, m.typeOf(id), f.env);
                if uerr == Error.none && g.types.isDomain(uty) && g.types.carrier(uty) == bound.ty {
                    return Val { ty: uty, start: bound.start, len: bound.len }, Error.none;
                }
                if uerr != Error.none { g.dropFailure(); }
            }
            return bound, Error.none;
        }
        let closure, generalized = g.s.polymorphic.get(polyKey(f, ref.binding));
        if generalized {
            // The closure is built in a copy of the environment that this
            // use's type refines.
            var env = f.env;
            let use_ty, error = typeOf(g, f, id);
            if error != Error.none { return neverVal(), error; }
            g.types.match_(m, m.typeOf(closure), use_ty, env);
            // The local scheme can determine types that do not appear in
            // the arrow, including a generic loop callback's element type.
            let solved = g.solveObligationsPublic(m, m.binding(ref.binding).scheme.obligations, env);
            if solved != Error.none { return neverVal(), solved; }
            let previous = f.env;
            f.env = env;
            let value, error = expr(g, f, closure);
            f.env = previous;
            return value, error;
        }
    }
    let target = g.resolve(m, ref);
    let tm .= g.units[target.unit - 1];
    let binding = tm.binding(target.binding);
    if binding.kind == iface::Kind.local || binding.kind == iface::Kind.parameter {
        return neverVal(), g.fail(m, id, "unbound local reference");
    }
    var holed = false;
    var ty, error = g.types.lower(m, m.typeOf(id), f.env);
    if error != Error.none {
        // Variables no use here determines may only sit inside function
        // types: such a function can never be called here.
        let partial_ty, error = g.types.lowerHoles(m, m.typeOf(id), f.env);
        if error != Error.none { return neverVal(), error; }
        if !holesOnlyInFunctions(g, partial_ty) { return neverVal(), g.typeFailure(m, id); }
        holed = true;
        ty = partial_ty;
    }
    // Holes no use can reach: variables the checker left ambiguous, or ones
    // this instance's key already left unused.
    let unused = holed && holesUnused(g, f, m.typeOf(id), 0);
    if holed && tagOf(g, ty) == wasmty::Tag.function {
        // A function stored as a field of a literal record can go unused at a
        // type no use fixes.
        if f.field_value { return trapClosure(g, f, ty, id); }
        if !unused { return neverVal(), g.typeFailure(m, id); }
        // A function with requirements on its type (fields, operators) is
        // never called at a type no use fixes: a call's arguments would fix
        // it. One without requirements may be called with arguments whose
        // open parts are never inspected: those take Unit.
        if requirements(tm, target.binding) { return trapClosure(g, f, ty, id); }
        defaultUnused(g, f, m.typeOf(id), 0);
        let defaulted, error = g.types.lower(m, m.typeOf(id), f.env);
        if error != Error.none { return neverVal(), g.typeFailure(m, id); }
        return bindingValue(g, f, target, defaulted, false, id, elide_nan);
    }
    for at in 0..f.invariants_len {
        let item = f.invariants[at];
        if item.const_unit == target.unit && item.const_binding == target.binding &&
            item.serial == f.serial && item.value.ty == ty && item.value.len != 0 {
            return item.value, Error.none;
        }
    }
    return bindingValue(g, f, target, ty, unused, id, elide_nan);
}
// Whether a constant of this type fits into the two globals of a pool instance as it is.
fn isKeptConstant(g: Generator&, ty: Ty) -> bool, Error {
    let words, error = g.types.layout(ty);
    if error != Error.none { return false, error; }
    if words.len == 0 || words.len > 2 { return false, Error.none; }
    for word in words { if word != VT_i32 { return false, Error.none; } }
    let holds, error = g.contentsHoldMemory(ty);
    return !holds, error;
}
// The value of named binding `target` at concrete type `ty`.
recursive fn bindingValue(g: Generator&, f: Fn&, target: BindingRef, ty: Ty, unused: bool, id: u32, elide_nan: bool = false) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let tm .= g.units[target.unit - 1];
    let binding = tm.binding(target.binding);
    let alias, has_alias = primitiveAlias(tm, target.binding);
    if has_alias { g.recordInlined(target.unit, target.binding); return partial(g, f, emit::InstanceKind.primitive, target, ty, Vals {}, id); }
    let body .= tm.body(target.binding);
    if body {
        if body.is_function { return partial(g, f, emit::InstanceKind.partial, target, ty, Vals {}, id); }
        match tagOf(g, ty) {
            array, packed, seq => { return pool(g, f, target, ty, id); },
            _ => {},
        }
        // Inline non-exported scalar or nullary-constructor constants directly
        // instead of emitting a getter call on every read.
        if !body.exported && evidenceContext(g, f, target, id) == 0 && g.types.concrete(ty, 0) {
            let root = body.root;
            let rn = tm.node(root);
            if rn.tag == core::Tag.constant {
                let ctag = tagOf(g, ty);
                if isScalarTag(ctag) {
                    g.recordInlined(target.unit, target.binding);
                    reloc::operand(target.unit, root, g.s.code.len);
                    pushConstant(g, ty, rn.a, rn.b);
                    let value, error = pop(g, f, ty, id);
                    if error == Error.none && ctag == wasmty::Tag.u32_ {
                        recordConstU32(f, w(g, value, 0), rn.a, target.unit, root);
                    } else if error == Error.none && ctag == wasmty::Tag.u64_ {
                        recordConstU64(f, w(g, value, 0), (rn.a as u64) | ((rn.b as u64) << 32), target.unit, root);
                    }
                    return value, error;
                }
            } else if rn.tag == core::Tag.construct && rn.b == 0 {
                let boxed, berr = isBoxed(g, f, ty, id);
                let width, werr = layoutLen(g, f, ty, id);
                if berr == Error.none && !boxed && werr == Error.none && width == 1 {
                    let is_sn, sn_null_tag, _, _, sn_sent, _, _, sn_err = g.types.scalarNiche(ty);
                    let is_fn, fn_null_tag, _, _, fn_sent, _, fn_err = g.types.fieldNiche(ty);
                    let is_dn, _, _, _, _, _, dn_err = g.types.disjointNiche(ty);
                    let is_niche, null_tag, _, _, nerr = g.types.nullableNiche(ty);
                    if nerr == Error.none && sn_err == Error.none && fn_err == Error.none && dn_err == Error.none {
                        let ctor_tag = tm.constructor(rn.a).tag;
                        if is_sn && ctor_tag == sn_null_tag {
                            g.recordInlined(target.unit, target.binding);
                            return valOf1(g, ty, constLocal(g, f, sn_sent)), Error.none;
                        }
                        if is_fn && ctor_tag == fn_null_tag {
                            g.recordInlined(target.unit, target.binding);
                            return valOf1(g, ty, constLocal(g, f, fn_sent)), Error.none;
                        }
                        if is_niche && ctor_tag == null_tag {
                            g.recordInlined(target.unit, target.binding);
                            return valOf1(g, ty, constLocal(g, f, 0)), Error.none;
                        }
                        if !is_niche && !is_sn && !is_fn && !is_dn {
                            g.recordInlined(target.unit, target.binding);
                            let loc = constLocal(g, f, ctor_tag);
                            recordConstTag(f, loc, ctor_tag);
                            return valOf1(g, ty, loc), Error.none;
                        }
                    }
                }
            } else if f.inline_depth < 3 {
                let inlined, was_inlined, ierr = inlineSmallConst(g, f, target, ty, id, elide_nan);
                if ierr != Error.none { return neverVal(), ierr; }
                if was_inlined {
                    g.recordInlined(target.unit, target.binding);
                    return inlined, Error.none;
                }
            }
            // The result of a call is kept, as all reads give the same.
            if rn.tag == core::Tag.apply || rn.tag == core::Tag.call {
                let is_kept, kerr = isKeptConstant(g, ty);
                if kerr != Error.none { return neverVal(), kerr; }
                if is_kept { return pool(g, f, target, ty, id); }
            }
        }
        // A constant: its instance computes the value.
        let instance, error = g.namedWith(target, ty, unused, m, id, evidenceContext(g, f, target, id));
        if error != Error.none { return neverVal(), error; }
        opIndex(g, OP_call, g.s.instances[instance].function);
        return received(g, f, ty, id);
    }
    g.failOpen(m, id);
    g.put("reference to a ");
    g.put(bindingKindName(binding.kind));
    g.put(" binding without a value");
    return neverVal(), g.failClose();
}
// Whether every variable of Core type `ty` that the environment leaves
// unbound is unused: ambiguous (no scheme quantifies it), or quantified by
// this instance's binding when its key's holes are unused.
recursive fn holesUnused(g: Generator&, f: const Fn&, ty: TId, depth: i64) -> bool {
    if ty <= types::never { return true; }
    if depth > 64 { return false; }
    let m .= g.units[f.unit - 1];
    let n = m.types.node(ty);
    match n.tag {
        variable => {
            let bound, present = g.types.envGet(f.env, m.unit, ty);
            if present { return true; }
            if !g.isQuantified(m, ty) { return true; }
            let instance = g.s.instances[f.instance_id];
            if !instance.unused_holes || instance.key.kind != emit::InstanceKind.named || instance.key.unit != m.unit { return false; }
            for variable in m.types.list(m.binding(instance.key.id).scheme.variables) { if variable == ty { return true; } }
            return false;
        },
        bound, rigid => {
            let bound_to, present = g.types.envGet(f.env, m.unit, ty);
            return present;
        },
        usage, forall, array => { return holesUnused(g, f, n.a, depth + 1); },
        function => { return holesUnused(g, f, n.a, depth + 1) && holesUnused(g, f, n.b, depth + 1); },
        product => {
            for at in 0..(n.b as i64) { if !holesUnused(g, f, m.types.extra[n.a + at], depth + 1) { return false; } }
            return true;
        },
        record => {
            for index in 0..(n.b as i64) { if !holesUnused(g, f, m.types.recordField(n, index).ty, depth + 1) { return false; } }
            return true;
        },
        nominal => {
            let count = m.types.nominalArguments(n).len;
            for at in 0..count { if !holesUnused(g, f, m.types.nominalArguments(n)[at], depth + 1) { return false; } }
            return true;
        },
        _ => { return false; },
    }
}
// Binds every unbound variable of Core type `ty` to Unit.
recursive fn defaultUnused(g: Generator&, f: Fn&, ty: TId, depth: i64) {
    if ty <= types::never || depth > 64 { return; }
    let m .= g.units[f.unit - 1];
    let n = m.types.node(ty);
    match n.tag {
        variable => { g.types.envBind(f.env, m.unit, ty, wasmty::unit); },
        usage, forall, array => { defaultUnused(g, f, n.a, depth + 1); },
        function => {
            defaultUnused(g, f, n.a, depth + 1);
            defaultUnused(g, f, n.b, depth + 1);
        },
        product => { for at in 0..(n.b as i64) { defaultUnused(g, f, m.types.extra[n.a + at], depth + 1); } },
        record => { for index in 0..(n.b as i64) { defaultUnused(g, f, m.types.recordField(n, index).ty, depth + 1); } },
        nominal => {
            let count = m.types.nominalArguments(n).len;
            for at in 0..count { defaultUnused(g, f, m.types.nominalArguments(n)[at], depth + 1); }
        },
        _ => {},
    }
}
// Whether no hole (`never`) of `ty` affects its layout: holes may sit under
// function and container types, whose layouts are fixed.
fn holesOnlyInFunctions(g: Generator&, ty: Ty) -> bool { return layoutFree(g, ty, 0); }
recursive fn layoutFree(g: Generator&, ty: Ty, depth: i64) -> bool {
    if depth > 32 { return false; }
    let n = g.types.node(ty);
    match n.tag {
        never => { return false; },
        function, array, packed, seq, ref, view, link, cell => { return true; },
        tuple => {
            for at in 0..(n.b as i64) { if !layoutFree(g, g.types.words[n.a + at], depth + 1) { return false; } }
            return true;
        },
        record => {
            for index in 0..(n.b as i64) { if !layoutFree(g, g.types.recordField(ty, index).ty, depth + 1) { return false; } }
            return true;
        },
        nominal => {
            let cases, error = g.types.variants(ty);
            if error != Error.none { return false; }
            for at in 0..(cases.len as i64) {
                let payload = g.types.variant_payloads[cases.payloads + at];
                if payload != ty && !layoutFree(g, payload, depth + 1) { return false; }
            }
            return true;
        },
        _ => { return true; },
    }
}
// A closure of a type no use determines: calling it traps.
fn trapClosure(g: Generator&, f: Fn&, ty: Ty, id: u32) -> Val, Error {
    // Never called, so one shared `(env) -> ()` body serves every type.
    let key = InstanceKey { emit::InstanceKind.trap, f.unit, 0, wasmty::unit, 0, 0 };
    var instance, present = g.find(key);
    if !present {
        let made, error = g.addInstanceWith(key, Env {}, g.saveTys([wasmty::unit]), wasmty::unit, true, Tys {}, g.units[f.unit - 1], id);
        if error != Error.none { return neverVal(), error; }
        instance = made;
    }
    g.s.trap_closures += 1;
    return makeClosure(g, f, instance, ty, Vals {}, id);
}
// Pops a call result; a result that may refer to scope memory makes this body
// responsible for releasing it.
fn received(g: Generator&, f: Fn&, ty: Ty, id: u32) -> Val, Error {
    let holds, error = g.holdsMemory(ty);
    if error != Error.none { return neverVal(), error; }
    if holds {
        noteAllocation(f);
        if handsOn(g, f, ty) { f.handed_on += 1; }
    }
    return pop(g, f, ty, id);
}
// Whether everything in a call result that refers to memory has the type of a
// part of this body's own result. The called function has released the rest, so
// a body that receives nothing else has nothing of its own to release.
fn handsOn(g: Generator&, f: const Fn&, ty: Ty) -> bool {
    if f.instance_id == 0 || g.s.instances[f.instance_id].inferring { return false; }
    let own = g.s.instances[f.instance_id].result;
    let n = g.types.node(ty);
    if n.tag != wasmty::Tag.tuple { return isPartOf(g, ty, own); }
    for at in 0..(n.b as i64) {
        let item = g.types.tupleItems(ty)[at];
        let holds, error = g.holdsMemory(item);
        if error != Error.none || (holds && !isPartOf(g, item, own)) { return false; }
    }
    return true;
}
fn isPartOf(g: Generator&, ty: Ty, whole: Ty) -> bool {
    if ty == whole { return true; }
    let n = g.types.node(whole);
    if n.tag != wasmty::Tag.tuple { return false; }
    for item in g.types.tupleItems(whole)[..n.b as i64] { if item == ty { return true; } }
    return false;
}

// Allocates `bytes` of scope memory and returns its address local.
fn allocate(g: Generator&, f: Fn&, bytes: u32) -> u32 {
    noteAllocation(f);
    if f.handler_storage.active && bytes != 0 && bytes <= 8176 - f.handler_storage.bytes {
        return handlerAddress(g, f, bytes);
    }
    let stack = g.runtime_().stack;
    let address = local32(g, f);
    i32Const(g, bytes);
    opIndex(g, OP_call, stack);
    opIndex(g, OP_local_set, address);
    return address;
}
// The statements at the start of a function, as long as they open no storage. What they return leaves the function at
// once, and the marks are recorded after them.
struct Lead {
    // Whether the function has such a start, and the block whose statements are looked at now.
    is_on: bool = false,
    body: u32 = 0,
    // An `if` whose value the function returns.
    choice: u32 = 0,
    // Where the marks go in the code.
    at: i64 = 0,
    // The local that keeps the lowest escaped slot of the caller.
    saved_esc: u32 = 0,
}
// Stands for statements that no search finds.
const NO_LEAD_BLOCK: u32 = 0xffffffff;
fn noteAllocation(f: Fn&) {
    f.allocates = true;
    f.allocations += 1;
}
// Code that records the current owner and stack marks into locals.
fn markInto(g: Generator&, out: u8[>..<]&, owner_mark: u32, stack_mark: u32) {
    if wasm::singleShotEnabled() { return; }
    let owner_top = g.runtime_().owner_top;
    let stack_pointer = g.runtime_().stack_pointer;
    out.push(OP_global_get);
    wasm::uleb(out, owner_top);
    out.push(OP_local_set);
    wasm::uleb(out, owner_mark);
    out.push(OP_global_get);
    wasm::uleb(out, stack_pointer);
    out.push(OP_local_set);
    wasm::uleb(out, stack_mark);
}
// Releases every owner and stack byte allocated since the marks.
fn releaseTo(g: Generator&, owner_mark: u32, stack_mark: u32) {
    if wasm::singleShotEnabled() { return; }
    let rt = g.runtime_();
    opIndex(g, OP_global_get, rt.owner_top);
    opIndex(g, OP_local_get, owner_mark);
    op(g, OP_i32_ne);
    op(g, OP_if_);
    op(g, 0x40);
    opIndex(g, OP_local_get, owner_mark);
    opIndex(g, OP_call, rt.release);
    op(g, OP_end);
    opIndex(g, OP_global_get, rt.stack_pointer);
    opIndex(g, OP_local_get, stack_mark);
    op(g, OP_i32_ne);
    op(g, OP_if_);
    op(g, 0x40);
    opIndex(g, OP_local_get, stack_mark);
    opIndex(g, OP_call, rt.rewind_stack);
    op(g, OP_end);
}
fn storeOp(g: const Generator&, f: const Fn&, local_id: u32) -> u8 {
    let kind = localType(g, f, local_id);
    if kind == VT_f32 { return OP_f32_store; }
    if kind == VT_i64 { return OP_i64_store; }
    if kind == VT_f64 { return OP_f64_store; }
    return OP_i32_store;
}
fn loadOp(g: const Generator&, f: const Fn&, local_id: u32) -> u8 {
    let kind = localType(g, f, local_id);
    if kind == VT_f32 { return OP_f32_load; }
    if kind == VT_i64 { return OP_i64_load; }
    if kind == VT_f64 { return OP_f64_load; }
    return OP_i32_load;
}
// Materializes any deferred KnownClosure values embedded in `val` into their Wasm locals.
recursive fn materializeKnownClosure(g: Generator&, f: Fn&, idx: i64) -> Error {
    let kc = f.known_closures[idx];
    if !kc.deferred || kc.materialized { return Error.none; }
    let cap_n = kc.cap_count as i64;
    // makeClosureInto materializes each capture before storing it.
    // A closure emitted inside a branch may need to be emitted again
    // elsewhere. Walking it twice here doubles work at every level.
    var instance = kc.instance_id;
    if instance == 0 {
        if kc.kind == 1 || kc.kind == 3 {
            let ikind = if kc.kind == 1 { emit::InstanceKind.partial } else { emit::InstanceKind.primitive };
            let saved_ev = f.evidence_context;
            let saved_unit = f.unit;
            f.evidence_context = kc.evidence_context;
            f.unit = kc.site_unit;
            let made, aerr = adapter(g, f, ikind, BindingRef { kc.unit, kc.id }, kc.full_ty, cap_n, kc.site_id);
            f.evidence_context = saved_ev;
            f.unit = saved_unit;
            if aerr != Error.none { return aerr; }
            instance = made;
        } else {
            let m .= g.units[kc.unit - 1];
            let arrow = g.types.node(kc.closure_ty);
            var lambda_parent = kc.parent_instance;
            var lambda_env = kc.lambda_env;
            if !g.s.replaying && kc.evidence_context == 0 &&
                squid_direct_lambda_sets::isCanonicalClosure(g, kc.unit, kc.id) &&
                canonicalKnownClosureMatches(g, kc) {
                lambda_parent = 0xffffffff;
                lambda_env = Env {};
            }
            let key = InstanceKey { emit::InstanceKind.lambda, kc.unit, kc.id, kc.closure_ty, lambda_parent, kc.evidence_context };
            let capture_types = Tys { g.s.tys.len as u32, cap_n as u32 };
            for ci in 0..cap_n { g.s.tys.push(knownCapture(g, kc, ci).ty); }
            var found, present = g.findWithCaptures(key, capture_types);
            if !present {
                let parameters = g.saveTys([arrow.a]);
                if g.s.parallel_readonly {
                    found = g.addParallelLambda(key, lambda_env, parameters, arrow.b, capture_types, m.unit, emit::par_parent_poly.len);
                } else {
                    let made, err = g.addInstanceWith(key, lambda_env, parameters, arrow.b, true, capture_types, m, kc.site_id);
                    if err != Error.none { return err; }
                    found = made;
                }
            }
            instance = found;
        }
        f.known_closures[idx].instance_id = instance;
    }
    let caps = g.reserveVals(cap_n);
    for ci in 0..cap_n { g.s.vals[caps.start + ci] = knownCapture(g, kc, ci); }
    let cerr = makeClosureInto(g, f, instance, caps, kc.fn_local, kc.env_local);
    if cerr != Error.none { return cerr; }
    if f.depth == kc.depth {
        f.known_closures[idx].materialized = true;
    }
    return Error.none;
}
recursive fn materializeVal(g: Generator&, f: Fn&, val: Val) -> Error {
    if !f.has_deferred_closures || val.len < 2 || val.ty == wasmty::never {
        return Error.none;
    }
    let tg = tagOf(g, val.ty);
    if tg == wasmty::Tag.unit || tg == wasmty::Tag.boolean ||
        tg == wasmty::Tag.u8_ || tg == wasmty::Tag.i8_ ||
        tg == wasmty::Tag.u16_ || tg == wasmty::Tag.i16_ ||
        tg == wasmty::Tag.u32_ || tg == wasmty::Tag.i32_ ||
        tg == wasmty::Tag.u64_ || tg == wasmty::Tag.i64_ ||
        tg == wasmty::Tag.f32_ || tg == wasmty::Tag.f64_ ||
        tg == wasmty::Tag.domain || tg == wasmty::Tag.cell {
        return Error.none;
    }
    if isShadowVal(g, val) { return Error.none; }
    var off: i64 = 0;
    while off + 1 < (val.len as i64) {
        let w0 = g.s.words[val.start + off];
        let w1 = g.s.words[val.start + off + 1];
        let idx = findKnownClosure(f, w0, w1);
        if idx >= 0 {
            if f.known_closures[idx].deferred && !f.known_closures[idx].materialized {
                let err = materializeKnownClosure(g, f, idx);
                if err != Error.none { return err; }
            }
            off += 2;
        } else {
            off += 1;
        }
    }
    return Error.none;
}
// A single captured handler cell is already an address. Use it as the
// environment itself. Both sides use the same concrete lambda instance,
// so an ordinary one-word capture keeps its usual boxed representation.
fn directCellEnvironment(g: const Generator&, instance: u32) -> bool {
    let inst .= g.s.instances[instance];
    return inst.key.kind == emit::InstanceKind.lambda && inst.captures.len == 1 &&
        g.types.node(g.s.tys[inst.captures.start]).tag == wasmty::Tag.cell;
}

// Emits a closure over `captures` into existing locals `(fn_local, env_local)`.
recursive fn makeClosureInto(g: Generator&, f: Fn&, instance: u32, captures: Vals, fn_local: u32, env_local: u32) -> Error {
    for at in 0..(captures.len as i64) {
        let capture = g.s.vals[captures.start + at];
        let merr = materializeVal(g, f, capture);
        if merr != Error.none { return merr; }
        // The closure can outlive the values its captures have now.
        let boxed, berr = copiedBox(g, f, capture.ty, 0);
        if berr != Error.none { return berr; }
        if boxed {
            let settled, serr = settledBlock(g, f, capture, 0);
            if serr != Error.none { return serr; }
            g.s.vals[captures.start + at] = valOf1(g, capture.ty, settled);
        }
    }
    let slot = g.s.instances[instance].slot;
    var bytes: u32 = 0;
    for at in 0..(captures.len as i64) {
        let capture = g.s.vals[captures.start + at];
        for index in 0..(capture.len as i64) {
            bytes += wasm::wordBytes(localType(g, f, w(g, capture, index)));
        }
    }
    if g.s.parallel_readonly && emit::tryPatchSlot(g, slot) {
    } else {
        i32Const(g, slot);
    }
    opIndex(g, OP_local_set, fn_local);
    if directCellEnvironment(g, instance) {
        let cell = g.s.vals[captures.start];
        opIndex(g, OP_local_get, w(g, cell, 0));
        opIndex(g, OP_local_set, env_local);
        return Error.none;
    }
    if bytes == 0 {
        i32Const(g, 0);
        opIndex(g, OP_local_set, env_local);
        return Error.none;
    }
    let address = allocate(g, f, bytes);
    var offset: u32 = 0;
    for at in 0..(captures.len as i64) {
        let capture = g.s.vals[captures.start + at];
        for index in 0..(capture.len as i64) {
            let word = g.s.words[capture.start + index];
            opIndex(g, OP_local_get, address);
            opIndex(g, OP_local_get, word);
            op(g, storeOp(g, f, word));
            uleb(g, 2);
            uleb(g, offset);
            offset += wasm::wordBytes(localType(g, f, word));
        }
    }
    opIndex(g, OP_local_get, address);
    opIndex(g, OP_local_set, env_local);
    return Error.none;
}
// A closure over `captures`, invoking instance `instance` with them.
fn makeClosure(g: Generator&, f: Fn&, instance: u32, ty: Ty, captures: Vals, id: u32) -> Val, Error {
    let result, error = fresh(g, f, ty, id);
    if error != Error.none { return result, error; }
    let cerr = makeClosureInto(g, f, instance, captures, w(g, result, 0), w(g, result, 1));
    if cerr != Error.none { return neverVal(), cerr; }
    return result, Error.none;
}
// Loads a closure's captures from its environment parameter (local 0).
fn loadCaptures(g: Generator&, f: Fn&, captures: Tys, id: u32) -> Vals, Error {
    let out = g.reserveVals(captures.len);
    var offset: u32 = 0;
    for at in 0..(captures.len as i64) {
        let value, error = fresh(g, f, g.s.tys[captures.start + at], id);
        if error != Error.none { return out, error; }
        g.s.vals[out.start + at] = value;
        for index in 0..(value.len as i64) {
            let word = g.s.words[value.start + index];
            opIndex(g, OP_local_get, 0);
            op(g, loadOp(g, f, word));
            uleb(g, 2);
            uleb(g, offset);
            opIndex(g, OP_local_set, word);
            offset += wasm::wordBytes(localType(g, f, word));
        }
    }
    return out, Error.none;
}

// A curried function value: `target` (a named function, primitive alias or
// constructor) applied to its first `arguments`.
fn partial(g: Generator&, f: Fn&, kind: InstanceKind, target: BindingRef, ty: Ty, arguments: Vals, id: u32) -> Val, Error {
    let full, error = curried(g, arguments, ty);
    if error != Error.none { return neverVal(), error; }
    if (kind == emit::InstanceKind.partial || kind == emit::InstanceKind.primitive) &&
        arguments.len <= 4 && f.evidence_context == 0 &&
        !g.s.replaying && f.known_closures_len < f.known_closures.len &&
        g.types.concrete(full, 0) {
        var defer_ok = true;
        for at in 0..(arguments.len as i64) {
            if tagOf(g, g.s.vals[arguments.start + at].ty) == wasmty::Tag.cell {
                defer_ok = false;
                break;
            }
        }
        if defer_ok {
            let res, ferr = fresh(g, f, ty, id);
            if ferr != Error.none { return res, ferr; }
            var kc = KnownClosure {
                fn_local: w(g, res, 0),
                env_local: w(g, res, 1),
                kind: if kind == emit::InstanceKind.partial { 1 } else { 3 },
                unit: target.unit,
                id: target.binding,
                instance_id: 0,
                full_ty: full,
                cap_count: arguments.len as u8,
                depth: f.depth,
                evidence_context: f.evidence_context,
                deferred: true,
                materialized: false,
                site_id: id,
                site_unit: f.unit,
                closure_ty: ty,
            };
            for at in 0..(arguments.len as i64) { kc.caps[at] = g.s.vals[arguments.start + at]; }
            recordKnownClosure(f, kc);
            f.has_deferred_closures = true;
            return res, Error.none;
        }
    }
    let instance, error = adapter(g, f, kind, target, full, arguments.len, id);
    if error != Error.none { return neverVal(), error; }
    let res, merr = makeClosure(g, f, instance, ty, arguments, id);
    if merr != Error.none { return res, merr; }
    if (kind == emit::InstanceKind.partial || kind == emit::InstanceKind.primitive) &&
        arguments.len <= 4 && f.evidence_context == 0 {
        var ok = true;
        var kc = KnownClosure {
            fn_local: w(g, res, 0),
            env_local: w(g, res, 1),
            kind: if kind == emit::InstanceKind.partial { 1 } else { 3 },
            unit: target.unit,
            id: target.binding,
            instance_id: instance,
            full_ty: full,
            cap_count: arguments.len as u8,
            depth: f.depth,
        };
        for at in 0..(arguments.len as i64) {
            let av = g.s.vals[arguments.start + at];
            if tagOf(g, av.ty) == wasmty::Tag.cell { ok = false; break; }
            kc.caps[at] = av;
        }
        if ok { recordKnownClosure(f, kc); }
    }
    return res, Error.none;
}
// The closure taking argument `count` of `target` at function type `full`.
fn adapter(g: Generator&, f: const Fn&, kind: InstanceKind, target: BindingRef, full: Ty, count: i64, id: u32) -> u32, Error {
    let m .= g.units[f.unit - 1];
    var evidence_context: u32 = 0;
    if kind == emit::InstanceKind.partial { evidence_context = evidenceContext(g, f, target, id); }
    let key = InstanceKey { kind, target.unit, target.binding, full, count as u32, evidence_context };
    let found, present = g.find(key);
    if present { return found, Error.none; }
    let captures = Tys { g.s.tys.len as u32, count as u32 };
    var rest = full;
    for step in 0..count {
        let arrow = g.types.node(rest);
        if arrow.tag != wasmty::Tag.function { return 0, g.fail(m, id, "partial application beyond the function's arity"); }
        g.s.tys.push(arrow.a);
        rest = arrow.b;
    }
    let arrow = g.types.node(rest);
    if arrow.tag != wasmty::Tag.function { return 0, g.fail(m, id, "function value of a non-function type"); }
    let parameters = g.saveTys([arrow.a]);
    if g.s.parallel_readonly {
        return g.addParallelPartial(key, parameters, arrow.b, captures, m.unit), Error.none;
    }
    return g.addInstanceWith(key, Env {}, parameters, arrow.b, true, captures, m, id);
}

// The body of a curried adapter: the captured arguments plus this one either
// saturate the target or form the next partial application.
recursive fn adapterBody(g: Generator&, f: Fn&, instance_id: u32, captures: Vals, argument: Val) -> Val, Error {
    let key = g.s.instances[instance_id].key;
    let result = g.s.instances[instance_id].result;
    let arguments = g.reserveVals(captures.len + 1);
    for at in 0..(captures.len as i64) { g.s.vals[arguments.start + at] = g.s.vals[captures.start + at]; }
    g.s.vals[arguments.start + captures.len] = argument;
    let tm .= g.units[key.unit - 1];
    match key.kind {
        partial => {
            let target = BindingRef { key.unit, key.id };
            let body .= tm.body(key.id);
            assert(body);
            let parameters = tm.bodyParameters(body);
            if arguments.len < parameters.len { return partial(g, f, emit::InstanceKind.partial, target, result, arguments, 0); }
            return callTarget(g, f, target, arguments, key.ty, result, 0);
        },
        primitive => {
            var primitive = core::Primitive { kind: core::PrimitiveKind.scalar, arity: 0 };
            if (key.id & primitive_node_bit) != 0 { primitive = tm.primitive(key.id & 0x7fffffff); }
            else {
                let alias, has_alias = primitiveAlias(tm, key.id);
                assert(has_alias);
                primitive = tm.primitive(alias);
            }
            return applyPrimitive(g, f, primitive, arguments, key.ty, result, BindingRef { key.unit, key.id }, 0);
        },
        constructor => {
            let constructor = tm.constructor(key.id);
            // A record-bodied constructor used as a function takes its fields
            // as a tuple in declared order.
            if tagOf(g, argument.ty) == wasmty::Tag.tuple && constructor.payload != 0 && tm.types.node(constructor.payload).tag == types::Tag.record && tm.types.node(constructor.payload).b > 1 {
                let cases, error = g.types.variants(result);
                if error != Error.none { return neverVal(), g.typeFailure(tm, 0); }
                let position, error = variantPosition(g, f, cases, constructor.tag, 0);
                if error != Error.none { return neverVal(), error; }
                let payload = g.types.variant_payloads[cases.payloads + position];
                if tagOf(g, payload) == wasmty::Tag.record {
                    let declared, error = declaredRecord(g, f, tm, argument, payload, constructor.payload);
                    if error != Error.none { return neverVal(), error; }
                    let checked = checkInvariants(g, f, result, constructor.tag, declared, 0);
                    if checked != Error.none { return neverVal(), checked; }
                    return wrapVariant(g, f, result, constructor.tag, declared, 0);
                }
            }
            let checked = checkInvariants(g, f, result, constructor.tag, argument, 0);
            if checked != Error.none { return neverVal(), checked; }
            return wrapVariant(g, f, result, constructor.tag, argument, 0);
        },
        _ => { abort("adapter of another instance kind"); },
    }
}
fn tryReplayLambda(g: Generator&, f: const Fn&, m: const Module&, key: InstanceKey, capture_ids: const u32[:], captures: Vals, param_ty: Ty, expected_result: Ty) -> u32, bool {
    if !g.s.replaying || g.s.replay_lambda_pos >= g.s.replay_lambdas_len || g.s.replay_lambda_queue_len >= 32 { return 0, false; }
    for binding in capture_ids {
        let _, bound_here = bindGet(g, f, binding);
        if bound_here { continue; }
        let init_node, is_poly = g.s.polymorphic.get(polyKey(f, binding));
        if is_poly && m.node(init_node).tag == core::Tag.closure { return 0, false; }
    }
    let cand = g.s.replay_lambdas[g.s.replay_lambda_pos];
    let inst = g.s.instances[cand];
    if inst.key.kind != emit::InstanceKind.lambda ||
       inst.key.unit != key.unit || inst.key.parent != key.parent ||
       inst.key.evidence_context != key.evidence_context || inst.key.ty != key.ty ||
       inst.captures.len != captures.len || inst.parameters.len != 1 ||
       g.s.tys[inst.parameters.start] != param_ty {
        return 0, false;
    }
    if expected_result != wasmty::never && inst.result != expected_result { return 0, false; }
    for at in 0..(captures.len as i64) {
        if g.s.tys[inst.captures.start + at] != g.s.vals[captures.start + at].ty { return 0, false; }
    }
    g.s.replay_lambda_pos += 1;
    let id_changed = inst.key.id != key.id;
    g.s.instances[cand].key.id = key.id;
    g.s.instances[cand].env = f.env;
    if id_changed { emit::indexPut(g, key, cand); }
    emit::recordDep(g, cand);
    g.s.replay_lambda_queue[g.s.replay_lambda_queue_len] = cand;
    g.s.replay_lambda_queue_len += 1;
    return cand, true;
}

recursive fn closureNode(g: Generator&, f: Fn&, id: u32, target: u32&, env_origin: u32&) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let ty, error = g.types.lower(m, m.typeOf(id), f.env);
    if error != Error.none { return inferredClosure(g, f, id); }
    let arrow = g.types.node(ty);
    if arrow.tag != wasmty::Tag.function { return neverVal(), g.fail(m, id, "closure of a non-function type"); }
    let capture_ids = m.closureCaptures(id);
    let captures = g.reserveVals(capture_ids.len);
    for binding, at in capture_ids {
        let value, error = captureValue(g, f, binding, id);
        if error != Error.none { return neverVal(), error; }
        g.s.vals[captures.start + at] = value;
    }
    if capture_ids.len <= wasmty::box_words && !g.s.replaying &&
        f.known_closures_len < f.known_closures.len && g.types.concrete(ty, 0) {
        var defer_ok = true;
        for binding, at in capture_ids {
            let _, bound_here = bindGet(g, f, binding);
            let cv = g.s.vals[captures.start + at];
            if !bound_here || tagOf(g, cv.ty) == wasmty::Tag.cell ||
                (capture_ids.len > 4 && tagOf(g, cv.ty) != wasmty::Tag.function &&
                    tagOf(g, cv.ty) != wasmty::Tag.view && !isScalarTag(tagOf(g, cv.ty))) {
                defer_ok = false;
                break;
            }
        }
        if defer_ok {
            if capture_ids.len == 1 {
                let input = g.s.vals[captures.start];
                if input.ty == ty && isStreamType(g, ty) && forwardsCapturedDriver(g, m, id, capture_ids[0], ty) {
                    return input, Error.none;
                }
            }
            let res, ferr = fresh(g, f, ty, id);
            if ferr != Error.none { return res, ferr; }
            var kc = KnownClosure {
                fn_local: w(g, res, 0),
                env_local: w(g, res, 1),
                kind: 2,
                unit: m.unit,
                id: id,
                instance_id: 0,
                full_ty: ty,
                cap_count: capture_ids.len as u8,
                lambda_env: f.env,
                depth: f.depth,
                evidence_context: f.evidence_context,
                deferred: true,
                materialized: false,
                site_id: id,
                site_unit: m.unit,
                parent_instance: f.instance_id,
                closure_ty: ty,
            };
            if capture_ids.len > 4 {
                kc.wide_caps = captures;
            } else {
                for binding, at in capture_ids {
                    kc.caps[at] = g.s.vals[captures.start + at];
                    kc.cap_bindings[at] = binding;
                }
            }
            recordKnownClosure(f, kc);
            f.has_deferred_closures = true;
            return res, Error.none;
        }
    }
    var lambda_parent = f.instance_id;
    var lambda_env = f.env;
    if !g.s.replaying && f.evidence_context == 0 &&
        squid_direct_lambda_sets::isCanonicalClosure(g, m.unit, id) &&
        canonicalClosureCapturesMatch(g, f, m, id, ty, capture_ids, captures) {
        lambda_parent = 0xffffffff;
        lambda_env = Env {};
    }
    let key = InstanceKey { emit::InstanceKind.lambda, m.unit, id, ty, lambda_parent, f.evidence_context };
    var instance: u32 = 0;
    var present = false;
    if g.s.replaying {
        instance, present = tryReplayLambda(g, f, m, key, capture_ids, captures, arrow.a, arrow.b);
    }
    let capture_types = Tys { g.s.tys.len as u32, captures.len };
    for at in 0..(captures.len as i64) { g.s.tys.push(g.s.vals[captures.start + at].ty); }
    if !present {
        instance, present = g.findWithCaptures(key, capture_types);
    }
    if !present {
        let next_instance = g.s.instances.len as u32;
        let poly_start = emit::par_parent_poly.len;
        for binding in capture_ids {
            let _, bound_here = bindGet(g, f, binding);
            if bound_here { continue; }
            let init_node, is_poly = g.s.polymorphic.get(polyKey(f, binding));
            if is_poly && m.node(init_node).tag == core::Tag.closure {
                recordPolyCapture(g, f, next_instance, binding, init_node, 0);
            }
        }
        let parameters = g.saveTys([arrow.a]);
        if g.s.parallel_readonly {
            instance = g.addParallelLambda(key, lambda_env, parameters, arrow.b, capture_types, m.unit, poly_start);
        } else {
            let made, error = g.addInstanceWith(key, lambda_env, parameters, arrow.b, true, capture_types, m, id);
            if error != Error.none { return neverVal(), error; }
            instance = made;
        }
    }
    let res, merr = makeClosure(g, f, instance, ty, captures, id);
    if merr != Error.none { return res, merr; }
    target = instance;
    if directCellEnvironment(g, instance) {
        env_origin = w(g, g.s.vals[captures.start], 0);
    }
    if capture_ids.len <= 4 {
        var ok = true;
        var kc = KnownClosure {
            fn_local: w(g, res, 0),
            env_local: w(g, res, 1),
            kind: 2,
            unit: m.unit,
            id: id,
            instance_id: instance,
            full_ty: ty,
            cap_count: capture_ids.len as u8,
            lambda_env: f.env,
            depth: f.depth,
            evidence_context: f.evidence_context,
        };
        for binding, at in capture_ids {
            let _, bound_here = bindGet(g, f, binding);
            let cv = g.s.vals[captures.start + at];
            if !bound_here || tagOf(g, cv.ty) == wasmty::Tag.cell { ok = false; break; }
            kc.caps[at] = cv;
            kc.cap_bindings[at] = binding;
        }
        if ok { recordKnownClosure(f, kc); }
    }
    return res, Error.none;
}

// A lambda whose parameter type is known but whose result only its body
// determines: its instance is emitted now to learn the result.
recursive fn inferredClosure(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let m .= g.units[f.unit - 1];
    let info = m.closure(id);
    let parameter, error = lower(g, f, info.parameter.ty, id);
    if error != Error.none { return neverVal(), error; }
    let capture_ids = m.closureCaptures(id);
    let captures = g.reserveVals(capture_ids.len);
    for binding, at in capture_ids {
        let value, error = captureValue(g, f, binding, id);
        if error != Error.none { return neverVal(), error; }
        g.s.vals[captures.start + at] = value;
    }
    let marker, error = g.types.function(parameter, wasmty::never);
    if error != Error.none { return neverVal(), error; }
    let key = InstanceKey { emit::InstanceKind.lambda, m.unit, id, marker, f.instance_id, f.evidence_context };
    var instance: u32 = 0;
    var present = false;
    if g.s.replaying {
        instance, present = tryReplayLambda(g, f, m, key, capture_ids, captures, parameter, wasmty::never);
    }
    let capture_types = Tys { g.s.tys.len as u32, captures.len };
    for at in 0..(captures.len as i64) { g.s.tys.push(g.s.vals[captures.start + at].ty); }
    if !present {
        instance, present = g.findWithCaptures(key, capture_types);
    }
    if !present {
        let next_instance = g.s.instances.len as u32;
        for binding in capture_ids {
            let _, bound_here = bindGet(g, f, binding);
            if bound_here { continue; }
            let init_node, is_poly = g.s.polymorphic.get(polyKey(f, binding));
            if is_poly && m.node(init_node).tag == core::Tag.closure {
                recordPolyCapture(g, f, next_instance, binding, init_node, 0);
            }
        }
        let parameters = g.saveTys([parameter]);
        let made, error = g.inferClosure(key, f.env, parameters, capture_types, m, id);
        if error != Error.none { return neverVal(), error; }
        instance = made;
    }
    let ty, error = g.types.function(parameter, g.s.instances[instance].result);
    if error != Error.none { return neverVal(), error; }
    refine(g, f, m.typeOf(id), ty);
    return makeClosure(g, f, instance, ty, captures, id);
}
// Both direct applications and first-class operations share the lookup
// trampoline. Only first-class uses need to build a closure over it.
fn operationTarget(g: Generator&, f: Fn&, id: u32) -> u32, Ty, Error {
    let m .= g.units[f.unit - 1];
    let info = m.operationValue(id);
    let operation, error = operationType(g, f, info.identity, m.operationValueArguments(id), id);
    if error != Error.none { return 0, 0, error; }
    let signature, error = lower(g, f, info.signature, id);
    if error != Error.none { return 0, 0, error; }
    let arrow = g.types.node(signature);
    if arrow.tag != wasmty::Tag.function { return 0, 0, g.fail(m, id, "operation of a non-function type"); }
    let operation_id = emit::operationNumber(g.operationSlot(operation));
    if g.s.parallel_readonly && g.s.parallel_aborted { return 0, 0, Error.unsupported; }
    let key = InstanceKey { emit::InstanceKind.operation, 0, operation_id, signature, 0, 0 };
    var instance, present = g.find(key);
    if !present {
        let parameters = g.saveTys([arrow.a]);
        // The operation ID is already shared. Like a partial with no
        // captures, its trampoline needs only a signature and a table slot.
        if g.s.parallel_readonly {
            instance = g.addParallelPartial(key, parameters, arrow.b, Tys {}, m.unit);
        } else {
            let made, error = g.addInstanceWith(key, Env {}, parameters, arrow.b, true, Tys {}, m, id);
            if error != Error.none { return 0, 0, error; }
            instance = made;
        }
    }
    return instance, signature, Error.none;
}
fn operationValue(g: Generator&, f: Fn&, id: u32) -> Val, Error {
    let instance, signature, error = operationTarget(g, f, id);
    if error != Error.none { return neverVal(), error; }
    return makeClosure(g, f, instance, signature, Vals {}, id);
}
// The lowered nominal type naming an effect operation and its arguments, as a
// provider's type names it.
fn operationType(g: Generator&, f: Fn&, identity: types::NominalIdentity, arguments: const TId[:], id: u32) -> Ty, Error {
    let payload = emit::Words { g.s.words.len as u32, (arguments.len + 2) as u32 };
    g.s.words.push(identity.unit);
    g.s.words.push(identity.decl);
    for argument in arguments { g.s.words.push(0); }
    for argument, at in arguments {
        let lowered, error = lower(g, f, argument, id);
        if error != Error.none { return 0, error; }
        g.s.words[payload.start + 2 + at] = lowered;
    }
    return g.types.intern(wasmty::Tag.nominal, g.s.words[payload.start..payload.start + payload.len]);
}
