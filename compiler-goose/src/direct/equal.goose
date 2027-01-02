// Keeps one of the copies of a function that do the same. A generic function is
// lowered once for each type that it is used with, and so are the lambdas in it,
// though most of them never touch a value of that type. The handlers in a
// function that runs a body with any result are the usual case.
//
// Two copies are the same if their code is, and what they call is the same. So
// callers of equal functions are found one round after these. Functions with
// different names stay apart, so that a trace shows the one that was called.
namespace squid_direct_equal;
namespace prune = squid_direct_prune;
namespace unused = squid_direct_unused;
namespace wasm = squid_direct_writer;
import direct.map;
import direct.prune;
import direct.unused;
import direct.writer;
import support.goosehash;
import std;

let round_limit: i64 = 16;
let nothing: u32 = 0xffffffff;
// Stands for the function itself where it calls itself.
let itself: u32 = 0xfffffffe;

root struct Finder {
    refs: prune::Reference[>..<] = [],
    // The calls of each function, as a part of `refs`.
    ranges: wasm::Range[>..<] = [],
    // The function that stands for each one.
    same_as: u32[>..<] = [],
    // Functions with the same hash, from the last one on.
    next: u32[>..<] = [],
}

fn standing(f: const Finder&, index: u32) -> u32 {
    var at = index;
    while f.same_as[at] != at { at = f.same_as[at]; }
    return at;
}

fn called(f: const Finder&, target: u32, from: u32) -> u32 {
    let found = standing(f, target);
    return if found == from { itself } else { found };
}

// The name of a function without the number of its copy.
fn sharedName(module: const wasm::Module&, index: u32) -> const u8[:] {
    if index >= module.names.len || !module.names[index].present { return ""; }
    let name = wasm::text(module, module.names[index].text);
    var end = name.len;
    while end > 0 && name[end - 1] >= '0' && name[end - 1] <= '9' { end -= 1; }
    return if end > 0 && name[end - 1] == '#' { name[..end] } else { name };
}

fn hashOf(module: const wasm::Module&, f: const Finder&, index: u32) -> u64 {
    let function = module.functions[index as i64 - module.imports.len];
    let calls = f.ranges[index as i64 - module.imports.len];
    let code = wasm::text(module, function.body);
    var made = squid_support_goosehash::hashWords([function.signature as u64, function.arrays, function.fixed_arrays]);
    made = squid_support_goosehash::hash64(made, sharedName(module, index));
    var from: i64 = 0;
    for i in calls.start..calls.start + calls.len {
        made = squid_support_goosehash::hash64(made, code[from..f.refs[i].start]);
        made = squid_support_goosehash::hashWords([made, called(f, f.refs[i].target, index) as u64]);
        from = f.refs[i].end;
    }
    return squid_support_goosehash::hash64(made, code[from..]);
}

fn isSame(module: const wasm::Module&, f: const Finder&, left_index: u32, right_index: u32) -> bool {
    let imports = module.imports.len;
    let left = module.functions[left_index as i64 - imports];
    let right = module.functions[right_index as i64 - imports];
    if left.signature != right.signature || left.arrays != right.arrays || left.fixed_arrays != right.fixed_arrays || left.separate != right.separate ||
        left.is_constant != right.is_constant || left.prepares != right.prepares || left.traces != right.traces ||
        wasm::text(module, left.addresses) != wasm::text(module, right.addresses) ||
        sharedName(module, left_index) != sharedName(module, right_index) { return false; }
    let left_calls = f.ranges[left_index as i64 - imports];
    let right_calls = f.ranges[right_index as i64 - imports];
    if left_calls.len != right_calls.len { return false; }
    let left_code = wasm::text(module, left.body);
    let right_code = wasm::text(module, right.body);
    var left_from: i64 = 0;
    var right_from: i64 = 0;
    for i in 0..left_calls.len {
        let one = f.refs[left_calls.start + i];
        let other = f.refs[right_calls.start + i];
        if called(f, one.target, left_index) != called(f, other.target, right_index) ||
            left_code[left_from..one.start] != right_code[right_from..other.start] { return false; }
        left_from = one.end;
        right_from = other.end;
    }
    return left_code[left_from..] == right_code[right_from..];
}

fn findCalls(module: const wasm::Module&, f: Finder&) -> bool {
    var work: u32[>..<] = [];
    for i in 0..module.imports.len + module.functions.len {
        f.same_as.push(i as! u32);
        f.next.push(nothing);
    }
    for function in module.functions {
        let first = f.refs.len;
        if !prune::scan(wasm::text(module, function.body), f.same_as[..], work, f.refs) { return false; }
        f.ranges.push(wasm::Range { first, f.refs.len - first });
    }
    return true;
}

fn findSame(module: const wasm::Module&, f: Finder&) -> bool {
    let imports = module.imports.len;
    var found = false;
    var heads = squid_direct_map::U64Map {};
    for i in 0..module.functions.len {
        let index = (imports + i) as! u32;
        // The passes after this one know the functions of the runtime by their names.
        if f.same_as[index] != index || unused::isRuntime(module, index) { continue; }
        let hash = hashOf(module, f, index);
        let head, present = squid_direct_map::get(heads, hash);
        var other = if present { head } else { nothing };
        while other != nothing && !isSame(module, f, other, index) { other = f.next[other]; }
        if other != nothing {
            f.same_as[index] = other;
            found = true;
        } else {
            f.next[index] = if present { head } else { nothing };
            squid_direct_map::put(heads, hash, index);
        }
    }
    return found;
}

fn run(module: wasm::Module&) {
    var f = Finder {};
    if !findCalls(module, f) { return; }
    var rounds: i64 = 0;
    while rounds < round_limit && findSame(module, f) { rounds += 1; }
    if rounds == 0 { return; }
    for i in 0..f.same_as.len { f.same_as[i] = standing(f, i as! u32); }
    let imports = module.imports.len;
    for i in 0..module.functions.len {
        let rep = (f.same_as[imports + i] as i64) - imports;
        if rep >= 0 && rep != i {
            if module.functions[i].effect_handler { module.functions[rep].effect_handler = true; }
            if module.functions[i].effect_trampoline { module.functions[rep].effect_trampoline = true; }
        }
    }
    var out: u8[>..<] = [];
    for i in 0..module.functions.len {
        let calls = f.ranges[i];
        prune::rewrite(wasm::text(module, module.functions[i].body), f.refs[calls.start..calls.start + calls.len], f.same_as[..], out);
        if out.len != 0 { module.functions[i].body = wasm::own(module, out[..]); }
    }
    for &item in module.exports {
        if item.kind == wasm::EXPORT_function { item.index = f.same_as[item.index]; }
    }
    if module.has_start { module.start = f.same_as[module.start]; }
    for &index in module.table { index = f.same_as[index]; }
    prune::run(module);
}
