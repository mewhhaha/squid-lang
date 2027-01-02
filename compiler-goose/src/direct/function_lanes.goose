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
let LANE_load8_splat: u32 = 7;
let LANE_load8_lane: u32 = 84;
let LANE_store8_lane: u32 = 88;
let LANE_extmul_low_u: u32 = 158;
let LANE_swizzle: u32 = 14;
let lane_words: i64 = 400;

// A carry that the body reads. Its value before each step is a prefix sum,
// with `run` holding what the steps before the next part have added up to.
struct LaneTerm { test: u32, value: u32, negative: bool, count: u32 = 0 }
// Without an operation, the carry becomes `delta` on the steps of `test`, or on
// every step if there is none. Then the last lane of `run` is its value.
struct LaneScan { word: u32, delta: u32, op: core::Op, width: u32, run: u32 = 0, test: u32 = 0, local: u32 = 0, back: u32 = 0 }
// A carry that becomes `carry * times + plus` on each step. Every part holds
// its own values for every group of a turn, and a turn advances them all at
// once. So a group need not wait for the product of the one before it.
// A value that the body computes as `carry * a + b` is such a chain as well.
// With `last`, it is the next value of the carry: the carry ends as the value
// of the last step, which is in `held`.
struct LaneChain { word: u32, local: u32, ty: Ty, times: u64, plus: u64, last: bool = false, held: u32 = 0, by: u32 = 0, more: u32 = 0, parts: u32[32] = [0; 32] }
// A function of the byte `from`, which is `rest` for most bytes.
//   blocks   the others are in `blocks` times sixteen bytes from `first` on
//   keys     the others are `keys`, each in the place that `shift` hashes it to
//   same     every other table has 255 for just these bytes, and `from` is one
//   classes  the others have one value, `first`. The bit of a byte's upper
//            four bits is set in the entry of its lower four bits.
// A word with wide lanes extends the lanes of `byte`.
enum LaneLookup { blocks, keys, classes, same }
struct LaneTable {
    from: u32, byte: u32, cost: u32, rest: u8 = 0, form: LaneLookup = LaneLookup.blocks,
    first: u32 = 0, blocks: u32 = 1, shift: u32 = 0, ends: bool = false, at: u8[64] = [0; 64], keys: u8[16] = [0; 16]
}
// One array, or one column of it, at one index. Its fields share a cursor.
struct LanePort {
    stream: u32, start: u32, index: u32, column: i32, stride: u32,
    memory: u32 = 0, cursor: u32 = 0, base: u32 = 0, length: u32 = 0, written: bool = false
}
root struct Lanes {
    steps: u32 = 0,
    // Parts computed for an earlier group are stale.
    group: u32 = 1,
    // The last steps are a group too, if it can read past them.
    partial: bool = false,
    // The number of steps, if it is a literal.
    known: u32 = 0,
    // A local that is never less than the number of steps.
    limit: u32 = three::missing,
    // Its place in the turn.
    place: u32 = 0,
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
    // What a group adds to a held line.
    more: u32[>..] = [],
    kept: u32[>..] = [],
    stamp: u32[>..] = [],
    loads: u32[>..] = [],
    scan: i32[>..] = [],
    scans: LaneScan[>..] = [],
    // The functions of one byte, as a table.
    table: i32[>..] = [],
    tables: LaneTable[>..] = [],
    chain: i32[>..] = [],
    chains: LaneChain[>..] = [],
    // The words of a turn of the loop inside of a step, and its registers.
    turning: bool[>..] = [],
    reg: i32[>..] = [],
    regs: u32[>..] = [],
    // The group outside of that loop. Zero if there is none.
    before: u32 = 0,
    // The counter at the first step of a group.
    now: u32 = 0,
    // The steps of a group after the wide ones.
    small: u32 = 0,
    // A group can end the lanes before it is done.
    leaves: bool = false,
    // All fields of a record are computed alike, so they are lanes as well.
    fields: u32 = 1,
    // Whole vectors of records, by port.
    raws: u32[>..] = [],
    raw_stamp: u32[>..] = [],
    values: LaneValue[>..] = [],
    nan32: u32 = three::missing,
    nan64: u32 = three::missing
}
fn laneParts(L: const Lanes&, width: u32) -> u32 { return L.steps * L.fields * width / 16; }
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
    if !ok && L.line[id] && !L.turning[id] { ok = true; }
    if !ok && L.reg[id] >= 0 { ok = true; }
    if !ok && L.chain[id] >= 0 { ok = true; }
    if !ok && L.table[id] >= 0 {
        let table .= L.tables[L.table[id]];
        if boolean { L.masks[id] = 1; }
        ok = laneCheck(L, n, if table.byte == id { table.from } else { table.byte }, depth + 1);
        // Each block reads the byte, and each half extends the one below it.
        if ok && table.byte != id { L.uses[table.byte] += 1; }
        if ok && table.byte == id && (table.blocks > 1 || table.form != LaneLookup.blocks) { L.uses[table.from] += 1; }
    }
    // Every sum the value depends on must come first, so that a cycle fails.
    if !ok && L.scan[id] >= 0 {
        let scan .= L.scans[L.scan[id]];
        ok = laneCheck(L, n, scan.delta, depth + 1) && (scan.test == 0 || laneCheck(L, n, scan.test, depth + 1));
        if ok && boolean {
            L.masks[id] = laneNarrowest(L, scan.delta, scan.test, 0);
            scan.width = L.masks[id] as u32;
            laneNeed(L, scan.delta, scan.width);
        }
        if ok && scan.test != 0 { laneNeed(L, scan.test, scan.width); }
    }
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
// The registers of the loop inside, and what a turn does to them.
fn laneCheckTurns(L: Lanes&, n: const three::Net&, p: const ThreePlan&) -> bool {
    var count: i32 = 0;
    var steady = false;
    var uneven = false;
    for turn in p.turns[..] {
        if turn.even && turn.last == 0 { continue; }
        if laneBytes(n.words[turn.reg].ty) == 0 { return false; }
        for reg in [turn.reg, turn.last] {
            if reg == 0 || (turn.even && reg == turn.reg) { continue; }
            if n.words[reg].ty == wasmty::boolean { L.masks[reg] = 4; }
            L.reg[reg] = count;
        }
        count += 1;
    }
    for read in p.reads[p.inner.first..p.inner.last] { if L.turning[read.item] { if L.fixed[read.item] { steady = true; } else { uneven = true; } } }
    // Integers that only add up are better in lanes of their own.
    if steady && !uneven && p.inner.sums { return false; }
    if count == 0 || count > 12 { return false; }
    let live = p.inner.live;
    if live != 0 {
        L.reg[live] = count;
        L.masks[live] = 4;
        let w = n.words[p.inner.goes];
        let rest = if p.inner.goes == live { p.inner.entry } else if w.a == live { w.b } else if w.b == live { w.a } else { p.inner.goes };
        if !L.fixed[rest] {
            if !laneCheck(L, n, rest) { return false; }
            L.uses[rest] -= 1;
            if L.masks[rest] != 0 { L.masks[live] = L.masks[rest]; }
        }
        if !laneCheck(L, n, p.inner.goes) || !laneCheck(L, n, p.inner.entry) { return false; }
        L.uses[p.inner.goes] += 1;
    }
    for turn in p.turns[..] {
        let next = if turn.even { turn.kept } else { turn.next };
        if next != 0 && (!laneCheck(L, n, next) || !laneCheck(L, n, turn.seed)) { return false; }
    }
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
// The engines make a vector constant anew each time, which takes longer than
// most operations. So the groups find their constants in locals, which are set
// before the first loop.
struct LaneValue { words: u32[4], local: u32 }
fn laneHeld(g: Generator&, f: Fn&, L: Lanes&, words: u32[4]) {
    let plain = words[0] == words[1] && words[0] == words[2] && words[0] == words[3] && (words[0] == 0 || words[0] == 0xffffffff);
    if plain { v128Const4(g, words[0]); return; }
    for value in L.values[..] {
        if value.words[0] == words[0] && value.words[1] == words[1] && value.words[2] == words[2] && value.words[3] == words[3] { lget(g, value.local); return; }
    }
    L.values.push(LaneValue { words: words, local: local(g, f, VT_v128) });
    lget(g, L.values[L.values.len - 1].local);
}
fn laneValue(g: Generator&, f: Fn&, L: Lanes&, width: u32, value: u64) {
    var lo = (value & 0xffffffff) as u32;
    var hi = (value >> 32) as u32;
    if width < 8 {
        if width == 1 { lo = (lo & 255) * 0x01010101; }
        if width == 2 { lo = (lo & 65535) * 0x00010001; }
        hi = lo;
    }
    laneHeld(g, f, L, [lo, hi, lo, hi]);
}
// Set the constants at `at`, before the code that uses them.
fn laneValues(g: Generator&, L: const Lanes&, at: i64) {
    let end = g.s.code.len;
    for value in L.values[..] {
        v128ConstWords(g, value.words[0], value.words[1], value.words[2], value.words[3]);
        lset(g, value.local);
    }
    let size = g.s.code.len - end;
    if size == 0 { return; }
    var moved: u8[>..] = [];
    moved.append(g.s.code[end..]);
    var k = end - 1;
    while k >= at { g.s.code[k + size] = g.s.code[k]; k -= 1; }
    for b, i in moved[..] { g.s.code[at + i] = b; }
}
fn laneSplat(g: Generator&, t: Ty) {
    if t == wasmty::f32_ { simdOp(g, SIMD_f32x4_splat); }
    else if t == wasmty::f64_ { simdOp(g, SIMD_f64x2_splat); }
    else {
        let width = laneBytes(t);
        simdOp(g, if width == 1 { SIMD_i8x16_splat } else if width == 2 { SIMD_i16x8_splat } else if width == 4 { SIMD_i32x4_splat } else { SIMD_i64x2_splat });
    }
}
fn laneKeep(g: Generator&, f: Fn&, L: Lanes&, at: i64) {
    if L.kept[at] == 0 { L.kept[at] = local(g, f, VT_v128); }
    L.stamp[at] = L.group;
    ltee(g, L.kept[at]);
}
// Leave part `part` of a word on the stack, in lanes of `width` bytes.
recursive fn lanePart(g: Generator&, f: Fn&, L: Lanes&, n: const three::Net&, id: u32, width: u32, part: u32) {
    let w .= n.words[id];
    let boolean = w.ty == wasmty::boolean;
    let native: u32 = if boolean { L.masks[id] as u32 } else { laneBytes(w.ty) };
    if L.held[id] != three::missing && (L.fixed[id] && (boolean || native == width) || L.line[id] && native == width) {
        lget(g, L.held[id]);
        if L.line[id] && part != 0 {
            laneValue(g, f, L, width, L.slope[id] * ((part * (16 / width)) as u64));
            simdOp(g, SIMD_i8x16_add + 32 * laneLog(width));
        }
        return;
    }
    if L.slots[id] >= 0 && native == width { lget(g, L.loads[(L.slots[id] as i64) * 16 + part]); return; }
    if L.reg[id] >= 0 && native == width { lget(g, L.regs[(L.reg[id] as i64) * 16 + part]); return; }
    if L.chain[id] >= 0 && native == width { lget(g, L.chains[L.chain[id]].parts[L.place * laneParts(L, width) + part]); return; }
    let at = (id as i64) * 64 + (laneLog(width) * 16 + part);
    // What the lanes had ahead of the loop inside is still there, unless it is a word of that loop.
    if L.stamp[at] == L.group || (L.before != 0 && L.stamp[at] == L.before && !L.turning[id]) { lget(g, L.kept[at]); return; }
    if L.table[id] >= 0 && !L.fixed[id] && native != 1 { lanePart(g, f, L, n, L.tables[L.table[id]].byte, width, part); return; }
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
    simdOp(g, if scan.op == core::Op.add { SIMD_i8x16_add + 32 * laneLog(scan.width) } else if scan.op == core::Op.bit_xor || scan.op == core::Op.not_equal { SIMD_v128_xor } else { SIMD_v128_or });
}
// Compute the value of a carry before each step of a group.
recursive fn laneScanGroup(g: Generator&, f: Fn&, L: Lanes&, n: const three::Net&, scan: LaneScan) {
    if scan.op == core::Op.none { laneLast(g, f, L, n, scan); return; }
    let sum = local(g, f, VT_v128);
    for part in 0..laneParts(L, scan.width) {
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
        laneSpread(g, sum, scan.width);
        laneScanOp(g, scan);
        lset(g, scan.run);
    }
}
// Compute what a carry was last set to before each step of a group.
recursive fn laneLast(g: Generator&, f: Fn&, L: Lanes&, n: const three::Net&, scan: LaneScan) {
    let width = scan.width;
    let value = local(g, f, VT_v128);
    for part in 0..laneParts(L, width) {
        lanePart(g, f, L, n, scan.delta, width, part);
        lset(g, value);
        if scan.test != 0 {
            let set = local(g, f, VT_v128);
            lanePart(g, f, L, n, scan.test, width, part);
            ltee(g, set);
            // Mostly every step sets it.
            simdOp(g, SIMD_i8x16_all_true);
            op(g, OP_i32_eqz);
            let some = open(g, f, OP_if_);
            var span = width;
            while span < 16 {
                // A lane without a value takes the one below it, if that has one.
                lget(g, value); laneShiftUp(g, value, span); lget(g, set); simdOp(g, SIMD_v128_bitselect); lset(g, value);
                lget(g, set); laneShiftUp(g, set, span); simdOp(g, SIMD_v128_or); lset(g, set);
                span *= 2;
            }
            lget(g, value);
            laneSpread(g, scan.run, width);
            lget(g, set); simdOp(g, SIMD_v128_bitselect); lset(g, value);
            popCheckedArraysAt(f, some);
            close(g, f);
        }
        lget(g, scan.run); lget(g, value);
        simdOp(g, SIMD_i8x16_shuffle);
        for k in 0..16 { op(g, (16 - width + (k as u32)) as u8); }
        laneKeep(g, f, L, (scan.word as i64) * 64 + (laneLog(width) * 16 + part));
        op(g, OP_drop);
        lget(g, value); lset(g, scan.run);
    }
}
// The last lane of a vector in every lane.
fn laneSpread(g: Generator&, vector: u32, width: u32) {
    lget(g, vector); lget(g, vector);
    simdOp(g, SIMD_i8x16_shuffle);
    for k in 0..16 { op(g, (16 - width + (k as u32) % width) as u8); }
}
// Move every lane up by so many bytes, with zeros below.
fn laneShiftUp(g: Generator&, vector: u32, bytes: u32) {
    v128Const4(g, 0);
    lget(g, vector);
    simdOp(g, SIMD_i8x16_shuffle);
    for k in 0..16 { op(g, (16 - bytes + (k as u32)) as u8); }
}
fn laneKeepNew(g: Generator&, f: Fn&, L: Lanes&, n: const three::Net&, id: u32, width: u32, part: u32) {
    let at = (id as i64) * 64 + (laneLog(width) * 16 + part);
    if L.held[id] == three::missing && L.stamp[at] != L.group { laneKeep(g, f, L, at); }
}
// Narrow a word with the unsigned saturating instructions. They keep a value
// that fits, so clear the bits above the target first, unless none can be set.
recursive fn laneShrink(g: Generator&, f: Fn&, L: Lanes&, n: const three::Net&, id: u32, width: u32, part: u32, target: u32) {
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
        laneValue(g, f, L, width, three::widthMask(target * 8));
        simdOp(g, SIMD_v128_and);
    }
}
fn laneCanon32(g: Generator&, f: Fn&, L: const Lanes&, wanted: bool) {
    if wanted { canonicalizeF32x4(g, f, L.nan32); }
}
fn laneCanon64(g: Generator&, f: Fn&, L: const Lanes&, wanted: bool) {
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
// Sixteen bytes as a constant.
fn laneBytesValue(g: Generator&, f: Fn&, L: Lanes&, from: const u8[:]) {
    var words: u32[4] = [0; 4];
    for k in 0..16 { words[k / 4] |= (from[k] as u32) << ((k % 4) * 8); }
    laneHeld(g, f, L, words);
}
recursive fn laneLookup(g: Generator&, f: Fn&, L: Lanes&, n: const three::Net&, table: LaneTable, part: u32) {
    if table.form == LaneLookup.same {
        lanePart(g, f, L, n, table.from, 1, part); v128Const4(g, 0xffffffff);
        simdOp(g, laneCompareOp(core::Op.equal, wasmty::u8_));
        return;
    }
    if table.form == LaneLookup.blocks {
        for row in 0..table.blocks {
            laneBytesValue(g, f, L, table.at[(row * 16)..(row * 16 + 16)]);
            lanePart(g, f, L, n, table.from, 1, part);
            let first = (table.first + row * 16) & 255;
            if first != 0 { laneValue(g, f, L, 1, first); simdOp(g, SIMD_i8x16_sub); }
            // A lane is zero if its index is not less than sixteen.
            simdOp(g, LANE_swizzle);
            if row != 0 { simdOp(g, SIMD_v128_or); }
        }
    } else if table.form == LaneLookup.keys {
        let place = local(g, f, VT_v128);
        lanePart(g, f, L, n, table.from, 1, part);
        if table.shift != 0 {
            lanePart(g, f, L, n, table.from, 1, part); i32Const(g, table.shift); simdOp(g, SIMD_i8x16_shr_u);
            simdOp(g, SIMD_v128_xor);
        }
        laneValue(g, f, L, 1, 15); simdOp(g, SIMD_v128_and); lset(g, place);
        laneBytesValue(g, f, L, table.at[..16]); lget(g, place); simdOp(g, LANE_swizzle);
        laneBytesValue(g, f, L, table.keys[..]); lget(g, place); simdOp(g, LANE_swizzle);
        lanePart(g, f, L, n, table.from, 1, part); simdOp(g, laneCompareOp(core::Op.equal, wasmty::u8_));
        simdOp(g, SIMD_v128_and);
    } else {
        laneBytesValue(g, f, L, table.at[..16]);
        lanePart(g, f, L, n, table.from, 1, part); laneValue(g, f, L, 1, 15); simdOp(g, SIMD_v128_and);
        simdOp(g, LANE_swizzle);
        laneBytesValue(g, f, L, table.keys[..]);
        lanePart(g, f, L, n, table.from, 1, part); i32Const(g, 4); simdOp(g, SIMD_i8x16_shr_u);
        simdOp(g, LANE_swizzle);
        simdOp(g, SIMD_v128_and);
        v128Const4(g, 0);
        // A test for the other bytes needs no second constant.
        let turned = table.first == 255 && table.rest == 255;
        simdOp(g, laneCompareOp(if turned { core::Op.equal } else { core::Op.not_equal }, wasmty::u8_));
        if turned { return; }
        if table.first != 255 { laneValue(g, f, L, 1, table.first); simdOp(g, SIMD_v128_and); }
    }
    if table.rest != 0 { laneValue(g, f, L, 1, table.rest); simdOp(g, SIMD_v128_xor); }
}
fn laneTwo(n: const three::Net&, id: u32) -> bool {
    let w .= n.words[id];
    return w.form == three::Form.literal && (if w.ty == wasmty::f32_ { w.a == 0x40000000 } else { w.ty == wasmty::f64_ && w.a == 0 && w.b == 0x40000000 });
}
recursive fn laneWord(g: Generator&, f: Fn&, L: Lanes&, n: const three::Net&, id: u32, part: u32) {
    let w .= n.words[id];
    let boolean = w.ty == wasmty::boolean;
    let width: u32 = if boolean { L.masks[id] as u32 } else { laneBytes(w.ty) };
    if !L.fixed[id] && L.table[id] >= 0 { laneLookup(g, f, L, n, L.tables[L.table[id]], part); return; }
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
        // A mask is minus one in the lanes that count.
        let more .= n.words[w.b];
        if more.form == three::Form.operation && more.op == core::Op.add && more.a == w.c && three::isLiteral(n, more.b) && !three::isFloat(w.ty) && three::literalU64(n, more.b) == 1 {
            lanePart(g, f, L, n, w.c, width, part);
            lanePart(g, f, L, n, w.a, width, part);
            simdOp(g, 32 * laneLog(width) + SIMD_i8x16_sub);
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
        if w.op == core::Op.and_ {
            for side in [w.b, w.a] {
                let not .= n.words[side];
                if not.form != three::Form.operation || not.op != core::Op.not_ || L.uses[side] > 1 || L.fixed[side] || L.table[side] >= 0 { continue; }
                lanePart(g, f, L, n, if side == w.b { w.a } else { w.b }, width, part);
                lanePart(g, f, L, n, not.a, width, part);
                simdOp(g, SIMD_v128_andnot);
                return;
            }
        }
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
            if flip { laneValue(g, f, L, 8, (1 as u64) << 63); simdOp(g, SIMD_v128_xor); }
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
                    laneValue(g, f, L, 2, 255);
                    simdOp(g, SIMD_v128_and);
                }
                simdOp(g, LANE_narrow_u);
                return;
            }
        },
        _ => {},
    }
    var twice: u32 = 0;
    if float && w.op == core::Op.mul { twice = if laneTwo(n, w.b) { w.a } else if laneTwo(n, w.a) { w.b } else { 0 }; }
    lanePart(g, f, L, n, if twice != 0 { twice } else { w.a }, size, part);
    if twice != 0 {
        // A sum with itself keeps the product free for the others.
        let same = local(g, f, VT_v128);
        ltee(g, same); lget(g, same);
    } else if w.b != 0 { lanePart(g, f, L, n, w.b, size, part); }
    if float {
        simdOp(g, laneFloatOp(if twice != 0 { core::Op.add } else { w.op }, size == 8));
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
fn laneHalf(g: Generator&, f: Fn&, L: Lanes&, n: const three::Net&, id: u32, part: u32) {
    lanePart(g, f, L, n, id, 4, part / 2);
    if (part & 1) == 0 { return; }
    lanePart(g, f, L, n, id, 4, part / 2);
    emitI32x4Shuffle(g, 2, 3, 2, 3);
}
fn laneConvert(g: Generator&, f: Fn&, L: Lanes&, n: const three::Net&, id: u32, part: u32) {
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
    // Without a step it stays as it is.
    some: bool = false,
    // A float that stays finite has no NaN to make canonical.
    finite: bool = false,
    // Each step puts a bit or a byte in a place of its own, `pitch` bits after
    // the one before. `shift` is the place, and `base` has it for the group.
    pitch: u32 = 0, shift: u32 = 0, base: u32 = 0,
    first: u32 = 0, accs: u32 = 0
}
// One scalar of a carry. `set` is a value that every step gives it again.
struct LaneCarry { at: i64, word: u32, local: u32, ty: Ty, slope: u64 = 0, moves: bool = false, set: u32 = 0, chain: bool = false, times: u64 = 0, plus: u64 = 0, next: u32 = 0 }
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
    if w.form == three::Form.operation && w.op == core::Op.not_ {
        if op != core::Op.none && op != core::Op.not_equal { return 0; }
        op = core::Op.not_equal;
        let inner = laneDelta(n, w.a, carry, on, op, depth + 1);
        return if inner == 0 { 0 } else { three::operation(n, core::Op.not_, w.ty, inner) };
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
        not_equal => { if w.ty != wasmty::boolean { return 0; } },
        sub => { if on[w.b] { return 0; } want = core::Op.add; },
        _ => { return 0; },
    }
    if on[w.a] == on[w.b] || (op != core::Op.none && op != want) { return 0; }
    op = want;
    let inner = laneDelta(n, if on[w.a] { w.a } else { w.b }, carry, on, op, depth + 1);
    if inner == 0 { return 0; }
    return three::operation(n, w.op, w.ty, inner, if on[w.a] { w.b } else { w.a });
}
// Whether a word has the same value on every step.
recursive fn laneSteady(n: const three::Net&, p: const ThreePlan&, id: u32, moving: const u32[:], depth: u32 = 0) -> bool {
    let w .= n.words[id];
    if id == 0 || w.form == three::Form.literal { return true; }
    if w.form == three::Form.input {
        for other in moving { if other == id { return false; } }
        for stream in p.streams[..] { if stream.length == id { return true; } }
        return w.a != three::missing;
    }
    return depth < 24 && (w.form == three::Form.operation || w.form == three::Form.choose) && laneSteady(n, p, w.a, moving, depth + 1) &&
        laneSteady(n, p, w.b, moving, depth + 1) && laneSteady(n, p, w.c, moving, depth + 1);
}
// The carry and its limit if `id` tests whether a loop is at its end, and the
// other reasons to leave at that place. `turned` asks for the opposite of `id`.
recursive fn laneGuard(n: three::Net&, p: const ThreePlan&, id: u32, moving: const u32[:], turned: bool = false, depth: u32 = 0) -> u32, u32, u32 {
    let w = n.words[id];
    if w.form != three::Form.operation || depth > 12 { return 0, 0, 0; }
    if w.op == core::Op.not_ { return laneGuard(n, p, w.a, moving, !turned, depth + 1); }
    if w.op == (if turned { core::Op.and_ } else { core::Op.or_ }) && w.ty == wasmty::boolean {
        for side in 0..2 {
            let other = if side == 0 { w.b } else { w.a };
            let at, limit, rest = laneGuard(n, p, if side == 0 { w.a } else { w.b }, moving, turned, depth + 1);
            if at != 0 { return at, limit, threeOr(n, p, rest, if turned { three::mux(n, other, p.no, p.yes) } else { other }); }
        }
        return 0, 0, 0;
    }
    if w.b == 0 || n.words[w.a].ty != wasmty::u32_ { return 0, 0, 0; }
    var at = w.a;
    var limit = w.b;
    match w.op {
        greater_equal => { if turned { return 0, 0, 0; } },
        less => { if !turned { return 0, 0, 0; } },
        less_equal => { if turned { return 0, 0, 0; } at = w.b; limit = w.a; },
        greater => { if !turned { return 0, 0, 0; } at = w.b; limit = w.a; },
        equal => { if turned { return 0, 0, 0; } },
        not_equal => { if !turned { return 0, 0, 0; } },
        _ => { return 0, 0, 0; },
    }
    for _ in 0..2 {
        for other in moving { if other == at && laneSteady(n, p, limit, moving) { return at, limit, p.no; } }
        if w.op != core::Op.equal && w.op != core::Op.not_equal { break; }
        let swapped = at; at = limit; limit = swapped;
    }
    return 0, 0, 0;
}
// The steps on which a carry gets another value, and that value.
recursive fn laneSet(n: three::Net&, id: u32, carry: u32, on: const bool[:], yes: u32, no: u32, depth: u32 = 0) -> u32, u32, bool {
    if id == carry { return no, 0, true; }
    if id >= on.len || !on[id] { return yes, id, true; }
    let w = n.words[id];
    if depth > 12 || w.form != three::Form.choose || on[w.a] { return 0, 0, false; }
    let a, x, first = laneSet(n, w.b, carry, on, yes, no, depth + 1);
    let b, y, second = laneSet(n, w.c, carry, on, yes, no, depth + 1);
    if !first || !second { return 0, 0, false; }
    return three::mux(n, w.a, a, b), if x == 0 { y } else if y == 0 { x } else { three::mux(n, w.a, x, y) }, true;
}
// Find the words that depend on nothing but one byte, and list their values if
// a lookup costs less than the word.
fn laneTables(n: three::Net&, bytes: const u32[:], stop: u32, tables: LaneTable[>..]&, words: u32[>..]&) {
    if bytes.len == 0 || n.broken || n.words.len > lane_words { return; }
    // Each wire has a value for every byte. No byte is 0, and more than one is `missing`.
    var from: u32[>..] = [];
    var truth: u64[>..] = [];
    for v, at in n.cells[..] {
        from.push(if at < 2 { 0 } else { three::missing });
        for _ in 0..4 { truth.push(if at == 1 { ~(0 as u64) } else { 0 }); }
    }
    for id in bytes {
        for k in 0..8 {
            let at = n.words[id].bits[k] as i64;
            from[at] = id;
            for part in 0..4 {
                var bits: u64 = 0;
                for v in 0..64 { if (((part * 64 + v) >> k) & 1) != 0 { bits |= (1 as u64) << v; } }
                truth[at * 4 + part] = bits;
            }
        }
    }
    for v, at in n.cells[..] {
        if at < 2 || v.gate != three::Gate.case_ { continue; }
        var only: u32 = 0;
        for side in [v.a, v.b, v.c] {
            let other = from[side];
            if other != 0 { only = if only == 0 || only == other { other } else { three::missing }; }
        }
        from[at] = only;
        if only == three::missing { continue; }
        for part in 0..4 {
            let test = truth[(v.a as i64) * 4 + part];
            truth[at * 4 + part] = (test & truth[(v.b as i64) * 4 + part]) | (~test & truth[(v.c as i64) * 4 + part]);
        }
    }
    let count = n.words.len;
    // No value matters on a step that the lanes leave to the scalar loop.
    let ends = if stop == 0 { 0 } else { n.words[stop].bits[0] };
    let ending = if ends < 2 { 0 } else { from[ends] };
    for id in 1..count {
        let w = n.words[id];
        if (w.form != three::Form.operation && w.form != three::Form.choose) || three::isFloat(w.ty) { continue; }
        var only: u32 = 0;
        for k in 0..three::width(w.ty) {
            let other = from[w.bits[k]];
            if other == 0 && (k < 8 || w.bits[k] == 0) { continue; }
            only = if k < 8 && (only == 0 || only == other) { other } else { three::missing };
            if only == three::missing { break; }
        }
        if only == 0 || only == three::missing { continue; }
        let boolean = w.ty == wasmty::boolean;
        var values: u8[256] = [0; 256];
        for v in 0..256 {
            for k in 0..min(8, three::width(w.ty)) {
                if ((truth[(w.bits[k] as i64) * 4 + v / 64] >> (v % 64)) & 1) != 0 { values[v] |= if boolean { 255 } else { (1 << k) as u8 }; }
            }
        }
        var marked = !boolean && only == ending;
        if marked {
            for v in 0..256 {
                let leaves = ((truth[(ends as i64) * 4 + v / 64] >> (v % 64)) & 1) != 0;
                if leaves { values[v] = 255; }
                else if values[v] == 255 { marked = false; }
            }
        }
        // The bytes at either end mostly have the value of all the others.
        var found = LaneTable { from: only, byte: id as u32, cost: three::missing };
        for rest in [values[255], values[0]] { laneTable(found, values, rest); }
        if found.cost == three::missing { continue; }
        var seen: u32[>..] = [only];
        if laneCost(n, id as u32, seen) <= found.cost { continue; }
        found.ends = marked;
        words.push(id as u32);
        if laneBytes(w.ty) != 1 { found.byte = three::input(n, wasmty::u8_, three::missing); }
        tables.push(found);
    }
}
// Keep the cheapest lookup of these values.
fn laneTable(found: LaneTable&, values: const u8[256]&, rest: u8) {
    var others: u8[>..] = [];
    var single = true;
    for v in 0..256 {
        if values[v] == rest { continue; }
        others.push(v as u8);
        if values[v] != values[others[0]] { single = false; }
    }
    if others.len == 0 { return; }
    let more: u32 = if rest == 0 { 0 } else { 1 };
    let first = others[0] as u32;
    let last = others[others.len - 1] as u32;
    let blocks = (last - first) / 16 + 1;
    if blocks <= 4 && 3 * blocks + more < found.cost {
        found = LaneTable { from: found.from, byte: found.byte, cost: 3 * blocks + more, rest: rest, blocks: blocks, first: if last < 16 { 0 } else { first } };
        for k in 0..(blocks * 16) {
            let v = found.first + k;
            found.at[k] = if v > 255 { 0 } else { values[v] ^ rest };
        }
    }
    if others.len <= 16 {
        for shift in 0..8 {
            let cost: u32 = 6 + more + (if shift == 0 { 0 } else { 3 });
            if cost >= found.cost { continue; }
            var keyed = LaneTable { from: found.from, byte: found.byte, cost: cost, rest: rest, form: LaneLookup.keys, shift: shift as u32 };
            var apart = true;
            for v in others[..] {
                let place = ((if shift == 0 { v } else { v ^ (v >> shift) }) & 15) as i64;
                // An entry without a key is zero.
                if keyed.at[place] != 0 { apart = false; }
                keyed.at[place] = values[v] ^ rest;
                keyed.keys[place] = v;
            }
            if apart { found = keyed; }
        }
    }
    let value = values[others[0]] ^ rest;
    let cost: u32 = 7 + (if value == 255 { 0 } else { 1 + more });
    if single && cost < found.cost {
        // Bytes with the same lower bits in use share a class.
        var rows: u32[16] = [0; 16];
        for v in others[..] { rows[v >> 4] |= (1 as u32) << (v & 15); }
        var classed = LaneTable { from: found.from, byte: found.byte, cost: cost, rest: rest, form: LaneLookup.classes, first: value };
        var classes: u32 = 0;
        for upper in 0..16 {
            if rows[upper] == 0 { continue; }
            for earlier in 0..upper { if rows[earlier] == rows[upper] { classed.keys[upper] = classed.keys[earlier]; } }
            if classed.keys[upper] != 0 { continue; }
            if classes == 8 { return; }
            classed.keys[upper] = ((1 as u32) << classes) as u8;
            for lower in 0..16 { if ((rows[upper] >> lower) & 1) != 0 { classed.at[lower] |= classed.keys[upper]; } }
            classes += 1;
        }
        found = classed;
    }
}
// The number of operations on vectors, for each one of bytes.
recursive fn laneCost(n: const three::Net&, id: u32, seen: u32[>..]&) -> u32 {
    let w .= n.words[id];
    if id == 0 || (w.form != three::Form.operation && w.form != three::Form.choose) { return 0; }
    for other in seen[..] { if other == id { return 0; } }
    if seen.len > 64 { return 64; }
    seen.push(id);
    var cost = laneBytes(if w.form == three::Form.operation { n.words[w.a].ty } else { w.ty });
    if w.op == core::Op.mul && cost == 1 { cost = 7; }
    cost += laneCost(n, w.a, seen);
    cost += laneCost(n, w.b, seen);
    return cost + laneCost(n, w.c, seen);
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
// How far a shift count moves on each step, and if it is a multiple of eight.
// Only its lowest bits count, which a conversion keeps.
recursive fn lanePitch(n: const three::Net&, p: const ThreePlan&, id: u32, counter: u32, states: const LaneCarry[:], moving: const u32[:], depth: u32 = 0) -> u64, bool, bool {
    if id == counter { return 1, false, true; }
    if three::isLiteral(n, id) { return 0, (three::literalU64(n, id) & 7) == 0, true; }
    for state in states { if state.word == id && state.slope != 0 { return state.slope, false, true; } }
    let w .= n.words[id];
    if depth < 12 && w.form == three::Form.operation && !three::isFloat(n.words[w.a].ty) {
        let literal = w.b != 0 && three::isLiteral(n, w.b);
        let value = if literal { three::literalU64(n, w.b) } else { 0 };
        let a, whole, known = lanePitch(n, p, w.a, counter, states, moving, depth + 1);
        if known {
            if w.op == core::Op.numeric_convert { return a, whole, true; }
            if w.op == core::Op.mul && literal { return a * value, whole || (value & 7) == 0, true; }
            if w.op == core::Op.shift_left && literal && value < 32 { return a << value, whole || value >= 3, true; }
            if w.op == core::Op.add || w.op == core::Op.sub {
                let b, even, steady = lanePitch(n, p, w.b, counter, states, moving, depth + 1);
                if steady { return if w.op == core::Op.add { a + b } else { a - b }, whole && even, true; }
            }
        }
    }
    return 0, false, laneSteady(n, p, id, moving);
}
// The value that a step shifts to its place, and the shift count.
recursive fn lanePlaced(n: three::Net&, p: const ThreePlan&, id: u32, test: u32, depth: u32 = 0) -> u32, u32, u32 {
    let w = n.words[id];
    if w.form == three::Form.operation && w.op == core::Op.shift_left { return w.a, test, w.b; }
    if depth > 12 || w.form != three::Form.choose { return 0, 0, 0; }
    if three::isLitZero(n, w.c) { return lanePlaced(n, p, w.b, threeAnd(n, p, test, w.a), depth + 1); }
    if three::isLitZero(n, w.b) { return lanePlaced(n, p, w.c, threeAnd(n, p, test, three::mux(n, w.a, p.no, p.yes)), depth + 1); }
    return 0, 0, 0;
}
// The bit or the byte of each step, if the shifts set them side by side.
fn lanePacked(n: three::Net&, p: const ThreePlan&, id: u32, counter: u32, states: const LaneCarry[:], moving: const u32[:]) -> u32, u32, u32 {
    let value, test, shift = lanePlaced(n, p, id, p.yes);
    if value == 0 || test == 0 { return 0, 0, 0; }
    let pitch, whole, known = lanePitch(n, p, shift, counter, states, moving);
    if !known || !(pitch == 1 || (pitch == 8 && whole)) { return 0, 0, 0; }
    let w = n.words[value];
    for k in (pitch as i64)..(three::width(w.ty) as i64) { if w.bits[k] != 0 { return 0, 0, 0; } }
    var leaves: u32 = 0;
    let byte = laneNarrowed(n, value, wasmty::u8_, leaves);
    if pitch == 8 {
        if byte == 0 { return 0, 0, 0; }
        return if test == p.yes { byte } else { three::mux(n, test, byte, laneLiteral(n, wasmty::u8_, 0)) }, shift, 8;
    }
    if three::isLitOne(n, value) { return test, shift, 1; }
    let small = if byte == 0 { value } else { byte };
    let some = three::operation(n, core::Op.not_equal, wasmty::boolean, small, laneLiteral(n, n.words[small].ty, 0));
    return if some == 0 { 0 } else { threeAnd(n, p, test, some) }, shift, 1;
}
// Leave the loop to the scalar code, and say why in the allocation report.
fn laneDecline(g: const Generator&, f: Fn&, p: const ThreePlan&, n: const three::Net&, id: u32, why: Chars) -> bool, bool, Error {
    threeReport(g, f, id, "scalar", if p.reason.len != 0 { p.reason } else { why }, p, n);
    return false, false, Error.none;
}
fn laneIntOp(op: core::Op, wide: bool) -> u8 {
    match op {
        add => { return if wide { OP_i64_add } else { OP_i32_add }; },
        bit_xor, not_equal => { return if wide { OP_i64_xor } else { OP_i32_xor }; },
        bit_or, or_ => { return if wide { OP_i64_or } else { OP_i32_or }; },
        _ => { return if wide { OP_i64_and } else { OP_i32_and }; },
    }
}
fn laneSumOp(g: Generator&, sum: LaneSum) {
    let bank = 32 * laneLog(sum.width);
    match sum.op {
        add => { simdOp(g, SIMD_i8x16_add + bank); },
        bit_xor, not_equal => { simdOp(g, SIMD_v128_xor); },
        bit_or, or_ => { simdOp(g, SIMD_v128_or); },
        bit_and, and_ => { simdOp(g, SIMD_v128_and); },
        min => { simdOp(g, THREE_SIMD_i8x16_min_s + bank + (if sum.unsigned { 1 } else { 0 })); },
        max => { simdOp(g, THREE_SIMD_i8x16_max_s + bank + (if sum.unsigned { 1 } else { 0 })); },
        _ => { assert(false); },
    }
}
// Add one group of values to the accumulators of a carry.
fn laneAccumulate(g: Generator&, f: Fn&, L: Lanes&, n: const three::Net&, sum: LaneSum, accs: const u32[:], group: u32) {
    let w .= n.words[sum.delta];
    if three::isFloat(sum.ty) {
        let wide = sum.width == 8;
        let vector = local(g, f, VT_v128);
        for part in 0..laneParts(L, sum.width) {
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
    let parts = laneParts(L, from);
    let counts = sum.op == core::Op.add && from == sum.width && L.table[sum.delta] < 0 && w.form == three::Form.choose && three::isLitOne(n, w.b) && three::isLitZero(n, w.c);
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
// Move the bits or bytes of one group to their places. Places past the end
// of the carry start again at its first bit, like the shifts. Of a group at
// the end, only the first `some` steps count.
fn lanePlaces(g: Generator&, f: Fn&, L: Lanes&, n: const three::Net&, sum: LaneSum, some: u32 = three::missing) {
    let wide = three::isWide(sum.ty);
    lget(g, sum.local);
    if sum.pitch == 1 {
        let width: u32 = if L.masks[sum.delta] == 0 { 16 / L.steps } else { L.masks[sum.delta] as u32 };
        for part in 0..(L.steps * width / 16) {
            lanePart(g, f, L, n, sum.delta, width, part);
            simdOp(g, LANE_i8_bitmask + 32 * laneLog(width));
            if part != 0 { i32Const(g, part * 16 / width); op(g, OP_i32_shl); op(g, OP_i32_or); }
        }
        if some != three::missing {
            i32Const(g, ~(0 as u32)); lget(g, some); op(g, OP_i32_shl); i32Const(g, ~(0 as u32)); op(g, OP_i32_xor); op(g, OP_i32_and);
        }
        if wide { op(g, OP_i64_extend_i32_u); }
    } else {
        let vector = local(g, f, VT_v128);
        lanePart(g, f, L, n, sum.delta, 1, 0);
        if some != three::missing {
            laneHeld(g, f, L, [0x03020100, 0x07060504, 0x0b0a0908, 0x0f0e0d0c]);
            lget(g, some); simdOp(g, SIMD_i8x16_splat); simdOp(g, SIMD_i8x16_lt_u); simdOp(g, SIMD_v128_and);
        }
        lset(g, vector);
        var span: u32 = 8;
        while span >= laneBytes(sum.ty) {
            lget(g, vector); lget(g, vector); lget(g, vector); laneShuffle(g, span, true); laneSumOp(g, sum); lset(g, vector);
            span /= 2;
        }
        lget(g, vector);
        laneExtract(g, laneBytes(sum.ty));
    }
    lget(g, sum.base); op(g, if wide { OP_i64_rotl } else { OP_i32_rotl });
    op(g, laneIntOp(sum.op, wide));
    lset(g, sum.local);
}
// Combine all accumulators with the scalar carry.
fn laneFinish(g: Generator&, f: Fn&, sum: LaneSum, accs: const u32[:]) {
    let all = accs[sum.first];
    for k in 1..sum.accs { lget(g, all); lget(g, accs[sum.first + k]); laneSumOp(g, sum); lset(g, all); }
    if sum.ty == wasmty::boolean {
        lget(g, sum.local);
        lget(g, all);
        if sum.op == core::Op.not_equal {
            // An odd number of steps turned it over.
            simdOp(g, LANE_i8_bitmask + 32 * laneLog(sum.width));
            op(g, OP_i32_popcnt); i32Const(g, 1); op(g, OP_i32_and);
        } else { simdOp(g, if sum.op == core::Op.or_ { SIMD_v128_any_true } else { SIMD_i8x16_all_true }); }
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
fn laneSeries(g: Generator&, f: Fn&, n: const three::Net&, sum: LaneSum, slope: u64, count: u32) {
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
fn laneSlopes(L: Lanes&, n: const three::Net&, p: const ThreePlan&, counter: u32, carries: const LaneCarry[:]) {
    for w, at in n.words[..] {
        L.fixed.push(false); L.line.push(false); L.slope.push(0); L.turning.push(false); L.reg.push(-1);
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
            // An element with one index for all steps is one value for all of them.
            for read, k in p.reads[..] {
                if read.item == at && (p.inner.id == 0 || k < p.inner.first || k >= p.inner.last) && !L.turning[read.index] { L.fixed[at] = L.fixed[read.index]; }
            }
            if p.inner.id == 0 { continue; }
            for turn in p.turns[..] { if turn.reg == at || turn.last == at { L.turning[at] = true; L.fixed[at] = turn.even && turn.reg == at; } }
            if p.inner.live == at { L.turning[at] = true; }
            for read in p.reads[p.inner.first..p.inner.last] {
                if read.item == at { L.fixed[at] = L.fixed[read.index]; L.turning[at] = L.fixed[at] || L.turning[read.index]; }
            }
            continue;
        }
        if w.form != three::Form.operation && w.form != three::Form.choose { continue; }
        L.turning[at] = L.turning[w.a] || (w.b != 0 && L.turning[w.b]) || (w.c != 0 && L.turning[w.c]);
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
// The next value of a carry as `carry * times + plus`.
recursive fn laneChainOf(n: const three::Net&, id: u32, carry: u32, depth: u32 = 0) -> u64, u64, bool {
    if id == carry { return 1, 0, true; }
    let w .= n.words[id];
    if three::isLiteral(n, id) { return 0, three::literalU64(n, id), true; }
    if depth > 8 || w.form != three::Form.operation || w.ty != n.words[carry].ty || w.ty == wasmty::boolean || three::isFloat(w.ty) || n.words[w.a].ty != w.ty { return 0, 0, false; }
    let a, b, left = laneChainOf(n, w.a, carry, depth + 1);
    if !left { return 0, 0, false; }
    if w.op == core::Op.neg { return 0 - a, 0 - b, true; }
    if w.b == 0 { return 0, 0, false; }
    let c, d, right = laneChainOf(n, w.b, carry, depth + 1);
    if !right { return 0, 0, false; }
    match w.op {
        add => { return a + c, b + d, true; },
        sub => { return a - c, b - d, true; },
        mul => { return a * d + b * c, b * d, a == 0 || c == 0; },
        shift_left => { let by = d & (three::width(w.ty) - 1); return a << by, b << by, c == 0; },
        _ => { return 0, 0, false; },
    }
}
// What `steps` steps of a chain do.
fn laneChainSteps(chain: LaneChain, steps: u32) -> u64, u64 {
    var times: u64 = 1;
    var plus: u64 = 0;
    for _ in 0..steps { plus = plus * chain.times + chain.plus; times *= chain.times; }
    return times, plus;
}
// A vector constant is slow to make, so the loop finds both in locals.
fn laneStride(g: Generator&, f: Fn&, chain: LaneChain&, steps: u32) {
    let width = laneBytes(chain.ty);
    let times, plus = laneChainSteps(chain, steps);
    if chain.by == 0 { chain.by = local(g, f, VT_v128); chain.more = local(g, f, VT_v128); }
    laneConst(g, width, times); lset(g, chain.by);
    laneConst(g, width, plus); lset(g, chain.more);
}
fn laneAdvance(g: Generator&, chain: LaneChain, from: u32, to: u32) {
    let width = laneBytes(chain.ty);
    lget(g, from);
    lget(g, chain.by);
    simdOp(g, SIMD_i16x8_mul - 32 + 32 * laneLog(width));
    lget(g, chain.more);
    simdOp(g, SIMD_i8x16_add + 32 * laneLog(width));
    lset(g, to);
}
fn lanePort(g: Generator&, f: Fn&, p: const ThreePlan&, ports: LanePort[>..]&, stream: u32, index: u32, offset: u32, ty: Ty, site: u32) -> u32, u32, bool {
    let from = p.streams[stream].source;
    var port = LanePort { stream: stream, start: from.start, index: index, column: -1, stride: 0 };
    var at = offset;
    if tagOf(g, from.ty) == wasmty::Tag.array {
        let direct = findDirectArrayBySlot(f, w(g, from, 0));
        if direct >= 0 && f.direct_arrays[direct].soa_idx >= 0 {
            let soa .= f.soa_arrays[f.direct_arrays[direct].soa_idx];
            for k in 0..(soa.field_count as i64) {
                let place, err = g.types.recordFieldByteOffset(soa.rec_ty, k);
                if err != Error.none || place != offset || soa.col_step[k] != laneBytes(ty) { continue; }
                port.column = k as i32;
                port.stride = soa.col_step[k];
                port.base = soa.col_base[k];
                port.length = f.direct_arrays[direct].len_local;
                at = 0;
            }
            if port.column < 0 { return 0, 0, false; }
        }
    }
    if port.column < 0 {
        let step, err = stride(g, f, g.types.node(from.ty).a, site);
        if err != Error.none { return 0, 0, false; }
        port.stride = step;
    }
    for old, k in ports[..] {
        if old.start == port.start && old.index == index && old.column == port.column { return k as u32, at, true; }
    }
    ports.push(port);
    return (ports.len - 1) as u32, at, true;
}
// Lanes of whole vectors can be moved into place. Others are read one by one.
fn laneWhole(port: LanePort, at: u32, width: u32) -> u32 {
    let count = port.stride / width;
    return if count <= 4 && port.stride % width == 0 && at % width == 0 { count } else { 0 };
}
// Whether field `k` of a stored record is the same function of the fields `k`
// of its sources as the first one is of theirs.
recursive fn laneSame(L: const Lanes&, n: const three::Net&, p: const ThreePlan&, strides: const u32[:], a: u32, b: u32, k: u32, count: u32, depth: u32 = 0) -> bool {
    if L.fixed[a] || L.fixed[b] { return a == b; }
    let x .= n.words[a];
    let y .= n.words[b];
    if depth > 24 || x.form != y.form || x.ty != y.ty { return false; }
    if x.form == three::Form.input {
        if L.slots[a] < 0 || L.slots[b] < 0 { return false; }
        let first = p.reads[L.slots[a]];
        let other = p.reads[L.slots[b]];
        let width = laneBytes(x.ty);
        return first.stream == other.stream && first.index == other.index && first.offset == 0 && other.offset == k * width && strides[first.stream] == count * width;
    }
    if (x.form != three::Form.operation && x.form != three::Form.choose) || x.op != y.op || (x.b == 0) != (y.b == 0) || (x.c == 0) != (y.c == 0) { return false; }
    return laneSame(L, n, p, strides, x.a, y.a, k, count, depth + 1) && (x.b == 0 || laneSame(L, n, p, strides, x.b, y.b, k, count, depth + 1)) &&
        (x.c == 0 || laneSame(L, n, p, strides, x.c, y.c, k, count, depth + 1));
}
// The number of fields in every stored record if they are all computed alike.
fn laneFields(L: const Lanes&, n: const three::Net&, p: const ThreePlan&, strides: const u32[:], stores: const ThreeStore[:], whole: u32) -> u32 {
    var count: u32 = 0;
    for store in stores {
        if store.offset != 0 { continue; }
        let width = laneBytes(store.elem);
        let step = if store.stream == three::missing { whole } else { strides[store.stream] };
        if step % width != 0 || step / width > 16 || step == width || (count != 0 && step / width != count) { return 1; }
        count = step / width;
        for k in 1..count {
            var found = false;
            for other in stores {
                if other.stream != store.stream || other.index != store.index || other.offset != k * width || other.elem != store.elem { continue; }
                found = laneSame(L, n, p, strides, store.value, other.value, k, count);
            }
            if !found { return 1; }
        }
    }
    return if count == 0 || (stores.len as u32) % count != 0 { 1 } else { count };
}
fn laneMem(g: Generator&, code: u32, width: u32, offset: u32, memory: u32) {
    if memory == 0 { simdMemOp(g, code, laneLog(width), offset); } else { simdMemOpMem(g, code, laneLog(width), offset, memory); }
}
// Pick lanes of two vectors, counted from the first lane of the first one.
fn laneMix(g: Generator&, width: u32, picks: const u32[16]&) {
    simdOp(g, SIMD_i8x16_shuffle);
    for lane in 0..(16 / width) { for k in 0..width { op(g, (picks[lane] * width + k) as u8); } }
}
fn laneRaw(g: Generator&, f: Fn&, L: Lanes&, port: LanePort, pi: u32, width: u32, base: u32, at: u32) {
    let slot = (pi as i64) * 64 + at;
    if L.raw_stamp[slot] == L.group { lget(g, L.raws[slot]); return; }
    if L.raws[slot] == 0 { L.raws[slot] = local(g, f, VT_v128); }
    L.raw_stamp[slot] = L.group;
    lget(g, port.cursor);
    laneMem(g, SIMD_v128_load, width, base + at * 16, port.memory);
    ltee(g, L.raws[slot]);
}
// Load part `part` of a field, whose records start `base` bytes after the cursor.
fn laneLoad(g: Generator&, f: Fn&, L: Lanes&, port: LanePort, pi: u32, at: u32, width: u32, base: u32, part: u32) {
    let lanes = 16 / width;
    let count = if L.fields > 1 { 1 } else { laneWhole(port, at, width) };
    if count == 1 { lget(g, port.cursor); laneMem(g, SIMD_v128_load, width, base + part * 16, port.memory); return; }
    if count == 0 {
        for lane in 0..lanes {
            let offset = base + (part * lanes + lane) * port.stride + at;
            if lane == 0 {
                lget(g, port.cursor);
                laneMem(g, if width == 8 { SIMD_v128_load64_zero } else if width == 4 { SIMD_v128_load32_zero } else { LANE_load8_splat + laneLog(width) }, width, offset, port.memory);
                continue;
            }
            let rest = local(g, f, VT_v128);
            lset(g, rest);
            lget(g, port.cursor);
            lget(g, rest);
            laneMem(g, LANE_load8_lane + laneLog(width), width, offset, port.memory);
            op(g, lane as u8);
        }
        return;
    }
    let first = at / width;
    let from = part * count;
    var picks: u32[16] = [0; 16];
    if count == 4 && lanes >= 4 {
        // Two lanes side by side come from one vector, so that each shuffle stays simple.
        for half in 0..2 {
            for lane in 0..lanes {
                let step = if lanes == 4 { lane / 2 } else { lane % (lanes / 2) };
                picks[lane] = step * 4 + first;
            }
            laneRaw(g, f, L, port, pi, width, base, from + (half as u32) * 2);
            laneRaw(g, f, L, port, pi, width, base, from + (half as u32) * 2 + 1);
            laneMix(g, width, picks);
        }
        for lane in 0..lanes { picks[lane] = if lanes == 4 { lane * 2 } else if lane < lanes / 2 { lane } else { lane + lanes / 2 }; }
        laneMix(g, width, picks);
        return;
    }
    // Take the lanes of one more vector at a time.
    var seen: u32 = 0;
    for raw in 0..count {
        var used = false;
        for lane in 0..lanes { if (lane * count + first) / lanes == raw { used = true; } }
        if !used { continue; }
        laneRaw(g, f, L, port, pi, width, base, from + raw);
        seen += 1;
        for lane in 0..lanes {
            let have = (lane * count + first) / lanes;
            let inside = (lane * count + first) % lanes;
            if seen == 1 { picks[lane] = if have == raw { inside } else { 0 }; }
            else if have == raw { picks[lane] = lanes + inside; }
            else if seen > 2 { picks[lane] = lane; }
        }
        if seen > 1 { laneMix(g, width, picks); }
    }
}
// Store all values of a group to one port.
fn laneStore(g: Generator&, f: Fn&, L: Lanes&, n: const three::Net&, stores: const ThreeStore[:], port: LanePort, pi: u32, base: u32) {
    var slots: u32[4] = [0; 4];
    var width: u32 = 0;
    var found: u32 = 0;
    var alike = true;
    for store, si in stores {
        if store.port != pi { continue; }
        if width == 0 { width = laneBytes(store.elem); }
        if laneBytes(store.elem) != width || store.at / width > 3 { alike = false; continue; }
        slots[store.at / width] = si as u32;
        found += 1;
    }
    let whole = L.fields == 1 && alike && found > 1 && found <= 4 && found * width == port.stride;
    let lanes = 16 / width;
    for store, si in stores {
        if store.port != pi || whole { continue; }
        let size = laneBytes(store.elem);
        for part in 0..laneParts(L, size) {
            let direct = L.fields > 1 || port.stride == size;
            if direct { lget(g, port.cursor); }
            laneStored(g, f, L, n, store, size, part);
            if direct { simdMemOp(g, SIMD_v128_store, laneLog(size), base + part * 16); continue; }
            let value = local(g, f, VT_v128);
            lset(g, value);
            for lane in 0..(16 / size) {
                lget(g, port.cursor);
                lget(g, value);
                simdLaneMemOp(g, LANE_store8_lane + laneLog(size), laneLog(size), base + (part * (16 / size) + lane) * port.stride + store.at, lane as u8);
            }
        }
    }
    if !whole { return; }
    var picks: u32[16] = [0; 16];
    for part in 0..laneParts(L, width) {
        var values: u32[4] = [0; 4];
        for k in 0..found {
            laneStored(g, f, L, n, stores[slots[k]], width, part);
            values[k] = local(g, f, VT_v128);
            lset(g, values[k]);
        }
        if found == 4 {
            // Pair the fields 0 and 2, and 1 and 3. Pairing those gives records.
            var pairs: u32[4] = [0; 4];
            for k in 0..4 {
                laneZip(g, width, values[k / 2], values[k / 2 + 2], (k & 1) != 0);
                pairs[k] = local(g, f, VT_v128);
                lset(g, pairs[k]);
            }
            for k in 0..4 {
                lget(g, port.cursor);
                laneZip(g, width, pairs[k / 2], pairs[k / 2 + 2], (k & 1) != 0);
                simdMemOp(g, SIMD_v128_store, laneLog(width), base + (part * 4 + (k as u32)) * 16);
            }
            continue;
        }
        for raw in 0..found {
            lget(g, port.cursor);
            if found == 2 { laneZip(g, width, values[0], values[1], raw == 1); }
            else {
                var seen: u32 = 0;
                for k in 0..3 {
                    var used = false;
                    for lane in 0..lanes { if (raw * lanes + lane) % 3 == k { used = true; } }
                    if !used { continue; }
                    seen += 1;
                    lget(g, values[k]);
                    for lane in 0..lanes {
                        let here = (raw * lanes + lane) / 3;
                        if (raw * lanes + lane) % 3 == k { picks[lane] = (if seen == 1 { 0 } else { lanes }) + here; }
                        else if seen == 1 { picks[lane] = 0; }
                        else if seen > 2 { picks[lane] = lane; }
                    }
                    if seen > 1 { laneMix(g, width, picks); }
                }
            }
            simdMemOp(g, SIMD_v128_store, laneLog(width), base + (part * found + raw) * 16);
        }
    }
}
fn laneStored(g: Generator&, f: Fn&, L: Lanes&, n: const three::Net&, store: ThreeStore, width: u32, part: u32) {
    lanePart(g, f, L, n, store.value, width, part);
    if store.elem == wasmty::boolean { laneValue(g, f, L, 1, 1); simdOp(g, SIMD_v128_and); }
}
// The lanes of the lower or the upper halves of two vectors, in turn.
fn laneZip(g: Generator&, width: u32, a: u32, b: u32, upper: bool) {
    var picks: u32[16] = [0; 16];
    let lanes = 16 / width;
    for lane in 0..lanes { picks[lane] = lane / 2 + (if upper { lanes / 2 } else { 0 }) + (if (lane & 1) != 0 { lanes } else { 0 }); }
    lget(g, a); lget(g, b);
    laneMix(g, width, picks);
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

// An in-place update of an array that the loop carries, anywhere in a step. A
// step that does not get here writes back the value that the element has.
recursive fn laneUpdate(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, depth: u32) -> u32 {
    let target = m.updateInfo(id);
    let path = m.updateSelectors(id);
    let binding = localRef(m, target.root);
    if p.base != 0 || p.updates == 16 || path.len == 0 || path[0].kind != core::UpdateKind.index || binding == 0 { return threeReject(p, id, "store-shape"); }
    let port = threeLocal(g, f, m, p, n, id, binding);
    if port == 0 || tagOf(g, n.words[port].ty) != wasmty::Tag.array || n.words[port].form != three::Form.input || n.words[port].b == 0 {
        return threeReject(p, id, "store-target");
    }
    var carried = false;
    for word in p.next[..] { if word == port { carried = true; } }
    if !carried && !p.records { return threeReject(p, id, "store-target"); }
    let array = Val { n.words[port].ty, n.words[port].a, n.words[port].b };
    let elem, offset, placed = threeStorePlace(g, m, g.types.node(array.ty).a, path[1..]);
    if !placed { return threeReject(p, id, "store-shape"); }
    let at = threeWalk(g, f, m, p, n, path[0].index, depth + 1);
    if p.reason.len != 0 || n.words[at].ty != wasmty::u32_ { return threeReject(p, id, "store-index"); }
    var stream = p.streams.len as u32;
    for existing, i in p.streams[..] { if existing.binding == port { stream = i as u32; } }
    if stream == p.streams.len {
        p.streams.push(ThreeStream { source: array, site: id, binding: port, length: three::input(n, wasmty::u32_, three::missing) });
    }
    for old in p.stores[..] { if old.stream == stream && old.index != at { return threeReject(p, id, "repeated-store"); } }
    if target.self_binding != 0 && uses(g, f, target.self_binding) != 0 {
        var first_leaf = true;
        var leaves: u32 = 0;
        let item = threeFlatRecordRead(g, f, m, p, n, stream, id, at, p.yes, 0, elem, offset, first_leaf, leaves, 0);
        if item == 0 { return threeReject(p, id, "store-value"); }
        threeBind(p, target.self_binding, item);
    }
    var value = threeWalk(g, f, m, p, n, target.value, depth + 1);
    if value == 0 || p.reason.len != 0 { return threeReject(p, id, "store-value"); }
    if p.updates == 0 { p.settled = p.reads.len; }
    // Lanes have no step on which the loop ends.
    if !p.records && p.path != p.yes && p.path != three::mux(n, p.left, p.no, p.yes) {
        var first_leaf = true;
        var leaves: u32 = 0;
        let kept = threeFlatRecordRead(g, f, m, p, n, stream, id, at, p.yes, 0, elem, offset, first_leaf, leaves, 0);
        if kept == 0 { return threeReject(p, id, "store-value"); }
        value = three::mux(n, p.path, value, kept);
    }
    var made: ThreeStore[>..] = [];
    if n.broken || !threeStoreLeaves(g, f, n, stream, at, elem, value, offset, id, made) { return threeReject(p, id, "store-value"); }
    // A later write of a field replaces an earlier one.
    for &store in made[..] {
        store.path = if p.records { p.path } else { p.yes };
        var found = false;
        for &old in p.stores[..] { if old.stream == stream && old.offset == store.offset { old = store; found = true; } }
        if found && p.records { return threeReject(p, id, "repeated-store"); }
        if !found { p.stores.push(store); }
        found = false;
        for &old in p.written[..] { if old.stream == stream && old.offset == store.offset { old.value = store.value; old.ty = store.elem; found = true; } }
        if !found { p.written.push(ThreeWritten { stream, at, store.offset, store.elem, store.value }); }
    }
    p.updates += 1;
    return port;
}
// A register for every scalar of a value. An array stays where it is.
recursive fn laneRegisters(n: three::Net&, seed: u32) -> u32 {
    if seed == 0 { return 0; }
    let w = n.words[seed];
    if w.form == three::Form.pair {
        let head = laneRegisters(n, w.a);
        let tail = if w.b == 0 { 0 } else { laneRegisters(n, w.b) };
        return if head == 0 || (w.b != 0 && tail == 0) { 0 } else { three::pair(n, w.ty, head, tail) };
    }
    if !three::isScalar(w.ty) { return if w.form == three::Form.input { seed } else { 0 }; }
    return three::input(n, w.ty, three::missing);
}
// A loop inside of a step. Its carries become registers, and the words of its
// body are those of one turn. The step goes on from the last registers.
recursive fn laneInner(g: Generator&, f: Fn&, m: const Module&, p: ThreePlan&, n: three::Net&, id: u32, depth: u32) -> u32 {
    let info = m.loopInfo(id);
    let ranged = info.kind == core::LoopKind.range;
    if p.inner.id != 0 || p.records || n.traps || (!ranged && info.kind != core::LoopKind.forever) || (ranged && info.pattern == 0) { return threeReject(p, id, "nested-loop"); }
    let entry = p.path;
    var more = p.yes;
    if ranged {
        let pattern = m.pattern(info.pattern);
        let first = threeWalk(g, f, m, p, n, info.first, depth + 1);
        let end = threeWalk(g, f, m, p, n, info.end, depth + 1);
        if p.reason.len != 0 || n.words[first].ty != wasmty::u32_ || n.words[end].ty != wasmty::u32_ || p.path != entry ||
            (pattern.tag != core::PatternTag.bind && pattern.tag != core::PatternTag.wildcard) { return threeReject(p, id, "nested-loop"); }
        let index = three::input(n, wasmty::u32_, three::missing);
        if pattern.tag == core::PatternTag.bind { threeBind(p, pattern.a, index); }
        more = three::operation(n, core::Op.less, wasmty::boolean, index, end);
        p.turns.push(ThreeTurn { reg: index, seed: first, next: three::operation(n, core::Op.add, wasmty::u32_, index, three::literal(n, wasmty::u32_, 1)), out: index });
    }
    let carries = m.loopCarries(id);
    var seeds: u32[>..] = [];
    var regs: u32[>..] = [];
    for carry in carries {
        let seed = threeLocal(g, f, m, p, n, id, carry.incoming);
        let reg = laneRegisters(n, seed);
        if reg == 0 { return threeReject(p, id, "loop-seed"); }
        seeds.push(seed);
        regs.push(reg);
        threeBind(p, carry.iteration, reg);
    }
    let kept = p.kept.len;
    let around = p.breaks.len;
    p.kept.append(p.breaks[..]);
    p.kept.append(p.next[..]);
    let left = p.left;
    let broke = p.broke;
    let again = p.again;
    let exits = p.exits.len;
    let updates = p.updates;
    let outer = p.loop_id;
    p.inner = ThreeInner { id: id, entry: entry, first: p.reads.len, last: p.reads.len, more: more };
    p.loop_id = id;
    p.broke = p.no;
    p.again = p.no;
    p.path = p.yes;
    p.breaks.resize(0);
    p.breaks.append(regs[..]);
    p.next.resize(0);
    p.next.append(regs[..]);
    let _ = threeWalk(g, f, m, p, n, info.body, depth + 1);
    if p.reason.len != 0 || n.broken { return 0; }
    if p.left != left || p.exits.len != exits || p.updates != updates { return threeReject(p, id, "nested-exit"); }
    p.inner.last = p.reads.len;
    p.inner.stay = if p.broke == p.no { more } else { three::mux(n, p.broke, p.no, more) };
    for carry, at in carries {
        let reg = regs[at];
        var back = if p.path == p.no { reg } else { threeLocal(g, f, m, p, n, id, carry.backedge) };
        if back == 0 { return threeReject(p, id, "backedge"); }
        if p.again != p.no { back = three::mux(n, p.again, p.next[at], back); }
        let out = if p.broke == p.no { reg } else { three::mux(n, p.broke, p.breaks[at], reg) };
        if reg == seeds[at] {
            threeBind(p, carry.outgoing, reg);
            if back != reg || out != reg { return threeReject(p, id, "nested-loop"); }
            continue;
        }
        let last = laneRegisters(n, seeds[at]);
        threeBind(p, carry.outgoing, last);
        var all: u32[>..] = [];
        for word in [reg, seeds[at], back, out, last] { if !laneLeaves(n, word, all) { return threeReject(p, id, "nested-loop"); } }
        let count = all.len / 5;
        if count * 5 != all.len { return threeReject(p, id, "nested-loop"); }
        for k in 0..count { p.turns.push(ThreeTurn { reg: all[k], seed: all[count + k], next: all[count * 2 + k], out: all[count * 3 + k], last: all[count * 4 + k] }); }
    }
    p.loop_id = outer;
    p.broke = broke;
    p.again = again;
    p.path = entry;
    p.breaks.resize(0);
    p.breaks.append(p.kept[kept..(kept + around)]);
    p.next.resize(0);
    p.next.append(p.kept[(kept + around)..]);
    p.kept.resize(kept);
    return 0;
}
// Which words have the same value on every step, in each turn of the loop
// inside of them. That holds for a register until something says otherwise.
fn laneEven(n: const three::Net&, p: const ThreePlan&, moving: const u32[:]) -> bool[>..] {
    var even: bool[>..] = [];
    for w, at in n.words[..] {
        var same = w.form == three::Form.literal;
        if w.form == three::Form.input {
            same = w.a != three::missing;
            for word in moving { if word == at { same = false; } }
            for stream in p.streams[..] { if stream.length == at { same = true; } }
            for turn in p.turns[..] { if turn.reg == at { same = turn.even; } }
            for read in p.reads[p.inner.first..p.inner.last] { if read.item == at { same = even[read.index]; } }
        } else if w.form == three::Form.operation || w.form == three::Form.choose {
            same = even[w.a] && (w.b == 0 || even[w.b]) && (w.c == 0 || even[w.c]);
        }
        even.push(same);
    }
    return even;
}
// Split the condition of a turn: what is the same for all steps, and the rest.
recursive fn laneTests(n: three::Net&, p: ThreePlan&, even: const bool[:], id: u32, turned: bool, rest: u32&, depth: u32 = 0) {
    let w = n.words[id];
    if w.form == three::Form.operation && depth < 24 {
        if w.op == core::Op.not_ { laneTests(n, p, even, w.a, !turned, rest, depth + 1); return; }
        if w.op == (if turned { core::Op.or_ } else { core::Op.and_ }) && n.words[w.a].ty == wasmty::boolean {
            laneTests(n, p, even, w.a, turned, rest, depth + 1);
            laneTests(n, p, even, w.b, turned, rest, depth + 1);
            return;
        }
    }
    var left = id;
    // The tests ahead of this one have passed.
    if w.form == three::Form.operation && w.op == core::Op.and_ {
        for test in p.tests[..] { if test == w.a { left = w.b; } else if test == w.b { left = w.a; } }
    }
    let test = if turned { three::mux(n, left, p.no, p.yes) } else { left };
    if test == p.yes { return; }
    if (left as i64) < even.len && even[left] { p.tests.push(test); } else { rest = threeAnd(n, p, rest, test); }
}
// Turn the registers into words of the graph. A step that is done keeps the
// registers that it needs while others go on. `seen` are the words of the steps
// after the loop.
fn laneTurns(n: three::Net&, p: ThreePlan&, moving: const u32[:], seen: const u32[:]) -> bool {
    var after: bool[>..] = [];
    for _ in 0..n.words.len { after.push(false); }
    for id in seen { after[id] = true; }
    var at = n.words.len;
    while at > 1 {
        at -= 1;
        let w .= n.words[at];
        if !after[at] || (w.form != three::Form.operation && w.form != three::Form.choose) { continue; }
        after[w.a] = true; after[w.b] = true; after[w.c] = true;
    }
    for read in p.reads[p.inner.first..p.inner.last] { if after[read.item] { return false; } }
    for &turn in p.turns[..] {
        if after[turn.reg] { return false; }
        turn.even = true;
        if turn.last != 0 && !after[turn.last] { turn.last = 0; }
    }
    var masked = p.inner.entry != p.yes;
    for turn in p.turns[..] { if turn.out != turn.reg && turn.last != 0 { masked = true; p.inner.changes = true; } }
    let changes = p.inner.changes;
    while true {
        let even = laneEven(n, p, moving);
        var settled = true;
        if !even[p.inner.stay] && !masked { masked = true; settled = false; }
        for &turn in p.turns[..] {
            if turn.even && (!even[turn.seed] || !even[turn.next]) { turn.even = false; settled = false; }
        }
        if !settled { continue; }
        p.inner.sums = true;
        for turn in p.turns[..] {
            let w .= n.words[turn.next];
            if !turn.even && (w.form != three::Form.operation || three::isFloat(w.ty) || (w.a != turn.reg && w.b != turn.reg) || (w.op != core::Op.add && w.op != core::Op.bit_xor)) { p.inner.sums = false; }
        }
        var rest = p.yes;
        laneTests(n, p, even[..], if changes { p.inner.more } else { p.inner.stay }, false, rest);
        // A step can change its registers on the way out. Only the end of a range does not.
        if changes { rest = threeAnd(n, p, rest, p.inner.stay); }
        if !masked { return rest == p.yes && !n.broken; }
        p.inner.live = three::input(n, wasmty::boolean, three::missing);
        p.inner.goes = threeAnd(n, p, p.inner.live, rest);
        for &turn in p.turns[..] {
            if turn.last == 0 { continue; }
            let reg = if turn.even { turn.last } else { turn.reg };
            var kept = if turn.out == turn.reg { reg } else { three::mux(n, p.inner.live, turn.out, reg) };
            if kept != reg && !even[p.inner.more] { kept = three::mux(n, p.inner.more, kept, reg); }
            var next = turn.next;
            let w = n.words[next];
            // The same step from the register of its own needs no new vector.
            if turn.even && w.form == three::Form.operation && w.op == core::Op.add && w.a == turn.reg && three::isLiteral(n, w.b) {
                next = three::operation(n, w.op, w.ty, reg, w.b);
            }
            next = three::mux(n, p.inner.goes, next, kept);
            if turn.even { turn.kept = next; } else { turn.next = next; }
        }
        return !n.broken;
    }
}
// The word that has to be zero for this test.
fn laneIsZero(n: const three::Net&, id: u32) -> u32 {
    let outer .= n.words[id];
    let turned = outer.form == three::Form.operation && outer.op == core::Op.not_;
    let w .= n.words[if turned { outer.a } else { id }];
    let want = if turned { core::Op.not_equal } else { core::Op.equal };
    return if w.form == three::Form.operation && w.op == want && laneZero(n, w.b) { w.a } else { 0 };
}
// `while b != 0: a, b = b, a % b` without a division. Two odd numbers have the
// same divisors as the smaller one and their difference without its twos.
fn laneEuclid(g: Generator&, f: Fn&, a: u32, b: u32, wide: bool) {
    // The codes of the wide operations are the same distance away.
    let more: u8 = if wide { OP_i64_add - OP_i32_add } else { 0 };
    let ty = if wide { VT_i64 } else { VT_i32 };
    let shift = local(g, f, ty);
    let gap = local(g, f, ty);
    let less = local32(g, f);
    // One of them is the result if the other one is zero.
    lget(g, a); lget(g, b); op(g, OP_i32_or + more); lset(g, shift);
    lget(g, a); op(g, if wide { OP_i64_eqz } else { OP_i32_eqz });
    lget(g, b); op(g, if wide { OP_i64_eqz } else { OP_i32_eqz });
    op(g, OP_i32_or);
    let none = open(g, f, OP_if_);
    lget(g, shift); lset(g, a);
    popCheckedArraysAt(f, none);
    op(g, OP_else_);
    lget(g, shift); op(g, OP_i32_ctz + more); lset(g, shift);
    for at in [a, b] { lget(g, at); lget(g, at); op(g, OP_i32_ctz + more); op(g, OP_i32_shr_u + more); lset(g, at); }
    let done = open(g, f, OP_block);
    let top = open(g, f, OP_loop);
    lget(g, a); lget(g, b); op(g, if wide { OP_i64_lt_u } else { OP_i32_lt_u }); lset(g, less);
    lget(g, a); lget(g, b); op(g, OP_i32_sub + more); lset(g, gap);
    lget(g, a); lget(g, b); lget(g, less); op(g, OP_select); lset(g, a);
    lget(g, gap); op(g, if wide { OP_i64_eqz } else { OP_i32_eqz });
    br(g, f, OP_br_if, done);
    // A number and its negation end in as many zeros.
    if wide { i64Const(g, 0); } else { i32Const(g, 0); }
    lget(g, gap); op(g, OP_i32_sub + more); lget(g, gap); lget(g, less); op(g, OP_select);
    lget(g, gap); op(g, OP_i32_ctz + more); op(g, OP_i32_shr_u + more); lset(g, b);
    br(g, f, OP_br, top);
    close(g, f);
    close(g, f);
    lget(g, a); lget(g, shift); op(g, OP_i32_shl + more); lset(g, a);
    close(g, f);
    if wide { i64Const(g, 0); } else { i32Const(g, 0); }
    lset(g, b);
}
// A loop that only runs another one, which writes the same elements each time.
// The steps of the inner loop can take the lanes instead. Zero for any other.
fn laneAcross(g: Generator&, f: Fn&, m: const Module&, info: core::LoopInfo) -> u32 {
    let body = m.node(info.body);
    if body.tag != core::Tag.suite && body.tag != core::Tag.block_ { return 0; }
    let steps = m.children(info.body);
    if steps.len == 0 || steps.len > 16 { return 0; }
    let id = steps[steps.len - 1];
    if m.node(id).tag != core::Tag.loop_ { return 0; }
    let inner = m.loopInfo(id);
    if inner.kind != core::LoopKind.range || inner.pattern == 0 || inner.body == 0 { return 0; }
    let carries = m.loopCarries(id);
    if carries.len == 0 || carries.len > 8 { return 0; }
    for carry in carries {
        let ty, known = lowerInEnv(g, m, m.binding(carry.iteration).ty, f.env);
        if !known || tagOf(g, ty) != wasmty::Tag.array { return 0; }
    }
    return id;
}
// The elements that the inner loop writes stay in registers, from the first
// step of the loop around it to the last one.
fn laneElements(n: three::Net&, p: ThreePlan&, stores: ThreeStore[>..]&) -> bool {
    let on = laneDepends(n, p.turns[0].reg);
    var reads: ThreeRead[>..] = [];
    // The store that an element in `p.reads` belongs to.
    var owner: i64[>..] = [];
    for read in p.reads[..] {
        var found: i64 = -1;
        for store, at in stores[..] {
            if p.streams[read.stream].source.start != p.streams[store.stream].source.start { continue; }
            // Another element of the same array is not the same on each turn.
            if read.stream != store.stream || read.index != store.index { return false; }
            if read.offset == store.offset && n.words[read.item].ty == store.elem { found = at; }
        }
        owner.push(found);
        if found < 0 { reads.push(read); }
    }
    p.inner.last = reads.len;
    for &store, at in stores[..] {
        if (store.index as i64) >= on.len || on[store.index] || laneBytes(store.elem) == 0 { return false; }
        let seed = three::input(n, store.elem, three::missing);
        let last = three::input(n, store.elem, three::missing);
        reads.push(ThreeRead { stream: store.stream, site: p.loop_id, index: store.index, valid: p.yes, item: seed, offset: store.offset });
        var kept = false;
        for read, k in p.reads[..] {
            if owner[k] != at { continue; }
            p.turns.push(ThreeTurn { reg: read.item, seed: seed, next: store.value, out: read.item, last: if kept { 0 } else { last } });
            kept = true;
        }
        if !kept {
            let reg = three::input(n, store.elem, three::missing);
            p.turns.push(ThreeTurn { reg: reg, seed: seed, next: store.value, out: reg, last: last });
        }
        store.value = last;
    }
    p.reads.resize(0);
    p.reads.append(reads[..]);
    return p.reads.len <= 64;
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
                 first: u32, last: u32, append: ThreeAppend = ThreeAppend {}) -> bool, bool, Error {
    let appends = append.owner != 0;
    let ranged = info.kind == core::LoopKind.range;
    // It starts with a test that ends it, and a carry counts the steps.
    let counted = info.kind == core::LoopKind.forever;
    var index = first;
    var end = last;
    if (!counted && ((!ranged && info.kind != core::LoopKind.array) || info.pattern == 0)) || info.body == 0 ||
        mayFork(g, f) || wasm::threeBits() { return false, false, Error.none; }
    let m .= g.units[f.unit - 1];
    let pattern = if counted { core::Pattern {..} } else { m.pattern(info.pattern) };
    let carries = m.loopCarries(id);
    if carries.len > 64 { return false, false, Error.none; }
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
    p.left = p.no;
    p.loop_id = id;
    p.direct_sources = true;
    var counter: u32 = 0;
    var until: u32 = 0;
    let across = if ranged && !appends && pointer == 0 && nested && f.resume_loop != id { laneAcross(g, f, m, info) } else { 0 };
    let run = if across != 0 { m.loopInfo(across) } else { info };
    var from: u32 = 0;
    var to: u32 = 0;
    if across != 0 { index = local32(g, f); end = local32(g, f); }
    if !counted { counter = three::input(n, wasmty::u32_, index); }
    if counted {}
    else if across != 0 {
        if pattern.tag != core::PatternTag.bind && pattern.tag != core::PatternTag.wildcard { return false, false, Error.none; }
        let turn = three::input(n, wasmty::u32_, three::missing);
        if pattern.tag == core::PatternTag.bind { threeBind(p, pattern.a, turn); }
        let more = three::operation(n, core::Op.less, wasmty::boolean, turn, three::input(n, wasmty::u32_, last));
        p.turns.push(ThreeTurn { reg: turn, seed: three::input(n, wasmty::u32_, first), next: three::operation(n, core::Op.add, wasmty::u32_, turn, three::literal(n, wasmty::u32_, 1)), out: turn });
        p.inner = ThreeInner { id: across, entry: p.yes, more: more, stay: more, whole: true };
    } else if ranged {
        if pattern.tag == core::PatternTag.bind { threeBind(p, pattern.a, counter); }
        else if pattern.tag != core::PatternTag.wildcard { return false, false, Error.none; }
    } else {
        let count = if zipped.len == 0 { 1 } else { zipped.len };
        if zipped.len != 0 && (pattern.tag != core::PatternTag.product || m.patternChildren(info.pattern).len != (count as i64)) { return false, false, Error.none; }
        for k in 0..count {
            let from = if zipped.len == 0 { source } else { g.s.vals[zipped.start + k] };
            let bound = if zipped.len == 0 { pattern } else { m.pattern(m.patternChildren(info.pattern)[k]) };
            let tag = tagOf(g, from.ty);
            if tag != wasmty::Tag.array && tag != wasmty::Tag.view { return laneDecline(g, f, p, n, id, "container"); }
            if tag == wasmty::Tag.array {
                let direct = findDirectArrayBySlot(f, w(g, from, 0));
                if direct >= 0 && f.direct_arrays[direct].scalar_packed { return laneDecline(g, f, p, n, id, "packed"); }
            } else if viewMemKind(g, f, from) > 1 { return laneDecline(g, f, p, n, id, "source-memory"); }
            p.streams.push(ThreeStream { source: from, site: id, length: three::input(n, wasmty::u32_, three::missing) });
            if bound.tag == core::PatternTag.wildcard { continue; }
            var first_leaf = true;
            var leaves: u32 = 0;
            let item = threeFlatRecordRead(g, f, m, p, n, k, id, counter, p.yes, 0, g.types.node(from.ty).a, 0, first_leaf, leaves, 0);
            if item == 0 { return laneDecline(g, f, p, n, id, "element"); }
            if threePattern(g, m, p, n, bound, item, true) != p.yes { return laneDecline(g, f, p, n, id, "pattern"); }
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
            if direct >= 0 && f.direct_arrays[direct].scalar_packed { continue; }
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
    // The word that ends the loop when it is zero.
    var euclid: u32 = 0;
    for si in 0..steps {
        let stmt = if nested { m.children(info.body)[si] } else { info.body };
        if counted && si == 0 {
            let _ = threeWalk(g, f, m, p, n, stmt, 0);
            if p.reason.len != 0 || n.broken || p.again != p.no || p.exits.len != 0 { return laneDecline(g, f, p, n, id, "control"); }
            var moving: u32[>..] = [];
            for state in states[..] { moving.push(state.word); }
            euclid = if states.len == 2 { laneIsZero(n, p.left) } else { 0 };
            if euclid != 0 {
                p.left = p.no;
                p.path = p.yes;
                n.traps = true;
                continue;
            }
            let at, limit, rest = laneGuard(n, p, p.left, moving[..]);
            if at == 0 { return laneDecline(g, f, p, n, id, "loop-guard"); }
            counter = at; until = limit; p.left = rest;
            p.path = if rest == p.no { p.yes } else { three::mux(n, rest, p.no, p.yes) };
            continue;
        }
        if appends && si == steps - 1 {
            let value = threeWalk(g, f, m, p, n, pushed, 0);
            if p.again != p.no { return laneDecline(g, f, p, n, id, "control"); }
            if p.reason.len != 0 || (!threeStoreLeaves(g, f, n, three::missing, counter, g.types.node(append.array.ty).a, value, 0, pushed, stores) || p.updates != 0) {
                return laneDecline(g, f, p, n, id, "store-value");
            }
            p.updates = 1;
        } else if across != 0 && si == steps - 1 {
            from = threeWalk(g, f, m, p, n, run.first, 0);
            to = threeWalk(g, f, m, p, n, run.end, 0);
            let over = m.pattern(run.pattern);
            if p.reason.len != 0 || n.words[from].ty != wasmty::u32_ || n.words[to].ty != wasmty::u32_ || p.path != p.yes || p.updates != 0 ||
                (over.tag != core::PatternTag.bind && over.tag != core::PatternTag.wildcard) { return laneDecline(g, f, p, n, id, "nested-loop"); }
            for word in [from, to] {
                let w .= n.words[word];
                if w.form != three::Form.literal && (w.form != three::Form.input || w.a == three::missing) { return laneDecline(g, f, p, n, id, "nested-range"); }
            }
            if over.tag == core::PatternTag.bind { threeBind(p, over.a, counter); }
            for carry in m.loopCarries(across) { threeBind(p, carry.iteration, threeLocal(g, f, m, p, n, id, carry.incoming)); }
            p.loop_id = across;
            let _ = threeWalk(g, f, m, p, n, run.body, 0);
            if p.reason.len == 0 && (p.updates == 0 || p.again != p.no || (p.broke != 0 && p.broke != p.no) || p.left != p.no || states.len != 0) { return laneDecline(g, f, p, n, id, "nested-loop"); }
        } else { let _ = threeWalk(g, f, m, p, n, stmt, 0); }
        if p.reason.len != 0 || n.broken { return laneDecline(g, f, p, n, id, "control"); }
    }
    stores.append(p.stores[..]);
    if across != 0 && !laneElements(n, p, stores) { return laneDecline(g, f, p, n, id, "nested-store"); }
    if n.clock != 0 || n.failure != 0 || p.vstreams.len != 0 || p.reads.len > 64 || stores.len > 32 || (p.path == p.no && p.again == p.no) { return laneDecline(g, f, p, n, id, "control"); }
    var stop = p.left;
    for exit in p.exits[..] {
        if exit.target == info.body { return laneDecline(g, f, p, n, id, "control"); }
        stop = threeOr(n, p, stop, exit.path);
    }
    if stop == p.no { stop = 0; }
    else if stop == p.yes || n.broken { return laneDecline(g, f, p, n, id, "control"); }

    // Each scalar carry stays, advances, or combines with one value per step.
    var sums: LaneSum[>..] = [];
    var terms: LaneTerm[>..] = [];
    var lasts: LaneScan[>..] = [];
    var backs: u32[>..] = [];
    for state, k in states[..] {
        if k != 0 && states[k - 1].at == state.at { continue; }
        let back = threeLocal(g, f, m, p, n, id, carries[state.at].backedge);
        let next = if p.again == p.no { back } else { three::mux(n, p.again, p.next[state.at], back) };
        if n.broken || p.reason.len != 0 || !laneLeaves(n, next, backs) { return laneDecline(g, f, p, n, id, "backedge"); }
    }
    if backs.len != states.len { return laneDecline(g, f, p, n, id, "backedge"); }
    if euclid != 0 {
        let b: i64 = if states[0].word == euclid { 0 } else { 1 };
        let rest = n.words[backs[b]];
        let wide = states[b].ty == wasmty::u64_;
        if states[b].word != euclid || states[1 - b].ty != states[b].ty || (!wide && states[b].ty != wasmty::u32_) || backs[1 - b] != euclid ||
            rest.op != core::Op.rem || rest.a != states[1 - b].word || rest.b != euclid || stop != 0 || p.updates != 0 || p.reads.len != 0 {
            return laneDecline(g, f, p, n, id, "loop-guard");
        }
        for site in p.constants[..] { reloc::unpatchableOperand(site.unit, site.node); }
        laneEuclid(g, f, states[1 - b].local, states[b].local, wide);
        threeReport(g, f, id, "lanes", "euclid", p, n);
        return true, true, Error.none;
    }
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
        let on = laneDepends(n, state.word);
        if !on[next] {
            if laneSteady(n, p, next, moving[..]) { state.set = next; }
            else { lasts.push(LaneScan { word: state.word, delta: next, op: core::Op.none, width: laneBytes(state.ty), local: state.local }); }
            continue;
        }
        if laneBytes(state.ty) > 1 && !three::isFloat(state.ty) {
            let times, plus, chained = laneChainOf(n, next, state.word);
            let mask = three::widthMask(three::width(state.ty));
            if chained && (times & mask) == 1 { state.slope = plus & mask; continue; }
            if chained { state.chain = true; state.times = times; state.plus = plus; state.next = next; continue; }
        }
        var code = core::Op.none;
        let delta = laneDelta(n, next, state.word, on[..], code);
        if delta == 0 || n.broken {
            let test, value, known = laneSet(n, next, state.word, on[..], p.yes, p.no);
            if !known || n.broken { return laneDecline(g, f, p, n, id, "carry"); }
            lasts.push(LaneScan { word: state.word, delta: value, op: core::Op.none, width: laneBytes(state.ty), test: if test == p.yes { 0 } else { test }, local: state.local });
            continue;
        }
        let width = laneBytes(state.ty);
        if width == 8 && (code == core::Op.min || code == core::Op.max) { return laneDecline(g, f, p, n, id, "carry"); }
        var sum = LaneSum { local: state.local, ty: state.ty, op: code, delta: delta, word: state.word, whole: delta, width: width, unsigned: !three::isSigned(state.ty) };
        sum.finite = state.ty == wasmty::f32_ && carries.len == 1 && isBoundedFiniteF32(carryRangeF32(g, f, m, info, carries[state.at]));
        if (code == core::Op.bit_or || code == core::Op.bit_xor) && width >= 4 {
            let value, shift, pitch = lanePacked(n, p, delta, counter, states[..], moving[..]);
            if value != 0 {
                sum.delta = value; sum.shift = shift; sum.pitch = pitch;
                sums.push(sum);
                continue;
            }
        }
        // Add, combine or compare in the narrowest lanes that hold the value.
        if state.ty != wasmty::boolean && code != core::Op.bit_and &&
            ((code != core::Op.max && code != core::Op.min) || sum.unsigned) {
            var found: LaneTerm[>..] = [];
            var widest: u32 = 8;
            if code == core::Op.add && !three::isFloat(state.ty) && laneTerms(n, delta, p.yes, false, moving[..], p.yes, p.no, found) {
                widest = 0;
                for term in found[..] { widest = max(widest, if term.test == p.yes { 8 } else { laneTestWidth(n, term.test) }); }
            }
            // Nothing takes fewer operations than to count the steps of one test on bytes.
            let counts = found.len == 1 && widest == 1 && width > 1;
            for small in [wasmty::u8_, wasmty::u16_, wasmty::i8_, wasmty::i16_] {
                if counts || laneBytes(small) >= min(width, 4) || (three::isSigned(small) && code != core::Op.add) { continue; }
                var leaves: u32 = 0;
                let narrow = laneNarrowed(n, delta, small, leaves);
                if narrow == 0 { continue; }
                let d .= n.words[delta];
                if leaves == 0 && (d.form != three::Form.choose || laneTestWidth(n, d.a) > laneBytes(small)) { continue; }
                sum.delta = narrow;
                sum.unsigned = !three::isSigned(small);
                if code != core::Op.add { sum.width = laneBytes(small); }
                // The narrow lanes start from a value that the carry need not have.
                sum.some = code == core::Op.min;
                break;
            }
            // Count the steps that add the same amount, instead of adding in wide lanes.
            if sum.delta == delta && found.len != 0 && found.len <= 4 && widest < width {
                sum.term = terms.len as u32;
                sum.terms = found.len as u32;
                for term in found[..] { terms.push(term); }
            }
        }
        sums.push(sum);
    }
    if counted {
        var steps_by_one = false;
        for state in states[..] { if state.word == counter && state.slope == 1 { index = state.local; steps_by_one = true; } }
        if !steps_by_one { return laneDecline(g, f, p, n, id, "loop-step"); }
    }
    var outputs: u32[>..] = [];
    if counted { outputs.push(until); }
    for state in states[..] { if state.set != 0 { outputs.push(state.set); } }
    var advances = false;
    for state in states[..] { if (state.slope != 0 && state.word != counter) || state.chain { advances = true; } }
    if stores.len == 0 && sums.len == 0 && lasts.len == 0 && stop == 0 && !advances { return laneDecline(g, f, p, n, id, "no-result"); }
    if stop != 0 { outputs.push(stop); }
    for store in stores[..] { outputs.push(store.index); outputs.push(store.value); }
    for sum in sums[..] { outputs.push(sum.delta); outputs.push(sum.whole); }
    for term in terms[..] { outputs.push(term.test); outputs.push(term.value); }
    if p.inner.id != 0 {
        if (!ranged && !counted) || euclid != 0 { return laneDecline(g, f, p, n, id, "nested-loop"); }
        var seen: u32[>..] = [];
        seen.append(outputs[..]);
        for last in lasts[..] { seen.push(last.delta); if last.test != 0 { seen.push(last.test); } }
        for read, at in p.reads[..] { if at < p.inner.first || at >= p.inner.last { seen.push(read.index); } }
        if !laneTurns(n, p, moving[..], seen[..]) { return laneDecline(g, f, p, n, id, "nested-loop"); }
        let first = outputs.len;
        for turn in p.turns[..] { outputs.push(turn.seed); outputs.push(turn.next); if turn.kept != 0 { outputs.push(turn.kept); } }
        for test in p.tests[..] { outputs.push(test); }
        if p.inner.live != 0 { outputs.push(p.inner.live); outputs.push(p.inner.goes); outputs.push(p.inner.entry); }
        for read in p.reads[p.inner.first..p.inner.last] { outputs.push(read.index); }
        // A register can start from what this step adds to the counter, but not
        // from a carry that the steps before it change in some other way.
        for state in states[..] {
            if !state.moves || state.word == counter { continue; }
            let on = laneDepends(n, state.word);
            for word in outputs[first..] { if on[word] { return laneDecline(g, f, p, n, id, "nested-carry"); } }
        }
    }
    for read in p.reads[..] { outputs.push(read.index); }
    for last in lasts[..] { outputs.push(last.delta); if last.test != 0 { outputs.push(last.test); } }
    var bytes: u32[>..] = [];
    for read in p.reads[..] { if n.words[read.item].ty == wasmty::u8_ { bytes.push(read.item); } }
    for state in states[..] { if state.moves && state.ty == wasmty::u8_ { bytes.push(state.word); } }
    var tables: LaneTable[>..] = [];
    var tabled: u32[>..] = [];
    laneTables(n, bytes[..], stop, tables, tabled);
    if !three::seal(n, outputs[..]) || n.words.len > lane_words { return laneDecline(g, f, p, n, id, "budget-or-invalid"); }

    let count = n.words.len;
    var L = Lanes {};
    laneSlopes(L, n, p, counter, states[..]);
    for _ in 0..count {
        L.slots.push(-1); L.scan.push(-1); L.table.push(-1); L.chain.push(-1); L.uses.push(0); L.masks.push(0);
        L.checked.push(0); L.canon.push(false); L.held.push(three::missing); L.more.push(0);
    }
    for stream in p.streams[..] { L.fixed[stream.length] = true; }
    for table, at in tables[..] { L.table[tabled[at]] = at as i32; L.table[table.byte] = at as i32; L.tables.push(table); }
    for read, ri in p.reads[..] {
        let from = p.streams[read.stream].source;
        // One element for all steps.
        if L.fixed[read.item] && laneBytes(n.words[read.item].ty) != 0 && (tagOf(g, from.ty) != wasmty::Tag.view || viewMemKind(g, f, from) <= 1) { continue; }
        if !laneUnit(L, n, read.index) { return laneDecline(g, f, p, n, id, "source-index"); }
        if tagOf(g, from.ty) == wasmty::Tag.view && viewMemKind(g, f, from) > 1 { return laneDecline(g, f, p, n, id, "source-memory"); }
        if laneBytes(n.words[read.item].ty) == 0 { return laneDecline(g, f, p, n, id, "source-width"); }
        L.slots[read.item] = ri as i32;
    }
    for sum in sums[..] {
        if sum.op != core::Op.add && sum.op != core::Op.bit_xor && sum.op != core::Op.bit_or && sum.op != core::Op.or_ && sum.op != core::Op.not_equal { continue; }
        L.scan[sum.word] = L.scans.len as i32;
        L.scans.push(LaneScan { word: sum.word, delta: sum.whole, op: sum.op, width: laneBytes(sum.ty) });
    }
    for last in lasts[..] { L.scan[last.word] = L.scans.len as i32; L.scans.push(last); }
    for state in states[..] {
        if !state.chain { continue; }
        L.chain[state.word] = L.chains.len as i32;
        L.chains.push(LaneChain { word: state.word, local: state.local, ty: state.ty, times: state.times, plus: state.plus });
        let mask = three::widthMask(three::width(state.ty));
        for at in 1..count {
            if n.words[at].form != three::Form.operation || L.chain[at] >= 0 || L.chains.len >= 8 { continue; }
            let a, b, linear = laneChainOf(n, at as u32, state.word);
            if !linear || (a & mask) <= 1 { continue; }
            L.chain[at] = L.chains.len as i32;
            L.chains.push(LaneChain { word: at as u32, local: 0, ty: state.ty, times: state.times, plus: a * state.plus + b - state.times * b });
        }
    }
    // The fields of a record become lanes of their own if they are alike.
    var whole: u32 = 0;
    if appends {
        let step, err = stride(g, f, g.types.node(append.array.ty).a, id);
        if err != Error.none { return laneDecline(g, f, p, n, id, "store-value"); }
        whole = step;
    }
    let only_stores = sums.len == 0 && lasts.len == 0 && L.chains.len == 0;
    if stop == 0 && only_stores && p.inner.id == 0 {
        var strides: u32[>..] = [];
        for stream in p.streams[..] {
            let from = stream.source;
            let direct = if tagOf(g, from.ty) == wasmty::Tag.array { findDirectArrayBySlot(f, w(g, from, 0)) } else { -1 };
            let step, err = stride(g, f, g.types.node(from.ty).a, id);
            strides.push(if err != Error.none || (direct >= 0 && f.direct_arrays[direct].soa_idx >= 0) { 0 } else { step });
        }
        L.fields = laneFields(L, n, p, strides[..], stores[..], whole);
        if L.fields > 1 {
            var kept: ThreeStore[>..] = [];
            for store in stores[..] { if store.offset == 0 { kept.push(store); } }
            stores.resize(0);
            for store in kept[..] { stores.push(store); }
        }
    }
    // One element in a vector is better than one field of some elements.
    var records = Records {};
    if L.fields == 1 && only_stores && !appends && p.inner.id == 0 && recordPlan(records, g, f, n, p, stores[..]) {
        if !counted && stop == 0 && states.len == 0 { f.record_body = info.body; }
        return laneDecline(g, f, p, n, id, "fields");
    }
    if p.inner.id != 0 && !laneCheckTurns(L, n, p) { return laneDecline(g, f, p, n, id, "nested-value"); }
    for store in stores[..] {
        if L.turning[store.index] || !laneUnit(L, n, store.index) { return laneDecline(g, f, p, n, id, "store-index"); }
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
    for last in lasts[..] { threeMarkNeedsCanon(n, last.delta, L.canon); if !laneCheck(L, n, last.word) { return laneDecline(g, f, p, n, id, "carry-value"); } }
    // The bits of a register matter if those of a word after the loop do.
    for _ in 0..p.turns.len {
        for turn in p.turns[..] {
            if !L.canon[turn.reg] { continue; }
            for word in [turn.next, turn.kept, turn.seed] { threeMarkNeedsCanon(n, word, L.canon); }
        }
    }
    for &sum in sums[..] { if L.checked[sum.word] == 1 { sum.scanned = true; sum.closed = false; } }
    for state in states[..] {
        if state.set != 0 && !L.fixed[state.set] { return laneDecline(g, f, p, n, id, "carry"); }
        if !state.chain { continue; }
        if L.checked[state.next] == 1 && L.chain[state.next] >= 0 {
            let chain .= L.chains[L.chain[state.next]];
            if !chain.last && chain.local == 0 { chain.last = true; chain.local = state.local; continue; }
        }
        if !laneCheck(L, n, state.word) { return laneDecline(g, f, p, n, id, "carry"); }
    }
    // One lookup can tell the value and whether the step ends the loop.
    if stop != 0 && L.table[stop] >= 0 {
        for table in tables[..] {
            if !table.ends || L.checked[table.byte] != 1 { continue; }
            let test .= L.tables[L.table[stop]];
            test.form = LaneLookup.same;
            test.from = table.byte;
            L.uses[table.byte] += 1;
            break;
        }
    }
    // Where the arrays are read and written.
    var ports: LanePort[>..] = [];
    for &store in stores[..] {
        if appends { continue; }
        let port, at, found = lanePort(g, f, p, ports, store.stream, store.index, store.offset, store.elem, id);
        if !found { return laneDecline(g, f, p, n, id, "columns"); }
        store.port = port; store.at = at;
        ports[port].written = true;
    }
    if appends { ports.push(LanePort { stream: three::missing, start: three::missing, index: counter, column: -1, stride: whole, written: true }); }
    if appends { for &store in stores[..] { store.at = store.offset; } }
    var places: u32[>..] = [];
    for _ in 0..(p.reads.len * 2) { places.push(0); }
    for used in [true, false] {
        for read, ri in p.reads[..] {
            if (L.uses[read.item] != 0) != used || L.turning[read.item] || L.fixed[read.item] { continue; }
            if !used {
                // The source of the loop needs no check. Any other index does, even without a use.
                var found = p.streams[read.stream].binding == 0;
                for port in ports[..] { if port.start == p.streams[read.stream].source.start && port.index == read.index { found = true; } }
                if found { continue; }
            }
            let port, at, found = lanePort(g, f, p, ports, read.stream, read.index, read.offset, n.words[read.item].ty, id);
            if !found { return laneDecline(g, f, p, n, id, "columns"); }
            places[ri * 2] = port; places[ri * 2 + 1] = at;
        }
    }
    // What the loop inside reads has another place on each turn. Ahead of it are
    // the elements that are the same for all steps.
    var ticks: LanePort[>..] = [];
    var single: i64 = 0;
    for turning in [false, true] {
        for read, ri in p.reads[..] {
            if L.turning[read.item] != turning || (!turning && !L.fixed[read.item]) { continue; }
            let port, at, found = lanePort(g, f, p, ticks, read.stream, read.index, read.offset, n.words[read.item].ty, id);
            if !found { return laneDecline(g, f, p, n, id, "columns"); }
            places[ri * 2] = port; places[ri * 2 + 1] = at;
        }
        if !turning { single = ticks.len; }
    }
    if ports.len + ticks.len > 16 { return laneDecline(g, f, p, n, id, "budget"); }
    var gathers = false;
    if L.fields == 1 {
        for store in stores[..] { if laneBytes(store.elem) < 4 && laneWhole(ports[store.port], store.at, laneBytes(store.elem)) == 0 { gathers = true; } }
        for read, ri in p.reads[..] {
            let width = laneBytes(n.words[read.item].ty);
            if L.uses[read.item] == 0 || width >= 4 || L.fixed[read.item] { continue; }
            if laneWhole(if L.turning[read.item] { ticks[places[ri * 2]] } else { ports[places[ri * 2]] }, places[ri * 2 + 1], width) == 0 { gathers = true; }
        }
    }
    if gathers { return laneDecline(g, f, p, n, id, "gather"); }
    // The narrowest word decides how many steps fill a group.
    var least: u32 = 16;
    var most: u32 = 1;
    var cost: u32 = 0;
    for store in stores[..] { least = min(least, laneBytes(store.elem)); }
    for sum in sums[..] { if sum.ty == wasmty::boolean { least = min(least, sum.width); } }
    for term in terms[..] { if L.masks[term.test] != 0 { least = min(least, L.masks[term.test] as u32); } }
    for sum in sums[..] { if sum.pitch != 0 { least = min(least, max(1, L.masks[sum.delta] as u32)); } }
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
    if cost * L.fields > 256 { return laneDecline(g, f, p, n, id, "budget"); }
    // Words that are written once are written out in full, shared parts too.
    var full: u64[>..] = [];
    var once: u64 = 0;
    for w, at in n.words[..] {
        var size: u64 = 1;
        if w.local == three::missing && w.form != three::Form.input && w.form != three::Form.literal {
            size += full[w.a];
            if w.form != three::Form.past { size += full[w.b] + full[w.c]; }
        }
        full.push(min(size, 1 << 20));
        if (at as u32) < count && L.checked[at] == 1 && L.uses[at] != 0 && (L.fixed[at] || L.line[at]) { once += size; }
    }
    once += full[until];
    for state in states[..] { once += full[state.set]; }
    for term in terms[..] { once += full[term.value]; }
    for port in ports[..] { once += full[port.index]; }
    for port in ticks[..single] { once += full[port.index]; }
    for sum in sums[..] { once += if sum.closed { full[sum.whole] } else { full[sum.shift] }; }
    for chain in L.chains[..] { if L.checked[chain.word] == 1 { once += full[chain.word]; } }
    if once > 2048 { return laneDecline(g, f, p, n, id, "budget"); }
    // Without lanes there are only closed forms, which take any count.
    var closed_only = stop == 0 && stores.len == 0 && !appends && lasts.len == 0 && L.chains.len == 0 && p.inner.id == 0;
    for sum in sums[..] { if !sum.closed { closed_only = false; } }
    if least > 8 && !closed_only { return laneDecline(g, f, p, n, id, if stop != 0 { "exit-test" } else { "carry-value" }); }
    let lanes = least <= 8;
    L.steps = if lanes { 16 / least } else { 1 };
    while L.steps > 1 && L.fields > 1 && L.steps / 2 * L.fields * least % 16 == 0 { L.steps /= 2; }
    let length, literal = laneKnownSteps(m, run);
    // Another pass has done some of the steps.
    let fixed = literal && f.resume_loop != id;
    let known = if fixed { length } else { 0 };
    L.small = L.steps;
    L.leaves = stop != 0 || p.inner.id != 0;
    if p.inner.id != 0 {
        if !lanes { return laneDecline(g, f, p, n, id, "nested-loop"); }
        // Each turn waits for the one before. More steps fill that time, as
        // far as there are registers.
        var parts: u32 = 0;
        for at in 1..count { if L.reg[at] >= 0 { parts += max(1, L.steps * (if L.masks[at] != 0 { L.masks[at] as u32 } else { laneBytes(n.words[at].ty) }) / 16); } }
        while L.steps * 2 * most <= 64 && parts * 2 <= 8 && (!fixed || L.steps * 2 <= known) { L.steps *= 2; parts *= 2; }
    }
    let per = L.small;
    // No more steps than the end, whatever the first one is.
    if pointer == 0 && !counted { L.limit = end; }
    // Bits and bytes of steps that do not exist are easy to leave out. So a
    // last group can read past the end, and short loops need no other code.
    L.partial = lanes && !L.leaves && stores.len == 0 && !appends && lasts.len == 0 && L.chains.len == 0 && ports.len != 0 && L.fields == 1;
    for sum in sums[..] { if sum.pitch == 0 && !sum.closed { L.partial = false; } }
    if sums.len == 0 || (fixed && known % per == 0) { L.partial = false; }
    if fixed { L.known = known; }
    let fewest = if L.partial { 4 } else { per };
    if (fixed && known < fewest) || (lanes && !appends && pointer == 0 && !counted && scalarAtMost(f, end, fewest - 1)) { return laneDecline(g, f, p, n, id, "short"); }
    if wasm::memory64Enabled() && stores.len + ports.len != 0 { return laneDecline(g, f, p, n, id, "memory64"); }

    // Nothing was emitted so far. From here on the prefix is committed.
    for site in p.constants[..] { reloc::unpatchableOperand(site.unit, site.node); }
    // A caller can hand in any number but 0 for true. Lanes combine bits.
    for state in states[..] {
        if state.moves && state.ty == wasmty::boolean { lget(g, state.local); i32Const(g, 0); op(g, OP_i32_ne); lset(g, state.local); }
    }
    // An earlier pass can have done a part of the range, or all of it.
    let trips = local32(g, f);
    if across != 0 { threeWord(g, f, n, from); lset(g, index); threeWord(g, f, n, to); lset(g, end); }
    if !counted { lget(g, end); lget(g, index); op(g, OP_i32_sub); }
    if ranged {
        let from_zero, start = loopLiteral(m, run.first);
        if !from_zero || start != 0 {
            i32Const(g, 0);
            lget(g, index); lget(g, end); op(g, OP_i32_lt_u); op(g, OP_select);
        }
    }
    if !counted { lset(g, trips); }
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
        let width, _ = stride(g, f, g.types.node(from.ty).a, id);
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
            let direct = findDirectArrayBySlot(f, w(g, from, 0));
            if direct >= 0 && f.direct_arrays[direct].soa_idx >= 0 {
                // Each column has a base of its own.
                bases.push(0);
                threeSetPort(n, stream.length, f.direct_arrays[direct].len_local);
            } else {
                let base, length = ensureCheckedArray(g, f, from);
                bases.push(base);
                threeSetPort(n, stream.length, length);
            }
        }
        memories.push(memory);
    }
    for &port in ticks[..] {
        port.cursor = local32(g, f);
        port.memory = memories[port.stream];
        if port.column < 0 { port.base = bases[port.stream]; port.length = n.words[p.streams[port.stream].length].a; }
    }
    // Zero if an element that all steps use is not there.
    var sound: u32 = 0;
    for read, ri in p.reads[..] {
        if L.turning[read.item] || !L.fixed[read.item] { continue; }
        let pi = places[ri * 2];
        let port = ticks[pi];
        let t = n.words[read.item].ty;
        if sound == 0 { sound = local32(g, f); i32Const(g, 1); lset(g, sound); }
        threeWord(g, f, n, read.index); ltee(g, port.cursor); lget(g, port.length); op(g, OP_i32_lt_u);
        lget(g, sound); op(g, OP_i32_and);
        for base in doubtful[..] { if base == port.base { lget(g, base); i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_and); } }
        ltee(g, sound);
        let there = open(g, f, OP_if_);
        lget(g, port.base); lget(g, port.cursor); i32Const(g, port.stride); op(g, OP_i32_mul); op(g, OP_i32_add); ltee(g, port.cursor); op(g, OP_drop);
        threeEmitFastLoad(g, ThreeStream { zero_base: true, stride: 1, mem_idx: port.memory }, port.cursor, t, places[ri * 2 + 1]);
        threeSetPort(n, read.item, threeLocalSlot(g, f, t));
        lset(g, n.words[read.item].a);
        popCheckedArraysAt(f, there);
        close(g, f);
    }
    if counted {
        // The end can be the length of one of them.
        end = local32(g, f);
        threeWord(g, f, n, until); ltee(g, end);
        lget(g, index); op(g, OP_i32_sub);
        i32Const(g, 0);
        lget(g, index); lget(g, end); op(g, OP_i32_lt_u); op(g, OP_select);
        lset(g, trips);
    }
    if appends { i32Const(g, 1); } else { lget(g, trips); i32Const(g, if L.partial { 1 } else { per }); op(g, OP_i32_ge_u); }
    for base in doubtful[..] { lget(g, base); i32Const(g, 0); op(g, OP_i32_ne); op(g, OP_i32_and); }
    if sound != 0 { lget(g, sound); op(g, OP_i32_and); }
    for &port, pi in ports[..] {
        if appends && pi == 0 {
            port.cursor = emitOffsetAddress(g, f, append.base, append.length, port.stride);
            continue;
        }
        port.cursor = local32(g, f);
        port.memory = memories[port.stream];
        if port.stream == 0 && !ranged && pointer != 0 { lget(g, index); lset(g, port.cursor); continue; }
        if port.column < 0 { port.base = bases[port.stream]; port.length = n.words[p.streams[port.stream].length].a; }
        var checked = false;
        for other in ports[..pi] { if other.start == port.start && other.index == port.index && port.column >= 0 { checked = true; } }
        if port.index == counter {
            if !checked { lget(g, end); lget(g, port.length); op(g, OP_i32_le_u); op(g, OP_i32_and); }
            lget(g, port.base);
            lget(g, index); i32Const(g, port.stride); op(g, OP_i32_mul); op(g, OP_i32_add);
        } else {
            // An index wraps as a whole, so the last one cannot be less than the first.
            let start = local32(g, f);
            let stop_at = local32(g, f);
            threeWord(g, f, n, port.index); ltee(g, start); lget(g, trips); op(g, OP_i32_add); ltee(g, stop_at);
            lget(g, start); op(g, OP_i32_ge_u); op(g, OP_i32_and);
            lget(g, stop_at); lget(g, port.length); op(g, OP_i32_le_u); op(g, OP_i32_and);
            lget(g, port.base); lget(g, start); i32Const(g, port.stride); op(g, OP_i32_mul); op(g, OP_i32_add);
        }
        lset(g, port.cursor);
    }
    for port, pi in ticks[..] {
        if appends || port.memory != 0 { continue; }
        // Nothing that all steps or a turn read is written by the steps.
        for to in ports[..] {
            if !to.written || ((to.column >= 0 || port.column >= 0) && (port.start != to.start || port.column != to.column)) { continue; }
            lget(g, if pi < single { port.cursor } else { port.base }); lget(g, to.cursor); lget(g, trips); i32Const(g, to.stride); op(g, OP_i32_mul); op(g, OP_i32_add); op(g, OP_i32_ge_u);
            lget(g, to.cursor);
            if pi < single { lget(g, port.cursor); i32Const(g, port.stride); op(g, OP_i32_add); }
            else { lget(g, port.base); lget(g, port.length); i32Const(g, port.stride); op(g, OP_i32_mul); op(g, OP_i32_add); }
            op(g, OP_i32_ge_u);
            op(g, OP_i32_or); op(g, OP_i32_and);
        }
    }
    for to, ti in ports[..] {
        if appends || !to.written { continue; }
        for from, fi in ports[..] {
            if fi == ti || (from.written && fi < ti) || from.memory != 0 { continue; }
            // Columns are storage of their own.
            if (to.column >= 0 || from.column >= 0) && (from.start != to.start || from.column != to.column) { continue; }
            // Each distance is at least the span it has to clear, unless the ranges overlap.
            lget(g, from.cursor); lget(g, to.cursor); op(g, OP_i32_sub);
            lget(g, trips); i32Const(g, to.stride); op(g, OP_i32_mul); op(g, OP_i32_ge_u);
            lget(g, to.cursor); lget(g, from.cursor); op(g, OP_i32_sub);
            lget(g, trips); i32Const(g, from.stride); op(g, OP_i32_mul); op(g, OP_i32_ge_u); op(g, OP_i32_and);
            if !from.written && p.updates == 1 && from.stride == to.stride {
                lget(g, from.cursor); lget(g, to.cursor); op(g, OP_i32_eq); op(g, OP_i32_or);
            }
            op(g, OP_i32_and);
        }
    }
    let entered = open(g, f, OP_if_);
    let done = local32(g, f);
    if lanes { laneGroups(g, f, L, n, p, stores[..], sums, terms, stop, ports[..], ticks, places[..], counter, trips, done, most); }
    else { lget(g, trips); lset(g, done); }
    // The counter and the carries still have their first values here.
    for sum in sums[..] { if sum.closed { laneSeries(g, f, n, sum, L.slope[sum.whole], done); } }
    for state in states[..] {
        if state.set != 0 {
            var some: u32 = 0;
            if L.leaves { lget(g, done); some = open(g, f, OP_if_); }
            threeWord(g, f, n, state.set); lset(g, state.local);
            if L.leaves { popCheckedArraysAt(f, some); close(g, f); }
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
    if !counted {
        lget(g, index); lget(g, done);
        if pointer > 1 { i32Const(g, pointer); op(g, OP_i32_mul); }
        op(g, OP_i32_add); lset(g, index);
    }
    if across != 0 {
        // No step is left for the loop around it, if the inner one has none.
        lget(g, last); lget(g, first); lget(g, index); lget(g, end); op(g, OP_i32_eq); op(g, OP_select); lset(g, first);
        f.resume_loop = across; f.resume_unit = m.unit; f.resume_at = index;
    }
    popCheckedArraysAt(f, entered);
    close(g, f);
    if appends { popCheckedArraysAt(f, long); close(g, f); }
    p.vectorized = true;
    threeReport(g, f, id, "lanes", if across != 0 { "across" } else if p.inner.id != 0 { "turns" } else if appends { "append" } else if stores.len != 0 { "store" } else if stop != 0 { "search" } else { "reduce" }, p, n);
    return true, !lanes && !appends && !counted && stop == 0 && ports.len == 0 && ticks.len == 0, Error.none;
}
// Read the elements of one group.
fn laneLoads(g: Generator&, f: Fn&, L: Lanes&, n: const three::Net&, p: const ThreePlan&, ports: const LanePort[:], places: const u32[:], group: u32) {
    for read, ri in p.reads[..] {
        let t = n.words[read.item].ty;
        if L.uses[read.item] == 0 || L.turning[read.item] || L.fixed[read.item] { continue; }
        let pi = places[ri * 2];
        for part in 0..laneParts(L, laneBytes(t)) {
            laneLoad(g, f, L, ports[pi], pi, places[ri * 2 + 1], laneBytes(t), group * L.steps * ports[pi].stride, part);
            if t == wasmty::boolean { v128Const4(g, 0); simdOp(g, SIMD_i8x16_ne); }
            lset(g, L.loads[ri * 16 + part]);
        }
    }
}
// True when evaluating `id` as a scalar word cannot divide or trap.
recursive fn laneTurnSafe(n: const three::Net&, id: u32, depth: u32 = 0) -> bool {
    if id == 0 { return true; }
    if depth > 24 { return false; }
    let w .= n.words[id];
    if w.form == three::Form.literal || w.form == three::Form.input { return true; }
    if w.form == three::Form.choose {
        return laneTurnSafe(n, w.a, depth + 1) && laneTurnSafe(n, w.b, depth + 1) && laneTurnSafe(n, w.c, depth + 1);
    }
    if w.form != three::Form.operation { return false; }
    if w.op == core::Op.div || w.op == core::Op.rem { return false; }
    return laneTurnSafe(n, w.a, depth + 1) && (w.b == 0 || laneTurnSafe(n, w.b, depth + 1));
}
// Decompose a u32 index inside `laneTurn` as `base + k * step` where `base` and
// `step` do not depend on any turning word and cannot trap.
recursive fn laneTurnAffine(L: const Lanes&, n: const three::Net&, id: u32, k: u32, depth: u32 = 0) -> bool, u32, u32, u32 {
    if depth > 8 || id == 0 || n.words[id].ty != wasmty::u32_ { return false, 0, 0, 0; }
    if !L.turning[id] { return laneTurnSafe(n, id), id, 0, 0; }
    if id == k { return true, 0, 0, 1; }
    let w .= n.words[id];
    if w.form != three::Form.operation { return false, 0, 0, 0; }
    if w.op == core::Op.add {
        let ok1, b1, s1, l1 = laneTurnAffine(L, n, w.a, k, depth + 1);
        if !ok1 { return false, 0, 0, 0; }
        let ok2, b2, s2, l2 = laneTurnAffine(L, n, w.b, k, depth + 1);
        if !ok2 { return false, 0, 0, 0; }
        if b1 != 0 && b2 != 0 { return false, 0, 0, 0; }
        if (s1 != 0 || l1 != 0) && (s2 != 0 || l2 != 0) { return false, 0, 0, 0; }
        return true, if b1 != 0 { b1 } else { b2 }, if s1 != 0 { s1 } else { s2 }, if l1 != 0 { l1 } else { l2 };
    }
    if w.op == core::Op.mul {
        if w.a == k && !L.turning[w.b] && laneTurnSafe(n, w.b) {
            if three::isLiteral(n, w.b) { return true, 0, 0, (n.words[w.b].a & 0xffffffff) as u32; }
            return true, 0, w.b, 0;
        }
        if w.b == k && !L.turning[w.a] && laneTurnSafe(n, w.a) {
            if three::isLiteral(n, w.a) { return true, 0, 0, (n.words[w.a].a & 0xffffffff) as u32; }
            return true, 0, w.a, 0;
        }
    }
    if w.op == core::Op.shift_left && w.a == k && three::isLiteral(n, w.b) {
        let sh = (n.words[w.b].a & 31) as u32;
        return true, 0, 0, (1 as u32) << sh;
    }
    return false, 0, 0, 0;
}
// Run the loop inside of a step for a group, until no step takes another turn.
// An index outside of its array leaves the lanes before the group has done
// anything. The scalar loop takes the same steps and gets to the error.
fn laneTurn(g: Generator&, f: Fn&, L: Lanes&, n: three::Net&, p: const ThreePlan&, first: i64, ticks: const LanePort[:], places: const u32[:], counter: u32, leave: u32) {
    let count = n.words.len;
    let index = n.words[counter].a;
    let live = p.inner.live;
    let width_of = L.masks[live] as u32;
    threeSetPort(n, counter, L.now);
    // The words of a turn.
    var within: bool[>..] = [];
    for _ in 0..count { within.push(false); }
    within[p.inner.goes] = true;
    for turn in p.turns[..] { within[turn.next] = true; within[turn.kept] = true; }
    for test in p.tests[..] { within[test] = true; }
    for read in p.reads[p.inner.first..p.inner.last] { if L.turning[read.item] { within[read.index] = true; } }
    for k in 1..count {
        let w .= n.words[count - k];
        if !within[count - k] || (w.form != three::Form.operation && w.form != three::Form.choose) { continue; }
        within[w.a] = true; within[w.b] = true; within[w.c] = true;
    }
    // What the turns take from the step is ready ahead of the first one.
    var wanted: bool[>..] = [];
    var loaded: bool[>..] = [];
    for w, at in n.words[..] {
        wanted.push(false);
        let inside = w.form == three::Form.operation || w.form == three::Form.choose;
        loaded.push(inside && (loaded[w.a] || loaded[w.b] || loaded[w.c]));
        for read in p.reads[p.inner.first..p.inner.last] { if read.item == at && L.turning[at] { loaded[at] = true; } }
        if inside && within[at] && L.turning[at] && L.checked[at] == 1 { wanted[w.a] = true; wanted[w.b] = true; wanted[w.c] = true; }
    }
    for at in 1..count {
        let id = at as u32;
        if !wanted[at] || L.turning[at] || L.checked[at] != 1 || L.fixed[at] || L.line[at] || L.slots[at] >= 0 || L.chain[at] >= 0 { continue; }
        let width = if L.masks[at] != 0 { L.masks[at] as u32 } else { laneBytes(n.words[at].ty) };
        L.uses[at] = max(L.uses[at], 2);
        for part in 0..laneParts(L, width) { lanePart(g, f, L, n, id, width, part); op(g, OP_drop); }
    }
    for turn in p.turns[..] {
        let ty = n.words[turn.reg].ty;
        if turn.even {
            threeWord(g, f, n, turn.seed);
            if n.words[turn.reg].a == three::missing { threeSetPort(n, turn.reg, threeLocalSlot(g, f, ty)); }
            lset(g, n.words[turn.reg].a);
            if turn.kept == 0 { continue; }
        }
        let reg = if turn.even { turn.last } else { turn.reg };
        let width = if ty == wasmty::boolean { L.masks[reg] as u32 } else { laneBytes(ty) };
        for part in 0..laneParts(L, width) { lanePart(g, f, L, n, turn.seed, width, part); laneSetRegister(g, f, L, reg, part); }
    }
    if live != 0 {
        for part in 0..laneParts(L, width_of) {
            if p.inner.entry == p.yes { v128Const4(g, 0xffffffff); } else { lanePart(g, f, L, n, p.inner.entry, width_of, part); }
            laneSetRegister(g, f, L, live, part);
        }
    }
    L.before = L.group;
    L.group += 1;
    // Counted inner loop with a single uniform `k < end` guard: hoist linear
    // bounds checks and step byte cursors directly across turns.
    var k_word: u32 = 0;
    var end_word: u32 = 0;
    var hoisted: bool[>..] = [];
    var step_loc: u32[>..] = [];
    var step_const: u32[>..] = [];
    for _ in 0..ticks.len { hoisted.push(false); step_loc.push(three::missing); step_const.push(0); }
    if live == 0 && p.tests.len == 1 && !loaded[p.tests[0]] {
        let tw .= n.words[p.tests[0]];
        var cand_k: u32 = 0;
        var cand_end: u32 = 0;
        if tw.form == three::Form.operation && n.words[tw.a].ty == wasmty::u32_ {
            if tw.op == core::Op.less { cand_k = tw.a; cand_end = tw.b; }
            else if tw.op == core::Op.greater { cand_k = tw.b; cand_end = tw.a; }
        }
        if cand_k != 0 && cand_end != 0 && !L.turning[cand_end] && laneTurnSafe(n, cand_end) {
            for turn in p.turns[..] {
                if !turn.even || turn.reg != cand_k || turn.kept != 0 { continue; }
                let nw .= n.words[turn.next];
                if nw.form == three::Form.operation && nw.op == core::Op.add &&
                    ((nw.a == cand_k && three::isLiteral(n, nw.b) && three::literalU64(n, nw.b) == 1) ||
                     (nw.b == cand_k && three::isLiteral(n, nw.a) && three::literalU64(n, nw.a) == 1)) {
                    k_word = cand_k;
                    end_word = cand_end;
                    break;
                }
            }
        }
    }
    var end_loc: u32 = 0;
    var run_loop: u32 = 0;
    var done: u32 = 0;
    let again = if k_word != 0 { 0 } else { local32(g, f) };
    if k_word != 0 {
        end_loc = local32(g, f);
        threeWord(g, f, n, end_word); lset(g, end_loc);
        lget(g, n.words[k_word].a); lget(g, end_loc); op(g, OP_i32_lt_u);
        run_loop = open(g, f, OP_if_);
        let last_k = local32(g, f);
        lget(g, end_loc); i32Const(g, 1); op(g, OP_i32_sub); lset(g, last_k);
        var seen_tick: bool[>..] = [];
        for _ in 0..ticks.len { seen_tick.push(false); }
        for read, ri in p.reads[..] {
            if !L.turning[read.item] { continue; }
            let pi = places[ri * 2];
            if seen_tick[pi] { continue; }
            seen_tick[pi] = true;
            let port = ticks[pi];
            let ok, base_w, step_w, step_l = laneTurnAffine(L, n, port.index, k_word);
            if !ok { continue; }
            if step_w == 0 && (step_l as u64) * (port.stride as u64) > 0xffffffff { continue; }
            hoisted[pi] = true;
            let single = L.fixed[read.item];
            var b_loc: u32 = 0;
            if base_w != 0 { b_loc = local32(g, f); threeWord(g, f, n, base_w); lset(g, b_loc); }
            var s_loc: u32 = 0;
            if step_w != 0 { s_loc = local32(g, f); threeWord(g, f, n, step_w); lset(g, s_loc); }
            if single { i64Const(g, 1); }
            else if p.inner.whole { lget(g, L.limit); lget(g, L.now); op(g, OP_i32_sub); op(g, OP_i64_extend_i32_u); }
            else { i64Const(g, L.steps as i64); }
            if base_w != 0 { lget(g, b_loc); op(g, OP_i64_extend_i32_u); op(g, OP_i64_add); }
            if step_w != 0 || step_l != 0 {
                lget(g, last_k); op(g, OP_i64_extend_i32_u);
                if step_w != 0 { lget(g, s_loc); op(g, OP_i64_extend_i32_u); } else { i64Const(g, step_l as i64); }
                op(g, OP_i64_mul);
                op(g, OP_i64_add);
            }
            lget(g, port.length); op(g, OP_i64_extend_i32_u); op(g, wasm::OP_i64_gt_u);
            br(g, f, OP_br_if, leave);
            lget(g, port.base);
            var have_idx = false;
            if base_w != 0 { lget(g, b_loc); have_idx = true; }
            if step_w != 0 || step_l != 0 {
                lget(g, n.words[k_word].a);
                if step_w != 0 { lget(g, s_loc); op(g, OP_i32_mul); }
                else if step_l != 1 { i32Const(g, step_l); op(g, OP_i32_mul); }
                if have_idx { op(g, OP_i32_add); }
                have_idx = true;
            }
            if have_idx {
                if port.stride != 1 { i32Const(g, port.stride); op(g, OP_i32_mul); }
                op(g, OP_i32_add);
            }
            lset(g, port.cursor);
            if step_w != 0 {
                step_loc[pi] = local32(g, f);
                lget(g, s_loc);
                if port.stride != 1 { i32Const(g, port.stride); op(g, OP_i32_mul); }
                lset(g, step_loc[pi]);
            } else if step_l != 0 {
                step_const[pi] = step_l * port.stride;
            }
        }
    } else {
        done = open(g, f, OP_block);
    }
    let top = open(g, f, OP_loop);
    if k_word == 0 {
        for test in p.tests[..] { if !loaded[test] { threeWord(g, f, n, test); op(g, OP_i32_eqz); br(g, f, OP_br_if, done); } }
    }
    var ready: bool[>..] = [];
    for _ in 0..ticks.len { ready.push(false); }
    for read, ri in p.reads[..] {
        if !L.turning[read.item] { continue; }
        let pi = places[ri * 2];
        let port = ticks[pi];
        let single = L.fixed[read.item];
        if !ready[pi] {
            ready[pi] = true;
            if !hoisted[pi] {
                threeWord(g, f, n, port.index); ltee(g, port.cursor);
                if single { lget(g, port.length); op(g, OP_i32_ge_u); }
                else {
                    op(g, OP_i64_extend_i32_u);
                    // A loop around this one would write other elements first.
                    if p.inner.whole { lget(g, L.limit); lget(g, L.now); op(g, OP_i32_sub); op(g, OP_i64_extend_i32_u); } else { i64Const(g, L.steps as i64); }
                    op(g, OP_i64_add);
                    lget(g, port.length); op(g, OP_i64_extend_i32_u); op(g, wasm::OP_i64_gt_u);
                }
                br(g, f, OP_br_if, leave);
                lget(g, port.base); lget(g, port.cursor); i32Const(g, port.stride); op(g, OP_i32_mul); op(g, OP_i32_add); lset(g, port.cursor);
            }
        }
        let t = n.words[read.item].ty;
        if single {
            threeEmitFastLoad(g, ThreeStream { zero_base: true, stride: 1, mem_idx: port.memory }, port.cursor, t, places[ri * 2 + 1]);
            if n.words[read.item].a == three::missing { threeSetPort(n, read.item, threeLocalSlot(g, f, t)); }
            lset(g, n.words[read.item].a);
            continue;
        }
        if L.uses[read.item] == 0 { continue; }
        for part in 0..laneParts(L, laneBytes(t)) {
            laneLoad(g, f, L, port, (first + pi) as u32, places[ri * 2 + 1], laneBytes(t), 0, part);
            if t == wasmty::boolean { v128Const4(g, 0); simdOp(g, SIMD_i8x16_ne); }
            lset(g, L.loads[ri * 16 + part]);
        }
    }
    if k_word == 0 {
        for test in p.tests[..] { if loaded[test] { threeWord(g, f, n, test); op(g, OP_i32_eqz); br(g, f, OP_br_if, done); } }
    }
    for at in 1..count {
        if !within[at] || !L.turning[at] || !L.fixed[at] || L.checked[at] != 1 || L.uses[at] == 0 { continue; }
        laneWord(g, f, L, n, at as u32, 0);
        if L.held[at] == three::missing { L.held[at] = local(g, f, VT_v128); }
        lset(g, L.held[at]);
    }
    if live != 0 {
        for part in 0..laneParts(L, width_of) {
            lanePart(g, f, L, n, p.inner.goes, width_of, part);
            if part != 0 { simdOp(g, SIMD_v128_or); }
        }
        simdOp(g, SIMD_v128_any_true);
        if p.inner.changes { lset(g, again); } else { op(g, OP_i32_eqz); br(g, f, OP_br_if, done); }
    }
    // All of the next registers come from the ones of this turn.
    for turn in p.turns[..] {
        let ty = n.words[turn.reg].ty;
        if turn.even { threeWord(g, f, n, turn.next); if turn.kept == 0 { continue; } }
        let width = if ty == wasmty::boolean { L.masks[if turn.even { turn.last } else { turn.reg }] as u32 } else { laneBytes(ty) };
        for part in 0..laneParts(L, width) { lanePart(g, f, L, n, if turn.even { turn.kept } else { turn.next }, width, part); }
    }
    if live != 0 {
        for part in 0..laneParts(L, width_of) { lanePart(g, f, L, n, p.inner.goes, width_of, part); }
        for part in 0..laneParts(L, width_of) { laneSetRegister(g, f, L, live, laneParts(L, width_of) - 1 - part); }
    }
    for k in 0..p.turns.len {
        let turn = p.turns[p.turns.len - 1 - k];
        let ty = n.words[turn.reg].ty;
        let reg = if turn.even { turn.last } else { turn.reg };
        let width = if ty == wasmty::boolean { L.masks[reg] as u32 } else { laneBytes(ty) };
        if !turn.even || turn.kept != 0 { for part in 0..laneParts(L, width) { laneSetRegister(g, f, L, reg, laneParts(L, width) - 1 - part); } }
        if turn.even { lset(g, n.words[turn.reg].a); }
    }
    if k_word != 0 {
        for pi in 0..ticks.len {
            if !hoisted[pi] { continue; }
            if step_loc[pi] != three::missing { lget(g, ticks[pi].cursor); lget(g, step_loc[pi]); op(g, OP_i32_add); lset(g, ticks[pi].cursor); }
            else if step_const[pi] != 0 { lget(g, ticks[pi].cursor); i32Const(g, step_const[pi]); op(g, OP_i32_add); lset(g, ticks[pi].cursor); }
        }
        lget(g, n.words[k_word].a); lget(g, end_loc); op(g, OP_i32_lt_u);
        br(g, f, OP_br_if, top);
        close(g, f);
        popCheckedArraysAt(f, run_loop);
        close(g, f);
    } else {
        if p.inner.changes { lget(g, again); }
        br(g, f, if p.inner.changes { OP_br_if } else { OP_br }, top);
        close(g, f);
        close(g, f);
    }
    for turn in p.turns[..] {
        let ty = n.words[turn.reg].ty;
        // What comes after the loop can need the bits of a register.
        if turn.last != 0 && L.canon[turn.last] && !L.canon[turn.reg] {
            for part in 0..laneParts(L, laneBytes(ty)) {
                if turn.even && turn.kept == 0 { lget(g, n.words[turn.reg].a); laneSplat(g, ty); }
                else { lget(g, L.regs[(L.reg[turn.last] as i64) * 16 + part]); }
                if laneBytes(ty) == 8 { laneCanon64(g, f, L, true); } else { laneCanon32(g, f, L, true); }
                laneSetRegister(g, f, L, turn.last, part);
            }
            continue;
        }
        if !turn.even || turn.last == 0 || turn.kept != 0 { continue; }
        let width = if ty == wasmty::boolean { L.masks[turn.last] as u32 } else { laneBytes(ty) };
        for part in 0..laneParts(L, width) {
            if ty == wasmty::boolean { i32Const(g, 0); lget(g, n.words[turn.reg].a); op(g, OP_i32_sub); simdOp(g, SIMD_i8x16_splat); }
            else { lget(g, n.words[turn.reg].a); laneSplat(g, ty); }
            laneSetRegister(g, f, L, turn.last, part);
        }
    }
    L.group += 1;
    threeSetPort(n, counter, index);
}
fn laneSetRegister(g: Generator&, f: Fn&, L: Lanes&, reg: u32, part: u32) {
    let at = (L.reg[reg] as i64) * 16 + part;
    if L.regs[at] == 0 { L.regs[at] = local(g, f, VT_v128); }
    lset(g, L.regs[at]);
}
// The loops over whole groups, from the cursors on. Sets `done` to the number
// of steps taken.
fn laneGroups(g: Generator&, f: Fn&, L: Lanes&, n: three::Net&, p: const ThreePlan&, stores: const ThreeStore[:], sums: LaneSum[>..]&, terms: LaneTerm[>..]&,
              stop: u32, ports: const LanePort[:], ticks: const LanePort[:], places: const u32[:], counter: u32, trips: u32, done: u32, most: u32) {
    let count = n.words.len;
    var per = L.steps;
    let inner = p.inner.id != 0;
    let index = n.words[counter].a;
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
        if L.checked[at] != 1 || L.uses[at] == 0 || !(L.fixed[at] || L.line[at]) || L.turning[at] { continue; }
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
        if !L.line[at] { continue; }
        laneConst(g, laneBytes(n.words[at].ty), L.slope[at] * per);
        L.more[at] = local(g, f, VT_v128);
        lset(g, L.more[at]);
    }
    for _ in 0..(count * 64) { L.kept.push(0); L.stamp.push(0); }
    var reads: u32 = 0;
    for read in p.reads[..] {
        if L.uses[read.item] != 0 { reads += 1; }
        for k in 0..16 {
            let needed = L.uses[read.item] != 0 && (k as u32) < laneParts(L, laneBytes(n.words[read.item].ty));
            L.loads.push(if needed { local(g, f, VT_v128) } else { 0 });
        }
    }
    for _ in 0..((ports.len + ticks.len) * 64) { L.raws.push(0); L.raw_stamp.push(0); }
    // Sixty-four bytes per turn while they last, then one group.
    var blocks: u32 = 64 / (per * L.fields * most);
    if L.leaves || blocks == 0 || reads > 8 || count > 160 || L.partial { blocks = 1; }
    else if L.limit != three::missing && scalarAtMost(f, L.limit, per * blocks - 1) { blocks = 1; }
    // Without memory to wait for, the products of a chain take the longest.
    else if L.chains.len != 0 && ports.len == 0 { blocks *= 2; }
    if L.known != 0 { blocks = max(1, min(blocks, L.known / per)); }
    // All steps in one turn.
    let once = !L.leaves && L.known == per * blocks;
    while !once && blocks & (blocks - 1) != 0 { blocks &= blocks - 1; }
    for &chain in L.chains[..] {
        if L.checked[chain.word] != 1 { continue; }
        let width = laneBytes(chain.ty);
        let start = local(g, f, if width == 8 { VT_i64 } else { VT_i32 });
        threeWord(g, f, n, chain.word, 0, false); lset(g, start);
        if chain.last {
            // An early exit can leave before the first turn.
            chain.held = local(g, f, VT_v128);
            lget(g, chain.local); laneSplat(g, chain.ty); lset(g, chain.held);
        }
        for part in 0..laneParts(L, width) {
            var times: u64[2] = [0; 2];
            var plus: u64[2] = [0; 2];
            for k in 0..(16 / width) {
                let a, b = laneChainSteps(chain, part * (16 / width) + k);
                times[k * width / 8] |= (a & three::widthMask(width * 8)) << ((k * width % 8) * 8);
                plus[k * width / 8] |= (b & three::widthMask(width * 8)) << ((k * width % 8) * 8);
            }
            lget(g, start); laneSplat(g, chain.ty);
            v128ConstWords(g, (times[0] & 0xffffffff) as u32, (times[0] >> 32) as u32, (times[1] & 0xffffffff) as u32, (times[1] >> 32) as u32);
            simdOp(g, SIMD_i16x8_mul - 32 + 32 * laneLog(width));
            v128ConstWords(g, (plus[0] & 0xffffffff) as u32, (plus[0] >> 32) as u32, (plus[1] & 0xffffffff) as u32, (plus[1] >> 32) as u32);
            simdOp(g, SIMD_i8x16_add + 32 * laneLog(width));
            chain.parts[part] = local(g, f, VT_v128);
            lset(g, chain.parts[part]);
        }
        for part in laneParts(L, width)..(blocks * laneParts(L, width)) { chain.parts[part] = local(g, f, VT_v128); }
    }
    var accs: u32[>..] = [];
    for &scan in L.scans[..] {
        if L.checked[scan.word] != 1 { continue; }
        scan.run = local(g, f, VT_v128);
        let boolean = n.words[scan.word].ty == wasmty::boolean;
        if boolean { i32Const(g, 0); }
        lget(g, n.words[scan.word].a);
        if boolean { op(g, OP_i32_sub); }
        laneSplat(g, if boolean { wasmty::u8_ } else { n.words[scan.word].ty }); lset(g, scan.run);
        if stop != 0 { scan.back = local(g, f, VT_v128); }
    }
    for &sum in sums[..] {
        if sum.terms != 0 && !sum.scanned && !sum.closed {
            for &term in terms[sum.term..(sum.term + sum.terms)] { term.count = constLocal(g, f, 0); }
            continue;
        }
        if sum.pitch != 0 {
            for other in sums[..] { if other.base != 0 && other.shift == sum.shift && other.ty == sum.ty { sum.base = other.base; } }
            if sum.base != 0 { continue; }
            let wide = three::isWide(sum.ty);
            threeWord(g, f, n, sum.shift);
            if wide != three::isWide(n.words[sum.shift].ty) { op(g, if wide { OP_i64_extend_i32_u } else { OP_i32_wrap_i64 }); }
            sum.base = local(g, f, if wide { VT_i64 } else { VT_i32 });
            lset(g, sum.base);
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
    if inner {
        L.now = local32(g, f);
        lget(g, index); lset(g, L.now);
        for at in 0..((p.turns.len + 1) * 16) { L.regs.push(0); }
    }
    let before = g.s.code.len;
    for round in 0..2 {
        if round == 1 && (if inner { L.small == L.steps } else { blocks == 1 || once }) { break; }
        let turn = if round == 0 { blocks } else { 1 };
        lget(g, trips);
        // An earlier pass can have done a part.
        if once { i32Const(g, L.known); op(g, OP_i32_eq); ltee(g, done); }
        else {
            i32Const(g, if round == 0 { ~(per * blocks - 1) } else { (per * blocks - 1) & ~(L.small - 1) });
            op(g, OP_i32_and);
            // The scalar loop goes on where the wide groups had to stop.
            if inner && round == 1 { i32Const(g, 0); lget(g, left); op(g, OP_i32_eqz); op(g, OP_select); }
            ltee(g, left);
        }
        let some = open(g, f, OP_if_);
        // Without an early exit, count with the first cursor.
        let direct = !L.leaves && ports.len != 0 && !once;
        if inner && round == 1 {
            L.steps = L.small;
            per = L.small;
            for at in 1..count { if L.more[at] != 0 { laneConst(g, laneBytes(n.words[at].ty), L.slope[at] * per); lset(g, L.more[at]); } }
        }
        if direct { lget(g, left); i32Const(g, ports[0].stride); op(g, OP_i32_mul); lget(g, ports[0].cursor); op(g, OP_i32_add); lset(g, left); }
        for &chain in L.chains[..] {
            if L.checked[chain.word] != 1 { continue; }
            let parts = laneParts(L, laneBytes(chain.ty));
            laneStride(g, f, chain, per);
            for part in parts..(turn * parts) { laneAdvance(g, chain, chain.parts[part - parts], chain.parts[part]); }
            if turn != 1 { laneStride(g, f, chain, turn * per); }
        }
        let out = if L.leaves { open(g, f, OP_block) } else { 0 };
        let top = if once { 0 } else { open(g, f, OP_loop) };
        for group in 0..turn {
            L.group += 1;
            L.place = group as u32;
            L.before = 0;
            laneLoads(g, f, L, n, p, ports, places, group as u32);
            if inner { laneTurn(g, f, L, n, p, ports.len, ticks, places, counter, out); }
            for scan in L.scans[..] { if scan.back != 0 { lget(g, scan.run); lset(g, scan.back); } }
            if stop != 0 {
                // A test that is the same on every step has no width of its own.
                let width: u32 = if L.masks[stop] == 0 { 16 / per } else { L.masks[stop] as u32 };
                for part in 0..(per * width / 16) {
                    lanePart(g, f, L, n, stop, width, part);
                    if part != 0 { simdOp(g, SIMD_v128_or); }
                }
                simdOp(g, SIMD_v128_any_true);
                var backs = false;
                for scan in L.scans[..] { if scan.back != 0 { backs = true; } }
                if backs {
                    // The test can have moved the carries past the group.
                    let some_exit = open(g, f, OP_if_);
                    for scan in L.scans[..] { if scan.back != 0 { lget(g, scan.back); lset(g, scan.run); } }
                    br(g, f, OP_br, out);
                    popCheckedArraysAt(f, some_exit);
                    close(g, f);
                } else { br(g, f, OP_br_if, out); }
            }
            for port, pi in ports { if port.written { laneStore(g, f, L, n, stores, port, pi as u32, group * per * port.stride); } }
            for sum in sums[..] {
                if sum.closed { continue; }
                if sum.pitch != 0 { lanePlaces(g, f, L, n, sum); continue; }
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
            for scan in L.scans[..] {
                if scan.op != core::Op.none || L.stamp[(scan.word as i64) * 64 + laneLog(scan.width) * 16] == L.group { continue; }
                laneScanGroup(g, f, L, n, scan);
            }
            for sum, si in sums[..] {
                var first = sum.pitch != 0;
                for other in sums[..si] { if other.pitch != 0 && other.base == sum.base { first = false; } }
                if !first { continue; }
                let wide = three::isWide(sum.ty);
                lget(g, sum.base);
                if wide { i64Const(g, (sum.pitch * per) as i64); op(g, OP_i64_add); } else { i32Const(g, sum.pitch * per); op(g, OP_i32_add); }
                lset(g, sum.base);
            }
            for at in 1..count {
                if L.held[at] == three::missing || !L.line[at] { continue; }
                let width = laneBytes(n.words[at].ty);
                lget(g, L.held[at]);
                lget(g, L.more[at]);
                simdOp(g, SIMD_i8x16_add + 32 * laneLog(width));
                lset(g, L.held[at]);
            }
            if inner { lget(g, L.now); i32Const(g, per); op(g, OP_i32_add); lset(g, L.now); }
        }
        for chain in L.chains[..] {
            if L.checked[chain.word] != 1 { continue; }
            let parts = turn * laneParts(L, laneBytes(chain.ty));
            if chain.last { lget(g, chain.parts[parts - 1]); lset(g, chain.held); }
            for part in 0..parts { laneAdvance(g, chain, chain.parts[part], chain.parts[part]); }
        }
        for port, pi in ports {
            if once || (pi == 0 && direct) { continue; }
            lget(g, port.cursor); i32Const(g, turn * per * port.stride); op(g, OP_i32_add); lset(g, port.cursor);
        }
        if direct {
            lget(g, ports[0].cursor); i32Const(g, turn * per * ports[0].stride); op(g, OP_i32_add); ltee(g, ports[0].cursor);
            lget(g, left); op(g, OP_i32_ne);
        } else if !once { lget(g, left); i32Const(g, turn * per); op(g, OP_i32_sub); ltee(g, left); }
        if !once { br(g, f, OP_br_if, top); close(g, f); }
        if L.leaves { close(g, f); }
        popCheckedArraysAt(f, some);
        close(g, f);
    }
    if inner { lget(g, L.now); lget(g, index); op(g, OP_i32_sub); }
    else if once { lget(g, done); i32Const(g, L.known); op(g, OP_i32_mul); }
    else {
        lget(g, trips); i32Const(g, ~(per - 1)); op(g, OP_i32_and);
        if stop != 0 { lget(g, left); op(g, OP_i32_sub); }
    }
    lset(g, done);
    if L.partial {
        lget(g, trips); i32Const(g, per - 1); op(g, OP_i32_and); ltee(g, left);
        i32Const(g, 0); op(g, OP_i32_ne);
        for port in ports {
            op(g, OP_memory_size); uleb(g, port.memory); i32Const(g, 16); op(g, OP_i32_shl);
            i32Const(g, per * port.stride); op(g, OP_i32_sub); lget(g, port.cursor); op(g, OP_i32_ge_u); op(g, OP_i32_and);
        }
        let some = open(g, f, OP_if_);
        L.group += 1;
        L.place = 0;
        laneLoads(g, f, L, n, p, ports, places, 0);
        for sum in sums[..] { if sum.pitch != 0 { lanePlaces(g, f, L, n, sum, left); } }
        lget(g, trips); lset(g, done);
        popCheckedArraysAt(f, some);
        close(g, f);
    }
    laneValues(g, L, before);
    for chain in L.chains[..] {
        if L.checked[chain.word] != 1 || chain.local == 0 { continue; }
        let width = laneBytes(chain.ty);
        if chain.last { lget(g, chain.held); lget(g, chain.held); laneShuffle(g, 16 - width, true); }
        else { lget(g, chain.parts[0]); }
        laneExtract(g, width);
        normalizeNarrow(g, tagOf(g, chain.ty));
        lset(g, chain.local);
    }
    for scan in L.scans[..] {
        if scan.op != core::Op.none || scan.local == 0 { continue; }
        laneSpread(g, scan.run, scan.width);
        if three::isFloat(n.words[scan.word].ty) { simdLaneOp(g, if scan.width == 8 { SIMD_f64x2_extract_lane } else { SIMD_f32x4_extract_lane }, 0); }
        else { laneExtract(g, if n.words[scan.word].ty == wasmty::boolean { 1 } else { scan.width }); }
        if n.words[scan.word].ty == wasmty::boolean { i32Const(g, 1); op(g, OP_i32_and); }
        else { normalizeNarrow(g, tagOf(g, n.words[scan.word].ty)); }
        lset(g, scan.local);
    }
    for sum in sums[..] {
        if sum.closed || sum.pitch != 0 { continue; }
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
            if sum.finite { continue; }
            lget(g, sum.local);
            if sum.width == 8 { canonicalizeF64Stack(g, f); } else { canonicalizeF32Stack(g, f); }
            lset(g, sum.local);
            continue;
        }
        if !sum.scanned {
            var some: u32 = 0;
            if sum.some && L.leaves { lget(g, done); some = open(g, f, OP_if_); }
            laneFinish(g, f, sum, accs[..]);
            if some != 0 { popCheckedArraysAt(f, some); close(g, f); }
            continue;
        }
        lget(g, L.scans[L.scan[sum.word]].run);
        laneExtract(g, laneBytes(sum.ty));
        if sum.ty == wasmty::boolean { i32Const(g, 1); op(g, OP_i32_and); }
        else { normalizeNarrow(g, tagOf(g, sum.ty)); }
        lset(g, sum.local);
    }
}
