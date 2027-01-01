// Squid Three in lanes. One group takes `steps` consecutive steps of a counted
// loop at once. Every word of the step's graph keeps its own width, so that a
// word of W bytes needs steps * W / 16 vectors, which are its parts. Words of
// different widths meet by extending or narrowing them.
namespace squid_direct_function;
namespace err = squid_error;
namespace three = squid_three;
namespace core = squid_check_core;
namespace emit = squid_direct_emit;
namespace ops = squid_check_storage_ops;
namespace reloc = squid_direct_relocations;
namespace rt = squid_direct_runtime;
namespace wasmty = squid_direct_types;
namespace wasm = squid_direct_writer;
import .function;
import .function_three;
import .runtime;
import .three;

let LANE_i8_bitmask: u32 = 100;
let LANE_narrow_s: u32 = 101;
let LANE_narrow_u: u32 = 102;
let LANE_extend_low_s: u32 = 135;
let LANE_extend_low_u: u32 = 137;
let LANE_f32_demote: u32 = 94;
let LANE_f64_promote: u32 = 95;
let LANE_i32_extadd_i16_s: u32 = 126;
let LANE_i16_extadd_i8_s: u32 = 124;
let LANE_f64_convert_s: u32 = 254;
let LANE_f64_convert_u: u32 = 255;
let LANE_i32_trunc_f64_s: u32 = 252;
let LANE_extmul_low_u: u32 = 158;
let lane_words: i64 = 400;

// A carry that the body reads. Its value before each step is a prefix sum,
// with `run` holding what the steps before the next part have added up to.
struct LaneTerm { test: u32, value: u32, negative: bool, count: u32 = 0 }
struct LaneScan { word: u32, delta: u32, op: core::Op, width: u32, run: u32 = 0 }
root struct Lanes {
    steps: u32 = 0,
    // Parts computed for an earlier group are stale.
    group: u32 = 1,
    // The same on every step of the loop.
    fixed: bool[>..] = [],
    // Advances by `slope` on each step, modulo the word's width.
    line: bool[>..] = [],
    slope: u64[>..] = [],
    slots: i32[>..] = [],
    // A Boolean is a mask as wide as the operands of its comparison.
    masks: u8[>..] = [],
    uses: u32[>..] = [],
    checked: u8[>..] = [],
    canon: bool[>..] = [],
    held: u32[>..] = [],
    kept: u32[>..] = [],
    stamp: u32[>..] = [],
    loads: u32[>..] = [],
    scan: i32[>..] = [],
    scans: LaneScan[>..] = [],
    nan32: u32 = three::missing,
    nan64: u32 = three::missing
}
fn laneBytes(t: Ty) -> u32 {
    if t == wasmty::f32_ { return 4; }
    if t == wasmty::f64_ { return 8; }
    if t == wasmty::boolean { return 1; }
    return three::width(t) / 8;
}
fn laneLog(width: u32) -> u32 {
    return if width == 8 { 3 } else if width == 4 { 2 } else if width == 2 { 1 } else { 0 };
}
fn laneIsCompare(op: core::Op) -> bool {
    match op {
        equal, not_equal, less, less_equal, greater, greater_equal => { return true; },
        _ => { return false; },
    }
}
fn laneZero(n: const three::Net&, id: u32) -> bool {
    return n.words[id].form == three::Form.literal && n.words[id].a == 0 && n.words[id].b == 0;
}
// 1 for the smaller of both arms, 2 for the larger, 0 for any other choice.
fn laneExtreme(n: const three::Net&, id: u32) -> u32 {
    let w .= n.words[id];
    if w.form != three::Form.choose || three::isFloat(w.ty) || w.ty == wasmty::boolean || laneBytes(w.ty) > 4 { return 0; }
    let test .= n.words[w.a];
    if test.form != three::Form.operation || n.words[test.a].ty != w.ty { return 0; }
    var less = test.op == core::Op.less || test.op == core::Op.less_equal;
    if !less && test.op != core::Op.greater && test.op != core::Op.greater_equal { return 0; }
    if test.a == w.c && test.b == w.b { less = !less; }
    else if test.a != w.b || test.b != w.c { return 0; }
    return if less { 1 } else { 2 };
}
// Whether the unsigned value of a word always fits in so many bits.
recursive fn laneFits(n: const three::Net&, id: u32, bits: u32, depth: u32 = 0) -> bool {
    let w .= n.words[id];
    if depth > 8 || three::width(w.ty) == 0 { return false; }
    if three::width(w.ty) <= bits && !three::isSigned(w.ty) { return true; }
    if w.form == three::Form.literal { return three::literalU64(n, id) <= three::widthMask(bits); }
    if w.form == three::Form.choose { return laneFits(n, w.b, bits, depth + 1) && laneFits(n, w.c, bits, depth + 1); }
    if w.form != three::Form.operation { return false; }
    match w.op {
        bit_and => { return laneFits(n, w.a, bits, depth + 1) || laneFits(n, w.b, bits, depth + 1); },
        bit_or, bit_xor => { return laneFits(n, w.a, bits, depth + 1) && laneFits(n, w.b, bits, depth + 1); },
        numeric_convert => {
            return !three::isFloat(n.words[w.a].ty) && !three::isSigned(n.words[w.a].ty) && laneFits(n, w.a, bits, depth + 1);
        },
        popcnt => { return bits >= 7; },
        shift_right => {
            return !three::isSigned(w.ty) && three::isLiteral(n, w.b) &&
                laneFits(n, w.a, bits + (n.words[w.b].a & (three::width(w.ty) - 1)), depth + 1);
        },
        _ => { return false; },
    }
}

fn laneNeed(L: Lanes&, id: u32, width: u32) {
    // Extending splits a part into halves. Keep it for the second one.
    if L.masks[id] != 0 && L.masks[id] < width { L.uses[id] += 1; }
}
recursive fn laneCheck(L: Lanes&, n: const three::Net&, id: u32, depth: u32 = 0) -> bool {
    if depth > 48 || id == 0 { return false; }
    if L.checked[id] != 0 {
        if L.checked[id] == 1 { L.uses[id] += 1; return true; }
        return false;
    }
    let w .= n.words[id];
    L.checked[id] = 2;
    if laneBytes(w.ty) == 0 { return false; }
    let boolean = w.ty == wasmty::boolean;
    var ok = L.fixed[id];
    if !ok && L.slots[id] >= 0 {
        ok = true;
        if boolean { L.masks[id] = 1; }
    }
    if !ok && L.line[id] { ok = true; }
    // Every sum the value depends on must come first, so that a cycle fails.
    if !ok && L.scan[id] >= 0 { ok = laneCheck(L, n, L.scans[L.scan[id]].delta, depth + 1); }
    if !ok && w.form == three::Form.choose {
        ok = laneCheck(L, n, w.a, depth + 1) && (laneZero(n, w.b) || laneCheck(L, n, w.b, depth + 1)) &&
            (laneZero(n, w.c) || laneCheck(L, n, w.c, depth + 1));
        if ok && boolean {
            L.masks[id] = laneNarrowest(L, w.a, w.b, w.c);
            laneNeed(L, w.a, L.masks[id]);
        } else if ok { laneNeed(L, w.a, laneBytes(w.ty)); }
    }
    if !ok && w.form == three::Form.operation { ok = laneCheckOperation(L, n, id, depth); }
    if !ok { return false; }
    L.checked[id] = 1;
    L.uses[id] += 1;
    return true;
}
fn laneNarrowest(L: const Lanes&, a: u32, b: u32, c: u32) -> u8 {
    var least: u8 = 0;
    for id in [a, b, c] {
        if id != 0 && L.masks[id] != 0 && (least == 0 || L.masks[id] < least) { least = L.masks[id]; }
    }
    return if least == 0 { 1 } else { least };
}
recursive fn laneCheckOperation(L: Lanes&, n: const three::Net&, id: u32, depth: u32) -> bool {
    let w .= n.words[id];
    let from = n.words[w.a].ty;
    let size = laneBytes(from);
    let float = three::isFloat(from);
    let shifts = w.op == core::Op.shift_left || w.op == core::Op.shift_right || w.op == core::Op.shift_right_signed;
    let rotates = w.op == core::Op.rotl || w.op == core::Op.rotr;
    if !laneCheck(L, n, w.a, depth + 1) { return false; }
    if w.b != 0 && !shifts && !rotates && !threeConstDivision(n, id) && !laneCheck(L, n, w.b, depth + 1) { return false; }
    if from == wasmty::boolean {
        match w.op {
            and_, or_, equal, not_equal => { L.masks[id] = laneNarrowest(L, w.a, w.b, 0); return true; },
            not_ => { L.masks[id] = laneNarrowest(L, w.a, 0, 0); return true; },
            _ => { return false; },
        }
    }
    if laneIsCompare(w.op) { L.masks[id] = size as u8; return true; }
    if shifts { return !float && L.fixed[w.b]; }
    if rotates {
        L.uses[w.a] += 1;
        return size >= 4 && three::isLiteral(n, w.b);
    }
    match w.op {
        add, sub, neg => { return true; },
        mul => {
            if size == 1 { L.uses[w.a] += 1; L.uses[w.b] += 1; }
            return true;
        },
        div => { return float || threeConstDivision(n, id); },
        rem => { return threeConstDivision(n, id); },
        min, max, abs, sqrt, floor, ceil, trunc => { return float; },
        bit_and, bit_or, bit_xor, bit_not, bit_andnot => { return !float; },
        popcnt => { return size == 1 || size == 4; },
        convert_u32_f32, convert_i32_f32, convert_f32_u32, convert_f32_i32 => { return true; },
        numeric_convert => {
            let to = laneBytes(w.ty);
            if three::isFloat(w.ty) {
                if !float && size > 4 { return false; }
                if size < to { L.uses[w.a] += 1; }
                return true;
            }
            if float { return to == 4; }
            if size < to { L.uses[w.a] += 1; }
            return true;
        },
        _ => { return false; },
    }
}

fn laneShuffle(g: Generator&, width: u32, high: bool) {
    // Move the lanes of that many bytes after the first ones to the front.
    simdOp(g, SIMD_i8x16_shuffle);
    for k in 0..16 { op(g, (((k as u32) + (if high { width } else { 0 })) & 15) as u8); }
}
fn laneConst(g: Generator&, width: u32, value: u64) {
    var lo = (value & 0xffffffff) as u32;
    var hi = (value >> 32) as u32;
    if width < 8 {
        if width == 1 { lo = (lo & 255) * 0x01010101; }
        if width == 2 { lo = (lo & 65535) * 0x00010001; }
        hi = lo;
    }
    v128ConstWords(g, lo, hi, lo, hi);
}
fn laneSplat(g: Generator&, t: Ty) {
    if t == wasmty::f32_ { simdOp(g, SIMD_f32x4_splat); }
    else if t == wasmty::f64_ { simdOp(g, SIMD_f64x2_splat); }
    else {
        let width = laneBytes(t);
        simdOp(g, if width == 1 { SIMD_i8x16_splat } else if width == 2 { SIMD_i16x8_splat } else if width == 4 { SIMD_i32x4_splat } else { SIMD_i64x2_splat });
    }
}
fn laneKeep(g: Generator&, f: const Fn&, L: Lanes&, at: i64) {
    if L.kept[at] == 0 { L.kept[at] = local(g, f, VT_v128); }
    L.stamp[at] = L.group;
    ltee(g, L.kept[at]);
}
// Leave part `part` of a word on the stack, in lanes of `width` bytes.
recursive fn lanePart(g: Generator&, f: const Fn&, L: Lanes&, n: const three::Net&, id: u32, width: u32, part: u32) {
    let w .= n.words[id];
    let boolean = w.ty == wasmty::boolean;
    let native: u32 = if boolean { L.masks[id] as u32 } else { laneBytes(w.ty) };
    if L.held[id] != three::missing && (L.fixed[id] && (boolean || native == width) || L.line[id] && native == width) {
        lget(g, L.held[id]);
        if L.line[id] && part != 0 {
            laneConst(g, width, L.slope[id] * ((part * (16 / width)) as u64));
            simdOp(g, SIMD_i8x16_add + 32 * laneLog(width));
        }
        return;
    }
    if L.slots[id] >= 0 && native == width { lget(g, L.loads[(L.slots[id] as i64) * 16 + part]); return; }
    let at = (id as i64) * 64 + (laneLog(width) * 16 + part);
    if L.stamp[at] == L.group { lget(g, L.kept[at]); return; }
    if L.scan[id] >= 0 && native == width {
        laneScanGroup(g, f, L, n, L.scans[L.scan[id]]);
        lget(g, L.kept[at]);
        return;
    }
    if width > native {
        // Both halves read the part below.
        let half = width / 2;
        lanePart(g, f, L, n, id, half, part / 2);
        if half != native { laneKeepNew(g, f, L, n, id, half, part / 2); }
        let signed = boolean || three::isSigned(w.ty);
        simdOp(g, (if signed { LANE_extend_low_s } else { LANE_extend_low_u }) + 32 * laneLog(half) + (part & 1));
    } else if width < native {
        laneShrink(g, f, L, n, id, width, part, if boolean || laneFits(n, id, width * 8) { 0 } else { width });
    } else { laneWord(g, f, L, n, id, part); }
    if L.uses[id] > 1 { laneKeep(g, f, L, at); }
}
fn laneScanOp(g: Generator&, scan: LaneScan) {
    simdOp(g, if scan.op == core::Op.add { SIMD_i8x16_add + 32 * laneLog(scan.width) } else if scan.op == core::Op.bit_xor { SIMD_v128_xor } else { SIMD_v128_or });
}
// Compute the value of a carry before each step of a group.
recursive fn laneScanGroup(g: Generator&, f: const Fn&, L: Lanes&, n: const three::Net&, scan: LaneScan) {
    let sum = local(g, f, VT_v128);
    for part in 0..(L.steps * scan.width / 16) {
        lanePart(g, f, L, n, scan.delta, scan.width, part);
        lset(g, sum);
        var span = scan.width;
        while span < 16 {
            lget(g, sum); laneShiftUp(g, sum, span); laneScanOp(g, scan); lset(g, sum);
            span *= 2;
        }
        lget(g, scan.run); laneShiftUp(g, sum, scan.width); laneScanOp(g, scan);
        laneKeep(g, f, L, (scan.word as i64) * 64 + (laneLog(scan.width) * 16 + part));
        op(g, OP_drop);
        lget(g, scan.run);
        lget(g, sum); lget(g, sum);
        simdOp(g, SIMD_i8x16_shuffle);
        for k in 0..16 { op(g, (16 - scan.width + (k as u32) % scan.width) as u8); }
        laneScanOp(g, scan);
        lset(g, scan.run);
    }
}
// Move every lane up by so many bytes, with zeros below.
fn laneShiftUp(g: Generator&, vector: u32, bytes: u32) {
    v128Const4(g, 0);
    lget(g, vector);
    simdOp(g, SIMD_i8x16_shuffle);
    for k in 0..16 { op(g, (if (k as u32) < bytes { k as u32 } else { 16 + (k as u32) - bytes }) as u8); }
}
fn laneKeepNew(g: Generator&, f: const Fn&, L: Lanes&, n: const three::Net&, id: u32, width: u32, part: u32) {
    let at = (id as i64) * 64 + (laneLog(width) * 16 + part);
    if L.held[id] == three::missing && L.stamp[at] != L.group { laneKeep(g, f, L, at); }
}
// Narrow a word with the unsigned saturating instructions. They keep a value
// that fits, so clear the bits above the target first, unless none can be set.
recursive fn laneShrink(g: Generator&, f: const Fn&, L: Lanes&, n: const three::Net&, id: u32, width: u32, part: u32, target: u32) {
    let boolean = n.words[id].ty == wasmty::boolean;
    let native: u32 = if boolean { L.masks[id] as u32 } else { laneBytes(n.words[id].ty) };
    if width == native { lanePart(g, f, L, n, id, width, part); }
    else if width == 4 {
        laneShrink(g, f, L, n, id, 8, part * 2, 0);
        laneShrink(g, f, L, n, id, 8, part * 2 + 1, 0);
        emitI32x4Shuffle(g, 0, 2, 4, 6);
    } else {
        laneShrink(g, f, L, n, id, width * 2, part * 2, target);
        laneShrink(g, f, L, n, id, width * 2, part * 2 + 1, target);
        simdOp(g, (if boolean { LANE_narrow_s } else { LANE_narrow_u }) + 32 * laneLog(width));
        return;
    }
    if target != 0 && target < 4 && width <= 4 {
        laneConst(g, width, three::widthMask(target * 8));
        simdOp(g, SIMD_v128_and);
    }
}
fn laneCanon32(g: Generator&, f: const Fn&, L: const Lanes&, wanted: bool) {
    if wanted { canonicalizeF32x4(g, f, L.nan32); }
}
fn laneCanon64(g: Generator&, f: const Fn&, L: const Lanes&, wanted: bool) {
    if wanted { threeCanonicalizeF64x2(g, f, L.nan64); }
}
fn laneFloatOp(op: core::Op, wide: bool) -> u32 {
    var code: u32 = 0;
    match op {
        abs => { code = SIMD_f32x4_abs; },
        neg => { code = SIMD_f32x4_neg; },
        sqrt => { code = SIMD_f32x4_sqrt; },
        add => { code = SIMD_f32x4_add; },
        sub => { code = SIMD_f32x4_sub; },
        mul => { code = SIMD_f32x4_mul; },
        div => { code = SIMD_f32x4_div; },
        min => { code = THREE_SIMD_f32x4_min; },
        max => { code = THREE_SIMD_f32x4_max; },
        floor => { return if wide { SIMD_f64x2_floor } else { SIMD_f32x4_floor }; },
        ceil => { return if wide { SIMD_f64x2_ceil } else { SIMD_f32x4_ceil }; },
        trunc => { return if wide { SIMD_f64x2_trunc } else { SIMD_f32x4_trunc }; },
        _ => { assert(false); },
    }
    return if wide { code + (SIMD_f64x2_abs - SIMD_f32x4_abs) } else { code };
}
fn laneCompareOp(op: core::Op, t: Ty) -> u32 {
    if three::isFloat(t) {
        let first = if t == wasmty::f64_ { SIMD_f64x2_eq } else { SIMD_f32x4_eq };
        match op {
            equal => { return first; },
            not_equal => { return first + 1; },
            less => { return first + 2; },
            greater => { return first + 3; },
            less_equal => { return first + 4; },
            _ => { return first + 5; },
        }
    }
    let width = laneBytes(t);
    if width == 8 {
        match op {
            equal => { return SIMD_i64x2_eq; },
            not_equal => { return SIMD_i64x2_ne; },
            less => { return SIMD_i64x2_lt_s; },
            greater => { return SIMD_i64x2_gt_s; },
            less_equal => { return SIMD_i64x2_le_s; },
            _ => { return SIMD_i64x2_ge_s; },
        }
    }
    let first = SIMD_i8x16_eq + 10 * laneLog(width);
    let unsigned: u32 = if three::isSigned(t) { 0 } else { 1 };
    match op {
        equal => { return first; },
        not_equal => { return first + 1; },
        less => { return first + 2 + unsigned; },
        greater => { return first + 4 + unsigned; },
        less_equal => { return first + 6 + unsigned; },
        _ => { return first + 8 + unsigned; },
    }
}
recursive fn laneWord(g: Generator&, f: const Fn&, L: Lanes&, n: const three::Net&, id: u32, part: u32) {
    let w .= n.words[id];
    let boolean = w.ty == wasmty::boolean;
    let width: u32 = if boolean { L.masks[id] as u32 } else { laneBytes(w.ty) };
    if L.fixed[id] {
        // Only reached while the words that stay the same are being held.
        if boolean { i32Const(g, 0); threeWord(g, f, n, id, 0, true); i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_sub); simdOp(g, SIMD_i8x16_splat); }
        else { threeWord(g, f, n, id, 0, false); laneSplat(g, w.ty); }
        return;
    }
    if w.form == three::Form.choose {
        let extreme = laneExtreme(n, id);
        if extreme != 0 && !laneZero(n, w.b) && !laneZero(n, w.c) {
            lanePart(g, f, L, n, w.b, width, part);
            lanePart(g, f, L, n, w.c, width, part);
            let first = if extreme == 1 { THREE_SIMD_i8x16_min_s } else { THREE_SIMD_i8x16_max_s };
            simdOp(g, first + 32 * laneLog(width) + (if three::isSigned(w.ty) { 0 } else { 1 }));
            return;
        }
        if laneZero(n, w.c) {
            lanePart(g, f, L, n, w.b, width, part);
            lanePart(g, f, L, n, w.a, width, part);
            simdOp(g, SIMD_v128_and);
            return;
        }
        if laneZero(n, w.b) {
            lanePart(g, f, L, n, w.c, width, part);
            lanePart(g, f, L, n, w.a, width, part);
            simdOp(g, SIMD_v128_andnot);
            return;
        }
        lanePart(g, f, L, n, w.b, width, part);
        lanePart(g, f, L, n, w.c, width, part);
        lanePart(g, f, L, n, w.a, width, part);
        simdOp(g, SIMD_v128_bitselect);
        return;
    }
    assert(w.form == three::Form.operation);
    let from = n.words[w.a].ty;
    if from == wasmty::boolean {
        lanePart(g, f, L, n, w.a, width, part);
        if w.b != 0 { lanePart(g, f, L, n, w.b, width, part); }
        match w.op {
            and_ => { simdOp(g, SIMD_v128_and); },
            or_ => { simdOp(g, SIMD_v128_or); },
            not_ => { simdOp(g, SIMD_v128_not); },
            equal => { simdOp(g, SIMD_v128_xor); simdOp(g, SIMD_v128_not); },
            not_equal => { simdOp(g, SIMD_v128_xor); },
            _ => { assert(false); },
        }
        return;
    }
    let size = laneBytes(from);
    let bank = 32 * laneLog(size);
    let float = three::isFloat(from);
    if laneIsCompare(w.op) {
        // There is no unsigned order of 64-bit lanes. Flip the sign bits.
        let flip = size == 8 && !float && !three::isSigned(from) && w.op != core::Op.equal && w.op != core::Op.not_equal;
        for side in [w.a, w.b] {
            lanePart(g, f, L, n, side, size, part);
            if flip { laneConst(g, 8, (1 as u64) << 63); simdOp(g, SIMD_v128_xor); }
        }
        simdOp(g, laneCompareOp(w.op, from));
        return;
    }
    match w.op {
        numeric_convert, convert_u32_f32, convert_i32_f32, convert_f32_u32, convert_f32_i32 => {
            laneConvert(g, f, L, n, id, part);
            return;
        },
        shift_left, shift_right, shift_right_signed => {
            lanePart(g, f, L, n, w.a, size, part);
            threeWord(g, f, n, w.b, 0, false);
            if three::isWide(n.words[w.b].ty) { op(g, OP_i32_wrap_i64); }
            let arithmetic = w.op == core::Op.shift_right_signed || three::isSigned(from);
            simdOp(g, bank + (if w.op == core::Op.shift_left { SIMD_i8x16_shl } else if arithmetic { SIMD_i8x16_shr_s } else { SIMD_i8x16_shr_u }));
            return;
        },
        rotl, rotr => {
            let bits = size * 8;
            var left = n.words[w.b].a & (bits - 1);
            if w.op == core::Op.rotr { left = (bits - left) & (bits - 1); }
            lanePart(g, f, L, n, w.a, size, part); i32Const(g, left); simdOp(g, bank + SIMD_i8x16_shl);
            lanePart(g, f, L, n, w.a, size, part); i32Const(g, (bits - left) & (bits - 1)); simdOp(g, bank + SIMD_i8x16_shr_u);
            simdOp(g, SIMD_v128_or);
            return;
        },
        div, rem => {
            if !float {
                lanePart(g, f, L, n, w.a, size, part);
                emitSimdU32ConstDivRem(g, f, n.words[w.b].a, w.op == core::Op.rem);
                return;
            }
        },
        popcnt => {
            lanePart(g, f, L, n, w.a, size, part);
            simdOp(g, SIMD_i8x16_popcnt);
            if size == 4 { simdOp(g, SIMD_i16x8_extadd_pairwise_i8x16_u); simdOp(g, SIMD_i32x4_extadd_pairwise_i16x8_u); }
            return;
        },
        mul => {
            if size == 1 {
                for half in 0..2 {
                    lanePart(g, f, L, n, w.a, size, part);
                    lanePart(g, f, L, n, w.b, size, part);
                    simdOp(g, LANE_extmul_low_u + (half as u32));
                    laneConst(g, 2, 255);
                    simdOp(g, SIMD_v128_and);
                }
                simdOp(g, LANE_narrow_u);
                return;
            }
        },
        _ => {},
    }
    lanePart(g, f, L, n, w.a, size, part);
    if w.b != 0 { lanePart(g, f, L, n, w.b, size, part); }
    if float {
        simdOp(g, laneFloatOp(w.op, size == 8));
        if w.op != core::Op.neg && w.op != core::Op.abs {
            if size == 8 { laneCanon64(g, f, L, L.canon[id]); } else { laneCanon32(g, f, L, L.canon[id]); }
        }
        return;
    }
    match w.op {
        add => { simdOp(g, bank + SIMD_i8x16_add); },
        sub => { simdOp(g, bank + SIMD_i8x16_sub); },
        // The bank of bytes has no product.
        mul => { simdOp(g, SIMD_i16x8_mul - 32 + bank); },
        neg => { simdOp(g, SIMD_i32x4_neg - 64 + bank); },
        bit_and => { simdOp(g, SIMD_v128_and); },
        bit_or => { simdOp(g, SIMD_v128_or); },
        bit_xor => { simdOp(g, SIMD_v128_xor); },
        bit_not => { simdOp(g, SIMD_v128_not); },
        bit_andnot => { simdOp(g, SIMD_v128_andnot); },
        _ => { assert(false); },
    }
}
// The two lanes of part `part` as the first ones of a vector.
fn laneHalf(g: Generator&, f: const Fn&, L: Lanes&, n: const three::Net&, id: u32, part: u32) {
    lanePart(g, f, L, n, id, 4, part / 2);
    if (part & 1) == 0 { return; }
    lanePart(g, f, L, n, id, 4, part / 2);
    emitI32x4Shuffle(g, 2, 3, 2, 3);
}
fn laneConvert(g: Generator&, f: const Fn&, L: Lanes&, n: const three::Net&, id: u32, part: u32) {
    let w .= n.words[id];
    let from = n.words[w.a].ty;
    let to = w.ty;
    let unsigned: u32 = if three::isSigned(from) { 0 } else { 1 };
    if to == wasmty::f32_ {
        if from == wasmty::f64_ {
            lanePart(g, f, L, n, w.a, 8, part * 2); simdOp(g, LANE_f32_demote);
            lanePart(g, f, L, n, w.a, 8, part * 2 + 1); simdOp(g, LANE_f32_demote);
            emitI64x2Shuffle(g, 0, 2);
            laneCanon32(g, f, L, L.canon[id]);
            return;
        }
        lanePart(g, f, L, n, w.a, 4, part);
        if from != wasmty::f32_ {
            simdOp(g, if laneFits(n, w.a, 31) || unsigned == 0 { SIMD_f32x4_convert_i32x4_s } else { SIMD_f32x4_convert_i32x4_u });
        }
        return;
    }
    if to == wasmty::f64_ {
        if from == wasmty::f64_ { lanePart(g, f, L, n, w.a, 8, part); return; }
        laneHalf(g, f, L, n, w.a, part);
        if from == wasmty::f32_ { simdOp(g, LANE_f64_promote); laneCanon64(g, f, L, L.canon[id]); }
        else { simdOp(g, if laneFits(n, w.a, 31) || unsigned == 0 { LANE_f64_convert_s } else { LANE_f64_convert_u }); }
        return;
    }
    let result: u32 = if three::isSigned(to) { 0 } else { 1 };
    if from == wasmty::f32_ {
        lanePart(g, f, L, n, w.a, 4, part);
        simdOp(g, SIMD_i32x4_trunc_sat_f32x4_s + result);
    } else if from == wasmty::f64_ {
        lanePart(g, f, L, n, w.a, 8, part * 2); simdOp(g, LANE_i32_trunc_f64_s + result);
        lanePart(g, f, L, n, w.a, 8, part * 2 + 1); simdOp(g, LANE_i32_trunc_f64_s + result);
        emitI64x2Shuffle(g, 0, 2);
    } else { lanePart(g, f, L, n, w.a, laneBytes(to), part); }
}

// A carry that only ever combines with one value per step, in any order.
struct LaneSum {
    local: u32, ty: Ty, op: core::Op, delta: u32,
    // The carry as the body sees it, and what a step adds to it in full width.
    word: u32 = 0, whole: u32 = 0,
    // The lanes of the accumulators, which can be narrower than the carry.
    width: u32 = 0, unsigned: bool = true,
    // A sum of an arithmetic sequence has a closed form.
    closed: bool = false,
    // The step consists of these terms, if there are any.
    term: u32 = 0, terms: u32 = 0,
    scanned: bool = false,
    first: u32 = 0, accs: u32 = 0
}
// One scalar of a carry. `set` is a value that every step gives it again.
struct LaneCarry { at: i64, word: u32, local: u32, ty: Ty, slope: u64 = 0, moves: bool = false, set: u32 = 0 }
// The scalars of a product, from left to right.
recursive fn laneLeaves(n: const three::Net&, id: u32, out: u32[>..]&) -> bool {
    if id == 0 { return false; }
    let w .= n.words[id];
    if w.form == three::Form.pair { return laneLeaves(n, w.a, out) && (w.b == 0 || laneLeaves(n, w.b, out)); }
    out.push(id);
    return laneBytes(w.ty) != 0;
}
fn laneLiteral(n: three::Net&, t: Ty, value: u64) -> u32 {
    return three::literal(n, t, (value & 0xffffffff) as u32, (value >> 32) as u32);
}
// What leaves the carry as it is.
fn laneIdentity(n: three::Net&, t: Ty, op: core::Op) -> u32 {
    let bits = if three::isFloat(t) { laneBytes(t) * 8 } else { three::width(t) };
    let ones = three::widthMask(bits);
    let top = (1 as u64) << (bits - 1);
    match op {
        bit_and, and_ => { return laneLiteral(n, t, ones); },
        min => { return laneLiteral(n, t, if three::isSigned(t) { top - 1 } else { ones }); },
        max => { return laneLiteral(n, t, if three::isSigned(t) { top } else { 0 }); },
        // Adding a negative zero keeps every float, also a negative zero.
        _ => { return laneLiteral(n, t, if three::isFloat(t) { top } else { 0 }); },
    }
}
fn laneDepends(n: const three::Net&, carry: u32) -> bool[>..] {
    var on: bool[>..] = [];
    for w, at in n.words[..] {
        on.push(at == carry || ((w.form == three::Form.operation || w.form == three::Form.choose || w.form == three::Form.pair) &&
            (on[w.a] || on[w.b] || on[w.c])));
    }
    return on;
}
// Write the next value of a carry as `carry op value` and return the value.
recursive fn laneDelta(n: three::Net&, id: u32, carry: u32, on: const bool[:], op: core::Op&, depth: u32 = 0) -> u32 {
    if depth > 24 || id >= on.len || !on[id] { return 0; }
    let w = n.words[id];
    if id == carry { return if op == core::Op.none { 0 } else { laneIdentity(n, w.ty, op) }; }
    if w.form == three::Form.choose {
        let extreme = laneExtreme(n, id);
        if extreme != 0 && (w.b == carry) != (w.c == carry) {
            let other = if w.b == carry { w.c } else { w.b };
            let want = if extreme == 1 { core::Op.min } else { core::Op.max };
            if on[other] || (op != core::Op.none && op != want) { return 0; }
            op = want;
            return other;
        }
        if on[w.a] { return 0; }
        // One arm can go on from the value that the other one keeps. Apart
        // from that step the two are the same.
        for at in 0..2 {
            let kept = if at == 0 { w.c } else { w.b };
            let more = if at == 0 { w.b } else { w.c };
            let m = n.words[more];
            if kept == carry || !on[kept] || m.form != three::Form.operation || m.b == 0 || three::isFloat(w.ty) ||
                n.words[m.a].ty != w.ty || (m.a != kept && (m.b != kept || m.op == core::Op.sub)) { continue; }
            let step = if m.a == kept { m.b } else { m.a };
            let want = if m.op == core::Op.sub { core::Op.add } else { m.op };
            if on[step] || (want != core::Op.add && want != core::Op.bit_xor && want != core::Op.bit_or) { continue; }
            let inner = laneDelta(n, kept, carry, on, op, depth + 1);
            if inner == 0 || op != want { return 0; }
            let none = laneLiteral(n, w.ty, 0);
            return three::operation(n, m.op, w.ty, inner, if at == 0 { three::mux(n, w.a, step, none) } else { three::mux(n, w.a, none, step) });
        }
        // Find the operation in the arm that has one.
        let first = if w.b == carry { w.c } else { w.b };
        let second = if w.b == carry { w.b } else { w.c };
        let x = laneDelta(n, first, carry, on, op, depth + 1);
        let y = if x == 0 { 0 } else { laneDelta(n, second, carry, on, op, depth + 1) };
        if y == 0 { return 0; }
        return if w.b == carry { three::mux(n, w.a, y, x) } else { three::mux(n, w.a, x, y) };
    }
    if w.form != three::Form.operation || w.b == 0 || n.words[w.a].ty != w.ty { return 0; }
    if three::isFloat(w.ty) {
        // These are added one at a time, in order. Only the carry itself can come first.
        if on[w.a] == on[w.b] || (w.op != core::Op.add && (w.op != core::Op.sub || w.a != carry)) ||
            (w.a != carry && w.b != carry) { return 0; }
        op = core::Op.add;
        if w.op == core::Op.sub { return three::operation(n, core::Op.neg, w.ty, w.b); }
        return if w.a == carry { w.b } else { w.a };
    }
    var want = w.op;
    match w.op {
        add, bit_xor, bit_or, bit_and, and_, or_ => {},
        sub => { if on[w.b] { return 0; } want = core::Op.add; },
        _ => { return 0; },
    }
    if on[w.a] == on[w.b] || (op != core::Op.none && op != want) { return 0; }
    op = want;
    let inner = laneDelta(n, if on[w.a] { w.a } else { w.b }, carry, on, op, depth + 1);
    if inner == 0 { return 0; }
    return three::operation(n, w.op, w.ty, inner, if on[w.a] { w.b } else { w.a });
}
// Write a value as fixed amounts, each under its own condition.
recursive fn laneTerms(n: three::Net&, id: u32, path: u32, negative: bool, moving: const u32[:], yes: u32, no: u32, terms: LaneTerm[>..]&, depth: u32 = 0) -> bool {
    let w = n.words[id];
    if three::isLiteral(n, id) && three::literalU64(n, id) == 0 { return true; }
    if depth > 12 || terms.len > 4 { return false; }
    if w.form == three::Form.choose {
        // The same as `threeAnd`.
        let first = if path == yes { w.a } else { three::mux(n, path, w.a, no) };
        let second = three::mux(n, w.a, no, path);
        return first != 0 && second != 0 && laneTerms(n, w.b, first, negative, moving, yes, no, terms, depth + 1) &&
            laneTerms(n, w.c, second, negative, moving, yes, no, terms, depth + 1);
    }
    if w.form == three::Form.operation && (w.op == core::Op.add || w.op == core::Op.sub) && w.b != 0 {
        return laneTerms(n, w.a, path, negative, moving, yes, no, terms, depth + 1) &&
            laneTerms(n, w.b, path, negative != (w.op == core::Op.sub), moving, yes, no, terms, depth + 1);
    }
    if !three::isLiteral(n, id) {
        if w.form != three::Form.input || w.a == three::missing { return false; }
        for other in moving { if other == id { return false; } }
    }
    terms.push(LaneTerm { test: path, value: id, negative: negative });
    return true;
}
// The same value in a narrower type, if it always fits there.
recursive fn laneNarrowed(n: three::Net&, id: u32, t: Ty, leaves: u32&, depth: u32 = 0) -> u32 {
    let w = n.words[id];
    let signed = three::isSigned(t);
    if depth > 12 || three::isFloat(w.ty) { return 0; }
    if w.form == three::Form.literal {
        let value = three::literalU64(n, id);
        if value >= ((1 as u64) << (three::width(t) - (if signed { 1 } else { 0 }))) { return 0; }
        return laneLiteral(n, t, value);
    }
    if w.form == three::Form.choose {
        let yes = laneNarrowed(n, w.b, t, leaves, depth + 1);
        let no = if yes == 0 { 0 } else { laneNarrowed(n, w.c, t, leaves, depth + 1) };
        return if no == 0 { 0 } else { three::mux(n, w.a, yes, no) };
    }
    if w.form != three::Form.operation { return 0; }
    match w.op {
        numeric_convert => {
            let from = n.words[w.a].ty;
            if three::isFloat(from) || three::isSigned(from) != signed || three::width(from) > three::width(t) { return 0; }
            leaves += 1;
            return if from == t { w.a } else { three::operation(n, core::Op.numeric_convert, t, w.a) };
        },
        bit_and, bit_or, bit_xor => {
            let a = laneNarrowed(n, w.a, t, leaves, depth + 1);
            let b = if a == 0 { 0 } else { laneNarrowed(n, w.b, t, leaves, depth + 1) };
            return if b == 0 { 0 } else { three::operation(n, w.op, t, a, b) };
        },
        popcnt => {
            if t != wasmty::u8_ { return 0; }
            let a = laneNarrowed(n, w.a, t, leaves, depth + 1);
            if a == 0 { return 0; }
            return three::addWord(n, three::Word { form: three::Form.operation, ty: t, a: a, op: core::Op.popcnt, bits: three::opaqueBits(n, t) });
        },
        _ => { return 0; },
    }
}
// The width at which a test produces its mask, or the widest one.
recursive fn laneTestWidth(n: const three::Net&, id: u32, depth: u32 = 0) -> u32 {
    let w .= n.words[id];
    if w.form == three::Form.input { return 1; }
    if depth <= 12 && w.form == three::Form.choose {
        return min(laneTestWidth(n, w.a, depth + 1), min(laneTestWidth(n, w.b, depth + 1), laneTestWidth(n, w.c, depth + 1)));
    }
    if depth > 12 || w.form != three::Form.operation { return 8; }
    let from = n.words[w.a].ty;
    if from != wasmty::boolean { return laneBytes(from); }
    let a = laneTestWidth(n, w.a, depth + 1);
    let b = if w.b == 0 { a } else { laneTestWidth(n, w.b, depth + 1) };
    return if a < b { a } else { b };
}
// Leave the loop to the scalar code, and say why in the allocation report.
fn laneDecline(g: const Generator&, f: const Fn&, p: const ThreePlan&, n: const three::Net&, id: u32, why: Chars) -> bool, bool, Error {
    threeReport(g, f, id, "scalar", if p.reason.len != 0 { p.reason } else { why }, p, n);
    return false, false, Error.none;
}
fn laneIntOp(op: core::Op, wide: bool) -> u8 {
    match op {
        add => { return if wide { OP_i64_add } else { OP_i32_add }; },
        bit_xor => { return if wide { OP_i64_xor } else { OP_i32_xor }; },
        bit_or, or_ => { return if wide { OP_i64_or } else { OP_i32_or }; },
        _ => { return if wide { OP_i64_and } else { OP_i32_and }; },
    }
}
fn laneSumOp(g: Generator&, sum: LaneSum) {
    let bank = 32 * laneLog(sum.width);
    match sum.op {
        add => { simdOp(g, SIMD_i8x16_add + bank); },
        bit_xor => { simdOp(g, SIMD_v128_xor); },
        bit_or, or_ => { simdOp(g, SIMD_v128_or); },
        bit_and, and_ => { simdOp(g, SIMD_v128_and); },
        min => { simdOp(g, THREE_SIMD_i8x16_min_s + bank + (if sum.unsigned { 1 } else { 0 })); },
        max => { simdOp(g, THREE_SIMD_i8x16_max_s + bank + (if sum.unsigned { 1 } else { 0 })); },
        _ => { assert(false); },
    }
}
// Add one group of values to the accumulators of a carry.
fn laneAccumulate(g: Generator&, f: const Fn&, L: Lanes&, n: const three::Net&, sum: LaneSum, accs: const u32[:], group: u32) {
    let w .= n.words[sum.delta];
    if three::isFloat(sum.ty) {
        let wide = sum.width == 8;
        let vector = local(g, f, VT_v128);
        for part in 0..(L.steps * sum.width / 16) {
            lanePart(g, f, L, n, sum.delta, sum.width, part);
            lset(g, vector);
            lget(g, sum.local);
            for k in 0..(16 / sum.width) {
                lget(g, vector);
                simdLaneOp(g, if wide { SIMD_f64x2_extract_lane } else { SIMD_f32x4_extract_lane }, k as u8);
                op(g, if wide { OP_f64_add } else { OP_f32_add });
            }
            lset(g, sum.local);
        }
        return;
    }
    let from: u32 = if w.ty == wasmty::boolean { sum.width } else { laneBytes(w.ty) };
    let parts = L.steps * from / 16;
    let counts = sum.op == core::Op.add && from == sum.width && w.form == three::Form.choose && three::isLitOne(n, w.b) && three::isLitZero(n, w.c);
    for part in 0..parts {
        let acc = accs[sum.first + (group * parts + part) % sum.accs];
        if counts {
            lget(g, acc);
            lanePart(g, f, L, n, w.a, sum.width, part);
            simdOp(g, SIMD_i8x16_sub + 32 * laneLog(sum.width));
            lset(g, acc);
            continue;
        }
        if sum.op != core::Op.add || from == sum.width {
            lget(g, acc);
            lanePart(g, f, L, n, sum.delta, from, part);
            laneSumOp(g, sum);
            lset(g, acc);
            continue;
        }
        // Add neighbours while they are narrow.
        let sign: u32 = if sum.unsigned { 1 } else { 0 };
        if sum.width != 8 { lget(g, acc); }
        lanePart(g, f, L, n, sum.delta, from, part);
        var width = from;
        while width < sum.width && width < 4 {
            simdOp(g, (if width == 1 { LANE_i16_extadd_i8_s } else { LANE_i32_extadd_i16_s }) + sign);
            width *= 2;
        }
        if sum.width != 8 { laneSumOp(g, sum); lset(g, acc); continue; }
        let pair = local(g, f, VT_v128);
        lset(g, pair);
        lget(g, acc);
        for half in 0..2 {
            lget(g, pair);
            simdOp(g, LANE_extend_low_s + 2 * sign + 64 + (half as u32));
            simdOp(g, SIMD_i64x2_add);
        }
        lset(g, acc);
    }
}
fn laneExtract(g: Generator&, width: u32) {
    simdLaneOp(g, if width == 8 { SIMD_i64x2_extract_lane } else if width == 4 { SIMD_i32x4_extract_lane } else if width == 2 { SIMD_i16x8_extract_lane_u } else { SIMD_i8x16_extract_lane_u }, 0);
}
// Combine all accumulators with the scalar carry.
fn laneFinish(g: Generator&, f: const Fn&, sum: LaneSum, accs: const u32[:]) {
    let all = accs[sum.first];
    for k in 1..sum.accs { lget(g, all); lget(g, accs[sum.first + k]); laneSumOp(g, sum); lset(g, all); }
    if sum.ty == wasmty::boolean {
        lget(g, sum.local);
        lget(g, all);
        simdOp(g, if sum.op == core::Op.or_ { SIMD_v128_any_true } else { SIMD_i8x16_all_true });
        op(g, laneIntOp(sum.op, false));
        lset(g, sum.local);
        return;
    }
    var span: u32 = 8;
    while span >= sum.width {
        lget(g, all); lget(g, all); lget(g, all); laneShuffle(g, span, true); laneSumOp(g, sum); lset(g, all);
        span /= 2;
    }
    let wide = three::isWide(sum.ty);
    let result = local(g, f, if wide { VT_i64 } else { VT_i32 });
    lget(g, all);
    laneExtract(g, sum.width);
    if wide && sum.width != 8 { op(g, OP_i64_extend_i32_u); }
    if !wide && sum.width == laneBytes(sum.ty) { normalizeNarrow(g, tagOf(g, sum.ty)); }
    lset(g, result);
    lget(g, sum.local); lget(g, result);
    if sum.op == core::Op.min || sum.op == core::Op.max {
        lget(g, sum.local); lget(g, result);
        let less = sum.op == core::Op.min;
        if wide { op(g, if three::isSigned(sum.ty) { if less { OP_i64_lt_s } else { OP_i64_gt_s } } else if less { OP_i64_lt_u } else { OP_i64_gt_u }); }
        else { op(g, if three::isSigned(sum.ty) { if less { OP_i32_lt_s } else { OP_i32_gt_s } } else if less { OP_i32_lt_u } else { OP_i32_gt_u }); }
        op(g, OP_select);
    } else {
        op(g, laneIntOp(sum.op, wide));
        if !wide { normalizeNarrow(g, tagOf(g, sum.ty)); }
    }
    lset(g, sum.local);
}
// carry += count * first + slope * count * (count - 1) / 2
fn laneSeries(g: Generator&, f: const Fn&, n: const three::Net&, sum: LaneSum, slope: u64, count: u32) {
    let wide = three::isWide(sum.ty);
    lget(g, sum.local);
    if !wide { op(g, OP_i64_extend_i32_u); }
    threeWord(g, f, n, sum.whole, 0, false);
    if !wide { op(g, OP_i64_extend_i32_u); }
    lget(g, count); op(g, OP_i64_extend_i32_u); op(g, OP_i64_mul); op(g, OP_i64_add);
    if slope == 0 {
        if !wide { op(g, OP_i32_wrap_i64); normalizeNarrow(g, tagOf(g, sum.ty)); }
        lset(g, sum.local);
        return;
    }
    lget(g, count); op(g, OP_i64_extend_i32_u); lget(g, count); op(g, OP_i64_extend_i32_u); i64Const(g, 1); op(g, OP_i64_sub); op(g, OP_i64_mul);
    i64Const(g, 1); op(g, OP_i64_shr_u);
    if slope != 1 { i64Const(g, slope as! i64); op(g, OP_i64_mul); }
    op(g, OP_i64_add);
    if !wide { op(g, OP_i32_wrap_i64); normalizeNarrow(g, tagOf(g, sum.ty)); }
    lset(g, sum.local);
}
// The slope of a word that advances by the same amount on each step.
fn laneSlopes(L: Lanes&, n: const three::Net&, counter: u32, carries: const LaneCarry[:]) {
    for w, at in n.words[..] {
        L.fixed.push(false); L.line.push(false); L.slope.push(0);
        if at == 0 { continue; }
        if w.form == three::Form.literal { L.fixed[at] = true; continue; }
        if w.form == three::Form.input {
            L.fixed[at] = w.a != three::missing && at != counter && laneBytes(w.ty) != 0;
            if at == counter { L.line[at] = true; L.slope[at] = 1; }
            for carry in carries {
                if carry.word != at { continue; }
                L.fixed[at] = !carry.moves;
                L.line[at] = carry.moves && carry.slope != 0;
                L.slope[at] = carry.slope;
            }
            continue;
        }
        if w.form != three::Form.operation && w.form != three::Form.choose { continue; }
        L.fixed[at] = L.fixed[w.a] && (w.b == 0 || L.fixed[w.b]) && (w.c == 0 || L.fixed[w.c]);
        if L.fixed[at] || w.form == three::Form.choose || three::isFloat(w.ty) || w.ty == wasmty::boolean || three::isFloat(n.words[w.a].ty) { continue; }
        let a = L.fixed[w.a] || L.line[w.a];
        let b = w.b != 0 && (L.fixed[w.b] || L.line[w.b]);
        let x = L.slope[w.a];
        let y = if w.b == 0 { 0 } else { L.slope[w.b] };
        let literal = three::isLiteral(n, w.b);
        let bits = three::width(w.ty);
        var ok = false;
        var slope: u64 = 0;
        match w.op {
            add => { ok = a && b; slope = x + y; },
            sub => { ok = a && b; slope = x - y; },
            neg => { ok = a; slope = 0 - x; },
            mul => { ok = a && literal; if ok { slope = x * three::literalU64(n, w.b); } },
            shift_left => { ok = a && literal; if ok { slope = x << (n.words[w.b].a & (bits - 1)); } },
            // Only the counter itself never wraps.
            numeric_convert => { ok = a && (bits <= three::width(n.words[w.a].ty) || w.a == counter); slope = x; },
            _ => {},
        }
        L.line[at] = ok;
        L.slope[at] = slope & three::widthMask(bits);
    }
}
fn laneUnit(L: const Lanes&, n: const three::Net&, id: u32) -> bool {
    return n.words[id].ty == wasmty::u32_ && L.line[id] && L.slope[id] == 1;
}
// The number of steps, if the source says it.
fn laneKnownSteps(m: const Module&, info: core::LoopInfo) -> u32, bool {
    var low = info.first;
    var high = info.end;
    if info.kind == core::LoopKind.array {
        if info.first == 0 || m.node(info.first).tag != core::Tag.storage { return 0, false; }
        let kind, err = ops::opFromCode(m.node(info.first).c);
        let args = m.children(info.first);
        if err != squid_error::Error.none || kind != ops::Op.view || args.len != 3 { return 0, false; }
        low = args[1];
        high = args[2];
    }
    let has_low, first = loopLiteral(m, low);
    let has_high, last = loopLiteral(m, high);
    return if last > first { last - first } else { 0 }, has_low && has_high;
}
// Run `for i in a..b` and `for x in xs` loops in lanes. The body may store to
// arrays, append to one (see `append`), and combine values into scalar carries.
// The second result says that no step is left for the scalar loop.
// A loop that can leave early runs as long as no step of a group does.
//
// This runs ahead of the scalar loop and advances its counter and carries.
// That loop finishes the tail, and keeps the whole range if an access could
// leave its array or a source overlaps a destination. So traps and partial
// writes stay its own.
fn tryThreeLanes(g: Generator&, f: Fn&, id: u32, info: core::LoopInfo, iteration: Vals,
                 carry_in_place: const bool[64]&, source: Val, zipped: Vals, pointer: u32,
                 index: u32, end: u32, append: ThreeAppend = ThreeAppend {}) -> bool, bool, Error {
    let appends = append.owner != 0;
    let ranged = info.kind == core::LoopKind.range;
    if (!ranged && info.kind != core::LoopKind.array) || info.pattern == 0 || info.body == 0 ||
        mayFork(g, f) || wasm::threeBits() { return false, false, Error.none; }
    let m .= g.units[f.unit - 1];
    let pattern = m.pattern(info.pattern);
    let carries = m.loopCarries(id);
    if carries.len == 0 || carries.len > 64 { return false, false, Error.none; }
    let body = m.node(info.body);
    let nested = body.tag == core::Tag.suite || body.tag == core::Tag.block_;
    let steps = if nested { m.children(info.body).len } else { 1 };
    if steps == 0 || steps > 32 || (body.tag == core::Tag.block_ && body.c != 0) { return false, false, Error.none; }
    let final = if nested { m.children(info.body)[steps - 1] } else { info.body };
    var pushed: u32 = 0;
    if appends {
        let item, _, _ = appendStream(g, m, final, append.array.ty, append.owner, append.backedge, true);
        pushed = item;
        if pushed == 0 { return false, false, Error.none; }
        // The array has another length on each step.
        var same: u32[64] = [0; 64];
        same[0] = append.owner;
        var budget: i64 = 256;
        for si in 0..(steps - 1) {
            if usesAppendOwner(m, m.children(info.body)[si], same, 1, budget) { return false, false, Error.none; }
        }
        if usesAppendOwner(m, pushed, same, 1, budget) { return false, false, Error.none; }
    }

    var p = ThreePlan { env: f.env };
    var n = three::Net {};
    n.packed = true;
    n.lanes = true;
    three::start(n);
    p.yes = three::literal(n, wasmty::boolean, 1);
    p.no = three::literal(n, wasmty::boolean, 0);
    p.path = p.yes;
    p.again = p.no;
    p.loop_id = id;
    p.direct_sources = true;
    let counter = three::input(n, wasmty::u32_, index);
    if ranged {
        if pattern.tag == core::PatternTag.bind { threeBind(p, pattern.a, counter); }
        else if pattern.tag != core::PatternTag.wildcard { return false, false, Error.none; }
    } else {
        let count = if zipped.len == 0 { 1 } else { zipped.len };
        if zipped.len != 0 && (pattern.tag != core::PatternTag.product || m.patternChildren(info.pattern).len != (count as i64)) { return false, false, Error.none; }
        for k in 0..count {
            let from = if zipped.len == 0 { source } else { g.s.vals[zipped.start + k] };
            let bound = if zipped.len == 0 { pattern } else { m.pattern(m.patternChildren(info.pattern)[k]) };
            if bound.tag != core::PatternTag.bind && bound.tag != core::PatternTag.wildcard { return laneDecline(g, f, p, n, id, "pattern"); }
            let tag = tagOf(g, from.ty);
            if tag != wasmty::Tag.array && tag != wasmty::Tag.view { return laneDecline(g, f, p, n, id, "container"); }
            if tag == wasmty::Tag.array {
                let direct = findDirectArrayBySlot(f, w(g, from, 0));
                if direct >= 0 && isDirectNonAos(f.direct_arrays[direct]) { return laneDecline(g, f, p, n, id, "columns"); }
            }
            let elem = g.types.node(from.ty).a;
            if laneBytes(elem) == 0 { return laneDecline(g, f, p, n, id, "element"); }
            p.streams.push(ThreeStream { source: from, site: id, length: three::input(n, wasmty::u32_, three::missing) });
            let item = three::input(n, elem, three::missing);
            p.reads.push(ThreeRead { stream: k, site: id, index: counter, valid: p.yes, item: item, unit: m.unit });
            if bound.tag == core::PatternTag.bind { threeBind(p, bound.a, item); }
        }
    }
    // The destinations are the loop's own arrays, so their ports need no
    // ownership check. An update rebinds its array: a later read misses.
    var states: LaneCarry[>..] = [];
    for carry, at in carries {
        let v, known = bindGet(g, f, carry.iteration);
        let _, cell = withCellType(g, f, carry.iteration);
        if !known || cell { return laneDecline(g, f, p, n, id, "carry-cell"); }
        if carry_in_place[at] {
            if tagOf(g, v.ty) != wasmty::Tag.array { continue; }
            let direct = findDirectArrayBySlot(f, w(g, v, 0));
            if direct >= 0 && isDirectNonAos(f.direct_arrays[direct]) { continue; }
            threeBind(p, carry.iteration, three::addWord(n, three::Word { form: three::Form.input, ty: v.ty, a: v.start, b: v.len, c: id }));
            continue;
        }
        if carry.backedge == carry.iteration { continue; }
        var part: u32 = 0;
        let word = threePort(g, f, n, v, v.ty, part, id, 0);
        var leaves: u32[>..] = [];
        if word == 0 || part != v.len || !laneLeaves(n, word, leaves) { return laneDecline(g, f, p, n, id, "carry-type"); }
        threeBind(p, carry.iteration, word);
        for leaf in leaves[..] { states.push(LaneCarry { at: at, word: leaf, local: n.words[leaf].a, ty: n.words[leaf].ty }); }
    }
    // A carry without a word cannot leave on a break or a continue.
    for carry in carries {
        var word: u32 = 0;
        for bound in p.bindings[..] { if bound.binding == carry.iteration { word = bound.word; } }
        p.breaks.push(word);
        p.next.push(word);
    }
    var stores: ThreeStore[>..] = [];
    for si in 0..steps {
        let stmt = if nested { m.children(info.body)[si] } else { info.body };
        let update = threeStoreUpdate(m, stmt);
        if appends && si == steps - 1 {
            let elem = g.types.node(append.array.ty).a;
            let value = threeWalk(g, f, m, p, n, pushed, 0);
            if p.reason.len != 0 || n.words[value].ty != elem { return laneDecline(g, f, p, n, id, "store-value"); }
            stores.push(ThreeStore { binding: append.owner, array: append.array, elem: elem, index: counter, value: value });
        } else if update == 0 { let _ = threeWalk(g, f, m, p, n, stmt, 0); }
        else if appends { return laneDecline(g, f, p, n, id, "store-shape"); }
        else {
            let target = m.updateInfo(update);
            let path = m.updateSelectors(update);
            let binding = localRef(m, target.root);
            if stores.len == 4 || path.len != 1 || path[0].kind != core::UpdateKind.index || binding == 0 { return laneDecline(g, f, p, n, id, "store-shape"); }
            for other in stores[..] { if other.binding == binding { return laneDecline(g, f, p, n, id, "repeated-store"); } }
            let array, known = bindGet(g, f, binding);
            if !known { return laneDecline(g, f, p, n, id, "store-target"); }
            let port = threeLocal(g, f, m, p, n, id, binding);
            if port == 0 || tagOf(g, array.ty) != wasmty::Tag.array { return laneDecline(g, f, p, n, id, "store-target"); }
            let elem = g.types.node(array.ty).a;
            let at = threeWalk(g, f, m, p, n, path[0].index, 0);
            if p.reason.len != 0 || n.words[at].ty != wasmty::u32_ { return laneDecline(g, f, p, n, id, "store-index"); }
            if target.self_binding != 0 && uses(g, f, target.self_binding) != 0 {
                var stream = p.streams.len;
                for existing, i in p.streams[..] { if existing.binding == port { stream = i; } }
                if stream == p.streams.len {
                    p.streams.push(ThreeStream { source: array, site: id, binding: port, length: three::input(n, wasmty::u32_, three::missing) });
                }
                let item = three::input(n, elem, three::missing);
                p.reads.push(ThreeRead { stream: stream as u32, site: update, index: at, valid: p.yes, item: item, unit: m.unit });
                threeBind(p, target.self_binding, item);
            }
            let value = threeWalk(g, f, m, p, n, target.value, 0);
            if p.reason.len != 0 || n.words[value].ty != elem { return laneDecline(g, f, p, n, id, "store-value"); }
            stores.push(ThreeStore { binding: binding, array: array, elem: elem, index: at, value: value });
        }
        if p.reason.len != 0 || n.broken || (p.path != p.yes && !info.can_exit) { return laneDecline(g, f, p, n, id, "control"); }
    }
    if n.clock != 0 || n.failure != 0 || p.vstreams.len != 0 || p.reads.len > 16 || p.path == p.no { return laneDecline(g, f, p, n, id, "control"); }
    let goes = threeOr(n, p, p.path, p.again);
    let stop = if goes == p.yes { 0 } else { three::operation(n, core::Op.not_, wasmty::boolean, goes) };
    if goes != p.yes && stop == 0 { return laneDecline(g, f, p, n, id, "control"); }
    for exit in p.exits[..] { if exit.target == info.body { return laneDecline(g, f, p, n, id, "control"); } }

    // Each scalar carry stays, advances, or combines with one value per step.
    var sums: LaneSum[>..] = [];
    var terms: LaneTerm[>..] = [];
    var backs: u32[>..] = [];
    for state, k in states[..] {
        if k != 0 && states[k - 1].at == state.at { continue; }
        let back = threeLocal(g, f, m, p, n, id, carries[state.at].backedge);
        let next = if p.again == p.no { back } else { three::mux(n, p.again, p.next[state.at], back) };
        if n.broken || p.reason.len != 0 || !laneLeaves(n, next, backs) { return laneDecline(g, f, p, n, id, "backedge"); }
    }
    if backs.len != states.len { return laneDecline(g, f, p, n, id, "backedge"); }
    var moving: u32[>..] = [counter];
    for state, k in states[..] { if backs[k] != state.word { moving.push(state.word); } }
    for &state, k in states[..] {
        let next = backs[k];
        if n.words[next].ty != state.ty { return laneDecline(g, f, p, n, id, "backedge"); }
        if next == state.word { continue; }
        state.moves = true;
        let w = n.words[next];
        if w.form == three::Form.operation && !three::isFloat(w.ty) && w.a == state.word && three::isLiteral(n, w.b) &&
            (w.op == core::Op.add || w.op == core::Op.sub) {
            let amount = three::literalU64(n, w.b);
            state.slope = (if w.op == core::Op.add { amount } else { 0 - amount }) & three::widthMask(three::width(w.ty));
            continue;
        }
        var code = core::Op.none;
        let on = laneDepends(n, state.word);
        if !on[next] { state.set = next; continue; }
        let delta = laneDelta(n, next, state.word, on[..], code);
        if delta == 0 || n.broken { return laneDecline(g, f, p, n, id, "carry"); }
        let width = laneBytes(state.ty);
        if width == 8 && (code == core::Op.min || code == core::Op.max) { return laneDecline(g, f, p, n, id, "carry"); }
        var sum = LaneSum { local: state.local, ty: state.ty, op: code, delta: delta, word: state.word, whole: delta, width: width, unsigned: !three::isSigned(state.ty) };
        // Add, combine or compare in the narrowest lanes that hold the value.
        if state.ty != wasmty::boolean && code != core::Op.bit_and && code != core::Op.min &&
            (code != core::Op.max || sum.unsigned) {
            for small in [wasmty::u8_, wasmty::u16_, wasmty::i8_, wasmty::i16_] {
                if laneBytes(small) >= min(width, 4) || (three::isSigned(small) && code != core::Op.add) { continue; }
                var leaves: u32 = 0;
                let narrow = laneNarrowed(n, delta, small, leaves);
                if narrow == 0 { continue; }
                let d .= n.words[delta];
                if leaves == 0 && (d.form != three::Form.choose || laneTestWidth(n, d.a) > laneBytes(small)) { continue; }
                sum.delta = narrow;
                sum.unsigned = !three::isSigned(small);
                if code != core::Op.add { sum.width = laneBytes(small); }
                break;
            }
            // Count the steps that add the same amount, instead of adding in wide lanes.
            if code == core::Op.add && sum.delta == delta && !three::isFloat(state.ty) {
                var found: LaneTerm[>..] = [];
                var widest: u32 = 8;
                if laneTerms(n, delta, p.yes, false, moving[..], p.yes, p.no, found) {
                    widest = 0;
                    for term in found[..] { widest = max(widest, if term.test == p.yes { 8 } else { laneTestWidth(n, term.test) }); }
                }
                if found.len != 0 && found.len <= 4 && widest < width {
                    sum.term = terms.len as u32;
                    sum.terms = found.len as u32;
                    for term in found[..] { terms.push(term); }
                }
            }
        }
        sums.push(sum);
    }
    var outputs: u32[>..] = [];
    for state in states[..] { if state.set != 0 { outputs.push(state.set); } }
    var advances = false;
    for state in states[..] { if state.slope != 0 { advances = true; } }
    if stores.len == 0 && sums.len == 0 && stop == 0 && !advances { return laneDecline(g, f, p, n, id, "no-result"); }
    if stop != 0 { outputs.push(stop); }
    for store in stores[..] { outputs.push(store.index); outputs.push(store.value); }
    for sum in sums[..] { outputs.push(sum.delta); outputs.push(sum.whole); }
    for term in terms[..] { outputs.push(term.test); outputs.push(term.value); }
    for read in p.reads[..] { outputs.push(read.index); }
    if !three::seal(n, outputs[..]) || n.words.len > lane_words { return laneDecline(g, f, p, n, id, "budget-or-invalid"); }

    let count = n.words.len;
    var L = Lanes {};
    laneSlopes(L, n, counter, states[..]);
    for _ in 0..count {
        L.slots.push(-1); L.scan.push(-1); L.uses.push(0); L.masks.push(0);
        L.checked.push(0); L.canon.push(false); L.held.push(three::missing);
    }
    for stream in p.streams[..] { L.fixed[stream.length] = true; }
    for read, ri in p.reads[..] {
        let from = p.streams[read.stream].source;
        if !laneUnit(L, n, read.index) { return laneDecline(g, f, p, n, id, "source-index"); }
        if tagOf(g, from.ty) == wasmty::Tag.view && viewMemKind(g, f, from) > 1 { return laneDecline(g, f, p, n, id, "source-memory"); }
        if laneBytes(g.types.node(from.ty).a) == 0 || read.offset != 0 { return laneDecline(g, f, p, n, id, "source-width"); }
        L.slots[read.item] = ri as i32;
    }
    for sum in sums[..] {
        if stop != 0 || sum.ty == wasmty::boolean || (sum.op != core::Op.add && sum.op != core::Op.bit_xor && sum.op != core::Op.bit_or) { continue; }
        L.scan[sum.word] = L.scans.len as i32;
        L.scans.push(LaneScan { word: sum.word, delta: sum.whole, op: sum.op, width: laneBytes(sum.ty) });
    }
    for store in stores[..] {
        if !laneUnit(L, n, store.index) { return laneDecline(g, f, p, n, id, "store-index"); }
        if !laneCheck(L, n, store.value) { return laneDecline(g, f, p, n, id, "store-value"); }
        threeMarkNeedsCanon(n, store.value, L.canon);
    }
    if stop != 0 && !laneCheck(L, n, stop) { return laneDecline(g, f, p, n, id, "exit-test"); }
    for &sum in sums[..] {
        // A narrower step can wrap where the sum does not.
        if sum.op == core::Op.add && !three::isFloat(sum.ty) && (L.line[sum.whole] || L.fixed[sum.whole]) { sum.closed = true; continue; }
        if sum.terms != 0 {
            for term in terms[sum.term..(sum.term + sum.terms)] {
                if !laneCheck(L, n, term.test) { return laneDecline(g, f, p, n, id, "carry-value"); }
            }
            continue;
        }
        if !laneCheck(L, n, sum.delta) { return laneDecline(g, f, p, n, id, "carry-value"); }
        if sum.ty == wasmty::boolean { sum.width = max(1, L.masks[sum.delta] as u32); }
    }
    for &sum in sums[..] { if L.checked[sum.word] == 1 { sum.scanned = true; sum.closed = false; } }
    for state in states[..] {
        if state.set != 0 && !L.fixed[state.set] { return laneDecline(g, f, p, n, id, "carry"); }
    }
    // The narrowest word decides how many steps fill a group.
    var least: u32 = 16;
    var most: u32 = 1;
    var cost: u32 = 0;
    for store in stores[..] { least = min(least, laneBytes(store.elem)); }
    for sum in sums[..] { if sum.ty == wasmty::boolean { least = min(least, sum.width); } }
    for term in terms[..] { if L.masks[term.test] != 0 { least = min(least, L.masks[term.test] as u32); } }
    if stop != 0 && L.masks[stop] != 0 { least = min(least, L.masks[stop] as u32); }
    for pass in 0..2 {
        for at in 1..count {
            if L.checked[at] != 1 || L.uses[at] == 0 { continue; }
            let w .= n.words[at];
            let width: u32 = if w.ty == wasmty::boolean { L.masks[at] as u32 } else { laneBytes(w.ty) };
            if width == 0 { continue; }
            if pass == 0 { least = min(least, width); most = max(most, width); }
            else if !L.fixed[at] { cost += width / least; }
        }
    }
    if cost > 256 { return laneDecline(g, f, p, n, id, "budget"); }
    // Without lanes there are only closed forms, which take any count.
    let lanes = least <= 8;
    L.steps = if lanes { 16 / least } else { 1 };
    let per = L.steps;
    let known, fixed = laneKnownSteps(m, info);
    if fixed && known < per { return laneDecline(g, f, p, n, id, "short"); }
    if wasm::memory64Enabled() && stores.len + p.reads.len != 0 { return laneDecline(g, f, p, n, id, "memory64"); }

    // Nothing was emitted so far. From here on the prefix is committed.
    for site in p.constants[..] { reloc::unpatchableOperand(site.unit, site.node); }
    // An earlier pass can have done a part of the range, or all of it.
    let trips = local32(g, f);
    lget(g, end); lget(g, index); op(g, OP_i32_sub);
    if ranged {
        let from_zero, first = loopLiteral(m, info.first);
        if !from_zero || first != 0 {
            i32Const(g, 0);
            lget(g, index); lget(g, end); op(g, OP_i32_lt_u); op(g, OP_select);
        }
    }
    lset(g, trips);
    if pointer > 1 { lget(g, trips); i32Const(g, floorLog2U32(pointer)); op(g, OP_i32_shr_u); lset(g, trips); }
    // Most loops that append are short.
    var long: u32 = 0;
    if appends {
        lget(g, trips); i32Const(g, per); op(g, OP_i32_ge_u);
        long = open(g, f, OP_if_);
    }
    var bases: u32[>..] = [];
    var memories: u32[>..] = [];
    var doubtful: u32[>..] = [];
    for stream, si in p.streams[..] {
        let from = stream.source;
        let width = laneBytes(g.types.node(from.ty).a);
        var memory: u32 = 0;
        if tagOf(g, from.ty) == wasmty::Tag.view {
            threeSetPort(n, stream.length, w(g, from, 3));
            if viewMemKind(g, f, from) == 1 {
                memory = 1;
                if si == 0 && pointer != 0 { bases.push(0); }
                else {
                    let base, zero = hostRoViewBaseBytes(g, f, w(g, from, 2), width);
                    bases.push(if zero { constLocal(g, f, 0) } else { base });
                }
            } else {
                let slot = w(g, from, 0);
                let generation = w(g, from, 1);
                let checked = findCheckedView(f, slot, generation, w(g, from, 2), w(g, from, 3));
                if checked >= 0 { bases.push(f.checked_views[checked].base); }
                else {
                    // Zero if the view is not valid. The scalar loop reports that.
                    let base = tryHoistViewBase(g, f, slot, generation, w(g, from, 2), w(g, from, 3), width, false);
                    bases.push(base);
                    doubtful.push(base);
                }
            }
        } else {
            let base, length = ensureCheckedArray(g, f, from);
            bases.push(base);
            threeSetPort(n, stream.length, length);
        }
        memories.push(memory);
    }
    if appends { i32Const(g, 1); } else { lget(g, trips); i32Const(g, per); op(g, OP_i32_ge_u); }
    for base in doubtful[..] { lget(g, base); i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_and); }
    // Cursors over the destinations first, then over the sources.
    var cursor: u32[>..] = [];
    var widths: u32[>..] = [];
    for at in 0..(stores.len + p.reads.len) {
        let ri = at - stores.len;
        let elem = if at < stores.len { stores[at].elem } else { n.words[p.reads[ri].item].ty };
        let width = laneBytes(elem);
        widths.push(width);
        if appends && at == 0 {
            cursor.push(emitOffsetAddress(g, f, append.base, append.length, width));
            continue;
        }
        let here = local32(g, f);
        cursor.push(here);
        if at == stores.len && pointer != 0 { lget(g, index); lset(g, here); continue; }
        let word = if at < stores.len { stores[at].index } else { p.reads[ri].index };
        var base: u32 = 0;
        var length: u32 = 0;
        if at < stores.len {
            let b, l = ensureCheckedArray(g, f, stores[at].array);
            base = b; length = l;
        } else {
            let stream = p.reads[ri].stream;
            base = bases[stream]; length = n.words[p.streams[stream].length].a;
        }
        if word == counter {
            lget(g, end); lget(g, length); op(g, OP_i32_le_u); op(g, OP_i32_and);
            lget(g, base);
            lget(g, index); i32Const(g, width); op(g, OP_i32_mul); op(g, OP_i32_add);
        } else {
            // An index wraps as a whole, so the last one cannot be less than the first.
            let start = local32(g, f);
            let stop_at = local32(g, f);
            threeWord(g, f, n, word); ltee(g, start); lget(g, trips); op(g, OP_i32_add); ltee(g, stop_at);
            lget(g, start); op(g, OP_i32_ge_u); op(g, OP_i32_and);
            lget(g, stop_at); lget(g, length); op(g, OP_i32_le_u); op(g, OP_i32_and);
            lget(g, base); lget(g, start); i32Const(g, width); op(g, OP_i32_mul); op(g, OP_i32_add);
        }
        lset(g, here);
    }
    for si in 0..stores.len {
        if appends { break; }
        for at in (si + 1)..cursor.len {
            var same_width = true;
            if at >= stores.len {
                // Reading the element about to be written is always in order.
                let read = p.reads[at - stores.len];
                if memories[read.stream] != 0 { continue; }
                if read.index == stores[si].index && p.streams[read.stream].source.start == stores[si].array.start { continue; }
                same_width = widths[at] == widths[si];
            }
            // Each distance is at least the span it has to clear, unless the ranges overlap.
            lget(g, cursor[at]); lget(g, cursor[si]); op(g, OP_i32_sub);
            lget(g, trips); i32Const(g, widths[si]); op(g, OP_i32_mul); op(g, OP_i32_ge_u);
            lget(g, cursor[si]); lget(g, cursor[at]); op(g, OP_i32_sub);
            lget(g, trips); i32Const(g, widths[at]); op(g, OP_i32_mul); op(g, OP_i32_ge_u); op(g, OP_i32_and);
            if at >= stores.len && stores.len == 1 && same_width {
                lget(g, cursor[at]); lget(g, cursor[si]); op(g, OP_i32_eq); op(g, OP_i32_or);
            }
            op(g, OP_i32_and);
        }
    }
    let entered = open(g, f, OP_if_);
    let done = local32(g, f);
    if lanes { laneGroups(g, f, L, n, p, stores[..], sums, terms, stop, cursor[..], widths[..], memories[..], trips, done, most); }
    else { lget(g, trips); lset(g, done); }
    // The counter and the carries still have their first values here.
    for sum in sums[..] { if sum.closed { laneSeries(g, f, n, sum, L.slope[sum.whole], done); } }
    for state in states[..] {
        if state.set != 0 {
            var some: u32 = 0;
            if stop != 0 { lget(g, done); some = open(g, f, OP_if_); }
            threeWord(g, f, n, state.set); lset(g, state.local);
            if stop != 0 { popCheckedArraysAt(f, some); close(g, f); }
            continue;
        }
        if !state.moves || state.slope == 0 { continue; }
        let wide = three::isWide(state.ty);
        lget(g, state.local); lget(g, done);
        if wide { op(g, OP_i64_extend_i32_u); i64Const(g, state.slope as! i64); op(g, OP_i64_mul); op(g, OP_i64_add); }
        else { i32Const(g, (state.slope & 0xffffffff) as u32); op(g, OP_i32_mul); op(g, OP_i32_add); normalizeNarrow(g, tagOf(g, state.ty)); }
        lset(g, state.local);
    }
    if appends {
        lget(g, append.entry);
        lget(g, append.length); lget(g, done); op(g, OP_i32_add); ltee(g, append.length);
        storeI32(g, rt::entry_length);
    }
    lget(g, index); lget(g, done);
    if pointer > 1 { i32Const(g, pointer); op(g, OP_i32_mul); }
    op(g, OP_i32_add); lset(g, index);
    popCheckedArraysAt(f, entered);
    close(g, f);
    if appends { popCheckedArraysAt(f, long); close(g, f); }
    p.vectorized = true;
    threeReport(g, f, id, "lanes", if appends { "append" } else if stores.len != 0 { "store" } else if stop != 0 { "search" } else { "reduce" }, p, n);
    return true, !lanes && !appends && stop == 0 && cursor.len == 0, Error.none;
}
// The loops over whole groups, from the cursors on. Sets `done` to the number
// of steps taken.
fn laneGroups(g: Generator&, f: Fn&, L: Lanes&, n: const three::Net&, p: const ThreePlan&, stores: const ThreeStore[:], sums: LaneSum[>..]&, terms: LaneTerm[>..]&,
              stop: u32, cursor: const u32[:], widths: const u32[:], memories: const u32[:], trips: u32, done: u32, most: u32) {
    let count = n.words.len;
    let per = L.steps;
    if g.s.float_bits_observable {
        var needs32 = false;
        var needs64 = false;
        for at in 1..count {
            if L.checked[at] != 1 || !L.canon[at] || L.fixed[at] || L.slots[at] >= 0 { continue; }
            if n.words[at].ty == wasmty::f64_ { needs64 = true; } else { needs32 = true; }
        }
        if needs32 { L.nan32 = local(g, f, VT_v128); v128Const4(g, 0x7fc00000); lset(g, L.nan32); }
        if needs64 { L.nan64 = local(g, f, VT_v128); v128ConstWords(g, 0, 0x7ff80000, 0, 0x7ff80000); lset(g, L.nan64); }
    }
    for at in 1..count {
        if L.checked[at] != 1 || L.uses[at] == 0 || !(L.fixed[at] || L.line[at]) { continue; }
        if L.fixed[at] { laneWord(g, f, L, n, at as u32, 0); }
        else {
            let width = laneBytes(n.words[at].ty);
            threeWord(g, f, n, at as u32);
            laneSplat(g, n.words[at].ty);
            var ramp: u64[2] = [0; 2];
            for k in 0..(16 / width) {
                ramp[k * width / 8] |= ((L.slope[at] * k) & three::widthMask(width * 8)) << ((k * width % 8) * 8);
            }
            v128ConstWords(g, (ramp[0] & 0xffffffff) as u32, (ramp[0] >> 32) as u32, (ramp[1] & 0xffffffff) as u32, (ramp[1] >> 32) as u32);
            simdOp(g, SIMD_i8x16_add + 32 * laneLog(width));
        }
        let vector = local(g, f, VT_v128);
        lset(g, vector);
        L.held[at] = vector;
    }
    for _ in 0..(count * 64) { L.kept.push(0); L.stamp.push(0); }
    for read in p.reads[..] {
        for k in 0..16 {
            let needed = L.uses[read.item] != 0 && (k as u32) < per * laneBytes(n.words[read.item].ty) / 16;
            L.loads.push(if needed { local(g, f, VT_v128) } else { 0 });
        }
    }
    // Sixty-four bytes per turn while they last, then one group.
    var blocks: u32 = 64 / (per * most);
    if stop != 0 || blocks == 0 || p.reads.len > 8 || count > 160 { blocks = 1; }
    var accs: u32[>..] = [];
    for &scan in L.scans[..] {
        if L.checked[scan.word] != 1 { continue; }
        scan.run = local(g, f, VT_v128);
        lget(g, n.words[scan.word].a); laneSplat(g, n.words[scan.word].ty); lset(g, scan.run);
    }
    for &sum in sums[..] {
        if sum.terms != 0 && !sum.scanned && !sum.closed {
            for &term in terms[sum.term..(sum.term + sum.terms)] { term.count = constLocal(g, f, 0); }
            continue;
        }
        if sum.closed || sum.scanned || three::isFloat(sum.ty) { continue; }
        let t = n.words[sum.delta].ty;
        let from: u32 = if t == wasmty::boolean { sum.width } else { laneBytes(t) };
        sum.first = accs.len as u32;
        sum.accs = min(4, blocks * per * from / 16);
        for _ in 0..sum.accs {
            let acc = local(g, f, VT_v128);
            accs.push(acc);
            let bits = three::widthMask(sum.width * 8);
            let top = (1 as u64) << (sum.width * 8 - 1);
            var start: u64 = 0;
            if sum.op == core::Op.bit_and || sum.op == core::Op.and_ { start = bits; }
            if sum.op == core::Op.min { start = if sum.unsigned { bits } else { top - 1 }; }
            if sum.op == core::Op.max && !sum.unsigned { start = top; }
            laneConst(g, sum.width, start);
            lset(g, acc);
        }
    }
    let left = local32(g, f);
    for round in 0..2 {
        if round == 1 && blocks == 1 { break; }
        let turn = if round == 0 { blocks } else { 1 };
        lget(g, trips);
        i32Const(g, if round == 0 { ~(per * blocks - 1) } else { (per * blocks - 1) & ~(per - 1) });
        op(g, OP_i32_and);
        ltee(g, left);
        let some = open(g, f, OP_if_);
        // Without an early exit, count with the first cursor.
        let direct = stop == 0 && cursor.len != 0;
        if direct { lget(g, left); i32Const(g, widths[0]); op(g, OP_i32_mul); lget(g, cursor[0]); op(g, OP_i32_add); lset(g, left); }
        let out = if stop != 0 { open(g, f, OP_block) } else { 0 };
        let top = open(g, f, OP_loop);
        for group in 0..turn {
            L.group += 1;
            for read, ri in p.reads[..] {
                let t = n.words[read.item].ty;
                if L.uses[read.item] == 0 { continue; }
                let parts = per * laneBytes(t) / 16;
                for part in 0..parts {
                    lget(g, cursor[stores.len + ri]);
                    let offset = (group * parts + part) * 16;
                    if memories[read.stream] == 0 { simdMemOp(g, SIMD_v128_load, laneLog(laneBytes(t)), offset); }
                    else { simdMemOpMem(g, SIMD_v128_load, laneLog(laneBytes(t)), offset, memories[read.stream]); }
                    if t == wasmty::boolean { v128Const4(g, 0); simdOp(g, SIMD_i8x16_ne); }
                    lset(g, L.loads[ri * 16 + part]);
                }
            }
            if stop != 0 {
                // A test that is the same on every step has no width of its own.
                let width: u32 = if L.masks[stop] == 0 { 16 / per } else { L.masks[stop] as u32 };
                for part in 0..(per * width / 16) {
                    lanePart(g, f, L, n, stop, width, part);
                    if part != 0 { simdOp(g, SIMD_v128_or); }
                }
                simdOp(g, SIMD_v128_any_true);
                br(g, f, OP_br_if, out);
            }
            for store, si in stores {
                let width = widths[si];
                let parts = per * width / 16;
                for part in 0..parts {
                    lget(g, cursor[si]);
                    lanePart(g, f, L, n, store.value, width, part);
                    if store.elem == wasmty::boolean { laneConst(g, 1, 1); simdOp(g, SIMD_v128_and); }
                    simdMemOp(g, SIMD_v128_store, laneLog(width), (group * parts + part) * 16);
                }
            }
            for sum in sums[..] {
                if sum.closed { continue; }
                if sum.terms != 0 && !sum.scanned {
                    for term in terms[sum.term..(sum.term + sum.terms)] {
                        let width: u32 = if L.masks[term.test] == 0 { 16 / per } else { L.masks[term.test] as u32 };
                        lget(g, term.count);
                        for part in 0..(per * width / 16) {
                            lanePart(g, f, L, n, term.test, width, part);
                            simdOp(g, LANE_i8_bitmask + 32 * laneLog(width));
                            op(g, OP_i32_popcnt); op(g, OP_i32_add);
                        }
                        lset(g, term.count);
                    }
                    continue;
                }
                if !sum.scanned { laneAccumulate(g, f, L, n, sum, accs[..], group); continue; }
                // Nothing may have read it in this group.
                let scan = L.scans[L.scan[sum.word]];
                if L.stamp[(sum.word as i64) * 64 + laneLog(scan.width) * 16] != L.group { laneScanGroup(g, f, L, n, scan); }
            }
            for at in 1..count {
                if L.held[at] == three::missing || !L.line[at] { continue; }
                let width = laneBytes(n.words[at].ty);
                lget(g, L.held[at]);
                laneConst(g, width, L.slope[at] * per);
                simdOp(g, SIMD_i8x16_add + 32 * laneLog(width));
                lset(g, L.held[at]);
            }
        }
        for at in 0..cursor.len {
            if at == 0 && direct { continue; }
            lget(g, cursor[at]); i32Const(g, turn * per * widths[at]); op(g, OP_i32_add); lset(g, cursor[at]);
        }
        if direct {
            lget(g, cursor[0]); i32Const(g, turn * per * widths[0]); op(g, OP_i32_add); ltee(g, cursor[0]);
            lget(g, left); op(g, OP_i32_ne);
        } else { lget(g, left); i32Const(g, turn * per); op(g, OP_i32_sub); ltee(g, left); }
        br(g, f, OP_br_if, top);
        close(g, f);
        if stop != 0 { close(g, f); }
        popCheckedArraysAt(f, some);
        close(g, f);
    }
    lget(g, trips); i32Const(g, ~(per - 1)); op(g, OP_i32_and);
    if stop != 0 { lget(g, left); op(g, OP_i32_sub); }
    lset(g, done);
    for sum in sums[..] {
        if sum.closed { continue; }
        if sum.terms != 0 && !sum.scanned {
            let wide = three::isWide(sum.ty);
            lget(g, sum.local);
            for term in terms[sum.term..(sum.term + sum.terms)] {
                lget(g, term.count);
                if wide { op(g, OP_i64_extend_i32_u); }
                threeWord(g, f, n, term.value);
                if wide { op(g, OP_i64_mul); op(g, if term.negative { OP_i64_sub } else { OP_i64_add }); }
                else { op(g, OP_i32_mul); op(g, if term.negative { OP_i32_sub } else { OP_i32_add }); }
            }
            if !wide { normalizeNarrow(g, tagOf(g, sum.ty)); }
            lset(g, sum.local);
            continue;
        }
        if three::isFloat(sum.ty) {
            lget(g, sum.local);
            if sum.width == 8 { canonicalizeF64Stack(g, f); } else { canonicalizeF32Stack(g, f); }
            lset(g, sum.local);
            continue;
        }
        if !sum.scanned { laneFinish(g, f, sum, accs[..]); continue; }
        lget(g, L.scans[L.scan[sum.word]].run);
        laneExtract(g, laneBytes(sum.ty));
        normalizeNarrow(g, tagOf(g, sum.ty));
        lset(g, sum.local);
    }
}
