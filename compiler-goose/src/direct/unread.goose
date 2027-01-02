// Leaves out the parameters that nobody reads. A record goes to a function word by word, also when the function only looks
// at a few of its fields, and each word takes a register or a place on the stack in every function that passes it on. A
// parameter that a function only passes on to parameters like that counts as unread too, so that a record also gets shorter
// all the way down a recursion.
//
// The caller then does not make the value at all if nothing else needs it: `unused` leaves that out afterwards. Functions
// that are called from elsewhere, or through the table, keep their parameters.
namespace squid_direct_unread;
namespace unused = squid_direct_unused;
namespace wasm = squid_direct_writer;
import direct.unused;
import direct.writer;
import std;

let none: i64 = -1;
// Without some values, others are made for nothing, so that more parameters are unread in another round. After the second one
// that hardly happens.
let most_rounds: i64 = 2;

// A value on the stack: the parameter that it is, and the step that made it, or `none` if that made others too.
struct Value { param: i64, at: i64 }
// A value that is the parameter `from` becomes another parameter, which is the one of the list that this is in.
struct Passed { from: u32, next: u32 }
// A call for which the arguments from `start` on have to wait in locals until all are there.
struct Spill { at: i64, start: i64 }

root struct Finder {
    // The parameters of all functions have numbers that follow each other, and these are the first ones.
    firsts: i64[>..<] = [],
    is_read: bool[>..<] = [],
    // For each parameter: the first one of `passed` for what it gets, plus one.
    heads: u32[>..<] = [],
    passed: Passed[>..<] = [],
    waiting: u32[>..<] = [],
    // Whether a function has an unread parameter, and whether its body can be changed.
    is_shorter: bool[>..<] = [],
    is_readable: bool[>..<] = [],
    // The functions that each function calls, and where those of the next one begin.
    called: u32[>..<] = [],
    called_ends: i64[>..<] = [],
    stack: Value[>..<] = [],
    // How many values were there at the beginning of each construct around.
    heights: i64[>..<] = [],
    // For each step: whether what it makes goes away.
    is_dropped: bool[>..<] = [],
    spills: Spill[>..<] = [],
    places: u32[>..<] = [],
    added: u8[>..<] = [],
    code: u8[>..<] = [],
    out: u8[>..<] = []
}

fn paramsOf(module: const wasm::Module&, index: i64) -> wasm::Range { return module.signatures[module.functions[index].signature].params; }

fn readParam(c: Finder&, number: i64) {
    if c.is_read[number] { return; }
    c.is_read[number] = true;
    c.waiting.push(number as! u32);
}
fn readAll(module: const wasm::Module&, c: Finder&, index: i64) {
    for param in 0..paramsOf(module, index).len { readParam(c, c.firsts[index] + param); }
}
// The values from `height` on are needed.
fn readFrom(c: Finder&, own: i64, height: i64) {
    for i in height..c.stack.len { if c.stack[i].param != none { readParam(c, own + c.stack[i].param); } }
}

// Follows the values through a body. At first that only tells which parameters are read, and then, with `decides`, which
// arguments go away.
fn follow(module: const wasm::Module&, p: const unused::Pass&, c: Finder&, index: i64, decides: bool) {
    let imports = module.imports.len;
    let own = c.firsts[index];
    let results = module.signatures[module.functions[index].signature].results.len;
    c.stack.clear();
    c.heights.clear();
    c.spills.clear();
    c.is_dropped.clear();
    if decides { c.is_dropped.resize(p.steps.len, false); }
    for step, at in p.steps {
        let opcode = step.opcode;
        if opcode == wasm::OP_local_get {
            c.stack.push(Value { param: if (step.operand as i64) < p.params { step.operand as i64 } else { none }, at: at });
            continue;
        }
        let height = if c.heights.len == 0 { 0 } else { c.heights[c.heights.len - 1] };
        if opcode == wasm::OP_else_ || opcode == wasm::OP_end {
            if !decides { readFrom(c, own, height); }
            c.stack.resize(height);
            if opcode == wasm::OP_else_ || step.begin < 0 { continue; }
            c.heights.pop();
            for _ in 0..step.pushes { c.stack.push(Value { param: none, at: if step.pushes == 1 { at } else { none } }); }
            continue;
        }
        if step.jumps && !decides {
            // What leaves a construct is on top.
            readFrom(c, own, if step.target < 0 && c.stack.len > results { c.stack.len - results } else { height });
        }
        let base = c.stack.len - step.pops as i64;
        if opcode == wasm::OP_call && step.operand >= imports {
            let called = step.operand as i64 - imports;
            if !decides {
                c.called.push(called as! u32);
                for i in base..c.stack.len {
                    if c.stack[i].param == none { continue; }
                    let to = c.firsts[called] + i - base;
                    c.passed.push(Passed { from: (own + c.stack[i].param) as! u32, next: c.heads[to] });
                    c.heads[to] = c.passed.len as! u32;
                }
            } else if c.is_shorter[called] {
                for i in base..c.stack.len {
                    if c.is_read[c.firsts[called] + i - base] { continue; }
                    if c.stack[i].at == none {
                        c.spills.push(Spill { at: at, start: i - base });
                        break;
                    }
                    c.is_dropped[c.stack[i].at] = true;
                }
            }
        } else if !decides && opcode != wasm::OP_drop { readFrom(c, own, base); }
        c.stack.resize(base);
        if opcode == wasm::OP_block || opcode == wasm::OP_loop || opcode == wasm::OP_if_ {
            c.heights.push(base);
            continue;
        }
        for _ in 0..step.pushes { c.stack.push(Value { param: none, at: if step.pushes == 1 { at } else { none } }); }
    }
}

// Writes a call whose arguments from `spill.start` on are not all made one by one.
fn callSpilled(module: const wasm::Module&, p: const unused::Pass&, c: Finder&, step: unused::Step, spill: Spill) {
    let called = step.operand as i64 - module.imports.len;
    let kinds = wasm::types(module, paramsOf(module, called));
    let first = c.firsts[called];
    var places: u32[>..<] = [];
    places.resize(kinds.len, 0);
    var i = kinds.len;
    while i > spill.start {
        i -= 1;
        if !c.is_read[first + i] { wasm::byte(c.code, wasm::OP_drop); continue; }
        c.added.push(kinds[i]);
        places[i] = (p.kinds.len + c.added.len - 1) as! u32;
        wasm::localOp(c.code, wasm::OP_local_set, places[i]);
    }
    for at in spill.start..kinds.len { if c.is_read[first + at] { wasm::localOp(c.code, wasm::OP_local_get, places[at]); } }
}

// Writes the body anew. An unread parameter becomes a local, for writes to it.
fn change(module: const wasm::Module&, p: const unused::Pass&, c: Finder&, index: i64) {
    let own = c.firsts[index];
    c.code.clear();
    c.added.clear();
    c.places.clear();
    var kept: u32 = 0;
    for param in 0..p.params { if c.is_read[own + param] { kept += 1; } }
    var place: u32 = 0;
    var unread = kept;
    for local in 0..p.kinds.len {
        if local >= p.params { c.places.push(local as! u32); }
        else if c.is_read[own + local] { c.places.push(place); place += 1; }
        else { c.places.push(unread); unread += 1; }
    }
    var spill: i64 = 0;
    for step, at in p.steps {
        if step.opcode == wasm::OP_local_get || step.opcode == wasm::OP_local_set || step.opcode == wasm::OP_local_tee {
            if step.opcode == wasm::OP_local_get && c.is_dropped[at] { continue; }
            wasm::localOp(c.code, step.opcode, c.places[step.operand]);
        } else {
            if spill < c.spills.len && c.spills[spill].at == at {
                callSpilled(module, p, c, step, c.spills[spill]);
                spill += 1;
            }
            c.code.append(p.code[step.at..step.end]);
        }
        if c.is_dropped[at] { wasm::byte(c.code, wasm::OP_drop); }
    }
    c.out.clear();
    let unread_kinds = p.params - kept as i64;
    wasm::uleb(c.out, (unread_kinds + p.kinds.len - p.params + c.added.len) as! u64);
    for param in 0..p.params { if !c.is_read[own + param] { wasm::byte(c.out, 1); wasm::byte(c.out, p.kinds[param]); } }
    for kind in p.kinds[p.params..] { wasm::byte(c.out, 1); wasm::byte(c.out, kind); }
    for kind in c.added { wasm::byte(c.out, 1); wasm::byte(c.out, kind); }
    c.out.append(c.code[..]);
}

// Every function that is called in a body that `unused` cannot read keeps its parameters. Returns false if this cannot
// read it either.
fn keepCalled(module: const wasm::Module&, c: Finder&, index: i64) -> bool {
    let code = wasm::text(module, module.functions[index].body);
    let imports = module.imports.len;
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
        if opcode != wasm::OP_call && opcode != wasm::OP_return_call && opcode != OP_ref_func { continue; }
        let called, valid = wasm::codeU32(code, place);
        if !valid || called >= imports + module.functions.len { return false; }
        if called >= imports { readAll(module, c, called as i64 - imports); }
    }
    return true;
}
let OP_ref_func: u8 = 0xd2;

fn initRound(module: const wasm::Module&, c: Finder&) {
    let imports = module.imports.len;
    var total: i64 = 0;
    for index in 0..module.functions.len { c.firsts.push(total); total += paramsOf(module, index).len; }
    c.is_read.resize(total, false);
    c.heads.resize(total, 0);
    c.is_shorter.resize(module.functions.len, false);
    c.is_readable.resize(module.functions.len, false);
    for item in module.exports { if item.kind == wasm::EXPORT_function && item.index >= imports { readAll(module, c, item.index as i64 - imports); } }
    for function in module.table { if function >= imports { readAll(module, c, function as i64 - imports); } }
    if module.has_start && module.start >= imports { readAll(module, c, module.start as i64 - imports); }
}

// Per-function unread-parameter analysis for parallel workers.
// Outputs: `read_out` (global param indices marked read), `passed_out` (pairs of `(to, from)`), `called_out` (callee indices).
// Returns `(ok, readable)`.
fn analyzeFunction(module: const wasm::Module&, p: unused::Pass&, c: Finder&, index: i64, read_out: u32[>..<]&, passed_out: u32[>..<]&, called_out: u32[>..<]&) -> bool, bool {
    let imports = module.imports.len;
    read_out.clear();
    passed_out.clear();
    called_out.clear();
    c.waiting.clear();
    c.called.clear();
    c.passed.clear();
    let is_rt = index + imports < module.names.len && module.names[index + imports].present && isRuntime(module, index + imports);
    let readable = module.functions[index].body.len != 0 && unused::read(module, p, index);
    if is_rt || !readable { readAll(module, c, index); }
    if readable {
        // Run follow(false) into local `c.waiting`/`c.called` while recording passed pairs directly.
        let own = c.firsts[index];
        let results = module.signatures[module.functions[index].signature].results.len;
        c.stack.clear();
        c.heights.clear();
        for step, at in p.steps {
            let opcode = step.opcode;
            if opcode == wasm::OP_local_get {
                c.stack.push(Value { param: if (step.operand as i64) < p.params { step.operand as i64 } else { none }, at: at });
                continue;
            }
            let height = if c.heights.len == 0 { 0 } else { c.heights[c.heights.len - 1] };
            if opcode == wasm::OP_else_ || opcode == wasm::OP_end {
                readFrom(c, own, height);
                c.stack.resize(height);
                if opcode == wasm::OP_else_ || step.begin < 0 { continue; }
                c.heights.pop();
                for _ in 0..step.pushes { c.stack.push(Value { param: none, at: if step.pushes == 1 { at } else { none } }); }
                continue;
            }
            if step.jumps {
                readFrom(c, own, if step.target < 0 && c.stack.len > results { c.stack.len - results } else { height });
            }
            let base = c.stack.len - step.pops as i64;
            if opcode == wasm::OP_call && step.operand >= imports {
                let called = step.operand as i64 - imports;
                called_out.push(called as! u32);
                for i in base..c.stack.len {
                    if c.stack[i].param == none { continue; }
                    let to = c.firsts[called] + i - base;
                    passed_out.push(to as! u32);
                    passed_out.push((own + c.stack[i].param) as! u32);
                }
            } else if opcode != wasm::OP_drop { readFrom(c, own, base); }
            c.stack.resize(base);
            if opcode == wasm::OP_block || opcode == wasm::OP_loop || opcode == wasm::OP_if_ {
                c.heights.push(base);
                continue;
            }
            for _ in 0..step.pushes { c.stack.push(Value { param: none, at: if step.pushes == 1 { at } else { none } }); }
        }
    } else if module.functions[index].body.len != 0 {
        if !keepCalled(module, c, index) { return false, false; }
    }
    for number in c.waiting {
        read_out.push(number);
        c.is_read[number] = false;
    }
    return true, readable;
}

fn finishAnalysis(module: const wasm::Module&, c: Finder&) -> bool {
    while c.waiting.len != 0 {
        let number = c.waiting[c.waiting.len - 1];
        c.waiting.pop();
        var link = c.heads[number];
        while link != 0 {
            let value = c.passed[link - 1];
            link = value.next;
            readParam(c, value.from as i64);
        }
    }
    var has_shorter = false;
    for index in 0..module.functions.len {
        for param in 0..paramsOf(module, index).len { if !c.is_read[c.firsts[index] + param] { c.is_shorter[index] = true; has_shorter = true; } }
    }
    return has_shorter;
}

fn needsRewrite(c: const Finder&, index: i64) -> bool {
    if !c.is_readable[index] { return false; }
    if c.is_shorter[index] { return true; }
    for called in c.called[if index == 0 { 0 } else { c.called_ends[index - 1] }..c.called_ends[index]] {
        if c.is_shorter[called] { return true; }
    }
    return false;
}

fn rewriteFunction(module: const wasm::Module&, p: unused::Pass&, c: Finder&, index: i64) -> bool {
    if !unused::read(module, p, index) { return false; }
    follow(module, p, c, index, true);
    change(module, p, c, index);
    return true;
}

fn applySignatures(module: wasm::Module&, c: const Finder&) {
    for index in 0..module.functions.len {
        if !c.is_shorter[index] { continue; }
        let signature = module.signatures[module.functions[index].signature];
        var params: u8[>..<] = [];
        for param in 0..signature.params.len { if c.is_read[c.firsts[index] + param] { params.push(module.types[signature.params.start + param]); } }
        var results: u8[>..<] = [];
        results.append(wasm::types(module, signature.results));
        module.functions[index].signature = wasm::signature(module, params[..], results[..]);
        // These go by the numbers of the parameters.
        module.functions[index].arrays = 0;
        module.functions[index].fixed_arrays = 0;
        module.functions[index].addresses = wasm::Range {};
    }
}

// Returns whether a function lost a parameter.
fn round(module: wasm::Module&, p: unused::Pass&) -> bool {
    let imports = module.imports.len;
    var c = Finder {};
    initRound(module, c);
    for index in 0..module.functions.len {
        // Later steps know the functions of the runtime by their parameters.
        let is_runtime = index + imports < module.names.len && module.names[index + imports].present && isRuntime(module, index + imports);
        c.is_readable[index] = module.functions[index].body.len != 0 && unused::read(module, p, index);
        if is_runtime || !c.is_readable[index] { readAll(module, c, index); }
        if c.is_readable[index] { follow(module, p, c, index, false); }
        else if module.functions[index].body.len != 0 && !keepCalled(module, c, index) { return false; }
        c.called_ends.push(c.called.len);
    }
    if !finishAnalysis(module, c) { return false; }
    var bodies: wasm::Range[>..<] = [];
    var is_changed: bool[>..<] = [];
    is_changed.resize(module.functions.len, false);
    for index in 0..module.functions.len {
        bodies.push(module.functions[index].body);
        if !needsRewrite(c, index) || !rewriteFunction(module, p, c, index) { continue; }
        bodies[index] = wasm::own(module, c.out[..]);
        is_changed[index] = true;
    }
    for index in 0..module.functions.len { module.functions[index].body = bodies[index]; }
    applySignatures(module, c);
    unused::cleanSelected(module, p, is_changed[..]);
    return true;
}
fn isRuntime(module: const wasm::Module&, function: i64) -> bool {
    let name = wasm::text(module, module.names[function].text);
    return name.len > 8 && name[..8] == "runtime.";
}

fn run(module: wasm::Module&, p: unused::Pass&) {
    for _ in 0..most_rounds { if !round(module, p) { return; } }
}
