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
struct Frame {
    at: i64,
    // Where the stack, the facts and the log of the locals were at its beginning.
    height: i64,
    facts: i64,
    log: i64,
    // The facts that hold at each jump to its end.
    held: i64,
    is_left: bool = false
}
struct Write { local: u32, before: u32 }
// What to write after a step, besides the step itself.
enum After { nothing, forget, keep_slot, compare }
struct Note { after: After = After.nothing, local: u32 = 0 }
// A call with arguments that come from one step together: its arguments from `start` on wait in locals.
struct Spill { at: i64, start: i64 }

root struct Checker {
    // For each function: the first words of the arrays among its parameters, if its callers check them.
    arrays: u64[>..<] = [],
    release: bool[>..<] = [],
    opens: bool[>..<] = [],
    check: u32 = no_local,
    ends: i64[>..<] = [],
    locals: u32[>..<] = [],
    log: Write[>..<] = [],
    stack: Value[>..<] = [],
    facts: Fact[>..<] = [],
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
// After arrays were given back, only what the function was given is there for sure.
fn forgetOwn(c: Checker&) { for &fact in c.facts { if !fact.is_given { fact.is_over = true; } } }
fn cutFacts(c: Checker&, count: i64) {
    if c.facts.len > count { c.facts.resize(count); }
    for &frame in c.frames { if frame.held > count { frame.held = count; } }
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

// The offset of a load follows its alignment.
fn offsetOf(p: const unused::Pass&, step: unused::Step) -> u32 {
    var place = step.at + 2;
    let offset, _ = wasm::codeU32(p.code[..], place);
    return offset;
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
    let offset = offsetOf(p, p.steps[load]);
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
fn jumpTo(c: Checker&, target: i64) {
    for &frame in c.frames { if frame.at == target { frame.is_left = true; if frame.held > c.facts.len { frame.held = c.facts.len; } } }
}

fn addLocal(p: const unused::Pass&, c: Checker&, kind: u8) -> u32 {
    c.added.push(kind);
    return (p.kinds.len + c.added.len - 1) as! u32;
}

// Decides about the arrays that a call passes on.
fn pass(p: const unused::Pass&, c: Checker&, at: i64, arrays: u64) {
    let count = p.steps[at].pops as i64;
    let base = c.stack.len - count;
    for param in 0..count {
        if hasArray(arrays, param) && (c.stack[base + param].at == none || c.stack[base + param + 1].at == none) {
            c.spills.push(Spill { at, param });
            for later in param..count { if hasArray(arrays, later) { show(c, c.stack[base + later].number, c.stack[base + later + 1].number); } }
            break;
        }
        if !hasArray(arrays, param) { continue; }
        let slot = c.stack[base + param];
        let generation = c.stack[base + param + 1];
        if isShown(c, slot.number, generation.number) {
            let first = p.steps[generation.at].first;
            if isPlain(p, first, generation.at) { removeSteps(c, first, generation.at); } else { c.notes[generation.at] = Note { After.forget, 0 }; }
            continue;
        }
        var local = p.steps[slot.at].operand;
        if p.steps[slot.at].opcode != wasm::OP_local_get || c.locals[local] != slot.number {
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
    c.locals.clear(); c.log.clear(); c.stack.clear(); c.facts.clear(); c.frames.clear(); c.spills.clear(); c.added.clear();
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
                for inner in p.steps[at..c.ends[at]] { if inner.opcode == wasm::OP_call && c.release[inner.operand] { forgetOwn(c); break; } }
            }
            c.frames.push(Frame { at: at, height: c.stack.len, facts: c.facts.len, log: c.log.len, held: 0x7fffffff, .. });
            continue;
        }
        if opcode == wasm::OP_else_ {
            let frame = c.frames[c.frames.len - 1];
            goBack(c, frame.log);
            cutFacts(c, frame.facts);
            c.stack.resize(frame.height);
            continue;
        }
        if opcode == wasm::OP_end {
            if step.begin < 0 { continue; }
            let frame = c.frames[c.frames.len - 1];
            c.frames.pop();
            let before = p.steps[at - 1].opcode;
            let begin = p.steps[frame.at];
            let is_dead = before == wasm::OP_br || before == wasm::OP_return_ || before == wasm::OP_unreachable_ || before == wasm::OP_br_table;
            if begin.opcode == wasm::OP_if_ && !begin.has_else && !frame.is_left && is_dead { goBack(c, frame.log); }
            else if begin.opcode != wasm::OP_loop { forgetWritten(p, c, frame.at, at); }
            if begin.opcode == wasm::OP_if_ { cutFacts(c, frame.facts); }
            else if begin.opcode == wasm::OP_block && frame.held < c.facts.len { cutFacts(c, frame.held); }
            c.stack.resize(frame.height);
            for _ in 0..step.pushes { c.stack.push(Value { fresh(c), if step.pushes == 1 { at } else { none } }); }
            if at == compared_end { show(c, compared.slot, compared.generation); }
            continue;
        }
        if opcode == wasm::OP_br || opcode == wasm::OP_br_if { jumpTo(c, step.target); }
        if opcode == wasm::OP_br_table { for i in 0..unused::tableLength(p, step) { jumpTo(c, p.targets[step.operand as i64 + i]); } }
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
            if c.release[step.operand] { forgetOwn(c); }
            if step.operand as i64 >= imports && c.arrays[step.operand as i64 - imports] != 0 { pass(p, c, at, c.arrays[step.operand as i64 - imports]); }
            if step.operand == c.check {
                let slot = c.stack[c.stack.len - 2];
                let generation = c.stack[c.stack.len - 1];
                if isShown(c, slot.number, generation.number) && generation.at != none {
                    let first = p.steps[generation.at].first;
                    if isPlain(p, first, generation.at) { removeSteps(c, first, generation.at); } else { c.notes[generation.at] = Note { After.forget, 0 }; }
                    c.is_known[at] = true;
                } else { show(c, slot.number, generation.number); }
            }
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
            wasm::localOp(c.code, wasm::OP_local_get, placeOf(c, places[i + 1]));
            compare(c.code, placeOf(c, places[i]));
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
        wasm::localOp(c.code, wasm::OP_local_get, c.places[param - 1]);
        load(c.code, entry_offset);
        wasm::localOp(c.code, wasm::OP_local_set, c.places[param]);
    }
    var spill: i64 = 0;
    for step, at in p.steps {
        if c.is_removed[at] {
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
                wasm::localOp(c.code, wasm::OP_local_get, c.places[step.operand as i64 - 1]);
                load(c.code, entry_offset);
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

// Finds the functions whose parameters change: those that only calls lead to, all in bodies that can be read.
fn choose(module: const wasm::Module&, p: unused::Pass&, c: Checker&) -> bool {
    let imports = module.imports.len;
    for function in module.functions { c.arrays.push(function.arrays); }
    for item in module.exports { if item.kind == wasm::EXPORT_function && item.index as i64 >= imports { c.arrays[item.index as i64 - imports] = 0; } }
    for called in module.table { if called as i64 >= imports { c.arrays[called as i64 - imports] = 0; } }
    if module.has_start && module.start as i64 >= imports { c.arrays[module.start as i64 - imports] = 0; }
    for i in 0..imports + module.functions.len {
        // Everything but these leaves the entries of older arrays alone, apart from their place and length.
        c.release.push(isNamed(module, i, "runtime.release") || isNamed(module, i, "runtime.free_persistent") || isNamed(module, i, "runtime.reset") ||
            isNamed(module, i, "runtime.detach_temp_slot") || isNamed(module, i, "runtime.take_array") || isNamed(module, i, "runtime.undo_rewind") ||
            (i >= imports && module.functions[i - imports].traces));
        c.opens.push(isNamed(module, i, "runtime.open") || isNamed(module, i, "runtime.open_heap") || isNamed(module, i, "runtime.open_array") || isNamed(module, i, "runtime.create_empty"));
        if isNamed(module, i, "runtime.check") { c.check = i as! u32; }
    }
    var has_any = false;
    for function, index in module.functions {
        if function.body.len == 0 || unused::read(module, p, index) { continue; }
        c.arrays[index] = 0;
        let code = wasm::text(module, function.body);
        var at: i64 = 0;
        let groups, _ = wasm::codeU32(code, at);
        for _ in 0..(groups as i64) { let _, _ = wasm::codeU32(code, at); at += 1; }
        while at < code.len {
            let opcode = code[at];
            at += 1;
            let operand_at = at;
            if !wasm::skipCodeOperand(code, at, opcode) { return false; }
            if opcode != wasm::OP_call && opcode != wasm::OP_return_call { continue; }
            var place = operand_at;
            let called, valid = wasm::codeU32(code, place);
            if !valid { return false; }
            if called as i64 >= imports { c.arrays[called as i64 - imports] = 0; }
        }
    }
    for arrays in c.arrays { if arrays != 0 { has_any = true; } }
    return has_any;
}

fn run(module: wasm::Module&, p: unused::Pass&) {
    if rt::flatOwners() == 0 { return; }
    var c = Checker {};
    if !choose(module, p, c) { return; }
    var bodies: wasm::Range[>..<] = [];
    for index in 0..module.functions.len {
        bodies.push(module.functions[index].body);
        if bodies[index].len == 0 || !unused::read(module, p, index) { continue; }
        follow(module, p, c, index);
        change(module, p, c, index);
        bodies[index] = wasm::own(module, c.out[..]);
    }
    for index in 0..module.functions.len {
        module.functions[index].body = bodies[index];
        if c.arrays[index] == 0 { continue; }
        let signature = module.signatures[module.functions[index].signature];
        var params: u8[>..<] = [];
        for param in 0..signature.params.len { if param == 0 || !hasArray(c.arrays[index], param - 1) { params.push(module.types[signature.params.start + param]); } }
        var results: u8[>..<] = [];
        results.append(wasm::types(module, signature.results));
        module.functions[index].signature = wasm::signature(module, params[..], results[..]);
    }
}
