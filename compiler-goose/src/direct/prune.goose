// Remove functions left behind by inlining and specialization. Decode each
// live body once, before changing anything, and keep only its index operands.
namespace squid_direct_prune;
namespace wasm = squid_direct_writer;
import direct.writer;
import std;

let dead: u32 = 0xffffffff;
let OP_ref_func: u8 = 0xd2;
struct Reference { start: i64, end: i64, target: u32 }

// Until the worklist is complete, a live function maps to itself. Imports
// already have their final indices and never enter the worklist.
fn mark(index: u32, remap: u32[:], work: u32[>..<]&) -> bool {
    if index >= remap.len { return false; }
    if remap[index] == dead {
        remap[index] = index;
        work.push(index);
    }
    return true;
}

fn valueType(kind: u8) -> bool {
    return (kind >= wasm::VT_v128 && kind <= wasm::VT_i32) ||
        kind == wasm::VT_funcref || kind == wasm::VT_externref;
}

fn scanOnly(code: const u8[:], refs: Reference[>..<]&) -> bool {
    var at: i64 = 0;
    let groups, valid = wasm::codeU32(code, at);
    if !valid { return false; }
    for _ in 0..(groups as i64) {
        let _, ok = wasm::codeU32(code, at);
        if !ok || at >= code.len || !valueType(code[at]) { return false; }
        at += 1;
    }
    var depth: i64 = 1;
    while at < code.len {
        let opcode = code[at];
        at += 1;
        // Fast path for the most common non-call, non-control opcodes.
        if opcode >= 0x45 && opcode <= 0xc4 { continue; }
        if (opcode >= 0x20 && opcode <= 0x24) || opcode == 0x41 || opcode == 0x42 {
            if at < code.len && code[at] < 128 { at += 1; continue; }
            if !wasm::skipCodeLeb(code, at) { return false; }
            continue;
        }
        if opcode >= 0x28 && opcode <= 0x3e {
            if !wasm::skipCodeMemarg(code, at) { return false; }
            continue;
        }
        if opcode == 0x1a { continue; }
        if opcode == wasm::OP_call || opcode == wasm::OP_return_call || opcode == OP_ref_func {
            let start = at;
            let target, ok = wasm::codeU32(code, at);
            if !ok { return false; }
            refs.push(Reference { start, at, target });
        } else if opcode == wasm::OP_end {
            depth -= 1;
            if depth == 0 { return at == code.len; }
        } else if opcode == 0x1c { // typed select
            let count, ok = wasm::codeU32(code, at);
            if !ok || count != 1 || at >= code.len || !valueType(code[at]) { return false; }
            at += 1;
        } else {
            if opcode == wasm::OP_block || opcode == wasm::OP_loop || opcode == wasm::OP_if_ {
                depth += 1;
                // Empty, a single value type, or a signed type index.
                if at >= code.len { return false; }
                let kind = code[at];
                if kind > 0x40 && kind < 0x80 && !valueType(kind) { return false; }
            }
            if !wasm::skipCodeOperand(code, at, opcode) { return false; }
        }
    }
    return false;
}

fn scan(code: const u8[:], remap: u32[:], work: u32[>..<]&, refs: Reference[>..<]&) -> bool {
    let first = refs.len;
    if !scanOnly(code, refs) { return false; }
    for r in refs[first..] {
        if !mark(r.target, remap, work) { return false; }
    }
    return true;
}

fn rewrite(code: const u8[:], refs: const Reference[:], remap: const u32[:], out: u8[>..<]&) {
    out.clear();
    var from: i64 = 0;
    for site in refs {
        let index = remap[site.target];
        if index == site.target { continue; }
        out.append(code[from..site.start]);
        wasm::uleb(out, index);
        from = site.end;
    }
    if from != 0 { out.append(code[from..]); }
}

// Cold hints describe functions, but do not keep them alive. Both the CLI
// and the WASI linker accept a version 1 section with zero entries.
fn rewriteCold(payload: const u8[:], remap: const u32[:], out: u8[>..<]&) -> bool {
    if payload.len == 0 || payload[0] != 1 { return false; }
    var at: i64 = 1;
    let count, valid = wasm::codeU32(payload, at);
    if !valid { return false; }
    var kept: u32[>..<] = [];
    for _ in 0..(count as i64) {
        let index, ok = wasm::codeU32(payload, at);
        if !ok || index >= remap.len { return false; }
        if remap[index] != dead { kept.push(remap[index]); }
    }
    if at != payload.len { return false; }
    out.push(1);
    wasm::uleb(out, kept.len as! u64);
    for index in kept { wasm::uleb(out, index); }
    return true;
}

// Finishes pruning using pre-scanned per-function reference ranges (used by parallel Stage 1).
fn finishFromRefs(module: wasm::Module&, refs: const Reference[:], ranges: const wasm::Range[:], scanned_ok: const bool[:]) {
    let imports = module.imports.len;
    var remap: u32[>..<] = [];
    remap.resize(imports + module.functions.len, dead);
    for i in 0..imports { remap[i] = i as! u32; }
    var work: u32[>..<] = [];
    for item in module.exports {
        if item.kind == wasm::EXPORT_function && !mark(item.index, remap[..], work) { return; }
    }
    if module.has_start && !mark(module.start, remap[..], work) { return; }
    for index in module.table {
        if !mark(index, remap[..], work) { return; }
    }
    var next: i64 = 0;
    while next < work.len {
        let i = work[next] - imports;
        next += 1;
        if !scanned_ok[i] { return; }
        let sites = ranges[i];
        for r in refs[sites.start..sites.start + sites.len] {
            if !mark(r.target, remap[..], work) { return; }
        }
    }
    if work.len == module.functions.len { return; }
    applyRemap(module, remap[..], work.len, refs, ranges);
}

fn applyRemap(module: wasm::Module&, remap: u32[:], live_count: i64, refs: const Reference[:], ranges: const wasm::Range[:]) {
    let imports = module.imports.len;
    var dest = imports;
    for i in imports..remap.len {
        if remap[i] == dead { continue; }
        remap[i] = dest as! u32;
        dest += 1;
    }
    var cold: u8[>..<] = [];
    for section in module.customs {
        if wasm::text(module, section.name) != "squid:cold" { continue; }
        if cold.len != 0 || !rewriteCold(wasm::text(module, section.payload), remap, cold) { return; }
    }
    if module.names.len > remap.len { return; }

    // All reads succeeded. Moving down in original order never overwrites
    // a later source. Keep the existing text span when no operand changed.
    var out: u8[>..<] = [];
    for i in 0..module.functions.len {
        let index = remap[imports + i];
        if index == dead { continue; }
        var function = module.functions[i];
        let sites = ranges[i];
        rewrite(wasm::text(module, function.body), refs[sites.start..sites.start + sites.len], remap, out);
        if out.len != 0 { function.body = wasm::own(module, out[..]); }
        module.functions[index - imports] = function;
    }
    module.functions.resize(live_count);
    for &item in module.exports {
        if item.kind == wasm::EXPORT_function { item.index = remap[item.index]; }
    }
    if module.has_start { module.start = remap[module.start]; }
    for &index in module.table { index = remap[index]; }
    module.named = 0;
    var names: i64 = 0;
    for i in 0..module.names.len {
        if remap[i] == dead { continue; }
        if module.names[i].present { module.named += 1; }
        module.names[names] = module.names[i];
        names += 1;
    }
    module.names.resize(names);
    if cold.len != 0 { module.setCustom("squid:cold", cold[..]); }
}

fn run(module: wasm::Module&) {
    let imports = module.imports.len;
    var remap: u32[>..<] = [];
    remap.resize(imports + module.functions.len, dead);
    for i in 0..imports { remap[i] = i as! u32; }
    var work: u32[>..<] = [];
    for item in module.exports {
        if item.kind == wasm::EXPORT_function && !mark(item.index, remap[..], work) { return; }
    }
    if module.has_start && !mark(module.start, remap[..], work) { return; }
    for index in module.table {
        if !mark(index, remap[..], work) { return; }
    }

    var refs: Reference[>..<] = [];
    var ranges: wasm::Range[>..<] = [];
    ranges.resize(module.functions.len, wasm::Range {});
    var next: i64 = 0;
    while next < work.len {
        let i = work[next] - imports;
        next += 1;
        let first = refs.len;
        let code = wasm::text(module, module.functions[i].body);
        if !scan(code, remap[..], work, refs) { return; }
        ranges[i] = wasm::Range { first, refs.len - first };
    }
    if work.len == module.functions.len { return; }
    applyRemap(module, remap[..], work.len, refs[..], ranges[..]);
}
