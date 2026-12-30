// 4-wide Wasm SIMD (`v128`) auto-vectorization for `spark #[body | pat <- source]`.
// Preserves exact wrapping U32 arithmetic, uniform producer-site 0x7fc00000 NaN
// canonicalization, Bool mask normalization, trap-order equivalence, and scalar
// tail / fallback execution.
namespace squid_direct_function;
namespace core = squid_check_core;
namespace ops = squid_check_storage_ops;
namespace types = squid_check_types;
namespace reloc = squid_direct_relocations;
namespace rt = squid_direct_runtime;
namespace wasmty = squid_direct_types;
namespace wasm = squid_direct_writer;
import .function;
import direct.relocations;

// WebAssembly 1.0 SIMD (0xfd prefix) sub-opcodes.
let SIMD_v128_load: u32 = 0;
let SIMD_v128_load32_splat: u32 = 9;
let SIMD_v128_store: u32 = 11;
let SIMD_v128_const: u32 = 12;
let SIMD_i8x16_shuffle: u32 = 13;
let SIMD_i8x16_swizzle: u32 = 14;
let SIMD_i8x16_splat: u32 = 15;
let SIMD_i16x8_splat: u32 = 16;
let SIMD_i32x4_splat: u32 = 17;
let SIMD_i64x2_splat: u32 = 18;
let SIMD_f32x4_splat: u32 = 19;
let SIMD_f64x2_splat: u32 = 20;
let SIMD_i8x16_extract_lane_u: u32 = 22;
let SIMD_i16x8_extract_lane_u: u32 = 25;
let SIMD_i32x4_extract_lane: u32 = 27;
let SIMD_i32x4_replace_lane: u32 = 28;
let SIMD_i64x2_extract_lane: u32 = 29;
let SIMD_i64x2_replace_lane: u32 = 30;
let SIMD_f32x4_extract_lane: u32 = 31;
let SIMD_f32x4_replace_lane: u32 = 32;
let SIMD_f64x2_extract_lane: u32 = 33;
let SIMD_f64x2_replace_lane: u32 = 34;
let SIMD_i8x16_eq: u32 = 35;
let SIMD_i8x16_ne: u32 = 36;
let SIMD_i8x16_lt_s: u32 = 37;
let SIMD_i8x16_lt_u: u32 = 38;
let SIMD_i8x16_gt_s: u32 = 39;
let SIMD_i8x16_gt_u: u32 = 40;
let SIMD_i8x16_le_s: u32 = 41;
let SIMD_i8x16_le_u: u32 = 42;
let SIMD_i8x16_ge_s: u32 = 43;
let SIMD_i8x16_ge_u: u32 = 44;
let SIMD_i16x8_eq: u32 = 45;
let SIMD_i16x8_ne: u32 = 46;
let SIMD_i16x8_lt_u: u32 = 48;
let SIMD_i16x8_gt_u: u32 = 50;
let SIMD_i16x8_le_u: u32 = 52;
let SIMD_i16x8_ge_u: u32 = 54;
let SIMD_i32x4_eq: u32 = 55;
let SIMD_i32x4_ne: u32 = 56;
let SIMD_i32x4_lt_s: u32 = 57;
let SIMD_i32x4_lt_u: u32 = 58;
let SIMD_i32x4_gt_s: u32 = 59;
let SIMD_i32x4_gt_u: u32 = 60;
let SIMD_i32x4_le_s: u32 = 61;
let SIMD_i32x4_le_u: u32 = 62;
let SIMD_i32x4_ge_s: u32 = 63;
let SIMD_i32x4_ge_u: u32 = 64;
let SIMD_f32x4_eq: u32 = 65;
let SIMD_f32x4_ne: u32 = 66;
let SIMD_f32x4_lt: u32 = 67;
let SIMD_f32x4_gt: u32 = 68;
let SIMD_f32x4_le: u32 = 69;
let SIMD_f32x4_ge: u32 = 70;
let SIMD_f64x2_eq: u32 = 71;
let SIMD_f64x2_ne: u32 = 72;
let SIMD_f64x2_lt: u32 = 73;
let SIMD_f64x2_gt: u32 = 74;
let SIMD_f64x2_le: u32 = 75;
let SIMD_f64x2_ge: u32 = 76;
let SIMD_v128_not: u32 = 77;
let SIMD_v128_and: u32 = 78;
let SIMD_v128_andnot: u32 = 79;
let SIMD_v128_or: u32 = 80;
let SIMD_v128_xor: u32 = 81;
let SIMD_v128_bitselect: u32 = 82;
let SIMD_f32x4_pmin: u32 = 234;
let SIMD_f32x4_pmax: u32 = 235;
let SIMD_f64x2_pmin: u32 = 246;
let SIMD_f64x2_pmax: u32 = 247;
let SIMD_v128_any_true: u32 = 83;
let SIMD_v128_store32_lane: u32 = 90;
let SIMD_v128_load32_zero: u32 = 92;
let SIMD_v128_load64_zero: u32 = 93;
let SIMD_i8x16_popcnt: u32 = 98;
let SIMD_i8x16_all_true: u32 = 99;
let SIMD_i8x16_bitmask: u32 = 100;
let SIMD_i8x16_narrow_i16x8_u: u32 = 102;
let SIMD_f32x4_ceil: u32 = 103;
let SIMD_f32x4_floor: u32 = 104;
let SIMD_f32x4_trunc: u32 = 105;
let SIMD_i8x16_shl: u32 = 107;
let SIMD_i8x16_shr_s: u32 = 108;
let SIMD_i8x16_shr_u: u32 = 109;
let SIMD_i8x16_add: u32 = 110;
let SIMD_i8x16_sub: u32 = 113;
let SIMD_f64x2_ceil: u32 = 116;
let SIMD_f64x2_floor: u32 = 117;
let SIMD_i8x16_min_u: u32 = 119;
let SIMD_i8x16_max_u: u32 = 121;
let SIMD_f64x2_trunc: u32 = 122;
let SIMD_i8x16_avgr_u: u32 = 123;
let SIMD_i16x8_extadd_pairwise_i8x16_u: u32 = 125;
let SIMD_i32x4_extadd_pairwise_i16x8_s: u32 = 126;
let SIMD_i32x4_extadd_pairwise_i16x8_u: u32 = 127;
let SIMD_i16x8_all_true: u32 = 131;
let SIMD_i16x8_bitmask: u32 = 132;
let SIMD_i16x8_narrow_i32x4_u: u32 = 134;
let SIMD_i16x8_extend_low_i8x16_u: u32 = 137;
let SIMD_i16x8_extend_high_i8x16_u: u32 = 138;
let SIMD_i16x8_shl: u32 = 139;
let SIMD_i16x8_shr_s: u32 = 140;
let SIMD_i16x8_shr_u: u32 = 141;
let SIMD_i16x8_add: u32 = 142;
let SIMD_i16x8_sub: u32 = 145;
let SIMD_i16x8_mul: u32 = 149;
let SIMD_i16x8_min_u: u32 = 151;
let SIMD_i16x8_max_u: u32 = 153;
let SIMD_i32x4_neg: u32 = 161;
let SIMD_i32x4_all_true: u32 = 163;
let SIMD_i32x4_bitmask: u32 = 164;
let SIMD_i32x4_extend_low_i16x8_u: u32 = 169;
let SIMD_i32x4_shl: u32 = 171;
let SIMD_i32x4_shr_s: u32 = 172;
let SIMD_i32x4_shr_u: u32 = 173;
let SIMD_i32x4_add: u32 = 174;
let SIMD_i32x4_sub: u32 = 177;
let SIMD_i32x4_mul: u32 = 181;
let SIMD_i32x4_min_u: u32 = 183;
let SIMD_i32x4_max_u: u32 = 185;
let SIMD_i32x4_dot_i16x8_s: u32 = 186;
let SIMD_i64x2_abs: u32 = 192;
let SIMD_i64x2_neg: u32 = 193;
let SIMD_i64x2_all_true: u32 = 195;
let SIMD_i64x2_bitmask: u32 = 196;
let SIMD_i64x2_extend_low_i32x4_u: u32 = 201;
let SIMD_i64x2_extend_high_i32x4_u: u32 = 202;
let SIMD_i64x2_shl: u32 = 203;
let SIMD_i64x2_shr_s: u32 = 204;
let SIMD_i64x2_shr_u: u32 = 205;
let SIMD_i64x2_add: u32 = 206;
let SIMD_i64x2_sub: u32 = 209;
let SIMD_i64x2_mul: u32 = 213;
let SIMD_i64x2_eq: u32 = 214;
let SIMD_i64x2_ne: u32 = 215;
let SIMD_i64x2_lt_s: u32 = 216;
let SIMD_i64x2_gt_s: u32 = 217;
let SIMD_i64x2_le_s: u32 = 218;
let SIMD_i64x2_ge_s: u32 = 219;
let SIMD_i64x2_extmul_low_i32x4_u: u32 = 222;
let SIMD_i64x2_extmul_high_i32x4_u: u32 = 223;
let SIMD_f32x4_abs: u32 = 224;
let SIMD_f32x4_neg: u32 = 225;
let SIMD_f32x4_sqrt: u32 = 227;
let SIMD_f32x4_add: u32 = 228;
let SIMD_f32x4_sub: u32 = 229;
let SIMD_f32x4_mul: u32 = 230;
let SIMD_f32x4_div: u32 = 231;
let SIMD_f64x2_abs: u32 = 236;
let SIMD_f64x2_neg: u32 = 237;
let SIMD_f64x2_sqrt: u32 = 239;
let SIMD_f64x2_add: u32 = 240;
let SIMD_f64x2_sub: u32 = 241;
let SIMD_f64x2_mul: u32 = 242;
let SIMD_f64x2_div: u32 = 243;
let SIMD_i32x4_trunc_sat_f32x4_s: u32 = 248;
let SIMD_i32x4_trunc_sat_f32x4_u: u32 = 249;
let SIMD_f32x4_convert_i32x4_s: u32 = 250;
let SIMD_f32x4_convert_i32x4_u: u32 = 251;
// Opt-in Wasm 3.0 relaxed-simd opcodes (0xfd 0x101..0x10e):
let SIMD_i32x4_relaxed_trunc_f32x4_s: u32 = 257;
let SIMD_i32x4_relaxed_trunc_f32x4_u: u32 = 258;
// relaxed_madd(a, b, c) = a * b + c; relaxed_nmadd(a, b, c) = -(a * b) + c = c - a * b.
let SIMD_f32x4_relaxed_madd: u32 = 261;
let SIMD_f32x4_relaxed_nmadd: u32 = 262;
let SIMD_f64x2_relaxed_madd: u32 = 263;
let SIMD_f64x2_relaxed_nmadd: u32 = 264;
let SIMD_f32x4_relaxed_min: u32 = 269;
let SIMD_f32x4_relaxed_max: u32 = 270;

fn simdOp(g: Generator&, sub: u32) {
    op(g, OP_prefix_fd);
    uleb(g, sub);
}
fn simdLaneOp(g: Generator&, sub: u32, lane: u8) {
    op(g, OP_prefix_fd);
    uleb(g, sub);
    g.s.code.push(lane);
}
fn simdMemOp(g: Generator&, sub: u32, align: u32, offset: u32) {
    op(g, OP_prefix_fd);
    uleb(g, sub);
    uleb(g, align);
    uleb(g, offset);
}
fn simdLaneMemOp(g: Generator&, sub: u32, align: u32, offset: u32, lane: u8) {
    op(g, OP_prefix_fd);
    uleb(g, sub);
    uleb(g, align);
    uleb(g, offset);
    g.s.code.push(lane);
}
fn emitShuffleLaneBytes(g: Generator&, lane: u32) {
    let base_b = lane * 4;
    op(g, base_b as u8);
    op(g, (base_b + 1) as u8);
    op(g, (base_b + 2) as u8);
    op(g, (base_b + 3) as u8);
}
fn emitI32x4Shuffle(g: Generator&, l0: u32, l1: u32, l2: u32, l3: u32) {
    simdOp(g, SIMD_i8x16_shuffle);
    emitShuffleLaneBytes(g, l0);
    emitShuffleLaneBytes(g, l1);
    emitShuffleLaneBytes(g, l2);
    emitShuffleLaneBytes(g, l3);
}
fn emitI64x2Shuffle(g: Generator&, l0: u32, l1: u32) {
    simdOp(g, SIMD_i8x16_shuffle);
    emitShuffleLaneBytes(g, l0 * 2);
    emitShuffleLaneBytes(g, l0 * 2 + 1);
    emitShuffleLaneBytes(g, l1 * 2);
    emitShuffleLaneBytes(g, l1 * 2 + 1);
}
// Loads 4 byte-packed Bool elements [0|1] at ptr [+ idx] + mem_offset and widens to i32x4 masks [0|0xffffffff].
fn emitLoadBool4Mask(g: Generator&, ptr_local: u32, idx_local: u32, mem_offset: u32 = 0) {
    lget(g, ptr_local);
    if idx_local != 0xffffffff {
        lget(g, idx_local);
        op(g, OP_i32_add);
    }
    simdMemOp(g, SIMD_v128_load32_zero, 0, mem_offset);
    simdOp(g, SIMD_i16x8_extend_low_i8x16_u);
    simdOp(g, SIMD_i32x4_extend_low_i16x8_u);
    simdOp(g, SIMD_i32x4_neg);
}
// Loads 4 packed U8 elements [0..255] at ptr [+ idx] + mem_offset and zero-extends to i32x4 lanes.
fn emitLoadU8x4(g: Generator&, ptr_local: u32, idx_local: u32, mem_offset: u32 = 0) {
    lget(g, ptr_local);
    if idx_local != 0xffffffff {
        lget(g, idx_local);
        op(g, OP_i32_add);
    }
    simdMemOp(g, SIMD_v128_load32_zero, 0, mem_offset);
    simdOp(g, SIMD_i16x8_extend_low_i8x16_u);
    simdOp(g, SIMD_i32x4_extend_low_i16x8_u);
}
// Expects [dst_addr, v128_mask] on stack; normalizes to [0|1] bytes and stores 4 bytes at dst_addr + mem_offset.
fn emitStoreBool4Mask(g: Generator&, f: const Fn&, mem_offset: u32 = 0) {
    v128Const4(g, 1);
    simdOp(g, SIMD_v128_and);
    let tmp = local(g, f, VT_v128);
    ltee(g, tmp);
    lget(g, tmp);
    simdOp(g, SIMD_i16x8_narrow_i32x4_u);
    ltee(g, tmp);
    lget(g, tmp);
    simdOp(g, SIMD_i8x16_narrow_i16x8_u);
    simdLaneMemOp(g, SIMD_v128_store32_lane, 0, mem_offset, 0);
}
// Expects [dst_addr, v128_i32x4] on stack; masks each lane to U8 [0..255], packs 4 bytes, and stores at dst_addr + mem_offset.
fn emitStoreU8x4(g: Generator&, f: const Fn&, mem_offset: u32 = 0, already_masked: bool = false) {
    if !already_masked {
        v128Const4(g, 0xff);
        simdOp(g, SIMD_v128_and);
    }
    let tmp = local(g, f, VT_v128);
    ltee(g, tmp);
    lget(g, tmp);
    simdOp(g, SIMD_i16x8_narrow_i32x4_u);
    ltee(g, tmp);
    lget(g, tmp);
    simdOp(g, SIMD_i8x16_narrow_i16x8_u);
    simdLaneMemOp(g, SIMD_v128_store32_lane, 0, mem_offset, 0);
}
// Packs four i32x4 vectors (each masked to 0..255) into a single 16-byte v128.store.
fn emitStoreU8x16(g: Generator&, f: const Fn&, dst_addr: u32, v0: u32, v1: u32, v2: u32, v3: u32, mem_offset: u32 = 0, already_masked: bool = false) {
    lget(g, dst_addr);
    lget(g, v0);
    if !already_masked { v128Const4(g, 0xff); simdOp(g, SIMD_v128_and); }
    lget(g, v1);
    if !already_masked { v128Const4(g, 0xff); simdOp(g, SIMD_v128_and); }
    simdOp(g, SIMD_i16x8_narrow_i32x4_u);
    lget(g, v2);
    if !already_masked { v128Const4(g, 0xff); simdOp(g, SIMD_v128_and); }
    lget(g, v3);
    if !already_masked { v128Const4(g, 0xff); simdOp(g, SIMD_v128_and); }
    simdOp(g, SIMD_i16x8_narrow_i32x4_u);
    simdOp(g, SIMD_i8x16_narrow_i16x8_u);
    simdMemOp(g, SIMD_v128_store, 0, mem_offset);
}
fn isU8MaskedNode(m: const Module&, id: u32) -> bool {
    if id == 0 { return false; }
    let n = m.node(id);
    if (n.tag == core::Tag.scalar || n.tag == core::Tag.associated) && n.op == core::Op.bit_and {
        let nb = m.node(n.b);
        if nb.tag == core::Tag.constant && nb.a <= 255 { return true; }
        let na = m.node(n.a);
        if na.tag == core::Tag.constant && na.a <= 255 { return true; }
    }
    return false;
}
fn v128ConstWords(g: Generator&, w0: u32, w1: u32, w2: u32, w3: u32) {
    op(g, OP_prefix_fd);
    uleb(g, SIMD_v128_const);
    wasm::word(g.s.code, w0);
    wasm::word(g.s.code, w1);
    wasm::word(g.s.code, w2);
    wasm::word(g.s.code, w3);
}
fn v128Const4(g: Generator&, word: u32) {
    v128ConstWords(g, word, word, word, word);
}
// Canonicalize all NaN lanes of an F32x4 vector on top of the stack to 0x7fc00000.
fn canonicalizeF32x4(g: Generator&, f: const Fn&, nan_vlocal: u32) {
    if !g.s.float_bits_observable { return; }
    let tmp = local(g, f, VT_v128);
    ltee(g, tmp);
    if nan_vlocal != 0xffffffff {
        lget(g, nan_vlocal);
    } else {
        v128Const4(g, 0x7fc00000);
    }
    lget(g, tmp);
    lget(g, tmp);
    simdOp(g, SIMD_f32x4_eq);
    simdOp(g, SIMD_v128_bitselect);
}
fn canonicalizeF64x2(g: Generator&, f: const Fn&) {
    if !g.s.float_bits_observable { return; }
    let tmp = local(g, f, VT_v128);
    ltee(g, tmp);
    simdOp(g, SIMD_v128_const);
    for _ in 0..2 {
        wasm::word(g.s.code, 0);
        wasm::word(g.s.code, 0x7ff80000);
    }
    lget(g, tmp);
    lget(g, tmp);
    simdOp(g, SIMD_f64x2_eq);
    simdOp(g, SIMD_v128_bitselect);
}

// Local binding inside the vectorized spark body (or an inlined leaf helper).
struct SparkVecLocal {
    unit: u32 = 0,
    binding: u32 = 0,
    tag: wasmty::Tag = wasmty::Tag.unit,
    vlocal: u32 = 0,
    is_mask: bool = false,
    invariant: bool = false,
    scalar_local: u32 = 0xffffffff,
    finite: bool = false,
}

// Range-affine contiguous stream `arr[i]` or `arr[offset + i]`.
struct SparkAffineStream {
    unit: u32 = 0,
    node_id: u32 = 0,
    arr_id: u32 = 0,
    offset_id: u32 = 0,
    arr_ty: Ty = 0,
    elem_tag: wasmty::Tag = wasmty::Tag.unit,
    ptr_local: u32 = 0,
}

// Pre-hoisted outer scalar capture / constant / invariant expression.
struct SparkHoistedScalar {
    unit: u32 = 0,
    node_id: u32 = 0,
    tag: wasmty::Tag = wasmty::Tag.unit,
    scalar_local: u32 = 0xffffffff,
    vlocal: u32 = 0xffffffff,
}

// Local range-affine index alias `let idx = offset + i` inside a spark or for-loop body.
struct SparkAffineLocal {
    binding: u32 = 0,
    offset_id: u32 = 0,
}

// Fixed-capacity analysis/emission plan (zero heap allocations, Goose §7.8 safe).
struct SparkVecPlan {
    loop_id: u32 = 0, // 0 outside a loop that carries values
    spark_unit: u32 = 0,
    is_range: bool = false,
    iter_binding: u32 = 0,
    iter_tag: wasmty::Tag = wasmty::Tag.unit,
    out_tag: wasmty::Tag = wasmty::Tag.unit,
    budget: i64 = 128,
    locals: SparkVecLocal[64] = [SparkVecLocal {}; 64],
    locals_len: i64 = 0,
    affine_locals: SparkAffineLocal[8] = [SparkAffineLocal {}; 8],
    affine_locals_len: i64 = 0,
    streams: SparkAffineStream[16] = [SparkAffineStream {}; 16],
    streams_len: i64 = 0,
    hoisted: SparkHoistedScalar[32] = [SparkHoistedScalar {}; 32],
    hoisted_len: i64 = 0,
    index_local: u32 = 0,
    byte_off_local: u32 = 0,
    unroll_step: u32 = 0,
    iter_value_used: bool = false,
    uses_f32_canon: bool = false,
    nan_vlocal: u32 = 0xffffffff,
    const_words: u32[8] = [0; 8],
    const_vlocs: u32[8] = [0xffffffff; 8],
    const_len: i64 = 0,
    // Virtual SoA vector record parameter (e.g. `b` in `par_spark %[step_body b dt | b <- cur]`).
    soa_rec_unit: u32 = 0,
    soa_rec_binding: u32 = 0,
    soa_rec_inner_ty: Ty = 0,
    soa_rec_is_record: bool = false,
    soa_rec_vlocals: u32[16] = [0xffffffff; 16],
    soa_rec_tags: wasmty::Tag[16] = [wasmty::Tag.unit; 16],
    soa_rec_used: bool[16] = [false; 16],
}

fn findHoistedVecConst(plan: const SparkVecPlan&, word: u32) -> i64 {
    for i in 0..plan.const_len {
        if plan.const_words[i] == word { return i; }
    }
    return -1;
}
fn addHoistedVecConst(plan: SparkVecPlan&, word: u32) {
    if plan.const_len >= 8 || findHoistedVecConst(plan, word) >= 0 { return; }
    plan.const_words[plan.const_len] = word;
    plan.const_vlocs[plan.const_len] = 0xffffffff;
    plan.const_len += 1;
}
struct VecArgIds {
    len: i64 = 0,
    ids: u32[8] = [0; 8],
}

fn vecArgs1(a: u32) -> VecArgIds {
    var out = VecArgIds { len: 1, .. };
    out.ids[0] = a;
    return out;
}

fn vecArgs2(a: u32, b: u32) -> VecArgIds {
    var out = VecArgIds { len: 2, .. };
    out.ids[0] = a;
    out.ids[1] = b;
    return out;
}

fn vecArgsSlice(s: const u32[:]) -> VecArgIds {
    var out = VecArgIds {};
    if s.len > 8 { out.len = s.len; return out; }
    out.len = s.len;
    for at in 0..s.len { out.ids[at] = s[at]; }
    return out;
}

recursive fn collectVecExprConsts(g: Generator&, plan: SparkVecPlan&, m: const Module&, env: Env, id: u32, depth: i64 = 0) {
    if id == 0 || depth > 16 || plan.const_len >= 8 { return; }
    let n = m.node(id);
    match n.tag {
        constant => {
            let ty, _ = lowerInEnv(g, m, m.typeOf(id), env);
            if tagOf(g, ty) == wasmty::Tag.boolean {
                addHoistedVecConst(plan, if n.a != 0 { 0xffffffff } else { 0 });
            } else {
                addHoistedVecConst(plan, n.a);
            }
        },
        scalar, associated, logical => {
            collectVecExprConsts(g, plan, m, env, n.a, depth + 1);
            collectVecExprConsts(g, plan, m, env, n.b, depth + 1);
        },
        if_value => {
            collectVecExprConsts(g, plan, m, env, n.a, depth + 1);
            collectVecExprConsts(g, plan, m, env, n.b, depth + 1);
            collectVecExprConsts(g, plan, m, env, n.c, depth + 1);
        },
        project, return_ => { collectVecExprConsts(g, plan, m, env, n.a, depth + 1); },
        construct, bind => { collectVecExprConsts(g, plan, m, env, n.b, depth + 1); },
        suite, block_, product, record => {
            for c in m.children(id) { collectVecExprConsts(g, plan, m, env, c, depth + 1); }
        },
        call => {
            for a in m.call(id).arguments { collectVecExprConsts(g, plan, m, env, a, depth + 1); }
        },
        _ => {},
    }
}

fn sameOffsetExpr(m: const Module&, a: u32, b: u32) -> bool {
    if a == b { return true; }
    if a == 0 || b == 0 { return false; }
    let la = localRef(m, a);
    let lb = localRef(m, b);
    return la != 0 && la == lb;
}

fn findHoistedScalar(plan: const SparkVecPlan&, unit: u32, binding: u32) -> i64 {
    for i in 0..plan.hoisted_len {
        if plan.hoisted[i].unit == unit && plan.hoisted[i].node_id == binding { return i; }
    }
    return -1;
}

fn findVecLocal(plan: const SparkVecPlan&, unit: u32, binding: u32) -> i64 {
    var i = plan.locals_len;
    while i > 0 {
        i -= 1;
        if plan.locals[i].unit == unit && plan.locals[i].binding == binding { return i; }
    }
    return -1;
}
fn findAffineStream(plan: const SparkVecPlan&, unit: u32, node_id: u32) -> i64 {
    for i in 0..plan.streams_len {
        if plan.streams[i].unit == unit && plan.streams[i].node_id == node_id { return i; }
    }
    return -1;
}
// Vector tracing uses the existing i32x4/f32x4 lane representations (U8 and Bool pack 1 byte/lane).
fn isByteSparkTag(tag: wasmty::Tag) -> bool {
    return tag == wasmty::Tag.boolean || tag == wasmty::Tag.u8_;
}
fn isSparkLaneTag(tag: wasmty::Tag) -> bool {
    return tag == wasmty::Tag.u32_ || tag == wasmty::Tag.f32_ || tag == wasmty::Tag.boolean || tag == wasmty::Tag.u8_;
}
// Select the lane representation without changing the array's element type.
// A domain's register carrier alone does not determine its memory stride.
fn sparkMemoryLane(g: const Generator&, ty: Ty) -> wasmty::Tag {
    let tag = g.types.node(ty).tag;
    if tag != wasmty::Tag.domain { return tag; }
    if g.types.carrier(ty) != wasmty::u32_ || g.types.domainMemBytes(ty) != 4 { return wasmty::Tag.unit; }
    let known, lo, _, signed = g.types.domainBounds32(ty);
    if !known || signed || lo != 0 { return wasmty::Tag.unit; }
    return wasmty::Tag.u32_;
}
fn isContiguousScalarContainer(g: const Generator&, ty: Ty) -> wasmty::Tag, bool {
    let n = g.types.node(ty);
    if n.tag != wasmty::Tag.array && (n.tag != wasmty::Tag.view || g.module.has_host_ro) {
        return wasmty::Tag.unit, false;
    }
    let elem = sparkMemoryLane(g, n.a);
    if isSparkLaneTag(elem) { return elem, true; }
    return wasmty::Tag.unit, false;
}
fn lowerInEnv(g: Generator&, m: const Module&, tid: TId, env: Env) -> Ty, bool {
    let lowered, err = g.types.lower(m, tid, env);
    if err != Error.none { g.dropFailure(); return 0, false; }
    return lowered, true;
}

// A value the loop carries differs between lanes, so it cannot be hoisted.
fn carriedByLoop(plan: const SparkVecPlan&, m: const Module&, binding: u32) -> bool {
    if plan.loop_id == 0 { return false; }
    for carry in m.loopCarries(plan.loop_id) {
        if carry.iteration == binding { return true; }
    }
    return false;
}

// Whether `expr_id` is a trap-free lane-invariant U32 expression (valid as a
// range-affine stream offset or lane-invariant shift count).
recursive fn isInvariantScalarExpr(
    g: Generator&,
    f: const Fn&,
    plan: const SparkVecPlan&,
    m: const Module&,
    env: Env,
    id: u32,
    want_tag: wasmty::Tag,
    depth: i64,
) -> bool {
    if id == 0 || depth > 16 { return false; }
    let ty, ok = lowerInEnv(g, m, m.typeOf(id), env);
    if !ok || tagOf(g, ty) != want_tag { return false; }
    let n = m.node(id);
    match n.tag {
        constant => { return true; },
        reference => {
            let ref = m.reference(id);
            if ref.unit == 0 || ref.unit == m.unit {
                let vidx = findVecLocal(plan, m.unit, ref.binding);
                if vidx >= 0 {
                    return plan.locals[vidx].invariant && plan.locals[vidx].tag == want_tag;
                }
                if m.unit == f.unit {
                    if carriedByLoop(plan, m, ref.binding) { return false; }
                    let bound, present = bindGet(g, f, ref.binding);
                    if present {
                        let _, is_cell = withCellType(g, f, ref.binding);
                        return !is_cell && tagOf(g, bound.ty) == want_tag;
                    }
                }
            }
            // Non-exported module constant with Tag.constant root.
            let target = g.resolve(m, ref);
            if !g.hasUnit(target.unit) { return false; }
            let tm .= g.units[target.unit - 1];
            let body .= tm.body(target.binding);
            if !body || body.is_function || body.exported { return false; }
            if requiresEvidence(g, target) { return false; }
            let rn = tm.node(body.root);
            return rn.tag == core::Tag.constant;
        },
        scalar => {
            if n.c != 0 { return false; }
            if want_tag != wasmty::Tag.u32_ { return false; }
            match n.op {
                add, sub, mul, bit_and, bit_or, bit_xor, bit_andnot, shift_left, shift_right, shift_right_signed => {
                    return isInvariantScalarExpr(g, f, plan, m, env, n.a, want_tag, depth + 1) &&
                        isInvariantScalarExpr(g, f, plan, m, env, n.b, want_tag, depth + 1);
                },
                neg, abs, bit_not => {
                    return isInvariantScalarExpr(g, f, plan, m, env, n.a, want_tag, depth + 1);
                },
                _ => { return false; },
            }
        },
        _ => { return false; },
    }
}

// Emits a scalar i32 value for a validated invariant U32 expression (recording
// unpatchableOperand on any constant embedded in a shape/offset/shift).
recursive fn emitInvariantU32(
    g: Generator&,
    f: Fn&,
    plan: const SparkVecPlan&,
    m: const Module&,
    env: Env,
    id: u32,
) -> u32, Error {
    let n = m.node(id);
    match n.tag {
        constant => {
            reloc::unpatchableOperand(m.unit, id);
            return constLocal(g, f, n.a), Error.none;
        },
        reference => {
            let ref = m.reference(id);
            if ref.unit == 0 || ref.unit == m.unit {
                let vidx = findVecLocal(plan, m.unit, ref.binding);
                if vidx >= 0 {
                    assert(plan.locals[vidx].scalar_local != 0xffffffff);
                    return plan.locals[vidx].scalar_local, Error.none;
                }
                if m.unit == f.unit {
                    let bound, present = bindGet(g, f, ref.binding);
                    if present { return w(g, bound, 0), Error.none; }
                }
            }
            let target = g.resolve(m, ref);
            let tm .= g.units[target.unit - 1];
            let body .= tm.body(target.binding);
            assert(body);
            g.recordInlined(target.unit, target.binding);
            reloc::unpatchableOperand(target.unit, body.root);
            return constLocal(g, f, tm.node(body.root).a), Error.none;
        },
        scalar => {
            let lhs, lerr = emitInvariantU32(g, f, plan, m, env, n.a);
            if lerr != Error.none { return 0, lerr; }
            var rhs: u32 = 0;
            if n.b != 0 {
                let r, rerr = emitInvariantU32(g, f, plan, m, env, n.b);
                if rerr != Error.none { return 0, rerr; }
                rhs = r;
            }
            lget(g, lhs);
            if n.b != 0 { lget(g, rhs); }
            let serr = scalarOp(g, f, n.op, wasmty::u32_, id, false);
            if serr != Error.none { return 0, serr; }
            let dst = local32(g, f);
            lset(g, dst);
            return dst, Error.none;
        },
        _ => { return 0, g.fail(m, id, "unexpected invariant scalar expression in SIMD spark"); },
    }
}

fn isIterBindingRef(plan: const SparkVecPlan&, m: const Module&, id: u32) -> bool {
    if id == 0 || plan.iter_binding == 0 || m.unit != plan.spark_unit { return false; }
    let n = m.node(id);
    if n.tag != core::Tag.reference { return false; }
    let ref = m.reference(id);
    return (ref.unit == 0 || ref.unit == m.unit) && ref.binding == plan.iter_binding;
}

// Matches a range-affine index `i`, `offset + i`, or `i + offset` (range-only!).
// Returns `(matched, offset_expr_id)` where `offset_expr_id == 0` means `offset = 0`.
fn matchRangeAffineIndex(
    g: Generator&,
    f: const Fn&,
    plan: const SparkVecPlan&,
    m: const Module&,
    env: Env,
    idx_id: u32,
) -> bool, u32 {
    if !plan.is_range || plan.iter_binding == 0 || m.unit != plan.spark_unit { return false, 0; }
    if isIterBindingRef(plan, m, idx_id) { return true, 0; }
    let ref_b = localRef(m, idx_id);
    if ref_b != 0 {
        for ai in 0..plan.affine_locals_len {
            if plan.affine_locals[ai].binding == ref_b {
                return true, plan.affine_locals[ai].offset_id;
            }
        }
    }
    let n = m.node(idx_id);
    if (n.tag == core::Tag.scalar || n.tag == core::Tag.associated) && n.op == core::Op.add {
        let ty, ok = lowerInEnv(g, m, m.typeOf(idx_id), env);
        if !ok || tagOf(g, ty) != wasmty::Tag.u32_ { return false, 0; }
        if isIterBindingRef(plan, m, n.a) && isInvariantScalarExpr(g, f, plan, m, env, n.b, wasmty::Tag.u32_, 0) {
            return true, n.b;
        }
        if isIterBindingRef(plan, m, n.b) && isInvariantScalarExpr(g, f, plan, m, env, n.a, wasmty::Tag.u32_, 0) {
            return true, n.a;
        }
    }
    return false, 0;
}

// Checks whether an array expression `arr_id` in the spark unit is a trap-free
// outer array/view local or global pool of 4-byte scalar elements.
fn checkAffineStreamArray(
    g: Generator&,
    f: const Fn&,
    plan: const SparkVecPlan&,
    m: const Module&,
    env: Env,
    arr_id: u32,
) -> Ty, wasmty::Tag, bool {
    if m.unit != f.unit || arr_id == 0 { return 0, wasmty::Tag.unit, false; }
    let n = m.node(arr_id);
    if n.tag != core::Tag.reference { return 0, wasmty::Tag.unit, false; }
    let ref = m.reference(arr_id);
    if ref.unit == 0 || ref.unit == m.unit {
        if findVecLocal(plan, m.unit, ref.binding) >= 0 { return 0, wasmty::Tag.unit, false; }
        let bound, present = bindGet(g, f, ref.binding);
        if present {
            let _, is_cell = withCellType(g, f, ref.binding);
            if is_cell { return 0, wasmty::Tag.unit, false; }
            let etag, ok = isContiguousScalarContainer(g, bound.ty);
            if ok { return bound.ty, etag, true; }
            return 0, wasmty::Tag.unit, false;
        }
    }
    let target = g.resolve(m, ref);
    if !g.hasUnit(target.unit) { return 0, wasmty::Tag.unit, false; }
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body || body.is_function { return 0, wasmty::Tag.unit, false; }
    if requiresEvidence(g, target) { return 0, wasmty::Tag.unit, false; }
    let ty, ok = lowerInEnv(g, m, m.typeOf(arr_id), env);
    if !ok { return 0, wasmty::Tag.unit, false; }
    let tag = tagOf(g, ty);
    if tag != wasmty::Tag.array {
        return 0, wasmty::Tag.unit, false;
    }
    let etag, eok = isContiguousScalarContainer(g, ty);
    if !eok { return 0, wasmty::Tag.unit, false; }
    return ty, etag, true;
}

// Resolves a scalar machine op for a Tag.scalar / Tag.associated node without emitting code.
fn resolveSparkScalarOp(
    g: Generator&,
    m: const Module&,
    op_: core::Op,
    member: u32,
    use_dispatch: bool,
    operand_ty: Ty,
) -> core::Op, BindingRef, bool {
    var no_ref = BindingRef { 0, 0 };
    if !use_dispatch { return op_, no_ref, true; }
    let identity, has_identity = g.receiverIdentity(operand_ty);
    if !has_identity { return op_, no_ref, true; }
    var operator = types::Operator.none;
    if member == 0 {
        let found, has_op = operatorOf(op_);
        if !has_op { return op_, no_ref, true; }
        operator = found;
    }
    let target, has_target = g.dispatchTarget(m, identity, member, operator);
    if !has_target {
        if member == 0 { return op_, no_ref, true; }
        return core::Op.none, no_ref, false;
    }
    if !g.hasUnit(target.unit) { return core::Op.none, no_ref, false; }
    let defining .= g.units[target.unit - 1];
    let alias, has_alias = primitiveAlias(defining, target.binding);
    if has_alias {
        let prim = defining.primitive(alias);
        if prim.kind == core::PrimitiveKind.scalar && prim.op != core::Op.none {
            return prim.op, target, true;
        }
        return core::Op.none, no_ref, false;
    }
    // Non-primitive associated function (e.g. U32.bit_not, U32.ne, F32.min): handled via call inlining!
    return core::Op.none, target, true;
}

// Even a failed match can change the loop chosen after a literal edit.
// Track the original operand before testing its value.
fn loopLiteral(m: const Module&, id: u32) -> bool, u32 {
    if id == 0 { return false, 0; }
    let n = m.node(id);
    if n.tag != core::Tag.constant { return false, 0; }
    reloc::unpatchableOperand(m.unit, id);
    return n.b == 0, n.a;
}

fn isConstIntVal(m: const Module&, id: u32, want: u32) -> bool {
    let literal, value = loopLiteral(m, id);
    return literal && value == want;
}

fn matchSparkConstNonZeroU32(m: const Module&, id: u32) -> bool, u32 {
    let literal, value = loopLiteral(m, id);
    return literal && value != 0, value;
}
// Expects [vx] (`i32x4`) on stack; leaves exact unsigned [vx / d] or [vx % d] (`i32x4`)
// for any non-zero compile-time constant U32 divisor `d`, using Granlund-Montgomery
// widening multiplies (`i64x2.extmul_{low,high}_i32x4_u`).
fn emitSimdU32ConstDivRem(g: Generator&, f: const Fn&, d: u32, is_rem: bool) {
    if d == 1 {
        if is_rem {
            op(g, OP_drop);
            v128Const4(g, 0);
        }
        return;
    }
    let log = floorLog2U32(d);
    if (d & (d - 1)) == 0 {
        if is_rem {
            v128Const4(g, d - 1);
            simdOp(g, SIMD_v128_and);
        } else {
            i32Const(g, log);
            simdOp(g, SIMD_i32x4_shr_u);
        }
        return;
    }
    let vx = local(g, f, VT_v128);
    lset(g, vx);
    let vm = local(g, f, VT_v128);
    let d64 = d as u64;
    let scale = (1 as u64) << (32 + log);
    let rounding = d64 - scale % d64;
    let m_simple = scale / d64 + 1;
    if rounding <= ((1 as u64) << log) && m_simple <= 0xffffffff {
        v128Const4(g, m_simple as u32);
        lset(g, vm);
        lget(g, vx);
        lget(g, vm);
        simdOp(g, SIMD_i64x2_extmul_low_i32x4_u);
        i32Const(g, 32 + log);
        simdOp(g, SIMD_i64x2_shr_u);
        lget(g, vx);
        lget(g, vm);
        simdOp(g, SIMD_i64x2_extmul_high_i32x4_u);
        i32Const(g, 32 + log);
        simdOp(g, SIMD_i64x2_shr_u);
        emitI32x4Shuffle(g, 0, 2, 4, 6);
    } else {
        let shift = log + 1;
        let mult = reciprocalLow(d64, shift) as u32;
        v128Const4(g, mult);
        lset(g, vm);
        // Low 2 lanes: (((x * mult) >> 32) + x) >> shift
        lget(g, vx);
        lget(g, vm);
        simdOp(g, SIMD_i64x2_extmul_low_i32x4_u);
        i32Const(g, 32);
        simdOp(g, SIMD_i64x2_shr_u);
        lget(g, vx);
        simdOp(g, SIMD_i64x2_extend_low_i32x4_u);
        simdOp(g, SIMD_i64x2_add);
        i32Const(g, shift);
        simdOp(g, SIMD_i64x2_shr_u);
        // High 2 lanes: (((x * mult) >> 32) + x) >> shift
        lget(g, vx);
        lget(g, vm);
        simdOp(g, SIMD_i64x2_extmul_high_i32x4_u);
        i32Const(g, 32);
        simdOp(g, SIMD_i64x2_shr_u);
        lget(g, vx);
        simdOp(g, SIMD_i64x2_extend_high_i32x4_u);
        simdOp(g, SIMD_i64x2_add);
        i32Const(g, shift);
        simdOp(g, SIMD_i64x2_shr_u);
        emitI32x4Shuffle(g, 0, 2, 4, 6);
    }
    if is_rem {
        let vq = local(g, f, VT_v128);
        lset(g, vq);
        lget(g, vx);
        lget(g, vq);
        v128Const4(g, d);
        simdOp(g, SIMD_i32x4_mul);
        simdOp(g, SIMD_i32x4_sub);
    }
}
fn supportedSimdMachineOp(op_: core::Op, operand_tag: wasmty::Tag) -> bool {
    if operand_tag == wasmty::Tag.f32_ {
        match op_ {
            add, sub, mul, div, neg, abs, sqrt, floor, ceil, trunc,
            equal, not_equal, less, less_equal, greater, greater_equal,
            min, max, convert_f32_u32, convert_f32_i32 => { return true; },
            _ => { return false; },
        }
    }
    if operand_tag == wasmty::Tag.u32_ {
        match op_ {
            add, sub, mul, neg, abs,
            bit_and, bit_or, bit_xor, bit_not, bit_andnot,
            shift_left, shift_right, shift_right_signed,
            equal, not_equal, less, less_equal, greater, greater_equal,
            min, max, from_bits, convert_u32_f32, convert_i32_f32 => { return true; },
            // Integer div and rem can trap on zero divisor -> scalar fallback!
            _ => { return false; },
        }
    }
    if operand_tag == wasmty::Tag.u8_ {
        match op_ {
            add, sub, mul, bit_and, bit_or, bit_xor, bit_not,
            equal, not_equal, less, less_equal, greater, greater_equal,
            min, max => { return true; },
            _ => { return false; },
        }
    }
    if operand_tag == wasmty::Tag.boolean {
        match op_ {
            not_, equal, not_equal, less, less_equal, greater, greater_equal => { return true; },
            _ => { return false; },
        }
    }
    return false;
}
fn supportedSimdNumericConvert(src: wasmty::Tag, dst: wasmty::Tag) -> bool {
    if src == dst && isSparkLaneTag(src) && src != wasmty::Tag.boolean { return true; }
    if src == wasmty::Tag.u32_ {
        return dst == wasmty::Tag.u8_ || dst == wasmty::Tag.f32_;
    }
    if src == wasmty::Tag.u8_ {
        return dst == wasmty::Tag.u32_ || dst == wasmty::Tag.f32_;
    }
    if src == wasmty::Tag.f32_ {
        return dst == wasmty::Tag.u32_ || dst == wasmty::Tag.u8_;
    }
    return false;
}

fn isShiftOp(op_: core::Op) -> bool {
    return op_ == core::Op.shift_left || op_ == core::Op.shift_right || op_ == core::Op.shift_right_signed;
}

// Follows non-function reference alias chains (`const sqrt = F32.sqrt`, etc.)
// to their underlying target binding.
fn followAliasTarget(g: const Generator&, start: BindingRef) -> BindingRef {
    var cur = start;
    for step in 0..8 {
        if !g.hasUnit(cur.unit) { return cur; }
        let tm .= g.units[cur.unit - 1];
        let body .= tm.body(cur.binding);
        if !body || body.is_function { return cur; }
        if tm.node(body.root).tag != core::Tag.reference { return cur; }
        let next = g.resolve(tm, tm.reference(body.root));
        if next == cur { return cur; }
        cur = next;
    }
    return cur;
}

// Records `g.recordInlined` for every alias hop along `followAliasTarget`.
fn recordAliasChain(g: Generator&, start: BindingRef) -> BindingRef {
    var cur = start;
    for step in 0..8 {
        if !g.hasUnit(cur.unit) { return cur; }
        let tm .= g.units[cur.unit - 1];
        let body .= tm.body(cur.binding);
        if !body || body.is_function { return cur; }
        if tm.node(body.root).tag != core::Tag.reference { return cur; }
        let next = g.resolve(tm, tm.reference(body.root));
        if next == cur { return cur; }
        g.recordInlined(cur.unit, cur.binding);
        cur = next;
    }
    return cur;
}

// Checks whether a call to `target` with `arg_ids` can be vectorized as either
// a primitive op or an inlined trivial pure scalar leaf function.
recursive fn checkVecCall(
    g: Generator&,
    f: const Fn&,
    plan: SparkVecPlan&,
    m: const Module&,
    env: Env,
    target_in: BindingRef,
    arg_ids: VecArgIds,
    result_ty: Ty,
    inline_depth: i64,
    depth: i64,
) -> bool {
    let target = followAliasTarget(g, target_in);
    if !g.hasUnit(target.unit) { return false; }
    if requiresEvidence(g, target) { return false; }
    let tm .= g.units[target.unit - 1];
    let alias, has_alias = primitiveAlias(tm, target.binding);
    if has_alias {
        let prim = tm.primitive(alias);
        if prim.kind != core::PrimitiveKind.scalar || prim.arity != arg_ids.len || arg_ids.len == 0 || arg_ids.len > 2 {
            return false;
        }
        let a0_ty, ok0 = lowerInEnv(g, m, m.typeOf(arg_ids.ids[0]), env);
        if !ok0 { return false; }
        let a0_tag = tagOf(g, a0_ty);
        if prim.op == core::Op.numeric_convert {
            if arg_ids.len != 1 || !supportedSimdNumericConvert(a0_tag, tagOf(g, result_ty)) { return false; }
        } else if a0_tag == wasmty::Tag.u32_ && arg_ids.len == 2 &&
            (prim.op == core::Op.div || prim.op == core::Op.rem) {
            let dok, _ = matchSparkConstNonZeroU32(m, arg_ids.ids[1]);
            if !dok { return false; }
            return checkVecExpr(g, f, plan, m, env, arg_ids.ids[0], inline_depth, depth + 1, false);
        } else if !supportedSimdMachineOp(prim.op, a0_tag) {
            return false;
        }
        if a0_tag == wasmty::Tag.f32_ && isCanonicalF32Op(prim.op) { plan.uses_f32_canon = true; }
        if !checkVecExpr(g, f, plan, m, env, arg_ids.ids[0], inline_depth, depth + 1, false) { return false; }
        if arg_ids.len == 2 {
            if isShiftOp(prim.op) {
                return isInvariantScalarExpr(g, f, plan, m, env, arg_ids.ids[1], wasmty::Tag.u32_, 0);
            }
            let a1_ty, ok1 = lowerInEnv(g, m, m.typeOf(arg_ids.ids[1]), env);
            if !ok1 || tagOf(g, a1_ty) != a0_tag { return false; }
            if !checkVecExpr(g, f, plan, m, env, arg_ids.ids[1], inline_depth, depth + 1, false) { return false; }
        }
        return true;
    }
    if inline_depth >= 4 { return false; }
    let body .= tm.body(target.binding);
    if !body || !body.is_function || body.runtime { return false; }
    if squid_parse_ast::isNoInlineHint(tm.binding(target.binding).capability_parameters.inline_hint) { return false; }
    let params = tm.bodyParameters(body);
    if params.len != arg_ids.len || params.len == 0 || params.len > 8 { return false; }
    // Lower callee function type from concrete argument and result types.
    var arg_tys: Ty[8] = [0; 8];
    var arg_inv: bool[8] = [false; 8];
    for at in 0..arg_ids.len {
        let aty, aok = lowerInEnv(g, m, m.typeOf(arg_ids.ids[at]), env);
        if !aok || !isSparkLaneTag(tagOf(g, aty)) { return false; }
        arg_tys[at] = aty;
        arg_inv[at] = isInvariantScalarExpr(g, f, plan, m, env, arg_ids.ids[at], tagOf(g, aty), 0);
        if !checkVecExpr(g, f, plan, m, env, arg_ids.ids[at], inline_depth, depth + 1, false) { return false; }
    }
    var curried_ty = result_ty;
    var at = arg_ids.len;
    while at > 0 {
        at -= 1;
        let wrapped, werr = g.types.function(arg_tys[at], curried_ty);
        if werr != Error.none { return false; }
        curried_ty = wrapped;
    }
    var sub_env = Env {};
    g.types.match_(tm, tm.binding(body.binding).ty, curried_ty, sub_env);
    if body.scheme.obligations.len != 0 {
        let solved = g.solveObligationsPublic(tm, body.scheme.obligations, sub_env);
        if solved != Error.none { g.dropFailure(); return false; }
    }
    for v in tm.types.list(body.scheme.variables) {
        let _, verr = g.types.lower(tm, v, sub_env);
        if verr != Error.none { g.dropFailure(); return false; }
    }
    let mark = plan.locals_len;
    if mark + params.len > 64 { return false; }
    for param, pi in params {
        let pty, pok = lowerInEnv(g, tm, param.ty, sub_env);
        if !pok || pty != arg_tys[pi] { plan.locals_len = mark; return false; }
        let ptag = tagOf(g, pty);
        plan.locals[plan.locals_len] = SparkVecLocal {
            unit: tm.unit,
            binding: param.binding,
            tag: ptag,
            is_mask: ptag == wasmty::Tag.boolean,
            invariant: arg_inv[pi],
        };
        plan.locals_len += 1;
    }
    let ok = checkVecExpr(g, f, plan, tm, sub_env, body.root, inline_depth + 1, depth + 1, true);
    plan.locals_len = mark;
    return ok;
}

// A short range inside a mapper carries one independent state per
// lane. Every lane runs the same number of iterations. Only the exact
// straight-line, total update is eligible.
fn vectorUpdate(plan: const SparkVecPlan&, m: const Module&, id: u32) -> u32 {
    let info = m.loopInfo(id);
    let carries = m.loopCarries(id);
    if plan.is_range || info.kind != core::LoopKind.range || info.pattern == 0 || info.can_exit || carries.len != 1 ||
        m.pattern(info.pattern).tag != core::PatternTag.bind || plan.locals_len + 2 > 64 { return 0; }
    let valid, count = matchSparkConstNonZeroU32(m, info.end);
    if !valid || count > 16 || !isConstIntVal(m, info.first, 0) { return 0; }
    let carry = carries[0];
    let input = findVecLocal(plan, m.unit, carry.incoming);
    if input < 0 || plan.locals[input].tag != wasmty::Tag.u32_ { return 0; }
    if m.node(info.body).tag != core::Tag.suite { return 0; }
    let stmts = m.children(info.body);
    if stmts.len != 1 { return 0; }
    let update = m.node(stmts[0]);
    if update.tag != core::Tag.bind || update.c != 1 || update.a != carry.backedge { return 0; }
    return update.b;
}

fn bindVecWord(plan: SparkVecPlan&, unit: u32, binding: u32, loc: u32 = 0) {
    plan.locals[plan.locals_len] = SparkVecLocal { unit: unit, binding: binding, tag: wasmty::Tag.u32_, vlocal: loc };
    plan.locals_len += 1;
}

// Recursive vectorizability validator & affine-stream collector.
recursive fn checkVecExpr(
    g: Generator&,
    f: const Fn&,
    plan: SparkVecPlan&,
    m: const Module&,
    env: Env,
    id: u32,
    inline_depth: i64,
    depth: i64,
    allow_return: bool,
) -> bool {
    if id == 0 || depth > 48 || plan.budget <= 0 { return false; }
    plan.budget -= 1;
    let n = m.node(id);
    match n.tag {
        constant => {
            let ty, ok = lowerInEnv(g, m, m.typeOf(id), env);
            return ok && isSparkLaneTag(tagOf(g, ty));
        },
        reference => {
            let ty, ok = lowerInEnv(g, m, m.typeOf(id), env);
            if !ok || !isSparkLaneTag(tagOf(g, ty)) { return false; }
            let want_tag = tagOf(g, ty);
            let ref = m.reference(id);
            if ref.unit == 0 || ref.unit == m.unit {
                let vidx = findVecLocal(plan, m.unit, ref.binding);
                if vidx >= 0 {
                    if vidx == 0 && plan.iter_binding != 0 && m.unit == plan.spark_unit && ref.binding == plan.iter_binding {
                        plan.iter_value_used = true;
                    }
                    return plan.locals[vidx].tag == want_tag;
                }
                if m.unit == f.unit {
                    if carriedByLoop(plan, m, ref.binding) { return false; }
                    let bound, present = bindGet(g, f, ref.binding);
                    if present {
                        let _, is_cell = withCellType(g, f, ref.binding);
                        if is_cell || tagOf(g, bound.ty) != want_tag { return false; }
                        if findHoistedScalar(plan, m.unit, ref.binding) < 0 {
                            if plan.hoisted_len == plan.hoisted.len { return false; }
                            plan.hoisted[plan.hoisted_len] = SparkHoistedScalar {
                                unit: m.unit,
                                node_id: ref.binding,
                                tag: want_tag,
                                scalar_local: w(g, bound, 0),
                            };
                            plan.hoisted_len += 1;
                        }
                        return true;
                    }
                }
            }
            let target = g.resolve(m, ref);
            if !g.hasUnit(target.unit) { return false; }
            let tm .= g.units[target.unit - 1];
            let body .= tm.body(target.binding);
            if !body || body.is_function || body.exported || requiresEvidence(g, target) { return false; }
            return tm.node(body.root).tag == core::Tag.constant;
        },
        scalar => {
            let res_ty, rok = lowerInEnv(g, m, m.typeOf(id), env);
            if !rok || !isSparkLaneTag(tagOf(g, res_ty)) { return false; }
            let a_ty, aok = lowerInEnv(g, m, m.typeOf(n.a), env);
            if !aok || !isSparkLaneTag(tagOf(g, a_ty)) { return false; }
            let a_tag = tagOf(g, a_ty);
            let machine, disp_target, resolved = resolveSparkScalarOp(g, m, n.op, 0, n.c == 1, a_ty);
            if !resolved { return false; }
            if machine == core::Op.none {
                if disp_target.binding == 0 { return false; }
                if n.b != 0 {
                    return checkVecCall(g, f, plan, m, env, disp_target, vecArgs2(n.a, n.b), res_ty, inline_depth, depth + 1);
                }
                return checkVecCall(g, f, plan, m, env, disp_target, vecArgs1(n.a), res_ty, inline_depth, depth + 1);
            }
            let is_const_div_rem = a_tag == wasmty::Tag.u32_ && n.b != 0 &&
                (machine == core::Op.div || machine == core::Op.rem);
            if is_const_div_rem {
                let dok, _ = matchSparkConstNonZeroU32(m, n.b);
                if !dok { return false; }
                return checkVecExpr(g, f, plan, m, env, n.a, inline_depth, depth + 1, false);
            }
            if !supportedSimdMachineOp(machine, a_tag) { return false; }
            if a_tag == wasmty::Tag.f32_ && isCanonicalF32Op(machine) { plan.uses_f32_canon = true; }
            if !checkVecExpr(g, f, plan, m, env, n.a, inline_depth, depth + 1, false) { return false; }
            if n.b != 0 {
                if isShiftOp(machine) {
                    return isInvariantScalarExpr(g, f, plan, m, env, n.b, wasmty::Tag.u32_, 0);
                }
                let b_ty, bok = lowerInEnv(g, m, m.typeOf(n.b), env);
                if !bok || tagOf(g, b_ty) != a_tag { return false; }
                if !checkVecExpr(g, f, plan, m, env, n.b, inline_depth, depth + 1, false) { return false; }
            }
            return true;
        },
        associated => {
            let res_ty, rok = lowerInEnv(g, m, m.typeOf(id), env);
            if !rok || !isSparkLaneTag(tagOf(g, res_ty)) { return false; }
            let a_ty, aok = lowerInEnv(g, m, m.typeOf(n.a), env);
            if !aok || !isSparkLaneTag(tagOf(g, a_ty)) { return false; }
            let a_tag = tagOf(g, a_ty);
            let machine, disp_target, resolved = resolveSparkScalarOp(g, m, n.op, n.c, true, a_ty);
            if !resolved { return false; }
            if machine == core::Op.none {
                if disp_target.binding == 0 { return false; }
                if n.b != 0 {
                    return checkVecCall(g, f, plan, m, env, disp_target, vecArgs2(n.a, n.b), res_ty, inline_depth, depth + 1);
                }
                return checkVecCall(g, f, plan, m, env, disp_target, vecArgs1(n.a), res_ty, inline_depth, depth + 1);
            }
            let is_const_div_rem = a_tag == wasmty::Tag.u32_ && n.b != 0 &&
                (machine == core::Op.div || machine == core::Op.rem);
            if is_const_div_rem {
                let dok, _ = matchSparkConstNonZeroU32(m, n.b);
                if !dok { return false; }
                return checkVecExpr(g, f, plan, m, env, n.a, inline_depth, depth + 1, false);
            }
            if !supportedSimdMachineOp(machine, a_tag) { return false; }
            if a_tag == wasmty::Tag.f32_ && isCanonicalF32Op(machine) { plan.uses_f32_canon = true; }
            if !checkVecExpr(g, f, plan, m, env, n.a, inline_depth, depth + 1, false) { return false; }
            if n.b != 0 {
                if isShiftOp(machine) {
                    return isInvariantScalarExpr(g, f, plan, m, env, n.b, wasmty::Tag.u32_, 0);
                }
                let b_ty, bok = lowerInEnv(g, m, m.typeOf(n.b), env);
                if !bok || tagOf(g, b_ty) != a_tag { return false; }
                if !checkVecExpr(g, f, plan, m, env, n.b, inline_depth, depth + 1, false) { return false; }
            }
            return true;
        },
        logical => {
            // Both operands must be total & trap-free so branchless v128.and / v128.or is exact.
            return checkVecExpr(g, f, plan, m, env, n.a, inline_depth, depth + 1, false) &&
                checkVecExpr(g, f, plan, m, env, n.b, inline_depth, depth + 1, false);
        },
        if_value => {
            let res_ty, rok = lowerInEnv(g, m, m.typeOf(id), env);
            if !rok || !isSparkLaneTag(tagOf(g, res_ty)) { return false; }
            let t_ty, tok = lowerInEnv(g, m, m.typeOf(n.b), env);
            let e_ty, eok = lowerInEnv(g, m, m.typeOf(n.c), env);
            if !tok || !eok || t_ty != res_ty || e_ty != res_ty { return false; }
            return checkVecExpr(g, f, plan, m, env, n.a, inline_depth, depth + 1, false) &&
                checkVecExpr(g, f, plan, m, env, n.b, inline_depth, depth + 1, false) &&
                checkVecExpr(g, f, plan, m, env, n.c, inline_depth, depth + 1, false);
        },
        return_ => {
            if !allow_return { return false; }
            return checkVecExpr(g, f, plan, m, env, n.a, inline_depth, depth + 1, false);
        },
        block_, suite => {
            let child_len = m.children(id).len;
            if child_len == 0 { return false; }
            let mark = plan.locals_len;
            var ok = true;
            for at in 0..(child_len - 1) {
                let child = m.children(id)[at];
                let cn = m.node(child);
                if cn.tag == core::Tag.bind && cn.c == 0 && m.binding(cn.a).scheme.variables.len == 0 {
                    let bty, bok = lowerInEnv(g, m, m.typeOf(cn.b), env);
                    if !bok || !isSparkLaneTag(tagOf(g, bty)) || plan.locals_len >= 64 { ok = false; break; }
                    if !checkVecExpr(g, f, plan, m, env, cn.b, inline_depth, depth + 1, false) { ok = false; break; }
                    let btag = tagOf(g, bty);
                    let inv = isInvariantScalarExpr(g, f, plan, m, env, cn.b, btag, 0);
                    plan.locals[plan.locals_len] = SparkVecLocal {
                        unit: m.unit,
                        binding: cn.a,
                        tag: btag,
                        is_mask: btag == wasmty::Tag.boolean,
                        invariant: inv,
                    };
                    plan.locals_len += 1;
                } else if cn.tag == core::Tag.loop_ {
                    let rhs = vectorUpdate(plan, m, child);
                    if rhs == 0 { ok = false; break; }
                    let carry = m.loopCarries(child)[0];
                    let outer = plan.locals_len;
                    bindVecWord(plan, m.unit, carry.iteration);
                    bindVecWord(plan, m.unit, m.pattern(m.loopInfo(child).pattern).a);
                    ok = checkVecExpr(g, f, plan, m, env, rhs, inline_depth, depth + 1, false);
                    plan.locals_len = outer;
                    if !ok { break; }
                    bindVecWord(plan, m.unit, carry.outgoing);
                } else if cn.tag == core::Tag.pattern_bind && cn.c == 0 {
                    let pat = m.pattern(cn.a);
                    if pat.tag != core::PatternTag.bind && pat.tag != core::PatternTag.wildcard { ok = false; break; }
                    let bty, bok = lowerInEnv(g, m, m.typeOf(cn.b), env);
                    if !bok || !isSparkLaneTag(tagOf(g, bty)) || plan.locals_len >= 64 { ok = false; break; }
                    if !checkVecExpr(g, f, plan, m, env, cn.b, inline_depth, depth + 1, false) { ok = false; break; }
                    if pat.tag == core::PatternTag.bind {
                        let btag = tagOf(g, bty);
                        let inv = isInvariantScalarExpr(g, f, plan, m, env, cn.b, btag, 0);
                        plan.locals[plan.locals_len] = SparkVecLocal {
                            unit: m.unit,
                            binding: pat.a,
                            tag: btag,
                            is_mask: btag == wasmty::Tag.boolean,
                            invariant: inv,
                        };
                        plan.locals_len += 1;
                    }
                } else {
                    ok = false;
                    break;
                }
            }
            if ok {
                let last = m.children(id)[child_len - 1];
                let allow_tail_ret = allow_return || n.tag == core::Tag.block_;
                ok = checkVecExpr(g, f, plan, m, env, last, inline_depth, depth + 1, allow_tail_ret);
            }
            plan.locals_len = mark;
            return ok;
        },
        call => {
            let info = m.call(id);
            let res_ty, rok = lowerInEnv(g, m, m.typeOf(id), env);
            if !rok || !isSparkLaneTag(tagOf(g, res_ty)) { return false; }
            let target = g.resolve(m, info.target);
            return checkVecCall(g, f, plan, m, env, target, vecArgsSlice(info.arguments), res_ty, inline_depth, depth + 1);
        },
        project => {
            let proj = m.projection(n.b);
            if proj.field == 0 { return false; }
            let res_ty, rok = lowerInEnv(g, m, m.typeOf(id), env);
            if !rok || !isSparkLaneTag(tagOf(g, res_ty)) { return false; }
            // Virtual SoA record field projection `b.field` -> direct v128 column register!
            // Nominal single-variant records (`type Body is data = $Body { ... }`) have
            // `projectionVariants.len == 1`, so check SoA before rejecting variants.
            if plan.soa_rec_binding != 0 && m.unit == plan.soa_rec_unit && plan.soa_rec_is_record &&
                m.projectionVariants(n.b).len <= 1 && localRef(m, n.a) == plan.soa_rec_binding {
                let fname, has_fn = g.types.fieldNameOf(m, proj.field, true);
                if has_fn {
                    let fi = g.types.findField(plan.soa_rec_inner_ty, fname);
                    if fi >= 0 && fi < 16 && plan.soa_rec_tags[fi] == tagOf(g, res_ty) {
                        plan.soa_rec_used[fi] = true;
                        return true;
                    }
                }
                return false;
            }
            if m.projectionVariants(n.b).len != 0 { return false; }
            let recv_ty, rec_ok = lowerInEnv(g, m, m.typeOf(n.a), env);
            if !rec_ok || !isSparkLaneTag(tagOf(g, recv_ty)) { return false; }
            let identity, has_ident = g.receiverIdentity(recv_ty);
            if !has_ident { return false; }
            let target, has_target = g.dispatchTarget(m, identity, proj.field, types::Operator.none);
            if !has_target { return false; }
            return checkVecCall(g, f, plan, m, env, target, vecArgs1(n.a), res_ty, inline_depth, depth + 1);
        },
        array_op, storage => {
            // Range-affine contiguous stream loads ONLY (`arr[i]` or `arr[offset + i]`
            // inside a range generator). Array-generator gathers fall back to scalar!
            if !plan.is_range || m.unit != plan.spark_unit { return false; }
            var is_read = false;
            if n.tag == core::Tag.array_op {
                is_read = m.arrayOperation(id) == squid_backend_collection_ops::Op.get;
            } else {
                let sop, serr = ops::opFromCode(n.c);
                is_read = serr == squid_error::Error.none && sop == ops::Op.read;
            }
            if !is_read { return false; }
            let children = m.children(id);
            if children.len != 2 { return false; }
            let arr_ty, elem_tag, arr_ok = checkAffineStreamArray(g, f, plan, m, env, children[0]);
            if !arr_ok { return false; }
            let idx_ok, offset_id = matchRangeAffineIndex(g, f, plan, m, env, children[1]);
            if !idx_ok { return false; }
            if findAffineStream(plan, m.unit, id) < 0 {
                if plan.streams_len >= 16 { return false; }
                plan.streams[plan.streams_len] = SparkAffineStream {
                    unit: m.unit,
                    node_id: id,
                    arr_id: children[0],
                    offset_id: offset_id,
                    arr_ty: arr_ty,
                    elem_tag: elem_tag,
                };
                plan.streams_len += 1;
            }
            return true;
        },
        _ => { return false; },
    }
}

// Emits a single SIMD machine op on operands already on the Wasm operand stack
// (except shifts, which take `(v128, i32)`). Leaves the resulting `v128` on top.
fn emitSimdMachineOp(
    g: Generator&,
    f: const Fn&,
    op_: core::Op,
    operand_tag: wasmty::Tag,
    elide_nan: bool,
    nan_vlocal: u32,
) {
    if operand_tag == wasmty::Tag.f32_ {
        let skip_nan = elide_nan || f.defer_f32_nan;
        match op_ {
            add => { simdOp(g, SIMD_f32x4_add); if !skip_nan { canonicalizeF32x4(g, f, nan_vlocal); } },
            sub => { simdOp(g, SIMD_f32x4_sub); if !skip_nan { canonicalizeF32x4(g, f, nan_vlocal); } },
            mul => { simdOp(g, SIMD_f32x4_mul); if !skip_nan { canonicalizeF32x4(g, f, nan_vlocal); } },
            div => { simdOp(g, SIMD_f32x4_div); if !skip_nan { canonicalizeF32x4(g, f, nan_vlocal); } },
            sqrt => { simdOp(g, SIMD_f32x4_sqrt); if !skip_nan { canonicalizeF32x4(g, f, nan_vlocal); } },
            floor => { simdOp(g, SIMD_f32x4_floor); if !skip_nan { canonicalizeF32x4(g, f, nan_vlocal); } },
            ceil => { simdOp(g, SIMD_f32x4_ceil); if !skip_nan { canonicalizeF32x4(g, f, nan_vlocal); } },
            trunc => { simdOp(g, SIMD_f32x4_trunc); if !skip_nan { canonicalizeF32x4(g, f, nan_vlocal); } },
            neg => { simdOp(g, SIMD_f32x4_neg); },
            abs => { simdOp(g, SIMD_f32x4_abs); },
            bits => {},
            convert_f32_u32 => {
                if wasm::relaxedSimdEnabled() { simdOp(g, SIMD_i32x4_relaxed_trunc_f32x4_u); }
                else { simdOp(g, SIMD_i32x4_trunc_sat_f32x4_u); }
            },
            convert_f32_i32 => {
                if wasm::relaxedSimdEnabled() { simdOp(g, SIMD_i32x4_relaxed_trunc_f32x4_s); }
                else { simdOp(g, SIMD_i32x4_trunc_sat_f32x4_s); }
            },
            equal => { simdOp(g, SIMD_f32x4_eq); },
            not_equal => { simdOp(g, SIMD_f32x4_ne); },
            less => { simdOp(g, SIMD_f32x4_lt); },
            less_equal => { simdOp(g, SIMD_f32x4_le); },
            greater => { simdOp(g, SIMD_f32x4_gt); },
            greater_equal => { simdOp(g, SIMD_f32x4_ge); },
            min, max => {
                if wasm::relaxedSimdEnabled() {
                    if op_ == core::Op.min { simdOp(g, SIMD_f32x4_relaxed_min); }
                    else { simdOp(g, SIMD_f32x4_relaxed_max); }
                } else {
                    // Match prelude `if a < b then a else b` (NaN and -0/+0 exact!).
                    let rb = local(g, f, VT_v128);
                    let la = local(g, f, VT_v128);
                    lset(g, rb);
                    lset(g, la);
                    lget(g, la);
                    lget(g, rb);
                    lget(g, la);
                    lget(g, rb);
                    if op_ == core::Op.min { simdOp(g, SIMD_f32x4_lt); } else { simdOp(g, SIMD_f32x4_gt); }
                    simdOp(g, SIMD_v128_bitselect);
                }
            },
            _ => { abort("unsupported F32 SIMD op"); },
        }
        return;
    }
    if operand_tag == wasmty::Tag.u32_ {
        match op_ {
            add => { simdOp(g, SIMD_i32x4_add); },
            sub => { simdOp(g, SIMD_i32x4_sub); },
            mul => { simdOp(g, SIMD_i32x4_mul); },
            neg => { simdOp(g, SIMD_i32x4_neg); },
            abs => {},
            bit_and => { simdOp(g, SIMD_v128_and); },
            bit_or => { simdOp(g, SIMD_v128_or); },
            bit_xor => { simdOp(g, SIMD_v128_xor); },
            bit_not => { simdOp(g, SIMD_v128_not); },
            bit_andnot => { simdOp(g, SIMD_v128_andnot); },
            shift_left => { simdOp(g, SIMD_i32x4_shl); },
            shift_right => { simdOp(g, SIMD_i32x4_shr_u); },
            shift_right_signed => { simdOp(g, SIMD_i32x4_shr_s); },
            from_bits => {},
            convert_u32_f32 => { simdOp(g, SIMD_f32x4_convert_i32x4_u); },
            convert_i32_f32 => { simdOp(g, SIMD_f32x4_convert_i32x4_s); },
            equal => { simdOp(g, SIMD_i32x4_eq); },
            not_equal => { simdOp(g, SIMD_i32x4_ne); },
            less => { simdOp(g, SIMD_i32x4_lt_u); },
            less_equal => { simdOp(g, SIMD_i32x4_le_u); },
            greater => { simdOp(g, SIMD_i32x4_gt_u); },
            greater_equal => { simdOp(g, SIMD_i32x4_ge_u); },
            min, max => {
                let rb = local(g, f, VT_v128);
                let la = local(g, f, VT_v128);
                lset(g, rb);
                lset(g, la);
                lget(g, la);
                lget(g, rb);
                lget(g, la);
                lget(g, rb);
                if op_ == core::Op.min { simdOp(g, SIMD_i32x4_lt_u); } else { simdOp(g, SIMD_i32x4_gt_u); }
                simdOp(g, SIMD_v128_bitselect);
            },
            _ => { abort("unsupported U32 SIMD op"); },
        }
        return;
    }
    if operand_tag == wasmty::Tag.u8_ {
        match op_ {
            add => { simdOp(g, SIMD_i32x4_add); v128Const4(g, 0xff); simdOp(g, SIMD_v128_and); },
            sub => { simdOp(g, SIMD_i32x4_sub); v128Const4(g, 0xff); simdOp(g, SIMD_v128_and); },
            mul => { simdOp(g, SIMD_i32x4_mul); v128Const4(g, 0xff); simdOp(g, SIMD_v128_and); },
            bit_and => { simdOp(g, SIMD_v128_and); },
            bit_or => { simdOp(g, SIMD_v128_or); },
            bit_xor => { simdOp(g, SIMD_v128_xor); },
            bit_not => { simdOp(g, SIMD_v128_not); v128Const4(g, 0xff); simdOp(g, SIMD_v128_and); },
            equal => { simdOp(g, SIMD_i32x4_eq); },
            not_equal => { simdOp(g, SIMD_i32x4_ne); },
            less => { simdOp(g, SIMD_i32x4_lt_u); },
            less_equal => { simdOp(g, SIMD_i32x4_le_u); },
            greater => { simdOp(g, SIMD_i32x4_gt_u); },
            greater_equal => { simdOp(g, SIMD_i32x4_ge_u); },
            min, max => {
                let rb = local(g, f, VT_v128);
                let la = local(g, f, VT_v128);
                lset(g, rb);
                lset(g, la);
                lget(g, la);
                lget(g, rb);
                lget(g, la);
                lget(g, rb);
                if op_ == core::Op.min { simdOp(g, SIMD_i32x4_lt_u); } else { simdOp(g, SIMD_i32x4_gt_u); }
                simdOp(g, SIMD_v128_bitselect);
            },
            _ => { abort("unsupported U8 SIMD op"); },
        }
        return;
    }
    // Bool masks (0x00000000 or 0xffffffff per lane).
    match op_ {
        not_ => { simdOp(g, SIMD_v128_not); },
        equal => { simdOp(g, SIMD_i32x4_eq); },
        not_equal => { simdOp(g, SIMD_i32x4_ne); },
        less => { simdOp(g, SIMD_i32x4_lt_u); },
        less_equal => { simdOp(g, SIMD_i32x4_le_u); },
        greater => { simdOp(g, SIMD_i32x4_gt_u); },
        greater_equal => { simdOp(g, SIMD_i32x4_ge_u); },
        _ => { abort("unsupported Bool SIMD op"); },
    }
}

// Emits a vectorized call (either primitive alias or inlined scalar leaf helper),
// leaving one `v128` on top of the stack.
recursive fn emitVecCall(
    g: Generator&,
    f: Fn&,
    plan: SparkVecPlan&,
    m: const Module&,
    env: Env,
    target_in: BindingRef,
    arg_ids: VecArgIds,
    result_ty: Ty,
    elide_nan: bool,
) -> Error {
    let target = recordAliasChain(g, target_in);
    let tm .= g.units[target.unit - 1];
    let alias, has_alias = primitiveAlias(tm, target.binding);
    if has_alias {
        g.recordInlined(target.unit, target.binding);
        let prim = tm.primitive(alias);
        let a0_ty, _ = lowerInEnv(g, m, m.typeOf(arg_ids.ids[0]), env);
        let a0_tag = tagOf(g, a0_ty);
        if a0_tag == wasmty::Tag.u32_ && arg_ids.len == 2 &&
            (prim.op == core::Op.div || prim.op == core::Op.rem) {
            let dok, dv = matchSparkConstNonZeroU32(m, arg_ids.ids[1]);
            if dok {
                let err0 = emitVecExpr(g, f, plan, m, env, arg_ids.ids[0], false);
                if err0 != Error.none { return err0; }
                emitSimdU32ConstDivRem(g, f, dv, prim.op == core::Op.rem);
                return Error.none;
            }
        }
        let child_elide = a0_tag == wasmty::Tag.f32_ && isCanonicalF32Consumer(prim.op);
        let err0 = emitVecExpr(g, f, plan, m, env, arg_ids.ids[0], child_elide);
        if err0 != Error.none { return err0; }
        if arg_ids.len == 2 {
            if isShiftOp(prim.op) {
                let s_loc, serr = emitInvariantU32(g, f, plan, m, env, arg_ids.ids[1]);
                if serr != Error.none { return serr; }
                lget(g, s_loc);
            } else {
                let err1 = emitVecExpr(g, f, plan, m, env, arg_ids.ids[1], child_elide);
                if err1 != Error.none { return err1; }
            }
        }
        if prim.op == core::Op.numeric_convert {
            let dst_tag = tagOf(g, result_ty);
            if a0_tag == dst_tag || (a0_tag == wasmty::Tag.u8_ && dst_tag == wasmty::Tag.u32_) {
                // Already exact in i32x4 lanes.
            } else if a0_tag == wasmty::Tag.u32_ && dst_tag == wasmty::Tag.u8_ {
                if !isU8MaskedNode(m, arg_ids.ids[0]) {
                    v128Const4(g, 0xff);
                    simdOp(g, SIMD_v128_and);
                }
            } else if (a0_tag == wasmty::Tag.u32_ || a0_tag == wasmty::Tag.u8_) && dst_tag == wasmty::Tag.f32_ {
                simdOp(g, SIMD_f32x4_convert_i32x4_u);
            } else if a0_tag == wasmty::Tag.f32_ && (dst_tag == wasmty::Tag.u32_ || dst_tag == wasmty::Tag.u8_) {
                if wasm::relaxedSimdEnabled() { simdOp(g, SIMD_i32x4_relaxed_trunc_f32x4_u); }
                else { simdOp(g, SIMD_i32x4_trunc_sat_f32x4_u); }
                if dst_tag == wasmty::Tag.u8_ {
                    v128Const4(g, 255);
                    simdOp(g, SIMD_i32x4_min_u);
                }
            } else {
                abort("unsupported SIMD numeric_convert");
            }
            return Error.none;
        }
        emitSimdMachineOp(g, f, prim.op, a0_tag, elide_nan, plan.nan_vlocal);
        return Error.none;
    }
    let body .= tm.body(target.binding);
    assert(body);
    g.recordInlined(target.unit, target.binding);
    let params = tm.bodyParameters(body);
    var arg_tys: Ty[8] = [0; 8];
    var arg_vlocals: u32[8] = [0; 8];
    var arg_inv: bool[8] = [false; 8];
    var arg_slocals: u32[8] = [0xffffffff; 8];
    for at in 0..arg_ids.len {
        let aty, _ = lowerInEnv(g, m, m.typeOf(arg_ids.ids[at]), env);
        let atag = tagOf(g, aty);
        arg_tys[at] = aty;
        // Always canonicalize helper arguments so elision never crosses into an inlined body.
        let aerr = emitVecExpr(g, f, plan, m, env, arg_ids.ids[at], false);
        if aerr != Error.none { return aerr; }
        let vl = local(g, f, VT_v128);
        lset(g, vl);
        arg_vlocals[at] = vl;
        if atag == wasmty::Tag.u32_ && isInvariantScalarExpr(g, f, plan, m, env, arg_ids.ids[at], wasmty::Tag.u32_, 0) {
            let sl, serr = emitInvariantU32(g, f, plan, m, env, arg_ids.ids[at]);
            if serr != Error.none { return serr; }
            arg_inv[at] = true;
            arg_slocals[at] = sl;
        }
    }
    var curried_ty = result_ty;
    var at = arg_ids.len;
    while at > 0 {
        at -= 1;
        let wrapped, werr = g.types.function(arg_tys[at], curried_ty);
        if werr != Error.none { return werr; }
        curried_ty = wrapped;
    }
    var sub_env = Env {};
    g.types.match_(tm, tm.binding(body.binding).ty, curried_ty, sub_env);
    if body.scheme.obligations.len != 0 {
        let solved = g.solveObligationsPublic(tm, body.scheme.obligations, sub_env);
        if solved != Error.none { return solved; }
    }
    let mark = plan.locals_len;
    for param, pi in params {
        let ptag = tagOf(g, arg_tys[pi]);
        plan.locals[plan.locals_len] = SparkVecLocal {
            unit: tm.unit,
            binding: param.binding,
            tag: ptag,
            vlocal: arg_vlocals[pi],
            is_mask: ptag == wasmty::Tag.boolean,
            invariant: arg_inv[pi],
            scalar_local: arg_slocals[pi],
        };
        plan.locals_len += 1;
    }
    let err = emitVecExpr(g, f, plan, tm, sub_env, body.root, elide_nan);
    plan.locals_len = mark;
    return err;
}

// Matches `if a < b then a else b` (or swapped) for F32 operands so `--relaxed-simd`
// emits single-instruction `f32x4.relaxed_min` / `f32x4.relaxed_max` for `F32.min`,
// `F32.max`, `F32.clamp`, `saturate`, and explicit `if x < y then x else y` idioms.
fn sameSparkMinMaxLeaf(m: const Module&, a: u32, b: u32) -> bool {
    if a == 0 || b == 0 { return false; }
    if a == b { return true; }
    let na = m.node(a);
    let nb = m.node(b);
    if na.tag == core::Tag.reference && nb.tag == core::Tag.reference {
        let la = localRef(m, a);
        let lb = localRef(m, b);
        return la != 0 && la == lb;
    }
    if na.tag == core::Tag.constant && nb.tag == core::Tag.constant {
        return na.a == nb.a;
    }
    return false;
}

fn matchRelaxedF32MinMax(g: Generator&, m: const Module&, env: Env, cond_id: u32, then_id: u32, else_id: u32) -> bool, bool {
    if cond_id == 0 || then_id == 0 || else_id == 0 { return false, false; }
    let tty, tok = lowerInEnv(g, m, m.typeOf(then_id), env);
    if !tok || tagOf(g, tty) != wasmty::Tag.f32_ { return false, false; }
    let cn = m.node(cond_id);
    var cmp_op = core::Op.none;
    var cmp_a: u32 = 0;
    var cmp_b: u32 = 0;
    if (cn.tag == core::Tag.scalar || cn.tag == core::Tag.associated) && cn.b != 0 {
        let aty, aok = lowerInEnv(g, m, m.typeOf(cn.a), env);
        if !aok || tagOf(g, aty) != wasmty::Tag.f32_ { return false, false; }
        let is_assoc = cn.tag == core::Tag.associated;
        let use_disp = is_assoc || cn.c == 1;
        var member: u32 = 0;
        if is_assoc { member = cn.c; }
        let machine, _s1, _s2 = resolveSparkScalarOp(g, m, cn.op, member, use_disp, aty);
        cmp_op = machine;
        cmp_a = cn.a;
        cmp_b = cn.b;
    } else if cn.tag == core::Tag.call {
        let info = m.call(cond_id);
        if info.arguments.len == 2 {
            let target = recordAliasChain(g, g.resolve(m, info.target));
            let tm .= g.units[target.unit - 1];
            let alias, has_alias = primitiveAlias(tm, target.binding);
            if has_alias {
                let pop = tm.primitive(alias).op;
                let aty, aok = lowerInEnv(g, m, m.typeOf(info.arguments[0]), env);
                if aok && tagOf(g, aty) == wasmty::Tag.f32_ {
                    cmp_op = pop;
                    cmp_a = info.arguments[0];
                    cmp_b = info.arguments[1];
                }
            }
        }
    }
    if cmp_op != core::Op.less && cmp_op != core::Op.greater {
        return false, false;
    }
    let is_lt = cmp_op == core::Op.less;
    if sameSparkMinMaxLeaf(m, cmp_a, then_id) && sameSparkMinMaxLeaf(m, cmp_b, else_id) {
        return true, is_lt;
    }
    if sameSparkMinMaxLeaf(m, cmp_a, else_id) && sameSparkMinMaxLeaf(m, cmp_b, then_id) {
        return true, !is_lt;
    }
    return false, false;
}

// Matches a pure vectorizable F32 multiplication `x * y` for `--relaxed-simd` FMA fusion.
fn matchVecF32Mul(g: Generator&, m: const Module&, env: Env, id: u32) -> bool, u32, u32 {
    if id == 0 { return false, 0, 0; }
    let n = m.node(id);
    if n.tag != core::Tag.scalar && n.tag != core::Tag.associated { return false, 0, 0; }
    if n.b == 0 { return false, 0, 0; }
    let a_ty, a_ok = lowerInEnv(g, m, m.typeOf(n.a), env);
    if !a_ok || tagOf(g, a_ty) != wasmty::Tag.f32_ { return false, 0, 0; }
    let is_assoc = n.tag == core::Tag.associated;
    let use_disp = is_assoc || n.c == 1;
    var member: u32 = 0;
    if is_assoc { member = n.c; }
    let machine, _s1, _s2 = resolveSparkScalarOp(g, m, n.op, member, use_disp, a_ty);
    if machine != core::Op.mul { return false, 0, 0; }
    return true, n.a, n.b;
}

// Returns true when `id` is guaranteed finite and bounded (|x| <= 2^33) in every SIMD lane.
fn isBoundedLeafVecF32(g: Generator&, f: const Fn&, plan: const SparkVecPlan&, m: const Module&, env: Env, id: u32) -> bool {
    let n = m.node(id);
    if n.tag == core::Tag.constant {
        let exp = (n.a >> 23) & 0xff;
        return exp < 157;
    }
    if n.tag == core::Tag.reference {
        let b = localRef(m, id);
        if b != 0 {
            if hasFiniteF32(f, b) { return true; }
            let lidx = findVecLocal(plan, m.unit, b);
            if lidx >= 0 && plan.locals[lidx].finite { return true; }
        }
        return false;
    }
    if n.tag == core::Tag.scalar || n.tag == core::Tag.associated {
        let a_ty, _ = lowerInEnv(g, m, m.typeOf(n.a), env);
        let is_assoc = n.tag == core::Tag.associated;
        let use_disp = is_assoc || n.c == 1;
        var member: u32 = 0;
        if is_assoc { member = n.c; }
        let machine, _s1, _s2 = resolveSparkScalarOp(g, m, n.op, member, use_disp, a_ty);
        return machine == core::Op.convert_u32_f32 || machine == core::Op.convert_i32_f32;
    }
    if n.tag == core::Tag.call {
        let info = m.call(id);
        let target = recordAliasChain(g, g.resolve(m, info.target));
        let tm .= g.units[target.unit - 1];
        let alias, has_alias = primitiveAlias(tm, target.binding);
        if has_alias {
            let pop = tm.primitive(alias).op;
            return pop == core::Op.convert_u32_f32 || pop == core::Op.convert_i32_f32;
        }
    }
    return false;
}
// Returns true when `id` is guaranteed to evaluate to a strictly finite (non-NaN, non-Inf) F32
// small enough that combining two such values with add/sub (or two leaves with mul) cannot overflow.
fn isFiniteVecF32(g: Generator&, f: const Fn&, plan: const SparkVecPlan&, m: const Module&, env: Env, id: u32, allow_compound: bool) -> bool {
    if isBoundedLeafVecF32(g, f, plan, m, env, id) { return true; }
    if !allow_compound { return false; }
    let n = m.node(id);
    if (n.tag == core::Tag.scalar || n.tag == core::Tag.associated) && n.b != 0 {
        let a_ty, a_ok = lowerInEnv(g, m, m.typeOf(n.a), env);
        if !a_ok || tagOf(g, a_ty) != wasmty::Tag.f32_ { return false; }
        let is_assoc = n.tag == core::Tag.associated;
        let use_disp = is_assoc || n.c == 1;
        var member: u32 = 0;
        if is_assoc { member = n.c; }
        let machine, _s1, _s2 = resolveSparkScalarOp(g, m, n.op, member, use_disp, a_ty);
        if machine == core::Op.mul || machine == core::Op.add || machine == core::Op.sub {
            return isBoundedLeafVecF32(g, f, plan, m, env, n.a) && isBoundedLeafVecF32(g, f, plan, m, env, n.b);
        }
    }
    return false;
}

// Emits a vectorized Core expression, leaving one `v128` value on top of the stack.
// Invariant: Bool values are ALWAYS SIMD masks (0x00000000 or 0xffffffff per lane).
recursive fn emitVecExpr(
    g: Generator&,
    f: Fn&,
    plan: SparkVecPlan&,
    m: const Module&,
    env: Env,
    id: u32,
    elide_nan: bool,
) -> Error {
    let n = m.node(id);
    match n.tag {
        constant => {
            reloc::unpatchableOperand(m.unit, id);
            let ty, _ = lowerInEnv(g, m, m.typeOf(id), env);
            let word = if tagOf(g, ty) == wasmty::Tag.boolean {
                if n.a != 0 { 0xffffffff } else { 0 }
            } else {
                n.a
            };
            let ci = findHoistedVecConst(plan, word);
            if ci >= 0 && plan.const_vlocs[ci] != 0xffffffff {
                lget(g, plan.const_vlocs[ci]);
            } else {
                v128Const4(g, word);
            }
            return Error.none;
        },
        reference => {
            let ref = m.reference(id);
            if ref.unit == 0 || ref.unit == m.unit {
                let vidx = findVecLocal(plan, m.unit, ref.binding);
                if vidx >= 0 {
                    lget(g, plan.locals[vidx].vlocal);
                    return Error.none;
                }
                if m.unit == f.unit {
                    let hidx = findHoistedScalar(plan, m.unit, ref.binding);
                    if hidx >= 0 && plan.hoisted[hidx].vlocal != 0xffffffff {
                        lget(g, plan.hoisted[hidx].vlocal);
                        return Error.none;
                    }
                    let bound, present = bindGet(g, f, ref.binding);
                    if present {
                        let btag = tagOf(g, bound.ty);
                        if btag == wasmty::Tag.boolean {
                            i32Const(g, 0);
                            lget(g, w(g, bound, 0));
                            op(g, OP_i32_sub);
                            simdOp(g, SIMD_i32x4_splat);
                        } else if btag == wasmty::Tag.f32_ {
                            lget(g, w(g, bound, 0));
                            simdOp(g, SIMD_f32x4_splat);
                        } else {
                            lget(g, w(g, bound, 0));
                            simdOp(g, SIMD_i32x4_splat);
                        }
                        return Error.none;
                    }
                }
            }
            let target = g.resolve(m, ref);
            let tm .= g.units[target.unit - 1];
            let body .= tm.body(target.binding);
            assert(body);
            g.recordInlined(target.unit, target.binding);
            reloc::unpatchableOperand(target.unit, body.root);
            let rn = tm.node(body.root);
            let ty, _ = lowerInEnv(g, m, m.typeOf(id), env);
            if tagOf(g, ty) == wasmty::Tag.boolean {
                if rn.a != 0 { v128Const4(g, 0xffffffff); } else { v128Const4(g, 0); }
            } else {
                v128Const4(g, rn.a);
            }
            return Error.none;
        },
        scalar, associated => {
            let res_ty, _ = lowerInEnv(g, m, m.typeOf(id), env);
            let a_ty, _ = lowerInEnv(g, m, m.typeOf(n.a), env);
            let a_tag = tagOf(g, a_ty);
            let is_assoc = n.tag == core::Tag.associated;
            let use_disp = is_assoc || n.c == 1;
            var member: u32 = 0;
            if is_assoc { member = n.c; }
            let machine, disp_target, _ = resolveSparkScalarOp(g, m, n.op, member, use_disp, a_ty);
            if machine == core::Op.none {
                if n.b != 0 {
                    return emitVecCall(g, f, plan, m, env, disp_target, vecArgs2(n.a, n.b), res_ty, elide_nan);
                }
                return emitVecCall(g, f, plan, m, env, disp_target, vecArgs1(n.a), res_ty, elide_nan);
            }
            if disp_target.binding != 0 { g.recordInlined(disp_target.unit, disp_target.binding); }
            let child_elide = a_tag == wasmty::Tag.f32_ && isCanonicalF32Consumer(machine);
            // Opt-in Wasm 3.0 `--relaxed-simd` FMA fusion:
            //   (x * y) + z | z + (x * y) => f32x4.relaxed_madd(x, y, z)
            //   z - (x * y)               => f32x4.relaxed_nmadd(x, y, z)
            if wasm::relaxedSimdEnabled() && a_tag == wasmty::Tag.f32_ && n.b != 0 {
                if machine == core::Op.add {
                    let ok_a, mx, my = matchVecF32Mul(g, m, env, n.a);
                    if ok_a {
                        let e1 = emitVecExpr(g, f, plan, m, env, mx, true);
                        if e1 != Error.none { return e1; }
                        let e2 = emitVecExpr(g, f, plan, m, env, my, true);
                        if e2 != Error.none { return e2; }
                        let e3 = emitVecExpr(g, f, plan, m, env, n.b, true);
                        if e3 != Error.none { return e3; }
                        simdOp(g, SIMD_f32x4_relaxed_madd);
                        if !elide_nan && !f.defer_f32_nan { canonicalizeF32x4(g, f, plan.nan_vlocal); }
                        return Error.none;
                    }
                    let ok_b, rx, ry = matchVecF32Mul(g, m, env, n.b);
                    if ok_b {
                        let e1 = emitVecExpr(g, f, plan, m, env, rx, true);
                        if e1 != Error.none { return e1; }
                        let e2 = emitVecExpr(g, f, plan, m, env, ry, true);
                        if e2 != Error.none { return e2; }
                        let e3 = emitVecExpr(g, f, plan, m, env, n.a, true);
                        if e3 != Error.none { return e3; }
                        simdOp(g, SIMD_f32x4_relaxed_madd);
                        if !elide_nan && !f.defer_f32_nan { canonicalizeF32x4(g, f, plan.nan_vlocal); }
                        return Error.none;
                    }
                } else if machine == core::Op.sub {
                    let ok_b, rx, ry = matchVecF32Mul(g, m, env, n.b);
                    if ok_b {
                        let e1 = emitVecExpr(g, f, plan, m, env, rx, true);
                        if e1 != Error.none { return e1; }
                        let e2 = emitVecExpr(g, f, plan, m, env, ry, true);
                        if e2 != Error.none { return e2; }
                        let e3 = emitVecExpr(g, f, plan, m, env, n.a, true);
                        if e3 != Error.none { return e3; }
                        simdOp(g, SIMD_f32x4_relaxed_nmadd);
                        if !elide_nan && !f.defer_f32_nan { canonicalizeF32x4(g, f, plan.nan_vlocal); }
                        return Error.none;
                    }
                }
            }
            // Exact IEEE-754 peephole: `2.0 * x` == `x + x` (avoids v128.const + uses addps).
            if machine == core::Op.mul && a_tag == wasmty::Tag.f32_ && n.b != 0 {
                var doubled_id: u32 = 0;
                if m.node(n.a).tag == core::Tag.constant && m.node(n.a).a == 0x40000000 {
                    reloc::unpatchableOperand(m.unit, n.a);
                    doubled_id = n.b;
                } else if m.node(n.b).tag == core::Tag.constant && m.node(n.b).a == 0x40000000 {
                    reloc::unpatchableOperand(m.unit, n.b);
                    doubled_id = n.a;
                }
                if doubled_id != 0 {
                    let derr = emitVecExpr(g, f, plan, m, env, doubled_id, child_elide);
                    if derr != Error.none { return derr; }
                    let dtmp = local(g, f, VT_v128);
                    ltee(g, dtmp);
                    lget(g, dtmp);
                    emitSimdMachineOp(g, f, core::Op.add, a_tag, elide_nan, plan.nan_vlocal);
                    return Error.none;
                }
            }
            // Lower `f32x4` `>` / `>=` as operand-swapped `f32x4.lt` / `f32x4.le` (100% IEEE-754 identical,
            // including NaNs and signed zeroes, while avoiding `prep_swap` register clobbering under spill).
            if a_tag == wasmty::Tag.f32_ && n.b != 0 &&
                (machine == core::Op.greater || machine == core::Op.greater_equal) {
                let rerr = emitVecExpr(g, f, plan, m, env, n.b, child_elide);
                if rerr != Error.none { return rerr; }
                let lerr = emitVecExpr(g, f, plan, m, env, n.a, child_elide);
                if lerr != Error.none { return lerr; }
                let swapped = if machine == core::Op.greater {
                    core::Op.less
                } else {
                    core::Op.less_equal
                };
                emitSimdMachineOp(g, f, swapped, a_tag, elide_nan, plan.nan_vlocal);
                return Error.none;
            }
            if a_tag == wasmty::Tag.u32_ && n.b != 0 &&
                (machine == core::Op.div || machine == core::Op.rem) {
                let dok, dv = matchSparkConstNonZeroU32(m, n.b);
                if dok {
                    let lerr = emitVecExpr(g, f, plan, m, env, n.a, child_elide);
                    if lerr != Error.none { return lerr; }
                    emitSimdU32ConstDivRem(g, f, dv, machine == core::Op.rem);
                    return Error.none;
                }
            }
            let lerr = emitVecExpr(g, f, plan, m, env, n.a, child_elide);
            if lerr != Error.none { return lerr; }
            if n.b != 0 {
                if isShiftOp(machine) {
                    let s_loc, serr = emitInvariantU32(g, f, plan, m, env, n.b);
                    if serr != Error.none { return serr; }
                    lget(g, s_loc);
                } else {
                    let rerr = emitVecExpr(g, f, plan, m, env, n.b, child_elide);
                    if rerr != Error.none { return rerr; }
                }
            }
            let allow_comp = machine == core::Op.add || machine == core::Op.sub;
            let finite_no_nan = a_tag == wasmty::Tag.f32_ && n.b != 0 &&
                (allow_comp || machine == core::Op.mul) &&
                isFiniteVecF32(g, f, plan, m, env, n.a, allow_comp) && isFiniteVecF32(g, f, plan, m, env, n.b, allow_comp);
            emitSimdMachineOp(g, f, machine, a_tag, elide_nan || finite_no_nan, plan.nan_vlocal);
            return Error.none;
        },
        logical => {
            let lerr = emitVecExpr(g, f, plan, m, env, n.a, false);
            if lerr != Error.none { return lerr; }
            let rerr = emitVecExpr(g, f, plan, m, env, n.b, false);
            if rerr != Error.none { return rerr; }
            if n.op == core::Op.and_ { simdOp(g, SIMD_v128_and); } else { simdOp(g, SIMD_v128_or); }
            return Error.none;
        },
        if_value => {
            if wasm::relaxedSimdEnabled() {
                let is_mm, is_min = matchRelaxedF32MinMax(g, m, env, n.a, n.b, n.c);
                if is_mm {
                    let terr = emitVecExpr(g, f, plan, m, env, n.b, false);
                    if terr != Error.none { return terr; }
                    let eerr = emitVecExpr(g, f, plan, m, env, n.c, false);
                    if eerr != Error.none { return eerr; }
                    if is_min { simdOp(g, SIMD_f32x4_relaxed_min); }
                    else { simdOp(g, SIMD_f32x4_relaxed_max); }
                    return Error.none;
                }
            }
            // Never elide NaN canonicalization across `if`/`select`.
            let terr = emitVecExpr(g, f, plan, m, env, n.b, false);
            if terr != Error.none { return terr; }
            let eerr = emitVecExpr(g, f, plan, m, env, n.c, false);
            if eerr != Error.none { return eerr; }
            let cerr = emitVecExpr(g, f, plan, m, env, n.a, false);
            if cerr != Error.none { return cerr; }
            simdOp(g, SIMD_v128_bitselect);
            return Error.none;
        },
        return_ => {
            return emitVecExpr(g, f, plan, m, env, n.a, elide_nan);
        },
        block_, suite => {
            let child_len = m.children(id).len;
            let mark = plan.locals_len;
            for at in 0..(child_len - 1) {
                let child = m.children(id)[at];
                let cn = m.node(child);
                if cn.tag == core::Tag.bind {
                    let bty, _ = lowerInEnv(g, m, m.typeOf(cn.b), env);
                    let btag = tagOf(g, bty);
                    // Bindings may be used by neg/abs/if/store -> never elide NaN.
                    let berr = emitVecExpr(g, f, plan, m, env, cn.b, false);
                    if berr != Error.none { plan.locals_len = mark; return berr; }
                    let vl = local(g, f, VT_v128);
                    lset(g, vl);
                    var inv = false;
                    var sl: u32 = 0xffffffff;
                    if btag == wasmty::Tag.u32_ && isInvariantScalarExpr(g, f, plan, m, env, cn.b, wasmty::Tag.u32_, 0) {
                        let sloc, serr = emitInvariantU32(g, f, plan, m, env, cn.b);
                        if serr != Error.none { plan.locals_len = mark; return serr; }
                        inv = true;
                        sl = sloc;
                    }
                    plan.locals[plan.locals_len] = SparkVecLocal {
                        unit: m.unit,
                        binding: cn.a,
                        tag: btag,
                        vlocal: vl,
                        is_mask: btag == wasmty::Tag.boolean,
                        invariant: inv,
                        scalar_local: sl,
                    };
                    plan.locals_len += 1;
                } else if cn.tag == core::Tag.loop_ {
                    let info = m.loopInfo(child);
                    let carry = m.loopCarries(child)[0];
                    let input = findVecLocal(plan, m.unit, carry.incoming);
                    let state = local(g, f, VT_v128);
                    lget(g, plan.locals[input].vlocal); lset(g, state);
                    let index = constLocal(g, f, 0);
                    let lane = local(g, f, VT_v128);
                    let top = open(g, f, OP_loop);
                    lget(g, index); simdOp(g, SIMD_i32x4_splat); lset(g, lane);
                    let outer = plan.locals_len;
                    bindVecWord(plan, m.unit, carry.iteration, state);
                    bindVecWord(plan, m.unit, m.pattern(info.pattern).a, lane);
                    let rhs = m.node(m.children(info.body)[0]).b;
                    let err = emitVecExpr(g, f, plan, m, env, rhs, false);
                    if err != Error.none { plan.locals_len = mark; return err; }
                    lset(g, state);
                    lget(g, index); i32Const(g, 1); op(g, OP_i32_add); ltee(g, index);
                    i32Const(g, m.node(info.end).a); op(g, OP_i32_lt_u); br(g, f, OP_br_if, top);
                    close(g, f);
                    plan.locals_len = outer;
                    bindVecWord(plan, m.unit, carry.outgoing, state);
                } else {
                    let pat = m.pattern(cn.a);
                    let bty, _ = lowerInEnv(g, m, m.typeOf(cn.b), env);
                    let btag = tagOf(g, bty);
                    let berr = emitVecExpr(g, f, plan, m, env, cn.b, false);
                    if berr != Error.none { plan.locals_len = mark; return berr; }
                    if pat.tag == core::PatternTag.bind {
                        let vl = local(g, f, VT_v128);
                        lset(g, vl);
                        var inv = false;
                        var sl: u32 = 0xffffffff;
                        if btag == wasmty::Tag.u32_ && isInvariantScalarExpr(g, f, plan, m, env, cn.b, wasmty::Tag.u32_, 0) {
                            let sloc, serr = emitInvariantU32(g, f, plan, m, env, cn.b);
                            if serr != Error.none { plan.locals_len = mark; return serr; }
                            inv = true;
                            sl = sloc;
                        }
                        plan.locals[plan.locals_len] = SparkVecLocal {
                            unit: m.unit,
                            binding: pat.a,
                            tag: btag,
                            vlocal: vl,
                            is_mask: btag == wasmty::Tag.boolean,
                            invariant: inv,
                            scalar_local: sl,
                        };
                        plan.locals_len += 1;
                    } else {
                        op(g, OP_drop);
                    }
                }
            }
            let last_err = emitVecExpr(g, f, plan, m, env, m.children(id)[child_len - 1], elide_nan);
            plan.locals_len = mark;
            return last_err;
        },
        call => {
            let info = m.call(id);
            let res_ty, _ = lowerInEnv(g, m, m.typeOf(id), env);
            let target = g.resolve(m, info.target);
            return emitVecCall(g, f, plan, m, env, target, vecArgsSlice(info.arguments), res_ty, elide_nan);
        },
        project => {
            let proj = m.projection(n.b);
            if plan.soa_rec_binding != 0 && m.unit == plan.soa_rec_unit && plan.soa_rec_is_record &&
                localRef(m, n.a) == plan.soa_rec_binding {
                let fname, _ = g.types.fieldNameOf(m, proj.field, true);
                let fi = g.types.findField(plan.soa_rec_inner_ty, fname);
                lget(g, plan.soa_rec_vlocals[fi]);
                return Error.none;
            }
            let res_ty, _ = lowerInEnv(g, m, m.typeOf(id), env);
            let recv_ty, _ = lowerInEnv(g, m, m.typeOf(n.a), env);
            let identity, _ = g.receiverIdentity(recv_ty);
            let target, _ = g.dispatchTarget(m, identity, proj.field, types::Operator.none);
            return emitVecCall(g, f, plan, m, env, target, vecArgs1(n.a), res_ty, elide_nan);
        },
        array_op, storage => {
            let sidx = findAffineStream(plan, m.unit, id);
            assert(sidx >= 0);
            let st = plan.streams[sidx];
            if st.elem_tag == wasmty::Tag.boolean {
                // Widen 4 byte-packed [0|1] Bool elements to full SIMD lane masks [0x00000000|0xffffffff].
                emitLoadBool4Mask(g, st.ptr_local, plan.index_local, plan.unroll_step * 4);
            } else if st.elem_tag == wasmty::Tag.u8_ {
                emitLoadU8x4(g, st.ptr_local, plan.index_local, plan.unroll_step * 4);
            } else {
                lget(g, st.ptr_local);
                if plan.byte_off_local != 0xffffffff {
                    lget(g, plan.byte_off_local);
                    op(g, OP_i32_add);
                }
                simdMemOp(g, SIMD_v128_load, 2, plan.unroll_step * 16);
            }
            return Error.none;
        },
        _ => { return g.fail(m, id, "unexpected expression during SIMD spark emission"); },
    }
}

// Resolves the contiguous backing base pointer and logical element length for
// a scalar container (`array`, `grow`, `resize`, or `view`).
fn containerBaseAndLen(g: Generator&, f: Fn&, val: Val, id: u32) -> u32, u32, Error {
    let tag = tagOf(g, val.ty);
    if tag == wasmty::Tag.view {
        let elem_tag = tagOf(g, g.types.node(val.ty).a);
        let backing_base = baseOf(g, f, val);
        let ptr = local32(g, f);
        lget(g, backing_base);
        lget(g, w(g, val, 2));
        if !isByteSparkTag(elem_tag) {
            i32Const(g, 2);
            op(g, OP_i32_shl);
        }
        op(g, OP_i32_add);
        lset(g, ptr);
        return ptr, w(g, val, 3), Error.none;
    }
    if tag == wasmty::Tag.array {
        let base, len = ensureCheckedArray(g, f, val);
        return base, len, Error.none;
    }
    let len, lerr = lengthOf(g, f, val, id);
    if lerr != Error.none { return 0, 0, lerr; }
    let base = baseOf(g, f, val);
    return base, len, Error.none;
}

// Entry point called by `sparkNode` after evaluating source/count and allocating
// `handle` / `out_base`. Attempts 4-wide Wasm SIMD emission for `[0 .. simd_end)`
// Helper: resolves scalar/associated op for affine U8 matching (non-recursive).
fn affineU8Op(g: const Generator&, m: const Module&, n: core::Node) -> core::Op {
    if n.tag == core::Tag.scalar { return n.op; }
    if n.tag == core::Tag.associated {
        if n.op != core::Op.none { return n.op; }
        let atn = m.types.node(m.typeOf(n.a)).tag;
        let aty = if atn == types::Tag.unsigned8 { wasmty::u8_ } else if atn == types::Tag.unsigned32 { wasmty::u32_ } else { 0 };
        if aty != 0 {
            let mop, _, mok = resolveSparkScalarOp(g, m, n.op, n.c, true, aty);
            if mok { return mop; }
        }
    }
    return core::Op.none;
}

// Peels outer `.to_u8`, `numeric_convert`, and `& 255` wrappers (non-recursive).
fn peelAffineU8Wrappers(g: const Generator&, m: const Module&, id: u32) -> u32 {
    var cur = id;
    for _ in 0..6 {
        if cur == 0 { return 0; }
        let n = m.node(cur);
        if n.tag == core::Tag.project {
            let sp = m.fieldSpelling(m.projection(n.b).field);
            if sp.present && sp.value == "to_u8" {
                let atn = m.types.node(m.typeOf(n.a)).tag;
                if atn == types::Tag.unsigned32 || atn == types::Tag.unsigned8 {
                    cur = n.a;
                    continue;
                }
            }
            break;
        }
        let op_ = affineU8Op(g, m, n);
        if op_ == core::Op.numeric_convert {
            let atn = m.types.node(m.typeOf(n.a)).tag;
            if atn == types::Tag.unsigned32 || atn == types::Tag.unsigned8 {
                cur = n.a;
                continue;
            }
            break;
        }
        if op_ == core::Op.bit_and && n.b != 0 {
            let nb = m.node(n.b);
            if nb.tag == core::Tag.constant && nb.a == 255 { cur = n.a; continue; }
            let na = m.node(n.a);
            if na.tag == core::Tag.constant && na.a == 255 { cur = n.b; continue; }
        }
        break;
    }
    return cur;
}

// Matches a single affine U8 leaf/product (`c`, `iter`, `iter * c`, `c * iter`) non-recursively.
fn matchAffineU8Term(g: const Generator&, m: const Module&, raw_id: u32, iter_b: u32) -> bool, u32, u32 {
    let id = peelAffineU8Wrappers(g, m, raw_id);
    if id == 0 { return false, 0, 0; }
    let n = m.node(id);
    if n.tag == core::Tag.constant {
        let tn = m.types.node(m.typeOf(id)).tag;
        if tn == types::Tag.unsigned32 || tn == types::Tag.unsigned8 {
            return true, 0, n.a & 255;
        }
        return false, 0, 0;
    }
    if n.tag == core::Tag.reference {
        if iter_b != 0 && localRef(m, id) == iter_b { return true, 1, 0; }
        return false, 0, 0;
    }
    if affineU8Op(g, m, n) == core::Op.mul && n.b != 0 {
        let a_id = peelAffineU8Wrappers(g, m, n.a);
        let b_id = peelAffineU8Wrappers(g, m, n.b);
        let na = m.node(a_id);
        let nb = m.node(b_id);
        if iter_b != 0 && localRef(m, a_id) == iter_b && nb.tag == core::Tag.constant {
            return true, nb.a & 255, 0;
        }
        if iter_b != 0 && localRef(m, b_id) == iter_b && na.tag == core::Tag.constant {
            return true, na.a & 255, 0;
        }
        if na.tag == core::Tag.constant && nb.tag == core::Tag.constant {
            return true, 0, (na.a * nb.a) & 255;
        }
    }
    return false, 0, 0;
}

// Matches an affine U8 expression over `iter_b` (`(iter * mul + add) [& 255] [.to_u8]`)
// exact modulo 256 (100% non-recursive).
fn matchAffineU8Expr(
    g: const Generator&,
    m: const Module&,
    raw_id: u32,
    iter_b: u32,
) -> bool, u32, u32 {
    let id = peelAffineU8Wrappers(g, m, raw_id);
    if id == 0 { return false, 0, 0; }
    let ok0, m0, a0 = matchAffineU8Term(g, m, id, iter_b);
    if ok0 { return true, m0, a0; }
    let n = m.node(id);
    let op_ = affineU8Op(g, m, n);
    if (op_ == core::Op.add || op_ == core::Op.sub) && n.b != 0 {
        let ok1, m1, a1 = matchAffineU8Term(g, m, n.a, iter_b);
        if !ok1 { return false, 0, 0; }
        let ok2, m2, a2 = matchAffineU8Term(g, m, n.b, iter_b);
        if !ok2 { return false, 0, 0; }
        if op_ == core::Op.add {
            return true, (m1 + m2) & 255, (a1 + a2) & 255;
        }
        return true, (m1 - m2) & 255, (a1 - a2) & 255;
    }
    return false, 0, 0;
}

fn markAffineU8Consts(m: const Module&, root_id: u32) {
    var stack: u32[16] = [0; 16];
    var sp: i64 = 0;
    if root_id != 0 { stack[0] = root_id; sp = 1; }
    while sp > 0 {
        sp -= 1;
        let id = stack[sp];
        let n = m.node(id);
        if n.tag == core::Tag.constant {
            reloc::unpatchableOperand(m.unit, id);
        } else if n.tag == core::Tag.project {
            if n.a != 0 && sp < 16 { stack[sp] = n.a; sp += 1; }
        } else if n.tag == core::Tag.scalar || n.tag == core::Tag.associated {
            if n.a != 0 && sp < 16 { stack[sp] = n.a; sp += 1; }
            if n.b != 0 && sp < 16 { stack[sp] = n.b; sp += 1; }
        }
    }
}

fn v128ConstAffineU8Ramp(g: Generator&, mul_c: u32) {
    var words: u32[4] = [0; 4];
    for wi in 0..4 {
        var wv: u32 = 0;
        for bi in 0..4 {
            let lane = (wi * 4 + bi) as u32;
            let b = (lane * mul_c) & 255;
            wv |= b << ((bi * 8) as u32);
        }
        words[wi] = wv;
    }
    v128ConstWords(g, words[0], words[1], words[2], words[3]);
}

// and returns `(vectorized, next_index_local, error)`.
// When `vectorized == true`, caller runs the scalar tail from `next_index_local..count`.
fn tryEmitVectorSpark(
    g: Generator&,
    f: Fn&,
    id: u32,
    out_ty: Ty,
    elem_ty: Ty,
    start_local: u32,
    source_val: Val,
    count: u32,
    out_base: u32,
    chunk_start: u32 = 0xffffffff,
) -> bool, u32, Error {
    let m .= g.units[f.unit - 1];
    let info = m.sparkInfo(id);
    if m.sparkExtraDimCount(id) != 0 { return false, 0, Error.none; }
    let out_tag = sparkMemoryLane(g, elem_ty);
    if !isSparkLaneTag(out_tag) { return false, 0, Error.none; }

    var iter_tag = wasmty::Tag.u32_;
    if !info.is_range {
        let src_elem_tag, src_ok = isContiguousScalarContainer(g, source_val.ty);
        if !src_ok { return false, 0, Error.none; }
        iter_tag = src_elem_tag;
    }

    var iter_binding: u32 = 0;
    if info.pattern != 0 {
        let pat = m.pattern(info.pattern);
        if pat.tag == core::PatternTag.bind {
            iter_binding = pat.a;
        } else if pat.tag != core::PatternTag.wildcard {
            return false, 0, Error.none;
        }
    }

    var plan = SparkVecPlan {
        spark_unit: m.unit,
        is_range: info.is_range,
        iter_binding: iter_binding,
        iter_tag: iter_tag,
        out_tag: out_tag,
    };
    if iter_binding != 0 {
        plan.locals[0] = SparkVecLocal {
            unit: m.unit,
            binding: iter_binding,
            tag: iter_tag,
            is_mask: iter_tag == wasmty::Tag.boolean,
            invariant: false,
        };
        plan.locals_len = 1;
    }

    if !checkVecExpr(g, f, plan, m, f.env, info.body, 0, 0, false) {
        return false, 0, Error.none;
    }

    let has_chunk = chunk_start != 0xffffffff;
    if has_chunk && plan.streams_len != 0 {
        return false, 0, Error.none;
    }

    // 64-byte/iter native `i8x16.add` fast-path for affine U8 range sparks:
    //   `spark #[((i * mul_c + add_c) & 255).to_u8 | i <- start .. end]`
    // Replaces 4x i32x4 multiplies + narrows with 4x v128.store + 4x i8x16.add per 64 bytes.
    if info.is_range && out_tag == wasmty::Tag.u8_ && plan.streams_len == 0 && plan.hoisted_len == 0 {
        let aff_ok, aff_mul, aff_add = matchAffineU8Expr(g, m, info.body, iter_binding);
        if aff_ok {
            markAffineU8Consts(m, info.body);
            g.s.sparks_vectorized += 1;
            let idx = local32(g, f);
            if has_chunk { lget(g, chunk_start); } else { i32Const(g, 0); }
            lset(g, idx);

            let rem_len = local32(g, f);
            lget(g, count);
            if has_chunk { lget(g, chunk_start); op(g, OP_i32_sub); }
            lset(g, rem_len);

            let simd16_n = local32(g, f);
            lget(g, rem_len);
            i32Const(g, 0xfffffff0);
            op(g, OP_i32_and);
            lset(g, simd16_n);

            lget(g, simd16_n);
            i32Const(g, 0);
            op(g, OP_i32_gt_u);
            let aff_if = open(g, f, OP_if_);

            let ptr = local32(g, f);
            lget(g, out_base);
            if has_chunk { lget(g, chunk_start); op(g, OP_i32_add); }
            lset(g, ptr);

            // Base byte = ((start_local + chunk_start) * aff_mul + aff_add) & 255
            let v0 = local(g, f, VT_v128);
            lget(g, start_local);
            if has_chunk { lget(g, chunk_start); op(g, OP_i32_add); }
            if aff_mul != 1 {
                i32Const(g, aff_mul);
                op(g, OP_i32_mul);
            }
            if aff_add != 0 {
                i32Const(g, aff_add);
                op(g, OP_i32_add);
            }
            simdOp(g, SIMD_i8x16_splat);
            if aff_mul != 0 {
                v128ConstAffineU8Ramp(g, aff_mul);
                simdOp(g, SIMD_i8x16_add);
            }
            lset(g, v0);

            let step16_byte: u32 = (16 * aff_mul) & 255;
            let step64_byte: u32 = (64 * aff_mul) & 255;
            let vstep16 = local(g, f, VT_v128);
            if step16_byte != 0 {
                let s16w: u32 = step16_byte | (step16_byte << 8) | (step16_byte << 16) | (step16_byte << 24);
                v128Const4(g, s16w);
                lset(g, vstep16);
            }

            let simd64_n = local32(g, f);
            lget(g, rem_len);
            i32Const(g, 0xffffffc0);
            op(g, OP_i32_and);
            lset(g, simd64_n);

            lget(g, simd64_n);
            i32Const(g, 0);
            op(g, OP_i32_gt_u);
            let aff64_if = open(g, f, OP_if_);

            let v1 = local(g, f, VT_v128);
            let v2 = local(g, f, VT_v128);
            let v3 = local(g, f, VT_v128);
            if step16_byte != 0 {
                lget(g, v0); lget(g, vstep16); simdOp(g, SIMD_i8x16_add); lset(g, v1);
                lget(g, v1); lget(g, vstep16); simdOp(g, SIMD_i8x16_add); lset(g, v2);
                lget(g, v2); lget(g, vstep16); simdOp(g, SIMD_i8x16_add); lset(g, v3);
            } else {
                lget(g, v0); lset(g, v1);
                lget(g, v0); lset(g, v2);
                lget(g, v0); lset(g, v3);
            }
            let vstep64 = local(g, f, VT_v128);
            if step64_byte != 0 {
                let s64w: u32 = step64_byte | (step64_byte << 8) | (step64_byte << 16) | (step64_byte << 24);
                v128Const4(g, s64w);
                lset(g, vstep64);
            }
            let rem64 = local32(g, f);
            lget(g, simd64_n);
            lset(g, rem64);

            let blk64 = open(g, f, OP_block);
            let lp64 = open(g, f, OP_loop);
            lget(g, rem64); op(g, OP_i32_eqz); br(g, f, OP_br_if, blk64);
            lget(g, ptr); lget(g, v3); simdMemOp(g, SIMD_v128_store, 0, 48);
            lget(g, ptr); lget(g, v2); simdMemOp(g, SIMD_v128_store, 0, 32);
            lget(g, ptr); lget(g, v1); simdMemOp(g, SIMD_v128_store, 0, 16);
            lget(g, ptr); lget(g, v0); simdMemOp(g, SIMD_v128_store, 0, 0);
            if step64_byte != 0 {
                lget(g, v0); lget(g, vstep64); simdOp(g, SIMD_i8x16_add); lset(g, v0);
                lget(g, v1); lget(g, vstep64); simdOp(g, SIMD_i8x16_add); lset(g, v1);
                lget(g, v2); lget(g, vstep64); simdOp(g, SIMD_i8x16_add); lset(g, v2);
                lget(g, v3); lget(g, vstep64); simdOp(g, SIMD_i8x16_add); lset(g, v3);
            }
            lget(g, ptr); i32Const(g, 64); op(g, OP_i32_add); lset(g, ptr);
            lget(g, rem64); i32Const(g, 64); op(g, OP_i32_sub); lset(g, rem64);
            br(g, f, OP_br, lp64);
            close(g, f);
            close(g, f);
            popCheckedArraysAt(f, aff64_if);
            close(g, f);

            let rem16 = local32(g, f);
            lget(g, simd16_n);
            lget(g, simd64_n);
            op(g, OP_i32_sub);
            lset(g, rem16);
            let blk16 = open(g, f, OP_block);
            let lp16 = open(g, f, OP_loop);
            lget(g, rem16); op(g, OP_i32_eqz); br(g, f, OP_br_if, blk16);
            lget(g, ptr); lget(g, v0); simdMemOp(g, SIMD_v128_store, 0, 0);
            if step16_byte != 0 {
                lget(g, v0); lget(g, vstep16); simdOp(g, SIMD_i8x16_add); lset(g, v0);
            }
            lget(g, ptr); i32Const(g, 16); op(g, OP_i32_add); lset(g, ptr);
            lget(g, rem16); i32Const(g, 16); op(g, OP_i32_sub); lset(g, rem16);
            br(g, f, OP_br, lp16);
            close(g, f);
            close(g, f);

            lget(g, idx);
            lget(g, simd16_n);
            op(g, OP_i32_add);
            lset(g, idx);
            popCheckedArraysAt(f, aff_if);
            close(g, f);
            f.checked_elems_len = 0;
            return true, idx, Error.none;
        }
    }

    // Vectorizable! Emit 4-wide SIMD loop + pre-loop range-affine stream guards.
    g.s.sparks_vectorized += 1;

    var src_base: u32 = 0;
    if !info.is_range {
        let sb, _, sberr = containerBaseAndLen(g, f, source_val, id);
        if sberr != Error.none { return false, 0, sberr; }
        src_base = sb;
    }

    let simd_end = local32(g, f);
    if has_chunk {
        lget(g, count);
        lget(g, chunk_start);
        op(g, OP_i32_sub);
        i32Const(g, 0xfffffffc);
        op(g, OP_i32_and);
        lget(g, chunk_start);
        op(g, OP_i32_add);
        lset(g, simd_end);
    } else {
        lget(g, count);
        i32Const(g, 0xfffffffc);
        op(g, OP_i32_and);
        lset(g, simd_end);
    }

    // Pre-loop unsigned wrapping-safe proof for every range-affine stream:
    //   base_idx = offset + start >=_u offset
    //   base_idx + len >=_u base_idx
    //   base_idx + len <=_u arr.len
    // If any stream fails at runtime, set simd_end = 0 so execution falls
    // cleanly into the scalar loop preserving exact wrapping and trap order.
    let start_is_zero = info.is_range && g.units[f.unit - 1].node(info.source).tag == core::Tag.constant && g.units[f.unit - 1].node(info.source).a == 0;
    if plan.streams_len != 0 {
        for si in 0..plan.streams_len {
            let st = plan.streams[si];
            var dup_ptr: u32 = 0xffffffff;
            for sj in 0..si {
                let prev = plan.streams[sj];
                let pm .= g.units[f.unit - 1];
                let cur_arr_b = localRef(pm, st.arr_id);
                let prev_arr_b = localRef(pm, prev.arr_id);
                if cur_arr_b != 0 && cur_arr_b == prev_arr_b && prev.elem_tag == st.elem_tag && sameOffsetExpr(pm, st.offset_id, prev.offset_id) {
                    dup_ptr = prev.ptr_local;
                    break;
                }
            }
            if dup_ptr != 0xffffffff {
                plan.streams[si].ptr_local = dup_ptr;
                continue;
            }
            let arr_val, aerr = expr(g, f, st.arr_id);
            if aerr != Error.none { return false, 0, aerr; }
            let arr_base, arr_len, blerr = containerBaseAndLen(g, f, arr_val, st.node_id);
            if blerr != Error.none { return false, 0, blerr; }

            if start_is_zero && st.offset_id == 0 {
                lget(g, count);
                lget(g, arr_len);
                op(g, OP_i32_gt_u);
                let guard_if = open(g, f, OP_if_);
                i32Const(g, 0);
                lset(g, simd_end);
                close(g, f);
                plan.streams[si].ptr_local = arr_base;
            } else {
                var offset_local: u32 = 0;
                if st.offset_id != 0 {
                    let off_loc, oerr = emitInvariantU32(g, f, plan, g.units[f.unit - 1], f.env, st.offset_id);
                    if oerr != Error.none { return false, 0, oerr; }
                    offset_local = off_loc;
                } else {
                    offset_local = constLocal(g, f, 0);
                }

                let base_idx = local32(g, f);
                lget(g, offset_local);
                lget(g, start_local);
                op(g, OP_i32_add);
                ltee(g, base_idx);

                let end_idx = local32(g, f);
                lget(g, count);
                op(g, OP_i32_add);
                lset(g, end_idx);

                // ok = (base_idx >=_u offset) & (end_idx >=_u base_idx) & (end_idx <=_u arr_len)
                lget(g, base_idx);
                lget(g, offset_local);
                op(g, OP_i32_ge_u);
                lget(g, end_idx);
                lget(g, base_idx);
                op(g, OP_i32_ge_u);
                op(g, OP_i32_and);
                lget(g, end_idx);
                lget(g, arr_len);
                op(g, OP_i32_le_u);
                op(g, OP_i32_and);
                op(g, OP_i32_eqz);
                let guard_if = open(g, f, OP_if_);
                i32Const(g, 0);
                lset(g, simd_end);
                close(g, f);

                let stream_ptr = local32(g, f);
                lget(g, arr_base);
                lget(g, base_idx);
                if !isByteSparkTag(st.elem_tag) {
                    i32Const(g, 2);
                    op(g, OP_i32_shl);
                }
                op(g, OP_i32_add);
                lset(g, stream_ptr);
                plan.streams[si].ptr_local = stream_ptr;
            }
        }
    }

    let index = local32(g, f);
    let byte_off = local32(g, f);
    if has_chunk {
        lget(g, chunk_start);
        lset(g, index);
        lget(g, chunk_start);
        i32Const(g, 2);
        op(g, OP_i32_shl);
        lset(g, byte_off);
    } else {
        i32Const(g, 0);
        lset(g, index);
        i32Const(g, 0);
        lset(g, byte_off);
    }
    plan.index_local = index;
    plan.byte_off_local = byte_off;

    // Pre-splat outer loop-invariant scalar captures and canonical NaN vector once before OP_loop.
    emitHoistPlanScalars(g, f, plan);
    if plan.uses_f32_canon && !f.defer_f32_nan && g.s.float_bits_observable {
        let nl = local(g, f, VT_v128);
        v128Const4(g, 0x7fc00000);
        lset(g, nl);
        plan.nan_vlocal = nl;
    }

    let need_iter_vlocal = iter_binding != 0 && plan.iter_value_used;
    var iter_vlocal: u32 = 0;
    var v4_local: u32 = 0;
    if need_iter_vlocal {
        iter_vlocal = local(g, f, VT_v128);
        plan.locals[0].vlocal = iter_vlocal;
        if info.is_range {
            lget(g, start_local);
            if has_chunk {
                lget(g, chunk_start);
                op(g, OP_i32_add);
            }
            simdOp(g, SIMD_i32x4_splat);
            v128ConstWords(g, 0, 1, 2, 3);
            simdOp(g, SIMD_i32x4_add);
            lset(g, iter_vlocal);
            v4_local = local(g, f, VT_v128);
            v128Const4(g, 4);
            lset(g, v4_local);
        }
    }

    // 4x unrolled 16-element SIMD loop (64-byte cache line per iteration) ahead of 4-element tail.
    if plan.streams_len <= 8 && plan.budget >= 80 {
        let simd16_end = local32(g, f);
        if has_chunk {
            lget(g, simd_end);
            lget(g, chunk_start);
            op(g, OP_i32_sub);
            i32Const(g, 0xfffffff0);
            op(g, OP_i32_and);
            lget(g, chunk_start);
            op(g, OP_i32_add);
            lset(g, simd16_end);
        } else {
            lget(g, simd_end);
            i32Const(g, 0xfffffff0);
            op(g, OP_i32_and);
            lset(g, simd16_end);
        }

        let cur_out = local32(g, f);
        var cur_src: u32 = 0;
        if !info.is_range && need_iter_vlocal { cur_src = local32(g, f); }
        var orig_ptrs: u32[8] = [0; 8];
        var cur_ptrs: u32[8] = [0; 8];
        for si in 0..plan.streams_len {
            orig_ptrs[si] = plan.streams[si].ptr_local;
            var reused: u32 = 0xffffffff;
            if orig_ptrs[si] == out_base && isByteSparkTag(plan.streams[si].elem_tag) == isByteSparkTag(out_tag) {
                reused = cur_out;
            } else {
                for sj in 0..si {
                    if orig_ptrs[sj] == orig_ptrs[si] && isByteSparkTag(plan.streams[sj].elem_tag) == isByteSparkTag(plan.streams[si].elem_tag) {
                        reused = cur_ptrs[sj];
                        break;
                    }
                }
            }
            if reused != 0xffffffff { cur_ptrs[si] = reused; } else { cur_ptrs[si] = local32(g, f); }
        }

        let u16_exit = open(g, f, OP_block);
        let u16_top = open(g, f, OP_loop);
        lget(g, index);
        lget(g, simd16_end);
        op(g, OP_i32_ge_u);
        br(g, f, OP_br_if, u16_exit);

        lget(g, out_base);
        if isByteSparkTag(out_tag) { lget(g, index); } else { lget(g, byte_off); }
        op(g, OP_i32_add);
        lset(g, cur_out);

        if !info.is_range && need_iter_vlocal {
            lget(g, src_base);
            if isByteSparkTag(iter_tag) { lget(g, index); } else { lget(g, byte_off); }
            op(g, OP_i32_add);
            lset(g, cur_src);
        }

        for si in 0..plan.streams_len {
            var is_dup = cur_ptrs[si] == cur_out;
            if !is_dup {
                for sj in 0..si {
                    if cur_ptrs[sj] == cur_ptrs[si] { is_dup = true; break; }
                }
            }
            if !is_dup {
                lget(g, orig_ptrs[si]);
                if isByteSparkTag(plan.streams[si].elem_tag) { lget(g, index); } else { lget(g, byte_off); }
                op(g, OP_i32_add);
                lset(g, cur_ptrs[si]);
            }
            plan.streams[si].ptr_local = cur_ptrs[si];
        }
        plan.index_local = 0xffffffff;
        plan.byte_off_local = 0xffffffff;

        if out_tag == wasmty::Tag.u8_ {
            var uv: u32[4] = [0; 4];
            for ustep in 0..4 {
                plan.unroll_step = ustep as u32;
                if !info.is_range && need_iter_vlocal {
                    if iter_tag == wasmty::Tag.boolean {
                        emitLoadBool4Mask(g, cur_src, 0xffffffff, (ustep as u32) * 4);
                        lset(g, iter_vlocal);
                    } else if iter_tag == wasmty::Tag.u8_ {
                        emitLoadU8x4(g, cur_src, 0xffffffff, (ustep as u32) * 4);
                        lset(g, iter_vlocal);
                    } else {
                        lget(g, cur_src);
                        simdMemOp(g, SIMD_v128_load, 2, (ustep as u32) * 16);
                        lset(g, iter_vlocal);
                    }
                }
                let step_err = emitVecExpr(g, f, plan, g.units[f.unit - 1], f.env, info.body, false);
                if step_err != Error.none { return false, 0, step_err; }
                let vl = local(g, f, VT_v128);
                lset(g, vl);
                uv[ustep] = vl;
                if info.is_range && need_iter_vlocal {
                    lget(g, iter_vlocal);
                    lget(g, v4_local);
                    simdOp(g, SIMD_i32x4_add);
                    lset(g, iter_vlocal);
                }
            }
            emitStoreU8x16(g, f, cur_out, uv[0], uv[1], uv[2], uv[3], 0, false);
        } else {
            for ustep in 0..4 {
                var step = ustep;
                if !need_iter_vlocal { step = 3 - ustep; }
                plan.unroll_step = step as u32;
                if !info.is_range && need_iter_vlocal {
                    if iter_tag == wasmty::Tag.boolean {
                        emitLoadBool4Mask(g, cur_src, 0xffffffff, (step as u32) * 4);
                        lset(g, iter_vlocal);
                    } else if iter_tag == wasmty::Tag.u8_ {
                        emitLoadU8x4(g, cur_src, 0xffffffff, (step as u32) * 4);
                        lset(g, iter_vlocal);
                    } else {
                        lget(g, cur_src);
                        simdMemOp(g, SIMD_v128_load, 2, (step as u32) * 16);
                        lset(g, iter_vlocal);
                    }
                }
                lget(g, cur_out);
                let step_err = emitVecExpr(g, f, plan, g.units[f.unit - 1], f.env, info.body, false);
                if step_err != Error.none { return false, 0, step_err; }
                if out_tag == wasmty::Tag.boolean {
                    emitStoreBool4Mask(g, f, (step as u32) * 4);
                } else {
                    simdMemOp(g, SIMD_v128_store, 2, (step as u32) * 16);
                }
                if info.is_range && need_iter_vlocal {
                    lget(g, iter_vlocal);
                    lget(g, v4_local);
                    simdOp(g, SIMD_i32x4_add);
                    lset(g, iter_vlocal);
                }
            }
        }

        for si in 0..plan.streams_len { plan.streams[si].ptr_local = orig_ptrs[si]; }
        plan.index_local = index;
        plan.byte_off_local = byte_off;
        plan.unroll_step = 0;

        lget(g, index);
        i32Const(g, 16);
        op(g, OP_i32_add);
        lset(g, index);

        lget(g, byte_off);
        i32Const(g, 64);
        op(g, OP_i32_add);
        lset(g, byte_off);

        br(g, f, OP_br, u16_top);
        close(g, f);
        close(g, f);
    }

    let simd_exit = open(g, f, OP_block);
    let simd_top = open(g, f, OP_loop);
    lget(g, index);
    lget(g, simd_end);
    op(g, OP_i32_ge_u);
    br(g, f, OP_br_if, simd_exit);

    if !info.is_range && need_iter_vlocal {
        if iter_tag == wasmty::Tag.boolean {
            emitLoadBool4Mask(g, src_base, index, 0);
            lset(g, iter_vlocal);
        } else if iter_tag == wasmty::Tag.u8_ {
            emitLoadU8x4(g, src_base, index, 0);
            lset(g, iter_vlocal);
        } else {
            lget(g, src_base);
            lget(g, byte_off);
            op(g, OP_i32_add);
            simdMemOp(g, SIMD_v128_load, 2, 0);
            lset(g, iter_vlocal);
        }
    }

    // Store address first on stack, then computed 4-lane vector, then store!
    lget(g, out_base);
    if isByteSparkTag(out_tag) {
        lget(g, index);
    } else {
        lget(g, byte_off);
    }
    op(g, OP_i32_add);

    let body_err = emitVecExpr(g, f, plan, g.units[f.unit - 1], f.env, info.body, false);
    if body_err != Error.none { return false, 0, body_err; }

    if out_tag == wasmty::Tag.boolean {
        // Normalize SIMD lane masks [0x00000000|0xffffffff] -> 4 packed [0|1] bytes and store!
        emitStoreBool4Mask(g, f, 0);
    } else if out_tag == wasmty::Tag.u8_ {
        emitStoreU8x4(g, f, 0);
    } else {
        simdMemOp(g, SIMD_v128_store, 2, 0);
    }

    // Advance index (+4), byte_off (+16), and range iter_vec (+[4,4,4,4]).
    lget(g, index);
    i32Const(g, 4);
    op(g, OP_i32_add);
    lset(g, index);

    lget(g, byte_off);
    i32Const(g, 16);
    op(g, OP_i32_add);
    lset(g, byte_off);

    if info.is_range && need_iter_vlocal {
        lget(g, iter_vlocal);
        lget(g, v4_local);
        simdOp(g, SIMD_i32x4_add);
        lset(g, iter_vlocal);
    }

    br(g, f, OP_br, simd_top);
    close(g, f);
    close(g, f);

    return true, index, Error.none;
}

// Unwraps a direct `Tag.call` or curried `Tag.apply` chain `f a0 a1 ...` into its
// resolved `BindingRef` and argument node IDs (in call order).
fn unwrapSparkCallTarget(g: const Generator&, m: const Module&, id: u32, args_out: u32[8]&, argc_out: i64&) -> BindingRef, bool {
    argc_out = 0;
    if id == 0 { return BindingRef { binding: 0 }, false; }
    let n = m.node(id);
    if n.tag == core::Tag.call {
        let info = m.call(id);
        if info.arguments.len > 8 { return BindingRef { binding: 0 }, false; }
        for arg, ai in info.arguments { args_out[ai] = arg; }
        argc_out = info.arguments.len;
        return g.resolve(m, info.target), true;
    }
    if n.tag == core::Tag.apply {
        var rev: u32[8] = [0; 8];
        var rev_len: i64 = 0;
        var cur = id;
        while cur != 0 && m.node(cur).tag == core::Tag.apply {
            if rev_len >= 8 { return BindingRef { binding: 0 }, false; }
            rev[rev_len] = m.node(cur).b;
            rev_len += 1;
            cur = m.node(cur).a;
        }
        if cur == 0 { return BindingRef { binding: 0 }, false; }
        if m.node(cur).tag == core::Tag.call {
            let info = m.call(cur);
            if info.arguments.len + rev_len > 8 { return BindingRef { binding: 0 }, false; }
            for arg, ai in info.arguments { args_out[ai] = arg; }
            argc_out = info.arguments.len;
            var ri = rev_len;
            while ri > 0 { ri -= 1; args_out[argc_out] = rev[ri]; argc_out += 1; }
            return g.resolve(m, info.target), true;
        }
        if m.node(cur).tag == core::Tag.reference {
            let ref = m.reference(cur);
            if ref.unit == 0 && (m.binding(ref.binding).kind == squid_reuse_principal_interface::Kind.local ||
                m.binding(ref.binding).kind == squid_reuse_principal_interface::Kind.parameter) {
                return BindingRef { binding: 0 }, false;
            }
            var ri = rev_len;
            while ri > 0 { ri -= 1; args_out[argc_out] = rev[ri]; argc_out += 1; }
            return g.resolve(m, ref), true;
        }
    }
    return BindingRef { binding: 0 }, false;
}

// Peels straight-line `suite`/`block_` prefix `bind`/`pattern_bind` statements down to
// the terminal value expression (unwrapping a final `return_`).
fn peelSoaSparkBody(
    m: const Module&,
    root: u32,
    prefs: u32[32]&,
    prefs_len: i64&,
) -> u32, bool {
    var cur = root;
    var depth: i64 = 0;
    while cur != 0 && depth < 16 {
        depth += 1;
        let n = m.node(cur);
        if n.tag == core::Tag.return_ {
            cur = n.a;
            continue;
        }
        if n.tag == core::Tag.suite || n.tag == core::Tag.block_ {
            let ch = m.children(cur);
            if ch.len == 0 { return 0, false; }
            for ci in 0..(ch.len - 1) {
                let st = ch[ci];
                let sn = m.node(st);
                if sn.tag != core::Tag.bind && sn.tag != core::Tag.pattern_bind {
                    return 0, false;
                }
                if prefs_len >= 32 { return 0, false; }
                prefs[prefs_len] = st;
                prefs_len += 1;
            }
            cur = ch[ch.len - 1];
            continue;
        }
        return cur, true;
    }
    return 0, false;
}

// Returns true if `id` contains any F32 operation whose observable bit result depends on
// an input NaN's sign or payload (neg, abs, to_bits, if_value, or helper call).
// Pure IEEE-754 arithmetic (+, -, *, /, cmp) is NaN-sign/payload invariant as long as
// every final stored F32 output is canonicalized to 0x7fc00000 before memory store.
recursive fn soaExprObservesF32NanPayload(m: const Module&, id: u32, depth: i64 = 0) -> bool {
    if id == 0 || depth > 32 { return true; }
    let n = m.node(id);
    match n.tag {
        constant, reference => { return false; },
        project => {
            let proj = m.projection(n.b);
            if proj.field != 0 {
                let sp = m.fieldSpelling(proj.field);
                if sp.present && (sp.value == "to_bits" || sp.value == "abs" || sp.value == "neg") {
                    return true;
                }
            }
            return soaExprObservesF32NanPayload(m, n.a, depth + 1);
        },
        scalar, associated => {
            if n.op == core::Op.neg || n.op == core::Op.none {
                return true;
            }
            if soaExprObservesF32NanPayload(m, n.a, depth + 1) { return true; }
            if n.b != 0 && soaExprObservesF32NanPayload(m, n.b, depth + 1) { return true; }
            return false;
        },
        logical => {
            return soaExprObservesF32NanPayload(m, n.a, depth + 1) ||
                soaExprObservesF32NanPayload(m, n.b, depth + 1);
        },
        return_ => { return soaExprObservesF32NanPayload(m, n.a, depth + 1); },
        bind => { return soaExprObservesF32NanPayload(m, n.b, depth + 1); },
        suite, block_ => {
            for ch in m.children(id) {
                if soaExprObservesF32NanPayload(m, ch, depth + 1) { return true; }
            }
            return false;
        },
        _ => { return true; },
    }
}

fn isSoaDirectFieldPassthrough(g: const Generator&, plan: const SparkVecPlan&, m: const Module&, expr_id: u32, want_fi: i64) -> bool {
    if plan.soa_rec_binding == 0 || m.unit != plan.soa_rec_unit || !plan.soa_rec_is_record || expr_id == 0 {
        return false;
    }
    let n = m.node(expr_id);
    if n.tag != core::Tag.project || localRef(m, n.a) != plan.soa_rec_binding {
        return false;
    }
    let proj = m.projection(n.b);
    if proj.field == 0 || m.projectionVariants(n.b).len > 1 { return false; }
    let fname, has_fn = g.types.fieldNameOf(m, proj.field, true);
    if !has_fn { return false; }
    return g.types.findField(plan.soa_rec_inner_ty, fname) == want_fi;
}

// 4-wide Wasm v128 SIMD emitter for PACKED_SOA `spark %[...]` and `par_spark %[...]`
// (both `range -> SoA` such as `make_body i` and `SoA -> SoA` such as `step_body b dt`,
// including in-place reuse when `out_h_base == src_h_base`).
// Processes `[start_local .. simd_end)` 4 elements at a time across every field column
// with zero AoS transpose overhead and returns `(vectorized, next_index_local, error)`.
fn tryEmitVectorSoaSparkChunkImpl(
    plan: SparkVecPlan&,
    g: Generator&,
    f: Fn&,
    id: u32,
    out_ty: Ty,
    src_ty: Ty,
    start_local: u32,
    end_local: u32,
    range_start: u32,
    src_h_base: u32,
    out_h_base: u32,
) -> bool, u32, Error {
    let spark_unit = f.unit;
    let info = g.units[spark_unit - 1].sparkInfo(id);
    if g.units[spark_unit - 1].sparkExtraDimCount(id) != 0 { return false, 0, Error.none; }
    if tagOf(g, out_ty) != wasmty::Tag.packed { return false, 0, Error.none; }
    let out_elem_ty, oeerr = elementOf(g, f, out_ty, id);
    if oeerr != Error.none { return false, 0, oeerr; }
    // Column stores bypass the constructor emitter and its checks.
    if invariantOwner(g, out_elem_ty).unit != 0 { return false, 0, Error.none; }
    let out_plan, operr = computePackedPlan(g, f, out_elem_ty, id);
    if operr != Error.none { return false, 0, operr; }
    if out_plan.mode != PACKED_SOA || !out_plan.soa_is_record || out_plan.stream_count <= 0 || out_plan.stream_count > 12 {
        return false, 0, Error.none;
    }
    for s in 0..out_plan.stream_count {
        if !isSparkLaneTag(tagOf(g, out_plan.stream_ty[s])) { return false, 0, Error.none; }
    }

    var src_plan = PackedPlan { .. };
    var has_soa_src = false;
    if !info.is_range {
        if tagOf(g, src_ty) != wasmty::Tag.packed { return false, 0, Error.none; }
        let src_elem_ty, seerr = elementOf(g, f, src_ty, id);
        if seerr != Error.none { return false, 0, seerr; }
        let sp, sperr = computePackedPlan(g, f, src_elem_ty, id);
        if sperr != Error.none { return false, 0, sperr; }
        if sp.mode != PACKED_SOA || !sp.soa_is_record || sp.stream_count <= 0 || sp.stream_count > 12 {
            return false, 0, Error.none;
        }
        for s in 0..sp.stream_count {
            if !isSparkLaneTag(tagOf(g, sp.stream_ty[s])) { return false, 0, Error.none; }
        }
        src_plan = sp;
        has_soa_src = true;
    }

    var iter_binding: u32 = 0;
    if info.pattern != 0 {
        let pat = g.units[spark_unit - 1].pattern(info.pattern);
        if pat.tag == core::PatternTag.bind { iter_binding = pat.a; }
        else if pat.tag != core::PatternTag.wildcard { return false, 0, Error.none; }
    }

    plan.spark_unit = spark_unit;
    plan.is_range = info.is_range;
    plan.iter_binding = iter_binding;
    plan.iter_tag = wasmty::Tag.u32_;
    plan.out_tag = wasmty::Tag.f32_;
    plan.budget = 512;

    var body_unit = spark_unit;
    var body_env = f.env;
    var body_root = info.body;
    var call_target = BindingRef { binding: 0 };
    var is_call_body = false;
    var call_args: u32[8] = [0; 8];
    var call_argc: i64 = 0;
    var arg_is_iter: bool[8] = [false; 8];
    var arg_param_bs: u32[8] = [0; 8];
    var arg_param_tags: wasmty::Tag[8] = [wasmty::Tag.unit; 8];
    var range_param_idx: i64 = -1;

    let ctarget, cok = unwrapSparkCallTarget(g, g.units[spark_unit - 1], info.body, call_args, call_argc);
    if cok && g.hasUnit(ctarget.unit) && !requiresEvidence(g, ctarget) {
        var pbs: u32[8] = [0; 8];
        var pcount: i64 = 0;
        var cur_root: u32 = 0;
        var tbody_fn_ty: u32 = 0;
        var tbody_ok = false;
        var tbody_has_ob = false;
        {
            let tm .= g.units[ctarget.unit - 1];
            let tbody .= tm.body(ctarget.binding);
            if tbody && tbody.is_function {
                for p in tm.bodyParameters(tbody) {
                    if pcount < 8 { pbs[pcount] = p.binding; pcount += 1; }
                }
                cur_root = tbody.root;
                var hops: i64 = 0;
                while cur_root != 0 && pcount < call_argc && hops < 16 {
                    hops += 1;
                    let rn = tm.node(cur_root);
                    if (rn.tag == core::Tag.suite || rn.tag == core::Tag.block_) && tm.children(cur_root).len == 1 {
                        cur_root = tm.children(cur_root)[0];
                        continue;
                    }
                    var cand = cur_root;
                    if rn.tag == core::Tag.return_ { cand = rn.a; }
                    if tm.node(cand).tag == core::Tag.closure {
                        let ci = tm.closure(cand);
                        pbs[pcount] = ci.parameter.binding;
                        pcount += 1;
                        cur_root = ci.body;
                        continue;
                    }
                    break;
                }
                if pcount == call_argc {
                    tbody_fn_ty = tm.binding(tbody.binding).ty;
                    tbody_has_ob = tbody.scheme.obligations.len != 0;
                    tbody_ok = true;
                }
            }
        }
        if tbody_ok {
            var arg_tys: Ty[8] = [0; 8];
            var tys_ok = true;
            for ai in 0..call_argc {
                let aty_raw = g.units[spark_unit - 1].typeOf(call_args[ai]);
                let aty, aok = lowerInEnv(g, g.units[spark_unit - 1], aty_raw, f.env);
                if !aok { tys_ok = false; break; }
                arg_tys[ai] = aty;
            }
            if tys_ok {
                var curried_ty = out_elem_ty;
                var ri = call_argc;
                while ri > 0 {
                    ri -= 1;
                    let wrapped, werr = g.types.function(arg_tys[ri], curried_ty);
                    if werr != Error.none { tys_ok = false; break; }
                    curried_ty = wrapped;
                }
                if tys_ok {
                    var sub_env = Env {};
                    g.types.match_(g.units[ctarget.unit - 1], tbody_fn_ty, curried_ty, sub_env);
                    var ob_ok = true;
                    if tbody_has_ob {
                        let tb_ob .= g.units[ctarget.unit - 1].body(ctarget.binding);
                        if !tb_ob || g.solveObligationsPublic(g.units[ctarget.unit - 1], tb_ob.scheme.obligations, sub_env) != Error.none {
                            g.dropFailure();
                            ob_ok = false;
                        }
                    }
                    if ob_ok {
                        body_unit = ctarget.unit;
                        body_env = sub_env;
                        body_root = cur_root;
                        call_target = ctarget;
                        is_call_body = true;
                        for ai in 0..call_argc {
                            arg_param_bs[ai] = pbs[ai];
                            arg_param_tags[ai] = tagOf(g, arg_tys[ai]);
                            if iter_binding != 0 && localRef(g.units[spark_unit - 1], call_args[ai]) == iter_binding {
                                arg_is_iter[ai] = true;
                            }
                        }
                    }
                }
            }
        }
    }

    if is_call_body {
        for ai in 0..call_argc {
            if arg_is_iter[ai] {
                if has_soa_src {
                    plan.soa_rec_unit = body_unit;
                    plan.soa_rec_binding = arg_param_bs[ai];
                    plan.soa_rec_inner_ty = src_plan.soa_inner_ty;
                    plan.soa_rec_is_record = src_plan.soa_is_record;
                    for fi in 0..src_plan.soa_field_count {
                        plan.soa_rec_tags[fi] = tagOf(g, src_plan.soa_field_ty[fi]);
                    }
                } else {
                    range_param_idx = plan.locals_len;
                    plan.locals[plan.locals_len] = SparkVecLocal {
                        unit: body_unit,
                        binding: arg_param_bs[ai],
                        tag: wasmty::Tag.u32_,
                        is_mask: false,
                        invariant: false,
                    };
                    plan.locals_len += 1;
                    plan.iter_value_used = true;
                }
            } else {
                if !isSparkLaneTag(arg_param_tags[ai]) { return false, 0, Error.none; }
                // Caller scalar argument must be a pure loop-invariant expression (e.g. `dt`).
                if !checkVecExpr(g, f, plan, g.units[spark_unit - 1], f.env, call_args[ai], 0, 0, false) {
                    return false, 0, Error.none;
                }
                plan.locals[plan.locals_len] = SparkVecLocal {
                    unit: body_unit,
                    binding: arg_param_bs[ai],
                    tag: arg_param_tags[ai],
                    is_mask: arg_param_tags[ai] == wasmty::Tag.boolean,
                    invariant: true,
                };
                plan.locals_len += 1;
            }
        }
    } else {
        if has_soa_src && iter_binding != 0 {
            plan.soa_rec_unit = spark_unit;
            plan.soa_rec_binding = iter_binding;
            plan.soa_rec_inner_ty = src_plan.soa_inner_ty;
            plan.soa_rec_is_record = src_plan.soa_is_record;
            for fi in 0..src_plan.soa_field_count {
                plan.soa_rec_tags[fi] = tagOf(g, src_plan.soa_field_ty[fi]);
            }
        } else if info.is_range && iter_binding != 0 {
            range_param_idx = plan.locals_len;
            plan.locals[plan.locals_len] = SparkVecLocal {
                unit: spark_unit,
                binding: iter_binding,
                tag: wasmty::Tag.u32_,
                is_mask: false,
                invariant: false,
            };
            plan.locals_len += 1;
            plan.iter_value_used = true;
        }
    }

    var prefs: u32[32] = [0; 32];
    var prefs_len: i64 = 0;
    var field_exprs: u32[16] = [0; 16];
    {
        let bm .= g.units[body_unit - 1];
        let term_id, term_ok = peelSoaSparkBody(bm, body_root, prefs, prefs_len);
        if !term_ok || term_id == 0 { return false, 0, Error.none; }

        var rec_id = term_id;
        if out_plan.soa_is_nominal {
            let tn = bm.node(rec_id);
            if tn.tag != core::Tag.construct { return false, 0, Error.none; }
            rec_id = tn.b;
        }
        let rn = bm.node(rec_id);
        if rn.tag != core::Tag.record { return false, 0, Error.none; }
        let rchildren = bm.children(rec_id);
        if rchildren.len != out_plan.soa_field_count { return false, 0, Error.none; }
        let rsrc = bm.types.node(bm.typeOf(rec_id));
        if rsrc.tag != types::Tag.record { return false, 0, Error.none; }

        for rci in 0..rchildren.len {
            let dst_idx = bm.recordDestinations(rec_id)[rci];
            let fld = bm.types.recordField(rsrc, dst_idx);
            let fname, has_fn = g.types.fieldNameOf(bm, fld.name, true);
            if !has_fn { return false, 0, Error.none; }
            let pos = g.types.findField(out_plan.soa_inner_ty, fname);
            if pos < 0 || pos >= 16 || field_exprs[pos] != 0 { return false, 0, Error.none; }
            field_exprs[pos] = rchildren[rci];
        }
        for fi in 0..out_plan.soa_field_count {
            if field_exprs[fi] == 0 { return false, 0, Error.none; }
        }
    }

    // Validate every prefix bind and every record field expression with checkVecExpr!
    let pre_check_locals = plan.locals_len;
    for pi in 0..prefs_len {
        let sn = g.units[body_unit - 1].node(prefs[pi]);
        if !checkVecExpr(g, f, plan, g.units[body_unit - 1], body_env, sn.b, 0, 0, false) {
            return false, 0, Error.none;
        }
        let bty, bok = lowerInEnv(g, g.units[body_unit - 1], g.units[body_unit - 1].typeOf(sn.b), body_env);
        if !bok || !isSparkLaneTag(tagOf(g, bty)) || plan.locals_len >= 64 {
            return false, 0, Error.none;
        }
        var bnd: u32 = 0;
        if sn.tag == core::Tag.bind {
            bnd = sn.a;
        } else {
            let pat = g.units[body_unit - 1].pattern(sn.a);
            if pat.tag == core::PatternTag.bind { bnd = pat.a; }
            else if pat.tag != core::PatternTag.wildcard { return false, 0, Error.none; }
        }
        if bnd != 0 {
            let btag = tagOf(g, bty);
            plan.locals[plan.locals_len] = SparkVecLocal {
                unit: body_unit,
                binding: bnd,
                tag: btag,
                is_mask: btag == wasmty::Tag.boolean,
                invariant: false,
            };
            plan.locals_len += 1;
        }
    }
    for fi in 0..out_plan.soa_field_count {
        if out_plan.soa_field_stream[fi] < 0 { continue; }
        if !checkVecExpr(g, f, plan, g.units[body_unit - 1], body_env, field_exprs[fi], 0, 0, false) {
            return false, 0, Error.none;
        }
    }
    if plan.streams_len != 0 { return false, 0, Error.none; }

    // Vectorizable! Emit 4-wide SoA SIMD loop!
    g.s.sparks_vectorized += 1;
    if is_call_body { g.recordInlined(call_target.unit, call_target.binding); }

    // Restore locals_len to before prefix bindings (we will re-push them with allocated vlocals in the loop).
    plan.locals_len = pre_check_locals;

    // Pre-splat hoisted outer scalars & evaluate call scalar arguments once before the loop.
    emitHoistPlanScalars(g, f, plan);
    if plan.uses_f32_canon && !f.defer_f32_nan && g.s.float_bits_observable {
        let nl = local(g, f, VT_v128);
        v128Const4(g, 0x7fc00000);
        lset(g, nl);
        plan.nan_vlocal = nl;
    }
    if is_call_body {
        var loc_cursor: i64 = 0;
        for ai in 0..call_argc {
            if arg_is_iter[ai] {
                if !has_soa_src { loc_cursor += 1; }
                continue;
            }
            let aerr = emitVecExpr(g, f, plan, g.units[spark_unit - 1], f.env, call_args[ai], false);
            if aerr != Error.none { return false, 0, aerr; }
            let vl = local(g, f, VT_v128);
            lset(g, vl);
            plan.locals[loc_cursor].vlocal = vl;
            loc_cursor += 1;
        }
    }

    // Load source & destination column base pointers once before the loop.
    var src_cols: u32[16] = [0; 16];
    if has_soa_src {
        for fi in 0..src_plan.soa_field_count {
            let s = src_plan.soa_field_stream[fi];
            if s >= 0 && plan.soa_rec_used[fi] {
                let cb = local32(g, f);
                lget(g, src_h_base);
                loadI32(g, packedSoaColBaseOff(src_plan, s));
                lset(g, cb);
                src_cols[fi] = cb;
                plan.soa_rec_vlocals[fi] = local(g, f, VT_v128);
            }
        }
    }
    var dst_cols: u32[16] = [0; 16];
    for fi in 0..out_plan.soa_field_count {
        let s = out_plan.soa_field_stream[fi];
        if s >= 0 {
            let cb = local32(g, f);
            lget(g, out_h_base);
            loadI32(g, packedSoaColBaseOff(out_plan, s));
            lset(g, cb);
            dst_cols[fi] = cb;
        }
    }

    let simd_end = local32(g, f);
    lget(g, end_local);
    lget(g, start_local);
    op(g, OP_i32_sub);
    i32Const(g, 0xfffffffc);
    op(g, OP_i32_and);
    lget(g, start_local);
    op(g, OP_i32_add);
    lset(g, simd_end);

    let index = local32(g, f);
    lget(g, start_local);
    lset(g, index);
    let byte_off = local32(g, f);
    lget(g, start_local);
    i32Const(g, 2);
    op(g, OP_i32_shl);
    lset(g, byte_off);

    var iter_vlocal: u32 = 0;
    var v4_local: u32 = 0;
    if range_param_idx >= 0 {
        iter_vlocal = local(g, f, VT_v128);
        plan.locals[range_param_idx].vlocal = iter_vlocal;
        lget(g, range_start);
        lget(g, start_local);
        op(g, OP_i32_add);
        simdOp(g, SIMD_i32x4_splat);
        v128ConstWords(g, 0, 1, 2, 3);
        simdOp(g, SIMD_i32x4_add);
        lset(g, iter_vlocal);
        v4_local = local(g, f, VT_v128);
        v128Const4(g, 4);
        lset(g, v4_local);
    }

    let exit = open(g, f, OP_block);
    let top = open(g, f, OP_loop);
    lget(g, index);
    lget(g, simd_end);
    op(g, OP_i32_ge_u);
    br(g, f, OP_br_if, exit);

    // 1. Load all touched input columns for 4 elements simultaneously.
    if has_soa_src {
        for fi in 0..src_plan.soa_field_count {
            if src_plan.soa_field_stream[fi] < 0 || !plan.soa_rec_used[fi] { continue; }
            let ftag = plan.soa_rec_tags[fi];
            if ftag == wasmty::Tag.boolean {
                emitLoadBool4Mask(g, src_cols[fi], index, 0);
            } else if ftag == wasmty::Tag.u8_ {
                emitLoadU8x4(g, src_cols[fi], index, 0);
            } else {
                lget(g, src_cols[fi]);
                lget(g, byte_off);
                op(g, OP_i32_add);
                simdMemOp(g, SIMD_v128_load, 2, 0);
            }
            lset(g, plan.soa_rec_vlocals[fi]);
        }
    }

    // Determine if we can defer F32 NaN canonicalization across all intermediate prefix
    // bindings and only canonicalize once right before storing each computed F32 column.
    var defer_prefs_nan = true;
    {
        let bm .= g.units[body_unit - 1];
        for pi in 0..prefs_len {
            let sn = bm.node(prefs[pi]);
            if soaExprObservesF32NanPayload(bm, sn.b, 0) { defer_prefs_nan = false; break; }
        }
        if defer_prefs_nan {
            for fi in 0..out_plan.soa_field_count {
                if out_plan.soa_field_stream[fi] < 0 { continue; }
                if soaExprObservesF32NanPayload(bm, field_exprs[fi], 0) { defer_prefs_nan = false; break; }
            }
        }
    }

    // 2. Evaluate prefix bindings into v128 locals.
    let loop_locals_mark = plan.locals_len;
    for pi in 0..prefs_len {
        let sn = g.units[body_unit - 1].node(prefs[pi]);
        let berr = emitVecExpr(g, f, plan, g.units[body_unit - 1], body_env, sn.b, defer_prefs_nan);
        if berr != Error.none { plan.locals_len = loop_locals_mark; return false, 0, berr; }
        let bty, _ = lowerInEnv(g, g.units[body_unit - 1], g.units[body_unit - 1].typeOf(sn.b), body_env);
        let btag = tagOf(g, bty);
        var bnd: u32 = 0;
        if sn.tag == core::Tag.bind {
            bnd = sn.a;
        } else {
            let pat = g.units[body_unit - 1].pattern(sn.a);
            if pat.tag == core::PatternTag.bind { bnd = pat.a; }
        }
        if bnd != 0 {
            let vl = local(g, f, VT_v128);
            lset(g, vl);
            plan.locals[plan.locals_len] = SparkVecLocal {
                unit: body_unit,
                binding: bnd,
                tag: btag,
                vlocal: vl,
                is_mask: btag == wasmty::Tag.boolean,
                invariant: false,
            };
            plan.locals_len += 1;
        } else {
            op(g, OP_drop);
        }
    }

    // 3. Evaluate & store all 4-lane output field columns (all inputs already loaded in registers -> 100% in-place safe!).
    for fi in 0..out_plan.soa_field_count {
        let s = out_plan.soa_field_stream[fi];
        if s < 0 { continue; }
        let ftag = tagOf(g, out_plan.stream_ty[s]);
        let is_pt = has_soa_src && isSoaDirectFieldPassthrough(g, plan, g.units[body_unit - 1], field_exprs[fi], fi);
        if is_pt {
            // Skip redundant store of unchanged pass-through column (e.g. `mass: b.mass`) under in-place reuse.
            lget(g, dst_cols[fi]);
            lget(g, src_cols[fi]);
            op(g, OP_i32_ne);
            let pt_if = open(g, f, OP_if_);
            lget(g, dst_cols[fi]);
            if isByteSparkTag(ftag) { lget(g, index); } else { lget(g, byte_off); }
            op(g, OP_i32_add);
            let ferr = emitVecExpr(g, f, plan, g.units[body_unit - 1], body_env, field_exprs[fi], true);
            if ferr != Error.none { plan.locals_len = loop_locals_mark; return false, 0, ferr; }
            if ftag == wasmty::Tag.boolean {
                emitStoreBool4Mask(g, f, 0);
            } else if ftag == wasmty::Tag.u8_ {
                emitStoreU8x4(g, f, 0);
            } else {
                simdMemOp(g, SIMD_v128_store, 2, 0);
            }
            popCheckedArraysAt(f, pt_if);
            close(g, f);
            continue;
        }
        lget(g, dst_cols[fi]);
        if isByteSparkTag(ftag) { lget(g, index); } else { lget(g, byte_off); }
        op(g, OP_i32_add);
        let elide_f = defer_prefs_nan && ftag == wasmty::Tag.f32_;
        let ferr = emitVecExpr(g, f, plan, g.units[body_unit - 1], body_env, field_exprs[fi], elide_f);
        if ferr != Error.none { plan.locals_len = loop_locals_mark; return false, 0, ferr; }
        if elide_f && plan.uses_f32_canon && !f.defer_f32_nan && g.s.float_bits_observable {
            canonicalizeF32x4(g, f, plan.nan_vlocal);
        }
        if ftag == wasmty::Tag.boolean {
            emitStoreBool4Mask(g, f, 0);
        } else if ftag == wasmty::Tag.u8_ {
            emitStoreU8x4(g, f, 0);
        } else {
            simdMemOp(g, SIMD_v128_store, 2, 0);
        }
    }
    plan.locals_len = loop_locals_mark;

    lget(g, index);
    i32Const(g, 4);
    op(g, OP_i32_add);
    lset(g, index);
    lget(g, byte_off);
    i32Const(g, 16);
    op(g, OP_i32_add);
    lset(g, byte_off);
    if range_param_idx >= 0 {
        lget(g, iter_vlocal);
        lget(g, v4_local);
        simdOp(g, SIMD_i32x4_add);
        lset(g, iter_vlocal);
    }

    br(g, f, OP_br, top);
    close(g, f);
    close(g, f);
    return true, index, Error.none;
}

fn tryEmitVectorSoaSparkChunk(
    g: Generator&,
    f: Fn&,
    id: u32,
    out_ty: Ty,
    src_ty: Ty,
    start_local: u32,
    end_local: u32,
    range_start: u32,
    src_h_base: u32,
    out_h_base: u32,
) -> bool, u32, Error {
    var plan = SparkVecPlan {};
    return tryEmitVectorSoaSparkChunkImpl(plan, g, f, id, out_ty, src_ty, start_local, end_local, range_start, src_h_base, out_h_base);
}

// Auto-vectorizes simple in-place range `for` loops of the form:
//   for col in start .. end:
//     [let idx = off + col | let tmp = pure_vec_expr]*
//     dst[dst_off + col] := pure_vec_expr(dst[dst_off + col], src[src_off + col], ...)
// Emits a 4-wide Wasm `v128` SIMD loop ahead of the caller's scalar loop, guarded
// by runtime bounds, non-wrapping, and strict alias/disjointness checks (setting
// `simd_end = 0` on any overlap other than exact `stream_ptr == dst_ptr` so loop-
// carried dependencies like `a[i + 1] := a[i] + 1` fall cleanly to the scalar loop).
// Advances `index` by the number of elements handled in SIMD so the caller's scalar
// loop seamlessly executes any 0..3 element tail (or the full loop on guard fallback).
fn tryEmitVectorForLoop(
    plan: SparkVecPlan&,
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    carry_in_place: const bool[64]&,
    index: u32,
    end_local: u32,
) -> Error {
    if mayFork(g, f) { return Error.none; }
    if info.kind != core::LoopKind.range || info.pattern == 0 || info.body == 0 {
        return Error.none;
    }

    var iter_binding: u32 = 0;
    var dst_count: i64 = 0;
    var dst_bs: u32[4] = [0; 4];
    var dst_vals: Val[4] = [neverVal(); 4];
    var dst_tags: wasmty::Tag[4] = [wasmty::Tag.unit; 4];
    var dst_offs: u32[4] = [0; 4];
    var rhs_ids: u32[4] = [0; 4];
    var lead_bind_ids: u32[8] = [0; 8];
    var lead_bind_exprs: u32[8] = [0; 8];
    var lead_bind_tags: wasmty::Tag[8] = [wasmty::Tag.unit; 8];
    var lead_bind_len: i64 = 0;
    plan = SparkVecPlan { loop_id: loop_id, .. };
    var matched = false;

    {
        let m .= g.units[f.unit - 1];
        let pat = m.pattern(info.pattern);
        if pat.tag != core::PatternTag.bind { return Error.none; }
        iter_binding = pat.a;

        let carries = m.loopCarries(loop_id);
        if carries.len > 64 { return Error.none; }
        for ci in 0..carries.len {
            if !carry_in_place[ci] { return Error.none; }
        }

        // Collect flattened top-level statements of info.body (up to 16).
        var stmts: u32[16] = [0; 16];
        var stmts_len: i64 = 0;
        let bn = m.node(info.body);
        if bn.tag == core::Tag.suite || bn.tag == core::Tag.block_ {
            let ch_len = m.children(info.body).len;
            if ch_len == 0 || ch_len > 16 { return Error.none; }
            for si in 0..ch_len {
                stmts[si] = m.children(info.body)[si];
            }
            stmts_len = ch_len;
        } else {
            stmts[0] = info.body;
            stmts_len = 1;
        }

        // Collect 1..4 trailing in-place indexed updates (7C-1: supports multi-array init/transform loops!).
        var upd_ids_rev: u32[4] = [0; 4];
        var first_upd_idx: i64 = stmts_len;
        while first_upd_idx > 0 && dst_count < 4 {
            let cand_id = stmts[first_upd_idx - 1];
            let cand_n = m.node(cand_id);
            var uid: u32 = 0;
            if cand_n.tag == core::Tag.update {
                uid = cand_id;
            } else if cand_n.tag == core::Tag.bind && cand_n.c < 2 && m.node(cand_n.b).tag == core::Tag.update {
                uid = cand_n.b;
            }
            if uid == 0 { break; }
            upd_ids_rev[dst_count] = uid;
            dst_count += 1;
            first_upd_idx -= 1;
        }
        if dst_count == 0 { return Error.none; }

        var upd_ids: u32[4] = [0; 4];
        for u in 0..dst_count {
            let uid = upd_ids_rev[dst_count - 1 - u];
            upd_ids[u] = uid;
            let uinfo = m.updateInfo(uid);
            let sels = m.updateSelectors(uid);
            if sels.len != 1 || sels[0].kind != core::UpdateKind.index {
                return Error.none;
            }
            if uinfo.self_binding != 0 && uses(g, f, uinfo.self_binding) != 0 {
                return Error.none;
            }
            let db = localRef(m, uinfo.root);
            if db == 0 { return Error.none; }
            for prev_u in 0..u {
                if dst_bs[prev_u] == db { return Error.none; }
            }
            let _, dst_is_cell = withCellType(g, f, db);
            if dst_is_cell { return Error.none; }
            let dv, dok = bindGet(g, f, db);
            if !dok || tagOf(g, dv.ty) != wasmty::Tag.array {
                return Error.none;
            }
            let otag = tagOf(g, g.types.node(dv.ty).a);
            if otag != wasmty::Tag.f32_ && otag != wasmty::Tag.u32_ {
                return Error.none;
            }
            dst_bs[u] = db;
            dst_vals[u] = dv;
            dst_tags[u] = otag;
        }

        plan = SparkVecPlan {
            spark_unit: m.unit,
            loop_id: loop_id,
            is_range: true,
            iter_binding: iter_binding,
            iter_tag: wasmty::Tag.u32_,
            out_tag: dst_tags[0],
        };
        plan.locals[0] = SparkVecLocal {
            unit: m.unit,
            binding: iter_binding,
            tag: wasmty::Tag.u32_,
            is_mask: false,
            invariant: false,
        };
        plan.locals_len = 1;

        // Analyze leading statements (affine index aliases or pure scalar bindings).
        for si in 0..first_upd_idx {
            let cn = m.node(stmts[si]);
            if cn.tag != core::Tag.bind || cn.c != 0 || m.binding(cn.a).scheme.variables.len != 0 {
                return Error.none;
            }
            let is_aff, aff_off = matchRangeAffineIndex(g, f, plan, m, f.env, cn.b);
            if is_aff {
                if plan.affine_locals_len >= 8 { return Error.none; }
                plan.affine_locals[plan.affine_locals_len] = SparkAffineLocal {
                    binding: cn.a,
                    offset_id: aff_off,
                };
                plan.affine_locals_len += 1;
                continue;
            }
            let bty, bok = lowerInEnv(g, m, m.typeOf(cn.b), f.env);
            if !bok || !isSparkLaneTag(tagOf(g, bty)) || plan.locals_len >= 64 || lead_bind_len >= 8 {
                return Error.none;
            }
            if !checkVecExpr(g, f, plan, m, f.env, cn.b, 0, 0, false) {
                return Error.none;
            }
            let btag = tagOf(g, bty);
            let inv = isInvariantScalarExpr(g, f, plan, m, f.env, cn.b, btag, 0);
            let fin = btag == wasmty::Tag.f32_ && isBoundedLeafVecF32(g, f, plan, m, f.env, cn.b);
            plan.locals[plan.locals_len] = SparkVecLocal {
                unit: m.unit,
                binding: cn.a,
                tag: btag,
                is_mask: btag == wasmty::Tag.boolean,
                invariant: inv,
                finite: fin,
            };
            plan.locals_len += 1;
            lead_bind_ids[lead_bind_len] = cn.a;
            lead_bind_exprs[lead_bind_len] = cn.b;
            lead_bind_tags[lead_bind_len] = btag;
            lead_bind_len += 1;
        }

        for u in 0..dst_count {
            let uinfo = m.updateInfo(upd_ids[u]);
            let sels = m.updateSelectors(upd_ids[u]);
            let dst_ok, d_off = matchRangeAffineIndex(g, f, plan, m, f.env, sels[0].index);
            if !dst_ok { return Error.none; }
            dst_offs[u] = d_off;

            let rhs_ty, rok = lowerInEnv(g, m, m.typeOf(uinfo.value), f.env);
            if !rok || tagOf(g, rhs_ty) != dst_tags[u] { return Error.none; }
            if !checkVecExpr(g, f, plan, m, f.env, uinfo.value, 0, 0, false) {
                return Error.none;
            }
            rhs_ids[u] = uinfo.value;
        }
        matched = true;
    }

    if !matched { return Error.none; }

    // Emit 4-wide (with 4x unrolled 16-element fast path) SIMD loop guarded by
    // bounds, non-wrapping, and strict alias/overlap safety!
    let start_is_zero = g.units[f.unit - 1].node(info.first).tag == core::Tag.constant && g.units[f.unit - 1].node(info.first).a == 0;
    var start_local: u32 = 0;
    var count: u32 = 0;
    if start_is_zero {
        start_local = index;
        count = end_local;
    } else {
        start_local = local32(g, f);
        lget(g, index);
        lset(g, start_local);

        count = local32(g, f);
        lget(g, end_local);
        lget(g, start_local);
        op(g, OP_i32_gt_u);
        let cnt_if = open(g, f, OP_if_);
        lget(g, end_local);
        lget(g, start_local);
        op(g, OP_i32_sub);
        lset(g, count);
        popCheckedArraysAt(f, cnt_if);
        op(g, OP_else_);
        i32Const(g, 0);
        lset(g, count);
        close(g, f);
    }

    let simd_end = local32(g, f);
    lget(g, count);
    i32Const(g, 0xfffffffc);
    op(g, OP_i32_and);
    lset(g, simd_end);

    // Destination bounds and byte extents [dst_ptrs[u] .. dst_byte_ends[u]).
    var dst_ptrs: u32[4] = [0; 4];
    var dst_byte_ends: u32[4] = [0xffffffff; 4];
    for u in 0..dst_count {
        let dst_base, dst_len = ensureCheckedArray(g, f, dst_vals[u]);
        if start_is_zero && dst_offs[u] == 0 {
            lget(g, count);
            lget(g, dst_len);
            op(g, OP_i32_gt_u);
            let dst_guard = open(g, f, OP_if_);
            i32Const(g, 0);
            lset(g, simd_end);
            close(g, f);
            dst_ptrs[u] = dst_base;
        } else {
            var dst_off_local: u32 = 0;
            if dst_offs[u] != 0 {
                let off_loc, oerr = emitInvariantU32(g, f, plan, g.units[f.unit - 1], f.env, dst_offs[u]);
                if oerr != Error.none { return oerr; }
                dst_off_local = off_loc;
            } else {
                dst_off_local = constLocal(g, f, 0);
            }

            var dst_base_idx: u32 = dst_off_local;
            if !start_is_zero {
                dst_base_idx = local32(g, f);
                lget(g, dst_off_local);
                lget(g, start_local);
                op(g, OP_i32_add);
                lset(g, dst_base_idx);
            }

            let dst_end_idx = local32(g, f);
            lget(g, dst_base_idx);
            lget(g, count);
            op(g, OP_i32_add);
            lset(g, dst_end_idx);

            if !start_is_zero {
                lget(g, dst_base_idx);
                lget(g, dst_off_local);
                op(g, OP_i32_ge_u);
            }
            lget(g, dst_end_idx);
            lget(g, dst_base_idx);
            op(g, OP_i32_ge_u);
            if !start_is_zero { op(g, OP_i32_and); }
            lget(g, dst_end_idx);
            lget(g, dst_len);
            op(g, OP_i32_le_u);
            op(g, OP_i32_and);
            op(g, OP_i32_eqz);
            let dst_guard = open(g, f, OP_if_);
            i32Const(g, 0);
            lset(g, simd_end);
            close(g, f);

            let dp = local32(g, f);
            lget(g, dst_base);
            lget(g, dst_base_idx);
            i32Const(g, 2);
            op(g, OP_i32_shl);
            op(g, OP_i32_add);
            lset(g, dp);
            dst_ptrs[u] = dp;
        }
        if dst_count > 1 {
            let de = local32(g, f);
            lget(g, dst_ptrs[u]);
            lget(g, count);
            i32Const(g, 2);
            op(g, OP_i32_shl);
            op(g, OP_i32_add);
            lset(g, de);
            dst_byte_ends[u] = de;
        }
    }
    // Pairwise disjointness across multiple destination arrays (guards against aliased views/owners).
    if dst_count > 1 {
        for u in 0..dst_count {
            for v in (u + 1)..dst_count {
                lget(g, dst_byte_ends[u]); lget(g, dst_ptrs[v]); op(g, OP_i32_le_u);
                lget(g, dst_byte_ends[v]); lget(g, dst_ptrs[u]); op(g, OP_i32_le_u);
                op(g, OP_i32_or);
                op(g, OP_i32_eqz);
                let pd_guard = open(g, f, OP_if_);
                i32Const(g, 0);
                lset(g, simd_end);
                close(g, f);
            }
        }
    }

    // Every source stream must satisfy bounds + non-wrapping + overlap safety.
    for si in 0..plan.streams_len {
        let st = plan.streams[si];
        // Fast path 1 (single-dst): stream is identical to dst (e.g. `c[dst] := c[dst] + ...`)!
        {
            let pm .= g.units[f.unit - 1];
            let st_arr_b = localRef(pm, st.arr_id);
            if dst_count == 1 && st_arr_b != 0 && st_arr_b == dst_bs[0] && st.elem_tag == dst_tags[0] && sameOffsetExpr(pm, st.offset_id, dst_offs[0]) {
                plan.streams[si].ptr_local = dst_ptrs[0];
                continue;
            }
            var dup_ptr: u32 = 0xffffffff;
            for sj in 0..si {
                let prev = plan.streams[sj];
                let prev_arr_b = localRef(pm, prev.arr_id);
                if st_arr_b != 0 && st_arr_b == prev_arr_b && prev.elem_tag == st.elem_tag && sameOffsetExpr(pm, st.offset_id, prev.offset_id) {
                    dup_ptr = prev.ptr_local;
                    break;
                }
            }
            if dup_ptr != 0xffffffff {
                plan.streams[si].ptr_local = dup_ptr;
                continue;
            }
        }
        if dst_byte_ends[0] == 0xffffffff {
            dst_byte_ends[0] = local32(g, f);
            lget(g, dst_ptrs[0]);
            lget(g, count);
            i32Const(g, 2);
            op(g, OP_i32_shl);
            op(g, OP_i32_add);
            lset(g, dst_byte_ends[0]);
        }

        let arr_val, aerr = expr(g, f, st.arr_id);
        if aerr != Error.none { return aerr; }
        let arr_base, arr_len, blerr = containerBaseAndLen(g, f, arr_val, st.node_id);
        if blerr != Error.none { return blerr; }

        var stream_ptr: u32 = 0;
        var stream_byte_end: u32 = 0;
        if start_is_zero && st.offset_id == 0 {
            stream_ptr = arr_base;
            plan.streams[si].ptr_local = stream_ptr;
            stream_byte_end = local32(g, f);
            lget(g, stream_ptr);
            lget(g, count);
            if !isByteSparkTag(st.elem_tag) {
                i32Const(g, 2);
                op(g, OP_i32_shl);
            }
            op(g, OP_i32_add);
            lset(g, stream_byte_end);
            lget(g, count);
            lget(g, arr_len);
            op(g, OP_i32_le_u);
        } else {
            var offset_local: u32 = 0;
            if st.offset_id != 0 {
                let off_loc, oerr = emitInvariantU32(g, f, plan, g.units[f.unit - 1], f.env, st.offset_id);
                if oerr != Error.none { return oerr; }
                offset_local = off_loc;
            } else {
                offset_local = constLocal(g, f, 0);
            }

            var base_idx: u32 = offset_local;
            if !start_is_zero {
                base_idx = local32(g, f);
                lget(g, offset_local);
                lget(g, start_local);
                op(g, OP_i32_add);
                lset(g, base_idx);
            }

            let end_idx = local32(g, f);
            lget(g, base_idx);
            lget(g, count);
            op(g, OP_i32_add);
            lset(g, end_idx);

            stream_ptr = local32(g, f);
            lget(g, arr_base);
            lget(g, base_idx);
            if !isByteSparkTag(st.elem_tag) {
                i32Const(g, 2);
                op(g, OP_i32_shl);
            }
            op(g, OP_i32_add);
            lset(g, stream_ptr);
            plan.streams[si].ptr_local = stream_ptr;

            stream_byte_end = local32(g, f);
            lget(g, stream_ptr);
            lget(g, count);
            if !isByteSparkTag(st.elem_tag) {
                i32Const(g, 2);
                op(g, OP_i32_shl);
            }
            op(g, OP_i32_add);
            lset(g, stream_byte_end);

            // bounds_ok = [base_idx >=_u offset &] (end_idx >=_u base_idx) & (end_idx <=_u arr_len)
            if !start_is_zero {
                lget(g, base_idx);
                lget(g, offset_local);
                op(g, OP_i32_ge_u);
            }
            lget(g, end_idx);
            lget(g, base_idx);
            op(g, OP_i32_ge_u);
            if !start_is_zero { op(g, OP_i32_and); }
            lget(g, end_idx);
            lget(g, arr_len);
            op(g, OP_i32_le_u);
            op(g, OP_i32_and);
        }

        // overlap_ok against every destination array
        for u in 0..dst_count {
            lget(g, stream_byte_end);
            lget(g, dst_ptrs[u]);
            op(g, OP_i32_le_u);
            lget(g, dst_byte_ends[u]);
            lget(g, stream_ptr);
            op(g, OP_i32_le_u);
            op(g, OP_i32_or);
            if dst_count == 1 && !isByteSparkTag(st.elem_tag) {
                lget(g, stream_ptr);
                lget(g, dst_ptrs[0]);
                op(g, OP_i32_eq);
                op(g, OP_i32_or);
            }
            op(g, OP_i32_and);
        }
        op(g, OP_i32_eqz);
        let guard_if = open(g, f, OP_if_);
        i32Const(g, 0);
        lset(g, simd_end);
        close(g, f);
    }

    let k = constLocal(g, f, 0);
    let byte_off = constLocal(g, f, 0);
    plan.index_local = k;
    plan.byte_off_local = byte_off;

    // Pre-splat outer loop-invariant scalar captures and canonical NaN vector once before OP_loop.
    emitHoistPlanScalars(g, f, plan);
    if plan.uses_f32_canon && !f.defer_f32_nan {
        let nl = local(g, f, VT_v128);
        v128Const4(g, 0x7fc00000);
        lset(g, nl);
        plan.nan_vlocal = nl;
    }

    let need_iter_vlocal = plan.iter_value_used;
    var iter_vlocal: u32 = 0;
    var iter_base_v: u32 = 0;
    var v4_local: u32 = 0;
    var v12_local: u32 = 0;
    var v16_local: u32 = 0;
    if need_iter_vlocal {
        iter_vlocal = local(g, f, VT_v128);
        iter_base_v = local(g, f, VT_v128);
        plan.locals[0].vlocal = iter_vlocal;
        if start_is_zero {
            v128ConstWords(g, 0, 1, 2, 3);
        } else {
            lget(g, start_local);
            simdOp(g, SIMD_i32x4_splat);
            v128ConstWords(g, 0, 1, 2, 3);
            simdOp(g, SIMD_i32x4_add);
        }
        lset(g, iter_vlocal);
        v4_local = local(g, f, VT_v128);
        v128Const4(g, 4);
        lset(g, v4_local);
        v12_local = local(g, f, VT_v128);
        v128Const4(g, 12);
        lset(g, v12_local);
        v16_local = local(g, f, VT_v128);
        v128Const4(g, 16);
        lset(g, v16_local);
    }

    // 4x unrolled 16-element SIMD loop (64-byte cache line, ALWAYS descending 48,32,16,0 offsets!)
    if plan.streams_len <= 8 && plan.budget >= 80 {
        let simd16_end = local32(g, f);
        lget(g, simd_end);
        i32Const(g, 0xfffffff0);
        op(g, OP_i32_and);
        lset(g, simd16_end);

        var cur_dsts: u32[4] = [0; 4];
        for u in 0..dst_count { cur_dsts[u] = local32(g, f); }
        var orig_ptrs: u32[8] = [0; 8];
        var cur_ptrs: u32[8] = [0; 8];
        for si in 0..plan.streams_len {
            orig_ptrs[si] = plan.streams[si].ptr_local;
            var reused: u32 = 0xffffffff;
            if dst_count == 1 && orig_ptrs[si] == dst_ptrs[0] && !isByteSparkTag(plan.streams[si].elem_tag) {
                reused = cur_dsts[0];
            } else {
                for sj in 0..si {
                    if orig_ptrs[sj] == orig_ptrs[si] && isByteSparkTag(plan.streams[sj].elem_tag) == isByteSparkTag(plan.streams[si].elem_tag) {
                        reused = cur_ptrs[sj];
                        break;
                    }
                }
            }
            if reused != 0xffffffff { cur_ptrs[si] = reused; } else { cur_ptrs[si] = local32(g, f); }
        }

        let u16_exit = open(g, f, OP_block);
        let u16_top = open(g, f, OP_loop);
        lget(g, k);
        lget(g, simd16_end);
        op(g, OP_i32_ge_u);
        br(g, f, OP_br_if, u16_exit);

        for u in 0..dst_count {
            lget(g, dst_ptrs[u]);
            lget(g, byte_off);
            op(g, OP_i32_add);
            lset(g, cur_dsts[u]);
        }

        for si in 0..plan.streams_len {
            var is_dup = dst_count == 1 && cur_ptrs[si] == cur_dsts[0];
            if !is_dup {
                for sj in 0..si {
                    if cur_ptrs[sj] == cur_ptrs[si] { is_dup = true; break; }
                }
            }
            if !is_dup {
                lget(g, orig_ptrs[si]);
                if isByteSparkTag(plan.streams[si].elem_tag) { lget(g, k); } else { lget(g, byte_off); }
                op(g, OP_i32_add);
                lset(g, cur_ptrs[si]);
            }
            plan.streams[si].ptr_local = cur_ptrs[si];
        }
        plan.index_local = 0xffffffff;
        plan.byte_off_local = 0xffffffff;

        if need_iter_vlocal {
            lget(g, iter_vlocal);
            ltee(g, iter_base_v);
            lget(g, v12_local);
            simdOp(g, SIMD_i32x4_add);
            lset(g, iter_vlocal);
        }

        for ustep in 0..4 {
            let step = 3 - ustep;
            plan.unroll_step = step as u32;
            let m_step .= g.units[f.unit - 1];
            for li in 0..lead_bind_len {
                let lerr = emitVecExpr(g, f, plan, m_step, f.env, lead_bind_exprs[li], false);
                if lerr != Error.none { return lerr; }
                let vl = local(g, f, VT_v128);
                lset(g, vl);
                let lidx = findVecLocal(plan, m_step.unit, lead_bind_ids[li]);
                assert(lidx >= 0);
                plan.locals[lidx].vlocal = vl;
                if lead_bind_tags[li] == wasmty::Tag.u32_ && plan.locals[lidx].invariant {
                    let sloc, serr = emitInvariantU32(g, f, plan, m_step, f.env, lead_bind_exprs[li]);
                    if serr != Error.none { return serr; }
                    plan.locals[lidx].scalar_local = sloc;
                }
            }
            for u in 0..dst_count {
                lget(g, cur_dsts[u]);
                let rhs_err = emitVecExpr(g, f, plan, m_step, f.env, rhs_ids[u], false);
                if rhs_err != Error.none { return rhs_err; }
                simdMemOp(g, SIMD_v128_store, 2, (step as u32) * 16);
            }
            if need_iter_vlocal && ustep < 3 {
                lget(g, iter_vlocal);
                lget(g, v4_local);
                simdOp(g, SIMD_i32x4_sub);
                lset(g, iter_vlocal);
            }
        }

        if need_iter_vlocal {
            lget(g, iter_base_v);
            lget(g, v16_local);
            simdOp(g, SIMD_i32x4_add);
            lset(g, iter_vlocal);
        }

        for si in 0..plan.streams_len { plan.streams[si].ptr_local = orig_ptrs[si]; }
        plan.index_local = k;
        plan.byte_off_local = byte_off;
        plan.unroll_step = 0;

        lget(g, k);
        i32Const(g, 16);
        op(g, OP_i32_add);
        lset(g, k);

        lget(g, byte_off);
        i32Const(g, 64);
        op(g, OP_i32_add);
        lset(g, byte_off);

        br(g, f, OP_br, u16_top);
        close(g, f);
        close(g, f);
    }

    let simd_exit = open(g, f, OP_block);
    let simd_top = open(g, f, OP_loop);
    lget(g, k);
    lget(g, simd_end);
    op(g, OP_i32_ge_u);
    br(g, f, OP_br_if, simd_exit);

    // Emit any leading pure vectorizable scalar bindings.
    let m_emit .= g.units[f.unit - 1];
    for li in 0..lead_bind_len {
        let lerr = emitVecExpr(g, f, plan, m_emit, f.env, lead_bind_exprs[li], false);
        if lerr != Error.none { return lerr; }
        let vl = local(g, f, VT_v128);
        lset(g, vl);
        let lidx = findVecLocal(plan, m_emit.unit, lead_bind_ids[li]);
        assert(lidx >= 0);
        plan.locals[lidx].vlocal = vl;
        if lead_bind_tags[li] == wasmty::Tag.u32_ && plan.locals[lidx].invariant {
            let sloc, serr = emitInvariantU32(g, f, plan, m_emit, f.env, lead_bind_exprs[li]);
            if serr != Error.none { return serr; }
            plan.locals[lidx].scalar_local = sloc;
        }
    }

    // Store address, compute 4-wide RHS vector, v128.store for each destination!
    for u in 0..dst_count {
        lget(g, dst_ptrs[u]);
        lget(g, byte_off);
        op(g, OP_i32_add);

        let rhs_err = emitVecExpr(g, f, plan, m_emit, f.env, rhs_ids[u], false);
        if rhs_err != Error.none { return rhs_err; }

        simdMemOp(g, SIMD_v128_store, 2, 0);
    }

    lget(g, k);
    i32Const(g, 4);
    op(g, OP_i32_add);
    lset(g, k);

    lget(g, byte_off);
    i32Const(g, 16);
    op(g, OP_i32_add);
    lset(g, byte_off);

    if need_iter_vlocal {
        lget(g, iter_vlocal);
        lget(g, v4_local);
        simdOp(g, SIMD_i32x4_add);
        lset(g, iter_vlocal);
    }

    br(g, f, OP_br, simd_top);
    close(g, f);
    close(g, f);

    // Advance caller's loop `index` past the SIMD prefix so scalar tail handles [index .. end).
    lget(g, index);
    lget(g, k);
    op(g, OP_i32_add);
    lset(g, index);

    return Error.none;
}

// 5D: 16-wide Wasm `v128` SIMD reduction for counted `for i in start .. end:` loops:
//   (A) Masked `#[Bool]` reduction:
//         if flags[i]:
//           c0 := c0 (+|^) rhs0
//           [c1 := c1 (+|^) rhs1]
//       where each rhs is `i`, constant `1`, or a loop-invariant `U32`.
//   (B) Unmasked contiguous `#[U32]` reduction:
//         acc := acc (+|^) arr[i]
// Uses descending offsets (12,8,4,0 or 48,32,16,0) for 1 software bounds check per 16 elements,
// eliminates unpredictable prime/mask branches, and advances `index` past the 16-wide prefix.
fn tryEmitVectorReductionLoop(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: Vals,
    carry_in_place: const bool[64]&,
    index: u32,
    end_local: u32,
) -> Error {
    if mayFork(g, f) || info.kind != core::LoopKind.range || info.pattern == 0 || info.body == 0 {
        return Error.none;
    }
    var element_offset: u32 = 0;
    var is_masked = false;
    var is_f32_sum = false;
    var is_u8_sum = false;
    var u8_sum_is_u64 = false;
    var u8_minmax_kind: u8 = 0; // 1 = max_u, 2 = min_u
    var is_u8_eq_count = false;
    var u8_eq_needle_id: u32 = 0;
    var arr_b: u32 = 0;
    var red_count: i64 = 0;
    var red_ci: i64[2] = [0; 2];
    var red_is_xor: bool[2] = [false; 2];
    // kind: 1 = iter index `i`, 2 = const `1`, 3 = other invariant U32 expr
    var red_kind: i64[2] = [0; 2];
    var red_rhs_id: u32[2] = [0; 2];
    var matched = false;

    {
        let m .= g.units[f.unit - 1];
        let pat = m.pattern(info.pattern);
        if pat.tag != core::PatternTag.bind { return Error.none; }
        let iter_b = pat.a;

        let carries = m.loopCarries(loop_id);
        if carries.len == 0 || carries.len > 64 { return Error.none; }
        var red_iter: u32[2] = [0; 2];
        var red_back: u32[2] = [0; 2];
        for carry, ci in carries {
            if carry_in_place[ci] { continue; }
            if red_count >= 2 || carry.backedge == 0 { return Error.none; }
            let iv = g.s.vals[iteration.start + ci];
            let itag = tagOf(g, iv.ty);
            if iv.len != 1 { return Error.none; }
            if itag == wasmty::Tag.f32_ {
                if red_count > 0 || is_f32_sum || u8_sum_is_u64 || u8_minmax_kind != 0 { return Error.none; }
                is_f32_sum = true;
            } else if itag == wasmty::Tag.u64_ {
                if red_count > 0 || is_f32_sum || u8_sum_is_u64 || u8_minmax_kind != 0 { return Error.none; }
                u8_sum_is_u64 = true;
            } else if itag == wasmty::Tag.u8_ {
                if red_count > 0 || is_f32_sum || u8_sum_is_u64 || u8_minmax_kind != 0 { return Error.none; }
                u8_minmax_kind = 3; // pending confirmation of min/max body
            } else if itag == wasmty::Tag.u32_ {
                if is_f32_sum || u8_sum_is_u64 || u8_minmax_kind != 0 { return Error.none; }
            } else {
                return Error.none;
            }
            red_ci[red_count] = ci;
            red_iter[red_count] = carry.iteration;
            red_back[red_count] = carry.backedge;
            red_count += 1;
        }
        if red_count == 0 { return Error.none; }

        var body_node = unwrapSingleBody(m, info.body);
        var elem_alias_b: u32 = 0;
        var elem_alias_arr_b: u32 = 0;
        if body_node == 0 {
            let bn0 = m.node(info.body);
            if (bn0.tag == core::Tag.suite || bn0.tag == core::Tag.block_) && m.children(info.body).len == 2 {
                let ch2 = m.children(info.body);
                let s0 = m.node(ch2[0]);
                if s0.tag == core::Tag.bind && s0.c < 2 {
                    let gok0, aa0, ai0 = matchArrayGet(m, s0.b);
                    if gok0 && localRef(m, ai0) == iter_b {
                        let ab0 = localRef(m, aa0);
                        if ab0 != 0 {
                            elem_alias_b = s0.a;
                            elem_alias_arr_b = ab0;
                            body_node = ch2[1];
                        }
                    }
                }
            }
        }
        if body_node == 0 { return Error.none; }
        let bn = m.node(body_node);

        if u8_minmax_kind == 3 {
            // Variant E: 64-byte/iter SIMD U8 min/max (`if xs[i] > best: best := xs[i]`
            // or `best := if xs[i] > self then xs[i] else self`).
            var cmp_id: u32 = 0;
            var then_val: u32 = 0;
            var else_val: u32 = 0;
            var is_if_stmt_mm = false;
            if bn.tag == core::Tag.if_stmt && bn.c == 0 {
                let tbn = unwrapSingleBody(m, bn.b);
                if tbn == 0 { return Error.none; }
                let tn = m.node(tbn);
                if tn.tag != core::Tag.bind || tn.c >= 2 { return Error.none; }
                let merges = m.branchMerges(body_node);
                if merges.len != 1 || merges[0].result != red_back[0] || merges[0].else_binding != red_iter[0] || merges[0].then_binding != tn.a {
                    return Error.none;
                }
                cmp_id = bn.a;
                then_val = tn.b;
                is_if_stmt_mm = true;
            } else if bn.tag == core::Tag.bind && bn.c < 2 && bn.a == red_back[0] {
                let vn = m.node(bn.b);
                if vn.tag != core::Tag.if_value { return Error.none; }
                cmp_id = vn.a;
                then_val = vn.b;
                else_val = vn.c;
            } else {
                return Error.none;
            }
            let cn = m.node(cmp_id);
            let is_cmp = cn.tag == core::Tag.scalar || (cn.tag == core::Tag.associated && cn.op != core::Op.none);
            if !is_cmp { return Error.none; }
            var found_ab: u32 = 0;
            var cmp_op = cn.op;
            var cmp_elem_left = false;
            let la_gok, la_a, la_i = matchArrayGet(m, cn.a);
            let rb_gok, rb_a, rb_i = matchArrayGet(m, cn.b);
            let left_is_elem = (elem_alias_b != 0 && localRef(m, cn.a) == elem_alias_b) || (la_gok && localRef(m, la_i) == iter_b);
            let right_is_elem = (elem_alias_b != 0 && localRef(m, cn.b) == elem_alias_b) || (rb_gok && localRef(m, rb_i) == iter_b);
            if left_is_elem && localRef(m, cn.b) == red_iter[0] {
                cmp_elem_left = true;
                found_ab = if elem_alias_b != 0 && localRef(m, cn.a) == elem_alias_b { elem_alias_arr_b } else { localRef(m, la_a) };
            } else if right_is_elem && localRef(m, cn.a) == red_iter[0] {
                cmp_elem_left = false;
                found_ab = if elem_alias_b != 0 && localRef(m, cn.b) == elem_alias_b { elem_alias_arr_b } else { localRef(m, rb_a) };
            } else {
                return Error.none;
            }
            if found_ab == 0 { return Error.none; }
            let av, aok = bindGet(g, f, found_ab);
            if !aok { return Error.none; }
            let atag = tagOf(g, av.ty);
            if atag != wasmty::Tag.array && !(atag == wasmty::Tag.view && viewMemKind(g, f, av) == 0) {
                return Error.none;
            }
            if tagOf(g, g.types.node(av.ty).a) != wasmty::Tag.u8_ { return Error.none; }
            // Check then_val/else_val match `elem` / `best`.
            let tv_gok, tv_a, tv_i = matchArrayGet(m, then_val);
            let then_is_elem = (elem_alias_b != 0 && localRef(m, then_val) == elem_alias_b) ||
                (tv_gok && localRef(m, tv_a) == found_ab && localRef(m, tv_i) == iter_b);
            let then_is_best = localRef(m, then_val) == red_iter[0];
            var want_max = false;
            var want_min = false;
            if is_if_stmt_mm {
                if !then_is_elem { return Error.none; }
                if (cmp_elem_left && (cmp_op == core::Op.greater || cmp_op == core::Op.greater_equal)) ||
                   (!cmp_elem_left && (cmp_op == core::Op.less || cmp_op == core::Op.less_equal)) {
                    want_max = true;
                } else if (cmp_elem_left && (cmp_op == core::Op.less || cmp_op == core::Op.less_equal)) ||
                          (!cmp_elem_left && (cmp_op == core::Op.greater || cmp_op == core::Op.greater_equal)) {
                    want_min = true;
                }
            } else {
                let ev_gok, ev_a, ev_i = matchArrayGet(m, else_val);
                let else_is_elem = (elem_alias_b != 0 && localRef(m, else_val) == elem_alias_b) ||
                    (ev_gok && localRef(m, ev_a) == found_ab && localRef(m, ev_i) == iter_b);
                let else_is_best = localRef(m, else_val) == red_iter[0];
                if then_is_elem && else_is_best {
                    if (cmp_elem_left && (cmp_op == core::Op.greater || cmp_op == core::Op.greater_equal)) ||
                       (!cmp_elem_left && (cmp_op == core::Op.less || cmp_op == core::Op.less_equal)) {
                        want_max = true;
                    } else if (cmp_elem_left && (cmp_op == core::Op.less || cmp_op == core::Op.less_equal)) ||
                              (!cmp_elem_left && (cmp_op == core::Op.greater || cmp_op == core::Op.greater_equal)) {
                        want_min = true;
                    }
                } else if then_is_best && else_is_elem {
                    if (cmp_elem_left && (cmp_op == core::Op.less || cmp_op == core::Op.less_equal)) ||
                       (!cmp_elem_left && (cmp_op == core::Op.greater || cmp_op == core::Op.greater_equal)) {
                        want_max = true;
                    } else if (cmp_elem_left && (cmp_op == core::Op.greater || cmp_op == core::Op.greater_equal)) ||
                              (!cmp_elem_left && (cmp_op == core::Op.less || cmp_op == core::Op.less_equal)) {
                        want_min = true;
                    }
                }
            }
            if !want_max && !want_min { return Error.none; }
            u8_minmax_kind = if want_max { 1 } else { 2 };
            arr_b = found_ab;
            matched = true;
        } else if !is_f32_sum && red_count == 1 && bn.tag == core::Tag.if_stmt && bn.c == 0 {
            // Check Variant F first: 64-byte/iter SIMD U8 byte equality count
            // `if xs[i] == needle: count := self + 1` (U32 or U64 accumulator).
            var try_u8_eq = false;
            let cn = m.node(bn.a);
            let is_eq_cmp = (cn.tag == core::Tag.scalar || cn.tag == core::Tag.associated) && cn.op == core::Op.equal;
            if is_eq_cmp {
                let la_gok, la_a, la_i = matchArrayGet(m, cn.a);
                let rb_gok, rb_a, rb_i = matchArrayGet(m, cn.b);
                var eq_arr_b: u32 = 0;
                var needle_n: u32 = 0;
                if elem_alias_b != 0 && localRef(m, cn.a) == elem_alias_b {
                    eq_arr_b = elem_alias_arr_b;
                    needle_n = cn.b;
                } else if elem_alias_b != 0 && localRef(m, cn.b) == elem_alias_b {
                    eq_arr_b = elem_alias_arr_b;
                    needle_n = cn.a;
                } else if la_gok && localRef(m, la_i) == iter_b {
                    eq_arr_b = localRef(m, la_a);
                    needle_n = cn.b;
                } else if rb_gok && localRef(m, rb_i) == iter_b {
                    eq_arr_b = localRef(m, rb_a);
                    needle_n = cn.a;
                }
                if eq_arr_b != 0 && needle_n != 0 {
                    let av, aok = bindGet(g, f, eq_arr_b);
                    let atag = if aok { tagOf(g, av.ty) } else { wasmty::Tag.unit };
                    let is_u8_container = aok &&
                        (atag == wasmty::Tag.array || (atag == wasmty::Tag.view && viewMemKind(g, f, av) == 0)) &&
                        tagOf(g, g.types.node(av.ty).a) == wasmty::Tag.u8_;
                    let nn = m.node(needle_n);
                    let nref = localRef(m, needle_n);
                    var needle_inv = nn.tag == core::Tag.constant;
                    if !needle_inv && nref != 0 && nref != iter_b && nref != elem_alias_b && nref != red_iter[0] {
                        let _, is_cell = withCellType(g, f, nref);
                        if !is_cell { needle_inv = true; }
                    }
                    if is_u8_container && needle_inv {
                        let tbn = unwrapSingleBody(m, bn.b);
                        let merges = m.branchMerges(body_node);
                        if tbn != 0 && merges.len == 1 && merges[0].result == red_back[0] && merges[0].else_binding == red_iter[0] {
                            let tn = m.node(tbn);
                            if tn.tag == core::Tag.bind && tn.c < 2 && tn.a == merges[0].then_binding {
                                let en = m.node(tn.b);
                                let is_add = (en.tag == core::Tag.scalar || en.tag == core::Tag.associated) && en.op == core::Op.add;
                                if is_add {
                                    var rhs: u32 = 0;
                                    if localRef(m, en.a) == red_iter[0] { rhs = en.b; }
                                    else if localRef(m, en.b) == red_iter[0] { rhs = en.a; }
                                    if rhs != 0 && m.node(rhs).tag == core::Tag.constant && m.node(rhs).a == 1 && m.node(rhs).b == 0 {
                                        arr_b = eq_arr_b;
                                        u8_eq_needle_id = needle_n;
                                        is_u8_eq_count = true;
                                        matched = true;
                                        try_u8_eq = true;
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if !try_u8_eq && !u8_sum_is_u64 && elem_alias_b == 0 {
                // Variant A: masked `if flags[i]: ...`
                let gok, fa_n, fi_n = matchArrayGet(m, bn.a);
                if !gok || localRef(m, fi_n) != iter_b { return Error.none; }
                arr_b = localRef(m, fa_n);
                if arr_b == 0 { return Error.none; }
                let av, aok = bindGet(g, f, arr_b);
                if !aok || tagOf(g, av.ty) != wasmty::Tag.array || tagOf(g, g.types.node(av.ty).a) != wasmty::Tag.boolean {
                    return Error.none;
                }
                let tbn = unwrapSingleBody(m, bn.b);
                if tbn == 0 { return Error.none; }
                let tn = m.node(tbn);
                if tn.tag != core::Tag.bind || tn.c >= 2 { return Error.none; }
                let merges = m.branchMerges(body_node);
                if merges.len != 1 || merges[0].result != red_back[0] || merges[0].else_binding != red_iter[0] || merges[0].then_binding != tn.a {
                    return Error.none;
                }
                let en = m.node(tn.b);
                let is_op = en.tag == core::Tag.scalar || (en.tag == core::Tag.associated && en.op != core::Op.none);
                if !is_op || (en.op != core::Op.add && en.op != core::Op.bit_xor) {
                    return Error.none;
                }
                var rhs: u32 = 0;
                if localRef(m, en.a) == red_iter[0] { rhs = en.b; }
                else if localRef(m, en.b) == red_iter[0] { rhs = en.a; }
                else { return Error.none; }
                red_is_xor[0] = en.op == core::Op.bit_xor;
                let rref = localRef(m, rhs);
                let rn = m.node(rhs);
                if rref == iter_b {
                    red_kind[0] = 1;
                } else if rn.tag == core::Tag.constant && rn.a == 1 && !red_is_xor[0] {
                    red_kind[0] = 2;
                    red_rhs_id[0] = rhs;
                } else if rn.tag == core::Tag.constant {
                    red_kind[0] = 3;
                    red_rhs_id[0] = rhs;
                } else if rref != 0 {
                    if rref == red_iter[0] { return Error.none; }
                    let _, is_cell = withCellType(g, f, rref);
                    if is_cell { return Error.none; }
                    red_kind[0] = 3;
                    red_rhs_id[0] = rhs;
                } else {
                    return Error.none;
                }
                is_masked = true;
                matched = true;
            }
        } else if !is_f32_sum && !u8_sum_is_u64 && elem_alias_b == 0 && bn.tag == core::Tag.if_stmt && bn.c == 0 {
            // Variant A (2-accumulator): masked `if flags[i]: ...`
            let gok, fa_n, fi_n = matchArrayGet(m, bn.a);
            if !gok || localRef(m, fi_n) != iter_b { return Error.none; }
            arr_b = localRef(m, fa_n);
            if arr_b == 0 { return Error.none; }
            let av, aok = bindGet(g, f, arr_b);
            if !aok || tagOf(g, av.ty) != wasmty::Tag.array || tagOf(g, g.types.node(av.ty).a) != wasmty::Tag.boolean {
                return Error.none;
            }

            var t_ids: u32[2] = [0; 2];
            var t_exprs: u32[2] = [0; 2];
            var t_len: i64 = 0;
            let tbn = m.node(bn.b);
            if tbn.tag == core::Tag.suite || tbn.tag == core::Tag.block_ {
                let tch = m.children(bn.b);
                if tch.len != red_count { return Error.none; }
                for ti in 0..tch.len {
                    let cn = m.node(tch[ti]);
                    if cn.tag != core::Tag.bind || cn.c >= 2 { return Error.none; }
                    t_ids[ti] = cn.a;
                    t_exprs[ti] = cn.b;
                }
                t_len = tch.len;
            } else if tbn.tag == core::Tag.bind && tbn.c < 2 && red_count == 1 {
                t_ids[0] = tbn.a;
                t_exprs[0] = tbn.b;
                t_len = 1;
            } else {
                return Error.none;
            }

            let merges = m.branchMerges(body_node);
            if merges.len != red_count { return Error.none; }
            var seen_r: bool[2] = [false; 2];
            var seen_t: bool[2] = [false; 2];
            for merge in merges {
                var r_idx: i64 = -1;
                for ri in 0..red_count {
                    if merge.result == red_back[ri] && merge.else_binding == red_iter[ri] { r_idx = ri; break; }
                }
                if r_idx < 0 || seen_r[r_idx] { return Error.none; }
                var t_idx: i64 = -1;
                for ti in 0..t_len {
                    if merge.then_binding == t_ids[ti] { t_idx = ti; break; }
                }
                if t_idx < 0 || seen_t[t_idx] { return Error.none; }
                seen_r[r_idx] = true;
                seen_t[t_idx] = true;

                let en = m.node(t_exprs[t_idx]);
                let is_op = en.tag == core::Tag.scalar || (en.tag == core::Tag.associated && en.op != core::Op.none);
                if !is_op || (en.op != core::Op.add && en.op != core::Op.bit_xor) {
                    return Error.none;
                }
                var rhs: u32 = 0;
                if localRef(m, en.a) == red_iter[r_idx] { rhs = en.b; }
                else if localRef(m, en.b) == red_iter[r_idx] { rhs = en.a; }
                else { return Error.none; }

                red_is_xor[r_idx] = en.op == core::Op.bit_xor;
                let rref = localRef(m, rhs);
                let rn = m.node(rhs);
                if rref == iter_b {
                    red_kind[r_idx] = 1;
                } else if rn.tag == core::Tag.constant && rn.a == 1 && !red_is_xor[r_idx] {
                    red_kind[r_idx] = 2;
                    red_rhs_id[r_idx] = rhs;
                } else if rn.tag == core::Tag.constant {
                    red_kind[r_idx] = 3;
                    red_rhs_id[r_idx] = rhs;
                } else if rref != 0 {
                    for ci2 in 0..red_count { if rref == red_iter[ci2] { return Error.none; } }
                    for updated in t_ids[..t_len] { if rref == updated { return Error.none; } }
                    let _, is_cell = withCellType(g, f, rref);
                    if is_cell { return Error.none; }
                    red_kind[r_idx] = 3;
                    red_rhs_id[r_idx] = rhs;
                } else {
                    return Error.none;
                }
            }
            is_masked = true;
            matched = true;
        } else if bn.tag == core::Tag.bind && bn.c < 2 && red_count == 1 && bn.a == red_back[0] {
            // Variant B: unmasked `acc := acc (+|^) arr[i]` (U32)
            // Variant C (7C-2): unmasked exact left-to-right 8x unrolled `sum := sum + arr[i]` (F32)
            // Variant D: 64-byte SIMD widening `acc := acc + arr[i].to_u64` / `.to_u32` (U8 -> U64/U32)
            let en = m.node(bn.b);
            let is_op = en.tag == core::Tag.scalar || (en.tag == core::Tag.associated && en.op != core::Op.none);
            if is_f32_sum || u8_sum_is_u64 {
                if !is_op || en.op != core::Op.add { return Error.none; }
            } else if !is_op || (en.op != core::Op.add && en.op != core::Op.bit_xor) {
                return Error.none;
            }
            var rhs: u32 = 0;
            if localRef(m, en.a) == red_iter[0] { rhs = en.b; }
            else if localRef(m, en.b) == red_iter[0] { rhs = en.a; }
            else { return Error.none; }
            var get_node = rhs;
            var unwrapped_u8_conv = false;
            if !is_f32_sum && en.op == core::Op.add {
                let rn = m.node(rhs);
                if (rn.tag == core::Tag.scalar || rn.tag == core::Tag.associated) &&
                    rn.op == core::Op.numeric_convert && rn.a != 0 {
                    get_node = rn.a;
                    unwrapped_u8_conv = true;
                } else if rn.tag == core::Tag.project && rn.a != 0 {
                    let sp = m.fieldSpelling(m.projection(rn.b).field);
                    if sp.present && ((u8_sum_is_u64 && sp.value == "to_u64") || (!u8_sum_is_u64 && sp.value == "to_u32")) {
                        get_node = rn.a;
                        unwrapped_u8_conv = true;
                    }
                } else if rn.tag == core::Tag.call {
                    let ci = m.call(rhs);
                    if ci.arguments.len == 1 {
                        let ct = g.resolve(m, ci.target);
                        if g.hasUnit(ct.unit) {
                            let pnode, is_pa = primitiveAlias(g.units[ct.unit - 1], ct.binding);
                            if is_pa && g.units[ct.unit - 1].primitive(pnode).op == core::Op.numeric_convert {
                                get_node = ci.arguments[0];
                                unwrapped_u8_conv = true;
                            }
                        }
                    }
                }
            }
            if u8_sum_is_u64 && !unwrapped_u8_conv { return Error.none; }
            let gok, aa_n, ai_n = matchArrayGet(m, get_node);
            if elem_alias_b != 0 && localRef(m, get_node) == elem_alias_b {
                arr_b = elem_alias_arr_b;
            } else if gok && localRef(m, ai_n) == iter_b {
                arr_b = localRef(m, aa_n);
            } else if gok && !is_f32_sum && !unwrapped_u8_conv {
                let add = m.node(ai_n);
                if !isScalarOrAssocOp(add) || add.op != core::Op.add || localRef(m, add.a) != iter_b {
                    return Error.none;
                }
                let delta, literal = condConstU32(m, add.b);
                if !literal || delta == 0 || delta > 16 { return Error.none; }
                reloc::unpatchableOperand(m.unit, add.b);
                element_offset = delta;
                arr_b = localRef(m, aa_n);
            } else {
                return Error.none;
            }
            if arr_b == 0 { return Error.none; }
            let av, aok = bindGet(g, f, arr_b);
            if !aok { return Error.none; }
            let atag = tagOf(g, av.ty);
            if atag != wasmty::Tag.array && !(atag == wasmty::Tag.view && viewMemKind(g, f, av) == 0) {
                return Error.none;
            }
            let etag = tagOf(g, g.types.node(av.ty).a);
            if is_f32_sum {
                if etag != wasmty::Tag.f32_ { return Error.none; }
            } else if unwrapped_u8_conv {
                if etag != wasmty::Tag.u8_ { return Error.none; }
                is_u8_sum = true;
            } else if etag != wasmty::Tag.u32_ {
                return Error.none;
            }
            red_is_xor[0] = en.op == core::Op.bit_xor;
            is_masked = false;
            matched = true;
        }
    }
    if !matched { return Error.none; }
    if is_masked {
        for ri in 0..red_count {
            if red_kind[ri] == 2 { reloc::unpatchableOperand(g.units[f.unit - 1].unit, red_rhs_id[ri]); }
        }
    }

    let av, _ = bindGet(g, f, arr_b);
    let is_view_src = tagOf(g, av.ty) == wasmty::Tag.view;
    if !is_view_src {
        let ada = findDirectArrayBySlot(f, w(g, av, 0));
        if ada >= 0 && isDirectNonAos(f.direct_arrays[ada]) { return Error.none; }
    }
    var arr_base: u32 = 0;
    var arr_len: u32 = 0;
    var need_nonzero_base = false;
    if is_view_src {
        let vslot = w(g, av, 0);
        let vgen = w(g, av, 1);
        let vstart = w(g, av, 2);
        let vlen = w(g, av, 3);
        let elem_stride: u32 = if is_u8_sum || u8_minmax_kind != 0 || is_u8_eq_count || is_masked { 1 } else { 4 };
        let cv = findCheckedView(f, vslot, vgen, vstart, vlen);
        if cv >= 0 {
            arr_base = f.checked_views[cv].base;
        } else {
            arr_base = tryHoistViewBase(g, f, vslot, vgen, vstart, vlen, elem_stride, false);
            need_nonzero_base = true;
        }
        arr_len = vlen;
    } else {
        arr_base, arr_len = ensureCheckedArray(g, f, av);
    }

    var needle_vloc: u32 = 0;
    if is_u8_eq_count {
        let nv, nerr = expr(g, f, u8_eq_needle_id);
        if nerr != Error.none { return nerr; }
        needle_vloc = local(g, f, VT_v128);
        lget(g, w(g, nv, 0));
        simdOp(g, SIMD_i8x16_splat);
        lset(g, needle_vloc);
    }

    var rhs_vlocs: u32[2] = [0; 2];
    if is_masked {
        for ri in 0..red_count {
            if red_kind[ri] == 3 {
                let rv, rerr = expr(g, f, red_rhs_id[ri]);
                if rerr != Error.none { return rerr; }
                let vl = local(g, f, VT_v128);
                lget(g, w(g, rv, 0));
                simdOp(g, SIMD_i32x4_splat);
                lset(g, vl);
                rhs_vlocs[ri] = vl;
            }
        }
    }

    let simd_n = local32(g, f);
    lget(g, end_local);
    lget(g, index);
    op(g, OP_i32_gt_u);
    let cnt_if = open(g, f, OP_if_);
    lget(g, end_local);
    lget(g, index);
    op(g, OP_i32_sub);
    if is_f32_sum { i32Const(g, 0xfffffff8); }
    else if is_u8_sum || u8_minmax_kind != 0 || is_u8_eq_count { i32Const(g, 0xffffffc0); }
    else { i32Const(g, 0xfffffff0); }
    op(g, OP_i32_and);
    lset(g, simd_n);
    popCheckedArraysAt(f, cnt_if);
    op(g, OP_else_);
    i32Const(g, 0);
    lset(g, simd_n);
    close(g, f);

    // Widen before adding the offset. If the range could wrap or trap,
    // execute the original scalar loop from its original starting index.
    lget(g, simd_n);
    i32Const(g, 0);
    op(g, OP_i32_gt_u);
    lget(g, end_local);
    if element_offset != 0 {
        op(g, wasm::OP_i64_extend_i32_u);
        i64Const(g, element_offset as i64);
        op(g, OP_i64_add);
        lget(g, arr_len);
        op(g, wasm::OP_i64_extend_i32_u);
        op(g, wasm::OP_i64_le_u);
    } else {
        lget(g, arr_len);
        op(g, OP_i32_le_u);
    }
    op(g, OP_i32_and);
    if need_nonzero_base {
        lget(g, arr_base);
        i32Const(g, 0);
        op(g, OP_i32_ne);
        op(g, OP_i32_and);
    }
    let guard_if = open(g, f, OP_if_);

    if is_f32_sum {
        // Variant C (7C-2): 8x unrolled descending-offset exact left-to-right IEEE-754 F32 sum.
        let ptr = local32(g, f);
        lget(g, arr_base);
        lget(g, index);
        i32Const(g, 2);
        op(g, OP_i32_shl);
        op(g, OP_i32_add);
        lset(g, ptr);

        let rem = local32(g, f);
        lget(g, simd_n);
        lset(g, rem);

        let cloc = w(g, g.s.vals[iteration.start + red_ci[0]], 0);
        var fl: u32[8] = [0; 8];
        for fi in 0..8 { fl[fi] = local(g, f, VT_f32); }

        let r_exit = open(g, f, OP_block);
        let r_top = open(g, f, OP_loop);
        lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, r_exit);

        // Descending f32.load 28,24,20,16,12,8,4,0 => 1 wtime bounds check per 8 floats!
        for k in 0..8 {
            let slot = 7 - k;
            lget(g, ptr);
            memOp(g, OP_f32_load, 2, (slot as u32) * 4);
            lset(g, fl[slot]);
        }
        lget(g, cloc);
        for slot in 0..8 {
            lget(g, fl[slot]);
            op(g, OP_f32_add);
        }
        lset(g, cloc);

        lget(g, ptr); i32Const(g, 32); op(g, OP_i32_add); lset(g, ptr);
        lget(g, rem); i32Const(g, 8); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, r_top);
        close(g, f);
        close(g, f);

        if !f.defer_f32_nan {
            lget(g, cloc);
            canonicalizeF32Stack(g, f);
            lset(g, cloc);
        }
    } else if is_masked {
        let ptr = local32(g, f);
        lget(g, arr_base);
        lget(g, index);
        op(g, OP_i32_add);
        lset(g, ptr);

        let rem = local32(g, f);
        lget(g, simd_n);
        lset(g, rem);

        var need_idx = false;
        var need_mask = false;
        var vaccs: u32[2] = [0; 2];
        for ri in 0..red_count {
            vaccs[ri] = local(g, f, VT_v128);
            v128Const4(g, 0);
            lset(g, vaccs[ri]);
            if red_kind[ri] == 1 { need_idx = true; need_mask = true; }
            else if red_kind[ri] == 3 { need_mask = true; }
        }

        var v_idx: u32[4] = [0; 4];
        var v16: u32 = 0;
        if need_idx {
            let v_start = local(g, f, VT_v128);
            lget(g, index);
            simdOp(g, SIMD_i32x4_splat);
            lset(g, v_start);
            for s in 0..4 {
                let base_w = (s as u32) * 4;
                v_idx[s] = local(g, f, VT_v128);
                lget(g, v_start);
                v128ConstWords(g, base_w, base_w + 1, base_w + 2, base_w + 3);
                simdOp(g, SIMD_i32x4_add);
                lset(g, v_idx[s]);
            }
            v16 = local(g, f, VT_v128);
            v128Const4(g, 16);
            lset(g, v16);
        }
        let w01 = local(g, f, VT_v128);
        var vmask: u32 = 0;
        if need_mask { vmask = local(g, f, VT_v128); }

        let r_exit = open(g, f, OP_block);
        let r_top = open(g, f, OP_loop);
        lget(g, rem);
        op(g, OP_i32_eqz);
        br(g, f, OP_br_if, r_exit);

        // Descending offsets 12, 8, 4, 0 => 1 software bounds check per 16 Bool elements!
        for ustep in 0..4 {
            let step = 3 - ustep;
            lget(g, ptr);
            simdMemOp(g, SIMD_v128_load32_zero, 0, (step as u32) * 4);
            simdOp(g, SIMD_i16x8_extend_low_i8x16_u);
            simdOp(g, SIMD_i32x4_extend_low_i16x8_u);
            lset(g, w01);
            if need_mask {
                lget(g, w01);
                simdOp(g, SIMD_i32x4_neg);
                lset(g, vmask);
            }
            for ri in 0..red_count {
                var vop = SIMD_i32x4_add;
                if red_is_xor[ri] { vop = SIMD_v128_xor; }
                lget(g, vaccs[ri]);
                if red_kind[ri] == 2 {
                    lget(g, w01);
                } else if red_kind[ri] == 1 {
                    lget(g, v_idx[step]);
                    lget(g, vmask);
                    simdOp(g, SIMD_v128_and);
                } else {
                    lget(g, rhs_vlocs[ri]);
                    lget(g, vmask);
                    simdOp(g, SIMD_v128_and);
                }
                simdOp(g, vop);
                lset(g, vaccs[ri]);
            }
        }

        if need_idx {
            for s in 0..4 {
                lget(g, v_idx[s]);
                lget(g, v16);
                simdOp(g, SIMD_i32x4_add);
                lset(g, v_idx[s]);
            }
        }
        lget(g, ptr); i32Const(g, 16); op(g, OP_i32_add); lset(g, ptr);
        lget(g, rem); i32Const(g, 16); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, r_top);
        close(g, f);
        close(g, f);

        for ri in 0..red_count {
            let cloc = w(g, g.s.vals[iteration.start + red_ci[ri]], 0);
            var sop = OP_i32_add;
            if red_is_xor[ri] { sop = OP_i32_xor; }
            lget(g, cloc);
            for lane in 0..4 {
                lget(g, vaccs[ri]);
                simdLaneOp(g, SIMD_i32x4_extract_lane, lane as u8);
                op(g, sop);
            }
            lset(g, cloc);
        }
    } else if is_u8_sum {
        // Variant D: 64-byte/iter SIMD widening U8 byte sum (exact wrapping U64 or U32).
        // Each 16-byte load uses i16x8.extadd_pairwise_i8x16_u (max 510/lane, fits signed i16)
        // followed by i32x4.extadd_pairwise_i16x8_s (1 pmaddwd -> 4x exact unsigned sums of 4 bytes).
        let ptr = local32(g, f);
        lget(g, arr_base);
        lget(g, index);
        op(g, OP_i32_add);
        lset(g, ptr);

        let rem = local32(g, f);
        lget(g, simd_n);
        lset(g, rem);

        let vacc = local(g, f, VT_v128);
        v128Const4(g, 0);
        lset(g, vacc);
        let vsum32 = local(g, f, VT_v128);

        let r_exit = open(g, f, OP_block);
        let r_top = open(g, f, OP_loop);
        lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, r_exit);

        // Descending offsets 48, 32, 16, 0 => 1 software bounds check per 64 bytes!
        lget(g, ptr); simdMemOp(g, SIMD_v128_load, 0, 48);
        simdOp(g, SIMD_i16x8_extadd_pairwise_i8x16_u);
        simdOp(g, SIMD_i32x4_extadd_pairwise_i16x8_s);

        lget(g, ptr); simdMemOp(g, SIMD_v128_load, 0, 32);
        simdOp(g, SIMD_i16x8_extadd_pairwise_i8x16_u);
        simdOp(g, SIMD_i32x4_extadd_pairwise_i16x8_s);
        simdOp(g, SIMD_i32x4_add);

        lget(g, ptr); simdMemOp(g, SIMD_v128_load, 0, 16);
        simdOp(g, SIMD_i16x8_extadd_pairwise_i8x16_u);
        simdOp(g, SIMD_i32x4_extadd_pairwise_i16x8_s);
        simdOp(g, SIMD_i32x4_add);

        lget(g, ptr); simdMemOp(g, SIMD_v128_load, 0, 0);
        simdOp(g, SIMD_i16x8_extadd_pairwise_i8x16_u);
        simdOp(g, SIMD_i32x4_extadd_pairwise_i16x8_s);
        simdOp(g, SIMD_i32x4_add);

        if u8_sum_is_u64 {
            lset(g, vsum32);
            lget(g, vacc);
            lget(g, vsum32); simdOp(g, SIMD_i64x2_extend_low_i32x4_u);
            simdOp(g, SIMD_i64x2_add);
            lget(g, vsum32); simdOp(g, SIMD_i64x2_extend_high_i32x4_u);
            simdOp(g, SIMD_i64x2_add);
            lset(g, vacc);
        } else {
            lget(g, vacc);
            simdOp(g, SIMD_i32x4_add);
            lset(g, vacc);
        }

        lget(g, ptr); i32Const(g, 64); op(g, OP_i32_add); lset(g, ptr);
        lget(g, rem); i32Const(g, 64); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, r_top);
        close(g, f);
        close(g, f);

        let cloc = w(g, g.s.vals[iteration.start + red_ci[0]], 0);
        lget(g, cloc);
        if u8_sum_is_u64 {
            lget(g, vacc); simdLaneOp(g, SIMD_i64x2_extract_lane, 0); op(g, OP_i64_add);
            lget(g, vacc); simdLaneOp(g, SIMD_i64x2_extract_lane, 1); op(g, OP_i64_add);
        } else {
            for lane in 0..4 {
                lget(g, vacc);
                simdLaneOp(g, SIMD_i32x4_extract_lane, lane as u8);
                op(g, OP_i32_add);
            }
        }
        lset(g, cloc);
    } else if u8_minmax_kind != 0 {
        // Variant E: 64-byte/iter SIMD U8 min/max reduction.
        let ptr = local32(g, f);
        lget(g, arr_base);
        lget(g, index);
        op(g, OP_i32_add);
        lset(g, ptr);

        let rem = local32(g, f);
        lget(g, simd_n);
        lset(g, rem);

        let cloc = w(g, g.s.vals[iteration.start + red_ci[0]], 0);
        let vop = if u8_minmax_kind == 1 { SIMD_i8x16_max_u } else { SIMD_i8x16_min_u };
        let vacc0 = local(g, f, VT_v128);
        let vacc1 = local(g, f, VT_v128);
        lget(g, cloc); simdOp(g, SIMD_i8x16_splat); lset(g, vacc0);
        lget(g, vacc0); lset(g, vacc1);

        let r_exit = open(g, f, OP_block);
        let r_top = open(g, f, OP_loop);
        lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, r_exit);

        // Descending offsets 48, 32, 16, 0 => 1 software bounds check per 64 bytes.
        lget(g, vacc0); lget(g, ptr); simdMemOp(g, SIMD_v128_load, 0, 48); simdOp(g, vop);
        lget(g, ptr); simdMemOp(g, SIMD_v128_load, 0, 16); simdOp(g, vop); lset(g, vacc0);
        lget(g, vacc1); lget(g, ptr); simdMemOp(g, SIMD_v128_load, 0, 32); simdOp(g, vop);
        lget(g, ptr); simdMemOp(g, SIMD_v128_load, 0, 0); simdOp(g, vop); lset(g, vacc1);

        lget(g, ptr); i32Const(g, 64); op(g, OP_i32_add); lset(g, ptr);
        lget(g, rem); i32Const(g, 64); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, r_top);
        close(g, f);
        close(g, f);

        // Horizontal 16-lane fold (16 -> 8 -> 4 -> 2 -> 1).
        let vt = local(g, f, VT_v128);
        lget(g, vacc0); lget(g, vacc1); simdOp(g, vop); lset(g, vt);
        // Fold 8..15 into 0..7
        lget(g, vt); lget(g, vt); lget(g, vt);
        simdOp(g, SIMD_i8x16_shuffle);
        for l in 0..16 { op(g, ((l + 8) & 15) as u8); }
        simdOp(g, vop); lset(g, vt);
        // Fold 4..7 into 0..3
        lget(g, vt); lget(g, vt); lget(g, vt);
        simdOp(g, SIMD_i8x16_shuffle);
        for l in 0..16 { op(g, ((l + 4) & 7) as u8); }
        simdOp(g, vop); lset(g, vt);
        // Fold 2..3 into 0..1
        lget(g, vt); lget(g, vt); lget(g, vt);
        simdOp(g, SIMD_i8x16_shuffle);
        for l in 0..16 { op(g, ((l + 2) & 3) as u8); }
        simdOp(g, vop); lset(g, vt);
        // Fold 1 into 0
        lget(g, vt); lget(g, vt); lget(g, vt);
        simdOp(g, SIMD_i8x16_shuffle);
        for l in 0..16 { op(g, ((l + 1) & 1) as u8); }
        simdOp(g, vop);
        simdLaneOp(g, SIMD_i32x4_extract_lane, 0);
        i32Const(g, 255);
        op(g, OP_i32_and);
        lset(g, cloc);
    } else if is_u8_eq_count {
        // Variant F: 64-byte/iter SIMD U8 byte equality count (`i8x16.eq` + `bitmask` + `popcnt`).
        let ptr = local32(g, f);
        lget(g, arr_base);
        lget(g, index);
        op(g, OP_i32_add);
        lset(g, ptr);

        let rem = local32(g, f);
        lget(g, simd_n);
        lset(g, rem);

        let acc32 = local32(g, f);
        i32Const(g, 0);
        lset(g, acc32);

        let r_exit = open(g, f, OP_block);
        let r_top = open(g, f, OP_loop);
        lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, r_exit);

        lget(g, acc32);
        lget(g, ptr); simdMemOp(g, SIMD_v128_load, 0, 48); lget(g, needle_vloc); simdOp(g, SIMD_i8x16_eq); simdOp(g, SIMD_i8x16_bitmask); op(g, OP_i32_popcnt); op(g, OP_i32_add);
        lget(g, ptr); simdMemOp(g, SIMD_v128_load, 0, 32); lget(g, needle_vloc); simdOp(g, SIMD_i8x16_eq); simdOp(g, SIMD_i8x16_bitmask); op(g, OP_i32_popcnt); op(g, OP_i32_add);
        lget(g, ptr); simdMemOp(g, SIMD_v128_load, 0, 16); lget(g, needle_vloc); simdOp(g, SIMD_i8x16_eq); simdOp(g, SIMD_i8x16_bitmask); op(g, OP_i32_popcnt); op(g, OP_i32_add);
        lget(g, ptr); simdMemOp(g, SIMD_v128_load, 0, 0); lget(g, needle_vloc); simdOp(g, SIMD_i8x16_eq); simdOp(g, SIMD_i8x16_bitmask); op(g, OP_i32_popcnt); op(g, OP_i32_add);
        lset(g, acc32);

        lget(g, ptr); i32Const(g, 64); op(g, OP_i32_add); lset(g, ptr);
        lget(g, rem); i32Const(g, 64); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, r_top);
        close(g, f);
        close(g, f);

        let cloc = w(g, g.s.vals[iteration.start + red_ci[0]], 0);
        lget(g, cloc);
        if u8_sum_is_u64 {
            lget(g, acc32);
            op(g, OP_i64_extend_i32_u);
            op(g, OP_i64_add);
        } else {
            lget(g, acc32);
            op(g, OP_i32_add);
        }
        lset(g, cloc);
    } else {
        // Variant B: unmasked 16-wide #[U32] reduction
        let ptr = local32(g, f);
        lget(g, arr_base);
        lget(g, index);
        if element_offset != 0 {
            i32Const(g, element_offset);
            op(g, OP_i32_add);
        }
        i32Const(g, 2);
        op(g, OP_i32_shl);
        op(g, OP_i32_add);
        lset(g, ptr);

        let rem = local32(g, f);
        lget(g, simd_n);
        lset(g, rem);

        let vacc0 = local(g, f, VT_v128); v128Const4(g, 0); lset(g, vacc0);
        let vacc1 = local(g, f, VT_v128); v128Const4(g, 0); lset(g, vacc1);
        var vop = SIMD_i32x4_add;
        var sop = OP_i32_add;
        if red_is_xor[0] { vop = SIMD_v128_xor; sop = OP_i32_xor; }

        let r_exit = open(g, f, OP_block);
        let r_top = open(g, f, OP_loop);
        lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, r_exit);

        lget(g, vacc0); lget(g, ptr); simdMemOp(g, SIMD_v128_load, 2, 48); simdOp(g, vop);
        lget(g, ptr); simdMemOp(g, SIMD_v128_load, 2, 16); simdOp(g, vop); lset(g, vacc0);
        lget(g, vacc1); lget(g, ptr); simdMemOp(g, SIMD_v128_load, 2, 32); simdOp(g, vop);
        lget(g, ptr); simdMemOp(g, SIMD_v128_load, 2, 0); simdOp(g, vop); lset(g, vacc1);

        lget(g, ptr); i32Const(g, 64); op(g, OP_i32_add); lset(g, ptr);
        lget(g, rem); i32Const(g, 16); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, r_top);
        close(g, f);
        close(g, f);

        let vtot = local(g, f, VT_v128);
        lget(g, vacc0); lget(g, vacc1); simdOp(g, vop); lset(g, vtot);
        let cloc = w(g, g.s.vals[iteration.start + red_ci[0]], 0);
        lget(g, cloc);
        for lane in 0..4 {
            lget(g, vtot);
            simdLaneOp(g, SIMD_i32x4_extract_lane, lane as u8);
            op(g, sop);
        }
        lset(g, cloc);
    }

    lget(g, index);
    lget(g, simd_n);
    op(g, OP_i32_add);
    lset(g, index);

    popCheckedArraysAt(f, guard_if);
    close(g, f);
    f.checked_elems_len = 0;
    return Error.none;
}

// Helper: unwraps `Tag.return_` and single-child `block_`/`suite` containers down to the inner statement list.
fn unwrapStreamBody(m: const Module&, id: u32) -> u32 {
    var cur = id;
    for _ in 0..8 {
        if cur == 0 { return 0; }
        let n = m.node(cur);
        if n.tag == core::Tag.return_ {
            cur = n.a;
            continue;
        }
        if (n.tag == core::Tag.suite || n.tag == core::Tag.block_) && m.children(cur).len == 1 {
            let only = m.children(cur)[0];
            let on = m.node(only);
            if on.tag == core::Tag.suite || on.tag == core::Tag.block_ || on.tag == core::Tag.return_ {
                cur = only;
                continue;
            }
        }
        return cur;
    }
    return cur;
}

// Helper: peels a `Tag.return_` / single-element `suite`/`block_` down to a `Tag.closure`
// (or expression) inside module `m`.
fn peelStreamExpr(m: const Module&, id: u32) -> u32 {
    var cur = id;
    for _ in 0..8 {
        if cur == 0 { return 0; }
        let n = m.node(cur);
        if n.tag == core::Tag.return_ && n.c == 0 { cur = n.a; continue; }
        if (n.tag == core::Tag.suite || n.tag == core::Tag.block_) && n.c == 0 && m.children(cur).len == 1 {
            cur = m.children(cur)[0];
            continue;
        }
        return cur;
    }
    return cur;
}

// Helper: matches a 2-argument curried call `apply(apply(fn_ref, a0), a1)` or `call(fn_ref, [a0, a1])`,
// returning `(ok, fn_binding, a0, a1)`.
fn matchCurriedApply2(m: const Module&, id: u32) -> bool, u32, u32, u32 {
    if id == 0 { return false, 0, 0, 0; }
    let n = m.node(id);
    if n.tag == core::Tag.apply {
        let inner = m.node(n.a);
        if inner.tag == core::Tag.apply {
            let fb = localRef(m, inner.a);
            if fb != 0 { return true, fb, inner.b, n.b; }
        }
    }
    return false, 0, 0, 0;
}

fn emitArrayScan16Reduce(
    g: Generator&,
    f: Fn&,
    st_loc: u32,
    acc_loc: u32,
    index: u32,
    end_local: u32,
    arr_base: u32,
    mem: u32,
    scan_is_xor: bool,
    is_xor: bool,
) {
    let simd_n = local32(g, f);
    lget(g, end_local); i32Const(g, 0xfffffff0); op(g, OP_i32_and); lset(g, simd_n);
    lget(g, simd_n); i32Const(g, 0); op(g, OP_i32_gt_u);
    let guard_if = open(g, f, OP_if_);
    let ptr = local32(g, f); lget(g, arr_base); lset(g, ptr);
    let rem = local32(g, f); lget(g, simd_n); lset(g, rem);
    var vlocs: u32[13] = [0; 13];
    for k in 0..13 { vlocs[k] = local(g, f, VT_v128); }
    let vacc0 = vlocs[0]; let vacc1 = vlocs[1]; let vcur = vlocs[2]; let vR = vlocs[3]; let vzero = vlocs[4];
    let svop = if scan_is_xor { SIMD_v128_xor } else { SIMD_i32x4_add };
    let vop = if is_xor { SIMD_v128_xor } else { SIMD_i32x4_add };
    let sop = if is_xor { OP_i32_xor } else { OP_i32_add };
    v128Const4(g, 0); lset(g, vacc0);
    v128Const4(g, 0); lset(g, vacc1);
    v128Const4(g, 0); lset(g, vzero);
    lget(g, st_loc); simdOp(g, SIMD_i32x4_splat); lset(g, vR);
    let r_exit = open(g, f, OP_block);
    let r_top = open(g, f, OP_loop);
    lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, r_exit);
    for ustep in 0..4 {
        let slot = 3 - ustep;
        lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 2, (slot as u32) * 16, mem); lset(g, vcur);
        lget(g, vcur); lget(g, vzero); lget(g, vcur); emitI32x4Shuffle(g, 0, 4, 5, 6); simdOp(g, svop); lset(g, vcur);
        lget(g, vcur); lget(g, vzero); lget(g, vcur); emitI32x4Shuffle(g, 0, 1, 4, 5); simdOp(g, svop); lset(g, vcur);
        lget(g, vcur); lset(g, vlocs[5 + slot]);
        lget(g, vcur); lget(g, vcur); emitI32x4Shuffle(g, 3, 3, 3, 3); lset(g, vlocs[9 + slot]);
    }
    lget(g, vlocs[9]); lset(g, vcur);
    for k in 1..4 {
        lget(g, vlocs[5 + k]); lget(g, vcur); simdOp(g, svop); lset(g, vlocs[5 + k]);
        lget(g, vcur); lget(g, vlocs[9 + k]); simdOp(g, svop); lset(g, vcur);
    }
    for k in 0..4 {
        let target_acc = if (k & 1) == 0 { vacc0 } else { vacc1 };
        lget(g, target_acc); lget(g, vlocs[5 + k]); lget(g, vR); simdOp(g, svop); simdOp(g, vop); lset(g, target_acc);
    }
    lget(g, vR); lget(g, vcur); simdOp(g, svop); lset(g, vR);
    lget(g, ptr); i32Const(g, 64); op(g, OP_i32_add); lset(g, ptr);
    lget(g, rem); i32Const(g, 16); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, r_top);
    close(g, f); close(g, f);
    lget(g, vR); simdLaneOp(g, SIMD_i32x4_extract_lane, 0); lset(g, st_loc);
    lget(g, vacc0); lget(g, vacc1); simdOp(g, vop); lset(g, vcur);
    lget(g, acc_loc);
    for lane in 0..4 { lget(g, vcur); simdLaneOp(g, SIMD_i32x4_extract_lane, lane as u8); op(g, sop); }
    lset(g, acc_loc);
    lget(g, simd_n); lset(g, index);
    popCheckedArraysAt(f, guard_if);
    close(g, f);
    f.checked_elems_len = 0;
}

// An optional first map consumes a pair from zip. Remaining maps and the
// reducer's expression consume one U32. The accumulator is never a stage input.
struct StreamStage {
    unit: u32 = 0,
    param: u32 = 0,
    second: u32 = 0,
    expr: u32 = 0,
    env: Env = Env {},
}
struct StreamReduction {
    divisor: u32 = 0,
    stages: StreamStage[5] = [StreamStage {}; 5],
    count: i64 = 0,
    is_xor: bool = false,
}

// A push stream carries Step acc. Only optimize adapters whose structure
// proves that every visited element continues, including rejected elements.
// Every nested producer wraps the running step in another Step. Each
// wrapper adds one Boolean before the single U32 accumulator.
fn nestedSteps(g: Generator&, value: Val) -> u32 {
    if value.len < 3 || value.len > stream_pipeline_limit { return 0; }
    var ty = value.ty;
    for _ in 1..value.len {
        ty = g.types.stepPayload(ty);
        if ty == 0 { return 0; }
    }
    if ty != wasmty::u32_ { return 0; }
    return value.len - 2;
}

fn stepAccumulator(g: Generator&, value: Val) -> Ty {
    if value.len != 2 && value.len != 3 { return 0; }
    let acc = g.types.stepPayload(value.ty);
    if acc == 0 { return 0; }
    if value.len == 2 && acc == wasmty::u32_ { return acc; }
    if value.len == 3 && tagOf(g, acc) == wasmty::Tag.tuple {
        let pair = g.types.tupleItems(acc);
        if pair.len == 2 && pair[0] == wasmty::u32_ && pair[1] == wasmty::u32_ { return acc; }
    }
    return 0;
}

fn streamField(m: const Module&, id: u32, binding: u32, name: const u8[:]) -> bool {
    if id == 0 { return false; }
    let n = m.node(id);
    if n.tag != core::Tag.project || localRef(m, n.a) != binding { return false; }
    let field = m.fieldSpelling(m.projection(n.b).field);
    return field.present && field.value == name;
}

fn streamStepFields(g: Generator&, unit: const Module&, root: u32) -> u32, u32 {
    if root == 0 || unit.node(root).tag != core::Tag.construct { return 0, 0; }
    // A user-defined Step-shaped record may check its payload on every
    // construction. Neither a folded sum nor a vector may skip that trap.
    let ctor = unit.constructor(unit.node(root).a);
    if hasConstructorInvariants(g, unit, unit.typeOf(root), ctor.tag) { return 0, 0; }
    let rec = unit.node(root).b;
    if rec == 0 || unit.node(rec).tag != core::Tag.record || unit.children(rec).len != 2 { return 0, 0; }
    let fields = unit.children(rec);
    var more: u32 = 0;
    var value: u32 = 0;
    for field, i in fields {
        let dest = unit.recordDestinations(rec)[i];
        let name = unit.fieldSpelling(unit.types.recordField(unit.types.node(unit.typeOf(rec)), dest).name);
        if name.present && name.value == "more" { more = field; }
        if name.present && name.value == "value" { value = field; }
    }
    if more == 0 || value == 0 { return 0, 0; }
    return more, value;
}

enum StreamAdapter { forward, keep, stop }

// Match the pure constructors used by continue_with, keep_state and stop_with.
// Follow and record the actual definitions so a changed helper cannot leave
// a stale vector loop in an incremental build.
fn streamAdapter(g: Generator&, m: const Module&, id: u32, kind: StreamAdapter) -> u32, u32 {
    let keep = kind == StreamAdapter.keep;
    if id == 0 || m.node(id).tag != core::Tag.call { return 0, 0; }
    let call = m.call(id);
    if call.arguments.len != (if keep { 2 } else { 1 }) { return 0, 0; }
    let target = recordAliasChain(g, g.resolve(m, call.target));
    if !g.hasUnit(target.unit) || target.binding == 0 { return 0, 0; }
    let unit .= g.units[target.unit - 1];
    let body .= unit.body(target.binding);
    if !body || !body.is_function || body.runtime { return 0, 0; }
    let params = unit.bodyParameters(body);
    if params.len != call.arguments.len { return 0, 0; }
    let more, value = streamStepFields(g, unit, peelStreamExpr(unit, body.root));
    if more == 0 || value == 0 { return 0, 0; }
    if keep {
        if !streamField(unit, more, params[1].binding, "more") || unit.node(value).tag != core::Tag.product { return 0, 0; }
        let pair = unit.children(value);
        if pair.len != 2 || localRef(unit, pair[0]) != params[0].binding ||
            !streamField(unit, pair[1], params[1].binding, "value") { return 0, 0; }
    } else {
        // Zero also denotes a non-reference. A discarded argument cannot
        // prove that the helper forwards its input.
        if params[0].binding == 0 || localRef(unit, value) != params[0].binding ||
            !isConstIntVal(unit, more, if kind == StreamAdapter.stop { 0 } else { 1 }) { return 0, 0; }
    }
    g.recordInlined(target.unit, target.binding);
    return call.arguments[0], if keep { call.arguments[1] } else { 0 };
}

// Match next = step state.value x, state = next and the cancellation
// guard. Array.drive_steps and View.drive_steps test next before rebinding.
fn streamAdvance(m: const Module&, stmts: const u32[:], back: u32, allow_early_guard: bool) -> u32, u32, u32 {
    if stmts.len != 3 { return 0, 0, 0; }
    let invoke = m.node(stmts[0]);
    let early = allow_early_guard && m.node(stmts[1]).tag == core::Tag.if_stmt;
    let update = m.node(if early { stmts[2] } else { stmts[1] });
    let guard_node = m.node(if early { stmts[1] } else { stmts[2] });
    if invoke.tag != core::Tag.bind || invoke.c >= 2 || update.tag != core::Tag.bind ||
        update.c >= 2 || update.a == 0 || (back != 0 && update.a != back) || localRef(m, update.b) != invoke.a ||
        guard_node.tag != core::Tag.if_stmt || guard_node.c != 0 { return 0, 0, 0; }
    let test = m.node(guard_node.a);
    let checked = if early { invoke.a } else { update.a };
    if test.tag != core::Tag.scalar || test.op != core::Op.not_ ||
        !streamField(m, test.a, checked, "more") { return 0, 0, 0; }
    return invoke.b, unwrapSingleBody(m, guard_node.b), checked;
}

fn streamStepCall(m: const Module&, body: u32, back: u32, loop_id: u32) -> u32 {
    let n = m.node(body);
    if n.tag != core::Tag.suite && n.tag != core::Tag.block_ { return 0; }
    return streamStepStmts(m, m.children(body), back, loop_id);
}

fn streamStepStmts(m: const Module&, stmts: const u32[:], back: u32, loop_id: u32) -> u32 {
    let rhs, exit_id, checked = streamAdvance(m, stmts, back, true);
    if rhs == 0 { return 0; }
    let exit = m.node(exit_id);
    if exit.tag == core::Tag.return_ && localRef(m, exit.a) == checked { return rhs; }
    if checked != back { return 0; }
    if exit.tag != core::Tag.break_ || exit.a != loop_id || exit.op == core::Op.continue_ { return 0; }
    return rhs;
}

// Verify that an accepted item is forwarded exactly once and a rejected
// one returns the original accumulator. The predicate is checked separately.
fn streamFilterTargets(g: Generator&, f: const Fn&, kc: const KnownClosure&, stmts: const u32[:], acc: u32, x: u32) -> i64, i64 {
    let m .= g.units[kc.unit - 1];
    let pred = m.node(stmts[0]);
    let branch = m.node(stmts[1]);
    if pred.tag != core::Tag.bind || pred.c >= 2 || branch.tag != core::Tag.if_stmt || branch.c != 0 || localRef(m, branch.a) != pred.a ||
        m.node(stmts[2]).tag != core::Tag.return_ { return -1, -1; }
    let skip, _ = streamAdapter(g, m, peelStreamExpr(m, stmts[2]), StreamAdapter.forward);
    if localRef(m, skip) != acc { return -1, -1; }
    let yes = m.node(branch.b);
    if yes.tag != core::Tag.suite && yes.tag != core::Tag.block_ { return -1, -1; }
    let arm = m.children(branch.b);
    if arm.len != 2 { return -1, -1; }
    let next = m.node(arm[0]);
    if next.tag != core::Tag.bind || next.c >= 2 || m.node(arm[1]).tag != core::Tag.return_ ||
        localRef(m, peelStreamExpr(m, arm[1])) != next.a { return -1, -1; }
    let ok, step, a, b = matchCurriedApply2(m, next.b);
    if !ok || localRef(m, a) != acc || localRef(m, b) != x { return -1, -1; }
    let test = m.node(pred.b);
    if test.tag != core::Tag.apply || localRef(m, test.b) != x { return -1, -1; }
    let idx = lookupCapKC(g, f, kc, localRef(m, test.a));
    if idx < 0 { return -1, -1; }
    return idx, lookupCapKC(g, f, kc, step);
}

// The last stage before a sum may be a divisibility filter. A dropped
// element contributes zero. Never move a filter past a later map.
fn streamDivisor(g: Generator&, f: const Fn&, idx: i64) -> u32 {
    if idx < 0 { return 0; }
    let pk .= f.known_closures[idx];
    if pk.kind != 2 || pk.cap_count != 0 || !g.hasUnit(pk.unit) { return 0; }
    let pm .= g.units[pk.unit - 1];
    if pm.node(pk.id).tag != core::Tag.closure { return 0; }
    let cb = pm.closure(pk.id);
    return streamPredicate(pm, peelStreamExpr(pm, cb.body), cb.parameter.binding);
}

fn streamPredicate(pm: const Module&, expr: u32, item: u32) -> u32 {
    let cmp = pm.node(expr);
    if cmp.tag != core::Tag.scalar || cmp.op != core::Op.equal || !isConstIntVal(pm, cmp.b, 0) { return 0; }
    let rem = pm.node(cmp.a);
    if rem.tag != core::Tag.scalar || rem.op != core::Op.rem || localRef(pm, rem.a) != item { return 0; }
    let valid, divisor = matchSparkConstNonZeroU32(pm, rem.b);
    if !valid { return 0; }
    return divisor;
}

// A selected range is still ordered. The filter has no accumulator
// word, so remember where its input counters turn into match counters.
struct StreamSelection {
    // The adapter enters a different, known continuation. This alone
    // permits bounded inlining, never skipping an item or a call.
    forwards: bool = false,
    consecutive: bool = false,
    at: u32 = 0xffffffff,
    stride: u32 = 1,
    residue: u32 = 0,
    comparison: core::Op = core::Op.none,
    threshold: u32 = 0,
    from_local: bool = false,
}

// A known unary closure can be a named function or a direct lambda.
fn unaryClosureBody(m: const Module&, kc: const KnownClosure&) -> u32, u32, TId {
    if kc.kind == 2 && m.node(kc.id).tag == core::Tag.closure {
        let cl = m.closure(kc.id);
        return cl.parameter.binding, peelStreamExpr(m, cl.body), cl.parameter.ty;
    }
    if kc.kind != 1 || kc.cap_count != 0 { return 0, 0, 0; }
    let body .= m.body(kc.id);
    if !body || !body.is_function || body.runtime || body.exported { return 0, 0, 0; }
    let params = m.bodyParameters(body);
    if params.len != 1 { return 0, 0, 0; }
    return params[0].binding, peelStreamExpr(m, body.root), params[0].ty;
}

// Only a literal true predicate is transparent on arbitrary producers.
// For consecutive range values we can also count matches of a comparison
// or a single residue class. Do not infer positions from purity alone.
fn predictableFilter(g: Generator&, f: const Fn&, idx: i64, depth: u32, selection: StreamSelection&) -> bool {
    if idx < 0 { return false; }
    let kc .= f.known_closures[idx];
    if !g.hasUnit(kc.unit) { return false; }
    let m .= g.units[kc.unit - 1];
    let param, id, _ = unaryClosureBody(m, kc);
    if id == 0 { return false; }
    if kc.kind == 1 { g.recordInlined(kc.unit, kc.id); }
    return predictableCondition(g, kc, param, id, depth, selection);
}

fn residueFilter(m: const Module&, param: u32, cmp: core::Node, selection: StreamSelection&) -> bool {
    if cmp.tag != core::Tag.scalar || cmp.b == 0 { return false; }
    if cmp.op != core::Op.equal && cmp.op != core::Op.not_equal { return false; }
    let rem = m.node(cmp.a);
    if rem.tag != core::Tag.scalar || localRef(m, rem.a) != param || rem.b == 0 { return false; }
    // Editing an impossible residue can enable seeking. Record
    // both literals even when this version needs a scalar loop.
    let fixed, residue = loopLiteral(m, cmp.b);
    var known, divisor = loopLiteral(m, rem.b);
    if !fixed || !known { return false; }
    if rem.op == core::Op.bit_and && divisor != 0xffffffff && (divisor & (divisor + 1)) == 0 {
        divisor += 1;
    } else if rem.op != core::Op.rem || divisor == 0 { return false; }
    if residue >= divisor || (cmp.op == core::Op.not_equal && divisor != 2) { return false; }
    selection.stride = divisor;
    selection.residue = residue;
    if cmp.op == core::Op.not_equal { selection.residue = 1 - residue; }
    return true;
}

fn predictableCondition(g: Generator&, kc: const KnownClosure&, param: u32, id: u32,
    depth: u32, selection: StreamSelection&) -> bool {
    let m .= g.units[kc.unit - 1];
    let cmp = m.node(id);
    let literal, value = loopLiteral(m, id);
    if !literal || value != 1 {
        if !selection.consecutive || selection.at != 0xffffffff { return false; }
        if literal && value == 0 {
            selection.comparison = core::Op.less;
        } else if cmp.tag != core::Tag.scalar || cmp.b == 0 { return false; }
        else if localRef(m, cmp.a) == param {
            if cmp.op != core::Op.less && cmp.op != core::Op.less_equal &&
                cmp.op != core::Op.greater && cmp.op != core::Op.greater_equal && cmp.op != core::Op.equal { return false; }
            let fixed, cutoff = loopLiteral(m, cmp.b);
            if fixed {
                selection.threshold = cutoff;
            } else {
                let binding = localRef(m, cmp.b);
                if binding == 0 || kc.caps_from_env { return false; }
                let threshold = capturedLocal(g, kc, binding);
                if threshold.ty != wasmty::u32_ { return false; }
                selection.threshold = w(g, threshold, 0);
                selection.from_local = true;
            }
            selection.comparison = cmp.op;
        } else if !residueFilter(m, param, cmp, selection) { return false; }
        selection.at = depth;
    }
    return true;
}

fn streamClosure(g: const Generator&, f: const Fn&, binding: u32) -> i64 {
    let value, ok = bindGet(g, f, binding);
    if !ok || value.len != 2 { return -1; }
    return findKnownClosure(f, w(g, value, 0), w(g, value, 1));
}

fn binaryStreamBody(m: const Module&, id: u32) -> u32, u32, u32 {
    if m.node(id).tag != core::Tag.closure { return 0, 0, 0; }
    let outer = m.closure(id);
    let inner = peelStreamExpr(m, outer.body);
    if inner == 0 || m.node(inner).tag != core::Tag.closure { return 0, 0, 0; }
    let closure = m.closure(inner);
    return outer.parameter.binding, closure.parameter.binding, closure.body;
}

// Match y = f x, next = step acc y, return next. Both the SIMD
// reducer and the array collector need the two captured closures.
fn streamMapTargets(g: const Generator&, f: const Fn&, kc: const KnownClosure&, stmts: const u32[:], acc: u32, x: u32) -> i64, i64 {
    let m .= g.units[kc.unit - 1];
    if stmts.len != 3 { return -1, -1; }
    let map = m.node(stmts[0]);
    let next = m.node(stmts[1]);
    if map.tag != core::Tag.bind || map.c >= 2 || next.tag != core::Tag.bind || next.c >= 2 ||
        m.node(stmts[2]).tag != core::Tag.return_ || localRef(m, peelStreamExpr(m, stmts[2])) != next.a { return -1, -1; }
    let apply = m.node(map.b);
    if apply.tag != core::Tag.apply || localRef(m, apply.b) != x { return -1, -1; }
    let ok, forward, a, b = matchCurriedApply2(m, next.b);
    if !ok || localRef(m, a) != acc || localRef(m, b) != map.a { return -1, -1; }
    let mapper = lookupCapKC(g, f, kc, localRef(m, apply.a));
    return mapper, lookupCapKC(g, f, kc, forward);
}

// A rejected item must leave the entire Step unchanged.
fn streamBranch(m: const Module&, id: u32, before: u32, after: u32) -> u32 {
    let branch = m.node(id);
    if branch.tag != core::Tag.if_stmt || branch.c != 0 || after == 0 { return 0; }
    let joins = m.branchMerges(id);
    if joins.len != 1 || joins[0].else_binding != before || joins[0].result != after { return 0; }
    let body = m.node(branch.b);
    if body.tag != core::Tag.suite && body.tag != core::Tag.block_ { return 0; }
    return joins[0].then_binding;
}

// A producer iterating over a push source wraps the downstream Step
// in another Step. Check both exit paths. The caller must also prove
// that any map or filter is pure and that the downstream step continues.
fn streamYield(g: Generator&, m: const Module&, stmts: const u32[:], acc: u32, x: u32) -> u32, u32, u32 {
    if stmts.len < 4 || stmts.len > 7 { return 0, 0, 0; }
    let state = m.node(stmts[0]);
    let item = m.node(stmts[1]);
    let last = stmts.len - 1;
    if state.tag != core::Tag.bind || state.c != 0 || state.a == 0 || localRef(m, state.b) != acc ||
        item.tag != core::Tag.bind || item.c != 0 || item.a == 0 || localRef(m, item.b) != x ||
        m.node(stmts[last]).tag != core::Tag.return_ { return 0, 0, 0; }
    let continued, _ = streamAdapter(g, m, peelStreamExpr(m, stmts[last]), StreamAdapter.forward);
    var back = localRef(m, continued);
    if back == 0 { return 0, 0, 0; }
    var advance = stmts[last - 3..last];
    if stmts.len <= 5 {
        let branch = stmts[last - 1];
        back = streamBranch(m, branch, state.a, back);
        if back == 0 { return 0, 0, 0; }
        advance = m.children(m.node(branch).b);
    }
    let rhs, exit, updated = streamAdvance(m, advance, back, false);
    if rhs == 0 || m.node(exit).tag != core::Tag.return_ { return 0, 0, 0; }
    let ok, forward, a, b = matchCurriedApply2(m, rhs);
    if !ok || !streamField(m, a, state.a, "value") { return 0, 0, 0; }
    let stopped, _ = streamAdapter(g, m, m.node(exit).a, StreamAdapter.stop);
    if localRef(m, stopped) != updated { return 0, 0, 0; }
    return forward, item.a, b;
}

// A single use binding supplies the filter condition or the emitted
// value. Check the original argument before following the captured function.
fn streamYieldMapper(g: const Generator&, f: const Fn&, kc: const KnownClosure&, stmts: const u32[:],
    item: u32, value: u32) -> i64 {
    let m .= g.units[kc.unit - 1];
    let bind = m.node(stmts[2]);
    if bind.tag != core::Tag.bind || bind.c >= 2 || bind.a == 0 { return -1; }
    if stmts.len == 5 {
        if localRef(m, m.node(stmts[3]).a) != bind.a || localRef(m, value) != item { return -1; }
    } else if stmts.len != 7 || localRef(m, value) != bind.a { return -1; }
    let call = m.node(bind.b);
    if call.tag != core::Tag.apply || localRef(m, call.b) != item { return -1; }
    return lookupCapKC(g, f, kc, localRef(m, call.a));
}

fn streamYieldTarget(g: Generator&, f: Fn&, idx: i64, stmts: const u32[:], acc: u32, x: u32,
    selection: StreamSelection&, depth: u32 = 0) -> i64 {
    let kc .= f.known_closures[idx];
    let m .= g.units[kc.unit - 1];
    let forward, item, value = streamYield(g, m, stmts, acc, x);
    if forward == 0 { return -1; }
    let next = lookupCapKC(g, f, kc, forward);
    if next < 0 { return -1; }
    if stmts.len == 6 {
        var used = false;
        var budget: i64 = 128;
        if !isPureNonTrappingPushExpr(g, f, m, value, item, used, budget, idx) { return -1; }
        if localRef(m, value) != item { selection.consecutive = false; }
    } else if stmts.len == 4 {
        if localRef(m, value) != item || !predictableCondition(g, kc, item, m.node(stmts[2]).a, depth, selection) {
            return -1;
        }
    } else {
        let mapper = streamYieldMapper(g, f, kc, stmts, item, value);
        if next < idx && mapper >= 0 { selection.forwards = true; }
        if stmts.len == 5 {
            if !predictableFilter(g, f, mapper, depth, selection) { return -1; }
        } else {
            if !pureStreamMapper(g, f, mapper, false) { return -1; }
            selection.consecutive = false;
        }
    }
    return next;
}

// A wrapper occupies one word before the downstream accumulator, either
// the Step's more flag or a remaining item count. Keep the order, since
// skip followed by take and take followed by skip have different bounds.
enum StreamBound { forward, take, skip }

fn streamPairBindings(m: const Module&, stmt: u32, param: u32) -> u32, u32 {
    let n = m.node(stmt);
    if n.tag != core::Tag.pattern_bind || n.c != 0 || localRef(m, n.b) != param ||
        m.pattern(n.a).tag != core::PatternTag.product { return 0, 0; }
    let parts = m.patternChildren(n.a);
    if parts.len != 2 { return 0, 0; }
    let a = m.pattern(parts[0]);
    let b = m.pattern(parts[1]);
    if a.tag != core::PatternTag.bind || b.tag != core::PatternTag.bind { return 0, 0; }
    return a.a, b.a;
}

// A direct continue_with constructor introduces a true flag and forwards
// every word of its argument. Only fresh inline results can carry this fact.
fn noteStepSeed(g: Generator&, f: Fn&, target: BindingRef, root: u32, param: u32, arg: Val, result: Val) {
    if param == 0 || arg.len + 1 != result.len || g.types.stepPayload(result.ty) != arg.ty { return; }
    let m .= g.units[target.unit - 1];
    let flag, value = streamStepFields(g, m, forwardingRoot(m, root));
    if flag == 0 || !isConstIntVal(m, flag, 1) || localRef(m, value) != param { return; }
    recordConstU32(f, w(g, result, 0), 1, target.unit, flag);
    for i in 0..(arg.len as i64) {
        let c, known = constU32(f, w(g, arg, i));
        if known && seedFlag(g, c) { recordConstU32(f, w(g, result, i + 1), 1, c.unit, c.node); }
    }
}

fn seedFlag(g: const Generator&, c: ConstU32) -> bool {
    return c.value == 1 && c.node != 0 && g.hasUnit(c.unit) && g.units[c.unit - 1].typeOf(c.node) == types::boolean;
}

// Snapshot the incoming proof before loop lowering invalidates constants.
fn stepSeedFlags(g: Generator&, f: const Fn&, value: Val) -> u32 {
    var flags: u32 = 0;
    for i in 0..(value.len as i64) {
        let c, known = constU32(f, w(g, value, i));
        if known && seedFlag(g, c) {
            useConstU32(c);
            flags |= (1 as u32) << (i as u32);
        }
    }
    return flags;
}

// Match precisely "if a.more: a := callback self.value item", including
// the unchanged false edge. A map or filter around a group stays a leaf.
fn guardedCallback(m: const Module&, id: u32, a: u32, item: u32) -> u32, u32 {
    let n = m.node(id);
    if n.tag != core::Tag.if_stmt || n.c != 0 || !streamField(m, n.a, a, "more") { return 0, 0; }
    let joins = m.branchMerges(id);
    if joins.len != 1 || joins[0].else_binding != a { return 0, 0; }
    let update = m.node(unwrapSingleBody(m, n.b));
    if update.tag != core::Tag.bind || update.c != 1 || update.a != joins[0].then_binding { return 0, 0; }
    let ok, cb, arg, x = matchCurriedApply2(m, update.b);
    if !ok || !streamField(m, arg, a, "value") || localRef(m, x) != item { return 0, 0; }
    return cb, joins[0].result;
}

fn capturedLocal(g: const Generator&, kc: const KnownClosure&, binding: u32) -> Val {
    if binding == 0 || kc.caps_from_env { return Val {}; }
    for i in 0..(kc.cap_count as i64) {
        if knownCaptureBinding(g, kc, i) == binding { return knownCapture(g, kc, i); }
    }
    return Val {};
}

// Match an OR tree in field order. Every term must read the updated
// flag of exactly one child. Parenthesization does not matter.
recursive fn groupDemand(m: const Module&, id: u32, results: const u32[:], at: i64&, depth: i64) -> bool {
    if id == 0 || at >= results.len || depth >= results.len { return false; }
    let test = m.node(id);
    if test.tag == core::Tag.logical && test.op == core::Op.or_ {
        return groupDemand(m, test.a, results, at, depth + 1) &&
            groupDemand(m, test.b, results, at, depth + 1);
    }
    if !streamField(m, id, results[at], "more") { return false; }
    at += 1;
    return true;
}

fn groupValues(m: const Module&, id: u32, results: const u32[:]) -> bool {
    if id == 0 || m.node(id).tag != core::Tag.product { return false; }
    let fields = m.children(id);
    if fields.len != results.len { return false; }
    for field, at in fields {
        if localRef(m, field) != results[at] { return false; }
    }
    return true;
}

// Either return the Step directly, or select between verified continue
// and stop constructors. Both exits must forward the same updated tuple.
fn groupResult(g: Generator&, m: const Module&, tail: const u32[:], results: const u32[:]) -> bool {
    let ret = m.node(tail[tail.len - 1]);
    if ret.tag != core::Tag.return_ || ret.c != 0 { return false; }
    var demand: u32 = 0;
    if tail.len == 1 {
        let more, values = streamStepFields(g, m, ret.a);
        if !groupValues(m, values, results) { return false; }
        demand = more;
    } else {
        let branch = m.node(tail[0]);
        if branch.tag != core::Tag.if_stmt || branch.c != 0 || m.branchMerges(tail[0]).len != 0 { return false; }
        let yes = m.node(unwrapSingleBody(m, branch.b));
        if yes.tag != core::Tag.return_ || yes.c != 0 { return false; }
        let live, _ = streamAdapter(g, m, yes.a, StreamAdapter.forward);
        let done, _ = streamAdapter(g, m, ret.a, StreamAdapter.stop);
        if !groupValues(m, live, results) || !groupValues(m, done, results) { return false; }
        demand = branch.a;
    }
    var at: i64 = 0;
    return groupDemand(m, demand, results, at, 0) && at == results.len;
}

fn positionalRead(m: const Module&, id: u32, binder: u32, tuple: u32) -> bool {
    let n = m.node(id);
    return n.tag == core::Tag.comptime_meta && n.c == 0 && n.b == binder && localRef(m, n.a) == tuple;
}

// The one-field helper must forward the original accumulator when
// stopped, and invoke only the supplied callback on the live path.
fn guardedField(g: Generator&, m: const Module&, id: u32, binder: u32, acc: u32, steps: u32, item: u32) -> bool {
    if m.node(id).tag != core::Tag.call { return false; }
    let call = m.call(id);
    let args = call.arguments;
    if args.len != 3 || !positionalRead(m, args[0], binder, acc) ||
        !positionalRead(m, args[1], binder, steps) || localRef(m, args[2]) != item { return false; }
    let target = recordAliasChain(g, g.resolve(m, call.target));
    if !g.hasUnit(target.unit) || target.binding == 0 { return false; }
    let tm .= g.units[target.unit - 1];
    let body .= tm.body(target.binding);
    if !body || !body.is_function || body.runtime { return false; }
    let params = tm.bodyParameters(body);
    if params.len != 3 || params[0].binding == 0 || params[1].binding == 0 || params[2].binding == 0 { return false; }
    let root = forwardingRoot(tm, body.root);
    if tm.node(root).tag != core::Tag.block_ && tm.node(root).tag != core::Tag.suite { return false; }
    let stmts = tm.children(root);
    if stmts.len != 2 || tm.node(stmts[1]).tag != core::Tag.return_ { return false; }
    let cb, result = guardedCallback(tm, stmts[0], params[0].binding, params[2].binding);
    if cb != params[1].binding || result == 0 || localRef(tm, tm.node(stmts[1]).a) != result { return false; }
    g.recordInlined(target.unit, target.binding);
    return true;
}

// The reflected form has one tuple of callbacks. Prove that the builder
// visits the matching state and callback in order and carries precisely
// the OR of the new flags from false into the returned Step.
fn mappedCallbacks(g: Generator&, kc: const KnownClosure&, m: const Module&, stmts: const u32[:],
    acc: u32, item: u32, count: i64, callbacks: Val[16]&) -> bool {
    if stmts.len != 3 || count < 2 || count > 16 { return false; }
    let start = m.node(stmts[0]);
    let value = m.node(stmts[1]);
    let ret = m.node(stmts[2]);
    if start.tag != core::Tag.bind || start.c != 0 || !isConstIntVal(m, start.b, 0) ||
        value.tag != core::Tag.bind || value.c != 0 || ret.tag != core::Tag.return_ { return false; }
    let loop_node = m.node(value.b);
    if loop_node.tag != core::Tag.comptime_for || m.extra[loop_node.c + 2] != 3 ||
        m.extra[loop_node.c + 1] != 1 || m.node(loop_node.b).tag != core::Tag.block_ { return false; }
    let carry = m.loop_carries[m.extra[loop_node.c]];
    let demand, fields = streamStepFields(g, m, ret.a);
    if carry.incoming != start.a || demand == 0 || fields == 0 ||
        localRef(m, demand) != carry.outgoing || localRef(m, fields) != value.a { return false; }
    let row = m.children(loop_node.b);
    if row.len != 3 { return false; }
    let applied = m.node(row[0]);
    let update = m.node(row[1]);
    let end = m.node(row[2]);
    if applied.tag != core::Tag.bind || applied.c != 0 || update.tag != core::Tag.bind || update.c != 1 ||
        end.tag != core::Tag.return_ || end.b != loop_node.b || localRef(m, end.a) != applied.a { return false; }
    let joins = m.branchMerges(row[2]);
    let test = m.node(update.b);
    if joins.len != 1 || joins[0].then_binding != update.a || test.tag != core::Tag.logical ||
        test.op != core::Op.or_ || localRef(m, test.a) != carry.iteration ||
        !streamField(m, test.b, applied.a, "more") { return false; }
    let captured = knownCapture(g, kc, 0);
    if tagOf(g, captured.ty) != wasmty::Tag.tuple || captured.len != 2 * count ||
        g.types.tupleItems(captured.ty).len != count { return false; }
    for field, i in g.types.tupleItems(captured.ty) {
        if tagOf(g, field) != wasmty::Tag.function { return false; }
        callbacks[i] = Val { field, captured.start + 2 * (i as u32), 2 };
    }
    if !guardedField(g, m, applied.b, loop_node.a, acc, knownCaptureBinding(g, kc, 0), item) { return false; }
    return true;
}

fn groupCallbacks(g: Generator&, kc: const KnownClosure&, count: i64, callbacks: Val[16]&) -> bool {
    if kc.kind != 2 || count < 2 || count > 16 || kc.caps_from_env { return false; }
    let m .= g.units[kc.unit - 1];
    let acc, item, body = binaryStreamBody(m, kc.id);
    let root = peelStreamExpr(m, body);
    if acc == 0 || item == 0 || root == 0 || m.node(root).tag != core::Tag.block_ { return false; }
    let stmts = m.children(root);
    if kc.cap_count == 1 { return mappedCallbacks(g, kc, m, stmts, acc, item, count, callbacks); }
    if (kc.cap_count as i64) != count || stmts.len < count + 2 || stmts.len > count + 3 { return false; }
    let unpack = m.node(stmts[0]);
    if unpack.tag != core::Tag.pattern_bind || unpack.c != 0 || localRef(m, unpack.b) != acc ||
        m.pattern(unpack.a).tag != core::PatternTag.product { return false; }
    let parts = m.patternChildren(unpack.a);
    if parts.len != count { return false; }
    var results: u32[16] = [0; 16];
    for part, at in parts {
        let p = m.pattern(part);
        if p.tag != core::PatternTag.bind || p.a == 0 { return false; }
        let cb, result = guardedCallback(m, stmts[at + 1], p.a, item);
        if cb == 0 || result == 0 { return false; }
        results[at] = result;
        callbacks[at] = capturedLocal(g, kc, cb);
        if callbacks[at].len == 0 { return false; }
    }
    return groupResult(g, m, stmts[count + 1..], results[0..count]);
}

// A continuing result must be reached on every normal exit. In particular,
// do not look through arbitrary blocks in a constructor argument: an early
// return there could bypass the constructor. Calls still execute as usual.
recursive fn stepOperand(m: const Module&, id: u32, depth: u32) -> bool {
    if id == 0 { return true; }
    if depth > 16 { return false; }
    let n = m.node(id);
    match n.tag {
        reference, constant => { return true; },
        construct => { return stepOperand(m, n.b, depth + 1); },
        project => { return stepOperand(m, n.a, depth + 1); },
        scalar, associated, apply => {
            return stepOperand(m, n.a, depth + 1) && stepOperand(m, n.b, depth + 1);
        },
        call => {
            for arg in m.call(id).arguments {
                if !stepOperand(m, arg, depth + 1) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}

recursive fn continuingResult(g: Generator&, unit: u32, root: u32, depth: u32) -> bool {
    let m .= g.units[unit - 1];
    let id = peelStreamExpr(m, root);
    if id == 0 || depth > 8 { return false; }
    let n = m.node(id);
    if n.tag == core::Tag.match_ {
        for input in m.matchInputs(id) {
            if !stepOperand(m, input, 0) { return false; }
        }
        let arms = m.matchArms(id);
        for arm in arms {
            if arm.guard_ != 0 || !continuingResult(g, unit, arm.body, depth + 1) { return false; }
        }
        return arms.len != 0;
    }
    if n.tag == core::Tag.if_value {
        return stepOperand(m, n.a, 0) && continuingResult(g, unit, n.b, depth + 1) &&
            continuingResult(g, unit, n.c, depth + 1);
    }
    let value = continuingPayload(g, m, id);
    return value != 0 && stepOperand(m, value, 0);
}

fn continuingPayload(g: Generator&, m: const Module&, id: u32) -> u32 {
    let more, value = streamStepFields(g, m, id);
    if more != 0 {
        if !isConstIntVal(m, more, 1) { return 0; }
        return value;
    }
    let arg, _ = streamAdapter(g, m, id, StreamAdapter.forward);
    return arg;
}

enum LiveAdd { none, item, one }

fn liveLeaf(g: Generator&, kc: const KnownClosure&, state: Ty, item: Ty) -> bool, LiveAdd {
    if !g.hasUnit(kc.unit) { return false, LiveAdd.none; }
    let m .= g.units[kc.unit - 1];
    if kc.kind == 2 {
        let acc, x, root = binaryStreamBody(m, kc.id);
        if root == 0 || !continuingResult(g, kc.unit, root, 0) { return false, LiveAdd.none; }
        if kc.cap_count != 0 { return true, LiveAdd.none; }
        return true, liveAddition(g, m, root, acc, x, state, item);
    }
    if kc.kind != 1 || kc.cap_count != 0 { return false, LiveAdd.none; }
    let body .= m.body(kc.id);
    if !body || !body.is_function || body.runtime || body.exported { return false, LiveAdd.none; }
    let params = m.bodyParameters(body);
    if params.len != 2 || !continuingResult(g, kc.unit, body.root, 0) { return false, LiveAdd.none; }
    g.recordInlined(kc.unit, kc.id);
    return true, liveAddition(g, m, body.root, params[0].binding, params[1].binding, state, item);
}

// Only a proven live leaf can omit its Step. Require one expression with
// no other work, and resolve the operation at the concrete accumulator type.
fn liveAddition(g: Generator&, m: const Module&, root: u32, acc: u32, x: u32, state: Ty, item: Ty) -> LiveAdd {
    if !isIntegerTag(g.types.node(state).tag) { return LiveAdd.none; }
    let value = continuingPayload(g, m, peelStreamExpr(m, root));
    if acc == 0 || value == 0 { return LiveAdd.none; }
    let n = m.node(value);
    if (n.tag != core::Tag.scalar && n.tag != core::Tag.associated) ||
        localRef(m, n.a) != acc || n.b == 0 { return LiveAdd.none; }
    let op_, alias, ok = resolveSparkScalarOp(g, m, n.op, n.c, n.tag == core::Tag.associated, state);
    if !ok || op_ != core::Op.add { return LiveAdd.none; }
    if alias.binding != 0 { g.recordInlined(alias.unit, alias.binding); }
    if x != 0 && item == state && localRef(m, n.b) == x { return LiveAdd.item; }
    if state == wasmty::u32_ && isConstIntVal(m, n.b, 1) {
        return LiveAdd.one;
    }
    return LiveAdd.none;
}

// Postorder over a flat loop carry. Leaves own disjoint slices. Internal
// nodes have no temporary Step, just an OR for the observable exit flag.
struct GroupStep {
    state: Val = Val {},
    callback: Val = Val {},
    // Bit i marks a direct child's flag at word i of this state.
    children: u32 = 0,
    always_live: bool = false,
    add: LiveAdd = LiveAdd.none,
    extremum: core::Op = core::Op.none,
    present: u32 = 0,
}

// The empty arm takes the item, the full arm takes the extremum of the
// existing value and the item. Only a proven always-live leaf reaches here.
fn optionalExtremum(g: Generator&, f: const Fn&, kc: const KnownClosure&, state: Ty, item: Ty) -> core::Op, u32 {
    if kc.kind != 2 || kc.cap_count != 0 { return core::Op.none, 0; }
    let flat, empty, present, element, tagged = canFlatten2VariantUnitSum(g, f, state, 0);
    if !flat || !tagged || element != item { return core::Op.none, 0; }
    let m .= g.units[kc.unit - 1];
    let acc, x, body = binaryStreamBody(m, kc.id);
    let mid = peelStreamExpr(m, body);
    if acc == 0 || x == 0 || mid == 0 || m.node(mid).tag != core::Tag.match_ { return core::Op.none, 0; }
    let inputs = m.matchInputs(mid);
    let arms = m.matchArms(mid);
    if inputs.len != 1 || localRef(m, inputs[0]) != acc || arms.len != 2 { return core::Op.none, 0; }
    var op_ = core::Op.none;
    var saw_empty = false;
    for arm in arms {
        let rows = m.armRows(arm);
        if arm.guard_ != 0 || rows.len != 1 || m.rowPatterns(rows[0]).len != 1 { return core::Op.none, 0; }
        let pat_id = m.rowPatterns(rows[0])[0];
        let value, _ = streamAdapter(g, m, peelStreamExpr(m, arm.body), StreamAdapter.forward);
        if value == 0 { return core::Op.none, 0; }
        let ctor = m.node(value);
        if ctor.tag != core::Tag.construct || m.constructor(ctor.a).tag != present || ctor.b == 0 { return core::Op.none, 0; }
        if hasConstructorInvariants(g, m, ctor.ty, present) { return core::Op.none, 0; }
        if isNullMatchPattern(m, pat_id, empty, false) {
            if localRef(m, ctor.b) != x { return core::Op.none, 0; }
            saw_empty = true;
        } else {
            let pat = m.pattern(pat_id);
            if pat.tag != core::PatternTag.constructor || m.constructor(pat.a).tag != present || pat.b == 0 ||
                m.pattern(pat.b).tag != core::PatternTag.bind { return core::Op.none, 0; }
            op_ = extremumCall(g, kc, ctor.b, m.pattern(pat.b).a, x, item);
        }
    }
    if !saw_empty { return core::Op.none, 0; }
    return op_, present;
}

// For a nonempty source, replace only an absent seed by the neutral
// integer bound. Existing seeds, including both endpoints, are data.
fn seedExtrema(g: Generator&, f: Fn&, plan: const GroupStep[:], index: u32, end_loc: u32) {
    var opened = false;
    for entry in plan {
        if entry.extremum == core::Op.none { continue; }
        if !opened {
            lget(g, index); lget(g, end_loc); op(g, OP_i32_lt_u);
            open(g, f, OP_if_);
            opened = true;
        }
        let tag = w(g, entry.state, 1);
        lget(g, tag); i32Const(g, entry.present); op(g, OP_i32_ne);
        open(g, f, OP_if_);
        let item = g.types.node(g.types.node(entry.callback.ty).b).a;
        let min = entry.extremum == core::Op.less;
        match g.types.node(item).tag {
            u8_ => { i32Const(g, if min { 255 } else { 0 }); },
            u16_ => { i32Const(g, if min { 65535 } else { 0 }); },
            u32_ => { i32Const(g, if min { 0xffffffff } else { 0 }); },
            u64_ => { i64Const(g, if min { -1 } else { 0 }); },
            i8_ => { i32Const(g, if min { 127 } else { 0xffffff80 }); },
            i16_ => { i32Const(g, if min { 32767 } else { 0xffff8000 }); },
            i32_ => { i32Const(g, if min { 0x7fffffff } else { 0x80000000 }); },
            i64_ => { i64Const(g, if min { 0x7fffffffffffffff } else { (-0x7fffffffffffffff) - 1 }); },
            _ => { assert(false); },
        }
        lset(g, w(g, entry.state, 2));
        i32Const(g, entry.present); lset(g, tag);
        close(g, f);
    }
    if opened { close(g, f); }
}

// Prove the comparison from its implementation. Check the three actual
// result tags, since a custom order can reverse them or group distinct keys.
fn integerOrder(g: Generator&, target: BindingRef, item: Ty, take: u32) -> core::Op {
    let cmp = recordAliasChain(g, target);
    if !g.hasUnit(cmp.unit) { return core::Op.none; }
    let m .= g.units[cmp.unit - 1];
    let body .= m.body(cmp.binding);
    if !body || !body.is_function || body.runtime || body.exported { return core::Op.none; }
    let params = m.bodyParameters(body);
    if params.len != 2 || params[0].binding == 0 || params[1].binding == 0 { return core::Op.none; }
    for p in params {
        let ty, ok = lowerInEnv(g, m, p.ty, Env {});
        if !ok || ty != item { return core::Op.none; }
    }
    let root = unwrapStreamBody(m, body.root);
    if root == 0 || m.node(root).tag != core::Tag.block_ { return core::Op.none; }
    let stmts = m.children(root);
    if stmts.len != 3 { return core::Op.none; }
    var selected = core::Op.none;
    var tags: u32[3] = [0; 3];
    for stmt_id, i in stmts {
        var ret = m.node(stmt_id);
        if i < 2 {
            if ret.tag != core::Tag.if_stmt || ret.c != 0 { return core::Op.none; }
            let test = m.node(ret.a);
            if !isScalarOrAssocOp(test) || localRef(m, test.a) != params[0].binding ||
                localRef(m, test.b) != params[1].binding { return core::Op.none; }
            let op_, alias, ok = resolveSparkScalarOp(g, m, test.op, test.c, test.tag == core::Tag.associated, item);
            if !ok || (i == 0 && op_ != core::Op.less) || (i == 1 && op_ != core::Op.greater) { return core::Op.none; }
            if alias.binding != 0 { g.recordInlined(alias.unit, alias.binding); }
            ret = m.node(unwrapSingleBody(m, ret.b));
        }
        if ret.tag != core::Tag.return_ || ret.c != 0 || ret.a == 0 { return core::Op.none; }
        let value = m.node(ret.a);
        if value.tag != core::Tag.construct || value.b != 0 { return core::Op.none; }
        tags[i] = m.constructor(value.a).tag;
    }
    if tags[0] == tags[1] || tags[0] == tags[2] || tags[1] == tags[2] { return core::Op.none; }
    if take == tags[0] { selected = core::Op.greater; }
    if take == tags[1] { selected = core::Op.less; }
    if selected != core::Op.none { g.recordInlined(cmp.unit, cmp.binding); }
    return selected;
}

// Match a selector of the form "case compare a b of K => b, _ => a".
// Resolve its contract in the closure's evidence context, just like a call.
fn extremumCall(g: Generator&, kc: const KnownClosure&, id: u32, acc: u32, x: u32, item: Ty) -> core::Op {
    let src .= g.units[kc.unit - 1];
    if acc == 0 || src.node(id).tag != core::Tag.call { return core::Op.none; }
    let call = src.call(id);
    if call.arguments.len != 2 || localRef(src, call.arguments[0]) != acc ||
        localRef(src, call.arguments[1]) != x { return core::Op.none; }
    let select = recordAliasChain(g, g.resolve(src, call.target));
    if !g.hasUnit(select.unit) { return core::Op.none; }
    let m .= g.units[select.unit - 1];
    let body .= m.body(select.binding);
    if !body || !body.is_function || body.runtime || body.exported { return core::Op.none; }
    let params = m.bodyParameters(body);
    let mid = peelStreamExpr(m, body.root);
    if params.len != 2 || mid == 0 || m.node(mid).tag != core::Tag.match_ { return core::Op.none; }
    let inputs = m.matchInputs(mid);
    let arms = m.matchArms(mid);
    if inputs.len != 1 || m.node(inputs[0]).tag != core::Tag.call || arms.len != 2 { return core::Op.none; }
    let test = m.call(inputs[0]);
    if test.arguments.len != 2 { return core::Op.none; }
    var take: u32 = 0;
    for arm, i in arms {
        let rows = m.armRows(arm);
        if params[i].binding == 0 || arm.guard_ != 0 || rows.len != 1 || m.rowPatterns(rows[0]).len != 1 ||
            localRef(m, test.arguments[i]) != params[i].binding ||
            localRef(m, peelStreamExpr(m, arm.body)) != params[1 - i].binding { return core::Op.none; }
        let p = m.pattern(m.rowPatterns(rows[0])[0]);
        if i == 0 {
            if p.tag != core::PatternTag.constructor || p.b != 0 { return core::Op.none; }
            take = m.constructor(p.a).tag;
        } else if p.tag != core::PatternTag.wildcard { return core::Op.none; }
    }
    let method = recordAliasChain(g, g.resolve(m, test.target));
    if !g.hasUnit(method.unit) { return core::Op.none; }
    let tm .= g.units[method.unit - 1];
    let stub .= tm.body(method.binding);
    if !stub || tm.node(stub.root).tag != core::Tag.contract_method { return core::Op.none; }
    let formal = tm.bodyParameters(stub);
    let args = tm.children(stub.root);
    if formal.len != 2 || args.len != 2 { return core::Op.none; }
    var env = Env {};
    for arg, i in args {
        if formal[i].binding == 0 || localRef(tm, arg) != formal[i].binding { return core::Op.none; }
        g.types.match_(tm, formal[i].ty, item, env);
    }
    let context = callEvidenceContext(g, kc.unit, kc.evidence_context, select, id);
    let evidence = callEvidenceContext(g, select.unit, context, method, inputs[0]);
    let target, err = staticContractTarget(g, method.unit, env, evidence, stub.root);
    if err != Error.none { g.dropFailure(); return core::Op.none; }
    let result = integerOrder(g, target, item, take);
    if result != core::Op.none {
        g.recordInlined(select.unit, select.binding);
        g.recordInlined(method.unit, method.binding);
    }
    return result;
}

recursive fn planGroup(g: Generator&, f: const Fn&, state: Val, callback: Val, item: Ty, flags: u32,
    plan: GroupStep[16]&, count: i64&) -> bool {
    if state.len == 0 || callback.len != 2 || tagOf(g, callback.ty) != wasmty::Tag.function { return false; }
    let payload = g.types.stepPayload(state.ty);
    let outer = g.types.node(callback.ty);
    if payload == 0 || outer.a != payload || tagOf(g, outer.b) != wasmty::Tag.function { return false; }
    let layout, err = g.types.layout(payload);
    if err != Error.none || (layout.len as u32) + 1 != state.len { return false; }
    let inner = g.types.node(outer.b);
    if inner.a != item || inner.b != state.ty { return false; }
    let idx = findKnownClosure(f, w(g, callback, 0), w(g, callback, 1));
    if idx < 0 { return false; }
    var callbacks: Val[16] = [Val {}; 16];
    var entry = GroupStep { state: state, callback: callback };
    if tagOf(g, payload) == wasmty::Tag.tuple &&
        groupCallbacks(g, f.known_closures[idx], g.types.tupleItems(payload).len, callbacks) {
        // A stopped group can be skipped leaf by leaf only if the caller
        // did not supply a stopped parent with live descendants.
        if (flags & 1) == 0 || tagOf(g, payload) != wasmty::Tag.tuple { return false; }
        let arity = g.types.tupleItems(payload).len;
        var offset: u32 = 1;
        for at in 0..arity {
            let field = g.types.tupleItems(payload)[at];
            let words, err = g.types.layout(field);
            let width = words.len as u32;
            if err != Error.none || width == 0 || offset + width > state.len { return false; }
            let child = Val { field, state.start + offset, width };
            if !planGroup(g, f, child, callbacks[at], item, flags >> offset, plan, count) { return false; }
            entry.children |= (1 as u32) << offset;
            entry.always_live = entry.always_live || plan[count - 1].always_live;
            offset += width;
        }
        if offset != state.len { return false; }
        entry.callback = Val {};
    } else if (flags & 1) != 0 {
        let live, add = liveLeaf(g, f.known_closures[idx], payload, item);
        entry.always_live = live;
        entry.add = add;
        if entry.always_live && state.len == 3 && isIntegerTag(g.types.node(item).tag) {
            let operation, tag = optionalExtremum(g, f, f.known_closures[idx], payload, item);
            entry.extremum = operation;
            entry.present = tag;
        }
    }
    plan[count] = entry;
    count += 1;
    return true;
}

fn prepareGroupStep(g: Generator&, f: Fn&, id: u32, info: core::LoopInfo, state: Val, flags: u32, plan: GroupStep[16]&) -> i64, u32 {
    let m .= g.units[f.unit - 1];
    if g.s.replaying || mayFork(g, f) || info.pattern == 0 || m.node(info.body).tag != core::Tag.suite ||
        m.pattern(info.pattern).tag != core::PatternTag.bind || isShadowVal(g, state) { return 0, 0; }
    // Only the canonical loop may overwrite the private iteration locals.
    // The remaining statements check demand and forward the new state.
    let carry = m.loopCarries(id)[0];
    let stmts = m.children(info.body);
    let rhs = streamStepStmts(m, stmts, carry.backedge, id);
    let ok, step, arg, x = matchCurriedApply2(m, rhs);
    if !ok || !streamField(m, arg, carry.iteration, "value") ||
        localRef(m, x) != m.pattern(info.pattern).a { return 0, 0; }
    let item, found = lowerInEnv(g, m, m.pattern(info.pattern).ty, f.env);
    if !found || !isScalarTag(tagOf(g, item)) { return 0, 0; }
    let holds, err = g.contentsHoldMemory(state.ty);
    if holds || err != Error.none { return 0, 0; }
    let head, present = bindGet(g, f, step);
    if !present || head.len != 2 { return 0, 0; }
    let idx = streamClosure(g, f, step);
    if idx < 0 { return 0, 0; }
    let kc = f.known_closures[idx];
    if kc.kind != 2 || kc.caps_from_env { return 0, 0; }
    var callback = head;
    var root = state;
    var root_flags = flags;
    // A [T] stream may wrap the reducer in the standard yield adapter.
    if kc.cap_count == 1 && tagOf(g, knownCapture(g, kc, 0).ty) == wasmty::Tag.function {
        let tm .= g.units[kc.unit - 1];
        let acc, element, body = binaryStreamBody(tm, kc.id);
        let suite = unwrapStreamBody(tm, body);
        if acc == 0 || element == 0 || body == 0 || tm.node(suite).tag != core::Tag.block_ || tm.children(suite).len != 6 { return 0, 0; }
        var selection = StreamSelection { consecutive: true };
        let child = streamYieldTarget(g, f, idx, tm.children(suite), acc, element, selection);
        if child < 0 || !selection.consecutive { return 0, 0; }
        callback = kc.caps[0];
        root = Val { g.types.stepPayload(state.ty), state.start + 1, state.len - 1 };
        root_flags >>= 1;
    }
    // Each node owns a distinct flag in the bounded carry. A single
    // opaque leaf has no grouping work to eliminate.
    var count: i64 = 0;
    if root.ty == 0 || !planGroup(g, f, root, callback, item, root_flags, plan, count) ||
        count < 3 { return 0, 0; }

    return count, rhs;
}

recursive fn emitGroupStep(g: Generator&, f: Fn&, id: u32, info: core::LoopInfo, state: Val,
    flags: u32, remaining: u32&, plan: const GroupStep[:], rhs: u32) -> Error {
    let m .= g.units[f.unit - 1];
    let carry = m.loopCarries(id)[0];
    let stmts = m.children(info.body);
    let item, found = bindGet(g, f, m.pattern(info.pattern).a);
    if !found { return g.fail(m, id, "missing scalar reduction item"); }
    let root = plan[plan.len - 1].state;
    reportDecision(g, f, id, "loop", "proven", "grouped_steps");
    for entry in plan {
        let flag = w(g, entry.state, 0);
        if entry.callback.len == 0 {
            if entry.always_live { continue; }
            for at in 1..(entry.state.len as i64) {
                if (entry.children & ((1 as u32) << (at as u32))) == 0 { continue; }
                lget(g, w(g, entry.state, at));
                if at != 1 { op(g, OP_i32_or); }
            }
            lset(g, flag);
            continue;
        }
        let payload = Val { g.types.node(entry.callback.ty).a, entry.state.start + 1, entry.state.len - 1 };
        if entry.always_live {
            reportDecision(g, f, id, "loop", "proven", "always_continue_leaf");
        } else {
            lget(g, flag);
            open(g, f, OP_if_);
        }
        if entry.add != LiveAdd.none {
            // Read the old value before replacing its private carry word.
            // Count actual visits, including when a sibling has stopped.
            let dst = w(g, payload, 0);
            lget(g, dst);
            if entry.add == LiveAdd.item {
                reportDecision(g, f, id, "loop", "proven", "live_add_item");
                lget(g, w(g, item, 0));
            } else {
                reportDecision(g, f, id, "loop", "proven", "live_add_one");
                i32Const(g, 1);
            }
            let err = scalarOp(g, f, core::Op.add, payload.ty, id);
            if err != Error.none { return err; }
            lset(g, dst);
            continue;
        }
        if entry.extremum != core::Op.none {
            reportDecision(g, f, id, "loop", "proven", "optional_extremum");
            let best = w(g, payload, 1);
            lget(g, w(g, item, 0)); lget(g, best);
            lget(g, w(g, item, 0)); lget(g, best);
            let err = scalarOp(g, f, entry.extremum, item.ty, id);
            if err != Error.none { return err; }
            op(g, OP_select);
            lset(g, best);
            continue;
        }
        let before = f.abort_sources;
        let next, error = applyEvaluatedChain(g, f, entry.callback, g.saveVals([payload, item]), rhs, false);
        if error != Error.none { return error; }
        if f.abort_sources != before { abortExit(g, f, true); }
        var from = next;
        var to = entry.state;
        if entry.always_live && next.ty != wasmty::never {
            // The seeded true flag is invariant. Only carry the new payload.
            from = Val { payload.ty, next.start + 1, payload.len };
            to = payload;
        }
        let copied = copyParallel(g, f, from, to, rhs);
        if copied != Error.none { return copied; }
        if !entry.always_live { close(g, f); }
    }
    let live = plan[plan.len - 1].always_live;
    if root.start != state.start && (!live || (flags & 1) == 0) {
        lget(g, w(g, root, 0)); lset(g, w(g, state, 0));
    }
    if live {
        // A single permanently live leaf keeps the source running. Other
        // leaves still have their own guards and observable final flags.
        bindPut(g, f, carry.backedge, state);
        remaining = 0;
    } else {
        bindPut(g, f, m.node(stmts[0]).a, state);
    }
    return Error.none;
}

fn streamCounterOp(m: const Module&, id: u32, op_: core::Op, counter: u32, literal: u32) -> bool {
    let n = m.node(id);
    if n.tag != core::Tag.scalar || n.op != op_ || localRef(m, n.a) != counter ||
        !isConstIntVal(m, n.b, literal) { return false; }
    return true;
}

// Prove that skip decrements without emitting until the count reaches
// zero. It must preserve the downstream accumulator and stop signal.
fn streamSkipStep(g: Generator&, m: const Module&, guard_id: u32, ret: u32, counter: u32, acc: u32, next: u32) -> bool {
    let guard_node = m.node(guard_id);
    if guard_node.tag != core::Tag.if_stmt || guard_node.c != 0 ||
        !streamCounterOp(m, guard_node.a, core::Op.greater, counter, 0) { return false; }
    let exit = m.node(unwrapSingleBody(m, guard_node.b));
    if exit.tag != core::Tag.return_ { return false; }
    let pair, _ = streamAdapter(g, m, exit.a, StreamAdapter.forward);
    if pair == 0 || m.node(pair).tag != core::Tag.product { return false; }
    let items = m.children(pair);
    if items.len != 2 || localRef(m, items[1]) != acc ||
        !streamCounterOp(m, items[0], core::Op.sub, counter, 1) { return false; }
    let zero, result = streamAdapter(g, m, ret, StreamAdapter.keep);
    if !isConstIntVal(m, zero, 0) || localRef(m, result) != next { return false; }
    return true;
}

// take emits once before decrementing. Only use its limit if it stops
// both at zero and when the next stage asks to stop.
fn streamTakeStep(g: Generator&, m: const Module&, guard_id: u32, ret: u32, counter: u32, next: u32) -> bool {
    let guard_node = m.node(guard_id);
    if guard_node.tag != core::Tag.if_stmt || guard_node.c != 0 ||
        !streamField(m, guard_node.a, next, "more") { return false; }
    let body = m.node(guard_node.b);
    if body.tag != core::Tag.suite && body.tag != core::Tag.block_ { return false; }
    let stmts = m.children(guard_node.b);
    if stmts.len != 2 { return false; }
    let left = m.node(stmts[0]);
    let exit = m.node(stmts[1]);
    if left.tag != core::Tag.bind || left.c != 0 || !streamCounterOp(m, left.b, core::Op.sub, counter, 1) ||
        exit.tag != core::Tag.return_ { return false; }
    let more, value = streamStepFields(g, m, exit.a);
    if more == 0 || !streamCounterOp(m, more, core::Op.not_equal, left.a, 0) ||
        m.node(value).tag != core::Tag.product { return false; }
    let pair = m.children(value);
    if pair.len != 2 || localRef(m, pair[0]) != left.a || !streamField(m, pair[1], next, "value") { return false; }
    let stopped, _ = streamAdapter(g, m, ret, StreamAdapter.stop);
    if stopped == 0 || m.node(stopped).tag != core::Tag.product { return false; }
    let result = m.children(stopped);
    return result.len == 2 && localRef(m, result[0]) == counter && streamField(m, result[1], next, "value");
}

fn streamCounterTarget(g: Generator&, m: const Module&, stmts: const u32[:], state: u32, x: u32) -> u32, StreamBound {
    if stmts.len != 4 { return 0, StreamBound.forward; }
    let counter, acc = streamPairBindings(m, stmts[0], state);
    let ret = m.node(stmts[3]);
    if counter == 0 || ret.tag != core::Tag.return_ { return 0, StreamBound.forward; }
    let skip = m.node(stmts[1]).tag == core::Tag.if_stmt;
    let next = m.node(if skip { stmts[2] } else { stmts[1] });
    if next.tag != core::Tag.bind || next.c != 0 { return 0, StreamBound.forward; }
    let ok, forward, a, b = matchCurriedApply2(m, next.b);
    if !ok || localRef(m, a) != acc || localRef(m, b) != x { return 0, StreamBound.forward; }
    if skip {
        if !streamSkipStep(g, m, stmts[1], ret.a, counter, acc, next.a) { return 0, StreamBound.forward; }
    } else if !streamTakeStep(g, m, stmts[2], ret.a, counter, next.a) { return 0, StreamBound.forward; }
    return forward, if skip { StreamBound.skip } else { StreamBound.take };
}

// Bound the closure walk, including the terminal collector.
let stream_pipeline_limit: u32 = 8;

// A consumer can return continue_with (update acc x) directly. A for
// loop binds both inputs to local names before updating its accumulator.
fn streamUpdate(g: Generator&, m: const Module&, body: u32, acc: u32&, item: u32&, pushes: bool) -> u32 {
    let expr = peelStreamExpr(m, body);
    if expr == 0 || acc == 0 || item == 0 { return 0; }
    if !pushes { return expr; }
    if m.node(expr).tag != core::Tag.block_ && m.node(expr).tag != core::Tag.suite {
        return continuingPayload(g, m, expr);
    }
    let stmts = m.children(expr);
    if stmts.len != 4 { return 0; }
    let state = m.node(stmts[0]);
    let value = m.node(stmts[1]);
    let updated = m.node(stmts[2]);
    let ret = m.node(stmts[3]);
    if state.tag != core::Tag.bind || value.tag != core::Tag.bind || updated.tag != core::Tag.bind ||
        state.c >= 2 || value.c >= 2 || updated.c >= 2 || ret.tag != core::Tag.return_ || ret.c != 0 ||
        state.a == 0 || value.a == 0 ||
        localRef(m, state.b) != acc || localRef(m, value.b) != item ||
        updated.a == 0 || localRef(m, continuingPayload(g, m, ret.a)) != updated.a { return 0; }
    acc = state.a;
    item = value.a;
    return updated.b;
}

fn streamPush(g: Generator&, kc: const KnownClosure&, payload: Ty) -> bool {
    if kc.kind != 2 || kc.cap_count != 0 || !g.hasUnit(kc.unit) { return false; }
    let m .= g.units[kc.unit - 1];
    var dst, x, body = binaryStreamBody(m, kc.id);
    let push = streamUpdate(g, m, body, dst, x, true);
    if push == 0 { return false; }
    var set: u32[64] = [0; 64];
    set[0] = dst;
    let matched, operand = matchPushOnSet(g, m, payload, push, set, 1);
    return matched && localRef(m, operand) == x;
}

// Walk callbacks and their flat state together. Each forwarding Step adds
// a more flag, each counter a U32, and a pure map adds no state. A proven
// prefix can skip input even if the remaining consumer is opaque. Only a
// complete match ending in continue_with (push acc x) may cache the array.
fn matchStreamPipeline(g: Generator&, f: Fn&, first: i64, payload: Ty, words: u32,
    bounds: StreamBound[8]&, depth: u32&, selection: StreamSelection&, first_only: bool = false) -> Ty {
    var idx = first;
    var ty = payload;
    for hop in 0..stream_pipeline_limit {
        if first_only && hop != 0 { return 0; }
        if idx < 0 || ty == 0 { return 0; }
        let kc = f.known_closures[idx];
        if kc.cap_count == 0 {
            if words != depth + 2 || tagOf(g, ty) != wasmty::Tag.array { return 0; }
            if !streamPush(g, kc, ty) { return 0; }
            return ty;
        }
        if kc.kind != 2 || !g.hasUnit(kc.unit) { return 0; }
        let m .= g.units[kc.unit - 1];
        let acc, x, body = binaryStreamBody(m, kc.id);
        if body == 0 { return 0; }
        let steps_body = unwrapStreamBody(m, body);
        if m.node(steps_body).tag != core::Tag.suite && m.node(steps_body).tag != core::Tag.block_ { return 0; }
        let stmts = m.children(steps_body);
        if stmts.len == 3 {
            if m.node(stmts[1]).tag == core::Tag.if_stmt {
                let pred, next = streamFilterTargets(g, f, kc, stmts, acc, x);
                if next >= 0 && next < idx && pred >= 0 { selection.forwards = true; }
                if next < 0 || !predictableFilter(g, f, pred, depth, selection) { return 0; }
                idx = next;
                continue;
            }
            selection.consecutive = false;
            let mapper, next = streamMapTargets(g, f, kc, stmts, acc, x);
            if next >= 0 && next < idx && mapper >= 0 { selection.forwards = true; }
            if next < 0 || !pureStreamMapper(g, f, mapper, false) { return 0; }
            idx = next;
            continue;
        }
        if depth >= words { return 0; }
        if stmts.len == 4 && tagOf(g, ty) == wasmty::Tag.tuple {
            let pair = g.types.tupleItems(ty);
            if pair.len != 2 || pair[0] != wasmty::u32_ { return 0; }
            let forward, kind = streamCounterTarget(g, m, stmts, acc, x);
            if kind == StreamBound.forward { return 0; }
            let next = lookupCapKC(g, f, kc, forward);
            // An earlier take counts raw items and can stop on a rejection.
            if kind == StreamBound.take { selection.consecutive = false; }
            bounds[depth] = kind;
            ty = pair[1];
            idx = next;
        } else {
            ty = g.types.stepPayload(ty);
            if ty == 0 { return 0; }
            idx = streamYieldTarget(g, f, idx, stmts, acc, x, selection, depth);
            if idx < 0 { return 0; }
            bounds[depth] = StreamBound.forward;
        }
        depth += 1;
    }
    return 0;
}

fn hasStreamSkip(bounds: const StreamBound[8]&, depth: u32, start: u32 = 0) -> bool {
    for i in start..depth {
        if bounds[i] == StreamBound.skip { return true; }
    }
    return false;
}

fn forwardsStreamStep(g: Generator&, f: Fn&, kc: const KnownClosure&, seed: Val) -> bool {
    if kc.cap_count == 0 || !g.hasUnit(kc.unit) { return false; }
    let first = findKnownClosure(f, kc.fn_local, kc.env_local);
    if first < 1 { return false; }
    var bounds: StreamBound[8] = [StreamBound.forward; 8];
    var depth: u32 = 0;
    var selection = StreamSelection { consecutive: true, .. };
    let _ = matchStreamPipeline(g, f, first, seed.ty, seed.len, bounds, depth, selection, true);
    return selection.forwards;
}

fn knownStreamPipeline(g: Generator&, f: Fn&, step: Val, seed: Val, repetitions: u32 = 0) -> bool {
    if step.len != 2 || tagOf(g, step.ty) != wasmty::Tag.function { return false; }
    let first = findKnownClosure(f, w(g, step, 0), w(g, step, 1));
    var bounds: StreamBound[8] = [StreamBound.forward; 8];
    var depth: u32 = 0;
    // This is an inlining decision only. A candidate filter is worth
    // following until the loop can prove (or reject) consecutive values.
    var selection = StreamSelection { consecutive: true, .. };
    let extra = repetitions >= stream_pipeline_limit;
    let array = matchStreamPipeline(g, f, first, seed.ty, seed.len, bounds, depth, selection, extra);
    if extra { return selection.forwards; }
    if hasStreamSkip(bounds, depth) { return true; }
    if repetitions == 0 { return false; }
    // With a statically known map/filter continuation the next call
    // consumes a different closure. The caller bounds this walk.
    return selection.forwards || (repetitions < 3 && array != 0);
}

// Prove that the two operands are indexed reads. Generic zip dispatches
// .at at specialization, so verify and track the resolved implementation.
fn streamZipRead(g: Generator&, f: Fn&, m: const Module&, id: u32, iter: u32, source: Val&) -> u32 {
    let n = m.node(id);
    let direct, array, index = matchArrayGet(m, id);
    var receiver = array;
    if direct {
        if localRef(m, index) != iter { return 0; }
    } else {
        if n.tag != core::Tag.apply || localRef(m, n.b) != iter || m.node(n.a).tag != core::Tag.project { return 0; }
        receiver = m.node(n.a).a;
    }
    let binding = localRef(m, receiver);
    if binding == 0 { return 0; }
    let val, found = bindGet(g, f, binding);
    if !found || (tagOf(g, val.ty) != wasmty::Tag.array && tagOf(g, val.ty) != wasmty::Tag.view) { return 0; }
    source = val;
    if direct { return binding; }
    let identity, known = g.receiverIdentity(val.ty);
    if !known { return 0; }
    let field = m.projection(m.node(n.a).b).field;
    let target, exists = g.dispatchTarget(m, identity, field, types::Operator.none);
    if !exists || !g.hasUnit(target.unit) || target.binding == 0 { return 0; }
    let unit .= g.units[target.unit - 1];
    let body .= unit.body(target.binding);
    if !body || !body.is_function || body.runtime { return 0; }
    let params = unit.bodyParameters(body);
    let ok, src, idx = matchArrayGet(unit, peelStreamExpr(unit, body.root));
    if !ok || params.len != 2 || localRef(unit, src) != params[0].binding ||
        localRef(unit, idx) != params[1].binding { return 0; }
    g.recordInlined(target.unit, target.binding);
    return binding;
}

// Keep a named binary mapper attached to its defining module so edits
// invalidate both the skip proof and vectorized reductions.
fn binaryMapperBody(g: Generator&, m: const Module&, kc: const KnownClosure&) -> u32, u32, u32 {
    if kc.kind == 2 { return binaryStreamBody(m, kc.id); }
    if kc.kind != 1 || kc.cap_count != 0 { return 0, 0, 0; }
    let body .= m.body(kc.id);
    if !body || !body.is_function || body.runtime || body.exported ||
        squid_parse_ast::isNoInlineHint(m.binding(kc.id).capability_parameters.inline_hint) { return 0, 0, 0; }
    let params = m.bodyParameters(body);
    if params.len != 2 { return 0, 0, 0; }
    g.recordInlined(kc.unit, kc.id);
    return params[0].binding, params[1].binding, body.root;
}

fn pureStreamMapper(g: Generator&, f: Fn&, mapper: i64, binary: bool) -> bool {
    if mapper < 0 { return false; }
    let mk = f.known_closures[mapper];
    if !g.hasUnit(mk.unit) { return false; }
    let m .= g.units[mk.unit - 1];
    var used = false;
    var budget: i64 = 128;
    if binary {
        let first, second, rhs = binaryMapperBody(g, m, mk);
        if first == 0 || second == 0 || rhs == 0 { return false; }
        let depth: u32 = if mk.kind == 1 { 1 } else { 0 };
        return isPureNonTrappingPushExpr(g, f, m, peelStreamExpr(m, rhs), first, used, budget, mapper, second, depth);
    }
    if mk.kind == 1 && mk.cap_count <= 1 {
        let fn_body .= m.body(mk.id);
        if !fn_body || !fn_body.is_function || fn_body.runtime || fn_body.exported { return false; }
        let params = m.bodyParameters(fn_body);
        let bound = mk.cap_count as i64;
        if params.len != bound + 1 || (bound == 1 && !isScalarTag(tagOf(g, mk.caps[0].ty))) { return false; }
        if !isPureNonTrappingPushExpr(g, f, m, peelStreamExpr(m, fn_body.root),
            params[bound].binding, used, budget, mapper, if bound == 1 { params[0].binding } else { 0 }, 1) { return false; }
        g.recordInlined(mk.unit, mk.id);
        return true;
    }
    if mk.kind != 2 || m.node(mk.id).tag != core::Tag.closure { return false; }
    let cl = m.closure(mk.id);
    var a = cl.parameter.binding;
    var b: u32 = 0;
    var body = unwrapStreamBody(m, cl.body);
    if m.node(body).tag == core::Tag.suite || m.node(body).tag == core::Tag.block_ {
        let stmts = m.children(body);
        if stmts.len != 2 { return false; }
        let first, second = streamPairBindings(m, stmts[0], a);
        if first == 0 { return false; }
        a = first;
        b = second;
        body = stmts[1];
    }
    return isPureNonTrappingPushExpr(g, f, m, peelStreamExpr(m, body), a, used, budget, mapper, b);
}

// A paired traversal either yields both reads or binds the result of
// one binary mapper and yields that binding.
fn zippedInputs(m: const Module&, item: u32, combined: u32) -> u32, u32, u32 {
    if combined != 0 {
        let bind = m.node(combined);
        if bind.tag != core::Tag.bind || bind.c != 0 || localRef(m, item) != bind.a { return 0, 0, 0; }
        let ok, mapper, left, right = matchCurriedApply2(m, bind.b);
        if !ok { return 0, 0, 0; }
        return left, right, mapper;
    }
    if m.node(item).tag != core::Tag.product { return 0, 0, 0; }
    let pair = m.children(item);
    if pair.len != 2 { return 0, 0, 0; }
    return pair[0], pair[1], 0;
}

// zip and zip_with have already computed the shorter length. The
// array/view-specific producers additionally guard the second read.
fn streamLoopStep(g: Generator&, f: Fn&, m: const Module&, id: u32, info: core::LoopInfo,
    iter: u32, state: u32, back: u32, zip_left: Val&, zip_right: Val&, selection: StreamSelection&) -> u32 {
    var body = unwrapStreamBody(m, info.body);
    var result = back;
    var guard_binding: u32 = 0;
    let inner = unwrapSingleBody(m, body);
    let branch = m.node(inner);
    if info.kind == core::LoopKind.range && branch.tag == core::Tag.if_stmt && branch.c == 0 {
        let merges = m.branchMerges(inner);
        if merges.len != 1 || merges[0].result != back || merges[0].else_binding != state { return 0; }
        let cmp = m.node(branch.a);
        if cmp.tag != core::Tag.scalar || cmp.op != core::Op.less || localRef(m, cmp.a) != iter { return 0; }
        guard_binding = matchLengthReceiverNode(g, f, m, cmp.b);
        if guard_binding == 0 { return 0; }
        result = merges[0].then_binding;
        body = unwrapStreamBody(m, branch.b);
    }
    let n = m.node(body);
    if n.tag != core::Tag.suite && n.tag != core::Tag.block_ { return 0; }
    let stmts = m.children(body);
    let combined = stmts.len == 4;
    let rhs = streamStepStmts(m, if combined { stmts[1..] } else { stmts }, result, id);
    let ok, step, acc, elem = matchCurriedApply2(m, rhs);
    if !ok || !streamField(m, acc, state, "value") { return 0; }
    var used = false;
    var budget: i64 = 128;
    if !combined && guard_binding == 0 && isPureNonTrappingPushExpr(g, f, m, elem, iter, used, budget) {
        selection.consecutive = info.kind == core::LoopKind.range && localRef(m, elem) == iter;
        return step;
    }
    if info.kind != core::LoopKind.range { return 0; }
    let left, right, mapper = zippedInputs(m, elem, if combined { stmts[0] } else { 0 });
    if left == 0 || (mapper != 0 && !pureStreamMapper(g, f, streamClosure(g, f, mapper), true)) { return 0; }
    let l = streamZipRead(g, f, m, left, iter, zip_left);
    let r = streamZipRead(g, f, m, right, iter, zip_right);
    if l == 0 || r == 0 { return 0; }
    if guard_binding != 0 {
        let bound = matchLengthReceiverNode(g, f, m, info.end);
        if !((bound == l && guard_binding == r) || (bound == r && guard_binding == l)) { return 0; }
    }
    return step;
}

fn scalarStreamSource(g: Generator&, f: Fn&, source: Val, id: u32) -> bool {
    let element, err = elementOf(g, f, source.ty, id);
    return err == Error.none && isScalarTag(tagOf(g, element));
}

// A pair of indexed reads alone does not prove that the loop stops at
// the shorter length. Fall back to the original loop if a read may trap
// or a guard may drop items. Keep owner checks inside the nonempty path.
fn guardStreamZip(g: Generator&, f: Fn&, val: Val, end: u32, fallback: u32) {
    var length: u32 = 0;
    if tagOf(g, val.ty) == wasmty::Tag.view {
        length = w(g, val, 3);
    } else {
        let direct = findDirectArrayBySlot(f, w(g, val, 0));
        if direct >= 0 {
            length = f.direct_arrays[direct].len_local;
        } else {
            let _, len = ensureCheckedArray(g, f, val);
            length = len;
        }
    }
    lget(g, end); lget(g, length); op(g, OP_i32_gt_u); br(g, f, OP_br_if, fallback);
}

fn streamTripCount(g: Generator&, source: Val, index: u32, end: u32, ptr_view_step: u32) {
    if ptr_view_step != 0 {
        lget(g, w(g, source, 3));
    } else {
        lget(g, end); lget(g, index); op(g, OP_i32_sub);
        i32Const(g, 0);
        lget(g, end); lget(g, index); op(g, OP_i32_gt_u); op(g, OP_select);
    }
}

// Consume only items that cannot reach the consumer. Leave the last item
// of each upstream take to the loop so it still delivers cancellation.
// A producer can resume with later yields, so preserve any unspent skip.
fn emitStreamSkip(g: Generator&, f: Fn&, state: Val, bounds: const StreamBound[8]&,
    at: u32, trip: u32, index: u32, ptr_view_step: u32, range_step: u32 = 1, range_end: u32 = 0) {
    let count = w(g, state, (at as i64) + 1);
    // Clamp before adding to a nonzero start, including ranges near U32.max.
    let delta = local32(g, f);
    lget(g, trip); lget(g, count);
    lget(g, trip); lget(g, count); op(g, OP_i32_lt_u); op(g, OP_select);
    lset(g, delta);
    for j in 0..at {
        if bounds[j] != StreamBound.take { continue; }
        let limit = w(g, state, (j as i64) + 1);
        // Zero wraps on decrement in a structurally equivalent callback.
        lget(g, limit); i32Const(g, 1); op(g, OP_i32_sub);
        lget(g, delta);
        lget(g, limit); lget(g, delta); op(g, OP_i32_le_u);
        lget(g, limit); i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_and);
        op(g, OP_select); lset(g, delta);
    }
    lget(g, delta);
    let advanced = open(g, f, OP_if_);
    lget(g, index); lget(g, delta);
    let stride = if range_step > 1 { range_step } else { ptr_view_step };
    if stride > 1 { i32Const(g, stride); op(g, OP_i32_mul); }
    op(g, OP_i32_add);
    if range_step > 1 {
        // Only the one-past-last progression value can overflow.
        lget(g, range_end); lget(g, delta); lget(g, trip); op(g, OP_i32_lt_u); op(g, OP_select);
    }
    lset(g, index);
    lget(g, trip); lget(g, delta); op(g, OP_i32_sub); lset(g, trip);
    lget(g, count); lget(g, delta); op(g, OP_i32_sub); lset(g, count);
    i32Const(g, 1); lset(g, w(g, state, 0));
    for j in 0..at {
        let word = w(g, state, (j as i64) + 1);
        if bounds[j] == StreamBound.forward {
            i32Const(g, 1); lset(g, word);
        } else if bounds[j] == StreamBound.take {
            lget(g, word); lget(g, delta); op(g, OP_i32_sub); lset(g, word);
        }
    }
    popCheckedArraysAt(f, advanced);
    close(g, f);
}

// A [T] parameter binds a lazy forwarding closure.
fn capturedDriver(m: const Module&, id: u32, capture: u32) -> u32 {
    let step, seed, body = binaryStreamBody(m, id);
    if body == 0 { return 0; }
    let driver = forwardedDriver(m, body, step, seed);
    if !streamField(m, driver, capture, "drive_steps") { return 0; }
    return driver;
}

// For an existing stream, reuse the captured function only if this
// particular method really passes the step and seed straight through.
fn forwardsCapturedDriver(g: Generator&, m: const Module&, id: u32, capture: u32, ty: Ty) -> bool {
    let driver = capturedDriver(m, id, capture);
    if driver == 0 { return false; }
    let n = m.node(driver);
    let target, known, _ = g.dispatchTargetForReceiver(m, m.typeOf(n.a), ty, m.projection(n.b).field, types::Operator.none);
    if !known || !g.hasUnit(target.unit) || squid_parse_ast::isNoInlineHint(g.units[target.unit - 1].binding(target.binding).capability_parameters.inline_hint) { return false; }
    g.recordInlined(target.unit, target.binding);
    return forwardsStreamDriver(g, target);
}

// Both bound drivers and named helpers can forward source, step and seed.
fn forwardsStreamDriver(g: Generator&, target: BindingRef) -> bool {
    if !g.hasUnit(target.unit) { return false; }
    let m .= g.units[target.unit - 1];
    let body .= m.body(target.binding);
    if !body || !body.is_function || body.runtime { return false; }
    let params = m.bodyParameters(body);
    if params.len != 3 { return false; }
    let driver = forwardedDriver(m, body.root, params[1].binding, params[2].binding);
    return driver != 0 && localRef(m, driver) == params[0].binding;
}

// A transparent pass-through invokes its input once and returns the
// resulting Step unchanged. Neither the seed nor demand is transformed.
fn forwardedDriver(m: const Module&, root: u32, step: u32, seed: u32) -> u32 {
    // A whole-body `return use` is the call itself. A statement binds
    // the result first. Require the exact same value on the way out.
    let id = peelStreamExpr(m, root);
    var visit = m.node(id);
    if visit.tag == core::Tag.suite || visit.tag == core::Tag.block_ {
        let stmts = m.children(id);
        if stmts.len != 2 { return 0; }
        let call = m.node(stmts[0]);
        let ret = m.node(stmts[1]);
        if call.tag != core::Tag.bind || call.c >= 2 || ret.tag != core::Tag.return_ || ret.c != 0 || localRef(m, ret.a) != call.a { return 0; }
        visit = m.node(call.b);
    }
    if visit.tag != core::Tag.apply || localRef(m, visit.b) != seed { return 0; }
    let send = m.node(visit.a);
    if send.tag != core::Tag.apply || localRef(m, send.b) != step { return 0; }
    return send.a;
}

fn singleStreamTraversal(g: Generator&, m: const Module&, root: u32, step: u32, seed: u32) -> bool {
    // A typed stream input forwards input.drive_steps, including any
    // downstream skip. A chain has multiple calls and must retain it.
    let driver = forwardedDriver(m, root, step, seed);
    if driver != 0 {
        if m.node(driver).tag != core::Tag.project { return false; }
        let source = localRef(m, m.node(driver).a);
        return source != 0 && streamField(m, driver, source, "drive_steps");
    }
    let suite = unwrapStreamBody(m, root);
    if m.node(suite).tag != core::Tag.block_ && m.node(suite).tag != core::Tag.suite { return false; }
    let stmts = m.children(suite);
    // A one-generator comprehension wraps the Step to propagate
    // cancellation. The callback must still pass streamYieldTarget.
    if stmts.len != 3 || m.node(stmts[1]).tag != core::Tag.suite { return false; }
    let init = m.node(stmts[0]);
    let ret = m.node(stmts[2]);
    if init.tag != core::Tag.bind || ret.tag != core::Tag.return_ { return false; }
    let start, _ = streamAdapter(g, m, init.b, StreamAdapter.forward);
    if start == 0 || localRef(m, start) != seed { return false; }
    let visit = m.children(stmts[1]);
    if visit.len != 4 { return false; }
    let result = m.node(visit[0]);
    let unpack = m.node(visit[1]);
    let state = m.node(visit[2]);
    let stop = m.node(visit[3]);
    if result.tag != core::Tag.bind || unpack.tag != core::Tag.pattern_bind || localRef(m, unpack.b) != result.a ||
        state.tag != core::Tag.bind || localRef(m, ret.a) != state.a || stop.tag != core::Tag.if_stmt ||
        stop.c != 0 || localRef(m, peelStreamExpr(m, stop.b)) != state.a { return false; }
    let test = m.node(stop.a);
    if test.tag != core::Tag.scalar || test.op != core::Op.not_ || !streamField(m, test.a, state.a, "more") ||
        localRef(m, state.b) == 0 || m.pattern(unpack.a).tag != core::PatternTag.constructor { return false; }
    let call = m.node(result.b);
    if call.tag != core::Tag.apply || localRef(m, call.b) != init.a { return false; }
    let send = m.node(call.a);
    if send.tag != core::Tag.apply || m.node(send.b).tag != core::Tag.closure { return false; }
    let source = m.node(send.a);
    return localRef(m, send.a) != 0 || (source.tag == core::Tag.project && localRef(m, source.a) != 0 &&
        streamField(m, send.a, localRef(m, source.a), "drive_steps"));
}

// A counter may be bypassed only if it cannot be observed afterwards.
// Match the actual Step destructuring and result, including the flag
// used to resume the caller of a producer stopped by its own limit.
fn dropsStreamCounter(g: Generator&, m: const Module&, items: const u32[:], input: u32, limit: bool) -> bool {
    if items.len != 2 { return false; }
    let unpack = m.node(items[0]);
    let ret = m.node(items[1]);
    if unpack.tag != core::Tag.pattern_bind || unpack.c != 0 || localRef(m, unpack.b) != input ||
        ret.tag != core::Tag.return_ || ret.c != 0 { return false; }
    let ctor = m.pattern(unpack.a);
    if ctor.tag != core::PatternTag.constructor || ctor.b == 0 { return false; }
    var payload = ctor.b;
    if m.pattern(payload).tag == core::PatternTag.record_payload { payload = m.pattern(payload).b; }
    if m.pattern(payload).tag != core::PatternTag.product { return false; }
    let fields = m.patternChildren(payload);
    if fields.len != 2 || m.pattern(fields[0]).tag != core::PatternTag.bind ||
        m.pattern(fields[1]).tag != core::PatternTag.product { return false; }
    let pair = m.patternChildren(fields[1]);
    if pair.len != 2 || m.pattern(pair[1]).tag != core::PatternTag.bind { return false; }
    let more, value = streamStepFields(g, m, ret.a);
    if more == 0 || localRef(m, value) != m.pattern(pair[1]).a { return false; }
    let flag = m.pattern(fields[0]).a;
    if !limit { return localRef(m, more) == flag; }
    let check = m.node(more);
    let remaining = m.pattern(pair[0]);
    return check.tag == core::Tag.logical && check.op == core::Op.or_ &&
        localRef(m, check.a) == flag && remaining.tag == core::PatternTag.bind &&
        streamCounterOp(m, check.b, core::Op.equal, remaining.a, 0);
}

// A skip runs its input once with (offset, seed) and discards the
// remaining offset. Count the traversal only for a proven skip step.
fn streamSkipDriver(g: Generator&, m: const Module&, body: const core::Body&, items: const u32[:]) -> bool {
    let params = m.bodyParameters(body);
    if params.len != 4 || items.len != 2 { return false; }
    let run = m.node(items[0]);
    let ret = m.node(items[1]);
    if run.tag != core::Tag.bind || ret.tag != core::Tag.return_ || ret.c != 0 ||
        m.node(ret.a).tag != core::Tag.call { return false; }
    let ok, driver, cb, seed = matchCurriedApply2(m, run.b);
    if !ok || driver != params[0].binding || m.node(cb).tag != core::Tag.closure || m.node(seed).tag != core::Tag.product { return false; }
    let pair = m.children(seed);
    if pair.len != 2 || localRef(m, pair[0]) != params[1].binding || localRef(m, pair[1]) != params[3].binding { return false; }
    let state, item, closure = binaryStreamBody(m, cb);
    if closure == 0 { return false; }
    let step = unwrapStreamBody(m, closure);
    if m.node(step).tag != core::Tag.suite && m.node(step).tag != core::Tag.block_ { return false; }
    let forward, kind = streamCounterTarget(g, m, m.children(step), state, item);
    if kind != StreamBound.skip || forward != params[2].binding { return false; }
    let call = m.call(ret.a);
    if call.arguments.len != 1 || localRef(m, call.arguments[0]) != run.a { return false; }
    let target = recordAliasChain(g, g.resolve(m, call.target));
    if !g.hasUnit(target.unit) || target.binding == 0 { return false; }
    let tm .= g.units[target.unit - 1];
    let drop .= tm.body(target.binding);
    if !drop || !drop.is_function || drop.runtime || tm.bodyParameters(drop).len != 1 ||
        squid_parse_ast::isNoInlineHint(tm.binding(target.binding).capability_parameters.inline_hint) { return false; }
    let root = unwrapStreamBody(tm, drop.root);
    if tm.node(root).tag != core::Tag.block_ && tm.node(root).tag != core::Tag.suite { return false; }
    g.recordInlined(target.unit, target.binding);
    return dropsStreamCounter(g, tm, tm.children(root), tm.bodyParameters(drop)[0].binding, false);
}

// A transparent adapter invokes its driver once with a new callback
// and the incoming seed. A bounded adapter also carries a limit.
fn singleStreamAdapter(g: Generator&, m: const Module&, body: const core::Body&, allow_limit: bool = false) -> bool {
    let params = m.bodyParameters(body);
    if params.len != 4 { return false; }
    let suite = unwrapStreamBody(m, body.root);
    if m.node(suite).tag != core::Tag.suite && m.node(suite).tag != core::Tag.block_ { return false; }
    let stmts = m.children(suite);
    if stmts.len != 3 && (!allow_limit || stmts.len != 5) { return false; }
    let items = m.node(stmts[0]);
    var at = 1;
    if stmts.len == 5 {
        let guard_node = m.node(stmts[1]);
        if guard_node.tag != core::Tag.if_stmt || guard_node.c != 0 ||
            !streamCounterOp(m, guard_node.a, core::Op.equal, params[0].binding, 0) { return false; }
        let exit = m.node(unwrapSingleBody(m, guard_node.b));
        if exit.tag != core::Tag.return_ { return false; }
        let empty, _ = streamAdapter(g, m, exit.a, StreamAdapter.forward);
        if localRef(m, empty) != params[3].binding { return false; }
        at = 2;
    }
    let out = m.node(stmts[at]);
    if items.tag != core::Tag.bind || capturedDriver(m, items.b, params[1].binding) == 0 ||
        out.tag != core::Tag.bind { return false; }
    let ok, driver, cb, seed = matchCurriedApply2(m, out.b);
    if !ok || driver != items.a || m.node(cb).tag != core::Tag.closure { return false; }
    if stmts.len == 3 {
        let ret = m.node(stmts[2]);
        return ret.tag == core::Tag.return_ && ret.c == 0 && localRef(m, ret.a) == out.a && localRef(m, seed) == params[3].binding;
    }
    if m.node(seed).tag != core::Tag.product { return false; }
    let pair = m.children(seed);
    return pair.len == 2 && localRef(m, pair[0]) == params[0].binding && localRef(m, pair[1]) == params[3].binding &&
        dropsStreamCounter(g, m, stmts[3..], out.a, true);
}

// A suffix does not report how many items preceded it. Only move a
// downstream skip across a single traversal. A chain or flat_map needs
// the unspent count for later producers. Stop at opaque calls and lambdas.
fn wholeStreamSkips(g: Generator&, f: Fn&) -> u32 {
    var count: u32 = 0;
    var at = f.inlining_targets_len - 1;
    let bridge = f.inlining_targets[at];
    while at > f.stream_seek_base {
        at -= 1;
        let target = f.inlining_targets[at];
        if target == bridge || forwardsStreamDriver(g, target) { continue; }
        let m .= g.units[target.unit - 1];
        let body .= m.body(target.binding);
        if !body || body.runtime { break; }
        let params = m.bodyParameters(body);
        let suite = unwrapStreamBody(m, body.root);
        if m.node(suite).tag != core::Tag.suite && m.node(suite).tag != core::Tag.block_ { break; }
        let stmts = m.children(suite);
        if streamSkipDriver(g, m, body, stmts) { count += 1; continue; }
        if singleStreamAdapter(g, m, body, true) { continue; }
        // A forwarding helper must delegate once to the same bridge.
        if stmts.len != 2 || (params.len != 3 && params.len != 4) { break; }
        let first = m.node(stmts[0]);
        let ret = m.node(stmts[1]);
        if first.tag != core::Tag.bind || m.node(first.b).tag != core::Tag.call ||
            ret.tag != core::Tag.return_ || ret.c != 0 || localRef(m, ret.a) != first.a { break; }
        let call = m.call(first.b);
        let args = call.arguments;
        if g.resolve(m, call.target) != bridge || args.len != 4 ||
            localRef(m, args[2]) != params[params.len - 2].binding ||
            localRef(m, args[3]) != params[params.len - 1].binding { break; }
    }
    return count;
}

// Match only the protocol bridge:
//   let suffix = source.stream_from offset
//   return use suffix step seed
fn streamSuffixBridge(m: const Module&, root: u32, params: const u32[16]&) -> bool {
    let suite = unwrapStreamBody(m, root);
    if m.node(suite).tag != core::Tag.suite && m.node(suite).tag != core::Tag.block_ { return false; }
    let stmts = m.children(suite);
    if stmts.len != 3 { return false; }
    let suffix = m.node(stmts[0]);
    let result = m.node(stmts[1]);
    let ret = m.node(stmts[2]);
    if suffix.tag != core::Tag.bind || suffix.c != 0 || result.tag != core::Tag.bind || result.c >= 2 ||
        ret.tag != core::Tag.return_ || localRef(m, ret.a) != result.a { return false; }
    let call = m.node(suffix.b);
    if call.tag != core::Tag.apply || !streamField(m, call.a, params[1], "stream_from") ||
        localRef(m, call.b) != params[0] { return false; }
    let ok, driver, step, seed = matchCurriedApply2(m, result.b);
    return ok && driver == suffix.a && localRef(m, step) == params[2] && localRef(m, seed) == params[3];
}

fn prepareStreamSuffix(g: Generator&, f: Fn&, root: u32, params: const u32[16]&, after: Ty, slot: u32, exit: u32) -> Error {
    let offset, _ = bindGet(g, f, params[0]);
    let source, _ = bindGet(g, f, params[1]);
    if offset.ty != wasmty::u32_ || tagOf(g, source.ty) == wasmty::Tag.function ||
        !streamSuffixBridge(g.units[f.unit - 1], root, params) { return Error.none; }
    let seed, _ = bindGet(g, f, params[3]);
    if seed.len == 0 || isShadowVal(g, seed) || g.types.stepPayload(after) != seed.ty { return Error.none; }
    var available = wholeStreamSkips(g, f);
    if available == 0 { return Error.none; }
    var bounds: StreamBound[8] = [StreamBound.forward; 8];
    var depth: u32 = 0;
    let first = streamClosure(g, f, params[2]);
    var selection = StreamSelection {};
    let _ = matchStreamPipeline(g, f, first, seed.ty, seed.len, bounds, depth, selection);
    var prefix: u32 = 0;
    for i in 0..depth {
        if available == 0 { break; }
        if bounds[i] == StreamBound.skip {
            prefix = i + 1;
            available -= 1;
        }
    }
    if prefix == 0 { return Error.none; }
    let layout, err = g.types.layout(after);
    if err != Error.none || layout.len != seed.len + 1 { return Error.none; }

    // Only the offset and counters are mutable. Copy each independently,
    // since the caller may use the same local for several of them.
    let index = local32(g, f);
    lget(g, w(g, offset, 0)); lset(g, index);
    let more = constLocal(g, f, 0);
    let start = g.s.words.len as u32;
    g.s.words.push(more);
    for i in 0..seed.len {
        var word = w(g, seed, i);
        if i < prefix {
            let counter = local32(g, f);
            lget(g, word); lset(g, counter);
            word = counter;
        }
        g.s.words.push(word);
    }
    let state = Val { after, start, seed.len + 1 };
    let trip = local32(g, f);
    i32Const(g, 0xffffffff); lget(g, index); op(g, OP_i32_sub); lset(g, trip);
    for i in 0..prefix {
        if bounds[i] != StreamBound.skip { continue; }
        let count = w(g, state, (i as i64) + 1);
        for j in 0..i {
            if bounds[j] != StreamBound.take { continue; }
            let limit = w(g, state, (j as i64) + 1);
            // The entire window is discarded. Return the exhausted take
            // state without opening the producer or evaluating a mapper.
            lget(g, count); lget(g, limit); op(g, OP_i32_ge_u);
            lget(g, limit); i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_and);
            let empty = open(g, f, OP_if_);
            // The producer loop reads the nested Step.more flag when
            // unwinding each forwarding traversal above the exhausted take.
            for k in 0..j {
                if bounds[k] == StreamBound.forward { i32Const(g, 0); lset(g, w(g, state, (k as i64) + 1)); }
            }
            i32Const(g, 0); lset(g, limit);
            i32Const(g, 0); lset(g, more);
            let delivered = deliver(g, f, state, slot, root);
            if delivered != Error.none { return delivered; }
            br(g, f, OP_br, exit);
            popCheckedArraysAt(f, empty);
            close(g, f);
        }
        // A combined offset may exceed U32.max. Let the original callback
        // consume any residual prefix, even for streams longer than U32.max.
        emitStreamSkip(g, f, state, bounds, i, trip, index, 0);
    }
    bindPut(g, f, params[0], valOf1(g, wasmty::u32_, index));
    bindPut(g, f, params[3], Val { seed.ty, start + 1, seed.len });
    reportDecision(g, f, root, "stream", "proven", "stream_seek");
    return Error.none;
}

// Advance to the first match and return the number of skipped indices.
fn seekResidue(g: Generator&, f: Fn&, selection: const StreamSelection&, index: u32, trip: u32) -> u32 {
    let d = selection.stride;
    let r = selection.residue;
    let rem = local32(g, f);
    let lead = local32(g, f);
    lget(g, index); i32Const(g, d); op(g, OP_i32_rem_u); lset(g, rem);
    // lead = (r - index % d) mod d. Clamp before adding to index.
    i32Const(g, r); lget(g, rem); op(g, OP_i32_sub);
    i32Const(g, d); i32Const(g, 0);
    lget(g, rem); i32Const(g, r); op(g, OP_i32_gt_u); op(g, OP_select);
    op(g, OP_i32_add); lset(g, lead);
    lget(g, lead); lget(g, trip);
    lget(g, lead); lget(g, trip); op(g, OP_i32_lt_u); op(g, OP_select); lset(g, lead);
    lget(g, index); lget(g, lead); op(g, OP_i32_add); lset(g, index);
    return lead;
}

// Only the bound U32 and literals may decide which iterations to skip.
// The false path of the sole if statement leaves every carry untouched.
fn guardedRange(m: const Module&, info: core::LoopInfo, selection: StreamSelection&) -> bool {
    if info.pattern == 0 { return false; }
    let pat = m.pattern(info.pattern);
    if pat.tag != core::PatternTag.bind || pat.a == 0 { return false; }
    let body = unwrapSingleBody(m, info.body);
    if body == 0 { return false; }
    let branch = m.node(body);
    if branch.tag != core::Tag.if_stmt || branch.c != 0 { return false; }
    return residueFilter(m, pat.a, m.node(branch.a), selection) && selection.stride > 1;
}

// Restrict the loop to the matching interval or progression. The start and
// exclusive end stay physical U32 values, while trip now counts matches.
fn selectStreamRange(g: Generator&, f: Fn&, selection: const StreamSelection&, index: u32, end: u32&, trip: u32) {
    let cmp = selection.comparison;
    if cmp != core::Op.none {
        let limit = if selection.from_local { selection.threshold } else { constLocal(g, f, selection.threshold) };
        var successor = limit;
        if cmp == core::Op.less_equal || cmp == core::Op.greater || cmp == core::Op.equal {
            // U32.max cannot itself occur in a half-open U32 range.
            successor = local32(g, f);
            lget(g, limit); lget(g, limit); i32Const(g, 0xffffffff); op(g, OP_i32_ne);
            op(g, OP_i32_add); lset(g, successor);
        }
        if cmp == core::Op.greater || cmp == core::Op.greater_equal || cmp == core::Op.equal {
            let start = if cmp == core::Op.greater { successor } else { limit };
            lget(g, start); lget(g, index);
            lget(g, start); lget(g, index); op(g, OP_i32_gt_u); op(g, OP_select); lset(g, index);
        }
        if cmp == core::Op.less || cmp == core::Op.less_equal || cmp == core::Op.equal {
            let stop = if cmp == core::Op.less { limit } else { successor };
            // The original end can be a caller's local.
            lget(g, stop); lget(g, end);
            lget(g, stop); lget(g, end); op(g, OP_i32_lt_u); op(g, OP_select);
            end = local32(g, f); lset(g, end);
        }
        streamTripCount(g, neverVal(), index, end, 0); lset(g, trip);
    } else if selection.stride > 1 {
        let d = selection.stride;
        let lead = seekResidue(g, f, selection, index, trip);
        lget(g, trip); lget(g, lead); op(g, OP_i32_sub); lset(g, trip);
        // Round up without forming trip + d - 1, which can overflow.
        lget(g, trip); i32Const(g, d); op(g, OP_i32_div_u);
        lget(g, trip); i32Const(g, d); op(g, OP_i32_rem_u);
        i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_add); lset(g, trip);
    }
}

// The type that is in memory for `ty`: types with one constructor add nothing to what they hold.
fn heldType(g: Generator&, ty: Ty) -> Ty {
    var held = ty;
    for _ in 0..8 {
        if tagOf(g, held) != wasmty::Tag.nominal { return held; }
        let cases, err = g.types.variants(held);
        if err != Error.none { g.dropFailure(); return held; }
        if cases.len != 1 { return held; }
        held = g.types.variant_payloads[cases.payloads];
    }
    return held;
}

// What `id` holds, if all it does is to put a value in types with one
// constructor, there or in a function like `from_number`.
fn heldValue(g: Generator&, unit: const Module&, id: u32) -> u32 {
    var at = id;
    for _ in 0..8 {
        let n = unit.node(at);
        if n.tag == core::Tag.construct {
            if n.b == 0 || hasConstructorInvariants(g, unit, unit.typeOf(at), unit.constructor(n.a).tag) { return at; }
            at = n.b;
            continue;
        }
        if n.tag != core::Tag.call { return at; }
        let call = unit.call(at);
        let target = g.resolve(unit, call.target);
        if call.arguments.len != 1 || !g.hasUnit(target.unit) { return at; }
        let tm .= g.units[target.unit - 1];
        let body .= tm.body(target.binding);
        if !body || !body.is_function { return at; }
        let params = tm.bodyParameters(body);
        let root = unwrapSingleBody(tm, body.root);
        if params.len != 1 || root == 0 { return at; }
        var inner = scratchReturned(tm, root);
        for _ in 0..8 {
            let c = tm.node(inner);
            if c.tag != core::Tag.construct || c.b == 0 || hasConstructorInvariants(g, tm, tm.typeOf(inner), tm.constructor(c.a).tag) { break; }
            inner = c.b;
        }
        if localRef(tm, inner) != params[0].binding { return at; }
        g.recordInlined(target.unit, target.binding);
        at = call.arguments[0];
    }
    return at;
}

// A single push of each input in order has the same layout as extend.
// Accept either a bound element or an unchanged index from 0..xs.length.
// A mapper, cancellation, conditional or additional work prevents copying.
fn tryEmitAppendSource(g: Generator&, f: Fn&, id: u32, info: core::LoopInfo, iteration: Vals,
    outgoing: Vals, input: Val) -> bool, Error {
    if info.carries.len != 1 || info.pattern == 0 || f.append_slot != 0xffffffff { return false, Error.none; }
    let m .= g.units[f.unit - 1];
    let c = m.loopCarries(id)[0];
    let pat = m.pattern(info.pattern);
    if c.backedge == 0 || pat.tag != core::PatternTag.bind || pat.a == 0 { return false, Error.none; }
    let state = g.s.vals[iteration.start];
    var dst = state;
    var item: u32 = 0;
    let stepped = tagOf(g, state.ty) == wasmty::Tag.nominal;
    if stepped {
        if state.len != 3 { return false, Error.none; }
        let payload = g.types.stepPayload(state.ty);
        if payload == 0 || tagOf(g, payload) != wasmty::Tag.array { return false, Error.none; }
        let body = unwrapStreamBody(m, info.body);
        if body == 0 || (m.node(body).tag != core::Tag.suite && m.node(body).tag != core::Tag.block_) { return false, Error.none; }
        let rhs = streamStepStmts(m, m.children(body), c.backedge, id);
        let ok, step, acc, elem = matchCurriedApply2(m, rhs);
        if !ok || !streamField(m, acc, c.iteration, "value") { return false, Error.none; }
        item = elem;
        let idx = streamClosure(g, f, step);
        if idx < 0 || !streamPush(g, f.known_closures[idx], payload) { return false, Error.none; }
        dst = Val { payload, state.start + 1, 2 };
    } else {
        if tagOf(g, dst.ty) != wasmty::Tag.array { return false, Error.none; }
        let stmt = unwrapSingleBody(m, info.body);
        if stmt == 0 { return false, Error.none; }
        let bind = m.node(stmt);
        if bind.tag != core::Tag.bind || bind.c >= 2 || bind.a != c.backedge { return false, Error.none; }
        var same: u32[64] = [0; 64];
        same[0] = c.iteration;
        let matched, pushed = matchPushOnSet(g, m, dst.ty, bind.b, same, 1);
        if !matched { return false, Error.none; }
        item = heldValue(g, m, pushed);
    }
    var source = input;
    var receiver = info.first;
    if info.kind == core::LoopKind.range {
        if m.node(info.first).tag != core::Tag.constant { return false, Error.none; }
        let node, value = fullTraversal(g, f, m, info.end, pat.a, item);
        if node == 0 { return false, Error.none; }
        if !isConstIntVal(m, info.first, 0) { return false, Error.none; }
        receiver = node;
        source = value;
    } else if localRef(m, item) != pat.a { return false, Error.none; }
    if tagOf(g, source.ty) != wasmty::Tag.view && tagOf(g, source.ty) != wasmty::Tag.array { return false, Error.none; }
    let source_da = findDirectArrayBySlot(f, w(g, source, 0));
    if source_da >= 0 && isDirectNonAos(f.direct_arrays[source_da]) { return false, Error.none; }
    let element = heldType(g, g.types.node(dst.ty).a);
    if !isScalarTag(tagOf(g, element)) || element != heldType(g, g.types.node(source.ty).a) ||
        findDirectArrayBySlot(f, w(g, dst, 0)) >= 0 { return false, Error.none; }
    let out = g.s.vals[outgoing.start];
    let err = copy(g, f, state, out, id);
    if err != Error.none { return false, err; }
    let length, lerr = lengthOf(g, f, source, id);
    if lerr != Error.none { return false, lerr; }
    lget(g, length);
    let nonempty = open(g, f, OP_if_);
    let _, cerr = emitArrayExtend(g, f, dst, source, m.typeOf(receiver), id, false, length, true, f.fresh_loop == squid_direct_emit::key64(f.unit, id) && !stepped);
    if cerr != Error.none { return false, cerr; }
    if stepped { i32Const(g, 1); lset(g, w(g, out, 0)); }
    popCheckedArraysAt(f, nonempty);
    close(g, f);
    reportDecision(g, f, id, "loop", "proven", "append_source");
    return true, Error.none;
}

// Follow the value carried to the next iteration. A conditional yield
// leaves it unchanged on the path that did not call the consumer.
recursive fn cursorPush(m: const Module&, body: u32, state: u32, back: u32, depth: u32) -> u32, u32 {
    if depth > 16 || back == 0 { return 0, 0; }
    let root = unwrapStreamBody(m, body);
    if m.node(root).tag != core::Tag.suite && m.node(root).tag != core::Tag.block_ { return 0, 0; }
    let stmts = m.children(root);
    for id, at in stmts {
        let n = m.node(id);
        if n.tag == core::Tag.if_stmt {
            for join in m.branchMerges(id) {
                if join.result != back { continue; }
                if join.else_binding == state { return cursorPush(m, n.b, state, join.then_binding, depth + 1); }
                if n.c != 0 && join.then_binding == state { return cursorPush(m, n.c, state, join.else_binding, depth + 1); }
                return 0, 0;
            }
        }
        if n.tag != core::Tag.bind || at + 3 > stmts.len { continue; }
        let rhs, _, _ = streamAdvance(m, stmts[at..at + 3], back, false);
        if rhs == 0 { continue; }
        let ok, step, acc, _ = matchCurriedApply2(m, rhs);
        if ok && streamField(m, acc, state, "value") { return rhs, step; }
    }
    return 0, 0;
}

// Every backedge keeps the same array or appends to it through a
// single known consumer. No other code can resize the carried array.
fn streamCursor(g: Generator&, f: Fn&, id: u32, info: core::LoopInfo, iteration: Vals) -> u32, Val {
    if info.kind == core::LoopKind.update_ || mayFork(g, f) || f.append_slot != 0xffffffff { return 0, neverVal(); }
    let m .= g.units[f.unit - 1];
    for carry, ci in m.loopCarries(id) {
        let state = g.s.vals[iteration.start + ci];
        if carry.backedge == 0 || state.len != 3 { continue; }
        let payload = g.types.stepPayload(state.ty);
        if payload == 0 || tagOf(g, payload) != wasmty::Tag.array { continue; }
        let push, step = cursorPush(m, info.body, carry.iteration, carry.backedge, 0);
        if push == 0 { continue; }
        let idx = streamClosure(g, f, step);
        if idx < 0 || !streamPush(g, f.known_closures[idx], payload) { continue; }
        var budget: i64 = 512;
        if bodyHasContinueForLoop(m, info.body, id, budget) { return 0, neverVal(); }
        return push, state;
    }
    return 0, neverVal();
}

fn prepareStreamCursor(g: Generator&, f: Fn&, id: u32, state: Val) -> bool {
    if state.ty == wasmty::never { return false; }
    f.append_slot = w(g, state, 1);
    f.append_generation = w(g, state, 2);
    f.append_base = local32(g, f);
    f.append_entry = local32(g, f);
    f.append_length = local32(g, f);
    f.append_limit = local32(g, f);
    // An empty cursor takes the normal checked push on its first yield.
    i32Const(g, 0); ltee(g, f.append_length); lset(g, f.append_limit);
    reportDecision(g, f, id, "loop", "proven", "stream_push");
    return true;
}

// `#[f x | x <- xs]` has as many elements as `xs`, so the array gets its size
// at once, and no push needs to look whether there is room.
fn prepareCollect(g: Generator&, f: Fn&, id: u32, info: core::LoopInfo, state: Val, source: Val, index: u32, end: u32, ptr_view_step: u32) -> bool {
    let slot = w(g, state, 0);
    let gen = w(g, state, 1);
    // Worker handles carry (entry, entry) or (base, length) instead of a (slot, gen) pair.
    if info.kind != core::LoopKind.array || !knownMutable(g, f, state) ||
        slot == gen || findDirectArrayBySlot(f, slot) >= 0 ||
        findWorkerM(g, f, slot, gen) >= 0 || findWorkerR(g, f, slot, gen) >= 0 { return false; }
    let m .= g.units[f.unit - 1];
    let c = m.loopCarries(id)[0];
    if onlyPush(g, m, info.body, state.ty, c.iteration, c.backedge) == 0 { return false; }
    let item, eerr = elementOf(g, f, state.ty, id);
    if eerr != Error.none { return false; }
    let size, serr = stride(g, f, item, id);
    if serr != Error.none || size == 0 || size > 65536 { return false; }
    let trip = local32(g, f);
    streamTripCount(g, source, index, end, ptr_view_step);
    lset(g, trip);
    collectInto(g, f, w(g, state, 0), w(g, state, 1), trip, size, f.fresh_loop == squid_direct_emit::key64(f.unit, id));
    reportDecision(g, f, id, "capacity", "proven", "collect");
    return true;
}

// Make room for `trip` more elements, which are then all pushed.
fn collectInto(g: Generator&, f: Fn&, slot: u32, gen: u32, trip: u32, size: u32, fresh: bool = false) {
    let cg = findCheckedGrow(f, slot, gen);
    lget(g, trip);
    let nonempty = open(g, f, OP_if_);
    let entry = local32(g, f);
    let length = local32(g, f);
    let base = local32(g, f);
    if cg >= 0 {
        lget(g, checkedEntry(g, f, cg));
        ltee(g, entry);
    } else {
        lget(g, slot); lget(g, gen); callf(g, g.runtime_().check); ltee(g, entry);
    }
    if fresh {
        op(g, OP_drop);
        i32Const(g, 0); lset(g, length);
        fillFreshArray(g, f, entry, trip, size);
    } else {
        loadI32(g, rt::entry_length); lset(g, length);
        // Include previous yields. Reject wraparound before reserve checks the
        // element and byte limits and establishes mutability.
        lget(g, trip); i32Const(g, rt::max_elements); op(g, OP_i32_gt_u); trap(g, f);
        lget(g, slot); lget(g, gen);
        lget(g, length); lget(g, trip); op(g, OP_i32_add);
        i32Const(g, size); callf(g, g.runtime_().reserve);
    }
    lget(g, entry); loadI32(g, rt::entry_base); lset(g, base);
    popCheckedArraysAt(f, nonempty);
    close(g, f);
    if fresh {
        // A freshly allocated collection cannot alias any live array, view, or boxed field.
        invalidateCheckedSlot(f, slot, gen, true);
    } else {
        let keep_borrows = !f.exported && !(g.s.has_rt && mayFork(g, f)) && g.s.handle_cells_len == f.handle_cells_base &&
            f.handler_state.len == 0 && f.evidence_context == 0;
        invalidateCheckedArrayState(f, true, keep_borrows);
        if keep_borrows && f.checked_views_len != 0 {
            var vout: i64 = 0;
            for vi in 0..f.checked_views_len {
                let ve = f.checked_views[vi];
                if !(ve.slot == slot && ve.generation == gen) {
                    f.checked_views[vout] = ve;
                    vout += 1;
                }
            }
            f.checked_views_len = vout;
        }
    }
    f.append_slot = slot;
    f.append_generation = gen;
    f.append_entry = entry;
    f.append_base = base;
    f.append_length = length;
}

// The return value tells the caller whether to clear a cached append slot.
// Seeking is independent of that cache and also works for other consumers.
fn prepareStreamLoop(g: Generator&, f: Fn&, id: u32, info: core::LoopInfo, iteration: Vals,
    source: Val, index: u32, end: u32&, ptr_view_step: u32, range_step: u32&, allow_collect: bool = true) -> bool {
    if mayFork(g, f) || f.append_slot != 0xffffffff || info.pattern == 0 ||
        (info.kind != core::LoopKind.range && info.kind != core::LoopKind.array) { return false; }
    if info.kind == core::LoopKind.array && tagOf(g, source.ty) != wasmty::Tag.array &&
        tagOf(g, source.ty) != wasmty::Tag.view { return false; }
    let m .= g.units[f.unit - 1];
    let carries = m.loopCarries(id);
    if carries.len != 1 || carries[0].backedge == 0 { return false; }
    let state = g.s.vals[iteration.start];
    if state.len < 2 { return false; }
    if tagOf(g, state.ty) == wasmty::Tag.array { return allow_collect && prepareCollect(g, f, id, info, state, source, index, end, ptr_view_step); }
    let payload = g.types.stepPayload(state.ty);
    if payload == 0 { return false; }
    let pat = m.pattern(info.pattern);
    if pat.tag != core::PatternTag.bind { return false; }
    var left = neverVal();
    var right = neverVal();
    var selection = StreamSelection {};
    let step = streamLoopStep(g, f, m, id, info, pat.a, carries[0].iteration, carries[0].backedge, left, right, selection);
    if step == 0 { return false; }
    var bounds: StreamBound[8] = [StreamBound.forward; 8];
    var wrappers: u32 = 0;
    if !allow_collect { selection.consecutive = false; }
    var ty = matchStreamPipeline(g, f, streamClosure(g, f, step), payload, state.len - 1, bounds, wrappers, selection);
    var seekable = hasStreamSkip(bounds, wrappers);
    if selection.at != 0xffffffff && !hasStreamSkip(bounds, wrappers, selection.at) {
        // Keep the existing collection path unless we can seek in the matches.
        selection.at = 0xffffffff;
        ty = 0;
    }
    let zipped = left.ty != wasmty::never;
    if seekable && zipped {
        seekable = scalarStreamSource(g, f, left, id) && scalarStreamSource(g, f, right, id);
    } else if seekable && info.kind == core::LoopKind.array {
        seekable = scalarStreamSource(g, f, source, id);
    }
    if !seekable && (!allow_collect || ty == 0) { return false; }
    let trip = local32(g, f);
    if seekable {
        streamTripCount(g, source, index, end, ptr_view_step);
        lset(g, trip);
        var fallback: u32 = 0;
        if zipped {
            fallback = open(g, f, OP_block);
            lget(g, trip); op(g, OP_i32_eqz); br(g, f, OP_br_if, fallback);
            guardStreamZip(g, f, left, end, fallback);
            guardStreamZip(g, f, right, end, fallback);
        }
        for i in 0..wrappers {
            if i == selection.at {
                // Even if every item is rejected, a nonempty traversal
                // returns continue_with through the surrounding Steps.
                for j in 0..(i + 1) {
                    if j != 0 && bounds[j - 1] != StreamBound.forward { continue; }
                    let more = w(g, state, j);
                    i32Const(g, 1); lget(g, more); lget(g, trip); op(g, OP_select); lset(g, more);
                }
                selectStreamRange(g, f, selection, index, end, trip);
                range_step = selection.stride;
                reportDecision(g, f, id, "loop", "proven", "stream_filter_seek");
            }
            if bounds[i] == StreamBound.skip {
                emitStreamSkip(g, f, state, bounds, i, trip, index, ptr_view_step, range_step, end);
            }
        }
        if zipped {
            popCheckedArraysAt(f, fallback);
            close(g, f);
        }
        reportDecision(g, f, id, "loop", "proven", "stream_skip");
    }
    // A skip also changes the remaining length and any upstream take
    // counters. Reserve from this updated state for the ordinary loop.
    if !allow_collect || ty == 0 { return false; }
    let item, eerr = elementOf(g, f, ty, id);
    if eerr != Error.none { return false; }
    if tagOf(g, item) == wasmty::Tag.tuple {
        let pair = g.types.tupleItems(item);
        if pair.len != 2 || !isScalarTag(tagOf(g, pair[0])) || !isScalarTag(tagOf(g, pair[1])) { return false; }
    } else if !isScalarTag(tagOf(g, item)) { return false; }
    let size, serr = stride(g, f, item, id);
    if serr != Error.none || size == 0 { return false; }
    let slot = w(g, state, (wrappers as i64) + 1);
    let gen = w(g, state, (wrappers as i64) + 2);
    if slot == gen || findDirectArrayBySlot(f, slot) >= 0 ||
        findWorkerM(g, f, slot, gen) >= 0 || findWorkerR(g, f, slot, gen) >= 0 { return false; }
    if seekable { lget(g, trip); }
    else { streamTripCount(g, source, index, end, ptr_view_step); }
    for i in 0..wrappers {
        if bounds[i] == StreamBound.forward { continue; }
        let count = w(g, state, (i as i64) + 1);
        lset(g, trip);
        if bounds[i] == StreamBound.skip {
            lget(g, trip); lget(g, count); op(g, OP_i32_sub);
            i32Const(g, 0);
            lget(g, trip); lget(g, count); op(g, OP_i32_gt_u); op(g, OP_select);
        } else {
            // take 0 never invokes the source. A structurally equivalent
            // callback entered with zero would wrap on its first decrement.
            lget(g, count); lget(g, trip);
            lget(g, count); lget(g, trip); op(g, OP_i32_lt_u);
            lget(g, count); i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_and); op(g, OP_select);
        }
    }
    lset(g, trip);
    collectInto(g, f, slot, gen, trip, size);
    reportDecision(g, f, id, "capacity", "proven", "stream_collect");
    return true;
}

// Only a primitive operation or a dispatch that resolves to its exact
// primitive alias can be reassociated. A user method can have effects.
fn streamOp(g: Generator&, m: const Module&, id: u32, operand: Ty = wasmty::u32_) -> core::Op {
    let n = m.node(id);
    let associated = n.tag == core::Tag.associated;
    if !associated && n.tag != core::Tag.scalar { return core::Op.none; }
    let member = if associated { n.c } else { 0 };
    let machine, alias, ok = resolveSparkScalarOp(g, m, n.op, member, associated || n.c == 1, operand);
    if !ok || machine == core::Op.none { return core::Op.none; }
    if alias.binding != 0 { g.recordInlined(alias.unit, alias.binding); }
    return machine;
}

// Peel at most one iter.fold adapter forwarding both arguments unchanged.
fn unwrapStreamFold(g: const Generator&, f: const Fn&, index: i64) -> i64 {
    if index < 0 { return -1; }
    let kc .= f.known_closures[index];
    if kc.cap_count == 0 { return index; }
    if kc.kind != 2 || kc.cap_count != 1 || !g.hasUnit(kc.unit) { return -1; }
    let m .= g.units[kc.unit - 1];
    let acc, x, body = binaryStreamBody(m, kc.id);
    if body == 0 { return -1; }
    let root = unwrapStreamBody(m, body);
    let n = m.node(root);
    if n.tag != core::Tag.suite && n.tag != core::Tag.block_ { return -1; }
    let stmts = m.children(root);
    if stmts.len != 2 { return -1; }
    let bind = m.node(stmts[0]);
    if bind.tag != core::Tag.bind || bind.c >= 2 || m.node(stmts[1]).tag != core::Tag.return_ ||
        localRef(m, peelStreamExpr(m, stmts[1])) != bind.a { return -1; }
    let ok, cap, a, b = matchCurriedApply2(m, bind.b);
    if !ok || localRef(m, a) != acc || localRef(m, b) != x { return -1; }
    return lookupCapKC(g, f, kc, cap);
}

// A prefix scan can only reassociate a capture-free addition or XOR of its inputs.
fn scanOp(g: Generator&, f: const Fn&, index: i64, pushes: bool = false) -> core::Op {
    if index < 0 { return core::Op.none; }
    let kc .= f.known_closures[index];
    if kc.kind != 2 || kc.cap_count != 0 || !g.hasUnit(kc.unit) { return core::Op.none; }
    let m .= g.units[kc.unit - 1];
    var a, b, body = binaryStreamBody(m, kc.id);
    let expr = streamUpdate(g, m, body, a, b, pushes);
    if expr == 0 { return core::Op.none; }
    let op_ = streamOp(g, m, expr);
    if op_ != core::Op.add && op_ != core::Op.bit_xor { return core::Op.none; }
    let left = localRef(m, m.node(expr).a);
    let right = localRef(m, m.node(expr).b);
    if (left == a && right == b) || (left == b && right == a) { return op_; }
    return core::Op.none;
}

// Match (state, acc) -> x -> (next, reduce acc next), where next = scan state x.
fn matchStreamScan(g: Generator&, f: const Fn&, step: u32, pushes: bool) -> core::Op, core::Op {
    let index = streamClosure(g, f, step);
    if index < 0 { return core::Op.none, core::Op.none; }
    let kc .= f.known_closures[index];
    if kc.kind != 2 || !g.hasUnit(kc.unit) { return core::Op.none, core::Op.none; }
    let m .= g.units[kc.unit - 1];
    let pair, x, body = binaryStreamBody(m, kc.id);
    if body == 0 { return core::Op.none, core::Op.none; }
    let root = unwrapStreamBody(m, body);
    let n = m.node(root);
    if n.tag != core::Tag.suite && n.tag != core::Tag.block_ { return core::Op.none, core::Op.none; }
    let stmts = m.children(root);
    if stmts.len != 4 { return core::Op.none, core::Op.none; }
    let unpack = m.node(stmts[0]);
    let scan = m.node(stmts[1]);
    let reduce = m.node(stmts[2]);
    if unpack.tag != core::Tag.pattern_bind || unpack.c != 0 || localRef(m, unpack.b) != pair ||
        scan.tag != core::Tag.bind || scan.c >= 2 || reduce.tag != core::Tag.bind || reduce.c >= 2 ||
        m.node(stmts[3]).tag != core::Tag.return_ { return core::Op.none, core::Op.none; }
    let result = peelStreamExpr(m, stmts[3]);
    if m.pattern(unpack.a).tag != core::PatternTag.product || result == 0 { return core::Op.none, core::Op.none; }
    let inputs = m.patternChildren(unpack.a);
    if inputs.len != 2 { return core::Op.none, core::Op.none; }
    if pushes {
        let a, b = streamAdapter(g, m, result, StreamAdapter.keep);
        if localRef(m, a) != scan.a || localRef(m, b) != reduce.a { return core::Op.none, core::Op.none; }
    } else {
        if m.node(result).tag != core::Tag.product { return core::Op.none, core::Op.none; }
        let outputs = m.children(result);
        if outputs.len != 2 || localRef(m, outputs[0]) != scan.a ||
            localRef(m, outputs[1]) != reduce.a { return core::Op.none, core::Op.none; }
    }
    let state = m.pattern(inputs[0]);
    let acc = m.pattern(inputs[1]);
    if state.tag != core::PatternTag.bind || acc.tag != core::PatternTag.bind { return core::Op.none, core::Op.none; }
    let fok, func, fa, fb = matchCurriedApply2(m, scan.b);
    let rok, reducer, ra, rb = matchCurriedApply2(m, reduce.b);
    if !fok || !rok || localRef(m, fa) != state.a || localRef(m, fb) != x ||
        localRef(m, ra) != acc.a || localRef(m, rb) != scan.a { return core::Op.none, core::Op.none; }
    let scan_idx = lookupCapKC(g, f, kc, func);
    let reduce_idx = unwrapStreamFold(g, f, lookupCapKC(g, f, kc, reducer));
    if scan_idx < 0 || reduce_idx < 0 { return core::Op.none, core::Op.none; }
    let scan_op = scanOp(g, f, scan_idx);
    if scan_op == core::Op.none { return core::Op.none, core::Op.none; }
    return scan_op, scanOp(g, f, reduce_idx, pushes);
}

// zip_with supplies the first stage directly. The same vector checker
// used by a tuple mapper verifies the expression before any code is emitted.
fn binaryStreamStage(g: Generator&, f: Fn&, mapper: u32, reduction: StreamReduction&) -> bool {
    let index = streamClosure(g, f, mapper);
    if index < 0 { return false; }
    let kc = f.known_closures[index];
    if kc.cap_count != 0 || !g.hasUnit(kc.unit) || tagOf(g, kc.full_ty) != wasmty::Tag.function { return false; }
    let signature = g.types.node(kc.full_ty);
    if signature.a != wasmty::u32_ || tagOf(g, signature.b) != wasmty::Tag.function { return false; }
    let tail = g.types.node(signature.b);
    if tail.a != wasmty::u32_ || tail.b != wasmty::u32_ { return false; }
    let m .= g.units[kc.unit - 1];
    let first, second, body = binaryMapperBody(g, m, kc);
    if first == 0 || second == 0 || body == 0 { return false; }
    let ty = if kc.kind == 1 { m.binding(kc.id).ty } else { m.typeOf(kc.id) };
    var env = kc.lambda_env;
    g.types.match_(m, ty, kc.full_ty, env);
    reduction.stages[0] = StreamStage {
        unit: kc.unit, param: first, second: second, expr: peelStreamExpr(m, body), env: env,
    };
    reduction.count = 1;
    return true;
}

fn streamMapStage(g: Generator&, f: Fn&, f_kc: i64, pair: bool, input: Ty, reduction: StreamReduction&) -> bool {
    if f_kc < 0 { return false; }
    let hop = reduction.count;
    let fk = f.known_closures[f_kc];
    if fk.cap_count != 0 || !g.hasUnit(fk.unit) { return false; }
    let fm .= g.units[fk.unit - 1];
    let param, mapper, param_ty = unaryClosureBody(fm, fk);
    if param == 0 || mapper == 0 { return false; }
    // The vector lanes are U32 throughout. Check the specialized
    // signature before filling in a generic mapper's result type.
    if tagOf(g, fk.full_ty) != wasmty::Tag.function { return false; }
    let signature = g.types.node(fk.full_ty);
    if signature.b != wasmty::u32_ { return false; }
    var first = param;
    var second: u32 = 0;
    var value = mapper;
    if pair {
        if tagOf(g, signature.a) != wasmty::Tag.tuple { return false; }
        let items = g.types.tupleItems(signature.a);
        if items.len != 2 || items[0] != wasmty::u32_ || items[1] != wasmty::u32_ { return false; }
        let n = fm.node(mapper);
        if n.tag != core::Tag.suite && n.tag != core::Tag.block_ { return false; }
        let stmts = fm.children(mapper);
        if stmts.len != 2 { return false; }
        first, second = streamPairBindings(fm, stmts[0], param);
        if first == 0 { return false; }
        value = peelStreamExpr(fm, stmts[1]);
        if value == 0 { return false; }
    } else if signature.a != (if hop == 0 { input } else { wasmty::u32_ }) {
        return false;
    }
    if fk.kind == 1 {
        if squid_parse_ast::isNoInlineHint(fm.binding(fk.id).capability_parameters.inline_hint) { return false; }
        g.recordInlined(fk.unit, fk.id);
    }
    var env = fk.lambda_env;
    g.types.match_(fm, param_ty, signature.a, env);
    g.types.match_(fm, fm.typeOf(value), signature.b, env);
    reduction.stages[hop] = StreamStage {
        unit: fk.unit, param: first, second: second, expr: value, env: env,
    };
    reduction.count += 1;
    return true;
}

// The expression in "yield f x" is the first map for an array loop.
// A nested producer can add the same stage after an earlier map.
fn streamExpression(g: Generator&, stage: StreamStage, reduction: StreamReduction&) -> bool {
    let m .= g.units[stage.unit - 1];
    let result, known = lowerInEnv(g, m, m.typeOf(stage.expr), stage.env);
    if !known || result != wasmty::u32_ { return false; }
    reduction.stages[reduction.count] = stage;
    reduction.count += 1;
    return true;
}

// The parser can bind a callback result before the yield or its guard.
// Accept exactly that one application, with the original item as input.
fn producerStage(g: Generator&, f: Fn&, kc: const KnownClosure&, stmts: const u32[:],
    acc: u32, x: u32, pair: bool, input: Ty, reduction: StreamReduction&) -> i64 {
    let m .= g.units[kc.unit - 1];
    let forward, item, value = streamYield(g, m, stmts, acc, x);
    if forward == 0 { return -1; }
    let next = lookupCapKC(g, f, kc, forward);
    if next < 0 { return -1; }
    // A zipped pair must enter the binary mapper before any scalar stage.
    if pair && stmts.len != 7 {
        if stmts.len == 6 && localRef(m, value) == item { return next; }
        return -1;
    }
    // With no callback binding the body either forwards the item under
    // a guard or yields the expression unconditionally.
    if stmts.len == 4 {
        if localRef(m, value) != item { return -1; }
        reduction.divisor = streamPredicate(m, m.node(stmts[2]).a, item);
        if reduction.divisor == 0 { return -1; }
        return next;
    }
    if stmts.len == 6 {
        if localRef(m, value) == item { return next; }
        let stage = StreamStage { unit: kc.unit, param: item, expr: value, env: kc.lambda_env };
        if !streamExpression(g, stage, reduction) { return -1; }
        return next;
    }
    let mapper = streamYieldMapper(g, f, kc, stmts, item, value);
    if stmts.len == 5 {
        reduction.divisor = streamDivisor(g, f, mapper);
        if reduction.divisor == 0 { return -1; }
    } else if !streamMapStage(g, f, mapper, pair, input, reduction) { return -1; }
    return next;
}

fn matchStreamReduction(g: Generator&, f: Fn&, step_b: u32, zipped: bool, pushes: bool,
    reduction: StreamReduction&, input: Ty = wasmty::u32_, wrappers: u32 = 0) -> bool {
    var kc_idx = streamClosure(g, f, step_b);
    // At most three unary maps, plus the optional pair map and the final reducer.
    let limit: i64 = if zipped { 5 } else { 4 };
    var nested = wrappers;
    for _ in reduction.count..(limit + (wrappers as i64)) {
        let hop = reduction.count;
        if kc_idx < 0 || hop >= limit { return false; }
        let pair = zipped && hop == 0;
        let kc = f.known_closures[kc_idx];
        if kc.kind != 2 || !g.hasUnit(kc.unit) { return false; }
        let km .= g.units[kc.unit - 1];
        let p_acc, p_x, body_id = binaryStreamBody(km, kc.id);
        if body_id == 0 { return false; }
        if !pair && nested == 0 {
            var acc = p_acc;
            var x = p_x;
            let term_id = streamUpdate(g, km, body_id, acc, x, pushes);
            if term_id != 0 {
                let tn = km.node(term_id);
                let term_op = streamOp(g, km, term_id);
                if (term_op == core::Op.add || term_op == core::Op.bit_xor) && kc.cap_count == 0 {
                    var trhs: u32 = 0;
                    if localRef(km, tn.a) == acc { trhs = tn.b; }
                    else if localRef(km, tn.b) == acc { trhs = tn.a; }
                    if trhs != 0 {
                        reduction.is_xor = term_op == core::Op.bit_xor;
                        if localRef(km, trhs) != x {
                            if reduction.divisor != 0 { return false; }
                            reduction.stages[hop] = StreamStage {
                                unit: kc.unit, param: x, expr: trhs, env: kc.lambda_env,
                            };
                            reduction.count += 1;
                        }
                        return true;
                    }
                }
            }
        }

        if reduction.divisor != 0 { return false; }
        let kbody = unwrapStreamBody(km, body_id);
        let kbn = km.node(kbody);
        if kbn.tag != core::Tag.suite && kbn.tag != core::Tag.block_ { return false; }
        let kch = km.children(kbody);
        if kch.len != 3 {
            if nested == 0 { return false; }
            nested -= 1;
            kc_idx = producerStage(g, f, kc, kch, p_acc, p_x, pair, input, reduction);
        } else if pushes && !pair && km.node(kch[1]).tag == core::Tag.if_stmt {
            let pred, next = streamFilterTargets(g, f, kc, kch, p_acc, p_x);
            reduction.divisor = streamDivisor(g, f, pred);
            if reduction.divisor == 0 { return false; }
            kc_idx = next;
        } else {
            let mapper, next = streamMapTargets(g, f, kc, kch, p_acc, p_x);
            if !streamMapStage(g, f, mapper, pair, input, reduction) { return false; }
            kc_idx = next;
        }
    }
    return false;
}

fn bindStreamStage(plan: SparkVecPlan&, stage: StreamStage, first: u32, second: u32, at: i64 = 0) {
    plan.spark_unit = stage.unit;
    plan.iter_binding = if stage.second == 0 { stage.param } else { 0 };
    plan.locals_len = if stage.second == 0 { 1 } else { 2 };
    plan.locals[0] = SparkVecLocal { unit: stage.unit, binding: stage.param, tag: if at == 0 { plan.iter_tag } else { wasmty::Tag.u32_ }, vlocal: first };
    if stage.second != 0 {
        plan.locals[1] = SparkVecLocal { unit: stage.unit, binding: stage.second, tag: wasmty::Tag.u32_, vlocal: second };
    }
}

fn checkStreamReduction(g: Generator&, f: Fn&, plan: SparkVecPlan&, reduction: const StreamReduction&, input: Ty = wasmty::u32_) -> bool {
    plan.is_range = false;
    plan.iter_tag = tagOf(g, input);
    plan.out_tag = wasmty::Tag.u32_;
    plan.budget = 256;
    for stage, at in reduction.stages[..reduction.count] {
        bindStreamStage(plan, stage, 0, 0, at);
        if !checkVecExpr(g, f, plan, g.units[stage.unit - 1], stage.env, stage.expr, 0, 0, false) ||
            plan.streams_len != 0 || plan.hoisted_len != 0 { return false; }
    }
    return true;
}

fn streamSource(g: Generator&, f: Fn&, value: Val, loop_id: u32) -> u32, u32 {
    let base, length = ensureCheckedArray(g, f, value);
    if tagOf(g, value.ty) == wasmty::Tag.array { return base, length; }
    let start = w(g, value, 2);
    let len = w(g, value, 3);
    ensureViewExtent(g, f, w(g, value, 0), w(g, value, 1), start, len, length, loop_id);
    return emitOffsetAddress(g, f, base, start, 4), len;
}

fn plainViewReduction(reduction: const StreamReduction&, width: u32) -> bool {
    return width == 4 && reduction.count == 0 && reduction.divisor == 0;
}

// The view and its bounds checks have already run. Literal endpoints can
// make the entire SIMD path unreachable, even in a dynamically sized array.
fn literalViewLength(m: const Module&, id: u32) -> u32, bool {
    if id == 0 || m.node(id).tag != core::Tag.storage { return 0, false; }
    let kind, err = ops::opFromCode(m.node(id).c);
    if err != squid_error::Error.none || kind != ops::Op.view { return 0, false; }
    let args = m.children(id);
    if args.len != 3 { return 0, false; }
    let has_lo, lo = loopLiteral(m, args[1]);
    let has_hi, hi = loopLiteral(m, args[2]);
    if !has_lo || !has_hi || hi < lo { return 0, false; }
    return hi - lo, true;
}

fn reduceViewWords(g: Generator&, acc: u32, base: u32, count: u32, mem: u32, scalar: u8) {
    if count == 0 { return; }
    lget(g, acc);
    for lane in 0..count {
        lget(g, base); op(g, OP_i32_load); emitMemArg(g, 2, (lane * 4) as u32, mem); op(g, scalar);
    }
    lset(g, acc);
}

// Load in descending order and alternate two accumulators. The scalar tail
// resumes at simd_n, bounded by both input lengths for a zipped reduction.
fn emitStreamReduction(g: Generator&, f: Fn&, plan: SparkVecPlan&, reduction: const StreamReduction&,
    base_a: u32, base_b: u32, index: u32, simd_n: u32, cloc: u32, width: u32 = 16, mem: u32 = 0) -> Error {
    let zipped = reduction.count > 0 && reduction.stages[0].second != 0;
    let bytes = plan.iter_tag == wasmty::Tag.u8_;
    lget(g, simd_n);
    let guard_if = open(g, f, OP_if_);
    let ptr_a = local32(g, f); lget(g, base_a); lset(g, ptr_a);
    var ptr_b: u32 = 0;
    if zipped { ptr_b = local32(g, f); lget(g, base_b); lset(g, ptr_b); }
    let rem = local32(g, f); lget(g, simd_n); lset(g, rem);
    let vacc0 = local(g, f, VT_v128);
    let plain = plainViewReduction(reduction, width);
    if !plain { v128Const4(g, 0); lset(g, vacc0); }
    var vacc1: u32 = 0;
    if width > 4 { vacc1 = local(g, f, VT_v128); v128Const4(g, 0); lset(g, vacc1); }
    var vla: u32 = 0;
    var vlb: u32 = 0;
    if zipped { vla = local(g, f, VT_v128); vlb = local(g, f, VT_v128); }
    let vcur = local(g, f, VT_v128);
    let vop = if reduction.is_xor { SIMD_v128_xor } else { SIMD_i32x4_add };
    let sop = if reduction.is_xor { OP_i32_xor } else { OP_i32_add };
    // A single group of four words needs only a load and a horizontal
    // reduction. Seed the accumulator directly before entering the loop.
    if plain {
        lget(g, ptr_a); simdMemOpMem(g, SIMD_v128_load, 2, 0, mem); lset(g, vacc0);
        lget(g, ptr_a); i32Const(g, 16); op(g, OP_i32_add); lset(g, ptr_a);
        lget(g, rem); i32Const(g, 4); op(g, OP_i32_sub); lset(g, rem);

        // Process 16 checked words at a time in the selected memory.
        // Alternating accumulators lets two additions or XORs run in parallel.
        lget(g, rem); i32Const(g, 16); op(g, OP_i32_ge_u);
        let bulk = open(g, f, OP_if_);
        let other = local(g, f, VT_v128);
        v128Const4(g, 0); lset(g, other);
        let top = open(g, f, OP_loop);
        for k in 0..4 {
            let slot = 3 - k;
            let acc = if (slot & 1) == 0 { vacc0 } else { other };
            lget(g, ptr_a); simdMemOpMem(g, SIMD_v128_load, 2, (slot as u32) * 16, mem);
            lget(g, acc); simdOp(g, vop); lset(g, acc);
        }
        lget(g, ptr_a); i32Const(g, 64); op(g, OP_i32_add); lset(g, ptr_a);
        lget(g, rem); i32Const(g, 16); op(g, OP_i32_sub); ltee(g, rem);
        i32Const(g, 16); op(g, OP_i32_ge_u); br(g, f, OP_br_if, top);
        close(g, f);
        lget(g, vacc0); lget(g, other); simdOp(g, vop); lset(g, vacc0);
        close(g, f);

        // The existing four-word loop has at most three vectors left.
        lget(g, rem);
        let more = open(g, f, OP_if_);
    }
    let r_top = open(g, f, OP_loop);
    let vectors = width / 4;
    for ustep in 0..vectors {
        let slot = vectors - 1 - ustep;
        let off = (slot as u32) * 16;
        if bytes {
            emitLoadU8x4(g, ptr_a, 0xffffffff, (slot as u32) * 4);
        } else {
            lget(g, ptr_a); simdMemOpMem(g, SIMD_v128_load, 2, off, mem);
        }
        for stage, at in reduction.stages[..reduction.count] {
            if stage.second != 0 {
                lset(g, vla);
                lget(g, ptr_b); simdMemOp(g, SIMD_v128_load, 2, off); lset(g, vlb);
                bindStreamStage(plan, stage, vla, vlb);
            } else {
                lset(g, vcur);
                bindStreamStage(plan, stage, vcur, 0, at);
            }
            let error = emitVecExpr(g, f, plan, g.units[stage.unit - 1], stage.env, stage.expr, false);
            if error != Error.none { return error; }
        }
        if reduction.divisor != 0 {
            lset(g, vcur);
            lget(g, vcur);
            lget(g, vcur);
            emitSimdU32ConstDivRem(g, f, reduction.divisor, true);
            v128Const4(g, 0);
            simdOp(g, SIMD_i32x4_eq);
            simdOp(g, SIMD_v128_and);
        }
        let target_acc = if (slot & 1) == 0 { vacc0 } else { vacc1 };
        lget(g, target_acc);
        simdOp(g, vop);
        lset(g, target_acc);
    }

    let stride: u32 = if bytes { 1 } else { 4 };
    lget(g, ptr_a); i32Const(g, width * stride); op(g, OP_i32_add); lset(g, ptr_a);
    if zipped { lget(g, ptr_b); i32Const(g, width * 4); op(g, OP_i32_add); lset(g, ptr_b); }
    lget(g, rem); i32Const(g, width); op(g, OP_i32_sub); ltee(g, rem);
    br(g, f, OP_br_if, r_top);
    close(g, f);

    if plain { close(g, f); }
    let vtot = vacc0;
    if width > 4 { lget(g, vacc0); lget(g, vacc1); simdOp(g, vop); lset(g, vtot); }
    lget(g, cloc);
    for lane in 0..4 {
        lget(g, vtot);
        simdLaneOp(g, SIMD_i32x4_extract_lane, lane as u8);
        op(g, sop);
    }
    lset(g, cloc);

    lget(g, simd_n);
    lset(g, index);

    popCheckedArraysAt(f, guard_if);
    close(g, f);
    f.checked_elems_len = 0;
    return Error.none;
}

// Sum i for i in 0..n in U32. The product needs all 64 bits before
// dividing by two, even though the final sum wraps at 32 bits.
fn emitTriangularSum(g: Generator&, n: u32) {
    lget(g, n); op(g, OP_i64_extend_i32_u);
    lget(g, n); i32Const(g, 1); op(g, OP_i32_sub); op(g, OP_i64_extend_i32_u);
    op(g, OP_i64_mul); i64Const(g, 1); op(g, OP_i64_shr_u); op(g, OP_i32_wrap_i64);
}

// Match the resolved, typed implementation, including both returns. A
// range-shaped record alone says nothing about the order or effects of next.
fn unitStrideNext(g: Generator&, target: BindingRef, cursor: Ty, just_tag: u32) -> bool {
    if !g.hasUnit(target.unit) || target.binding == 0 { return false; }
    let m .= g.units[target.unit - 1];
    let body .= m.body(target.binding);
    if !body || !body.is_function || body.runtime ||
        squid_parse_ast::isNoInlineHint(m.binding(target.binding).capability_parameters.inline_hint) { return false; }
    let params = m.bodyParameters(body);
    if params.len != 1 || params[0].binding == 0 { return false; }
    let receiver, concrete = lowerInEnv(g, m, params[0].ty, Env {});
    if !concrete || receiver != cursor { return false; }
    let r = params[0].binding;
    let root = peelStreamExpr(m, body.root);
    if root == 0 || m.node(root).tag != core::Tag.block_ || m.node(root).c != 0 { return false; }
    let stmts = m.children(root);
    if stmts.len != 2 { return false; }
    let check = m.node(stmts[0]);
    if check.tag != core::Tag.if_stmt || check.c != 0 || streamOp(g, m, check.a) != core::Op.greater_equal { return false; }
    let cmp = m.node(check.a);
    if !streamField(m, cmp.a, r, "start") || !streamField(m, cmp.b, r, "end") { return false; }
    if m.node(check.b).tag != core::Tag.suite || m.children(check.b).len != 1 { return false; }
    let stop = m.node(m.children(check.b)[0]);
    let result = m.node(stmts[1]);
    if stop.tag != core::Tag.return_ || result.tag != core::Tag.return_ ||
        stop.b != body.root || result.b != body.root { return false; }
    let no = m.node(stop.a);
    let yes = m.node(result.a);
    if no.tag != core::Tag.construct || yes.tag != core::Tag.construct || no.b != 0 ||
        m.constructor(no.a).tag == just_tag || m.constructor(yes.a).tag != just_tag ||
        hasConstructorInvariants(g, m, m.typeOf(stop.a), m.constructor(no.a).tag) ||
        hasConstructorInvariants(g, m, m.typeOf(result.a), just_tag) { return false; }
    if yes.b == 0 || m.node(yes.b).tag != core::Tag.product { return false; }
    let pair = m.children(yes.b);
    if pair.len != 2 || !streamField(m, pair[0], r, "start") { return false; }
    let rest = m.node(pair[1]);
    if rest.tag != core::Tag.construct || rest.b == 0 || m.node(rest.b).tag != core::Tag.record ||
        m.constructor(rest.a).nominal == 0 ||
        !sameNominal(m.nominal(m.constructor(rest.a).nominal).identity, g.types.nominalIdentity(cursor)) ||
        hasConstructorInvariants(g, m, m.typeOf(pair[1]), m.constructor(rest.a).tag) { return false; }
    let fields = m.children(rest.b);
    if fields.len != 2 { return false; }
    for field, i in fields {
        let dest = m.recordDestinations(rest.b)[i];
        let name = m.fieldSpelling(m.types.recordField(m.types.node(m.typeOf(rest.b)), dest).name);
        if !name.present { return false; }
        if name.value == "start" {
            let add = m.node(field);
            if streamOp(g, m, field) != core::Op.add || !streamField(m, add.a, r, "start") ||
                !isConstIntVal(m, add.b, 1) { return false; }
        } else if name.value != "end" || !streamField(m, field, r, "end") { return false; }
    }
    g.recordInlined(target.unit, target.binding);
    return true;
}

// A range bound to a local uses the cursor protocol. Its initializer has
// already run. Require the complete next/unpack/break/update sequence and
// just one other carry, and leave the cursor in its actual terminal state.
fn tryEmitCursorSum(g: Generator&, f: Fn&, id: u32, info: core::LoopInfo, iteration: Vals,
    in_place: const bool[64]&) -> bool {
    if iteration.len != 2 || in_place[0] || in_place[1] || mayFork(g, f) { return false; }
    let m .= g.units[f.unit - 1];
    if m.node(info.body).tag != core::Tag.suite || m.children(info.body).len != 5 { return false; }
    let step, suite, back = iteratorBackedge(m, info.body);
    if step.item == 0 || step.update_index != 2 || suite != info.body { return false; }
    let moves = m.loopCarries(id);
    let ci: i64 = if moves[0].backedge == back { 0 } else { 1 };
    let ai = 1 - ci;
    let cursor = g.s.vals[iteration.start + ci];
    let acc = g.s.vals[iteration.start + ai];
    if moves[ci].backedge != back || cursor.len != 2 || g.types.node(cursor.ty).tag != wasmty::Tag.nominal ||
        acc.ty != wasmty::u32_ || acc.len != 1 { return false; }
    let unpack = m.node(step.pattern_bind);
    if unpack.c == 0 || m.node(unpack.c).tag != core::Tag.suite || m.children(unpack.c).len != 1 { return false; }
    let exit = m.children(unpack.c)[0];
    if exit == 0 || m.node(exit).tag != core::Tag.break_ || m.node(exit).a != id ||
        m.node(exit).op != core::Op.none || m.breakValues(exit).len != 2 { return false; }
    for move, i in moves {
        if localRef(m, m.breakValues(exit)[i]) != move.iteration { return false; }
    }
    let stmts = m.children(suite);
    let item = m.node(stmts[3]);
    let update = m.node(stmts[4]);
    if item.tag != core::Tag.bind || item.a == 0 || item.c != 0 || localRef(m, item.b) != step.item ||
        update.tag != core::Tag.bind || update.a != moves[ai].backedge || update.c != 1 ||
        streamOp(g, m, update.b) != core::Op.add { return false; }
    let add = m.node(update.b);
    let left = localRef(m, add.a) == moves[ai].iteration;
    if !left && localRef(m, add.b) != moves[ai].iteration { return false; }
    let term = if left { add.b } else { add.a };
    let ok, scale, bias = matchAffineI32OfIter(g, f.env, m, term, item.a, 0);
    if !ok { return false; }
    let next = m.node(step.next_expr);
    if next.tag != core::Tag.project || m.projectionVariants(next.b).len != 0 ||
        localRef(m, next.a) != moves[ci].iteration { return false; }
    let variants, err = g.types.variants(cursor.ty);
    if err != Error.none || variants.len != 1 { return false; }
    let rec = g.types.variantPayloads(variants)[0];
    if g.types.node(rec).tag != wasmty::Tag.record || g.types.node(rec).b != 2 ||
        g.types.recordField(rec, 0).ty != wasmty::u32_ || g.types.recordField(rec, 1).ty != wasmty::u32_ { return false; }
    let lo = g.types.findField(rec, g.types.fieldName("start"));
    let hi = g.types.findField(rec, g.types.fieldName("end"));
    if lo < 0 || hi < 0 { return false; }
    let target, found, known = g.dispatchTargetForReceiver(m, m.typeOf(next.a), cursor.ty,
        m.projection(next.b).field, types::Operator.none);
    if !found || !known || !unitStrideNext(g, target, cursor.ty, m.constructor(m.pattern(unpack.a).a).tag) { return false; }
    emitRangeSum(g, f, w(g, cursor, lo as u32), w(g, cursor, hi as u32), acc, 0, scale, bias, true);
    return true;
}

// Compose the proven maps before emitting anything. A range has no
// storage accesses to preserve and its bounds have already run once.
fn tryEmitRangeSum(g: Generator&, f: Fn&, reduction: const StreamReduction&,
    index: u32, end: u32, state: Val, flags: u32) -> bool {
    if reduction.is_xor || reduction.divisor != 0 { return false; }
    var scale: u32 = 1;
    var bias: u32 = 0;
    for stage in reduction.stages[..reduction.count] {
        let m .= g.units[stage.unit - 1];
        let ok, a, b = matchAffineI32OfIter(g, stage.env, m, stage.expr, stage.param, 0);
        if !ok { return false; }
        scale *= a;
        bias = a * bias + b;
    }

    emitRangeSum(g, f, index, end, state, flags, scale, bias, false);
    return true;
}

fn emitRangeSum(g: Generator&, f: Fn&, index: u32, end: u32, state: Val,
    flags: u32, scale: u32, bias: u32, finish_cursor: bool) {
    // For n positive terms, sum(a*i + b) = a*(n*start + n*(n-1)/2) + n*b.
    // An empty range (end <= start) preserves the seed and every Step flag.
    lget(g, end); lget(g, index); op(g, OP_i32_gt_u);
    let nonempty = open(g, f, OP_if_);
    let n = local32(g, f);
    lget(g, end); lget(g, index); op(g, OP_i32_sub); lset(g, n);
    let acc = w(g, state, flags);
    lget(g, acc);
    if scale != 0 {
        emitTriangularSum(g, n);
        lget(g, n); lget(g, index); op(g, OP_i32_mul); op(g, OP_i32_add);
        if scale != 1 { i32Const(g, scale); op(g, OP_i32_mul); }
        op(g, OP_i32_add);
    }
    if bias != 0 {
        lget(g, n); i32Const(g, bias); op(g, OP_i32_mul); op(g, OP_i32_add);
    }
    lset(g, acc);
    for i in 0..flags { i32Const(g, 1); lset(g, w(g, state, i)); }
    if finish_cursor { lget(g, end); lset(g, index); }
    close(g, f);
}

// Direct reductions and inlined push streams share the same checks for
// carries, maps and cancellation. Only fully matched ranges skip the loop.
fn tryEmitStreamReduction(
    plan: SparkVecPlan&,
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: Vals,
    carry_in_place: const bool[64]&,
    source: Val,
    index: u32,
    end_local: u32,
    range: const CheckedRange&,
    view_base: u32,
    host_pointer: bool,
    seed_flags: u32,
    complete: bool&,
) -> Error {
    if mayFork(g, f) || info.pattern == 0 || info.body == 0 { return Error.none; }
    var arr_base = range.base;
    var mem: u32 = 0;
    let kind = tagOf(g, source.ty);
    let is_range = info.kind == core::LoopKind.range;
    if is_range {
        // The entire backedge must reduce to one scalar or one continuing
        // Step. There is no scalar remainder to update other carries.
        if iteration.len != 1 || carry_in_place[0] { return Error.none; }
    } else if kind == wasmty::Tag.view {
        if range.host_ro_mem != 0 { return Error.none; }
        if host_pointer {
            arr_base = index;
            mem = 1;
        } else if !range.trusted_view {
            if view_base == 0xffffffff { return Error.none; }
            arr_base = view_base;
        }
    } else if kind == wasmty::Tag.array {
        let ada = findDirectArrayBySlot(f, w(g, source, 0));
        if ada >= 0 && isDirectNonAos(f.direct_arrays[ada]) { return Error.none; }
    } else { return Error.none; }
    let elem = if is_range { wasmty::u32_ } else { g.types.node(source.ty).a };
    let bytes = elem == wasmty::u8_ && kind == wasmty::Tag.array;
    if !bytes && tagOf(g, elem) != wasmty::Tag.u32_ { return Error.none; }
    let input = if bytes { wasmty::u8_ } else { wasmty::u32_ };

    var acc_ci: i64 = -1;
    var pushes = false;
    var wrappers: u32 = 0;
    var is_scan = false;
    var scan_is_xor = false;
    var reduction = StreamReduction {};
    var matched = false;

    {
        let m .= g.units[f.unit - 1];
        let pat = m.pattern(info.pattern);
        if pat.tag != core::PatternTag.bind { return Error.none; }
        let val_b = pat.a;

        let carries = m.loopCarries(loop_id);
        if carries.len == 0 || carries.len > 64 { return Error.none; }
        for carry, ci in carries {
            if carry_in_place[ci] { continue; }
            if acc_ci >= 0 || carry.backedge == 0 { return Error.none; }
            let iv = g.s.vals[iteration.start + ci];
            let payload = stepAccumulator(g, iv);
            if payload != 0 {
                pushes = true;
                acc_ci = ci;
                is_scan = iv.len == 3;
            } else if iv.len >= 3 {
                wrappers = nestedSteps(g, iv);
                if wrappers == 0 { return Error.none; }
                pushes = true;
                acc_ci = ci;
            } else if iv.len == 1 && tagOf(g, iv.ty) == wasmty::Tag.u32_ {
                if is_range && iv.ty != wasmty::u32_ { return Error.none; }
                acc_ci = ci;
            } else if iv.len == 2 && tagOf(g, iv.ty) == wasmty::Tag.tuple {
                let titems = g.types.tupleItems(iv.ty);
                if titems.len != 2 || tagOf(g, titems[0]) != wasmty::Tag.u32_ || tagOf(g, titems[1]) != wasmty::Tag.u32_ {
                    return Error.none;
                }
                acc_ci = ci;
                is_scan = true;
            } else {
                return Error.none;
            }
        }
        if acc_ci < 0 { return Error.none; }
        let acc_iter = carries[acc_ci].iteration;
        let acc_back = carries[acc_ci].backedge;

        // Match either 1 statement (`acc := ...`) or 2 statements (`use/let next = step acc val; acc := next`).
        var step_rhs: u32 = 0;
        var self_acc_b = acc_iter;
        let unwrapped_loop_body = unwrapStreamBody(m, info.body);
        let bn = m.node(unwrapped_loop_body);
        if pushes {
            step_rhs = streamStepCall(m, unwrapped_loop_body, acc_back, loop_id);
            if step_rhs == 0 && !is_scan && (seed_flags & 1) != 0 {
                let branch = unwrapSingleBody(m, info.body);
                let back = streamBranch(m, branch, acc_iter, acc_back);
                if back == 0 { return Error.none; }
                reduction.divisor = streamPredicate(m, m.node(branch).a, val_b);
                if reduction.divisor == 0 { return Error.none; }
                step_rhs = streamStepCall(m, m.node(branch).b, back, loop_id);
            }
        } else if bn.tag == core::Tag.suite || bn.tag == core::Tag.block_ {
            let ch = m.children(unwrapped_loop_body);
            if ch.len == 1 {
                let s0 = m.node(ch[0]);
                if s0.tag == core::Tag.bind && s0.a == acc_back {
                    step_rhs = s0.b;
                    if s0.c >= 2 { self_acc_b = s0.c - 2; }
                }
            } else if ch.len == 2 {
                let s0 = m.node(ch[0]);
                let s1 = m.node(ch[1]);
                if s0.tag == core::Tag.bind && s0.c < 2 &&
                    s1.tag == core::Tag.bind &&
                    s1.a == acc_back && localRef(m, s1.b) == s0.a {
                    step_rhs = s0.b;
                }
            }
        } else if bn.tag == core::Tag.bind && bn.a == acc_back {
            step_rhs = bn.b;
            if bn.c >= 2 { self_acc_b = bn.c - 2; }
        }
        if step_rhs == 0 { return Error.none; }

        if !is_scan && !pushes {
            let rn = m.node(step_rhs);
            let case_a_op = streamOp(g, m, step_rhs);
            if case_a_op == core::Op.add || case_a_op == core::Op.bit_xor {
                var rhs: u32 = 0;
                let la = localRef(m, rn.a);
                let lb = localRef(m, rn.b);
                if la == acc_iter || la == self_acc_b { rhs = rn.b; }
                else if lb == acc_iter || lb == self_acc_b { rhs = rn.a; }
                if rhs != 0 {
                    reduction.is_xor = case_a_op == core::Op.bit_xor;
                    if localRef(m, rhs) != val_b {
                        reduction.stages[0] = StreamStage { unit: f.unit, param: val_b, expr: rhs, env: f.env };
                        reduction.count = 1;
                    }
                    matched = true;
                }
            }
        }
        if !matched {
            let ok, step, a, b = matchCurriedApply2(m, step_rhs);
            if !ok { return Error.none; }
            if localRef(m, b) != val_b {
                if !pushes || is_scan || reduction.divisor != 0 { return Error.none; }
                let stage = StreamStage { unit: f.unit, param: val_b, expr: b, env: f.env };
                if !streamExpression(g, stage, reduction) { return Error.none; }
            }
            if pushes {
                if !streamField(m, a, acc_iter, "value") { return Error.none; }
            } else if localRef(m, a) != acc_iter { return Error.none; }
            if is_scan {
                let scan, red = matchStreamScan(g, f, step, pushes);
                scan_is_xor = scan == core::Op.bit_xor;
                reduction.is_xor = red == core::Op.bit_xor;
                matched = scan != core::Op.none && red != core::Op.none;
            } else {
                matched = matchStreamReduction(g, f, step, false, pushes, reduction, input, wrappers);
            }
        }
    }
    if !matched || (bytes && (is_scan || reduction.count == 0 || reduction.divisor != 0)) { return Error.none; }
    if !continuingSteps(reduction, wrappers, seed_flags) { return Error.none; }
    let state = g.s.vals[iteration.start + acc_ci];
    let offset: u32 = if pushes { 1 + wrappers } else { 0 };
    if is_range {
        complete = !is_scan && tryEmitRangeSum(g, f, reduction, index, end_local, state, offset);
        return Error.none;
    }
    plan = SparkVecPlan { loop_id: loop_id, .. };
    let cloc = w(g, state, offset);
    if !is_scan && !checkStreamReduction(g, f, plan, reduction, input) { return Error.none; }
    // A speculative base of zero means the scalar path must validate
    // each read. This also preserves a zero-length view's empty traversal.
    var limit = end_local;
    var processed = index;
    if host_pointer {
        // A read-only host view uses byte addresses in its scalar loop.
        // Count elements relative to the current address for SIMD.
        limit = w(g, source, 3);
        processed = constLocal(g, f, 0);
    } else if kind == wasmty::Tag.view && !range.trusted_view {
        limit = local32(g, f);
        lget(g, end_local); i32Const(g, 0); lget(g, arr_base);
        op(g, OP_select); lset(g, limit);
    }
    if is_scan {
        let acc_loc = w(g, state, offset + 1);
        emitArrayScan16Reduce(g, f, cloc, acc_loc, processed, limit, arr_base, mem, scan_is_xor, reduction.is_xor);
        finishReduction(g, f, state, offset, index, processed);
        return Error.none;
    }
    var width: u32 = 16;
    if kind == wasmty::Tag.view || bytes { width = 4; }
    // A plain wrapping sum or XOR can reduce the short prefix first.
    // Avoid a second loop with per-item dispatch for one to three words.
    let plain_view = plainViewReduction(reduction, width);
    if plain_view {
        let scalar = if reduction.is_xor { OP_i32_xor } else { OP_i32_add };
        if range.trusted_view || host_pointer {
            let count, fixed = literalViewLength(g.units[f.unit - 1], info.first);
            if fixed && count < width {
                reduceViewWords(g, cloc, arr_base, count, mem, scalar);
                lget(g, limit); lset(g, processed);
                finishReduction(g, f, state, offset, index, processed);
                complete = true;
                return Error.none;
            }
        }
        let cursor = local32(g, f);
        lget(g, arr_base); lset(g, cursor);
        let done = open(g, f, OP_block);
        for size in 1..3 {
            lget(g, limit); i32Const(g, size as u32); op(g, OP_i32_and);
            let take = open(g, f, OP_if_);
            reduceViewWords(g, cloc, cursor, size as u32, mem, scalar);
            lget(g, limit); i32Const(g, (size * 2) as u32); op(g, OP_i32_lt_u); br(g, f, OP_br_if, done);
            lget(g, cursor); i32Const(g, (size * 4) as u32); op(g, OP_i32_add); lset(g, cursor);
            close(g, f);
        }
        arr_base = cursor;
    }
    let simd_n = local32(g, f);
    lget(g, limit); i32Const(g, 0 - width); op(g, OP_i32_and); lset(g, simd_n);
    let err = emitStreamReduction(g, f, plan, reduction, arr_base, 0, processed, simd_n, cloc, width, mem);
    if plain_view {
        close(g, f);
        lget(g, limit); lset(g, processed);
        complete = range.trusted_view || host_pointer;
    }
    if err == Error.none { finishReduction(g, f, state, offset, index, processed); }
    return err;
}

// A filter can reject the entire block. In that case the inner steps
// keep their incoming flags. Without a filter every step was called.
fn continuingSteps(reduction: const StreamReduction&, wrappers: u32, seed_flags: u32) -> bool {
    if wrappers == 0 || reduction.divisor == 0 { return true; }
    let inner: u32 = (2 << wrappers) - 2;
    return (seed_flags & inner) == inner;
}

fn finishReduction(g: Generator&, f: Fn&, state: Val, flags: u32, index: u32, processed: u32) {
    if flags != 0 { finishStreamStep(g, f, state, processed, flags); }
    if processed != index {
        lget(g, index); lget(g, processed); i32Const(g, 2); op(g, OP_i32_shl); op(g, OP_i32_add); lset(g, index);
    }
}

// An empty stream preserves its incoming flag. Any completed vector block
// leaves a continuing Step for the scalar tail or the final result.
fn finishStreamStep(g: Generator&, f: Fn&, state: Val, index: u32, flags: u32) {
    lget(g, index);
    let guard_node = open(g, f, OP_if_);
    for i in 0..flags {
        i32Const(g, 1); lset(g, w(g, state, i));
    }
    close(g, f);
}

fn splatScalar(g: Generator&, f: Fn&, tag: wasmty::Tag, scalar: u32) -> u32 {
    let v = local(g, f, VT_v128);
    if tag == wasmty::Tag.boolean { i32Const(g, 0); }
    lget(g, scalar);
    if tag == wasmty::Tag.boolean { op(g, OP_i32_sub); }
    if tag == wasmty::Tag.f32_ { simdOp(g, SIMD_f32x4_splat); }
    else { simdOp(g, SIMD_i32x4_splat); }
    lset(g, v);
    return v;
}

fn emitHoistPlanScalars(g: Generator&, f: Fn&, plan: SparkVecPlan&) {
    for hi in 0..plan.hoisted_len {
        let h = plan.hoisted[hi];
        plan.hoisted[hi].vlocal = splatScalar(g, f, h.tag, h.scalar_local);
    }
}

// A materialized target is usable only with its original slot, exact
// capture layout and type environment. An unrecognized arm stays scalar.
fn generatorChoice(g: Generator&, f: const Fn&, source: Val, member: u32, kc: KnownClosure&) -> bool {
    let unit = squid_direct_lambda_sets::lambdaUnit(g, member);
    let node = squid_direct_lambda_sets::lambdaId(g, member);
    let kind = squid_direct_lambda_sets::lambdaKind(g, member);
    var key = InstanceKey { squid_direct_emit::InstanceKind.partial, unit, node, source.ty, 0, 0 };
    kc = KnownClosure { fn_local: w(g, source, 0), env_local: w(g, source, 1), kind: 1, unit: unit, id: node };
    var captures = Tys {};
    if kind == squid_direct_lambda_sets::KIND_CLOSURE {
        if !g.hasUnit(unit) || (squid_direct_lambda_sets::lambdaFlags(g, member) & squid_direct_lambda_sets::LAMBDA_UNSAFE) != 0 { return false; }
        let m .= g.units[unit - 1];
        let ids = m.closureCaptures(node);
        if ids.len > 4 { return false; }
        for binding, ci in ids {
            let ty, err = g.types.lower(m, m.binding(binding).ty, Env {});
            if err != Error.none { g.dropFailure(); return false; }
            if !isSparkLaneTag(tagOf(g, ty)) { return false; }
            kc.cap_tys[ci] = ty;
            kc.cap_bindings[ci] = binding;
        }
        captures = g.saveTys(kc.cap_tys[..ids.len]);
        kc.caps_from_env = true;
        kc.cap_count = ids.len as u8;
        kc.kind = 2;
        key.kind = squid_direct_emit::InstanceKind.lambda;
        key.parent = f.instance_id;
        if squid_direct_lambda_sets::isCanonicalClosure(g, unit, node) { key.parent = 0xffffffff; }
    } else if kind != squid_direct_lambda_sets::KIND_NAMED || squid_direct_lambda_sets::lambdaArity(g, member) != 0 {
        return false;
    }
    let inst, found = g.findWithCaptures(key, captures);
    if !found || (g.s.instances[inst].slot & squid_direct_emit::PAR_PROV_BIT) != 0 {
        if g.s.parallel_readonly { g.s.parallel_aborted = true; }
        return false;
    }
    if !g.s.instances[inst].closure { return false; }
    kc.instance_id = inst;
    kc.lambda_env = g.s.instances[inst].env;
    return true;
}

// Reuse the literal generator's vector loop and its scalar tail. Limit
// duplication to two choices, testing the table slot once per array.
fn tryEmitKnownVectorGenerate(g: Generator&, f: Fn&, source: Val, count: u32, element: Ty, step: u32, index: u32, base: u32) -> Error {
    if source.len != 2 || !isSparkLaneTag(tagOf(g, element)) || mayFork(g, f) { return Error.none; }
    let known = findKnownClosure(f, w(g, source, 0), w(g, source, 1));
    if known >= 0 {
        let kc = f.known_closures[known];
        return vectorGenerator(g, f, kc, count, element, step, index, base);
    }
    if source.targets == 0 || g.s.replaying || squid_direct_lambda_sets::setLength(g, source.targets) != 2 { return Error.none; }
    for i in 0..2 {
        let member = squid_direct_lambda_sets::setMember(g, source.targets, i as u32);
        var kc = KnownClosure {};
        if !generatorChoice(g, f, source, member, kc) { continue; }
        let target = g.s.instances[kc.instance_id].slot;
        let err = vectorGenerator(g, f, kc, count, element, step, index, base, target);
        if err != Error.none { return err; }
    }
    return Error.none;
}

fn vectorGenerator(g: Generator&, f: Fn&, kc: const KnownClosure&, count: u32, element: Ty, step: u32, index: u32, base: u32, target: u32 = 0xffffffff) -> Error {
    if kc.cap_count > 4 || kc.wide_caps.len != 0 || !g.hasUnit(kc.unit) { return Error.none; }
    let m .= g.units[kc.unit - 1];
    if kc.kind == 1 {
        if squid_parse_ast::isNoInlineHint(m.binding(kc.id).capability_parameters.inline_hint) { return Error.none; }
        g.recordInlined(kc.unit, kc.id);
    }
    let param, body, input = unaryClosureBody(m, kc);
    if param == 0 || body == 0 { return Error.none; }
    var stage = StreamStage { unit: kc.unit, param: param, expr: body, env: kc.lambda_env };
    g.types.match_(m, input, wasmty::u32_, stage.env);
    g.types.match_(m, m.typeOf(body), element, stage.env);
    let ptr = local32(g, f);
    lget(g, base); lset(g, ptr);
    return tryEmitVectorGenerateLoop(g, f, count, stage, tagOf(g, element), step, index, ptr, kc, target);
}

// Generate groups of 16, then groups of four. The scalar loop starts
// at the updated index and handles the final zero to three elements.
fn tryEmitVectorGenerateLoop(
    g: Generator&,
    f: Fn&,
    count: u32,
    stage: const StreamStage&,
    elem_tag: wasmty::Tag,
    step: u32,
    index: u32,
    ptr: u32,
    kc: const KnownClosure&,
    target: u32 = 0xffffffff,
) -> Error {
    if mayFork(g, f) || !isSparkLaneTag(elem_tag) {
        return Error.none;
    }
    var plan = SparkVecPlan {};
    plan.spark_unit = stage.unit;
    plan.is_range = true;
    plan.iter_binding = stage.param;
    plan.iter_tag = wasmty::Tag.u32_;
    plan.out_tag = elem_tag;
    plan.budget = 256;
    plan.locals_len = 1;
    plan.locals[0] = SparkVecLocal {
        unit: stage.unit,
        binding: stage.param,
        tag: wasmty::Tag.u32_,
        is_mask: false,
        invariant: false,
    };
    for ci in 0..(kc.cap_count as i64) {
        var ty = kc.cap_tys[ci];
        var loc: u32 = 0xffffffff;
        if !kc.caps_from_env {
            let capture = kc.caps[ci];
            if capture.len != 1 { return Error.none; }
            ty = capture.ty;
            loc = w(g, capture, 0);
        }
        let tag = tagOf(g, ty);
        if !isSparkLaneTag(tag) { return Error.none; }
        plan.locals[ci + 1] = SparkVecLocal {
            unit: kc.unit, binding: kc.cap_bindings[ci], tag: tag,
            is_mask: tag == wasmty::Tag.boolean, invariant: true, scalar_local: loc,
        };
        plan.locals_len += 1;
    }
    if !checkVecExpr(g, f, plan, g.units[stage.unit - 1], stage.env, stage.expr, 0, 0, true) {
        return Error.none;
    }
    if plan.streams_len != 0 {
        return Error.none;
    }

    let vec_end = local32(g, f);
    lget(g, count);
    i32Const(g, 0xfffffffc);
    op(g, OP_i32_and);
    lset(g, vec_end);

    lget(g, vec_end);
    i32Const(g, 0);
    op(g, OP_i32_gt_u);
    if target != 0xffffffff {
        lget(g, kc.fn_local); i32Const(g, target); op(g, OP_i32_eq); op(g, OP_i32_and);
    }
    let guard_if = open(g, f, OP_if_);

    // Only the active closure can read its environment.
    if kc.caps_from_env && kc.cap_count != 0 {
        var loaded = kc;
        if !lambdaLoadCaptures(g, f, kc.env_local, kc.cap_tys, kc.cap_count as i64, loaded) { return Error.unsupported; }
        for ci in 0..(kc.cap_count as i64) { plan.locals[ci + 1].scalar_local = w(g, loaded.caps[ci], 0); }
    }
    for ci in 0..(kc.cap_count as i64) {
        let item = plan.locals[ci + 1];
        plan.locals[ci + 1].vlocal = splatScalar(g, f, item.tag, item.scalar_local);
    }
    emitHoistPlanScalars(g, f, plan);
    if elem_tag == wasmty::Tag.f32_ && plan.uses_f32_canon && !f.defer_f32_nan {
        plan.nan_vlocal = local(g, f, VT_v128);
        v128Const4(g, 0x7fc00000);
        lset(g, plan.nan_vlocal);
    }
    let vidx = local(g, f, VT_v128);
    v128ConstWords(g, 0, 1, 2, 3);
    lset(g, vidx);
    let vstep4 = local(g, f, VT_v128);
    v128Const4(g, 4);
    lset(g, vstep4);
    plan.locals[0].vlocal = vidx;

    for width in [16 as u32, 4] {
        var end = vec_end;
        if width == 16 {
            end = local32(g, f);
            lget(g, count); i32Const(g, 0xfffffff0); op(g, OP_i32_and); lset(g, end);
        }
        let exit = open(g, f, OP_block);
        let top = open(g, f, OP_loop);
        lget(g, index); lget(g, end); op(g, OP_i32_ge_u); br(g, f, OP_br_if, exit);
        let pack = width == 16 && elem_tag == wasmty::Tag.u8_;
        var bytes: u32[4] = [0; 4];
        if pack { for at in 0..4 { bytes[at] = local(g, f, VT_v128); } }
        for at in 0..(width / 4) {
            if !pack { lget(g, ptr); }
            let err = emitVecExpr(g, f, plan, g.units[stage.unit - 1], stage.env, stage.expr, false);
            if err != Error.none { return err; }
            if pack { lset(g, bytes[at]); }
            else if elem_tag == wasmty::Tag.u8_ { emitStoreU8x4(g, f, 0, false); }
            else if elem_tag == wasmty::Tag.boolean { emitStoreBool4Mask(g, f, (at as u32) * 4); }
            else { simdMemOp(g, SIMD_v128_store, 2, (at as u32) * 16); }
            lget(g, vidx); lget(g, vstep4); simdOp(g, SIMD_i32x4_add); lset(g, vidx);
        }
        if pack { emitStoreU8x16(g, f, ptr, bytes[0], bytes[1], bytes[2], bytes[3], 0, false); }
        lget(g, ptr); i32Const(g, step * width); op(g, OP_i32_add); lset(g, ptr);
        lget(g, index); i32Const(g, width); op(g, OP_i32_add); lset(g, index);
        br(g, f, OP_br, top);
        close(g, f);
        close(g, f);
    }

    popCheckedArraysAt(f, guard_if);
    close(g, f);
    f.checked_elems_len = 0;
    return Error.none;
}

fn matchLengthReceiverNode(g: Generator&, f: const Fn&, m: const Module&, id: u32) -> u32 {
    if id == 0 { return 0; }
    let direct = lengthReceiver(m, id);
    if direct != 0 { return direct; }
    let n = m.node(id);
    var target = BindingRef { binding: 0 };
    var receiver: u32 = 0;
    if n.tag == core::Tag.project {
        receiver = localRef(m, n.a);
        if receiver == 0 { return 0; }
        let rv, ok = bindGet(g, f, receiver);
        if !ok || (tagOf(g, rv.ty) != wasmty::Tag.array && tagOf(g, rv.ty) != wasmty::Tag.view) { return 0; }
        let identity, known = g.receiverIdentity(rv.ty);
        if !known { return 0; }
        let callee, exists = g.dispatchTarget(m, identity, m.projection(n.b).field, types::Operator.none);
        if !exists { return 0; }
        target = callee;
    } else if n.tag == core::Tag.call {
        let ci = m.call(id);
        if ci.arguments.len != 1 { return 0; }
        receiver = localRef(m, ci.arguments[0]);
        target = g.resolve(m, ci.target);
    }
    if receiver == 0 || !g.hasUnit(target.unit) { return 0; }
    let unit .= g.units[target.unit - 1];
    let body .= unit.body(target.binding);
    if !body || !body.is_function || body.runtime { return 0; }
    let params = unit.bodyParameters(body);
    if params.len != 1 || params[0].binding == 0 || lengthReceiver(unit, peelStreamExpr(unit, body.root)) != params[0].binding { return 0; }
    g.recordInlined(target.unit, target.binding);
    return receiver;
}

// 16-wide `i32x4` dual-load SIMD vectorization for `LoopKind.range` zipped push
// streams (`iter.zip_arrays` / `iter.zip_views |> iter.map (func pair => let (a, b) = pair; ...) |> iter.sum`).
fn tryEmitZippedStreamVectorReduceImpl(
    plan: SparkVecPlan&,
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: Vals,
    carry_in_place: const bool[64]&,
    index: u32,
    seed_flags: u32,
    end_local: u32,
) -> Error {
    if mayFork(g, f) || info.kind != core::LoopKind.range || info.pattern == 0 || info.body == 0 {
        return Error.none;
    }
    var pushes = false;
    var acc_ci: i64 = -1;
    var wrappers: u32 = 0;
    var va = neverVal();
    var vb = neverVal();
    var reduction = StreamReduction {};
    {
        let m .= g.units[f.unit - 1];
        if m.node(info.first).tag != core::Tag.constant || m.node(info.first).a != 0 {
            return Error.none;
        }
        let pat = m.pattern(info.pattern);
        if pat.tag != core::PatternTag.bind { return Error.none; }
        let iter_b = pat.a;

        let carries = m.loopCarries(loop_id);
        if carries.len == 0 || carries.len > 64 { return Error.none; }
        for carry, ci in carries {
            if carry_in_place[ci] { continue; }
            if acc_ci >= 0 || carry.backedge == 0 { return Error.none; }
            let iv = g.s.vals[iteration.start + ci];
            wrappers = nestedSteps(g, iv);
            pushes = wrappers > 0 || stepAccumulator(g, iv) == wasmty::u32_;
            if !pushes && (iv.len != 1 || tagOf(g, iv.ty) != wasmty::Tag.u32_) { return Error.none; }
            acc_ci = ci;
        }
        if acc_ci < 0 { return Error.none; }
        let acc_iter = carries[acc_ci].iteration;
        var target_back = carries[acc_ci].backedge;

        var inner_body = unwrapSingleBody(m, info.body);
        var guard_arr_b: u32 = 0;
        let ibn = m.node(inner_body);
        if ibn.tag == core::Tag.if_stmt && ibn.c == 0 {
            let merges = m.branchMerges(inner_body);
            if merges.len != 1 || merges[0].result != target_back || merges[0].else_binding != acc_iter {
                return Error.none;
            }
            let cn = m.node(ibn.a);
            let is_lt = (cn.tag == core::Tag.scalar || (cn.tag == core::Tag.associated && cn.op != core::Op.none)) &&
                cn.op == core::Op.less && localRef(m, cn.a) == iter_b;
            if !is_lt { return Error.none; }
            guard_arr_b = matchLengthReceiverNode(g, f, m, cn.b);
            if guard_arr_b == 0 { return Error.none; }
            target_back = merges[0].then_binding;
            inner_body = unwrapStreamBody(m, ibn.b);
        }

        // A producer returns the stopping Step. An explicit driver may
        // instead break and return the final state after the loop.
        var step_rhs: u32 = 0;
        let bn = m.node(inner_body);
        var combined: u32 = 0;
        if pushes {
            if bn.tag != core::Tag.suite && bn.tag != core::Tag.block_ { return Error.none; }
            let stmts = m.children(inner_body);
            if stmts.len == 4 { combined = stmts[0]; }
            step_rhs = streamStepStmts(m, if combined != 0 { stmts[1..] } else { stmts }, target_back, loop_id);
        } else if bn.tag == core::Tag.suite || bn.tag == core::Tag.block_ {
            let ch = m.children(inner_body);
            if ch.len == 2 {
                let s0 = m.node(ch[0]);
                let s1 = m.node(ch[1]);
                if s0.tag == core::Tag.bind && s0.c < 2 &&
                    s1.tag == core::Tag.bind && s1.c < 2 &&
                    s1.a == target_back && localRef(m, s1.b) == s0.a {
                    step_rhs = s0.b;
                }
            } else if ch.len == 1 {
                let s0 = m.node(ch[0]);
                if s0.tag == core::Tag.bind && s0.c < 2 && s0.a == target_back {
                    step_rhs = s0.b;
                }
            }
        } else if bn.tag == core::Tag.bind && bn.c < 2 && bn.a == target_back {
            step_rhs = bn.b;
        }
        if step_rhs == 0 { return Error.none; }

        let aok, step_b, a0, a1 = matchCurriedApply2(m, step_rhs);
        if !aok { return Error.none; }
        if pushes {
            if !streamField(m, a0, acc_iter, "value") { return Error.none; }
        } else if localRef(m, a0) != acc_iter { return Error.none; }
        let left, right, mapper = zippedInputs(m, a1, combined);
        if left == 0 || (mapper != 0 && !binaryStreamStage(g, f, mapper, reduction)) { return Error.none; }
        let a = streamZipRead(g, f, m, left, iter_b, va);
        let b = streamZipRead(g, f, m, right, iter_b, vb);
        if a == 0 || b == 0 || (guard_arr_b != 0 && guard_arr_b != a && guard_arr_b != b) {
            return Error.none;
        }
        let ta = tagOf(g, va.ty);
        let tb = tagOf(g, vb.ty);
        if tagOf(g, g.types.node(va.ty).a) != wasmty::Tag.u32_ ||
            tagOf(g, g.types.node(vb.ty).a) != wasmty::Tag.u32_ {
            return Error.none;
        }
        if ta == wasmty::Tag.array {
            let da0 = findDirectArrayBySlot(f, w(g, va, 0));
            if da0 >= 0 && isDirectNonAos(f.direct_arrays[da0]) { return Error.none; }
        } else if viewMemKind(g, f, va) != 0 {
            return Error.none;
        }
        if tb == wasmty::Tag.array {
            let da1 = findDirectArrayBySlot(f, w(g, vb, 0));
            if da1 >= 0 && isDirectNonAos(f.direct_arrays[da1]) { return Error.none; }
        } else if viewMemKind(g, f, vb) != 0 {
            return Error.none;
        }

        if !matchStreamReduction(g, f, step_b, true, pushes, reduction, wasmty::u32_, wrappers) ||
            !continuingSteps(reduction, wrappers, seed_flags) { return Error.none; }
    }
    if !checkStreamReduction(g, f, plan, reduction) { return Error.none; }
    reloc::unpatchableOperand(g.units[f.unit - 1].unit, info.first);
    let base_a, len_a = streamSource(g, f, va, loop_id);
    let base_b, len_b = streamSource(g, f, vb, loop_id);

    // simd_n = min(end_local, min(len_a, len_b)) & -16
    let min_ab = local32(g, f);
    lget(g, len_a); lget(g, len_b); lget(g, len_a); lget(g, len_b); op(g, OP_i32_lt_u); op(g, OP_select);
    lset(g, min_ab);
    let simd_n = local32(g, f);
    lget(g, end_local); lget(g, min_ab); lget(g, end_local); lget(g, min_ab); op(g, OP_i32_lt_u); op(g, OP_select);
    i32Const(g, 0xfffffff0);
    op(g, OP_i32_and);
    lset(g, simd_n);

    let state = g.s.vals[iteration.start + acc_ci];
    let offset: u32 = if pushes { 1 + wrappers } else { 0 };
    let cloc = w(g, state, offset);
    let err = emitStreamReduction(g, f, plan, reduction, base_a, base_b, index, simd_n, cloc);
    if pushes && err == Error.none { finishStreamStep(g, f, state, index, offset); }
    return err;
}

struct MaskedRangeMatch {
    matched: bool = false,
    acc_ci: i64 = -1,
    iter_b: u32 = 0,
    is_xor: bool = false,
    invert_mask: bool = false,
    has_callee: bool = false,
    callee_target: BindingRef = BindingRef { binding: 0 },
    callee_unit: u32 = 0,
    callee_env: Env = Env {},
    callee_argc: i64 = 0,
    callee_args: u32[4] = [0; 4],
    callee_params: u32[4] = [0; 4],
    callee_param_tags: wasmty::Tag[4] = [wasmty::Tag.unit; 4],
    cond_expr: u32 = 0,
    payload_expr: u32 = 0,
    has_rhs_stage: bool = false,
    rhs_param_b: u32 = 0,
    rhs_expr: u32 = 0,
}

fn matchMaskedRangeU32Reduce(
    g: Generator&,
    f: const Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: Vals,
    carry_in_place: const bool[64]&,
) -> MaskedRangeMatch {
    var out = MaskedRangeMatch {};
    let m .= g.units[f.unit - 1];
    let pat = m.pattern(info.pattern);
    if pat.tag != core::PatternTag.bind { return out; }
    out.iter_b = pat.a;

    let carries = m.loopCarries(loop_id);
    if carries.len == 0 || carries.len > 64 { return out; }
    for carry, ci in carries {
        if carry_in_place[ci] { continue; }
        if out.acc_ci >= 0 || carry.backedge == 0 { return out; }
        let iv = g.s.vals[iteration.start + ci];
        if iv.len != 1 || tagOf(g, iv.ty) != wasmty::Tag.u32_ { return out; }
        out.acc_ci = ci;
    }
    if out.acc_ci < 0 { return out; }
    let acc_iter = carries[out.acc_ci].iteration;
    let acc_back = carries[out.acc_ci].backedge;

    let body_node = unwrapSingleBody(m, info.body);
    if body_node == 0 { return out; }
    let bn = m.node(body_node);

    // Shape A: `if cond(i): acc := acc (+|^) val(i)`
    if bn.tag == core::Tag.if_stmt && bn.c == 0 {
        let merges = m.branchMerges(body_node);
        if merges.len != 1 || merges[0].result != acc_back || merges[0].else_binding != acc_iter { return out; }
        let tstmt = unwrapSingleBody(m, bn.b);
        if tstmt == 0 { return out; }
        let tn = m.node(tstmt);
        if tn.tag != core::Tag.bind || tn.c >= 2 || tn.a != merges[0].then_binding { return out; }
        let en = m.node(tn.b);
        let is_op = en.tag == core::Tag.scalar || (en.tag == core::Tag.associated && en.op != core::Op.none);
        if !is_op || (en.op != core::Op.add && en.op != core::Op.bit_xor) { return out; }
        var val_e: u32 = 0;
        if localRef(m, en.a) == acc_iter { val_e = en.b; }
        else if localRef(m, en.b) == acc_iter { val_e = en.a; }
        else { return out; }
        out.is_xor = en.op == core::Op.bit_xor;
        out.callee_unit = f.unit;
        out.callee_env = f.env;
        out.cond_expr = bn.a;
        out.payload_expr = val_e;
        out.matched = true;
        return out;
    }

    // Shape B: `[let v = opt_expr;] if let $Just x = v: acc := acc (+|^) rhs(x)`
    var opt_expr: u32 = 0;
    var match_node: u32 = 0;
    if bn.tag == core::Tag.match_ {
        let minputs = m.matchInputs(body_node);
        if minputs.len == 1 {
            opt_expr = minputs[0];
            match_node = body_node;
        }
    } else if bn.tag == core::Tag.suite || bn.tag == core::Tag.block_ {
        let ch = m.children(body_node);
        if ch.len == 2 {
            let s0 = m.node(ch[0]);
            let s1 = m.node(ch[1]);
            if s0.tag == core::Tag.bind && s0.c < 2 && s1.tag == core::Tag.match_ {
                let minputs = m.matchInputs(ch[1]);
                if minputs.len == 1 && localRef(m, minputs[0]) == s0.a {
                    opt_expr = s0.b;
                    match_node = ch[1];
                }
            }
        }
    }
    if match_node == 0 || opt_expr == 0 { return out; }

    let minfo = m.matchInfo(match_node);
    let marms = m.matchArms(match_node);
    let merges = m.branchMerges(match_node);
    if !minfo.statement || marms.len != 2 || marms[0].guard_ != 0 || !isNoopWildcardArm(m, marms[1]) { return out; }
    if merges.len != 1 || merges[0].result != acc_back || merges[0].else_binding != acc_iter { return out; }
    let rows = m.armRows(marms[0]);
    if rows.len != 1 || m.rowPatterns(rows[0]).len != 1 { return out; }
    let p_pat = m.pattern(m.rowPatterns(rows[0])[0]);
    let arm_stmt = unwrapSingleBody(m, marms[0].body);
    if p_pat.tag != core::PatternTag.constructor || p_pat.b == 0 ||
        m.pattern(p_pat.b).tag != core::PatternTag.bind || arm_stmt == 0 { return out; }
    let match_tag = m.constructor(p_pat.a).tag;
    let x_b = m.pattern(p_pat.b).a;
    let asn = m.node(arm_stmt);
    if asn.tag != core::Tag.bind || asn.c >= 2 || asn.a != merges[0].then_binding { return out; }
    let en = m.node(asn.b);
    let is_op = en.tag == core::Tag.scalar || (en.tag == core::Tag.associated && en.op != core::Op.none);
    if !is_op || (en.op != core::Op.add && en.op != core::Op.bit_xor) { return out; }
    var rhs_e: u32 = 0;
    if localRef(m, en.a) == acc_iter { rhs_e = en.b; }
    else if localRef(m, en.b) == acc_iter { rhs_e = en.a; }
    else { return out; }

    let opt_ty, otok = lowerInEnv(g, m, m.typeOf(opt_expr), f.env);
    if !otok || tagOf(g, opt_ty) != wasmty::Tag.nominal { return out; }
    let cases, cerr = g.types.variants(opt_ty);
    if cerr != Error.none || cases.len < 2 { return out; }
    let vpos, vperr = variantPosition(g, f, cases, match_tag, match_node);
    if vperr != Error.none ||
        tagOf(g, g.types.variant_payloads[cases.payloads + vpos]) != wasmty::Tag.u32_ { return out; }

    var if_unit: u32 = f.unit;
    var if_env = f.env;
    var if_node: u32 = 0;
    let on = m.node(opt_expr);
    if on.tag == core::Tag.if_value {
        if_node = opt_expr;
    } else if on.tag == core::Tag.call {
        let cinfo = m.call(opt_expr);
        if cinfo.arguments.len == 0 || cinfo.arguments.len > 4 { return out; }
        let target = followAliasTarget(g, g.resolve(m, cinfo.target));
        if !g.hasUnit(target.unit) { return out; }
        let tm .= g.units[target.unit - 1];
        let tbody .= tm.body(target.binding);
        if !tbody || !tbody.is_function || tbody.runtime { return out; }
        let tparams = tm.bodyParameters(tbody);
        if tparams.len != cinfo.arguments.len { return out; }
        var arg_tys: Ty[4] = [0; 4];
        for ai in 0..tparams.len {
            let aty, ok_a = lowerInEnv(g, m, m.typeOf(cinfo.arguments[ai]), f.env);
            if !ok_a || !isSparkLaneTag(tagOf(g, aty)) { return out; }
            arg_tys[ai] = aty;
        }
        var curried_ty = opt_ty;
        var ri = tparams.len;
        while ri > 0 {
            ri -= 1;
            let wrapped, werr = g.types.function(arg_tys[ri], curried_ty);
            if werr != Error.none { return out; }
            curried_ty = wrapped;
        }
        var sub_env = Env {};
        g.types.match_(tm, tm.binding(tbody.binding).ty, curried_ty, sub_env);
        if tbody.scheme.obligations.len != 0 {
            if g.solveObligationsPublic(tm, tbody.scheme.obligations, sub_env) != Error.none {
                g.dropFailure();
                return out;
            }
        }
        let peeled = peelStreamExpr(tm, tbody.root);
        if peeled == 0 || tm.node(peeled).tag != core::Tag.if_value { return out; }
        out.has_callee = true;
        out.callee_target = target;
        if_unit = target.unit;
        if_env = sub_env;
        if_node = peeled;
        out.callee_argc = tparams.len;
        for ai in 0..tparams.len {
            out.callee_args[ai] = cinfo.arguments[ai];
            out.callee_params[ai] = tparams[ai].binding;
            out.callee_param_tags[ai] = tagOf(g, arg_tys[ai]);
        }
    } else {
        return out;
    }

    let im .= g.units[if_unit - 1];
    let ifn = im.node(if_node);
    let tb_id = peelStreamExpr(im, ifn.b);
    let eb_id = peelStreamExpr(im, ifn.c);
    if tb_id == 0 || eb_id == 0 { return out; }
    let tbn = im.node(tb_id);
    let ebn = im.node(eb_id);
    if tbn.tag != core::Tag.construct || ebn.tag != core::Tag.construct { return out; }
    let t_tag = im.constructor(tbn.a).tag;
    let e_tag = im.constructor(ebn.a).tag;
    if hasConstructorInvariants(g, im, tbn.ty, t_tag) || hasConstructorInvariants(g, im, ebn.ty, e_tag) { return out; }
    if t_tag == match_tag && tbn.b != 0 && e_tag != match_tag && ebn.b == 0 {
        out.invert_mask = false;
        out.payload_expr = tbn.b;
    } else if e_tag == match_tag && ebn.b != 0 && t_tag != match_tag && tbn.b == 0 {
        out.invert_mask = true;
        out.payload_expr = ebn.b;
    } else {
        return out;
    }
    out.cond_expr = ifn.a;
    out.callee_unit = if_unit;
    out.callee_env = if_env;
    out.is_xor = en.op == core::Op.bit_xor;
    if localRef(m, rhs_e) != x_b {
        out.has_rhs_stage = true;
        out.rhs_param_b = x_b;
        out.rhs_expr = rhs_e;
    }
    out.matched = true;
    return out;
}

// 16-wide (4x unrolled `i32x4`) branchless masked SIMD reduction for counted U32
// range loops of the form:
//   (A) `for i in start..end: if cond(i): acc := acc (+|^) val(i)`
//   (B) `for i in start..end: [let v =] opt(i); if let $Just x = v: acc := acc (+|^) rhs(x)`
// where `opt(i)` is an inline `if cond then $Just payload else $Nothing` (or swapped)
// or a direct call to a pure leaf function with that body.
fn tryEmitMaskedRangeU32ReduceImpl(
    plan: SparkVecPlan&,
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: Vals,
    carry_in_place: const bool[64]&,
    index: u32,
    end_local: u32,
) -> Error {
    if mayFork(g, f) || info.kind != core::LoopKind.range || info.pattern == 0 || info.body == 0 {
        return Error.none;
    }
    let mr = matchMaskedRangeU32Reduce(g, f, loop_id, info, iteration, carry_in_place);
    if !mr.matched { return Error.none; }
    let acc_ci = mr.acc_ci;
    let iter_b = mr.iter_b;
    let is_xor = mr.is_xor;
    let invert_mask = mr.invert_mask;
    let has_callee = mr.has_callee;
    let callee_target = mr.callee_target;
    let callee_unit = mr.callee_unit;
    let callee_env = mr.callee_env;
    let callee_argc = mr.callee_argc;
    let callee_args = mr.callee_args;
    let callee_params = mr.callee_params;
    let callee_param_tags = mr.callee_param_tags;
    let cond_expr = mr.cond_expr;
    let payload_expr = mr.payload_expr;
    let has_rhs_stage = mr.has_rhs_stage;
    let rhs_param_b = mr.rhs_param_b;
    let rhs_expr = mr.rhs_expr;

    // Validate expressions with checkVecExpr (streams forbidden for zero extra bounds checks).
    plan.is_range = false;
    plan.iter_tag = wasmty::Tag.u32_;
    plan.out_tag = wasmty::Tag.u32_;
    plan.budget = 256;

    if has_callee {
        plan.spark_unit = f.unit;
        plan.iter_binding = iter_b;
        plan.locals_len = 1;
        plan.locals[0] = SparkVecLocal { unit: f.unit, binding: iter_b, tag: wasmty::Tag.u32_, is_mask: false, invariant: false };
        for ai in 0..callee_argc {
            if !checkVecExpr(g, f, plan, g.units[f.unit - 1], f.env, callee_args[ai], 0, 0, false) {
                return Error.none;
            }
        }
        if plan.streams_len != 0 { return Error.none; }
        let caller_hoisted = plan.hoisted_len;
        plan.spark_unit = callee_unit;
        plan.iter_binding = 0;
        plan.locals_len = callee_argc;
        for ai in 0..callee_argc {
            plan.locals[ai] = SparkVecLocal {
                unit: callee_unit,
                binding: callee_params[ai],
                tag: callee_param_tags[ai],
                is_mask: callee_param_tags[ai] == wasmty::Tag.boolean,
                invariant: false,
            };
        }
        let cm .= g.units[callee_unit - 1];
        if !checkVecExpr(g, f, plan, cm, callee_env, cond_expr, 0, 0, false) ||
            !checkVecExpr(g, f, plan, cm, callee_env, payload_expr, 0, 0, false) {
            return Error.none;
        }
        if plan.streams_len != 0 || plan.hoisted_len != caller_hoisted {
            return Error.none;
        }
    } else {
        plan.spark_unit = f.unit;
        plan.iter_binding = iter_b;
        plan.locals_len = 1;
        plan.locals[0] = SparkVecLocal { unit: f.unit, binding: iter_b, tag: wasmty::Tag.u32_, is_mask: false, invariant: false };
        let fm .= g.units[f.unit - 1];
        if !checkVecExpr(g, f, plan, fm, f.env, cond_expr, 0, 0, false) ||
            !checkVecExpr(g, f, plan, fm, f.env, payload_expr, 0, 0, false) {
            return Error.none;
        }
        if plan.streams_len != 0 { return Error.none; }
    }
    if has_rhs_stage {
        plan.spark_unit = f.unit;
        plan.iter_binding = iter_b;
        plan.locals_len = 2;
        plan.locals[0] = SparkVecLocal { unit: f.unit, binding: iter_b, tag: wasmty::Tag.u32_, is_mask: false, invariant: false };
        plan.locals[1] = SparkVecLocal { unit: f.unit, binding: rhs_param_b, tag: wasmty::Tag.u32_, is_mask: false, invariant: false };
        if !checkVecExpr(g, f, plan, g.units[f.unit - 1], f.env, rhs_expr, 0, 0, false) {
            return Error.none;
        }
        if plan.streams_len != 0 { return Error.none; }
    }

    if has_callee && callee_target.binding != 0 {
        g.recordInlined(callee_target.unit, callee_target.binding);
    }

    // simd_n = if end_local > index then (end_local - index) & -16 else 0
    let simd_n = local32(g, f);
    lget(g, end_local);
    lget(g, index);
    op(g, OP_i32_gt_u);
    let cnt_if = open(g, f, OP_if_);
    lget(g, end_local);
    lget(g, index);
    op(g, OP_i32_sub);
    i32Const(g, 0xfffffff0);
    op(g, OP_i32_and);
    lset(g, simd_n);
    popCheckedArraysAt(f, cnt_if);
    op(g, OP_else_);
    i32Const(g, 0);
    lset(g, simd_n);
    close(g, f);

    lget(g, simd_n);
    i32Const(g, 0);
    op(g, OP_i32_gt_u);
    let guard_if = open(g, f, OP_if_);

    emitHoistPlanScalars(g, f, plan);
    let rem = local32(g, f);
    lget(g, simd_n);
    lset(g, rem);
    let vidx = local(g, f, VT_v128);
    lget(g, index);
    simdOp(g, SIMD_i32x4_splat);
    v128ConstWords(g, 0, 1, 2, 3);
    simdOp(g, SIMD_i32x4_add);
    lset(g, vidx);
    let vstep4 = local(g, f, VT_v128);
    v128Const4(g, 4);
    lset(g, vstep4);
    let vacc0 = local(g, f, VT_v128); v128Const4(g, 0); lset(g, vacc0);
    let vacc1 = local(g, f, VT_v128); v128Const4(g, 0); lset(g, vacc1);
    let vmask = local(g, f, VT_v128);
    let vpay = local(g, f, VT_v128);
    var arg_vlocs: u32[4] = [0; 4];
    for ai in 0..callee_argc { arg_vlocs[ai] = local(g, f, VT_v128); }
    var vop = SIMD_i32x4_add;
    var sop = OP_i32_add;
    if is_xor { vop = SIMD_v128_xor; sop = OP_i32_xor; }

    let r_exit = open(g, f, OP_block);
    let r_top = open(g, f, OP_loop);
    lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, r_exit);

    for ustep in 0..4 {
        if has_callee {
            plan.spark_unit = f.unit;
            plan.iter_binding = iter_b;
            plan.locals_len = 1;
            plan.locals[0] = SparkVecLocal { unit: f.unit, binding: iter_b, tag: wasmty::Tag.u32_, vlocal: vidx, is_mask: false, invariant: false };
            for ai in 0..callee_argc {
                let aerr = emitVecExpr(g, f, plan, g.units[f.unit - 1], f.env, callee_args[ai], false);
                if aerr != Error.none { return aerr; }
                lset(g, arg_vlocs[ai]);
            }
            plan.spark_unit = callee_unit;
            plan.iter_binding = 0;
            plan.locals_len = callee_argc;
            for ai in 0..callee_argc {
                plan.locals[ai] = SparkVecLocal {
                    unit: callee_unit,
                    binding: callee_params[ai],
                    tag: callee_param_tags[ai],
                    vlocal: arg_vlocs[ai],
                    is_mask: callee_param_tags[ai] == wasmty::Tag.boolean,
                    invariant: false,
                };
            }
            let cerr = emitVecExpr(g, f, plan, g.units[callee_unit - 1], callee_env, cond_expr, false);
            if cerr != Error.none { return cerr; }
            if invert_mask { simdOp(g, SIMD_v128_not); }
            lset(g, vmask);
            let perr = emitVecExpr(g, f, plan, g.units[callee_unit - 1], callee_env, payload_expr, false);
            if perr != Error.none { return perr; }
        } else {
            plan.spark_unit = f.unit;
            plan.iter_binding = iter_b;
            plan.locals_len = 1;
            plan.locals[0] = SparkVecLocal { unit: f.unit, binding: iter_b, tag: wasmty::Tag.u32_, vlocal: vidx, is_mask: false, invariant: false };
            let cerr = emitVecExpr(g, f, plan, g.units[f.unit - 1], f.env, cond_expr, false);
            if cerr != Error.none { return cerr; }
            if invert_mask { simdOp(g, SIMD_v128_not); }
            lset(g, vmask);
            let perr = emitVecExpr(g, f, plan, g.units[f.unit - 1], f.env, payload_expr, false);
            if perr != Error.none { return perr; }
        }
        if has_rhs_stage {
            lset(g, vpay);
            plan.spark_unit = f.unit;
            plan.iter_binding = iter_b;
            plan.locals_len = 2;
            plan.locals[0] = SparkVecLocal { unit: f.unit, binding: iter_b, tag: wasmty::Tag.u32_, vlocal: vidx, is_mask: false, invariant: false };
            plan.locals[1] = SparkVecLocal { unit: f.unit, binding: rhs_param_b, tag: wasmty::Tag.u32_, vlocal: vpay, is_mask: false, invariant: false };
            let rerr = emitVecExpr(g, f, plan, g.units[f.unit - 1], f.env, rhs_expr, false);
            if rerr != Error.none { return rerr; }
        }
        lget(g, vmask);
        simdOp(g, SIMD_v128_and);
        let target_acc = if (ustep & 1) == 0 { vacc0 } else { vacc1 };
        lget(g, target_acc);
        simdOp(g, vop);
        lset(g, target_acc);
        lget(g, vidx);
        lget(g, vstep4);
        simdOp(g, SIMD_i32x4_add);
        lset(g, vidx);
    }

    lget(g, rem); i32Const(g, 16); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, r_top);
    close(g, f);
    close(g, f);

    let vtot = local(g, f, VT_v128);
    lget(g, vacc0); lget(g, vacc1); simdOp(g, vop); lset(g, vtot);
    let cloc = w(g, g.s.vals[iteration.start + acc_ci], 0);
    lget(g, cloc);
    for lane in 0..4 {
        lget(g, vtot);
        simdLaneOp(g, SIMD_i32x4_extract_lane, lane as u8);
        op(g, sop);
    }
    lset(g, cloc);

    lget(g, index);
    lget(g, simd_n);
    op(g, OP_i32_add);
    lset(g, index);

    popCheckedArraysAt(f, guard_if);
    close(g, f);
    f.checked_elems_len = 0;
    return Error.none;
}

fn tryEmitRangeStreamOrMaskedReduce(
    plan: SparkVecPlan&,
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: Vals,
    carry_in_place: const bool[64]&,
    index: u32,
    seed_flags: u32,
    end_local: u32,
) -> Error {
    plan = SparkVecPlan { loop_id: loop_id, .. };
    let zerr = tryEmitZippedStreamVectorReduceImpl(plan, g, f, loop_id, info, iteration, carry_in_place, index, seed_flags, end_local);
    if zerr != Error.none { return zerr; }
    plan = SparkVecPlan { loop_id: loop_id, .. };
    return tryEmitMaskedRangeU32ReduceImpl(plan, g, f, loop_id, info, iteration, carry_in_place, index, end_local);
}

// 7A: 4-wide branchless `v128` SIMD reduction for 16-byte `Maybe Vec3` read-only pool scans:
//   for i in start .. end:
//     if let $Just ($Pos { x, y, z }) = pos[i]:
//       sum := sum (+|^) F32.to_{u32,i32} (f_expr(x, y, z))
// Loads 4 consecutive 16-byte elements in descending order (48,32,16,0 => 1 wtime bounds check),
// performs a 4x4 SoA transpose via 8 `i8x16.shuffle`s into [vtag, vx, vy, vz], evaluates `f_expr`
// in exact IEEE-754 left-to-right `f32x4`, converts via `i32x4.trunc_sat_f32x4_{u,s}`, masks out
// `$Nothing` lanes branchlessly with `i32x4.eq(vtag, 0)`, and accumulates into `vacc`.
fn matchVec3F32ToInt(g: Generator&, m: const Module&, id: u32) -> bool, bool, u32 {
    if id == 0 { return false, false, 0; }
    let n = m.node(id);
    if n.tag == core::Tag.scalar || (n.tag == core::Tag.associated && n.op != core::Op.none) {
        if n.op == core::Op.convert_f32_u32 { return true, false, n.a; }
        if n.op == core::Op.convert_f32_i32 { return true, true, n.a; }
    } else if n.tag == core::Tag.call {
        let info = m.call(id);
        if info.arguments.len == 1 {
            let target = recordAliasChain(g, g.resolve(m, info.target));
            if g.hasUnit(target.unit) {
                let tm .= g.units[target.unit - 1];
                let alias, has_alias = primitiveAlias(tm, target.binding);
                if has_alias {
                    let pop = tm.primitive(alias).op;
                    if pop == core::Op.convert_f32_u32 { return true, false, info.arguments[0]; }
                    if pop == core::Op.convert_f32_i32 { return true, true, info.arguments[0]; }
                }
            }
        }
    }
    return false, false, 0;
}
recursive fn checkVec3F32Expr(
    g: Generator&,
    f: const Fn&,
    m: const Module&,
    id: u32,
    p_bs: const u32[3]&,
    iter_b: u32,
    sum_b: u32,
    depth: i64,
) -> bool {
    if id == 0 || depth > 12 { return false; }
    let ty, tok = lowerInEnv(g, m, m.typeOf(id), f.env);
    if !tok || tagOf(g, ty) != wasmty::Tag.f32_ { return false; }
    let n = m.node(id);
    if n.tag == core::Tag.constant { return true; }
    if n.tag == core::Tag.reference {
        let b = localRef(m, id);
        if b == 0 || b == iter_b || b == sum_b { return false; }
        if b == p_bs[0] || b == p_bs[1] || b == p_bs[2] { return true; }
        let _, is_cell = withCellType(g, f, b);
        if is_cell { return false; }
        let bv, bok = bindGet(g, f, b);
        return bok && bv.len == 1 && tagOf(g, bv.ty) == wasmty::Tag.f32_;
    }
    if n.tag == core::Tag.scalar || (n.tag == core::Tag.associated && n.op != core::Op.none) {
        if n.b == 0 {
            if n.op != core::Op.neg && n.op != core::Op.abs && n.op != core::Op.sqrt {
                return false;
            }
            return checkVec3F32Expr(g, f, m, n.a, p_bs, iter_b, sum_b, depth + 1);
        }
        if n.op != core::Op.add && n.op != core::Op.sub &&
            n.op != core::Op.mul && n.op != core::Op.div {
            return false;
        }
        return checkVec3F32Expr(g, f, m, n.a, p_bs, iter_b, sum_b, depth + 1) &&
            checkVec3F32Expr(g, f, m, n.b, p_bs, iter_b, sum_b, depth + 1);
    }
    return false;
}
recursive fn emitVec3F32Expr(
    g: Generator&,
    f: const Fn&,
    m: const Module&,
    id: u32,
    p_bs: const u32[3]&,
    v_xyz: const u32[3]&,
) {
    let n = m.node(id);
    if n.tag == core::Tag.constant {
        reloc::unpatchableOperand(m.unit, id);
        v128Const4(g, n.a);
        return;
    }
    if n.tag == core::Tag.reference {
        let b = localRef(m, id);
        if b == p_bs[0] { lget(g, v_xyz[0]); return; }
        if b == p_bs[1] { lget(g, v_xyz[1]); return; }
        if b == p_bs[2] { lget(g, v_xyz[2]); return; }
        let bv, _ = bindGet(g, f, b);
        lget(g, w(g, bv, 0));
        simdOp(g, SIMD_f32x4_splat);
        return;
    }
    if n.b == 0 {
        emitVec3F32Expr(g, f, m, n.a, p_bs, v_xyz);
        if n.op == core::Op.neg { simdOp(g, SIMD_f32x4_neg); }
        else if n.op == core::Op.abs { simdOp(g, SIMD_f32x4_abs); }
        else { simdOp(g, SIMD_f32x4_sqrt); }
        return;
    }
    if wasm::relaxedSimdEnabled() && (n.op == core::Op.add || n.op == core::Op.sub) {
        if n.op == core::Op.add {
            let lmul, lx, ly = matchVecF32Mul(g, m, f.env, n.a);
            if lmul {
                emitVec3F32Expr(g, f, m, lx, p_bs, v_xyz);
                emitVec3F32Expr(g, f, m, ly, p_bs, v_xyz);
                emitVec3F32Expr(g, f, m, n.b, p_bs, v_xyz);
                simdOp(g, SIMD_f32x4_relaxed_madd);
                return;
            }
            let rmul, rx, ry = matchVecF32Mul(g, m, f.env, n.b);
            if rmul {
                emitVec3F32Expr(g, f, m, rx, p_bs, v_xyz);
                emitVec3F32Expr(g, f, m, ry, p_bs, v_xyz);
                emitVec3F32Expr(g, f, m, n.a, p_bs, v_xyz);
                simdOp(g, SIMD_f32x4_relaxed_madd);
                return;
            }
        } else {
            let rmul, rx, ry = matchVecF32Mul(g, m, f.env, n.b);
            if rmul {
                emitVec3F32Expr(g, f, m, rx, p_bs, v_xyz);
                emitVec3F32Expr(g, f, m, ry, p_bs, v_xyz);
                emitVec3F32Expr(g, f, m, n.a, p_bs, v_xyz);
                simdOp(g, SIMD_f32x4_relaxed_nmadd);
                return;
            }
        }
    }
    emitVec3F32Expr(g, f, m, n.a, p_bs, v_xyz);
    emitVec3F32Expr(g, f, m, n.b, p_bs, v_xyz);
    if n.op == core::Op.add { simdOp(g, SIMD_f32x4_add); }
    else if n.op == core::Op.sub { simdOp(g, SIMD_f32x4_sub); }
    else if n.op == core::Op.mul { simdOp(g, SIMD_f32x4_mul); }
    else { simdOp(g, SIMD_f32x4_div); }
}
fn tryEmitVec3MaybeReductionLoop(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: Vals,
    carry_in_place: const bool[64]&,
    index: u32,
    end_local: u32,
) -> Error {
    if mayFork(g, f) || info.kind != core::LoopKind.range || info.pattern == 0 || info.body == 0 {
        return Error.none;
    }
    var arr_b: u32 = 0;
    var p_bs: u32[3] = [0; 3];
    var f_expr_id: u32 = 0;
    var sum_ci: i64 = -1;
    var is_xor = false;
    var is_signed_conv = false;
    var matched = false;

    {
        let m .= g.units[f.unit - 1];
        let pat = m.pattern(info.pattern);
        if pat.tag != core::PatternTag.bind { return Error.none; }
        let iter_b = pat.a;

        let carries = m.loopCarries(loop_id);
        if carries.len == 0 || carries.len > 64 { return Error.none; }
        var sum_iter: u32 = 0;
        var sum_back: u32 = 0;
        for carry, ci in carries {
            if carry_in_place[ci] { continue; }
            if sum_ci >= 0 || carry.backedge == 0 { return Error.none; }
            let iv = g.s.vals[iteration.start + ci];
            if iv.len != 1 || tagOf(g, iv.ty) != wasmty::Tag.u32_ { return Error.none; }
            sum_ci = ci;
            sum_iter = carry.iteration;
            sum_back = carry.backedge;
        }
        if sum_ci < 0 { return Error.none; }

        let body_node = unwrapSingleBody(m, info.body);
        if body_node == 0 || m.node(body_node).tag != core::Tag.match_ { return Error.none; }
        let minfo = m.matchInfo(body_node);
        let minputs = m.matchInputs(body_node);
        let marms = m.matchArms(body_node);
        if !minfo.statement || minputs.len != 1 || marms.len != 2 || marms[0].guard_ != 0 || !isNoopWildcardArm(m, marms[1]) {
            return Error.none;
        }
        let rok, arr_n, idx_n = resolveLazyVariantArrayRead(g, f, m, minputs[0]);
        if !rok || localRef(m, idx_n) != iter_b { return Error.none; }
        arr_b = localRef(m, arr_n);
        if arr_b == 0 { return Error.none; }
        let av, aok = bindGet(g, f, arr_b);
        if !aok || tagOf(g, av.ty) != wasmty::Tag.array { return Error.none; }
        let elem_ty, eierr = g.types.lower(m, m.typeOf(minputs[0]), f.env);
        if eierr != Error.none { g.dropFailure(); return Error.none; }
        if tagOf(g, elem_ty) != wasmty::Tag.nominal { return Error.none; }
        let boxed, berr = isBoxed(g, f, elem_ty, body_node);
        let step, serr = stride(g, f, elem_ty, body_node);
        if berr != Error.none || boxed || serr != Error.none || step != 16 {
            return Error.none;
        }
        let cases, cerr = g.types.variants(elem_ty);
        if cerr != Error.none || cases.len <= 1 { return Error.none; }
        let vpos, vperr = variantPosition(g, f, cases, 0, body_node);
        if vperr != Error.none { return Error.none; }
        let payload_ty = g.types.variant_payloads[cases.payloads + vpos];
        let rows = m.armRows(marms[0]);
        if rows.len != 1 || m.rowPatterns(rows[0]).len != 1 { return Error.none; }
        let p_pat = m.pattern(m.rowPatterns(rows[0])[0]);
        if p_pat.tag != core::PatternTag.constructor || m.constructor(p_pat.a).tag != 0 {
            return Error.none;
        }
        if !extract3F32PayloadPat(g, m, p_pat.b, payload_ty, p_bs) { return Error.none; }

        let arm_stmt = unwrapSingleBody(m, marms[0].body);
        if arm_stmt == 0 { return Error.none; }
        let asn = m.node(arm_stmt);
        if asn.tag != core::Tag.bind || asn.c >= 2 { return Error.none; }
        let merges = m.branchMerges(body_node);
        if merges.len != 1 || merges[0].result != sum_back || merges[0].then_binding != asn.a || merges[0].else_binding != sum_iter {
            return Error.none;
        }
        let en = m.node(asn.b);
        let is_op = en.tag == core::Tag.scalar || (en.tag == core::Tag.associated && en.op != core::Op.none);
        if !is_op || (en.op != core::Op.add && en.op != core::Op.bit_xor) {
            return Error.none;
        }
        var rhs: u32 = 0;
        if localRef(m, en.a) == sum_iter { rhs = en.b; }
        else if localRef(m, en.b) == sum_iter { rhs = en.a; }
        else { return Error.none; }
        let cok, csigned, farg = matchVec3F32ToInt(g, m, rhs);
        if !cok || !checkVec3F32Expr(g, f, m, farg, p_bs, iter_b, sum_iter, 0) {
            return Error.none;
        }
        f_expr_id = farg;
        is_xor = en.op == core::Op.bit_xor;
        is_signed_conv = csigned;
        matched = true;
    }
    if !matched { return Error.none; }

    let av, _ = bindGet(g, f, arr_b);
    let ada = findDirectArrayBySlot(f, w(g, av, 0));
    if ada >= 0 && isDirectNonAos(f.direct_arrays[ada]) { return Error.none; }
    let arr_base, arr_len = ensureCheckedArray(g, f, av);

    let simd_n = local32(g, f);
    lget(g, end_local);
    lget(g, index);
    op(g, OP_i32_gt_u);
    let cnt_if = open(g, f, OP_if_);
    lget(g, end_local);
    lget(g, index);
    op(g, OP_i32_sub);
    i32Const(g, 0xfffffffc);
    op(g, OP_i32_and);
    lset(g, simd_n);
    popCheckedArraysAt(f, cnt_if);
    op(g, OP_else_);
    i32Const(g, 0);
    lset(g, simd_n);
    close(g, f);

    // Guard: simd_n > 0 && end_local <= arr_len (exact OOB trap order preserved in scalar tail!)
    lget(g, simd_n);
    i32Const(g, 0);
    op(g, OP_i32_gt_u);
    lget(g, end_local);
    lget(g, arr_len);
    op(g, OP_i32_le_u);
    op(g, OP_i32_and);
    let guard_if = open(g, f, OP_if_);

    let ptr = local32(g, f);
    lget(g, arr_base);
    lget(g, index);
    i32Const(g, 4);
    op(g, OP_i32_shl);
    op(g, OP_i32_add);
    lset(g, ptr);

    let rem = local32(g, f);
    lget(g, simd_n);
    lset(g, rem);

    let vacc = local(g, f, VT_v128); v128Const4(g, 0); lset(g, vacc);
    let vzero = local(g, f, VT_v128); v128Const4(g, 0); lset(g, vzero);
    let v0 = local(g, f, VT_v128);
    let v1 = local(g, f, VT_v128);
    let v2 = local(g, f, VT_v128);
    let v3 = local(g, f, VT_v128);
    let t01 = local(g, f, VT_v128);
    let t23 = local(g, f, VT_v128);
    let vtag = local(g, f, VT_v128);
    var v_xyz: u32[3] = [0; 3];
    v_xyz[0] = local(g, f, VT_v128);
    v_xyz[1] = local(g, f, VT_v128);
    v_xyz[2] = local(g, f, VT_v128);

    let r_exit = open(g, f, OP_block);
    let r_top = open(g, f, OP_loop);
    lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, r_exit);

    // Descending 48,32,16,0 v128.load => 1 software bounds check per 4 entities (64 bytes)!
    lget(g, ptr); simdMemOp(g, SIMD_v128_load, 2, 48); lset(g, v3);
    lget(g, ptr); simdMemOp(g, SIMD_v128_load, 2, 32); lset(g, v2);
    lget(g, ptr); simdMemOp(g, SIMD_v128_load, 2, 16); lset(g, v1);
    lget(g, ptr); simdMemOp(g, SIMD_v128_load, 2, 0);  lset(g, v0);

    // 4x4 SoA transpose via 8 shuffles (peak <= 10 live XMMs -> zero spills!):
    lget(g, v0); lget(g, v1); emitI32x4Shuffle(g, 0, 4, 1, 5); lset(g, t01);
    lget(g, v2); lget(g, v3); emitI32x4Shuffle(g, 0, 4, 1, 5); lset(g, t23);
    lget(g, t01); lget(g, t23); emitI32x4Shuffle(g, 0, 1, 4, 5); lset(g, vtag);
    lget(g, t01); lget(g, t23); emitI32x4Shuffle(g, 2, 3, 6, 7); lset(g, v_xyz[0]);

    lget(g, v0); lget(g, v1); emitI32x4Shuffle(g, 2, 6, 3, 7); lset(g, t01);
    lget(g, v2); lget(g, v3); emitI32x4Shuffle(g, 2, 6, 3, 7); lset(g, t23);
    lget(g, t01); lget(g, t23); emitI32x4Shuffle(g, 0, 1, 4, 5); lset(g, v_xyz[1]);
    lget(g, t01); lget(g, t23); emitI32x4Shuffle(g, 2, 3, 6, 7); lset(g, v_xyz[2]);

    // Evaluate F32 expression in exact AST order, convert to U32/I32, mask branchlessly by tag == 0!
    lget(g, vacc);
    emitVec3F32Expr(g, f, g.units[f.unit - 1], f_expr_id, p_bs, v_xyz);
    if wasm::relaxedSimdEnabled() {
        if is_signed_conv { simdOp(g, SIMD_i32x4_relaxed_trunc_f32x4_s); }
        else { simdOp(g, SIMD_i32x4_relaxed_trunc_f32x4_u); }
    } else if is_signed_conv { simdOp(g, SIMD_i32x4_trunc_sat_f32x4_s); }
    else { simdOp(g, SIMD_i32x4_trunc_sat_f32x4_u); }
    lget(g, vtag);
    lget(g, vzero);
    simdOp(g, SIMD_i32x4_eq);
    simdOp(g, SIMD_v128_and);
    if is_xor { simdOp(g, SIMD_v128_xor); } else { simdOp(g, SIMD_i32x4_add); }
    lset(g, vacc);

    lget(g, ptr); i32Const(g, 64); op(g, OP_i32_add); lset(g, ptr);
    lget(g, rem); i32Const(g, 4); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, r_top);
    close(g, f);
    close(g, f);

    let cloc = w(g, g.s.vals[iteration.start + sum_ci], 0);
    var sop = OP_i32_add;
    if is_xor { sop = OP_i32_xor; }
    lget(g, cloc);
    for lane in 0..4 {
        lget(g, vacc);
        simdLaneOp(g, SIMD_i32x4_extract_lane, lane as u8);
        op(g, sop);
    }
    lset(g, cloc);

    lget(g, index);
    lget(g, simd_n);
    op(g, OP_i32_add);
    lset(g, index);

    popCheckedArraysAt(f, guard_if);
    close(g, f);
    f.checked_elems_len = 0;
    return Error.none;
}

// 5E: 4-wide `v128` outer-loop SIMD for pure escape-time accumulation loops:
//   for px in start .. end:
//     let prelude_0 = ... ; ... ; let it = 0
//     for ever:
//       if it >= limit: break
//       ...
//       if escape_cond: break
//       ...
//       it := it + 1
//     total := total + it
// Runs 4 pixels simultaneously in `v128` with monotone lane disable (`v128.andnot`),
// `v128.any_true` early exit, exact `i32x4.sub(it_v, active_v)`, and scalar tail for `< 4` pixels.
recursive fn exprHasBitsOp(m: const Module&, id: u32, budget: i64&) -> bool {
    if id == 0 { return false; }
    if budget <= 0 { return true; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        constant, reference => { return false; },
        scalar, associated => {
            if n.op == core::Op.bits || n.op == core::Op.from_bits { return true; }
            return exprHasBitsOp(m, n.a, budget) || exprHasBitsOp(m, n.b, budget);
        },
        logical => { return exprHasBitsOp(m, n.a, budget) || exprHasBitsOp(m, n.b, budget); },
        if_value => { return exprHasBitsOp(m, n.a, budget) || exprHasBitsOp(m, n.b, budget) || exprHasBitsOp(m, n.c, budget); },
        return_, project => { return exprHasBitsOp(m, n.a, budget); },
        bind => { return exprHasBitsOp(m, n.b, budget); },
        block_, suite => {
            for c in m.children(id) { if exprHasBitsOp(m, c, budget) { return true; } }
            return false;
        },
        call => {
            for a in m.call(id).arguments { if exprHasBitsOp(m, a, budget) { return true; } }
            return false;
        },
        _ => { return true; },
    }
}
fn tryEmitVectorEscapeLoop(
    plan: SparkVecPlan&,
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: Vals,
    carry_in_place: const bool[64]&,
    index: u32,
    end_local: u32,
) -> Error {
    if mayFork(g, f) || info.kind != core::LoopKind.range || info.pattern == 0 || info.body == 0 {
        return Error.none;
    }

    var total_ci: i64 = -1;
    var limit_id: u32 = 0;
    var exit_cond_id: u32 = 0;
    var pre_b: u32[8] = [0; 8];
    var pre_expr: u32[8] = [0; 8];
    var pre_skip: bool[8] = [false; 8];
    var pre_len: i64 = 0;

    var ic_count: i64 = 0;
    var ic_incoming: u32[8] = [0; 8];
    var ic_iter: u32[8] = [0; 8];
    var ic_back: u32[8] = [0; 8];
    var ic_tag: wasmty::Tag[8] = [wasmty::Tag.unit; 8];
    var it_ci: i64 = -1;

    var pre_exit_b: u32[8] = [0; 8];
    var pre_exit_expr: u32[8] = [0; 8];
    var pre_exit_len: i64 = 0;
    var post_exit_b: u32[8] = [0; 8];
    var post_exit_expr: u32[8] = [0; 8];
    var post_exit_len: i64 = 0;

    plan = SparkVecPlan { loop_id: loop_id, .. };
    var matched = false;

    {
        let m .= g.units[f.unit - 1];
        let pat = m.pattern(info.pattern);
        if pat.tag != core::PatternTag.bind { return Error.none; }
        let iter_b = pat.a;

        let carries = m.loopCarries(loop_id);
        if carries.len == 0 || carries.len > 64 { return Error.none; }
        for carry, ci in carries {
            if carry_in_place[ci] { continue; }
            if total_ci >= 0 || carry.backedge == 0 { return Error.none; }
            let iv = g.s.vals[iteration.start + ci];
            if iv.len != 1 || tagOf(g, iv.ty) != wasmty::Tag.u32_ { return Error.none; }
            total_ci = ci;
        }
        if total_ci < 0 { return Error.none; }
        let total_iter = carries[total_ci].iteration;
        let total_back = carries[total_ci].backedge;

        let bn = m.node(info.body);
        if bn.tag != core::Tag.suite && bn.tag != core::Tag.block_ {
            return Error.none;
        }
        let ch = m.children(info.body);
        if ch.len < 3 || ch.len > 10 { return Error.none; }

        let inner_idx = ch.len - 2;
        let inner_id = ch[inner_idx];
        if m.node(inner_id).tag != core::Tag.loop_ { return Error.none; }
        let inner_info = m.loopInfo(inner_id);
        if inner_info.kind != core::LoopKind.forever || inner_info.body == 0 {
            return Error.none;
        }

        plan = SparkVecPlan {
            spark_unit: m.unit,
            loop_id: loop_id,
            is_range: true,
            iter_binding: iter_b,
            iter_tag: wasmty::Tag.u32_,
            out_tag: wasmty::Tag.u32_,
            budget: 256,
        };
        plan.locals[0] = SparkVecLocal {
            unit: m.unit,
            binding: iter_b,
            tag: wasmty::Tag.u32_,
            is_mask: false,
            invariant: false,
        };
        plan.locals_len = 1;

        // 1. Validate leading pure vectorizable prelude binds.
        for pi in 0..inner_idx {
            let cn = m.node(ch[pi]);
            if cn.tag != core::Tag.bind || cn.c >= 2 || m.binding(cn.a).scheme.variables.len != 0 {
                return Error.none;
            }
            let bty, bok = lowerInEnv(g, m, m.typeOf(cn.b), f.env);
            if !bok || !isSparkLaneTag(tagOf(g, bty)) || plan.locals_len >= 64 || pre_len >= 8 {
                return Error.none;
            }
            var bb: i64 = 64;
            if exprHasBitsOp(m, cn.b, bb) { return Error.none; }
            if !checkVecExpr(g, f, plan, m, f.env, cn.b, 0, 0, false) || plan.streams_len != 0 {
                return Error.none;
            }
            let btag = tagOf(g, bty);
            pre_b[pre_len] = cn.a;
            pre_expr[pre_len] = cn.b;
            pre_len += 1;
            plan.locals[plan.locals_len] = SparkVecLocal {
                unit: m.unit,
                binding: cn.a,
                tag: btag,
                is_mask: btag == wasmty::Tag.boolean,
                invariant: isInvariantScalarExpr(g, f, plan, m, f.env, cn.b, btag, 0),
            };
            plan.locals_len += 1;
        }

        // 2. Validate inner `for ever` carries: exactly one outgoing U32 counter `it` initialized to 0.
        let icarries = m.loopCarries(inner_id);
        if icarries.len == 0 || icarries.len > 8 { return Error.none; }
        ic_count = icarries.len;
        for ic, ci in icarries {
            if ic.backedge == 0 { return Error.none; }
            let cty, cok = lowerInEnv(g, m, m.binding(ic.iteration).ty, f.env);
            if !cok || !isSparkLaneTag(tagOf(g, cty)) { return Error.none; }
            let ctag = tagOf(g, cty);
            ic_incoming[ci] = ic.incoming;
            ic_iter[ci] = ic.iteration;
            ic_back[ci] = ic.backedge;
            ic_tag[ci] = ctag;
            if uses(g, f, ic.outgoing) != 0 {
                if it_ci >= 0 || ctag != wasmty::Tag.u32_ { return Error.none; }
                it_ci = ci;
            }
        }
        if it_ci < 0 { return Error.none; }

        // Verify `it` is initialized to constant 0 in the prelude!
        var it_pre_idx: i64 = -1;
        var it_init_node: u32 = 0;
        for pi in 0..pre_len {
            if pre_b[pi] == ic_incoming[it_ci] {
                let en = m.node(pre_expr[pi]);
                if en.tag == core::Tag.constant && en.a == 0 {
                    it_pre_idx = pi;
                    it_init_node = pre_expr[pi];
                    pre_skip[pi] = true;
                }
                break;
            }
        }
        if it_pre_idx < 0 { return Error.none; }

        // Register all non-`it` inner carry iterations in plan.locals (leaving `it` out so
        // checkVecExpr automatically rejects any expression reading `it` inside the escape loop!).
        for ci in 0..ic_count {
            if ci == it_ci { continue; }
            if findVecLocal(plan, m.unit, ic_incoming[ci]) < 0 {
                let bv, bok = bindGet(g, f, ic_incoming[ci]);
                if !bok || tagOf(g, bv.ty) != ic_tag[ci] { return Error.none; }
                let _, is_cell = withCellType(g, f, ic_incoming[ci]);
                if is_cell || ic_incoming[ci] == total_iter { return Error.none; }
            }
            if plan.locals_len >= 64 { return Error.none; }
            plan.locals[plan.locals_len] = SparkVecLocal {
                unit: m.unit,
                binding: ic_iter[ci],
                tag: ic_tag[ci],
                is_mask: ic_tag[ci] == wasmty::Tag.boolean,
                invariant: false,
            };
            plan.locals_len += 1;
        }

        // 3. Validate inner `for ever` body:
        //    ich[0]: `if it >= limit: break`
        //    ich[1..]: pure binds + exactly 1 `if escape_cond: break` + `it := it + 1`
        let ibn = m.node(inner_info.body);
        if ibn.tag != core::Tag.suite && ibn.tag != core::Tag.block_ {
            return Error.none;
        }
        let ich = m.children(inner_info.body);
        if ich.len < 3 || ich.len > 16 { return Error.none; }

        let s0 = m.node(ich[0]);
        if s0.tag != core::Tag.if_stmt || s0.c != 0 || !isBreakBody(m, s0.b) {
            return Error.none;
        }
        let c0 = m.node(s0.a);
        let c0_is_op = c0.tag == core::Tag.scalar || (c0.tag == core::Tag.associated && c0.op != core::Op.none);
        if !c0_is_op { return Error.none; }
        if c0.op == core::Op.greater_equal && localRef(m, c0.a) == ic_iter[it_ci] {
            limit_id = c0.b;
        } else if c0.op == core::Op.less_equal && localRef(m, c0.b) == ic_iter[it_ci] {
            limit_id = c0.a;
        } else {
            return Error.none;
        }
        let lim_ref = localRef(m, limit_id);
        if lim_ref == 0 && m.node(limit_id).tag != core::Tag.constant { return Error.none; }
        if lim_ref != 0 {
            if lim_ref == iter_b || lim_ref == total_iter || findVecLocal(plan, m.unit, lim_ref) >= 0 {
                return Error.none;
            }
            let _, is_cell = withCellType(g, f, lim_ref);
            if is_cell { return Error.none; }
        }

        var found_exit = false;
        var found_it_inc = false;
        var it_inc_node: u32 = 0;
        for si in 1..ich.len {
            let sn = m.node(ich[si]);
            if sn.tag == core::Tag.if_stmt && sn.c == 0 && isBreakBody(m, sn.b) {
                if found_exit { return Error.none; }
                let cty, cok = lowerInEnv(g, m, m.typeOf(sn.a), f.env);
                if !cok || tagOf(g, cty) != wasmty::Tag.boolean { return Error.none; }
                var bb: i64 = 64;
                if exprHasBitsOp(m, sn.a, bb) { return Error.none; }
                if !checkVecExpr(g, f, plan, m, f.env, sn.a, 0, 0, false) || plan.streams_len != 0 {
                    return Error.none;
                }
                exit_cond_id = sn.a;
                found_exit = true;
            } else if sn.tag == core::Tag.bind && sn.c < 2 && m.binding(sn.a).scheme.variables.len == 0 {
                if sn.a == ic_back[it_ci] {
                    if !found_exit || found_it_inc || !matchVarPlusConstOne(m, sn.b, ic_iter[it_ci]) {
                        return Error.none;
                    }
                    it_inc_node = sn.b;
                    found_it_inc = true;
                } else {
                    let bty, bok = lowerInEnv(g, m, m.typeOf(sn.b), f.env);
                    if !bok || !isSparkLaneTag(tagOf(g, bty)) || plan.locals_len >= 64 { return Error.none; }
                    var bb: i64 = 64;
                    if exprHasBitsOp(m, sn.b, bb) { return Error.none; }
                    if !checkVecExpr(g, f, plan, m, f.env, sn.b, 0, 0, false) || plan.streams_len != 0 {
                        return Error.none;
                    }
                    if !found_exit {
                        if pre_exit_len >= 8 { return Error.none; }
                        pre_exit_b[pre_exit_len] = sn.a;
                        pre_exit_expr[pre_exit_len] = sn.b;
                        pre_exit_len += 1;
                    } else {
                        if post_exit_len >= 8 { return Error.none; }
                        post_exit_b[post_exit_len] = sn.a;
                        post_exit_expr[post_exit_len] = sn.b;
                        post_exit_len += 1;
                    }
                    let btag = tagOf(g, bty);
                    plan.locals[plan.locals_len] = SparkVecLocal {
                        unit: m.unit,
                        binding: sn.a,
                        tag: btag,
                        is_mask: btag == wasmty::Tag.boolean,
                        invariant: false,
                    };
                    plan.locals_len += 1;
                }
            } else {
                return Error.none;
            }
        }
        if !found_exit || !found_it_inc { return Error.none; }
        for ci in 0..ic_count {
            if ci == it_ci { continue; }
            if findVecLocal(plan, m.unit, ic_back[ci]) < 0 { return Error.none; }
        }

        // 4. Validate trailing `total_back := total_iter + it_out`
        let last_n = m.node(ch[ch.len - 1]);
        if last_n.tag != core::Tag.bind || last_n.c >= 2 || last_n.a != total_back {
            return Error.none;
        }
        let add_n = m.node(last_n.b);
        let add_is_op = add_n.tag == core::Tag.scalar || (add_n.tag == core::Tag.associated && add_n.op != core::Op.none);
        if !add_is_op || add_n.op != core::Op.add { return Error.none; }
        let it_out = icarries[it_ci].outgoing;
        let a_ref = localRef(m, add_n.a);
        let b_ref = localRef(m, add_n.b);
        if !((a_ref == total_iter && b_ref == it_out) || (a_ref == it_out && b_ref == total_iter)) {
            return Error.none;
        }

        // 5. Ensure no hoisted outer scalar is the loop-carried `total_iter`.
        for hi in 0..plan.hoisted_len {
            if plan.hoisted[hi].node_id == total_iter { return Error.none; }
        }
        reloc::unpatchableOperand(m.unit, it_init_node);
        markUnpatchableExprConstants(m, it_inc_node, 0);
        matched = true;
    }
    if !matched { return Error.none; }

    let lim_val, lerr = expr(g, f, limit_id);
    if lerr != Error.none { return lerr; }
    let limit_loc = w(g, lim_val, 0);

    // Pre-splat all loop-invariant outer scalars (e.g., `inv`, `ci`) ONCE before the SIMD loops!
    emitHoistPlanScalars(g, f, plan);
    // Pre-hoist loop-invariant v128 constants (e.g., `4.0f32`, `2.0f32`) out of the inner escape loop!
    {
        let m_c .= g.units[f.unit - 1];
        for bi in 0..pre_exit_len { collectVecExprConsts(g, plan, m_c, f.env, pre_exit_expr[bi], 0); }
        collectVecExprConsts(g, plan, m_c, f.env, exit_cond_id, 0);
        for bi in 0..post_exit_len { collectVecExprConsts(g, plan, m_c, f.env, post_exit_expr[bi], 0); }
    }
    for ci in 0..plan.const_len {
        let vl = local(g, f, VT_v128);
        v128Const4(g, plan.const_words[ci]);
        lset(g, vl);
        plan.const_vlocs[ci] = vl;
    }

    let total_loc = w(g, g.s.vals[iteration.start + total_ci], 0);
    let prev_defer = f.defer_f32_nan;
    f.defer_f32_nan = true;

    // 6C: Dual-stream 8-pixel `v128` escape loop (2 independent 4-pixel vectors in flight
    // to hide serial FP mul+add latency while keeping live XMM regs <= 14).
    if ic_count <= 4 && pre_len <= 5 {
        let simd_8 = local32(g, f);
        lget(g, end_local); lget(g, index); op(g, OP_i32_gt_u);
        let c8_if = open(g, f, OP_if_);
        lget(g, end_local); lget(g, index); op(g, OP_i32_sub);
        i32Const(g, 0xfffffff8); op(g, OP_i32_and); lset(g, simd_8);
        popCheckedArraysAt(f, c8_if);
        op(g, OP_else_);
        i32Const(g, 0); lset(g, simd_8);
        close(g, f);

        lget(g, simd_8); i32Const(g, 0); op(g, OP_i32_gt_u);
        let r8_if = open(g, f, OP_if_);

        var vlocs_a: u32[64] = [0; 64];
        var vlocs_b: u32[64] = [0; 64];
        let shared_from = plan.locals_len - (pre_exit_len + post_exit_len);
        for li in 0..plan.locals_len {
            vlocs_a[li] = local(g, f, VT_v128);
            if li < shared_from {
                vlocs_b[li] = local(g, f, VT_v128);
            } else {
                vlocs_b[li] = vlocs_a[li];
            }
        }

        lget(g, index); simdOp(g, SIMD_i32x4_splat);
        v128ConstWords(g, 0, 1, 2, 3); simdOp(g, SIMD_i32x4_add); lset(g, vlocs_a[0]);
        lget(g, index); simdOp(g, SIMD_i32x4_splat);
        v128ConstWords(g, 4, 5, 6, 7); simdOp(g, SIMD_i32x4_add); lset(g, vlocs_b[0]);

        let v8_local = local(g, f, VT_v128);
        v128Const4(g, 8); lset(g, v8_local);

        let k8_loc = constLocal(g, f, 0);
        let step8_i = local32(g, f);
        let it_a = local(g, f, VT_v128);
        let it_b = local(g, f, VT_v128);
        let act_a = local(g, f, VT_v128);
        let act_b = local(g, f, VT_v128);

        let out8_exit = open(g, f, OP_block);
        let out8_top = open(g, f, OP_loop);
        lget(g, k8_loc); lget(g, simd_8); op(g, OP_i32_ge_u); br(g, f, OP_br_if, out8_exit);

        // Emit prelude + carry init for stream A and stream B
        for st in 0..2 {
            for li in 0..plan.locals_len {
                if st == 0 { plan.locals[li].vlocal = vlocs_a[li]; }
                else { plan.locals[li].vlocal = vlocs_b[li]; }
            }
            for pi in 0..pre_len {
                if pre_skip[pi] { continue; }
                let m_e .= g.units[f.unit - 1];
                let perr = emitVecExpr(g, f, plan, m_e, f.env, pre_expr[pi], false);
                if perr != Error.none { f.defer_f32_nan = prev_defer; return perr; }
                let lidx = findVecLocal(plan, m_e.unit, pre_b[pi]);
                assert(lidx >= 0);
                lset(g, plan.locals[lidx].vlocal);
            }
            for ci in 0..ic_count {
                if ci == it_ci { continue; }
                let dst_idx = findVecLocal(plan, plan.spark_unit, ic_iter[ci]);
                assert(dst_idx >= 0);
                let src_idx = findVecLocal(plan, plan.spark_unit, ic_incoming[ci]);
                if src_idx >= 0 {
                    lget(g, plan.locals[src_idx].vlocal);
                } else {
                    let bv, _ = bindGet(g, f, ic_incoming[ci]);
                    if ic_tag[ci] == wasmty::Tag.boolean {
                        i32Const(g, 0); lget(g, w(g, bv, 0)); op(g, OP_i32_sub); simdOp(g, SIMD_i32x4_splat);
                    } else if ic_tag[ci] == wasmty::Tag.f32_ {
                        lget(g, w(g, bv, 0)); simdOp(g, SIMD_f32x4_splat);
                    } else {
                        lget(g, w(g, bv, 0)); simdOp(g, SIMD_i32x4_splat);
                    }
                }
                lset(g, plan.locals[dst_idx].vlocal);
            }
        }

        v128Const4(g, 0); lset(g, it_a);
        v128Const4(g, 0); lset(g, it_b);
        v128Const4(g, 0xffffffff); lset(g, act_a);
        v128Const4(g, 0xffffffff); lset(g, act_b);
        i32Const(g, 0); lset(g, step8_i);

        let in8_exit = open(g, f, OP_block);
        let in8_top = open(g, f, OP_loop);
        lget(g, step8_i); lget(g, limit_loc); op(g, OP_i32_ge_u); br(g, f, OP_br_if, in8_exit);

        // Execute stream A completely then stream B so per-step temps (zr2, zi2, nzi, ...)
        // die immediately and share registers across streams (keeping live XMM <= 14!).
        // If both streams finish on this step (act_a == 0 && act_b == 0), `it - 0 == it`
        // and the post-exit state is pure and dead after `br_if in8_exit`.
        for st in 0..2 {
            let cur_act = if st == 0 { act_a } else { act_b };
            let cur_it = if st == 0 { it_a } else { it_b };
            for li in 0..plan.locals_len {
                if st == 0 { plan.locals[li].vlocal = vlocs_a[li]; }
                else { plan.locals[li].vlocal = vlocs_b[li]; }
            }
            for bi in 0..pre_exit_len {
                let m_e .= g.units[f.unit - 1];
                let berr = emitVecExpr(g, f, plan, m_e, f.env, pre_exit_expr[bi], false);
                if berr != Error.none { f.defer_f32_nan = prev_defer; return berr; }
                let lidx = findVecLocal(plan, m_e.unit, pre_exit_b[bi]);
                assert(lidx >= 0);
                lset(g, plan.locals[lidx].vlocal);
            }
            lget(g, cur_act);
            let c_err = emitVecExpr(g, f, plan, g.units[f.unit - 1], f.env, exit_cond_id, false);
            if c_err != Error.none { f.defer_f32_nan = prev_defer; return c_err; }
            simdOp(g, SIMD_v128_andnot);
            lset(g, cur_act);

            for bi in 0..post_exit_len {
                let m_e .= g.units[f.unit - 1];
                let berr = emitVecExpr(g, f, plan, m_e, f.env, post_exit_expr[bi], false);
                if berr != Error.none { f.defer_f32_nan = prev_defer; return berr; }
                let lidx = findVecLocal(plan, m_e.unit, post_exit_b[bi]);
                assert(lidx >= 0);
                lset(g, plan.locals[lidx].vlocal);
            }
            for ci in 0..ic_count {
                if ci == it_ci { continue; }
                let dst_idx = findVecLocal(plan, plan.spark_unit, ic_iter[ci]);
                let src_idx = findVecLocal(plan, plan.spark_unit, ic_back[ci]);
                if dst_idx >= 0 && src_idx >= 0 && dst_idx != src_idx {
                    lget(g, plan.locals[src_idx].vlocal);
                    lset(g, plan.locals[dst_idx].vlocal);
                }
            }
            lget(g, cur_it); lget(g, cur_act); simdOp(g, SIMD_i32x4_sub); lset(g, cur_it);
        }

        lget(g, act_a);
        lget(g, act_b);
        simdOp(g, SIMD_v128_or);
        simdOp(g, SIMD_v128_any_true);
        op(g, OP_i32_eqz);
        br(g, f, OP_br_if, in8_exit);

        lget(g, step8_i); i32Const(g, 1); op(g, OP_i32_add); lset(g, step8_i);
        br(g, f, OP_br, in8_top);
        close(g, f);
        close(g, f);

        // Combine it_a + it_b into 1 vector => only 4 lane extracts for 8 pixels!
        let vtot = local(g, f, VT_v128);
        lget(g, it_a); lget(g, it_b); simdOp(g, SIMD_i32x4_add); lset(g, vtot);
        lget(g, total_loc);
        for lane in 0..4 {
            lget(g, vtot);
            simdLaneOp(g, SIMD_i32x4_extract_lane, lane as u8);
            op(g, OP_i32_add);
        }
        lset(g, total_loc);

        lget(g, vlocs_a[0]); lget(g, v8_local); simdOp(g, SIMD_i32x4_add); lset(g, vlocs_a[0]);
        lget(g, vlocs_b[0]); lget(g, v8_local); simdOp(g, SIMD_i32x4_add); lset(g, vlocs_b[0]);
        lget(g, k8_loc); i32Const(g, 8); op(g, OP_i32_add); lset(g, k8_loc);
        br(g, f, OP_br, out8_top);
        close(g, f);
        close(g, f);

        lget(g, index); lget(g, simd_8); op(g, OP_i32_add); lset(g, index);
        popCheckedArraysAt(f, r8_if);
        close(g, f);
    }

    // 5E: 4-pixel `v128` loop for any remaining 4..7 pixels (or wide escape bodies).
    let simd_n = local32(g, f);
    lget(g, end_local);
    lget(g, index);
    op(g, OP_i32_gt_u);
    let cnt_if = open(g, f, OP_if_);
    lget(g, end_local);
    lget(g, index);
    op(g, OP_i32_sub);
    i32Const(g, 0xfffffffc);
    op(g, OP_i32_and);
    lset(g, simd_n);
    popCheckedArraysAt(f, cnt_if);
    op(g, OP_else_);
    i32Const(g, 0);
    lset(g, simd_n);
    close(g, f);

    lget(g, simd_n);
    i32Const(g, 0);
    op(g, OP_i32_gt_u);
    let run_if = open(g, f, OP_if_);

    // Allocate v128 locals for every entry in plan.locals!
    let iter_vlocal = local(g, f, VT_v128);
    plan.locals[0].vlocal = iter_vlocal;
    for li in 1..plan.locals_len {
        plan.locals[li].vlocal = local(g, f, VT_v128);
    }

    lget(g, index);
    simdOp(g, SIMD_i32x4_splat);
    v128ConstWords(g, 0, 1, 2, 3);
    simdOp(g, SIMD_i32x4_add);
    lset(g, iter_vlocal);

    let v4_local = local(g, f, VT_v128);
    v128Const4(g, 4);
    lset(g, v4_local);

    let k_loc = constLocal(g, f, 0);
    let step_i = local32(g, f);
    let it_v = local(g, f, VT_v128);
    let active_v = local(g, f, VT_v128);

    let out_exit = open(g, f, OP_block);
    let out_top = open(g, f, OP_loop);
    lget(g, k_loc);
    lget(g, simd_n);
    op(g, OP_i32_ge_u);
    br(g, f, OP_br_if, out_exit);

    // 1. Emit prelude binds (`cr`, `zr`, `zi`, ...).
    for pi in 0..pre_len {
        if pre_skip[pi] { continue; }
        let m_e .= g.units[f.unit - 1];
        let perr = emitVecExpr(g, f, plan, m_e, f.env, pre_expr[pi], false);
        if perr != Error.none { f.defer_f32_nan = prev_defer; return perr; }
        let lidx = findVecLocal(plan, m_e.unit, pre_b[pi]);
        assert(lidx >= 0);
        lset(g, plan.locals[lidx].vlocal);
    }

    // 2. Seed inner carry iteration vlocals from incoming values.
    for ci in 0..ic_count {
        if ci == it_ci { continue; }
        let dst_idx = findVecLocal(plan, plan.spark_unit, ic_iter[ci]);
        assert(dst_idx >= 0);
        let src_idx = findVecLocal(plan, plan.spark_unit, ic_incoming[ci]);
        if src_idx >= 0 {
            lget(g, plan.locals[src_idx].vlocal);
        } else {
            let bv, _ = bindGet(g, f, ic_incoming[ci]);
            if ic_tag[ci] == wasmty::Tag.boolean {
                i32Const(g, 0); lget(g, w(g, bv, 0)); op(g, OP_i32_sub); simdOp(g, SIMD_i32x4_splat);
            } else if ic_tag[ci] == wasmty::Tag.f32_ {
                lget(g, w(g, bv, 0)); simdOp(g, SIMD_f32x4_splat);
            } else {
                lget(g, w(g, bv, 0)); simdOp(g, SIMD_i32x4_splat);
            }
        }
        lset(g, plan.locals[dst_idx].vlocal);
    }

    v128Const4(g, 0); lset(g, it_v);
    v128Const4(g, 0xffffffff); lset(g, active_v);
    i32Const(g, 0); lset(g, step_i);

    // 3. 4-pixel inner escape loop!
    let in_exit = open(g, f, OP_block);
    let in_top = open(g, f, OP_loop);
    lget(g, step_i);
    lget(g, limit_loc);
    op(g, OP_i32_ge_u);
    br(g, f, OP_br_if, in_exit);

    for bi in 0..pre_exit_len {
        let m_e .= g.units[f.unit - 1];
        let berr = emitVecExpr(g, f, plan, m_e, f.env, pre_exit_expr[bi], false);
        if berr != Error.none { f.defer_f32_nan = prev_defer; return berr; }
        let lidx = findVecLocal(plan, m_e.unit, pre_exit_b[bi]);
        assert(lidx >= 0);
        lset(g, plan.locals[lidx].vlocal);
    }

    // active_v = active_v & ~escaped_v; if !any_true(active_v): break!
    lget(g, active_v);
    let cerr = emitVecExpr(g, f, plan, g.units[f.unit - 1], f.env, exit_cond_id, false);
    if cerr != Error.none { f.defer_f32_nan = prev_defer; return cerr; }
    simdOp(g, SIMD_v128_andnot);
    ltee(g, active_v);
    simdOp(g, SIMD_v128_any_true);
    op(g, OP_i32_eqz);
    br(g, f, OP_br_if, in_exit);

    for bi in 0..post_exit_len {
        let m_e .= g.units[f.unit - 1];
        let berr = emitVecExpr(g, f, plan, m_e, f.env, post_exit_expr[bi], false);
        if berr != Error.none { f.defer_f32_nan = prev_defer; return berr; }
        let lidx = findVecLocal(plan, m_e.unit, post_exit_b[bi]);
        assert(lidx >= 0);
        lset(g, plan.locals[lidx].vlocal);
    }
    for ci in 0..ic_count {
        if ci == it_ci { continue; }
        let dst_idx = findVecLocal(plan, plan.spark_unit, ic_iter[ci]);
        let src_idx = findVecLocal(plan, plan.spark_unit, ic_back[ci]);
        if dst_idx >= 0 && src_idx >= 0 && dst_idx != src_idx {
            lget(g, plan.locals[src_idx].vlocal);
            lset(g, plan.locals[dst_idx].vlocal);
        }
    }

    // Exact per-lane increment: active_v is 0xffffffff (-1) for active lanes, 0 for escaped lanes!
    lget(g, it_v);
    lget(g, active_v);
    simdOp(g, SIMD_i32x4_sub);
    lset(g, it_v);

    lget(g, step_i);
    i32Const(g, 1);
    op(g, OP_i32_add);
    lset(g, step_i);
    br(g, f, OP_br, in_top);
    close(g, f);
    close(g, f);

    // 4. Horizontal sum of 4 lane iteration counts into `total_loc`.
    lget(g, total_loc);
    for lane in 0..4 {
        lget(g, it_v);
        simdLaneOp(g, SIMD_i32x4_extract_lane, lane as u8);
        op(g, OP_i32_add);
    }
    lset(g, total_loc);

    lget(g, iter_vlocal);
    lget(g, v4_local);
    simdOp(g, SIMD_i32x4_add);
    lset(g, iter_vlocal);

    lget(g, k_loc);
    i32Const(g, 4);
    op(g, OP_i32_add);
    lset(g, k_loc);
    br(g, f, OP_br, out_top);
    close(g, f);
    close(g, f);

    lget(g, index);
    lget(g, simd_n);
    op(g, OP_i32_add);
    lset(g, index);

    popCheckedArraysAt(f, run_if);
    close(g, f);
    f.defer_f32_nan = prev_defer;
    return Error.none;
}

// 6B-2: 4-wide `v128` SIMD for affine-LCG array-init loops:
//   for i in start .. end:
//     s := s * A + C
//     a[i] := pure_vec_expr(s)
//     [s := s * A + C
//      b[i] := pure_vec_expr(s)]
// Computes 4 consecutive LCG states (or interleaved odd/even states for 2-step init)
// in `i32x4`, evaluates the pure vectorizable store expressions, writes `v128.store`,
// extracts exact final state `s` on exit, and leaves `< 4` tail to the scalar loop.
fn tryEmitAffineInitLoop(
    plan: SparkVecPlan&,
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: Vals,
    carry_in_place: const bool[64]&,
    index: u32,
    end_local: u32,
) -> Error {
    if mayFork(g, f) || info.kind != core::LoopKind.range || info.pattern == 0 || info.body == 0 {
        return Error.none;
    }
    var s_ci: i64 = -1;
    var k_steps: i64 = 0;
    var a1: u32 = 0;
    var c1: u32 = 0;
    var s_step_b: u32[2] = [0; 2];
    var dst_b: u32[2] = [0; 2];
    var val_id: u32[2] = [0; 2];
    plan = SparkVecPlan { loop_id: loop_id, .. };
    var matched = false;

    {
        let m .= g.units[f.unit - 1];
        let pat = m.pattern(info.pattern);
        if pat.tag != core::PatternTag.bind { return Error.none; }
        let iter_b = pat.a;

        let carries = m.loopCarries(loop_id);
        if carries.len == 0 || carries.len > 64 { return Error.none; }
        for carry, ci in carries {
            if carry_in_place[ci] { continue; }
            if s_ci >= 0 || carry.backedge == 0 { return Error.none; }
            let iv = g.s.vals[iteration.start + ci];
            if iv.len != 1 || tagOf(g, iv.ty) != wasmty::Tag.u32_ { return Error.none; }
            s_ci = ci;
        }
        if s_ci < 0 { return Error.none; }
        let s_iter = carries[s_ci].iteration;
        let s_back = carries[s_ci].backedge;

        let bn = m.node(info.body);
        if bn.tag != core::Tag.suite && bn.tag != core::Tag.block_ {
            return Error.none;
        }
        let ch = m.children(info.body);
        if ch.len != 2 && ch.len != 4 { return Error.none; }
        k_steps = ch.len / 2;

        plan = SparkVecPlan {
            spark_unit: m.unit,
            loop_id: loop_id,
            is_range: true,
            iter_binding: iter_b,
            iter_tag: wasmty::Tag.u32_,
            out_tag: wasmty::Tag.u32_,
            budget: 128,
        };
        plan.locals[0] = SparkVecLocal {
            unit: m.unit,
            binding: iter_b,
            tag: wasmty::Tag.u32_,
            is_mask: false,
            invariant: false,
        };
        plan.locals_len = 1;

        var step_expr_id: u32[2] = [0; 2];
        var cur_s = s_iter;
        for step in 0..k_steps {
            let bs = m.node(ch[step * 2]);
            if bs.tag != core::Tag.bind || bs.c >= 2 { return Error.none; }
            let ok, ma, mc = matchAffineU32Step(m, bs.b, cur_s);
            if !ok { return Error.none; }
            step_expr_id[step] = bs.b;
            if step == 0 { a1 = ma; c1 = mc; }
            else if ma != a1 || mc != c1 { return Error.none; }
            s_step_b[step] = bs.a;
            cur_s = bs.a;
            plan.locals[plan.locals_len] = SparkVecLocal {
                unit: m.unit,
                binding: bs.a,
                tag: wasmty::Tag.u32_,
                is_mask: false,
                invariant: false,
            };
            plan.locals_len += 1;

            let us = ch[step * 2 + 1];
            let un = m.node(us);
            var upd_id: u32 = 0;
            if un.tag == core::Tag.update { upd_id = us; }
            else if un.tag == core::Tag.bind && un.c < 2 && m.node(un.b).tag == core::Tag.update {
                upd_id = un.b;
            } else {
                return Error.none;
            }
            let uinfo = m.updateInfo(upd_id);
            let sels = m.updateSelectors(upd_id);
            if sels.len != 1 || sels[0].kind != core::UpdateKind.index || localRef(m, sels[0].index) != iter_b {
                return Error.none;
            }
            if uinfo.self_binding != 0 && uses(g, f, uinfo.self_binding) != 0 {
                return Error.none;
            }
            let db = localRef(m, uinfo.root);
            if db == 0 { return Error.none; }
            let dv, dok = bindGet(g, f, db);
            if !dok || tagOf(g, dv.ty) != wasmty::Tag.array { return Error.none; }
            let et = tagOf(g, g.types.node(dv.ty).a);
            if et != wasmty::Tag.u32_ && et != wasmty::Tag.f32_ {
                return Error.none;
            }
            if !checkVecExpr(g, f, plan, m, f.env, uinfo.value, 0, 0, false) || plan.streams_len != 0 {
                return Error.none;
            }
            dst_b[step] = db;
            val_id[step] = uinfo.value;
        }
        if cur_s != s_back || plan.iter_value_used { return Error.none; }
        for hi in 0..plan.hoisted_len {
            if plan.hoisted[hi].node_id == s_iter { return Error.none; }
        }
        for step in 0..k_steps { markUnpatchableExprConstants(m, step_expr_id[step], 0); }
        matched = true;
    }
    if !matched { return Error.none; }

    var dst_base: u32[2] = [0; 2];
    var dst_len: u32[2] = [0; 2];
    for step in 0..k_steps {
        let dv, _ = bindGet(g, f, dst_b[step]);
        let db, dl = ensureCheckedArray(g, f, dv);
        dst_base[step] = db;
        dst_len[step] = dl;
    }

    let n4 = local32(g, f);
    lget(g, end_local); lget(g, index); op(g, OP_i32_gt_u);
    let cnt_if = open(g, f, OP_if_);
    lget(g, end_local); lget(g, index); op(g, OP_i32_sub);
    i32Const(g, 0xfffffffc); op(g, OP_i32_and); lset(g, n4);
    popCheckedArraysAt(f, cnt_if);
    op(g, OP_else_);
    i32Const(g, 0); lset(g, n4);
    close(g, f);

    lget(g, n4); i32Const(g, 0); op(g, OP_i32_gt_u);
    for step in 0..k_steps {
        lget(g, end_local); lget(g, dst_len[step]); op(g, OP_i32_le_u); op(g, OP_i32_and);
    }
    let run_if = open(g, f, OP_if_);

    emitHoistPlanScalars(g, f, plan);
    if plan.uses_f32_canon && !f.defer_f32_nan {
        let nl = local(g, f, VT_v128);
        v128Const4(g, 0x7fc00000);
        lset(g, nl);
        plan.nan_vlocal = nl;
    }

    var ak: u32[8] = [0; 8];
    var ck: u32[8] = [0; 8];
    ak[0] = a1;
    ck[0] = c1;
    for k in 1..8 {
        ak[k] = ak[k - 1] * a1;
        ck[k] = ck[k - 1] * a1 + c1;
    }

    let s_loc = w(g, g.s.vals[iteration.start + s_ci], 0);
    let vs0 = local(g, f, VT_v128);
    var vs1: u32 = 0;
    let vA_step = local(g, f, VT_v128);
    let vC_step = local(g, f, VT_v128);
    var vA1: u32 = 0;
    var vC1: u32 = 0;

    if k_steps == 1 {
        lget(g, s_loc); simdOp(g, SIMD_i32x4_splat);
        v128ConstWords(g, ak[0], ak[1], ak[2], ak[3]); simdOp(g, SIMD_i32x4_mul);
        v128ConstWords(g, ck[0], ck[1], ck[2], ck[3]); simdOp(g, SIMD_i32x4_add);
        lset(g, vs0);
        v128Const4(g, ak[3]); lset(g, vA_step);
        v128Const4(g, ck[3]); lset(g, vC_step);
        plan.locals[1].vlocal = vs0;
    } else {
        vs1 = local(g, f, VT_v128);
        vA1 = local(g, f, VT_v128);
        vC1 = local(g, f, VT_v128);
        lget(g, s_loc); simdOp(g, SIMD_i32x4_splat);
        v128ConstWords(g, ak[0], ak[2], ak[4], ak[6]); simdOp(g, SIMD_i32x4_mul);
        v128ConstWords(g, ck[0], ck[2], ck[4], ck[6]); simdOp(g, SIMD_i32x4_add);
        lset(g, vs0);
        v128Const4(g, ak[0]); lset(g, vA1);
        v128Const4(g, ck[0]); lset(g, vC1);
        v128Const4(g, ak[7]); lset(g, vA_step);
        v128Const4(g, ck[7]); lset(g, vC_step);
        plan.locals[1].vlocal = vs0;
        plan.locals[2].vlocal = vs1;
    }

    var ptrs: u32[2] = [0; 2];
    for step in 0..k_steps {
        ptrs[step] = local32(g, f);
        lget(g, dst_base[step]);
        lget(g, index);
        i32Const(g, 2);
        op(g, OP_i32_shl);
        op(g, OP_i32_add);
        lset(g, ptrs[step]);
    }
    let rem = local32(g, f);
    lget(g, n4); lset(g, rem);

    let l_exit = open(g, f, OP_block);
    let l_top = open(g, f, OP_loop);

    if k_steps == 2 {
        lget(g, vs0); lget(g, vA1); simdOp(g, SIMD_i32x4_mul); lget(g, vC1); simdOp(g, SIMD_i32x4_add); lset(g, vs1);
    }
    for step in 0..k_steps {
        lget(g, ptrs[step]);
        let verr = emitVecExpr(g, f, plan, g.units[f.unit - 1], f.env, val_id[step], false);
        if verr != Error.none { return verr; }
        simdMemOp(g, SIMD_v128_store, 2, 0);
        lget(g, ptrs[step]); i32Const(g, 16); op(g, OP_i32_add); lset(g, ptrs[step]);
    }

    lget(g, rem); i32Const(g, 4); op(g, OP_i32_sub); ltee(g, rem);
    op(g, OP_i32_eqz); br(g, f, OP_br_if, l_exit);

    lget(g, vs0); lget(g, vA_step); simdOp(g, SIMD_i32x4_mul); lget(g, vC_step); simdOp(g, SIMD_i32x4_add); lset(g, vs0);
    br(g, f, OP_br, l_top);
    close(g, f);
    close(g, f);

    // Extract exact final LCG state from lane 3!
    if k_steps == 1 { lget(g, vs0); } else { lget(g, vs1); }
    simdLaneOp(g, SIMD_i32x4_extract_lane, 3);
    lset(g, s_loc);

    lget(g, index); lget(g, n4); op(g, OP_i32_add); lset(g, index);
    popCheckedArraysAt(f, run_if);
    close(g, f);
    f.checked_elems_len = 0;
    return Error.none;
}

// Generalized AoS F32 record (`#[Vec2]` 8 B / `#[Vec3]` 12 B / `#[Vec4]` 16 B, structural or single-ctor nominal,
// same-type or cross-nominal same-layout sources, direct `0..n` or `5B-2` indirect `let id = ids[k]`)
// auto-SIMD for counted range loops (`pos[i] := { x: p.x + v.x * dt, ... }`, add/sub/mul/scale/AXPY).
fn unwrapAosF32RecordType(g: Generator&, f: Fn&, elem_ty: Ty, id: u32) -> Ty, i64, bool {
    var rec_ty = elem_ty;
    var is_nom = false;
    if tagOf(g, elem_ty) == wasmty::Tag.nominal {
        let boxed, berr = isBoxed(g, f, elem_ty, id);
        if berr != Error.none || boxed { return 0, 0, false; }
        let cases, cerr = g.types.variants(elem_ty);
        if cerr != Error.none || cases.len != 1 { return 0, 0, false; }
        rec_ty = g.types.variant_payloads[cases.payloads];
        is_nom = true;
    }
    if tagOf(g, rec_ty) != wasmty::Tag.record { return 0, 0, false; }
    let k = g.types.node(rec_ty).b as i64;
    if k != 2 && k != 3 && k != 4 { return 0, 0, false; }
    let layout, lerr = g.types.layout(rec_ty);
    if lerr != Error.none || layout.len != k { return 0, 0, false; }
    for li in 0..k {
        if layout[li] != VT_f32 { return 0, 0, false; }
    }
    let step, serr = stride(g, f, elem_ty, id);
    if serr != Error.none || step != (k as u32) * 4 { return 0, 0, false; }
    return rec_ty, k, is_nom;
}
fn aosArrayReadAtIter(m: const Module&, id: u32, idx_b: u32) -> u32 {
    if id == 0 { return 0; }
    let n = m.node(id);
    if n.tag == core::Tag.array_op && m.arrayOperation(id) == squid_backend_collection_ops::Op.get {
        let ch = m.children(id);
        if ch.len == 2 && localRef(m, ch[1]) == idx_b { return localRef(m, ch[0]); }
    }
    if n.tag == core::Tag.storage {
        let sop, err = ops::opFromCode(n.c);
        if err == squid_error::Error.none && sop == ops::Op.read {
            let ch = m.children(id);
            if ch.len == 2 && localRef(m, ch[1]) == idx_b { return localRef(m, ch[0]); }
        }
    }
    return 0;
}
fn aosFieldSlot(
    g: Generator&,
    f: Fn&,
    m: const Module&,
    id: u32,
    loop_id: u32,
    k_lanes: i64,
    idx_b: u32,
    load_bs: const u32[4]&,
    load_arrs: const u32[4]&,
    load_rec_tys: const Ty[4]&,
    load_len: i64,
    pat_bs: const u32[16]&,
    pat_arrs: const u32[16]&,
    pat_slots: const i64[16]&,
    pat_len: i64,
) -> u32, i64 {
    if id == 0 { return 0, -1; }
    let n = m.node(id);
    if n.tag == core::Tag.reference {
        let b = localRef(m, id);
        for pi in 0..pat_len {
            if pat_bs[pi] == b { return pat_arrs[pi], pat_slots[pi]; }
        }
        return 0, -1;
    }
    if n.tag != core::Tag.project { return 0, -1; }
    let fsp = m.fieldSpelling(m.projection(n.b).field);
    if !fsp.present { return 0, -1; }
    let fname = g.types.fieldName(fsp.value);
    let direct_arr = aosArrayReadAtIter(m, n.a, idx_b);
    if direct_arr != 0 {
        let av, aok = bindGet(g, f, direct_arr);
        if !aok || tagOf(g, av.ty) != wasmty::Tag.array { return 0, -1; }
        let se, seerr = elementOf(g, f, av.ty, loop_id);
        if seerr != Error.none { g.dropFailure(); return 0, -1; }
        let s_rec_ty, sk, _ = unwrapAosF32RecordType(g, f, se, loop_id);
        if sk != k_lanes { return 0, -1; }
        let slot = g.types.findField(s_rec_ty, fname);
        if slot < 0 || slot >= k_lanes { return 0, -1; }
        return direct_arr, slot;
    }
    let recv_b = localRef(m, n.a);
    if recv_b != 0 {
        for li in 0..load_len {
            if load_bs[li] == recv_b {
                let slot = g.types.findField(load_rec_tys[li], fname);
                if slot < 0 || slot >= k_lanes { return 0, -1; }
                return load_arrs[li], slot;
            }
        }
    }
    return 0, -1;
}
fn aosIsScalarF32(g: const Generator&, f: const Fn&, m: const Module&, id: u32, iter_b: u32, idx_b: u32) -> bool, bool, u32 {
    // Returns (ok, is_const, bits_or_binding)
    if id == 0 { return false, false, 0; }
    let n = m.node(id);
    if n.tag == core::Tag.constant {
        let ty, err = g.types.lower(m, n.ty, f.env);
        if err == Error.none && tagOf(g, ty) == wasmty::Tag.f32_ {
            return true, true, n.a;
        }
        return false, false, 0;
    }
    let b = localRef(m, id);
    if b != 0 && b != iter_b && b != idx_b {
        let _, is_cell = withCellType(g, f, b);
        if is_cell { return false, false, 0; }
        let v, ok = bindGet(g, f, b);
        if ok && tagOf(g, v.ty) == wasmty::Tag.f32_ {
            return true, false, b;
        }
    }
    return false, false, 0;
}
fn aosMatchMulByScalar(
    g: Generator&,
    f: Fn&,
    m: const Module&,
    id: u32,
    loop_id: u32,
    k_lanes: i64,
    want_lane: i64,
    iter_b: u32,
    idx_b: u32,
    load_bs: const u32[4]&,
    load_arrs: const u32[4]&,
    load_rec_tys: const Ty[4]&,
    load_len: i64,
    pat_bs: const u32[16]&,
    pat_arrs: const u32[16]&,
    pat_slots: const i64[16]&,
    pat_len: i64,
) -> bool, u32, bool, u32 {
    if id == 0 { return false, 0, false, 0; }
    let n = m.node(id);
    if (n.tag != core::Tag.scalar && n.tag != core::Tag.associated) || n.op != core::Op.mul || n.b == 0 {
        return false, 0, false, 0;
    }
    let la, lslot = aosFieldSlot(g, f, m, n.a, loop_id, k_lanes, idx_b, load_bs, load_arrs, load_rec_tys, load_len, pat_bs, pat_arrs, pat_slots, pat_len);
    let rok, rconst, rval = aosIsScalarF32(g, f, m, n.b, iter_b, idx_b);
    if la != 0 && lslot == want_lane && rok { return true, la, rconst, rval; }
    let ra, rslot = aosFieldSlot(g, f, m, n.b, loop_id, k_lanes, idx_b, load_bs, load_arrs, load_rec_tys, load_len, pat_bs, pat_arrs, pat_slots, pat_len);
    let lok, lconst, lval = aosIsScalarF32(g, f, m, n.a, iter_b, idx_b);
    if ra != 0 && rslot == want_lane && lok { return true, ra, lconst, lval; }
    return false, 0, false, 0;
}
fn aosMatchLaneExpr(
    g: Generator&,
    f: Fn&,
    m: const Module&,
    id: u32,
    loop_id: u32,
    k_lanes: i64,
    want_lane: i64,
    iter_b: u32,
    idx_b: u32,
    load_bs: const u32[4]&,
    load_arrs: const u32[4]&,
    load_rec_tys: const Ty[4]&,
    load_len: i64,
    pat_bs: const u32[16]&,
    pat_arrs: const u32[16]&,
    pat_slots: const i64[16]&,
    pat_len: i64,
) -> bool, u8, u32, u32, bool, u32 {
    // Returns (ok, mode, srcA, srcB, scale_is_const, scale_bits_or_b)
    // mode: 0=A+B, 1=A-B, 2=A*B, 3=A*s, 4=A+B*s, 5=A-B*s
    if id == 0 { return false, 0, 0, 0, false, 0; }
    let n = m.node(id);
    if (n.tag != core::Tag.scalar && n.tag != core::Tag.associated) || n.b == 0 {
        return false, 0, 0, 0, false, 0;
    }
    if n.op == core::Op.add || n.op == core::Op.sub || n.op == core::Op.mul {
        let la, lslot = aosFieldSlot(g, f, m, n.a, loop_id, k_lanes, idx_b, load_bs, load_arrs, load_rec_tys, load_len, pat_bs, pat_arrs, pat_slots, pat_len);
        let ra, rslot = aosFieldSlot(g, f, m, n.b, loop_id, k_lanes, idx_b, load_bs, load_arrs, load_rec_tys, load_len, pat_bs, pat_arrs, pat_slots, pat_len);
        if la != 0 && lslot == want_lane && ra != 0 && rslot == want_lane {
            var mode: u8 = 0;
            if n.op == core::Op.sub { mode = 1; }
            else if n.op == core::Op.mul { mode = 2; }
            return true, mode, la, ra, false, 0;
        }
        if n.op == core::Op.mul {
            let mok, ma, mc, mv = aosMatchMulByScalar(g, f, m, id, loop_id, k_lanes, want_lane, iter_b, idx_b, load_bs, load_arrs, load_rec_tys, load_len, pat_bs, pat_arrs, pat_slots, pat_len);
            if mok { return true, 3, ma, 0, mc, mv; }
        }
        if n.op == core::Op.add {
            if la != 0 && lslot == want_lane {
                let mok, mb, mc, mv = aosMatchMulByScalar(g, f, m, n.b, loop_id, k_lanes, want_lane, iter_b, idx_b, load_bs, load_arrs, load_rec_tys, load_len, pat_bs, pat_arrs, pat_slots, pat_len);
                if mok { return true, 4, la, mb, mc, mv; }
            }
            if ra != 0 && rslot == want_lane {
                let mok, mb, mc, mv = aosMatchMulByScalar(g, f, m, n.a, loop_id, k_lanes, want_lane, iter_b, idx_b, load_bs, load_arrs, load_rec_tys, load_len, pat_bs, pat_arrs, pat_slots, pat_len);
                if mok { return true, 4, ra, mb, mc, mv; }
            }
        }
        if n.op == core::Op.sub && la != 0 && lslot == want_lane {
            let mok, mb, mc, mv = aosMatchMulByScalar(g, f, m, n.b, loop_id, k_lanes, want_lane, iter_b, idx_b, load_bs, load_arrs, load_rec_tys, load_len, pat_bs, pat_arrs, pat_slots, pat_len);
            if mok { return true, 5, la, mb, mc, mv; }
        }
    }
    return false, 0, 0, 0, false, 0;
}
fn emitAosF32VecStripeOp(
    g: Generator&,
    f: const Fn&,
    mode: u8,
    dst_ptr: u32,
    a_ptr: u32,
    b_ptr: u32,
    v_scale: u32,
    nan_vlocal: u32,
    byte_off: u32,
) {
    lget(g, dst_ptr);
    if mode == 4 && wasm::relaxedSimdEnabled() {
        lget(g, b_ptr); simdMemOp(g, SIMD_v128_load, 2, byte_off);
        lget(g, v_scale);
        lget(g, a_ptr); simdMemOp(g, SIMD_v128_load, 2, byte_off);
        simdOp(g, SIMD_f32x4_relaxed_madd);
    } else if mode == 5 && wasm::relaxedSimdEnabled() {
        lget(g, b_ptr); simdMemOp(g, SIMD_v128_load, 2, byte_off);
        lget(g, v_scale);
        lget(g, a_ptr); simdMemOp(g, SIMD_v128_load, 2, byte_off);
        simdOp(g, SIMD_f32x4_relaxed_nmadd);
    } else {
        lget(g, a_ptr); simdMemOp(g, SIMD_v128_load, 2, byte_off);
        if mode == 0 {
            lget(g, b_ptr); simdMemOp(g, SIMD_v128_load, 2, byte_off);
            simdOp(g, SIMD_f32x4_add);
        } else if mode == 1 {
            lget(g, b_ptr); simdMemOp(g, SIMD_v128_load, 2, byte_off);
            simdOp(g, SIMD_f32x4_sub);
        } else if mode == 2 {
            lget(g, b_ptr); simdMemOp(g, SIMD_v128_load, 2, byte_off);
            simdOp(g, SIMD_f32x4_mul);
        } else if mode == 3 {
            lget(g, v_scale);
            simdOp(g, SIMD_f32x4_mul);
        } else {
            lget(g, b_ptr); simdMemOp(g, SIMD_v128_load, 2, byte_off);
            lget(g, v_scale);
            simdOp(g, SIMD_f32x4_mul);
            if mode == 4 { simdOp(g, SIMD_f32x4_add); } else { simdOp(g, SIMD_f32x4_sub); }
        }
    }
    if !f.defer_f32_nan { canonicalizeF32x4(g, f, nan_vlocal); }
    simdMemOp(g, SIMD_v128_store, 2, byte_off);
}
fn emitAosF32ContiguousSimd(
    g: Generator&,
    f: Fn&,
    k_lanes: i64,
    mode: u8,
    p_dst: u32,
    p_a: u32,
    p_b: u32,
    has_b: bool,
    v_scale: u32,
    nan_vlocal: u32,
    rem: u32,
) {
    if k_lanes == 3 {
        // 12-byte records: 8 elements = 96 bytes = 6 x v128 (zero shuffles!), 4 elements = 48 bytes = 3 x v128!
        let s8_exit = open(g, f, OP_block);
        let s8_top = open(g, f, OP_loop);
        lget(g, rem); i32Const(g, 8); op(g, OP_i32_lt_u);
        br(g, f, OP_br_if, s8_exit);
        emitAosF32VecStripeOp(g, f, mode, p_dst, p_a, p_b, v_scale, nan_vlocal, 80);
        emitAosF32VecStripeOp(g, f, mode, p_dst, p_a, p_b, v_scale, nan_vlocal, 64);
        emitAosF32VecStripeOp(g, f, mode, p_dst, p_a, p_b, v_scale, nan_vlocal, 48);
        emitAosF32VecStripeOp(g, f, mode, p_dst, p_a, p_b, v_scale, nan_vlocal, 32);
        emitAosF32VecStripeOp(g, f, mode, p_dst, p_a, p_b, v_scale, nan_vlocal, 16);
        emitAosF32VecStripeOp(g, f, mode, p_dst, p_a, p_b, v_scale, nan_vlocal, 0);
        lget(g, p_dst); i32Const(g, 96); op(g, OP_i32_add); lset(g, p_dst);
        lget(g, p_a); i32Const(g, 96); op(g, OP_i32_add); lset(g, p_a);
        if has_b { lget(g, p_b); i32Const(g, 96); op(g, OP_i32_add); lset(g, p_b); }
        lget(g, rem); i32Const(g, 8); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, s8_top);
        close(g, f);
        close(g, f);

        let s4_exit = open(g, f, OP_block);
        let s4_top = open(g, f, OP_loop);
        lget(g, rem); i32Const(g, 4); op(g, OP_i32_lt_u);
        br(g, f, OP_br_if, s4_exit);
        emitAosF32VecStripeOp(g, f, mode, p_dst, p_a, p_b, v_scale, nan_vlocal, 32);
        emitAosF32VecStripeOp(g, f, mode, p_dst, p_a, p_b, v_scale, nan_vlocal, 16);
        emitAosF32VecStripeOp(g, f, mode, p_dst, p_a, p_b, v_scale, nan_vlocal, 0);
        lget(g, p_dst); i32Const(g, 48); op(g, OP_i32_add); lset(g, p_dst);
        lget(g, p_a); i32Const(g, 48); op(g, OP_i32_add); lset(g, p_a);
        if has_b { lget(g, p_b); i32Const(g, 48); op(g, OP_i32_add); lset(g, p_b); }
        lget(g, rem); i32Const(g, 4); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, s4_top);
        close(g, f);
        close(g, f);
        return;
    }
    let step = (k_lanes as u32) * 4;
    let elems_per_vec: u32 = 16 / step;
    let elems_per_4x: u32 = elems_per_vec * 4;

    // 4x unrolled descending-offset (48, 32, 16, 0) 64-byte SIMD stripe loop.
    let s4_exit = open(g, f, OP_block);
    let s4_top = open(g, f, OP_loop);
    lget(g, rem); i32Const(g, elems_per_4x); op(g, OP_i32_lt_u);
    br(g, f, OP_br_if, s4_exit);
    emitAosF32VecStripeOp(g, f, mode, p_dst, p_a, p_b, v_scale, nan_vlocal, 48);
    emitAosF32VecStripeOp(g, f, mode, p_dst, p_a, p_b, v_scale, nan_vlocal, 32);
    emitAosF32VecStripeOp(g, f, mode, p_dst, p_a, p_b, v_scale, nan_vlocal, 16);
    emitAosF32VecStripeOp(g, f, mode, p_dst, p_a, p_b, v_scale, nan_vlocal, 0);
    lget(g, p_dst); i32Const(g, 64); op(g, OP_i32_add); lset(g, p_dst);
    lget(g, p_a); i32Const(g, 64); op(g, OP_i32_add); lset(g, p_a);
    if has_b { lget(g, p_b); i32Const(g, 64); op(g, OP_i32_add); lset(g, p_b); }
    lget(g, rem); i32Const(g, elems_per_4x); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, s4_top);
    close(g, f);
    close(g, f);

    // 1x v128 (16-byte) tail loop (handles remaining 1..3 Vec4s or 2..6 Vec2s).
    let s1_exit = open(g, f, OP_block);
    let s1_top = open(g, f, OP_loop);
    lget(g, rem); i32Const(g, elems_per_vec); op(g, OP_i32_lt_u);
    br(g, f, OP_br_if, s1_exit);
    emitAosF32VecStripeOp(g, f, mode, p_dst, p_a, p_b, v_scale, nan_vlocal, 0);
    lget(g, p_dst); i32Const(g, 16); op(g, OP_i32_add); lset(g, p_dst);
    lget(g, p_a); i32Const(g, 16); op(g, OP_i32_add); lset(g, p_a);
    if has_b { lget(g, p_b); i32Const(g, 16); op(g, OP_i32_add); lset(g, p_b); }
    lget(g, rem); i32Const(g, elems_per_vec); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, s1_top);
    close(g, f);
    close(g, f);
}
fn emitAosF32ScalarElemOp(
    g: Generator&,
    f: const Fn&,
    k_lanes: i64,
    mode: u8,
    dst_addr: u32,
    a_addr: u32,
    b_addr: u32,
    scale_f32: u32,
) {
    var li = k_lanes;
    while li > 0 {
        li -= 1;
        let off = (li as u32) * 4;
        lget(g, dst_addr);
        lget(g, a_addr); memOp(g, OP_f32_load, 2, off);
        if mode == 0 {
            lget(g, b_addr); memOp(g, OP_f32_load, 2, off);
            op(g, OP_f32_add);
        } else if mode == 1 {
            lget(g, b_addr); memOp(g, OP_f32_load, 2, off);
            op(g, wasm::OP_f32_sub);
        } else if mode == 2 {
            lget(g, b_addr); memOp(g, OP_f32_load, 2, off);
            op(g, wasm::OP_f32_mul);
        } else if mode == 3 {
            lget(g, scale_f32);
            op(g, wasm::OP_f32_mul);
        } else {
            lget(g, b_addr); memOp(g, OP_f32_load, 2, off);
            lget(g, scale_f32);
            op(g, wasm::OP_f32_mul);
            if mode == 4 { op(g, OP_f32_add); } else { op(g, wasm::OP_f32_sub); }
        }
        if !f.defer_f32_nan { canonicalizeF32Stack(g, f); }
        op(g, wasm::OP_f32_store); uleb(g, 2); uleb(g, off);
    }
}
fn tryEmitAosF32RecordLoop(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    carry_in_place: const bool[64]&,
    index: u32,
    end_local: u32,
) -> Error {
    if mayFork(g, f) { return Error.none; }
    if info.kind != core::LoopKind.range || info.pattern == 0 || info.body == 0 {
        return Error.none;
    }
    var dst_b: u32 = 0;
    var dst_val = neverVal();
    var srcA_b: u32 = 0;
    var srcA_val = neverVal();
    var srcB_b: u32 = 0;
    var srcB_val = neverVal();
    var is_indirect = false;
    var ind_id_b: u32 = 0;
    var ids_arr_b: u32 = 0;
    var mode: u8 = 0;
    var scale_is_const = false;
    var scale_bits_or_b: u32 = 0;
    var k_lanes: i64 = 0;
    var matched = false;
    {
        let m .= g.units[f.unit - 1];
        let pat = m.pattern(info.pattern);
        if pat.tag != core::PatternTag.bind { return Error.none; }
        let iter_b = pat.a;
        let carries = m.loopCarries(loop_id);
        if carries.len > 64 { return Error.none; }
        for ci in 0..carries.len {
            if !carry_in_place[ci] { return Error.none; }
        }

        var stmts: u32[8] = [0; 8];
        var stmts_len: i64 = 0;
        let bn = m.node(info.body);
        if bn.tag == core::Tag.suite || bn.tag == core::Tag.block_ {
            let ch = m.children(info.body);
            if ch.len == 0 || ch.len > 8 { return Error.none; }
            for si in 0..ch.len { stmts[si] = ch[si]; }
            stmts_len = ch.len;
        } else {
            stmts[0] = info.body;
            stmts_len = 1;
        }

        // Optional Shape 2 leading indirect index: `let id = ids[k]` (verified by 5B-2!).
        var idx_b = iter_b;
        var first_load_si: i64 = 0;
        if stmts_len >= 2 && f.indirect_bound_binding != 0 && f.indirect_bound_len != 0 {
            let s0 = m.node(stmts[0]);
            if s0.tag == core::Tag.bind && s0.c < 2 && s0.a == f.indirect_bound_binding {
                let gok, ia_n, ip_n = matchArrayGet(m, s0.b);
                if gok && localRef(m, ip_n) == iter_b {
                    let iab = localRef(m, ia_n);
                    if iab != 0 {
                        let iv, iok = bindGet(g, f, iab);
                        if iok && tagOf(g, iv.ty) == wasmty::Tag.array &&
                            tagOf(g, g.types.node(iv.ty).a) == wasmty::Tag.u32_ {
                            is_indirect = true;
                            ind_id_b = s0.a;
                            ids_arr_b = iab;
                            idx_b = ind_id_b;
                            first_load_si = 1;
                        }
                    }
                }
            }
        }

        // Last statement must be `dst[idx_b] := <record or single-ctor record>`
        let last_id = stmts[stmts_len - 1];
        let last_n = m.node(last_id);
        var uid: u32 = 0;
        if last_n.tag == core::Tag.update { uid = last_id; }
        else if last_n.tag == core::Tag.bind && last_n.c < 2 && m.node(last_n.b).tag == core::Tag.update {
            uid = last_n.b;
        }
        if uid == 0 { return Error.none; }
        let uinfo = m.updateInfo(uid);
        let sels = m.updateSelectors(uid);
        if sels.len != 1 || sels[0].kind != core::UpdateKind.index { return Error.none; }
        if localRef(m, sels[0].index) != idx_b { return Error.none; }
        if uinfo.self_binding != 0 && uses(g, f, uinfo.self_binding) != 0 { return Error.none; }
        dst_b = localRef(m, uinfo.root);
        if dst_b == 0 { return Error.none; }
        let _, dst_cell = withCellType(g, f, dst_b);
        if dst_cell { return Error.none; }
        let dv, dok = bindGet(g, f, dst_b);
        if !dok || tagOf(g, dv.ty) != wasmty::Tag.array { return Error.none; }
        dst_val = dv;
        let elem_ty, eerr = elementOf(g, f, dv.ty, loop_id);
        if eerr != Error.none { g.dropFailure(); return Error.none; }
        // The vector loop writes the destination lanes without building a record.
        if invariantOwner(g, elem_ty).unit != 0 { return Error.none; }
        let rec_ty, k, is_nom = unwrapAosF32RecordType(g, f, elem_ty, loop_id);
        if k == 0 { return Error.none; }
        k_lanes = k;

        // Parse leading `let p = src[idx_b]` or `let $Vec { x, y, ... } = src[idx_b]` statements
        // (supports cross-nominal same-layout sources, e.g. `#[Pos]` + `#[Vel]`).
        var load_bs: u32[4] = [0; 4];
        var load_arrs: u32[4] = [0; 4];
        var load_rec_tys: Ty[4] = [0; 4];
        var load_len: i64 = 0;
        var pat_bs: u32[16] = [0; 16];
        var pat_arrs: u32[16] = [0; 16];
        var pat_slots: i64[16] = [0; 16];
        var pat_len: i64 = 0;
        for si in first_load_si..(stmts_len - 1) {
            let sn = m.node(stmts[si]);
            if sn.tag == core::Tag.bind && sn.c < 2 {
                let src_arr = aosArrayReadAtIter(m, sn.b, idx_b);
                if src_arr == 0 || load_len >= 4 { return Error.none; }
                let sav, saok = bindGet(g, f, src_arr);
                if !saok || tagOf(g, sav.ty) != wasmty::Tag.array { return Error.none; }
                let se, seerr = elementOf(g, f, sav.ty, loop_id);
                if seerr != Error.none { g.dropFailure(); return Error.none; }
                let s_rec_ty, sk, _ = unwrapAosF32RecordType(g, f, se, loop_id);
                if sk != k { return Error.none; }
                load_bs[load_len] = sn.a;
                load_arrs[load_len] = src_arr;
                load_rec_tys[load_len] = s_rec_ty;
                load_len += 1;
            } else if sn.tag == core::Tag.pattern_bind && sn.c == 0 {
                let src_arr = aosArrayReadAtIter(m, sn.b, idx_b);
                if src_arr == 0 { return Error.none; }
                let sav, saok = bindGet(g, f, src_arr);
                if !saok || tagOf(g, sav.ty) != wasmty::Tag.array { return Error.none; }
                let se, seerr = elementOf(g, f, sav.ty, loop_id);
                if seerr != Error.none { g.dropFailure(); return Error.none; }
                let s_rec_ty, sk, s_is_nom = unwrapAosF32RecordType(g, f, se, loop_id);
                if sk != k { return Error.none; }
                var p_id = sn.a;
                if s_is_nom {
                    let cp = m.pattern(p_id);
                    if cp.tag != core::PatternTag.constructor { return Error.none; }
                    p_id = cp.b;
                }
                let rp = m.pattern(p_id);
                var prod_id: u32 = 0;
                if rp.tag == core::PatternTag.record_payload && m.pattern(rp.b).tag == core::PatternTag.product {
                    prod_id = rp.b;
                } else if rp.tag == core::PatternTag.product {
                    prod_id = p_id;
                } else {
                    return Error.none;
                }
                let storage = m.types.node(rp.ty);
                if storage.tag != types::Tag.record || (storage.b as i64) != k { return Error.none; }
                let pch = m.patternChildren(prod_id);
                if pch.len != k { return Error.none; }
                for pi in 0..k {
                    let cp = m.pattern(pch[pi]);
                    if cp.tag != core::PatternTag.bind || pat_len >= 16 { return Error.none; }
                    let fsp = m.fieldSpelling(m.types.recordField(storage, pi).name);
                    if !fsp.present { return Error.none; }
                    let slot = g.types.findField(s_rec_ty, g.types.fieldName(fsp.value));
                    if slot < 0 || slot >= k { return Error.none; }
                    pat_bs[pat_len] = cp.a;
                    pat_arrs[pat_len] = src_arr;
                    pat_slots[pat_len] = slot;
                    pat_len += 1;
                }
            } else {
                return Error.none;
            }
        }

        // Unwrap RHS record (or single-ctor nominal wrapping record).
        var rec_node = uinfo.value;
        var decl_storage_tid: TId = 0;
        if is_nom {
            let vn = m.node(rec_node);
            if vn.tag != core::Tag.construct { return Error.none; }
            let ctor = m.constructor(vn.a);
            if ctor.payload != 0 {
                let dn = m.types.node(ctor.payload);
                if dn.tag == types::Tag.record && (dn.b as i64) == k { decl_storage_tid = ctor.payload; }
            }
            rec_node = vn.b;
        }
        let rn = m.node(rec_node);
        if rn.tag != core::Tag.record && rn.tag != core::Tag.product { return Error.none; }
        let rch = m.children(rec_node);
        if rch.len != k { return Error.none; }
        var storage_tid: TId = 0;
        if rn.tag == core::Tag.record {
            storage_tid = m.typeOf(rec_node);
            let sn = m.types.node(storage_tid);
            if sn.tag != types::Tag.record || (sn.b as i64) != k { return Error.none; }
        } else {
            if decl_storage_tid == 0 { return Error.none; }
            storage_tid = decl_storage_tid;
        }
        let storage = m.types.node(storage_tid);
        var lane_exprs: u32[4] = [0; 4];
        var seen: bool[4] = [false; 4];
        for idx in 0..k {
            var dest = idx;
            if rn.tag == core::Tag.record {
                dest = m.recordDestinations(rec_node)[idx] as i64;
                if dest < 0 || dest >= k { return Error.none; }
            }
            let fsp = m.fieldSpelling(m.types.recordField(storage, dest).name);
            if !fsp.present { return Error.none; }
            let slot = g.types.findField(rec_ty, g.types.fieldName(fsp.value));
            if slot < 0 || slot >= k || seen[slot] { return Error.none; }
            seen[slot] = true;
            lane_exprs[slot] = rch[idx];
        }
        for lane in 0..k {
            if !seen[lane] { return Error.none; }
            let ok, lm, la, lb, lsc, lsv = aosMatchLaneExpr(g, f, m, lane_exprs[lane], loop_id, k, lane, iter_b, idx_b, load_bs, load_arrs, load_rec_tys, load_len, pat_bs, pat_arrs, pat_slots, pat_len);
            if !ok { return Error.none; }
            if lane == 0 {
                mode = lm; srcA_b = la; srcB_b = lb; scale_is_const = lsc; scale_bits_or_b = lsv;
            } else {
                if lm != mode || la != srcA_b || lb != srcB_b || lsc != scale_is_const || lsv != scale_bits_or_b {
                    return Error.none;
                }
            }
        }
        let _, a_cell = withCellType(g, f, srcA_b);
        if a_cell { return Error.none; }
        let av, aok = bindGet(g, f, srcA_b);
        if !aok || tagOf(g, av.ty) != wasmty::Tag.array { return Error.none; }
        let ae, aeerr = elementOf(g, f, av.ty, loop_id);
        if aeerr != Error.none { g.dropFailure(); return Error.none; }
        let _, ak, _ = unwrapAosF32RecordType(g, f, ae, loop_id);
        if ak != k { return Error.none; }
        srcA_val = av;
        if srcB_b != 0 {
            let _, b_cell = withCellType(g, f, srcB_b);
            if b_cell { return Error.none; }
            let bv, bok = bindGet(g, f, srcB_b);
            if !bok || tagOf(g, bv.ty) != wasmty::Tag.array { return Error.none; }
            let be, beerr = elementOf(g, f, bv.ty, loop_id);
            if beerr != Error.none { g.dropFailure(); return Error.none; }
            let _, bk, _ = unwrapAosF32RecordType(g, f, be, loop_id);
            if bk != k { return Error.none; }
            srcB_val = bv;
        }
        if mode >= 3 && scale_is_const {
            for lane in 0..k { markUnpatchableExprConstants(m, lane_exprs[lane], 0); }
        }
        matched = true;
    }
    if !matched { return Error.none; }

    let step = (k_lanes as u32) * 4;
    let dst_base, dst_len = ensureCheckedArray(g, f, dst_val);
    let a_base, a_len = ensureCheckedArray(g, f, srcA_val);
    var b_base: u32 = a_base;
    var b_len: u32 = a_len;
    if srcB_b != 0 {
        let bb, bl = ensureCheckedArray(g, f, srcB_val);
        b_base = bb; b_len = bl;
    }

    if is_indirect {
        // Shape 2: `let id = ids[k]` — requires 5B-2 proof that every `ids[k] < min(dst_len, a_len, b_len)`!
        if f.indirect_bound_binding != ind_id_b || f.indirect_bound_len == 0 {
            return Error.none;
        }
        if !(f.indirect_bound_len == dst_len || findCheckedLe(f, f.indirect_bound_len, dst_len) >= 0) ||
            !(f.indirect_bound_len == a_len || findCheckedLe(f, f.indirect_bound_len, a_len) >= 0) ||
            (srcB_b != 0 && !(f.indirect_bound_len == b_len || findCheckedLe(f, f.indirect_bound_len, b_len) >= 0)) {
            return Error.none;
        }
        let ids_val, _ = bindGet(g, f, ids_arr_b);
        let ids_base, ids_len = ensureCheckedArray(g, f, ids_val);

        let ok_loc = local32(g, f);
        lget(g, index); lget(g, end_local); op(g, OP_i32_lt_u);
        lget(g, end_local); lget(g, ids_len); op(g, OP_i32_le_u); op(g, OP_i32_and);
        lget(g, dst_len); i32Const(g, 0x7fffffff / step); op(g, OP_i32_le_u); op(g, OP_i32_and);
        lget(g, a_len); i32Const(g, 0x7fffffff / step); op(g, OP_i32_le_u); op(g, OP_i32_and);
        if srcB_b != 0 {
            lget(g, b_len); i32Const(g, 0x7fffffff / step); op(g, OP_i32_le_u); op(g, OP_i32_and);
        }
        lset(g, ok_loc);

        lget(g, ok_loc);
        let run_if = open(g, f, OP_if_);

        var v_scale: u32 = 0xffffffff;
        var scale_f32: u32 = 0xffffffff;
        if mode >= 3 {
            v_scale = local(g, f, VT_v128);
            scale_f32 = local(g, f, VT_f32);
            if scale_is_const {
                v128Const4(g, scale_bits_or_b);
                ltee(g, v_scale);
                simdLaneOp(g, SIMD_f32x4_extract_lane, 0);
                lset(g, scale_f32);
            } else {
                let sv, _ = bindGet(g, f, scale_bits_or_b);
                lget(g, w(g, sv, 0));
                ltee(g, scale_f32);
                simdOp(g, SIMD_f32x4_splat);
                lset(g, v_scale);
            }
        }
        var nan_vlocal: u32 = 0xffffffff;
        if !f.defer_f32_nan {
            nan_vlocal = local(g, f, VT_v128);
            v128Const4(g, 0x7fc00000);
            lset(g, nan_vlocal);
        }

        let ids_ptr = local32(g, f);
        lget(g, ids_base); lget(g, index); i32Const(g, 2); op(g, OP_i32_shl); op(g, OP_i32_add); lset(g, ids_ptr);
        let count = local32(g, f);
        lget(g, end_local); lget(g, index); op(g, OP_i32_sub); lset(g, count);
        let rem = local32(g, f);
        lget(g, count); lset(g, rem);

        var has_contig = false;
        if f.indirect_bound_distinct_local != 0xffffffff {
            has_contig = true;
            let contig_ok = local32(g, f);
            lget(g, f.indirect_bound_distinct_local); i32Const(g, 2); op(g, OP_i32_eq);
            let dst_bytes = emitScaledBytes(g, f, dst_len, step);
            let dst_slot = w(g, dst_val, 0);
            let dst_gen = w(g, dst_val, 1);
            if !(w(g, srcA_val, 0) == dst_slot && w(g, srcA_val, 1) == dst_gen) {
                let a_bytes = emitScaledBytes(g, f, a_len, step);
                lget(g, a_base); lget(g, dst_base); op(g, OP_i32_eq);
                lget(g, a_base); lget(g, a_bytes); op(g, OP_i32_add); lget(g, dst_base); op(g, OP_i32_le_u); op(g, OP_i32_or);
                lget(g, dst_base); lget(g, dst_bytes); op(g, OP_i32_add); lget(g, a_base); op(g, OP_i32_le_u); op(g, OP_i32_or);
                op(g, OP_i32_and);
            }
            if srcB_b != 0 && !(w(g, srcB_val, 0) == dst_slot && w(g, srcB_val, 1) == dst_gen) {
                let b_bytes = emitScaledBytes(g, f, b_len, step);
                lget(g, b_base); lget(g, dst_base); op(g, OP_i32_eq);
                lget(g, b_base); lget(g, b_bytes); op(g, OP_i32_add); lget(g, dst_base); op(g, OP_i32_le_u); op(g, OP_i32_or);
                lget(g, dst_base); lget(g, dst_bytes); op(g, OP_i32_add); lget(g, b_base); op(g, OP_i32_le_u); op(g, OP_i32_or);
                op(g, OP_i32_and);
            }
            lset(g, contig_ok);

            lget(g, contig_ok);
            let contig_if = open(g, f, OP_if_);
            let id0 = local32(g, f);
            lget(g, ids_ptr); loadI32(g); lset(g, id0);
            let base_off = emitScaledBytes(g, f, id0, step);
            let cp_dst = local32(g, f);
            lget(g, dst_base); lget(g, base_off); op(g, OP_i32_add); lset(g, cp_dst);
            let cp_a = local32(g, f);
            lget(g, a_base); lget(g, base_off); op(g, OP_i32_add); lset(g, cp_a);
            var cp_b = cp_a;
            if srcB_b != 0 {
                cp_b = local32(g, f);
                lget(g, b_base); lget(g, base_off); op(g, OP_i32_add); lset(g, cp_b);
            }
            emitAosF32ContiguousSimd(g, f, k_lanes, mode, cp_dst, cp_a, cp_b, srcB_b != 0, v_scale, nan_vlocal, rem);
            popCheckedArraysAt(f, contig_if);
            op(g, OP_else_);
        }

        // Sparse / arbitrary IDs: 4x unrolled hoisted-bounds unchecked indirect loop
        // (sequential per-entity compute inside 4-unroll => safe even for duplicate IDs & aliasing!).
        var id_l: u32[4] = [0; 4];
        for s in 0..4 { id_l[s] = local32(g, f); }
        let da = local32(g, f);
        let aa = local32(g, f);
        let ba = local32(g, f);
        let sp_exit = open(g, f, OP_block);
        let sp_top = open(g, f, OP_loop);
        lget(g, rem); i32Const(g, 4); op(g, OP_i32_lt_u);
        br(g, f, OP_br_if, sp_exit);
        lget(g, ids_ptr); loadI32(g, 12); lset(g, id_l[3]);
        lget(g, ids_ptr); loadI32(g, 8);  lset(g, id_l[2]);
        lget(g, ids_ptr); loadI32(g, 4);  lset(g, id_l[1]);
        lget(g, ids_ptr); loadI32(g);  lset(g, id_l[0]);
        for s in 0..4 {
            let off = emitScaledBytes(g, f, id_l[s], step);
            lget(g, dst_base); lget(g, off); op(g, OP_i32_add); lset(g, da);
            lget(g, a_base); lget(g, off); op(g, OP_i32_add); lset(g, aa);
            if srcB_b != 0 {
                lget(g, b_base); lget(g, off); op(g, OP_i32_add); lset(g, ba);
            }
            emitAosF32ScalarElemOp(g, f, k_lanes, mode, da, aa, if srcB_b != 0 { ba } else { aa }, scale_f32);
        }
        lget(g, ids_ptr); i32Const(g, 16); op(g, OP_i32_add); lset(g, ids_ptr);
        lget(g, rem); i32Const(g, 4); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, sp_top);
        close(g, f);
        close(g, f);

        if has_contig { close(g, f); }

        lget(g, end_local); lget(g, rem); op(g, OP_i32_sub); lset(g, index);
        popCheckedArraysAt(f, run_if);
        close(g, f);
        f.checked_elems_len = 0;
        return Error.none;
    }

    let ok_loc = constLocal(g, f, 1);
    let count = local32(g, f);
    // Guard: index < end_local && end_local <= min(dst_len, a_len, b_len) && end_local <= 0x7fffffff / step
    lget(g, index); lget(g, end_local); op(g, OP_i32_lt_u);
    lget(g, end_local); lget(g, dst_len); op(g, OP_i32_le_u); op(g, OP_i32_and);
    lget(g, end_local); lget(g, a_len); op(g, OP_i32_le_u); op(g, OP_i32_and);
    if srcB_b != 0 {
        lget(g, end_local); lget(g, b_len); op(g, OP_i32_le_u); op(g, OP_i32_and);
    }
    lget(g, end_local); i32Const(g, 0x7fffffff / step); op(g, OP_i32_le_u); op(g, OP_i32_and);
    lset(g, ok_loc);

    // Disjointness guard: each source is either identical to dst or non-overlapping.
    let end_bytes = emitScaledBytes(g, f, end_local, step);
    let dst_slot = w(g, dst_val, 0);
    let dst_gen = w(g, dst_val, 1);
    if !(w(g, srcA_val, 0) == dst_slot && w(g, srcA_val, 1) == dst_gen) {
        lget(g, ok_loc);
        lget(g, a_base); lget(g, dst_base); op(g, OP_i32_eq);
        lget(g, a_base); lget(g, end_bytes); op(g, OP_i32_add); lget(g, dst_base); op(g, OP_i32_le_u); op(g, OP_i32_or);
        lget(g, dst_base); lget(g, end_bytes); op(g, OP_i32_add); lget(g, a_base); op(g, OP_i32_le_u); op(g, OP_i32_or);
        op(g, OP_i32_and);
        lset(g, ok_loc);
    }
    if srcB_b != 0 && !(w(g, srcB_val, 0) == dst_slot && w(g, srcB_val, 1) == dst_gen) {
        lget(g, ok_loc);
        lget(g, b_base); lget(g, dst_base); op(g, OP_i32_eq);
        lget(g, b_base); lget(g, end_bytes); op(g, OP_i32_add); lget(g, dst_base); op(g, OP_i32_le_u); op(g, OP_i32_or);
        lget(g, dst_base); lget(g, end_bytes); op(g, OP_i32_add); lget(g, b_base); op(g, OP_i32_le_u); op(g, OP_i32_or);
        op(g, OP_i32_and);
        lset(g, ok_loc);
    }

    lget(g, ok_loc);
    let run_if = open(g, f, OP_if_);

    var v_scale: u32 = 0xffffffff;
    if mode >= 3 {
        v_scale = local(g, f, VT_v128);
        if scale_is_const {
            v128Const4(g, scale_bits_or_b);
        } else {
            let sv, _ = bindGet(g, f, scale_bits_or_b);
            lget(g, w(g, sv, 0));
            simdOp(g, SIMD_f32x4_splat);
        }
        lset(g, v_scale);
    }
    var nan_vlocal: u32 = 0xffffffff;
    if !f.defer_f32_nan {
        nan_vlocal = local(g, f, VT_v128);
        v128Const4(g, 0x7fc00000);
        lset(g, nan_vlocal);
    }

    let start_bytes = emitScaledBytes(g, f, index, step);
    let p_dst = local32(g, f);
    lget(g, dst_base); lget(g, start_bytes); op(g, OP_i32_add); lset(g, p_dst);
    let p_a = local32(g, f);
    lget(g, a_base); lget(g, start_bytes); op(g, OP_i32_add); lset(g, p_a);
    var p_b = p_a;
    if srcB_b != 0 {
        p_b = local32(g, f);
        lget(g, b_base); lget(g, start_bytes); op(g, OP_i32_add); lset(g, p_b);
    }

    lget(g, end_local); lget(g, index); op(g, OP_i32_sub); lset(g, count);
    let rem = local32(g, f);
    lget(g, count); lset(g, rem);
    emitAosF32ContiguousSimd(g, f, k_lanes, mode, p_dst, p_a, p_b, srcB_b != 0, v_scale, nan_vlocal, rem);

    // Advance `index` to `end_local - rem`; any remaining <4 Vec3 / <2 Vec2 tail runs in scalar loop.
    lget(g, end_local); lget(g, rem); op(g, OP_i32_sub); lset(g, index);
    popCheckedArraysAt(f, run_if);
    close(g, f);
    f.checked_elems_len = 0;
    return Error.none;
}

// ---- Shared `for x in xs:` / `for { f0, f1 } in ps:` reductions ----
// Integer (`U32`/`I32`/`U64`/`I64`, `+`/`^`): 16-wide (i32) / 8-wide (i64) v128 SIMD + 4x AoS.
// Float (`F32`/`F64`, `+`): exact IEEE-754 left-to-right 4x unroll + once-at-end canonical NaN.
// Reused across `#[T]` (Array), `%[T]` (Packed Flat & SoA), and `~[T]` (Seq Flat/Span & SoA).

struct ForInRedPlan {
    matched: bool = false,
    acc: u32 = 0,
    more: u32 = 0xffffffff,
    is_xor: bool = false,
    is_i64: bool = false,
    is_float: bool = false,
    is_f64: bool = false,
    is_record: bool = false,
    inner_ty: Ty = 0,
    inner_is_record: bool = false,
    field_count: i64 = 0,
    field_pos: i64[4] = [0; 4],
}

fn matchForInRedLeaf(
    g: Generator&,
    m: const Module&,
    id: u32,
    is_record: bool,
    elem_bind: u32,
    inner_ty: Ty,
    is_nominal: bool,
    pat_bs: const u32[16]&,
    pat_pos: const i64[16]&,
    pat_len: i64,
) -> i64 {
    if id == 0 { return -1; }
    let n = m.node(id);
    if n.tag == core::Tag.reference {
        let b = localRef(m, id);
        if b == 0 { return -1; }
        if !is_record {
            return if b == elem_bind { 0 } else { -1 };
        }
        for pi in 0..pat_len {
            if pat_bs[pi] == b { return pat_pos[pi]; }
        }
        return -1;
    }
    if n.tag == core::Tag.project && is_record && elem_bind != 0 && localRef(m, n.a) == elem_bind {
        return soaProjectFieldPos(g, m, n.b, inner_ty, is_nominal);
    }
    return -1;
}

// Strict IEEE-754 left-to-right chain matcher for float `+` reductions:
// matches `acc + f0`, `f0 + acc`, or `((acc + f0) + f1) + ...` so addition order
// is preserved bit-for-bit (rejects `acc + (f0 + f1)`).
recursive fn matchFloatLeftRedChain(
    g: Generator&,
    m: const Module&,
    id: u32,
    carry_iter_b: u32,
    is_record: bool,
    elem_bind: u32,
    inner_ty: Ty,
    is_nominal: bool,
    pat_bs: const u32[16]&,
    pat_pos: const i64[16]&,
    pat_len: i64,
    out_pos: i64[4]&,
    out_len: i64&,
    depth: i64,
) -> bool {
    if id == 0 || depth > 8 { return false; }
    let n = m.node(id);
    let is_op = n.tag == core::Tag.scalar || (n.tag == core::Tag.associated && n.op != core::Op.none);
    if !is_op || n.op != core::Op.add || n.b == 0 { return false; }
    let lb = localRef(m, n.a);
    let rb = localRef(m, n.b);
    if lb == carry_iter_b {
        let lp = matchForInRedLeaf(g, m, n.b, is_record, elem_bind, inner_ty, is_nominal, pat_bs, pat_pos, pat_len);
        if lp < 0 || out_len >= 4 { return false; }
        out_pos[out_len] = lp;
        out_len += 1;
        return true;
    }
    if rb == carry_iter_b {
        // IEEE-754 `+` with canonical NaN is strictly commutative: `x + acc == acc + x`.
        let lp = matchForInRedLeaf(g, m, n.a, is_record, elem_bind, inner_ty, is_nominal, pat_bs, pat_pos, pat_len);
        if lp < 0 || out_len >= 4 { return false; }
        out_pos[out_len] = lp;
        out_len += 1;
        return true;
    }
    let rp = matchForInRedLeaf(g, m, n.b, is_record, elem_bind, inner_ty, is_nominal, pat_bs, pat_pos, pat_len);
    if rp < 0 { return false; }
    if !matchFloatLeftRedChain(g, m, n.a, carry_iter_b, is_record, elem_bind, inner_ty, is_nominal, pat_bs, pat_pos, pat_len, out_pos, out_len, depth + 1) {
        return false;
    }
    if out_len >= 4 { return false; }
    out_pos[out_len] = rp;
    out_len += 1;
    return true;
}

recursive fn matchForInRedExpr(
    g: Generator&,
    m: const Module&,
    id: u32,
    want_op: core::Op,
    carry_iter_b: u32,
    carry_hits: i64&,
    is_record: bool,
    elem_bind: u32,
    inner_ty: Ty,
    is_nominal: bool,
    pat_bs: const u32[16]&,
    pat_pos: const i64[16]&,
    pat_len: i64,
    out_pos: i64[4]&,
    out_len: i64&,
    depth: i64,
) -> bool {
    if id == 0 || depth > 12 { return false; }
    let n = m.node(id);
    if n.tag == core::Tag.reference {
        let b = localRef(m, id);
        if b == 0 { return false; }
        if b == carry_iter_b {
            carry_hits += 1;
            return carry_hits <= 1;
        }
        if !is_record {
            if b == elem_bind && out_len < 4 {
                out_pos[out_len] = 0;
                out_len += 1;
                return true;
            }
            return false;
        }
        for pi in 0..pat_len {
            if pat_bs[pi] == b {
                if out_len >= 4 { return false; }
                out_pos[out_len] = pat_pos[pi];
                out_len += 1;
                return true;
            }
        }
        return false;
    }
    if n.tag == core::Tag.project && is_record && elem_bind != 0 && localRef(m, n.a) == elem_bind {
        let pos = soaProjectFieldPos(g, m, n.b, inner_ty, is_nominal);
        if pos < 0 || out_len >= 4 { return false; }
        out_pos[out_len] = pos;
        out_len += 1;
        return true;
    }
    let is_op = n.tag == core::Tag.scalar || (n.tag == core::Tag.associated && n.op != core::Op.none);
    if is_op && n.op == want_op && n.b != 0 {
        return matchForInRedExpr(g, m, n.a, want_op, carry_iter_b, carry_hits, is_record, elem_bind, inner_ty, is_nominal, pat_bs, pat_pos, pat_len, out_pos, out_len, depth + 1) &&
               matchForInRedExpr(g, m, n.b, want_op, carry_iter_b, carry_hits, is_record, elem_bind, inner_ty, is_nominal, pat_bs, pat_pos, pat_len, out_pos, out_len, depth + 1);
    }
    return false;
}

fn analyzeForInRedPlan(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: Vals,
    slots: Words,
    elem_ty: Ty,
) -> ForInRedPlan {
    var plan = ForInRedPlan {};
    if info.kind != core::LoopKind.array || info.pattern == 0 || info.body == 0 { return plan; }
    let m .= g.units[f.unit - 1];
    let carries = m.loopCarries(loop_id);
    if carries.len == 0 || carries.len > 64 { return plan; }

    var red_ci: i64 = -1;
    for carry, ci in carries {
        if carry.backedge == carry.iteration { continue; }
        if red_ci >= 0 || carry.backedge == 0 { return plan; }
        if g.s.words[slots.start + ci] != 0 { return plan; }
        red_ci = ci;
    }
    if red_ci < 0 { return plan; }
    let carry_iter_b = carries[red_ci].iteration;
    let carry_back_b = carries[red_ci].backedge;
    let state = g.s.vals[iteration.start + red_ci];
    if state.len != 1 {
        // The producer invokes a proven, always-continuing step on the
        // element itself. Maps, guards and early exits stay on the general path.
        if elem_ty != wasmty::u32_ || stepAccumulator(g, state) != wasmty::u32_ { return plan; }
        let pat = m.pattern(info.pattern);
        if pat.tag != core::PatternTag.bind { return plan; }
        let rhs = streamStepCall(m, unwrapStreamBody(m, info.body), carry_back_b, loop_id);
        if rhs == 0 { return plan; }
        let ok, step, a, b = matchCurriedApply2(m, rhs);
        if !ok || !streamField(m, a, carry_iter_b, "value") || localRef(m, b) != pat.a { return plan; }
        var reduction = StreamReduction {};
        if !matchStreamReduction(g, f, step, false, true, reduction) ||
            reduction.count != 0 || reduction.divisor != 0 { return plan; }
        plan.acc = w(g, state, 1);
        plan.more = w(g, state, 0);
        plan.matched = true;
        plan.is_xor = reduction.is_xor;
        return plan;
    }
    let acc_tag = tagOf(g, state.ty);
    if acc_tag != wasmty::Tag.u32_ && acc_tag != wasmty::Tag.i32_ && acc_tag != wasmty::Tag.u64_ &&
        acc_tag != wasmty::Tag.i64_ && acc_tag != wasmty::Tag.f32_ && acc_tag != wasmty::Tag.f64_ {
        return plan;
    }
    let is_i64 = acc_tag == wasmty::Tag.u64_ || acc_tag == wasmty::Tag.i64_;
    let is_float = acc_tag == wasmty::Tag.f32_ || acc_tag == wasmty::Tag.f64_;
    let is_f64 = acc_tag == wasmty::Tag.f64_;

    let body_node = unwrapSingleBody(m, info.body);
    if body_node == 0 { return plan; }
    let bn = m.node(body_node);
    if bn.tag != core::Tag.bind || bn.c >= 2 || bn.a != carry_back_b { return plan; }
    let rhs_n = m.node(bn.b);
    let is_op = rhs_n.tag == core::Tag.scalar || (rhs_n.tag == core::Tag.associated && rhs_n.op != core::Op.none);
    if !is_op || (rhs_n.op != core::Op.add && rhs_n.op != core::Op.bit_xor) { return plan; }
    if is_float && rhs_n.op != core::Op.add { return plan; }
    let want_op = rhs_n.op;

    // Classify element & loop pattern: flat scalar vs record/tuple/single-ctor field projection or destructuring.
    var is_record = false;
    var is_nominal = false;
    var inner_ty = elem_ty;
    var inner_is_record = false;
    var elem_bind: u32 = 0;
    var pat_bs: u32[16] = [0; 16];
    var pat_pos: i64[16] = [0; 16];
    var pat_len: i64 = 0;

    let etag = tagOf(g, elem_ty);
    if etag == acc_tag {
        let pnode = m.pattern(info.pattern);
        if pnode.tag != core::PatternTag.bind { return plan; }
        elem_bind = pnode.a;
    } else {
        let is_rec, rerr = g.types.isRecursive(elem_ty);
        if rerr != Error.none || is_rec { return plan; }
        if etag == wasmty::Tag.nominal {
            let cases, cerr = g.types.variants(elem_ty);
            if cerr != Error.none || cases.len != 1 { return plan; }
            inner_ty = g.types.variant_payloads[cases.payloads];
            let prec, prerr = g.types.isRecursive(inner_ty);
            if prerr != Error.none || prec { return plan; }
            is_nominal = true;
        }
        let in_node = g.types.node(inner_ty);
        if in_node.tag == wasmty::Tag.record {
            inner_is_record = true;
        } else if in_node.tag != wasmty::Tag.tuple {
            return plan;
        }
        let fcount = in_node.b as i64;
        if fcount < 1 || fcount > 16 { return plan; }
        is_record = true;

        let pnode = m.pattern(info.pattern);
        if pnode.tag == core::PatternTag.bind {
            if !inner_is_record { return plan; }
            elem_bind = pnode.a;
        } else {
            var p_cur = info.pattern;
            if is_nominal {
                if pnode.tag != core::PatternTag.constructor || pnode.b == 0 { return plan; }
                p_cur = pnode.b;
            }
            let ip = m.pattern(p_cur);
            if !inner_is_record {
                if ip.tag != core::PatternTag.product { return plan; }
                let ch = m.patternChildren(p_cur);
                if ch.len != fcount { return plan; }
                for c, ci in ch {
                    let cp = m.pattern(c);
                    if cp.tag == core::PatternTag.wildcard { continue; }
                    if cp.tag != core::PatternTag.bind || pat_len >= 16 { return plan; }
                    pat_bs[pat_len] = cp.a;
                    pat_pos[pat_len] = ci;
                    pat_len += 1;
                }
            } else {
                var prod_id: u32 = 0;
                if ip.tag == core::PatternTag.record_payload { prod_id = ip.b; }
                else if ip.tag == core::PatternTag.product { prod_id = p_cur; }
                else { return plan; }
                let rty = m.types.node(ip.ty);
                if rty.tag != types::Tag.record { return plan; }
                let ch = m.patternChildren(prod_id);
                if ch.len != (rty.b as i64) { return plan; }
                for c, ci in ch {
                    let cp = m.pattern(c);
                    if cp.tag == core::PatternTag.wildcard { continue; }
                    if cp.tag != core::PatternTag.bind || pat_len >= 16 { return plan; }
                    let fsp = m.fieldSpelling(m.types.recordField(rty, ci).name);
                    if !fsp.present { return plan; }
                    let pos = g.types.findField(inner_ty, g.types.fieldName(fsp.value));
                    if pos < 0 || pos >= fcount { return plan; }
                    pat_bs[pat_len] = cp.a;
                    pat_pos[pat_len] = pos;
                    pat_len += 1;
                }
            }
        }
    }

    var carry_hits: i64 = 0;
    var out_pos: i64[4] = [0; 4];
    var out_len: i64 = 0;
    if is_float {
        if !matchFloatLeftRedChain(g, m, bn.b, carry_iter_b, is_record, elem_bind, inner_ty, is_nominal, pat_bs, pat_pos, pat_len, out_pos, out_len, 0) {
            return plan;
        }
        if out_len == 0 { return plan; }
    } else {
        if !matchForInRedExpr(g, m, bn.b, want_op, carry_iter_b, carry_hits, is_record, elem_bind, inner_ty, is_nominal, pat_bs, pat_pos, pat_len, out_pos, out_len, 0) {
            return plan;
        }
        if carry_hits != 1 || out_len == 0 { return plan; }
    }

    // Scalar emitters consume one element per iteration. For a repeated
    // operand (acc + x + x, for example), preserve the original expression.
    if !is_record && out_len != 1 { return plan; }

    if is_record {
        let in_node = g.types.node(inner_ty);
        for fi in 0..out_len {
            let pos = out_pos[fi];
            let fty = if inner_is_record { g.types.recordField(inner_ty, pos).ty } else { g.types.words[in_node.a + pos] };
            if tagOf(g, fty) != acc_tag { return plan; }
        }
    }

    plan.matched = true;
    plan.acc = w(g, state, 0);
    plan.is_xor = want_op == core::Op.bit_xor;
    plan.is_i64 = is_i64;
    plan.is_float = is_float;
    plan.is_f64 = is_f64;
    plan.is_record = is_record;
    plan.inner_ty = inner_ty;
    plan.inner_is_record = inner_is_record;
    plan.field_count = out_len;
    for fi in 0..out_len { plan.field_pos[fi] = out_pos[fi]; }
    return plan;
}

// Emits exact IEEE-754 left-to-right 4x unrolled scalar/SoA float addition across
// `col_count` (1..4) contiguous columns for `count_loc` elements into `acc_loc`,
// with at most ONE canonical NaN pass at the end (only when `count_loc != 0` and
// `g.s.float_bits_observable` is true).
fn emitFloatUnrolledColumnSum(
    g: Generator&,
    f: Fn&,
    col_starts: const u32[4]&,
    col_count: i64,
    count_loc: u32,
    acc_loc: u32,
    is_f64: bool,
) {
    let elem_bytes: u32 = if is_f64 { 8 } else { 4 };
    let load_op = if is_f64 { wasm::OP_f64_load } else { wasm::OP_f32_load };
    let load_align: u32 = if is_f64 { 3 } else { 2 };
    let add_op = if is_f64 { wasm::OP_f64_add } else { wasm::OP_f32_add };

    lget(g, count_loc);
    let nz = open(g, f, OP_if_);
    var ptrs: u32[4] = [0; 4];
    for c in 0..col_count {
        ptrs[c] = local32(g, f);
        lget(g, col_starts[c]);
        lset(g, ptrs[c]);
    }
    let rem = local32(g, f);
    lget(g, count_loc);
    lset(g, rem);

    // 4x unrolled exact left-to-right loop
    let u4_exit = open(g, f, OP_block);
    let u4_top = open(g, f, OP_loop);
    lget(g, rem); i32Const(g, 4); op(g, OP_i32_lt_u);
    br(g, f, OP_br_if, u4_exit);
    lget(g, acc_loc);
    for u in 0..4 {
        let byte_off = (u as u32) * elem_bytes;
        for c in 0..col_count {
            lget(g, ptrs[c]); op(g, load_op); uleb(g, load_align); uleb(g, byte_off);
            op(g, add_op);
        }
    }
    lset(g, acc_loc);
    for c in 0..col_count {
        lget(g, ptrs[c]); i32Const(g, elem_bytes * 4); op(g, OP_i32_add); lset(g, ptrs[c]);
    }
    lget(g, rem); i32Const(g, 4); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, u4_top);
    close(g, f);
    close(g, f);

    // Exact scalar tail (0..3 elements)
    let t_exit = open(g, f, OP_block);
    let t_top = open(g, f, OP_loop);
    lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, t_exit);
    lget(g, acc_loc);
    for c in 0..col_count {
        lget(g, ptrs[c]); op(g, load_op); uleb(g, load_align); uleb(g, 0);
        op(g, add_op);
        lget(g, ptrs[c]); i32Const(g, elem_bytes); op(g, OP_i32_add); lset(g, ptrs[c]);
    }
    lset(g, acc_loc);
    lget(g, rem); i32Const(g, 1); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, t_top);
    close(g, f);
    close(g, f);

    // Canonicalize NaN ONCE at the end when float bits are observable.
    if g.s.float_bits_observable {
        lget(g, acc_loc);
        if is_f64 { canonicalizeF64Stack(g, f); } else { canonicalizeF32Stack(g, f); }
        lset(g, acc_loc);
    }
    close(g, f);
}

// Emits full 16-wide (i32) / 8-wide (i64) v128 SIMD + 4/2-wide tail + scalar tail reduction
// across `col_count` (1..4) contiguous column pointers for `count_loc` elements into `acc_loc`.
fn emitSimdColumnSum(
    g: Generator&,
    f: Fn&,
    col_starts: const u32[4]&,
    col_count: i64,
    count_loc: u32,
    acc_loc: u32,
    is_i64: bool,
    is_xor: bool,
) {
    let elem_bytes: u32 = if is_i64 { 8 } else { 4 };
    let lanes_per_vec: u32 = if is_i64 { 2 } else { 4 };
    let elems_per_4x: u32 = lanes_per_vec * 4;
    let vop: u32 = if is_xor { SIMD_v128_xor } else if is_i64 { SIMD_i64x2_add } else { SIMD_i32x4_add };
    let sop = if is_i64 {
        if is_xor { wasm::OP_i64_xor } else { wasm::OP_i64_add }
    } else {
        if is_xor { OP_i32_xor } else { OP_i32_add }
    };
    let load_op = if is_i64 { wasm::OP_i64_load } else { OP_i32_load };
    let load_align: u32 = if is_i64 { 3 } else { 2 };

    var ptrs: u32[4] = [0; 4];
    for c in 0..col_count {
        ptrs[c] = local32(g, f);
        lget(g, col_starts[c]);
        lset(g, ptrs[c]);
    }
    let rem = local32(g, f);
    lget(g, count_loc);
    lset(g, rem);

    let vacc0 = local(g, f, VT_v128); v128Const4(g, 0); lset(g, vacc0);
    let vacc1 = local(g, f, VT_v128); v128Const4(g, 0); lset(g, vacc1);

    // 4x v128 (64-byte) loop with descending offsets 48, 16, 32, 0 per column
    let s4_exit = open(g, f, OP_block);
    let s4_top = open(g, f, OP_loop);
    lget(g, rem); i32Const(g, elems_per_4x); op(g, OP_i32_lt_u);
    br(g, f, OP_br_if, s4_exit);
    for c in 0..col_count {
        lget(g, vacc0); lget(g, ptrs[c]); simdMemOp(g, SIMD_v128_load, load_align, 48); simdOp(g, vop);
        lget(g, ptrs[c]); simdMemOp(g, SIMD_v128_load, load_align, 16); simdOp(g, vop); lset(g, vacc0);
        lget(g, vacc1); lget(g, ptrs[c]); simdMemOp(g, SIMD_v128_load, load_align, 32); simdOp(g, vop);
        lget(g, ptrs[c]); simdMemOp(g, SIMD_v128_load, load_align, 0); simdOp(g, vop); lset(g, vacc1);
        lget(g, ptrs[c]); i32Const(g, 64); op(g, OP_i32_add); lset(g, ptrs[c]);
    }
    lget(g, rem); i32Const(g, elems_per_4x); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, s4_top);
    close(g, f);
    close(g, f);

    // 1x v128 (16-byte) tail loop
    let s1_exit = open(g, f, OP_block);
    let s1_top = open(g, f, OP_loop);
    lget(g, rem); i32Const(g, lanes_per_vec); op(g, OP_i32_lt_u);
    br(g, f, OP_br_if, s1_exit);
    for c in 0..col_count {
        lget(g, vacc0); lget(g, ptrs[c]); simdMemOp(g, SIMD_v128_load, load_align, 0); simdOp(g, vop); lset(g, vacc0);
        lget(g, ptrs[c]); i32Const(g, 16); op(g, OP_i32_add); lset(g, ptrs[c]);
    }
    lget(g, rem); i32Const(g, lanes_per_vec); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, s1_top);
    close(g, f);
    close(g, f);

    // Horizontal reduction into acc_loc
    let vtot = local(g, f, VT_v128);
    lget(g, vacc0); lget(g, vacc1); simdOp(g, vop); lset(g, vtot);
    lget(g, acc_loc);
    if is_i64 {
        lget(g, vtot); simdLaneOp(g, SIMD_i64x2_extract_lane, 0); op(g, sop);
        lget(g, vtot); simdLaneOp(g, SIMD_i64x2_extract_lane, 1); op(g, sop);
    } else {
        for lane in 0..4 {
            lget(g, vtot); simdLaneOp(g, SIMD_i32x4_extract_lane, lane as u8); op(g, sop);
        }
    }
    lset(g, acc_loc);

    // Scalar tail (0..3 i32 or 0..1 i64)
    let t_exit = open(g, f, OP_block);
    let t_top = open(g, f, OP_loop);
    lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, t_exit);
    lget(g, acc_loc);
    for c in 0..col_count {
        lget(g, ptrs[c]); op(g, load_op); uleb(g, load_align); uleb(g, 0); op(g, sop);
        lget(g, ptrs[c]); i32Const(g, elem_bytes); op(g, OP_i32_add); lset(g, ptrs[c]);
    }
    lset(g, acc_loc);
    lget(g, rem); i32Const(g, 1); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, t_top);
    close(g, f);
    close(g, f);
}

fn tryEmitForInArrayReduction(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: Vals,
    slots: Words,
    index: u32,
    end_loc: u32,
    source: Val,
) -> Error {
    let elem_ty, eerr = elementOf(g, f, source.ty, loop_id);
    if eerr != Error.none { g.dropFailure(); return Error.none; }
    let is_pk, _, pk_err = g.types.packedBitfieldCarrier(elem_ty);
    if pk_err != Error.none { g.dropFailure(); return Error.none; }
    if is_pk { return Error.none; }
    // Plain U32 arrays already passed through tryEmitStreamReduction.
    if elem_ty == wasmty::u32_ { return Error.none; }
    let plan = analyzeForInRedPlan(g, f, loop_id, info, iteration, slots, elem_ty);
    if !plan.matched { return Error.none; }
    let ada = findDirectArrayBySlot(f, w(g, source, 0));
    if ada >= 0 && f.direct_arrays[ada].scalar_packed { return Error.none; }
    if ada >= 0 && f.direct_arrays[ada].soa_idx >= 0 {
        let da = f.direct_arrays[ada];
        let soa = f.soa_arrays[da.soa_idx];
        if !plan.is_record || !plan.inner_is_record || plan.inner_ty != soa.rec_ty ||
            plan.field_count <= 0 || plan.field_count > 4 {
            return Error.none;
        }
        let want_bytes: u32 = if plan.is_f64 || plan.is_i64 { 8 } else { 4 };
        for fi in 0..plan.field_count {
            let pos = plan.field_pos[fi];
            if pos < 0 || (pos as u32) >= soa.field_count || soa.col_step[pos] != want_bytes {
                return Error.none;
            }
        }
        let acc_loc = plan.acc;
        lget(g, index); lget(g, end_loc); op(g, OP_i32_lt_u);
        lget(g, end_loc); lget(g, da.len_local); op(g, OP_i32_le_u); op(g, OP_i32_and);
        let run_if = open(g, f, OP_if_);
        let count = local32(g, f);
        lget(g, end_loc); lget(g, index); op(g, OP_i32_sub); lset(g, count);
        var cols: u32[4] = [0; 4];
        for fi in 0..plan.field_count {
            let pos = plan.field_pos[fi];
            cols[fi] = emitOffsetAddress(g, f, soa.col_base[pos], index, soa.col_step[pos]);
        }
        if plan.is_float {
            emitFloatUnrolledColumnSum(g, f, cols, plan.field_count, count, acc_loc, plan.is_f64);
        } else {
            emitSimdColumnSum(g, f, cols, plan.field_count, count, acc_loc, plan.is_i64, plan.is_xor);
        }
        lget(g, end_loc); lset(g, index);
        popCheckedArraysAt(f, run_if);
        close(g, f);
        f.checked_elems_len = 0;
        return Error.none;
    }

    let step, sterr = stride(g, f, elem_ty, loop_id);
    if sterr != Error.none || step == 0 { g.dropFailure(); return Error.none; }

    var field_offs: u32[4] = [0; 4];
    if plan.is_record {
        for fi in 0..plan.field_count {
            var off: u32 = 0;
            var oerr = Error.none;
            if plan.inner_is_record {
                let o1, e1 = fieldOffset(g, f, plan.inner_ty, plan.field_pos[fi], loop_id);
                off = o1;
                oerr = e1;
            } else {
                let o2, e2 = itemOffset(g, f, plan.inner_ty, plan.field_pos[fi], loop_id);
                off = o2;
                oerr = e2;
            }
            if oerr != Error.none { g.dropFailure(); return Error.none; }
            field_offs[fi] = off;
        }
    }

    let arr_base, arr_len = ensureCheckedArray(g, f, source);
    let acc_loc = plan.acc;

    lget(g, index); lget(g, end_loc); op(g, OP_i32_lt_u);
    lget(g, end_loc); lget(g, arr_len); op(g, OP_i32_le_u); op(g, OP_i32_and);
    let run_if = open(g, f, OP_if_);
    let count = local32(g, f);
    lget(g, end_loc); lget(g, index); op(g, OP_i32_sub); lset(g, count);
    let start_ptr = emitOffsetAddress(g, f, arr_base, index, step);

    if !plan.is_record {
        var cols: u32[4] = [start_ptr, 0, 0, 0];
        if plan.is_float {
            emitFloatUnrolledColumnSum(g, f, cols, 1, count, acc_loc, plan.is_f64);
        } else {
            emitSimdColumnSum(g, f, cols, 1, count, acc_loc, plan.is_i64, plan.is_xor);
        }
    } else {
        // 4x unrolled direct-offset AoS record field reduction (zero record copy, 1 bounds check / 4 records!).
        let sop = if plan.is_float {
            if plan.is_f64 { wasm::OP_f64_add } else { wasm::OP_f32_add }
        } else if plan.is_i64 {
            if plan.is_xor { wasm::OP_i64_xor } else { wasm::OP_i64_add }
        } else {
            if plan.is_xor { OP_i32_xor } else { OP_i32_add }
        };
        let load_op = if plan.is_float {
            if plan.is_f64 { wasm::OP_f64_load } else { wasm::OP_f32_load }
        } else if plan.is_i64 {
            wasm::OP_i64_load
        } else {
            OP_i32_load
        };
        let load_align: u32 = if plan.is_i64 || plan.is_f64 { 3 } else { 2 };
        let ptr = local32(g, f);
        lget(g, start_ptr); lset(g, ptr);
        let rem = local32(g, f);
        lget(g, count); lset(g, rem);

        let a_exit = open(g, f, OP_block);
        let a_top = open(g, f, OP_loop);
        lget(g, rem); i32Const(g, 4); op(g, OP_i32_lt_u);
        br(g, f, OP_br_if, a_exit);
        lget(g, acc_loc);
        if plan.is_float {
            // Strict IEEE-754 left-to-right element and field order.
            for u in 0..4 {
                let base_off = (u as u32) * step;
                for fi in 0..plan.field_count {
                    lget(g, ptr); op(g, load_op); uleb(g, load_align); uleb(g, base_off + field_offs[fi]);
                    op(g, sop);
                }
            }
        } else {
            var u: i64 = 4;
            while u > 0 {
                u -= 1;
                let base_off = (u as u32) * step;
                var fi = plan.field_count;
                while fi > 0 {
                    fi -= 1;
                    lget(g, ptr); op(g, load_op); uleb(g, load_align); uleb(g, base_off + field_offs[fi]);
                    op(g, sop);
                }
            }
        }
        lset(g, acc_loc);
        lget(g, ptr); i32Const(g, step * 4); op(g, OP_i32_add); lset(g, ptr);
        lget(g, rem); i32Const(g, 4); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, a_top);
        close(g, f);
        close(g, f);

        let t_exit = open(g, f, OP_block);
        let t_top = open(g, f, OP_loop);
        lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, t_exit);
        lget(g, acc_loc);
        for fi in 0..plan.field_count {
            lget(g, ptr); op(g, load_op); uleb(g, load_align); uleb(g, field_offs[fi]);
            op(g, sop);
        }
        lset(g, acc_loc);
        lget(g, ptr); i32Const(g, step); op(g, OP_i32_add); lset(g, ptr);
        lget(g, rem); i32Const(g, 1); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, t_top);
        close(g, f);
        close(g, f);

        if plan.is_float && g.s.float_bits_observable {
            lget(g, acc_loc);
            if plan.is_f64 { canonicalizeF64Stack(g, f); } else { canonicalizeF32Stack(g, f); }
            lset(g, acc_loc);
        }
    }

    lget(g, end_loc); lset(g, index);
    popCheckedArraysAt(f, run_if);
    close(g, f);
    f.checked_elems_len = 0;
    return Error.none;
}

fn findSoaDaAlias(f: const Fn&, binding: u32, alias_b: const u32[8]&, alias_da: const i64[8]&, alias_len: i64) -> i64 {
    if binding == 0 { return -1; }
    var ai = alias_len;
    while ai > 0 {
        ai -= 1;
        if alias_b[ai] == binding { return alias_da[ai]; }
    }
    let da_i = findDirectArray(f, binding);
    if da_i >= 0 && f.direct_arrays[da_i].soa_idx >= 0 { return da_i; }
    return -1;
}

fn resolveSoaProjectField(
    g: Generator&,
    f: const Fn&,
    m: const Module&,
    id: u32,
    iter_b: u32,
    alias_b: const u32[8]&,
    alias_da: const i64[8]&,
    alias_len: i64,
) -> i64, i64 {
    let n = m.node(id);
    if n.tag != core::Tag.project { return -1, -1; }
    let an = m.node(n.a);
    var arr_node: u32 = 0;
    var idx_node: u32 = 0;
    if an.tag == core::Tag.array_op && m.arrayOperation(n.a) == squid_backend_collection_ops::Op.get {
        let ch = m.children(n.a);
        if ch.len == 2 { arr_node = ch[0]; idx_node = ch[1]; }
    } else if an.tag == core::Tag.storage {
        let sop, ok = ops::opFromCode(an.c);
        if ok == squid_error::Error.none && sop == ops::Op.read {
            let ch = m.children(n.a);
            if ch.len == 2 { arr_node = ch[0]; idx_node = ch[1]; }
        }
    }
    if arr_node == 0 || localRef(m, idx_node) != iter_b { return -1, -1; }
    let da_i = findSoaDaAlias(f, localRef(m, arr_node), alias_b, alias_da, alias_len);
    if da_i < 0 { return -1, -1; }
    let soa = f.soa_arrays[f.direct_arrays[da_i].soa_idx];
    let proj = m.projection(n.b);
    let variants = m.projectionVariants(n.b);
    if variants.len > 1 { return -1, -1; }
    var name_sym = proj.field;
    var field_name: u32 = 0;
    var has_name = false;
    if variants.len == 1 {
        if proj.nominal.decl == 0 { return -1, -1; }
        let om_unit = if proj.nominal.unit != 0 && g.hasUnit(proj.nominal.unit) { proj.nominal.unit } else { m.unit };
        let om .= g.units[om_unit - 1];
        var found = false;
        for nom, ni in om.nominals {
            if !sameNominal(nom.identity, proj.nominal) { continue; }
            for ci in om.nominalConstructors(ni as u32) {
                let ctor = om.constructors[ci];
                if ctor.tag != variants[0].tag { continue; }
                let payload = om.types.node(ctor.payload);
                if payload.tag != types::Tag.record || variants[0].field >= payload.b { return -1, -1; }
                name_sym = om.types.recordField(payload, variants[0].field).name;
                found = true;
                break;
            }
            break;
        }
        if !found { return -1, -1; }
        let fn_id, fn_ok = g.types.fieldNameOf(om, name_sym, true);
        field_name = fn_id; has_name = fn_ok;
    } else {
        let fn_id, fn_ok = g.types.fieldNameOf(m, name_sym, true);
        field_name = fn_id; has_name = fn_ok;
    }
    if !has_name { return -1, -1; }
    let pos = g.types.findField(soa.rec_ty, field_name);
    if pos < 0 || (pos as u32) >= soa.field_count { return -1, -1; }
    return da_i, pos;
}

fn addUniqueSoaCol(
    f: const Fn&,
    col_das: i64[16]&,
    col_pos: i64[16]&,
    col_len: i64&,
    da_i: i64,
    pos: i64,
) -> i64 {
    let want_soa = f.direct_arrays[da_i].soa_idx;
    for i in 0..col_len {
        if f.direct_arrays[col_das[i]].soa_idx == want_soa && col_pos[i] == pos { return i; }
    }
    if col_len >= 16 { return -1; }
    let idx = col_len;
    col_das[idx] = da_i;
    col_pos[idx] = pos;
    col_len += 1;
    return idx;
}

fn soaSimdBinOp(op: core::Op, elem_ty: Ty) -> u32 {
    if elem_ty == wasmty::f32_ {
        match op {
            add => { return SIMD_f32x4_add; },
            sub => { return SIMD_f32x4_sub; },
            mul => { return SIMD_f32x4_mul; },
            _ => { return 0; },
        }
    }
    if elem_ty == wasmty::u32_ || elem_ty == wasmty::i32_ {
        match op {
            add => { return SIMD_i32x4_add; },
            sub => { return SIMD_i32x4_sub; },
            mul => { return SIMD_i32x4_mul; },
            bit_and => { return SIMD_v128_and; },
            bit_or => { return SIMD_v128_or; },
            bit_xor => { return SIMD_v128_xor; },
            _ => { return 0; },
        }
    }
    return 0;
}

recursive fn validateSoaSimdRhs(
    g: Generator&,
    f: const Fn&,
    m: const Module&,
    id: u32,
    iter_b: u32,
    self_b: u32,
    dst_da: i64,
    dst_col: i64,
    elem_ty: Ty,
    alias_b: const u32[8]&,
    alias_da: const i64[8]&,
    alias_len: i64,
    written_da: const i64[4]&,
    written_col: const i64[4]&,
    written_len: i64,
    col_das: i64[16]&,
    col_pos: i64[16]&,
    col_len: i64&,
    depth: i64,
) -> bool {
    if id == 0 || depth > 8 { return false; }
    let n = m.node(id);
    if n.tag == core::Tag.constant {
        let ct = m.types.node(m.typeOf(id)).tag;
        if elem_ty == wasmty::f32_ { return ct == types::Tag.floating32; }
        if elem_ty == wasmty::u32_ { return ct == types::Tag.unsigned32; }
        if elem_ty == wasmty::i32_ { return ct == types::Tag.signed32; }
        return false;
    }
    if n.tag == core::Tag.reference {
        let lb = localRef(m, id);
        if lb == 0 || lb == iter_b { return false; }
        if self_b != 0 && lb == self_b {
            return addUniqueSoaCol(f, col_das, col_pos, col_len, dst_da, dst_col) >= 0;
        }
        for ai in 0..alias_len {
            if alias_b[ai] == lb { return false; }
        }
        let _, cell = withCellType(g, f, lb);
        if cell { return false; }
        let v, ok = bindGet(g, f, lb);
        return ok && v.len == 1 && v.ty == elem_ty;
    }
    if n.tag == core::Tag.project {
        let rda, rcol = resolveSoaProjectField(g, f, m, id, iter_b, alias_b, alias_da, alias_len);
        if rda < 0 { return false; }
        let rsoa_id = f.direct_arrays[rda].soa_idx;
        let rsoa = f.soa_arrays[rsoa_id];
        if rsoa.col_ty[rcol] != elem_ty { return false; }
        for wi in 0..written_len {
            if f.direct_arrays[written_da[wi]].soa_idx == rsoa_id && written_col[wi] == rcol { return false; }
        }
        return addUniqueSoaCol(f, col_das, col_pos, col_len, rda, rcol) >= 0;
    }
    if n.tag == core::Tag.scalar || n.tag == core::Tag.associated {
        if n.b == 0 { return false; }
        if soaSimdBinOp(n.op, elem_ty) == 0 { return false; }
        let want_ct = if elem_ty == wasmty::f32_ { types::Tag.floating32 } else if elem_ty == wasmty::u32_ { types::Tag.unsigned32 } else { types::Tag.signed32 };
        if m.types.node(m.typeOf(id)).tag != want_ct ||
            m.types.node(m.typeOf(n.a)).tag != want_ct ||
            m.types.node(m.typeOf(n.b)).tag != want_ct { return false; }
        return validateSoaSimdRhs(g, f, m, n.a, iter_b, self_b, dst_da, dst_col, elem_ty, alias_b, alias_da, alias_len, written_da, written_col, written_len, col_das, col_pos, col_len, depth + 1) &&
            validateSoaSimdRhs(g, f, m, n.b, iter_b, self_b, dst_da, dst_col, elem_ty, alias_b, alias_da, alias_len, written_da, written_col, written_len, col_das, col_pos, col_len, depth + 1);
    }
    return false;
}

recursive fn emitSoaSimdRhs(
    g: Generator&,
    f: Fn&,
    m: const Module&,
    id: u32,
    iter_b: u32,
    self_b: u32,
    dst_da: i64,
    dst_col: i64,
    elem_ty: Ty,
    alias_b: const u32[8]&,
    alias_da: const i64[8]&,
    alias_len: i64,
    col_das: const i64[16]&,
    col_pos: const i64[16]&,
    col_ptrs: const u32[16]&,
    col_len: i64,
) {
    let n = m.node(id);
    if n.tag == core::Tag.constant {
        reloc::unpatchableOperand(m.unit, id);
        v128Const4(g, n.a);
        return;
    }
    if n.tag == core::Tag.reference {
        let lb = localRef(m, id);
        if self_b != 0 && lb == self_b {
            let dst_soa = f.direct_arrays[dst_da].soa_idx;
            for ci in 0..col_len {
                if f.direct_arrays[col_das[ci]].soa_idx == dst_soa && col_pos[ci] == dst_col {
                    lget(g, col_ptrs[ci]);
                    simdMemOp(g, SIMD_v128_load, 2, 0);
                    return;
                }
            }
        }
        let v, _ = bindGet(g, f, lb);
        lget(g, w(g, v, 0));
        simdOp(g, if elem_ty == wasmty::f32_ { SIMD_f32x4_splat } else { SIMD_i32x4_splat });
        return;
    }
    if n.tag == core::Tag.project {
        let rda, rcol = resolveSoaProjectField(g, f, m, id, iter_b, alias_b, alias_da, alias_len);
        let rsoa = f.direct_arrays[rda].soa_idx;
        for ci in 0..col_len {
            if f.direct_arrays[col_das[ci]].soa_idx == rsoa && col_pos[ci] == rcol {
                lget(g, col_ptrs[ci]);
                simdMemOp(g, SIMD_v128_load, 2, 0);
                return;
            }
        }
        return;
    }
    emitSoaSimdRhs(g, f, m, n.a, iter_b, self_b, dst_da, dst_col, elem_ty, alias_b, alias_da, alias_len, col_das, col_pos, col_ptrs, col_len);
    emitSoaSimdRhs(g, f, m, n.b, iter_b, self_b, dst_da, dst_col, elem_ty, alias_b, alias_da, alias_len, col_das, col_pos, col_ptrs, col_len);
    simdOp(g, soaSimdBinOp(n.op, elem_ty));
}

fn tryEmitSoaRangeLoop(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: Vals,
    carry_in_place: const bool[64]&,
    index: u32,
    end_local: u32,
) -> Error {
    if mayFork(g, f) || f.soa_arrays_len == 0 { return Error.none; }
    if info.kind != core::LoopKind.range || info.pattern == 0 || info.body == 0 { return Error.none; }
    let m .= g.units[f.unit - 1];
    let pat = m.pattern(info.pattern);
    if pat.tag != core::PatternTag.bind { return Error.none; }
    let iter_b = pat.a;
    let carries = m.loopCarries(loop_id);
    if carries.len > 64 { return Error.none; }

    var stmts: u32[4] = [0; 4];
    var stmts_len: i64 = 0;
    let bn = m.node(info.body);
    if bn.tag == core::Tag.suite || bn.tag == core::Tag.block_ {
        let ch = m.children(info.body);
        if ch.len == 0 || ch.len > 4 { return Error.none; }
        for si in 0..ch.len { stmts[si] = ch[si]; }
        stmts_len = ch.len;
    } else {
        stmts[0] = info.body;
        stmts_len = 1;
    }

    var non_in_place: i64 = 0;
    var acc_ci: i64 = -1;
    for ci in 0..carries.len {
        if !carry_in_place[ci] {
            non_in_place += 1;
            acc_ci = ci;
        }
    }

    // Shape 1: Single scalar reduction over a contiguous SoA column (`acc := self (+|^) arr[i].f`).
    if non_in_place == 1 && stmts_len == 1 {
        let s0 = m.node(stmts[0]);
        if s0.tag == core::Tag.bind && s0.c < 2 && s0.a == carries[acc_ci].backedge {
            let acc_val = g.s.vals[iteration.start + acc_ci];
            if acc_val.len == 1 {
                let acc_tag = tagOf(g, acc_val.ty);
                let is_f32 = acc_tag == wasmty::Tag.f32_;
                let is_f64 = acc_tag == wasmty::Tag.f64_;
                let is_i64 = acc_tag == wasmty::Tag.u64_ || acc_tag == wasmty::Tag.i64_;
                let is_i32 = acc_tag == wasmty::Tag.u32_ || acc_tag == wasmty::Tag.i32_;
                if is_f32 || is_f64 || is_i64 || is_i32 {
                    let en = m.node(s0.b);
                    if (en.tag == core::Tag.scalar || en.tag == core::Tag.associated) && en.b != 0 {
                        let is_add = en.op == core::Op.add;
                        let is_xor = en.op == core::Op.bit_xor && (is_i32 || is_i64);
                        if is_add || is_xor {
                            let acc_iter = carries[acc_ci].iteration;
                            var proj_node: u32 = 0;
                            if localRef(m, en.a) == acc_iter {
                                proj_node = en.b;
                            } else if !is_f32 && !is_f64 && localRef(m, en.b) == acc_iter {
                                proj_node = en.a;
                            }
                            if proj_node != 0 {
                                var empty_b: u32[8] = [0; 8];
                                var empty_da: i64[8] = [0; 8];
                                let rda, rcol = resolveSoaProjectField(g, f, m, proj_node, iter_b, empty_b, empty_da, 0);
                                if rda >= 0 {
                                    let da = f.direct_arrays[rda];
                                    let soa = f.soa_arrays[da.soa_idx];
                                    if soa.col_ty[rcol] == acc_val.ty {
                                        lget(g, index); lget(g, end_local); op(g, OP_i32_lt_u);
                                        lget(g, end_local); lget(g, da.len_local); op(g, OP_i32_le_u); op(g, OP_i32_and);
                                        let run_if = open(g, f, OP_if_);
                                        let count = local32(g, f);
                                        lget(g, end_local); lget(g, index); op(g, OP_i32_sub); lset(g, count);
                                        var cols: u32[4] = [0; 4];
                                        cols[0] = emitOffsetAddress(g, f, soa.col_base[rcol], index, soa.col_step[rcol]);
                                        if is_f32 || is_f64 {
                                            emitFloatUnrolledColumnSum(g, f, cols, 1, count, w(g, acc_val, 0), is_f64);
                                        } else {
                                            emitSimdColumnSum(g, f, cols, 1, count, w(g, acc_val, 0), is_i64, is_xor);
                                        }
                                        lget(g, end_local); lset(g, index);
                                        popCheckedArraysAt(f, run_if);
                                        close(g, f);
                                        f.checked_elems_len = 0;
                                        return Error.none;
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return Error.none;
    }

    // Shape 2: 1..4 sequential 32-bit elementwise SoA column updates (`pts[i].f := ...`).
    if non_in_place != 0 { return Error.none; }
    var alias_b: u32[8] = [0; 8];
    var alias_da: i64[8] = [0; 8];
    var alias_len: i64 = 0;
    var stmt_dst_da: i64[4] = [0; 4];
    var stmt_dst_col: i64[4] = [0; 4];
    var stmt_dst_col_idx: i64[4] = [0; 4];
    var stmt_self_b: u32[4] = [0; 4];
    var stmt_rhs: u32[4] = [0; 4];
    var stmt_ty: Ty[4] = [0; 4];
    var col_das: i64[16] = [0; 16];
    var col_pos: i64[16] = [0; 16];
    var col_len: i64 = 0;
    var any_f32 = false;

    for si in 0..stmts_len {
        let sn = m.node(stmts[si]);
        var uid: u32 = 0;
        var bind_b: u32 = 0;
        if sn.tag == core::Tag.update {
            uid = stmts[si];
        } else if sn.tag == core::Tag.bind && sn.c < 2 && m.node(sn.b).tag == core::Tag.update {
            bind_b = sn.a;
            uid = sn.b;
        } else {
            return Error.none;
        }
        let uinfo = m.updateInfo(uid);
        let sels = m.updateSelectors(uid);
        if sels.len != 2 || sels[0].kind != core::UpdateKind.index || sels[1].kind != core::UpdateKind.field {
            return Error.none;
        }
        if localRef(m, sels[0].index) != iter_b { return Error.none; }
        let da_i = findSoaDaAlias(f, localRef(m, uinfo.root), alias_b, alias_da, alias_len);
        if da_i < 0 { return Error.none; }
        let soa = f.soa_arrays[f.direct_arrays[da_i].soa_idx];
        let name, has_name = updateFieldName(g, f, m, sels[1]);
        if !has_name { return Error.none; }
        let dcol = g.types.findField(soa.rec_ty, name);
        if dcol < 0 || (dcol as u32) >= soa.field_count { return Error.none; }
        let cty = soa.col_ty[dcol];
        if cty != wasmty::f32_ && cty != wasmty::u32_ && cty != wasmty::i32_ { return Error.none; }
        for prev in 0..si {
            if f.direct_arrays[stmt_dst_da[prev]].soa_idx == f.direct_arrays[da_i].soa_idx && stmt_dst_col[prev] == dcol { return Error.none; }
        }
        if !validateSoaSimdRhs(g, f, m, uinfo.value, iter_b, uinfo.self_binding, da_i, dcol, cty,
            alias_b, alias_da, alias_len, stmt_dst_da, stmt_dst_col, si, col_das, col_pos, col_len, 0) {
            return Error.none;
        }
        let d_cidx = addUniqueSoaCol(f, col_das, col_pos, col_len, da_i, dcol);
        if d_cidx < 0 { return Error.none; }
        stmt_dst_da[si] = da_i;
        stmt_dst_col[si] = dcol;
        stmt_dst_col_idx[si] = d_cidx;
        stmt_self_b[si] = uinfo.self_binding;
        stmt_rhs[si] = uinfo.value;
        stmt_ty[si] = cty;
        if cty == wasmty::f32_ { any_f32 = true; }
        if bind_b != 0 {
            if alias_len >= 8 { return Error.none; }
            alias_b[alias_len] = bind_b;
            alias_da[alias_len] = da_i;
            alias_len += 1;
        }
    }

    // Check bounds for every referenced SoA array before running the 4-wide SIMD body.
    var uniq_das: i64[16] = [0; 16];
    var uniq_da_len: i64 = 0;
    for ci in 0..col_len {
        var seen = false;
        for ui in 0..uniq_da_len {
            if uniq_das[ui] == col_das[ci] { seen = true; break; }
        }
        if !seen {
            uniq_das[uniq_da_len] = col_das[ci];
            uniq_da_len += 1;
        }
    }
    lget(g, index);
    lget(g, end_local);
    op(g, OP_i32_lt_u);
    for ui in 0..uniq_da_len {
        lget(g, end_local);
        lget(g, f.direct_arrays[uniq_das[ui]].len_local);
        op(g, OP_i32_le_u);
        op(g, OP_i32_and);
    }
    let guard_if = open(g, f, OP_if_);
    let rem = local32(g, f);
    lget(g, end_local);
    lget(g, index);
    op(g, OP_i32_sub);
    lset(g, rem);
    lget(g, rem);
    i32Const(g, 4);
    op(g, OP_i32_ge_u);
    let vec_if = open(g, f, OP_if_);
    var nan_vlocal: u32 = 0xffffffff;
    if any_f32 && g.s.float_bits_observable {
        nan_vlocal = local(g, f, VT_v128);
        v128Const4(g, 0x7fc00000);
        lset(g, nan_vlocal);
    }
    var col_ptrs: u32[16] = [0; 16];
    for ci in 0..col_len {
        let soa = f.soa_arrays[f.direct_arrays[col_das[ci]].soa_idx];
        col_ptrs[ci] = emitOffsetAddress(g, f, soa.col_base[col_pos[ci]], index, 4);
    }
    let v_exit = open(g, f, OP_block);
    let v_top = open(g, f, OP_loop);
    lget(g, rem);
    i32Const(g, 4);
    op(g, OP_i32_lt_u);
    br(g, f, OP_br_if, v_exit);
    for si in 0..stmts_len {
        lget(g, col_ptrs[stmt_dst_col_idx[si]]);
        emitSoaSimdRhs(g, f, m, stmt_rhs[si], iter_b, stmt_self_b[si], stmt_dst_da[si], stmt_dst_col[si], stmt_ty[si],
            alias_b, alias_da, alias_len, col_das, col_pos, col_ptrs, col_len);
        if stmt_ty[si] == wasmty::f32_ {
            canonicalizeF32x4(g, f, nan_vlocal);
        }
        simdMemOp(g, SIMD_v128_store, 2, 0);
    }
    for ci in 0..col_len {
        lget(g, col_ptrs[ci]);
        i32Const(g, 16);
        op(g, OP_i32_add);
        lset(g, col_ptrs[ci]);
    }
    lget(g, index);
    i32Const(g, 4);
    op(g, OP_i32_add);
    lset(g, index);
    lget(g, rem);
    i32Const(g, 4);
    op(g, OP_i32_sub);
    lset(g, rem);
    br(g, f, OP_br, v_top);
    close(g, f);
    close(g, f);
    popCheckedArraysAt(f, vec_if);
    close(g, f);
    popCheckedArraysAt(f, guard_if);
    close(g, f);
    f.checked_elems_len = 0;
    return Error.none;
}

// ---- Fast counted range-push loops across `#[T]`, `%[T]` (Flat & SoA), and `~[T]` (Flat & SoA) ----
// Matches `for i in start..end: xs := xs.push <pure_val_expr>` (or `self.push` / `@storage.push`)
// and lowers to:
//   - `#[T]` & `%[T]` Flat: single pre-reserve + 16-wide v128 affine/const SIMD fill (or direct AoS field writes) + single entry.length update.
//   - `%[T]` SoA: single pre-reserve + per-column contiguous 64B/iter v128 SIMD affine/const fill + single entry.length update.
//   - `~[T]` Flat & SoA: direct full-leaf (`leaf_cap`) allocation + 64B/iter v128 SIMD fill + O(1) right-spine leaf append (zero FocusGap copy!).

recursive fn isPureNonTrappingPushExpr(
    g: Generator&,
    f: const Fn&,
    m: const Module&,
    id: u32,
    iter_b: u32,
    uses_iter: bool&,
    budget: i64&,
    closure: i64 = -1,
    second: u32 = 0,
    helper_depth: u32 = 0,
) -> bool {
    if id == 0 || budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        constant => { return true; },
        reference, project => {
            var local = id;
            if n.tag == core::Tag.project { local = n.a; }
            let b = localRef(m, local);
            if b == 0 { return false; }
            if b == second || (iter_b != 0 && b == iter_b) {
                if local != id { return false; }
                uses_iter = true;
                return true;
            }
            // Resolve a mapper's captures in its own closure. Never use
            // the binding numbers of an out-of-line helper in the caller.
            if helper_depth != 0 { return false; }
            var value = neverVal();
            if closure >= 0 {
                let kc .= f.known_closures[closure];
                if kc.caps_from_env { return false; }
                value = capturedLocal(g, kc, b);
            } else {
                let _, is_cell = withCellType(g, f, b);
                if is_cell { return false; }
                let bound, found = bindGet(g, f, b);
                if !found { return false; }
                value = bound;
            }
            if value.len == 0 { return false; }
            if local == id { return isScalarTag(tagOf(g, value.ty)); }
            // Reading a scalar field of a plain captured value cannot
            // invoke a method. Exclude boxed and multi-case layouts.
            let boxed, err = g.types.boxed(value.ty);
            if err != Error.none || boxed { return false; }
            let field, found = projectionFieldId(g, m, n.b);
            if !found { return false; }
            let _, ty, _ = physicalField(g, value.ty, field);
            return ty != 0 && isScalarTag(tagOf(g, ty));
        },
        call => {
            // Prove both the arguments and the named body. Never resolve a
            // helper's locals in the calling closure, even in the same unit.
            if closure < 0 || helper_depth >= stream_pipeline_limit { return false; }
            let call = m.call(id);
            if call.arguments.len < 1 || call.arguments.len > 2 { return false; }
            for arg in call.arguments {
                if !isPureNonTrappingPushExpr(g, f, m, arg, iter_b, uses_iter, budget,
                    closure, second, helper_depth) { return false; }
            }
            let target = recordAliasChain(g, g.resolve(m, call.target));
            if !g.hasUnit(target.unit) || target.binding == 0 { return false; }
            let unit .= g.units[target.unit - 1];
            let body .= unit.body(target.binding);
            if !body || !body.is_function || body.runtime || body.exported { return false; }
            let params = unit.bodyParameters(body);
            if params.len != call.arguments.len { return false; }
            let rhs = if params.len == 2 { params[1].binding } else { 0 };
            if !isPureNonTrappingPushExpr(g, f, unit, peelStreamExpr(unit, body.root),
                params[0].binding, uses_iter, budget, closure, rhs, helper_depth + 1) { return false; }
            g.recordInlined(target.unit, target.binding);
            return true;
        },
        scalar, associated => {
            if n.tag == core::Tag.associated && (helper_depth != 0 || n.op == core::Op.none) { return false; }
            if n.op == core::Op.div || n.op == core::Op.rem { return false; }
            if !isPureNonTrappingPushExpr(g, f, m, n.a, iter_b, uses_iter, budget, closure, second, helper_depth) { return false; }
            if n.b != 0 && !isPureNonTrappingPushExpr(g, f, m, n.b, iter_b, uses_iter, budget, closure, second, helper_depth) { return false; }
            return true;
        },
        record, product => {
            for ch in m.children(id) {
                if !isPureNonTrappingPushExpr(g, f, m, ch, iter_b, uses_iter, budget, closure, second, helper_depth) { return false; }
            }
            return true;
        },
        _ => { return false; },
    }
}

recursive fn matchAffineI32OfIter(
    g: Generator&,
    env: Env,
    m: const Module&,
    id: u32,
    iter_b: u32,
    depth: i64,
) -> bool, u32, u32 {
    if id == 0 || depth > 12 { return false, 0, 0; }
    let ty, tok = lowerInEnv(g, m, m.typeOf(id), env);
    if !tok { return false, 0, 0; }
    // A narrower integer domain can share this carrier without sharing
    // its wrapping arithmetic. Prove every intermediate at full width.
    if ty != wasmty::u32_ && ty != wasmty::i32_ { return false, 0, 0; }
    let n = m.node(id);
    if n.tag == core::Tag.constant {
        reloc::unpatchableOperand(m.unit, id);
        return true, 0, n.a;
    }
    if n.tag == core::Tag.reference {
        let b = localRef(m, id);
        if iter_b != 0 && b == iter_b { return true, 1, 0; }
        return false, 0, 0;
    }
    let machine = streamOp(g, m, id, ty);
    if machine == core::Op.none { return false, 0, 0; }
    if n.b == 0 {
        if machine == core::Op.neg {
            let ok, a, b = matchAffineI32OfIter(g, env, m, n.a, iter_b, depth + 1);
            if !ok { return false, 0, 0; }
            return true, 0 - a, 0 - b;
        }
        return false, 0, 0;
    }
    let ok1, a1, b1 = matchAffineI32OfIter(g, env, m, n.a, iter_b, depth + 1);
    if !ok1 { return false, 0, 0; }
    let ok2, a2, b2 = matchAffineI32OfIter(g, env, m, n.b, iter_b, depth + 1);
    if !ok2 { return false, 0, 0; }
    if machine == core::Op.add { return true, a1 + a2, b1 + b2; }
    if machine == core::Op.sub { return true, a1 - a2, b1 - b2; }
    if machine == core::Op.mul {
        if a1 == 0 { return true, b1 * a2, b1 * b2; }
        if a2 == 0 { return true, a1 * b2, b1 * b2; }
        return false, 0, 0;
    }
    if machine == core::Op.shift_left && a2 == 0 {
        let sh = b2 & 31;
        return true, a1 << sh, b1 << sh;
    }
    return false, 0, 0;
}

// Writes `count_loc` 32-bit values `a_val * (start_idx + k) + b_val` into `[dst_ptr .. dst_ptr + count_loc * 4)`
// using 16-wide (64B/iter) descending v128 stores + 4-wide tail + scalar tail.
fn emitAffineI32SimdFill(
    g: Generator&,
    f: Fn&,
    dst_ptr: u32,
    start_idx: u32,
    count_loc: u32,
    a_val: u32,
    b_val: u32,
) {
    let ptr = local32(g, f);
    lget(g, dst_ptr); lset(g, ptr);
    let rem = local32(g, f);
    lget(g, count_loc); lset(g, rem);

    let v0 = local(g, f, VT_v128);
    if a_val == 0 {
        v128Const4(g, b_val); lset(g, v0);
        let s16_exit = open(g, f, OP_block);
        let s16_top = open(g, f, OP_loop);
        lget(g, rem); i32Const(g, 16); op(g, OP_i32_lt_u); br(g, f, OP_br_if, s16_exit);
        lget(g, ptr); lget(g, v0); simdMemOp(g, SIMD_v128_store, 2, 48);
        lget(g, ptr); lget(g, v0); simdMemOp(g, SIMD_v128_store, 2, 32);
        lget(g, ptr); lget(g, v0); simdMemOp(g, SIMD_v128_store, 2, 16);
        lget(g, ptr); lget(g, v0); simdMemOp(g, SIMD_v128_store, 2, 0);
        lget(g, ptr); i32Const(g, 64); op(g, OP_i32_add); lset(g, ptr);
        lget(g, rem); i32Const(g, 16); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, s16_top);
        close(g, f); close(g, f);

        let s4_exit = open(g, f, OP_block);
        let s4_top = open(g, f, OP_loop);
        lget(g, rem); i32Const(g, 4); op(g, OP_i32_lt_u); br(g, f, OP_br_if, s4_exit);
        lget(g, ptr); lget(g, v0); simdMemOp(g, SIMD_v128_store, 2, 0);
        lget(g, ptr); i32Const(g, 16); op(g, OP_i32_add); lset(g, ptr);
        lget(g, rem); i32Const(g, 4); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, s4_top);
        close(g, f); close(g, f);

        let t_exit = open(g, f, OP_block);
        let t_top = open(g, f, OP_loop);
        lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, t_exit);
        lget(g, ptr); i32Const(g, b_val); op(g, wasm::OP_i32_store); uleb(g, 2); uleb(g, 0);
        lget(g, ptr); i32Const(g, 4); op(g, OP_i32_add); lset(g, ptr);
        lget(g, rem); i32Const(g, 1); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, t_top);
        close(g, f); close(g, f);
        return;
    }

    let v1 = local(g, f, VT_v128);
    let v2 = local(g, f, VT_v128);
    let v3 = local(g, f, VT_v128);
    let v_base = local(g, f, VT_v128);
    let v16 = local(g, f, VT_v128);
    let v4 = local(g, f, VT_v128);

    lget(g, start_idx);
    if a_val != 1 {
        i32Const(g, a_val); op(g, wasm::OP_i32_mul);
    }
    if b_val != 0 {
        i32Const(g, b_val); op(g, OP_i32_add);
    }
    simdOp(g, SIMD_i32x4_splat); lset(g, v_base);

    lget(g, v_base); v128ConstWords(g, 0, a_val, a_val * 2, a_val * 3); simdOp(g, SIMD_i32x4_add); lset(g, v0);
    lget(g, v_base); v128ConstWords(g, a_val * 4, a_val * 5, a_val * 6, a_val * 7); simdOp(g, SIMD_i32x4_add); lset(g, v1);
    lget(g, v_base); v128ConstWords(g, a_val * 8, a_val * 9, a_val * 10, a_val * 11); simdOp(g, SIMD_i32x4_add); lset(g, v2);
    lget(g, v_base); v128ConstWords(g, a_val * 12, a_val * 13, a_val * 14, a_val * 15); simdOp(g, SIMD_i32x4_add); lset(g, v3);
    v128Const4(g, a_val * 16); lset(g, v16);
    v128Const4(g, a_val * 4); lset(g, v4);

    let s16_exit = open(g, f, OP_block);
    let s16_top = open(g, f, OP_loop);
    lget(g, rem); i32Const(g, 16); op(g, OP_i32_lt_u); br(g, f, OP_br_if, s16_exit);
    lget(g, ptr); lget(g, v3); simdMemOp(g, SIMD_v128_store, 2, 48);
    lget(g, ptr); lget(g, v2); simdMemOp(g, SIMD_v128_store, 2, 32);
    lget(g, ptr); lget(g, v1); simdMemOp(g, SIMD_v128_store, 2, 16);
    lget(g, ptr); lget(g, v0); simdMemOp(g, SIMD_v128_store, 2, 0);
    lget(g, v0); lget(g, v16); simdOp(g, SIMD_i32x4_add); lset(g, v0);
    lget(g, v1); lget(g, v16); simdOp(g, SIMD_i32x4_add); lset(g, v1);
    lget(g, v2); lget(g, v16); simdOp(g, SIMD_i32x4_add); lset(g, v2);
    lget(g, v3); lget(g, v16); simdOp(g, SIMD_i32x4_add); lset(g, v3);
    lget(g, ptr); i32Const(g, 64); op(g, OP_i32_add); lset(g, ptr);
    lget(g, rem); i32Const(g, 16); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, s16_top);
    close(g, f); close(g, f);

    let s4_exit = open(g, f, OP_block);
    let s4_top = open(g, f, OP_loop);
    lget(g, rem); i32Const(g, 4); op(g, OP_i32_lt_u); br(g, f, OP_br_if, s4_exit);
    lget(g, ptr); lget(g, v0); simdMemOp(g, SIMD_v128_store, 2, 0);
    lget(g, v0); lget(g, v4); simdOp(g, SIMD_i32x4_add); lset(g, v0);
    lget(g, ptr); i32Const(g, 16); op(g, OP_i32_add); lset(g, ptr);
    lget(g, rem); i32Const(g, 4); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, s4_top);
    close(g, f); close(g, f);

    let cur_v = local32(g, f);
    lget(g, v0); simdLaneOp(g, SIMD_i32x4_extract_lane, 0); lset(g, cur_v);
    let t_exit = open(g, f, OP_block);
    let t_top = open(g, f, OP_loop);
    lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, t_exit);
    lget(g, ptr); lget(g, cur_v); op(g, wasm::OP_i32_store); uleb(g, 2); uleb(g, 0);
    lget(g, cur_v); i32Const(g, a_val); op(g, OP_i32_add); lset(g, cur_v);
    lget(g, ptr); i32Const(g, 4); op(g, OP_i32_add); lset(g, ptr);
    lget(g, rem); i32Const(g, 1); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, t_top);
    close(g, f); close(g, f);
}

// Writes `count_loc` copies of a loop-invariant scalar `val` (pre-splatted in `v_splat` when != 0xffffffff)
// into `[dst_ptr .. dst_ptr + count_loc * step)`.
fn emitConstSimdFill(
    g: Generator&,
    f: Fn&,
    dst_ptr: u32,
    count_loc: u32,
    val: Val,
    v_splat: u32,
    step: u32,
    id: u32,
) -> Error {
    if step == 1 && val.len == 1 {
        lget(g, dst_ptr); lget(g, w(g, val, 0)); lget(g, count_loc); memoryFillOp(g);
        return Error.none;
    }
    let ptr = local32(g, f);
    lget(g, dst_ptr); lset(g, ptr);
    let rem = local32(g, f);
    lget(g, count_loc); lset(g, rem);

    if v_splat != 0xffffffff && (step == 4 || step == 8) {
        let lanes: u32 = if step == 4 { 4 } else { 2 };
        let lanes16: u32 = lanes * 4;
        let s16_exit = open(g, f, OP_block);
        let s16_top = open(g, f, OP_loop);
        lget(g, rem); i32Const(g, lanes16); op(g, OP_i32_lt_u); br(g, f, OP_br_if, s16_exit);
        lget(g, ptr); lget(g, v_splat); simdMemOp(g, SIMD_v128_store, 2, 48);
        lget(g, ptr); lget(g, v_splat); simdMemOp(g, SIMD_v128_store, 2, 32);
        lget(g, ptr); lget(g, v_splat); simdMemOp(g, SIMD_v128_store, 2, 16);
        lget(g, ptr); lget(g, v_splat); simdMemOp(g, SIMD_v128_store, 2, 0);
        lget(g, ptr); i32Const(g, 64); op(g, OP_i32_add); lset(g, ptr);
        lget(g, rem); i32Const(g, lanes16); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, s16_top);
        close(g, f); close(g, f);

        let s4_exit = open(g, f, OP_block);
        let s4_top = open(g, f, OP_loop);
        lget(g, rem); i32Const(g, lanes); op(g, OP_i32_lt_u); br(g, f, OP_br_if, s4_exit);
        lget(g, ptr); lget(g, v_splat); simdMemOp(g, SIMD_v128_store, 2, 0);
        lget(g, ptr); i32Const(g, 16); op(g, OP_i32_add); lset(g, ptr);
        lget(g, rem); i32Const(g, lanes); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, s4_top);
        close(g, f); close(g, f);
    }

    let t_exit = open(g, f, OP_block);
    let t_top = open(g, f, OP_loop);
    lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, t_exit);
    let werr = writeElement(g, f, ptr, 0, val, id);
    if werr != Error.none { return werr; }
    lget(g, ptr); i32Const(g, step); op(g, OP_i32_add); lset(g, ptr);
    lget(g, rem); i32Const(g, 1); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, t_top);
    close(g, f); close(g, f);
    return Error.none;
}

fn splatScalarVal(g: Generator&, f: Fn&, val: Val, step: u32) -> u32 {
    if val.len != 1 { return 0xffffffff; }
    let t = tagOf(g, val.ty);
    if step == 4 && (t == wasmty::Tag.u32_ || t == wasmty::Tag.i32_ || t == wasmty::Tag.f32_) {
        let vl = local(g, f, VT_v128);
        lget(g, w(g, val, 0));
        if t == wasmty::Tag.f32_ { simdOp(g, SIMD_f32x4_splat); } else { simdOp(g, SIMD_i32x4_splat); }
        lset(g, vl);
        return vl;
    }
    if step == 8 && (t == wasmty::Tag.u64_ || t == wasmty::Tag.i64_ || t == wasmty::Tag.f64_) {
        let vl = local(g, f, VT_v128);
        lget(g, w(g, val, 0));
        if t == wasmty::Tag.f64_ { simdOp(g, SIMD_f64x2_splat); } else { simdOp(g, SIMD_i64x2_splat); }
        lset(g, vl);
        return vl;
    }
    return 0xffffffff;
}

recursive fn emitPushColumnFill(
    g: Generator&,
    f: Fn&,
    dst_ptr: u32,
    start_idx: u32,
    count_loc: u32,
    iter_b: u32,
    col_expr_id: u32,
    is_inv: bool,
    inv_val: Val,
    inv_vsplat: u32,
    is_affine: bool,
    aff_a: u32,
    aff_b: u32,
    step: u32,
    id: u32,
) -> Error {
    if is_inv {
        return emitConstSimdFill(g, f, dst_ptr, count_loc, inv_val, inv_vsplat, step, id);
    }
    if is_affine && step == 4 {
        emitAffineI32SimdFill(g, f, dst_ptr, start_idx, count_loc, aff_a, aff_b);
        return Error.none;
    }
    let ptr = local32(g, f);
    lget(g, dst_ptr); lset(g, ptr);
    let cur_i = local32(g, f);
    lget(g, start_idx); lset(g, cur_i);
    let rem = local32(g, f);
    lget(g, count_loc); lset(g, rem);
    if iter_b != 0 { bindPut(g, f, iter_b, valOf1(g, wasmty::u32_, cur_i)); }
    let t_exit = open(g, f, OP_block);
    let t_top = open(g, f, OP_loop);
    lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, t_exit);
    let ev, eerr = expr(g, f, col_expr_id);
    if eerr != Error.none { return eerr; }
    let werr = writeElement(g, f, ptr, 0, ev, id);
    if werr != Error.none { return werr; }
    lget(g, ptr); i32Const(g, step); op(g, OP_i32_add); lset(g, ptr);
    lget(g, cur_i); i32Const(g, 1); op(g, OP_i32_add); lset(g, cur_i);
    lget(g, rem); i32Const(g, 1); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, t_top);
    close(g, f); close(g, f);
    return Error.none;
}

struct FastPushPlan {
    matched: bool = false,
    is_push_front: bool = false,
    iter_b: u32 = 0,
    dest: Val = Val {},
    dtag: wasmty::Tag = wasmty::Tag.unit,
    elem_ty: Ty = 0,
    elem_step: u32 = 0,
    val_expr_id: u32 = 0,
    method_target: BindingRef = BindingRef { 0, 0 },
    is_rec_lit: bool = false,
    rec_field_count: i64 = 0,
    rec_exprs: u32[16] = [0; 16],
    rec_offs: u32[16] = [0; 16],
    rec_steps: u32[16] = [0; 16],
    rec_is_inv: bool[16] = [false; 16],
    rec_is_aff: bool[16] = [false; 16],
    rec_aff_a: u32[16] = [0; 16],
    rec_aff_b: u32[16] = [0; 16],
    scalar_is_inv: bool = false,
    scalar_is_aff: bool = false,
    scalar_aff_a: u32 = 0,
    scalar_aff_b: u32 = 0,
}

fn analyzeFastPushRangeLoop(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: Vals,
    carry_in_place: const bool[64]&,
) -> FastPushPlan {
    var plan = FastPushPlan {};
    let m .= g.units[f.unit - 1];
    let pat = m.pattern(info.pattern);
    if pat.tag == core::PatternTag.bind {
        plan.iter_b = pat.a;
    } else if pat.tag != core::PatternTag.wildcard {
        return plan;
    }
    let carries = m.loopCarries(loop_id);
    if carries.len != 1 || !carry_in_place[0] { return plan; }
    let carry = carries[0];
    if carry.backedge == 0 { return plan; }
    plan.dest = g.s.vals[iteration.start];
    plan.dtag = tagOf(g, plan.dest.ty);
    if plan.dtag != wasmty::Tag.array && plan.dtag != wasmty::Tag.packed && plan.dtag != wasmty::Tag.seq {
        return plan;
    }
    if findDirectArray(f, carry.incoming) >= 0 || findDirectArrayBySlot(f, w(g, plan.dest, 0)) >= 0 {
        return plan;
    }

    let body_node = m.singleLoopStatement(info.body);
    if body_node == 0 { return plan; }
    let step = m.collectionStep(body_node, carry.iteration, carry.backedge);
    if step.operation == 0 || step.predicate != 0 { return plan; }
    let push_id = step.operation;
    let bn = m.node(push_id);
    var recv_b: u32 = 0;
    if bn.tag == core::Tag.storage {
        let op_kind, ok = ops::opFromCode(bn.c);
        if ok != squid_error::Error.none || (op_kind != ops::Op.push && !(op_kind == ops::Op.push_front && plan.dtag == wasmty::Tag.seq)) {
            return plan;
        }
        plan.is_push_front = op_kind == ops::Op.push_front;
        let ch = m.children(push_id);
        if ch.len != 2 { return plan; }
        recv_b = localRef(m, ch[0]);
        plan.val_expr_id = ch[1];
    } else if bn.tag == core::Tag.apply {
        if m.node(bn.a).tag != core::Tag.project { return plan; }
        let proj = m.node(bn.a);
        recv_b = localRef(m, proj.a);
        if recv_b == 0 { return plan; }
        let identity, has_id = g.receiverIdentity(plan.dest.ty);
        if !has_id { return plan; }
        let target, has_target = g.dispatchTarget(m, identity, m.projection(proj.b).field, types::Operator.none);
        if !has_target || !g.hasUnit(target.unit) { return plan; }
        let tm .= g.units[target.unit - 1];
        let tbody .= tm.body(target.binding);
        if !tbody { return plan; }
        if forwardsStorageOp(tm, tbody, ops::Op.push, 2) {
            plan.is_push_front = false;
        } else if plan.dtag == wasmty::Tag.seq && forwardsStorageOp(tm, tbody, ops::Op.push_front, 2) {
            plan.is_push_front = true;
        } else {
            return plan;
        }
        plan.method_target = target;
        plan.val_expr_id = bn.b;
    } else if bn.tag == core::Tag.associated && bn.op == core::Op.none && bn.b != 0 {
        recv_b = localRef(m, bn.a);
        if recv_b == 0 { return plan; }
        let identity, has_id = g.receiverIdentity(plan.dest.ty);
        if !has_id { return plan; }
        let target, has_target = g.dispatchTarget(m, identity, bn.c, types::Operator.none);
        if !has_target || !g.hasUnit(target.unit) { return plan; }
        let tm .= g.units[target.unit - 1];
        let tbody .= tm.body(target.binding);
        if !tbody { return plan; }
        if forwardsStorageOp(tm, tbody, ops::Op.push, 2) {
            plan.is_push_front = false;
        } else if plan.dtag == wasmty::Tag.seq && forwardsStorageOp(tm, tbody, ops::Op.push_front, 2) {
            plan.is_push_front = true;
        } else {
            return plan;
        }
        plan.method_target = target;
        plan.val_expr_id = bn.b;
    } else if bn.tag == core::Tag.call {
        let cinfo = m.call(push_id);
        if cinfo.arguments.len != 2 { return plan; }
        let target = g.resolve(m, cinfo.target);
        if !g.hasUnit(target.unit) { return plan; }
        let tm .= g.units[target.unit - 1];
        let tbody .= tm.body(target.binding);
        if !tbody { return plan; }
        if forwardsStorageOp(tm, tbody, ops::Op.push, 2) {
            plan.is_push_front = false;
        } else if plan.dtag == wasmty::Tag.seq && forwardsStorageOp(tm, tbody, ops::Op.push_front, 2) {
            plan.is_push_front = true;
        } else {
            return plan;
        }
        recv_b = localRef(m, cinfo.arguments[0]);
        plan.val_expr_id = cinfo.arguments[1];
        plan.method_target = target;
    } else {
        return plan;
    }
    if recv_b != carry.iteration || plan.val_expr_id == 0 { return plan; }

    let ety, eerr = elementOf(g, f, plan.dest.ty, loop_id);
    if eerr != Error.none { g.dropFailure(); return plan; }
    plan.elem_ty = ety;
    if holdsContainer(g, ety, 0) { return plan; }
    let st, sterr = stride(g, f, ety, loop_id);
    if sterr != Error.none || st == 0 || st > 65536 {
        g.dropFailure();
        return plan;
    }
    plan.elem_step = st;

    let etag = tagOf(g, ety);
    if isScalarTag(etag) {
        var uses_it = false;
        var budget: i64 = 128;
        if !isPureNonTrappingPushExpr(g, f, m, plan.val_expr_id, plan.iter_b, uses_it, budget) {
            return plan;
        }
        plan.scalar_is_inv = !uses_it;
        if uses_it && (etag == wasmty::Tag.u32_ || etag == wasmty::Tag.i32_) {
            let aok, aa, ab = matchAffineI32OfIter(g, f.env, m, plan.val_expr_id, plan.iter_b, 0);
            if aok {
                plan.scalar_is_aff = true;
                plan.scalar_aff_a = aa;
                plan.scalar_aff_b = ab;
            }
        }
        plan.matched = true;
        return plan;
    }
    if etag != wasmty::Tag.record && etag != wasmty::Tag.tuple {
        return plan;
    }
    let vn = m.node(plan.val_expr_id);
    let shape = g.types.node(ety);
    let nf = shape.b as i64;
    if nf <= 0 || nf > 16 { return plan; }
    let ch = m.children(plan.val_expr_id);
    if ch.len != nf { return plan; }
    let is_rec = etag == wasmty::Tag.record;
    if is_rec {
        if vn.tag != core::Tag.record { return plan; }
        let source = m.types.node(m.typeOf(plan.val_expr_id));
        if source.tag != types::Tag.record { return plan; }
        let dests = m.recordDestinations(plan.val_expr_id);
        for ci in 0..nf {
            let fld = m.types.recordField(source, dests[ci]);
            let fname, has_fn = g.types.fieldNameOf(m, fld.name, true);
            if !has_fn { return plan; }
            let pos = g.types.findField(ety, fname);
            if pos < 0 || pos >= nf || plan.rec_exprs[pos] != 0 { return plan; }
            plan.rec_exprs[pos] = ch[ci];
        }
    } else {
        if vn.tag != core::Tag.product { return plan; }
        for ci in 0..nf { plan.rec_exprs[ci] = ch[ci]; }
    }
    for fi in 0..nf {
        let fty = if is_rec { g.types.recordField(ety, fi).ty } else { g.types.words[shape.a + fi] };
        let ftag = tagOf(g, fty);
        if !isScalarTag(ftag) { return plan; }
        let fstep, fserr = stride(g, f, fty, loop_id);
        if fserr != Error.none || fstep == 0 { g.dropFailure(); return plan; }
        var foff: u32 = 0;
        var foerr = Error.none;
        if is_rec {
            let fo1, fe1 = fieldOffset(g, f, ety, fi, loop_id);
            foff = fo1;
            foerr = fe1;
        } else {
            let fo2, fe2 = itemOffset(g, f, ety, fi, loop_id);
            foff = fo2;
            foerr = fe2;
        }
        if foerr != Error.none { g.dropFailure(); return plan; }
        var uses_it = false;
        var budget: i64 = 128;
        if !isPureNonTrappingPushExpr(g, f, m, plan.rec_exprs[fi], plan.iter_b, uses_it, budget) {
            return plan;
        }
        plan.rec_offs[fi] = foff;
        plan.rec_steps[fi] = fstep;
        plan.rec_is_inv[fi] = !uses_it;
        if uses_it && (ftag == wasmty::Tag.u32_ || ftag == wasmty::Tag.i32_) {
            let aok, aa, ab = matchAffineI32OfIter(g, f.env, m, plan.rec_exprs[fi], plan.iter_b, 0);
            if aok {
                plan.rec_is_aff[fi] = true;
                plan.rec_aff_a[fi] = aa;
                plan.rec_aff_b[fi] = ab;
            }
        }
    }
    plan.rec_field_count = nf;
    plan.is_rec_lit = true;
    plan.matched = true;
    return plan;
}

recursive fn emitFastPushAosRecLoop(
    g: Generator&,
    f: Fn&,
    plan: const FastPushPlan&,
    dst_ptr: u32,
    start_idx: u32,
    count_loc: u32,
    inv_vals: Vals,
    loop_id: u32,
) -> Error {
    let ptr = local32(g, f);
    lget(g, dst_ptr); lset(g, ptr);
    let cur_i = local32(g, f);
    lget(g, start_idx); lset(g, cur_i);
    let rem = local32(g, f);
    lget(g, count_loc); lset(g, rem);
    if plan.iter_b != 0 { bindPut(g, f, plan.iter_b, valOf1(g, wasmty::u32_, cur_i)); }
    let r_exit = open(g, f, OP_block);
    let r_top = open(g, f, OP_loop);
    lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, r_exit);
    for fi in 0..plan.rec_field_count {
        let fv = if plan.rec_is_inv[fi] {
            g.s.vals[inv_vals.start + fi]
        } else {
            let ev, eerr = expr(g, f, plan.rec_exprs[fi]);
            if eerr != Error.none { return eerr; }
            ev
        };
        let werr = writeElement(g, f, ptr, plan.rec_offs[fi], fv, loop_id);
        if werr != Error.none { return werr; }
    }
    lget(g, ptr); i32Const(g, plan.elem_step); op(g, OP_i32_add); lset(g, ptr);
    lget(g, cur_i); i32Const(g, 1); op(g, OP_i32_add); lset(g, cur_i);
    lget(g, rem); i32Const(g, 1); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, r_top);
    close(g, f); close(g, f);
    return Error.none;
}

recursive fn emitFastPushFlatBackend(
    g: Generator&,
    f: Fn&,
    plan: const FastPushPlan&,
    loop_id: u32,
    index: u32,
    end_local: u32,
) -> Error {
    let rt = g.runtime_();
    let dest = plan.dest;
    lget(g, index); lget(g, end_local); op(g, OP_i32_lt_u);
    let run_if = open(g, f, OP_if_);
    let count = local32(g, f);
    lget(g, end_local); lget(g, index); op(g, OP_i32_sub); lset(g, count);
    let entry = ensureCheckedGrow(g, f, dest);
    let cap = local32(g, f);
    lget(g, entry); loadI32(g, rt::entry_capacity);
    if knownMutable(g, f, dest) || findWorkerM(g, f, w(g, dest, 0), w(g, dest, 1)) >= 0 ||
        findDirectArrayBySlot(f, w(g, dest, 0)) >= 0 {
        lset(g, cap);
    } else {
        ltee(g, cap);
        i32Const(g, rt::mutable_flag); op(g, OP_i32_and); op(g, OP_i32_eqz); trap(g, f);
    }
    let old_len = local32(g, f);
    let new_len = local32(g, f);
    lget(g, entry); loadI32(g, rt::entry_length); ltee(g, old_len);
    lget(g, count); op(g, OP_i32_add); ltee(g, new_len);
    lget(g, old_len); op(g, OP_i32_lt_u);
    let max_count = if rt::capacity_mask / plan.elem_step < rt::max_elements { rt::capacity_mask / plan.elem_step } else { rt::max_elements };
    lget(g, new_len); i32Const(g, max_count); op(g, OP_i32_gt_u); op(g, OP_i32_or); trap(g, f);
    let need_bytes = emitScaledBytes(g, f, new_len, plan.elem_step);
    let cap_bytes = local32(g, f);
    lget(g, cap); i32Const(g, rt::capacity_mask); op(g, OP_i32_and); lset(g, cap_bytes);
    lget(g, need_bytes); lget(g, cap_bytes); op(g, OP_i32_gt_u);
    let grow_if = open(g, f, OP_if_);
    growArray(g, f, dest, entry, old_len, new_len, need_bytes, cap, plan.elem_step);
    popCheckedArraysAt(f, grow_if);
    close(g, f);

    let arr_base = local32(g, f);
    lget(g, entry); loadI32(g, rt::entry_base); lset(g, arr_base);
    let dst_ptr = emitOffsetAddress(g, f, arr_base, old_len, plan.elem_step);

    if !plan.is_rec_lit {
        var inv_val = neverVal();
        var inv_vsplat: u32 = 0xffffffff;
        if plan.scalar_is_inv {
            let iv, ierr = expr(g, f, plan.val_expr_id);
            if ierr != Error.none { return ierr; }
            inv_val = iv;
            inv_vsplat = splatScalarVal(g, f, iv, plan.elem_step);
        }
        let ferr = emitPushColumnFill(g, f, dst_ptr, index, count, plan.iter_b, plan.val_expr_id, plan.scalar_is_inv, inv_val, inv_vsplat, plan.scalar_is_aff, plan.scalar_aff_a, plan.scalar_aff_b, plan.elem_step, loop_id);
        if ferr != Error.none { return ferr; }
    } else {
        let inv_vals = g.reserveVals(plan.rec_field_count);
        for fi in 0..plan.rec_field_count {
            if plan.rec_is_inv[fi] {
                let fv, ferr = expr(g, f, plan.rec_exprs[fi]);
                if ferr != Error.none { return ferr; }
                g.s.vals[inv_vals.start + fi] = fv;
            }
        }
        let aerr = emitFastPushAosRecLoop(g, f, plan, dst_ptr, index, count, inv_vals, loop_id);
        if aerr != Error.none { return aerr; }
    }

    lget(g, entry); lget(g, new_len); storeI32(g, rt::entry_length);
    lget(g, end_local); lset(g, index);
    popCheckedArraysAt(f, run_if);
    close(g, f);
    invalidateCheckedOwner(g, f, dest);
    return Error.none;
}

recursive fn emitFastPushSoaBackend(
    g: Generator&,
    f: Fn&,
    plan: const FastPushPlan&,
    pplan: const PackedPlan&,
    loop_id: u32,
    index: u32,
    end_local: u32,
) -> Error {
    let rt = g.runtime_();
    let dest = plan.dest;
    lget(g, index); lget(g, end_local); op(g, OP_i32_lt_u);
    let run_if = open(g, f, OP_if_);
    let count = local32(g, f);
    lget(g, end_local); lget(g, index); op(g, OP_i32_sub); lset(g, count);
    let h_entry, h_base, old_len = emitCheckPackedHeaderMutable(g, f, dest);
    let new_len = local32(g, f);
    lget(g, old_len); lget(g, count); op(g, OP_i32_add); ltee(g, new_len);
    lget(g, old_len); op(g, OP_i32_lt_u); trap(g, f);
    let cur_cap = local32(g, f);
    lget(g, new_len);
    lget(g, h_base); loadI32(g, PACKED_SOA_HDR_CAP); ltee(g, cur_cap);
    op(g, OP_i32_gt_u);
    let need_grow = open(g, f, OP_if_);
    emitPackedSoaSyncSubLens(g, f, pplan, h_base, old_len);
    let new_cap = local32(g, f);
    lget(g, cur_cap); i32Const(g, 1); op(g, OP_i32_shl);
    i32Const(g, 16);
    lget(g, cur_cap); i32Const(g, 8); op(g, OP_i32_ge_u);
    op(g, OP_select);
    ltee(g, new_cap);
    lget(g, new_len); op(g, OP_i32_lt_u);
    let fix_cap = open(g, f, OP_if_);
    lget(g, new_len); lset(g, new_cap);
    close(g, f);
    for s in 0..pplan.stream_count {
        let sub_slot, sub_gen = emitLoadPackedSubHandle(g, f, pplan, h_base, s);
        lget(g, sub_slot); lget(g, sub_gen); lget(g, new_cap); i32Const(g, pplan.stream_stride[s]);
        callf(g, rt.reserve);
    }
    emitPackedSoaRefreshCache(g, f, pplan, h_base, new_cap);
    popCheckedArraysAt(f, need_grow);
    close(g, f);

    for fi in 0..pplan.soa_field_count {
        let s = pplan.soa_field_stream[fi];
        if s < 0 { continue; }
        let fstep = pplan.stream_stride[s];
        let col_base = local32(g, f);
        lget(g, h_base); loadI32(g, packedSoaColBaseOff(pplan, s)); lset(g, col_base);
        let dst_ptr = emitOffsetAddress(g, f, col_base, old_len, fstep);
        var inv_val = neverVal();
        var inv_vsplat: u32 = 0xffffffff;
        if plan.rec_is_inv[fi] {
            let fv, ferr = expr(g, f, plan.rec_exprs[fi]);
            if ferr != Error.none { return ferr; }
            inv_val = fv;
            inv_vsplat = splatScalarVal(g, f, fv, fstep);
        }
        let cerr = emitPushColumnFill(g, f, dst_ptr, index, count, plan.iter_b, plan.rec_exprs[fi], plan.rec_is_inv[fi], inv_val, inv_vsplat, plan.rec_is_aff[fi], plan.rec_aff_a[fi], plan.rec_aff_b[fi], fstep, loop_id);
        if cerr != Error.none { return cerr; }
    }

    lget(g, h_entry); lget(g, new_len); storeI32(g, rt::entry_length);
    lget(g, end_local); lset(g, index);
    popCheckedArraysAt(f, run_if);
    close(g, f);
    invalidateCheckedOwner(g, f, dest);
    return Error.none;
}

recursive fn emitFastPushSeqBackend(
    g: Generator&,
    f: Fn&,
    plan: const FastPushPlan&,
    splan: const SeqPlan&,
    loop_id: u32,
    index: u32,
    end_local: u32,
) -> Error {
    let wr_fn, werr = ensureSeqWritable(g);
    if werr != Error.none { return werr; }
    let flush_fn, flerr = ensureSeqFlushFocus(g, splan);
    if flerr != Error.none { return flerr; }
    let push_leaf_fn, plerr = ensureSeqTreePushLeaf(g);
    if plerr != Error.none { return plerr; }
    let concat_fn, cerr = ensureSeqTreeConcat(g, splan);
    if cerr != Error.none { return cerr; }

    let dest = plan.dest;
    let lcap = splan.leaf_cap;
    lget(g, index); lget(g, end_local); op(g, OP_i32_lt_u);
    let has_iters = open(g, f, OP_if_);
    let count = local32(g, f);
    lget(g, end_local); lget(g, index); op(g, OP_i32_sub); lset(g, count);
    lget(g, count); i32Const(g, lcap); op(g, OP_i32_ge_u);
    let big_enough = open(g, f, OP_if_);

    let entry = local32(g, f);
    let hdr = local32(g, f);
    let epoch = local32(g, f);
    lget(g, w(g, dest, 0)); lget(g, w(g, dest, 1)); callf(g, wr_fn);
    lset(g, epoch); lset(g, hdr); lset(g, entry);

    lget(g, hdr); loadI32(g, SEQ_HDR_REV); op(g, OP_i32_eqz);
    let not_rev = open(g, f, OP_if_);

    // A pure affine append or prepend to an empty sequence has the same representation
    // as Seq.ramp. Reads, snapshots and later edits use the normal leaf code.
    if plan.elem_ty == wasmty::u32_ && plan.scalar_is_aff {
        lget(g, hdr); loadI32(g, SEQ_HDR_LEN); op(g, OP_i32_eqz);
        let empty = open(g, f, OP_if_);
        let first = local32(g, f);
        if plan.is_push_front {
            lget(g, end_local); i32Const(g, 1); op(g, OP_i32_sub);
        } else {
            lget(g, index);
        }
        i32Const(g, plan.scalar_aff_a); op(g, OP_i32_mul);
        i32Const(g, plan.scalar_aff_b); op(g, OP_i32_add); lset(g, first);
        let step = constLocal(g, f, if plan.is_push_front { 0 - plan.scalar_aff_a } else { plan.scalar_aff_a });
        let leaf = emitSeqRampLeaf(g, f, first, step, count);
        // A sequence emptied by pops can still have an allocated focus.
        lget(g, hdr); i32Const(g, SEQ_HDR_FOCUS); op(g, OP_i32_add);
        i32Const(g, 0); i32Const(g, SEQ_HDR_BYTES - SEQ_HDR_FOCUS); memoryFillOp(g);
        lget(g, hdr); lget(g, leaf); storeI32(g, SEQ_HDR_ROOT);
        lget(g, hdr); lget(g, count); storeI32(g, SEQ_HDR_LEN);
        lget(g, entry); lget(g, count); storeI32(g, rt::entry_length);
        lget(g, end_local); lset(g, index);
        br(g, f, OP_br, big_enough);
        close(g, f);
    }

    let chunks = local32(g, f);
    lget(g, count); i32Const(g, lcap); op(g, wasm::OP_i32_div_u); lset(g, chunks);
    let fast_n = local32(g, f);
    lget(g, chunks); i32Const(g, lcap); op(g, wasm::OP_i32_mul); lset(g, fast_n);
    let old_len = local32(g, f);
    let new_len = local32(g, f);
    lget(g, hdr); loadI32(g, SEQ_HDR_LEN); ltee(g, old_len);
    lget(g, fast_n); op(g, OP_i32_add); ltee(g, new_len);
    lget(g, old_len); op(g, OP_i32_lt_u); trap(g, f);

    lget(g, hdr); loadI32(g, SEQ_HDR_FOCUS);
    let has_foc = open(g, f, OP_if_);
    lget(g, hdr); lget(g, epoch); callf(g, flush_fn);
    popCheckedArraysAt(f, has_foc);
    close(g, f);
    lget(g, hdr); i32Const(g, 0); storeI32(g, SEQ_HDR_FAST_APPEND_EP);
    lget(g, hdr); i32Const(g, 0); storeI32(g, SEQ_HDR_FAST_PREPEND_EP);

    var sc_inv_val = neverVal();
    var sc_inv_vsplat: u32 = 0xffffffff;
    var rec_inv_vals = Vals {};
    var rec_inv_vsplats = Words {};
    if !plan.is_rec_lit {
        if plan.scalar_is_inv {
            let iv, ierr = expr(g, f, plan.val_expr_id);
            if ierr != Error.none { return ierr; }
            sc_inv_val = iv;
            sc_inv_vsplat = splatScalarVal(g, f, iv, plan.elem_step);
        }
    } else {
        rec_inv_vals = g.reserveVals(plan.rec_field_count);
        rec_inv_vsplats = Words { g.s.words.len as u32, plan.rec_field_count as u32 };
        for fi in 0..plan.rec_field_count { g.s.words.push(0xffffffff); }
        for fi in 0..plan.rec_field_count {
            if plan.rec_is_inv[fi] {
                let fv, ferr = expr(g, f, plan.rec_exprs[fi]);
                if ferr != Error.none { return ferr; }
                g.s.vals[rec_inv_vals.start + fi] = fv;
                g.s.words[rec_inv_vsplats.start + fi] = splatScalarVal(g, f, fv, plan.rec_steps[fi]);
            }
        }
    }

    let root = local32(g, f);
    lget(g, hdr); loadI32(g, SEQ_HDR_ROOT); lset(g, root);
    let cur_i = local32(g, f);
    lget(g, index); lset(g, cur_i);
    let c_rem = local32(g, f);
    lget(g, chunks); lset(g, c_rem);
    let lcap_loc = constLocal(g, f, lcap);
    let leaf = local32(g, f);
    let fast_r = local32(g, f);
    let leaf_bytes = if splan.leaf_kind == SEQ_KIND_PACKED_SOA { splan.soa_leaf_bytes } else { splan.flat_leaf_bytes };

    let ch_exit = open(g, f, OP_block);
    let ch_top = open(g, f, OP_loop);
    lget(g, c_rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, ch_exit);

    i32Const(g, leaf_bytes); callf(g, g.s.seq_alloc_fn); lset(g, leaf);
    lget(g, leaf); i32Const(g, splan.leaf_kind); storeI32(g, SEQ_LEAF_META);
    lget(g, leaf); lget(g, epoch); storeI32(g, SEQ_LEAF_EPOCH);
    lget(g, leaf); i32Const(g, lcap); storeI32(g, SEQ_LEAF_LEN);
    if splan.leaf_kind == SEQ_KIND_FLAT {
        lget(g, leaf); i32Const(g, 0); storeI32(g, SEQ_FOC_CAP);
        let ldata = local32(g, f);
        lget(g, leaf); i32Const(g, SEQ_LEAF_DATA); op(g, OP_i32_add); lset(g, ldata);
        if plan.is_push_front {
            if plan.scalar_is_inv {
                let ferr = emitConstSimdFill(g, f, ldata, lcap_loc, sc_inv_val, sc_inv_vsplat, plan.elem_step, loop_id);
                if ferr != Error.none { return ferr; }
            } else if plan.scalar_is_aff && plan.elem_step == 4 {
                // Reverse chunk order: slot k holds a * (cur_i + lcap - 1 - k) + b = (-a) * (-(cur_i + lcap - 1) + k) + b.
                let rev_start = local32(g, f);
                i32Const(g, 0);
                lget(g, cur_i); i32Const(g, lcap - 1); op(g, OP_i32_add);
                op(g, OP_i32_sub);
                lset(g, rev_start);
                emitAffineI32SimdFill(g, f, ldata, rev_start, lcap_loc, 0 - plan.scalar_aff_a, plan.scalar_aff_b);
            } else {
                let ptr = local32(g, f);
                lget(g, ldata); lset(g, ptr);
                let rev_i = local32(g, f);
                lget(g, cur_i); i32Const(g, lcap - 1); op(g, OP_i32_add); lset(g, rev_i);
                let rem = local32(g, f);
                i32Const(g, lcap); lset(g, rem);
                if plan.iter_b != 0 { bindPut(g, f, plan.iter_b, valOf1(g, wasmty::u32_, rev_i)); }
                let rt_exit = open(g, f, OP_block);
                let rt_top = open(g, f, OP_loop);
                lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, rt_exit);
                let ev, eerr = expr(g, f, plan.val_expr_id);
                if eerr != Error.none { return eerr; }
                let werr = writeElement(g, f, ptr, 0, ev, loop_id);
                if werr != Error.none { return werr; }
                lget(g, ptr); i32Const(g, plan.elem_step); op(g, OP_i32_add); lset(g, ptr);
                lget(g, rev_i); i32Const(g, 1); op(g, OP_i32_sub); lset(g, rev_i);
                lget(g, rem); i32Const(g, 1); op(g, OP_i32_sub); lset(g, rem);
                br(g, f, OP_br, rt_top);
                close(g, f); close(g, f);
            }
        } else if !plan.is_rec_lit {
            let ferr = emitPushColumnFill(g, f, ldata, cur_i, lcap_loc, plan.iter_b, plan.val_expr_id, plan.scalar_is_inv, sc_inv_val, sc_inv_vsplat, plan.scalar_is_aff, plan.scalar_aff_a, plan.scalar_aff_b, plan.elem_step, loop_id);
            if ferr != Error.none { return ferr; }
        } else {
            let aerr = emitFastPushAosRecLoop(g, f, plan, ldata, cur_i, lcap_loc, rec_inv_vals, loop_id);
            if aerr != Error.none { return aerr; }
        }
    } else {
        for fi in 0..splan.packed.soa_field_count {
            let s = splan.packed.soa_field_stream[fi];
            if s < 0 { continue; }
            let fstep = splan.packed.stream_stride[s];
            let col_ptr = local32(g, f);
            lget(g, leaf); i32Const(g, splan.soa_col_off[s]); op(g, OP_i32_add); lset(g, col_ptr);
            let iv = if plan.rec_is_inv[fi] { g.s.vals[rec_inv_vals.start + fi] } else { neverVal() };
            let vs = if plan.rec_is_inv[fi] { g.s.words[rec_inv_vsplats.start + fi] } else { 0xffffffff };
            let ferr = emitPushColumnFill(g, f, col_ptr, cur_i, lcap_loc, plan.iter_b, plan.rec_exprs[fi], plan.rec_is_inv[fi], iv, vs, plan.rec_is_aff[fi], plan.rec_aff_a[fi], plan.rec_aff_b[fi], fstep, loop_id);
            if ferr != Error.none { return ferr; }
        }
    }

    lget(g, root); op(g, OP_i32_eqz);
    let r_empty = open(g, f, OP_if_);
    lget(g, leaf); lset(g, root);
    popCheckedArraysAt(f, r_empty);
    op(g, OP_else_);
    if plan.is_push_front {
        lget(g, leaf); lget(g, root); lget(g, epoch); callf(g, concat_fn); lset(g, root);
    } else {
        lget(g, root); lget(g, leaf); lget(g, epoch); callf(g, push_leaf_fn); ltee(g, fast_r);
        let did_fast = open(g, f, OP_if_);
        lget(g, fast_r); lset(g, root);
        popCheckedArraysAt(f, did_fast);
        op(g, OP_else_);
        lget(g, root); lget(g, leaf); lget(g, epoch); callf(g, concat_fn); lset(g, root);
        close(g, f);
    }
    close(g, f);

    lget(g, cur_i); i32Const(g, lcap); op(g, OP_i32_add); lset(g, cur_i);
    lget(g, c_rem); i32Const(g, 1); op(g, OP_i32_sub); lset(g, c_rem);
    br(g, f, OP_br, ch_top);
    close(g, f); close(g, f);

    lget(g, hdr); lget(g, root); storeI32(g, SEQ_HDR_ROOT);
    lget(g, hdr); lget(g, new_len); storeI32(g, SEQ_HDR_LEN);
    lget(g, entry); lget(g, new_len); storeI32(g, rt::entry_length);
    lget(g, cur_i); lset(g, index);

    popCheckedArraysAt(f, not_rev);
    close(g, f);
    popCheckedArraysAt(f, big_enough);
    close(g, f);
    popCheckedArraysAt(f, has_iters);
    close(g, f);
    invalidateCheckedOwner(g, f, dest);
    return Error.none;
}

recursive fn tryEmitFastPushRangeLoop(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: Vals,
    carry_in_place: const bool[64]&,
    index: u32,
    end_local: u32,
) -> Error {
    if mayFork(g, f) || info.kind != core::LoopKind.range || info.pattern == 0 || info.body == 0 {
        return Error.none;
    }
    let plan = analyzeFastPushRangeLoop(g, f, loop_id, info, iteration, carry_in_place);
    if !plan.matched { return Error.none; }

    var pplan = PackedPlan {};
    var splan = SeqPlan {};
    if plan.dtag == wasmty::Tag.packed {
        let pp, perr = computePackedPlan(g, f, plan.elem_ty, loop_id);
        if perr != Error.none { g.dropFailure(); return Error.none; }
        if pp.mode != PACKED_FLAT && pp.mode != PACKED_SOA { return Error.none; }
        if pp.mode == PACKED_SOA && !plan.is_rec_lit { return Error.none; }
        pplan = pp;
    } else if plan.dtag == wasmty::Tag.seq {
        let sp, sperr = computeSeqPlan(g, f, plan.elem_ty, loop_id);
        if sperr != Error.none { g.dropFailure(); return Error.none; }
        if sp.leaf_kind != SEQ_KIND_FLAT && sp.leaf_kind != SEQ_KIND_PACKED_SOA { return Error.none; }
        if sp.leaf_kind == SEQ_KIND_PACKED_SOA && !plan.is_rec_lit { return Error.none; }
        if plan.is_push_front && (sp.leaf_kind != SEQ_KIND_FLAT || plan.is_rec_lit) { return Error.none; }
        splan = sp;
    }

    {
        let m .= g.units[f.unit - 1];
        if !plan.is_rec_lit && plan.scalar_is_aff {
            markUnpatchableExprConstants(m, plan.val_expr_id, 0);
        } else if plan.is_rec_lit {
            for fi in 0..plan.rec_field_count {
                if plan.rec_is_aff[fi] { markUnpatchableExprConstants(m, plan.rec_exprs[fi], 0); }
            }
        }
    }
    if plan.method_target.unit != 0 { g.recordInlined(plan.method_target.unit, plan.method_target.binding); }

    if plan.dtag == wasmty::Tag.array || (plan.dtag == wasmty::Tag.packed && pplan.mode == PACKED_FLAT) {
        return emitFastPushFlatBackend(g, f, plan, loop_id, index, end_local);
    }
    if plan.dtag == wasmty::Tag.packed && pplan.mode == PACKED_SOA {
        return emitFastPushSoaBackend(g, f, plan, pplan, loop_id, index, end_local);
    }
    if plan.dtag == wasmty::Tag.seq {
        return emitFastPushSeqBackend(g, f, plan, splan, loop_id, index, end_local);
    }
    return Error.none;
}

// Algebraic strength reduction of canonical Euclidean U32 remainder loops into
// division-free branchless `i32.ctz` Stein's binary GCD.
fn tryEmitEuclideanGcdLoop(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: Vals,
    outgoing_start: i64,
    carry_in_place: const bool[64]&,
    done: bool&,
) -> Error {
    if done || mayFork(g, f) || info.kind != core::LoopKind.forever || info.body == 0 {
        return Error.none;
    }
    var a_ci: i64 = -1;
    var b_ci: i64 = -1;
    var zero_node: u32 = 0;
    var not_target = BindingRef { binding: 0 };
    var matched = false;
    {
        let m .= g.units[f.unit - 1];
        let carries = m.loopCarries(loop_id);
        if carries.len < 2 || carries.len > 64 { return Error.none; }
        var cis: i64[2] = [-1, -1];
        var cnt: i64 = 0;
        for carry, ci in carries {
            if carry_in_place[ci] { continue; }
            if cnt >= 2 || carry.backedge == 0 { return Error.none; }
            let iv = g.s.vals[iteration.start + ci];
            if iv.len != 1 || tagOf(g, iv.ty) != wasmty::Tag.u32_ { return Error.none; }
            cis[cnt] = ci;
            cnt += 1;
        }
        if cnt != 2 { return Error.none; }
        let bn = m.node(info.body);
        if bn.tag != core::Tag.suite && bn.tag != core::Tag.block_ { return Error.none; }
        let ch = m.children(info.body);
        if ch.len != 3 && ch.len != 4 { return Error.none; }

        let s0 = m.node(ch[0]);
        if s0.tag != core::Tag.if_stmt || s0.c != 0 || m.branchMerges(ch[0]).len != 0 { return Error.none; }
        let br_id = unwrapSingleBody(m, s0.b);
        if br_id == 0 { return Error.none; }
        let brn = m.node(br_id);
        if brn.tag != core::Tag.break_ || brn.op == core::Op.continue_ || brn.a != loop_id {
            return Error.none;
        }
        let bvals = m.breakValues(br_id);
        if bvals.len != carries.len { return Error.none; }
        for carry, ci in carries {
            if localRef(m, bvals[ci]) != carry.iteration { return Error.none; }
        }

        // Unwrap optional `not (...)` or `Bool.not (...)` around `b != 0`.
        var cmp_id = s0.a;
        var want_op = core::Op.equal;
        let c0 = m.node(cmp_id);
        if isScalarOrAssocOp(c0) && c0.op == core::Op.not_ && c0.b == 0 {
            cmp_id = c0.a;
            want_op = core::Op.not_equal;
        } else if c0.tag == core::Tag.call || (c0.tag == core::Tag.apply && m.node(c0.a).tag == core::Tag.reference) {
            var nt = BindingRef { binding: 0 };
            var arg_id: u32 = 0;
            if c0.tag == core::Tag.call {
                let ci = m.call(cmp_id);
                if ci.arguments.len == 1 {
                    nt = g.resolve(m, ci.target);
                    arg_id = ci.arguments[0];
                }
            } else {
                nt = g.resolve(m, m.reference(c0.a));
                arg_id = c0.b;
            }
            if arg_id != 0 && g.hasUnit(nt.unit) {
                let tm .= g.units[nt.unit - 1];
                let body .= tm.body(nt.binding);
                if body && body.is_function && !body.runtime && tm.bodyParameters(body).len == 1 {
                    let root = unwrapSingleBody(tm, body.root);
                    if root != 0 {
                        var rn = tm.node(root);
                        if rn.tag == core::Tag.return_ && rn.a != 0 {
                            rn = tm.node(unwrapSingleBody(tm, rn.a));
                        }
                        if rn.tag == core::Tag.if_value && localRef(tm, rn.a) == tm.bodyParameters(body)[0].binding {
                            let tb_id = unwrapSingleBody(tm, rn.b);
                            let eb_id = unwrapSingleBody(tm, rn.c);
                            if tb_id != 0 && eb_id != 0 &&
                                tm.node(tb_id).tag == core::Tag.constant && tm.node(tb_id).a == 0 &&
                                tm.node(eb_id).tag == core::Tag.constant && tm.node(eb_id).a == 1 {
                                cmp_id = arg_id;
                                want_op = core::Op.not_equal;
                                not_target = nt;
                            }
                        }
                    }
                }
            }
        }

        let cn = m.node(cmp_id);
        if !isScalarOrAssocOp(cn) || cn.op != want_op || cn.b == 0 { return Error.none; }
        var b_ref: u32 = 0;
        if m.node(cn.b).tag == core::Tag.constant && m.node(cn.b).a == 0 {
            b_ref = localRef(m, cn.a);
            zero_node = cn.b;
        } else if m.node(cn.a).tag == core::Tag.constant && m.node(cn.a).a == 0 {
            b_ref = localRef(m, cn.b);
            zero_node = cn.a;
        } else {
            return Error.none;
        }
        if b_ref == carries[cis[0]].iteration {
            b_ci = cis[0]; a_ci = cis[1];
        } else if b_ref == carries[cis[1]].iteration {
            b_ci = cis[1]; a_ci = cis[0];
        } else {
            return Error.none;
        }
        let a_iter = carries[a_ci].iteration;
        let b_iter = carries[b_ci].iteration;
        let a_back = carries[a_ci].backedge;
        let b_back = carries[b_ci].backedge;
        let _, acell = withCellType(g, f, a_iter);
        let _, bcell = withCellType(g, f, b_iter);
        if acell || bcell { return Error.none; }

        if ch.len == 4 {
            let s1 = m.node(ch[1]);
            let s2 = m.node(ch[2]);
            let s3 = m.node(ch[3]);
            if s1.tag != core::Tag.bind || s1.c >= 2 ||
                s2.tag != core::Tag.bind || s3.tag != core::Tag.bind {
                return Error.none;
            }
            if s2.c >= 2 {
                let _, c2 = withCellType(g, f, s2.c - 2);
                if c2 { return Error.none; }
            }
            if s3.c >= 2 {
                let _, c3 = withCellType(g, f, s3.c - 2);
                if c3 { return Error.none; }
            }
            let rn = m.node(s1.b);
            if !isScalarOrAssocOp(rn) || rn.op != core::Op.rem ||
                localRef(m, rn.a) != a_iter || localRef(m, rn.b) != b_iter {
                return Error.none;
            }
            matched = (s2.a == a_back && localRef(m, s2.b) == b_iter && s3.a == b_back && localRef(m, s3.b) == s1.a) ||
                (s3.a == a_back && localRef(m, s3.b) == b_iter && s2.a == b_back && localRef(m, s2.b) == s1.a);
        } else {
            let s1 = m.node(ch[1]);
            let s2 = m.node(ch[2]);
            if s1.tag != core::Tag.bind || s2.tag != core::Tag.bind { return Error.none; }
            if s1.c >= 2 {
                let _, c1 = withCellType(g, f, s1.c - 2);
                if c1 { return Error.none; }
            }
            if s2.c >= 2 {
                let _, c2 = withCellType(g, f, s2.c - 2);
                if c2 { return Error.none; }
            }
            var rem_expr: u32 = 0;
            if s1.a == a_back && localRef(m, s1.b) == b_iter && s2.a == b_back {
                rem_expr = s2.b;
            } else if s2.a == a_back && localRef(m, s2.b) == b_iter && s1.a == b_back {
                rem_expr = s1.b;
            } else {
                return Error.none;
            }
            let rn = m.node(rem_expr);
            matched = isScalarOrAssocOp(rn) && rn.op == core::Op.rem &&
                localRef(m, rn.a) == a_iter && localRef(m, rn.b) == b_iter;
        }
    }
    if !matched { return Error.none; }

    reloc::unpatchableOperand(g.units[f.unit - 1].unit, zero_node);
    if not_target.binding != 0 { g.recordInlined(not_target.unit, not_target.binding); }

    let loc_a = w(g, g.s.vals[iteration.start + a_ci], 0);
    let loc_b = w(g, g.s.vals[iteration.start + b_ci], 0);
    let out_a = w(g, g.s.vals[outgoing_start + a_ci], 0);
    let out_b = w(g, g.s.vals[outgoing_start + b_ci], 0);

    // If a == 0 || b == 0: out_a = a | b; else: branchless i32.ctz Stein's binary GCD.
    lget(g, loc_a); op(g, OP_i32_eqz);
    lget(g, loc_b); op(g, OP_i32_eqz);
    op(g, OP_i32_or);
    let z_if = open(g, f, OP_if_);
    lget(g, loc_a); lget(g, loc_b); op(g, OP_i32_or); lset(g, out_a);
    popCheckedArraysAt(f, z_if);
    op(g, OP_else_);
    var tmps: u32[5] = [0; 5];
    for k in 0..5 { tmps[k] = local32(g, f); }
    let cur_a = tmps[0];
    let cur_b = tmps[1];
    let shift = tmps[2];
    let diff = tmps[3];
    let lt = tmps[4];

    lget(g, loc_a); op(g, wasm::OP_i32_ctz); lset(g, cur_a);
    lget(g, loc_b); op(g, wasm::OP_i32_ctz); lset(g, cur_b);
    lget(g, cur_a); lget(g, cur_b); lget(g, cur_a); lget(g, cur_b); op(g, OP_i32_lt_u); op(g, OP_select); lset(g, shift);
    lget(g, loc_a); lget(g, cur_a); op(g, OP_i32_shr_u); lset(g, cur_a);
    lget(g, loc_b); lget(g, cur_b); op(g, OP_i32_shr_u); lset(g, cur_b);

    let g_exit = open(g, f, OP_block);
    let g_top = open(g, f, OP_loop);
    lget(g, cur_a); lget(g, cur_b); op(g, OP_i32_lt_u); lset(g, lt);
    lget(g, cur_b); lget(g, cur_a); op(g, OP_i32_sub);
    lget(g, cur_a); lget(g, cur_b); op(g, OP_i32_sub);
    lget(g, lt); op(g, OP_select);
    ltee(g, diff);
    lget(g, cur_a); lget(g, cur_b); lget(g, lt); op(g, OP_select); lset(g, cur_a);
    op(g, OP_i32_eqz);
    br(g, f, OP_br_if, g_exit);
    lget(g, diff); lget(g, diff); op(g, wasm::OP_i32_ctz); op(g, OP_i32_shr_u); lset(g, cur_b);
    br(g, f, OP_br, g_top);
    close(g, f);
    close(g, f);

    lget(g, cur_a); lget(g, shift); op(g, OP_i32_shl); lset(g, out_a);
    close(g, f);
    i32Const(g, 0);
    lset(g, out_b);
    done = true;
    return Error.none;
}

// ============================================================================
// Batch 6: 16-wide U8 auto-vectorization
//   - U8CaseLut: constant-result U8 `case` (direct or 1-arg pure helper) ->
//     1 or 2 `i8x16.swizzle` ops (span <= 32, optional high-bit sentinel).
//   - tryEmitU8ElementwiseForLoop: 16-wide `dst[d + i] := u8_expr` with `self`,
//     up to 4 `#[U8]`/`&[U8]` sources, bitwise/arith/shift/min/max/U8CaseLut.
//   - tryEmitU8PopcntAndLoop: 16-wide `acc := acc + (u8_expr).count_ones[.to_u64]`.
//   - tryEmitU8CaseAndAdjacentLoop: 16-wide case-mapped `min`/`max` and
//     adjacent-pair comparison count (`if [f] s[i] <cmp> [f] s[i - 1]: c += 1`).
// ============================================================================

struct U8CaseLut {
    ok: bool = false,
    input_id: u32 = 0,
    min_key: u8 = 0,
    two_tables: bool = false,
    hash_mode: bool = false,
    hash_shift: u8 = 0,
    has_sentinel: bool = false,
    default_val: u8 = 0,
    max_val: u8 = 0,
    distinct_keys: u16 = 0,
    has_unique_min: bool = false,
    global_min_val: u8 = 0,
    min_val_key: u8 = 0,
    has_unique_max: bool = false,
    global_max_val: u8 = 0,
    max_val_key: u8 = 0,
    packed_ok: bool = false,
    packed_avgr: bool = false,
    packed_shift: u8 = 0,
    packed_tbl: u8[16] = [0; 16],
    lo: u8[16] = [0; 16],
    hi: u8[16] = [0; 16],
    key_tbl: u8[16] = [0; 16],
    keys_mask: u64[4] = [0; 4],
    inlined_unit: u32 = 0,
    inlined_binding: u32 = 0,
    fold_unit: u32 = 0,
    fold_consts: u32[64] = [0; 64],
    fold_consts_len: i64 = 0,
}

fn byteTriggersU8Guard(b: u8, op: core::Op, k: u8) -> bool {
    match op {
        less => { return b < k; },
        less_equal => { return b <= k; },
        greater => { return b > k; },
        greater_equal => { return b >= k; },
        equal => { return b == k; },
        not_equal => { return b != k; },
        _ => { return true; },
    }
}

fn lutKeysSafeForGuard(lut: const U8CaseLut&, g_op: core::Op, g_const: u8) -> bool {
    if !lut.ok { return false; }
    for k in 0..256 {
        if ((lut.keys_mask[k >> 6] >> ((k & 63) as u64)) & 1) != 0 {
            if byteTriggersU8Guard(k as u8, g_op, g_const) { return false; }
        }
    }
    return true;
}

fn u8CaseLutEqual(a: const U8CaseLut&, b: const U8CaseLut&) -> bool {
    if !a.ok || !b.ok { return false; }
    if a.min_key != b.min_key || a.two_tables != b.two_tables ||
        a.hash_mode != b.hash_mode || a.hash_shift != b.hash_shift ||
        a.has_sentinel != b.has_sentinel || a.default_val != b.default_val {
        return false;
    }
    for k in 0..16 {
        if a.lo[k] != b.lo[k] || a.hi[k] != b.hi[k] || a.key_tbl[k] != b.key_tbl[k] { return false; }
    }
    return true;
}

fn emitV128ConstBytes(g: Generator&, bytes: const u8[16]&) {
    simdOp(g, SIMD_v128_const);
    for k in 0..16 {
        op(g, bytes[k]);
    }
}

fn emitV128ConstByteSplat(g: Generator&, v: u8) {
    simdOp(g, SIMD_v128_const);
    for _ in 0..16 {
        op(g, v);
    }
}

fn recordU8CaseLutFold(g: Generator&, lut: const U8CaseLut&) {
    if lut.inlined_unit != 0 && lut.inlined_binding != 0 {
        g.recordInlined(lut.inlined_unit, lut.inlined_binding);
    }
    if lut.fold_unit != 0 {
        for k in 0..lut.fold_consts_len {
            reloc::unpatchableOperand(lut.fold_unit, lut.fold_consts[k]);
        }
    }
}

struct U8CaseLutLocals {
    lo_tbl: u32 = 0,
    hi_tbl: u32 = 0,
    key_tbl: u32 = 0,
    min_v: u32 = 0,
    min16_v: u32 = 0,
    mask0f_v: u32 = 0,
    idx_v: u32 = 0,
    def_v: u32 = 0,
    mask7f_v: u32 = 0,
}

fn initU8CaseLutLocals(g: Generator&, f: Fn&, lut: const U8CaseLut&, need_strip: bool) -> U8CaseLutLocals {
    var locs = U8CaseLutLocals {};
    locs.lo_tbl = local(g, f, VT_v128);
    emitV128ConstBytes(g, lut.lo);
    lset(g, locs.lo_tbl);
    if lut.hash_mode {
        locs.key_tbl = local(g, f, VT_v128);
        emitV128ConstBytes(g, lut.key_tbl);
        lset(g, locs.key_tbl);
        locs.idx_v = local(g, f, VT_v128);
        if lut.hash_shift < 4 {
            locs.mask0f_v = local(g, f, VT_v128);
            emitV128ConstByteSplat(g, 0x0f);
            lset(g, locs.mask0f_v);
        }
    } else {
        if lut.min_key != 0 {
            locs.min_v = local(g, f, VT_v128);
            emitV128ConstByteSplat(g, lut.min_key);
            lset(g, locs.min_v);
        }
        if lut.two_tables {
            locs.hi_tbl = local(g, f, VT_v128);
            emitV128ConstBytes(g, lut.hi);
            lset(g, locs.hi_tbl);
            locs.min16_v = local(g, f, VT_v128);
            emitV128ConstByteSplat(g, (lut.min_key + 16) as u8);
            lset(g, locs.min16_v);
        }
    }
    if !lut.has_sentinel && lut.default_val != 0 {
        locs.def_v = local(g, f, VT_v128);
        emitV128ConstByteSplat(g, lut.default_val);
        lset(g, locs.def_v);
    }
    if lut.has_sentinel && need_strip {
        locs.mask7f_v = local(g, f, VT_v128);
        emitV128ConstByteSplat(g, 0x7f);
        lset(g, locs.mask7f_v);
    }
    return locs;
}

// Emits mapped 16xU8 vector onto stack from `x_vloc`.
fn emitU8CaseLut(g: Generator&, lut: const U8CaseLut&, locs: const U8CaseLutLocals&, x_vloc: u32, strip_sentinel: bool) {
    if lut.hash_mode {
        lget(g, x_vloc);
        if lut.hash_shift != 0 {
            i32Const(g, lut.hash_shift as u32);
            // For shifts 1..=3 followed by `& 0x0f`, i16x8.shr_u is bit-exact in the low 4 bits
            // of every lane (leaked bits from the upper byte stay in bits >= 5) and saves a mask on x86.
            simdOp(g, if lut.hash_shift <= 3 { SIMD_i16x8_shr_u } else { SIMD_i8x16_shr_u });
        }
        if lut.hash_shift < 4 {
            lget(g, locs.mask0f_v);
            simdOp(g, SIMD_v128_and);
        }
        lset(g, locs.idx_v);

        lget(g, locs.lo_tbl);
        lget(g, locs.idx_v);
        simdOp(g, SIMD_i8x16_swizzle);
        if lut.has_sentinel || lut.default_val == 0 {
            lget(g, locs.key_tbl);
            lget(g, locs.idx_v);
            simdOp(g, SIMD_i8x16_swizzle);
            lget(g, x_vloc);
            simdOp(g, SIMD_i8x16_eq);
            simdOp(g, SIMD_v128_and);
            if lut.has_sentinel && strip_sentinel {
                lget(g, locs.mask7f_v);
                simdOp(g, SIMD_v128_and);
            }
        } else {
            lget(g, locs.def_v);
            lget(g, locs.key_tbl);
            lget(g, locs.idx_v);
            simdOp(g, SIMD_i8x16_swizzle);
            lget(g, x_vloc);
            simdOp(g, SIMD_i8x16_eq);
            simdOp(g, SIMD_v128_bitselect);
        }
        return;
    }
    lget(g, locs.lo_tbl);
    lget(g, x_vloc);
    if lut.min_key != 0 {
        lget(g, locs.min_v);
        simdOp(g, SIMD_i8x16_sub);
    }
    simdOp(g, SIMD_i8x16_swizzle);
    if lut.two_tables {
        lget(g, locs.hi_tbl);
        lget(g, x_vloc);
        lget(g, locs.min16_v);
        simdOp(g, SIMD_i8x16_sub);
        simdOp(g, SIMD_i8x16_swizzle);
        simdOp(g, SIMD_v128_or);
    }
    if !lut.has_sentinel && lut.default_val != 0 {
        lget(g, locs.def_v);
        simdOp(g, SIMD_v128_xor);
    }
    if lut.has_sentinel && strip_sentinel {
        lget(g, locs.mask7f_v);
        simdOp(g, SIMD_v128_and);
    }
}

fn unwrapU8Widening(g: const Generator&, m: const Module&, env: const Env&, id_in: u32) -> u32 {
    var id = id_in;
    for _ in 0..4 {
        if id == 0 { return 0; }
        let n = m.node(id);
        if isScalarOrAssocOp(n) && n.op == core::Op.numeric_convert && n.a != 0 {
            let ity, iok = lowerInEnv(g, m, m.typeOf(n.a), env);
            if iok && tagOf(g, ity) == wasmty::Tag.u8_ {
                id = n.a;
                continue;
            }
        }
        if n.tag == core::Tag.call {
            let ci = m.call(id);
            if ci.arguments.len == 1 {
                let nt = followAliasTarget(g, g.resolve(m, ci.target));
                if g.hasUnit(nt.unit) {
                    let tm .= g.units[nt.unit - 1];
                    let alias, found = primitiveAlias(tm, nt.binding);
                    if found && tm.primitive(alias).op == core::Op.numeric_convert {
                        let ity, iok = lowerInEnv(g, m, m.typeOf(ci.arguments[0]), env);
                        if iok && tagOf(g, ity) == wasmty::Tag.u8_ {
                            id = ci.arguments[0];
                            continue;
                        }
                    }
                }
            }
        }
        break;
    }
    return id;
}

fn matchU8CaseLut(g: const Generator&, m: const Module&, env: const Env&, raw_expr_id: u32, force_sentinel: bool = false, allow_u64: bool = false) -> U8CaseLut {
    var lut = U8CaseLut {};
    let expr_id = unwrapU8Widening(g, m, env, raw_expr_id);
    if expr_id == 0 { return lut; }
    let rty, rok = lowerInEnv(g, m, m.typeOf(expr_id), env);
    if !rok { return lut; }
    let rtag = tagOf(g, rty);
    if rtag != wasmty::Tag.u8_ && rtag != wasmty::Tag.u32_ && !(allow_u64 && rtag == wasmty::Tag.u64_) { return lut; }

    var match_unit: u32 = 0;
    var match_id: u32 = 0;
    var input_id: u32 = 0;
    var inlined_unit: u32 = 0;
    var inlined_binding: u32 = 0;

    let en = m.node(expr_id);
    if en.tag == core::Tag.match_ {
        let inputs = m.matchInputs(expr_id);
        if inputs.len != 1 { return lut; }
        let ity, iok = lowerInEnv(g, m, m.typeOf(inputs[0]), env);
        if !iok || tagOf(g, ity) != wasmty::Tag.u8_ { return lut; }
        match_unit = m.unit;
        match_id = expr_id;
        input_id = inputs[0];
    } else if en.tag == core::Tag.call || en.tag == core::Tag.apply {
        var nt = BindingRef { unit: 0, binding: 0 };
        var arg_id: u32 = 0;
        if en.tag == core::Tag.call {
            let ci = m.call(expr_id);
            if ci.arguments.len != 1 { return lut; }
            nt = followAliasTarget(g, g.resolve(m, ci.target));
            arg_id = ci.arguments[0];
        } else {
            if m.node(en.a).tag != core::Tag.reference { return lut; }
            nt = followAliasTarget(g, g.resolve(m, m.reference(en.a)));
            arg_id = en.b;
        }
        if arg_id == 0 || !g.hasUnit(nt.unit) { return lut; }
        let ity, iok = lowerInEnv(g, m, m.typeOf(arg_id), env);
        if !iok || tagOf(g, ity) != wasmty::Tag.u8_ { return lut; }
        let tm .= g.units[nt.unit - 1];
        let body .= tm.body(nt.binding);
        if !body || !body.is_function || body.runtime || tm.bodyParameters(body).len != 1 { return lut; }
        var root = unwrapSingleBody(tm, body.root);
        if root == 0 { return lut; }
        if tm.node(root).tag == core::Tag.return_ && tm.node(root).a != 0 {
            root = unwrapSingleBody(tm, tm.node(root).a);
        }
        if root == 0 || tm.node(root).tag != core::Tag.match_ { return lut; }
        let minps = tm.matchInputs(root);
        if minps.len != 1 || localRef(tm, minps[0]) != tm.bodyParameters(body)[0].binding { return lut; }
        match_unit = nt.unit;
        match_id = root;
        input_id = arg_id;
        inlined_unit = nt.unit;
        inlined_binding = nt.binding;
    } else {
        return lut;
    }

    let mm .= g.units[match_unit - 1];
    let arms = mm.matchArms(match_id);
    if arms.len < 2 || arms.len > 64 { return lut; }

    var sw_min: i64 = 256;
    var sw_max: i64 = -1;
    var sw_wild: i64 = -1;
    for arm, ai in arms {
        if arm.guard_ != 0 { return lut; }
        let rows = mm.armRows(arm);
        for row in rows {
            let pats = mm.rowPatterns(row);
            if pats.len != 1 { return lut; }
            let pat = mm.pattern(pats[0]);
            if pat.tag == core::PatternTag.wildcard || pat.tag == core::PatternTag.bind {
                if rows.len != 1 || sw_wild >= 0 || ai != arms.len - 1 { return lut; }
                sw_wild = ai;
            } else if pat.tag == core::PatternTag.constant && pat.c == 0 {
                if pat.a > 255 { return lut; }
                let v = pat.a as i64;
                if v < sw_min { sw_min = v; }
                if v > sw_max { sw_max = v; }
            } else if pat.tag == core::PatternTag.constant && pat.c == 1 {
                if pat.a > pat.b || pat.b > 255 { return lut; }
                let vlo = pat.a as i64;
                let vhi = pat.b as i64;
                if vlo < sw_min { sw_min = vlo; }
                if vhi > sw_max { sw_max = vhi; }
            } else {
                return lut;
            }
        }
    }
    if sw_min > sw_max { return lut; }
    let span = sw_max - sw_min + 1;

    var arm_is_const: bool[64] = [false; 64];
    var arm_val: u8[64] = [0; 64];
    var arm_node: u32[64] = [0; 64];
    var max_explicit_val: u8 = 0;
    for arm, ai in arms {
        let be = unwrapSingleBody(mm, arm.body);
        if be != 0 && mm.node(be).tag == core::Tag.constant && mm.node(be).b == 0 && mm.node(be).a <= 255 {
            arm_is_const[ai] = true;
            arm_val[ai] = mm.node(be).a as u8;
            arm_node[ai] = be;
            if ai != sw_wild && arm_val[ai] > max_explicit_val { max_explicit_val = arm_val[ai]; }
        } else {
            if ai != sw_wild { return lut; }
        }
    }

    var key_arm: i64[256] = [-1; 256];
    var distinct_keys: i64 = 0;
    for arm, ai in arms {
        if ai == sw_wild { continue; }
        for row in mm.armRows(arm) {
            let pat = mm.pattern(mm.rowPatterns(row)[0]);
            if pat.tag == core::PatternTag.constant && pat.c == 0 {
                let k = pat.a as i64;
                if key_arm[k] < 0 {
                    key_arm[k] = ai;
                    distinct_keys += 1;
                    lut.keys_mask[k >> 6] |= (1 as u64) << ((k & 63) as u64);
                }
            } else if pat.tag == core::PatternTag.constant && pat.c == 1 {
                var v = pat.a as i64;
                let vhi = pat.b as i64;
                while v <= vhi {
                    if key_arm[v] < 0 {
                        key_arm[v] = ai;
                        distinct_keys += 1;
                        lut.keys_mask[v >> 6] |= (1 as u64) << ((v & 63) as u64);
                    }
                    v += 1;
                }
            }
        }
    }
    if distinct_keys == 0 { return lut; }

    var use_hash = false;
    var h_shift: u8 = 0;
    if span > 32 {
        if distinct_keys > 16 { return lut; }
        let shifts: u8[8] = [0, 4, 5, 6, 7, 1, 2, 3];
        for cand_s in shifts {
            var used: bool[16] = [false; 16];
            var ok_s = true;
            for k in 0..256 {
                if key_arm[k] < 0 { continue; }
                let slot = (k >> (cand_s as i64)) & 15;
                if used[slot] { ok_s = false; break; }
                used[slot] = true;
            }
            if ok_s {
                use_hash = true;
                h_shift = cand_s;
                break;
            }
        }
        if !use_hash { return lut; }
    }

    let want_sentinel = (sw_wild < 0 || !arm_is_const[sw_wild]) || (force_sentinel && max_explicit_val <= 127);
    if want_sentinel && max_explicit_val > 127 { return lut; }

    if use_hash {
        lut.hash_mode = true;
        lut.hash_shift = h_shift;
        lut.has_sentinel = want_sentinel;
        if !want_sentinel { lut.default_val = arm_val[sw_wild]; }
        for slot in 0..16 {
            lut.key_tbl[slot] = if slot != 0 { 0 as u8 } else { ((1 as u32) << (h_shift as u32)) as u8 };
            lut.lo[slot] = 0;
        }
        for k in 0..256 {
            let ta = key_arm[k];
            if ta < 0 { continue; }
            let slot = (k >> (h_shift as i64)) & 15;
            lut.key_tbl[slot] = k as u8;
            lut.lo[slot] = if want_sentinel { (arm_val[ta] | 0x80) as u8 } else { arm_val[ta] };
        }
    } else if !want_sentinel {
        lut.has_sentinel = false;
        lut.default_val = arm_val[sw_wild];
        for k in 0..span {
            let ta = key_arm[sw_min + k];
            let entry: u8 = if ta >= 0 { (arm_val[ta] ^ lut.default_val) as u8 } else { 0 };
            if k < 16 { lut.lo[k] = entry; } else { lut.hi[k - 16] = entry; }
        }
    } else {
        lut.has_sentinel = true;
        for k in 0..span {
            let ta = key_arm[sw_min + k];
            let entry: u8 = if ta >= 0 { (arm_val[ta] | 0x80) as u8 } else { 0 };
            if k < 16 { lut.lo[k] = entry; } else { lut.hi[k - 16] = entry; }
        }
    }

    lut.max_val = max_explicit_val;
    lut.distinct_keys = distinct_keys as u16;
    // Detect unique global-minimum / global-maximum absorbing keys when every byte maps to a constant.
    var all_const = true;
    var gmin: i64 = 256;
    var gmin_cnt: i64 = 0;
    var gmin_key: u8 = 0;
    var gmax: i64 = -1;
    var gmax_cnt: i64 = 0;
    var gmax_key: u8 = 0;
    for b in 0..256 {
        let ta = key_arm[b];
        var bv: i64 = -1;
        if ta >= 0 {
            bv = arm_val[ta] as i64;
        } else if sw_wild >= 0 && arm_is_const[sw_wild] {
            bv = arm_val[sw_wild] as i64;
        } else {
            all_const = false;
            break;
        }
        if bv < gmin { gmin = bv; gmin_cnt = 1; gmin_key = b as u8; }
        else if bv == gmin { gmin_cnt += 1; }
        if bv > gmax { gmax = bv; gmax_cnt = 1; gmax_key = b as u8; }
        else if bv == gmax { gmax_cnt += 1; }
    }
    if all_const {
        if gmin_cnt == 1 {
            lut.has_unique_min = true;
            lut.global_min_val = gmin as u8;
            lut.min_val_key = gmin_key;
        }
        if gmax_cnt == 1 {
            lut.has_unique_max = true;
            lut.global_max_val = gmax as u8;
            lut.max_val_key = gmax_key;
        }
    }
    // Single-swizzle self-verifying packed sentinel LUT for span in 17..128 with distinct explicit values:
    //   d = (c - min_key) as u8; slot = d >> s; entry = 0x80 | (val << s) | (d & ((1 << s) - 1)).
    // Any out-of-range byte has d >= (16 << s) -> (d >> s) >= 16 -> swizzle returns 0 (bit 7 = 0).
    // Any colliding in-range non-key differs in low `s` bits -> caught by `((entry ^ d) & low_mask) != 0`.
    if span > 16 && span <= 128 && distinct_keys <= 16 && max_explicit_val <= 63 {
        var val_used: bool[64] = [false; 64];
        var vals_distinct = true;
        for k in 0..256 {
            let ta = key_arm[k];
            if ta < 0 { continue; }
            let v = arm_val[ta] as i64;
            if val_used[v] { vals_distinct = false; break; }
            val_used[v] = true;
        }
        if vals_distinct {
            // Prefer single-op `i8x16.avgr_u(d, 0) = (d + 1) >> 1` when span <= 31 (saves 1 x86 op/16B vs i8x16.shr_u).
            if span <= 31 && max_explicit_val <= 63 {
                var slot_used: bool[16] = [false; 16];
                var ok_a = true;
                for k in 0..256 {
                    if key_arm[k] < 0 { continue; }
                    let slot = (k - sw_min + 1) >> 1;
                    if slot < 0 || slot >= 16 || slot_used[slot] { ok_a = false; break; }
                    slot_used[slot] = true;
                }
                if ok_a {
                    lut.packed_ok = true;
                    lut.packed_avgr = true;
                    lut.packed_shift = 1;
                    for slot in 0..16 { lut.packed_tbl[slot] = 0; }
                    for k in 0..256 {
                        let ta = key_arm[k];
                        if ta < 0 { continue; }
                        let d = k - sw_min;
                        let slot = (d + 1) >> 1;
                        lut.packed_tbl[slot] = (0x80 | ((arm_val[ta] as i64) << 1) | (d & 1)) as u8;
                    }
                }
            }
            if !lut.packed_ok {
                for s in 1..4 {
                    let max_span: i64 = 16 << s;
                    let max_v: u8 = (127 >> s) as u8;
                    if span > max_span || max_explicit_val > max_v { continue; }
                    var slot_used: bool[16] = [false; 16];
                    var ok_p = true;
                    for k in 0..256 {
                        if key_arm[k] < 0 { continue; }
                        let slot = (k - sw_min) >> s;
                        if slot < 0 || slot >= 16 || slot_used[slot] { ok_p = false; break; }
                        slot_used[slot] = true;
                    }
                    if ok_p {
                        lut.packed_ok = true;
                        lut.packed_avgr = false;
                        lut.packed_shift = s as u8;
                        let lmask: i64 = (1 << s) - 1;
                        for slot in 0..16 { lut.packed_tbl[slot] = 0; }
                        for k in 0..256 {
                            let ta = key_arm[k];
                            if ta < 0 { continue; }
                            let d = k - sw_min;
                            let slot = d >> s;
                            lut.packed_tbl[slot] = (0x80 | ((arm_val[ta] as i64) << s) | (d & lmask)) as u8;
                        }
                        break;
                    }
                }
            }
        }
    }
    lut.fold_unit = match_unit;
    for ai in 0..arms.len {
        if arm_is_const[ai] && lut.fold_consts_len < 64 {
            lut.fold_consts[lut.fold_consts_len] = arm_node[ai];
            lut.fold_consts_len += 1;
        }
    }
    lut.input_id = input_id;
    lut.min_key = sw_min as u8;
    lut.two_tables = !use_hash && span > 16;
    lut.inlined_unit = inlined_unit;
    lut.inlined_binding = inlined_binding;
    lut.ok = true;
    return lut;
}

// Matches a 1-arg pure U8->U8/U32 `case` function target into a U8CaseLut.
fn matchU8CaseLutTarget(g: const Generator&, nt: BindingRef) -> U8CaseLut {
    var lut = U8CaseLut {};
    if !g.hasUnit(nt.unit) { return lut; }
    let tm .= g.units[nt.unit - 1];
    let body .= tm.body(nt.binding);
    if !body || !body.is_function || body.runtime || tm.bodyParameters(body).len != 1 { return lut; }
    let p0 = tm.bodyParameters(body)[0];
    let pty, pok = lowerInEnv(g, tm, p0.ty, Env {});
    if !pok || tagOf(g, pty) != wasmty::Tag.u8_ { return lut; }
    var root = unwrapSingleBody(tm, body.root);
    if root == 0 { return lut; }
    if tm.node(root).tag == core::Tag.return_ && tm.node(root).a != 0 {
        root = unwrapSingleBody(tm, tm.node(root).a);
    }
    if root == 0 || tm.node(root).tag != core::Tag.match_ { return lut; }
    let minps = tm.matchInputs(root);
    if minps.len != 1 || localRef(tm, minps[0]) != p0.binding { return lut; }
    let empty_env = Env {};
    lut = matchU8CaseLut(g, tm, empty_env, root);
    if lut.ok {
        lut.inlined_unit = nt.unit;
        lut.inlined_binding = nt.binding;
    }
    return lut;
}

// Matches a 2-arg named `min`/`max` target (returns 1=max, 2=min, 0=none).
fn matchMinMaxTarget(g: const Generator&, raw_nt: BindingRef) -> u8, BindingRef {
    var empty_t = BindingRef { unit: 0, binding: 0 };
    let nt = followAliasTarget(g, raw_nt);
    if !g.hasUnit(nt.unit) { return 0, empty_t; }
    let tm .= g.units[nt.unit - 1];
    let body .= tm.body(nt.binding);
    if !body || !body.is_function || body.runtime || tm.bodyParameters(body).len != 2 { return 0, empty_t; }
    let p0 = tm.bodyParameters(body)[0].binding;
    let p1 = tm.bodyParameters(body)[1].binding;
    var root = unwrapSingleBody(tm, body.root);
    if root == 0 { return 0, empty_t; }
    if tm.node(root).tag == core::Tag.return_ && tm.node(root).a != 0 {
        root = unwrapSingleBody(tm, tm.node(root).a);
    }
    if root == 0 { return 0, empty_t; }
    let rn = tm.node(root);
    if isScalarOrAssocOp(rn) {
        if rn.op == core::Op.max && ((localRef(tm, rn.a) == p0 && localRef(tm, rn.b) == p1) || (localRef(tm, rn.a) == p1 && localRef(tm, rn.b) == p0)) { return 1, nt; }
        if rn.op == core::Op.min && ((localRef(tm, rn.a) == p0 && localRef(tm, rn.b) == p1) || (localRef(tm, rn.a) == p1 && localRef(tm, rn.b) == p0)) { return 2, nt; }
        return 0, empty_t;
    }
    if rn.tag != core::Tag.if_value { return 0, empty_t; }
    let cn = tm.node(rn.a);
    if !isScalarOrAssocOp(cn) { return 0, empty_t; }
    let c0 = localRef(tm, cn.a);
    let c1 = localRef(tm, cn.b);
    let tb = localRef(tm, unwrapSingleBody(tm, rn.b));
    let eb = localRef(tm, unwrapSingleBody(tm, rn.c));
    if tb == p0 && eb == p1 {
        if (c0 == p0 && c1 == p1 && (cn.op == core::Op.less || cn.op == core::Op.less_equal)) ||
           (c0 == p1 && c1 == p0 && (cn.op == core::Op.greater || cn.op == core::Op.greater_equal)) { return 2, nt; }
        if (c0 == p0 && c1 == p1 && (cn.op == core::Op.greater || cn.op == core::Op.greater_equal)) ||
           (c0 == p1 && c1 == p0 && (cn.op == core::Op.less || cn.op == core::Op.less_equal)) { return 1, nt; }
    } else if tb == p1 && eb == p0 {
        if (c0 == p0 && c1 == p1 && (cn.op == core::Op.greater || cn.op == core::Op.greater_equal)) ||
           (c0 == p1 && c1 == p0 && (cn.op == core::Op.less || cn.op == core::Op.less_equal)) { return 2, nt; }
        if (c0 == p0 && c1 == p1 && (cn.op == core::Op.less || cn.op == core::Op.less_equal)) ||
           (c0 == p1 && c1 == p0 && (cn.op == core::Op.greater || cn.op == core::Op.greater_equal)) { return 1, nt; }
    }
    return 0, empty_t;
}

// Matches `min a b` / `max a b` (either scalar op or 2-arg call/apply to prelude min/max).
// Returns (kind: 0=none, 1=max, 2=min; arg0; arg1; inlined_target).
fn matchMinMax2(g: const Generator&, m: const Module&, id: u32) -> u8, u32, u32, BindingRef {
    var empty_t = BindingRef { unit: 0, binding: 0 };
    if id == 0 { return 0, 0, 0, empty_t; }
    let n = m.node(id);
    if isScalarOrAssocOp(n) {
        if n.op == core::Op.max { return 1, n.a, n.b, empty_t; }
        if n.op == core::Op.min { return 2, n.a, n.b, empty_t; }
        return 0, 0, 0, empty_t;
    }
    var nt = BindingRef { unit: 0, binding: 0 };
    var a0: u32 = 0;
    var a1: u32 = 0;
    if n.tag == core::Tag.call {
        let ci = m.call(id);
        if ci.arguments.len != 2 { return 0, 0, 0, empty_t; }
        nt = followAliasTarget(g, g.resolve(m, ci.target));
        a0 = ci.arguments[0];
        a1 = ci.arguments[1];
    } else if n.tag == core::Tag.apply {
        let inner = m.node(n.a);
        if inner.tag != core::Tag.apply { return 0, 0, 0, empty_t; }
        let fn_node = inner.a;
        if m.node(fn_node).tag != core::Tag.reference { return 0, 0, 0, empty_t; }
        nt = followAliasTarget(g, g.resolve(m, m.reference(fn_node)));
        a0 = inner.b;
        a1 = n.b;
    } else {
        return 0, 0, 0, empty_t;
    }
    if !g.hasUnit(nt.unit) { return 0, 0, 0, empty_t; }
    let tm .= g.units[nt.unit - 1];
    let body .= tm.body(nt.binding);
    if !body || !body.is_function || body.runtime || tm.bodyParameters(body).len != 2 { return 0, 0, 0, empty_t; }
    let p0 = tm.bodyParameters(body)[0].binding;
    let p1 = tm.bodyParameters(body)[1].binding;
    var root = unwrapSingleBody(tm, body.root);
    if root == 0 { return 0, 0, 0, empty_t; }
    if tm.node(root).tag == core::Tag.return_ && tm.node(root).a != 0 {
        root = unwrapSingleBody(tm, tm.node(root).a);
    }
    if root == 0 || tm.node(root).tag != core::Tag.if_value { return 0, 0, 0, empty_t; }
    let ifn = tm.node(root);
    let cn = tm.node(ifn.a);
    if !isScalarOrAssocOp(cn) { return 0, 0, 0, empty_t; }
    let c0 = localRef(tm, cn.a);
    let c1 = localRef(tm, cn.b);
    let tb = localRef(tm, unwrapSingleBody(tm, ifn.b));
    let eb = localRef(tm, unwrapSingleBody(tm, ifn.c));
    if tb == p0 && eb == p1 {
        if (c0 == p0 && c1 == p1 && (cn.op == core::Op.less || cn.op == core::Op.less_equal)) ||
           (c0 == p1 && c1 == p0 && (cn.op == core::Op.greater || cn.op == core::Op.greater_equal)) {
            return 2, a0, a1, nt;
        }
        if (c0 == p0 && c1 == p1 && (cn.op == core::Op.greater || cn.op == core::Op.greater_equal)) ||
           (c0 == p1 && c1 == p0 && (cn.op == core::Op.less || cn.op == core::Op.less_equal)) {
            return 1, a0, a1, nt;
        }
    } else if tb == p1 && eb == p0 {
        if (c0 == p0 && c1 == p1 && (cn.op == core::Op.greater || cn.op == core::Op.greater_equal)) ||
           (c0 == p1 && c1 == p0 && (cn.op == core::Op.less || cn.op == core::Op.less_equal)) {
            return 2, a0, a1, nt;
        }
        if (c0 == p0 && c1 == p1 && (cn.op == core::Op.less || cn.op == core::Op.less_equal)) ||
           (c0 == p1 && c1 == p0 && (cn.op == core::Op.greater || cn.op == core::Op.greater_equal)) {
            return 1, a0, a1, nt;
        }
    }
    return 0, 0, 0, empty_t;
}

// Matches `U8.count_ones x` or `@u32.popcnt (@u8.to_u32 x)` (peeling domain coercions).
fn matchU8PopcntExpr(g: const Generator&, m: const Module&, env: const Env&, id_in: u32) -> bool, u32, BindingRef {
    var empty_t = BindingRef { unit: 0, binding: 0 };
    var id = id_in;
    if id == 0 { return false, 0, empty_t; }
    // Peel outer int-domain coercion (`0..=32` -> `U32`) wrapping `@u32.popcnt` or `U8.count_ones`.
    while id != 0 && isScalarOrAssocOp(m.node(id)) && m.node(id).op == core::Op.numeric_convert && m.node(id).a != 0 {
        let ity, iok = lowerInEnv(g, m, m.typeOf(m.node(id).a), env);
        if !iok || tagOf(g, ity) == wasmty::Tag.u8_ { break; }
        id = m.node(id).a;
    }
    let n = m.node(id);
    if isScalarOrAssocOp(n) && n.op == core::Op.popcnt && n.a != 0 {
        let an = m.node(n.a);
        if isScalarOrAssocOp(an) && an.op == core::Op.numeric_convert && an.a != 0 {
            let ity, iok = lowerInEnv(g, m, m.typeOf(an.a), env);
            if iok && tagOf(g, ity) == wasmty::Tag.u8_ {
                return true, an.a, empty_t;
            }
        }
        return false, 0, empty_t;
    }
    var nt = BindingRef { unit: 0, binding: 0 };
    var arg_id: u32 = 0;
    if n.tag == core::Tag.call {
        let ci = m.call(id);
        if ci.arguments.len != 1 { return false, 0, empty_t; }
        nt = followAliasTarget(g, g.resolve(m, ci.target));
        arg_id = ci.arguments[0];
    } else if n.tag == core::Tag.apply {
        if m.node(n.a).tag != core::Tag.reference { return false, 0, empty_t; }
        nt = followAliasTarget(g, g.resolve(m, m.reference(n.a)));
        arg_id = n.b;
    } else if n.tag == core::Tag.project {
        let proj = m.projection(n.b);
        if m.projectionVariants(n.b).len != 0 {
            return false, 0, empty_t;
        }
        let rty, rok = lowerInEnv(g, m, m.typeOf(n.a), env);
        if !rok || tagOf(g, rty) != wasmty::Tag.u8_ { return false, 0, empty_t; }
        let identity, has_ident = g.receiverIdentity(rty);
        if !has_ident { return false, 0, empty_t; }
        let target, has_target = g.dispatchTarget(m, identity, proj.field, types::Operator.none);
        if !has_target { return false, 0, empty_t; }
        nt = followAliasTarget(g, target);
        arg_id = n.a;
    } else {
        return false, 0, empty_t;
    }
    if arg_id == 0 || !g.hasUnit(nt.unit) { return false, 0, empty_t; }
    let ity, iok = lowerInEnv(g, m, m.typeOf(arg_id), env);
    if !iok || tagOf(g, ity) != wasmty::Tag.u8_ { return false, 0, empty_t; }
    let tm .= g.units[nt.unit - 1];
    let body .= tm.body(nt.binding);
    if !body || !body.is_function || body.runtime || tm.bodyParameters(body).len != 1 { return false, 0, empty_t; }
    let p0 = tm.bodyParameters(body)[0].binding;
    var root = unwrapSingleBody(tm, body.root);
    if root == 0 { return false, 0, empty_t; }
    if tm.node(root).tag == core::Tag.return_ && tm.node(root).a != 0 {
        root = unwrapSingleBody(tm, tm.node(root).a);
    }
    if root == 0 { return false, 0, empty_t; }
    // Peel outer domain coercion (`0..=32` -> `U32`) inside `U8.count_ones`.
    while root != 0 && isScalarOrAssocOp(tm.node(root)) && tm.node(root).op == core::Op.numeric_convert && tm.node(root).a != 0 {
        root = tm.node(root).a;
    }
    let rn = tm.node(root);
    if isScalarOrAssocOp(rn) && rn.op == core::Op.popcnt && rn.a != 0 {
        let an = tm.node(rn.a);
        if isScalarOrAssocOp(an) && an.op == core::Op.numeric_convert && localRef(tm, an.a) == p0 {
            return true, arg_id, nt;
        }
    }
    return false, 0, empty_t;
}

// Resolves a `#[U8]` or `&[U8]` value to (base_loc, len_loc, need_nonzero, mem_idx, ok) without emitting traps for views.
fn loadU8BufPtrLen(g: Generator&, f: Fn&, val: Val) -> u32, u32, bool, u32, bool {
    return loadScalarBufPtrLen(g, f, val, wasmty::Tag.u8_, 1);
}

fn isValidU8BufVal(g: const Generator&, f: const Fn&, val: Val) -> bool {
    let tg = tagOf(g, val.ty);
    if tg == wasmty::Tag.array {
        if tagOf(g, g.types.node(val.ty).a) != wasmty::Tag.u8_ { return false; }
        let ada = findDirectArrayBySlot(f, w(g, val, 0));
        return !(ada >= 0 && isDirectNonAos(f.direct_arrays[ada]));
    }
    if tg == wasmty::Tag.view {
        let vm = viewMemKind(g, f, val);
        return (vm == 0 || vm == 1) && tagOf(g, g.types.node(val.ty).a) == wasmty::Tag.u8_;
    }
    return false;
}

struct U8VecPlan {
    iter_b: u32 = 0,
    self_b: u32 = 0,
    // Up to 4 source (buf_binding, offset_expr_id) pairs; slot 0 is dst if self_b != 0.
    src_bs: u32[4] = [0; 4],
    src_vals: Val[4] = [neverVal(); 4],
    src_offs: u32[4] = [0; 4],
    src_ptrs: u32[4] = [0; 4],
    src_mems: u32[4] = [0; 4],
    src_len: i64 = 0,
    // Up to 4 invariant U8 expressions (splatted before the loop).
    inv_ids: u32[4] = [0; 4],
    inv_vlocs: u32[4] = [0; 4],
    inv_len: i64 = 0,
    // Optional single U8CaseLut inside the expression.
    has_lut: bool = false,
    lut_node: u32 = 0,
    lut: U8CaseLut = U8CaseLut {},
    lut_locs: U8CaseLutLocals = U8CaseLutLocals {},
    // Optional leading pure U8 alias bindings (`let x = ...`).
    alias_bs: u32[4] = [0; 4],
    alias_exprs: u32[4] = [0; 4],
    alias_vlocs: u32[4] = [0; 4],
    alias_len: i64 = 0,
    // Optional leading affine U32 index aliases (`let idx = off + i`).
    idx_alias_bs: u32[4] = [0; 4],
    idx_alias_offs: u32[4] = [0; 4],
    idx_alias_len: i64 = 0,
    // Optional direct element bindings (for `for c in view:` or `for (h, v, d) in zip (hs, vs, ds):`).
    elem_bs: u32[4] = [0; 4],
    elem_len: i64 = 0,
    // Any inlined min/max targets recorded during matching.
    inlined_ts: BindingRef[4] = [BindingRef { unit: 0, binding: 0 }; 4],
    inlined_len: i64 = 0,
}

fn isU8LoopInvScalar(g: const Generator&, f: const Fn&, m: const Module&, id: u32, plan: const U8VecPlan&, want_tag: wasmty::Tag) -> bool {
    if id == 0 { return false; }
    let n = m.node(id);
    if n.tag == core::Tag.constant && n.b == 0 {
        let ty, ok = lowerInEnv(g, m, m.typeOf(id), f.env);
        return ok && tagOf(g, ty) == want_tag;
    }
    let lb = localRef(m, id);
    if lb == 0 || lb == plan.iter_b || lb == plan.self_b { return false; }
    for k in 0..plan.elem_len { if plan.elem_bs[k] == lb { return false; } }
    for k in 0..plan.alias_len { if plan.alias_bs[k] == lb { return false; } }
    for k in 0..plan.idx_alias_len { if plan.idx_alias_bs[k] == lb { return false; } }
    let _, is_cell = withCellType(g, f, lb);
    if is_cell { return false; }
    let lv, ok = bindGet(g, f, lb);
    return ok && tagOf(g, lv.ty) == want_tag;
}

fn matchU8LinearIndex(g: const Generator&, f: const Fn&, m: const Module&, id: u32, plan: const U8VecPlan&) -> bool, u32 {
    if id == 0 { return false, 0; }
    let lb = localRef(m, id);
    if lb == plan.iter_b { return true, 0; }
    for k in 0..plan.idx_alias_len {
        if plan.idx_alias_bs[k] == lb { return true, plan.idx_alias_offs[k]; }
    }
    let n = m.node(id);
    if isScalarOrAssocOp(n) && n.op == core::Op.add {
        if localRef(m, n.a) == plan.iter_b && isU8LoopInvScalar(g, f, m, n.b, plan, wasmty::Tag.u32_) {
            return true, n.b;
        }
        if localRef(m, n.b) == plan.iter_b && isU8LoopInvScalar(g, f, m, n.a, plan, wasmty::Tag.u32_) {
            return true, n.a;
        }
    }
    return false, 0;
}

fn u8OffEqual(m: const Module&, a: u32, b: u32) -> bool {
    if a == b { return true; }
    if a == 0 || b == 0 { return false; }
    let la = localRef(m, a);
    let lb = localRef(m, b);
    if la != 0 && la == lb { return true; }
    let na = m.node(a);
    let nb = m.node(b);
    return na.tag == core::Tag.constant && nb.tag == core::Tag.constant && na.a == nb.a && na.b == nb.b;
}

fn addU8VecSrc(plan: U8VecPlan&, m: const Module&, buf_b: u32, buf_val: Val, off_id: u32) -> i64 {
    for k in 0..plan.src_len {
        if plan.src_bs[k] == buf_b && u8OffEqual(m, plan.src_offs[k], off_id) { return k; }
    }
    if plan.src_len >= 4 { return -1; }
    let idx = plan.src_len;
    plan.src_bs[idx] = buf_b;
    plan.src_vals[idx] = buf_val;
    plan.src_offs[idx] = off_id;
    plan.src_len += 1;
    return idx;
}

fn addU8VecInv(plan: U8VecPlan&, id: u32) -> i64 {
    for k in 0..plan.inv_len {
        if plan.inv_ids[k] == id { return k; }
    }
    if plan.inv_len >= 4 { return -1; }
    let idx = plan.inv_len;
    plan.inv_ids[idx] = id;
    plan.inv_len += 1;
    return idx;
}

recursive fn checkU8VecExpr(g: const Generator&, f: const Fn&, m: const Module&, plan: U8VecPlan&, id: u32, depth: i64) -> bool {
    if id == 0 || depth > 8 { return false; }
    let ty, tok = lowerInEnv(g, m, m.typeOf(id), f.env);
    if !tok || tagOf(g, ty) != wasmty::Tag.u8_ { return false; }

    let lb = localRef(m, id);
    if lb != 0 {
        if plan.self_b != 0 && lb == plan.self_b { return true; }
        for k in 0..plan.elem_len { if plan.elem_bs[k] == lb { return true; } }
        for k in 0..plan.alias_len { if plan.alias_bs[k] == lb { return true; } }
        if isU8LoopInvScalar(g, f, m, id, plan, wasmty::Tag.u8_) {
            return addU8VecInv(plan, id) >= 0;
        }
        return false;
    }

    let n = m.node(id);
    if n.tag == core::Tag.constant && n.b == 0 {
        return true;
    }

    // Indexed U8 load: `src[off + i]`
    let gok, arr_n, idx_n = matchArrayGet(m, id);
    if gok {
        let ab = localRef(m, arr_n);
        if ab == 0 { return false; }
        let _, is_cell = withCellType(g, f, ab);
        if is_cell { return false; }
        let av, aok = bindGet(g, f, ab);
        if !aok || !isValidU8BufVal(g, f, av) { return false; }
        let iok, off_id = matchU8LinearIndex(g, f, m, idx_n, plan);
        if !iok { return false; }
        return addU8VecSrc(plan, m, ab, av, off_id) >= 0;
    }

    // U8CaseLut (constant-default only inside general U8 expressions; sentinel handled separately or via bailout)
    if n.tag == core::Tag.match_ || n.tag == core::Tag.call || n.tag == core::Tag.apply {
        let mm_kind, mm_a0, mm_a1, mm_t = matchMinMax2(g, m, id);
        if mm_kind != 0 {
            if !checkU8VecExpr(g, f, m, plan, mm_a0, depth + 1) || !checkU8VecExpr(g, f, m, plan, mm_a1, depth + 1) {
                return false;
            }
            if mm_t.binding != 0 && plan.inlined_len < 4 {
                plan.inlined_ts[plan.inlined_len] = mm_t;
                plan.inlined_len += 1;
            }
            return true;
        }
        if !plan.has_lut {
            let lut = matchU8CaseLut(g, m, f.env, id);
            if lut.ok && !lut.has_sentinel {
                if !checkU8VecExpr(g, f, m, plan, lut.input_id, depth + 1) { return false; }
                plan.has_lut = true;
                plan.lut_node = id;
                plan.lut = lut;
                return true;
            }
        }
        return false;
    }

    if isScalarOrAssocOp(n) {
        if n.op == core::Op.bit_not {
            return checkU8VecExpr(g, f, m, plan, n.a, depth + 1);
        }
        if n.op == core::Op.bit_and || n.op == core::Op.bit_or ||
            n.op == core::Op.bit_xor || n.op == core::Op.add ||
            n.op == core::Op.sub || n.op == core::Op.min ||
            n.op == core::Op.max {
            return checkU8VecExpr(g, f, m, plan, n.a, depth + 1) && checkU8VecExpr(g, f, m, plan, n.b, depth + 1);
        }
        if n.op == core::Op.shift_left || n.op == core::Op.shift_right {
            let sn = m.node(n.b);
            if sn.tag == core::Tag.constant && sn.b == 0 && sn.a >= 1 && sn.a <= 7 {
                return checkU8VecExpr(g, f, m, plan, n.a, depth + 1);
            }
        }
    }
    return false;
}

recursive fn emitU8VecExpr(g: Generator&, f: Fn&, m: const Module&, plan: const U8VecPlan&, id: u32, byte_off: u32 = 0) {
    let lb = localRef(m, id);
    if lb != 0 {
        if plan.self_b != 0 && lb == plan.self_b {
            lget(g, plan.src_ptrs[0]);
            simdMemOp(g, SIMD_v128_load, 0, byte_off);
            return;
        }
        for k in 0..plan.elem_len {
            if plan.elem_bs[k] == lb {
                lget(g, plan.src_ptrs[k]);
                simdMemOpMem(g, SIMD_v128_load, 0, byte_off, plan.src_mems[k]);
                return;
            }
        }
        for k in 0..plan.alias_len {
            if plan.alias_bs[k] == lb {
                lget(g, plan.alias_vlocs[k]);
                return;
            }
        }
        for k in 0..plan.inv_len {
            if plan.inv_ids[k] == id {
                lget(g, plan.inv_vlocs[k]);
                return;
            }
        }
    }
    let n = m.node(id);
    if n.tag == core::Tag.constant {
        emitV128ConstByteSplat(g, n.a as u8);
        return;
    }
    let gok, arr_n, idx_n = matchArrayGet(m, id);
    if gok {
        let ab = localRef(m, arr_n);
        let _, off_id = matchU8LinearIndex(g, f, m, idx_n, plan);
        for k in 0..plan.src_len {
            if plan.src_bs[k] == ab && u8OffEqual(m, plan.src_offs[k], off_id) {
                lget(g, plan.src_ptrs[k]);
                simdMemOpMem(g, SIMD_v128_load, 0, byte_off, plan.src_mems[k]);
                return;
            }
        }
    }
    if plan.has_lut && id == plan.lut_node {
        let xv = local(g, f, VT_v128);
        emitU8VecExpr(g, f, m, plan, plan.lut.input_id, byte_off);
        lset(g, xv);
        emitU8CaseLut(g, plan.lut, plan.lut_locs, xv, true);
        return;
    }
    let mm_kind, mm_a0, mm_a1, _ = matchMinMax2(g, m, id);
    if mm_kind != 0 {
        emitU8VecExpr(g, f, m, plan, mm_a0, byte_off);
        emitU8VecExpr(g, f, m, plan, mm_a1, byte_off);
        simdOp(g, if mm_kind == 1 { SIMD_i8x16_max_u } else { SIMD_i8x16_min_u });
        return;
    }
    if isScalarOrAssocOp(n) {
        if n.op == core::Op.bit_not {
            emitU8VecExpr(g, f, m, plan, n.a, byte_off);
            simdOp(g, SIMD_v128_not);
            return;
        }
        if n.op == core::Op.shift_left {
            let sh = m.node(n.b).a;
            if sh == 1 {
                let tmp = local(g, f, VT_v128);
                emitU8VecExpr(g, f, m, plan, n.a, byte_off);
                ltee(g, tmp);
                lget(g, tmp);
                simdOp(g, SIMD_i8x16_add);
            } else {
                emitU8VecExpr(g, f, m, plan, n.a, byte_off);
                i32Const(g, sh);
                simdOp(g, SIMD_i16x8_shl);
                emitV128ConstByteSplat(g, ((0xff << sh) & 0xff) as u8);
                simdOp(g, SIMD_v128_and);
            }
            return;
        }
        if n.op == core::Op.shift_right {
            let sh = m.node(n.b).a;
            emitU8VecExpr(g, f, m, plan, n.a, byte_off);
            i32Const(g, sh);
            simdOp(g, SIMD_i16x8_shr_u);
            emitV128ConstByteSplat(g, (0xff >> sh) as u8);
            simdOp(g, SIMD_v128_and);
            return;
        }
        emitU8VecExpr(g, f, m, plan, n.a, byte_off);
        emitU8VecExpr(g, f, m, plan, n.b, byte_off);
        if n.op == core::Op.bit_and { simdOp(g, SIMD_v128_and); }
        else if n.op == core::Op.bit_or { simdOp(g, SIMD_v128_or); }
        else if n.op == core::Op.bit_xor { simdOp(g, SIMD_v128_xor); }
        else if n.op == core::Op.add { simdOp(g, SIMD_i8x16_add); }
        else if n.op == core::Op.sub { simdOp(g, SIMD_i8x16_sub); }
        else if n.op == core::Op.min { simdOp(g, SIMD_i8x16_min_u); }
        else if n.op == core::Op.max { simdOp(g, SIMD_i8x16_max_u); }
    }
}

// Materialize one vector input and conjoin its bounds and overlap checks.
fn emitLaneSource(g: Generator&, f: Fn&, val: Val, off: u32, index: u32, count: u32, guard_local: u32,
    dst_ptr: u32, wide: bool,
) -> u32, u32, bool, Error {
    let elem = if wide { wasmty::Tag.u64_ } else { wasmty::Tag.u8_ };
    let bytes: u32 = if wide { 8 } else { 1 };
    let base, length, need_base, mem, ready = loadScalarBufPtrLen(g, f, val, elem, bytes);
    if !ready { return 0, 0, false, Error.none; }
    let start = local32(g, f);
    if off == 0 {
        lget(g, index); lset(g, start);
    } else {
        let offset, err = expr(g, f, off);
        if err != Error.none { return 0, 0, false, err; }
        lget(g, w(g, offset, 0)); lget(g, index); op(g, OP_i32_add); lset(g, start);
    }
    let ptr = local32(g, f);
    lget(g, base); lget(g, start);
    if wide { i32Const(g, 3); op(g, OP_i32_shl); }
    op(g, OP_i32_add); lset(g, ptr);

    let end = local32(g, f);
    lget(g, guard_local);
    if need_base { lget(g, base); i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_and); }
    if off != 0 { lget(g, start); lget(g, index); op(g, OP_i32_ge_u); op(g, OP_i32_and); }
    lget(g, start); lget(g, count); op(g, OP_i32_add); ltee(g, end);
    lget(g, start); op(g, OP_i32_ge_u); op(g, OP_i32_and);
    lget(g, end); lget(g, length); op(g, OP_i32_le_u); op(g, OP_i32_and);
    if dst_ptr != 0xffffffff && mem == 0 {
        // A source chunk before the write pointer must end before the write begins.
        lget(g, ptr); lget(g, dst_ptr); op(g, OP_i32_ge_u);
        lget(g, dst_ptr); lget(g, ptr); op(g, OP_i32_sub); i32Const(g, 16); op(g, OP_i32_ge_u);
        op(g, OP_i32_or);
        op(g, OP_i32_and);
    }
    lset(g, guard_local);
    return ptr, mem, true, Error.none;
}

fn emitLaneCount(g: Generator&, f: Fn&, index: u32, end_local: u32) -> u32 {
    let count = local32(g, f);
    lget(g, end_local); lget(g, index); op(g, OP_i32_gt_u);
    let cnt_if = open(g, f, OP_if_);
    lget(g, end_local); lget(g, index); op(g, OP_i32_sub); lset(g, count);
    popCheckedArraysAt(f, cnt_if);
    op(g, OP_else_);
    i32Const(g, 0); lset(g, count);
    close(g, f);
    return count;
}

fn planByteLoopSource(g: const Generator&, f: const Fn&, m: const Module&, info: core::LoopInfo,
    source: Val, zipped_views: Vals, plan: U8VecPlan&,
) -> bool {
    let is_array = info.kind == core::LoopKind.array;
    let pat = m.pattern(info.pattern);
    if is_array {
        if zipped_views.len != 0 {
            if zipped_views.len > 4 || pat.tag != core::PatternTag.product {
                return false;
            }
            let pch = m.patternChildren(info.pattern);
            if pch.len != (zipped_views.len as i64) { return false; }
            for zi in 0..pch.len {
                let cp = m.pattern(pch[zi]);
                if cp.tag != core::PatternTag.bind { return false; }
                let zv = g.s.vals[zipped_views.start + zi];
                if !isValidU8BufVal(g, f, zv) { return false; }
                plan.src_vals[zi] = zv;
                plan.src_offs[zi] = 0;
                plan.elem_bs[zi] = cp.a;
            }
            plan.src_len = pch.len;
            plan.elem_len = pch.len;
        } else {
            if pat.tag != core::PatternTag.bind || !isValidU8BufVal(g, f, source) {
                return false;
            }
            plan.src_vals[0] = source;
            plan.src_offs[0] = 0;
            plan.elem_bs[0] = pat.a;
            plan.src_len = 1;
            plan.elem_len = 1;
        }
    } else {
        if pat.tag != core::PatternTag.bind { return false; }
        plan.iter_b = pat.a;
    }
    return true;
}

fn laneLoopStatements(m: const Module&, body: u32, stmts: u32[8]&) -> i64 {
    var stmts_len: i64 = 0;
    let bn = m.node(body);
    if bn.tag == core::Tag.suite || bn.tag == core::Tag.block_ {
        let ch = m.children(body);
        if ch.len == 0 || ch.len > 8 { return 0; }
        for si in 0..ch.len { stmts[si] = ch[si]; }
        stmts_len = ch.len;
    } else {
        stmts[0] = body;
        stmts_len = 1;
    }
    return stmts_len;
}

fn planByteAliases(g: const Generator&, f: const Fn&, m: const Module&, plan: U8VecPlan&, aliases: const u32[:]) -> bool {
    for stmt in aliases {
        let cn = m.node(stmt);
        if cn.tag != core::Tag.bind || cn.c != 0 || m.binding(cn.a).scheme.variables.len != 0 {
            return false;
        }
        let aok, aoff = matchU8LinearIndex(g, f, m, cn.b, plan);
        if aok {
            if plan.idx_alias_len >= 4 { return false; }
            plan.idx_alias_bs[plan.idx_alias_len] = cn.a;
            plan.idx_alias_offs[plan.idx_alias_len] = aoff;
            plan.idx_alias_len += 1;
            continue;
        }
        if plan.alias_len >= 4 || !checkU8VecExpr(g, f, m, plan, cn.b, 0) {
            return false;
        }
        plan.alias_bs[plan.alias_len] = cn.a;
        plan.alias_exprs[plan.alias_len] = cn.b;
        plan.alias_len += 1;
    }
    return true;
}

fn materializeByteLookup(g: Generator&, f: Fn&, plan: U8VecPlan&) {
    for k in 0..plan.inlined_len {
        g.recordInlined(plan.inlined_ts[k].unit, plan.inlined_ts[k].binding);
    }
    if plan.has_lut {
        recordU8CaseLutFold(g, plan.lut);
        plan.lut_locs = initU8CaseLutLocals(g, f, plan.lut, true);
    }
}

// 16-wide U8 elementwise in-place loop vectorizer:
//   for i in start..end: dst[d_off + i] := u8_expr
fn tryEmitU8ElementwiseForLoop(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    carry_in_place: const bool[64]&,
    index: u32,
    end_local: u32,
) -> Error {
    if mayFork(g, f) { return Error.none; }
    if info.kind != core::LoopKind.range || info.pattern == 0 || info.body == 0 {
        return Error.none;
    }

    var plan = U8VecPlan {};
    var dst_b: u32 = 0;
    var dst_val = neverVal();
    var dst_off: u32 = 0;
    var rhs_id: u32 = 0;
    var matched = false;

    {
        let m .= g.units[f.unit - 1];
        let pat = m.pattern(info.pattern);
        if pat.tag != core::PatternTag.bind { return Error.none; }
        plan.iter_b = pat.a;

        let carries = m.loopCarries(loop_id);
        if carries.len > 64 { return Error.none; }
        for ci in 0..carries.len {
            if !carry_in_place[ci] { return Error.none; }
        }

        var stmts: u32[8] = [0; 8];
        let stmts_len = laneLoopStatements(m, info.body, stmts);
        if stmts_len == 0 { return Error.none; }

        let last_n = m.node(stmts[stmts_len - 1]);
        var uid: u32 = 0;
        if last_n.tag == core::Tag.update {
            uid = stmts[stmts_len - 1];
        } else if last_n.tag == core::Tag.bind && last_n.c < 2 && m.node(last_n.b).tag == core::Tag.update {
            uid = last_n.b;
        } else {
            return Error.none;
        }

        let uinfo = m.updateInfo(uid);
        let sels = m.updateSelectors(uid);
        if sels.len != 1 || sels[0].kind != core::UpdateKind.index {
            return Error.none;
        }
        dst_b = localRef(m, uinfo.root);
        if dst_b == 0 { return Error.none; }
        let _, dst_cell = withCellType(g, f, dst_b);
        if dst_cell { return Error.none; }
        let dv, dok = bindGet(g, f, dst_b);
        if !dok || tagOf(g, dv.ty) != wasmty::Tag.array || tagOf(g, g.types.node(dv.ty).a) != wasmty::Tag.u8_ {
            return Error.none;
        }
        let ada = findDirectArrayBySlot(f, w(g, dv, 0));
        if ada >= 0 && isDirectNonAos(f.direct_arrays[ada]) { return Error.none; }
        dst_val = dv;

        // Leading statements: affine U32 index aliases or pure U8 aliases.
        if !planByteAliases(g, f, m, plan, stmts[..stmts_len - 1]) {
            return Error.none;
        }

        let d_ok, d_off = matchU8LinearIndex(g, f, m, sels[0].index, plan);
        if !d_ok { return Error.none; }
        dst_off = d_off;

        // Slot 0 is always dst[dst_off + i].
        plan.self_b = uinfo.self_binding;
        if plan.src_len == 0 {
            let _ = addU8VecSrc(plan, m, dst_b, dst_val, dst_off);
        } else {
            // Ensure dst is slot 0 when self_binding is used.
            if uinfo.self_binding != 0 && uses(g, f, uinfo.self_binding) != 0 {
                // Shift existing sources right to place dst at slot 0 if not already present at 0.
                var found_dst: i64 = -1;
                for k in 0..plan.src_len {
                    if plan.src_bs[k] == dst_b && u8OffEqual(m, plan.src_offs[k], dst_off) { found_dst = k; break; }
                }
                if found_dst < 0 {
                    if plan.src_len >= 4 { return Error.none; }
                    var k = plan.src_len;
                    while k > 0 {
                        plan.src_bs[k] = plan.src_bs[k - 1];
                        plan.src_vals[k] = plan.src_vals[k - 1];
                        plan.src_offs[k] = plan.src_offs[k - 1];
                        k -= 1;
                    }
                    plan.src_bs[0] = dst_b;
                    plan.src_vals[0] = dst_val;
                    plan.src_offs[0] = dst_off;
                    plan.src_len += 1;
                } else if found_dst > 0 {
                    let tb = plan.src_bs[0]; let tv = plan.src_vals[0]; let to = plan.src_offs[0];
                    plan.src_bs[0] = plan.src_bs[found_dst]; plan.src_vals[0] = plan.src_vals[found_dst]; plan.src_offs[0] = plan.src_offs[found_dst];
                    plan.src_bs[found_dst] = tb; plan.src_vals[found_dst] = tv; plan.src_offs[found_dst] = to;
                }
            }
        }

        if !checkU8VecExpr(g, f, m, plan, uinfo.value, 0) {
            return Error.none;
        }
        rhs_id = uinfo.value;
        matched = true;
    }

    if !matched { return Error.none; }

    materializeByteLookup(g, f, plan);

    // Evaluate invariant U8 operands and splat.
    for k in 0..plan.inv_len {
        let iv, ierr = expr(g, f, plan.inv_ids[k]);
        if ierr != Error.none { return ierr; }
        let vl = local(g, f, VT_v128);
        lget(g, w(g, iv, 0));
        simdOp(g, SIMD_i8x16_splat);
        lset(g, vl);
        plan.inv_vlocs[k] = vl;
    }

    let count = emitLaneCount(g, f, index, end_local);

    let simd_n = local32(g, f);
    lget(g, count); i32Const(g, 0xfffffff0); op(g, OP_i32_and); lset(g, simd_n);

    // Resolve dst and source buffers & offsets, building combined guard.
    let dst_base, dst_len = ensureCheckedArray(g, f, dst_val);
    let dst_start = local32(g, f);
    if dst_off == 0 {
        lget(g, index); lset(g, dst_start);
    } else {
        let dov, doerr = expr(g, f, dst_off);
        if doerr != Error.none { return doerr; }
        lget(g, w(g, dov, 0)); lget(g, index); op(g, OP_i32_add); lset(g, dst_start);
    }
    let dst_ptr = local32(g, f);
    lget(g, dst_base); lget(g, dst_start); op(g, OP_i32_add); lset(g, dst_ptr);

    let guard_loc = local32(g, f);
    // simd_n > 0 && dst_start >= index && dst_start + count >= dst_start && dst_start + count <= dst_len
    lget(g, simd_n); i32Const(g, 0); op(g, OP_i32_gt_u);
    if dst_off != 0 {
        lget(g, dst_start); lget(g, index); op(g, OP_i32_ge_u); op(g, OP_i32_and);
    }
    let dst_end_idx = local32(g, f);
    lget(g, dst_start); lget(g, count); op(g, OP_i32_add); ltee(g, dst_end_idx);
    lget(g, dst_start); op(g, OP_i32_ge_u); op(g, OP_i32_and);
    lget(g, dst_end_idx); lget(g, dst_len); op(g, OP_i32_le_u); op(g, OP_i32_and);
    lset(g, guard_loc);

    for k in 0..plan.src_len {
        let same_as_dst = plan.src_bs[k] == dst_b && u8OffEqual(g.units[f.unit - 1], plan.src_offs[k], dst_off);
        if same_as_dst {
            plan.src_ptrs[k] = dst_ptr;
            plan.src_mems[k] = 0;
            continue;
        }
        let ptr, mem, ready, err = emitLaneSource(g, f, plan.src_vals[k], plan.src_offs[k], index, count, guard_loc, dst_ptr, false);
        if err != Error.none { return err; }
        if !ready { return Error.none; }
        plan.src_ptrs[k] = ptr;
        plan.src_mems[k] = mem;
    }

    for k in 0..plan.alias_len {
        plan.alias_vlocs[k] = local(g, f, VT_v128);
    }

    lget(g, guard_loc);
    let guard_if = open(g, f, OP_if_);
    let rem = local32(g, f);
    lget(g, simd_n); lset(g, rem);

    let l_exit = open(g, f, OP_block);
    let l_top = open(g, f, OP_loop);
    lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, l_exit);

    for k in 0..plan.alias_len {
        emitU8VecExpr(g, f, g.units[f.unit - 1], plan, plan.alias_exprs[k]);
        lset(g, plan.alias_vlocs[k]);
    }

    lget(g, dst_ptr);
    emitU8VecExpr(g, f, g.units[f.unit - 1], plan, rhs_id);
    simdMemOp(g, SIMD_v128_store, 0, 0);

    lget(g, dst_ptr); i32Const(g, 16); op(g, OP_i32_add); lset(g, dst_ptr);
    for k in 0..plan.src_len {
        if plan.src_ptrs[k] != dst_ptr {
            lget(g, plan.src_ptrs[k]); i32Const(g, 16); op(g, OP_i32_add); lset(g, plan.src_ptrs[k]);
        }
    }
    lget(g, rem); i32Const(g, 16); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, l_top);
    close(g, f);
    close(g, f);

    lget(g, index); lget(g, simd_n); op(g, OP_i32_add); lset(g, index);
    popCheckedArraysAt(f, guard_if);
    close(g, f);
    return Error.none;
}


// Returns true if `id` is a pure lane-independent bitwise U8 expression
// (loads, constants, invariant U8 scalars, and bit_and/bit_or/bit_xor/bit_not)
// that can also execute in 8-byte (i64) and 4-byte (i32) chunks for popcnt tails.
recursive fn isPureBitwiseU8Expr(g: const Generator&, f: const Fn&, m: const Module&, plan: const U8VecPlan&, id: u32) -> bool {
    let lb = localRef(m, id);
    if lb != 0 {
        for k in 0..plan.elem_len {
            if plan.elem_bs[k] == lb { return true; }
        }
        for k in 0..plan.inv_len {
            if plan.inv_ids[k] == id { return true; }
        }
        return false;
    }
    let n = m.node(id);
    if n.tag == core::Tag.constant { return true; }
    let gok, _, _ = matchArrayGet(m, id);
    if gok { return true; }
    if isScalarOrAssocOp(n) {
        if n.op == core::Op.bit_not {
            return isPureBitwiseU8Expr(g, f, m, plan, n.a);
        }
        if n.op == core::Op.bit_and || n.op == core::Op.bit_or || n.op == core::Op.bit_xor {
            return isPureBitwiseU8Expr(g, f, m, plan, n.a) && isPureBitwiseU8Expr(g, f, m, plan, n.b);
        }
    }
    return false;
}

recursive fn emitU8BitwiseWordExpr(
    g: Generator&,
    f: Fn&,
    m: const Module&,
    plan: const U8VecPlan&,
    inv_slocs: const u32[4]&,
    id: u32,
    is_64: bool,
) {
    let load_op = if is_64 { wasm::OP_i64_load } else { OP_i32_load };
    let lb = localRef(m, id);
    if lb != 0 {
        for k in 0..plan.elem_len {
            if plan.elem_bs[k] == lb {
                lget(g, plan.src_ptrs[k]);
                op(g, load_op);
                emitMemArg(g, 0, 0, plan.src_mems[k]);
                return;
            }
        }
        for k in 0..plan.inv_len {
            if plan.inv_ids[k] == id {
                lget(g, inv_slocs[k]);
                if is_64 {
                    op(g, OP_i64_extend_i32_u);
                    i64Const(g, 0x0101010101010101);
                    op(g, OP_i64_mul);
                } else {
                    i32Const(g, 0x01010101);
                    op(g, OP_i32_mul);
                }
                return;
            }
        }
    }
    let n = m.node(id);
    if n.tag == core::Tag.constant {
        let b = (n.a & 0xff) as u64;
        if is_64 {
            i64Const(g, (b * 0x0101010101010101) as! i64);
        } else {
            i32Const(g, (n.a & 0xff) * 0x01010101);
        }
        return;
    }
    let gok, arr_n, idx_n = matchArrayGet(m, id);
    if gok {
        let ab = localRef(m, arr_n);
        let _, off_id = matchU8LinearIndex(g, f, m, idx_n, plan);
        for k in 0..plan.src_len {
            if plan.src_bs[k] == ab && u8OffEqual(m, plan.src_offs[k], off_id) {
                lget(g, plan.src_ptrs[k]);
                op(g, load_op);
                emitMemArg(g, 0, 0, plan.src_mems[k]);
                return;
            }
        }
    }
    if isScalarOrAssocOp(n) {
        if n.op == core::Op.bit_not {
            emitU8BitwiseWordExpr(g, f, m, plan, inv_slocs, n.a, is_64);
            if is_64 {
                i64Const(g, -1);
                op(g, OP_i64_xor);
            } else {
                i32Const(g, 0xffffffff);
                op(g, OP_i32_xor);
            }
            return;
        }
        emitU8BitwiseWordExpr(g, f, m, plan, inv_slocs, n.a, is_64);
        emitU8BitwiseWordExpr(g, f, m, plan, inv_slocs, n.b, is_64);
        if is_64 {
            if n.op == core::Op.bit_and { op(g, OP_i64_and); }
            else if n.op == core::Op.bit_or { op(g, OP_i64_or); }
            else if n.op == core::Op.bit_xor { op(g, OP_i64_xor); }
        } else {
            if n.op == core::Op.bit_and { op(g, OP_i32_and); }
            else if n.op == core::Op.bit_or { op(g, OP_i32_or); }
            else if n.op == core::Op.bit_xor { op(g, OP_i32_xor); }
        }
    }
}

// 16-wide U8 bitwise popcnt reduction vectorizer:
//   for i in start..end: total := self + (u8_expr).count_ones[.to_u64]
fn tryEmitU8PopcntAndLoop(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: SpanVals,
    carry_in_place: const bool[64]&,
    index: u32,
    end_local: u32,
    source: Val = neverVal(),
    zipped_views: Vals = Vals {},
    ptr_view: bool = false,
) -> Error {
    if mayFork(g, f) { return Error.none; }
    let is_array = info.kind == core::LoopKind.array;
    if (!is_array && info.kind != core::LoopKind.range) || info.pattern == 0 || info.body == 0 {
        return Error.none;
    }

    var plan = U8VecPlan {};
    var red_ci: i64 = -1;
    var is_u64 = false;
    var u8_root: u32 = 0;
    var popcnt_target = BindingRef { unit: 0, binding: 0 };
    var matched = false;

    {
        let m .= g.units[f.unit - 1];
        if !planByteLoopSource(g, f, m, info, source, zipped_views, plan) { return Error.none; }

        let carries = m.loopCarries(loop_id);
        if carries.len == 0 || carries.len > 64 { return Error.none; }
        for carry, ci in carries {
            if carry_in_place[ci] { continue; }
            if red_ci >= 0 { return Error.none; }
            let _, icell = withCellType(g, f, carry.iteration);
            if icell { return Error.none; }
            let ctg = tagOf(g, g.s.vals[iteration.start + ci].ty);
            if ctg != wasmty::Tag.u32_ && ctg != wasmty::Tag.u64_ {
                return Error.none;
            }
            red_ci = ci;
            is_u64 = ctg == wasmty::Tag.u64_;
        }
        if red_ci < 0 { return Error.none; }
        let red_iter = carries[red_ci].iteration;
        let red_back = carries[red_ci].backedge;

        var stmts: u32[8] = [0; 8];
        let stmts_len = laneLoopStatements(m, info.body, stmts);
        if stmts_len == 0 { return Error.none; }

        if !planByteAliases(g, f, m, plan, stmts[..stmts_len - 1]) {
            return Error.none;
        }

        let last_n = m.node(stmts[stmts_len - 1]);
        if last_n.tag != core::Tag.bind || last_n.c >= 2 || last_n.a != red_back {
            return Error.none;
        }
        let en = m.node(last_n.b);
        if !isScalarOrAssocOp(en) || en.op != core::Op.add { return Error.none; }
        var rhs: u32 = 0;
        if localRef(m, en.a) == red_iter { rhs = en.b; }
        else if localRef(m, en.b) == red_iter { rhs = en.a; }
        else { return Error.none; }

        var pop_id = rhs;
        if is_u64 {
            let rn = m.node(rhs);
            if isScalarOrAssocOp(rn) && rn.op == core::Op.numeric_convert && rn.a != 0 {
                pop_id = rn.a;
            } else if rn.tag == core::Tag.project && isPureScalarProject(g, m, rhs) {
                let rty, rok = lowerInEnv(g, m, m.typeOf(rn.a), f.env);
                if !rok || tagOf(g, rty) != wasmty::Tag.u32_ { return Error.none; }
                pop_id = rn.a;
            } else {
                return Error.none;
            }
        }
        let pok, u8_arg, pt = matchU8PopcntExpr(g, m, f.env, pop_id);
        if !pok { return Error.none; }
        if !checkU8VecExpr(g, f, m, plan, u8_arg, 0) || plan.src_len == 0 {
            return Error.none;
        }
        u8_root = u8_arg;
        popcnt_target = pt;
        matched = true;
    }

    if !matched { return Error.none; }

    if popcnt_target.binding != 0 {
        g.recordInlined(popcnt_target.unit, popcnt_target.binding);
    }
    materializeByteLookup(g, f, plan);
    var inv_slocs: u32[4] = [0; 4];
    for k in 0..plan.inv_len {
        let iv, ierr = expr(g, f, plan.inv_ids[k]);
        if ierr != Error.none { return ierr; }
        inv_slocs[k] = w(g, iv, 0);
        let vl = local(g, f, VT_v128);
        lget(g, w(g, iv, 0));
        simdOp(g, SIMD_i8x16_splat);
        lset(g, vl);
        plan.inv_vlocs[k] = vl;
    }

    let pure_bw = plan.alias_len == 0 && !plan.has_lut && isPureBitwiseU8Expr(g, f, g.units[f.unit - 1], plan, u8_root);

    let count = emitLaneCount(g, f, index, end_local);

    let step_n = local32(g, f);
    lget(g, count); i32Const(g, if pure_bw { 0xfffffffc } else { 0xfffffff0 }); op(g, OP_i32_and); lset(g, step_n);

    let guard_loc = local32(g, f);
    lget(g, step_n); i32Const(g, 0); op(g, OP_i32_gt_u); lset(g, guard_loc);

    for k in 0..plan.src_len {
        if ptr_view && is_array && zipped_views.len == 0 && k == 0 {
            let sptr = local32(g, f);
            lget(g, index); lset(g, sptr);
            plan.src_ptrs[0] = sptr;
            plan.src_mems[0] = 1;
            continue;
        }
        let ptr, mem, ready, err = emitLaneSource(g, f, plan.src_vals[k], plan.src_offs[k], index, count, guard_loc, 0xffffffff, false);
        if err != Error.none { return err; }
        if !ready { return Error.none; }
        plan.src_ptrs[k] = ptr;
        plan.src_mems[k] = mem;
    }

    for k in 0..plan.alias_len {
        plan.alias_vlocs[k] = local(g, f, VT_v128);
    }

    lget(g, guard_loc);
    let guard_if = open(g, f, OP_if_);
    let rem = local32(g, f);
    lget(g, step_n); lset(g, rem);

    let cloc = w(g, g.s.vals[iteration.start + red_ci], 0);
    let vtmp = local(g, f, VT_v128);

    if plan.alias_len == 0 {
        // 2x unrolled 32-byte SIMD loop: combine v0 | v1 for a single v128.any_true check
        // per 32 bytes (cuts loop overhead and zero-skip branches in half), then native i64.popcnt.
        let vtmp1 = local(g, f, VT_v128);
        let l32_exit = open(g, f, OP_block);
        let l32_top = open(g, f, OP_loop);
        lget(g, rem); i32Const(g, 32); op(g, OP_i32_lt_u); br(g, f, OP_br_if, l32_exit);

        emitU8VecExpr(g, f, g.units[f.unit - 1], plan, u8_root, 0);
        ltee(g, vtmp);
        emitU8VecExpr(g, f, g.units[f.unit - 1], plan, u8_root, 16);
        ltee(g, vtmp1);
        simdOp(g, SIMD_v128_or);
        simdOp(g, SIMD_v128_any_true);
        let nz32_if = open(g, f, OP_if_);
        lget(g, cloc);
        lget(g, vtmp); simdLaneOp(g, SIMD_i64x2_extract_lane, 0); op(g, wasm::OP_i64_popcnt);
        lget(g, vtmp); simdLaneOp(g, SIMD_i64x2_extract_lane, 1); op(g, wasm::OP_i64_popcnt);
        op(g, OP_i64_add);
        lget(g, vtmp1); simdLaneOp(g, SIMD_i64x2_extract_lane, 0); op(g, wasm::OP_i64_popcnt);
        op(g, OP_i64_add);
        lget(g, vtmp1); simdLaneOp(g, SIMD_i64x2_extract_lane, 1); op(g, wasm::OP_i64_popcnt);
        op(g, OP_i64_add);
        if is_u64 {
            op(g, OP_i64_add);
        } else {
            op(g, OP_i32_wrap_i64);
            op(g, OP_i32_add);
        }
        lset(g, cloc);
        popCheckedArraysAt(f, nz32_if);
        close(g, f);

        for k in 0..plan.src_len {
            lget(g, plan.src_ptrs[k]); i32Const(g, 32); op(g, OP_i32_add); lset(g, plan.src_ptrs[k]);
        }
        lget(g, rem); i32Const(g, 32); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, l32_top);
        close(g, f);
        close(g, f);

        // At most one remaining 16-byte chunk.
        lget(g, rem); i32Const(g, 16); op(g, OP_i32_ge_u);
        let t16_if = open(g, f, OP_if_);
        emitU8VecExpr(g, f, g.units[f.unit - 1], plan, u8_root, 0);
        ltee(g, vtmp);
        simdOp(g, SIMD_v128_any_true);
        let nz16_if = open(g, f, OP_if_);
        lget(g, cloc);
        lget(g, vtmp); simdLaneOp(g, SIMD_i64x2_extract_lane, 0); op(g, wasm::OP_i64_popcnt);
        lget(g, vtmp); simdLaneOp(g, SIMD_i64x2_extract_lane, 1); op(g, wasm::OP_i64_popcnt);
        op(g, OP_i64_add);
        if is_u64 {
            op(g, OP_i64_add);
        } else {
            op(g, OP_i32_wrap_i64);
            op(g, OP_i32_add);
        }
        lset(g, cloc);
        popCheckedArraysAt(f, nz16_if);
        close(g, f);
        if pure_bw {
            for k in 0..plan.src_len {
                lget(g, plan.src_ptrs[k]); i32Const(g, 16); op(g, OP_i32_add); lset(g, plan.src_ptrs[k]);
            }
            lget(g, rem); i32Const(g, 16); op(g, OP_i32_sub); lset(g, rem);
        }
        popCheckedArraysAt(f, t16_if);
        close(g, f);
    } else {
        // 16-byte SIMD loop when expression has alias bindings.
        let l_exit = open(g, f, OP_block);
        let l_top = open(g, f, OP_loop);
        lget(g, rem); i32Const(g, 16); op(g, OP_i32_lt_u); br(g, f, OP_br_if, l_exit);

        for k in 0..plan.alias_len {
            emitU8VecExpr(g, f, g.units[f.unit - 1], plan, plan.alias_exprs[k]);
            lset(g, plan.alias_vlocs[k]);
        }

        emitU8VecExpr(g, f, g.units[f.unit - 1], plan, u8_root);
        ltee(g, vtmp);
        simdOp(g, SIMD_v128_any_true);
        let nz_if = open(g, f, OP_if_);
        lget(g, cloc);
        lget(g, vtmp); simdLaneOp(g, SIMD_i64x2_extract_lane, 0); op(g, wasm::OP_i64_popcnt);
        lget(g, vtmp); simdLaneOp(g, SIMD_i64x2_extract_lane, 1); op(g, wasm::OP_i64_popcnt);
        op(g, OP_i64_add);
        if is_u64 {
            op(g, OP_i64_add);
        } else {
            op(g, OP_i32_wrap_i64);
            op(g, OP_i32_add);
        }
        lset(g, cloc);
        popCheckedArraysAt(f, nz_if);
        close(g, f);

        for k in 0..plan.src_len {
            lget(g, plan.src_ptrs[k]); i32Const(g, 16); op(g, OP_i32_add); lset(g, plan.src_ptrs[k]);
        }
        lget(g, rem); i32Const(g, 16); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, l_top);
        close(g, f);
        close(g, f);
    }

    if pure_bw {
        // 8-byte hardware i64.popcnt tail step (leaves <= 7 bytes).
        lget(g, rem); i32Const(g, 8); op(g, OP_i32_ge_u);
        let t8_if = open(g, f, OP_if_);
        lget(g, cloc);
        emitU8BitwiseWordExpr(g, f, g.units[f.unit - 1], plan, inv_slocs, u8_root, true);
        op(g, wasm::OP_i64_popcnt);
        if is_u64 {
            op(g, OP_i64_add);
        } else {
            op(g, OP_i32_wrap_i64);
            op(g, OP_i32_add);
        }
        lset(g, cloc);
        for k in 0..plan.src_len {
            lget(g, plan.src_ptrs[k]); i32Const(g, 8); op(g, OP_i32_add); lset(g, plan.src_ptrs[k]);
        }
        lget(g, rem); i32Const(g, 8); op(g, OP_i32_sub); lset(g, rem);
        popCheckedArraysAt(f, t8_if);
        close(g, f);

        // 4-byte hardware i32.popcnt tail step (leaves 0..3 bytes for scalar loop).
        lget(g, rem); i32Const(g, 4); op(g, OP_i32_ge_u);
        let t4_if = open(g, f, OP_if_);
        lget(g, cloc);
        emitU8BitwiseWordExpr(g, f, g.units[f.unit - 1], plan, inv_slocs, u8_root, false);
        op(g, wasm::OP_i32_popcnt);
        if is_u64 {
            op(g, OP_i64_extend_i32_u);
            op(g, OP_i64_add);
        } else {
            op(g, OP_i32_add);
        }
        lset(g, cloc);
        popCheckedArraysAt(f, t4_if);
        close(g, f);
    }

    lget(g, index); lget(g, step_n); op(g, OP_i32_add); lset(g, index);
    popCheckedArraysAt(f, guard_if);
    close(g, f);
    return Error.none;
}

// Single-vector SIMD pack for short (1..8 byte) U8->U8/U32/U64 `case` LUT packing loops:
//   for i in 0..len: word := self | (lut_fn(buf[i]) << (i << 3).to_u64)
// Loads 8 bytes via v128.load64_zero (guarded by linear memory bounds), maps all 8 bytes
// in parallel through emitU8CaseLut, masks to the low `len` bytes, and ORs into `word`.
fn tryEmitU8CasePackU64Loop(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: SpanVals,
    carry_in_place: const bool[64]&,
    index: u32,
    end_local: u32,
) -> Error {
    if mayFork(g, f) || wasm::memory64Enabled() {
        return Error.none;
    }
    if info.kind != core::LoopKind.range || info.pattern == 0 || info.body == 0 {
        return Error.none;
    }

    var word_ci: i64 = -1;
    var lut = U8CaseLut {};
    var buf_val = neverVal();
    var off_id: u32 = 0;
    var matched = false;

    {
        let m .= g.units[f.unit - 1];
        let pat = m.pattern(info.pattern);
        if pat.tag != core::PatternTag.bind { return Error.none; }
        let iter_b = pat.a;

        let carries = m.loopCarries(loop_id);
        if carries.len == 0 || carries.len > 64 { return Error.none; }
        for carry, ci in carries {
            if carry_in_place[ci] { continue; }
            if word_ci >= 0 { return Error.none; }
            let _, icell = withCellType(g, f, carry.iteration);
            if icell { return Error.none; }
            if tagOf(g, g.s.vals[iteration.start + ci].ty) != wasmty::Tag.u64_ {
                return Error.none;
            }
            word_ci = ci;
        }
        if word_ci < 0 { return Error.none; }
        let word_iter = carries[word_ci].iteration;
        let word_back = carries[word_ci].backedge;

        var stmts: u32[4] = [0; 4];
        var stmts_len: i64 = 0;
        let bn0 = m.node(info.body);
        if bn0.tag == core::Tag.suite || bn0.tag == core::Tag.block_ {
            let ch = m.children(info.body);
            if ch.len == 0 || ch.len > 4 { return Error.none; }
            for si in 0..ch.len { stmts[si] = ch[si]; }
            stmts_len = ch.len;
        } else {
            stmts[0] = info.body;
            stmts_len = 1;
        }
        var lbs: u32[4] = [0; 4];
        var lexprs: u32[4] = [0; 4];
        var llen: i64 = 0;
        for si in 0..(stmts_len - 1) {
            let ln = m.node(stmts[si]);
            if ln.tag != core::Tag.bind || ln.c >= 2 || m.binding(ln.a).scheme.variables.len != 0 {
                return Error.none;
            }
            lbs[llen] = ln.a;
            lexprs[llen] = ln.b;
            llen += 1;
        }
        let body_stmt = stmts[stmts_len - 1];
        if body_stmt == 0 { return Error.none; }
        let bn = m.node(body_stmt);
        if bn.tag != core::Tag.bind || bn.c >= 2 || bn.a != word_back {
            return Error.none;
        }
        let orn = m.node(bn.b);
        if !isScalarOrAssocOp(orn) || orn.op != core::Op.bit_or {
            return Error.none;
        }
        var rhs: u32 = 0;
        if localRef(m, orn.a) == word_iter { rhs = orn.b; }
        else if localRef(m, orn.b) == word_iter { rhs = orn.a; }
        else { return Error.none; }
        rhs = resolveLeadBind(m, rhs, lbs, lexprs, llen);

        let shn = m.node(rhs);
        if !isScalarOrAssocOp(shn) || shn.op != core::Op.shift_left {
            return Error.none;
        }
        // Unwrap U32 -> U64 conversion on shift amount, then match `(i << 3)` or `(i * 8)`.
        let sh_amt = resolveLeadBind(m, unwrapIntWidening(g, m, f.env, resolveLeadBind(m, shn.b, lbs, lexprs, llen)), lbs, lexprs, llen);
        if sh_amt == 0 { return Error.none; }
        let san = m.node(sh_amt);
        if !isScalarOrAssocOp(san) { return Error.none; }
        var shift_ok = false;
        if san.op == core::Op.shift_left {
            let cn = m.node(san.b);
            if localRef(m, unwrapIntWidening(g, m, f.env, san.a)) == iter_b && cn.tag == core::Tag.constant && cn.b == 0 && cn.a == 3 {
                shift_ok = true;
            }
        } else if san.op == core::Op.mul {
            let cnb = m.node(san.b);
            let cna = m.node(san.a);
            if (localRef(m, unwrapIntWidening(g, m, f.env, san.a)) == iter_b && cnb.tag == core::Tag.constant && cnb.b == 0 && cnb.a == 8) ||
                (localRef(m, unwrapIntWidening(g, m, f.env, san.b)) == iter_b && cna.tag == core::Tag.constant && cna.b == 0 && cna.a == 8) {
                shift_ok = true;
            }
        }
        if !shift_ok { return Error.none; }

        // Unwrap optional U8/U32 -> U64 conversion on value operand, then match U8CaseLut.
        let val_id = resolveLeadBind(m, unwrapIntWidening(g, m, f.env, resolveLeadBind(m, shn.a, lbs, lexprs, llen)), lbs, lexprs, llen);
        lut = matchU8CaseLut(g, m, f.env, val_id, false, true);
        if !lut.ok || lut.has_sentinel { return Error.none; }

        let inp_resolved = resolveLeadBind(m, lut.input_id, lbs, lexprs, llen);
        let gok, arr_n, idx_n = matchArrayGet(m, inp_resolved);
        if !gok { return Error.none; }
        let ab = localRef(m, arr_n);
        if ab == 0 { return Error.none; }
        let _, is_cell = withCellType(g, f, ab);
        if is_cell { return Error.none; }
        let av, aok = bindGet(g, f, ab);
        if !aok || !isValidU8BufVal(g, f, av) { return Error.none; }

        var tmp_plan = U8VecPlan { iter_b };
        let iok, oid = matchU8LinearIndex(g, f, m, resolveLeadBind(m, idx_n, lbs, lexprs, llen), tmp_plan);
        if !iok { return Error.none; }
        buf_val = av;
        off_id = oid;
        matched = true;
    }

    if !matched { return Error.none; }

    let sbase, slen, snz, smem, sok = loadU8BufPtrLen(g, f, buf_val);
    if !sok { return Error.none; }
    let actual_mem: u32 = if wasm::singleShotEnabled() { 0 } else { smem };

    recordU8CaseLutFold(g, lut);

    let sstart = local32(g, f);
    if off_id == 0 {
        i32Const(g, 0);
        lset(g, sstart);
    } else {
        let sov, soerr = expr(g, f, off_id);
        if soerr != Error.none { return soerr; }
        lget(g, w(g, sov, 0));
        lset(g, sstart);
    }
    let sptr = local32(g, f);
    lget(g, sbase);
    lget(g, sstart);
    op(g, OP_i32_add);
    lset(g, sptr);

    // Guard: index == 0, 1 <= end_local <= 8, buffer in-bounds, and sptr + 8 <= memory size.
    let mem_bytes = local32(g, f);
    op(g, OP_memory_size);
    uleb(g, actual_mem);
    i32Const(g, 16);
    op(g, OP_i32_shl);
    lset(g, mem_bytes);

    lget(g, index);
    op(g, OP_i32_eqz);
    lget(g, end_local);
    i32Const(g, 1);
    op(g, OP_i32_sub);
    i32Const(g, 8);
    op(g, OP_i32_lt_u);
    op(g, OP_i32_and);
    if snz {
        lget(g, sbase);
        i32Const(g, 0);
        op(g, OP_i32_ne);
        op(g, OP_i32_and);
    }
    if off_id == 0 {
        lget(g, end_local);
        lget(g, slen);
        op(g, OP_i32_le_u);
        op(g, OP_i32_and);
    } else {
        let send_idx = local32(g, f);
        lget(g, sstart);
        lget(g, end_local);
        op(g, OP_i32_add);
        ltee(g, send_idx);
        lget(g, sstart);
        op(g, OP_i32_ge_u);
        op(g, OP_i32_and);
        lget(g, send_idx);
        lget(g, slen);
        op(g, OP_i32_le_u);
        op(g, OP_i32_and);
        lget(g, sptr);
        lget(g, sbase);
        op(g, OP_i32_ge_u);
        op(g, OP_i32_and);
    }
    lget(g, mem_bytes);
    i32Const(g, 8);
    op(g, OP_i32_ge_u);
    op(g, OP_i32_and);
    lget(g, sptr);
    lget(g, mem_bytes);
    i32Const(g, 8);
    op(g, OP_i32_sub);
    op(g, OP_i32_le_u);
    op(g, OP_i32_and);

    let guard_if = open(g, f, OP_if_);
    let lut_locs = initU8CaseLutLocals(g, f, lut, false);
    let xv = local(g, f, VT_v128);
    lget(g, sptr);
    simdMemOpMem(g, SIMD_v128_load64_zero, 0, 0, smem);
    lset(g, xv);

    let cloc = w(g, g.s.vals[iteration.start + word_ci], 0);
    lget(g, cloc);
    emitU8CaseLut(g, lut, lut_locs, xv, false);
    simdLaneOp(g, SIMD_i64x2_extract_lane, 0);
    i64Const(g, -1);
    i32Const(g, 8);
    lget(g, end_local);
    op(g, OP_i32_sub);
    i32Const(g, 3);
    op(g, OP_i32_shl);
    op(g, OP_i64_extend_i32_u);
    op(g, OP_i64_shr_u);
    op(g, OP_i64_and);
    op(g, OP_i64_or);
    lset(g, cloc);

    lget(g, end_local);
    lset(g, index);
    popCheckedArraysAt(f, guard_if);
    close(g, f);
    return Error.none;
}


// Helper: resolves `expr_id` transitively through up to 4 leading `let` bindings in a loop body.
fn resolveLeadBind(m: const Module&, id_in: u32, lbs: const u32[4]&, lexprs: const u32[4]&, llen: i64) -> u32 {
    var id = id_in;
    for _ in 0..4 {
        let r = localRef(m, id);
        if r == 0 { break; }
        var found = false;
        for k in 0..llen {
            if lbs[k] == r {
                id = lexprs[k];
                found = true;
                break;
            }
        }
        if !found { break; }
    }
    return id;
}

fn u8BranchSkipsOrExits(m: const Module&, id: u32, loop_id: u32) -> bool {
    if id == 0 { return false; }
    let n = m.node(id);
    if n.tag == core::Tag.return_ { return true; }
    if n.tag == core::Tag.break_ && n.a == loop_id { return true; }
    if n.tag == core::Tag.suite || n.tag == core::Tag.block_ {
        let ch = m.children(id);
        if ch.len > 0 {
            let last = m.node(ch[ch.len - 1]);
            if last.tag == core::Tag.return_ { return true; }
            if last.tag == core::Tag.break_ && last.a == loop_id { return true; }
        }
    }
    return false;
}

fn simdU8CmpOpcode(op: core::Op) -> u32 {
    match op {
        less => { return SIMD_i8x16_lt_u; },
        less_equal => { return SIMD_i8x16_le_u; },
        greater => { return SIMD_i8x16_gt_u; },
        greater_equal => { return SIMD_i8x16_ge_u; },
        equal => { return SIMD_i8x16_eq; },
        _ => { return SIMD_i8x16_ne; },
    }
}

// Deferred SIMD guard helpers: reduce 2x16B chunks into a single v128 without branching inside the loop.
// Returns true if the guard needs a splatted constant inside the loop (`==` / `!=`).
fn u8DeferredGuardNeedsLoopConst(op: core::Op) -> bool {
    return op == core::Op.equal || op == core::Op.not_equal;
}

fn emitU8DeferredGuardInit(g: Generator&, op: core::Op, v_guard: u32) {
    let init_b: u8 = if op == core::Op.less || op == core::Op.less_equal { 0xff } else { 0 };
    emitV128ConstByteSplat(g, init_b);
    lset(g, v_guard);
}

fn emitU8DeferredGuardAccum2(g: Generator&, op: core::Op, v_guard: u32, vraw0: u32, vraw1: u32, g_splat_v: u32) {
    if op == core::Op.less || op == core::Op.less_equal {
        lget(g, v_guard);
        lget(g, vraw0); lget(g, vraw1); simdOp(g, SIMD_i8x16_min_u);
        simdOp(g, SIMD_i8x16_min_u);
        lset(g, v_guard);
    } else if op == core::Op.greater || op == core::Op.greater_equal {
        lget(g, v_guard);
        lget(g, vraw0); lget(g, vraw1); simdOp(g, SIMD_i8x16_max_u);
        simdOp(g, SIMD_i8x16_max_u);
        lset(g, v_guard);
    } else {
        let cop = simdU8CmpOpcode(op);
        lget(g, v_guard);
        lget(g, vraw0); lget(g, g_splat_v); simdOp(g, cop);
        lget(g, vraw1); lget(g, g_splat_v); simdOp(g, cop);
        simdOp(g, SIMD_v128_or);
        simdOp(g, SIMD_v128_or);
        lset(g, v_guard);
    }
}

// Leaves an i32 (1 = guard triggered, 0 = safe) on the Wasm stack.
fn emitU8DeferredGuardTriggered(g: Generator&, op: core::Op, guard_const: u8, v_guard: u32) {
    lget(g, v_guard);
    if !u8DeferredGuardNeedsLoopConst(op) {
        emitV128ConstByteSplat(g, guard_const);
        simdOp(g, simdU8CmpOpcode(op));
    }
    simdOp(g, SIMD_v128_any_true);
}

// Matches `arr[i]` (offset = 0) or `arr[i - 1]` (offset = -1).
fn matchU8ArrIdxOrPrev(g: const Generator&, f: const Fn&, m: const Module&, id: u32, iter_b: u32) -> bool, u32, Val, i32 {
    let gok, arr_n, idx_n = matchArrayGet(m, id);
    if !gok { return false, 0, neverVal(), 0; }
    let ab = localRef(m, arr_n);
    if ab == 0 { return false, 0, neverVal(), 0; }
    let _, icell = withCellType(g, f, ab);
    if icell { return false, 0, neverVal(), 0; }
    let av, aok = bindGet(g, f, ab);
    if !aok || !isValidU8BufVal(g, f, av) { return false, 0, neverVal(), 0; }
    if localRef(m, idx_n) == iter_b {
        return true, ab, av, 0;
    }
    let in_ = m.node(idx_n);
    if isScalarOrAssocOp(in_) && in_.op == core::Op.sub &&
        localRef(m, in_.a) == iter_b &&
        m.node(in_.b).tag == core::Tag.constant && m.node(in_.b).a == 1 && m.node(in_.b).b == 0 {
        return true, ab, av, -1;
    }
    return false, 0, neverVal(), 0;
}

// Matches `x := x + 1` on a carry binding.
fn matchCarryInc1(m: const Module&, stmt_id: u32, iter_b: u32, back_b: u32) -> bool {
    let sn = m.node(stmt_id);
    if sn.tag != core::Tag.bind || sn.c >= 2 || sn.a != back_b { return false; }
    let en = m.node(sn.b);
    if !isScalarOrAssocOp(en) || en.op != core::Op.add { return false; }
    var one_id: u32 = 0;
    if localRef(m, en.a) == iter_b { one_id = en.b; }
    else if localRef(m, en.b) == iter_b { one_id = en.a; }
    return one_id != 0 && m.node(one_id).tag == core::Tag.constant && m.node(one_id).a == 1 && m.node(one_id).b == 0;
}

// Matches a U8 min/max update on a carry binding (`red_iter`/`red_back`).
// Returns (kind: 0=none, 1=max, 2=min; candidate_expr; min_max_target).
fn matchU8MinMaxStmt(
    g: const Generator&,
    m: const Module&,
    stmt_id: u32,
    red_iter: u32,
    red_back: u32,
    lbs: const u32[4]&,
    lexprs: const u32[4]&,
    llen: i64,
) -> u8, u32, BindingRef {
    var empty_t = BindingRef { unit: 0, binding: 0 };
    let bn = m.node(stmt_id);
    if bn.tag == core::Tag.bind && bn.c < 2 && bn.a == red_back {
        let k2, a0, a1, mt = matchMinMax2(g, m, bn.b);
        if k2 != 0 {
            if localRef(m, a0) == red_iter { return k2, resolveLeadBind(m, a1, lbs, lexprs, llen), mt; }
            if localRef(m, a1) == red_iter { return k2, resolveLeadBind(m, a0, lbs, lexprs, llen), mt; }
        } else if m.node(bn.b).tag == core::Tag.if_value {
            let vn = m.node(bn.b);
            let cn = m.node(vn.a);
            if isScalarOrAssocOp(cn) {
                let c_a = resolveLeadBind(m, cn.a, lbs, lexprs, llen);
                let c_b = resolveLeadBind(m, cn.b, lbs, lexprs, llen);
                let t_v = resolveLeadBind(m, vn.b, lbs, lexprs, llen);
                let e_v = resolveLeadBind(m, vn.c, lbs, lexprs, llen);
                var elem_e: u32 = 0;
                var elem_left = false;
                if localRef(m, cn.b) == red_iter { elem_e = c_a; elem_left = true; }
                else if localRef(m, cn.a) == red_iter { elem_e = c_b; elem_left = false; }
                if elem_e != 0 {
                    if t_v == elem_e && localRef(m, vn.c) == red_iter {
                        if (elem_left && (cn.op == core::Op.greater || cn.op == core::Op.greater_equal)) ||
                           (!elem_left && (cn.op == core::Op.less || cn.op == core::Op.less_equal)) {
                            return 1, elem_e, empty_t;
                        }
                        if (elem_left && (cn.op == core::Op.less || cn.op == core::Op.less_equal)) ||
                           (!elem_left && (cn.op == core::Op.greater || cn.op == core::Op.greater_equal)) {
                            return 2, elem_e, empty_t;
                        }
                    } else if localRef(m, vn.b) == red_iter && e_v == elem_e {
                        if (elem_left && (cn.op == core::Op.less || cn.op == core::Op.less_equal)) ||
                           (!elem_left && (cn.op == core::Op.greater || cn.op == core::Op.greater_equal)) {
                            return 1, elem_e, empty_t;
                        }
                        if (elem_left && (cn.op == core::Op.greater || cn.op == core::Op.greater_equal)) ||
                           (!elem_left && (cn.op == core::Op.less || cn.op == core::Op.less_equal)) {
                            return 2, elem_e, empty_t;
                        }
                    }
                }
            }
        }
    } else if bn.tag == core::Tag.if_stmt && bn.c == 0 {
        let tbn = unwrapSingleBody(m, bn.b);
        if tbn != 0 && m.node(tbn).tag == core::Tag.bind && m.node(tbn).c < 2 {
            let tn = m.node(tbn);
            let merges = m.branchMerges(stmt_id);
            if merges.len == 1 && merges[0].result == red_back && merges[0].else_binding == red_iter && merges[0].then_binding == tn.a {
                let cn = m.node(bn.a);
                if isScalarOrAssocOp(cn) {
                    let c_a = resolveLeadBind(m, cn.a, lbs, lexprs, llen);
                    let c_b = resolveLeadBind(m, cn.b, lbs, lexprs, llen);
                    let t_v = resolveLeadBind(m, tn.b, lbs, lexprs, llen);
                    var elem_e: u32 = 0;
                    var elem_left = false;
                    if localRef(m, cn.b) == red_iter { elem_e = c_a; elem_left = true; }
                    else if localRef(m, cn.a) == red_iter { elem_e = c_b; elem_left = false; }
                    if elem_e != 0 && t_v == elem_e {
                        if (elem_left && (cn.op == core::Op.greater || cn.op == core::Op.greater_equal)) ||
                           (!elem_left && (cn.op == core::Op.less || cn.op == core::Op.less_equal)) {
                            return 1, elem_e, empty_t;
                        }
                        if (elem_left && (cn.op == core::Op.less || cn.op == core::Op.less_equal)) ||
                           (!elem_left && (cn.op == core::Op.greater || cn.op == core::Op.greater_equal)) {
                            return 2, elem_e, empty_t;
                        }
                    }
                }
            }
        }
    }
    return 0, 0, empty_t;
}

// Matches a current-byte expression (`c` for `for c in arr:` or `arr[i]` for `for i in start..end:`).
// Returns (ok, use_lut, lut, arr_binding, arr_val).
fn matchU8CurElemOrLut(
    g: const Generator&,
    f: const Fn&,
    m: const Module&,
    expr_in: u32,
    is_array: bool,
    source: Val,
    iter_b: u32,
    lbs: const u32[4]&,
    lexprs: const u32[4]&,
    llen: i64,
    allow_raw: bool,
    force_sentinel: bool = false,
) -> bool, bool, U8CaseLut, u32, Val {
    var empty_lut = U8CaseLut {};
    let expr_u = unwrapU8Widening(g, m, f.env, expr_in);
    let expr_id = resolveLeadBind(m, expr_u, lbs, lexprs, llen);
    let cand_lut = matchU8CaseLut(g, m, f.env, expr_id, force_sentinel);
    if cand_lut.ok {
        let raw_inp = resolveLeadBind(m, cand_lut.input_id, lbs, lexprs, llen);
        if is_array && localRef(m, raw_inp) == iter_b {
            return true, true, cand_lut, 0, source;
        }
        if !is_array {
            let iok, ab, av, ioff = matchU8ArrIdxOrPrev(g, f, m, raw_inp, iter_b);
            if iok && ioff == 0 {
                return true, true, cand_lut, ab, av;
            }
        }
    }
    if allow_raw {
        let raw_u = unwrapU8Widening(g, m, f.env, expr_id);
        let raw_e = resolveLeadBind(m, raw_u, lbs, lexprs, llen);
        let rty, rok = lowerInEnv(g, m, m.typeOf(raw_e), f.env);
        if rok && tagOf(g, rty) == wasmty::Tag.u8_ {
            if is_array && localRef(m, raw_e) == iter_b {
                return true, false, empty_lut, 0, source;
            }
            if !is_array {
                let iok, ab, av, ioff = matchU8ArrIdxOrPrev(g, f, m, raw_e, iter_b);
                if iok && ioff == 0 {
                    return true, false, empty_lut, ab, av;
                }
            }
        }
    }
    return false, false, empty_lut, 0, neverVal();
}

// 32-byte/iter (2x unrolled) + 16-byte cleanup U8 auto-vectorizer:
//   Pattern A (mode 1/2): `[if c <op> K: skip/exit] best := min/max self ([lut] c) [; count += 1]`
//   Pattern B (mode 3):   `[if c <op> K: skip/exit] if [lut] arr[i] <cmp> [lut] arr[i - 1]: count += 1`
//   Pattern C (mode 4):   `[if c <op> K: skip/exit] let r = [lut] c; if r <cmp> last: count += 1; last := r`
fn tryEmitU8CaseAndAdjacentLoop(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: SpanVals,
    carry_in_place: const bool[64]&,
    index: u32,
    end_local: u32,
    source: Val = neverVal(),
    ptr_view: bool = false,
) -> Error {
    if mayFork(g, f) { return Error.none; }
    let is_array = info.kind == core::LoopKind.array;
    if (!is_array && info.kind != core::LoopKind.range) || info.pattern == 0 || info.body == 0 {
        return Error.none;
    }
    if is_array && !isValidU8BufVal(g, f, source) {
        return Error.none;
    }

    var iter_b: u32 = 0;
    var red_ci: i64 = -1;
    var red_tag = wasmty::Tag.unit;
    var aux_ci: i64 = -1; // mode 1/2: element counter carry; mode 4: lag-1 state carry
    var aux_tag = wasmty::Tag.unit;
    var arr_val = neverVal();
    var body_arr_b: u32 = 0;
    var mode: u8 = 0; // 1 = case max, 2 = case min, 3 = adjacent-pair count, 4 = lag-1 carry count
    var adj_cmp_op = core::Op.none;
    var use_lut = false;
    var lut_a = U8CaseLut {};
    var lut_b = U8CaseLut {};
    var has_lut_b = false;
    var mm_target = BindingRef { unit: 0, binding: 0 };
    var has_guard = false;
    var guard_op = core::Op.none;
    var guard_const: u8 = 0;
    var guard_subsumed = false;
    var match_elem_expr: u32 = 0;
    var match_elem_expr_b: u32 = 0;

    {
        let m .= g.units[f.unit - 1];
        let pat = m.pattern(info.pattern);
        if pat.tag != core::PatternTag.bind { return Error.none; }
        iter_b = pat.a;

        let carries = m.loopCarries(loop_id);
        if carries.len == 0 || carries.len > 64 { return Error.none; }
        var active_ci: i64[2] = [-1; 2];
        var active_tag: wasmty::Tag[2] = [wasmty::Tag.unit; 2];
        var active_len: i64 = 0;
        for carry, ci in carries {
            if carry_in_place[ci] { continue; }
            if active_len >= 2 { return Error.none; }
            let _, icell = withCellType(g, f, carry.iteration);
            if icell { return Error.none; }
            let ct = tagOf(g, g.s.vals[iteration.start + ci].ty);
            if ct != wasmty::Tag.u8_ && ct != wasmty::Tag.u32_ && ct != wasmty::Tag.u64_ {
                return Error.none;
            }
            active_ci[active_len] = ci;
            active_tag[active_len] = ct;
            active_len += 1;
        }
        if active_len == 0 { return Error.none; }

        var stmts: u32[8] = [0; 8];
        var stmts_len: i64 = 0;
        let bn_root = m.node(info.body);
        if bn_root.tag == core::Tag.suite || bn_root.tag == core::Tag.block_ {
            let ch = m.children(info.body);
            if ch.len == 0 || ch.len > 8 { return Error.none; }
            for si in 0..ch.len { stmts[si] = ch[si]; }
            stmts_len = ch.len;
        } else {
            stmts[0] = info.body;
            stmts_len = 1;
        }

        var lbs: u32[4] = [0; 4];
        var lexprs: u32[4] = [0; 4];
        var llen: i64 = 0;
        var upd_stmts: u32[2] = [0; 2];
        var upd_len: i64 = 0;
        var guard_arr_b: u32 = 0;

        for si in 0..stmts_len {
            let sid = stmts[si];
            let sn = m.node(sid);
            var is_carry_back = false;
            if sn.tag == core::Tag.bind && sn.c < 2 {
                for ai in 0..active_len {
                    if sn.a == carries[active_ci[ai]].backedge { is_carry_back = true; break; }
                }
            }
            if sn.tag == core::Tag.bind && sn.c == 0 && !is_carry_back && m.binding(sn.a).scheme.variables.len == 0 {
                if llen >= 4 { return Error.none; }
                // Ensure leading `let` is pure (either current/prev byte or a total U8 case LUT).
                let l_u = unwrapU8Widening(g, m, f.env, sn.b);
                let l_r = resolveLeadBind(m, l_u, lbs, lexprs, llen);
                var l_ok = is_array && localRef(m, l_r) == iter_b;
                if !l_ok && !is_array {
                    let iok, _, _, _ = matchU8ArrIdxOrPrev(g, f, m, l_r, iter_b);
                    l_ok = iok;
                }
                if !l_ok {
                    let cl = matchU8CaseLut(g, m, f.env, l_r);
                    if cl.ok {
                        let cinp = resolveLeadBind(m, cl.input_id, lbs, lexprs, llen);
                        if is_array && localRef(m, cinp) == iter_b { l_ok = true; }
                        else if !is_array {
                            let iok, _, _, _ = matchU8ArrIdxOrPrev(g, f, m, cinp, iter_b);
                            l_ok = iok;
                        }
                    }
                }
                if !l_ok { return Error.none; }
                lbs[llen] = sn.a;
                lexprs[llen] = sn.b;
                llen += 1;
            } else if !has_guard && upd_len == 0 && sn.tag == core::Tag.if_stmt && sn.c == 0 &&
                u8BranchSkipsOrExits(m, sn.b, loop_id) && m.branchMerges(sid).len == 0 {
                let cn = m.node(sn.a);
                if !isScalarOrAssocOp(cn) ||
                    !(cn.op == core::Op.less || cn.op == core::Op.less_equal ||
                      cn.op == core::Op.greater || cn.op == core::Op.greater_equal ||
                      cn.op == core::Op.equal || cn.op == core::Op.not_equal) {
                    return Error.none;
                }
                var g_elem: u32 = 0;
                var g_k: u32 = 0;
                var g_op = cn.op;
                if m.node(cn.b).tag == core::Tag.constant && m.node(cn.b).b == 0 && m.node(cn.b).a <= 255 {
                    g_elem = cn.a;
                    g_k = m.node(cn.b).a;
                } else if m.node(cn.a).tag == core::Tag.constant && m.node(cn.a).b == 0 && m.node(cn.a).a <= 255 {
                    g_elem = cn.b;
                    g_k = m.node(cn.a).a;
                    g_op = flipU8CmpOp(g_op);
                } else {
                    return Error.none;
                }
                let ge = resolveLeadBind(m, unwrapU8Widening(g, m, f.env, g_elem), lbs, lexprs, llen);
                let gty, gok = lowerInEnv(g, m, m.typeOf(ge), f.env);
                if !gok || tagOf(g, gty) != wasmty::Tag.u8_ { return Error.none; }
                if is_array {
                    if localRef(m, ge) != iter_b { return Error.none; }
                } else {
                    let iok, ab, _, ioff = matchU8ArrIdxOrPrev(g, f, m, ge, iter_b);
                    if !iok || ioff != 0 { return Error.none; }
                    guard_arr_b = ab;
                }
                has_guard = true;
                guard_op = g_op;
                guard_const = g_k as u8;
            } else {
                if upd_len >= 2 { return Error.none; }
                upd_stmts[upd_len] = sid;
                upd_len += 1;
            }
        }

        if active_len == 1 && upd_len == 1 {
            red_ci = active_ci[0];
            red_tag = active_tag[0];
            let red_iter = carries[red_ci].iteration;
            let red_back = carries[red_ci].backedge;
            let body_id = upd_stmts[0];

            // Try Pattern A: case-mapped or direct U8 min/max.
            if red_tag == wasmty::Tag.u8_ || red_tag == wasmty::Tag.u32_ {
                let mm_kind, mm_cand_expr, mt = matchU8MinMaxStmt(g, m, body_id, red_iter, red_back, lbs, lexprs, llen);
                if mm_kind != 0 && mm_cand_expr != 0 {
                    let ok_e, ul, cl, ab, av = matchU8CurElemOrLut(g, f, m, mm_cand_expr, is_array, source, iter_b, lbs, lexprs, llen, red_tag == wasmty::Tag.u8_);
                    if ok_e && (!has_guard || is_array || guard_arr_b == ab) {
                        mode = mm_kind;
                        use_lut = ul;
                        lut_a = cl;
                        body_arr_b = ab;
                        arr_val = av;
                        mm_target = mt;
                        match_elem_expr = mm_cand_expr;
                    }
                }
            }

            // Try Pattern B: adjacent-pair comparison count (`arr[i] <cmp> arr[i - 1]`).
            if mode == 0 && !is_array && (red_tag == wasmty::Tag.u32_ || red_tag == wasmty::Tag.u64_) {
                let bn = m.node(body_id);
                if bn.tag == core::Tag.if_stmt && bn.c == 0 {
                    let tbn = unwrapSingleBody(m, bn.b);
                    if tbn != 0 && m.node(tbn).tag == core::Tag.bind && m.node(tbn).c < 2 {
                        let tn = m.node(tbn);
                        let merges = m.branchMerges(body_id);
                        if merges.len == 1 && merges[0].result == red_back && merges[0].else_binding == red_iter && merges[0].then_binding == tn.a &&
                            matchCarryInc1(m, tbn, red_iter, tn.a) {
                            let cn = m.node(bn.a);
                            if isScalarOrAssocOp(cn) &&
                                (cn.op == core::Op.less || cn.op == core::Op.less_equal ||
                                 cn.op == core::Op.greater || cn.op == core::Op.greater_equal ||
                                 cn.op == core::Op.equal || cn.op == core::Op.not_equal) {
                                let lhs = resolveLeadBind(m, unwrapU8Widening(g, m, f.env, cn.a), lbs, lexprs, llen);
                                let rhs = resolveLeadBind(m, unwrapU8Widening(g, m, f.env, cn.b), lbs, lexprs, llen);
                                let lok, lab, lav, loff = matchU8ArrIdxOrPrev(g, f, m, lhs, iter_b);
                                let rok, rab, _, roff = matchU8ArrIdxOrPrev(g, f, m, rhs, iter_b);
                                if lok && rok && lab == rab && ((loff == 0 && roff == -1) || (loff == -1 && roff == 0)) &&
                                    (!has_guard || guard_arr_b == lab) {
                                    mode = 3;
                                    use_lut = false;
                                    body_arr_b = lab;
                                    arr_val = lav;
                                    adj_cmp_op = if loff == -1 { flipU8CmpOp(cn.op) } else { cn.op };
                                } else {
                                    let la = matchU8CaseLut(g, m, f.env, lhs);
                                    let lb = matchU8CaseLut(g, m, f.env, rhs);
                                    if u8CaseLutEqual(la, lb) {
                                        let in_a = resolveLeadBind(m, la.input_id, lbs, lexprs, llen);
                                        let in_b = resolveLeadBind(m, lb.input_id, lbs, lexprs, llen);
                                        let iok_a, ab_a, av_a, off_a = matchU8ArrIdxOrPrev(g, f, m, in_a, iter_b);
                                        let iok_b, ab_b, _, off_b = matchU8ArrIdxOrPrev(g, f, m, in_b, iter_b);
                                        if iok_a && iok_b && ab_a == ab_b && ((off_a == 0 && off_b == -1) || (off_a == -1 && off_b == 0)) &&
                                            (!has_guard || guard_arr_b == ab_a) {
                                            mode = 3;
                                            use_lut = true;
                                            lut_a = la;
                                            lut_b = lb;
                                            has_lut_b = true;
                                            body_arr_b = ab_a;
                                            arr_val = av_a;
                                            adj_cmp_op = if off_a == -1 { flipU8CmpOp(cn.op) } else { cn.op };
                                            match_elem_expr = lhs;
                                            match_elem_expr_b = rhs;
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        } else if active_len == 2 && upd_len == 2 {
            // Try Pattern A + auxiliary counter (`best := min/max self cur; count := self + 1` in either order).
            for perm in 0..2 {
                if mode != 0 { break; }
                let ci_best = active_ci[perm];
                let ci_cnt = active_ci[1 - perm];
                let t_best = active_tag[perm];
                let t_cnt = active_tag[1 - perm];
                if (t_best != wasmty::Tag.u8_ && t_best != wasmty::Tag.u32_) ||
                   (t_cnt != wasmty::Tag.u32_ && t_cnt != wasmty::Tag.u64_) {
                    continue;
                }
                for uperm in 0..2 {
                    let s_best = upd_stmts[uperm];
                    let s_cnt = upd_stmts[1 - uperm];
                    if !matchCarryInc1(m, s_cnt, carries[ci_cnt].iteration, carries[ci_cnt].backedge) { continue; }
                    let mm_kind, mm_cand_expr, mt = matchU8MinMaxStmt(g, m, s_best, carries[ci_best].iteration, carries[ci_best].backedge, lbs, lexprs, llen);
                    if mm_kind != 0 && mm_cand_expr != 0 {
                        let ok_e, ul, cl, ab, av = matchU8CurElemOrLut(g, f, m, mm_cand_expr, is_array, source, iter_b, lbs, lexprs, llen, t_best == wasmty::Tag.u8_);
                        if ok_e && (!has_guard || is_array || guard_arr_b == ab) {
                            mode = mm_kind;
                            red_ci = ci_best;
                            red_tag = t_best;
                            aux_ci = ci_cnt;
                            aux_tag = t_cnt;
                            use_lut = ul;
                            lut_a = cl;
                            body_arr_b = ab;
                            arr_val = av;
                            mm_target = mt;
                            match_elem_expr = mm_cand_expr;
                            break;
                        }
                    }
                }
            }

            // Try Pattern C (mode 4): Lag-1 carry adjacent comparison count:
            //   `if cur <cmp> lag: count := self + 1; lag := cur`
            if mode == 0 {
                for perm in 0..2 {
                    if mode != 0 { break; }
                    let ci_cnt = active_ci[perm];
                    let ci_lag = active_ci[1 - perm];
                    let t_cnt = active_tag[perm];
                    let t_lag = active_tag[1 - perm];
                    if (t_cnt != wasmty::Tag.u32_ && t_cnt != wasmty::Tag.u64_) ||
                       (t_lag != wasmty::Tag.u8_ && t_lag != wasmty::Tag.u32_) {
                        continue;
                    }
                    let cnt_iter = carries[ci_cnt].iteration;
                    let cnt_back = carries[ci_cnt].backedge;
                    let lag_iter = carries[ci_lag].iteration;
                    let lag_back = carries[ci_lag].backedge;

                    let if_sid = upd_stmts[0];
                    let lag_sid = upd_stmts[1];
                    let bn = m.node(if_sid);
                    let ln = m.node(lag_sid);
                    if bn.tag != core::Tag.if_stmt || bn.c != 0 { continue; }
                    if ln.tag != core::Tag.bind || ln.c >= 2 || ln.a != lag_back { continue; }
                    let tbn = unwrapSingleBody(m, bn.b);
                    if tbn == 0 || m.node(tbn).tag != core::Tag.bind || m.node(tbn).c >= 2 { continue; }
                    let tn = m.node(tbn);
                    let merges = m.branchMerges(if_sid);
                    if merges.len != 1 || merges[0].result != cnt_back || merges[0].else_binding != cnt_iter || merges[0].then_binding != tn.a { continue; }
                    if !matchCarryInc1(m, tbn, cnt_iter, tn.a) { continue; }

                    let cn = m.node(bn.a);
                    if !isScalarOrAssocOp(cn) ||
                        !(cn.op == core::Op.less || cn.op == core::Op.less_equal ||
                          cn.op == core::Op.greater || cn.op == core::Op.greater_equal ||
                          cn.op == core::Op.equal || cn.op == core::Op.not_equal) {
                        continue;
                    }
                    var cmp_cur_raw: u32 = 0;
                    var cmp_op = cn.op;
                    if localRef(m, cn.b) == lag_iter {
                        cmp_cur_raw = cn.a;
                    } else if localRef(m, cn.a) == lag_iter {
                        cmp_cur_raw = cn.b;
                        cmp_op = flipU8CmpOp(cmp_op);
                    } else {
                        continue;
                    }
                    let cmp_cur = resolveLeadBind(m, unwrapU8Widening(g, m, f.env, cmp_cur_raw), lbs, lexprs, llen);
                    let lag_rhs = resolveLeadBind(m, unwrapU8Widening(g, m, f.env, ln.b), lbs, lexprs, llen);
                    if cmp_cur != lag_rhs { continue; }
                    let ok_e, ul, cl, ab, av = matchU8CurElemOrLut(g, f, m, cmp_cur, is_array, source, iter_b, lbs, lexprs, llen, true);
                    if ok_e && (!has_guard || is_array || guard_arr_b == ab) {
                        mode = 4;
                        red_ci = ci_cnt;
                        red_tag = t_cnt;
                        aux_ci = ci_lag;
                        aux_tag = t_lag;
                        use_lut = ul;
                        lut_a = cl;
                        body_arr_b = ab;
                        arr_val = av;
                        adj_cmp_op = cmp_op;
                        match_elem_expr = cmp_cur;
                    }
                }
            }
        }

        // If we have a leading guard and a LUT whose explicit keys all pass the guard
        // (and fit in 0..=127), enable sentinel mode on the LUT so `bitmask(r) == 0xffff`
        // verifies both LUT membership and the guard with zero extra instructions!
        if mode != 0 && has_guard && use_lut && lut_a.max_val <= 127 && lutKeysSafeForGuard(lut_a, guard_op, guard_const) {
            if !lut_a.has_sentinel {
                let sl = matchU8CaseLut(g, m, f.env, match_elem_expr, true);
                if sl.ok && sl.has_sentinel {
                    lut_a = sl;
                    if has_lut_b && match_elem_expr_b != 0 {
                        let slb = matchU8CaseLut(g, m, f.env, match_elem_expr_b, true);
                        if slb.ok && slb.has_sentinel { lut_b = slb; }
                    }
                    guard_subsumed = true;
                }
            } else {
                guard_subsumed = true;
            }
        }
    }

    if mode == 0 { return Error.none; }

    // For min/max over a multi-table/hash small-domain LUT with a unique global-extremum key
    // (e.g. 'o' -> 1 with all other 255 bytes >= 1), an absorbing-key scan checks only raw bytes
    // (`eq(c, best_key)` + optional deferred guard) with zero LUT tables or swizzles!
    var use_absorbing_minmax = false;
    var absorb_key: u8 = 0;
    var absorb_val: u8 = 0;
    if (mode == 1 || mode == 2) && use_lut && (lut_a.two_tables || lut_a.hash_mode) && lut_a.distinct_keys <= 8 {
        if mode == 1 && lut_a.has_unique_max && (!has_guard || !byteTriggersU8Guard(lut_a.max_val_key, guard_op, guard_const)) {
            use_absorbing_minmax = true;
            absorb_key = lut_a.max_val_key;
            absorb_val = lut_a.global_max_val;
        } else if mode == 2 && lut_a.has_unique_min && (!has_guard || !byteTriggersU8Guard(lut_a.min_val_key, guard_op, guard_const)) {
            use_absorbing_minmax = true;
            absorb_key = lut_a.min_val_key;
            absorb_val = lut_a.global_min_val;
        }
    }

    let signed_cmp_safe = (mode == 3 || mode == 4) && use_lut &&
        (lut_a.has_sentinel || (lut_a.max_val <= 127 && lut_a.default_val <= 127));
    let use_packed_lut = (mode == 3 || mode == 4) && use_lut && lut_a.has_sentinel && lut_a.packed_ok &&
        (mode == 3 || (adj_cmp_op != core::Op.equal && adj_cmp_op != core::Op.not_equal));

    if mm_target.binding != 0 { g.recordInlined(mm_target.unit, mm_target.binding); }
    var lut_locs = U8CaseLutLocals {};
    if use_lut {
        recordU8CaseLutFold(g, lut_a);
        if has_lut_b { recordU8CaseLutFold(g, lut_b); }
        if !use_absorbing_minmax && !use_packed_lut {
            lut_locs = initU8CaseLutLocals(g, f, lut_a, false);
        }
    }

    var arr_base: u32 = 0;
    var arr_len: u32 = 0;
    var need_nz = false;
    var arr_mem: u32 = 0;
    if ptr_view && is_array {
        arr_mem = 1;
    } else {
        let ab, al, nz, am, buf_ok = loadU8BufPtrLen(g, f, arr_val);
        if !buf_ok { return Error.none; }
        arr_base = ab;
        arr_len = al;
        need_nz = nz;
        arr_mem = am;
    }

    // Entry guard: end_local > index && (end_local - index) >= 32 [&& bounds/mode checks].
    let avail_n = local32(g, f);
    lget(g, end_local); lget(g, index); op(g, OP_i32_sub); ltee(g, avail_n);
    i32Const(g, 32); op(g, OP_i32_ge_u);
    lget(g, end_local); lget(g, index); op(g, OP_i32_gt_u); op(g, OP_i32_and);
    if !(ptr_view && is_array) {
        lget(g, end_local); lget(g, arr_len); op(g, OP_i32_le_u); op(g, OP_i32_and);
    }
    if mode == 3 {
        lget(g, index); i32Const(g, 1); op(g, OP_i32_ge_u); op(g, OP_i32_and);
    }
    if mode == 4 {
        let lag_loc_g = w(g, g.s.vals[iteration.start + aux_ci], 0);
        if use_packed_lut {
            lget(g, lag_loc_g); i32Const(g, (127 >> (lut_a.packed_shift as u32)) as u32); op(g, OP_i32_le_u); op(g, OP_i32_and);
        } else if signed_cmp_safe {
            lget(g, lag_loc_g); i32Const(g, 127); op(g, OP_i32_le_u); op(g, OP_i32_and);
        } else if aux_tag == wasmty::Tag.u32_ {
            lget(g, lag_loc_g); i32Const(g, 255); op(g, OP_i32_le_u); op(g, OP_i32_and);
        }
    }
    if need_nz {
        lget(g, arr_base); i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_and);
    }
    let guard_if = open(g, f, OP_if_);

    let cloc = w(g, g.s.vals[iteration.start + red_ci], 0);
    let simd_n = local32(g, f);
    lget(g, avail_n); i32Const(g, 0xffffffe0); op(g, OP_i32_and); lset(g, simd_n);

    let ptr = local32(g, f);
    var init_ptr = index;
    if ptr_view && is_array {
        lget(g, index); lset(g, ptr);
    } else {
        init_ptr = local32(g, f);
        lget(g, arr_base); lget(g, index); op(g, OP_i32_add); ltee(g, init_ptr); lset(g, ptr);
    }
    let vec_end = local32(g, f);
    lget(g, ptr); lget(g, simd_n); op(g, OP_i32_add); lset(g, vec_end);

    let need_explicit_guard = has_guard && (use_absorbing_minmax || !guard_subsumed);
    var g_splat_v: u32 = 0;
    if need_explicit_guard && u8DeferredGuardNeedsLoopConst(guard_op) {
        g_splat_v = local(g, f, VT_v128);
        emitV128ConstByteSplat(g, guard_const);
        lset(g, g_splat_v);
    }

    if use_absorbing_minmax {
        // Pattern A (fast path): 32 B/iter absorbing-key scan (zero LUTs, zero branches in loop).
        let v_key = local(g, f, VT_v128);
        emitV128ConstByteSplat(g, absorb_key);
        lset(g, v_key);
        let v_hit = local(g, f, VT_v128);
        v128Const4(g, 0);
        lset(g, v_hit);
        var v_guard: u32 = 0;
        if need_explicit_guard {
            v_guard = local(g, f, VT_v128);
            emitU8DeferredGuardInit(g, guard_op, v_guard);
        }
        let vraw0 = local(g, f, VT_v128);
        let vraw1 = local(g, f, VT_v128);

        let a_top = open(g, f, OP_loop);
        lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 0, arr_mem); lset(g, vraw0);
        lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 16, arr_mem); lset(g, vraw1);
        if need_explicit_guard {
            emitU8DeferredGuardAccum2(g, guard_op, v_guard, vraw0, vraw1, g_splat_v);
        }
        lget(g, v_hit);
        lget(g, vraw0); lget(g, v_key); simdOp(g, SIMD_i8x16_eq);
        lget(g, vraw1); lget(g, v_key); simdOp(g, SIMD_i8x16_eq);
        simdOp(g, SIMD_v128_or);
        simdOp(g, SIMD_v128_or);
        lset(g, v_hit);
        lget(g, ptr); i32Const(g, 32); op(g, OP_i32_add); ltee(g, ptr);
        lget(g, vec_end); op(g, OP_i32_lt_u); br(g, f, OP_br_if, a_top);
        close(g, f);

        // Commit iff absorb_key was hit AND guard did not trigger.
        lget(g, v_hit); simdOp(g, SIMD_v128_any_true);
        if need_explicit_guard {
            emitU8DeferredGuardTriggered(g, guard_op, guard_const, v_guard);
            op(g, OP_i32_eqz);
            op(g, OP_i32_and);
        }
        let ok_if = open(g, f, OP_if_);
        i32Const(g, absorb_val as u32);
        lget(g, cloc);
        i32Const(g, absorb_val as u32);
        lget(g, cloc);
        op(g, if mode == 1 { OP_i32_gt_u } else { OP_i32_lt_u });
        op(g, OP_select);
        lset(g, cloc);
        if aux_ci >= 0 {
            let aux_loc = w(g, g.s.vals[iteration.start + aux_ci], 0);
            lget(g, aux_loc);
            lget(g, simd_n);
            if aux_tag == wasmty::Tag.u64_ {
                op(g, OP_i64_extend_i32_u);
                op(g, OP_i64_add);
            } else {
                op(g, OP_i32_add);
            }
            lset(g, aux_loc);
        }
        if ptr_view && is_array {
            lget(g, vec_end); lset(g, index);
        } else {
            lget(g, index); lget(g, simd_n); op(g, OP_i32_add); lset(g, index);
        }
        popCheckedArraysAt(f, ok_if);
        close(g, f);
    } else if mode == 1 || mode == 2 {
        // Pattern A (general): 32 B/iter (2x unrolled) branchless inner loop with deferred guard/sentinel.
        let vop = if mode == 1 { SIMD_i8x16_max_u } else { SIMD_i8x16_min_u };
        let vbest = local(g, f, VT_v128);
        let init_b: u8 = if mode == 1 { 0 } else { 0xff };
        emitV128ConstByteSplat(g, init_b);
        lset(g, vbest);
        let vraw0 = local(g, f, VT_v128);
        let vraw1 = local(g, f, VT_v128);
        var vmap0: u32 = 0;
        var vmap1: u32 = 0;
        if use_lut {
            vmap0 = local(g, f, VT_v128);
            vmap1 = local(g, f, VT_v128);
        }
        var v_guard: u32 = 0;
        if need_explicit_guard {
            v_guard = local(g, f, VT_v128);
            emitU8DeferredGuardInit(g, guard_op, v_guard);
        }
        var v_valid: u32 = 0;
        if use_lut && lut_a.has_sentinel {
            v_valid = local(g, f, VT_v128);
            emitV128ConstByteSplat(g, 0xff);
            lset(g, v_valid);
        }

        let r_top = open(g, f, OP_loop);
        lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 0, arr_mem); lset(g, vraw0);
        lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 16, arr_mem); lset(g, vraw1);
        if need_explicit_guard {
            emitU8DeferredGuardAccum2(g, guard_op, v_guard, vraw0, vraw1, g_splat_v);
        }
        if use_lut {
            emitU8CaseLut(g, lut_a, lut_locs, vraw0, false); lset(g, vmap0);
            emitU8CaseLut(g, lut_a, lut_locs, vraw1, false); lset(g, vmap1);
            if lut_a.has_sentinel {
                lget(g, v_valid);
                lget(g, vmap0); lget(g, vmap1); simdOp(g, SIMD_v128_and);
                simdOp(g, SIMD_v128_and);
                lset(g, v_valid);
            }
            lget(g, vbest); lget(g, vmap0); lget(g, vmap1); simdOp(g, vop); simdOp(g, vop); lset(g, vbest);
        } else {
            lget(g, vbest); lget(g, vraw0); lget(g, vraw1); simdOp(g, vop); simdOp(g, vop); lset(g, vbest);
        }
        lget(g, ptr); i32Const(g, 32); op(g, OP_i32_add); ltee(g, ptr);
        lget(g, vec_end); op(g, OP_i32_lt_u); br(g, f, OP_br_if, r_top);
        close(g, f);

        var fold_if: u32 = 0xffffffff;
        if need_explicit_guard || (use_lut && lut_a.has_sentinel) {
            var has_cond = false;
            if need_explicit_guard {
                emitU8DeferredGuardTriggered(g, guard_op, guard_const, v_guard);
                op(g, OP_i32_eqz);
                has_cond = true;
            }
            if use_lut && lut_a.has_sentinel {
                lget(g, v_valid); simdOp(g, SIMD_i8x16_bitmask);
                i32Const(g, 0xffff); op(g, OP_i32_eq);
                if has_cond { op(g, OP_i32_and); }
            }
            fold_if = open(g, f, OP_if_);
        }

        // Horizontal 16 -> 1 unsigned min/max.
        lget(g, vbest); lget(g, vbest); lget(g, vbest);
        simdOp(g, SIMD_i8x16_shuffle);
        for l in 0..16 { op(g, ((l + 8) & 15) as u8); }
        simdOp(g, vop); lset(g, vbest);

        lget(g, vbest); lget(g, vbest); lget(g, vbest);
        simdOp(g, SIMD_i8x16_shuffle);
        for l in 0..16 { op(g, ((l + 4) & 7) as u8); }
        simdOp(g, vop); lset(g, vbest);

        lget(g, vbest); lget(g, vbest); lget(g, vbest);
        simdOp(g, SIMD_i8x16_shuffle);
        for l in 0..16 { op(g, ((l + 2) & 3) as u8); }
        simdOp(g, vop); lset(g, vbest);

        lget(g, vbest); lget(g, vbest); lget(g, vbest);
        simdOp(g, SIMD_i8x16_shuffle);
        for l in 0..16 { op(g, ((l + 1) & 1) as u8); }
        simdOp(g, vop);
        simdLaneOp(g, SIMD_i32x4_extract_lane, 0);
        if use_lut && lut_a.has_sentinel { i32Const(g, 0x7f); } else { i32Const(g, 0xff); }
        op(g, OP_i32_and);
        let mval = local32(g, f);
        lset(g, mval);

        lget(g, mval);
        lget(g, cloc);
        lget(g, mval);
        lget(g, cloc);
        op(g, if mode == 1 { OP_i32_gt_u } else { OP_i32_lt_u });
        op(g, OP_select);
        lset(g, cloc);

        if aux_ci >= 0 {
            let aux_loc = w(g, g.s.vals[iteration.start + aux_ci], 0);
            lget(g, aux_loc);
            lget(g, simd_n);
            if aux_tag == wasmty::Tag.u64_ {
                op(g, OP_i64_extend_i32_u);
                op(g, OP_i64_add);
            } else {
                op(g, OP_i32_add);
            }
            lset(g, aux_loc);
        }

        if ptr_view && is_array {
            lget(g, vec_end); lset(g, index);
        } else {
            lget(g, index); lget(g, simd_n); op(g, OP_i32_add); lset(g, index);
        }
        if fold_if != 0xffffffff {
            popCheckedArraysAt(f, fold_if);
            close(g, f);
        }
    } else {
        // Pattern B (mode 3) & Pattern C (mode 4): 32 B/iter (2x unrolled) branchless inner loop
        // with 4064-byte (<= 127 * 32B) outer batching, deferred validity rollback, and single-op
        // signed SIMD compares whenever values share sign bit.
        var vcmp_op: u32 = simdU8CmpOpcode(adj_cmp_op);
        var invert_count = false;
        if signed_cmp_safe {
            match adj_cmp_op {
                less => { vcmp_op = SIMD_i8x16_lt_s; },
                greater => { vcmp_op = SIMD_i8x16_gt_s; },
                less_equal => { vcmp_op = SIMD_i8x16_gt_s; invert_count = true; },
                greater_equal => { vcmp_op = SIMD_i8x16_lt_s; invert_count = true; },
                equal => { vcmp_op = SIMD_i8x16_eq; },
                not_equal => { vcmp_op = SIMD_i8x16_eq; invert_count = true; },
                _ => {},
            }
        } else if adj_cmp_op == core::Op.not_equal {
            vcmp_op = SIMD_i8x16_eq;
            invert_count = true;
        }

        let prev_v = local(g, f, VT_v128);
        let b_prev = local(g, f, VT_v128);
        let cur_v0 = local(g, f, VT_v128);
        let cur_v1 = local(g, f, VT_v128);
        var raw_v0 = cur_v0;
        var raw_v1 = cur_v1;
        if use_lut {
            raw_v0 = local(g, f, VT_v128);
            if !use_packed_lut || need_explicit_guard {
                raw_v1 = local(g, f, VT_v128);
            }
        }
        let vbatch = local(g, f, VT_v128);
        let vsum = local(g, f, VT_v128);
        let batch_start = local32(g, f);
        let batch_n = local32(g, f);
        let batch_end = local32(g, f);
        var v_guard: u32 = 0;
        if need_explicit_guard {
            v_guard = local(g, f, VT_v128);
        }
        var v_valid: u32 = 0;
        if use_lut && lut_a.has_sentinel {
            v_valid = local(g, f, VT_v128);
        }
        var p_tbl: u32 = 0;
        var p_min: u32 = 0;
        var p_zero: u32 = 0;
        var v_diff: u32 = 0;
        var d_tmp: u32 = raw_v0;
        let p_shift: u32 = lut_a.packed_shift as u32;
        let p_lmask: u8 = ((1 << p_shift) - 1) as u8;
        if use_packed_lut {
            p_tbl = local(g, f, VT_v128);
            emitV128ConstBytes(g, lut_a.packed_tbl);
            lset(g, p_tbl);
            if lut_a.min_key != 0 {
                p_min = local(g, f, VT_v128);
                emitV128ConstByteSplat(g, lut_a.min_key);
                lset(g, p_min);
            }
            if lut_a.packed_avgr {
                p_zero = local(g, f, VT_v128);
                // Wasm zero-initializes v128 locals; keep p_zero unmodified to avoid duplicating v128.const 0.
            }
            v_diff = local(g, f, VT_v128);
            if need_explicit_guard && lut_a.min_key != 0 {
                d_tmp = local(g, f, VT_v128);
            }
        }

        var prev_ok_if: u32 = 0xffffffff;
        if mode == 3 {
            // Preload arr[index - 1] into all lanes of prev_v (mapped via LUT if needed).
            lget(g, ptr); i32Const(g, 1); op(g, OP_i32_sub);
            op(g, OP_i32_load8_u); emitMemArg(g, 0, 0, arr_mem);
            simdOp(g, SIMD_i8x16_splat);
            if use_packed_lut {
                if lut_a.min_key != 0 {
                    lget(g, p_min); simdOp(g, SIMD_i8x16_sub);
                }
                lset(g, d_tmp);
                lget(g, p_tbl);
                lget(g, d_tmp);
                if lut_a.packed_avgr {
                    lget(g, p_zero); simdOp(g, SIMD_i8x16_avgr_u);
                } else {
                    i32Const(g, p_shift); simdOp(g, SIMD_i8x16_shr_u);
                }
                simdOp(g, SIMD_i8x16_swizzle);
                lset(g, prev_v);
                if p_shift == 1 {
                    lget(g, prev_v);
                    lget(g, prev_v); lget(g, d_tmp); simdOp(g, SIMD_v128_xor);
                    i32Const(g, 7); simdOp(g, SIMD_i8x16_shl);
                    simdOp(g, SIMD_v128_andnot);
                    simdOp(g, SIMD_i8x16_bitmask);
                    i32Const(g, 0xffff); op(g, OP_i32_eq);
                } else {
                    lget(g, prev_v); simdOp(g, SIMD_i8x16_bitmask);
                    i32Const(g, 0xffff); op(g, OP_i32_eq);
                    lget(g, prev_v); lget(g, d_tmp); simdOp(g, SIMD_v128_xor);
                    emitV128ConstByteSplat(g, p_lmask); simdOp(g, SIMD_v128_and);
                    simdOp(g, SIMD_v128_any_true); op(g, OP_i32_eqz);
                    op(g, OP_i32_and);
                }
                prev_ok_if = open(g, f, OP_if_);
            } else {
                if use_lut {
                    lset(g, raw_v0);
                    emitU8CaseLut(g, lut_a, lut_locs, raw_v0, false);
                }
                lset(g, prev_v);
                if use_lut && lut_a.has_sentinel {
                    lget(g, prev_v); simdOp(g, SIMD_i8x16_bitmask);
                    i32Const(g, 0xffff); op(g, OP_i32_eq);
                    prev_ok_if = open(g, f, OP_if_);
                }
            }
        } else {
            // Mode 4: seed prev_v with initial lag carry (tagged with 0x80 if sentinel LUT).
            let lag_loc = w(g, g.s.vals[iteration.start + aux_ci], 0);
            lget(g, lag_loc);
            if use_packed_lut {
                i32Const(g, p_shift); op(g, OP_i32_shl);
                let seed_lo: u32 = if adj_cmp_op == core::Op.less_equal || adj_cmp_op == core::Op.greater {
                    0x80 | (p_lmask as u32)
                } else {
                    0x80
                };
                i32Const(g, seed_lo); op(g, OP_i32_or);
            } else if use_lut && lut_a.has_sentinel {
                i32Const(g, 0x80); op(g, OP_i32_or);
            }
            simdOp(g, SIMD_i8x16_splat);
            lset(g, prev_v);
        }

        // Hoist validity/guard accumulators outside the outer batch loop: any failure immediately
        // breaks out of the outer loop, so on every continuing batch they remain in a valid state!
        if need_explicit_guard {
            emitU8DeferredGuardInit(g, guard_op, v_guard);
        }
        if use_lut && lut_a.has_sentinel {
            // prev_v is already guaranteed to have bit 7 = 1 in all 16 lanes!
            lget(g, prev_v); lset(g, v_valid);
        }
        if use_packed_lut {
            v128Const4(g, 0); lset(g, v_diff);
        }

        // Outer 4064-byte batch loop (<= 127 iters of 32 bytes -> single vbatch lane <= 254 <= 255).
        let o_exit = open(g, f, OP_block);
        let o_top = open(g, f, OP_loop);
        lget(g, ptr); lset(g, batch_start);
        // batch_n = min(vec_end - ptr, 4064) (guaranteed >= 32 and multiple of 32).
        lget(g, vec_end); lget(g, ptr); op(g, OP_i32_sub); ltee(g, batch_n);
        i32Const(g, 4064);
        lget(g, batch_n); i32Const(g, 4064); op(g, OP_i32_lt_u);
        op(g, OP_select);
        ltee(g, batch_n);
        lget(g, ptr); op(g, OP_i32_add); lset(g, batch_end);

        v128Const4(g, 0); lset(g, vbatch);
        lget(g, prev_v); lset(g, b_prev);

        // Branchless inner 32B/iter do-while loop (single induction variable `ptr`).
        let i_top = open(g, f, OP_loop);
        if use_packed_lut && !need_explicit_guard {
            // Chunk 0: compute d -> cur_v0, update v_diff immediately so d_tmp dies before Chunk 1!
            lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 0, arr_mem);
            if lut_a.min_key != 0 { lget(g, p_min); simdOp(g, SIMD_i8x16_sub); }
            lset(g, d_tmp);
            lget(g, p_tbl);
            lget(g, d_tmp);
            if lut_a.packed_avgr {
                lget(g, p_zero); simdOp(g, SIMD_i8x16_avgr_u);
            } else {
                i32Const(g, p_shift); simdOp(g, SIMD_i8x16_shr_u);
            }
            simdOp(g, SIMD_i8x16_swizzle);
            ltee(g, cur_v0);
            lget(g, d_tmp); simdOp(g, SIMD_v128_xor);
            lget(g, v_diff); simdOp(g, SIMD_v128_or);
            lset(g, v_diff);

            // Chunk 1: reuse d_tmp!
            lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 16, arr_mem);
            if lut_a.min_key != 0 { lget(g, p_min); simdOp(g, SIMD_i8x16_sub); }
            lset(g, d_tmp);
            lget(g, p_tbl);
            lget(g, d_tmp);
            if lut_a.packed_avgr {
                lget(g, p_zero); simdOp(g, SIMD_i8x16_avgr_u);
            } else {
                i32Const(g, p_shift); simdOp(g, SIMD_i8x16_shr_u);
            }
            simdOp(g, SIMD_i8x16_swizzle);
            ltee(g, cur_v1);
            lget(g, d_tmp); simdOp(g, SIMD_v128_xor);
            lget(g, v_diff); simdOp(g, SIMD_v128_or);
            lset(g, v_diff);

            lget(g, v_valid);
            lget(g, cur_v0); lget(g, cur_v1); simdOp(g, SIMD_v128_and);
            simdOp(g, SIMD_v128_and);
            lset(g, v_valid);
        } else {
            lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 0, arr_mem); lset(g, raw_v0);
            lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 16, arr_mem); lset(g, raw_v1);
            if need_explicit_guard {
                emitU8DeferredGuardAccum2(g, guard_op, v_guard, raw_v0, raw_v1, g_splat_v);
            }
            if use_packed_lut {
                lget(g, raw_v0);
                if lut_a.min_key != 0 { lget(g, p_min); simdOp(g, SIMD_i8x16_sub); }
                lset(g, d_tmp);
                lget(g, p_tbl);
                lget(g, d_tmp);
                if lut_a.packed_avgr {
                    lget(g, p_zero); simdOp(g, SIMD_i8x16_avgr_u);
                } else {
                    i32Const(g, p_shift); simdOp(g, SIMD_i8x16_shr_u);
                }
                simdOp(g, SIMD_i8x16_swizzle);
                ltee(g, cur_v0);
                lget(g, d_tmp); simdOp(g, SIMD_v128_xor);
                lget(g, v_diff); simdOp(g, SIMD_v128_or);
                lset(g, v_diff);

                lget(g, raw_v1);
                if lut_a.min_key != 0 { lget(g, p_min); simdOp(g, SIMD_i8x16_sub); }
                lset(g, d_tmp);
                lget(g, p_tbl);
                lget(g, d_tmp);
                if lut_a.packed_avgr {
                    lget(g, p_zero); simdOp(g, SIMD_i8x16_avgr_u);
                } else {
                    i32Const(g, p_shift); simdOp(g, SIMD_i8x16_shr_u);
                }
                simdOp(g, SIMD_i8x16_swizzle);
                ltee(g, cur_v1);
                lget(g, d_tmp); simdOp(g, SIMD_v128_xor);
                lget(g, v_diff); simdOp(g, SIMD_v128_or);
                lset(g, v_diff);

                lget(g, v_valid);
                lget(g, cur_v0); lget(g, cur_v1); simdOp(g, SIMD_v128_and);
                simdOp(g, SIMD_v128_and);
                lset(g, v_valid);
            } else if use_lut {
                emitU8CaseLut(g, lut_a, lut_locs, raw_v0, false); lset(g, cur_v0);
                emitU8CaseLut(g, lut_a, lut_locs, raw_v1, false); lset(g, cur_v1);
                if lut_a.has_sentinel {
                    lget(g, v_valid);
                    lget(g, cur_v0); lget(g, cur_v1); simdOp(g, SIMD_v128_and);
                    simdOp(g, SIMD_v128_and);
                    lset(g, v_valid);
                }
            }
        }

        // Half 0: vbatch -= (cur_v0 <cmp> shuffle(b_prev, cur_v0, [15, 16..30]))
        lget(g, vbatch);
        lget(g, cur_v0);
        lget(g, b_prev);
        lget(g, cur_v0);
        simdOp(g, SIMD_i8x16_shuffle);
        op(g, 15);
        for l in 0..15 { op(g, (16 + l) as u8); }
        simdOp(g, vcmp_op);
        simdOp(g, SIMD_i8x16_sub);

        // Half 1: vbatch -= (cur_v1 <cmp> shuffle(cur_v0, cur_v1, [15, 16..30]))
        lget(g, cur_v1);
        lget(g, cur_v0);
        lget(g, cur_v1);
        simdOp(g, SIMD_i8x16_shuffle);
        op(g, 15);
        for l in 0..15 { op(g, (16 + l) as u8); }
        simdOp(g, vcmp_op);
        simdOp(g, SIMD_i8x16_sub);
        lset(g, vbatch);

        lget(g, cur_v1); lset(g, b_prev);
        lget(g, ptr); i32Const(g, 32); op(g, OP_i32_add); ltee(g, ptr);
        lget(g, batch_end); op(g, OP_i32_lt_u); br(g, f, OP_br_if, i_top);
        close(g, f);

        // Once-per-4064B validity check: on failure, roll back `ptr = batch_start` and exit SIMD.
        if need_explicit_guard || (use_lut && lut_a.has_sentinel) {
            var has_bad = false;
            if need_explicit_guard {
                emitU8DeferredGuardTriggered(g, guard_op, guard_const, v_guard);
                has_bad = true;
            }
            if use_packed_lut && p_shift == 1 {
                // Single bitmask checks both bit7(v_valid)==1 AND bit0(v_diff)==0 with zero v128.const!
                lget(g, v_valid);
                lget(g, v_diff); i32Const(g, 7); simdOp(g, SIMD_i8x16_shl);
                simdOp(g, SIMD_v128_andnot);
                simdOp(g, SIMD_i8x16_bitmask);
                i32Const(g, 0xffff); op(g, OP_i32_ne);
                if has_bad { op(g, OP_i32_or); }
            } else {
                if use_lut && lut_a.has_sentinel {
                    lget(g, v_valid); simdOp(g, SIMD_i8x16_bitmask);
                    i32Const(g, 0xffff); op(g, OP_i32_ne);
                    if has_bad { op(g, OP_i32_or); }
                    has_bad = true;
                }
                if use_packed_lut {
                    lget(g, v_diff); emitV128ConstByteSplat(g, p_lmask); simdOp(g, SIMD_v128_and);
                    simdOp(g, SIMD_v128_any_true);
                    if has_bad { op(g, OP_i32_or); }
                }
            }
            let rb_if = open(g, f, OP_if_);
            lget(g, batch_start); lset(g, ptr);
            br(g, f, OP_br, o_exit);
            popCheckedArraysAt(f, rb_if);
            close(g, f);
        }

        // Commit batch: prev_v = b_prev, cloc += (invert_count ? batch_n - hsum : hsum).
        lget(g, b_prev); lset(g, prev_v);
        lget(g, vbatch);
        simdOp(g, SIMD_i16x8_extadd_pairwise_i8x16_u);
        simdOp(g, SIMD_i32x4_extadd_pairwise_i16x8_s);
        lset(g, vsum);

        lget(g, cloc);
        if invert_count {
            lget(g, batch_n);
            lget(g, vsum); simdLaneOp(g, SIMD_i32x4_extract_lane, 0);
            lget(g, vsum); simdLaneOp(g, SIMD_i32x4_extract_lane, 1); op(g, OP_i32_add);
            lget(g, vsum); simdLaneOp(g, SIMD_i32x4_extract_lane, 2); op(g, OP_i32_add);
            lget(g, vsum); simdLaneOp(g, SIMD_i32x4_extract_lane, 3); op(g, OP_i32_add);
            op(g, OP_i32_sub);
            if red_tag == wasmty::Tag.u64_ {
                op(g, OP_i64_extend_i32_u);
                op(g, OP_i64_add);
            } else {
                op(g, OP_i32_add);
            }
        } else if red_tag == wasmty::Tag.u64_ {
            lget(g, vsum); simdLaneOp(g, SIMD_i32x4_extract_lane, 0);
            lget(g, vsum); simdLaneOp(g, SIMD_i32x4_extract_lane, 1); op(g, OP_i32_add);
            lget(g, vsum); simdLaneOp(g, SIMD_i32x4_extract_lane, 2); op(g, OP_i32_add);
            lget(g, vsum); simdLaneOp(g, SIMD_i32x4_extract_lane, 3); op(g, OP_i32_add);
            op(g, OP_i64_extend_i32_u);
            op(g, OP_i64_add);
        } else {
            for lane in 0..4 {
                lget(g, vsum); simdLaneOp(g, SIMD_i32x4_extract_lane, lane as u8); op(g, OP_i32_add);
            }
        }
        lset(g, cloc);

        lget(g, ptr); lget(g, vec_end); op(g, OP_i32_lt_u); br(g, f, OP_br_if, o_top);
        close(g, f);
        close(g, f);

        if mode == 4 {
            lget(g, ptr); lget(g, init_ptr); op(g, OP_i32_ne);
            let lag_upd_if = open(g, f, OP_if_);
            let lag_loc = w(g, g.s.vals[iteration.start + aux_ci], 0);
            lget(g, prev_v);
            simdLaneOp(g, SIMD_i8x16_extract_lane_u, 15);
            if use_packed_lut {
                i32Const(g, 0x7f); op(g, OP_i32_and);
                i32Const(g, p_shift); op(g, OP_i32_shr_u);
            } else if use_lut && lut_a.has_sentinel {
                i32Const(g, 0x7f); op(g, OP_i32_and);
            }
            lset(g, lag_loc);
            popCheckedArraysAt(f, lag_upd_if);
            close(g, f);
        }

        if ptr_view && is_array {
            lget(g, ptr); lset(g, index);
        } else {
            lget(g, index); lget(g, ptr); lget(g, init_ptr); op(g, OP_i32_sub); op(g, OP_i32_add); lset(g, index);
        }
        if prev_ok_if != 0xffffffff {
            popCheckedArraysAt(f, prev_ok_if);
            close(g, f);
        }
    }

    popCheckedArraysAt(f, guard_if);
    close(g, f);
    return Error.none;
}

fn u8BranchHasEarlyExit(m: const Module&, id: u32, loop_id: u32) -> bool {
    if id == 0 { return false; }
    let n = m.node(id);
    if n.tag == core::Tag.return_ { return true; }
    if n.tag == core::Tag.break_ && n.a == loop_id && n.op != core::Op.continue_ { return true; }
    if n.tag == core::Tag.suite || n.tag == core::Tag.block_ {
        let ch = m.children(id);
        if ch.len > 0 {
            let last = m.node(ch[ch.len - 1]);
            if last.tag == core::Tag.return_ { return true; }
            if last.tag == core::Tag.break_ && last.a == loop_id && last.op != core::Op.continue_ { return true; }
        }
    }
    return false;
}

// 16-wide U8 early-exit predicate/search loop vectorizer:
//   `for i in start..end: [let aliases...] if <u8_expr> <cmp> <u8_expr>: <return ... | ...; break>`
// Advances `index` by 16 across all chunks where the predicate is false in every lane;
// breaks without advancing `index` on the first matching chunk so the scalar loop handles
// the exact first matching lane with zero semantic divergence.
fn tryEmitU8EarlyExitLoop(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    index: u32,
    end_local: u32,
    source: Val = neverVal(),
    zipped_views: Vals = Vals {},
    ptr_view: bool = false,
) -> Error {
    if mayFork(g, f) { return Error.none; }
    let is_array = info.kind == core::LoopKind.array;
    if (!is_array && info.kind != core::LoopKind.range) || info.pattern == 0 || info.body == 0 {
        return Error.none;
    }

    var plan = U8VecPlan {};
    var cmp_op = core::Op.none;
    var lhs_id: u32 = 0;
    var rhs_id: u32 = 0;
    var matched = false;

    {
        let m .= g.units[f.unit - 1];
        if !planByteLoopSource(g, f, m, info, source, zipped_views, plan) { return Error.none; }

        var stmts: u32[8] = [0; 8];
        let stmts_len = laneLoopStatements(m, info.body, stmts);
        if stmts_len == 0 { return Error.none; }

        if !planByteAliases(g, f, m, plan, stmts[..stmts_len - 1]) {
            return Error.none;
        }

        let last_id = stmts[stmts_len - 1];
        let last_n = m.node(last_id);
        if last_n.tag != core::Tag.if_stmt || last_n.c != 0 || !u8BranchHasEarlyExit(m, last_n.b, loop_id) {
            return Error.none;
        }
        let cond_n = m.node(last_n.a);
        if !isScalarOrAssocOp(cond_n) { return Error.none; }
        match cond_n.op {
            equal, not_equal, less, less_equal, greater, greater_equal => {},
            _ => { return Error.none; },
        }
        let lty, lok = lowerInEnv(g, m, m.typeOf(cond_n.a), f.env);
        let rty, rok = lowerInEnv(g, m, m.typeOf(cond_n.b), f.env);
        if !lok || !rok || tagOf(g, lty) != wasmty::Tag.u8_ || tagOf(g, rty) != wasmty::Tag.u8_ {
            return Error.none;
        }
        if !spanScalarOp(g, f, m, last_n.a, lty, cond_n.op) {
            return Error.none;
        }
        if !checkU8VecExpr(g, f, m, plan, cond_n.a, 0) || !checkU8VecExpr(g, f, m, plan, cond_n.b, 0) || plan.src_len == 0 {
            return Error.none;
        }
        cmp_op = cond_n.op;
        lhs_id = cond_n.a;
        rhs_id = cond_n.b;
        matched = true;
    }

    if !matched { return Error.none; }

    materializeByteLookup(g, f, plan);
    for k in 0..plan.inv_len {
        let iv, ierr = expr(g, f, plan.inv_ids[k]);
        if ierr != Error.none { return ierr; }
        let vl = local(g, f, VT_v128);
        lget(g, w(g, iv, 0));
        simdOp(g, SIMD_i8x16_splat);
        lset(g, vl);
        plan.inv_vlocs[k] = vl;
    }

    let count = emitLaneCount(g, f, index, end_local);

    let simd_n = local32(g, f);
    lget(g, count); i32Const(g, 0xfffffff0); op(g, OP_i32_and); lset(g, simd_n);

    let guard_loc = local32(g, f);
    lget(g, simd_n); i32Const(g, 0); op(g, OP_i32_gt_u); lset(g, guard_loc);

    for k in 0..plan.src_len {
        if ptr_view && is_array && zipped_views.len == 0 && k == 0 {
            let sptr = local32(g, f);
            lget(g, index); lset(g, sptr);
            plan.src_ptrs[0] = sptr;
            plan.src_mems[0] = 1;
            continue;
        }
        let ptr, mem, ready, err = emitLaneSource(g, f, plan.src_vals[k], plan.src_offs[k], index, count, guard_loc, 0xffffffff, false);
        if err != Error.none { return err; }
        if !ready { return Error.none; }
        plan.src_ptrs[k] = ptr;
        plan.src_mems[k] = mem;
    }

    for k in 0..plan.alias_len {
        plan.alias_vlocs[k] = local(g, f, VT_v128);
    }

    let simd_cmp_op: u32 = match cmp_op {
        equal => SIMD_i8x16_eq,
        not_equal => SIMD_i8x16_ne,
        less => SIMD_i8x16_lt_u,
        less_equal => SIMD_i8x16_le_u,
        greater => SIMD_i8x16_gt_u,
        _ => SIMD_i8x16_ge_u,
    };

    lget(g, guard_loc);
    let guard_if = open(g, f, OP_if_);
    let rem = local32(g, f);
    lget(g, simd_n); lset(g, rem);
    let done_n = constLocal(g, f, 0);

    let l_exit = open(g, f, OP_block);
    let l_top = open(g, f, OP_loop);
    lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, l_exit);

    for k in 0..plan.alias_len {
        emitU8VecExpr(g, f, g.units[f.unit - 1], plan, plan.alias_exprs[k]);
        lset(g, plan.alias_vlocs[k]);
    }

    emitU8VecExpr(g, f, g.units[f.unit - 1], plan, lhs_id);
    emitU8VecExpr(g, f, g.units[f.unit - 1], plan, rhs_id);
    simdOp(g, simd_cmp_op);
    simdOp(g, SIMD_v128_any_true);
    br(g, f, OP_br_if, l_exit);

    for k in 0..plan.src_len {
        lget(g, plan.src_ptrs[k]); i32Const(g, 16); op(g, OP_i32_add); lset(g, plan.src_ptrs[k]);
    }
    lget(g, done_n); i32Const(g, 16); op(g, OP_i32_add); lset(g, done_n);
    lget(g, rem); i32Const(g, 16); op(g, OP_i32_sub); lset(g, rem);
    br(g, f, OP_br, l_top);
    close(g, f);
    close(g, f);

    lget(g, index); lget(g, done_n); op(g, OP_i32_add); lset(g, index);
    popCheckedArraysAt(f, guard_if);
    close(g, f);
    return Error.none;
}

fn lookupCapKC(g: const Generator&, f: const Fn&, kc: const KnownClosure&, cap_b: u32) -> i64 {
    let callback = capturedLocal(g, kc, cap_b);
    if callback.len != 2 { return -1; }
    return findKnownClosure(f, w(g, callback, 0), w(g, callback, 1));
}

fn flipU8CmpOp(op: core::Op) -> core::Op {
    match op {
        less => { return core::Op.greater; },
        less_equal => { return core::Op.greater_equal; },
        greater => { return core::Op.less; },
        greater_equal => { return core::Op.less_equal; },
        _ => { return op; },
    }
}

// Matches a 1-arg U8 predicate closure `func c => c <cmp> K` (or `K <cmp> c`).
// Returns (ok, cmp_op_with_c_on_left, is_const, const_u8, cap_loc).
fn matchU8PredClosure(g: const Generator&, f: const Fn&, kc_idx: i64) -> bool, core::Op, bool, u8, u32 {
    if kc_idx < 0 { return false, core::Op.none, false, 0, 0; }
    let kc = f.known_closures[kc_idx];
    if kc.kind != 2 || !g.hasUnit(kc.unit) { return false, core::Op.none, false, 0, 0; }
    let pm .= g.units[kc.unit - 1];
    if pm.node(kc.id).tag != core::Tag.closure { return false, core::Op.none, false, 0, 0; }
    let cl = pm.closure(kc.id);
    let p_b = cl.parameter.binding;
    let body = peelStreamExpr(pm, cl.body);
    if body == 0 { return false, core::Op.none, false, 0, 0; }
    let bn = pm.node(body);
    if !isScalarOrAssocOp(bn) { return false, core::Op.none, false, 0, 0; }
    var op_k = bn.op;
    match op_k {
        equal, not_equal, less, less_equal, greater, greater_equal => {},
        _ => { return false, core::Op.none, false, 0, 0; },
    }
    let lty, lok = lowerInEnv(g, pm, pm.typeOf(bn.a), kc.lambda_env);
    let rty, rok = lowerInEnv(g, pm, pm.typeOf(bn.b), kc.lambda_env);
    if !lok || !rok || tagOf(g, lty) != wasmty::Tag.u8_ || tagOf(g, rty) != wasmty::Tag.u8_ {
        return false, core::Op.none, false, 0, 0;
    }
    var other: u32 = 0;
    if localRef(pm, bn.a) == p_b { other = bn.b; }
    else if localRef(pm, bn.b) == p_b { other = bn.a; op_k = flipU8CmpOp(op_k); }
    else { return false, core::Op.none, false, 0, 0; }
    let on = pm.node(other);
    if on.tag == core::Tag.constant && on.b == 0 {
        return true, op_k, true, on.a as u8, 0;
    }
    let ob = localRef(pm, other);
    if ob != 0 {
        let value = capturedLocal(g, kc, ob);
        if value.len == 1 && tagOf(g, value.ty) == wasmty::Tag.u8_ {
            return true, op_k, false, 0, w(g, value, 0);
        }
    }
    return false, core::Op.none, false, 0, 0;
}

// 16-wide U8 SIMD vectorization for push-stream loops over `&[U8]` / `#[U8]`:
//   - `iter.from_view s |> iter.any / iter.all (func c => c <cmp> K)`
//   - `iter.from_view s |> iter.count_where (func c => c <cmp> K)`
//   - `iter.from_view s |> [iter.map lut_fn |>] iter.fold min/max init`
fn tryEmitU8ViewStreamLoop(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: SpanVals,
    carry_in_place: const bool[64]&,
    source: Val,
    index: u32,
    end_local: u32,
    ptr_view: bool,
) -> Error {
    if mayFork(g, f) { return Error.none; }
    if info.kind != core::LoopKind.array || info.pattern == 0 || info.body == 0 {
        return Error.none;
    }
    if !isValidU8BufVal(g, f, source) { return Error.none; }

    var stream_mode: u8 = 0; // 1 = any/all early exit, 2 = count_where, 3 = [map lut |>] fold min/max
    var red_ci: i64 = -1;
    var cmp_op = core::Op.none;
    var rhs_is_const = false;
    var rhs_const_u8: u8 = 0;
    var rhs_cap_loc: u32 = 0;
    var mm_kind: u8 = 0; // 1 = max, 2 = min
    var use_lut = false;
    var lut_a = U8CaseLut {};
    var mm_target = BindingRef { unit: 0, binding: 0 };

    {
        let m .= g.units[f.unit - 1];
        let pat = m.pattern(info.pattern);
        if pat.tag != core::PatternTag.bind { return Error.none; }
        let val_b = pat.a;

        let carries = m.loopCarries(loop_id);
        if carries.len == 0 || carries.len > 64 { return Error.none; }
        for carry, ci in carries {
            if carry_in_place[ci] { continue; }
            if red_ci >= 0 || carry.backedge == 0 { return Error.none; }
            let iv = g.s.vals[iteration.start + ci];
            if iv.len != 2 || tagOf(g, iv.ty) != wasmty::Tag.nominal {
                return Error.none;
            }
            red_ci = ci;
        }
        if red_ci < 0 { return Error.none; }
        let state_iter = carries[red_ci].iteration;
        let state_ty = g.s.vals[iteration.start + red_ci].ty;
        // Verify Step nominal has 1 ctor whose payload record is { more: Bool, value: U8/U32/Bool }.
        let sident = g.types.nominalIdentity(state_ty);
        if !g.hasUnit(sident.unit) { return Error.none; }
        let sm .= g.units[sident.unit - 1];
        var val_field_tag = wasmty::Tag.unit;
        let nidx, nerr = g.types.nominalOrdinal(sm, sident);
        if nerr != Error.none { return Error.none; }
        let ctors = sm.nominalConstructors(nidx);
        if ctors.len != 1 { return Error.none; }
        let cpay = sm.constructor(ctors[0]).payload;
        if cpay == 0 || sm.types.node(cpay).tag != types::Tag.record || sm.types.node(cpay).b != 2 {
            return Error.none;
        }
        let nom_args = g.types.nominalArguments(state_ty);
        if nom_args.len != 1 { return Error.none; }
        val_field_tag = tagOf(g, nom_args[0]);
        if val_field_tag != wasmty::Tag.boolean && val_field_tag != wasmty::Tag.u8_ && val_field_tag != wasmty::Tag.u32_ {
            return Error.none;
        }

        // Match `from_view` body:
        //   stmt0: bind next = apply(apply(step, project(state_iter, "value")), val_b)
        //   stmt1: bind state_mid = next
        //   stmt2: if not state_mid.more: break
        let body_id = unwrapStreamBody(m, info.body);
        let bn = m.node(body_id);
        if bn.tag != core::Tag.suite && bn.tag != core::Tag.block_ {
            return Error.none;
        }
        let ch = m.children(body_id);
        if ch.len != 3 { return Error.none; }
        let s0 = m.node(ch[0]);
        let s1 = m.node(ch[1]);
        let s2 = m.node(ch[2]);
        if s0.tag != core::Tag.bind || s0.c >= 2 ||
            s1.tag != core::Tag.bind || s1.c >= 2 ||
            localRef(m, s1.b) != s0.a ||
            s2.tag != core::Tag.if_stmt || s2.c != 0 ||
            !u8BranchHasEarlyExit(m, s2.b, loop_id) {
            return Error.none;
        }
        let aok, step_b, sa0, sa1 = matchCurriedApply2(m, s0.b);
        if !aok || localRef(m, sa1) != val_b { return Error.none; }
        let sa0n = m.node(sa0);
        if sa0n.tag != core::Tag.project || localRef(m, sa0n.a) != state_iter {
            return Error.none;
        }
        let sv, sok = bindGet(g, f, step_b);
        if !sok || sv.len != 2 { return Error.none; }
        var cur_kc_idx = findKnownClosure(f, w(g, sv, 0), w(g, sv, 1));
        if cur_kc_idx < 0 { return Error.none; }

        // Check for optional `iter.map f` outer wrapper:
        //   func acc -> x => use y <- f x; use next <- step acc y; return next
        {
            let kc0 = f.known_closures[cur_kc_idx];
            if kc0.kind == 2 && g.hasUnit(kc0.unit) {
                let km .= g.units[kc0.unit - 1];
                if km.node(kc0.id).tag == core::Tag.closure {
                    let c0 = km.closure(kc0.id);
                    let i0 = peelStreamExpr(km, c0.body);
                    if i0 != 0 && km.node(i0).tag == core::Tag.closure {
                        let c1 = km.closure(i0);
                        let kb = unwrapStreamBody(km, c1.body);
                        let kbn = km.node(kb);
                        if kbn.tag == core::Tag.suite || kbn.tag == core::Tag.block_ {
                            let kch = km.children(kb);
                            if kch.len == 3 {
                                let ks0 = km.node(kch[0]);
                                let ks1 = km.node(kch[1]);
                                let ks2 = km.node(kch[2]);
                                if ks0.tag == core::Tag.bind && ks0.c < 2 &&
                                    ks1.tag == core::Tag.bind && ks1.c < 2 &&
                                    ks2.tag == core::Tag.return_ &&
                                    localRef(km, peelStreamExpr(km, kch[2])) == ks1.a {
                                    let fnode = km.node(ks0.b);
                                    if fnode.tag == core::Tag.apply && localRef(km, fnode.b) == c1.parameter.binding {
                                        let f_b = localRef(km, fnode.a);
                                        let wok, inner_b, wa0, wa1 = matchCurriedApply2(km, ks1.b);
                                        if f_b != 0 && wok && localRef(km, wa0) == c0.parameter.binding && localRef(km, wa1) == ks0.a {
                                            let f_kc_idx = lookupCapKC(g, f, kc0, f_b);
                                            let next_kc_idx = lookupCapKC(g, f, kc0, inner_b);
                                            if f_kc_idx >= 0 && next_kc_idx >= 0 {
                                                let fkc = f.known_closures[f_kc_idx];
                                                var cand_lut = U8CaseLut {};
                                                if fkc.kind == 1 {
                                                    cand_lut = matchU8CaseLutTarget(g, BindingRef { fkc.unit, fkc.id });
                                                } else if fkc.kind == 2 && g.hasUnit(fkc.unit) {
                                                    let fm .= g.units[fkc.unit - 1];
                                                    if fm.node(fkc.id).tag == core::Tag.closure {
                                                        let fcl = fm.closure(fkc.id);
                                                        let fexpr = peelStreamExpr(fm, fcl.body);
                                                        if fexpr != 0 {
                                                            let l = matchU8CaseLut(g, fm, fkc.lambda_env, fexpr);
                                                            if l.ok && localRef(fm, l.input_id) == fcl.parameter.binding {
                                                                cand_lut = l;
                                                            }
                                                        }
                                                    }
                                                }
                                                if cand_lut.ok {
                                                    lut_a = cand_lut;
                                                    use_lut = true;
                                                    cur_kc_idx = next_kc_idx;
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        let kc = f.known_closures[cur_kc_idx];
        if kc.kind == 2 && g.hasUnit(kc.unit) {
            let km .= g.units[kc.unit - 1];
            if km.node(kc.id).tag == core::Tag.closure {
                let c0 = km.closure(kc.id);
                let i0 = peelStreamExpr(km, c0.body);
                if i0 != 0 && km.node(i0).tag == core::Tag.closure {
                    let c1 = km.closure(i0);
                    let kb = unwrapStreamBody(km, c1.body);
                    let kbn = km.node(kb);
                    if kbn.tag == core::Tag.suite || kbn.tag == core::Tag.block_ {
                        let kch = km.children(kb);
                        if kch.len == 2 {
                            let ks0 = km.node(kch[0]);
                            let ks1 = km.node(kch[1]);
                            if ks0.tag == core::Tag.bind && ks0.c < 2 && ks1.tag == core::Tag.return_ {
                                let ret_expr = peelStreamExpr(km, kch[1]);
                                let rn = km.node(ret_expr);
                                // Pattern 1: iter.any / iter.all (only when no lut map):
                                //   ks0: bind hit = apply(pred_b, x)
                                //   ks1: return construct($Step, record { more: not hit / hit, value: hit })
                                if !use_lut && val_field_tag == wasmty::Tag.boolean &&
                                    km.node(ks0.b).tag == core::Tag.apply &&
                                    localRef(km, km.node(ks0.b).b) == c1.parameter.binding &&
                                    rn.tag == core::Tag.construct && rn.b != 0 &&
                                    km.node(rn.b).tag == core::Tag.record {
                                    let rec_ch = km.children(rn.b);
                                    if rec_ch.len == 2 {
                                        var is_any = false;
                                        var is_all = false;
                                        let r0 = rec_ch[0];
                                        let r1 = rec_ch[1];
                                        let r0_is_not = isScalarOrAssocOp(km.node(r0)) && km.node(r0).op == core::Op.not_ && localRef(km, km.node(r0).a) == ks0.a;
                                        let r1_is_not = isScalarOrAssocOp(km.node(r1)) && km.node(r1).op == core::Op.not_ && localRef(km, km.node(r1).a) == ks0.a;
                                        if (r0_is_not && localRef(km, r1) == ks0.a) || (r1_is_not && localRef(km, r0) == ks0.a) {
                                            is_any = true;
                                        } else if localRef(km, r0) == ks0.a && localRef(km, r1) == ks0.a {
                                            is_all = true;
                                        }
                                        if is_any || is_all {
                                            let pred_b = localRef(km, km.node(ks0.b).a);
                                            let pred_kc_idx = lookupCapKC(g, f, kc, pred_b);
                                            let pok, pop, pc, pcv, pcl = matchU8PredClosure(g, f, pred_kc_idx);
                                            if pok {
                                                stream_mode = 1;
                                                cmp_op = if is_any { pop } else { core::inverseIntegerComparison(pop) };
                                                rhs_is_const = pc;
                                                rhs_const_u8 = pcv;
                                                rhs_cap_loc = pcl;
                                            }
                                        }
                                    }
                                }
                                // Pattern 2: iter.count_where (only when no lut map, val_field_tag == u32_):
                                //   ks0: bind hit = apply(pred_b, x)
                                //   ks1: return call(continue_with, [if_value(hit, acc + 1, acc)])
                                if stream_mode == 0 && !use_lut && val_field_tag == wasmty::Tag.u32_ &&
                                    km.node(ks0.b).tag == core::Tag.apply &&
                                    localRef(km, km.node(ks0.b).b) == c1.parameter.binding &&
                                    rn.tag == core::Tag.call && km.call(ret_expr).arguments.len == 1 {
                                    let carg = km.call(ret_expr).arguments[0];
                                    let cn = km.node(carg);
                                    if cn.tag == core::Tag.if_value &&
                                        localRef(km, cn.a) == ks0.a &&
                                        localRef(km, unwrapSingleBody(km, cn.c)) == c0.parameter.binding {
                                        let tn = km.node(unwrapSingleBody(km, cn.b));
                                        let is_inc = isScalarOrAssocOp(tn) && tn.op == core::Op.add &&
                                            ((localRef(km, tn.a) == c0.parameter.binding && km.node(tn.b).tag == core::Tag.constant && km.node(tn.b).a == 1 && km.node(tn.b).b == 0) ||
                                             (localRef(km, tn.b) == c0.parameter.binding && km.node(tn.a).tag == core::Tag.constant && km.node(tn.a).a == 1 && km.node(tn.a).b == 0));
                                        if is_inc {
                                            let pred_b = localRef(km, km.node(ks0.b).a);
                                            let pred_kc_idx = lookupCapKC(g, f, kc, pred_b);
                                            let pok, pop, pc, pcv, pcl = matchU8PredClosure(g, f, pred_kc_idx);
                                            if pok {
                                                stream_mode = 2;
                                                cmp_op = pop;
                                                rhs_is_const = pc;
                                                rhs_const_u8 = pcv;
                                                rhs_cap_loc = pcl;
                                            }
                                        }
                                    }
                                }
                                // Pattern 3: [iter.map lut |>] iter.fold min/max init:
                                //   ks0: bind next = apply(apply(fold_fn_b, acc), x)
                                //   ks1: return call(continue_with, [next])
                                if stream_mode == 0 && (val_field_tag == wasmty::Tag.u8_ || (use_lut && val_field_tag == wasmty::Tag.u32_)) &&
                                    rn.tag == core::Tag.call && km.call(ret_expr).arguments.len == 1 &&
                                    localRef(km, km.call(ret_expr).arguments[0]) == ks0.a {
                                    let fok, fold_fn_b, fa0, fa1 = matchCurriedApply2(km, ks0.b);
                                    if fok && localRef(km, fa0) == c0.parameter.binding && localRef(km, fa1) == c1.parameter.binding {
                                        let fold_kc_idx = lookupCapKC(g, f, kc, fold_fn_b);
                                        if fold_kc_idx >= 0 {
                                            let fold_kc = f.known_closures[fold_kc_idx];
                                            if fold_kc.kind == 1 {
                                                let mk, mt = matchMinMaxTarget(g, BindingRef { fold_kc.unit, fold_kc.id });
                                                if mk != 0 {
                                                    stream_mode = 3;
                                                    mm_kind = mk;
                                                    mm_target = mt;
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    if stream_mode == 0 { return Error.none; }

    var arr_base: u32 = 0;
    var arr_len: u32 = 0;
    var need_nz = false;
    var arr_mem: u32 = 0;
    if ptr_view {
        arr_mem = 1;
    } else {
        let ab, al, nz, am, buf_ok = loadU8BufPtrLen(g, f, source);
        if !buf_ok { return Error.none; }
        arr_base = ab;
        arr_len = al;
        need_nz = nz;
        arr_mem = am;
    }

    let simd_n = local32(g, f);
    lget(g, end_local); lget(g, index); op(g, OP_i32_gt_u);
    let cnt_if = open(g, f, OP_if_);
    lget(g, end_local); lget(g, index); op(g, OP_i32_sub);
    i32Const(g, 0xfffffff0); op(g, OP_i32_and); lset(g, simd_n);
    popCheckedArraysAt(f, cnt_if);
    op(g, OP_else_);
    i32Const(g, 0); lset(g, simd_n);
    close(g, f);

    lget(g, simd_n); i32Const(g, 0); op(g, OP_i32_gt_u);
    if !ptr_view {
        lget(g, end_local); lget(g, arr_len); op(g, OP_i32_le_u); op(g, OP_i32_and);
    }
    if need_nz {
        lget(g, arr_base); i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_and);
    }
    let guard_if = open(g, f, OP_if_);

    let ptr = local32(g, f);
    if ptr_view {
        lget(g, index); lset(g, ptr);
    } else {
        lget(g, arr_base); lget(g, index); op(g, OP_i32_add); lset(g, ptr);
    }
    let rem = local32(g, f);
    lget(g, simd_n); lset(g, rem);

    if stream_mode == 1 {
        let simd_cmp_op: u32 = match cmp_op {
            equal => SIMD_i8x16_eq,
            not_equal => SIMD_i8x16_ne,
            less => SIMD_i8x16_lt_u,
            less_equal => SIMD_i8x16_le_u,
            greater => SIMD_i8x16_gt_u,
            _ => SIMD_i8x16_ge_u,
        };
        let vrhs = local(g, f, VT_v128);
        if rhs_is_const {
            emitV128ConstByteSplat(g, rhs_const_u8);
        } else {
            lget(g, rhs_cap_loc);
            simdOp(g, SIMD_i8x16_splat);
        }
        lset(g, vrhs);
        let done_n = constLocal(g, f, 0);

        let l_exit = open(g, f, OP_block);
        let l_top = open(g, f, OP_loop);
        lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, l_exit);

        lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 0, arr_mem);
        lget(g, vrhs);
        simdOp(g, simd_cmp_op);
        simdOp(g, SIMD_v128_any_true);
        br(g, f, OP_br_if, l_exit);

        lget(g, ptr); i32Const(g, 16); op(g, OP_i32_add); lset(g, ptr);
        lget(g, done_n); i32Const(g, 16); op(g, OP_i32_add); lset(g, done_n);
        lget(g, rem); i32Const(g, 16); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, l_top);
        close(g, f);
        close(g, f);

        lget(g, index); lget(g, done_n); op(g, OP_i32_add); lset(g, index);
    } else if stream_mode == 2 {
        let simd_cmp_op: u32 = match cmp_op {
            equal => SIMD_i8x16_eq,
            not_equal => SIMD_i8x16_ne,
            less => SIMD_i8x16_lt_u,
            less_equal => SIMD_i8x16_le_u,
            greater => SIMD_i8x16_gt_u,
            _ => SIMD_i8x16_ge_u,
        };
        let vrhs = local(g, f, VT_v128);
        if rhs_is_const {
            emitV128ConstByteSplat(g, rhs_const_u8);
        } else {
            lget(g, rhs_cap_loc);
            simdOp(g, SIMD_i8x16_splat);
        }
        lset(g, vrhs);
        let vone = local(g, f, VT_v128);
        emitV128ConstByteSplat(g, 1);
        lset(g, vone);
        let vacc = local(g, f, VT_v128);
        v128Const4(g, 0);
        lset(g, vacc);

        let l_exit = open(g, f, OP_block);
        let l_top = open(g, f, OP_loop);
        lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, l_exit);

        lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 0, arr_mem);
        lget(g, vrhs);
        simdOp(g, simd_cmp_op);
        lget(g, vone);
        simdOp(g, SIMD_v128_and);
        simdOp(g, SIMD_i16x8_extadd_pairwise_i8x16_u);
        simdOp(g, SIMD_i32x4_extadd_pairwise_i16x8_s);
        lget(g, vacc);
        simdOp(g, SIMD_i32x4_add);
        lset(g, vacc);

        lget(g, ptr); i32Const(g, 16); op(g, OP_i32_add); lset(g, ptr);
        lget(g, rem); i32Const(g, 16); op(g, OP_i32_sub); lset(g, rem);
        br(g, f, OP_br, l_top);
        close(g, f);
        close(g, f);

        let cloc = w(g, g.s.vals[iteration.start + red_ci], 1);
        lget(g, cloc);
        for lane in 0..4 {
            lget(g, vacc); simdLaneOp(g, SIMD_i32x4_extract_lane, lane as u8);
            op(g, OP_i32_add);
        }
        lset(g, cloc);
        lget(g, index); lget(g, simd_n); op(g, OP_i32_add); lset(g, index);
    } else {
        if mm_target.binding != 0 { g.recordInlined(mm_target.unit, mm_target.binding); }
        var lut_locs = U8CaseLutLocals {};
        if use_lut {
            recordU8CaseLutFold(g, lut_a);
            lut_locs = initU8CaseLutLocals(g, f, lut_a, false);
        }
        let vop = if mm_kind == 1 { SIMD_i8x16_max_u } else { SIMD_i8x16_min_u };
        let vbest = local(g, f, VT_v128);
        let init_b: u8 = if mm_kind == 1 { 0 } else { 0xff };
        emitV128ConstByteSplat(g, init_b);
        lset(g, vbest);
        let vraw = local(g, f, VT_v128);
        let vmap = local(g, f, VT_v128);
        let done_n = constLocal(g, f, 0);

        let r_exit = open(g, f, OP_block);
        let r_top = open(g, f, OP_loop);
        lget(g, rem); op(g, OP_i32_eqz); br(g, f, OP_br_if, r_exit);

        lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 0, arr_mem);
        if use_lut {
            lset(g, vraw);
            emitU8CaseLut(g, lut_a, lut_locs, vraw, false);
            lset(g, vmap);
            if lut_a.has_sentinel {
                lget(g, vmap); simdOp(g, SIMD_i8x16_bitmask);
                i32Const(g, 0xffff); op(g, OP_i32_ne);
                br(g, f, OP_br_if, r_exit);
            }
        } else {
            lset(g, vmap);
        }
        lget(g, vbest); lget(g, vmap); simdOp(g, vop); lset(g, vbest);
        lget(g, ptr); i32Const(g, 16); op(g, OP_i32_add); lset(g, ptr);
        lget(g, rem); i32Const(g, 16); op(g, OP_i32_sub); lset(g, rem);
        lget(g, done_n); i32Const(g, 16); op(g, OP_i32_add); lset(g, done_n);
        br(g, f, OP_br, r_top);
        close(g, f);
        close(g, f);

        lget(g, done_n); i32Const(g, 0); op(g, OP_i32_gt_u);
        let fold_if = open(g, f, OP_if_);
        lget(g, vbest); lget(g, vbest); lget(g, vbest);
        simdOp(g, SIMD_i8x16_shuffle);
        for l in 0..16 { op(g, ((l + 8) & 15) as u8); }
        simdOp(g, vop); lset(g, vbest);

        lget(g, vbest); lget(g, vbest); lget(g, vbest);
        simdOp(g, SIMD_i8x16_shuffle);
        for l in 0..16 { op(g, ((l + 4) & 7) as u8); }
        simdOp(g, vop); lset(g, vbest);

        lget(g, vbest); lget(g, vbest); lget(g, vbest);
        simdOp(g, SIMD_i8x16_shuffle);
        for l in 0..16 { op(g, ((l + 2) & 3) as u8); }
        simdOp(g, vop); lset(g, vbest);

        lget(g, vbest); lget(g, vbest); lget(g, vbest);
        simdOp(g, SIMD_i8x16_shuffle);
        for l in 0..16 { op(g, ((l + 1) & 1) as u8); }
        simdOp(g, vop);
        simdLaneOp(g, SIMD_i32x4_extract_lane, 0);
        if use_lut && lut_a.has_sentinel { i32Const(g, 0x7f); } else { i32Const(g, 0xff); }
        op(g, OP_i32_and);
        let mval = local32(g, f);
        lset(g, mval);

        let cloc = w(g, g.s.vals[iteration.start + red_ci], 1);
        lget(g, mval);
        lget(g, cloc);
        lget(g, mval);
        lget(g, cloc);
        op(g, if mm_kind == 1 { OP_i32_gt_u } else { OP_i32_lt_u });
        op(g, OP_select);
        lset(g, cloc);

        lget(g, index); lget(g, done_n); op(g, OP_i32_add); lset(g, index);
        popCheckedArraysAt(f, fold_if);
        close(g, f);
    }

    popCheckedArraysAt(f, guard_if);
    close(g, f);
    return Error.none;
}

// ============================================================================
// High-Level Pattern Vectorizers (Bitmask Pack + Bit-Sliced LUT, Threshold
// Filter Block-Skip, and U64 Bitwise / Struct-Field Array Loops)
// ============================================================================

// Pure loop-invariant U32 expression check for offset expressions like `row_base + base`.
recursive fn isU8PackInvU32(
    g: const Generator&,
    f: const Fn&,
    m: const Module&,
    id: u32,
    iter_b: u32,
    bad_bs: const u32[16]&,
    bad_len: i64,
    depth: i64,
) -> bool {
    if id == 0 || depth > 5 { return false; }
    let ty, tok = lowerInEnv(g, m, m.typeOf(id), f.env);
    if !tok || tagOf(g, ty) != wasmty::Tag.u32_ { return false; }
    let n = m.node(id);
    if n.tag == core::Tag.constant && n.b == 0 { return true; }
    let lb = localRef(m, id);
    if lb != 0 {
        if lb == iter_b { return false; }
        for k in 0..bad_len { if bad_bs[k] == lb { return false; } }
        let _, is_cell = withCellType(g, f, lb);
        if is_cell { return false; }
        let lv, lok = bindGet(g, f, lb);
        return lok && tagOf(g, lv.ty) == wasmty::Tag.u32_;
    }
    if isScalarOrAssocOp(n) {
        match n.op {
            add, sub, mul, bit_and, bit_or, bit_xor, shift_left, shift_right => {
                return isU8PackInvU32(g, f, m, n.a, iter_b, bad_bs, bad_len, depth + 1) &&
                       isU8PackInvU32(g, f, m, n.b, iter_b, bad_bs, bad_len, depth + 1);
            },
            _ => { return false; },
        }
    }
    return false;
}

fn isU8PackInvU8(
    g: const Generator&,
    f: const Fn&,
    m: const Module&,
    id: u32,
    iter_b: u32,
    bad_bs: const u32[16]&,
    bad_len: i64,
) -> bool, bool, u8 {
    if id == 0 { return false, false, 0; }
    let ty, tok = lowerInEnv(g, m, m.typeOf(id), f.env);
    if !tok || tagOf(g, ty) != wasmty::Tag.u8_ { return false, false, 0; }
    let n = m.node(id);
    if n.tag == core::Tag.constant && n.b == 0 && n.a <= 255 {
        return true, true, n.a as u8;
    }
    let lb = localRef(m, id);
    if lb != 0 {
        if lb == iter_b { return false, false, 0; }
        for k in 0..bad_len { if bad_bs[k] == lb { return false, false, 0; } }
        let _, is_cell = withCellType(g, f, lb);
        if is_cell { return false, false, 0; }
        let lv, lok = bindGet(g, f, lb);
        return lok && tagOf(g, lv.ty) == wasmty::Tag.u8_, false, 0;
    }
    return false, false, 0;
}

// Matches `k`, `off + k`, or `k + off` (after resolving leading bindings), plus whether bounds are statically proven.
fn matchU8PackElem(
    g: const Generator&,
    f: const Fn&,
    m: const Module&,
    id_in: u32,
    iter_b: u32,
    lbs: const u32[4]&,
    lexprs: const u32[4]&,
    llen: i64,
    bad_bs: const u32[16]&,
    bad_len: i64,
) -> bool, u32, Val, u32, bool {
    let id = resolveLeadBind(m, id_in, lbs, lexprs, llen);
    let gok, arr_n, idx_n = matchArrayGet(m, id);
    if !gok { return false, 0, neverVal(), 0, false; }
    let ab = localRef(m, arr_n);
    if ab == 0 { return false, 0, neverVal(), 0, false; }
    let _, icell = withCellType(g, f, ab);
    if icell { return false, 0, neverVal(), 0, false; }
    let av, aok = bindGet(g, f, ab);
    if !aok || !isValidU8BufVal(g, f, av) { return false, 0, neverVal(), 0, false; }
    let prov = isProvenAccess(f, id);
    let idx = resolveLeadBind(m, idx_n, lbs, lexprs, llen);
    if localRef(m, idx) == iter_b { return true, ab, av, 0, prov; }
    let in_ = m.node(idx);
    if isScalarOrAssocOp(in_) && in_.op == core::Op.add {
        if localRef(m, in_.a) == iter_b && isU8PackInvU32(g, f, m, in_.b, iter_b, bad_bs, bad_len, 0) {
            return true, ab, av, in_.b, prov;
        }
        if localRef(m, in_.b) == iter_b && isU8PackInvU32(g, f, m, in_.a, iter_b, bad_bs, bad_len, 0) {
            return true, ab, av, in_.a, prov;
        }
    }
    return false, 0, neverVal(), 0, false;
}

fn isPackIterShift(g: const Generator&, m: const Module&, env: const Env&, id_in: u32, iter_b: u32) -> bool {
    if id_in == 0 { return false; }
    if localRef(m, id_in) == iter_b { return true; }
    let n = m.node(id_in);
    if n.tag == core::Tag.project && localRef(m, n.a) == iter_b {
        let sp = m.fieldSpelling(m.projection(n.b).field);
        if sp.present && (sp.value == "to_u64" || sp.value == "to_u32") { return true; }
    }
    if isScalarOrAssocOp(n) && n.op == core::Op.numeric_convert && localRef(m, n.a) == iter_b {
        return true;
    }
    if n.tag == core::Tag.call {
        let ci = m.call(id_in);
        if ci.arguments.len == 1 && localRef(m, ci.arguments[0]) == iter_b {
            let nt = followAliasTarget(g, g.resolve(m, ci.target));
            if g.hasUnit(nt.unit) {
                let tm .= g.units[nt.unit - 1];
                let alias, found = primitiveAlias(tm, nt.binding);
                if found && tm.primitive(alias).op == core::Op.numeric_convert { return true; }
            }
        }
    }
    return false;
}

// Whether converting `from` to the type of `to` keeps every value: both unsigned, and the target at least as wide.
fn keepsUnsignedValue(g: const Generator&, m: const Module&, env: const Env&, from: u32, to: u32) -> bool {
    let from_ty, from_ok = lowerInEnv(g, m, m.typeOf(from), env);
    let to_ty, to_ok = lowerInEnv(g, m, m.typeOf(to), env);
    if !from_ok || !to_ok { return false; }
    let target = tagOf(g, to_ty);
    match tagOf(g, from_ty) {
        u8_ => {
            return target == wasmty::Tag.u8_ || target == wasmty::Tag.u16_ || target == wasmty::Tag.u32_ ||
                target == wasmty::Tag.u64_;
        },
        u16_ => { return target == wasmty::Tag.u16_ || target == wasmty::Tag.u32_ || target == wasmty::Tag.u64_; },
        u32_ => { return target == wasmty::Tag.u32_ || target == wasmty::Tag.u64_; },
        _ => { return false; },
    }
}

fn unwrapIntWidening(g: const Generator&, m: const Module&, env: const Env&, id_in: u32) -> u32 {
    var id = id_in;
    for _ in 0..4 {
        if id == 0 { return 0; }
        let n = m.node(id);
        // Handle `.to_u16`, `.to_u32`, `.to_u64` lossless widening projections (`Tag.project`).
        if n.tag == core::Tag.project && n.a != 0 {
            let sp = m.fieldSpelling(m.projection(n.b).field);
            if sp.present && (sp.value == "to_u64" || sp.value == "to_u32" || sp.value == "to_u16") {
                let ity, iok = lowerInEnv(g, m, m.typeOf(n.a), env);
                if iok {
                    let tg = tagOf(g, ity);
                    if (sp.value == "to_u64" && (tg == wasmty::Tag.u8_ || tg == wasmty::Tag.u16_ || tg == wasmty::Tag.u32_)) ||
                       (sp.value == "to_u32" && (tg == wasmty::Tag.u8_ || tg == wasmty::Tag.u16_)) ||
                       (sp.value == "to_u16" && tg == wasmty::Tag.u8_) {
                        id = n.a;
                        continue;
                    }
                }
            }
        }
        if isScalarOrAssocOp(n) && n.op == core::Op.numeric_convert && n.a != 0 &&
            keepsUnsignedValue(g, m, env, n.a, id) {
            id = n.a;
            continue;
        }
        if n.tag == core::Tag.call {
            let ci = m.call(id);
            if ci.arguments.len == 1 {
                let nt = followAliasTarget(g, g.resolve(m, ci.target));
                if g.hasUnit(nt.unit) {
                    let tm .= g.units[nt.unit - 1];
                    let alias, found = primitiveAlias(tm, nt.binding);
                    if found && tm.primitive(alias).op == core::Op.numeric_convert &&
                        keepsUnsignedValue(g, m, env, ci.arguments[0], id) {
                        id = ci.arguments[0];
                        continue;
                    }
                }
            }
        }
        break;
    }
    return id;
}

// Matches `c_iter | (lhs_bit << k)` or `(lhs_bit << k) | c_iter`, returning (ok, lhs_bit_node).
fn matchBitOrShiftByIter(g: const Generator&, m: const Module&, env: const Env&, expr_id: u32, c_iter: u32, iter_b: u32) -> bool, u32 {
    if expr_id == 0 { return false, 0; }
    let en = m.node(expr_id);
    if !isScalarOrAssocOp(en) || en.op != core::Op.bit_or { return false, 0; }
    var sh_id: u32 = 0;
    if localRef(m, en.a) == c_iter { sh_id = en.b; }
    else if localRef(m, en.b) == c_iter { sh_id = en.a; }
    else { return false, 0; }
    let sn = m.node(sh_id);
    if !isScalarOrAssocOp(sn) || sn.op != core::Op.shift_left { return false, 0; }
    if !isPackIterShift(g, m, env, sn.b, iter_b) { return false, 0; }
    return true, sn.a;
}

// Matches `((code >> bit_idx) & 1)` or `(code & 1)` (with optional U8->U32/U64 widening), returning (ok, code_expr, bit_idx in 0..3).
fn matchBitPlaneExtract(g: const Generator&, m: const Module&, env: const Env&, id_in: u32) -> bool, u32, u8 {
    let id = unwrapIntWidening(g, m, env, id_in);
    if id == 0 { return false, 0, 0; }
    let n = m.node(id);
    if !isScalarOrAssocOp(n) || n.op != core::Op.bit_and { return false, 0, 0; }
    var lhs: u32 = 0;
    if isConstIntVal(m, n.b, 1) { lhs = n.a; }
    else if isConstIntVal(m, n.a, 1) { lhs = n.b; }
    else { return false, 0, 0; }
    lhs = unwrapIntWidening(g, m, env, lhs);
    let ln = m.node(lhs);
    if isScalarOrAssocOp(ln) && ln.op == core::Op.shift_right {
        let sn = m.node(ln.b);
        if sn.tag == core::Tag.constant && sn.b == 0 && sn.a <= 3 {
            return true, unwrapIntWidening(g, m, env, ln.a), sn.a as u8;
        }
    }
    return true, lhs, 0;
}

// ORs a 16-bit bitmask currently on the Wasm stack into `carry_loc` (U32 or U64).
// `shift_kind`: 0=none, 1=const `c_shift`, 2=local `shift_loc`.
// If `rshift_loc != 0xffffffff`, shifts the 16-bit mask right by `rshift_loc` first.
fn emitOrBitmaskIntoCarry(g: Generator&, carry_loc: u32, is_u64: bool, shift_kind: u8, c_shift: u32, shift_loc: u32, rshift_loc: u32) {
    if rshift_loc != 0xffffffff {
        lget(g, rshift_loc);
        op(g, OP_i32_shr_u);
    }
    if is_u64 {
        op(g, OP_i64_extend_i32_u);
        if shift_kind == 1 && c_shift != 0 {
            i64Const(g, c_shift as i64);
            op(g, OP_i64_shl);
        } else if shift_kind == 2 {
            lget(g, shift_loc);
            op(g, OP_i64_extend_i32_u);
            op(g, OP_i64_shl);
        }
        lget(g, carry_loc);
        op(g, OP_i64_or);
        lset(g, carry_loc);
    } else {
        if shift_kind == 1 && c_shift != 0 {
            i32Const(g, c_shift);
            op(g, OP_i32_shl);
        } else if shift_kind == 2 {
            lget(g, shift_loc);
            op(g, OP_i32_shl);
        }
        lget(g, carry_loc);
        op(g, OP_i32_or);
        lset(g, carry_loc);
    }
}

// 16-wide U8 byte-predicate-to-bitmask & multi-plane bit-sliced `case` LUT vectorizer:
//   - `for k in 0..N: if arr[off + k] <cmp> K: bits := self | (1 << k)` (U32 up to 32B, U64 up to 64B)
//   - `for k in 0..N: let c = arr[off+k]; let code = lut c; m0 |= ((code & 1) << k); m1 |= (((code >> 1) & 1) << k); ... [if c <cmp> K: del |= (1 << k)]`
// Unrolls constant 0..16 / 0..32 / 0..64 ranges into straight-line SIMD with dead scalar tail;
// dynamic ranges run 16B loop + safe backward-aligned final load when `off_end >= 16`.
fn tryEmitU8BitmaskPackLoop(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: SpanVals,
    outgoing: SpanVals,
    carry_in_place: const bool[64]&,
    index: u32,
    end_local: u32,
) -> bool, bool, Error {
    if mayFork(g, f) { return false, false, Error.none; }
    if info.kind != core::LoopKind.range || info.pattern == 0 || info.body == 0 {
        return false, false, Error.none;
    }

    var arr_b: u32 = 0;
    var arr_val = neverVal();
    var off_id: u32 = 0;
    var has_arr = false;
    var all_elem_proven = true;

    // Predicate bitmask carries (up to 4)
    var pred_len: i64 = 0;
    var pred_ci: i64[4] = [-1; 4];
    var pred_u64: bool[4] = [false; 4];
    var pred_op: core::Op[4] = [core::Op.none; 4];
    var pred_is_const: bool[4] = [false; 4];
    var pred_const_u8: u8[4] = [0; 4];
    var pred_inv_id: u32[4] = [0; 4];

    // Bit-plane LUT carries (bits 0..3)
    var has_planes = false;
    var plane_ci: i64[4] = [-1; 4];
    var plane_u64: bool[4] = [false; 4];
    var max_plane_bit: u8 = 0;
    var plane_lut = U8CaseLut {};

    var max_bits: u32 = 64;
    var start_is_0 = false;
    var const_end: u32 = 0;
    var matched = false;

    {
        let m .= g.units[f.unit - 1];
        let pat = m.pattern(info.pattern);
        if pat.tag != core::PatternTag.bind { return false, false, Error.none; }
        let iter_b = pat.a;

        let carries = m.loopCarries(loop_id);
        if carries.len == 0 || carries.len > 64 { return false, false, Error.none; }
        var active_ci: i64[5] = [-1; 5];
        var active_u64: bool[5] = [false; 5];
        var active_len: i64 = 0;
        var bad_bs: u32[16] = [0; 16];
        var bad_len: i64 = 0;
        for ci in 0..carries.len {
            if bad_len < 16 { bad_bs[bad_len] = carries[ci].iteration; bad_len += 1; }
            if carry_in_place[ci] { continue; }
            if active_len >= 5 { return false, false, Error.none; }
            let ct = tagOf(g, g.s.vals[iteration.start + ci].ty);
            if ct != wasmty::Tag.u32_ && ct != wasmty::Tag.u64_ {
                return false, false, Error.none;
            }
            active_ci[active_len] = ci;
            active_u64[active_len] = ct == wasmty::Tag.u64_;
            if ct == wasmty::Tag.u32_ { max_bits = 32; }
            active_len += 1;
        }
        if active_len == 0 { return false, false, Error.none; }

        var stmts: u32[10] = [0; 10];
        var slen: i64 = 0;
        let bn = m.node(info.body);
        if bn.tag == core::Tag.suite || bn.tag == core::Tag.block_ {
            let ch = m.children(info.body);
            if ch.len == 0 || ch.len > 10 { return false, false, Error.none; }
            for si in 0..ch.len { stmts[si] = ch[si]; }
            slen = ch.len;
        } else {
            stmts[0] = info.body;
            slen = 1;
        }

        var lbs: u32[4] = [0; 4];
        var lexprs: u32[4] = [0; 4];
        var llen: i64 = 0;
        var active_done: bool[5] = [false; 5];

        for si in 0..slen {
            let sid = stmts[si];
            let sn = m.node(sid);
            // Check if this statement is a leading pure `let` binding (not a carry backedge).
            var is_carry_back = false;
            if sn.tag == core::Tag.bind && sn.c < 2 {
                for ai in 0..active_len {
                    if sn.a == carries[active_ci[ai]].backedge { is_carry_back = true; break; }
                }
            }
            if sn.tag == core::Tag.bind && sn.c < 2 && !is_carry_back {
                if llen >= 4 { return false, false, Error.none; }
                lbs[llen] = sn.a;
                lexprs[llen] = sn.b;
                llen += 1;
                if bad_len < 16 { bad_bs[bad_len] = sn.a; bad_len += 1; }
                continue;
            }

            // Match either a predicate carry update or a bit-plane LUT carry update.
            var stmt_ok = false;

            // Form 1: `if <cond>: carry := carry | (1 << k)`
            if sn.tag == core::Tag.if_stmt && sn.c == 0 {
                let merges = m.branchMerges(sid);
                let tbn = unwrapSingleBody(m, sn.b);
                if merges.len == 1 && tbn != 0 && m.node(tbn).tag == core::Tag.bind && m.node(tbn).c < 2 {
                    let mg = merges[0];
                    var ai_hit: i64 = -1;
                    for ai in 0..active_len {
                        let cci = active_ci[ai];
                        if !active_done[ai] && mg.result == carries[cci].backedge &&
                            mg.else_binding == carries[cci].iteration && mg.then_binding == m.node(tbn).a {
                            ai_hit = ai;
                            break;
                        }
                    }
                    if ai_hit >= 0 {
                        let cci = active_ci[ai_hit];
                        let or_ok, bit_lhs = matchBitOrShiftByIter(g, m, f.env, m.node(tbn).b, carries[cci].iteration, iter_b);
                        if or_ok && isConstIntVal(m, bit_lhs, 1) {
                            let cn = m.node(sn.a);
                            if isScalarOrAssocOp(cn) {
                                // Check `(code & (1 << b)) != 0` for bit-plane LUT
                                var is_plane_if = false;
                                if cn.op == core::Op.not_equal {
                                    var and_id: u32 = 0;
                                    if isConstIntVal(m, cn.b, 0) { and_id = cn.a; }
                                    else if isConstIntVal(m, cn.a, 0) { and_id = cn.b; }
                                    if and_id != 0 {
                                        let an = m.node(unwrapIntWidening(g, m, f.env, and_id));
                                        if isScalarOrAssocOp(an) && an.op == core::Op.bit_and {
                                            var mask_v: u32 = 0;
                                            var code_e: u32 = 0;
                                            if m.node(an.b).tag == core::Tag.constant && m.node(an.b).b == 0 {
                                                mask_v = m.node(an.b).a; code_e = an.a;
                                            } else if m.node(an.a).tag == core::Tag.constant && m.node(an.a).b == 0 {
                                                mask_v = m.node(an.a).a; code_e = an.b;
                                            }
                                            var b_idx: i64 = -1;
                                            if mask_v == 1 { b_idx = 0; }
                                            else if mask_v == 2 { b_idx = 1; }
                                            else if mask_v == 4 { b_idx = 2; }
                                            else if mask_v == 8 { b_idx = 3; }
                                            if b_idx >= 0 && plane_ci[b_idx] < 0 {
                                                let ce = resolveLeadBind(m, unwrapIntWidening(g, m, f.env, code_e), lbs, lexprs, llen);
                                                let cl = matchU8CaseLut(g, m, f.env, ce, false);
                                                if cl.ok && !cl.has_sentinel {
                                                    let eok, ab, av, off, eprov = matchU8PackElem(g, f, m, cl.input_id, iter_b, lbs, lexprs, llen, bad_bs, bad_len);
                                                    if eok && (!has_arr || (ab == arr_b && u8OffEqual(m, off, off_id))) &&
                                                        (!has_planes || u8CaseLutEqual(plane_lut, cl)) {
                                                        if !has_arr { arr_b = ab; arr_val = av; off_id = off; has_arr = true; }
                                                        if !eprov { all_elem_proven = false; }
                                                        if !has_planes { plane_lut = cl; has_planes = true; }
                                                        plane_ci[b_idx] = cci;
                                                        plane_u64[b_idx] = active_u64[ai_hit];
                                                        if (b_idx as u8) > max_plane_bit { max_plane_bit = b_idx as u8; }
                                                        active_done[ai_hit] = true;
                                                        is_plane_if = true;
                                                        stmt_ok = true;
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                                // Otherwise check raw-byte predicate `arr[off + k] <cmp> inv_u8`
                                if !is_plane_if && pred_len < 4 &&
                                    (cn.op == core::Op.equal || cn.op == core::Op.not_equal ||
                                     cn.op == core::Op.less || cn.op == core::Op.less_equal ||
                                     cn.op == core::Op.greater || cn.op == core::Op.greater_equal) {
                                    var p_op = cn.op;
                                    var elem_ok = false;
                                    var elem_prov = false;
                                    var ab: u32 = 0;
                                    var av = neverVal();
                                    var off: u32 = 0;
                                    var inv_ok = false;
                                    var inv_c = false;
                                    var inv_u8: u8 = 0;
                                    var inv_node: u32 = 0;
                                    let e1, ab1, av1, off1, ep1 = matchU8PackElem(g, f, m, cn.a, iter_b, lbs, lexprs, llen, bad_bs, bad_len);
                                    if e1 {
                                        let iok, ic, iu8 = isU8PackInvU8(g, f, m, cn.b, iter_b, bad_bs, bad_len);
                                        if iok { elem_ok = true; elem_prov = ep1; ab = ab1; av = av1; off = off1; inv_ok = true; inv_c = ic; inv_u8 = iu8; inv_node = cn.b; }
                                    }
                                    if !elem_ok {
                                        let e2, ab2, av2, off2, ep2 = matchU8PackElem(g, f, m, cn.b, iter_b, lbs, lexprs, llen, bad_bs, bad_len);
                                        if e2 {
                                            let iok, ic, iu8 = isU8PackInvU8(g, f, m, cn.a, iter_b, bad_bs, bad_len);
                                            if iok { elem_ok = true; elem_prov = ep2; ab = ab2; av = av2; off = off2; inv_ok = true; inv_c = ic; inv_u8 = iu8; inv_node = cn.a; p_op = flipU8CmpOp(p_op); }
                                        }
                                    }
                                    if elem_ok && inv_ok && (!has_arr || (ab == arr_b && u8OffEqual(m, off, off_id))) {
                                        if !has_arr { arr_b = ab; arr_val = av; off_id = off; has_arr = true; }
                                        if !elem_prov { all_elem_proven = false; }
                                        pred_ci[pred_len] = cci;
                                        pred_u64[pred_len] = active_u64[ai_hit];
                                        pred_op[pred_len] = p_op;
                                        pred_is_const[pred_len] = inv_c;
                                        pred_const_u8[pred_len] = inv_u8;
                                        pred_inv_id[pred_len] = inv_node;
                                        pred_len += 1;
                                        active_done[ai_hit] = true;
                                        stmt_ok = true;
                                    }
                                }
                            }
                        }
                    }
                }
            } else if sn.tag == core::Tag.bind && sn.c < 2 && is_carry_back {
                // Form 2: `carry := carry | (((code >> b) & 1) << k)`
                var ai_hit: i64 = -1;
                for ai in 0..active_len {
                    if !active_done[ai] && sn.a == carries[active_ci[ai]].backedge {
                        ai_hit = ai;
                        break;
                    }
                }
                if ai_hit >= 0 {
                    let cci = active_ci[ai_hit];
                    let or_ok, bit_lhs = matchBitOrShiftByIter(g, m, f.env, sn.b, carries[cci].iteration, iter_b);
                    if or_ok {
                        let bok, code_e, b_idx = matchBitPlaneExtract(g, m, f.env, bit_lhs);
                        if bok && plane_ci[b_idx] < 0 {
                            let ce = resolveLeadBind(m, code_e, lbs, lexprs, llen);
                            let cl = matchU8CaseLut(g, m, f.env, ce, false);
                            if cl.ok && !cl.has_sentinel {
                                let eok, ab, av, off, eprov = matchU8PackElem(g, f, m, cl.input_id, iter_b, lbs, lexprs, llen, bad_bs, bad_len);
                                if eok && (!has_arr || (ab == arr_b && u8OffEqual(m, off, off_id))) &&
                                    (!has_planes || u8CaseLutEqual(plane_lut, cl)) {
                                    if !has_arr { arr_b = ab; arr_val = av; off_id = off; has_arr = true; }
                                    if !eprov { all_elem_proven = false; }
                                    if !has_planes { plane_lut = cl; has_planes = true; }
                                    plane_ci[b_idx] = cci;
                                    plane_u64[b_idx] = active_u64[ai_hit];
                                    if b_idx > max_plane_bit { max_plane_bit = b_idx; }
                                    active_done[ai_hit] = true;
                                    stmt_ok = true;
                                }
                            }
                        }
                    }
                }
            }

            if !stmt_ok { return false, false, Error.none; }
        }

        if !has_arr { return false, false, Error.none; }
        for ai in 0..active_len {
            if !active_done[ai] { return false, false, Error.none; }
        }
        if info.first != 0 && m.node(info.first).tag == core::Tag.constant && m.node(info.first).b == 0 && m.node(info.first).a == 0 {
            start_is_0 = true;
        }
        if info.end != 0 && m.node(info.end).tag == core::Tag.constant && m.node(info.end).b == 0 {
            let ev = m.node(info.end).a;
            if (ev == 16 || ev == 32 || ev == 64) && ev <= max_bits {
                const_end = ev;
            }
        }
        matched = true;
    }

    if !matched { return false, false, Error.none; }

    let arr_base, arr_len, need_nz, arr_mem, buf_ok = loadU8BufPtrLen(g, f, arr_val);
    if !buf_ok { return false, false, Error.none; }

    var off_loc: u32 = 0xffffffff;
    if off_id != 0 {
        let ov, oerr = expr(g, f, off_id);
        if oerr != Error.none { return false, false, oerr; }
        off_loc = w(g, ov, 0);
    }

    // Build pre-shifted LUT if bit-planes are active (shifts bit `max_plane_bit` into bit 7).
    var shifted_lut = plane_lut;
    var lut_locs = U8CaseLutLocals {};
    if has_planes {
        recordU8CaseLutFold(g, plane_lut);
        let shift_top: u32 = (7 - (max_plane_bit as u32));
        shifted_lut.default_val = ((plane_lut.default_val as u32) << shift_top) as u8;
        for slot in 0..16 {
            shifted_lut.lo[slot] = ((plane_lut.lo[slot] as u32) << shift_top) as u8;
            shifted_lut.hi[slot] = ((plane_lut.hi[slot] as u32) << shift_top) as u8;
        }
        lut_locs = initU8CaseLutLocals(g, f, shifted_lut, false);
    }

    var pred_splats: u32[4] = [0; 4];
    for pi in 0..pred_len {
        pred_splats[pi] = local(g, f, VT_v128);
        if pred_is_const[pi] {
            emitV128ConstByteSplat(g, pred_const_u8[pi]);
        } else {
            let iv, ierr = expr(g, f, pred_inv_id[pi]);
            if ierr != Error.none { return false, false, ierr; }
            lget(g, w(g, iv, 0));
            simdOp(g, SIMD_i8x16_splat);
        }
        lset(g, pred_splats[pi]);
    }

    // When `0..16/32/64` has statically proven in-bounds indexing and no runtime null check,
    // emit straight-line unrolled SIMD with zero guard branch and zero scalar fallback loop!
    let proven_complete = start_is_0 && const_end != 0 && all_elem_proven && !need_nz;
    let off_end = local32(g, f);
    var guard_if: u32 = 0xffffffff;
    if !proven_complete {
        // Compute off_end = off + end_local (checking no u32 overflow) and guard `end_local > index && end_local <= max_bits && off_end <= arr_len`.
        if off_loc != 0xffffffff {
            lget(g, off_loc); lget(g, end_local); op(g, OP_i32_add); ltee(g, off_end);
            lget(g, off_loc); op(g, OP_i32_ge_u);
            lget(g, off_end); lget(g, arr_len); op(g, OP_i32_le_u); op(g, OP_i32_and);
        } else {
            lget(g, end_local); ltee(g, off_end);
            lget(g, arr_len); op(g, OP_i32_le_u);
        }
        lget(g, end_local); lget(g, index); op(g, OP_i32_gt_u); op(g, OP_i32_and);
        lget(g, end_local); i32Const(g, max_bits); op(g, OP_i32_le_u); op(g, OP_i32_and);
        if need_nz {
            lget(g, arr_base); i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_and);
        }
        guard_if = open(g, f, OP_if_);
    }

    let vraw = local(g, f, VT_v128);
    var vcodes: u32 = 0;
    if has_planes { vcodes = local(g, f, VT_v128); }

    let ptr = local32(g, f);
    if off_loc != 0xffffffff {
        lget(g, arr_base); lget(g, off_loc); op(g, OP_i32_add);
        if !start_is_0 { lget(g, index); op(g, OP_i32_add); }
        lset(g, ptr);
    } else if !start_is_0 {
        lget(g, arr_base); lget(g, index); op(g, OP_i32_add); lset(g, ptr);
    } else {
        lget(g, arr_base); lset(g, ptr);
    }

    if start_is_0 && const_end != 0 {
        // Straight-line unrolled 16B / 32B / 64B emission (scalar tail becomes dead and pruned!).
        let n_chunks = (const_end >> 4) as i64;
        for ch in 0..n_chunks {
            let byte_off = (ch as u32) << 4;
            lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, byte_off, arr_mem); lset(g, vraw);
            if has_planes {
                emitU8CaseLut(g, shifted_lut, lut_locs, vraw, false);
                lset(g, vcodes);
                var b: i64 = max_plane_bit as i64;
                while b >= 0 {
                    if plane_ci[b] >= 0 {
                        let cloc = w(g, g.s.vals[iteration.start + plane_ci[b]], 0);
                        lget(g, vcodes); simdOp(g, SIMD_i8x16_bitmask);
                        emitOrBitmaskIntoCarry(g, cloc, plane_u64[b], 1, byte_off, 0, 0xffffffff);
                    }
                    if b > 0 {
                        lget(g, vcodes); lget(g, vcodes); simdOp(g, SIMD_i8x16_add); lset(g, vcodes);
                    }
                    b -= 1;
                }
            }
            for pi in 0..pred_len {
                let cloc = w(g, g.s.vals[iteration.start + pred_ci[pi]], 0);
                lget(g, vraw); lget(g, pred_splats[pi]); simdOp(g, simdU8CmpOpcode(pred_op[pi]));
                simdOp(g, SIMD_i8x16_bitmask);
                emitOrBitmaskIntoCarry(g, cloc, pred_u64[pi], 1, byte_off, 0, 0xffffffff);
            }
        }
        i32Const(g, const_end); lset(g, index);
    } else {
        // Dynamic range: 16B SIMD loop + safe backward-aligned final load if `off_end >= 16`.
        let p_exit = open(g, f, OP_block);
        let p_top = open(g, f, OP_loop);
        lget(g, end_local); lget(g, index); op(g, OP_i32_sub);
        i32Const(g, 16); op(g, OP_i32_lt_u); br(g, f, OP_br_if, p_exit);

        lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 0, arr_mem); lset(g, vraw);
        if has_planes {
            emitU8CaseLut(g, shifted_lut, lut_locs, vraw, false);
            lset(g, vcodes);
            var b: i64 = max_plane_bit as i64;
            while b >= 0 {
                if plane_ci[b] >= 0 {
                    let cloc = w(g, g.s.vals[iteration.start + plane_ci[b]], 0);
                    lget(g, vcodes); simdOp(g, SIMD_i8x16_bitmask);
                    emitOrBitmaskIntoCarry(g, cloc, plane_u64[b], 2, 0, index, 0xffffffff);
                }
                if b > 0 {
                    lget(g, vcodes); lget(g, vcodes); simdOp(g, SIMD_i8x16_add); lset(g, vcodes);
                }
                b -= 1;
            }
        }
        for pi in 0..pred_len {
            let cloc = w(g, g.s.vals[iteration.start + pred_ci[pi]], 0);
            lget(g, vraw); lget(g, pred_splats[pi]); simdOp(g, simdU8CmpOpcode(pred_op[pi]));
            simdOp(g, SIMD_i8x16_bitmask);
            emitOrBitmaskIntoCarry(g, cloc, pred_u64[pi], 2, 0, index, 0xffffffff);
        }

        lget(g, ptr); i32Const(g, 16); op(g, OP_i32_add); lset(g, ptr);
        lget(g, index); i32Const(g, 16); op(g, OP_i32_add); lset(g, index);
        br(g, f, OP_br, p_top);
        close(g, f);
        close(g, f);

        // Final 1..15 bytes via safe backward-aligned 16B load when `off_end >= 16`.
        lget(g, index); lget(g, end_local); op(g, OP_i32_lt_u);
        lget(g, off_end); i32Const(g, 16); op(g, OP_i32_ge_u); op(g, OP_i32_and);
        let tail_if = open(g, f, OP_if_);
        let rshift = local32(g, f);
        i32Const(g, 16); lget(g, end_local); lget(g, index); op(g, OP_i32_sub); op(g, OP_i32_sub);
        lset(g, rshift);
        lget(g, arr_base); lget(g, off_end); i32Const(g, 16); op(g, OP_i32_sub); op(g, OP_i32_add);
        simdMemOpMem(g, SIMD_v128_load, 0, 0, arr_mem); lset(g, vraw);
        if has_planes {
            emitU8CaseLut(g, shifted_lut, lut_locs, vraw, false);
            lset(g, vcodes);
            var b: i64 = max_plane_bit as i64;
            while b >= 0 {
                if plane_ci[b] >= 0 {
                    let cloc = w(g, g.s.vals[iteration.start + plane_ci[b]], 0);
                    lget(g, vcodes); simdOp(g, SIMD_i8x16_bitmask);
                    emitOrBitmaskIntoCarry(g, cloc, plane_u64[b], 2, 0, index, rshift);
                }
                if b > 0 {
                    lget(g, vcodes); lget(g, vcodes); simdOp(g, SIMD_i8x16_add); lset(g, vcodes);
                }
                b -= 1;
            }
        }
        for pi in 0..pred_len {
            let cloc = w(g, g.s.vals[iteration.start + pred_ci[pi]], 0);
            lget(g, vraw); lget(g, pred_splats[pi]); simdOp(g, simdU8CmpOpcode(pred_op[pi]));
            simdOp(g, SIMD_i8x16_bitmask);
            emitOrBitmaskIntoCarry(g, cloc, pred_u64[pi], 2, 0, index, rshift);
        }
        lget(g, end_local); lset(g, index);
        popCheckedArraysAt(f, tail_if);
        close(g, f);
    }

    if proven_complete {
        let aerr = assign(g, f, iteration, outgoing, loop_id);
        if aerr != Error.none { return true, true, aerr; }
        f.checked_elems_len = 0;
        return true, true, Error.none;
    }

    popCheckedArraysAt(f, guard_if);
    close(g, f);
    return true, false, Error.none;
}

// ============================================================================
// Threshold-Filtered SIMD Block-Skip (`for id in start..end: let v = arr[id]; if pred(v, thresh): ...`)
// ============================================================================

struct ThresholdSkipPlan {
    active: bool = false,
    elem_tag: wasmty::Tag = wasmty::Tag.unit, // u8_, u16_, u32_
    // 1=gt, 2=ge, 3=lt, 4=le, 5=eq, 6=ne, 7=(v-1)<T, 8=(v-1)<=T, 9=(v!=0 && v<T), 10=(v!=0 && v<=T)
    pred_kind: u8 = 0,
    arr_base: u32 = 0,
    arr_len: u32 = 0,
    arr_mem: u32 = 0,
    skip_ok: u32 = 0,
    thresh_is_const: bool = false,
    thresh_const: u32 = 0,
    thresh_loc: u32 = 0,
}

fn loadScalarBufPtrLen(g: Generator&, f: Fn&, val: Val, want_elem: wasmty::Tag, elem_bytes: u32) -> u32, u32, bool, u32, bool {
    let tg = tagOf(g, val.ty);
    if tg == wasmty::Tag.array {
        if tagOf(g, g.types.node(val.ty).a) != want_elem { return 0, 0, false, 0, false; }
        let ada = findDirectArrayBySlot(f, w(g, val, 0));
        if ada >= 0 && isDirectNonAos(f.direct_arrays[ada]) { return 0, 0, false, 0, false; }
        let b, l = ensureCheckedArray(g, f, val);
        return b, l, false, 0, true;
    }
    if tg == wasmty::Tag.view {
        if tagOf(g, g.types.node(val.ty).a) != want_elem { return 0, 0, false, 0, false; }
        let vm = viewMemKind(g, f, val);
        if vm == 1 { return w(g, val, 2), w(g, val, 3), false, 1, true; }
        if vm != 0 { return 0, 0, false, 0, false; }
        let vslot = w(g, val, 0);
        let vgen = w(g, val, 1);
        let vstart = w(g, val, 2);
        let vlen = w(g, val, 3);
        let cv = findCheckedView(f, vslot, vgen, vstart, vlen);
        if cv >= 0 { return f.checked_views[cv].base, vlen, false, 0, true; }
        let b = tryHoistViewBase(g, f, vslot, vgen, vstart, vlen, elem_bytes, false);
        return b, vlen, true, 0, true;
    }
    return 0, 0, false, 0, false;
}

fn isValidThreshBufVal(g: const Generator&, f: const Fn&, val: Val) -> bool, wasmty::Tag {
    let tg = tagOf(g, val.ty);
    if tg != wasmty::Tag.array && tg != wasmty::Tag.view {
        return false, wasmty::Tag.unit;
    }
    let et = tagOf(g, g.types.node(val.ty).a);
    if et != wasmty::Tag.u8_ && et != wasmty::Tag.u16_ && et != wasmty::Tag.u32_ {
        return false, wasmty::Tag.unit;
    }
    if tg == wasmty::Tag.array {
        let ada = findDirectArrayBySlot(f, w(g, val, 0));
        if ada >= 0 && isDirectNonAos(f.direct_arrays[ada]) { return false, wasmty::Tag.unit; }
        return true, et;
    }
    let vm = viewMemKind(g, f, val);
    return (vm == 0 || vm == 1), et;
}

fn matchThreshElemAccess(
    g: const Generator&,
    f: const Fn&,
    m: const Module&,
    id_in: u32,
    iter_b: u32,
    loop_id: u32,
    lbs: const u32[4]&,
    lexprs: const u32[4]&,
    llen: i64,
) -> bool, Val, wasmty::Tag {
    let id = unwrapIntWidening(g, m, f.env, resolveLeadBind(m, unwrapIntWidening(g, m, f.env, id_in), lbs, lexprs, llen));
    let gok, arr_n, idx_n = matchArrayGet(m, id);
    if !gok || localRef(m, idx_n) != iter_b { return false, neverVal(), wasmty::Tag.unit; }
    let ab = localRef(m, arr_n);
    if ab == 0 { return false, neverVal(), wasmty::Tag.unit; }
    // Read-only proof: array binding must not be a loop carry (value semantics guarantee no mutation).
    let carries = m.loopCarries(loop_id);
    for ci in 0..carries.len {
        if carries[ci].iteration == ab { return false, neverVal(), wasmty::Tag.unit; }
    }
    let _, icell = withCellType(g, f, ab);
    if icell { return false, neverVal(), wasmty::Tag.unit; }
    let av, aok = bindGet(g, f, ab);
    if !aok { return false, neverVal(), wasmty::Tag.unit; }
    let vok, et = isValidThreshBufVal(g, f, av);
    if !vok { return false, neverVal(), wasmty::Tag.unit; }
    return true, av, et;
}

fn resolveThreshOperand(
    g: const Generator&,
    f: const Fn&,
    m: const Module&,
    id_in: u32,
    iter_b: u32,
    loop_id: u32,
    iteration: Vals,
    lbs: const u32[4]&,
    llen: i64,
) -> bool, bool, bool, u32, u32 {
    let id = unwrapIntWidening(g, m, f.env, id_in);
    if id == 0 { return false, false, false, 0, 0; }
    let ty, tok = lowerInEnv(g, m, m.typeOf(id), f.env);
    if !tok { return false, false, false, 0, 0; }
    let tg = tagOf(g, ty);
    if tg != wasmty::Tag.u8_ && tg != wasmty::Tag.u16_ && tg != wasmty::Tag.u32_ {
        return false, false, false, 0, 0;
    }
    let n = m.node(id);
    if n.tag == core::Tag.constant && n.b == 0 {
        return true, true, false, n.a, 0;
    }
    let lb = localRef(m, id);
    if lb == 0 || lb == iter_b { return false, false, false, 0, 0; }
    for k in 0..llen { if lbs[k] == lb { return false, false, false, 0, 0; } }
    let carries = m.loopCarries(loop_id);
    for ci in 0..carries.len {
        if carries[ci].iteration == lb {
            let cv = g.s.vals[iteration.start + ci];
            let ctg = tagOf(g, cv.ty);
            if ctg == wasmty::Tag.u8_ || ctg == wasmty::Tag.u16_ || ctg == wasmty::Tag.u32_ {
                return true, false, true, 0, w(g, cv, 0);
            }
            return false, false, false, 0, 0;
        }
    }
    let _, icell = withCellType(g, f, lb);
    if icell { return false, false, false, 0, 0; }
    let lv, lok = bindGet(g, f, lb);
    if lok && lv.len == 1 {
        let ltg = tagOf(g, lv.ty);
        if ltg == wasmty::Tag.u8_ || ltg == wasmty::Tag.u16_ || ltg == wasmty::Tag.u32_ {
            return true, false, false, 0, w(g, lv, 0);
        }
    }
    return false, false, false, 0, 0;
}

fn opToThreshPredKind(op: core::Op) -> u8 {
    match op {
        greater => { return 1; },
        greater_equal => { return 2; },
        less => { return 3; },
        less_equal => { return 4; },
        equal => { return 5; },
        not_equal => { return 6; },
        _ => { return 0; },
    }
}

// Whether a skipped turn may leave out a leading `let`: evaluating it has no effect and cannot trap.
// The only element read allowed is the tested one, whose bounds the skip checks itself.
recursive fn skippableThreshLet(
    g: const Generator&,
    f: const Fn&,
    m: const Module&,
    id_in: u32,
    tested: const Val&,
    iter_b: u32,
    loop_id: u32,
    lbs: const u32[4]&,
    lexprs: const u32[4]&,
    llen: i64,
    depth: i64 = 0,
) -> bool {
    if depth > 8 { return false; }
    let id = unwrapIntWidening(g, m, f.env, id_in);
    if id == 0 { return false; }
    let n = m.node(id);
    if n.tag == core::Tag.constant || localRef(m, id) != 0 { return true; }
    let read, element, _ = matchThreshElemAccess(g, f, m, id, iter_b, loop_id, lbs, lexprs, llen);
    if read { return element.start == tested.start && element.ty == tested.ty; }
    if !isScalarOrAssocOp(n) || !core::isSafeNonTrappingOp(n.op) { return false; }
    // An operator with an operand of any other type may call a function.
    for operand in [n.a, n.b] {
        if operand == 0 { continue; }
        let ty, known = lowerInEnv(g, m, m.typeOf(operand), f.env);
        if !known || !isScalarTag(tagOf(g, ty)) { return false; }
    }
    return skippableThreshLet(g, f, m, n.a, tested, iter_b, loop_id, lbs, lexprs, llen, depth + 1) &&
        (n.b == 0 || skippableThreshLet(g, f, m, n.b, tested, iter_b, loop_id, lbs, lexprs, llen, depth + 1));
}

fn prepareThresholdSkipLoop(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    iteration: Vals,
    end_loc: u32,
) -> ThresholdSkipPlan {
    var plan = ThresholdSkipPlan {};
    if mayFork(g, f) || info.kind != core::LoopKind.range || info.pattern == 0 || info.body == 0 {
        return plan;
    }

    var arr_val = neverVal();
    var elem_tag = wasmty::Tag.unit;
    var pred_kind: u8 = 0;
    var t_is_const = false;
    var t_is_carry = false;
    var t_const: u32 = 0;
    var t_loc: u32 = 0;

    if f.instance_id < g.s.instances.len {
        let ikey = g.s.instances[f.instance_id].key;
        if ikey.kind == squid_direct_emit::InstanceKind.named && ikey.unit > 0 &&
            squid_parse_ast::isNoInlineHint(g.units[ikey.unit - 1].binding(ikey.id).capability_parameters.inline_hint) {
            return plan;
        }
    }

    {
        let m .= g.units[f.unit - 1];
        let pat = m.pattern(info.pattern);
        if pat.tag != core::PatternTag.bind { return plan; }
        let iter_b = pat.a;
        let carries = m.loopCarries(loop_id);

        var stmts: u32[4] = [0; 4];
        var slen: i64 = 0;
        let bn = m.node(info.body);
        if bn.tag == core::Tag.suite || bn.tag == core::Tag.block_ {
            let ch = m.children(info.body);
            if ch.len == 0 || ch.len > 4 { return plan; }
            for si in 0..ch.len { stmts[si] = ch[si]; }
            slen = ch.len;
        } else {
            stmts[0] = info.body;
            slen = 1;
        }

        // Last statement must be an `if` with no `else`; earlier statements must be pure leading `let`s.
        let last_id = stmts[slen - 1];
        let last_n = m.node(last_id);
        if last_n.tag != core::Tag.if_stmt || last_n.c != 0 { return plan; }
        // Don't duplicate SIMD for pure search/early-exit loops already handled by tryEmitU8EarlyExitLoop.
        if u8BranchSkipsOrExits(m, last_n.b, loop_id) { return plan; }
        // A skipped turn must change nothing: without the branch, every carry keeps the value the turn began with.
        let merges = m.branchMerges(last_id);
        for carry in carries {
            var skipped = carry.backedge;
            for merge in merges {
                if merge.result == carry.backedge { skipped = merge.else_binding; }
            }
            if skipped != carry.iteration { return plan; }
        }

        var lbs: u32[4] = [0; 4];
        var lexprs: u32[4] = [0; 4];
        var llen: i64 = 0;
        for si in 0..(slen - 1) {
            let sn = m.node(stmts[si]);
            if sn.tag != core::Tag.bind || sn.c >= 2 { return plan; }
            lbs[llen] = sn.a;
            lexprs[llen] = sn.b;
            llen += 1;
        }

        let cond_id = last_n.a;
        let cn = m.node(cond_id);

        // Pattern C: short-circuit `v != 0 and v < T` (or `v > 0 and v <= T`) lowered to `Tag.logical (Op.and_)` or `if_value(c1, c2, false)`
        var log_lhs: u32 = 0;
        var log_rhs: u32 = 0;
        if cn.tag == core::Tag.logical && cn.op == core::Op.and_ {
            log_lhs = cn.a;
            log_rhs = cn.b;
        } else if cn.tag == core::Tag.if_value && isConstIntVal(m, unwrapSingleBody(m, cn.c), 0) {
            log_lhs = cn.a;
            log_rhs = unwrapSingleBody(m, cn.b);
        }
        if log_lhs != 0 && log_rhs != 0 {
            let c1 = m.node(log_lhs);
            let c2 = m.node(log_rhs);
            if isScalarOrAssocOp(c1) && isScalarOrAssocOp(c2) {
                var nz_v: u32 = 0;
                if (c1.op == core::Op.not_equal || c1.op == core::Op.greater) && isConstIntVal(m, c1.b, 0) {
                    nz_v = c1.a;
                } else if (c1.op == core::Op.not_equal || c1.op == core::Op.less) && isConstIntVal(m, c1.a, 0) {
                    nz_v = c1.b;
                }
                if nz_v != 0 {
                    let eok, av, et = matchThreshElemAccess(g, f, m, nz_v, iter_b, loop_id, lbs, lexprs, llen);
                    if eok {
                        var cop = c2.op;
                        var t_expr: u32 = 0;
                        let e2a, av2a, _ = matchThreshElemAccess(g, f, m, c2.a, iter_b, loop_id, lbs, lexprs, llen);
                        if e2a && av2a.start == av.start && av2a.ty == av.ty {
                            t_expr = c2.b;
                        } else {
                            let e2b, av2b, _ = matchThreshElemAccess(g, f, m, c2.b, iter_b, loop_id, lbs, lexprs, llen);
                            if e2b && av2b.start == av.start && av2b.ty == av.ty {
                                t_expr = c2.a;
                                cop = flipU8CmpOp(cop);
                            }
                        }
                        if t_expr != 0 && (cop == core::Op.less || cop == core::Op.less_equal) {
                            let tok, tc, tcr, tv, tl = resolveThreshOperand(g, f, m, t_expr, iter_b, loop_id, iteration, lbs, llen);
                            if tok {
                                arr_val = av;
                                elem_tag = et;
                                pred_kind = if cop == core::Op.less { 9 } else { 10 };
                                t_is_const = tc;
                                t_is_carry = tcr;
                                t_const = tv;
                                t_loc = tl;
                            }
                        }
                    }
                }
            }
        } else if isScalarOrAssocOp(cn) {
            let base_pk = opToThreshPredKind(cn.op);
            if base_pk != 0 {
                // Pattern B: `(v - 1) < T` or `(v - 1) <= T` (or flipped `T > (v - 1)` / `T >= (v - 1)`)
                var sub_side: u32 = 0;
                var other_side: u32 = 0;
                var sub_op = cn.op;
                let na = m.node(cn.a);
                let nb = m.node(cn.b);
                if isScalarOrAssocOp(na) && na.op == core::Op.sub && isConstIntVal(m, na.b, 1) {
                    sub_side = na.a; other_side = cn.b;
                } else if isScalarOrAssocOp(nb) && nb.op == core::Op.sub && isConstIntVal(m, nb.b, 1) {
                    sub_side = nb.a; other_side = cn.a; sub_op = flipU8CmpOp(sub_op);
                }
                if sub_side != 0 && (sub_op == core::Op.less || sub_op == core::Op.less_equal) {
                    let eok, av, et = matchThreshElemAccess(g, f, m, sub_side, iter_b, loop_id, lbs, lexprs, llen);
                    if eok {
                        let tok, tc, tcr, tv, tl = resolveThreshOperand(g, f, m, other_side, iter_b, loop_id, iteration, lbs, llen);
                        if tok {
                            arr_val = av;
                            elem_tag = et;
                            pred_kind = if sub_op == core::Op.less { 7 } else { 8 };
                            t_is_const = tc;
                            t_is_carry = tcr;
                            t_const = tv;
                            t_loc = tl;
                        }
                    }
                }
                // Pattern A: direct `v <cmp> T` (or `T <cmp> v`)
                if pred_kind == 0 {
                    let e1, av1, et1 = matchThreshElemAccess(g, f, m, cn.a, iter_b, loop_id, lbs, lexprs, llen);
                    if e1 {
                        let tok, tc, tcr, tv, tl = resolveThreshOperand(g, f, m, cn.b, iter_b, loop_id, iteration, lbs, llen);
                        if tok {
                            arr_val = av1; elem_tag = et1; pred_kind = base_pk;
                            t_is_const = tc; t_is_carry = tcr; t_const = tv; t_loc = tl;
                        }
                    } else {
                        let e2, av2, et2 = matchThreshElemAccess(g, f, m, cn.b, iter_b, loop_id, lbs, lexprs, llen);
                        if e2 {
                            let tok, tc, tcr, tv, tl = resolveThreshOperand(g, f, m, cn.a, iter_b, loop_id, iteration, lbs, llen);
                            if tok {
                                arr_val = av2; elem_tag = et2; pred_kind = opToThreshPredKind(flipU8CmpOp(cn.op));
                                t_is_const = tc; t_is_carry = tcr; t_const = tv; t_loc = tl;
                            }
                        }
                    }
                }
            }
        }

        if pred_kind == 0 { return plan; }
        for li in 0..llen {
            if !skippableThreshLet(g, f, m, lexprs[li], arr_val, iter_b, loop_id, lbs, lexprs, llen) { return plan; }
        }
    }

    // For U8 byte loops without a dynamic loop-carry threshold (like Top-K/ArgMax),
    // only skip on exact byte equality (`== K`); broad byte inequalities (`c > 32u8`, `c != 0`)
    // match densely on text and add code bloat / branch overhead without skipping blocks.
    if elem_tag == wasmty::Tag.u8_ && !t_is_carry && pred_kind != 5 {
        return plan;
    }
    let elem_bytes: u32 = if elem_tag == wasmty::Tag.u8_ { 1 } else if elem_tag == wasmty::Tag.u16_ { 2 } else { 4 };
    let ab, al, need_nz, am, bok = loadScalarBufPtrLen(g, f, arr_val, elem_tag, elem_bytes);
    if !bok { return plan; }

    let skip_ok = local32(g, f);
    lget(g, end_loc); lget(g, al); op(g, OP_i32_le_u);
    if need_nz {
        lget(g, ab); i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_and);
    }
    lset(g, skip_ok);

    plan.active = true;
    plan.elem_tag = elem_tag;
    plan.pred_kind = pred_kind;
    plan.arr_base = ab;
    plan.arr_len = al;
    plan.arr_mem = am;
    plan.skip_ok = skip_ok;
    plan.thresh_is_const = t_is_const;
    plan.thresh_const = t_const;
    plan.thresh_loc = t_loc;
    return plan;
}

// Emits aligned SIMD block-skip right at the top of `OP_loop` before checking `index >= end_loc`.
// Only skips blocks where the guard predicate is provably false for every lane in the block!
fn emitThresholdSkipPrefix(g: Generator&, f: Fn&, plan: const ThresholdSkipPlan&, index: u32, end_loc: u32) {
    if !plan.active { return; }
    let is_u8 = plan.elem_tag == wasmty::Tag.u8_;
    let is_u16 = plan.elem_tag == wasmty::Tag.u16_;
    let stride: u32 = if is_u8 || is_u16 { 16 } else { 8 };
    let elem_shift: u32 = if is_u8 { 0 } else if is_u16 { 1 } else { 2 };
    let byte_step: u32 = stride << elem_shift; // 16 for u8, 32 for u16/u32
    let max_elem: u32 = if is_u8 { 255 } else if is_u16 { 65535 } else { 0xffffffff };
    let pk = plan.pred_kind;

    // Only attempt SIMD skip at stride-aligned indices with >= stride elements remaining.
    lget(g, plan.skip_ok);
    lget(g, index); i32Const(g, stride - 1); op(g, OP_i32_and); op(g, OP_i32_eqz); op(g, OP_i32_and);
    lget(g, index); lget(g, end_loc); op(g, OP_i32_lt_u); op(g, OP_i32_and);
    lget(g, end_loc); lget(g, index); op(g, OP_i32_sub); i32Const(g, stride); op(g, OP_i32_ge_u); op(g, OP_i32_and);
    let align_if = open(g, f, OP_if_);

    let tval = local32(g, f);
    if plan.thresh_is_const { i32Const(g, plan.thresh_const); } else { lget(g, plan.thresh_loc); }
    lset(g, tval);

    // Handle narrow-element range saturation (guarantees zero false negatives!).
    var run_if: u32 = 0xffffffff;
    let eff_t = local32(g, f);
    if pk == 7 {
        // (v - 1) < T: clamp eff_t = min(T, max_elem)
        if is_u8 || is_u16 {
            lget(g, tval); i32Const(g, max_elem);
            lget(g, tval); i32Const(g, max_elem); op(g, OP_i32_lt_u); op(g, OP_select);
            lset(g, eff_t);
        } else {
            lget(g, tval); lset(g, eff_t);
        }
    } else if pk == 8 {
        // (v - 1) <= T: exact as (v - 1) < (T + 1) when T < max_elem; otherwise don't skip.
        lget(g, tval); i32Const(g, max_elem); op(g, OP_i32_lt_u);
        run_if = open(g, f, OP_if_);
        lget(g, tval); i32Const(g, 1); op(g, OP_i32_add); lset(g, eff_t);
    } else if pk == 9 {
        // v != 0 && v < T: if T == 0 skip all; else eff_t = min(T - 1, max_elem) and test (v - 1) < eff_t!
        lget(g, tval); op(g, OP_i32_eqz);
        let z_if = open(g, f, OP_if_);
        lget(g, end_loc); lset(g, index);
        popCheckedArraysAt(f, z_if);
        op(g, OP_else_);
        run_if = z_if;
        lget(g, tval); i32Const(g, 1); op(g, OP_i32_sub); lset(g, eff_t);
        if is_u8 || is_u16 {
            lget(g, eff_t); i32Const(g, max_elem);
            lget(g, eff_t); i32Const(g, max_elem); op(g, OP_i32_lt_u); op(g, OP_select);
            lset(g, eff_t);
        }
    } else if pk == 10 {
        // v != 0 && v <= T: eff_t = min(T, max_elem) and test (v - 1) < eff_t!
        if is_u8 || is_u16 {
            lget(g, tval); i32Const(g, max_elem);
            lget(g, tval); i32Const(g, max_elem); op(g, OP_i32_lt_u); op(g, OP_select);
            lset(g, eff_t);
        } else {
            // For U32: if T == 0xffffffff, v != 0 && v <= 0xffffffff is just v != 0, still exact as (v-1) < 0xffffffff!
            lget(g, tval); lset(g, eff_t);
        }
    } else if (is_u8 || is_u16) && (pk == 1 || pk == 2 || pk == 5) {
        // gt (T >= max_elem) / ge (T > max_elem) / eq (T > max_elem): impossible -> jump index = end_loc!
        lget(g, tval); i32Const(g, max_elem);
        op(g, if pk == 1 { OP_i32_ge_u } else { OP_i32_gt_u });
        let imp_if = open(g, f, OP_if_);
        lget(g, end_loc); lset(g, index);
        popCheckedArraysAt(f, imp_if);
        op(g, OP_else_);
        run_if = imp_if;
        lget(g, tval); lset(g, eff_t);
    } else if (is_u8 || is_u16) && (pk == 3 || pk == 4 || pk == 6) {
        // lt (T > max_elem) / le (T >= max_elem) / ne (T > max_elem): always true -> don't skip!
        lget(g, tval); i32Const(g, max_elem);
        op(g, if pk == 4 { OP_i32_lt_u } else { OP_i32_le_u });
        run_if = open(g, f, OP_if_);
        lget(g, tval); lset(g, eff_t);
    } else {
        lget(g, tval); lset(g, eff_t);
    }

    let splat_op: u32 = if is_u8 { SIMD_i8x16_splat } else if is_u16 { SIMD_i16x8_splat } else { SIMD_i32x4_splat };
    let v_thresh = local(g, f, VT_v128);
    lget(g, eff_t); simdOp(g, splat_op); lset(g, v_thresh);

    var v_one: u32 = 0;
    if pk >= 7 {
        v_one = local(g, f, VT_v128);
        i32Const(g, 1); simdOp(g, splat_op); lset(g, v_one);
    }

    let ptr = local32(g, f);
    lget(g, plan.arr_base);
    lget(g, index);
    if elem_shift != 0 { i32Const(g, elem_shift); op(g, OP_i32_shl); }
    op(g, OP_i32_add);
    lset(g, ptr);

    let sub_op: u32 = if is_u8 { SIMD_i8x16_sub } else if is_u16 { SIMD_i16x8_sub } else { SIMD_i32x4_sub };
    let min_op: u32 = if is_u8 { SIMD_i8x16_min_u } else if is_u16 { SIMD_i16x8_min_u } else { SIMD_i32x4_min_u };
    let max_op: u32 = if is_u8 { SIMD_i8x16_max_u } else if is_u16 { SIMD_i16x8_max_u } else { SIMD_i32x4_max_u };
    var cmp_op: u32 = 0;
    if is_u8 {
        if pk == 1 { cmp_op = SIMD_i8x16_gt_u; }
        else if pk == 2 { cmp_op = SIMD_i8x16_ge_u; }
        else if pk == 3 || pk >= 7 { cmp_op = SIMD_i8x16_lt_u; }
        else if pk == 4 { cmp_op = SIMD_i8x16_le_u; }
        else if pk == 5 { cmp_op = SIMD_i8x16_eq; }
        else { cmp_op = SIMD_i8x16_ne; }
    } else if is_u16 {
        if pk == 1 { cmp_op = SIMD_i16x8_gt_u; }
        else if pk == 2 { cmp_op = SIMD_i16x8_ge_u; }
        else if pk == 3 || pk >= 7 { cmp_op = SIMD_i16x8_lt_u; }
        else if pk == 4 { cmp_op = SIMD_i16x8_le_u; }
        else if pk == 5 { cmp_op = SIMD_i16x8_eq; }
        else { cmp_op = SIMD_i16x8_ne; }
    } else {
        if pk == 1 { cmp_op = SIMD_i32x4_gt_u; }
        else if pk == 2 { cmp_op = SIMD_i32x4_ge_u; }
        else if pk == 3 || pk >= 7 { cmp_op = SIMD_i32x4_lt_u; }
        else if pk == 4 { cmp_op = SIMD_i32x4_le_u; }
        else if pk == 5 { cmp_op = SIMD_i32x4_eq; }
        else { cmp_op = SIMD_i32x4_ne; }
    }

    let s_exit = open(g, f, OP_block);
    let s_top = open(g, f, OP_loop);
    if is_u8 {
        lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 0, plan.arr_mem);
        if pk >= 7 { lget(g, v_one); simdOp(g, sub_op); }
        lget(g, v_thresh); simdOp(g, cmp_op);
    } else if pk == 1 || pk == 2 {
        // Combine 2 vectors via max_u before single compare!
        lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 0, plan.arr_mem);
        lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 16, plan.arr_mem);
        simdOp(g, max_op);
        lget(g, v_thresh); simdOp(g, cmp_op);
    } else if pk == 3 || pk == 4 || pk >= 7 {
        // Combine 2 vectors via min_u before single compare!
        lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 0, plan.arr_mem);
        if pk >= 7 { lget(g, v_one); simdOp(g, sub_op); }
        lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 16, plan.arr_mem);
        if pk >= 7 { lget(g, v_one); simdOp(g, sub_op); }
        simdOp(g, min_op);
        lget(g, v_thresh); simdOp(g, cmp_op);
    } else {
        // eq / ne: compare both vectors and OR
        lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 0, plan.arr_mem);
        lget(g, v_thresh); simdOp(g, cmp_op);
        lget(g, ptr); simdMemOpMem(g, SIMD_v128_load, 0, 16, plan.arr_mem);
        lget(g, v_thresh); simdOp(g, cmp_op);
        simdOp(g, SIMD_v128_or);
    }
    simdOp(g, SIMD_v128_any_true);
    br(g, f, OP_br_if, s_exit);

    lget(g, index); i32Const(g, stride); op(g, OP_i32_add); lset(g, index);
    lget(g, ptr); i32Const(g, byte_step); op(g, OP_i32_add); lset(g, ptr);
    lget(g, end_loc); lget(g, index); op(g, OP_i32_sub);
    i32Const(g, stride); op(g, OP_i32_ge_u);
    lget(g, index); lget(g, end_loc); op(g, OP_i32_lt_u); op(g, OP_i32_and);
    br(g, f, OP_br_if, s_top);
    close(g, f);
    close(g, f);

    if run_if != 0xffffffff {
        popCheckedArraysAt(f, run_if);
        close(g, f);
    }
    popCheckedArraysAt(f, align_if);
    close(g, f);
}

// ============================================================================
// 2-Wide U64 Elementwise Bitwise/Arithmetic Loop Vectorizer
// Supports both direct `#[N; U64]` / `#[U64]` arrays AND 1-level struct-field
// arrays (`st.nxt[i] := self | st.tmp[i]`) on flat records or 1-variant nominals!
// ============================================================================

struct U64ArrRef {
    valid: bool = false,
    root_b: u32 = 0,
    root_val: Val = neverVal(),
    has_field: bool = false,
    field_pos: i64 = -1,
    is_nominal: bool = false,
    nom_tag: u32 = 0,
    off_id: u32 = 0,
    ptr_loc: u32 = 0,
    mem_idx: u32 = 0,
}

fn u64ArrRefEqual(m: const Module&, a: const U64ArrRef&, b: const U64ArrRef&) -> bool {
    return a.root_b == b.root_b && a.has_field == b.has_field && a.field_pos == b.field_pos && u8OffEqual(m, a.off_id, b.off_id);
}

// A record or the sole constructor of a nominal has a fixed layout.
fn physicalField(g: Generator&, ty: Ty, field: u32) -> i64, Ty, u32 {
    var record = ty;
    var tag: u32 = 0;
    if tagOf(g, ty) == wasmty::Tag.nominal {
        let cases, err = g.types.variants(ty);
        if err != Error.none || cases.len != 1 { return -1, 0, 0; }
        record = g.types.variant_payloads[cases.payloads];
        tag = g.types.variant_tags[cases.tags];
    }
    let pos = g.types.findField(record, field);
    if pos < 0 { return -1, 0, 0; }
    return pos, g.types.recordField(record, pos).ty, tag;
}

fn resolveU64FieldArrayMeta(g: Generator&, m: const Module&, root_val: Val, field_id: u32) -> bool, i64, bool, u32 {
    let sp = m.fieldSpelling(field_id);
    if !sp.present { return false, -1, false, 0; }
    let pos, ty, tag = physicalField(g, root_val.ty, g.types.fieldName(sp.value));
    if pos < 0 || tagOf(g, ty) != wasmty::Tag.array || tagOf(g, g.types.node(ty).a) != wasmty::Tag.u64_ {
        return false, -1, false, 0;
    }
    return true, pos, tagOf(g, root_val.ty) == wasmty::Tag.nominal, tag;
}

fn materializeU64ArrVal(g: Generator&, f: Fn&, r: const U64ArrRef&, id: u32) -> Val, bool, Error {
    if !r.has_field {
        return r.root_val, true, Error.none;
    }
    var rec = r.root_val;
    if r.is_nominal {
        let unwrapped, uerr = unwrapVariant(g, f, rec, r.nom_tag, id);
        if uerr != Error.none { return neverVal(), false, uerr; }
        rec = unwrapped;
    }
    let fval, ferr = recordField(g, f, rec, r.field_pos, id);
    if ferr != Error.none { return neverVal(), false, ferr; }
    let ada = findDirectArrayBySlot(f, w(g, fval, 0));
    if ada >= 0 && isDirectNonAos(f.direct_arrays[ada]) { return neverVal(), false, Error.none; }
    return fval, true, Error.none;
}

struct U64VecPlan {
    iter_b: u32 = 0,
    self_b: u32 = 0,
    dst: U64ArrRef = U64ArrRef {},
    srcs: U64ArrRef[4] = [U64ArrRef {}; 4],
    src_len: i64 = 0,
    inv_ids: u32[4] = [0; 4],
    inv_vlocs: u32[4] = [0; 4],
    inv_len: i64 = 0,
}

fn addU64VecSrc(plan: U64VecPlan&, m: const Module&, r: U64ArrRef) -> i64 {
    if u64ArrRefEqual(m, plan.dst, r) { return 0; }
    for k in 0..plan.src_len {
        if u64ArrRefEqual(m, plan.srcs[k], r) { return k + 1; }
    }
    if plan.src_len >= 4 { return -1; }
    let idx = plan.src_len;
    plan.srcs[idx] = r;
    plan.src_len += 1;
    return idx + 1;
}

fn matchU64ArrContainer(g: Generator&, f: const Fn&, m: const Module&, arr_n: u32) -> bool, U64ArrRef {
    var r = U64ArrRef {};
    let lb = localRef(m, arr_n);
    if lb != 0 {
        let _, icell = withCellType(g, f, lb);
        if icell { return false, r; }
        let av, aok = bindGet(g, f, lb);
        if !aok { return false, r; }
        let tg = tagOf(g, av.ty);
        if tg == wasmty::Tag.array && tagOf(g, g.types.node(av.ty).a) == wasmty::Tag.u64_ {
            let ada = findDirectArrayBySlot(f, w(g, av, 0));
            if ada >= 0 && isDirectNonAos(f.direct_arrays[ada]) { return false, r; }
            r.valid = true; r.root_b = lb; r.root_val = av;
            return true, r;
        }
        if tg == wasmty::Tag.view && tagOf(g, g.types.node(av.ty).a) == wasmty::Tag.u64_ {
            let vm = viewMemKind(g, f, av);
            if vm == 0 || vm == 1 {
                r.valid = true; r.root_b = lb; r.root_val = av;
                return true, r;
            }
        }
        return false, r;
    }
    // Check 1-level field projection: `st.tmp` (Tag.project)
    let an = m.node(arr_n);
    if an.tag == core::Tag.project {
        let rb = localRef(m, an.a);
        if rb == 0 { return false, r; }
        let _, icell = withCellType(g, f, rb);
        if icell { return false, r; }
        let rv, rok = bindGet(g, f, rb);
        if !rok { return false, r; }
        let fok, fpos, is_nom, ntag = resolveU64FieldArrayMeta(g, m, rv, m.projection(an.b).field);
        if !fok { return false, r; }
        r.valid = true; r.root_b = rb; r.root_val = rv;
        r.has_field = true; r.field_pos = fpos; r.is_nominal = is_nom; r.nom_tag = ntag;
        return true, r;
    }
    return false, r;
}

recursive fn checkU64VecExpr(g: Generator&, f: const Fn&, m: const Module&, plan: U64VecPlan&, id: u32, bad_bs: const u32[16]&, bad_len: i64, depth: i64) -> bool {
    if id == 0 || depth > 8 { return false; }
    let ty, tok = lowerInEnv(g, m, m.typeOf(id), f.env);
    if !tok || tagOf(g, ty) != wasmty::Tag.u64_ { return false; }
    let lb = localRef(m, id);
    if lb != 0 {
        if plan.self_b != 0 && lb == plan.self_b { return true; }
        if lb == plan.iter_b { return false; }
        for k in 0..bad_len { if bad_bs[k] == lb { return false; } }
        let _, icell = withCellType(g, f, lb);
        if icell { return false; }
        let lv, lok = bindGet(g, f, lb);
        if !lok || tagOf(g, lv.ty) != wasmty::Tag.u64_ { return false; }
        for k in 0..plan.inv_len { if plan.inv_ids[k] == id { return true; } }
        if plan.inv_len >= 4 { return false; }
        plan.inv_ids[plan.inv_len] = id;
        plan.inv_len += 1;
        return true;
    }
    let n = m.node(id);
    if n.tag == core::Tag.constant { return true; }
    let gok, arr_n, idx_n = matchArrayGet(m, id);
    if gok {
        let cok, cr = matchU64ArrContainer(g, f, m, arr_n);
        if !cok { return false; }
        var off: u32 = 0;
        if localRef(m, idx_n) == plan.iter_b {
            off = 0;
        } else {
            let in_ = m.node(idx_n);
            if isScalarOrAssocOp(in_) && in_.op == core::Op.add {
                if localRef(m, in_.a) == plan.iter_b && isU8PackInvU32(g, f, m, in_.b, plan.iter_b, bad_bs, bad_len, 0) {
                    off = in_.b;
                } else if localRef(m, in_.b) == plan.iter_b && isU8PackInvU32(g, f, m, in_.a, plan.iter_b, bad_bs, bad_len, 0) {
                    off = in_.a;
                } else {
                    return false;
                }
            } else {
                return false;
            }
        }
        var sr = cr;
        sr.off_id = off;
        return addU64VecSrc(plan, m, sr) >= 0;
    }
    if isScalarOrAssocOp(n) {
        if n.op == core::Op.bit_not {
            return checkU64VecExpr(g, f, m, plan, n.a, bad_bs, bad_len, depth + 1);
        }
        if n.op == core::Op.bit_and || n.op == core::Op.bit_or ||
            n.op == core::Op.bit_xor || n.op == core::Op.add ||
            n.op == core::Op.sub {
            return checkU64VecExpr(g, f, m, plan, n.a, bad_bs, bad_len, depth + 1) &&
                   checkU64VecExpr(g, f, m, plan, n.b, bad_bs, bad_len, depth + 1);
        }
        if n.op == core::Op.shift_left || n.op == core::Op.shift_right {
            let rn = m.node(n.b);
            if rn.tag == core::Tag.constant {
                return checkU64VecExpr(g, f, m, plan, n.a, bad_bs, bad_len, depth + 1);
            }
        }
    }
    return false;
}

recursive fn emitU64VecExpr(g: Generator&, f: Fn&, m: const Module&, plan: const U64VecPlan&, id: u32) {
    let lb = localRef(m, id);
    if lb != 0 {
        if plan.self_b != 0 && lb == plan.self_b {
            lget(g, plan.dst.ptr_loc);
            simdMemOpMem(g, SIMD_v128_load, 3, 0, plan.dst.mem_idx);
            return;
        }
        for k in 0..plan.inv_len {
            if plan.inv_ids[k] == id { lget(g, plan.inv_vlocs[k]); return; }
        }
    }
    let n = m.node(id);
    if n.tag == core::Tag.constant {
        let v64: u64 = (n.a as u64) | ((n.b as u64) << 32);
        i64Const(g, v64 as i64);
        simdOp(g, SIMD_i64x2_splat);
        return;
    }
    let gok, arr_n, idx_n = matchArrayGet(m, id);
    if gok {
        let _, cr = matchU64ArrContainer(g, f, m, arr_n);
        var off: u32 = 0;
        if localRef(m, idx_n) != plan.iter_b {
            let in_ = m.node(idx_n);
            off = if localRef(m, in_.a) == plan.iter_b { in_.b } else { in_.a };
        }
        var sr = cr;
        sr.off_id = off;
        if u64ArrRefEqual(m, plan.dst, sr) {
            lget(g, plan.dst.ptr_loc);
            simdMemOpMem(g, SIMD_v128_load, 3, 0, plan.dst.mem_idx);
            return;
        }
        for k in 0..plan.src_len {
            if u64ArrRefEqual(m, plan.srcs[k], sr) {
                lget(g, plan.srcs[k].ptr_loc);
                simdMemOpMem(g, SIMD_v128_load, 3, 0, plan.srcs[k].mem_idx);
                return;
            }
        }
    }
    if isScalarOrAssocOp(n) {
        if n.op == core::Op.bit_not {
            emitU64VecExpr(g, f, m, plan, n.a);
            simdOp(g, SIMD_v128_not);
            return;
        }
        if n.op == core::Op.shift_left || n.op == core::Op.shift_right {
            emitU64VecExpr(g, f, m, plan, n.a);
            i32Const(g, m.node(n.b).a & 63);
            simdOp(g, if n.op == core::Op.shift_left { SIMD_i64x2_shl } else { SIMD_i64x2_shr_u });
            return;
        }
        emitU64VecExpr(g, f, m, plan, n.a);
        emitU64VecExpr(g, f, m, plan, n.b);
        if n.op == core::Op.bit_or { simdOp(g, SIMD_v128_or); }
        else if n.op == core::Op.bit_and { simdOp(g, SIMD_v128_and); }
        else if n.op == core::Op.bit_xor { simdOp(g, SIMD_v128_xor); }
        else if n.op == core::Op.add { simdOp(g, SIMD_i64x2_add); }
        else if n.op == core::Op.sub { simdOp(g, SIMD_i64x2_sub); }
    }
}

fn tryEmitU64BitwiseForLoop(
    g: Generator&,
    f: Fn&,
    loop_id: u32,
    info: core::LoopInfo,
    carry_in_place: const bool[64]&,
    index: u32,
    end_local: u32,
) -> Error {
    if mayFork(g, f) { return Error.none; }
    if info.kind != core::LoopKind.range || info.pattern == 0 || info.body == 0 {
        return Error.none;
    }

    var plan = U64VecPlan {};
    var rhs_id: u32 = 0;
    var need_direct_dst = false;
    var matched = false;

    {
        let m .= g.units[f.unit - 1];
        let pat = m.pattern(info.pattern);
        if pat.tag != core::PatternTag.bind { return Error.none; }
        plan.iter_b = pat.a;

        let carries = m.loopCarries(loop_id);
        if carries.len > 64 { return Error.none; }
        var bad_bs: u32[16] = [0; 16];
        var bad_len: i64 = 0;
        var non_ip_ci: i64 = -1;
        for ci in 0..carries.len {
            if bad_len < 16 { bad_bs[bad_len] = carries[ci].iteration; bad_len += 1; }
            if !carry_in_place[ci] {
                if non_ip_ci >= 0 { return Error.none; }
                non_ip_ci = ci;
            }
        }

        let body_stmt = unwrapSingleBody(m, info.body);
        if body_stmt == 0 { return Error.none; }
        let bn = m.node(body_stmt);
        var uid: u32 = 0;
        var bind_out: u32 = 0;
        if bn.tag == core::Tag.update { uid = body_stmt; }
        else if bn.tag == core::Tag.bind && bn.c < 2 && m.node(bn.b).tag == core::Tag.update {
            uid = bn.b;
            bind_out = bn.a;
        }
        if uid == 0 { return Error.none; }

        let uinfo = m.updateInfo(uid);
        let sels = m.updateSelectors(uid);
        let db = localRef(m, uinfo.root);
        if db == 0 { return Error.none; }
        if non_ip_ci >= 0 {
            // Allow a single unboxed record/1-variant nominal carry whose direct-array field is updated in-place.
            if db != carries[non_ip_ci].iteration || bind_out != carries[non_ip_ci].backedge {
                return Error.none;
            }
            need_direct_dst = true;
        }
        let _, icell = withCellType(g, f, db);
        if icell { return Error.none; }
        let dv, dok = bindGet(g, f, db);
        if !dok { return Error.none; }
        if need_direct_dst {
            let boxed, berr = isBoxed(g, f, dv.ty, loop_id);
            if berr != Error.none { g.dropFailure(); return Error.none; }
            if boxed { return Error.none; }
        }

        var idx_expr: u32 = 0;
        if sels.len == 1 && sels[0].kind == core::UpdateKind.index {
            if need_direct_dst { return Error.none; }
            if tagOf(g, dv.ty) != wasmty::Tag.array || tagOf(g, g.types.node(dv.ty).a) != wasmty::Tag.u64_ {
                return Error.none;
            }
            let ada = findDirectArrayBySlot(f, w(g, dv, 0));
            if ada >= 0 && isDirectNonAos(f.direct_arrays[ada]) { return Error.none; }
            plan.dst.valid = true;
            plan.dst.root_b = db;
            plan.dst.root_val = dv;
            idx_expr = sels[0].index;
        } else if sels.len == 2 && sels[0].kind == core::UpdateKind.field && sels[1].kind == core::UpdateKind.index {
            let fok, fpos, is_nom, ntag = resolveU64FieldArrayMeta(g, m, dv, m.projection(sels[0].projection).field);
            if !fok { return Error.none; }
            plan.dst.valid = true;
            plan.dst.root_b = db;
            plan.dst.root_val = dv;
            plan.dst.has_field = true;
            plan.dst.field_pos = fpos;
            plan.dst.is_nominal = is_nom;
            plan.dst.nom_tag = ntag;
            idx_expr = sels[1].index;
        } else {
            return Error.none;
        }

        if localRef(m, idx_expr) == plan.iter_b {
            plan.dst.off_id = 0;
        } else {
            let in_ = m.node(idx_expr);
            if isScalarOrAssocOp(in_) && in_.op == core::Op.add {
                if localRef(m, in_.a) == plan.iter_b && isU8PackInvU32(g, f, m, in_.b, plan.iter_b, bad_bs, bad_len, 0) {
                    plan.dst.off_id = in_.b;
                } else if localRef(m, in_.b) == plan.iter_b && isU8PackInvU32(g, f, m, in_.a, plan.iter_b, bad_bs, bad_len, 0) {
                    plan.dst.off_id = in_.a;
                } else {
                    return Error.none;
                }
            } else {
                return Error.none;
            }
        }

        plan.self_b = uinfo.self_binding;
        rhs_id = uinfo.value;
        if !checkU64VecExpr(g, f, m, plan, rhs_id, bad_bs, bad_len, 0) {
            return Error.none;
        }
        matched = true;
    }

    if !matched { return Error.none; }

    // Materialize destination and source U64 array handles.
    let dst_arr_val, dst_ok, derr = materializeU64ArrVal(g, f, plan.dst, loop_id);
    if derr != Error.none { return derr; }
    if !dst_ok { return Error.none; }
    if need_direct_dst && findDirectArrayBySlot(f, w(g, dst_arr_val, 0)) < 0 {
        return Error.none;
    }
    let dst_base, dst_len = ensureCheckedArray(g, f, dst_arr_val);

    let avail_n = local32(g, f);
    lget(g, end_local); lget(g, index); op(g, OP_i32_sub); ltee(g, avail_n);
    i32Const(g, 2); op(g, OP_i32_ge_u);
    lget(g, end_local); lget(g, index); op(g, OP_i32_gt_u); op(g, OP_i32_and);
    let guard_loc = local32(g, f);
    lset(g, guard_loc);

    let dst_start = local32(g, f);
    if plan.dst.off_id == 0 {
        lget(g, index); lset(g, dst_start);
    } else {
        let dov, doerr = expr(g, f, plan.dst.off_id);
        if doerr != Error.none { return doerr; }
        lget(g, w(g, dov, 0)); lget(g, index); op(g, OP_i32_add); lset(g, dst_start);
        lget(g, guard_loc); lget(g, dst_start); lget(g, index); op(g, OP_i32_ge_u); op(g, OP_i32_and); lset(g, guard_loc);
    }
    let dst_end = local32(g, f);
    lget(g, guard_loc);
    lget(g, dst_start); lget(g, avail_n); op(g, OP_i32_add); ltee(g, dst_end);
    lget(g, dst_start); op(g, OP_i32_ge_u); op(g, OP_i32_and);
    lget(g, dst_end); lget(g, dst_len); op(g, OP_i32_le_u); op(g, OP_i32_and);
    lset(g, guard_loc);

    let dst_ptr = local32(g, f);
    lget(g, dst_base); lget(g, dst_start); i32Const(g, 3); op(g, OP_i32_shl); op(g, OP_i32_add); lset(g, dst_ptr);
    plan.dst.ptr_loc = dst_ptr;
    plan.dst.mem_idx = 0;

    for k in 0..plan.src_len {
        let s_arr_val, s_ok, serr = materializeU64ArrVal(g, f, plan.srcs[k], loop_id);
        if serr != Error.none { return serr; }
        if !s_ok { return Error.none; }
        let ptr, mem, ready, err = emitLaneSource(g, f, s_arr_val, plan.srcs[k].off_id, index, avail_n, guard_loc, dst_ptr, true);
        if err != Error.none { return err; }
        if !ready { return Error.none; }
        plan.srcs[k].ptr_loc = ptr;
        plan.srcs[k].mem_idx = mem;
    }

    for k in 0..plan.inv_len {
        let iv, ierr = expr(g, f, plan.inv_ids[k]);
        if ierr != Error.none { return ierr; }
        let vl = local(g, f, VT_v128);
        lget(g, w(g, iv, 0));
        simdOp(g, SIMD_i64x2_splat);
        lset(g, vl);
        plan.inv_vlocs[k] = vl;
    }

    lget(g, guard_loc);
    let guard_if = open(g, f, OP_if_);
    let simd_n = local32(g, f);
    lget(g, avail_n); i32Const(g, 0xfffffffe); op(g, OP_i32_and); lset(g, simd_n);
    let dst_vec_end = local32(g, f);
    lget(g, dst_ptr); lget(g, simd_n); i32Const(g, 3); op(g, OP_i32_shl); op(g, OP_i32_add); lset(g, dst_vec_end);

    let l_top = open(g, f, OP_loop);
    lget(g, dst_ptr);
    emitU64VecExpr(g, f, g.units[f.unit - 1], plan, rhs_id);
    simdMemOp(g, SIMD_v128_store, 3, 0);

    for k in 0..plan.src_len {
        lget(g, plan.srcs[k].ptr_loc); i32Const(g, 16); op(g, OP_i32_add); lset(g, plan.srcs[k].ptr_loc);
    }
    lget(g, dst_ptr); i32Const(g, 16); op(g, OP_i32_add); ltee(g, dst_ptr);
    lget(g, dst_vec_end); op(g, OP_i32_lt_u); br(g, f, OP_br_if, l_top);
    close(g, f);

    lget(g, index); lget(g, simd_n); op(g, OP_i32_add); lset(g, index);
    popCheckedArraysAt(f, guard_if);
    close(g, f);
    return Error.none;
}
