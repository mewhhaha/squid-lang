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

fn same(a: const Bits&, b: const Bits&, count: u32) -> bool {
    for k in 0..count { if a[k] != b[k] { return false; } }
    return true;
}
fn addWord(n: Net&, w: Word) -> u32 {
    if n.broken || n.words.len >= 1024 { n.broken = true; return 0; }
    let id = n.words.len as u32;
    n.words.push(w);
    return id;
}
fn intern(n: Net&, w: Word) -> u32 {
    let count = width(w.ty);
    var literal: u64 = 0;
    for k in 0..count {
        if w.bits[k] > 1 {
            // Alias an existing whole product, including simplified arms.
            for old in [w.a, w.b, w.c] {
                if old != 0 && n.words[old].ty == w.ty && same(n.words[old].bits, w.bits, count) { return old; }
            }
            return addWord(n, w);
        }
        literal |= (w.bits[k] as u64) << k;
    }
    return addWord(n, Word { form: Form.literal, ty: w.ty, a: literal as! u32, b: (literal >> 32) as u32, bits: w.bits });
}
fn literal(n: Net&, t: Ty, value: u32, high: u32 = 0) -> u32 {
    var w = Word { form: Form.literal, ty: t, a: value, b: high };
    for k in 0..width(t) {
        w.bits[k] = if k < 32 { (value >> k) & 1 } else { (high >> (k - 32)) & 1 };
    }
    return addWord(n, w);
}
fn input(n: Net&, t: Ty, local: u32) -> u32 {
    var w = Word { form: Form.input, ty: t, a: local };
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
recursive fn mux(n: Net&, cond: u32, yes: u32, no: u32) -> u32 {
    let t = n.words[yes].ty;
    if n.words[cond].ty != ty::boolean || n.words[no].ty != t { n.broken = true; return 0; }
    if yes == no { return yes; }
    let test = n.words[cond].bits[0];
    if test == 0 { return no; }
    if test == 1 { return yes; }
    if n.words[yes].form == Form.pair || n.words[no].form == Form.pair {
        if n.words[yes].form != n.words[no].form { n.broken = true; return 0; }
        let head = mux(n, cond, n.words[yes].a, n.words[no].a);
        let tail = mux(n, cond, n.words[yes].b, n.words[no].b);
        return pair(n, t, head, tail);
    }
    if width(t) == 0 { n.broken = true; return 0; }
    var w = Word { form: Form.choose, ty: t, a: cond, b: yes, c: no };
    for k in 0..width(t) {
        let a = n.words[yes].bits[k];
        let b = n.words[no].bits[k];
        w.bits[k] = choose(n, test, a, b);
    }
    return intern(n, w);
}

// Allocate the register first. Only the successor may refer forward.
fn past(n: Net&, t: Ty) -> u32 {
    var w = Word { form: Form.past, ty: t, a: missing };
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
    if width(n.words[seed].ty) == 0 { n.broken = true; return 0, 0; }
    let t = n.words[seed].ty;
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
recursive fn operation(n: Net&, op: Op, result: Ty, a: u32, b: u32 = 0) -> u32 {
    if n.broken || a == 0 || width(result) == 0 { return 0; }
    let t = n.words[a].ty;
    let u = n.words[b].ty;
    let count = width(t);
    if count == 0 || (b != 0 && width(u) == 0) { return 0; }
    let x = n.words[a].bits;
    let y = n.words[b].bits;
    var w = Word { form: Form.operation, ty: result, a: a, b: b, op: op };
    match op {
        equal, not_equal, less, less_equal, greater, greater_equal => {
            if t != u || result != ty::boolean { return 0; }
            w.bits[0] = compare(n, op, t, x, y);
        },
        numeric_convert => {
            if b != 0 || t == ty::boolean || result == ty::boolean { return 0; }
            for k in 0..width(result) {
                w.bits[k] = if k < count { x[k] } else if isSigned(t) { x[count - 1] } else { 0 };
            }
        },
        leading_zeros, trailing_zeros, popcnt => {
            if b != 0 || (t != ty::u32_ && t != ty::u64_) || result != ty::u32_ { return 0; }
            w.bits = countBits(n, op, count, x);
        },
        abs => {
            if b != 0 || result != t || count < 8 { return 0; }
            if !isSigned(t) { return a; }
            let zero = literal(n, t, 0);
            let negative = operation(n, Op.less, ty::boolean, a, zero);
            let positive = operation(n, Op.neg, t, a);
            return mux(n, negative, positive, a);
        },
        not_, bit_not, neg => {
            if b != 0 || result != t || (op == Op.not_) != (t == ty::boolean) { return 0; }
            if op == Op.neg { w.bits = addBits(n, y, x, count, true); }
            else { for k in 0..count { w.bits[k] = flip(n, x[k]); } }
        },
        shift_left, shift_right, shift_right_signed, rotl, rotr => {
            if b == 0 || result != t || count < 8 || width(u) < 8 { return 0; }
            if count < 32 && op != Op.shift_left && op != Op.shift_right { return 0; }
            w.bits = shift(n, op, t, x, y);
        },
        add, sub, mul => {
            if t != u || result != t || count < 8 { return 0; }
            if op == Op.mul { w.bits = product(n, x, y, count); }
            else { w.bits = addBits(n, x, y, count, op == Op.sub); }
        },
        div, rem => {
            if t != u || result != t || count < 8 { return 0; }
            // Both a zero divisor and signed MIN / -1 can trap. Only
            // expand a total operation, even inside an unobserved arm.
            var nonzero = false;
            var overflow = isSigned(t) && op == Op.div;
            var shift_by = count;
            for k in 0..count {
                if y[k] == 1 {
                    shift_by = if nonzero { count } else { k };
                    nonzero = true;
                }
                if y[k] == 0 { overflow = false; }
            }
            if !nonzero || overflow { return 0; }
            if !isSigned(t) && n.words[b].form == Form.literal && shift_by < count {
                if op == Op.div {
                    for k in shift_by..count { w.bits[k - shift_by] = x[k]; }
                } else {
                    for k in 0..shift_by { w.bits[k] = x[k]; }
                }
            } else { w.bits = divide(n, op, t, x, y); }
        },
        bit_and, bit_or, bit_xor, bit_andnot, and_, or_ => {
            if t != u || result != t { return 0; }
            for k in 0..count {
                if op == Op.bit_xor { w.bits[k] = xorBit(n, x[k], y[k]); }
                else if op == Op.bit_or || op == Op.or_ { w.bits[k] = choose(n, x[k], 1, y[k]); }
                else if op == Op.bit_andnot { w.bits[k] = choose(n, y[k], 0, x[k]); }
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
    for v, id in n.cells[..] {
        match v.gate {
            pair => { if id != 1 || v.a != 0 || v.b != 0 { return false; } },
            case_ => { if v.a >= id || v.b >= id || v.c >= id { return false; } },
            past => { if v.a >= n.cells.len { return false; } },
            input => { if v.b >= width(v.c) { return false; } },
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
        if id == 0 || id >= n.words.len || width(n.words[id].ty) == 0 { return false; }
        let w .= n.words[id];
        gates.append(w.bits[..width(w.ty)]);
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
    return true;
}
