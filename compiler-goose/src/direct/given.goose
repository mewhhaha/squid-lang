// Finds the results that are always the same as something the function was
// given. A function that changes state takes it and returns it, but the arrays in
// it are often still the ones that came in. Callers then read what they passed on
// instead of the result, and `unused` leaves the result out.
namespace squid_direct_given;
namespace unused = squid_direct_unused;
namespace wasm = squid_direct_writer;
import direct.unused;
import direct.writer;
import std;

// What a value is: 0 for anything, the number of a parameter plus one, or `not_yet` where nothing led so far.
let anything: u32 = 0;
let not_yet: u32 = 0xffffffff;
// What a function compares to find out which arrays of its results it made itself: the number of the next array, a
// parameter less that, the end of the numbers, and what is left until there.
let next_array: u32 = 0xfffffffe;
let older: u32 = 0xfffffffd;
let array_end: u32 = 0xfffffffc;
let arrays_left: u32 = 0xfffffffb;
// A body where loops need more rounds than this returns nothing that is known.
let round_limit: i64 = 256;

struct Construct {
    at: i64,
    height: i64,
    is_loop: bool,
    // Whether something came to it, and to where it goes on.
    was_reached: bool,
    is_reached: bool = false,
    // Whether `around` holds merged exit locals for this construct.
    has_around: bool = false,
    // For an `if`: whether `else` has started, whether `then` reached `else`, and undo-log marks.
    in_else: bool = false,
    then_reached: bool = false,
    log_mark: i64 = 0,
    then_start: i64 = 0,
    then_end: i64 = 0,
    // Whether a jump back to the loop brought something else.
    has_changed: bool = false,
    // Where its results are in `values`.
    first_value: i64 = 0
}
struct LocalWrite { local: u32, before: u32 }
// A value that was read from a local by a step.
struct Read { local: i64, at: i64 }
struct Call { called: i64, caller: i64 }
// A call of a closure. Its arguments are in `before` from `first` on.
struct Stage { signature: u32, first: i64 }
// What was stored at a place that a local leads to.
struct Cell { base: u32, offset: u32, value: u32 }

root struct Finder {
    // For each function, and then for each signature that closures are called with: where its results are in `same`.
    results: i64[>..<] = [],
    same: u32[>..<] = [],
    // For each of `same` that is a block: what its words are.
    contents: u32[>..<] = [],
    // Now, where each construct around goes on, and for an `if` what was before it.
    locals: u32[>..<] = [],
    around: u32[>..<] = [],
    log: LocalWrite[>..<] = [],
    saved_then: LocalWrite[>..<] = [],
    merge_buf: LocalWrite[>..<] = [],
    else_buf: LocalWrite[>..<] = [],
    seen_local: u32[>..<] = [],
    merge_gen: u32 = 0,
    block_locals: u32[>..<] = [],
    constructs: Construct[>..<] = [],
    stack: u32[>..<] = [],
    values: u32[>..<] = [],
    cells: Cell[>..<] = [],
    // The block that values in this body are.
    has_block: bool = false,
    words: u32[block_words] = [0; block_words],
    // The arguments of a call, and after them the words of the block if that is the first one.
    arguments: u32[>..<] = [],
    // The calls that led to `next_function`, each of what the one before returned, and their arguments.
    stages: Stage[>..<] = [],
    before: u32[>..<] = [],
    // Whether nothing could change memory so far.
    is_first: bool = false,
    is_closure: bool[>..<] = [],
    is_reached: bool = false,
    // Whether the loops of the body needed few enough rounds.
    is_settled: bool = false,
    // What each step reads from a local or writes to one.
    moved: u32[>..<] = [],
    // The calls in each function from `first_call` on, and the functions so that most come after those that they call.
    first_call: i64[>..<] = [],
    order: i64[>..<] = [],
    // The callers of each function: `callers` from `first_caller` on.
    calls: Call[>..<] = [],
    first_caller: i64[>..<] = [],
    callers: i64[>..<] = [],
    is_waiting: bool[>..<] = [],
    // For the change of a body: which parameters never change, what was read from which local, and the last step that wrote each local.
    is_kept: bool[>..<] = [],
    reads: Read[>..<] = [],
    written: i64[>..<] = [],
    is_dropped: bool[>..<] = [],
    // For each `if`: that its condition never holds.
    is_skipped: bool[>..<] = [],
    out: u8[>..<] = []
}

// A block of memory. As a result: one that has just been filled, whose words are in `contents`. In a body: the one in
// `words`, until something else can change it.
let filled: u32 = 0xfffffff9;
let block_words: i64 = 16;
// A word of the block that the first parameter leads to, as it was at the start. Closures have there what they keep.
let captured: u32 = 0x20000000;

// The function that a closure returned together with that block, for the next argument.
let next_function: u32 = 0xfffffff8;
// A number, which can be that of a closure.
let number: u32 = 0x40000000;
let number_end: u32 = 0x50000000;
// A condition that does not hold.
let never: u32 = number;

inline fn isParameter(value: u32) -> bool { return value != anything && value < captured; }
inline fn isCaptured(value: u32) -> bool { return value >= captured && value < captured + block_words as! u32; }
inline fn isNumber(value: u32) -> bool { return value >= number && value < number_end; }
// Blocks do not go through joins or out of a closure that is not known.
inline fn joined(value: u32) -> u32 { return if value == filled || value == next_function { anything } else { value }; }

inline fn meet(left: u32, right: u32) -> u32 {
    if left == right || right == not_yet { return left; }
    return if left == not_yet { right } else { anything };
}

inline fn setLocal(f: Finder&, local: u32, val: u32) {
    let before = f.locals[local];
    if before == val { return; }
    if f.constructs.len != 0 { f.log.push(LocalWrite { local, before }); }
    f.locals[local] = val;
    if val == filled || val == next_function { f.block_locals.push(local); }
}

fn undoLog(f: Finder&, mark: i64) {
    while f.log.len > mark {
        let w = f.log[f.log.len - 1];
        f.locals[w.local] = w.before;
        f.log.pop();
    }
}

// Joins the locals into those at the place in `around`. Returns whether they change.
fn join(f: Finder&, first: i64) -> bool {
    var has_changed = false;
    for i in 0..f.locals.len {
        let both = meet(f.around[first + i], joined(f.locals[i]));
        if both != f.around[first + i] { f.around[first + i] = both; has_changed = true; }
    }
    return has_changed;
}
fn keep(f: Finder&, first: i64) { for i in 0..f.locals.len { f.around[first + i] = f.locals[i]; } }
fn keepJoined(f: Finder&, first: i64) { for i in 0..f.locals.len { f.around[first + i] = joined(f.locals[i]); } }
fn restore(f: Finder&, first: i64) {
    if f.constructs.len == 0 {
        for i in 0..f.locals.len { f.locals[i] = f.around[first + i]; }
        return;
    }
    for i in 0..f.locals.len {
        let val = f.around[first + i];
        if f.locals[i] != val {
            f.log.push(LocalWrite { i as! u32, f.locals[i] });
            f.locals[i] = val;
        }
    }
}
fn setAllNotYet(f: Finder&) {
    if f.constructs.len == 0 {
        for i in 0..f.locals.len { f.locals[i] = not_yet; }
        return;
    }
    for i in 0..f.locals.len {
        if f.locals[i] != not_yet {
            f.log.push(LocalWrite { i as! u32, f.locals[i] });
            f.locals[i] = not_yet;
        }
    }
}

// Materializes `around` lazily when a `br`/`br_if`/`br_table` targets a `block` or `if`.
fn materializeAround(p: const unused::Pass&, f: Finder&, level: i64) {
    let width = f.locals.len;
    let first = level * 2 * width;
    if f.around.len < first + 2 * width { f.around.resize(first + 2 * width, anything); }
    let construct = f.constructs[level];
    if p.steps[construct.at].opcode == wasm::OP_if_ {
        if !construct.in_else {
            // Reconstruct pre-if state into `first + width` by unwinding `log[log_mark..]`.
            for i in 0..width { f.around[first + width + i] = f.locals[i]; }
            var k = f.log.len;
            while k > construct.log_mark {
                k -= 1;
                let w = f.log[k];
                f.around[first + width + (w.local as i64)] = w.before;
            }
            keepJoined(f, first);
        } else if construct.then_reached {
            // Reconstruct pre-if state into `first`, replay `then`, then join current `else`.
            for i in 0..width { f.around[first + i] = f.locals[i]; }
            var k = f.log.len;
            while k > construct.log_mark {
                k -= 1;
                let w = f.log[k];
                f.around[first + (w.local as i64)] = w.before;
            }
            for s in construct.then_start..construct.then_end {
                let e = f.saved_then[s];
                f.around[first + (e.local as i64)] = e.before;
            }
            let _ = join(f, first);
        } else {
            keepJoined(f, first);
        }
    } else {
        keepJoined(f, first);
    }
    f.constructs[level].has_around = true;
}

fn jump(p: const unused::Pass&, f: Finder&, target: i64) {
    if target == unused::no_step || !f.is_reached { return; }
    let level = p.steps[target].depth - 1;
    let first = level * 2 * f.locals.len;
    if f.constructs[level].is_loop {
        if join(f, first) { f.constructs[level].has_changed = true; }
        return;
    }
    if !f.constructs[level].has_around {
        materializeAround(p, f, level);
    } else {
        let _ = join(f, first);
    }
    f.constructs[level].is_reached = true;
    let fv = f.constructs[level].first_value;
    let count = p.steps[p.ends[target]].pushes as i64;
    for i in 0..count { f.values[fv + i] = meet(f.values[fv + i], joined(f.stack[f.stack.len - count + i])); }
}

// Joins a result and, for a block, its words into what is known. Returns whether that is news.
fn leaveOne(f: Finder&, place: i64, value: u32, words: const u32[block_words]&) -> bool {
    let before = f.same[place];
    let both = meet(before, value);
    var is_new = both != before;
    f.same[place] = both;
    if both == filled && value == filled {
        for i in 0..block_words {
            let word = if isParameter(words[i]) || isCaptured(words[i]) || words[i] == not_yet { words[i] } else { anything };
            let content = if before == not_yet { word } else { meet(f.contents[place * block_words + i], word) };
            if content != f.contents[place * block_words + i] { f.contents[place * block_words + i] = content; is_new = true; }
        }
    }
    return is_new;
}

// Notes what leaves the function. Returns whether that is news.
fn leave(f: Finder&, index: i64) -> bool {
    if !f.is_reached { return false; }
    var is_new = false;
    let first = f.results[index];
    let count = f.results[index + 1] - first;
    for i in 0..count {
        let value = f.stack[f.stack.len - count + i];
        let is_known = isParameter(value) || isCaptured(value) || isNumber(value) || value == filled || value == not_yet;
        if leaveOne(f, first + i, if is_known { value } else { anything }, f.words) { is_new = true; }
    }
    return is_new;
}
fn forget(f: Finder&, index: i64) { for i in f.results[index]..f.results[index + 1] { f.same[i] = anything; } }

// Passes on what is known about the results of a function to those that call it as a closure.
fn leaveClosure(module: const wasm::Module&, f: Finder&, index: i64) {
    let first = f.results[index];
    let shared = f.results[module.functions.len + module.functions[index].signature];
    for i in 0..f.results[index + 1] - first {
        let both = meet(f.same[shared + i], joined(f.same[first + i]));
        if both != f.same[shared + i] { f.same[shared + i] = both; }
    }
}

fn clearBlock(f: Finder&) {
    if !f.has_block { return; }
    f.has_block = false;
    for loc in f.block_locals {
        let cur = f.locals[loc];
        if cur == filled || cur == next_function { setLocal(f, loc, anything); }
    }
    f.block_locals.clear();
    for i in 0..f.stack.len { f.stack[i] = joined(f.stack[i]); }
}
// Something may change any memory.
fn clearMemory(f: Finder&) { f.cells.clear(); clearBlock(f); }
fn storeWord(f: Finder&, base: u32, offset: i64, size: i64, value: u32) {
    if f.locals[base] != filled { clearBlock(f); return; }
    for i in 0..block_words {
        if i * 4 < offset + size && offset < i * 4 + 4 { f.words[i] = if i * 4 == offset && size == 4 { value } else { anything }; }
    }
}
fn forgetCells(f: Finder&, base: u32) {
    var kept: i64 = 0;
    for i in 0..f.cells.len {
        if f.cells[i].base == base { continue; }
        f.cells[kept] = f.cells[i];
        kept += 1;
    }
    f.cells.resize(kept);
}
// Notes a value of 32 bits that goes to the memory, if a local leads there.
fn store(p: const unused::Pass&, f: Finder&, at: i64) {
    let step = p.steps[at];
    if p.steps[step.first].opcode != wasm::OP_local_get || p.steps[at - 1].first != step.first + 1 { clearMemory(f); return; }
    let base = p.steps[step.first].operand;
    if unused::isOtherMemory(p, step) { return; }
    let offset = unused::offsetOf(p, step) as i64;
    // Bytes and halves count as whole words.
    let size: i64 = if step.opcode == wasm::OP_i64_store || step.opcode == wasm::OP_f64_store { 8 } else { 4 };
    storeWord(f, base, offset, size, if step.opcode == wasm::OP_i32_store { f.stack[f.stack.len - 1] } else { anything });
    var kept: i64 = 0;
    for i in 0..f.cells.len {
        let cell = f.cells[i];
        // Another address may be the same place.
        if cell.base != base { f.cells.clear(); kept = 0; break; }
        if cell.offset as i64 < offset + size && offset < cell.offset as i64 + 4 { continue; }
        f.cells[kept] = cell;
        kept += 1;
    }
    f.cells.resize(kept);
    if step.opcode == wasm::OP_i32_store { f.cells.push(Cell { base: base, offset: offset as! u32, value: f.stack[f.stack.len - 1] }); }
}
fn load(p: const unused::Pass&, f: Finder&, at: i64) -> u32 {
    let before = p.steps[at - 1];
    if before.opcode != wasm::OP_local_get || unused::isOtherMemory(p, p.steps[at]) { return anything; }
    let offset = unused::offsetOf(p, p.steps[at]);
    for cell in f.cells { if cell.base == before.operand && cell.offset == offset { return cell.value; } }
    if f.is_first && f.locals[before.operand] == 1 && offset % 4 == 0 && offset as i64 < block_words * 4 { return captured + offset / 4; }
    return anything;
}
// A trace moves arrays that a loop opened. What the function was given is older, so that it stays as it is.
fn trace(f: Finder&) {
    for i in 0..f.cells.len {
        let value = f.cells[i].value;
        if value != not_yet && !isParameter(value) && !isCaptured(value) { f.cells[i].value = anything; }
    }
}

// Follows the values through a body that was read. Returns whether more is known about its results.
fn follow(module: const wasm::Module&, p: const unused::Pass&, f: Finder&, index: i64, record_change: bool = true) -> bool {
    let width = p.kinds.len;
    f.locals.clear();
    f.locals.resize(width, anything);
    for i in 0..p.params { f.locals[i] = (i + 1) as! u32; }
    if f.seen_local.len < width { f.seen_local.resize(width, 0); }
    f.log.clear();
    f.saved_then.clear();
    f.block_locals.clear();
    f.constructs.clear();
    f.stack.clear();
    f.values.clear();
    f.cells.clear();
    f.is_reached = true;
    f.is_settled = true;
    if record_change {
        f.moved.clear();
        f.moved.resize(p.steps.len, not_yet);
        f.is_skipped.clear();
        f.is_skipped.resize(p.steps.len, false);
    }
    f.has_block = false;
    f.is_first = true;
    var is_new = false;
    var rounds: i64 = 0;
    var at: i64 = 0;
    while at < p.steps.len {
        let step = p.steps[at];
        let opcode = step.opcode;
        if opcode == wasm::OP_end && step.begin != unused::no_step && p.steps[step.begin].opcode == wasm::OP_block && f.is_reached &&
            !f.constructs[f.constructs.len - 1].is_reached {
            // Nothing jumps here, so that all stays as it is.
            f.values.resize(f.constructs[f.constructs.len - 1].first_value);
            f.constructs.pop();
            at += 1;
            continue;
        }
        if opcode == wasm::OP_loop || opcode == wasm::OP_if_ || opcode == wasm::OP_else_ || (opcode == wasm::OP_end && step.begin != unused::no_step) { clearMemory(f); }
        // A global is not in the memory.
        let acts = opcode == wasm::OP_call || opcode == wasm::OP_call_indirect || (step.acts && opcode != wasm::OP_global_set);
        if opcode == wasm::OP_loop || acts { f.is_first = false; }
        if opcode == wasm::OP_else_ || (opcode == wasm::OP_end && step.begin != unused::no_step) {
            let level = f.constructs.len - 1;
            let construct = f.constructs[level];
            let first = level * 2 * width;
            if construct.is_loop {
                if construct.has_changed {
                    rounds += 1;
                    if rounds == round_limit { f.is_settled = false; forget(f, index); return true; }
                    f.constructs[level].has_changed = false;
                    f.stack.resize(construct.height);
                    restore(f, first);
                    f.is_reached = construct.was_reached;
                    at = construct.at + 1;
                    continue;
                }
            } else if !construct.has_around && p.steps[construct.at].opcode == wasm::OP_if_ {
                let count = p.steps[p.ends[construct.at]].pushes as i64;
                if f.is_reached && count != 0 {
                    let fv = construct.first_value;
                    for i in 0..count { f.values[fv + i] = meet(f.values[fv + i], joined(f.stack[f.stack.len - count + i])); }
                }
                if opcode == wasm::OP_else_ {
                    f.constructs[level].in_else = true;
                    f.constructs[level].then_reached = f.is_reached;
                    let tstart = f.saved_then.len;
                    if f.is_reached {
                        for k in construct.log_mark..f.log.len {
                            let loc = f.log[k].local;
                            f.saved_then.push(LocalWrite { loc, f.locals[loc] });
                        }
                    }
                    f.constructs[level].then_start = tstart;
                    f.constructs[level].then_end = f.saved_then.len;
                    undoLog(f, construct.log_mark);
                    f.stack.resize(construct.height);
                    f.is_reached = construct.was_reached;
                    at += 1;
                    continue;
                }
                if !p.steps[construct.at].has_else {
                    if !f.is_reached {
                        undoLog(f, construct.log_mark);
                        f.is_reached = construct.was_reached;
                        if !f.is_reached { setAllNotYet(f); }
                    } else {
                        // Both `then` and skipping `if` reach here; merge only locals written in `then`.
                        let tstart = f.saved_then.len;
                        for k in construct.log_mark..f.log.len {
                            let loc = f.log[k].local;
                            f.saved_then.push(LocalWrite { loc, f.locals[loc] });
                        }
                        let tend = f.saved_then.len;
                        undoLog(f, construct.log_mark);
                        f.constructs.pop();
                        for s in tstart..tend {
                            let e = f.saved_then[s];
                            let merged = meet(f.locals[e.local], e.before);
                            setLocal(f, e.local, merged);
                        }
                        f.saved_then.resize(tstart);
                        f.is_reached = true;
                        f.stack.resize(construct.height);
                        for i in 0..(step.pushes as i64) { f.stack.push(f.values[construct.first_value + i]); }
                        f.values.resize(construct.first_value);
                        at += 1;
                        continue;
                    }
                } else {
                    let then_ok = construct.then_reached;
                    let else_ok = f.is_reached;
                    if !then_ok && !else_ok {
                        undoLog(f, construct.log_mark);
                        f.constructs.pop();
                        setAllNotYet(f);
                        f.is_reached = false;
                    } else if !then_ok && else_ok {
                        f.constructs.pop();
                        f.is_reached = true;
                    } else if then_ok && !else_ok {
                        undoLog(f, construct.log_mark);
                        f.constructs.pop();
                        for s in construct.then_start..construct.then_end {
                            let e = f.saved_then[s];
                            setLocal(f, e.local, e.before);
                        }
                        f.is_reached = true;
                    } else {
                        f.merge_gen += 1;
                        if f.merge_gen == 0 {
                            for &s in f.seen_local { s = 0; }
                            f.merge_gen = 1;
                        }
                        let gen = f.merge_gen;
                        f.merge_buf.clear();
                        f.else_buf.clear();
                        for s in construct.then_start..construct.then_end {
                            let e = f.saved_then[s];
                            if f.seen_local[e.local] != gen {
                                f.seen_local[e.local] = gen;
                                f.merge_buf.push(LocalWrite { e.local, meet(f.locals[e.local], e.before) });
                            }
                        }
                        for k in construct.log_mark..f.log.len {
                            let loc = f.log[k].local;
                            if f.seen_local[loc] != gen {
                                f.seen_local[loc] = gen;
                                f.else_buf.push(LocalWrite { loc, f.locals[loc] });
                            }
                        }
                        undoLog(f, construct.log_mark);
                        f.constructs.pop();
                        for e in f.else_buf { setLocal(f, e.local, meet(f.locals[e.local], e.before)); }
                        for e in f.merge_buf { setLocal(f, e.local, e.before); }
                        f.is_reached = true;
                    }
                    f.saved_then.resize(construct.then_start);
                    f.stack.resize(construct.height);
                    for i in 0..(step.pushes as i64) { f.stack.push(f.values[construct.first_value + i]); }
                    f.values.resize(construct.first_value);
                    at += 1;
                    continue;
                }
            } else if !construct.has_around {
                // `OP_block` with no `br` targeting it and `!f.is_reached` (the `f.is_reached` case returned above).
                f.constructs.pop();
                setAllNotYet(f);
                f.is_reached = false;
                f.stack.resize(construct.height);
                for i in 0..(step.pushes as i64) { f.stack.push(f.values[construct.first_value + i]); }
                f.values.resize(construct.first_value);
                at += 1;
                continue;
            } else {
                jump(p, f, construct.at);
                f.stack.resize(construct.height);
                if opcode == wasm::OP_else_ {
                    restore(f, first + width);
                    f.is_reached = construct.was_reached;
                    at += 1;
                    continue;
                }
                if p.steps[construct.at].opcode == wasm::OP_if_ && !p.steps[construct.at].has_else {
                    restore(f, first + width);
                    f.is_reached = construct.was_reached;
                    jump(p, f, construct.at);
                }
                let final_reached = f.constructs[level].is_reached;
                f.constructs.pop();
                restore(f, first);
                f.is_reached = final_reached;
                if p.steps[construct.at].opcode == wasm::OP_if_ && p.steps[construct.at].has_else && construct.in_else {
                    f.saved_then.resize(construct.then_start);
                }
                f.stack.resize(construct.height);
                for i in 0..(step.pushes as i64) { f.stack.push(f.values[construct.first_value + i]); }
                f.values.resize(construct.first_value);
                at += 1;
                continue;
            }
            f.constructs.pop();
            f.stack.resize(construct.height);
            for i in 0..(step.pushes as i64) { f.stack.push(if construct.is_loop { anything } else { f.values[construct.first_value + i] }); }
            f.values.resize(construct.first_value);
            at += 1;
            continue;
        }
        if opcode == wasm::OP_end || opcode == wasm::OP_return_ || (opcode == wasm::OP_br && step.target == unused::no_step) {
            if leave(f, index) { is_new = true; }
            f.is_reached = false;
        } else if opcode == wasm::OP_block || opcode == wasm::OP_loop || opcode == wasm::OP_if_ {
            let condition = if step.pops == 0 { anything } else { f.stack[f.stack.len - 1] };
            f.stack.resize(f.stack.len - step.pops);
            let first = f.constructs.len * 2 * width;
            f.constructs.push(Construct { at: at, height: f.stack.len, is_loop: opcode == wasm::OP_loop, was_reached: f.is_reached, log_mark: f.log.len, first_value: f.values.len, .. });
            for _ in 0..(p.steps[p.ends[at]].pushes as i64) { f.values.push(not_yet); }
            if opcode == wasm::OP_loop {
                if f.around.len < first + width { f.around.resize(first + width, anything); }
                keep(f, first);
            }
            if opcode == wasm::OP_if_ {
                if record_change { f.is_skipped[at] = condition == never; }
                if condition == never || condition == not_yet { f.is_reached = false; }
            }
        } else if opcode == wasm::OP_br || opcode == wasm::OP_br_if {
            f.stack.resize(f.stack.len - step.pops);
            jump(p, f, step.target);
            if opcode == wasm::OP_br { f.is_reached = false; }
        } else if opcode == wasm::OP_br_table {
            f.stack.resize(f.stack.len - step.pops);
            let first = step.operand as i64;
            for i in first..first + unused::tableLength(p, step) { jump(p, f, p.targets[i]); }
            f.is_reached = false;
        } else if opcode == wasm::OP_unreachable_ {
            f.is_reached = false;
        } else if opcode == wasm::OP_local_get {
            let val = f.locals[step.operand];
            if record_change { f.moved[at] = val; }
            f.stack.push(val);
        } else if opcode == wasm::OP_local_set {
            let val = f.stack[f.stack.len - 1];
            if record_change { f.moved[at] = val; }
            setLocal(f, step.operand, val);
            f.stack.pop();
            forgetCells(f, step.operand);
        } else if opcode == wasm::OP_local_tee {
            forgetCells(f, step.operand);
            let val = f.stack[f.stack.len - 1];
            if record_change { f.moved[at] = val; }
            setLocal(f, step.operand, val);
        } else if opcode == wasm::OP_i32_load {
            f.stack[f.stack.len - 1] = load(p, f, at);
        } else {
            let given = f.stack.len - step.pops;
            let called = calledBy(module, step);
            f.arguments.clear();
            // Whether this closure is what another one returned just now.
            var is_next = false;
            if called >= 0 {
                let is_block = f.has_block && step.pops > 0 && f.stack[given] == filled;
                is_next = is_block && opcode == wasm::OP_call_indirect && f.stack[f.stack.len - 1] == next_function;
                for i in given..f.stack.len { f.arguments.push(joined(f.stack[i])); }
                for i in 0..block_words { f.arguments.push(if is_block { f.words[i] } else { anything }); }
            }
            if opcode >= wasm::OP_i32_store && opcode <= wasm::OP_i64_store32 { store(p, f, at); }
            else if opcode == wasm::OP_call && called >= 0 && module.functions[called].traces { clearBlock(f); trace(f); }
            else if acts { clearMemory(f); }
            if called < 0 {
                let value = compared(p, f, at, given);
                f.stack.resize(given);
                for _ in 0..(step.pushes as i64) { f.stack.push(value); }
            } else {
                let first = f.results[called];
                f.stack.resize(given);
                if opcode == wasm::OP_call_indirect && step.pops != 0 && (is_next || step.pushes == 2) {
                    if !is_next { f.stages.clear(); f.before.clear(); }
                    f.stages.push(Stage { signature: step.operand, first: f.before.len });
                    for argument in f.arguments[0..step.pops as i64] { f.before.push(argument); }
                    if step.pushes == 2 {
                        f.has_block = true;
                        for word in 0..block_words { f.words[word] = anything; }
                        f.stack.push(next_function);
                        f.stack.push(filled);
                    } else {
                        for _ in 0..(step.pushes as i64) { f.stack.push(not_yet); }
                        findNext(module, f, given);
                    }
                    at += 1;
                    continue;
                }
                for i in 0..(step.pushes as i64) {
                    // Code that nothing leads to has no arguments.
                    let same = if step.pops == 0 && f.same[first + i] != filled { anything } else { f.same[first + i] };
                    f.stack.push(if isParameter(same) { f.arguments[same - 1] }
                        else if isCaptured(same) { f.arguments[step.pops + (same - captured) as i64] }
                        else if same == not_yet || isNumber(same) { same } else { anything });
                    if f.has_block || (same != filled && (same != anything || step.pushes != 1)) { continue; }
                    // A block that the function filled, or a new one that will be filled here.
                    f.has_block = true;
                    f.stack[f.stack.len - 1] = filled;
                    for word in 0..block_words {
                        let content = if same == filled { f.contents[(first + i) * block_words + word] } else { anything };
                        f.words[word] = if isParameter(content) { f.arguments[content - 1] }
                            else if isCaptured(content) { f.arguments[step.pops + (content - captured) as i64] } else { content };
                    }
                }
            }
        }
        at += 1;
    }
    return is_new;
}

// What an instruction makes in the check for arrays that the function made. An array that a parameter or a closure
// has was there before the function began, and numbers after `next_array` are free while it runs.
fn compared(p: const unused::Pass&, f: const Finder&, at: i64, given: i64) -> u32 {
    let step = p.steps[at];
    if step.pushes != 1 { return anything; }
    if step.opcode == wasm::OP_global_get || step.opcode == wasm::OP_i32_const {
        if step.opcode == wasm::OP_global_get {
            return if step.operand == p.next_array { next_array } else { anything };
        }
        let bits = unused::constantOf(p, at);
        return if bits == unused::array_limit { array_end } else if bits < number_end - number { number + bits } else { anything };
    }
    if step.pops != 2 || (step.opcode != wasm::OP_i32_sub && step.opcode != wasm::OP_i32_lt_u && step.opcode != wasm::OP_i32_or) { return anything; }
    let left = f.stack[given];
    let right = f.stack[given + 1];
    if step.opcode == wasm::OP_i32_sub && right == next_array {
        return if isParameter(left) || isCaptured(left) { older } else if left == array_end { arrays_left } else if left == not_yet { not_yet } else { anything };
    }
    if step.opcode == wasm::OP_i32_lt_u && right == arrays_left {
        return if left == older { never } else if left == not_yet { not_yet } else { anything };
    }
    if step.opcode == wasm::OP_i32_or && (left == never || left == not_yet) && (right == never || right == not_yet) { return meet(left, right); }
    return anything;
}

// Finds what the last of `stages` returns, by going through all closures that the first one can be. One that returns a
// closure with another signature than that of the next call would fail there. The results go to the stack from `place` on.
fn findNext(module: const wasm::Module&, f: Finder&, place: i64) {
    for start in module.table {
        var called = start;
        // The words that the closure keeps, where its caller knows them.
        var words: u32[block_words] = [0; block_words];
        for stage, depth in f.stages {
            let index = called as i64 - module.imports.len;
            let signature = if index < 0 { module.imports[called].signature } else { module.functions[index].signature };
            if signature != stage.signature { break; }
            if index < 0 { forgetResults(f, place); return; }
            let result = f.results[index];
            if depth == f.stages.len - 1 {
                for i in place..f.stack.len { f.stack[i] = meet(f.stack[i], given(f, f.same[result + i - place], stage, words)); }
                break;
            }
            let found = f.same[result];
            if found == not_yet { break; }
            if !isNumber(found) || (found - number) as i64 >= module.table.len { forgetResults(f, place); return; }
            var kept: u32[block_words] = [0; block_words];
            if f.same[result + 1] == filled {
                for i in 0..block_words { kept[i] = given(f, f.contents[(result + 1) * block_words + i], stage, words); }
            }
            words = kept;
            called = module.table[found - number];
        }
    }
}
fn forgetResults(f: Finder&, place: i64) { for i in place..f.stack.len { f.stack[i] = anything; } }
// What a result or a word that a closure makes is for the caller.
fn given(f: const Finder&, value: u32, stage: Stage, words: const u32[block_words]&) -> u32 {
    if isParameter(value) { return f.before[stage.first + value - 1]; }
    if isCaptured(value) { return words[value - captured]; }
    return if value == not_yet || isNumber(value) { value } else { anything };
}

// The number of the function in a call, or the one that stands for all closures with its signature. Otherwise -1.
fn calledBy(module: const wasm::Module&, step: unused::Step) -> i64 {
    if step.opcode == wasm::OP_call_indirect { return module.functions.len + step.operand; }
    return if step.opcode == wasm::OP_call { step.operand as i64 - module.imports.len } else { -1 };
}

fn findCallers(f: Finder&, count: i64) {
    f.first_caller.clear();
    f.first_caller.resize(count + 1, 0);
    for call in f.calls { f.first_caller[call.called + 1] += 1; }
    for i in 0..count { f.first_caller[i + 1] += f.first_caller[i]; }
    f.callers.clear();
    f.callers.resize(f.calls.len, 0);
    for call in f.calls {
        // The places move on by one function, and are put back after that.
        f.callers[f.first_caller[call.called]] = call.caller;
        f.first_caller[call.called] += 1;
    }
    var at = count;
    while at > 0 { f.first_caller[at] = f.first_caller[at - 1]; at -= 1; }
    f.first_caller[0] = 0;
}

struct Visited { index: i64, next: i64 }
fn findOrder(f: Finder&, count: i64) {
    f.order.clear();
    var is_seen: bool[>..<] = [];
    is_seen.resize(count, false);
    var open: Visited[>..<] = [];
    for start in 0..count {
        if is_seen[start] { continue; }
        is_seen[start] = true;
        open.push(Visited { index: start, next: f.first_call[start] });
        while open.len != 0 {
            let last = open.len - 1;
            let visited = open[last];
            if visited.next == f.first_call[visited.index + 1] {
                f.order.push(visited.index);
                open.pop();
                continue;
            }
            open[last].next += 1;
            let called = f.calls[visited.next].called;
            if called >= count || is_seen[called] { continue; }
            is_seen[called] = true;
            open.push(Visited { index: called, next: f.first_call[called] });
        }
    }
}

fn initFindSame(module: const wasm::Module&, f: Finder&) {
    let count = module.functions.len;
    f.results.clear();
    f.same.clear();
    for function in module.functions {
        f.results.push(f.same.len);
        f.same.resize(f.same.len + module.signatures[function.signature].results.len, not_yet);
    }
    for signature in module.signatures {
        f.results.push(f.same.len);
        f.same.resize(f.same.len + signature.results.len, not_yet);
    }
    f.results.push(f.same.len);
    f.contents.clear();
    f.contents.resize(f.same.len * block_words, anything);
    f.is_closure.clear();
    f.is_closure.resize(count, false);
    for called in module.table {
        if called >= module.imports.len { f.is_closure[called - module.imports.len] = true; continue; }
        // Nothing is known about a function of the host.
        let shared = count + module.imports[called].signature;
        for i in f.results[shared]..f.results[shared + 1] { f.same[i] = anything; }
    }
    f.is_waiting.clear();
    f.is_waiting.resize(count, false);
    f.calls.clear();
    f.first_call.clear();
}

fn followSameOne(module: const wasm::Module&, p: unused::Pass&, f: Finder&, index: i64) -> bool {
    var is_known = true;
    for i in f.results[index]..f.results[index + 1] { if f.same[i] != anything { is_known = false; } }
    if is_known || !unused::read(module, p, index) { return false; }
    unused::findConstructEnds(p);
    return follow(module, p, f, index, false);
}

fn mergeSameResult(module: const wasm::Module&, f: Finder&, index: i64, vals: const u32[:], words: const u32[:]) -> bool {
    let first = f.results[index];
    let n = f.results[index + 1] - first;
    var is_new = false;
    var wpos: i64 = 0;
    var wbuf: u32[block_words] = [0; block_words];
    for i in 0..n {
        let v = vals[i];
        if v == filled {
            for k in 0..block_words { wbuf[k] = words[wpos + k]; }
            wpos += block_words;
        }
        if leaveOne(f, first + i, v, wbuf) { is_new = true; }
    }
    return is_new;
}

fn finishFindSameSeq(module: const wasm::Module&, p: unused::Pass&, f: Finder&) {
    let count = module.functions.len;
    var is_done = false;
    while !is_done {
        is_done = true;
        for index in f.order {
            if !f.is_waiting[index] { continue; }
            f.is_waiting[index] = false;
            if !followSameOne(module, p, f, index) { continue; }
            for i in f.first_caller[index]..f.first_caller[index + 1] { f.is_waiting[f.callers[i]] = true; }
            if f.is_closure[index] {
                // What a closure returns is also followed one by one.
                leaveClosure(module, f, index);
                let shared = count + module.functions[index].signature;
                for i in f.first_caller[shared]..f.first_caller[shared + 1] { f.is_waiting[f.callers[i]] = true; }
            }
            is_done = false;
        }
    }
}

// Starts with the guess that every function only returns what it was given, and gives up what turns out to be wrong.
fn findSame(module: const wasm::Module&, p: unused::Pass&, f: Finder&) {
    let count = module.functions.len;
    initFindSame(module, f);
    unused::resetSummaries(module, p);
    for index in 0..count {
        f.first_call.push(f.calls.len);
        if f.results[index] == f.results[index + 1] { continue; }
        let readable = module.functions[index].body.len != 0 && unused::read(module, p, index);
        unused::summarize(module, p, index, readable);
        if !readable {
            forget(f, index);
            if f.is_closure[index] { leaveClosure(module, f, index); }
            continue;
        }
        f.is_waiting[index] = true;
        let summary = p.summaries[index];
        for target in p.called[summary.first..summary.end] {
            if target < module.imports.len { continue; }
            let called = unused::nodeOf(module, target) - module.imports.len;
            if f.results[called] != f.results[called + 1] { f.calls.push(Call { called: called, caller: index }); }
        }
    }
    f.first_call.push(f.calls.len);
    findCallers(f, count + module.signatures.len);
    findOrder(f, count);
    finishFindSameSeq(module, p, f);
}

// Whether the results of a call that locals take are all in different ones, none of which is `local`, except for the one
// that this user takes.
fn isFree(p: const unused::Pass&, first: i64, users: i64, user: i64, local: i64) -> bool {
    let own = p.steps[user].operand;
    for i in first..first + users {
        if i == user || p.steps[i].opcode != wasm::OP_local_set { continue; }
        if p.steps[i].operand == own || p.steps[i].operand as i64 == local { return false; }
    }
    return true;
}

// The parameter that still has what a step moves, or -1.
fn keptParameter(f: const Finder&, at: i64) -> i64 {
    let value = f.moved[at];
    if !isParameter(value) || !f.is_kept[value - 1] { return -1; }
    return value - 1;
}

// Reads what was given instead of the results and the locals that are the same. Returns whether the body changes.
fn change(module: const wasm::Module&, p: const unused::Pass&, f: Finder&) -> bool {
    f.reads.clear();
    f.written.clear();
    f.written.resize(p.kinds.len, -1);
    f.is_dropped.clear();
    f.is_dropped.resize(p.steps.len, false);
    f.constructs.clear();
    f.out.clear();
    f.is_kept.clear();
    f.is_kept.resize(p.params, true);
    // The step after some that never run.
    var next: i64 = 0;
    for step, at in p.steps {
        if at < next { continue; }
        if step.opcode == wasm::OP_if_ && f.is_skipped[at] { next = if step.has_else { p.elses[at] } else { p.ends[at] }; }
        if (step.opcode == wasm::OP_local_set || step.opcode == wasm::OP_local_tee) && step.operand < p.params &&
            f.moved[at] != step.operand + 1 { f.is_kept[step.operand] = false; }
    }
    let none = Read { local: -1, at: -1 };
    var copied: i64 = 0;
    // Copies that belong after the step `until`.
    var added: u8[>..<] = [];
    var until: i64 = -1;
    var is_changed = false;
    next = 0;
    for step, at in p.steps {
        if at < next { continue; }
        let opcode = step.opcode;
        if opcode == wasm::OP_if_ && f.is_skipped[at] {
            f.out.append(p.code[copied..step.at]);
            wasm::byte(f.out, wasm::OP_drop);
            is_changed = true;
            next = p.ends[at] + 1;
            if step.has_else {
                // The rest is a block, which has the same number of labels around it.
                next = p.elses[at] + 1;
                wasm::byte(f.out, wasm::OP_block);
                f.out.append(p.code[step.at + 1..step.end]);
                f.constructs.push(Construct { at: at, height: f.reads.len - 1, is_loop: false, was_reached: true, .. });
            }
            f.reads.pop();
            copied = p.steps[next - 1].end;
            continue;
        }
        if opcode == wasm::OP_else_ || (opcode == wasm::OP_end && step.begin != unused::no_step) {
            f.reads.resize(f.constructs[f.constructs.len - 1].height);
            if opcode == wasm::OP_end { f.constructs.pop(); }
        }
        if opcode == wasm::OP_local_tee {
            f.reads[f.reads.len - 1] = Read { local: step.operand, at: at };
            f.written[step.operand] = at;
            continue;
        }
        let given = f.reads.len - step.pops;
        let called = calledBy(module, step);
        if called >= 0 && step.pushes != 0 {
            let first = f.results[called];
            var users: i64 = 0;
            while users < step.pushes && at + 1 + users < p.steps.len &&
                (p.steps[at + 1 + users].opcode == wasm::OP_local_set || p.steps[at + 1 + users].opcode == wasm::OP_drop) { users += 1; }
            for i in 0..users {
                let user = at + 1 + i;
                let same = f.same[first + step.pushes - 1 - i];
                if p.steps[user].opcode == wasm::OP_drop { continue; }
                let kept = keptParameter(f, user);
                if !isParameter(same) && kept < 0 { continue; }
                let source = if isParameter(same) { f.reads[given + same - 1] } else { none };
                let from = if kept >= 0 { kept } else { source.local };
                if from < 0 || (kept < 0 && f.written[from] > source.at) || !isFree(p, at + 1, users, user, from) { continue; }
                f.is_dropped[user] = true;
                until = at + users;
                if from != p.steps[user].operand {
                    wasm::localOp(added, wasm::OP_local_get, from as! u32);
                    wasm::localOp(added, wasm::OP_local_set, p.steps[user].operand);
                }
            }
        }
        f.reads.resize(given);
        for _ in 0..(step.pushes as i64) { f.reads.push(none); }
        if opcode == wasm::OP_local_get { f.reads[given] = Read { local: step.operand, at: at }; }
        else if opcode == wasm::OP_local_set { f.written[step.operand] = at; }
        else if opcode == wasm::OP_block || opcode == wasm::OP_loop || opcode == wasm::OP_if_ {
            f.constructs.push(Construct { at: at, height: given, is_loop: false, was_reached: true, .. });
        }
        let read_ = if opcode == wasm::OP_local_get { keptParameter(f, at) } else { -1 };
        if read_ >= 0 && read_ != step.operand {
            f.out.append(p.code[copied..step.at]);
            wasm::localOp(f.out, wasm::OP_local_get, read_ as! u32);
            copied = step.end;
            is_changed = true;
        }
        if f.is_dropped[at] {
            f.out.append(p.code[copied..step.at]);
            wasm::byte(f.out, wasm::OP_drop);
            copied = step.end;
            is_changed = true;
        }
        if at == until {
            f.out.append(p.code[copied..step.end]);
            copied = if copied > step.end { copied } else { step.end };
            f.out.append(added[..]);
            added.clear();
            until = -1;
        }
    }
    f.out.append(p.code[copied..]);
    return is_changed;
}

fn recordPrepared(module: const wasm::Module&, p: unused::Pass&, f: const Finder&) {
    let count = module.functions.len;
    for index in 0..count {
        var given: u64 = 0;
        let first = f.results[index];
        let results = f.results[index + 1] - first;
        let function = module.functions[index];
        if results <= 64 && !function.is_constant && !function.prepares {
            for i in 0..results { if isParameter(f.same[first + i]) { given |= (1 as u64) << (i as u32); } }
        }
        p.given.push(given);
        for i in 0..results { p.sources.push(f.same[first + i]); }
        p.first_source.push(first);
    }
}

// Runs the interprocedural fixpoint and records `given`/`sources` on `p`.
fn prepare(module: const wasm::Module&, p: unused::Pass&, f: Finder&) {
    findSame(module, p, f);
    recordPrepared(module, p, f);
}

// Rewrites a single body into `f.out`. Returns true if the body changed.
fn rewriteFunction(module: const wasm::Module&, p: unused::Pass&, f: Finder&, index: i64) -> bool {
    if module.functions[index].body.len == 0 { return false; }
    if !unused::read(module, p, index) { return false; }
    unused::findConstructEnds(p);
    let _ = follow(module, p, f, index, true);
    return f.is_settled && change(module, p, f);
}

// Changes the bodies of a finished module, and notes for each function which results are the same.
fn run(module: wasm::Module&, p: unused::Pass&) {
    var f = Finder {};
    prepare(module, p, f);
    let count = module.functions.len;
    for index in 0..count {
        if module.functions[index].body.len == 0 { continue; }
        let readable = unused::read(module, p, index);
        // findSame skipped functions without results. Save their calls now.
        if f.results[index] == f.results[index + 1] { unused::summarize(module, p, index, readable); }
        if !readable { continue; }
        unused::findConstructEnds(p);
        let _ = follow(module, p, f, index, true);
        if !f.is_settled || !change(module, p, f) { continue; }
        module.functions[index].body = wasm::own(module, f.out[..]);
    }
}
