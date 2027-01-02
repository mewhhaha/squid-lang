// Puts a function that is called at one place into its caller. A function that
// checks its arguments and leaves the work to another one is the usual case: when
// nothing else calls the other one, two calls are made for one.
namespace squid_direct_joined;
namespace unused = squid_direct_unused;
namespace wasm = squid_direct_writer;
import direct.unused;
import direct.writer;
import std;

let OP_ref_func: u8 = 0xd2;
let none: i64 = -1;
let many: i64 = -2;
let dropped: u32 = 0xffffffff;
// A function that only checks and calls is not longer than this.
let checks_limit: i64 = 600;
let effect_single_caller_limit: i64 = 2048;
let effect_single_combined_limit: i64 = 6144;
let effect_single_small_limit: i64 = 300;
let effect_wrapper_limit: i64 = 128;
let body_limit: i64 = 1 << 20;
let locals_limit: i64 = 20000;

root struct Joiner {
    effects_only: bool = false,
    // The only function that calls each one, `none` or `many`.
    caller: i64[>..<] = [],
    // The functions that go into each one, as lists.
    first: i64[>..<] = [],
    next: i64[>..<] = [],
    is_open: bool[>..<] = [],
    is_done: bool[>..<] = [],
    // Types of the locals of the caller, with those that are added.
    kinds: u8[>..<] = [],
    is_written: bool[>..<] = [],
    is_zeroed: bool[>..<] = [],
    is_set: bool[>..<] = [],
    set: u32[>..<] = [],
    heights: i64[>..<] = [],
    places: u32[>..<] = [],
    results: u32[>..<] = [],
    is_removed: bool[>..<] = [],
    code: u8[>..<] = []
}

fn refer(module: const wasm::Module&, j: Joiner&, index: u32, from: i64) {
    let called = index as i64 - module.imports.len;
    if called < 0 || called >= j.caller.len { return; }
    j.caller[called] = if j.caller[called] == none { from } else { many };
}

// Notes for each function where it is called. What is not a call counts as many.
fn findCallers(module: const wasm::Module&, j: Joiner&) {
    let imports = module.imports.len;
    for item in module.exports { if item.kind == wasm::EXPORT_function { refer(module, j, item.index, many); } }
    for index in module.table {
        if j.effects_only && (index as i64) >= imports && module.functions[index - imports].effect_handler { continue; }
        refer(module, j, index, many);
    }
    if module.has_start { refer(module, j, module.start, many); }
    for function, index in module.functions {
        if function.body.len == 0 { continue; }
        if j.effects_only && function.effect_trampoline { continue; }
        let code = wasm::text(module, function.body);
        var at: i64 = 0;
        let _, valid = wasm::skipLocals(code, at);
        assert(valid);
        while at < code.len {
            let opcode = code[at];
            at += 1;
            if opcode == wasm::OP_call || opcode == wasm::OP_return_call || opcode == OP_ref_func {
                let called, _ = wasm::codeU32(code, at);
                refer(module, j, called, if opcode == wasm::OP_call { index } else { many });
            } else {
                let known = wasm::skipCodeOperand(code, at, opcode);
                assert(known);
            }
        }
    }
}

fn isJoined(module: const wasm::Module&, j: const Joiner&, index: i64) -> bool {
    let caller = j.caller[index];
    if caller < 0 || caller == index { return false; }
    let function = module.functions[index];
    let around = module.functions[caller];
    if function.body.len == 0 || function.is_constant || function.prepares || function.traces || around.is_constant || around.prepares || around.traces { return false; }
    if function.body.len + around.body.len > body_limit || unused::isRuntime(module, (module.imports.len + index) as! u32) || unused::isRuntime(module, (module.imports.len + caller) as! u32) { return false; }
    if j.effects_only {
        if !function.effect_handler || function.separate || around.effect_trampoline { return false; }
        if function.body.len <= effect_single_small_limit { return true; }
        return around.body.len <= effect_single_caller_limit && function.body.len + around.body.len <= effect_single_combined_limit;
    }
    // The caller keeps its own place, so that the other one does too.
    return around.separate && around.body.len <= checks_limit;
}

// Finds the parameters that get another value, and the locals that are read where nothing was written before.
fn readLocals(q: const unused::Pass&, j: Joiner&) {
    let count = q.kinds.len;
    j.is_written.clear();
    j.is_written.resize(count, false);
    j.is_zeroed.clear();
    j.is_zeroed.resize(count, false);
    j.is_set.clear();
    j.is_set.resize(count, false);
    for i in 0..q.params { j.is_set[i] = true; }
    j.set.clear();
    j.heights.clear();
    for step in q.steps {
        let opcode = step.opcode;
        if opcode == wasm::OP_block || opcode == wasm::OP_loop || opcode == wasm::OP_if_ { j.heights.push(j.set.len); }
        else if (opcode == wasm::OP_else_ || opcode == wasm::OP_end) && j.heights.len != 0 {
            // Only what is in the same construct comes after it for sure.
            let height = j.heights[j.heights.len - 1];
            while j.set.len > height { j.is_set[j.set[j.set.len - 1]] = false; j.set.pop(); }
            if opcode == wasm::OP_end { j.heights.pop(); }
        } else if opcode == wasm::OP_local_get { if !j.is_set[step.operand] { j.is_zeroed[step.operand] = true; } }
        else if opcode == wasm::OP_local_set || opcode == wasm::OP_local_tee {
            j.is_written[step.operand] = true;
            if !j.is_set[step.operand] { j.is_set[step.operand] = true; j.set.push(step.operand); }
        }
    }
}

// Writes the body of the inner function in place of a call. Arguments that are locals of the caller stay there.
// `q` holds the inner function. Its last `direct` arguments are not on the stack.
// Returns the step of the caller to go on with, or `none`.
fn writeInner(module: const wasm::Module&, p: const unused::Pass&, q: const unused::Pass&, j: Joiner&, call: i64, index: i64, direct: i64, in_loop: bool) -> i64 {
    let results = wasm::types(module, module.signatures[module.functions[index].signature].results);
    readLocals(q, j);
    j.places.clear();
    let params = q.params;
    for own, i in q.kinds {
        let source = call - params + i;
        if i < params && i >= params - direct && !j.is_written[i] { j.places.push(p.steps[source].operand); continue; }
        j.places.push(j.kinds.len as! u32);
        j.kinds.push(own);
    }
    var i = params;
    while i > 0 {
        i -= 1;
        let source = call - params + i;
        if i >= params - direct {
            if !j.is_written[i] { continue; }
            wasm::localOp(j.code, wasm::OP_local_get, p.steps[source].operand);
        }
        wasm::localOp(j.code, wasm::OP_local_set, j.places[i]);
    }
    for own, local in q.kinds {
        if local < params || !in_loop || !j.is_zeroed[local] { continue; }
        if own == wasm::VT_i32 || own == wasm::VT_i64 {
            wasm::byte(j.code, if own == wasm::VT_i32 { wasm::OP_i32_const } else { wasm::OP_i64_const });
            wasm::byte(j.code, 0);
        } else {
            if own != wasm::VT_f32 && own != wasm::VT_f64 { return none; }
            wasm::byte(j.code, if own == wasm::VT_f32 { wasm::OP_f32_const } else { wasm::OP_f64_const });
            for _ in 0..(if own == wasm::VT_f32 { 4 } else { 8 }) { wasm::byte(j.code, 0); }
        }
        wasm::localOp(j.code, wasm::OP_local_set, j.places[local]);
    }
    var leaves = false;
    for step, at in q.steps { if step.jumps && step.target == unused::no_step && at + 1 != q.steps.len { leaves = true; } }
    if !leaves {
        // The results are just what is on the stack at the end.
        for step, at in q.steps { if at + 1 != q.steps.len { writeStep(q, j, step); } }
        return call + 1;
    }
    // The results go to locals, where the later passes see each on its own. Those that the caller has for them are taken.
    let count = results.len;
    var next = call + 1;
    j.results.clear();
    j.results.resize(count, 0);
    i = count;
    while i > 0 && next < p.steps.len {
        let step = p.steps[next];
        if step.opcode == wasm::OP_local_set { j.results[i - 1] = step.operand; }
        else if step.opcode == wasm::OP_drop { j.results[i - 1] = dropped; }
        else { break; }
        i -= 1;
        next += 1;
    }
    let kept = i;
    for own in results[..kept] {
        i -= 1;
        j.results[kept - 1 - i] = j.kinds.len as! u32;
        j.kinds.push(own);
    }
    wasm::byte(j.code, wasm::OP_block);
    wasm::byte(j.code, 0x40);
    for step, at in q.steps {
        // Nothing comes to the end if all ways before it leave.
        if !step.leaves && at + 1 == q.steps.len { break; }
        if !step.leaves { writeStep(q, j, step); continue; }
        writeResults(j);
        if at + 1 == q.steps.len { break; }
        wasm::byte(j.code, wasm::OP_br);
        wasm::uleb(j.code, (step.depth - 1) as! u64);
    }
    wasm::byte(j.code, wasm::OP_end);
    for local in j.results[..kept] { wasm::localOp(j.code, wasm::OP_local_get, local); }
    return next;
}

fn writeStep(q: const unused::Pass&, j: Joiner&, step: unused::Step) {
    if step.opcode == wasm::OP_local_get || step.opcode == wasm::OP_local_set || step.opcode == wasm::OP_local_tee {
        wasm::localOp(j.code, step.opcode, j.places[step.operand]);
    } else { j.code.append(q.code[step.at..step.end]); }
}

fn writeResults(j: Joiner&) {
    var i = j.results.len;
    while i > 0 {
        i -= 1;
        if j.results[i] == dropped { wasm::byte(j.code, wasm::OP_drop); } else { wasm::localOp(j.code, wasm::OP_local_set, j.results[i]); }
    }
}

// How many of the last arguments are only read from locals.
fn directArguments(p: const unused::Pass&, call: i64) -> i64 {
    var count: i64 = 0;
    while count < p.steps[call].pops && count < call && p.steps[call - 1 - count].opcode == wasm::OP_local_get { count += 1; }
    return count;
}

recursive fn join(module: wasm::Module&, p: unused::Pass&, q: unused::Pass&, j: Joiner&, index: i64) {
    if j.is_done[index] || j.is_open[index] { return; }
    j.is_open[index] = true;
    var inner = j.first[index];
    while inner != none { join(module, p, q, j, inner); inner = j.next[inner]; }
    j.is_open[index] = false;
    j.is_done[index] = true;
    if j.first[index] == none || !unused::read(module, p, index) { return; }
    j.kinds.clear();
    j.kinds.append(p.kinds[..]);
    j.code.clear();
    j.is_removed.clear();
    j.is_removed.resize(p.steps.len, false);
    var changed = false;
    // The step that begins each loop around, to know what runs more than once.
    var loops: i64[>..<] = [];
    var done: i64 = 0;
    for step, at in p.steps {
        if step.opcode == wasm::OP_loop { loops.push(at); }
        if step.opcode == wasm::OP_end && loops.len != 0 && step.begin == loops[loops.len - 1] { loops.pop(); }
        if step.opcode != wasm::OP_call { continue; }
        let called = step.operand as i64 - module.imports.len;
        if called < 0 || j.caller[called] != index || !j.is_done[called] || !isJoined(module, j, called) { continue; }
        if !unused::read(module, q, called) || j.kinds.len + q.kinds.len > locals_limit { continue; }
        let direct = directArguments(p, at);
        for i in at - direct..at { j.is_removed[i] = true; }
        let length = j.code.len;
        let kinds = j.kinds.len;
        for i in done..at { if !j.is_removed[i] { j.code.append(p.code[p.steps[i].at..p.steps[i].end]); } }
        let next = writeInner(module, p, q, j, at, called, direct, loops.len != 0);
        if next == none {
            j.code.resize(length);
            j.kinds.resize(kinds);
            for i in at - direct..at { j.is_removed[i] = false; }
            continue;
        }
        done = next;
        changed = true;
    }
    if !changed { return; }
    let orig_len = module.functions[index].body.len;
    for i in done..p.steps.len { j.code.append(p.code[p.steps[i].at..p.steps[i].end]); }
    var body: u8[>..<] = [];
    var groups: i64 = 0;
    for i in p.params..j.kinds.len { if i == p.params || j.kinds[i] != j.kinds[i - 1] { groups += 1; } }
    wasm::uleb(body, groups as! u64);
    var run: i64 = 0;
    for i in p.params..j.kinds.len {
        run += 1;
        if i + 1 < j.kinds.len && j.kinds[i + 1] == j.kinds[i] { continue; }
        wasm::uleb(body, run as! u64);
        wasm::byte(body, j.kinds[i]);
        run = 0;
    }
    body.append(j.code[..]);
    module.functions[index].body = wasm::own(module, body[..]);
    if j.effects_only && orig_len <= effect_wrapper_limit && !module.functions[index].separate {
        module.functions[index].effect_handler = true;
    }
}

fn run(module: wasm::Module&, p: unused::Pass&, effects_only: bool = false) {
    let count = module.functions.len;
    var j = Joiner { effects_only: effects_only, .. };
    var q = unused::Pass {};
    j.caller.resize(count, none);
    j.first.resize(count, none);
    j.next.resize(count, none);
    j.is_open.resize(count, false);
    j.is_done.resize(count, false);
    findCallers(module, j);
    for index in 0..count {
        if !isJoined(module, j, index) { continue; }
        let caller = j.caller[index];
        j.next[index] = j.first[caller];
        j.first[caller] = index;
    }
    for index in 0..count { join(module, p, q, j, index); }
}

// Join single-use handlers first so small wrappers can then be inlined at
// multiple sites. Nested joins also append bodies, before their caller.
fn inlineEffects(module: wasm::Module&, p: unused::Pass&, changed: bool[>..<]&) {
    var any = false;
    for f in module.functions { if f.effect_handler { any = true; break; } }
    if !any { return; }
    let before = module.text.len;
    run(module, p, true);
    var effect_candidates: bool[>..<] = [];
    effect_candidates.resize(module.functions.len, false);
    var has_effect_candidates = false;
    for fn_item, idx in module.functions {
        if !fn_item.effect_handler || fn_item.separate || fn_item.is_constant || fn_item.prepares || fn_item.traces ||
            fn_item.body.len == 0 || fn_item.body.len > 900 ||
            unused::isRuntime(module, (module.imports.len + idx) as! u32) { continue; }
        if !unused::read(module, p, idx) { continue; }
        var calls: i64 = 0;
        var writes = false;
        var has_loop = false;
        for step in p.steps {
            if step.opcode == wasm::OP_loop { has_loop = true; break; }
            if step.opcode == wasm::OP_call || step.opcode == wasm::OP_call_indirect ||
                step.opcode == wasm::OP_return_call || step.opcode == wasm::OP_return_call_indirect { calls += 1; }
            else if unused::isStore(step.opcode) ||
                (step.opcode == wasm::OP_prefix_fc && step.pushes == 0) ||
                (step.opcode == wasm::OP_prefix_fd && step.pushes == 0) { writes = true; }
        }
        if has_loop { continue; }
        // Admit read-only effect getters (up to 560 code bytes, <= 1 call) so `remembered`
        // can CSE their env/owner-table loads across adjacent calls, plus tiny leaf handlers.
        let ok_ro = !writes && calls <= 1;
        let ok_tiny = calls == 0 && fn_item.body.len <= 200;
        if ok_ro || ok_tiny {
            effect_candidates[idx] = true;
            has_effect_candidates = true;
        }
    }
    if has_effect_candidates { wasm::inlineEffects(module, effect_candidates[..], 560); }
    if module.text.len == before { return; }
    for f in module.functions { changed.push(f.body.start >= before && f.body.len != 0); }
}
