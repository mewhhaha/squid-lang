namespace squid_backend_simd_intrinsics;
namespace core = squid_check_core;
namespace opt = squid_support;
import std;
import check.core;
import support.option;

enum Lane { unsigned, floating }
enum Shape { unary, convert, binary, binary_to_u32x4, binary_to_u64x2, compare, shift, reduce, select, madd, shuffle, shuffle_u8, swizzle, broadcast, splat_u8, splat_u32, bitmask, bitcast_to_u32x4, bitcast_to_u64x2, extract_u8, extract_u16 }
struct Intrinsic { op: core::Op, arity: u8 = 0, floating: bool = false, wide: bool = false, shape: Shape = Shape.unary }
struct Entry { name: const u8[:], op: core::Op, shape: Shape }
fn lane(value: Intrinsic) -> Lane { if value.floating { return Lane.floating; } return Lane.unsigned; }
fn resultLane(value: Intrinsic) -> Lane {
    if value.shape == Shape.convert { if value.floating { return Lane.unsigned; } return Lane.floating; }
    if value.shape == Shape.compare { return Lane.unsigned; }
    return lane(value);
}
let shared = [
    Entry { "add", core::Op.add, Shape.binary , ..},
    Entry { "sub", core::Op.sub, Shape.binary , ..},
    Entry { "mul", core::Op.mul, Shape.binary , ..},
    Entry { "min", core::Op.min, Shape.binary , ..},
    Entry { "max", core::Op.max, Shape.binary , ..},
    Entry { "eq", core::Op.equal, Shape.compare , ..},
    Entry { "ne", core::Op.not_equal, Shape.compare , ..},
    Entry { "lt", core::Op.less, Shape.compare , ..},
    Entry { "le", core::Op.less_equal, Shape.compare , ..},
    Entry { "gt", core::Op.greater, Shape.compare , ..},
    Entry { "ge", core::Op.greater_equal, Shape.compare , ..},
    Entry { "select", core::Op.select, Shape.select , ..},
    Entry { "shuffle", core::Op.shuffle, Shape.shuffle , ..},
    Entry { "swizzle", core::Op.swizzle, Shape.swizzle , ..},
    Entry { "broadcast", core::Op.broadcast, Shape.broadcast , ..},
];
let floating_only = [
    Entry { "div", core::Op.div, Shape.binary , ..},
    Entry { "abs", core::Op.abs, Shape.unary , ..},
    Entry { "neg", core::Op.neg, Shape.unary , ..},
    Entry { "ceil", core::Op.ceil, Shape.unary , ..},
    Entry { "floor", core::Op.floor, Shape.unary , ..},
    Entry { "trunc", core::Op.trunc, Shape.unary , ..},
    Entry { "sqrt", core::Op.sqrt, Shape.unary , ..},
    Entry { "to_u32", core::Op.convert_f32_u32, Shape.convert , ..},
    Entry { "bits", core::Op.bits, Shape.convert , ..},
    Entry { "relaxed_bits", core::Op.v128_bitcast, Shape.convert , ..},
    Entry { "relaxed_madd", core::Op.relaxed_madd, Shape.madd , ..},
    Entry { "relaxed_nmadd", core::Op.relaxed_nmadd, Shape.madd , ..},
    Entry { "to_u32_signed", core::Op.convert_f32_i32, Shape.convert , ..},
];
let integer_only = [
    Entry { "bit_and", core::Op.bit_and, Shape.binary , ..},
    Entry { "bit_or", core::Op.bit_or, Shape.binary , ..},
    Entry { "bit_xor", core::Op.bit_xor, Shape.binary , ..},
    Entry { "andnot", core::Op.bit_andnot, Shape.binary , ..},
    Entry { "not", core::Op.bit_not, Shape.unary , ..},
    Entry { "to_f32", core::Op.convert_u32_f32, Shape.convert , ..},
    Entry { "from_bits", core::Op.from_bits, Shape.convert , ..},
    Entry { "as_u32x4", core::Op.v128_bitcast, Shape.bitcast_to_u32x4 , ..},
    Entry { "shl", core::Op.shift_left, Shape.shift , ..},
    Entry { "shr", core::Op.shift_right, Shape.shift , ..},
    Entry { "sar", core::Op.shift_right_signed, Shape.shift , ..},
    Entry { "any_true", core::Op.any_true, Shape.reduce , ..},
    Entry { "all_true", core::Op.all_true, Shape.reduce , ..},
    Entry { "bitmask", core::Op.i32x4_bitmask, Shape.bitmask , ..},
    Entry { "to_f32_signed", core::Op.convert_i32_f32, Shape.convert , ..},
    Entry { "as_u64x2", core::Op.v128_bitcast, Shape.bitcast_to_u64x2 , ..},
    Entry { "extend_low_u64", core::Op.i64x2_extend_low_u, Shape.bitcast_to_u64x2 , ..},
    Entry { "extend_high_u64", core::Op.i64x2_extend_high_u, Shape.bitcast_to_u64x2 , ..},
    Entry { "extmul_low_u64", core::Op.i64x2_extmul_low_u, Shape.binary_to_u64x2 , ..},
    Entry { "extmul_high_u64", core::Op.i64x2_extmul_high_u, Shape.binary_to_u64x2 , ..},
];
let f64x2_ops = [
    Entry { "add", core::Op.add, Shape.binary , ..},
    Entry { "sub", core::Op.sub, Shape.binary , ..},
    Entry { "mul", core::Op.mul, Shape.binary , ..},
    Entry { "div", core::Op.div, Shape.binary , ..},
    Entry { "min", core::Op.min, Shape.binary , ..},
    Entry { "max", core::Op.max, Shape.binary , ..},
    Entry { "abs", core::Op.abs, Shape.unary , ..},
    Entry { "neg", core::Op.neg, Shape.unary , ..},
    Entry { "ceil", core::Op.ceil, Shape.unary , ..},
    Entry { "floor", core::Op.floor, Shape.unary , ..},
    Entry { "trunc", core::Op.trunc, Shape.unary , ..},
    Entry { "sqrt", core::Op.sqrt, Shape.unary , ..},
    Entry { "eq", core::Op.equal, Shape.compare , ..},
    Entry { "ne", core::Op.not_equal, Shape.compare , ..},
    Entry { "lt", core::Op.less, Shape.compare , ..},
    Entry { "le", core::Op.less_equal, Shape.compare , ..},
    Entry { "gt", core::Op.greater, Shape.compare , ..},
    Entry { "ge", core::Op.greater_equal, Shape.compare , ..},
    Entry { "select", core::Op.select, Shape.select , ..},
    Entry { "shuffle", core::Op.shuffle, Shape.shuffle , ..},
    Entry { "bits", core::Op.bits, Shape.convert , ..},
    Entry { "relaxed_bits", core::Op.v128_bitcast, Shape.convert , ..},
    Entry { "relaxed_madd", core::Op.relaxed_madd, Shape.madd , ..},
    Entry { "relaxed_nmadd", core::Op.relaxed_nmadd, Shape.madd , ..},
];
let u64x2_ops = [
    Entry { "add", core::Op.add, Shape.binary , ..},
    Entry { "sub", core::Op.sub, Shape.binary , ..},
    Entry { "mul", core::Op.mul, Shape.binary , ..},
    Entry { "neg", core::Op.neg, Shape.unary , ..},
    Entry { "abs", core::Op.abs, Shape.unary , ..},
    Entry { "eq", core::Op.equal, Shape.compare , ..},
    Entry { "ne", core::Op.not_equal, Shape.compare , ..},
    Entry { "lt_s", core::Op.less, Shape.compare , ..},
    Entry { "le_s", core::Op.less_equal, Shape.compare , ..},
    Entry { "gt_s", core::Op.greater, Shape.compare , ..},
    Entry { "ge_s", core::Op.greater_equal, Shape.compare , ..},
    Entry { "shl", core::Op.shift_left, Shape.shift , ..},
    Entry { "shr_u", core::Op.shift_right, Shape.shift , ..},
    Entry { "shr_s", core::Op.shift_right_signed, Shape.shift , ..},
    Entry { "bit_and", core::Op.bit_and, Shape.binary , ..},
    Entry { "bit_or", core::Op.bit_or, Shape.binary , ..},
    Entry { "bit_xor", core::Op.bit_xor, Shape.binary , ..},
    Entry { "andnot", core::Op.bit_andnot, Shape.binary , ..},
    Entry { "not", core::Op.bit_not, Shape.unary , ..},
    Entry { "select", core::Op.select, Shape.select , ..},
    Entry { "shuffle", core::Op.shuffle, Shape.shuffle , ..},
    Entry { "any_true", core::Op.any_true, Shape.reduce , ..},
    Entry { "all_true", core::Op.all_true, Shape.reduce , ..},
    Entry { "bitmask", core::Op.i64x2_bitmask, Shape.bitmask , ..},
    Entry { "from_bits", core::Op.from_bits, Shape.convert , ..},
    Entry { "as_u32x4", core::Op.v128_bitcast, Shape.bitcast_to_u32x4 , ..},
];
let u8x16_ops = [
    Entry { "splat", core::Op.i8x16_splat, Shape.splat_u8 , ..},
    Entry { "add", core::Op.i8x16_add, Shape.binary , ..},
    Entry { "sub", core::Op.i8x16_sub, Shape.binary , ..},
    Entry { "min", core::Op.i8x16_min_u, Shape.binary , ..},
    Entry { "max", core::Op.i8x16_max_u, Shape.binary , ..},
    Entry { "eq", core::Op.i8x16_eq, Shape.binary , ..},
    Entry { "ne", core::Op.i8x16_ne, Shape.binary , ..},
    Entry { "lt", core::Op.i8x16_lt_u, Shape.binary , ..},
    Entry { "gt", core::Op.i8x16_gt_u, Shape.binary , ..},
    Entry { "le", core::Op.i8x16_le_u, Shape.binary , ..},
    Entry { "ge", core::Op.i8x16_ge_u, Shape.binary , ..},
    Entry { "lt_s", core::Op.i8x16_lt_s, Shape.binary , ..},
    Entry { "gt_s", core::Op.i8x16_gt_s, Shape.binary , ..},
    Entry { "le_s", core::Op.i8x16_le_s, Shape.binary , ..},
    Entry { "ge_s", core::Op.i8x16_ge_s, Shape.binary , ..},
    Entry { "swizzle", core::Op.i8x16_swizzle, Shape.binary , ..},
    Entry { "shuffle", core::Op.i8x16_shuffle, Shape.shuffle_u8 , ..},
    Entry { "popcnt", core::Op.i8x16_popcnt, Shape.unary , ..},
    Entry { "avgr", core::Op.i8x16_avgr_u, Shape.binary , ..},
    Entry { "bitmask", core::Op.i8x16_bitmask, Shape.bitmask , ..},
    Entry { "narrow", core::Op.i8x16_narrow_u, Shape.binary , ..},
    Entry { "shl", core::Op.i8x16_shl, Shape.shift , ..},
    Entry { "shr_u", core::Op.i8x16_shr_u, Shape.shift , ..},
    Entry { "shr_s", core::Op.i8x16_shr_s, Shape.shift , ..},
    Entry { "all_true", core::Op.i8x16_all_true, Shape.reduce , ..},
    Entry { "extract_lane", core::Op.i8x16_extract_lane_u, Shape.extract_u8 , ..},
];
let i16x8_ops = [
    Entry { "splat", core::Op.i16x8_splat, Shape.splat_u32 , ..},
    Entry { "extend_low_u", core::Op.i16x8_extend_low_u, Shape.unary , ..},
    Entry { "extend_high_u", core::Op.i16x8_extend_high_u, Shape.unary , ..},
    Entry { "extadd_pairwise_u", core::Op.i16x8_extadd_pairwise_u, Shape.unary , ..},
    Entry { "extadd_pairwise_u32", core::Op.i32x4_extadd_pairwise_i16x8_u, Shape.bitcast_to_u32x4 , ..},
    Entry { "dot_i32x4", core::Op.i32x4_dot_i16x8_s, Shape.binary_to_u32x4 , ..},
    Entry { "add", core::Op.i16x8_add, Shape.binary , ..},
    Entry { "sub", core::Op.i16x8_sub, Shape.binary , ..},
    Entry { "mul", core::Op.i16x8_mul, Shape.binary , ..},
    Entry { "shl", core::Op.i16x8_shl, Shape.shift , ..},
    Entry { "shr_u", core::Op.i16x8_shr_u, Shape.shift , ..},
    Entry { "shr_s", core::Op.i16x8_shr_s, Shape.shift , ..},
    Entry { "min", core::Op.i16x8_min_u, Shape.binary , ..},
    Entry { "max", core::Op.i16x8_max_u, Shape.binary , ..},
    Entry { "eq", core::Op.i16x8_eq, Shape.binary , ..},
    Entry { "ne", core::Op.i16x8_ne, Shape.binary , ..},
    Entry { "lt", core::Op.i16x8_lt_u, Shape.binary , ..},
    Entry { "gt", core::Op.i16x8_gt_u, Shape.binary , ..},
    Entry { "le", core::Op.i16x8_le_u, Shape.binary , ..},
    Entry { "ge", core::Op.i16x8_ge_u, Shape.binary , ..},
    Entry { "bitmask", core::Op.i16x8_bitmask, Shape.bitmask , ..},
    Entry { "all_true", core::Op.i16x8_all_true, Shape.reduce , ..},
    Entry { "extract_lane", core::Op.i16x8_extract_lane_u, Shape.extract_u16 , ..},
];
fn arity(shape: Shape) -> u8 {
    if shape == Shape.unary || shape == Shape.convert || shape == Shape.reduce || shape == Shape.splat_u8 || shape == Shape.splat_u32 || shape == Shape.bitmask || shape == Shape.bitcast_to_u32x4 || shape == Shape.bitcast_to_u64x2 { return 1; }
    return 2;
}
fn equalBytes(left: const u8[:], right: const u8[:]) -> bool {
    if left.len != right.len { return false; } for byte, index in left { if byte != right[index] { return false; } } return true;
}
fn startsWith(value: const u8[:], prefix: const u8[:]) -> bool {
    if value.len < prefix.len { return false; } return equalBytes(value[..prefix.len], prefix);
}
fn lookup(name: const u8[:]) -> opt::Option<Intrinsic> {
    if startsWith(name, "@simd.f64x2.") {
        let member = name[12..];
        for entry in f64x2_ops { if equalBytes(member, entry.name) { return opt::some(Intrinsic { op: entry.op, arity: arity(entry.shape), floating: true, wide: true, shape: entry.shape , ..}); } }
        return opt::none<Intrinsic>();
    }
    if startsWith(name, "@simd.u64x2.") {
        let member = name[12..];
        for entry in u64x2_ops { if equalBytes(member, entry.name) { return opt::some(Intrinsic { op: entry.op, arity: arity(entry.shape), floating: false, wide: true, shape: entry.shape , ..}); } }
        return opt::none<Intrinsic>();
    }
    if startsWith(name, "@simd.u8x16.") {
        let member = name[12..];
        for entry in u8x16_ops { if equalBytes(member, entry.name) { return opt::some(Intrinsic { op: entry.op, arity: arity(entry.shape), floating: false, wide: true, shape: entry.shape , ..}); } }
        return opt::none<Intrinsic>();
    }
    if startsWith(name, "@simd.i16x8.") {
        let member = name[12..];
        for entry in i16x8_ops { if equalBytes(member, entry.name) { return opt::some(Intrinsic { op: entry.op, arity: arity(entry.shape), floating: false, wide: true, shape: entry.shape , ..}); } }
        return opt::none<Intrinsic>();
    }
    let floating = startsWith(name, "@simd.f32x4.");
    if !floating && !startsWith(name, "@simd.u32x4.") { return opt::none<Intrinsic>(); }
    let member = name[12..];
    for entry in shared { if equalBytes(member, entry.name) { return opt::some(Intrinsic { op: entry.op, arity: arity(entry.shape), floating: floating, wide: false, shape: entry.shape , ..}); } }
    if floating {
        for entry in floating_only { if equalBytes(member, entry.name) { return opt::some(Intrinsic { op: entry.op, arity: arity(entry.shape), floating: floating, wide: false, shape: entry.shape , ..}); } }
    } else {
        for entry in integer_only { if equalBytes(member, entry.name) { return opt::some(Intrinsic { op: entry.op, arity: arity(entry.shape), floating: floating, wide: false, shape: entry.shape , ..}); } }
    }
    return opt::none<Intrinsic>();
}
fn operation(op: core::Op, lane: Lane) -> opt::Option<Intrinsic> {
    let floating = lane == Lane.floating;
    for entry in shared { if entry.op == op { return opt::some(Intrinsic { op: op, arity: arity(entry.shape), floating: floating, shape: entry.shape , ..}); } }
    if floating {
        for entry in floating_only { if entry.op == op { return opt::some(Intrinsic { op: op, arity: arity(entry.shape), floating: floating, shape: entry.shape , ..}); } }
    } else {
        for entry in integer_only { if entry.op == op { return opt::some(Intrinsic { op: op, arity: arity(entry.shape), floating: floating, shape: entry.shape , ..}); } }
    }
    return opt::none<Intrinsic>();
}
fn pairs(op: core::Op) -> bool { op == core::Op.select || op == core::Op.relaxed_madd || op == core::Op.relaxed_nmadd || op == core::Op.shuffle }
