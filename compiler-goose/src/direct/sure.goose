// Lets callers show that an array exists. A handle is a slot and a generation, and a function that opens an array compares
// the generation with the one in the table. An array that a function is given can't go away while the function runs: only
// what is newer than the function's start is given back before it returns. So the caller compares the generations of what
// it passes on, unless it did that before or was given the array itself, and the function takes the slot alone. Every
// handle is still compared before the first use of its array.
namespace squid_direct_sure;
namespace rt = squid_direct_runtime;
namespace unused = squid_direct_unused;
namespace wasm = squid_direct_writer;
import direct.runtime;
import direct.unused;
import direct.writer;
import std;

let none: i64 = -1;
let no_local: u32 = 0xffffffff;
let entry_offset: u32 = rt::flat_owner_base + rt::entry_generation;

// A value on the stack, and the step that made it, or `none` if that made others too.
struct Value { number: u32, at: i64 }
// A slot and a generation that belong together. One that the function was given stays when arrays are given back.
struct Fact { slot: u32, generation: u32, is_given: bool, is_over: bool = false }
struct ExitMark { fact: i64, next: i64 }
struct Frame {
    at: i64,
    // Where the stack, the facts and the log of the locals were at its beginning.
    height: i64,
    facts: i64,
    log: i64,
    over_log: i64,
    // The facts that hold at each jump to its end.
    held: i64,
    is_left: bool = false,
    exit_head: i64 = -1,
    // Saved `then` arm state for `if/else` merge at `OP_end`.
    then_dead: bool = false,
    then_over_start: i64 = 0,
    then_over_end: i64 = 0,
    then_new_start: i64 = 0,
    then_new_end: i64 = 0
}
struct Write { local: u32, before: u32 }
// What to write after a step, besides the step itself.
enum After { nothing, forget, keep_slot, compare }
struct Note { after: After = After.nothing, local: u32 = 0 }
// A call with arguments that come from one step together: its arguments from `start` on wait in locals.
// `need` marks the array argument positions that still need a generation check.
struct Spill { at: i64, start: i64, need: u64 }

root struct Checker {
    // For each function: the first words of the arrays among its parameters, if its callers check them.
    arrays: u64[>..<] = [],
    release: bool[>..<] = [],
    invalidates_all: bool[>..<] = [],
    table_invalidates_sig: bool[>..<] = [],
    table_releases_sig: bool[>..<] = [],
    opens: bool[>..<] = [],
    has_free_persistent: bool = false,
    rt_release: u32 = no_local,
    rt_compact: u32 = no_local,
    check: u32 = no_local,
    par_enter: u32 = no_local,
    ends: i64[>..<] = [],
    locals: u32[>..<] = [],
    log: Write[>..<] = [],
    stack: Value[>..<] = [],
    facts: Fact[>..<] = [],
    over_log: i64[>..<] = [],
    exit_marks: ExitMark[>..<] = [],
    saved_over: i64[>..<] = [],
    saved_facts: Fact[>..<] = [],
    frames: Frame[>..<] = [],
    number: u32 = 0,
    // For each step.
    made: u32[>..<] = [],
    is_removed: bool[>..<] = [],
    is_known: bool[>..<] = [],
    notes: Note[>..<] = [],
    spills: Spill[>..<] = [],
    added: u8[>..<] = [],
    // The new numbers of the parameters, or `no_local`. All other locals follow the `kept` ones.
    places: u32[>..<] = [],
    kept: u32 = 0,
    params: i64 = 0,
    code: u8[>..<] = [],
    out: u8[>..<] = []
}

fn fresh(c: Checker&) -> u32 { c.number += 1; return c.number; }
inline fn hasArray(arrays: u64, param: i64) -> bool { return param < 64 && (arrays >> (param as u32) & 1) != 0; }

fn isShown(c: const Checker&, slot: u32, generation: u32) -> bool {
    for fact in c.facts { if !fact.is_over && fact.slot == slot && fact.generation == generation { return true; } }
    return false;
}
fn show(c: Checker&, slot: u32, generation: u32, is_given: bool = false) {
    if !isShown(c, slot, generation) { c.facts.push(Fact { slot, generation, is_given, .. }); }
}
fn markOver(c: Checker&, idx: i64) {
    if !c.facts[idx].is_over {
        c.facts[idx].is_over = true;
        c.over_log.push(idx);
    }
}
// After arrays were given back, only what the function was given is there for sure.
fn forgetOwn(c: Checker&) { for i in 0..c.facts.len { if !c.facts[i].is_given { markOver(c, i); } } }
// After persistent, cross-frame or host-reentrant invalidation, no handle stays valid for sure.
fn forgetAll(c: Checker&) { for i in 0..c.facts.len { markOver(c, i); } }
fn undoOver(c: Checker&, mark: i64) {
    while c.over_log.len > mark {
        let idx = c.over_log[c.over_log.len - 1];
        c.over_log.pop();
        if idx < c.facts.len { c.facts[idx].is_over = false; }
    }
}
fn applyExitMarks(c: Checker&, head: i64) {
    var node = head;
    while node >= 0 {
        let em = c.exit_marks[node];
        if em.fact < c.facts.len { markOver(c, em.fact); }
        node = em.next;
    }
}
fn cutFacts(c: Checker&, count: i64) {
    if c.facts.len > count { c.facts.resize(count); }
    for &frame in c.frames { if frame.is_left && frame.held > count { frame.held = count; } }
}

fn isWrite(step: unused::Step) -> bool { return step.opcode == wasm::OP_local_set || step.opcode == wasm::OP_local_tee; }
fn write(c: Checker&, local: u32, number: u32) {
    c.log.push(Write { local, c.locals[local] });
    c.locals[local] = number;
}
// Nothing is known any more about locals that these steps write to.
fn forgetWritten(p: const unused::Pass&, c: Checker&, first: i64, last: i64) {
    for at in first..last { if isWrite(p.steps[at]) { write(c, p.steps[at].operand, fresh(c)); } }
}
fn goBack(c: Checker&, log: i64) {
    while c.log.len > log {
        let last = c.log[c.log.len - 1];
        c.locals[last.local] = last.before;
        c.log.pop();
    }
}

// Whether the value that these steps make can be left out together with them.
fn isPlain(p: const unused::Pass&, first: i64, last: i64) -> bool {
    for step in p.steps[first..last + 1] {
        if step.opcode != wasm::OP_local_get && step.opcode != wasm::OP_i32_load && step.opcode != wasm::OP_i32_const && step.opcode != wasm::OP_i32_add { return false; }
    }
    return true;
}
fn removeSteps(c: Checker&, first: i64, last: i64) { for at in first..last + 1 { c.is_removed[at] = true; } }

// A comparison of a generation with the one in the table, which fails with an `unreachable`: the slot, the generation, and
// the steps that make the slot and the generation.
struct Comparison { slot: u32 = 0, generation: u32 = 0, slot_at: i64 = none, entry_at: i64 = none, first: i64 = 0, last: i64 = 0 }
fn comparisonAt(p: const unused::Pass&, c: const Checker&, at: i64) -> Comparison {
    let nothing = Comparison {};
    if at < 4 || at + 2 >= p.steps.len || p.steps[at + 1].opcode != wasm::OP_unreachable_ || p.steps[at + 2].opcode != wasm::OP_end || p.steps[at - 1].opcode != wasm::OP_i32_ne { return nothing; }
    let last = at - 2;
    var first = last;
    if p.steps[last].opcode == wasm::OP_i32_load { first = p.steps[last].first; } else if p.steps[last].opcode != wasm::OP_local_get { return nothing; }
    let load = first - 1;
    if load < 1 || p.steps[load].opcode != wasm::OP_i32_load || !isPlain(p, first, last) { return nothing; }
    if unused::isOtherMemory(p, p.steps[load]) { return nothing; }
    let offset = unused::offsetOf(p, p.steps[load]);
    var slot = load - 1;
    var entry = none;
    if offset == rt::entry_generation {
        if load < 4 || p.steps[load - 1].opcode != wasm::OP_local_tee || p.steps[load - 2].opcode != wasm::OP_i32_add || p.steps[load - 3].opcode != wasm::OP_i32_const ||
            unused::constantOf(p, load - 3) != rt::flat_owner_base { return nothing; }
        entry = load - 1;
        slot = load - 4;
    } else if offset != entry_offset { return nothing; }
    if p.steps[slot].opcode != wasm::OP_local_get && p.steps[slot].opcode != wasm::OP_local_tee { return nothing; }
    return Comparison { c.made[slot], c.made[last], slot, entry, first, last };
}

// Notes a jump to the end of a construct: what holds there holds here.
fn jumpTo(p: const unused::Pass&, c: Checker&, target: i64) {
    for &frame in c.frames {
        if frame.at == target {
            frame.is_left = true;
            if frame.held > c.facts.len { frame.held = c.facts.len; }
            if p.steps[frame.at].opcode != wasm::OP_loop {
                let lim = if frame.held < c.facts.len { frame.held } else { c.facts.len };
                for k in frame.over_log..c.over_log.len {
                    let idx = c.over_log[k];
                    if idx < lim && c.facts[idx].is_over {
                        if frame.exit_head < 0 || c.exit_marks[frame.exit_head].fact != idx {
                            let node = c.exit_marks.len;
                            c.exit_marks.push(ExitMark { fact: idx, next: frame.exit_head });
                            frame.exit_head = node;
                        }
                    }
                }
            }
        }
    }
}

fn addLocal(p: const unused::Pass&, c: Checker&, kind: u8) -> u32 {
    c.added.push(kind);
    return (p.kinds.len + c.added.len - 1) as! u32;
}

// Whether a step between an argument's generation and its call cannot trap, exit, release or mutate state.
fn isPureArgStep(step: unused::Step) -> bool {
    let op = step.opcode;
    return op == wasm::OP_local_get || op == wasm::OP_i32_const || op == wasm::OP_i64_const ||
        op == wasm::OP_f32_const || op == wasm::OP_f64_const;
}
fn isSafeCompareWindow(p: const unused::Pass&, first: i64, last: i64) -> bool {
    for k in first..last { if !isPureArgStep(p.steps[k]) { return false; } }
    return true;
}
fn isLocalWritten(p: const unused::Pass&, local: u32, first: i64, last: i64) -> bool {
    for k in first..last { if isWrite(p.steps[k]) && p.steps[k].operand == local { return true; } }
    return false;
}

// All remaining arguments must be saved together, but only check handles
// that have not already been proved live at the call.
fn spillArguments(c: Checker&, at: i64, base: i64, start: i64, arrays: u64) {
    var need: u64 = 0;
    for i in start..c.stack.len - base {
        if !hasArray(arrays, i) { continue; }
        let slot = c.stack[base + i].number;
        let generation = c.stack[base + i + 1].number;
        if isShown(c, slot, generation) { continue; }
        need |= (1 as u64) << (i as u32);
        show(c, slot, generation);
    }
    c.spills.push(Spill { at, start, need });
}

// Decides about the arrays that a call passes on.
fn pass(p: const unused::Pass&, c: Checker&, at: i64, arrays: u64, self_arrays: u64) {
    let count = p.steps[at].pops as i64;
    let base = c.stack.len - count;
    for param in 0..count {
        if !hasArray(arrays, param) { continue; }
        let slot = c.stack[base + param];
        let generation = c.stack[base + param + 1];
        if slot.at == none || generation.at == none {
            spillArguments(c, at, base, param, arrays);
            break;
        }
        if isShown(c, slot.number, generation.number) {
            let first = p.steps[generation.at].first;
            if isPlain(p, first, generation.at) { removeSteps(c, first, generation.at); } else { c.notes[generation.at] = Note { After.forget, 0 }; }
            continue;
        }
        if !isSafeCompareWindow(p, generation.at + 1, at) {
            spillArguments(c, at, base, param, arrays);
            break;
        }
        var local = p.steps[slot.at].operand;
        let is_stripped_param = local < p.params && local > 0 && hasArray(self_arrays, local - 1);
        if p.steps[slot.at].opcode != wasm::OP_local_get || is_stripped_param || isLocalWritten(p, local, slot.at + 1, generation.at + 1) {
            local = addLocal(p, c, wasm::VT_i32);
            c.notes[slot.at] = Note { After.keep_slot, local };
        }
        c.notes[generation.at] = Note { After.compare, local };
        show(c, slot.number, generation.number);
    }
}

// Follows the values through a body and decides what becomes of each step.
fn follow(module: const wasm::Module&, p: const unused::Pass&, c: Checker&, index: i64) {
    let count = p.steps.len;
    let imports = module.imports.len;
    c.ends.clear(); c.ends.resize(count, none);
    c.made.clear(); c.made.resize(count, 0);
    c.is_removed.clear(); c.is_removed.resize(count, false);
    c.is_known.clear(); c.is_known.resize(count, false);
    c.notes.clear(); c.notes.resize(count, Note {});
    c.locals.clear(); c.log.clear(); c.stack.clear(); c.facts.clear(); c.over_log.clear(); c.exit_marks.clear(); c.saved_over.clear(); c.saved_facts.clear(); c.frames.clear(); c.spills.clear(); c.added.clear();
    c.number = 0;
    for step, at in p.steps { if step.opcode == wasm::OP_end && step.begin >= 0 { c.ends[step.begin] = at; } }
    for _ in p.kinds { c.locals.push(fresh(c)); }
    for param in 0..p.params { if hasArray(c.arrays[index], param) { show(c, c.locals[param], c.locals[param + 1], true); } }
    var compared = Comparison {};
    var compared_end: i64 = none;
    for step, at in p.steps {
        let opcode = step.opcode;
        if opcode == wasm::OP_block || opcode == wasm::OP_loop || opcode == wasm::OP_if_ {
            if opcode == wasm::OP_if_ {
                let comparison = comparisonAt(p, c, at);
                if comparison.slot_at != none {
                    if isShown(c, comparison.slot, comparison.generation) {
                        // Only the address of the table entry stays, or a write of the slot.
                        removeSteps(c, comparison.first - 1, at + 2);
                        c.is_known[if comparison.entry_at != none { comparison.entry_at } else { comparison.slot_at }] = true;
                    } else {
                        compared = comparison;
                        compared_end = at + 2;
                    }
                }
                c.stack.pop();
            }
            if opcode == wasm::OP_loop {
                forgetWritten(p, c, at, c.ends[at]);
                for inner in p.steps[at..c.ends[at]] {
                    if inner.opcode == wasm::OP_call {
                        let is_local_release = (inner.operand == c.rt_release ||
                            (inner.operand >= imports && module.functions[inner.operand - imports].traces)) &&
                            !c.invalidates_all[imports + index];
                        if c.invalidates_all[inner.operand] && !is_local_release {
                            forgetAll(c);
                            break;
                        }
                        if c.release[inner.operand] { forgetOwn(c); }
                    } else if inner.opcode == wasm::OP_call_indirect {
                        let sig = inner.operand as i64;
                        if c.table_invalidates_sig[sig] {
                            forgetAll(c);
                            break;
                        }
                        if c.table_releases_sig[sig] { forgetOwn(c); }
                    }
                }
            }
            c.frames.push(Frame { at: at, height: c.stack.len, facts: c.facts.len, log: c.log.len, over_log: c.over_log.len, held: 0x7fffffff, .. });
            continue;
        }
        if opcode == wasm::OP_else_ {
            let fi = c.frames.len - 1;
            let frame_facts = c.frames[fi].facts;
            let frame_over = c.frames[fi].over_log;
            let frame_log = c.frames[fi].log;
            let frame_height = c.frames[fi].height;
            let frame_left = c.frames[fi].is_left;
            let before = p.steps[at - 1].opcode;
            let then_dead = before == wasm::OP_br || before == wasm::OP_return_ || before == wasm::OP_unreachable_ || before == wasm::OP_br_table;
            c.frames[fi].then_dead = then_dead;
            c.frames[fi].then_over_start = c.saved_over.len;
            if !then_dead {
                for k in frame_over..c.over_log.len {
                    let idx = c.over_log[k];
                    if idx < frame_facts && c.facts[idx].is_over { c.saved_over.push(idx); }
                }
            }
            c.frames[fi].then_over_end = c.saved_over.len;
            c.frames[fi].then_new_start = c.saved_facts.len;
            if !then_dead && !frame_left {
                for k in frame_facts..c.facts.len {
                    if !c.facts[k].is_over { c.saved_facts.push(c.facts[k]); }
                }
            }
            c.frames[fi].then_new_end = c.saved_facts.len;
            goBack(c, frame_log);
            cutFacts(c, frame_facts);
            undoOver(c, frame_over);
            c.stack.resize(frame_height);
            continue;
        }
        if opcode == wasm::OP_end {
            if step.begin < 0 { continue; }
            let frame = c.frames[c.frames.len - 1];
            c.frames.pop();
            let before = p.steps[at - 1].opcode;
            let begin = p.steps[frame.at];
            let is_dead = before == wasm::OP_br || before == wasm::OP_return_ || before == wasm::OP_unreachable_ || before == wasm::OP_br_table;
            if begin.opcode == wasm::OP_if_ && !begin.has_else && !frame.is_left && is_dead {
                goBack(c, frame.log);
                cutFacts(c, frame.facts);
                undoOver(c, frame.over_log);
            } else if begin.opcode == wasm::OP_if_ && begin.has_else {
                let else_dead = is_dead;
                if frame.then_dead && !else_dead && !frame.is_left {
                    // Only `else` reaches `OP_end`: keep `else`'s locals and facts intact.
                } else {
                    forgetWritten(p, c, frame.at, at);
                    if frame.then_dead && else_dead {
                        cutFacts(c, frame.facts);
                        if frame.is_left { applyExitMarks(c, frame.exit_head); }
                    } else if !frame.then_dead && else_dead && !frame.is_left {
                        cutFacts(c, frame.facts);
                        undoOver(c, frame.over_log);
                        for k in frame.then_over_start..frame.then_over_end { markOver(c, c.saved_over[k]); }
                        for k in frame.then_new_start..frame.then_new_end {
                            let f = c.saved_facts[k];
                            show(c, f.slot, f.generation, f.is_given);
                        }
                    } else {
                        var both: Fact[>..<] = [];
                        if !frame.then_dead && !else_dead && !frame.is_left {
                            for k in frame.then_new_start..frame.then_new_end {
                                let tf = c.saved_facts[k];
                                if isShown(c, tf.slot, tf.generation) { both.push(tf); }
                            }
                        }
                        cutFacts(c, frame.facts);
                        if else_dead && frame.is_left { undoOver(c, frame.over_log); }
                        for k in frame.then_over_start..frame.then_over_end { markOver(c, c.saved_over[k]); }
                        applyExitMarks(c, frame.exit_head);
                        for bf in both { show(c, bf.slot, bf.generation, bf.is_given); }
                    }
                }
                c.saved_over.resize(frame.then_over_start);
                c.saved_facts.resize(frame.then_new_start);
            } else {
                if begin.opcode != wasm::OP_loop { forgetWritten(p, c, frame.at, at); }
                if begin.opcode == wasm::OP_if_ {
                    cutFacts(c, frame.facts);
                    applyExitMarks(c, frame.exit_head);
                } else if begin.opcode == wasm::OP_block {
                    if frame.held < c.facts.len { cutFacts(c, frame.held); }
                    applyExitMarks(c, frame.exit_head);
                }
            }
            c.stack.resize(frame.height);
            for _ in 0..step.pushes { c.stack.push(Value { fresh(c), if step.pushes == 1 { at } else { none } }); }
            if at == compared_end { show(c, compared.slot, compared.generation); }
            continue;
        }
        if opcode == wasm::OP_br || opcode == wasm::OP_br_if { jumpTo(p, c, step.target); }
        if opcode == wasm::OP_br_table { for i in 0..unused::tableLength(p, step) { jumpTo(p, c, p.targets[step.operand as i64 + i]); } }
        if opcode == wasm::OP_local_get {
            c.made[at] = c.locals[step.operand];
            c.stack.push(Value { c.made[at], at });
            continue;
        }
        if isWrite(step) {
            let value = c.stack[c.stack.len - 1];
            write(c, step.operand, value.number);
            c.made[at] = value.number;
            c.stack.pop();
            if opcode == wasm::OP_local_tee { c.stack.push(Value { value.number, at }); }
            continue;
        }
        if opcode == wasm::OP_call {
            if step.operand >= imports && c.arrays[step.operand - imports] != 0 { pass(p, c, at, c.arrays[step.operand - imports], c.arrays[index]); }
            let is_local_release = (step.operand == c.rt_release ||
                (step.operand >= imports && module.functions[step.operand - imports].traces)) &&
                !c.invalidates_all[imports + index];
            if c.invalidates_all[step.operand] && !is_local_release { forgetAll(c); }
            else if c.release[step.operand] { forgetOwn(c); }
            if step.operand == c.check {
                let slot = c.stack[c.stack.len - 2];
                let generation = c.stack[c.stack.len - 1];
                if isShown(c, slot.number, generation.number) && generation.at != none {
                    let first = p.steps[generation.at].first;
                    if isPlain(p, first, generation.at) { removeSteps(c, first, generation.at); } else { c.notes[generation.at] = Note { After.forget, 0 }; }
                    c.is_known[at] = true;
                } else { show(c, slot.number, generation.number); }
            }
        } else if opcode == wasm::OP_call_indirect {
            let sig = step.operand as i64;
            if c.table_invalidates_sig[sig] { forgetAll(c); }
            else if c.table_releases_sig[sig] { forgetOwn(c); }
        }
        c.stack.resize(c.stack.len - step.pops as i64);
        for _ in 0..step.pushes {
            let number = fresh(c);
            c.made[at] = number;
            c.stack.push(Value { number, if step.pushes == 1 { at } else { none } });
        }
        if opcode == wasm::OP_call && c.opens[step.operand] {
            let first = c.stack.len - step.pushes as i64;
            show(c, c.stack[first].number, c.stack[first + 1].number);
        }
    }
}

fn load(out: u8[>..<]&, offset: u32) {
    wasm::byte(out, wasm::OP_i32_load);
    wasm::byte(out, 2);
    wasm::uleb(out, offset);
}
// Writes the comparison of a generation on the stack with the one of a slot.
fn compare(out: u8[>..<]&, slot: u32) {
    if wasm::trustOwners() { wasm::byte(out, wasm::OP_drop); return; }
    wasm::localOp(out, wasm::OP_local_get, slot);
    load(out, entry_offset);
    wasm::byte(out, wasm::OP_i32_ne);
    wasm::byte(out, wasm::OP_if_);
    wasm::byte(out, 0x40);
    wasm::byte(out, wasm::OP_unreachable_);
    wasm::byte(out, wasm::OP_end);
}

fn placeOf(c: const Checker&, local: u32) -> u32 { return if (local as i64) < c.params { c.places[local] } else { c.kept + local - c.params as! u32 }; }

// Writes a call whose arguments from `spill.start` on wait in locals until all are there.
fn callSpilled(module: const wasm::Module&, p: const unused::Pass&, c: Checker&, step: unused::Step, spill: Spill) {
    let called = step.operand as i64 - module.imports.len;
    let arrays = c.arrays[called];
    let kinds = wasm::types(module, module.signatures[module.functions[called].signature].params);
    var places: u32[>..<] = [];
    places.resize(kinds.len, 0);
    var i = kinds.len;
    while i > spill.start {
        i -= 1;
        places[i] = addLocal(p, c, kinds[i]);
        wasm::localOp(c.code, wasm::OP_local_set, placeOf(c, places[i]));
    }
    i = spill.start;
    while i < kinds.len {
        wasm::localOp(c.code, wasm::OP_local_get, placeOf(c, places[i]));
        if hasArray(arrays, i) {
            if hasArray(spill.need, i) {
                wasm::localOp(c.code, wasm::OP_local_get, placeOf(c, places[i + 1]));
                compare(c.code, placeOf(c, places[i]));
            }
            i += 1;
        }
        i += 1;
    }
}

// Writes the body anew. Generations that the function is not given any more are read from the table.
fn change(module: const wasm::Module&, p: const unused::Pass&, c: Checker&, index: i64) {
    let arrays = c.arrays[index];
    c.code.clear();
    c.places.clear();
    var is_written: bool[>..<] = [];
    is_written.resize(p.kinds.len, false);
    for step in p.steps { if isWrite(step) { is_written[step.operand] = true; } }
    var place: u32 = 0;
    for param in 0..p.params { if param > 0 && hasArray(arrays, param - 1) { c.places.push(no_local); } else { c.places.push(place); place += 1; } }
    c.kept = place;
    c.params = p.params;
    for param in 1..p.params {
        if !hasArray(arrays, param - 1) || (!is_written[param] && !is_written[param - 1]) { continue; }
        c.places[param] = placeOf(c, addLocal(p, c, wasm::VT_i32));
        if wasm::trustOwners() && !c.has_free_persistent {
            wasm::byte(c.code, wasm::OP_i32_const);
            wasm::sleb(c.code, 1);
        } else {
            wasm::localOp(c.code, wasm::OP_local_get, c.places[param - 1]);
            load(c.code, entry_offset);
        }
        wasm::localOp(c.code, wasm::OP_local_set, c.places[param]);
    }
    var spill: i64 = 0;
    for step, at in p.steps {
        if c.is_removed[at] || (step.opcode == wasm::OP_nop && c.notes[at].after == After.nothing) {
            continue;
        }
        if step.opcode == wasm::OP_call && c.is_known[at] {
            wasm::byte(c.code, wasm::OP_i32_const);
            wasm::sleb(c.code, rt::flat_owner_base as i64);
            wasm::byte(c.code, wasm::OP_i32_add);
        } else if step.opcode == wasm::OP_local_get || isWrite(step) {
            // A comparison that is left out needs the value on the stack no more.
            if c.is_known[at] && step.opcode == wasm::OP_local_get { continue; }
            let local = placeOf(c, step.operand);
            if local == no_local {
                if wasm::trustOwners() && !c.has_free_persistent {
                    wasm::byte(c.code, wasm::OP_i32_const);
                    wasm::sleb(c.code, 1);
                } else {
                    wasm::localOp(c.code, wasm::OP_local_get, c.places[step.operand as i64 - 1]);
                    load(c.code, entry_offset);
                }
            } else { wasm::localOp(c.code, if c.is_known[at] { wasm::OP_local_set } else { step.opcode }, local); }
        } else {
            if spill < c.spills.len && c.spills[spill].at == at {
                callSpilled(module, p, c, step, c.spills[spill]);
                spill += 1;
            }
            c.code.append(p.code[step.at..step.end]);
        }
        let note = c.notes[at];
        match note.after {
            nothing => {},
            forget => { wasm::byte(c.code, wasm::OP_drop); },
            keep_slot => { wasm::localOp(c.code, wasm::OP_local_tee, placeOf(c, note.local)); },
            compare => { compare(c.code, placeOf(c, note.local)); },
        }
    }
    c.out.clear();
    wasm::uleb(c.out, (p.kinds.len - p.params + c.added.len) as! u64);
    for kind in p.kinds[p.params..] { wasm::byte(c.out, 1); wasm::byte(c.out, kind); }
    for kind in c.added { wasm::byte(c.out, 1); wasm::byte(c.out, kind); }
    c.out.append(c.code[..]);
}

fn isNamed(module: const wasm::Module&, function: i64, name: const u8[:]) -> bool {
    return function < module.names.len && module.names[function].present && wasm::text(module, module.names[function].text) == name;
}

fn isSafeImport(module: const wasm::Module&, index: i64) -> bool {
    let imp = module.imports[index];
    let from = wasm::text(module, imp.module);
    let member = wasm::text(module, imp.name);
    if wasm::trustOwners() && from.len >= 10 && from[..10] == "squid:host" { return true; }
    return (from == "squid:debug" && member == "trace") || (from == "squid:par" && member == "dispatch");
}

struct MarkFrame { at: i64, before: u64, alt: u64 }

// Whether a readable body performs a cross-frame release or writes owner_top directly.
// Releases whose mark is proven to come from `global.get owner_top` in this body only free newer slots.
fn invalidatesLocally(module: const wasm::Module&, p: const unused::Pass&, c: const Checker&) -> bool {
    let imports = module.imports.len;
    let owner_top = p.next_array;
    let dead_live: u64 = 0xffffffffffffffff;
    var state: u8[>..<] = [];
    state.resize(p.kinds.len, 0);
    for param in 0..p.params { state[param] = 2; }
    var needs_mark = false;
    for step, at in p.steps {
        if step.opcode == wasm::OP_global_set && owner_top != unused::no_global && step.operand == owner_top { return true; }
        if step.opcode == wasm::OP_call && (step.operand == c.rt_release || step.operand == c.rt_compact ||
            (step.operand >= imports && module.functions[step.operand - imports].traces)) { needs_mark = true; }
        if !isWrite(step) { continue; }
        let is_top = owner_top != unused::no_global && at > 0 &&
            p.steps[at - 1].opcode == wasm::OP_global_get && p.steps[at - 1].operand == owner_top;
        if is_top {
            if state[step.operand] == 0 { state[step.operand] = 1; }
        } else {
            state[step.operand] = 2;
        }
    }
    if !needs_mark { return false; }
    var bit_of: i8[>..<] = [];
    bit_of.resize(p.kinds.len, -1);
    var next_bit: i8 = 0;
    for local in p.params..p.kinds.len {
        if state[local] == 1 && next_bit < 64 {
            bit_of[local] = next_bit;
            next_bit += 1;
        }
    }
    var live: u64 = 0;
    var frames: MarkFrame[>..<] = [];
    for step, at in p.steps {
        let opcode = step.opcode;
        if opcode == wasm::OP_block || opcode == wasm::OP_loop || opcode == wasm::OP_if_ {
            frames.push(MarkFrame { at: at, before: live, alt: if opcode == wasm::OP_block || opcode == wasm::OP_if_ { dead_live } else { live } });
            continue;
        }
        if opcode == wasm::OP_else_ {
            frames[frames.len - 1].alt &= live;
            live = frames[frames.len - 1].before;
            continue;
        }
        if opcode == wasm::OP_end {
            if step.begin < 0 { continue; }
            let frame = frames[frames.len - 1];
            frames.pop();
            let begin = p.steps[frame.at];
            if begin.opcode == wasm::OP_if_ {
                live = if begin.has_else { live & frame.alt } else { frame.before };
            } else if begin.opcode == wasm::OP_block {
                live = live & frame.alt;
            }
            continue;
        }
        if opcode == wasm::OP_br || opcode == wasm::OP_br_if {
            for &frame in frames {
                if frame.at == step.target && (p.steps[frame.at].opcode == wasm::OP_block || p.steps[frame.at].opcode == wasm::OP_if_) {
                    frame.alt &= live;
                }
            }
            if opcode == wasm::OP_br { live = dead_live; }
            continue;
        }
        if opcode == wasm::OP_br_table {
            for i in 0..unused::tableLength(p, step) {
                let target = p.targets[step.operand + i];
                for &frame in frames {
                    if frame.at == target && (p.steps[frame.at].opcode == wasm::OP_block || p.steps[frame.at].opcode == wasm::OP_if_) {
                        frame.alt &= live;
                    }
                }
            }
            live = dead_live;
            continue;
        }
        if opcode == wasm::OP_return_ || opcode == wasm::OP_unreachable_ {
            live = dead_live;
            continue;
        }
        if isWrite(step) {
            let bit = bit_of[step.operand];
            if bit >= 0 { live |= (1 as u64) << (bit as u32); }
            continue;
        }
        if opcode != wasm::OP_call { continue; }
        let called = step.operand;
        if called == c.rt_release {
            let local_mark = at > 0 && (p.steps[at - 1].opcode == wasm::OP_local_get || p.steps[at - 1].opcode == wasm::OP_local_tee) &&
                bit_of[p.steps[at - 1].operand] >= 0 && ((live >> (bit_of[p.steps[at - 1].operand] as u32)) & 1) != 0;
            let direct_mark = owner_top != unused::no_global && at > 0 &&
                p.steps[at - 1].opcode == wasm::OP_global_get && p.steps[at - 1].operand == owner_top;
            if !local_mark && !direct_mark { return true; }
            continue;
        }
        if called == c.rt_compact {
            let local_mark = step.pops == 4 && at >= 2 && isPureArgStep(p.steps[at - 1]) &&
                p.steps[at - 2].opcode == wasm::OP_local_get &&
                bit_of[p.steps[at - 2].operand] >= 0 && ((live >> (bit_of[p.steps[at - 2].operand] as u32)) & 1) != 0;
            if !local_mark { return true; }
            continue;
        }
        if called >= imports && module.functions[called - imports].traces {
            let local_mark = step.pops == 3 && at >= 2 && isPureArgStep(p.steps[at - 1]) &&
                p.steps[at - 2].opcode == wasm::OP_local_get &&
                bit_of[p.steps[at - 2].operand] >= 0 && ((live >> (bit_of[p.steps[at - 2].operand] as u32)) & 1) != 0;
            if !local_mark { return true; }
            continue;
        }
    }
    return false;
}

// Finds the functions whose parameters change: those that only calls lead to, all in bodies that can be read.
fn choose(module: const wasm::Module&, p: unused::Pass&, c: Checker&) -> bool {
    let imports = module.imports.len;
    for function in module.functions { c.arrays.push(function.arrays); }
    for item in module.exports { if item.kind == wasm::EXPORT_function && item.index >= imports { c.arrays[item.index - imports] = 0; } }
    for called in module.table { if called >= imports { c.arrays[called - imports] = 0; } }
    if module.has_start && module.start >= imports { c.arrays[module.start - imports] = 0; }
    if !findReleases(module, p, c) { return false; }
    var has_any = false;
    for index in 0..module.functions.len {
        if c.invalidates_all[imports + index] { c.arrays[index] = 0; }
        if c.arrays[index] != 0 { has_any = true; }
    }
    return has_any;
}

// The full reader can decline a body (for example, one with tail calls).
// Still account for every call, even in unreachable code. No local mark
// proofs or signature changes are safe across such a call.
fn readCalls(module: const wasm::Module&, p: unused::Pass&, index: i64, protected: bool) -> bool {
    let code = wasm::text(module, module.functions[index].body);
    let total = module.imports.len + module.functions.len;
    var at: i64 = 0;
    let groups, valid_groups = wasm::codeU32(code, at);
    if !valid_groups { return false; }
    for _ in 0..(groups as i64) {
        let _, valid = wasm::codeU32(code, at);
        if !valid || at >= code.len { return false; }
        at += 1;
    }
    while at < code.len {
        let opcode = code[at];
        at += 1;
        var place = at;
        if !wasm::skipCodeOperand(code, at, opcode) { return false; }
        if opcode == wasm::OP_call || opcode == wasm::OP_return_call {
            let called, valid = wasm::codeU32(code, place);
            if !valid || called >= total { return false; }
            p.called.push(called);
        } else if opcode == wasm::OP_call_indirect || opcode == wasm::OP_return_call_indirect {
            let sig, valid = wasm::codeU32(code, place);
            if !valid || sig >= module.signatures.len { return false; }
            p.called.push(unused::indirect + sig);
        } else if !protected && opcode == wasm::OP_global_set && p.next_array != unused::no_global {
            let glob, valid = wasm::codeU32(code, place);
            if !valid { return false; }
            if glob == p.next_array { p.summaries[index].invalidates = true; }
        }
    }
    p.summaries[index].end = p.called.len;
    return true;
}

struct Edge { caller: u32, next: u32 }
root struct Callers {
    heads: u32[>..<] = [],
    edges: Edge[>..<] = []
}
fn depend(graph: Callers&, caller: i64, target: i64) {
    graph.edges.push(Edge { caller as! u32, graph.heads[target] });
    graph.heads[target] = graph.edges.len as! u32;
}

// Fallback call/invalidation scanner writing into caller-provided `called_out`.
// Returns `(ok, invalidates)`.
fn readCallsOnly(module: const wasm::Module&, p: const unused::Pass&, index: i64, protected: bool, called_out: u32[>..<]&) -> bool, bool {
    called_out.clear();
    let code = wasm::text(module, module.functions[index].body);
    let total = module.imports.len + module.functions.len;
    var invalidates = false;
    var at: i64 = 0;
    let groups, valid_groups = wasm::codeU32(code, at);
    if !valid_groups { return false, false; }
    for _ in 0..(groups as i64) {
        let _, valid = wasm::codeU32(code, at);
        if !valid || at >= code.len { return false, false; }
        at += 1;
    }
    while at < code.len {
        let opcode = code[at];
        at += 1;
        var place = at;
        if !wasm::skipCodeOperand(code, at, opcode) { return false, false; }
        if opcode == wasm::OP_call || opcode == wasm::OP_return_call {
            let called, valid = wasm::codeU32(code, place);
            if !valid || called >= total { return false, false; }
            called_out.push(called);
        } else if opcode == wasm::OP_call_indirect || opcode == wasm::OP_return_call_indirect {
            let sig, valid = wasm::codeU32(code, place);
            if !valid || sig >= module.signatures.len { return false, false; }
            called_out.push(unused::indirect + sig);
        } else if !protected && opcode == wasm::OP_global_set && p.next_array != unused::no_global {
            let glob, valid = wasm::codeU32(code, place);
            if !valid { return false, false; }
            if glob == p.next_array { invalidates = true; }
        }
    }
    return true, invalidates;
}

// Per-function release/effect analysis for parallel workers.
// Returns whether it can be read at all, whether to the last step, what it does, and whether it invalidates.
fn analyzeReleaseOne(module: const wasm::Module&, p: unused::Pass&, c: const Checker&, index: i64, called_out: u32[>..<]&, globals_out: u32[>..<]&) -> bool, bool, unused::Does, bool {
    let id = module.imports.len + index;
    let protected = c.invalidates_all[id] || c.opens[id] || id == c.par_enter;
    let readable = unused::read(module, p, index);
    if readable {
        let made = unused::summarizeOnly(module, p, true, called_out, globals_out);
        let inv = if !protected { invalidatesLocally(module, p, c) } else { false };
        return true, true, made, inv;
    }
    globals_out.clear();
    let ok, inv = readCallsOnly(module, p, index, protected, called_out);
    return ok, false, unused::Does { acts: true, writes_memory: true, touches_table: true }, inv;
}

fn findReleasesInit(module: const wasm::Module&, p: unused::Pass&, c: Checker&) {
    let imports = module.imports.len;
    let total = imports + module.functions.len;
    unused::addSummaries(module, p);
    c.arrays.resize(module.functions.len, 0);
    for i in 0..total {
        // Everything but these leaves the entries of older arrays alone, apart from their place and length.
        let is_rel = isNamed(module, i, "runtime.release");
        let is_free_p = isNamed(module, i, "runtime.free_persistent");
        let is_reset = isNamed(module, i, "runtime.reset");
        let is_undo = isNamed(module, i, "runtime.undo_rewind");
        let is_par_close = isNamed(module, i, "runtime.par_close");
        let is_compact = isNamed(module, i, "runtime.compact_small_array");
        c.release.push(is_rel || is_free_p || is_reset || is_par_close ||
            isNamed(module, i, "runtime.detach_temp_slot") || isNamed(module, i, "runtime.take_array") ||
            is_compact || is_undo ||
            (i >= imports && module.functions[i - imports].traces));
        c.invalidates_all.push(is_rel || is_compact || is_free_p || is_reset || is_undo || is_par_close || (i < imports && !isSafeImport(module, i)));
        c.opens.push(isNamed(module, i, "runtime.open") || isNamed(module, i, "runtime.open_heap") || isNamed(module, i, "runtime.open_array") || isNamed(module, i, "runtime.open_filled") || isNamed(module, i, "runtime.create_empty"));
        if isNamed(module, i, "runtime.par_enter") { c.par_enter = i as! u32; }
        if is_free_p { c.has_free_persistent = true; }
        if is_rel { c.rt_release = i as! u32; }
        if is_compact { c.rt_compact = i as! u32; }
        if isNamed(module, i, "runtime.check") { c.check = i as! u32; }
    }
    c.table_releases_sig.resize(module.signatures.len, false);
}

fn findReleasesPropagate(module: const wasm::Module&, p: const unused::Pass&, c: Checker&) {
    let imports = module.imports.len;
    let total = imports + module.functions.len;
    // A table entry invalidates its signature, which in turn invalidates
    // indirect callers. A local release only affects that signature directly.
    var graph = Callers {};
    graph.heads.resize(total + module.signatures.len, 0);
    for called in module.table {
        let sig = if called < imports { module.imports[called].signature } else { module.functions[called - imports].signature };
        depend(graph, total + sig, called);
        if c.release[called] { c.table_releases_sig[sig] = true; }
    }
    for function, index in module.functions {
        if function.body.len == 0 { continue; }
        let id = imports + index;
        let protected = c.invalidates_all[id] || c.opens[id] || id == c.par_enter;
        let summary = p.summaries[index];
        if !summary.readable { c.arrays[index] = 0; }
        if summary.invalidates { c.invalidates_all[id] = true; }
        for target in p.called[summary.first..summary.end] {
            let called = unused::nodeOf(module, target);
            if !summary.readable && called >= imports && called < total { c.arrays[called - imports] = 0; }
            if protected || summary.invalidates { continue; }
            // The local proof above accounts for these calls individually.
            if summary.readable && (called == c.rt_release || called == c.rt_compact ||
                (called >= imports && called < total && module.functions[called - imports].traces)) { continue; }
            depend(graph, id, called);
        }
    }
    // Each newly invalidating function or signature enters the queue once.
    c.invalidates_all.resize(graph.heads.len, false);
    var waiting: u32[>..<] = [];
    for invalidates, id in c.invalidates_all {
        if invalidates { waiting.push(id as! u32); }
    }
    var next: i64 = 0;
    while next < waiting.len {
        var link = graph.heads[waiting[next]];
        next += 1;
        while link != 0 {
            let edge = graph.edges[link - 1];
            link = edge.next;
            if c.invalidates_all[edge.caller] { continue; }
            c.invalidates_all[edge.caller] = true;
            waiting.push(edge.caller);
        }
    }
    c.table_invalidates_sig.append(c.invalidates_all[total..]);
    c.invalidates_all.resize(total);
}

// Finds what may give arrays back that its caller has. Returns false for a module with code that this cannot read.
fn findReleases(module: const wasm::Module&, p: unused::Pass&, c: Checker&) -> bool {
    let imports = module.imports.len;
    findReleasesInit(module, p, c);
    // remembered can replace bodies before sure runs. Reuse local proofs
    // for unchanged bodies, but rebuild reachability so removed edges and
    // cycles that lost their last invalidating call can become safe again.
    for function, index in module.functions {
        if function.body.len == 0 { continue; }
        let id = imports + index;
        let protected = c.invalidates_all[id] || c.opens[id] || id == c.par_enter;
        if !p.summaries[index].checked_releases || !unused::current(p, index, function.body) {
            let readable = unused::read(module, p, index);
            unused::summarize(module, p, index, readable);
            if readable {
                if !protected { p.summaries[index].invalidates = invalidatesLocally(module, p, c); }
            } else if !readCalls(module, p, index, protected) {
                return false;
            }
            p.summaries[index].checked_releases = true;
        }
    }
    findReleasesPropagate(module, p, c);
    return true;
}

fn chooseInit(module: const wasm::Module&, c: Checker&) {
    let imports = module.imports.len;
    for function in module.functions { c.arrays.push(function.arrays); }
    for item in module.exports { if item.kind == wasm::EXPORT_function && item.index >= imports { c.arrays[item.index - imports] = 0; } }
    for called in module.table { if called >= imports { c.arrays[called - imports] = 0; } }
    if module.has_start && module.start >= imports { c.arrays[module.start - imports] = 0; }
}

fn chooseFinish(module: const wasm::Module&, c: Checker&) -> bool {
    let imports = module.imports.len;
    var has_any = false;
    for index in 0..module.functions.len {
        if c.invalidates_all[imports + index] { c.arrays[index] = 0; }
        if c.arrays[index] != 0 { has_any = true; }
    }
    return has_any;
}

// Rewrites one function body into `c.out`. Returns true iff `c.out` differs from the existing body bytes.
fn rewriteFunction(module: const wasm::Module&, p: unused::Pass&, c: Checker&, index: i64) -> bool {
    let body = module.functions[index].body;
    if body.len == 0 || !unused::read(module, p, index) { return false; }
    follow(module, p, c, index);
    change(module, p, c, index);
    return c.out[..] != wasm::text(module, body);
}

fn applySignatures(module: wasm::Module&, c: const Checker&) {
    for index in 0..module.functions.len {
        if c.arrays[index] == 0 { continue; }
        let signature = module.signatures[module.functions[index].signature];
        let old_arrays = module.functions[index].arrays;
        let old_fixed = module.functions[index].fixed_arrays;
        var new_arrays: u64 = 0;
        var new_fixed: u64 = 0;
        var params: u8[>..<] = [];
        for param in 0..signature.params.len {
            if param == 0 || !hasArray(c.arrays[index], param - 1) {
                let dst = params.len;
                if dst < 64 && param < 64 {
                    if ((old_arrays >> (param as u32)) & 1) != 0 { new_arrays |= (1 as u64) << (dst as u32); }
                    if ((old_fixed >> (param as u32)) & 1) != 0 { new_fixed |= (1 as u64) << (dst as u32); }
                }
                params.push(module.types[signature.params.start + param]);
            }
        }
        var results: u8[>..<] = [];
        results.append(wasm::types(module, signature.results));
        module.functions[index].signature = wasm::signature(module, params[..], results[..]);
        module.functions[index].arrays = new_arrays;
        module.functions[index].fixed_arrays = new_fixed;
    }
}

fn run(module: wasm::Module&, p: unused::Pass&) {
    if rt::flatOwners() == 0 { return; }
    var c = Checker {};
    if !choose(module, p, c) { return; }
    var bodies: wasm::Range[>..<] = [];
    for index in 0..module.functions.len {
        bodies.push(module.functions[index].body);
        if rewriteFunction(module, p, c, index) { bodies[index] = wasm::own(module, c.out[..]); }
    }
    for index in 0..module.functions.len { module.functions[index].body = bodies[index]; }
    applySignatures(module, c);
}
