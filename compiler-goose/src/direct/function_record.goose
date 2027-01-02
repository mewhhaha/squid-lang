// Squid Three with the fields of an element side by side. A statement whose
// only effect is to write elements of four words, or of two wide ones, loads
// each element as one vector and computes all of its fields at once. This needs
// no loop, and an index can be any value.
namespace squid_direct_function;
namespace three = squid_three;
namespace core = squid_check_core;
namespace emit = squid_direct_emit;
namespace reloc = squid_direct_relocations;
namespace wasmty = squid_direct_types;
namespace wasm = squid_direct_writer;
import .function;
import .function_lanes;
import .function_three;
import .three;

enum RecordForm { element, literal, same, apart, operation, choose, select, blend }
// One vector. A field that no store needs has no word, and can have any value.
struct RecordPack {
    form: RecordForm, words: u32[4], width: u32,
    op: core::Op = core::Op.none, from: Ty = 0, test: u32 = 0,
    // Other packs, counted from one.
    a: u32 = 0, b: u32 = 0, c: u32 = 0,
    // The element, and the place in it.
    item: u32 = 0, offset: u32 = 0,
    uses: u32 = 0, local: u32 = three::missing
}
// An element that the statement reads. Nothing happens unless its needs hold,
// which are some words in a row.
struct RecordItem {
    stream: u32, index: u32, site: u32, stride: u32, first: u32 = 0, needs: u32 = 0,
    address: u32 = 0, offset: u32 = 0
}
struct RecordWrite { item: u32, offset: u32, pack: u32, first: u32 = 0, needs: u32 = 0 }
root struct Records {
    items: RecordItem[>..] = [],
    // The element of each read, and the read of each word.
    owner: u32[>..] = [],
    slots: i32[>..] = [],
    packs: RecordPack[>..] = [],
    writes: RecordWrite[>..] = [],
    needs: u32[>..] = [],
    canon: bool[>..] = [],
    // How often a scalar is used outside of the vectors.
    counts: u32[>..] = [],
    known: u32[>..] = [],
    // The block that a step leaves when nothing is left to do.
    skip: u32 = 0,
    // Where the needs of the write start that is being planned.
    first: u32 = 0,
    // What one vector saves and costs, in operations.
    scalar: u32 = 0,
    vector: u32 = 0
}

// The conditions that all have to hold for `id`, apart from the bounds checks.
recursive fn recordNeeds(R: Records&, n: const three::Net&, p: const ThreePlan&, id: u32, first: u32, depth: u32 = 0) -> bool {
    if id == p.yes { return true; }
    if depth > 24 || R.needs.len >= 256 { return false; }
    let w .= n.words[id];
    if w.form == three::Form.operation && w.op == core::Op.and_ { return recordNeeds(R, n, p, w.a, first, depth + 1) && recordNeeds(R, n, p, w.b, first, depth + 1); }
    if w.form == three::Form.operation && w.op == core::Op.less {
        for stream in p.streams[..] { if stream.length == w.b { return true; } }
    }
    for old in R.needs[first..] { if old == id { return true; } }
    R.needs.push(id);
    return true;
}
fn recordFloatOp(op: core::Op) -> bool {
    match op {
        add, sub, mul, div, min, max, neg, abs, sqrt, floor, ceil, trunc => { return true; },
        _ => { return false; },
    }
}
fn recordIntOp(op: core::Op, width: u32) -> bool {
    match op {
        add, sub, neg, mul, bit_and, bit_or, bit_xor, bit_not => { return op != core::Op.mul || width == 4; },
        _ => { return false; },
    }
}
fn recordKind(R: const Records&, n: const three::Net&, id: u32) -> u64 {
    let w .= n.words[id];
    if R.slots[id] >= 0 { return 1000 + R.owner[R.slots[id]] as u64; }
    if w.form == three::Form.operation { return 100 + three::opTag(w.op); }
    return if w.form == three::Form.choose { 2 } else { 1 };
}
fn recordAdd(R: Records&, made: RecordPack, cost: u32) -> u32 {
    R.packs.push(made);
    R.vector += cost;
    return R.packs.len as u32;
}
fn recordCanon(R: const Records&, n: const three::Net&, words: const u32[4]&) -> bool {
    for word in words { if word != 0 && three::isFloat(n.words[word].ty) && R.canon[word] { return true; } }
    return false;
}
// Whether a word has no bit set if the write happens.
fn recordZero(R: const Records&, n: const three::Net&, id: u32) -> bool {
    if laneZero(n, id) { return true; }
    for need in R.needs[R.first..] {
        let w .= n.words[need];
        if w.form == three::Form.operation && w.op == core::Op.equal && ((w.a == id && laneZero(n, w.b)) || (w.b == id && laneZero(n, w.a))) { return true; }
    }
    return false;
}
// Whether field `k` of a pack that does not need it is zero anyway.
recursive fn recordZeros(R: const Records&, n: const three::Net&, p: const ThreePlan&, id: u32, k: u32) -> bool {
    let made .= R.packs[id - 1];
    if made.words[k] != 0 { return recordZero(R, n, made.words[k]); }
    match made.form {
        element => {
            for read, at in p.reads[..] {
                if R.owner[at] == made.item && read.offset == made.offset + k * made.width && laneBytes(n.words[read.item].ty) == made.width { return recordZero(R, n, read.item); }
            }
            return false;
        },
        literal => { return true; },
        operation => {
            // A product with a literal, where that has no value, is one of two zeros.
            return (made.op == core::Op.add || made.op == core::Op.sub || made.op == core::Op.mul) &&
                recordZeros(R, n, p, made.a, k) && recordZeros(R, n, p, made.b, k);
        },
        choose => { return recordZeros(R, n, p, made.a, k) && recordZeros(R, n, p, made.b, k); },
        _ => { return false; },
    }
}
// The vector of these words, or zero if there is no good one.
recursive fn recordPack(R: Records&, n: const three::Net&, p: const ThreePlan&, words: const u32[4]&, width: u32, depth: u32 = 0) -> u32 {
    if depth > 24 || R.packs.len > 64 { return 0; }
    for &old, at in R.packs[..] {
        var equal = old.width == width;
        for k in 0..4 { if old.words[k] != words[k] { equal = false; } }
        if equal { old.uses += 1; return (at + 1) as u32; }
    }
    let count = 16 / width;
    var first: u32 = 0;
    while first < count && words[first] == 0 { first += 1; }
    if first == count { return 0; }
    let x .= n.words[words[first]];
    var made = RecordPack { form: RecordForm.literal, words: words, width: width, uses: 1, op: x.op };
    var literal = true;
    var same = true;
    var steady = true;
    var apart: u32 = 0;
    for k in first..count {
        let word = words[k];
        if word == 0 { continue; }
        apart += 1;
        if laneBytes(n.words[word].ty) != width && n.words[word].ty != wasmty::boolean { return 0; }
        if n.words[word].form != three::Form.literal { literal = false; }
        if word != words[first] { same = false; }
        if n.words[word].form != three::Form.literal && (n.words[word].form != three::Form.input || R.slots[word] >= 0) { steady = false; }
    }
    if x.ty != wasmty::boolean {
        // One load of the element.
        if R.slots[words[first]] >= 0 {
            let slot = R.slots[words[first]] as i64;
            let item = R.owner[slot];
            var all = p.reads[slot].offset >= first * width;
            let base = if all { p.reads[slot].offset - first * width } else { 0 };
            if base + 16 > R.items[item].stride { all = false; }
            for k in first..count {
                if words[k] == 0 { continue; }
                let other = R.slots[words[k]];
                if other < 0 || R.owner[other] != item || p.reads[other].offset != base + k * width { all = false; break; }
            }
            if all {
                made.form = RecordForm.element; made.item = item; made.offset = base;
                return recordAdd(R, made, 1);
            }
        }
        if literal { return recordAdd(R, made, 1); }
        if same && (steady || apart > 1) { made.form = RecordForm.same; return recordAdd(R, made, 1); }
        if steady && apart > 1 { made.form = RecordForm.apart; return recordAdd(R, made, apart); }
    }
    // Every field of the same kind.
    var alike = R.slots[words[first]] < 0 && (x.form == three::Form.operation || x.form == three::Form.choose);
    var one_test = true;
    for k in first..count {
        if !alike || words[k] == 0 { continue; }
        let y .= n.words[words[k]];
        if y.form != x.form || y.op != x.op || (y.ty != x.ty && x.form == three::Form.operation) || R.slots[words[k]] >= 0 || n.words[y.a].ty != n.words[x.a].ty || (y.b == 0) != (x.b == 0) { alike = false; }
        if y.a != x.a { one_test = false; }
    }
    if alike {
        var left: u32[4] = [0; 4];
        var right: u32[4] = [0; 4];
        var third: u32[4] = [0; 4];
        let from = n.words[x.a].ty;
        let swaps = x.op == core::Op.add || x.op == core::Op.mul || x.op == core::Op.bit_and || x.op == core::Op.bit_or || x.op == core::Op.bit_xor;
        for k in first..count {
            if words[k] == 0 { continue; }
            let y .= n.words[words[k]];
            left[k] = y.a; right[k] = y.b; third[k] = y.c;
            if swaps && recordKind(R, n, y.a) != recordKind(R, n, x.a) && recordKind(R, n, y.b) == recordKind(R, n, x.a) { left[k] = y.b; right[k] = y.a; }
        }
        made.from = from;
        if x.form == three::Form.choose {
            made.a = recordPack(R, n, p, right, width, depth + 1);
            made.b = if made.a == 0 { 0 } else { recordPack(R, n, p, third, width, depth + 1) };
            if made.b == 0 { return 0; }
            made.form = if one_test { RecordForm.choose } else { RecordForm.select };
            if one_test { made.test = x.a; return if x.ty == wasmty::boolean { 0 } else { recordAdd(R, made, 1) }; }
            made.c = recordPack(R, n, p, left, width, depth + 1);
            return if made.c == 0 { 0 } else { recordAdd(R, made, 1) };
        }
        made.form = RecordForm.operation;
        let float = three::isFloat(from);
        var known = false;
        if from == wasmty::boolean { known = x.op == core::Op.and_ || x.op == core::Op.or_ || x.op == core::Op.not_; }
        else if laneBytes(from) != width || (!float && three::width(from) < 32) { known = false; }
        else if laneIsCompare(x.op) { known = float || width == 4; }
        else if x.ty != from { known = false; }
        else { known = if float { recordFloatOp(x.op) } else { recordIntOp(x.op, width) }; }
        if !known { return 0; }
        made.a = recordPack(R, n, p, left, width, depth + 1);
        made.b = if made.a == 0 || x.b == 0 { 0 } else { recordPack(R, n, p, right, width, depth + 1) };
        if made.a == 0 || (x.b != 0 && made.b == 0) { return 0; }
        return recordAdd(R, made, if float && !laneIsCompare(x.op) && x.op != core::Op.neg && x.op != core::Op.abs && recordCanon(R, n, words) { 4 } else { 1 });
    }
    // The fields like the first one, and the others.
    if x.ty == wasmty::boolean || depth > 2 { return 0; }
    var like: u32[4] = [0; 4];
    var rest: u32[4] = [0; 4];
    var others: u32 = 0;
    for k in first..count {
        if words[k] == 0 { continue; }
        if recordKind(R, n, words[k]) == recordKind(R, n, words[first]) { like[k] = words[k]; } else { rest[k] = words[k]; others += 1; }
    }
    if others == 0 { return 0; }
    made.form = RecordForm.blend;
    made.a = recordPack(R, n, p, like, width, depth + 1);
    made.b = if made.a == 0 { 0 } else { recordPack(R, n, p, rest, width, depth + 1) };
    if made.b == 0 { return 0; }
    // No need to put zeros where there are some.
    for turn in 0..2 {
        var zeros = true;
        for k in 0..count {
            let word = if turn == 0 { like[k] } else { rest[k] };
            if word != 0 && (!recordZero(R, n, word) || !recordZeros(R, n, p, if turn == 0 { made.b } else { made.a }, k)) { zeros = false; }
        }
        if zeros { return if turn == 0 { made.b } else { made.a }; }
    }
    return recordAdd(R, made, 1);
}
// What a word costs by itself. Shared words count once.
recursive fn recordCost(R: const Records&, n: const three::Net&, id: u32, seen: bool[>..]&) -> u32 {
    if id == 0 || seen[id] { return 0; }
    seen[id] = true;
    let w .= n.words[id];
    if R.slots[id] >= 0 { return 1; }
    if w.form != three::Form.operation && w.form != three::Form.choose { return 0; }
    let canon: u32 = if w.form == three::Form.operation && three::isFloat(w.ty) && w.op != core::Op.neg && w.op != core::Op.abs && R.canon[id] { 3 } else { 0 };
    return 1 + canon + recordCost(R, n, w.a, seen) + recordCost(R, n, w.b, seen) + recordCost(R, n, w.c, seen);
}
// Whether vectors of whole elements are the better way to do these stores.
fn recordPlan(R: Records&, g: Generator&, f: Fn&, n: three::Net&, p: const ThreePlan&, stores: const ThreeStore[:]) -> bool {
    if stores.len == 0 { return false; }
    for _ in 0..n.words.len { R.slots.push(-1); R.canon.push(false); }
    for read, at in p.reads[..] {
        var item = R.items.len as u32;
        for old, k in R.items[..] { if old.stream == read.stream && old.index == read.index { item = k as u32; } }
        if item == R.items.len {
            if read.stream == three::missing { return false; }
            let element = g.types.node(p.streams[read.stream].source.ty).a;
            let step, err = stride(g, f, element, read.site);
            if err != Error.none { return false; }
            var made = RecordItem { stream: read.stream, index: read.index, site: read.site, stride: step, first: R.needs.len as u32 };
            if !recordNeeds(R, n, p, read.valid, made.first) { return false; }
            made.needs = R.needs.len as u32 - made.first;
            R.items.push(made);
        }
        R.owner.push(item);
        R.slots[read.item] = at as i32;
    }
    for store in stores { threeMarkNeedsCanon(n, store.value, R.canon); }
    var seen: bool[>..] = [];
    for _ in 0..n.words.len { seen.push(false); }
    var covered: i64 = 0;
    for store in stores {
        if store.stream == three::missing { return false; }
        var item = three::missing;
        for old, k in R.items[..] { if old.stream == store.stream && old.index == store.index { item = k as u32; } }
        if item == three::missing || R.items[item].stride % 16 != 0 { return false; }
        if store.offset % 16 != 0 { continue; }
        var made = RecordWrite { item: item, offset: store.offset, pack: 0, first: R.needs.len as u32 };
        let width = laneBytes(store.elem);
        if (width != 4 && width != 8) || !recordNeeds(R, n, p, store.path, made.first) { return false; }
        made.needs = R.needs.len as u32 - made.first;
        R.first = made.first;
        var words: u32[4] = [0; 4];
        for k in 0..(16 / width) {
            for other in stores {
                if other.stream != store.stream || other.index != store.index || other.offset != store.offset + k * width || laneBytes(other.elem) != width || other.path != store.path { continue; }
                words[k] = other.value;
                covered += 1;
                // The old word if it is the same one, such as the tag of a sum.
                for need in R.needs[made.first..] {
                    let w .= n.words[need];
                    if w.form != three::Form.operation || w.op != core::Op.equal || (w.a != other.value && w.b != other.value) || !three::isLiteral(n, other.value) { continue; }
                    let old = if w.a == other.value { w.b } else { w.a };
                    if R.slots[old] >= 0 && R.owner[R.slots[old]] == item && p.reads[R.slots[old]].offset == other.offset { words[k] = old; }
                }
            }
            if words[k] == 0 { return false; }
        }
        for word in words { R.scalar += if word == 0 { 0 } else { 1 + recordCost(R, n, word, seen) }; }
        made.pack = recordPack(R, n, p, words, width);
        R.vector += 1;
        if made.pack == 0 { return false; }
        R.writes.push(made);
    }
    return covered == stores.len && R.vector < R.scalar;
}

// Count the scalars that the vectors need: tests, places and single values.
recursive fn recordScalar(R: Records&, n: const three::Net&, id: u32) {
    if id == 0 { return; }
    R.counts[id] += 1;
    if R.counts[id] > 1 { return; }
    let w .= n.words[id];
    if w.form != three::Form.operation && w.form != three::Form.choose { return; }
    recordScalar(R, n, w.a);
    recordScalar(R, n, w.b);
    recordScalar(R, n, w.c);
}
// Keep the scalars that `id` uses more than once.
recursive fn recordReady(g: Generator&, f: Fn&, R: Records&, n: three::Net&, id: u32) {
    if id == 0 { return; }
    let w = n.words[id];
    if (w.form != three::Form.operation && w.form != three::Form.choose) || w.local != three::missing { return; }
    recordReady(g, f, R, n, w.a);
    recordReady(g, f, R, n, w.b);
    recordReady(g, f, R, n, w.c);
    if R.counts[id] < 2 { return; }
    threeWord(g, f, n, id);
    let kept = threeLocalSlot(g, f, w.ty);
    lset(g, kept);
    n.words[id].local = kept;
}
fn recordWord(g: Generator&, f: Fn&, R: Records&, n: three::Net&, id: u32) {
    recordReady(g, f, R, n, id);
    threeWord(g, f, n, id);
}
// Leave unless the conditions of an element hold.
fn recordTest(g: Generator&, f: Fn&, R: Records&, n: three::Net&, first: u32, count: u32) {
    for at in first..first + count {
        let need = R.needs[at];
        var known = false;
        for old in R.known[..] { if old == need { known = true; } }
        if known { continue; }
        R.known.push(need);
        if R.skip == 0 { R.skip = open(g, f, OP_block); }
        recordWord(g, f, R, n, need);
        op(g, OP_i32_eqz);
        br(g, f, OP_br_if, R.skip);
    }
}
fn recordInside(R: const Records&, first: u32, count: u32, other: u32, others: u32) -> bool {
    for need in R.needs[first..first + count] {
        var found = false;
        for old in R.needs[other..other + others] { if old == need { found = true; } }
        if !found { return false; }
    }
    return true;
}
fn recordLiteral(n: const three::Net&, words: const u32[4]&, width: u32) -> u32[4] {
    var bits: u32[4] = [0; 4];
    for k in 0..(16 / width) {
        if words[k] == 0 { continue; }
        let w .= n.words[words[k]];
        if width == 4 { bits[k] = w.a; }
        else { bits[2 * k] = w.a; bits[2 * k + 1] = w.b; }
    }
    return bits;
}
recursive fn recordEmit(g: Generator&, f: Fn&, R: Records&, n: three::Net&, id: u32) {
    let made = R.packs[id - 1];
    if made.local != three::missing { lget(g, made.local); return; }
    let wide = made.width == 8;
    match made.form {
        element => { assert(false); },
        literal => {
            let bits = recordLiteral(n, made.words, made.width);
            v128ConstWords(g, bits[0], bits[1], bits[2], bits[3]);
        },
        same, apart => {
            var first = true;
            for word, k in made.words {
                if word == 0 || (!first && made.form == RecordForm.same) { continue; }
                recordWord(g, f, R, n, word);
                if first { laneSplat(g, n.words[word].ty); }
                else {
                    let float = three::isFloat(n.words[word].ty);
                    simdLaneOp(g, if wide { if float { SIMD_f64x2_replace_lane } else { SIMD_i64x2_replace_lane } }
                        else if float { SIMD_f32x4_replace_lane } else { SIMD_i32x4_replace_lane }, k as u8);
                }
                first = false;
            }
        },
        choose => {
            recordEmit(g, f, R, n, made.a);
            recordEmit(g, f, R, n, made.b);
            recordWord(g, f, R, n, made.test);
            op(g, OP_select);
        },
        select => {
            recordEmit(g, f, R, n, made.a);
            recordEmit(g, f, R, n, made.b);
            recordEmit(g, f, R, n, made.c);
            simdOp(g, SIMD_v128_bitselect);
        },
        blend => {
            recordEmit(g, f, R, n, made.a);
            recordEmit(g, f, R, n, made.b);
            var from: u32[4] = [0; 4];
            for k in 0..(16 / made.width) { from[k] = (k as u32) + (if R.packs[made.b - 1].words[k] != 0 { 16 / made.width } else { 0 }); }
            if wide { emitI64x2Shuffle(g, from[0], from[1]); } else { emitI32x4Shuffle(g, from[0], from[1], from[2], from[3]); }
        },
        operation => {
            recordEmit(g, f, R, n, made.a);
            if made.b != 0 { recordEmit(g, f, R, n, made.b); }
            let float = three::isFloat(made.from);
            let bank = 32 * laneLog(made.width);
            if made.from == wasmty::boolean {
                simdOp(g, if made.op == core::Op.and_ { SIMD_v128_and } else if made.op == core::Op.or_ { SIMD_v128_or } else { SIMD_v128_not });
            } else if laneIsCompare(made.op) { simdOp(g, laneCompareOp(made.op, made.from)); }
            else if float {
                simdOp(g, laneFloatOp(made.op, wide));
                if !f.defer_f32_nan && made.op != core::Op.neg && made.op != core::Op.abs && recordCanon(R, n, made.words) {
                    if wide { threeCanonicalizeF64x2(g, f, 0xffffffff); } else { canonicalizeF32x4(g, f, 0xffffffff); }
                }
            } else {
                match made.op {
                    add => { simdOp(g, bank + SIMD_i8x16_add); },
                    sub => { simdOp(g, bank + SIMD_i8x16_sub); },
                    neg => { simdOp(g, SIMD_i32x4_neg - 64 + bank); },
                    mul => { simdOp(g, SIMD_i16x8_mul - 32 + bank); },
                    bit_and => { simdOp(g, SIMD_v128_and); },
                    bit_or => { simdOp(g, SIMD_v128_or); },
                    bit_xor => { simdOp(g, SIMD_v128_xor); },
                    bit_not => { simdOp(g, SIMD_v128_not); },
                    _ => { assert(false); },
                }
            }
        },
    }
    if made.uses > 1 {
        let kept = local(g, f, VT_v128);
        ltee(g, kept);
        R.packs[id - 1].local = kept;
    }
}
// Whether the statement has an update that is not inside of an expression.
recursive fn recordWrites(m: const Module&, id: u32, budget: i64&) -> bool {
    if id == 0 || budget <= 0 { return false; }
    budget -= 1;
    let n = m.node(id);
    match n.tag {
        update => {
            let path = m.updateSelectors(id);
            return path.len != 0 && path[0].kind == core::UpdateKind.index;
        },
        bind => { return n.c < 2 && recordWrites(m, n.b, budget); },
        if_stmt => { return recordWrites(m, n.b, budget) || recordWrites(m, n.c, budget); },
        match_ => {
            for arm in m.matchArms(id) { if recordWrites(m, arm.body, budget) { return true; } }
            return false;
        },
        suite, block_ => {
            for child in m.children(id) { if recordWrites(m, child, budget) { return true; } }
            return false;
        },
        _ => { return false; },
    }
}
fn tryThreeRecord(g: Generator&, f: Fn&, id: u32) -> Val, bool, Error {
    if mayFork(g, f) || wasm::threeBits() || wasm::parallelStorage() || wasm::memory64Enabled() { return neverVal(), false, Error.none; }
    let m .= g.units[f.unit - 1];
    let node = m.node(id);
    if node.tag == core::Tag.match_ && !m.matchInfo(id).statement { return neverVal(), false, Error.none; }
    var budget: i64 = 64;
    if !recordWrites(m, id, budget) { return neverVal(), false, Error.none; }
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
    p.direct_sources = true;
    p.records = true;
    let word = threeWalk(g, f, m, p, n, id, 0);
    if p.reason.len != 0 || n.broken || n.clock != 0 || n.failure != 0 || p.exits.len != 0 || p.again != p.no || p.left != p.no ||
        p.vstreams.len != 0 || p.updates == 0 || n.words.len > lane_words { return neverVal(), false, Error.none; }
    // Only the arrays have a new version outside of the statement.
    for merge in m.branchMerges(id) {
        for bound in p.bindings[..] {
            if bound.binding == merge.result && tagOf(g, n.words[bound.word].ty) != wasmty::Tag.array { return neverVal(), false, Error.none; }
        }
    }
    var R = Records {};
    if !recordPlan(R, g, f, n, p, p.stores[..]) { return neverVal(), false, Error.none; }
    for item, at in R.items[..] {
        let from = p.streams[item.stream].source;
        if tagOf(g, from.ty) != wasmty::Tag.array { return neverVal(), false, Error.none; }
        let direct = findDirectArrayBySlot(f, w(g, from, 0));
        if direct >= 0 && isDirectNonAos(f.direct_arrays[direct]) { return neverVal(), false, Error.none; }
        // The elements are read in order, and before the first write.
        for next in R.items[at + 1..] { if !recordInside(R, item.first, item.needs, next.first, next.needs) { return neverVal(), false, Error.none; } }
        for next in R.writes[..] { if !recordInside(R, item.first, item.needs, next.first, next.needs) { return neverVal(), false, Error.none; } }
        var early = false;
        for read, k in p.reads[..] {
            if read.unit != f.unit { return neverVal(), false, Error.none; }
            if k < p.settled && R.owner[k] == at { early = true; }
        }
        if !early { return neverVal(), false, Error.none; }
    }
    for write, at in R.writes[..] {
        for next in R.writes[at + 1..] { if !recordInside(R, write.first, write.needs, next.first, next.needs) { return neverVal(), false, Error.none; } }
    }
    for site in p.constants[..] { reloc::unpatchableOperand(site.unit, site.node); }

    for _ in 0..n.words.len { R.counts.push(0); }
    for item in R.items[..] {
        recordScalar(R, n, item.index);
    }
    for need in R.needs[..] { recordScalar(R, n, need); }
    for pack in R.packs[..] {
        if pack.test != 0 { recordScalar(R, n, pack.test); }
        if pack.form == RecordForm.same { for word in pack.words { if word != 0 { recordScalar(R, n, word); break; } } }
        if pack.form == RecordForm.apart { for word in pack.words { recordScalar(R, n, word); } }
    }
    for &item, at in R.items[..] {
        recordTest(g, f, R, n, item.first, item.needs);
        let from = p.streams[item.stream].source;
        let place = n.words[item.index];
        var index = place.a;
        if place.form == three::Form.literal { index = constLocal(g, f, place.a); recordConstU32(f, index, place.a); }
        else if place.form != three::Form.input {
            recordWord(g, f, R, n, item.index);
            index = local32(g, f);
            lset(g, index);
        }
        let direct = findDirectArrayBySlot(f, w(g, from, 0));
        if direct >= 0 {
            let address, offset = directArrayAddrOffset(g, f, f.direct_arrays[direct], index, item.site);
            item.address = address; item.offset = offset;
        } else {
            let address, err = elementAddress(g, f, from, index, item.site, 0, true);
            if err != Error.none { return neverVal(), true, err; }
            item.address = address;
        }
        let memory = ThreeStream { zero_base: true, stride: 1 };
        for read, k in p.reads[..] {
            if R.owner[k] != at || R.counts[read.item] == 0 { continue; }
            threeEmitFastLoad(g, memory, item.address, n.words[read.item].ty, item.offset + read.offset);
            let kept = threeLocalSlot(g, f, n.words[read.item].ty);
            lset(g, kept);
            threeSetPort(n, read.item, kept);
        }
        for &pack in R.packs[..] {
            if pack.form != RecordForm.element || pack.item != at { continue; }
            lget(g, item.address);
            simdMemOp(g, SIMD_v128_load, 2, item.offset + pack.offset);
            pack.local = local(g, f, VT_v128);
            lset(g, pack.local);
        }
    }
    for write in R.writes[..] {
        recordTest(g, f, R, n, write.first, write.needs);
        let item = R.items[write.item];
        checkMutableOwner(g, f, p.streams[item.stream].source);
        lget(g, item.address);
        recordEmit(g, f, R, n, write.pack);
        simdMemOp(g, SIMD_v128_store, 2, item.offset + write.offset);
    }
    if R.skip != 0 { popCheckedArraysAt(f, R.skip); close(g, f); }
    f.checked_elems_len = 0;
    for bound in p.bindings[..] {
        let port = n.words[bound.word];
        if bound.word != 0 && port.form == three::Form.input && port.b != 0 && tagOf(g, port.ty) == wasmty::Tag.array { bindPut(g, f, bound.binding, Val { port.ty, port.a, port.b }); }
    }
    threeReport(g, f, id, "record", "ok", p, n);
    if node.tag != core::Tag.update { return unitVal(), true, Error.none; }
    let port = n.words[word];
    return Val { port.ty, port.a, port.b }, true, Error.none;
}
