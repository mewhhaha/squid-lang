// Shortens functions that turn a number into another one with a jump table, such
// as the one that finds the constructor for the tag of a node. Such a function
// often gives back what it is given, or it answers yes for some numbers. It is
// run here for each number that it tells apart, and once for all larger ones.
// If the results have a rule, the rule takes the place of the body, which is then
// small enough to go into its callers.
namespace squid_direct_known_cases;
namespace unused = squid_direct_unused;
namespace wasm = squid_direct_writer;
import direct.unused;
import direct.writer;
import std;

// How many numbers are tried, and how many steps one run takes at most.
let most_cases: i64 = 1024;
let most_steps: i64 = 4096;
let largest_body: i64 = 1 << 16;

enum Kind { unknown, constant, moved }
// A number: `bits`, or the parameter plus `bits`.
struct Value { kind: Kind = Kind.unknown, bits: u32 = 0 }
struct Frame { begin: i64, height: i64 }

root struct Runner {
    locals: Value[>..<] = [],
    stack: Value[>..<] = [],
    frames: Frame[>..<] = [],
    // For the step that begins a construct: its `else` and its `end`.
    elses: i64[>..<] = [],
    ends: i64[>..<] = [],
    results: u32[>..<] = []
}

inline fn constant(bits: u32) -> Value { return Value { Kind.constant, bits }; }
fn bit(is_set: bool) -> Value { return constant(if is_set { 1 } else { 0 }); }

// Sums and differences go around at the end, as in Wasm.
fn plus(a: u32, b: u32) -> u32 { return ((a as u64 + b as u64) & 0xffffffff) as u32; }
fn minus(a: u32, b: u32) -> u32 { return ((a as u64 + 0x100000000 - b as u64) & 0xffffffff) as u32; }

fn constantAt(code: const u8[:], start: i64) -> u32 {
    var at = start;
    var bits: u64 = 0;
    var shift: u32 = 0;
    loop {
        let byte = code[at];
        at += 1;
        bits |= ((byte & 0x7f) as u64) << shift;
        shift += 7;
        if (byte & 0x80) == 0 {
            if (byte & 0x40) != 0 && shift < 32 { bits |= (0xffffffff as u64) << shift; }
            return (bits & 0xffffffff) as u32;
        }
    }
}

// The result of a comparison without a sign or of an addition, for a parameter that is at least `least`.
fn combineMoved(opcode: u8, left: Value, right: Value, least: u32) -> Value {
    let is_left = left.kind == Kind.moved;
    if is_left == (right.kind == Kind.moved) { return Value {}; }
    let moved = if is_left { left.bits } else { right.bits };
    let other = if is_left { right.bits } else { left.bits };
    if opcode == wasm::OP_i32_add || (opcode == wasm::OP_i32_sub && is_left) {
        let bits = if opcode == wasm::OP_i32_add { plus(moved, other) } else { minus(moved, other) };
        return Value { Kind.moved, bits };
    }
    // Only what was taken away from it is known to leave the numbers in order.
    let taken = minus(0, moved);
    if taken > least || other >= least - taken { return Value {}; }
    if opcode == wasm::OP_i32_eq { return bit(false); }
    if opcode == wasm::OP_i32_ne { return bit(true); }
    if opcode == wasm::OP_i32_lt_u || opcode == wasm::OP_i32_le_u { return bit(!is_left); }
    if opcode == wasm::OP_i32_gt_u || opcode == wasm::OP_i32_ge_u { return bit(is_left); }
    return Value {};
}
fn combine(opcode: u8, left: Value, right: Value, least: u32) -> Value {
    if left.kind == Kind.unknown || right.kind == Kind.unknown { return Value {}; }
    if left.kind == Kind.moved || right.kind == Kind.moved { return combineMoved(opcode, left, right, least); }
    let a = left.bits;
    let b = right.bits;
    if opcode == wasm::OP_i32_eq { return bit(a == b); }
    if opcode == wasm::OP_i32_ne { return bit(a != b); }
    if opcode == wasm::OP_i32_lt_u { return bit(a < b); }
    if opcode == wasm::OP_i32_le_u { return bit(a <= b); }
    if opcode == wasm::OP_i32_gt_u { return bit(a > b); }
    if opcode == wasm::OP_i32_ge_u { return bit(a >= b); }
    if opcode == wasm::OP_i32_add { return constant(plus(a, b)); }
    if opcode == wasm::OP_i32_sub { return constant(minus(a, b)); }
    if opcode == wasm::OP_i32_and { return constant(a & b); }
    if opcode == wasm::OP_i32_or { return constant(a | b); }
    if opcode == wasm::OP_i32_xor { return constant(a ^ b); }
    if opcode == wasm::OP_i32_shl { return constant(a << (b & 31)); }
    if opcode == wasm::OP_i32_shr_u { return constant(a >> (b & 31)); }
    return Value {};
}

// Leaves the construct that `target` begins, with the values that it gives. Returns the step after it.
fn leave(p: const unused::Pass&, r: Runner&, target: i64) -> i64 {
    let end = r.ends[target];
    let count = p.steps[end].pushes as i64;
    var frame = r.frames[r.frames.len - 1];
    r.frames.pop();
    while frame.begin != target {
        frame = r.frames[r.frames.len - 1];
        r.frames.pop();
    }
    let first = r.stack.len - count;
    for i in 0..count { r.stack[frame.height + i] = r.stack[first + i]; }
    r.stack.resize(frame.height + count);
    return end + 1;
}

// Runs the body with a value for one parameter. Returns false if it depends on something else, or does more than that.
fn follow(p: const unused::Pass&, r: Runner&, param: i64, given: Value, least: u32) -> Value, bool {
    r.locals.clear();
    r.stack.clear();
    r.frames.clear();
    for kind, i in p.kinds {
        r.locals.push(if i == param { given } else if i >= p.params && kind == wasm::VT_i32 { constant(0) } else { Value {} });
    }
    var at: i64 = 0;
    for _ in 0..most_steps {
        let step = p.steps[at];
        let opcode = step.opcode;
        at += 1;
        if opcode == wasm::OP_end {
            if step.begin == unused::no_step { return r.stack[r.stack.len - 1], true; }
            r.frames.pop();
        } else if opcode == wasm::OP_else_ {
            at = leave(p, r, step.begin);
        } else if opcode == wasm::OP_block {
            r.frames.push(Frame { begin: at - 1, height: r.stack.len });
        } else if opcode == wasm::OP_if_ {
            let chosen = r.stack[r.stack.len - 1];
            r.stack.pop();
            if chosen.kind != Kind.constant { return Value {}, false; }
            if chosen.bits != 0 || step.has_else { r.frames.push(Frame { begin: at - 1, height: r.stack.len }); }
            if chosen.bits == 0 { at = (if step.has_else { r.elses[at - 1] } else { r.ends[at - 1] }) + 1; }
        } else if opcode == wasm::OP_br || opcode == wasm::OP_br_if || opcode == wasm::OP_br_table {
            var target: i64 = step.target;
            if opcode != wasm::OP_br {
                let chosen = r.stack[r.stack.len - 1];
                r.stack.pop();
                if opcode == wasm::OP_br_if {
                    if chosen.kind != Kind.constant { return Value {}, false; }
                    if chosen.bits == 0 { continue; }
                } else {
                    let last = unused::tableLength(p, step) - 1;
                    var index = last;
                    if chosen.kind == Kind.constant {
                        if (chosen.bits as i64) < last { index = chosen.bits as i64; }
                    } else {
                        // All numbers have to be past the end of the table.
                        let is_past = combine(wasm::OP_i32_ge_u, chosen, constant(last as! u32), least);
                        if is_past.kind != Kind.constant || is_past.bits == 0 { return Value {}, false; }
                    }
                    target = p.targets[(step.operand as i64) + index];
                }
            }
            if target == unused::no_step { return r.stack[r.stack.len - 1], true; }
            if p.steps[target].opcode == wasm::OP_loop { return Value {}, false; }
            at = leave(p, r, target);
        } else if opcode == wasm::OP_return_ {
            return r.stack[r.stack.len - 1], true;
        } else if step.acts || opcode == wasm::OP_unreachable_ || opcode == wasm::OP_call {
            return Value {}, false;
        } else if opcode == wasm::OP_local_get {
            r.stack.push(r.locals[step.operand]);
        } else if opcode == wasm::OP_local_set || opcode == wasm::OP_local_tee {
            r.locals[step.operand] = r.stack[r.stack.len - 1];
            if opcode == wasm::OP_local_set { r.stack.pop(); }
        } else {
            let first = r.stack.len - step.pops;
            var made = Value {};
            if opcode == wasm::OP_i32_const {
                made = constant(constantAt(p.code[..], step.at + 1));
            } else if opcode == wasm::OP_i32_eqz {
                made = combine(wasm::OP_i32_eq, r.stack[first], constant(0), least);
            } else if opcode == wasm::OP_select {
                let chosen = r.stack[first + 2];
                if chosen.kind == Kind.constant { made = r.stack[if chosen.bits != 0 { first } else { first + 1 }]; }
            } else if step.pops == 2 && opcode >= wasm::OP_i32_eq && opcode <= wasm::OP_i32_rotr {
                made = combine(opcode, r.stack[first], r.stack[first + 1], least);
            }
            r.stack.resize(first);
            if step.pushes != 0 { r.stack.push(made); }
        }
    }
    return Value {}, false;
}

fn number(out: u8[>..<]&, bits: u32) {
    wasm::byte(out, wasm::OP_i32_const);
    wasm::sleb(out, if bits < 0x80000000 { bits as i64 } else { bits as i64 - 0x100000000 });
}

// Writes a body for what was found: `results` for the first numbers, and `rest` for all others.
fn write(r: const Runner&, out: u8[>..<]&, param: u32, rest: Value) -> bool {
    let count = r.results.len;
    var is_moved = true;
    var is_bit = rest.kind == Kind.constant && rest.bits <= 1 && count < 64;
    let move = r.results[0];
    var mask: u64 = 0;
    for result, i in r.results {
        if result != plus(move, i as! u32) { is_moved = false; }
        if result > 1 { is_bit = false; }
        if result == 1 { mask |= (1 as u64) << (i as u32); }
    }
    wasm::uleb(out, 0);
    if is_moved {
        wasm::localOp(out, wasm::OP_local_get, param);
        if move != 0 {
            number(out, move);
            wasm::byte(out, wasm::OP_i32_add);
        }
        if rest.kind == Kind.constant {
            number(out, rest.bits);
            wasm::localOp(out, wasm::OP_local_get, param);
            number(out, count as! u32);
            wasm::byte(out, wasm::OP_i32_lt_u);
            wasm::byte(out, wasm::OP_select);
        } else if rest.bits != move { return false; }
    } else if is_bit {
        wasm::byte(out, wasm::OP_i64_const);
        wasm::sleb(out, mask as! i64);
        wasm::localOp(out, wasm::OP_local_get, param);
        wasm::byte(out, wasm::OP_i64_extend_i32_u);
        wasm::byte(out, wasm::OP_i64_shr_u);
        wasm::byte(out, wasm::OP_i32_wrap_i64);
        number(out, 1);
        wasm::byte(out, wasm::OP_i32_and);
        number(out, rest.bits);
        wasm::localOp(out, wasm::OP_local_get, param);
        number(out, count as! u32);
        wasm::byte(out, wasm::OP_i32_lt_u);
        wasm::byte(out, wasm::OP_select);
    } else { return false; }
    wasm::byte(out, wasm::OP_end);
    return true;
}

fn shorten(p: const unused::Pass&, r: Runner&, param: i64, out: u8[>..<]&) -> bool {
    // From where on all numbers are the same case.
    var least: i64 = 16;
    var rest = Value {};
    loop {
        let found, is_known = follow(p, r, param, Value { Kind.moved, 0 }, least as! u32);
        rest = found;
        if is_known && found.kind != Kind.unknown { break; }
        least *= 2;
        if least > most_cases { return false; }
    }
    r.results.clear();
    for i in 0..least {
        let found, is_known = follow(p, r, param, constant(i as! u32), 0);
        if !is_known || found.kind != Kind.constant { return false; }
        r.results.push(found.bits);
    }
    while rest.kind == Kind.constant && r.results.len > 1 && r.results[r.results.len - 1] == rest.bits { r.results.pop(); }
    out.clear();
    return write(r, out, param as! u32, rest);
}

fn tryFunction(module: const wasm::Module&, p: unused::Pass&, r: Runner&, index: i64, out: u8[>..<]&) -> bool {
    let function = module.functions[index];
    let results = wasm::types(module, module.signatures[function.signature].results);
    if results.len != 1 || results[0] != wasm::VT_i32 || function.body.len <= 48 || function.body.len > largest_body { return false; }
    if !unused::read(module, p, index) { return false; }
    r.elses.clear();
    r.elses.resize(p.steps.len, 0);
    r.ends.clear();
    r.ends.resize(p.steps.len, 0);
    var has_table = false;
    for step, i in p.steps {
        if step.opcode == wasm::OP_br_table { has_table = true; }
        if step.begin == unused::no_step { continue; }
        if step.opcode == wasm::OP_else_ { r.elses[step.begin] = i; }
        if step.opcode == wasm::OP_end { r.ends[step.begin] = i; }
    }
    if !has_table { return false; }
    for param in 0..p.params {
        if p.kinds[param] != wasm::VT_i32 || !shorten(p, r, param, out) { continue; }
        return true;
    }
    return false;
}

fn run(module: wasm::Module&, p: unused::Pass&, shortened: bool[>..<]&) -> bool {
    var r = Runner {};
    var out: u8[>..<] = [];
    shortened.clear();
    shortened.resize(module.functions.len, false);
    var any = false;
    for index in 0..module.functions.len {
        if !tryFunction(module, p, r, index, out) { continue; }
        wasm::setBody(module, (module.imports.len + index) as! u32, out[..]);
        module.functions[index].separate = false;
        shortened[index] = true;
        any = true;
    }
    return any;
}
