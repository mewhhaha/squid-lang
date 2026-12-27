// Leaves out what nobody reads. A function that returns a value with several
// parts computes them all, also for a caller that only looks at one of them. It
// gets a copy here for each set of parts that callers read, and the code that
// only led to the other parts goes away, in callers as well.
//
// This works on the bodies at the very end, after small functions went into their
// callers. It only runs for a module that no later build changes in place.
namespace squid_direct_unused;
namespace wasm = squid_direct_writer;
namespace rt = squid_direct_runtime;
import direct.runtime;
import direct.writer;
import std;

// Copies of a body beyond this size only differ in how many of the first results they have.
let exact_limit: i64 = 400;
// All copies together make the module at most this part and this many bytes larger.
let copied_part: i64 = 3;
let copied_bytes: i64 = 4096;
// More rounds than this mean that a loop is in a loop that often. Then the body stays as it is.
let round_limit: i64 = 64;
let no_step: i64 = -1;

struct Step {
    opcode: u8 = 0,
    pops: i32 = 0,
    pushes: i32 = 0,
    // A local, a function, or the first of `targets` of a `br_table`.
    operand: u32 = 0,
    // Where it is in the code.
    at: i64 = 0,
    end: i64 = 0,
    // Where the instructions begin that make its operands.
    first: i64 = 0,
    // At `else` and `end`: the beginning of the construct.
    begin: i64 = no_step,
    has_else: bool = false,
    // How many constructs are around it.
    depth: i64 = 0,
    // It does more than to make a value and to write locals.
    acts: bool = false,
    // The outermost construct that a jump goes to, or `no_step` for the whole function.
    jumps: bool = false,
    target: i64 = no_step,
    // Values that leave the function here, in `leaving`.
    leaving: i64 = 0,
    leaves: bool = false
}
struct Open { at: i64, height: i64, results: i64, is_loop: bool }
// A value on the stack. `call` is the call that made it together with others, and `part` its place there.
struct Entry { first: i64, call: i64, part: i64 }
// The first of `loop_sets` for a loop.
struct Loop { at: i64, set: i64 }
// A copy of `function` that returns the results in `needed`.
struct Copy { function: i64, needed: u64, index: u32, next: u32 = 0 }
struct Unneeded { first: i64, last: i64 }

struct Callee { index: u32 = 0, given: u64 = 0, first: i64 = no_step }

struct Known {
    // It only makes values from what it is given and what it reads.
    is_pure: bool = false,
    acts: bool = true,
    first_called: i64 = 0,
    called: i64 = 0,
    first_copy: u32 = 0
}

root struct Pass {
    code: u8[>..<] = [],
    steps: Step[>..<] = [],
    targets: i64[>..<] = [],
    open: Open[>..<] = [],
    stack: Entry[>..<] = [],
    leaving: Entry[>..<] = [],
    kinds: u8[>..<] = [],
    params: i64 = 0,
    // For each step: how many before it act.
    acting: i64[>..<] = [],
    words: i64 = 0,
    // The locals that are read later: now, after each construct around, and after the `if` part of it.
    live: u64[>..<] = [],
    around: u64[>..<] = [],
    loops: Loop[>..<] = [],
    loop_sets: u64[>..<] = [],
    removed: bool[>..<] = [],
    dropped: bool[>..<] = [],
    drop_after: bool[>..<] = [],
    // For a call: the results that are needed, and whether they leave the function.
    needed: u64[>..<] = [],
    narrowed: bool[>..<] = [],
    passed_on: bool[>..<] = [],
    // For a narrowed call: the function to call now, the results it gives, and the first of `added` locals if some of those
    // have to go away under others.
    callees: Callee[>..<] = [],
    added: i64 = 0,
    unneeded: Unneeded[>..<] = [],
    // The new numbers of the locals.
    places: u32[>..<] = [],
    known: Known[>..<] = [],
    called: i64[>..<] = [],
    copies: Copy[>..<] = [],
    copied: i64 = 0,
    may_copy: i64 = 0,
    out: u8[>..<] = []
}

fn calledSignature(module: const wasm::Module&, called: u32) -> wasm::Signature {
    let id = if called < module.imports.len { module.imports[called].signature }
        else { module.functions[called - module.imports.len].signature };
    return module.signatures[id];
}

// How many values an instruction takes and makes, when that does not depend on types.
fn arity(opcode: u8) -> i32, i32, bool {
    if opcode == wasm::OP_drop || opcode == wasm::OP_local_set || opcode == wasm::OP_global_set || opcode == wasm::OP_br_if || opcode == wasm::OP_br_table { return 1, 0, true; }
    if opcode == wasm::OP_select { return 3, 1, true; }
    if opcode == wasm::OP_nop || opcode == wasm::OP_unreachable_ || opcode == wasm::OP_return_ || opcode == wasm::OP_br { return 0, 0, true; }
    if opcode == wasm::OP_local_get || opcode == wasm::OP_global_get || opcode == wasm::OP_memory_size { return 0, 1, true; }
    if opcode >= wasm::OP_i32_const && opcode <= wasm::OP_f64_const { return 0, 1, true; }
    if opcode == wasm::OP_local_tee || opcode == wasm::OP_memory_grow { return 1, 1, true; }
    if opcode >= wasm::OP_i32_load && opcode <= wasm::OP_i64_load32_u { return 1, 1, true; }
    if opcode >= wasm::OP_i32_store && opcode <= wasm::OP_i64_store32 { return 2, 0, true; }
    if opcode == wasm::OP_i32_eqz || opcode == wasm::OP_i64_eqz { return 1, 1, true; }
    if opcode >= wasm::OP_i32_eq && opcode <= wasm::OP_f64_ge { return 2, 1, true; }
    if (opcode >= wasm::OP_i32_clz && opcode <= wasm::OP_i32_popcnt) || (opcode >= wasm::OP_i64_clz && opcode <= wasm::OP_i64_popcnt) ||
        (opcode >= wasm::OP_f32_abs && opcode <= wasm::OP_f32_sqrt) || (opcode >= wasm::OP_f64_abs && opcode <= wasm::OP_f64_sqrt) ||
        (opcode >= wasm::OP_i32_wrap_i64 && opcode <= 0xc4) { return 1, 1, true; }
    if opcode >= wasm::OP_i32_add && opcode <= 0xa6 { return 2, 1, true; }
    return 0, 0, false;
}

// Whether it can fail or changes something that others see. A division by a constant other than 0 and -1 does not fail.
fn actsAlone(p: const Pass&, opcode: u8) -> bool {
    if (opcode >= wasm::OP_i32_store && opcode <= wasm::OP_i64_store32) || opcode == wasm::OP_global_set || opcode == wasm::OP_memory_grow { return true; }
    // From a float to an integer.
    if (opcode >= 0xa8 && opcode <= 0xab) || (opcode >= 0xae && opcode <= 0xb1) { return true; }
    let divides = (opcode >= wasm::OP_i32_div_s && opcode <= wasm::OP_i32_rem_u) || (opcode >= wasm::OP_i64_div_s && opcode <= wasm::OP_i64_rem_u);
    if !divides || p.steps.len == 0 { return divides; }
    let before = p.steps[p.steps.len - 1];
    let operand = p.code[before.at + 1];
    return (before.opcode != wasm::OP_i32_const && before.opcode != wasm::OP_i64_const) || operand == 0 || operand == 0x7f;
}

fn hasOpcodes(p: const Pass&, opcodes: const u8[:]) -> bool {
    if p.steps.len < opcodes.len { return false; }
    let first = p.steps.len - opcodes.len;
    for opcode, i in opcodes { if p.steps[first + i].opcode != opcode { return false; } }
    return true;
}
// The checks that an array still exists and that an index is inside of it never fail in a checked program, so that they go
// away together with the access. All other failures stay.
fn isCheck(p: const Pass&) -> bool {
    return hasOpcodes(p, [wasm::OP_local_get, wasm::OP_local_get, wasm::OP_i32_ge_u, wasm::OP_if_]) || isOwnerCheck(p);
}
// The table entry of an owner is found by its slot, and its last word has to be the generation.
fn isOwnerCheck(p: const Pass&) -> bool {
    // Where the start of the owner blocks is part of the load, its offset takes three bytes.
    if hasOpcodes(p, [wasm::OP_i32_shl, wasm::OP_local_tee, wasm::OP_i32_load, wasm::OP_local_get, wasm::OP_i32_ne, wasm::OP_if_]) {
        let end = p.steps[p.steps.len - 4].end;
        let offset = rt::flat_owner_base + rt::entry_generation;
        return p.code[end - 3] as u32 == ((offset & 127) | 128) && p.code[end - 2] as u32 == ((offset >> 7 & 127) | 128) && p.code[end - 1] as u32 == offset >> 14;
    }
    if !hasOpcodes(p, [wasm::OP_i32_shl, wasm::OP_i32_const, wasm::OP_i32_add, wasm::OP_local_tee, wasm::OP_i32_load, wasm::OP_local_get, wasm::OP_i32_ne, wasm::OP_if_]) &&
        !hasOpcodes(p, [wasm::OP_i32_and, wasm::OP_i32_const, wasm::OP_i32_shl, wasm::OP_i32_add, wasm::OP_local_tee, wasm::OP_i32_load, wasm::OP_local_get, wasm::OP_i32_ne, wasm::OP_if_]) {
        return false;
    }
    let generation = p.steps[p.steps.len - 4];
    return p.code[generation.end - 1] == rt::entry_generation;
}

// Notes the values on top of the stack that leave the function at this step.
fn leave(p: Pass&, step: Step&, results: i64) -> bool {
    if p.stack.len < results { return false; }
    step.leaves = true;
    step.leaving = p.leaving.len;
    for i in p.stack.len - results..p.stack.len { p.leaving.push(p.stack[i]); }
    return true;
}

// Reads a body. Returns false for one with something in it that this does not know. What cannot be reached is left out.
fn read(module: const wasm::Module&, p: Pass&, index: i64) -> bool {
    let function = module.functions[index];
    let signature = module.signatures[function.signature];
    p.code.clear();
    p.code.append(wasm::text(module, function.body));
    p.steps.clear();
    p.targets.clear();
    p.open.clear();
    p.stack.clear();
    p.leaving.clear();
    p.kinds.clear();
    p.kinds.append(wasm::types(module, signature.params));
    p.params = p.kinds.len;
    var at: i64 = 0;
    let groups, valid_groups = wasm::codeU32(p.code[..], at);
    if !valid_groups { return false; }
    for _ in 0..(groups as i64) {
        let count, valid = wasm::codeU32(p.code[..], at);
        if !valid || at >= p.code.len || p.kinds.len + count > 50000 { return false; }
        for _ in 0..(count as i64) { p.kinds.push(p.code[at]); }
        at += 1;
    }
    let results = signature.results.len;
    p.open.push(Open { at: no_step, height: 0, results: results, is_loop: false });
    var dead = false;
    var skipped: i64 = 0;
    while at < p.code.len {
        let start = at;
        let opcode = p.code[at];
        at += 1;
        let here = p.steps.len;
        var step = Step { opcode: opcode, at: start, first: here, depth: p.open.len, .. };
        var block_results: i64 = 0;
        if opcode == wasm::OP_block || opcode == wasm::OP_loop || opcode == wasm::OP_if_ {
            if at >= p.code.len { return false; }
            let kind = p.code[at];
            if kind >= 0x40 && kind < 0x80 {
                at += 1;
                block_results = if kind == 0x40 { 0 } else { 1 };
            } else {
                let id, valid = wasm::codeU32(p.code[..], at);
                if !valid || id >= module.signatures.len || module.signatures[id].params.len != 0 { return false; }
                block_results = module.signatures[id].results.len;
            }
        } else if opcode == wasm::OP_local_get || opcode == wasm::OP_local_set || opcode == wasm::OP_local_tee || opcode == wasm::OP_br || opcode == wasm::OP_br_if || opcode == wasm::OP_call {
            let operand, valid = wasm::codeU32(p.code[..], at);
            if !valid { return false; }
            step.operand = operand;
        } else if opcode == wasm::OP_br_table {
            let count, valid = wasm::codeU32(p.code[..], at);
            if !valid { return false; }
            step.operand = p.targets.len as! u32;
            step.target = here;
            for _ in 0..(count as i64) + 1 {
                let label, valid_label = wasm::codeU32(p.code[..], at);
                if !valid_label { return false; }
                if dead { continue; }
                if label >= p.open.len { return false; }
                let to = p.open[p.open.len - 1 - label];
                if !to.is_loop && to.results != 0 { return false; }
                p.targets.push(to.at);
                if to.at < step.target { step.target = to.at; }
            }
            step.jumps = true;
        } else if opcode == wasm::OP_call_indirect {
            let id, valid = wasm::codeU32(p.code[..], at);
            if !valid || id >= module.signatures.len || !wasm::skipCodeLeb(p.code[..], at) { return false; }
            step.operand = id;
        } else if opcode == wasm::OP_prefix_fc {
            let sub, valid = wasm::codeU32(p.code[..], at);
            if !valid || (sub > 7 && sub != 10 && sub != 11) { return false; }
            if sub == 10 { at += 2; } else if sub == 11 { at += 1; }
            step.pops = if sub <= 7 { 1 } else { 3 };
            step.pushes = if sub <= 7 { 1 } else { 0 };
            step.acts = sub > 7;
        } else if opcode == wasm::OP_prefix_fd || opcode == wasm::OP_return_call || opcode == wasm::OP_return_call_indirect ||
            !wasm::skipCodeOperand(p.code[..], at, opcode) { return false; }
        step.end = at;
        if dead {
            if opcode == wasm::OP_block || opcode == wasm::OP_loop || opcode == wasm::OP_if_ { skipped += 1; continue; }
            if opcode == wasm::OP_end && skipped != 0 { skipped -= 1; continue; }
            if skipped != 0 || (opcode != wasm::OP_end && opcode != wasm::OP_else_) { continue; }
        }
        let floor = p.open[p.open.len - 1].height;
        if opcode == wasm::OP_else_ || opcode == wasm::OP_end {
            let around = p.open[p.open.len - 1];
            if !dead && p.stack.len != around.height + around.results { return false; }
            if opcode == wasm::OP_end && p.open.len == 1 {
                if !dead && !leave(p, step, results) { return false; }
                p.steps.push(step);
                return at == p.code.len;
            }
            p.stack.resize(around.height);
            dead = false;
            step.begin = around.at;
            step.first = p.steps[around.at].first;
            step.depth = p.steps[around.at].depth;
            if opcode == wasm::OP_else_ {
                p.steps[around.at].has_else = true;
            } else {
                p.open.pop();
                step.pushes = around.results as! i32;
                for part in 0..around.results {
                    p.stack.push(Entry { first: step.first, call: if around.results == 1 { no_step } else { here }, part: part });
                }
            }
            p.steps.push(step);
            continue;
        }
        if opcode == wasm::OP_call || opcode == wasm::OP_call_indirect {
            if opcode == wasm::OP_call && step.operand >= module.imports.len + module.functions.len { return false; }
            let called = if opcode == wasm::OP_call { calledSignature(module, step.operand) } else { module.signatures[step.operand] };
            step.pops = called.params.len as! i32;
            step.pushes = called.results.len as! i32;
            if opcode == wasm::OP_call_indirect { step.pops += 1; step.acts = true; }
        } else if opcode == wasm::OP_if_ {
            step.pops = 1;
        } else if opcode == wasm::OP_loop {
            // It may never end.
            step.acts = true;
        } else if opcode != wasm::OP_block && opcode != wasm::OP_prefix_fc {
            let pops, pushes, is_known = arity(opcode);
            if !is_known { return false; }
            step.pops = pops;
            step.pushes = pushes;
            step.acts = actsAlone(p, opcode);
        }
        if p.stack.len < floor + step.pops { return false; }
        if step.pops != 0 {
            step.first = p.stack[p.stack.len - step.pops].first;
            p.stack.resize(p.stack.len - step.pops);
        }
        if opcode == wasm::OP_block || opcode == wasm::OP_loop || opcode == wasm::OP_if_ {
            step.pushes = 0;
            p.open.push(Open { at: here, height: p.stack.len, results: block_results, is_loop: opcode == wasm::OP_loop });
            p.steps.push(step);
            continue;
        }
        if opcode == wasm::OP_br || opcode == wasm::OP_br_if {
            if step.operand >= p.open.len { return false; }
            let to = p.open[p.open.len - 1 - step.operand];
            step.jumps = true;
            step.target = to.at;
            if to.at == no_step {
                if opcode == wasm::OP_br_if { if results != 0 { return false; } }
                else if !leave(p, step, results) { return false; }
            } else if opcode == wasm::OP_br && !to.is_loop && p.stack.len < floor + to.results { return false; }
            dead = opcode == wasm::OP_br;
        } else if opcode == wasm::OP_br_table {
            dead = true;
        } else if opcode == wasm::OP_return_ {
            if !leave(p, step, results) { return false; }
            step.jumps = true;
            dead = true;
        } else if opcode == wasm::OP_unreachable_ {
            step.acts = !isCheck(p);
            dead = true;
        }
        for part in 0..(step.pushes as i64) {
            p.stack.push(Entry { first: step.first, call: if step.pushes == 1 { no_step } else { here }, part: part });
        }
        p.steps.push(step);
    }
    return false;
}

// Finds the functions that only make values. One that may call itself is none of them.
fn findPure(module: const wasm::Module&, p: Pass&) {
    p.known.clear();
    p.called.clear();
    var waiting: i64[>..<] = [];
    for index in 0..module.functions.len {
        var known = Known {};
        // To prepare a constant only matters to those who read it.
        if module.functions[index].is_constant { known.is_pure = true; known.acts = false; }
        else if module.functions[index].body.len != 0 && !module.functions[index].prepares && read(module, p, index) {
            known.acts = false;
            known.first_called = p.called.len;
            for step in p.steps {
                if step.acts || (step.opcode == wasm::OP_call && step.operand < module.imports.len) { known.acts = true; break; }
                if step.opcode == wasm::OP_call { p.called.push(step.operand - module.imports.len); }
            }
            if known.acts { p.called.resize(known.first_called); }
            known.called = p.called.len - known.first_called;
        }
        if !known.acts && !known.is_pure { waiting.push(index); }
        p.known.push(known);
    }
    loop {
        var kept: i64 = 0;
        for i in 0..waiting.len {
            let index = waiting[i];
            let known = p.known[index];
            var is_pure = true;
            var acts = false;
            for called in p.called[known.first_called..known.first_called + known.called] {
                if !p.known[called].is_pure { is_pure = false; }
                if p.known[called].acts { acts = true; }
            }
            p.known[index].is_pure = is_pure;
            p.known[index].acts = acts;
            if !is_pure && !acts { waiting[kept] = index; kept += 1; }
        }
        if kept == waiting.len { return; }
        waiting.resize(kept);
    }
}

inline fn isLive(p: const Pass&, local: u32) -> bool { return (p.live[(local >> 6) as i64] >> (local & 63) & 1) != 0; }
inline fn setLive(p: Pass&, local: u32) { p.live[(local >> 6) as i64] |= (1 as u64) << (local & 63); }
inline fn setDead(p: Pass&, local: u32) { p.live[(local >> 6) as i64] &= ~((1 as u64) << (local & 63)); }
fn noneLive(p: Pass&) { for &word in p.live { word = 0; } }
fn copyLive(p: Pass&, from: const u64[>..<]&, first: i64) { for i in 0..p.words { p.live[i] = from[first + i]; } }

fn loopSet(p: const Pass&, at: i64) -> i64 {
    var low: i64 = 0;
    var high = p.loops.len;
    while low < high {
        let middle = low + (high - low) / 2;
        if p.loops[middle].at < at { low = middle + 1; } else { high = middle; }
    }
    return p.loops[low].set;
}
// Adds the locals that are read after a jump to this construct.
fn addTarget(p: Pass&, target: i64) {
    if target == no_step { return; }
    if p.steps[target].opcode == wasm::OP_loop {
        let first = loopSet(p, target);
        for i in 0..p.words { p.live[i] |= p.loop_sets[first + i]; }
        return;
    }
    let first = p.steps[target].depth * 2 * p.words;
    for i in 0..p.words { p.live[i] |= p.around[first + i]; }
}

// Whether these steps can go away: they do nothing that is seen later.
fn isUnseen(p: const Pass&, first: i64, last: i64) -> bool {
    if p.acting[last + 1] != p.acting[first] { return false; }
    for step in p.steps[first..last + 1] {
        if (step.opcode == wasm::OP_local_set || step.opcode == wasm::OP_local_tee) && isLive(p, step.operand) { return false; }
        if step.jumps && step.target < first { return false; }
    }
    return true;
}
fn remove(p: Pass&, first: i64, last: i64) { for i in first..last + 1 { p.removed[i] = true; } }

// The call whose results are written or dropped by the steps up to this one, or `no_step`.
fn callBefore(p: const Pass&, at: i64) -> i64 {
    var call = at - 1;
    while call >= 0 && (p.steps[call].opcode == wasm::OP_local_set || p.steps[call].opcode == wasm::OP_drop) { call -= 1; }
    if call < 0 { return no_step; }
    return if p.steps[call].pushes > 1 && at - call <= p.steps[call].pushes { call } else { no_step };
}

inline fn allOf(count: i64) -> u64 { return if count >= 64 { ~(0 as u64) } else { ((1 as u64) << (count as u32)) - 1 }; }

// Only some values that leave the function here are needed.
fn leaveUnneeded(p: Pass&, at: i64, results: i64, needed: u64) {
    let step = p.steps[at];
    if !step.leaves || needed == allOf(results) { return; }
    for i in 0..results {
        let is_needed = (needed >> (i as u32) & 1) != 0;
        let value = p.leaving[step.leaving + i];
        if value.call != no_step {
            if !p.passed_on[value.call] {
                p.passed_on[value.call] = true;
                p.needed[value.call] = allOf(p.steps[value.call].pushes);
            }
            if !is_needed { p.needed[value.call] &= ~((1 as u64) << (value.part as u32)); }
        } else if !is_needed {
            let last = if i + 1 < results { p.leaving[step.leaving + i + 1].first } else { at };
            p.unneeded.push(Unneeded { first: value.first, last: last - 1 });
        }
    }
}

// Whether this step only takes a result of a call before it.
inline fn isTaken(p: const Pass&, at: i64) -> bool {
    return at < p.steps.len && !p.removed[at] && (p.steps[at].opcode == wasm::OP_local_set || p.steps[at].opcode == wasm::OP_drop);
}

// Goes backwards over the body once. Returns whether a loop reads more than was known.
fn mark(module: const wasm::Module&, p: Pass&, results: i64, needed: u64) -> bool {
    let count = p.steps.len;
    p.removed.clear();
    p.removed.resize(count, false);
    p.dropped.clear();
    p.dropped.resize(count, false);
    p.drop_after.clear();
    p.drop_after.resize(count, false);
    p.narrowed.clear();
    p.narrowed.resize(count, false);
    p.passed_on.clear();
    p.passed_on.resize(count, false);
    p.needed.resize(count, 0);
    p.unneeded.clear();
    noneLive(p);
    var grew = false;
    var at = count - 1;
    while at >= 0 {
        // A result that nobody needs ends here.
        if p.unneeded.len != 0 {
            var gone = false;
            for i in 0..p.unneeded.len {
                let value = p.unneeded[i];
                if value.last != at { continue; }
                p.unneeded[i] = p.unneeded[p.unneeded.len - 1];
                p.unneeded.pop();
                if isUnseen(p, value.first, at) {
                    remove(p, value.first, at);
                    at = value.first - 1;
                    gone = true;
                } else { p.drop_after[at] = true; }
                break;
            }
            if gone { continue; }
        }
        let step = p.steps[at];
        let opcode = step.opcode;
        if opcode == wasm::OP_local_get {
            setLive(p, step.operand);
        } else if opcode == wasm::OP_local_set || opcode == wasm::OP_drop {
            if opcode == wasm::OP_local_set && isLive(p, step.operand) {
                setDead(p, step.operand);
            } else {
                if callBefore(p, at) == no_step && isUnseen(p, step.first, at) {
                    remove(p, step.first, at);
                    at = step.first - 1;
                    continue;
                }
                p.dropped[at] = true;
            }
        } else if opcode == wasm::OP_local_tee {
            if isLive(p, step.operand) { setDead(p, step.operand); } else { p.removed[at] = true; }
        } else if opcode == wasm::OP_end {
            if step.begin == no_step {
                noneLive(p);
                leaveUnneeded(p, at, results, needed);
            } else {
                if step.pushes == 0 {
                    // A check alone only goes away when it looks for the array that nobody reads.
                    var can_go = true;
                    if p.steps[step.begin].opcode == wasm::OP_if_ && at == step.begin + 2 && p.steps[at - 1].opcode == wasm::OP_unreachable_ {
                        can_go = false;
                        for i in step.first..step.begin { if p.steps[i].opcode == wasm::OP_local_tee { can_go = true; } }
                    }
                    if can_go && isUnseen(p, step.first, at) {
                        remove(p, step.first, at);
                        at = step.first - 1;
                        continue;
                    }
                }
                let first = step.depth * 2 * p.words;
                for i in 0..p.words { p.around[first + i] = p.live[i]; }
            }
        } else if opcode == wasm::OP_else_ {
            let first = step.depth * 2 * p.words;
            for i in 0..p.words {
                p.around[first + p.words + i] = p.live[i];
                p.live[i] = p.around[first + i];
            }
        } else if opcode == wasm::OP_if_ {
            let first = step.depth * 2 * p.words + (if step.has_else { p.words } else { 0 });
            for i in 0..p.words { p.live[i] |= p.around[first + i]; }
        } else if opcode == wasm::OP_loop {
            let first = loopSet(p, at);
            for i in 0..p.words {
                if (p.live[i] & ~p.loop_sets[first + i]) != 0 {
                    p.loop_sets[first + i] |= p.live[i];
                    grew = true;
                }
            }
        } else if opcode == wasm::OP_br || opcode == wasm::OP_br_if {
            if opcode == wasm::OP_br { noneLive(p); }
            addTarget(p, step.target);
            leaveUnneeded(p, at, results, needed);
        } else if opcode == wasm::OP_br_table {
            noneLive(p);
            // `targets` go on until those of the next table.
            var next = step.operand as i64;
            let end = next + tableLength(p, step);
            while next < end { addTarget(p, p.targets[next]); next += 1; }
        } else if opcode == wasm::OP_return_ {
            noneLive(p);
            leaveUnneeded(p, at, results, needed);
        } else if opcode == wasm::OP_unreachable_ {
            noneLive(p);
        } else if opcode == wasm::OP_call {
            if step.pushes == 0 {
                if isUnseen(p, step.first, at) {
                    remove(p, step.first, at);
                    at = step.first - 1;
                    continue;
                }
            } else if step.pushes <= 64 && (step.pushes > 1 || p.passed_on[at]) {
                // The last results can go to locals while the first ones leave the function.
                let all = allOf(step.pushes);
                var read_ = if p.passed_on[at] { p.needed[at] } else { all };
                var users: i64 = 0;
                while users < step.pushes && isTaken(p, at + 1 + users) {
                    if p.dropped[at + 1 + users] { read_ &= ~((1 as u64) << (((step.pushes as i64) - 1 - users) as u32)); }
                    users += 1;
                }
                if read_ == 0 && isUnseen(p, step.first, at) {
                    remove(p, at + 1, at + users);
                    remove(p, step.first, at);
                    at = step.first - 1;
                    continue;
                }
                if read_ != all {
                    p.narrowed[at] = true;
                    p.needed[at] = read_;
                }
            }
        }
        at -= 1;
    }
    return grew;
}
fn tableLength(p: const Pass&, step: Step) -> i64 {
    var at = step.at + 1;
    let count, _ = wasm::codeU32(p.code[..], at);
    return (count as i64) + 1;
}

// Tools count calls of the runtime by its names, for example to show that a function makes no arrays.
fn isRuntime(module: const wasm::Module&, function: u32) -> bool {
    if function >= module.names.len || !module.names[function].present { return false; }
    let name = wasm::text(module, module.names[function].text);
    let start = "runtime.";
    return name.len > start.len && name[..start.len] == start;
}

// The function that returns at least these results, and which ones it returns.
fn copyFor(module: wasm::Module&, p: Pass&, called: u32, wanted: u64) -> u32, u64 {
    let index = called - module.imports.len;
    if index < 0 { return called, ~(0 as u64); }
    let signature = module.signatures[module.functions[index].signature];
    let count = signature.results.len;
    let all = allOf(count);
    let size = module.functions[index].body.len;
    var needed = wanted;
    if size > exact_limit {
        // The number of the first results with all that are needed, in a few steps.
        var first: i64 = 0;
        while (needed >> (first as u32)) != 0 { first += 1; if first == 64 { break; } }
        needed = allOf(if first <= 3 { first } else if first <= 5 { 5 } else if first <= 8 { 8 } else { count });
        if first > count || needed > all { needed = all; }
    }
    if needed == all { return called, all; }
    var next = p.known[index].first_copy;
    while next != 0 {
        let copy = p.copies[next - 1];
        if copy.needed == needed { return copy.index, needed; }
        next = copy.next;
    }
    if size == 0 || p.copied + size > p.may_copy || isRuntime(module, called) { return called, all; }
    p.copied += size;
    var params: u8[>..<] = [];
    params.append(wasm::types(module, signature.params));
    var kept: u8[>..<] = [];
    for i in 0..count {
        if (needed >> (i as u32) & 1) != 0 { kept.push(module.types[signature.results.start + i]); }
    }
    let made = wasm::addFunction(module, wasm::signature(module, params[..], kept[..]));
    module.functions[module.functions.len - 1].separate = module.functions[index].separate;
    if called < module.names.len && module.names[called].present {
        var name: u8[>..<] = [];
        name.append("part.");
        name.append(wasm::text(module, module.names[called].text));
        wasm::setName(module, made, name[..]);
    }
    p.copies.push(Copy { function: index, needed: needed, index: made, next: p.known[index].first_copy });
    p.known[index].first_copy = p.copies.len as! u32;
    return made, needed;
}

// Finds what the narrowed calls call. Results that nobody needs can be under others that leave the function. New locals take
// them all then.
fn chooseCallees(module: wasm::Module&, p: Pass&) {
    let before = p.kinds.len;
    p.callees.clear();
    p.callees.resize(p.steps.len, Callee {});
    for i in 0..p.steps.len {
        if p.removed[i] || !p.narrowed[i] { continue; }
        let step = p.steps[i];
        let index, given = copyFor(module, p, step.operand, p.needed[i]);
        var callee = Callee { index: index, given: given, .. };
        if p.passed_on[i] && given != p.needed[i] {
            callee.first = p.kinds.len;
            let results = calledSignature(module, step.operand).results;
            for part in 0..(step.pushes as i64) {
                if (given >> (part as u32) & 1) != 0 { p.kinds.push(module.types[results.start + part]); }
            }
        }
        p.callees[i] = callee;
    }
    p.added = p.kinds.len - before;
}

// Writes the types of the locals that are still in use, and finds their new numbers.
fn placeLocals(p: Pass&) {
    p.places.clear();
    p.places.resize(p.kinds.len, 0);
    for i in 0..p.steps.len {
        let step = p.steps[i];
        if p.removed[i] || p.dropped[i] { continue; }
        if step.opcode == wasm::OP_local_get || step.opcode == wasm::OP_local_set || step.opcode == wasm::OP_local_tee { p.places[step.operand] = 1; }
    }
    for i in p.kinds.len - p.added..p.kinds.len { p.places[i] = 1; }
    var kept: u8[>..<] = [];
    for i in 0..p.kinds.len {
        if i >= p.params {
            if p.places[i] == 0 { continue; }
            kept.push(p.kinds[i]);
        }
        p.places[i] = (if i < p.params { i } else { p.params + kept.len - 1 }) as! u32;
    }
    var groups: u64 = 0;
    for kind, i in kept { if i == 0 || kind != kept[i - 1] { groups += 1; } }
    wasm::uleb(p.out, groups);
    var run: i64 = 0;
    for kind, i in kept {
        run += 1;
        if i + 1 == kept.len || kind != kept[i + 1] {
            wasm::uleb(p.out, run as! u64);
            wasm::byte(p.out, kind);
            run = 0;
        }
    }
}

// Takes all results of a call into the new locals, and puts back the ones in `kept`.
fn writeSelected(p: Pass&, callee: Callee, kept: u64) {
    var count: i64 = 0;
    for part in 0..64 { if (callee.given >> (part as u32) & 1) != 0 { count += 1; } }
    for i in 0..count { wasm::localOp(p.out, wasm::OP_local_set, p.places[callee.first + count - 1 - i]); }
    var place = callee.first;
    for part in 0..64 {
        if (callee.given >> (part as u32) & 1) == 0 { continue; }
        if (kept >> (part as u32) & 1) != 0 { wasm::localOp(p.out, wasm::OP_local_get, p.places[place]); }
        place += 1;
    }
}

// Writes a body without what nobody reads to `p.out`. Returns false if it stays as it is.
fn narrow(module: wasm::Module&, p: Pass&, index: i64, needed: u64) -> bool {
    if !read(module, p, index) { return false; }
    let results = module.signatures[module.functions[index].signature].results.len;
    p.words = (p.kinds.len + 63) / 64;
    p.live.resize(p.words, 0);
    p.acting.clear();
    p.acting.push(0);
    p.loops.clear();
    var deepest: i64 = 0;
    for i in 0..p.steps.len {
        let step = p.steps[i];
        var acts = step.acts;
        if step.opcode == wasm::OP_call { acts = module.functions[index].prepares || step.operand < module.imports.len || !p.known[step.operand - module.imports.len].is_pure; }
        p.acting.push(p.acting[i] + (if acts { 1 } else { 0 }));
        if step.opcode == wasm::OP_loop { p.loops.push(Loop { at: i, set: p.loops.len * p.words }); }
        if step.depth > deepest { deepest = step.depth; }
    }
    p.around.resize((deepest + 1) * 2 * p.words, 0);
    p.loop_sets.clear();
    p.loop_sets.resize(p.loops.len * p.words, 0);
    var rounds: i64 = 0;
    while mark(module, p, results, needed) {
        rounds += 1;
        if rounds == round_limit { return false; }
    }
    p.out.clear();
    chooseCallees(module, p);
    placeLocals(p);
    var changed = needed != allOf(results);
    for i in 0..p.steps.len {
        if p.removed[i] { changed = true; continue; }
        let step = p.steps[i];
        if p.narrowed[i] {
            let callee = p.callees[i];
            wasm::byte(p.out, wasm::OP_call);
            wasm::uleb(p.out, callee.index);
            if callee.index != step.operand { changed = true; }
            var kept = callee.given;
            if callee.first != no_step {
                kept = p.needed[i];
                writeSelected(p, callee, kept);
                changed = true;
            }
            var part = step.pushes as i64;
            var user = i;
            while part > 0 {
                part -= 1;
                user += 1;
                if !isTaken(p, user) { break; }
                if (kept >> (part as u32) & 1) == 0 { p.removed[user] = true; }
            }
        } else if p.dropped[i] {
            wasm::byte(p.out, wasm::OP_drop);
        } else if step.opcode == wasm::OP_local_get || step.opcode == wasm::OP_local_set || step.opcode == wasm::OP_local_tee {
            wasm::localOp(p.out, step.opcode, p.places[step.operand]);
        } else {
            p.out.append(p.code[step.at..step.end]);
        }
        if p.drop_after[i] { wasm::byte(p.out, wasm::OP_drop); changed = true; }
    }
    return changed;
}

// The body of a copy that calls the function and gives on what is needed.
fn callWhole(module: const wasm::Module&, p: Pass&, index: i64, needed: u64) {
    let signature = module.signatures[module.functions[index].signature];
    p.out.clear();
    wasm::uleb(p.out, signature.results.len as! u64);
    for kind in wasm::types(module, signature.results) {
        wasm::byte(p.out, 1);
        wasm::byte(p.out, kind);
    }
    for i in 0..signature.params.len { wasm::localOp(p.out, wasm::OP_local_get, i as! u32); }
    wasm::byte(p.out, wasm::OP_call);
    wasm::uleb(p.out, (module.imports.len + index) as! u64);
    var part = signature.results.len;
    while part > 0 {
        part -= 1;
        wasm::localOp(p.out, wasm::OP_local_set, (signature.params.len + part) as! u32);
    }
    for i in 0..signature.results.len {
        if (needed >> (i as u32) & 1) != 0 { wasm::localOp(p.out, wasm::OP_local_get, (signature.params.len + i) as! u32); }
    }
    wasm::byte(p.out, wasm::OP_end);
}

// Changes all bodies of a finished module.
fn run(module: wasm::Module&) {
    let count = module.functions.len;
    var bodies: wasm::Range[>..<] = [];
    wasm::inlineAll(module, bodies);
    for body, index in bodies { module.functions[index].body = body; }
    var p = Pass {};
    findPure(module, p);
    for function in module.functions { p.may_copy += function.body.len; }
    p.may_copy = p.may_copy / copied_part + copied_bytes;
    // A copy starts from the whole body, so that all of these stay until the end.
    for index in 0..count {
        let function = module.functions[index];
        let all = allOf(module.signatures[function.signature].results.len);
        if function.body.len != 0 && narrow(module, p, index, all) { bodies[index] = wasm::own(module, p.out[..]); }
    }
    var next: i64 = 0;
    while next < p.copies.len {
        let copy = p.copies[next];
        next += 1;
        if !narrow(module, p, copy.function, copy.needed) { callWhole(module, p, copy.function, copy.needed); }
        wasm::setBody(module, copy.index, p.out[..]);
    }
    for body, index in bodies { module.functions[index].body = body; }
}
