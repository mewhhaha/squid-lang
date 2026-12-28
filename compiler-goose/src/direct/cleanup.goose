// Lets a function look after memory only where it has to. A function that may open arrays notes at its beginning which are
// open, and gives those that came later back at its end. Many functions only do so on some ways, or never: what they call
// gives back its own arrays. Here the notes move to the first step that can leave an array open, and the ways without such
// a step pass the end by.
//
// To give back later is always allowed, so that a wrong guess about a call only costs memory for a while.
namespace squid_direct_cleanup;
namespace rt = squid_direct_runtime;
namespace unused = squid_direct_unused;
namespace wasm = squid_direct_writer;
import direct.runtime;
import direct.unused;
import direct.writer;
import std;

let none: i64 = -1;
// Parameters from this one on share a bit. The last bit is for what a function opened itself.
let most_params: i64 = 62;
let opened: u64 = (1 as u64) << 63;
let mark_steps: i64 = 8;
let keep_steps: i64 = 7;
// What holds at the end of a construct can change this often. A body that needs more stays as it is.
let round_limit: i64 = 64;
// A body gets this many notes, or more if they are at most one part in `noted_part` of it.
let most_notes: i64 = 12;
let noted_part: i64 = 8;

struct Globals { owners: u32, stack: u32, escape: u32 }
// The locals with what was open, and where the notes and the end are among the steps.
struct Marks { owners: u32 = 0, stack: u32 = 0, escape: u32 = 0, first: i64 = none, end: i64 = none, last: i64 = none }
// Whether the notes were taken where a step is. Nothing gets to one that is `dead`.
enum State { before, after, dead }
struct Frame { at: i64, entry: State, is_reached: bool = false }
struct Caller { function: i64, next: i64 }

root struct Cleanup {
    globals: Globals,
    imports: i64,
    // For each function, also those that are imported: it can leave arrays open that nobody gave to it.
    leaves: bool[>..<] = [],
    // Where each of its results can come from: its parameters, one bit for each, and `opened`.
    first_origins: i64[>..<] = [],
    origins: u64[>..<] = [],
    // The same for the locals, the results of constructs and of the function, and the values on the stack.
    locals: u64[>..<] = [],
    made: u64[>..<] = [],
    results: u64[>..<] = [],
    stack: u64[>..<] = [],
    parts: u64[>..<] = [],
    heights: i64[>..<] = [],
    is_written: bool[>..<] = [],
    // For each step.
    ends: i64[>..<] = [],
    is_tail: bool[>..<] = [],
    // How many steps before it need the notes.
    needing: i64[>..<] = [],
    states: State[>..<] = [],
    is_noted: bool[>..<] = [],
    is_passing: bool[>..<] = [],
    drops_keep: bool[>..<] = [],
    // At the `end` of an `if` without `else`: what its other way does.
    else_notes: bool[>..<] = [],
    else_passes: bool[>..<] = [],
    is_taken: bool[>..<] = [],
    frames: Frame[>..<] = [],
    is_again: bool = false,
    is_failed: bool = false,
    notes: i64 = 0,
    passes: i64 = 0,
    out: u8[>..<] = []
}

fn globalOf(p: const unused::Pass&, step: unused::Step) -> u32 {
    var at = step.at + 1;
    let global, _ = wasm::codeU32(p.code[..], at);
    return global;
}
fn isGlobal(p: const unused::Pass&, at: i64, opcode: u8, global: u32) -> bool {
    return p.steps[at].opcode == opcode && globalOf(p, p.steps[at]) == global;
}
fn isLocal(p: const unused::Pass&, at: i64, opcode: u8, local: u32) -> bool { return p.steps[at].opcode == opcode && p.steps[at].operand == local; }

// Whether the notes are taken in the steps from `at` on.
fn marksAt(p: const unused::Pass&, c: const Cleanup&, at: i64) -> bool {
    if at + mark_steps > p.steps.len { return false; }
    for i in 0..3 {
        let global = if i == 0 { c.globals.owners } else if i == 1 { c.globals.stack } else { c.globals.escape };
        if !isGlobal(p, at + i * 2, wasm::OP_global_get, global) || p.steps[at + i * 2 + 1].opcode != wasm::OP_local_set { return false; }
    }
    return p.steps[at + 6].opcode == wasm::OP_i32_const && unused::constantOf(p, at + 6) == 0xffffffff && isGlobal(p, at + 7, wasm::OP_global_set, c.globals.escape);
}
// Whether the steps before `at` keep what the caller knows about arrays that hold newer ones.
fn keepsBefore(p: const unused::Pass&, c: const Cleanup&, marks: Marks, at: i64) -> bool {
    let first = at - keep_steps;
    return first >= 0 && isGlobal(p, first, wasm::OP_global_get, c.globals.escape) && isLocal(p, first + 1, wasm::OP_local_get, marks.escape) &&
        isGlobal(p, first + 2, wasm::OP_global_get, c.globals.escape) && isLocal(p, first + 3, wasm::OP_local_get, marks.escape) &&
        p.steps[first + 4].opcode == wasm::OP_i32_lt_u && p.steps[first + 5].opcode == wasm::OP_select && isGlobal(p, first + 6, wasm::OP_global_set, c.globals.escape);
}
fn findMarks(p: const unused::Pass&, c: const Cleanup&) -> Marks {
    var marks = Marks {};
    let count = p.steps.len;
    var last = none;
    for at in 0..count {
        if p.steps[at].opcode == wasm::OP_global_set && p.steps[at].depth == 1 && globalOf(p, p.steps[at]) == c.globals.escape { last = at; }
        // Loops take notes too, but in the same locals each time around.
        if p.steps[at].opcode != wasm::OP_global_get || !marksAt(p, c, at) { continue; }
        if marks.first != none { return Marks {}; }
        marks.first = at;
    }
    if marks.first == none || last < keep_steps { return Marks {}; }
    marks.owners = p.steps[marks.first + 1].operand;
    marks.stack = p.steps[marks.first + 3].operand;
    marks.escape = p.steps[marks.first + 5].operand;
    let first = last - keep_steps + 1;
    if p.steps[first].opcode != wasm::OP_local_get || !isLocal(p, first + 1, wasm::OP_local_get, marks.escape) || !isLocal(p, first + 2, wasm::OP_local_get, p.steps[first].operand) ||
        !isLocal(p, first + 3, wasm::OP_local_get, marks.escape) || p.steps[first + 4].opcode != wasm::OP_i32_lt_u || p.steps[first + 5].opcode != wasm::OP_select { return Marks {}; }
    var end = first - 1;
    while end > marks.first && !(p.steps[end].depth == 1 && isGlobal(p, end, wasm::OP_global_get, c.globals.escape) && isLocal(p, end + 1, wasm::OP_local_set, p.steps[first].operand)) { end -= 1; }
    if end < marks.first + mark_steps { return Marks {}; }
    for step, at in p.steps {
        let is_mark = step.operand == marks.owners || step.operand == marks.stack || step.operand == marks.escape;
        let is_write = step.opcode == wasm::OP_local_set || step.opcode == wasm::OP_local_tee;
        // Before that, these locals can hold something else.
        if is_mark && is_write && at >= marks.first + mark_steps { return Marks {}; }
        if is_mark && at > last && step.opcode == wasm::OP_local_get { return Marks {}; }
        if at < end || at > last { continue; }
        if step.opcode == wasm::OP_return_ || step.opcode == wasm::OP_br_table || ((step.opcode == wasm::OP_br || step.opcode == wasm::OP_br_if) && step.target < end) { return Marks {}; }
    }
    marks.end = end;
    marks.last = last;
    return marks;
}

// Whether a step itself opens an array or takes room on the stack. What sets a global to a local goes back to its note.
fn opens(p: const unused::Pass&, c: const Cleanup&, at: i64) -> bool {
    if p.steps[at].opcode != wasm::OP_global_set || (at > 0 && p.steps[at - 1].opcode == wasm::OP_local_get) { return false; }
    let global = globalOf(p, p.steps[at]);
    return global == c.globals.owners || global == c.globals.stack;
}

// Follows where values come from through a body, wherever a local is written. Notes for each result which parameters it can
// be, or be read from, and whether it can be something that was opened here. True if the function can leave arrays open: with
// notes it keeps what it returns, so its end compares every array in there with them, and gives back everything else.
fn look(p: const unused::Pass&, c: Cleanup&, marks: Marks, results: i64) -> bool {
    c.locals.clear();
    for local in 0..p.kinds.len { c.locals.push(if local < p.params { originOf(local) } else { 0 }); }
    c.made.clear(); c.made.resize(p.steps.len, 0);
    c.results.clear(); c.results.resize(results, 0);
    c.is_written.clear(); c.is_written.resize(p.kinds.len, false);
    var leaves = false;
    var has_changed = true;
    while has_changed {
        has_changed = false;
        c.stack.clear();
        c.heights.clear();
        for step, at in p.steps {
            let opcode = step.opcode;
            if opcode == wasm::OP_else_ || opcode == wasm::OP_end {
                if step.begin < 0 { leaveWith(c, results); continue; }
                let height = c.heights[c.heights.len - 1];
                for i in height..c.stack.len { if add(c.made[step.begin], c.stack[i]) { has_changed = true; } }
                c.stack.resize(height);
                if opcode == wasm::OP_end {
                    c.heights.pop();
                    for _ in 0..step.pushes { c.stack.push(c.made[step.begin]); }
                }
                continue;
            }
            if opcode == wasm::OP_local_get {
                let origins = c.locals[step.operand];
                c.stack.push(origins);
                let is_mark = step.operand == marks.owners || step.operand == marks.stack || step.operand == marks.escape;
                if marks.end != none && at >= marks.end && at <= marks.last && !is_mark && !c.is_written[step.operand] && (origins & opened) != 0 { leaves = true; }
                continue;
            }
            if opcode == wasm::OP_local_set || opcode == wasm::OP_local_tee {
                if add(c.locals[step.operand], c.stack[c.stack.len - 1]) { has_changed = true; }
                if marks.end != none && at >= marks.end { c.is_written[step.operand] = true; }
                if opcode == wasm::OP_local_set { c.stack.pop(); }
                continue;
            }
            if opcode == wasm::OP_br || opcode == wasm::OP_return_ {
                // What is on the stack may be more than what goes along.
                let height = if c.heights.len == 0 { 0 } else { c.heights[c.heights.len - 1] };
                if step.target == none || opcode == wasm::OP_return_ { leaveWith(c, results); }
                else { for i in height..c.stack.len { if add(c.made[step.target], c.stack[i]) { has_changed = true; } } }
                c.stack.resize(height);
                continue;
            }
            let base = c.stack.len - step.pops as i64;
            if opcode == wasm::OP_block || opcode == wasm::OP_loop || opcode == wasm::OP_if_ { c.stack.resize(base); c.heights.push(base); continue; }
            if opcode == wasm::OP_call {
                if marks.end == none && c.leaves[step.operand] { leaves = true; }
                let first = c.first_origins[step.operand];
                for part in 0..step.pushes as i64 {
                    let from = c.origins[first + part];
                    var origins = from & opened;
                    for param in 0..step.pops as i64 { if (from & originOf(param)) != 0 { origins |= c.stack[base + param]; } }
                    c.parts.push(origins);
                }
                c.stack.resize(base);
                c.stack.append(c.parts[..]);
                c.parts.clear();
                continue;
            }
            if opcode == wasm::OP_call_indirect || opens(p, c, at) { if marks.end == none { leaves = true; } }
            var origins = if opcode == wasm::OP_call_indirect { opened } else { 0 };
            for i in base..c.stack.len { origins |= c.stack[i]; }
            c.stack.resize(base);
            for _ in 0..step.pushes { c.stack.push(origins); }
        }
    }
    return leaves;
}
fn originOf(param: i64) -> u64 { return (1 as u64) << ((if param < most_params { param } else { most_params }) as u32); }
fn add(origins: u64&, more: u64) -> bool {
    if (more & ~origins) == 0 { return false; }
    origins |= more;
    return true;
}
fn leaveWith(c: Cleanup&, results: i64) {
    let first = c.stack.len - results;
    if first < 0 { return; }
    for part in 0..results { c.results[part] |= c.stack[first + part]; }
}

fn isNamed(module: const wasm::Module&, function: i64, name: const u8[:]) -> bool {
    return function < module.names.len && module.names[function].present && wasm::text(module, module.names[function].text) == name;
}
fn givesBack(module: const wasm::Module&, function: i64) -> bool {
    return isNamed(module, function, "runtime.release") || isNamed(module, function, "runtime.rewind_stack") || isNamed(module, function, "runtime.rewind_stack_slow");
}
// The functions that each one calls.
root struct Calls { first: i64[>..<] = [], called: i64[>..<] = [] }
fn findCalls(module: const wasm::Module&, calls: Calls&, imports: i64) {
    for _ in 0..imports { calls.first.push(0); }
    for function in module.functions {
        calls.first.push(calls.called.len);
        if function.body.len == 0 { continue; }
        let code = wasm::text(module, function.body);
        var at: i64 = 0;
        let _, valid = wasm::skipLocals(code, at);
        assert(valid);
        while at < code.len {
            let opcode = code[at];
            at += 1;
            var operand_at = at;
            if !wasm::skipCodeOperand(code, at, opcode) { break; }
            if opcode == wasm::OP_call { let called, _ = wasm::codeU32(code, operand_at); calls.called.push(called as i64); }
        }
    }
    calls.first.push(calls.called.len);
}
// All functions, each one after those that it calls, as far as they do not call each other.
fn orderOf(calls: const Calls&, count: i64) -> i64[>..<] {
    var order: i64[>..<] = [];
    var next: i64[>..<] = [];
    var is_seen: bool[>..<] = [];
    var stack: i64[>..<] = [];
    is_seen.resize(count, false);
    for index in 0..count { next.push(calls.first[index]); }
    for start in 0..count {
        if is_seen[start] { continue; }
        is_seen[start] = true;
        stack.push(start);
        while stack.len != 0 {
            let index = stack[stack.len - 1];
            if next[index] == calls.first[index + 1] { order.push(index); stack.pop(); continue; }
            let called = calls.called[next[index]];
            next[index] += 1;
            if !is_seen[called] { is_seen[called] = true; stack.push(called); }
        }
    }
    return order;
}
// Finds the functions that can leave arrays open.
fn findLeaves(module: const wasm::Module&, p: unused::Pass&, c: Cleanup&) {
    let count = c.imports + module.functions.len;
    var is_waiting: bool[>..<] = [];
    var first_callers: i64[>..<] = [];
    var callers: Caller[>..<] = [];
    first_callers.resize(count, none);
    var calls = Calls {};
    findCalls(module, calls, c.imports);
    for index in 0..count {
        let results = unused::calledSignature(module, index as! u32).results.len;
        c.first_origins.push(c.origins.len);
        let is_import = index < c.imports;
        for _ in 0..results { c.origins.push(if is_import { ~(0 as u64) } else { 0 }); }
        c.leaves.push(is_import);
        // A constant stays, and what was opened to make it is given back.
        let is_known = is_import || module.functions[index - c.imports].body.len == 0 || module.functions[index - c.imports].is_constant ||
            module.functions[index - c.imports].is_part_of_constant || givesBack(module, index);
        is_waiting.push(!is_known);
        for called in calls.called[calls.first[index]..calls.first[index + 1]] {
            callers.push(Caller { index, first_callers[called] });
            first_callers[called] = callers.len - 1;
        }
    }
    let order = orderOf(calls, count);
    var has_changed = true;
    while has_changed {
        has_changed = false;
        for index in order {
            if !is_waiting[index] { continue; }
            is_waiting[index] = false;
            let first = c.first_origins[index];
            let results = unused::calledSignature(module, index as! u32).results.len;
            var leaves = true;
            if unused::read(module, p, index - c.imports) {
                leaves = look(p, c, findMarks(p, c), results);
                // What the runtime makes is not made from anything else.
                if leaves && unused::isRuntime(module, index as! u32) { for &origins in c.results { origins |= opened; } }
            } else { c.results.clear(); c.results.resize(results, ~(0 as u64)); }
            var is_same = leaves == c.leaves[index];
            for part in 0..results { if add(c.origins[first + part], c.results[part]) { is_same = false; } }
            c.leaves[index] = leaves;
            if is_same { continue; }
            has_changed = true;
            var caller = first_callers[index];
            while caller != none { is_waiting[callers[caller].function] = true; caller = callers[caller].next; }
        }
    }
}

// Whether a step needs the notes.
fn needsNotes(p: const unused::Pass&, c: const Cleanup&, marks: Marks, at: i64) -> bool {
    let step = p.steps[at];
    if step.opcode == wasm::OP_call { return c.leaves[step.operand]; }
    if step.opcode == wasm::OP_call_indirect { return true; }
    if step.opcode == wasm::OP_local_get && at > marks.first && (step.operand == marks.owners || step.operand == marks.stack || step.operand == marks.escape) { return !c.is_written[at]; }
    return opens(p, c, at);
}
fn prepare(p: const unused::Pass&, c: Cleanup&, marks: Marks) {
    let count = p.steps.len;
    c.ends.clear(); c.ends.resize(count, none);
    c.is_tail.clear(); c.is_tail.resize(count, false);
    c.is_taken.clear(); c.is_taken.resize(count, false);
    c.states.clear(); c.states.resize(count, State.dead);
    // Here for steps: those that keep what the caller knows before a return.
    c.is_written.clear(); c.is_written.resize(count, false);
    for step, at in p.steps {
        if step.opcode == wasm::OP_end && step.begin >= 0 { c.ends[step.begin] = at; }
        let is_leaving = step.opcode == wasm::OP_return_ || (step.opcode == wasm::OP_br && step.target == none);
        if is_leaving && keepsBefore(p, c, marks, at) { for i in at - keep_steps..at { c.is_written[i] = true; } }
    }
    c.needing.clear();
    var needing: i64 = 0;
    for step, at in p.steps {
        c.needing.push(needing);
        if at < marks.end && needsNotes(p, c, marks, at) { needing += 1; }
        if step.opcode != wasm::OP_block && step.opcode != wasm::OP_if_ { continue; }
        var next = c.ends[at] + 1;
        if p.steps[next - 1].pushes != 0 { continue; }
        while p.steps[next].opcode == wasm::OP_nop { next += 1; }
        let after = p.steps[next];
        c.is_tail[at] = next == marks.end || ((after.opcode == wasm::OP_end || after.opcode == wasm::OP_else_) && after.begin >= 0 && c.is_tail[after.begin]);
    }
}
fn note(c: Cleanup&, at: i64) { c.is_noted[at] = true; c.notes += 1; }
// Goes on at the end of a construct, or at the beginning of a loop. Gives the state there, or `dead` if the notes have to be
// taken before.
fn go(p: const unused::Pass&, c: Cleanup&, target: i64, state: State) -> State {
    if p.steps[target].opcode == wasm::OP_loop {
        if (state == State.after) != c.is_taken[target] { c.is_failed = true; }
        return state;
    }
    var frame = c.frames.len - 1;
    while c.frames[frame].at != target { frame -= 1; }
    if c.is_tail[target] {
        if state == State.after { c.frames[frame].is_reached = true; }
        return state;
    }
    if state == State.before && c.is_taken[target] { return State.dead; }
    c.frames[frame].is_reached = true;
    if state == State.after && !c.is_taken[target] { c.is_taken[target] = true; c.is_again = true; }
    return state;
}
// Follows the ways through the body once and decides where the notes are taken and which ways pass the end by.
fn follow(p: const unused::Pass&, c: Cleanup&, marks: Marks) {
    let count = p.steps.len;
    c.is_noted.clear(); c.is_noted.resize(count, false);
    c.is_passing.clear(); c.is_passing.resize(count, false);
    c.drops_keep.clear(); c.drops_keep.resize(count, false);
    c.else_notes.clear(); c.else_notes.resize(count, false);
    c.else_passes.clear(); c.else_passes.resize(count, false);
    c.frames.clear();
    c.notes = 0;
    c.passes = 0;
    var state = State.before;
    var is_armed = false;
    for at in 0..marks.end {
        let step = p.steps[at];
        let opcode = step.opcode;
        if at == marks.first { is_armed = true; }
        if at >= marks.first && at < marks.first + mark_steps { continue; }
        c.states[at] = state;
        if opcode == wasm::OP_block || opcode == wasm::OP_if_ || opcode == wasm::OP_loop {
            if opcode == wasm::OP_loop {
                if state == State.before && is_armed && c.needing[c.ends[at]] != c.needing[at] { note(c, at); state = State.after; }
                c.is_taken[at] = state == State.after;
            }
            c.frames.push(Frame { at: at, entry: state, .. });
            continue;
        }
        if opcode == wasm::OP_else_ || opcode == wasm::OP_end {
            let begin = step.begin;
            let is_loop = p.steps[begin].opcode == wasm::OP_loop;
            if state != State.dead && !is_loop {
                if go(p, c, begin, state) == State.dead { note(c, at); }
                else if c.is_tail[begin] && state == State.before { c.is_passing[at] = true; c.passes += 1; }
            }
            let frame = c.frames[c.frames.len - 1];
            if opcode == wasm::OP_else_ { state = frame.entry; continue; }
            if p.steps[begin].opcode == wasm::OP_if_ && !p.steps[begin].has_else && frame.entry != State.dead {
                if go(p, c, begin, frame.entry) == State.dead { c.else_notes[at] = true; c.notes += 1; }
                else if c.is_tail[begin] && frame.entry == State.before { c.else_passes[at] = true; c.passes += 1; }
            }
            if !is_loop {
                let is_reached = c.frames[c.frames.len - 1].is_reached;
                state = if !is_reached { State.dead } else if c.is_tail[begin] || c.is_taken[begin] { State.after } else { State.before };
            }
            c.frames.pop();
            continue;
        }
        if state == State.dead { continue; }
        if opcode == wasm::OP_br || opcode == wasm::OP_br_if || opcode == wasm::OP_br_table {
            let targets = if opcode == wasm::OP_br_table { unused::tableLength(p, step) as i64 } else { 1 };
            for round in 0..2 {
                var needs = false;
                for i in 0..targets {
                    let target = if opcode == wasm::OP_br_table { p.targets[step.operand as i64 + i] } else { step.target };
                    if target == none { if opcode != wasm::OP_br { c.is_failed = true; } continue; }
                    if go(p, c, target, state) == State.dead { needs = true; }
                }
                if !needs { break; }
                note(c, at);
                state = State.after;
                c.states[at] = state;
            }
            if state == State.before {
                if step.target == none { c.drops_keep[at] = at > 0 && c.is_written[at - 1]; c.passes += 1; }
                else if opcode != wasm::OP_br_table && c.is_tail[step.target] { c.passes += 1; }
                else if opcode == wasm::OP_br_table { for i in 0..targets { if c.is_tail[p.targets[step.operand as i64 + i]] { c.passes += 1; } } }
            }
            if opcode != wasm::OP_br_if { state = State.dead; }
            continue;
        }
        if opcode == wasm::OP_return_ {
            if state == State.before { c.drops_keep[at] = at > 0 && c.is_written[at - 1]; c.passes += 1; }
            state = State.dead;
            continue;
        }
        if opcode == wasm::OP_unreachable_ { state = State.dead; continue; }
        if state == State.before && is_armed && c.needing[at + 1] != c.needing[at] { note(c, at); state = State.after; }
    }
    c.states[marks.end] = state;
    if state == State.before { c.passes += 1; }
}

fn writeJump(out: u8[>..<]&, opcode: u8, label: i64) { wasm::byte(out, opcode); wasm::uleb(out, label as! u64); }
// The label of a construct at a step. There is one more construct around the whole body, that ends behind the end.
fn labelOf(p: const unused::Pass&, c: const Cleanup&, at: i64, target: i64) -> i64 {
    let depth = p.steps[at].depth;
    if target == none { return depth; }
    if c.states[at] == State.before && c.is_tail[target] { return depth - 1; }
    return depth - 1 - p.steps[target].depth;
}
fn write(p: const unused::Pass&, c: Cleanup&, marks: Marks) {
    c.out.clear();
    c.out.append(p.code[..p.steps[0].at]);
    let notes = p.code[p.steps[marks.first].at..p.steps[marks.first + mark_steps - 1].end];
    let is_quiet = c.notes == 0;
    if !is_quiet { wasm::byte(c.out, wasm::OP_block); wasm::byte(c.out, 0x40); }
    for step, at in p.steps[..marks.end] {
        if at >= marks.first && at < marks.first + mark_steps { continue; }
        if c.is_written[at] {
            var leaving = at;
            while c.is_written[leaving] { leaving += 1; }
            if c.drops_keep[leaving] { continue; }
        }
        if is_quiet { c.out.append(p.code[step.at..step.end]); continue; }
        if c.is_noted[at] { c.out.append(notes); }
        if c.is_passing[at] { writeJump(c.out, wasm::OP_br, step.depth); }
        if c.else_notes[at] { wasm::byte(c.out, wasm::OP_else_); c.out.append(notes); }
        if c.else_passes[at] { wasm::byte(c.out, wasm::OP_else_); writeJump(c.out, wasm::OP_br, step.depth); }
        if step.opcode == wasm::OP_br || step.opcode == wasm::OP_br_if { writeJump(c.out, step.opcode, labelOf(p, c, at, step.target)); }
        else if step.opcode == wasm::OP_br_table {
            let targets = unused::tableLength(p, step) as i64;
            wasm::byte(c.out, wasm::OP_br_table);
            wasm::uleb(c.out, (targets - 1) as! u64);
            for i in 0..targets { wasm::uleb(c.out, labelOf(p, c, at, p.targets[step.operand as i64 + i]) as! u64); }
        } else { c.out.append(p.code[step.at..step.end]); }
    }
    if !is_quiet {
        if c.states[marks.end] == State.before { writeJump(c.out, wasm::OP_br, 0); }
        c.out.append(p.code[p.steps[marks.end].at..p.steps[marks.last].end]);
        wasm::byte(c.out, wasm::OP_end);
    }
    for step in p.steps[marks.last + 1..] { c.out.append(p.code[step.at..step.end]); }
}

fn run(module: wasm::Module&, p: unused::Pass&, owners: u32, stack: u32, escape: u32) {
    var c = Cleanup { globals: Globals { owners, stack, escape }, imports: module.imports.len, .. };
    findLeaves(module, p, c);
    for index in 0..module.functions.len {
        if module.functions[index].body.len == 0 || module.functions[index].is_constant || !unused::read(module, p, index) { continue; }
        let marks = findMarks(p, c);
        if marks.end == none { continue; }
        prepare(p, c, marks);
        c.is_failed = false;
        c.is_again = true;
        for _ in 0..round_limit {
            if !c.is_again || c.is_failed { break; }
            c.is_again = false;
            follow(p, c, marks);
        }
        if c.is_again || c.is_failed || (c.notes != 0 && c.passes == 0) { continue; }
        let size = p.steps[marks.first + mark_steps - 1].end - p.steps[marks.first].at;
        if c.notes > most_notes && c.notes * size * noted_part > p.code.len { continue; }
        write(p, c, marks);
        module.functions[index].body = wasm::own(module, c.out[..]);
    }
}
