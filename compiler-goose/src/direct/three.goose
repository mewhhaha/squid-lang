// An opt-in compiler for finite products of Boolean trees. Wiring is free.
// A wire denotes Ø or pair(Ø,Ø). All equations are pair, case or empty-reset
// past. Inputs are supplied by the caller. Word recipes are abbreviations for
// groups of wires. The bit target can ignore every arithmetic recipe.
namespace squid_three;
namespace core = squid_check_core;
namespace ty = squid_direct_types;
namespace map = squid_direct_map;
import std;
import check.core;
import direct.types;
import direct.map;

type Op = core::Op;
type Ty = ty::Ty;
type Bits = u32[64];
let missing: u32 = 0xffffffff;
let limit: u32 = 65535;
enum Gate { input, pair, case_, past }
struct Cell {
    gate: Gate,
    a: u32 = 0,
    b: u32 = 0,
    c: u32 = 0,
    live: bool = false,
    local: u32 = missing
}
enum Form { input, literal, choose, operation, past, pair }
struct Word {
    form: Form,
    ty: Ty,
    a: u32 = 0,
    b: u32 = 0,
    c: u32 = 0,
    op: Op = Op.none,
    bits: Bits = [0; 64],
    live: bool = false,
    local: u32 = missing,
    uses: u32 = 0
}
root struct Net {
    cells: Cell[>..<] = [],
    words: Word[>..<] = [],
    cases: map::U64Map = map::U64Map {..},
    word_map: map::U64Map = map::U64Map {..},
    packed: bool = false,
    // The words become lanes, which are better narrow than few.
    lanes: bool = false,
    // Keep a division that can trap. Nothing is computed from this graph.
    traps: bool = false,
    broken: bool = false,
    ready: u32 = 0,
    clock: u32 = 0,
    failure: u32 = 0,
    live_cases: u32 = 0,
    live_regs: u32 = 0
}

fn width(t: Ty) -> u32 {
    if t == ty::boolean { return 1; }
    if t == ty::u8_ || t == ty::i8_ { return 8; }
    if t == ty::u16_ || t == ty::i16_ { return 16; }
    if isWide(t) { return 64; }
    if t == ty::u32_ || t == ty::i32_ { return 32; }
    return 0;
}
fn isFloat(t: Ty) -> bool { return t == ty::f32_ || t == ty::f64_; }
fn isScalar(t: Ty) -> bool { return width(t) != 0 || isFloat(t); }
fn isWide(t: Ty) -> bool { return t == ty::u64_ || t == ty::i64_; }
fn isSigned(t: Ty) -> bool { return t == ty::i64_ || t == ty::i32_ || t == ty::i16_ || t == ty::i8_; }

fn start(n: Net&) {
    // The only literal wires. zero = past(zero), one = pair(zero,zero).
    n.cells.push(Cell { gate: Gate.past });
    n.cells.push(Cell { gate: Gate.pair });
    // Word 0 is an absent operand, including a statement with no result.
    n.words.push(Word { form: Form.literal, ty: ty::unit });
}
fn cell(n: Net&, value: Cell) -> u32 {
    if n.cells.len >= limit { n.broken = true; return 0; }
    let id = n.cells.len as u32;
    n.cells.push(value);
    return id;
}
fn choose(n: Net&, test: u32, yes: u32, no: u32) -> u32 {
    if test == 0 { return no; }
    if test == 1 || yes == no { return yes; }
    if yes == 1 && no == 0 { return test; }
    // A selected test has a known constructor inside either arm.
    let a: u32 = if yes == test { 1 } else { yes };
    let b: u32 = if no == test { 0 } else { no };
    if a == b { return a; }
    if a == 1 && b == 0 { return test; }
    let key = ((test as u64) << 32) | ((a as u64) << 16) | b;
    let known, hit = n.cases.get(key);
    if hit { return known; }
    let id = cell(n, Cell { gate: Gate.case_, a: test, b: a, c: b });
    n.cases.put(key, id);
    return id;
}
fn flip(n: Net&, x: u32) -> u32 {
    let v = n.cells[x];
    if v.gate == Gate.case_ && v.b == 0 && v.c == 1 { return v.a; }
    return choose(n, x, 0, 1);
}
fn xorBit(n: Net&, x: u32, y: u32) -> u32 {
    if x == y { return 0; }
    if x == 0 { return y; }
    let neg = flip(n, y);
    return choose(n, x, neg, y);
}

fn widthMask(count: u32) -> u64 {
    if count >= 64 { return 0xffffffffffffffff; }
    if count == 0 { return 0; }
    return ((1 as u64) << count) - 1;
}
fn literalU64(n: const Net&, id: u32) -> u64 {
    let w .= n.words[id];
    return (((w.b as u64) << 32) | w.a) & widthMask(width(w.ty));
}
fn literalI64(n: const Net&, id: u32) -> i64 {
    let w .= n.words[id];
    let count = width(w.ty);
    let mask = widthMask(count);
    let u = (((w.b as u64) << 32) | w.a) & mask;
    if count > 0 && count < 64 && ((u >> (count - 1)) & 1) != 0 {
        return (u | ~mask) as! i64;
    }
    return u as! i64;
}
fn isLiteral(n: const Net&, id: u32) -> bool {
    return id != 0 && n.words[id].form == Form.literal;
}
fn isLitZero(n: const Net&, id: u32) -> bool {
    return isLiteral(n, id) && !isFloat(n.words[id].ty) && n.words[id].a == 0 && n.words[id].b == 0;
}
fn isLitOne(n: const Net&, id: u32) -> bool {
    return isLiteral(n, id) && !isFloat(n.words[id].ty) && n.words[id].a == 1 && n.words[id].b == 0;
}
fn isLitAllOnes(n: const Net&, id: u32) -> bool {
    if !isLiteral(n, id) { return false; }
    let count = width(n.words[id].ty);
    return count > 0 && literalU64(n, id) == widthMask(count);
}
fn formTag(f: Form) -> u64 {
    match f {
        input => { return 1; },
        literal => { return 2; },
        choose => { return 3; },
        operation => { return 4; },
        past => { return 5; },
        pair => { return 6; },
    }
}
fn opTag(op: Op) -> u64 {
    match op {
        none => { return 0; },
        add => { return 1; },
        sub => { return 2; },
        mul => { return 3; },
        div => { return 4; },
        rem => { return 5; },
        neg => { return 6; },
        abs => { return 7; },
        equal => { return 8; },
        not_equal => { return 9; },
        less => { return 10; },
        less_equal => { return 11; },
        greater => { return 12; },
        greater_equal => { return 13; },
        and_ => { return 14; },
        or_ => { return 15; },
        not_ => { return 16; },
        bit_and => { return 17; },
        bit_or => { return 18; },
        bit_xor => { return 19; },
        bit_not => { return 20; },
        bit_andnot => { return 21; },
        shift_left => { return 22; },
        shift_right => { return 23; },
        shift_right_signed => { return 24; },
        rotl => { return 25; },
        rotr => { return 26; },
        leading_zeros => { return 27; },
        trailing_zeros => { return 28; },
        popcnt => { return 29; },
        numeric_convert => { return 30; },
        sqrt => { return 32; },
        floor => { return 33; },
        ceil => { return 34; },
        trunc => { return 35; },
        min => { return 36; },
        max => { return 37; },
        convert_u32_f32 => { return 38; },
        convert_i32_f32 => { return 39; },
        convert_f32_u32 => { return 40; },
        convert_f32_i32 => { return 41; },
        _ => { return 31; },
    }
}
fn wordHash(form: Form, ty: Ty, op: Op, a: u32, b: u32, c: u32) -> u64 {
    var h: u64 = (formTag(form) << 56) ^ (opTag(op) << 40) ^ ((ty as u64) << 16) ^ 0x9e3779b97f4a7c15;
    h = (h ^ a) * 0xbf58476d1ce4e5b9;
    h = (h ^ b) * 0x94d049bb133111eb;
    h = (h ^ c) * 0xbf58476d1ce4e5b9;
    return h ^ (h >> 31);
}
fn lookupWord(n: const Net&, form: Form, ty: Ty, op: Op, a: u32, b: u32, c: u32) -> u32 {
    if n.word_map.count == 0 { return 0; }
    let key = wordHash(form, ty, op, a, b, c);
    let known, hit = n.word_map.get(key);
    if !hit || known >= n.words.len { return 0; }
    let w .= n.words[known];
    if w.form == form && w.ty == ty && w.op == op && w.a == a && w.b == b && w.c == c {
        return known;
    }
    return 0;
}
fn recordWord(n: Net&, id: u32) {
    if n.packed && n.words.len < 8 { return; }
    let w .= n.words[id];
    let key = wordHash(w.form, w.ty, w.op, w.a, w.b, w.c);
    let _ = n.word_map.put(key, id);
}
fn same(a: const Bits&, b: const Bits&, count: u32) -> bool {
    for k in 0..count { if a[k] != b[k] { return false; } }
    return true;
}
fn addWord(n: Net&, w: Word) -> u32 {
    let max_words: i64 = if n.packed { 2048 } else { 1024 };
    if n.broken || n.words.len >= max_words { n.broken = true; return 0; }
    let id = n.words.len as u32;
    n.words.push(w);
    return id;
}
fn literal(n: Net&, t: Ty, value: u32, high: u32 = 0) -> u32 {
    if isFloat(t) {
        if !n.packed { n.broken = true; return 0; }
        let hi: u32 = if t == ty::f64_ { high } else { 0 };
        let existing = lookupWord(n, Form.literal, t, Op.none, value, hi, 0);
        if existing != 0 { return existing; }
        let id = addWord(n, Word { form: Form.literal, ty: t, a: value, b: hi });
        if id != 0 { recordWord(n, id); }
        return id;
    }
    let count = width(t);
    let mask = widthMask(count);
    let masked = (((high as u64) << 32) | value) & mask;
    let lo = (masked & 0xffffffff) as u32;
    let hi = (masked >> 32) as u32;
    let existing = lookupWord(n, Form.literal, t, Op.none, lo, hi, 0);
    if existing != 0 { return existing; }
    var w = Word { form: Form.literal, ty: t, a: lo, b: hi };
    for k in 0..count {
        w.bits[k] = if k < 32 { (lo >> k) & 1 } else { (hi >> (k - 32)) & 1 };
    }
    let id = addWord(n, w);
    if id != 0 { recordWord(n, id); }
    return id;
}
fn intern(n: Net&, w: Word) -> u32 {
    let count = width(w.ty);
    var literal_val: u64 = 0;
    for k in 0..count {
        if w.bits[k] > 1 {
            // Alias an existing whole product, including simplified arms.
            for old in [w.a, w.b, w.c] {
                if old != 0 && n.words[old].ty == w.ty && same(n.words[old].bits, w.bits, count) { return old; }
            }
            let existing = lookupWord(n, w.form, w.ty, w.op, w.a, w.b, w.c);
            if existing != 0 { return existing; }
            let id = addWord(n, w);
            if id != 0 { recordWord(n, id); }
            return id;
        }
        literal_val |= (w.bits[k] as u64) << k;
    }
    return literal(n, w.ty, (literal_val & 0xffffffff) as u32, (literal_val >> 32) as u32);
}
fn input(n: Net&, t: Ty, local: u32) -> u32 {
    var w = Word { form: Form.input, ty: t, a: local };
    if isFloat(t) {
        if !n.packed { n.broken = true; return 0; }
        return addWord(n, w);
    }
    for k in 0..width(t) {
        w.bits[k] = cell(n, Cell { gate: Gate.input, a: local, b: k, c: t });
    }
    return addWord(n, w);
}
// A heterogeneous product is a right spine ending in Ø (word zero).
// Its labels and order come from the checked type. Eliminate a case on
// a known pair by wiring its children, never by packing a pointer.
fn pair(n: Net&, t: Ty, head: u32, tail: u32) -> u32 {
    if head == 0 || (tail != 0 && n.words[tail].form != Form.pair) { n.broken = true; return 0; }
    return addWord(n, Word { form: Form.pair, ty: t, a: head, b: tail });
}
fn field(n: const Net&, value: u32, index: i64) -> u32 {
    var cursor = value;
    for pos in 0..(index + 1) {
        let w .= n.words[cursor];
        if w.form != Form.pair { return 0; }
        if pos == index { return w.a; }
        cursor = w.b;
    }
    return 0;
}
recursive fn constantArms(n: const Net&, id: u32, depth: u32 = 0) -> bool {
    if isLiteral(n, id) { return true; }
    let w .= n.words[id];
    return w.form == Form.choose && depth < 8 && constantArms(n, w.b, depth + 1) && constantArms(n, w.c, depth + 1);
}
recursive fn mux(n: Net&, cond: u32, yes: u32, no: u32) -> u32 {
    let t = n.words[yes].ty;
    if n.words[cond].ty != ty::boolean || n.words[no].ty != t { n.broken = true; return 0; }
    if yes == no { return yes; }
    let test = n.words[cond].bits[0];
    if test == 0 { return no; }
    if test == 1 { return yes; }
    var c_id = cond;
    var y_id = yes;
    var n_id = no;
    if n.words[c_id].form == Form.operation && n.words[c_id].op == Op.not_ {
        c_id = n.words[c_id].a;
        let tmp = y_id;
        y_id = n_id;
        n_id = tmp;
    }
    if n.words[y_id].form == Form.pair || n.words[n_id].form == Form.pair {
        if n.words[y_id].form != n.words[n_id].form { n.broken = true; return 0; }
        let head = mux(n, c_id, n.words[y_id].a, n.words[n_id].a);
        let tail = mux(n, c_id, n.words[y_id].b, n.words[n_id].b);
        return pair(n, t, head, tail);
    }
    if isFloat(t) {
        if !n.packed { n.broken = true; return 0; }
        if n.words[y_id].form == Form.choose && n.words[y_id].a == c_id { y_id = n.words[y_id].b; }
        if n.words[n_id].form == Form.choose && n.words[n_id].a == c_id { n_id = n.words[n_id].c; }
        if y_id == n_id { return y_id; }
        let existing = lookupWord(n, Form.choose, t, Op.none, c_id, y_id, n_id);
        if existing != 0 { return existing; }
        let id = addWord(n, Word { form: Form.choose, ty: t, a: c_id, b: y_id, c: n_id });
        if id != 0 { recordWord(n, id); }
        return id;
    }
    if width(t) == 0 { n.broken = true; return 0; }
    if n.words[y_id].form == Form.choose && n.words[y_id].a == c_id { y_id = n.words[y_id].b; }
    if n.words[n_id].form == Form.choose && n.words[n_id].a == c_id { n_id = n.words[n_id].c; }
    if y_id == n_id { return y_id; }
    if t == ty::boolean {
        if isLitOne(n, y_id) && isLitZero(n, n_id) { return c_id; }
        if isLitZero(n, y_id) && isLitOne(n, n_id) { return operation(n, Op.not_, ty::boolean, c_id); }
        if isLitZero(n, n_id) { return operation(n, Op.and_, ty::boolean, c_id, y_id); }
        if isLitOne(n, y_id) { return operation(n, Op.or_, ty::boolean, c_id, n_id); }
    }
    let existing = lookupWord(n, Form.choose, t, Op.none, c_id, y_id, n_id);
    if existing != 0 { return existing; }
    let c_bit = n.words[c_id].bits[0];
    var w = Word { form: Form.choose, ty: t, a: c_id, b: y_id, c: n_id };
    for k in 0..width(t) {
        let a = n.words[y_id].bits[k];
        let b = n.words[n_id].bits[k];
        w.bits[k] = choose(n, c_bit, a, b);
    }
    return intern(n, w);
}

// Allocate the register first. Only the successor may refer forward.
fn past(n: Net&, t: Ty) -> u32 {
    var w = Word { form: Form.past, ty: t, a: missing };
    if isFloat(t) {
        if !n.packed { n.broken = true; return 0; }
        return addWord(n, w);
    }
    for k in 0..width(t) { w.bits[k] = cell(n, Cell { gate: Gate.past, a: missing }); }
    return addWord(n, w);
}
recursive fn connect(n: Net&, reg: u32, next: u32) {
    if n.broken || reg == 0 || next == 0 || n.words[reg].ty != n.words[next].ty {
        n.broken = true;
        return;
    }
    if n.words[reg].form == Form.pair && n.words[next].form == Form.pair {
        connect(n, n.words[reg].a, n.words[next].a);
        if n.words[reg].b != 0 || n.words[next].b != 0 { connect(n, n.words[reg].b, n.words[next].b); }
        return;
    }
    if n.words[reg].form != Form.past || n.words[reg].a != missing { n.broken = true; return; }
    n.words[reg].a = next;
    if isFloat(n.words[reg].ty) { return; }
    for k in 0..width(n.words[reg].ty) {
        let gate = n.words[reg].bits[k];
        n.cells[gate].a = n.words[next].bits[k];
    }
}
recursive fn seeded(n: Net&, seed: u32) -> u32, u32 {
    if seed == 0 { return 0, 0; }
    if n.words[seed].form == Form.pair {
        let t = n.words[seed].ty;
        let head, first = seeded(n, n.words[seed].a);
        let tail, rest = seeded(n, n.words[seed].b);
        let value = pair(n, t, head, tail);
        return value, pair(n, t, first, rest);
    }
    let t = n.words[seed].ty;
    if width(t) == 0 && !(n.packed && isFloat(t)) { n.broken = true; return 0, 0; }
    let reg = past(n, t);
    // At the root clock, a product of empty leaves already has the
    // required reset value. Later loops have their own start tick.
    if n.clock == 0 && n.words[seed].form == Form.literal &&
        n.words[seed].a == 0 && n.words[seed].b == 0 { return reg, reg; }
    if n.ready == 0 {
        let one = literal(n, ty::boolean, 1);
        let ready = past(n, ty::boolean);
        connect(n, ready, one);
        n.ready = ready;
    }
    let ready = n.ready;
    return mux(n, ready, reg, seed), reg;
}

// Ripple carry over low-bit-first products. Subtraction is x + ~y + 1.
fn addCarry(n: Net&, x: const Bits&, y: const Bits&, count: u32, sub: bool) -> Bits, u32 {
    var result: Bits = [0; 64];
    var carry: u32 = if sub { 1 } else { 0 };
    for k in 0..count {
        let a = x[k];
        let b = if sub { flip(n, y[k]) } else { y[k] };
        let different = xorBit(n, a, b);
        result[k] = xorBit(n, different, carry);
        carry = choose(n, different, carry, a);
    }
    return result, carry;
}
fn addBits(n: Net&, x: const Bits&, y: const Bits&, count: u32, sub: bool) -> Bits {
    let value, _ = addCarry(n, x, y, count, sub);
    return value;
}
fn negateIf(n: Net&, x: const Bits&, count: u32, sign: u32) -> Bits {
    if sign == 0 { return x; }
    let zero: Bits = [0; 64];
    var changed = addBits(n, zero, x, count, true);
    for k in 0..count { changed[k] = choose(n, sign, changed[k], x[k]); }
    return changed;
}
// Unsigned long division on magnitudes. After consuming i dividend bits
// the remainder fits in i bits. Subtraction carries exactly when it fits.
// The quotient truncates towards zero. The remainder has the input sign.
fn divide(n: Net&, op: Op, t: Ty, x: const Bits&, y: const Bits&) -> Bits {
    let count = width(t);
    let sx = if isSigned(t) { x[count - 1] } else { 0 };
    let sy = if isSigned(t) { y[count - 1] } else { 0 };
    let a = negateIf(n, x, count, sx);
    let b = negateIf(n, y, count, sy);
    var q: Bits = [0; 64];
    var r: Bits = [0; 64];
    for i in 0..count {
        let pos = count - 1 - i;
        var shifted: Bits = [0; 64];
        shifted[0] = a[pos];
        for k in 1..count { shifted[k] = r[k - 1]; }
        let minus, fits = addCarry(n, shifted, b, count, true);
        q[pos] = fits;
        for k in 0..count { r[k] = choose(n, fits, minus[k], shifted[k]); }
        if n.broken { break; }
    }
    if op == Op.rem { return negateIf(n, r, count, sx); }
    let sign = xorBit(n, sx, sy);
    return negateIf(n, q, count, sign);
}
fn product(n: Net&, x: const Bits&, y: const Bits&, count: u32) -> Bits {
    var result: Bits = [0; 64];
    for j in 0..count {
        if y[j] == 0 { continue; }
        var term: Bits = [0; 64];
        for k in j..count { term[k] = choose(n, y[j], x[k - j], 0); }
        result = addBits(n, result, term, count, false);
        if n.broken { break; }
    }
    return result;
}
fn compare(n: Net&, op: Op, t: Ty, x: const Bits&, y: const Bits&) -> u32 {
    let count = width(t);
    let equality = op == Op.equal || op == Op.not_equal;
    let greater = op == Op.greater || op == Op.greater_equal;
    var result: u32 = if op == Op.equal || op == Op.greater_equal || op == Op.less_equal { 1 } else { 0 };
    for k in 0..count {
        let different = xorBit(n, x[k], y[k]);
        // The highest differing bit wins. Reverse the sign-bit ordering.
        let reverse = isSigned(t) && k + 1 == count;
        let decisive = if equality { if op == Op.equal { 0 } else { 1 } }
                       else if greater == reverse { y[k] } else { x[k] };
        result = choose(n, different, decisive, result);
    }
    return result;
}
fn shift(n: Net&, op: Op, t: Ty, x: Bits, y: const Bits&) -> Bits {
    let count = width(t);
    let left = op == Op.shift_left || op == Op.rotl;
    let rotate = op == Op.rotl || op == Op.rotr;
    let fill: u32 = if !left && (isSigned(t) || op == Op.shift_right_signed) { x[count - 1] } else { 0 };
    var result = x;
    var step: u32 = 1;
    var pos: u32 = 0;
    while step < count {
        if y[pos] != 0 {
            let old = result;
            for k in 0..count {
                let from = if left { k + count - step } else { k + step };
                let valid = if left { k >= step } else { from < count };
                let bit = if rotate || valid { old[from % count] } else { fill };
                result[k] = choose(n, y[pos], bit, old[k]);
            }
        }
        step *= 2;
        pos += 1;
    }
    return result;
}
// A count needs at most seven bits. The two zero-counts are priority
// encoders whose default answer, for an empty word, is the full width.
fn countBits(n: Net&, op: Op, count: u32, x: const Bits&) -> Bits {
    var out: Bits = [0; 64];
    if op != Op.popcnt {
        for k in 0..7 { out[k] = (count >> k) & 1; }
        for i in 0..count {
            let bit = if op == Op.leading_zeros { x[i] } else { x[count - 1 - i] };
            for k in 0..7 { out[k] = choose(n, bit, ((count - 1 - i) >> k) & 1, out[k]); }
        }
    } else {
        for i in 0..count {
            var carry = x[i];
            for k in 0..7 {
                if carry == 0 { break; }
                let bit = out[k];
                out[k] = xorBit(n, bit, carry);
                carry = choose(n, carry, bit, 0);
            }
        }
    }
    return out;
}
fn opaqueBits(n: Net&, t: Ty, zero_low: u32 = 0) -> Bits {
    var out: Bits = [0; 64];
    let count = width(t);
    for k in 0..count {
        if k < zero_low { out[k] = 0; }
        else { out[k] = cell(n, Cell { gate: Gate.input, a: missing, b: k, c: t }); }
    }
    return out;
}
fn trailingZeroBits(x: const Bits&, count: u32) -> u32 {
    var k: u32 = 0;
    while k < count && x[k] == 0 { k += 1; }
    return k;
}
fn evalScalarOp(op: Op, t: Ty, result: Ty, ua: u64, ub: u64) -> u64, bool {
    let count = width(t);
    let rcount = width(result);
    if count == 0 || rcount == 0 { return 0, false; }
    let mask = widthMask(count);
    let rmask = widthMask(rcount);
    let a = ua & mask;
    let b = ub & mask;
    let sa_arith: i64 = if count < 64 && ((a >> (count - 1)) & 1) != 0 {
        (a | ~mask) as! i64
    } else {
        a as! i64
    };
    let sa: i64 = if isSigned(t) { sa_arith } else { a as! i64 };
    let sb: i64 = if isSigned(t) && count < 64 && ((b >> (count - 1)) & 1) != 0 {
        (b | ~mask) as! i64
    } else {
        b as! i64
    };
    var out: u64 = 0;
    match op {
        equal => { out = if a == b { 1 } else { 0 }; },
        not_equal => { out = if a != b { 1 } else { 0 }; },
        less => { out = if (if isSigned(t) { sa < sb } else { a < b }) { 1 } else { 0 }; },
        less_equal => { out = if (if isSigned(t) { sa <= sb } else { a <= b }) { 1 } else { 0 }; },
        greater => { out = if (if isSigned(t) { sa > sb } else { a > b }) { 1 } else { 0 }; },
        greater_equal => { out = if (if isSigned(t) { sa >= sb } else { a >= b }) { 1 } else { 0 }; },
        numeric_convert => {
            if isSigned(t) { out = (sa as! u64) & rmask; }
            else { out = a & rmask; }
        },
        leading_zeros => {
            var c: u32 = 0;
            var i: u32 = count;
            while i > 0 {
                i -= 1;
                if ((a >> i) & 1) != 0 { break; }
                c += 1;
            }
            out = c;
        },
        trailing_zeros => {
            var c: u32 = 0;
            while c < count && ((a >> c) & 1) == 0 { c += 1; }
            out = c;
        },
        popcnt => {
            var c: u32 = 0;
            for i in 0..count { if ((a >> i) & 1) != 0 { c += 1; } }
            out = c;
        },
        not_ => { out = if a == 0 { 1 } else { 0 }; },
        bit_not => { out = (~a) & rmask; },
        neg => { out = (0 - a) & rmask; },
        add => { out = (a + b) & rmask; },
        sub => { out = (a - b) & rmask; },
        mul => { out = (a * b) & rmask; },
        bit_and, and_ => { out = (a & b) & rmask; },
        bit_or, or_ => { out = (a | b) & rmask; },
        bit_xor => { out = (a ^ b) & rmask; },
        bit_andnot => { out = (a & ~b) & rmask; },
        shift_left => {
            let sh = (ub as u32) & (count - 1);
            out = (a << sh) & rmask;
        },
        shift_right => {
            let sh = (ub as u32) & (count - 1);
            if isSigned(t) { out = ((sa >> sh) as! u64) & rmask; }
            else { out = (a >> sh) & rmask; }
        },
        shift_right_signed => {
            let sh = (ub as u32) & (count - 1);
            out = ((sa_arith >> sh) as! u64) & rmask;
        },
        rotl => {
            let sh = (ub as u32) & (count - 1);
            out = if sh == 0 { a } else { ((a << sh) | (a >> (count - sh))) & rmask };
        },
        rotr => {
            let sh = (ub as u32) & (count - 1);
            out = if sh == 0 { a } else { ((a >> sh) | (a << (count - sh))) & rmask };
        },
        div => {
            if b == 0 { return 0, false; }
            if isSigned(t) {
                let min_s: i64 = if count == 64 { ((1 as u64) << 63) as! i64 } else { -((1 as i64) << (count - 1)) };
                if sa == min_s && sb == -1 { return 0, false; }
                out = ((sa / sb) as! u64) & rmask;
            } else {
                out = (a / b) & rmask;
            }
        },
        rem => {
            if b == 0 { return 0, false; }
            if isSigned(t) {
                if sb == -1 { out = 0; }
                else { out = ((sa % sb) as! u64) & rmask; }
            } else {
                out = (a % b) & rmask;
            }
        },
        _ => { return 0, false; },
    }
    return out, true;
}
fn foldConstOp(n: Net&, op: Op, t: Ty, result: Ty, a: u32, b: u32) -> u32, bool {
    if !isLiteral(n, a) || (b != 0 && !isLiteral(n, b)) { return 0, false; }
    let ua = literalU64(n, a);
    let ub = if b != 0 { literalU64(n, b) } else { 0 };
    let out, ok = evalScalarOp(op, t, result, ua, ub);
    if !ok { return 0, false; }
    return literal(n, result, (out & 0xffffffff) as u32, (out >> 32) as u32), true;
}
recursive fn operation(n: Net&, op: Op, result: Ty, a: u32, b: u32 = 0) -> u32 {
    if n.broken || a == 0 { return 0; }
    let t = n.words[a].ty;
    let u = n.words[b].ty;
    // Exact IEEE-754 float operations in packed mode (zero reassociation, NaN/signed-zero safe).
    if isFloat(t) || isFloat(result) {
        if !n.packed { return 0; }
        var ok = false;
        match op {
            add, sub, mul, div, min, max => {
                ok = b != 0 && isFloat(t) && t == u && result == t;
            },
            neg, abs, sqrt, floor, ceil, trunc => {
                ok = b == 0 && isFloat(t) && result == t;
            },
            equal, not_equal, less, less_equal, greater, greater_equal => {
                ok = b != 0 && isFloat(t) && t == u && result == ty::boolean;
            },
            numeric_convert => {
                ok = b == 0 && ((isFloat(result) && (isFloat(t) || width(t) >= 8)) ||
                    (isFloat(t) && (result == ty::u32_ || result == ty::i32_ || result == ty::u64_ || result == ty::i64_)));
                if ok && t == result { return a; }
            },
            convert_u32_f32 => {
                ok = b == 0 && t == ty::u32_ && result == ty::f32_;
            },
            convert_i32_f32 => {
                ok = b == 0 && t == ty::i32_ && result == ty::f32_;
            },
            convert_f32_u32 => {
                ok = b == 0 && t == ty::f32_ && result == ty::u32_;
            },
            convert_f32_i32 => {
                ok = b == 0 && t == ty::f32_ && result == ty::i32_;
            },
            _ => {},
        }
        if !ok { return 0; }
        let existing = lookupWord(n, Form.operation, result, op, a, b, 0);
        if existing != 0 { return existing; }
        var w = Word { form: Form.operation, ty: result, a: a, b: b, op: op };
        if !isFloat(result) { w.bits = opaqueBits(n, result); }
        let id = addWord(n, w);
        if id != 0 { recordWord(n, id); }
        return id;
    }
    if width(result) == 0 { return 0; }
    let count = width(t);
    if count == 0 || (b != 0 && width(u) == 0) { return 0; }
    var code = op;
    var lhs = a;
    var rhs = b;
    // Canonicalize commutative operations and comparisons so constants sit on rhs.
    if rhs != 0 && t == u {
        let comm = code == Op.add || code == Op.mul || code == Op.equal || code == Op.not_equal ||
            code == Op.bit_and || code == Op.bit_or || code == Op.bit_xor || code == Op.and_ || code == Op.or_;
        if comm {
            let la = isLiteral(n, lhs);
            let lb = isLiteral(n, rhs);
            if (la && !lb) || (!la && !lb && lhs > rhs) {
                let tmp = lhs; lhs = rhs; rhs = tmp;
            }
        } else if isLiteral(n, lhs) && !isLiteral(n, rhs) {
            if code == Op.less { code = Op.greater; let tmp = lhs; lhs = rhs; rhs = tmp; }
            else if code == Op.less_equal { code = Op.greater_equal; let tmp = lhs; lhs = rhs; rhs = tmp; }
            else if code == Op.greater { code = Op.less; let tmp = lhs; lhs = rhs; rhs = tmp; }
            else if code == Op.greater_equal { code = Op.less_equal; let tmp = lhs; lhs = rhs; rhs = tmp; }
        }
    }
    // Validate arity/type rules before folding or CSE.
    match code {
        equal, not_equal, less, less_equal, greater, greater_equal => {
            if t != u || result != ty::boolean { return 0; }
            if n.lanes && isLiteral(n, rhs) && n.words[lhs].form == Form.choose && constantArms(n, lhs) {
                // Only the test is left, in the width it already has.
                let yes = operation(n, code, result, n.words[lhs].b, rhs);
                let no = operation(n, code, result, n.words[lhs].c, rhs);
                return mux(n, n.words[lhs].a, yes, no);
            }
        },
        numeric_convert => {
            if rhs != 0 || t == ty::boolean || result == ty::boolean { return 0; }
            if t == result { return lhs; }
        },
        leading_zeros, trailing_zeros, popcnt => {
            if rhs != 0 || (t != ty::u32_ && t != ty::u64_) || result != ty::u32_ { return 0; }
        },
        abs => {
            if rhs != 0 || result != t || count < 8 { return 0; }
            if !isSigned(t) { return lhs; }
            let zero = literal(n, t, 0);
            let negative = operation(n, Op.less, ty::boolean, lhs, zero);
            let positive = operation(n, Op.neg, t, lhs);
            return mux(n, negative, positive, lhs);
        },
        not_, bit_not, neg => {
            if rhs != 0 || result != t || (code == Op.not_) != (t == ty::boolean) { return 0; }
        },
        shift_left, shift_right, shift_right_signed, rotl, rotr => {
            if rhs == 0 || result != t || count < 8 || width(u) < 8 { return 0; }
            if count < 32 && code != Op.shift_left && code != Op.shift_right { return 0; }
        },
        add, sub, mul, div, rem => {
            if t != u || result != t || count < 8 { return 0; }
        },
        bit_and, bit_or, bit_xor, bit_andnot, and_, or_ => {
            if t != u || result != t { return 0; }
        },
        _ => { return 0; },
    }
    // Algebraic identities that hold across all widths and both targets.
    // Never invert float comparisons (NaN breaks `!(a < b) == (a >= b)`).
    if code == Op.not_ && n.words[lhs].form == Form.operation && !isFloat(n.words[n.words[lhs].a].ty) {
        let lo = n.words[lhs].op;
        if lo == Op.not_ { return n.words[lhs].a; }
        if lo == Op.equal { return operation(n, Op.not_equal, ty::boolean, n.words[lhs].a, n.words[lhs].b); }
        if lo == Op.not_equal { return operation(n, Op.equal, ty::boolean, n.words[lhs].a, n.words[lhs].b); }
        if lo == Op.less { return operation(n, Op.greater_equal, ty::boolean, n.words[lhs].a, n.words[lhs].b); }
        if lo == Op.greater_equal { return operation(n, Op.less, ty::boolean, n.words[lhs].a, n.words[lhs].b); }
        if lo == Op.less_equal { return operation(n, Op.greater, ty::boolean, n.words[lhs].a, n.words[lhs].b); }
        if lo == Op.greater { return operation(n, Op.less_equal, ty::boolean, n.words[lhs].a, n.words[lhs].b); }
    }
    if code == Op.bit_not && n.words[lhs].form == Form.operation && n.words[lhs].op == Op.bit_not {
        return n.words[lhs].a;
    }
    if code == Op.add && isLitZero(n, rhs) { return lhs; }
    if code == Op.sub {
        if isLitZero(n, rhs) { return lhs; }
        if lhs == rhs { return literal(n, result, 0); }
    }
    if code == Op.mul {
        if isLitZero(n, rhs) { return literal(n, result, 0); }
        if isLitOne(n, rhs) { return lhs; }
        if isLiteral(n, rhs) {
            let rv = literalU64(n, rhs);
            if rv > 0 && (rv & (rv - 1)) == 0 {
                var sh: u32 = 0;
                var tmp = rv;
                while tmp > 1 { tmp >>= 1; sh += 1; }
                let sh_lit = literal(n, t, sh);
                return operation(n, Op.shift_left, result, lhs, sh_lit);
            }
        }
    }
    if code == Op.bit_and || code == Op.and_ {
        if isLitZero(n, rhs) { return literal(n, result, 0); }
        if isLitAllOnes(n, rhs) || lhs == rhs { return lhs; }
    }
    if code == Op.bit_or || code == Op.or_ {
        if isLitZero(n, rhs) || lhs == rhs { return lhs; }
        if isLitAllOnes(n, rhs) { return rhs; }
    }
    if code == Op.bit_xor {
        if isLitZero(n, rhs) { return lhs; }
        if lhs == rhs { return literal(n, result, 0); }
    }
    if code == Op.bit_andnot {
        if isLitZero(n, rhs) { return lhs; }
        if isLitZero(n, lhs) || isLitAllOnes(n, rhs) || lhs == rhs { return literal(n, result, 0); }
    }
    if (code == Op.shift_left || code == Op.shift_right || code == Op.shift_right_signed ||
        code == Op.rotl || code == Op.rotr) && isLiteral(n, rhs) && (literalU64(n, rhs) & ((count - 1) as u64)) == 0 {
        return lhs;
    }
    if lhs == rhs {
        if code == Op.equal || code == Op.less_equal || code == Op.greater_equal { return literal(n, ty::boolean, 1); }
        if code == Op.not_equal || code == Op.less || code == Op.greater { return literal(n, ty::boolean, 0); }
    }
    // Narrow comparisons on zero-extended U8 values (`x.to_u32 < 0x80` -> `x < 0x80u8`).
    if (code == Op.equal || code == Op.not_equal || code == Op.less || code == Op.less_equal ||
        code == Op.greater || code == Op.greater_equal) && t != ty::u8_ && count > 8 &&
        n.words[lhs].form == Form.operation && n.words[lhs].op == Op.numeric_convert &&
        n.words[n.words[lhs].a].ty == ty::u8_ {
        let narrow_l = n.words[lhs].a;
        if isLiteral(n, rhs) {
            if isSigned(t) {
                let sv = literalI64(n, rhs);
                if sv < 0 {
                    let ans: u32 = if code == Op.not_equal || code == Op.greater || code == Op.greater_equal { 1 } else { 0 };
                    return literal(n, ty::boolean, ans);
                }
                if sv >= 256 {
                    let ans: u32 = if code == Op.not_equal || code == Op.less || code == Op.less_equal { 1 } else { 0 };
                    return literal(n, ty::boolean, ans);
                }
                return operation(n, code, ty::boolean, narrow_l, literal(n, ty::u8_, sv as u32));
            } else {
                let uv = literalU64(n, rhs);
                if uv >= 256 {
                    let ans: u32 = if code == Op.not_equal || code == Op.less || code == Op.less_equal { 1 } else { 0 };
                    return literal(n, ty::boolean, ans);
                }
                return operation(n, code, ty::boolean, narrow_l, literal(n, ty::u8_, uv as u32));
            }
        }
        if n.words[rhs].form == Form.operation && n.words[rhs].op == Op.numeric_convert &&
            n.words[n.words[rhs].a].ty == ty::u8_ {
            return operation(n, code, ty::boolean, narrow_l, n.words[rhs].a);
        }
    }
    // Constant folding (avoids bit-blasting constants in both modes).
    let folded, is_const = foldConstOp(n, code, t, result, lhs, rhs);
    if is_const { return folded; }
    // Word-level CSE before building bit gates.
    let existing = lookupWord(n, Form.operation, result, code, lhs, rhs, 0);
    if existing != 0 { return existing; }

    let x = n.words[lhs].bits;
    let y = n.words[rhs].bits;
    var w = Word { form: Form.operation, ty: result, a: lhs, b: rhs, op: code };
    match code {
        equal, not_equal, less, less_equal, greater, greater_equal => {
            w.bits[0] = compare(n, code, t, x, y);
        },
        numeric_convert => {
            for k in 0..width(result) {
                w.bits[k] = if k < count { x[k] } else if isSigned(t) { x[count - 1] } else { 0 };
            }
        },
        leading_zeros, trailing_zeros, popcnt => {
            if n.packed { w.bits = opaqueBits(n, result); }
            else { w.bits = countBits(n, code, count, x); }
        },
        not_, bit_not, neg => {
            if code == Op.neg { w.bits = addBits(n, y, x, count, true); }
            else { for k in 0..count { w.bits[k] = flip(n, x[k]); } }
        },
        shift_left, shift_right, shift_right_signed, rotl, rotr => {
            w.bits = shift(n, code, t, x, y);
        },
        add, sub, mul => {
            if code == Op.mul {
                if n.packed {
                    let tz = trailingZeroBits(x, count) + trailingZeroBits(y, count);
                    w.bits = opaqueBits(n, result, if tz > count { count } else { tz });
                } else {
                    w.bits = product(n, x, y, count);
                }
            } else { w.bits = addBits(n, x, y, count, code == Op.sub); }
        },
        div, rem => {
            // Both a zero divisor and signed MIN / -1 can trap. Only
            // expand a total operation, even inside an unobserved arm.
            var nonzero = false;
            var overflow = isSigned(t) && code == Op.div;
            var shift_by = count;
            for k in 0..count {
                if y[k] == 1 {
                    shift_by = if nonzero { count } else { k };
                    nonzero = true;
                }
                if y[k] == 0 { overflow = false; }
            }
            if (!nonzero || overflow) && !n.traps { return 0; }
            if !isSigned(t) && n.words[rhs].form == Form.literal && shift_by < count {
                if code == Op.div {
                    for k in shift_by..count { w.bits[k - shift_by] = x[k]; }
                } else {
                    for k in 0..shift_by { w.bits[k] = x[k]; }
                }
            } else if n.packed {
                w.bits = opaqueBits(n, result);
            } else { w.bits = divide(n, code, t, x, y); }
        },
        bit_and, bit_or, bit_xor, bit_andnot, and_, or_ => {
            for k in 0..count {
                if code == Op.bit_xor { w.bits[k] = xorBit(n, x[k], y[k]); }
                else if code == Op.bit_or || code == Op.or_ { w.bits[k] = choose(n, x[k], 1, y[k]); }
                else if code == Op.bit_andnot { w.bits[k] = choose(n, y[k], 0, x[k]); }
                else { w.bits[k] = choose(n, x[k], y[k], 0); }
            }
        },
        _ => { return 0; },
    }
    return intern(n, w);
}


// The construction order itself witnesses acyclicity after cutting past
// successors. Check every equation, even an arm made dead by a later mux.
fn seal(n: Net&, outputs: const u32[:]) -> bool {
    if n.broken || n.clock >= n.words.len || (n.clock != 0 && n.words[n.clock].ty != ty::boolean) { return false; }
    if !n.packed {
        for v, id in n.cells[..] {
            match v.gate {
                pair => { if id != 1 || v.a != 0 || v.b != 0 { return false; } },
                case_ => { if v.a >= id || v.b >= id || v.c >= id { return false; } },
                past => { if v.a >= n.cells.len { return false; } },
                input => { if v.b >= width(v.c) { return false; } },
            }
        }
    }
    for w, id in n.words[..] {
        match w.form {
            past => { if w.a == 0 || w.a >= n.words.len || n.words[w.a].ty != w.ty { return false; } },
            pair, choose, operation => { if w.a == 0 || w.a >= id || w.b >= id || w.c >= id { return false; } },
            _ => {},
        }
    }
    // Trace backwards from all requested observations. The clock is an
    // observation too. A loop with a discarded result can still diverge.
    var pending: u32[>..<] = [];
    var gates: u32[>..<] = [];
    pending.append(outputs);
    if n.clock != 0 { pending.push(n.clock); }
    if n.failure >= n.words.len || (n.failure != 0 && n.words[n.failure].ty != ty::boolean) { return false; }
    if n.failure != 0 { pending.push(n.failure); }
    for id in pending[..] {
        if id == 0 || id >= n.words.len || (width(n.words[id].ty) == 0 && !(n.packed && isFloat(n.words[id].ty))) { return false; }
        if !n.packed {
            let w .= n.words[id];
            gates.append(w.bits[..width(w.ty)]);
        }
    }
    while pending.len > 0 {
        let id = pending[pending.len - 1];
        pending.pop();
        let w .= n.words[id];
        w.uses += 1;
        if w.live { continue; }
        w.live = true;
        match w.form {
            choose => { pending.push(w.a); pending.push(w.b); pending.push(w.c); },
            operation => { pending.push(w.a); if w.b != 0 { pending.push(w.b); } },
            past => { pending.push(w.a); },
            _ => {},
        }
    }
    if !n.packed {
        while gates.len > 0 {
            let id = gates[gates.len - 1];
            gates.pop();
            let v .= n.cells[id];
            if v.live { continue; }
            v.live = true;
            match v.gate {
                past => { n.live_regs += 1; gates.push(v.a); },
                pair => { gates.push(v.a); gates.push(v.b); },
                case_ => { n.live_cases += 1; gates.push(v.a); gates.push(v.b); gates.push(v.c); },
                input => {},
            }
        }
    }
    return true;
}
