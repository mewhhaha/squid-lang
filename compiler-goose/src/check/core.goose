// Immutable typed Core. All slices borrow lexical compilation owners.
namespace squid_check_core;
namespace core = squid_check_core;
namespace effects = squid_check_effects;
namespace types = squid_check_types;
namespace err = squid_error;
namespace iface = squid_reuse_principal_interface;
import backend.collection_ops;
import backend.opaque_storage;
import check.capability_flow;
import check.check_packet_owner;
import check.effects;
import check.types;
import parse.ast;
import reuse.principal_interface;
import support.error;
import support.option;
import support.structural_adapters;

import support.structural;
import std;
import support.native;
struct List {
    start: u32 = 0,
    len: u32 = 0
}
struct BindingRef {
    unit: u32 = 0,
    binding: BindingId
}
fn hash(value: BindingRef) -> u64 { return ::hash_combine(::hash(value.unit), ::hash(value.binding)); }
struct Name {
    start: u32 = 0,
    len: u32 = 0
}
struct FieldName {
    symbol: u32,
    spelling: Name
}
enum Tag { invalid, constant, reference, scalar, logical, call, if_value, block_, suite, bind, return_, if_stmt, product, record, construct, project, match_, pattern_bind, update, array, array_op, closure, apply, constructor_function, associated, primitive_function, panic, loop_, break_, type_same, result_associated, type_constructor, operation_value, effect_provider, state_provider, handle, effect_reflection, contract_method, staging, storage, fork_, with_handle, comptime_for, comptime_if, comptime_meta, spark, flat_op, trace, use_batch }
let flat_op_encode: u32 = 0;
let flat_op_decode: u32 = 1;
let flat_op_encode_wire: u32 = 2;
let flat_op_decode_wire: u32 = 3;
let flat_op_encode_batch: u32 = 4;
let flat_op_decode_batch: u32 = 5;
let flat_op_schema_hash: u32 = 6;
let flat_op_kernel_id: u32 = 7;
let flat_op_kernel_binding_hash: u32 = 8;
let flat_op_kernel_ctx_hash: u32 = 9;
let flat_op_kernel_io_hash: u32 = 10;
let flat_op_process_id: u32 = 11;
let flat_op_process_binding_hash: u32 = 12;
let flat_op_kernel_handle: u32 = 13;
let flat_op_process_handle: u32 = 14;
let flat_op_scalar: u32 = 15;

fn flatOpHasOperand(op: u32) -> bool {
    return op <= flat_op_process_binding_hash || op == flat_op_scalar;
}
enum PrimitiveKind { scalar, array }
struct Primitive {
    kind: PrimitiveKind,
    op: Op = Op.none,
    array_op: ArrayOp = squid_backend_collection_ops::Op.length,
    arity: u8
}
enum Op { none, add, sub, mul, div, rem, equal, not_equal, less, less_equal, greater, greater_equal, bit_and, bit_or, bit_xor, shift_left, shift_right, and_, or_, neg, abs, ceil, floor, trunc, sqrt, convert_u32_f32, convert_f32_u32, shift_right_signed, min, max, bit_not, bit_andnot, any_true, all_true, select, shuffle, swizzle, broadcast, bits, from_bits, relaxed_madd, relaxed_nmadd, convert_i32_f32, convert_f32_i32, continue_, not_, numeric_convert, mul_wide, i8x16_splat, i8x16_add, i8x16_sub, i8x16_min_u, i8x16_max_u, i8x16_eq, i8x16_avgr_u, i8x16_bitmask, i8x16_narrow_u, i16x8_splat, i16x8_extend_low_u, i16x8_extend_high_u, i16x8_add, i16x8_sub, i16x8_mul, i16x8_shl, i16x8_shr_u, i16x8_shr_s, i16x8_min_u, i16x8_max_u, i8x16_swizzle, i8x16_ne, i8x16_lt_u, i8x16_gt_u, i8x16_le_u, i8x16_ge_u, trailing_zeros, leading_zeros, popcnt, rotl, rotr, i8x16_popcnt, i8x16_shuffle, i16x8_extadd_pairwise_u, v128_bitcast, crypto_barrier, i8x16_shl, i8x16_shr_u, i8x16_shr_s, i16x8_eq, i16x8_ne, i16x8_lt_u, i16x8_gt_u, i16x8_le_u, i16x8_ge_u, i16x8_bitmask, i16x8_all_true, i8x16_all_true, i32x4_dot_i16x8_s, i32x4_extadd_pairwise_i16x8_u, i8x16_extract_lane_u, i16x8_extract_lane_u, i32x4_bitmask, i8x16_lt_s, i8x16_gt_s, i8x16_le_s, i8x16_ge_s, field_rebind, i64x2_bitmask, i64x2_extend_low_u, i64x2_extend_high_u, i64x2_extmul_low_u, i64x2_extmul_high_u }

fn inverseIntegerComparison(op: Op) -> Op {
    match op {
        less => { return Op.greater_equal; },
        less_equal => { return Op.greater; },
        greater => { return Op.less_equal; },
        greater_equal => { return Op.less; },
        equal => { return Op.not_equal; },
        not_equal => { return Op.equal; },
        _ => { return Op.none; },
    }
}

// The uses of these intrinsics in checking and lowering share one signature.
struct NumericIntrinsic {
    input: u32 = 0,
    output: u32 = 0,
    op: Op = Op.none,
    arity: u8 = 0,
}
fn numericSuffix(name: const u8[:]) -> u32 {
    if name == "u8" { return types::u8_type; }
    if name == "i8" { return types::i8_type; }
    if name == "u16" { return types::u16_type; }
    if name == "i16" { return types::i16_type; }
    if name == "u32" { return types::u32_type; }
    if name == "i32" { return types::i32_type; }
    if name == "u64" { return types::u64_type; }
    if name == "i64" { return types::i64_type; }
    if name == "f32" { return types::f32_type; }
    if name == "f64" { return types::f64_type; }
    return 0;
}
fn numericIntrinsic(name: const u8[:]) -> NumericIntrinsic {
    if name == "@crypto.barrier_u8" {
        return NumericIntrinsic { types::u8_type, types::u8_type, Op.crypto_barrier, 1 };
    }
    if name == "@crypto.barrier_u32" {
        return NumericIntrinsic { types::u32_type, types::u32_type, Op.crypto_barrier, 1 };
    }
    if name == "@crypto.barrier_u64" {
        return NumericIntrinsic { types::u64_type, types::u64_type, Op.crypto_barrier, 1 };
    }
    if name.len < 6 || name[0] != '@' { return NumericIntrinsic {..}; }
    var dot = 1;
    while dot < name.len && name[dot] != '.' { dot++; }
    if dot == name.len { return NumericIntrinsic {..}; }
    let input = numericSuffix(name[1..dot]);
    if input == 0 { return NumericIntrinsic {..}; }
    let member = name[dot+1..];
    let float = input == types::f32_type || input == types::f64_type;
    if member == "trailing_zeros" && (input == types::u32_type || input == types::u64_type) {
        return NumericIntrinsic { input, types::u32_type, Op.trailing_zeros, 1 };
    }
    if member == "leading_zeros" && (input == types::u32_type || input == types::u64_type) {
        return NumericIntrinsic { input, types::u32_type, Op.leading_zeros, 1 };
    }
    if member == "popcnt" && (input == types::u32_type || input == types::u64_type) {
        return NumericIntrinsic { input, types::u32_type, Op.popcnt, 1 };
    }
    if member == "rotl" && (input == types::u32_type || input == types::u64_type) {
        return NumericIntrinsic { input, input, Op.rotl, 2 };
    }
    if member == "rotr" && (input == types::u32_type || input == types::u64_type) {
        return NumericIntrinsic { input, input, Op.rotr, 2 };
    }
    if member == "to_bits" && float {
        let output = if input == types::f32_type { types::u32_type } else { types::u64_type };
        return NumericIntrinsic { input, output, Op.bits, 1 };
    }
    if member == "from_bits" && float {
        let bits = if input == types::f32_type { types::u32_type } else { types::u64_type };
        return NumericIntrinsic { bits, input, Op.from_bits, 1 };
    }
    if member.len > 3 && member[..3] == "to_" {
        let output = numericSuffix(member[3..]);
        if output != 0 { return NumericIntrinsic { input, output, Op.numeric_convert, 1 }; }
    }
    // Existing U32/F32 intrinsics are recognized before this lookup.
    if input == types::u32_type || input == types::f32_type { return NumericIntrinsic {..}; }
    let signed = input == types::i8_type || input == types::i16_type || input == types::i32_type || input == types::i64_type;
    if member == "add" { return NumericIntrinsic { input, input, Op.add, 2 }; }
    if member == "sub" { return NumericIntrinsic { input, input, Op.sub, 2 }; }
    if member == "mul" { return NumericIntrinsic { input, input, Op.mul, 2 }; }
    if member == "div" { return NumericIntrinsic { input, input, Op.div, 2 }; }
    if member == "rem" && !float { return NumericIntrinsic { input, input, Op.rem, 2 }; }
    if member == "eq" { return NumericIntrinsic { input, types::boolean, Op.equal, 2 }; }
    if member == "ne" { return NumericIntrinsic { input, types::boolean, Op.not_equal, 2 }; }
    if member == "lt" { return NumericIntrinsic { input, types::boolean, Op.less, 2 }; }
    if member == "le" { return NumericIntrinsic { input, types::boolean, Op.less_equal, 2 }; }
    if member == "gt" { return NumericIntrinsic { input, types::boolean, Op.greater, 2 }; }
    if member == "ge" { return NumericIntrinsic { input, types::boolean, Op.greater_equal, 2 }; }
    if member == "bit_and" && !float { return NumericIntrinsic { input, input, Op.bit_and, 2 }; }
    if member == "bit_or" && !float { return NumericIntrinsic { input, input, Op.bit_or, 2 }; }
    if member == "bit_xor" && !float { return NumericIntrinsic { input, input, Op.bit_xor, 2 }; }
    if member == "bit_not" && !float { return NumericIntrinsic { input, input, Op.bit_not, 1 }; }
    if member == "shl" && !float { return NumericIntrinsic { input, input, Op.shift_left, 2 }; }
    if member == "shr" && !float { return NumericIntrinsic { input, input, Op.shift_right, 2 }; }
    if member == "neg" && (float || signed) { return NumericIntrinsic { input, input, Op.neg, 1 }; }
    if member == "abs" { return NumericIntrinsic { input, input, Op.abs, 1 }; }
    if member == "sqrt" && float { return NumericIntrinsic { input, input, Op.sqrt, 1 }; }
    if member == "floor" && float { return NumericIntrinsic { input, input, Op.floor, 1 }; }
    if member == "ceil" && float { return NumericIntrinsic { input, input, Op.ceil, 1 }; }
    if member == "trunc" && float { return NumericIntrinsic { input, input, Op.trunc, 1 }; }
    if member == "min" && float { return NumericIntrinsic { input, input, Op.min, 2 }; }
    if member == "max" && float { return NumericIntrinsic { input, input, Op.max, 2 }; }
    return NumericIntrinsic {..};
}

// Block variants after ordinary function, region and do blocks.
let capture_block:u32=3;
let ensure_block:u32=4;
let abort_transfer:u32=1;

// Only for primitive operands, after ruling out user dispatch.
fn isSafeNonTrappingOp(op_: Op) -> bool {
    match op_ {
        add, sub, mul, equal, not_equal, less, less_equal, greater, greater_equal,
        bit_and, bit_or, bit_xor, shift_left, shift_right, shift_right_signed,
        and_, or_, neg, abs, ceil, floor, trunc, sqrt, convert_u32_f32, convert_i32_f32,
        min, max, bit_not, bit_andnot, not_ => { return true; },
        _ => { return false; },
    }
}

// bind: a = the name's binding, b = its value, c = 1 when `:=` rebinds it.
struct Node {
    tag: Tag,
    op: Op = Op.none,
    ty: types::Id = 0,
    a: u32 = 0,
    b: u32 = 0,
    c: u32 = 0,
    borrow: u32 = 0
}
struct Parameter {
    binding: BindingId,
    ty: types::Id,
    span: Span,
    inferred: bool = false
}
struct Binding {
    capability_parameters: squid_check_capability_flow::Parameters = squid_check_capability_flow::Parameters {..},
    private: bool = false,
    initializer: Id = 0,
    kind: squid_check_check::Kind,
    ty: types::Id,
    scheme: types::Scheme,
    public_variables: types::List = types::List {..},
    public_rows: types::List = types::List {..},
    has_explicit: bool = false,
    body_id: BodyId = 0,
    target: BindingRef,
    span: Span
}
struct RuntimeName {
    binding: BindingId,
    point: u32
}
struct DeclarationDependencies {
    references: List = List {..},
    members: List = List {..},
    runtime_metadata: Id = 0
}
struct DependencyMember {
    name: u32 = 0,
    operator: types::Operator = types::Operator.none
}
struct ErasedDeclarationReference {
    node: Id,
    target: BindingRef
}
struct Body {
    binding: BindingId = 0,
    root: Id = 0,
    parameters: List = List {..},
    scheme: types::Scheme = types::Scheme {..},
    closed_rows: types::List = types::List {..},
    span: Span = Span { start: 0, end: 0 , ..},
    declaration_name: Name = Name {..},
    export_name: Name = Name {..},
    exported: bool = false,
    runtime: bool = false,
    is_function: bool = false,
    is_kernel: bool = false,
    test_kind: u8 = 0,
    test_name: Name = Name {..},
    test_line: u32 = 0,
    // For an implementation's member with type parameters: which of its
    // results hold a part of an input, in the form of `Node.borrow`.
    lent_result: u32 = 0
}
struct CallInfo {
    target: BindingRef,
    callee_type: types::Id,
    // Bit i: the callee takes over its parameter i (`own`).
    own: u32 = 0
}
struct Call {
    target: BindingRef,
    callee_type: types::Id,
    arguments: const Id[:],
    own: u32 = 0
}
// A step in the search for inputs that a result can hold. It counts if call
// or selection `test` preserves the loan of `argument`, or without a test.
// `argument` without a test is a read: one value gets into both states. With
// two equal states `test` is the call that the value is given to.
struct LoanEdge { from: u32, to: u32, test: Id = 0, argument: Id = 0 }
struct Merge {
    node: Id,
    result: BindingId,
    then_binding: BindingId,
    else_binding: BindingId
}
struct Obligation {
    ty: types::Id,
    kind: types::ObligationKind,
    span: Span,
    name: u32 = 0,
    result: types::Id = 0,
    other: types::Id = 0,
    signature: types::Id = 0,
    operator: types::Operator = types::Operator.none,
    identity: types::NominalIdentity = types::NominalIdentity { unit: 0, decl: 0 , ..},
    explicit: bool = false,
    qualification_span: squid_support::Option<Span>   = squid_support::Option<Span> { false, default<Span>() , ..},
    qualification_unit: u32 = 0,
    diagnostic_name: Name = Name {..}
}
struct Associated {
    identity: types::NominalIdentity,
    member: u32,
    operator: types::Operator,
    target: BindingRef
}
struct Nominal {
    affine: bool = false,
    has_usage: bool = false,
    closed_storage: bool = false,
    private: bool = false,
    is_opaque: bool = false,
    storage: squid_backend_opaque_storage::Storage = squid_backend_opaque_storage::Storage {..},
    diagnostic_name: Name = Name {..},
    diagnostic_origin: Name = Name {..},
    identity: types::NominalIdentity,
    parameters: types::List,
    variables: types::List,
    constructors: List,
    packed_width: u8 = 0
}
struct OperationName {
    identity: types::NominalIdentity,
    diagnostic_name: Name = Name {..},
    diagnostic_origin: Name = Name {..},
    variables: types::List = types::List {..},
    parameters: types::List = types::List {..},
    parameter: types::Id = 0,
    result: types::Id = 0
}
struct Constructor {
    identity: types::NominalIdentity,
    nominal: u32,
    tag: u32,
    scheme: types::Scheme,
    payload: types::Id,
    name: u32 = 0
}
struct TypeTag {
    nominal: types::NominalIdentity,
    constructor_tag: u32 = 0,
    field_name: u32 = 0,
    has_default: bool = false,
    value: Id = 0,
    ty: types::Id = 0
}
// Checked algebraic/relational representation invariant declared with `@[invariant(...)]`.
// Slot indices (`0..field_count-1`) name constructor payload fields directly (0xffffffff = constant)
// so invariants stay invariant across dependency relinking.
struct Invariant {
    nominal_index: u32 = 0,
    ctor_tag: u32 = 0,
    lhs_slot: u32 = 0xffffffff,
    lhs_const: u32 = 0,
    rhs1_slot: u32 = 0xffffffff,
    rhs1_const: u32 = 0,
    rhs2_slot: u32 = 0xffffffff,
    rhs2_const: u32 = 0,
    rhs2_shift: u32 = 0,
    cmp_op: u8 = 0,
    rhs_op: u8 = 0,
    lhs_is_len: bool = false,
    rhs1_is_len: bool = false,
    rhs2_is_len: bool = false
}
struct ProjectionVariant {
    tag: u32,
    field: u32
}
// `Node.borrow` records which receivers and inputs may be borrowed after
// specialization. See check/borrowed_receivers.goose.
let not_borrowed: u32 = 0;
let is_borrowed: u32 = 1;
let unavailable_receiver: u32 = 2;
// The function relies on this member call giving a value of its own. The
// second is an unavailable receiver as well.
let fresh_result: u32 = 3;
let fresh_unavailable: u32 = 4;
// On a reference to a value of the function's own whose type is open: it is
// read again later, or this read runs more than once for the same value.
let read_again: u32 = 5;
let read_repeatedly: u32 = 6;
// On one that a function gets which does not take it over, but whose result
// can hold it, any number of times.
let read_lent: u32 = 7;
// An observation passed alongside its owner must have no storage or
// captures when the caller supplies its type.
let read_plain: u32 = 8;
// Plus a place in `extra`. See `borrowedIf`.
let conditional_borrow: u32 = 9;
// The first word of a mark in `extra` that says `fresh_result` too.
let fresh_word: u32 = 0xffffffff;
struct Projection {
    nominal: types::NominalIdentity,
    field: u32 = 0,
    source_type: types::Id,
    result_type: types::Id,
    variants: List,
    diagnostic_point: u32 = 0
}
enum PatternTag { invalid, wildcard, bind, constant, value, product, constructor, record_payload, collection }
struct Pattern {
    tag: PatternTag,
    ty: types::Id = 0,
    a: u32 = 0,
    b: u32 = 0,
    c: u32 = 0,
    span: Span = Span { start: 0, end: 0 , ..}
}
struct PatternRow {
    patterns: List
}
struct MatchArm {
    rows: List,
    guard_: Id = 0,
    body: Id,
    span: Span
}
struct MatchInfo {
    inputs: List,
    arms: List,
    statement: bool = false
}
enum UpdateKind { field, index, comptime_field }
struct UpdateStep {
    kind: UpdateKind,
    projection: u32 = 0,
    index: Id = 0,
    source_type: types::Id,
    result_type: types::Id
}
struct UpdateInfo {
    root: Id,
    path: List,
    value: Id,
    self_binding: BindingId,
    selectors: List = List {..}
}
struct ClosureInfo {
    qualifier: BindingId = 0,
    body: Id,
    parameter: Parameter,
    captures: List,
    function_type: types::Id = 0,
    closed_rows: types::List = types::List {..}
}
struct OperationValue {
    identity: types::NominalIdentity,
    arguments: types::List,
    signature: types::Id,
    witness: Id = 0,
    witness_result: types::Id = 0,
    instance: types::NominalIdentity = types::NominalIdentity { unit: 0, decl: 0 , ..},
    capability: Id = 0
}
struct HandleEffects {
    node: Id,
    first: types::Id,
    second: types::Id = 0,
    extended: effects::Id,
    residual: effects::Id
}
enum LoopKind { forever, range, array, update_ }
struct LoopCarry {
    incoming: BindingId,
    iteration: BindingId,
    backedge: BindingId,
    outgoing: BindingId
}
struct LoopInfo {
    kind: LoopKind,
    first: Id = 0,
    end: Id = 0,
    pattern: PatternId = 0,
    body: Id,
    carries: List = List {..},
    can_exit: bool = false
}
struct SparkInfo {
    is_range: bool = false,
    is_parallel: bool = false,
    source: Id = 0,
    end: Id = 0,
    pattern: PatternId = 0,
    body: Id = 0,
    init: Id = 0,
    combine: Id = 0,
    captures: List = List {..}
}
struct KernelDecl {
    name: Name = Name {..},
    binding: BindingId = 0,
    has_context: bool = false,
    prepare_target: BindingRef = BindingRef { binding: 0, .. },
    run_target: BindingRef = BindingRef { binding: 0, .. },
    ctx_type: types::Id = 0,
    prepared_type: types::Id = 0,
    item_type: types::Id = 0,
    out_type: types::Id = 0,
    span: Span = Span { start: 0, end: 0, .. }
}
struct ProcessDecl {
    name: Name = Name {..},
    binding: BindingId = 0,
    init_target: BindingRef = BindingRef { binding: 0, .. },
    step_target: BindingRef = BindingRef { binding: 0, .. },
    config_type: types::Id = 0,
    state_type: types::Id = 0,
    cmd_type: types::Id = 0,
    reply_type: types::Id = 0,
    span: Span = Span { start: 0, end: 0, .. }
}
enum Code { unchecked, unsupported, unresolved_binding, invalid_call, complexity, aliased_update, spent_value, own_argument, own_function_value, result_not_owned, lent_result_value, kept_value, parallel_mutable_capture, stream_escape, stream_state, loop_ownership, outer_update }
struct Diagnostic {
    code: Code,
    span: Span
}
struct EffectRows {
    rows: const effects::Row[:] = default<const effects::Row[:]>(),
    labels: const effects::Label[:] = default<const effects::Label[:]>(),
    variable_count: u32 = 0
}
struct Contract {
    private: bool,
    identity: types::NominalIdentity,
    name: u32,
    parameters: types::List,
    variables: types::List,
    row_variables: types::List,
    predicates: types::List,
    members: types::List,
    requires_implementation: bool,
    row_parameter_names: types::List = types::List {..},
    row_parameters: types::List = types::List {..}
}
struct Types {
    owner_id: u64 = 0,
    nodes: const types::Node[:],
    extra: const types::Id[:],
    effects: EffectRows = EffectRows {..},
    operations: const types::Operation[:] = default<const types::Operation[:]>(),
}
struct Module {
    owner_id: u64 = 0,
    field_names: FieldName[:] = default<FieldName[:]>(),
    runtime_names: RuntimeName[:] = default<RuntimeName[:]>(),
    source_names: RuntimeName[:] = default<RuntimeName[:]>(),
    declaration_dependencies: DeclarationDependencies[:] = default<DeclarationDependencies[:]>(),
    dependency_references: BindingRef[:] = default<BindingRef[:]>(),
    dependency_members: DependencyMember[:] = default<DependencyMember[:]>(),
    erased_declaration_references: ErasedDeclarationReference[:] = default<ErasedDeclarationReference[:]>(),
    tag_calls: Id[:] = default<Id[:]>(),
    unit: u32 = 0,
    types: Types,
    nodes: Node[:],
    spans: Span[:],
    extra: Id[:],
    bindings: Binding[:],
    bodies: Body[:],
    parameters: Parameter[:],
    references: BindingRef[:],
    calls: CallInfo[:],
    merges: Merge[:],
    merge_ranges: List[:],
    names: u8[:],
    obligations: Obligation[:],
    nominals: Nominal[:] = default<Nominal[:]>(),
    operation_names: OperationName[:] = default<OperationName[:]>(),
    constructors: Constructor[:] = default<Constructor[:]>(),
    projections: Projection[:] = default<Projection[:]>(),
    projection_variants: ProjectionVariant[:] = default<ProjectionVariant[:]>(),
    patterns: Pattern[:] = default<Pattern[:]>(),
    pattern_rows: PatternRow[:] = default<PatternRow[:]>(),
    match_arms: MatchArm[:] = default<MatchArm[:]>(),
    matches: MatchInfo[:] = default<MatchInfo[:]>(),
    updates: UpdateInfo[:] = default<UpdateInfo[:]>(),
    update_steps: UpdateStep[:] = default<UpdateStep[:]>(),
    closures: ClosureInfo[:] = default<ClosureInfo[:]>(),
    associated: Associated[:] = default<Associated[:]>(),
    contracts: Contract[:] = default<Contract[:]>(),
    contract_members: ContractMember[:] = default<ContractMember[:]>(),
    implementations: Implementation[:] = default<Implementation[:]>(),
    implementation_members: ImplementationMember[:] = default<ImplementationMember[:]>(),
    member_templates: MemberTemplate[:] = default<MemberTemplate[:]>(),
    primitives: Primitive[:] = default<Primitive[:]>(),
    loops: LoopInfo[:] = default<LoopInfo[:]>(),
    loop_carries: LoopCarry[:] = default<LoopCarry[:]>(),
    operation_values: OperationValue[:] = default<OperationValue[:]>(),
    handle_effects: HandleEffects[:] = default<HandleEffects[:]>(),
    dispatch_signatures: types::Id[:] = default<types::Id[:]>(),
    type_tags: TypeTag[:] = default<TypeTag[:]>(),
    invariants: Invariant[:] = default<Invariant[:]>(),
    sparks: SparkInfo[:] = default<SparkInfo[:]>(),
    kernels: KernelDecl[:] = default<KernelDecl[:]>(),
    processes: ProcessDecl[:] = default<ProcessDecl[:]>(),
    diagnostics: Diagnostic[:],
    body_lowerings: i64
}
type Id = u32;
type BindingId = u32;
type BodyId = u32;
type PatternId = u32;
type Span = squid_parse_ast::Span;
type ArrayOp = squid_backend_collection_ops::Op;
type ContractMember = iface::ContractMember;
type Implementation = iface::Implementation;
type ImplementationMember = iface::ImplementationMember;
type MemberTemplate = iface::MemberTemplate;
fn message(self_: Diagnostic) -> const u8[:] {
    match self_.code {
        unchecked => { return "Typed core requires successful semantic checking"; },
        unsupported => { return "This checked form is not implemented in the typed core"; },
        unresolved_binding => { return "Typed expression has no resolved binding identity"; },
        invalid_call => { return "Typed core requires a resolved named call or compiler primitive"; },
        complexity => { return "Typed core exceeds its nesting or table limit"; },
        aliased_update => { return "This := writes through storage that something else may still observe; take values.copy first to keep the old value, or end earlier borrows before updating"; },
        spent_value => { return "This value was given away, to an `own` parameter or into the function's result, so it is no longer this name's; use what the call returned, or give away values.copy of it to keep this one"; },
        own_argument => { return "An `own` parameter takes a value that nothing else holds: a fresh value, or a local that alone holds it and, inside a loop, was bound in the same iteration; pass values.copy of it otherwise"; },
        result_not_owned => { return "Return a fresh value or a local that owns its contents. Take the input with `own` or copy the shared part. For an array of rows, `rows.copy` copies each row too."; },
        lent_result_value => { return "This function value may return or keep a borrowed array. Call the reader directly, or provide a callback that copies the result or takes ownership of its input."; },
        kept_value => { return "What is stored here is kept by something this function does not own, so it must be a value nothing else holds: store values.copy of it, or take the parameter it comes from with `own`"; },
        own_function_value => { return "A function that takes over a parameter must be given all its arguments in one call; given only some, it would hold that value for any number of calls"; },
        stream_state => { return "A consumer can keep borrowed items in the stream state. Use `produce` or keep the state type generic and pass it only to the consumer."; },
        loop_ownership => { return "This loop gets its items from a producer, or may in a generic function, and a producer takes over every value the loop updates. A borrowed parameter or a local that something else holds cannot be given away: update a local copy of the part that changes and rebuild the value after the loop, or mark the parameter `own`. If the parameter is a plain number, annotate its type"; },
        outer_update => { return "This changes an array from outside a block that keeps its own scope, such as `do:`, so the change would show under the outer name. Return the new value from the block and bind it outside, or start with values.copy inside the block"; },
        stream_escape => { return "A stream or a function that captures it can run only once. Use it locally, collect the items, or create a fresh stream inside the callback."; },
        parallel_mutable_capture => { return "A parallel spark or par_reduce can only capture frozen (*T), borrowed view (&[T]), or scalar values, not mutable owners"; },
    }
}
inline fn node(self_: const EffectRows&, id: effects::Id) -> effects::Row {
    if id == 0 && self_.rows.len == 0 { return effects::Row {..}; }
    return self_.rows[id];
}
inline fn list(self_: const EffectRows&, span: effects::List) -> const effects::Label[:] { return self_.labels[span.start..span.start + span.len]; }
inline fn node(self_: const Types&, id: types::Id) -> types::Node { return self_.nodes[id]; }
fn withoutForall(self_: const Types&, id: types::Id) -> types::Id, err::Error {
    var current = id; var depth: i64 = 0;
    while self_.node(current).tag == types::Tag.forall || self_.node(current).tag == types::Tag.usage {
        if depth == 128 { return 0, err::Error.core_limit; }
        depth += 1; current = self_.node(current).a;
    }
    return current, err::Error.none;
}
inline fn head(self_: const Types&, id: types::Id, at: types::Cursor) -> types::Id { return id; }
inline fn list(self_: const Types&, span: types::List) -> const types::Id[:] { return self_.extra[span.start..span.start + span.len]; }
inline fn projectionMember(self_: const Types&, value: types::Node) -> u32 { return self_.extra[value.c + 1 + self_.extra[value.c]]; }
inline fn nominalArguments(self_: const Types&, value: types::Node) -> const types::Id[:] {
    assert(value.tag == types::Tag.nominal || value.tag == types::Tag.projection || value.tag == types::Tag.instance_selection);
    return self_.extra[value.c + 1..value.c + 1 + self_.extra[value.c]];
}
inline fn recordField(self_: const Types&, value: types::Node, index: i64) -> types::Field {
    assert(value.tag == types::Tag.record && index < value.b);
    return types::Field { self_.extra[value.a + index * 2], self_.extra[value.a + index * 2 + 1] , ..};
}
inline fn row(self_: const Types&, id: effects::Id) -> effects::Row { return self_.effects.node(id); }
inline fn rowLabels(self_: const Types&, id: effects::Id) -> const effects::Label[:] { return self_.effects.list(self_.row(id).labels); }
inline fn operation(self_: const Types&, label: effects::Label) -> types::Operation { return self_.operations[label]; }
inline fn operationArguments(self_: const Types&, label: effects::Label) -> const types::Id[:] { return self_.list(self_.operation(label).arguments); }
inline fn node(self_: const Module&, id: Id) -> Node { return self_.nodes[id]; }
inline fn span(self_: const Module&, id: Id) -> Span { return self_.spans[id]; }
inline fn typeOf(self_: const Module&, id: Id) -> types::Id { return self_.nodes[id].ty; }
inline fn operationValue(self_: const Module&, id: Id) -> OperationValue {
    assert(self_.node(id).tag == Tag.operation_value); return self_.operation_values[self_.node(id).a];
}
inline fn operationValueArguments(self_: const Module&, id: Id) -> const types::Id[:] { return self_.types.list(self_.operationValue(id).arguments); }
inline fn dispatchSignature(self_: const Module&, id: Id) -> types::Id {
    if self_.dispatch_signatures.len == 0 { return 0; } return self_.dispatch_signatures[id];
}
fn children(self_: const Module&, id: Id) -> const Id[:] {
    let value = self_.node(id);
    match value.tag {
        block_, suite, use_batch, product, record, array, array_op, storage => { return self_.extra[value.a..value.a + value.b]; },
        call, contract_method, break_, with_handle => { return self_.extra[value.b..value.b + value.c]; },
        _ => { return self_.extra[..0]; },
    }
}
fn call(self_: const Module&, id: Id) -> Call {
    let value = self_.node(id); assert(value.tag == Tag.call); let target = self_.calls[value.a];
    return Call { target.target, target.callee_type, self_.children(id), target.own, ..};
}
inline fn reference(self_: const Module&, id: Id) -> BindingRef { assert(self_.node(id).tag == Tag.reference); return self_.references[self_.node(id).a]; }
inline fn binding(self_: const Module&, id: BindingId) -> Binding { return self_.bindings[id]; }
inline fn body(self_: const Module&, id: BindingId) -> const Body? {
    let body_id = self_.bindings[id].body_id; if body_id == 0 { return null; } return self_.bodies[body_id];
}
inline fn bodyParameters(self_: const Module&, value: const Body&) -> const Parameter[:] { return self_.parameters[value.parameters.start..value.parameters.start + value.parameters.len]; }
inline fn branchMerges(self_: const Module&, id: Id) -> const Merge[:] {
    if self_.merge_ranges.len == 0 { return self_.merges[..0]; }
    let range = self_.merge_ranges[id];
    return self_.merges[range.start..range.start + range.len];
}
fn loopInfo(self_: const Module&, id: Id) -> LoopInfo { let value = self_.node(id); assert(value.tag == Tag.loop_); return self_.loops[value.a]; }
fn loopCarries(self_: const Module&, id: Id) -> const LoopCarry[:] { let range = self_.loopInfo(id).carries; return self_.loop_carries[range.start..range.start + range.len]; }
// A cursor step may bind the result of next before unpacking it, or
// unpack the call directly. Consumers still prove the callee and the carry.
struct IteratorStep {
    next_expr: Id = 0,
    pattern_bind: Id = 0,
    item: BindingId = 0, // zero for a discarded item
    rest: BindingId = 0,
    update_index: i64 = 0,
}

// Only the active constructor's payload crosses a nonlocal return.
// In particular, $Nothing never retains its type argument.
fn activePayload(m: const Module&, value: Id) -> Id {
    var payload = value;
    while payload != 0 && m.node(payload).tag == Tag.construct { payload = m.node(payload).b; }
    return payload;
}
fn localBinding(m: const Module&, id: Id) -> BindingId {
    if id == 0 || m.node(id).tag != Tag.reference { return 0; }
    let ref = m.reference(id);
    return if ref.unit == 0 || ref.unit == m.unit { ref.binding } else { 0 };
}

// Match a positional unpack that selects exactly one column. The
// other elements must be wildcards. Both the ownership and inlining
// proofs need the same selection and the same single read of the input.
// Return the column index, selected binding, yield and input reference.
fn tupleColumn(m: const Module&, id: u32) -> i64, u32, u32, u32 {
    let n = m.node(id);
    if n.tag != core::Tag.comptime_for || m.extra[n.c + 2] != 3 || m.extra[n.c + 1] != 0 ||
        m.node(n.b).tag != core::Tag.block_ { return -1, 0, 0, 0; }
    let stmts = m.children(n.b);
    if stmts.len != 2 { return -1, 0, 0, 0; }
    let pat = m.node(stmts[0]);
    let ret = m.node(stmts[1]);
    if pat.tag != core::Tag.pattern_bind || pat.c != 0 || m.pattern(pat.a).tag != core::PatternTag.product ||
        ret.tag != core::Tag.return_ || ret.b != n.b { return -1, 0, 0, 0; }
    let field = m.node(pat.b);
    if field.tag != core::Tag.comptime_meta || field.c != 0 || field.b != n.a ||
        m.localBinding(field.a) == 0 { return -1, 0, 0, 0; }
    var selected = ret.a;
    if m.node(selected).tag == core::Tag.call {
        let args = m.call(selected).arguments;
        if args.len != 1 { return -1, 0, 0, 0; }
        selected = args[0];
    }
    let name = m.localBinding(selected);
    var index:i64 = -1;
    if name != 0 {
        for child, i in m.patternChildren(pat.a) {
            let item = m.pattern(child);
            if item.tag == core::PatternTag.wildcard { continue; }
            if item.tag != core::PatternTag.bind || item.a != name || index >= 0 { return -1, 0, 0, 0; }
            index = i;
        }
    }
    return index, name, ret.a, field.a;
}

fn iteratorStep(m: const Module&, stmts: const Id[:]) -> IteratorStep {
    if stmts.len < 2 { return IteratorStep {}; }
    let first = m.node(stmts[0]);
    let named = first.tag == Tag.bind;
    let at: i64 = if named { 1 } else { 0 };
    if at + 1 >= stmts.len { return IteratorStep {}; }
    let unpack = m.node(stmts[at]);
    if unpack.tag != Tag.pattern_bind || (named && m.localBinding(unpack.b) != first.a) {
        return IteratorStep {};
    }
    let pat = m.pattern(unpack.a);
    if pat.tag != PatternTag.constructor || pat.b == 0 ||
        m.pattern(pat.b).tag != PatternTag.product { return IteratorStep {}; }
    let pair = m.patternChildren(pat.b);
    if pair.len != 2 { return IteratorStep {}; }
    let item = m.pattern(pair[0]);
    let rest = m.pattern(pair[1]);
    if (item.tag != PatternTag.bind && item.tag != PatternTag.wildcard) ||
        rest.tag != PatternTag.bind { return IteratorStep {}; }
    return IteratorStep {
        next_expr: first.b, pattern_bind: stmts[at],
        item: if item.tag == PatternTag.bind { item.a } else { 0 },
        rest: rest.a, update_index: at + 1,
    };
}

fn sparkInfo(self_: const Module&, id: Id) -> SparkInfo { let value = self_.node(id); assert(value.tag == Tag.spark); return self_.sparks[value.a]; }
fn sparkExtraDimCount(self_: const Module&, id: Id) -> i64 { let value = self_.node(id); assert(value.tag == Tag.spark); return value.c as i64; }
fn sparkExtraDimStart(self_: const Module&, id: Id, dim: i64) -> Id { let value = self_.node(id); assert(value.tag == Tag.spark); return self_.extra[value.b + (dim as u32) * 3]; }
fn sparkExtraDimEnd(self_: const Module&, id: Id, dim: i64) -> Id { let value = self_.node(id); assert(value.tag == Tag.spark); return self_.extra[value.b + (dim as u32) * 3 + 1]; }
fn sparkExtraDimPattern(self_: const Module&, id: Id, dim: i64) -> PatternId { let value = self_.node(id); assert(value.tag == Tag.spark); return self_.extra[value.b + (dim as u32) * 3 + 2]; }
fn sparkCaptures(self_: const Module&, id: Id) -> const BindingId[:] { let range = self_.sparkInfo(id).captures; return self_.extra[range.start..range.start + range.len]; }
fn breakValues(self_: const Module&, id: Id) -> const Id[:] { assert(self_.node(id).tag == Tag.break_); return self_.children(id); }
inline fn name(self_: const Module&, range: Name) -> const u8[:] { return self_.names[range.start..range.start + range.len]; }
fn fieldSpelling(self_: const Module&, symbol: u32) -> squid_support::Option<const u8[:]> {
    var low: i64 = 0; var high = self_.field_names.len;
    while low < high {
        let middle = low + (high - low) / 2; let value = self_.field_names[middle];
        if value.symbol < symbol { low = middle + 1; } else if value.symbol > symbol { high = middle; }
        else { return squid_support::some<const u8[:]>(self_.name(value.spelling)); }
    }
    return squid_support::none<const u8[:]>();
}
inline fn nominal(self_: const Module&, index: u32) -> Nominal { return self_.nominals[index]; }
inline fn nominalConstructors(self_: const Module&, index: u32) -> const u32[:] { let range = self_.nominals[index].constructors; return self_.extra[range.start..range.start + range.len]; }
inline fn constructor(self_: const Module&, index: u32) -> Constructor { return self_.constructors[index]; }
inline fn recordDestinations(self_: const Module&, id: Id) -> const u32[:] { let value = self_.node(id); assert(value.tag == Tag.record); return self_.extra[value.c..value.c + value.b]; }
inline fn projection(self_: const Module&, index: u32) -> Projection { return self_.projections[index]; }
// Alternatives terminated by 0. A project checks its receiver. Elsewhere
// each alternative starts with the input to check. The rest are pairs
// (selector, argument), with a zero argument for a member receiver.
// All selectors on a path must preserve the borrow.
fn borrowedIf(self_: const Module&, mark: u32) -> const u32[:] {
    if mark < conditional_borrow { return self_.extra[..0]; }
    let start = mark - conditional_borrow;
    return self_.extra[start + 1..start + 1 + self_.extra[start]];
}
fn freshResult(self_: const Module&, mark: u32) -> bool {
    if mark < conditional_borrow { return mark == fresh_result || mark == fresh_unavailable; }
    let words = self_.borrowedIf(mark);
    return words.len != 0 && words[0] == fresh_word;
}
inline fn projectionVariants(self_: const Module&, index: u32) -> const ProjectionVariant[:] { let range = self_.projections[index].variants; return self_.projection_variants[range.start..range.start + range.len]; }
inline fn pattern(self_: const Module&, id: PatternId) -> Pattern { return self_.patterns[id]; }
fn patternChildren(self_: const Module&, id: PatternId) -> const PatternId[:] { let value = self_.pattern(id); assert(value.tag == PatternTag.product || value.tag == PatternTag.collection); return self_.extra[value.a..value.a + value.b]; }
fn matchInfo(self_: const Module&, id: Id) -> MatchInfo { let value = self_.node(id); assert(value.tag == Tag.match_); return self_.matches[value.a]; }
fn matchInputs(self_: const Module&, id: Id) -> const Id[:] { let range = self_.matchInfo(id).inputs; return self_.extra[range.start..range.start + range.len]; }
fn matchArms(self_: const Module&, id: Id) -> const MatchArm[:] { let range = self_.matchInfo(id).arms; return self_.match_arms[range.start..range.start + range.len]; }
fn armRows(self_: const Module&, arm: MatchArm) -> const PatternRow[:] { return self_.pattern_rows[arm.rows.start..arm.rows.start + arm.rows.len]; }
fn rowPatterns(self_: const Module&, row: PatternRow) -> const PatternId[:] { return self_.extra[row.patterns.start..row.patterns.start + row.patterns.len]; }
fn updateInfo(self_: const Module&, id: Id) -> UpdateInfo { let value = self_.node(id); assert(value.tag == Tag.update); return self_.updates[value.a]; }
fn updatePath(self_: const Module&, id: Id) -> const u32[:] { let range = self_.updateInfo(id).path; return self_.extra[range.start..range.start + range.len]; }
fn updateSelectors(self_: const Module&, id: Id) -> const UpdateStep[:] { let range = self_.updateInfo(id).selectors; return self_.update_steps[range.start..range.start + range.len]; }
// Plain record writes use a projection path. Writes through storage
// use selectors so that fields and indices can be interleaved.
fn updateRootField(m: const Module&, id: Id) -> u32 {
    let steps = m.updateSelectors(id);
    if steps.len != 0 {
        if steps[0].kind != UpdateKind.field { return 0; }
        return m.projection(steps[0].projection).field;
    }
    let path = m.updatePath(id);
    return if path.len == 0 { 0 } else { m.projection(path[0]).field };
}

fn arrayOperation(self_: const Module&, id: Id) -> ArrayOp {
    let value = self_.node(id); assert(value.tag == Tag.array_op);
    let operation, error = squid_backend_collection_ops::opFromCode(value.c);
    assert(error == err::Error.none); return operation;
}
inline fn closure(self_: const Module&, id: Id) -> ClosureInfo { let value = self_.node(id); assert(value.tag == Tag.closure); return self_.closures[value.a]; }
inline fn closureCaptures(self_: const Module&, id: Id) -> const BindingId[:] { let range = self_.closure(id).captures; return self_.extra[range.start..range.start + range.len]; }
fn primitive(self_: const Module&, id: Id) -> Primitive { let value = self_.node(id); assert(value.tag == Tag.primitive_function); return self_.primitives[value.a]; }
fn panicMessage(self_: const Module&, id: Id) -> const u8[:] { let value = self_.node(id); assert(value.tag == Tag.panic); return self_.name(Name { value.a, value.b , ..}); }

fn tagCode(value: Tag) -> u32 {
    match value {
        invalid => { return 0; },
        constant => { return 1; },
        reference => { return 2; },
        scalar => { return 3; },
        logical => { return 4; },
        call => { return 5; },
        if_value => { return 6; },
        block_ => { return 7; },
        suite => { return 8; },
        bind => { return 9; },
        return_ => { return 10; },
        if_stmt => { return 11; },
        product => { return 12; },
        record => { return 13; },
        construct => { return 14; },
        project => { return 15; },
        match_ => { return 16; },
        pattern_bind => { return 17; },
        update => { return 18; },
        array => { return 19; },
        array_op => { return 20; },
        closure => { return 21; },
        apply => { return 22; },
        constructor_function => { return 23; },
        associated => { return 24; },
        primitive_function => { return 25; },
        panic => { return 26; },
        loop_ => { return 27; },
        break_ => { return 28; },
        type_same => { return 29; },
        result_associated => { return 30; },
        type_constructor => { return 31; },
        operation_value => { return 32; },
        effect_provider => { return 33; },
        state_provider => { return 34; },
        handle => { return 35; },
        effect_reflection => { return 36; },
        contract_method => { return 37; },
        staging => { return 38; },
        storage => { return 39; },
        fork_ => { return 40; },
        with_handle => { return 41; },
        comptime_for => { return 42; },
        comptime_if => { return 43; },
        comptime_meta => { return 44; },
        spark => { return 45; },
        flat_op => { return 46; },
        trace => { return 47; },
        use_batch => { return 48; },
    }
}
fn tagFromCode(code: u32) -> Tag, err::Error {
    match code {
        0 => { return Tag.invalid, err::Error.none; },
        1 => { return Tag.constant, err::Error.none; },
        2 => { return Tag.reference, err::Error.none; },
        3 => { return Tag.scalar, err::Error.none; },
        4 => { return Tag.logical, err::Error.none; },
        5 => { return Tag.call, err::Error.none; },
        6 => { return Tag.if_value, err::Error.none; },
        7 => { return Tag.block_, err::Error.none; },
        8 => { return Tag.suite, err::Error.none; },
        9 => { return Tag.bind, err::Error.none; },
        10 => { return Tag.return_, err::Error.none; },
        11 => { return Tag.if_stmt, err::Error.none; },
        12 => { return Tag.product, err::Error.none; },
        13 => { return Tag.record, err::Error.none; },
        14 => { return Tag.construct, err::Error.none; },
        15 => { return Tag.project, err::Error.none; },
        16 => { return Tag.match_, err::Error.none; },
        17 => { return Tag.pattern_bind, err::Error.none; },
        18 => { return Tag.update, err::Error.none; },
        19 => { return Tag.array, err::Error.none; },
        20 => { return Tag.array_op, err::Error.none; },
        21 => { return Tag.closure, err::Error.none; },
        22 => { return Tag.apply, err::Error.none; },
        23 => { return Tag.constructor_function, err::Error.none; },
        24 => { return Tag.associated, err::Error.none; },
        25 => { return Tag.primitive_function, err::Error.none; },
        26 => { return Tag.panic, err::Error.none; },
        27 => { return Tag.loop_, err::Error.none; },
        28 => { return Tag.break_, err::Error.none; },
        29 => { return Tag.type_same, err::Error.none; },
        30 => { return Tag.result_associated, err::Error.none; },
        31 => { return Tag.type_constructor, err::Error.none; },
        32 => { return Tag.operation_value, err::Error.none; },
        33 => { return Tag.effect_provider, err::Error.none; },
        34 => { return Tag.state_provider, err::Error.none; },
        35 => { return Tag.handle, err::Error.none; },
        36 => { return Tag.effect_reflection, err::Error.none; },
        37 => { return Tag.contract_method, err::Error.none; },
        38 => { return Tag.staging, err::Error.none; },
        39 => { return Tag.storage, err::Error.none; },
        40 => { return Tag.fork_, err::Error.none; },
        41 => { return Tag.with_handle, err::Error.none; },
        42 => { return Tag.comptime_for, err::Error.none; },
        43 => { return Tag.comptime_if, err::Error.none; },
        44 => { return Tag.comptime_meta, err::Error.none; },
        45 => { return Tag.spark, err::Error.none; },
        46 => { return Tag.flat_op, err::Error.none; },
        47 => { return Tag.trace, err::Error.none; },
        48 => { return Tag.use_batch, err::Error.none; },
        _ => { return Tag.invalid, err::Error.core_limit; },
    }
}

fn opCode(value: Op) -> u32 {
    match value {
        none => { return 0; },
        add => { return 1; },
        sub => { return 2; },
        mul => { return 3; },
        div => { return 4; },
        rem => { return 5; },
        equal => { return 6; },
        not_equal => { return 7; },
        less => { return 8; },
        less_equal => { return 9; },
        greater => { return 10; },
        greater_equal => { return 11; },
        bit_and => { return 12; },
        bit_or => { return 13; },
        bit_xor => { return 14; },
        shift_left => { return 15; },
        shift_right => { return 16; },
        and_ => { return 17; },
        or_ => { return 18; },
        neg => { return 19; },
        abs => { return 20; },
        ceil => { return 21; },
        floor => { return 22; },
        trunc => { return 23; },
        sqrt => { return 24; },
        convert_u32_f32 => { return 25; },
        convert_f32_u32 => { return 26; },
        shift_right_signed => { return 27; },
        min => { return 28; },
        max => { return 29; },
        bit_not => { return 30; },
        bit_andnot => { return 31; },
        any_true => { return 32; },
        all_true => { return 33; },
        select => { return 34; },
        shuffle => { return 35; },
        swizzle => { return 36; },
        broadcast => { return 37; },
        bits => { return 38; },
        from_bits => { return 39; },
        relaxed_madd => { return 40; },
        relaxed_nmadd => { return 41; },
        convert_i32_f32 => { return 42; },
        convert_f32_i32 => { return 43; },
        continue_ => { return 44; },
        not_ => { return 45; },
        numeric_convert => { return 46; },
        mul_wide => { return 47; },
        i8x16_splat => { return 48; },
        i8x16_add => { return 49; },
        i8x16_sub => { return 50; },
        i8x16_min_u => { return 51; },
        i8x16_max_u => { return 52; },
        i8x16_eq => { return 53; },
        i8x16_avgr_u => { return 54; },
        i8x16_bitmask => { return 55; },
        i8x16_narrow_u => { return 56; },
        i16x8_splat => { return 57; },
        i16x8_extend_low_u => { return 58; },
        i16x8_extend_high_u => { return 59; },
        i16x8_add => { return 60; },
        i16x8_sub => { return 61; },
        i16x8_mul => { return 62; },
        i16x8_shl => { return 63; },
        i16x8_shr_u => { return 64; },
        i16x8_shr_s => { return 65; },
        i16x8_min_u => { return 66; },
        i16x8_max_u => { return 67; },
        i8x16_swizzle => { return 68; },
        i8x16_ne => { return 69; },
        i8x16_lt_u => { return 70; },
        i8x16_gt_u => { return 71; },
        i8x16_le_u => { return 72; },
        i8x16_ge_u => { return 73; },
        trailing_zeros => { return 74; },
        leading_zeros => { return 75; },
        popcnt => { return 76; },
        rotl => { return 77; },
        rotr => { return 78; },
        i8x16_popcnt => { return 79; },
        i8x16_shuffle => { return 80; },
        i16x8_extadd_pairwise_u => { return 81; },
        v128_bitcast => { return 82; },
        crypto_barrier => { return 83; },
        i8x16_shl => { return 84; },
        i8x16_shr_u => { return 85; },
        i8x16_shr_s => { return 86; },
        i16x8_eq => { return 87; },
        i16x8_ne => { return 88; },
        i16x8_lt_u => { return 89; },
        i16x8_gt_u => { return 90; },
        i16x8_le_u => { return 91; },
        i16x8_ge_u => { return 92; },
        i16x8_bitmask => { return 93; },
        i16x8_all_true => { return 94; },
        i8x16_all_true => { return 95; },
        i32x4_dot_i16x8_s => { return 96; },
        i32x4_extadd_pairwise_i16x8_u => { return 97; },
        i8x16_extract_lane_u => { return 98; },
        i16x8_extract_lane_u => { return 99; },
        i32x4_bitmask => { return 100; },
        i8x16_lt_s => { return 101; },
        i8x16_gt_s => { return 102; },
        i8x16_le_s => { return 103; },
        i8x16_ge_s => { return 104; },
        field_rebind => { return 105; },
        i64x2_bitmask => { return 106; },
        i64x2_extend_low_u => { return 107; },
        i64x2_extend_high_u => { return 108; },
        i64x2_extmul_low_u => { return 109; },
        i64x2_extmul_high_u => { return 110; },
    }
}
fn opFromCode(code: u32) -> Op, err::Error {
    match code {
        0 => { return Op.none, err::Error.none; },
        1 => { return Op.add, err::Error.none; },
        2 => { return Op.sub, err::Error.none; },
        3 => { return Op.mul, err::Error.none; },
        4 => { return Op.div, err::Error.none; },
        5 => { return Op.rem, err::Error.none; },
        6 => { return Op.equal, err::Error.none; },
        7 => { return Op.not_equal, err::Error.none; },
        8 => { return Op.less, err::Error.none; },
        9 => { return Op.less_equal, err::Error.none; },
        10 => { return Op.greater, err::Error.none; },
        11 => { return Op.greater_equal, err::Error.none; },
        12 => { return Op.bit_and, err::Error.none; },
        13 => { return Op.bit_or, err::Error.none; },
        14 => { return Op.bit_xor, err::Error.none; },
        15 => { return Op.shift_left, err::Error.none; },
        16 => { return Op.shift_right, err::Error.none; },
        17 => { return Op.and_, err::Error.none; },
        18 => { return Op.or_, err::Error.none; },
        19 => { return Op.neg, err::Error.none; },
        20 => { return Op.abs, err::Error.none; },
        21 => { return Op.ceil, err::Error.none; },
        22 => { return Op.floor, err::Error.none; },
        23 => { return Op.trunc, err::Error.none; },
        24 => { return Op.sqrt, err::Error.none; },
        25 => { return Op.convert_u32_f32, err::Error.none; },
        26 => { return Op.convert_f32_u32, err::Error.none; },
        27 => { return Op.shift_right_signed, err::Error.none; },
        28 => { return Op.min, err::Error.none; },
        29 => { return Op.max, err::Error.none; },
        30 => { return Op.bit_not, err::Error.none; },
        31 => { return Op.bit_andnot, err::Error.none; },
        32 => { return Op.any_true, err::Error.none; },
        33 => { return Op.all_true, err::Error.none; },
        34 => { return Op.select, err::Error.none; },
        35 => { return Op.shuffle, err::Error.none; },
        36 => { return Op.swizzle, err::Error.none; },
        37 => { return Op.broadcast, err::Error.none; },
        38 => { return Op.bits, err::Error.none; },
        39 => { return Op.from_bits, err::Error.none; },
        40 => { return Op.relaxed_madd, err::Error.none; },
        41 => { return Op.relaxed_nmadd, err::Error.none; },
        42 => { return Op.convert_i32_f32, err::Error.none; },
        43 => { return Op.convert_f32_i32, err::Error.none; },
        44 => { return Op.continue_, err::Error.none; },
        45 => { return Op.not_, err::Error.none; },
        46 => { return Op.numeric_convert, err::Error.none; },
        47 => { return Op.mul_wide, err::Error.none; },
        48 => { return Op.i8x16_splat, err::Error.none; },
        49 => { return Op.i8x16_add, err::Error.none; },
        50 => { return Op.i8x16_sub, err::Error.none; },
        51 => { return Op.i8x16_min_u, err::Error.none; },
        52 => { return Op.i8x16_max_u, err::Error.none; },
        53 => { return Op.i8x16_eq, err::Error.none; },
        54 => { return Op.i8x16_avgr_u, err::Error.none; },
        55 => { return Op.i8x16_bitmask, err::Error.none; },
        56 => { return Op.i8x16_narrow_u, err::Error.none; },
        57 => { return Op.i16x8_splat, err::Error.none; },
        58 => { return Op.i16x8_extend_low_u, err::Error.none; },
        59 => { return Op.i16x8_extend_high_u, err::Error.none; },
        60 => { return Op.i16x8_add, err::Error.none; },
        61 => { return Op.i16x8_sub, err::Error.none; },
        62 => { return Op.i16x8_mul, err::Error.none; },
        63 => { return Op.i16x8_shl, err::Error.none; },
        64 => { return Op.i16x8_shr_u, err::Error.none; },
        65 => { return Op.i16x8_shr_s, err::Error.none; },
        66 => { return Op.i16x8_min_u, err::Error.none; },
        67 => { return Op.i16x8_max_u, err::Error.none; },
        68 => { return Op.i8x16_swizzle, err::Error.none; },
        69 => { return Op.i8x16_ne, err::Error.none; },
        70 => { return Op.i8x16_lt_u, err::Error.none; },
        71 => { return Op.i8x16_gt_u, err::Error.none; },
        72 => { return Op.i8x16_le_u, err::Error.none; },
        73 => { return Op.i8x16_ge_u, err::Error.none; },
        74 => { return Op.trailing_zeros, err::Error.none; },
        75 => { return Op.leading_zeros, err::Error.none; },
        76 => { return Op.popcnt, err::Error.none; },
        77 => { return Op.rotl, err::Error.none; },
        78 => { return Op.rotr, err::Error.none; },
        79 => { return Op.i8x16_popcnt, err::Error.none; },
        80 => { return Op.i8x16_shuffle, err::Error.none; },
        81 => { return Op.i16x8_extadd_pairwise_u, err::Error.none; },
        82 => { return Op.v128_bitcast, err::Error.none; },
        83 => { return Op.crypto_barrier, err::Error.none; },
        84 => { return Op.i8x16_shl, err::Error.none; },
        85 => { return Op.i8x16_shr_u, err::Error.none; },
        86 => { return Op.i8x16_shr_s, err::Error.none; },
        87 => { return Op.i16x8_eq, err::Error.none; },
        88 => { return Op.i16x8_ne, err::Error.none; },
        89 => { return Op.i16x8_lt_u, err::Error.none; },
        90 => { return Op.i16x8_gt_u, err::Error.none; },
        91 => { return Op.i16x8_le_u, err::Error.none; },
        92 => { return Op.i16x8_ge_u, err::Error.none; },
        93 => { return Op.i16x8_bitmask, err::Error.none; },
        94 => { return Op.i16x8_all_true, err::Error.none; },
        95 => { return Op.i8x16_all_true, err::Error.none; },
        96 => { return Op.i32x4_dot_i16x8_s, err::Error.none; },
        97 => { return Op.i32x4_extadd_pairwise_i16x8_u, err::Error.none; },
        98 => { return Op.i8x16_extract_lane_u, err::Error.none; },
        99 => { return Op.i16x8_extract_lane_u, err::Error.none; },
        100 => { return Op.i32x4_bitmask, err::Error.none; },
        101 => { return Op.i8x16_lt_s, err::Error.none; },
        102 => { return Op.i8x16_gt_s, err::Error.none; },
        103 => { return Op.i8x16_le_s, err::Error.none; },
        104 => { return Op.i8x16_ge_s, err::Error.none; },
        105 => { return Op.field_rebind, err::Error.none; },
        106 => { return Op.i64x2_bitmask, err::Error.none; },
        107 => { return Op.i64x2_extend_low_u, err::Error.none; },
        108 => { return Op.i64x2_extend_high_u, err::Error.none; },
        109 => { return Op.i64x2_extmul_low_u, err::Error.none; },
        110 => { return Op.i64x2_extmul_high_u, err::Error.none; },
        _ => { return Op.none, err::Error.core_limit; },
    }
}

fn patternTagCode(value: PatternTag) -> u32 {
    match value {
        invalid => { return 0; },
        wildcard => { return 1; },
        bind => { return 2; },
        constant => { return 3; },
        value => { return 4; },
        product => { return 5; },
        constructor => { return 6; },
        record_payload => { return 7; },
        collection => { return 8; },
    }
}

fn primitiveKindCode(value: PrimitiveKind) -> u32 {
    match value {
        scalar => { return 0; },
        array => { return 1; },
    }
}

fn updateKindCode(value: UpdateKind) -> u32 {
    match value {
        field => { return 0; },
        index => { return 1; },
        comptime_field => { return 2; },
    }
}

fn loopKindCode(value: LoopKind) -> u32 {
    match value {
        forever => { return 0; },
        range => { return 1; },
        array => { return 2; },
        update_ => { return 3; },
    }
}

fn codeCode(value: Code) -> u32 {
    match value {
        unchecked => { return 0; },
        unsupported => { return 1; },
        unresolved_binding => { return 2; },
        invalid_call => { return 3; },
        complexity => { return 4; },
        aliased_update => { return 5; },
        spent_value => { return 6; },
        own_argument => { return 7; },
        own_function_value => { return 8; },
        result_not_owned => { return 9; },
        lent_result_value => { return 10; },
        kept_value => { return 11; },
        parallel_mutable_capture => { return 12; },
        stream_escape => { return 13; },
        stream_state => { return 14; },
        loop_ownership => { return 15; },
        outer_update => { return 16; },
    }
}

fn deinit(self_: Module&) {
    self_.field_names = default<core::FieldName[:]>();
    self_.runtime_names = default<core::RuntimeName[:]>();
    self_.source_names = default<core::RuntimeName[:]>();
    self_.declaration_dependencies = default<core::DeclarationDependencies[:]>();
    self_.dependency_references = default<core::BindingRef[:]>();
    self_.dependency_members = default<core::DependencyMember[:]>();
    self_.erased_declaration_references = default<core::ErasedDeclarationReference[:]>();
    self_.tag_calls = default<core::Id[:]>();
    self_.nodes = default<core::Node[:]>();
    self_.spans = default<core::Span[:]>();
    self_.extra = default<core::Id[:]>();
    self_.bindings = default<core::Binding[:]>();
    self_.bodies = default<core::Body[:]>();
    self_.parameters = default<core::Parameter[:]>();
    self_.references = default<core::BindingRef[:]>();
    self_.calls = default<core::CallInfo[:]>();
    self_.merges = default<core::Merge[:]>();
    self_.merge_ranges = default<core::List[:]>();
    self_.names = default<u8[:]>();
    self_.obligations = default<core::Obligation[:]>();
    self_.nominals = default<core::Nominal[:]>();
    self_.operation_names = default<core::OperationName[:]>();
    self_.constructors = default<core::Constructor[:]>();
    self_.projections = default<core::Projection[:]>();
    self_.projection_variants = default<core::ProjectionVariant[:]>();
    self_.patterns = default<core::Pattern[:]>();
    self_.pattern_rows = default<core::PatternRow[:]>();
    self_.match_arms = default<core::MatchArm[:]>();
    self_.matches = default<core::MatchInfo[:]>();
    self_.updates = default<core::UpdateInfo[:]>();
    self_.update_steps = default<core::UpdateStep[:]>();
    self_.closures = default<core::ClosureInfo[:]>();
    self_.associated = default<core::Associated[:]>();
    self_.contracts = default<core::Contract[:]>();
    self_.contract_members = default<core::ContractMember[:]>();
    self_.implementations = default<core::Implementation[:]>();
    self_.implementation_members = default<core::ImplementationMember[:]>();
    self_.member_templates = default<core::MemberTemplate[:]>();
    self_.primitives = default<core::Primitive[:]>();
    self_.loops = default<core::LoopInfo[:]>();
    self_.loop_carries = default<core::LoopCarry[:]>();
    self_.operation_values = default<core::OperationValue[:]>();
    self_.handle_effects = default<core::HandleEffects[:]>();
    self_.dispatch_signatures = default<types::Id[:]>();
    self_.type_tags = default<core::TypeTag[:]>();
    self_.invariants = default<core::Invariant[:]>();
    self_.sparks = default<core::SparkInfo[:]>();
    self_.kernels = default<core::KernelDecl[:]>();
    self_.processes = default<core::ProcessDecl[:]>();
    self_.diagnostics = default<core::Diagnostic[:]>();
    self_.types.nodes = default<const types::Node[:]>(); self_.types.extra = default<const types::Id[:]>(); self_.types.effects.rows = default<const effects::Row[:]>(); self_.types.effects.labels = default<const effects::Label[:]>();
    self_.types.operations = default<const types::Operation[:]>();
    self_.owner_id = 0; self_.types.owner_id = 0;
}


fn squid_structural::equal(left: core::Tag, right: core::Tag) -> bool { return left == right; }
fn squid_check_core::squidStructuralHash<S>(value: core::Tag,sink: S&) { squid_structural::hash(sink, core::tagCode(value) as! u8); }

fn squid_structural::equal(left: core::PrimitiveKind, right: core::PrimitiveKind) -> bool { return left == right; }
fn squid_check_core::squidStructuralHash<S>(value: core::PrimitiveKind,sink: S&) { squid_structural::hash(sink, core::primitiveKindCode(value) as! u8); }

fn squid_structural::equal(left: core::Op, right: core::Op) -> bool { return left == right; }
fn squid_check_core::squidStructuralHash<S>(value: core::Op,sink: S&) { squid_structural::hash(sink, core::opCode(value) as! u8); }

fn squid_structural::equal(left: core::PatternTag, right: core::PatternTag) -> bool { return left == right; }
fn squid_check_core::squidStructuralHash<S>(value: core::PatternTag,sink: S&) { squid_structural::hash(sink, core::patternTagCode(value) as! u8); }

fn squid_structural::equal(left: core::UpdateKind, right: core::UpdateKind) -> bool { return left == right; }
fn squid_check_core::squidStructuralHash<S>(value: core::UpdateKind,sink: S&) { squid_structural::hash(sink, core::updateKindCode(value) as! u8); }

fn squid_structural::equal(left: core::LoopKind, right: core::LoopKind) -> bool { return left == right; }
fn squid_check_core::squidStructuralHash<S>(value: core::LoopKind,sink: S&) { squid_structural::hash(sink, core::loopKindCode(value) as! u8); }

fn squid_structural::equal(left: core::Code, right: core::Code) -> bool { return left == right; }
fn squid_check_core::squidStructuralHash<S>(value: core::Code,sink: S&) { squid_structural::hash(sink, core::codeCode(value) as! u8); }

struct TypesStampView {
    nodes: const types::Node[:],
    extra: const types::Id[:],
    effects: EffectRows = EffectRows {..},
    operations: const types::Operation[:] = default<const types::Operation[:]>(),
}
fn typesStampView(self_: const Types&) -> TypesStampView {
    return TypesStampView { self_.nodes, self_.extra, self_.effects, self_.operations , ..};
}

struct StampView {
    field_names: const FieldName[:] = default<const FieldName[:]>(),
    runtime_names: const RuntimeName[:] = default<const RuntimeName[:]>(),
    source_names: const RuntimeName[:] = default<const RuntimeName[:]>(),
    declaration_dependencies: const DeclarationDependencies[:] = default<const DeclarationDependencies[:]>(),
    dependency_references: const BindingRef[:] = default<const BindingRef[:]>(),
    dependency_members: const DependencyMember[:] = default<const DependencyMember[:]>(),
    erased_declaration_references: const ErasedDeclarationReference[:] = default<const ErasedDeclarationReference[:]>(),
    tag_calls: const Id[:] = default<const Id[:]>(),
    unit: u32 = 0,
    types: TypesStampView,
    nodes: const Node[:],
    spans: const Span[:],
    extra: const Id[:],
    bindings: const Binding[:],
    bodies: const Body[:],
    parameters: const Parameter[:],
    references: const BindingRef[:],
    calls: const CallInfo[:],
    merges: const Merge[:],
    merge_ranges: const List[:],
    names: const u8[:],
    obligations: const Obligation[:],
    nominals: const Nominal[:] = default<const Nominal[:]>(),
    operation_names: const OperationName[:] = default<const OperationName[:]>(),
    constructors: const Constructor[:] = default<const Constructor[:]>(),
    projections: const Projection[:] = default<const Projection[:]>(),
    projection_variants: const ProjectionVariant[:] = default<const ProjectionVariant[:]>(),
    patterns: const Pattern[:] = default<const Pattern[:]>(),
    pattern_rows: const PatternRow[:] = default<const PatternRow[:]>(),
    match_arms: const MatchArm[:] = default<const MatchArm[:]>(),
    matches: const MatchInfo[:] = default<const MatchInfo[:]>(),
    updates: const UpdateInfo[:] = default<const UpdateInfo[:]>(),
    update_steps: const UpdateStep[:] = default<const UpdateStep[:]>(),
    closures: const ClosureInfo[:] = default<const ClosureInfo[:]>(),
    associated: const Associated[:] = default<const Associated[:]>(),
    contracts: const Contract[:] = default<const Contract[:]>(),
    contract_members: const ContractMember[:] = default<const ContractMember[:]>(),
    implementations: const Implementation[:] = default<const Implementation[:]>(),
    implementation_members: const ImplementationMember[:] = default<const ImplementationMember[:]>(),
    member_templates: const MemberTemplate[:] = default<const MemberTemplate[:]>(),
    primitives: const Primitive[:] = default<const Primitive[:]>(),
    loops: const LoopInfo[:] = default<const LoopInfo[:]>(),
    loop_carries: const LoopCarry[:] = default<const LoopCarry[:]>(),
    operation_values: const OperationValue[:] = default<const OperationValue[:]>(),
    handle_effects: const HandleEffects[:] = default<const HandleEffects[:]>(),
    dispatch_signatures: const types::Id[:] = default<const types::Id[:]>(),
    type_tags: const TypeTag[:] = default<const TypeTag[:]>(),
    invariants: const Invariant[:] = default<const Invariant[:]>(),
    sparks: const SparkInfo[:] = default<const SparkInfo[:]>(),
    kernels: const KernelDecl[:] = default<const KernelDecl[:]>(),
    processes: const ProcessDecl[:] = default<const ProcessDecl[:]>(),
    diagnostics: const Diagnostic[:],
    body_lowerings: i64
}
fn stampView(self_: const Module&) -> StampView {
    return StampView { self_.field_names, self_.runtime_names, self_.source_names, self_.declaration_dependencies, self_.dependency_references, self_.dependency_members, self_.erased_declaration_references, self_.tag_calls, self_.unit, typesStampView(self_.types), self_.nodes, self_.spans, self_.extra, self_.bindings, self_.bodies, self_.parameters, self_.references, self_.calls, self_.merges, self_.merge_ranges, self_.names, self_.obligations, self_.nominals, self_.operation_names, self_.constructors, self_.projections, self_.projection_variants, self_.patterns, self_.pattern_rows, self_.match_arms, self_.matches, self_.updates, self_.update_steps, self_.closures, self_.associated, self_.contracts, self_.contract_members, self_.implementations, self_.implementation_members, self_.member_templates, self_.primitives, self_.loops, self_.loop_carries, self_.operation_values, self_.handle_effects, self_.dispatch_signatures, self_.type_tags, self_.invariants, self_.sparks, self_.kernels, self_.processes, self_.diagnostics, self_.body_lowerings , ..};
}

type ImplementationMemberKind = iface::ImplementationMemberKind;
type ContractMemberKind = iface::ContractMemberKind;

// Named binding classification is shared by all immutable consumers.
type BindingKind = squid_check_check::Kind;

fn sameFieldSymbol(a:const Module&,sa:u32,b:const Module&,sb:u32)->bool {
    let fa=a.fieldSpelling(sa);
    let fb=b.fieldSpelling(sb);
    if fa.present!=fb.present { return false; }
    if !fa.present { return sa==sb; }
    return fa.value==fb.value;
}

recursive fn sameCoreType(a:const Module&,ta:u32,b:const Module&,tb:u32,depth:i64)->bool {
    if depth>64 { return false; }
    if ta<=types::never || tb<=types::never { return ta==tb; }
    if ta>=a.types.nodes.len || tb>=b.types.nodes.len { return false; }
    let na=a.types.nodes[ta];
    let nb=b.types.nodes[tb];
    if na.tag!=nb.tag { return false; }
    match na.tag {
        unit,boolean,unsigned32,floating32,unsigned8,signed32,unsigned64,signed64,floating64,never=>{ return true; },
        variable,bound=>{ return na.a==nb.a && na.b==nb.b; },
        usage=>{ return na.b==nb.b && sameCoreType(a,na.a,b,nb.a,depth+1) && sameCoreType(a,na.c,b,nb.c,depth+1); },
        forall,existential=>{
            if na.c!=nb.c || !sameCoreType(a,na.a,b,nb.a,depth+1) {return false;}
            for i in 0..na.c {
                if !sameCoreType(a,a.types.extra[na.b+i],b,b.types.extra[nb.b+i],depth+1) {return false;}
            }
            return true;
        },
        erased_proof=>{return true;},
        array,list,cursor,resolver=>{ return sameCoreType(a,na.a,b,nb.a,depth+1); },
        function=>{
            if !sameCoreType(a,na.a,b,nb.a,depth+1) || !sameCoreType(a,na.b,b,nb.b,depth+1) { return false; }
            return sameEffectRow(a,na.c,b,nb.c,depth+1);
        },
        product=>{
            if na.b!=nb.b { return false; }
            for i in 0..(na.b as i64) {
                if !sameCoreType(a,a.types.extra[na.a+i],b,b.types.extra[nb.a+i],depth+1) { return false; }
            }
            return true;
        },
        record=>{
            if na.b!=nb.b { return false; }
            for i in 0..(na.b as i64) {
                let fa=a.types.recordField(na,i);
                let fb=b.types.recordField(nb,i);
                if !sameFieldSymbol(a,fa.name,b,fb.name) { return false; }
                if !sameCoreType(a,fa.ty,b,fb.ty,depth+1) { return false; }
            }
            return true;
        },
        nominal,projection,instance_selection=>{
            if na.a!=nb.a || na.b!=nb.b { return false; }
            let aa=a.types.nominalArguments(na);
            let bb=b.types.nominalArguments(nb);
            if aa.len!=bb.len { return false; }
            for i in 0..aa.len {
                if !sameCoreType(a,aa[i],b,bb[i],depth+1) { return false; }
            }
            if na.tag==types::Tag.projection {
                return sameFieldSymbol(a,a.types.projectionMember(na),b,b.types.projectionMember(nb));
            }
            return true;
        },
        provider=>{ return sameCoreType(a,na.a,b,nb.a,depth+1) && sameEffectRow(a,na.c,b,nb.c,depth+1); },
        state_provider=>{ return sameCoreType(a,na.a,b,nb.a,depth+1) && sameCoreType(a,na.b,b,nb.b,depth+1) && sameCoreType(a,na.c,b,nb.c,depth+1); },
        scoped=>{ return na.b==nb.b && na.c==nb.c && sameCoreType(a,na.a,b,nb.a,depth+1); },
        type_constructor,rigid,instance_version=>{ return na.a==nb.a && na.b==nb.b && na.c==nb.c; },
        _=>{ return false; },
    }
}

recursive fn sameEffectRow(a:const Module&,ra:u32,b:const Module&,rb:u32,depth:i64)->bool {
    if ra==0 && rb==0 { return true; }
    if ra==0 || rb==0 || depth>64 { return false; }
    let row_a=a.types.row(ra);
    let row_b=b.types.row(rb);
    if row_a.tail!=row_b.tail || row_a.labels.len!=row_b.labels.len { return false; }
    let la=a.types.rowLabels(ra);
    let lb=b.types.rowLabels(rb);
    for i in 0..la.len {
        if !sameEffectOperation(a,la[i],b,lb[i],depth) {return false;}
    }
    return true;
}

recursive fn sameEffectOperation(a:const Module&,left:u32,b:const Module&,right:u32,depth:i64)->bool {
    let oa=a.types.operation(left);
    let ob=b.types.operation(right);
    if oa.identity!=ob.identity || oa.instance!=ob.instance || oa.arguments.len!=ob.arguments.len {return false;}
    let aa=a.types.operationArguments(left);
    let bb=b.types.operationArguments(right);
    for j in 0..aa.len {
        if !sameCoreType(a,aa[j],b,bb[j],depth+1) {return false;}
    }
    return true;
}
