// Makes operations of effects direct calls once all functions are known. An
// operation runs in the context of the scope that installed its handler, so
// that the handler can perform outer effects. Most handlers perform none, and
// then nothing sees the context while they run, so it can stay as it is.
namespace squid_direct_operations;
namespace wasm = squid_direct_writer;
import direct.writer;
import std;

// An operation with one possible handler: `called` is the function of that
// handler. The frame is at `table` in the context, and the entry at `entry` in it.
struct Target { operation: u32, called: u32, table: u32, entry: u32 }
struct Step { opcode: u8, at: i64, operand: u32 }
struct Cut { from: i64, to: i64 }
struct Edge { caller: u32, next: i64 }
let none: i64 = -1;

// Reads the instructions of a body. Only the first operand of each is kept.
fn read(code: const u8[:], steps: Step[>..<]&) -> bool {
    steps.clear();
    var at: i64 = 0;
    let groups, valid = wasm::codeU32(code, at);
    if !valid { return false; }
    for _ in 0..(groups as i64) {
        let _, ok = wasm::codeU32(code, at);
        if !ok { return false; }
        at += 1;
    }
    while at < code.len {
        let start = at;
        let opcode = code[at];
        at += 1;
        var operand: u32 = 0;
        let has_index = opcode == wasm::OP_call || opcode == wasm::OP_return_call || opcode == 0xd2 ||
            (opcode >= wasm::OP_local_get && opcode <= wasm::OP_global_set);
        if has_index {
            let index, ok = wasm::codeU32(code, at);
            if !ok { return false; }
            operand = index;
        } else if opcode == wasm::OP_call_indirect || opcode == wasm::OP_return_call_indirect {
            let sig, ok1 = wasm::codeU32(code, at);
            if !ok1 { return false; }
            let _, ok2 = wasm::codeU32(code, at);
            if !ok2 { return false; }
            operand = sig;
        } else if opcode == 0x1c { // typed select
            let count, ok = wasm::codeU32(code, at);
            if !ok { return false; }
            at += count;
        } else if !wasm::skipCodeOperand(code, at, opcode) { return false; }
        steps.push(Step { opcode, start, operand });
    }
    return at == code.len;
}

// Whether each function can see the context: it reads or writes it, or calls
// something that can. Functions of the host and closures always count.
fn findUsers(module: const wasm::Module&, context: u32, targets: const Target[:], uses: bool[>..<]&, steps: Step[>..<]&) {
    let imports = module.imports.len;
    let count = imports + module.functions.len;
    uses.clear();
    uses.resize(count, false);
    var callers: i64[>..<] = [];
    callers.resize(count, none);
    var edges: Edge[>..<] = [];
    var work: u32[>..<] = [];
    for i in 0..imports { uses[i] = true; }
    for target in targets { uses[target.operation] = true; }
    for function, i in module.functions {
        let index = imports + i;
        if !uses[index] {
            if !read(wasm::text(module, function.body), steps) { uses[index] = true; }
            for step in steps {
                let is_context = (step.opcode == wasm::OP_global_get || step.opcode == wasm::OP_global_set) && step.operand == context;
                if is_context || step.opcode == wasm::OP_call_indirect || step.opcode == wasm::OP_return_call_indirect { uses[index] = true; }
                if uses[index] { break; }
            }
        }
        if uses[index] { continue; }
        for step in steps {
            if step.opcode != wasm::OP_call && step.opcode != wasm::OP_return_call { continue; }
            edges.push(Edge { caller: index as! u32, next: callers[step.operand] });
            callers[step.operand] = edges.len - 1;
        }
    }
    for i in 0..count { if uses[i] { work.push(i as! u32); } }
    while work.len != 0 {
        var at = callers[work.pop()];
        while at != none {
            let edge = edges[at];
            if !uses[edge.caller] { uses[edge.caller] = true; work.push(edge.caller); }
            at = edge.next;
        }
    }
}

// Whether a handler function reads its environment parameter (local 0).
fn readsEnv(module: const wasm::Module&, fn_idx: u32, steps: Step[>..<]&) -> bool {
    let idx = fn_idx as i64 - module.imports.len;
    if idx < 0 || idx >= module.functions.len { return true; }
    if !read(wasm::text(module, module.functions[idx].body), steps) { return true; }
    for step in steps {
        if step.opcode == wasm::OP_local_get && step.operand == 0 { return true; }
    }
    return false;
}

fn isWorkerSig(module: const wasm::Module&, sig_idx: u32) -> bool {
    let sig = module.signatures[sig_idx];
    if sig.params.len != 4 || sig.results.len != 1 { return false; }
    let p = wasm::types(module, sig.params);
    let r = wasm::types(module, sig.results);
    return p[0] == wasm::VT_i32 && p[1] == wasm::VT_i32 && p[2] == wasm::VT_i32 && p[3] == wasm::VT_i32 && r[0] == wasm::VT_i32;
}

fn seedTableSig(module: const wasm::Module&, sig: u32, count: i64, live: bool[>..<]&, work: u32[>..<]&, need_table_all: bool&) {
    let imports = module.imports.len;
    for index in module.table {
        let idx = index as i64;
        if idx >= count { continue; }
        if idx < imports {
            need_table_all = true;
            if !live[idx] { live[idx] = true; work.push(index); }
        } else if !live[idx] && module.functions[idx - imports].signature == sig {
            live[idx] = true;
            work.push(index);
        }
    }
}

// Functions reachable from exports, start, or reachable indirect/table dispatch.
fn findLive(module: const wasm::Module&, orig_count: i64, targets: const Target[:], live: bool[>..<]&, steps: Step[>..<]&) {
    let imports = module.imports.len;
    let count = imports + orig_count;
    live.clear();
    live.resize(count, false);
    var work: u32[>..<] = [];
    var table_all = false;
    var sig_live: bool[>..<] = [];
    sig_live.resize(module.signatures.len, false);
    for item in module.exports {
        if item.kind == wasm::EXPORT_function && (item.index as i64) < count && !live[item.index] {
            live[item.index] = true;
            work.push(item.index);
        } else if item.kind == wasm::EXPORT_table {
            table_all = true;
        }
    }
    if module.has_start && (module.start as i64) < count && !live[module.start] {
        live[module.start] = true;
        work.push(module.start);
    }
    if table_all {
        for index in module.table {
            if (index as i64) < count && !live[index] {
                live[index] = true;
                work.push(index);
            }
        }
    }
    var next: i64 = 0;
    while next < work.len {
        let fn_idx = work[next];
        next += 1;
        if (fn_idx as i64) < imports { continue; }
        // Rewritten monomorphic operation trampolines will replace their original
        // indirect call with a direct call to `target.called`. Follow `target.called`
        // directly so the stale trampoline's `call_indirect` cannot root dead table entries.
        var rewritten = false;
        for target in targets {
            if target.operation == fn_idx {
                rewritten = true;
                if (target.called as i64) < count && !live[target.called] {
                    live[target.called] = true;
                    work.push(target.called);
                }
                break;
            }
        }
        if rewritten { continue; }
        let i = (fn_idx as i64) - imports;
        if !read(wasm::text(module, module.functions[i].body), steps) {
            for j in 0..count { live[j] = true; }
            return;
        }
        var need_table_all = false;
        for step in steps {
            if step.opcode == wasm::OP_call || step.opcode == wasm::OP_return_call {
                if (step.operand as i64) < imports {
                    let imp = module.imports[step.operand];
                    let mod_name = wasm::text(module, imp.module);
                    let mem_name = wasm::text(module, imp.name);
                    if mod_name == "squid:debug" && mem_name == "trace" {
                    } else if mod_name == "squid:par" && mem_name == "dispatch" {
                        for s_idx in 0..sig_live.len {
                            if !sig_live[s_idx] && isWorkerSig(module, s_idx as! u32) {
                                sig_live[s_idx] = true;
                                if !table_all { seedTableSig(module, s_idx as! u32, count, live, work, need_table_all); }
                            }
                        }
                    } else {
                        need_table_all = true;
                    }
                }
                if (step.operand as i64) < count && !live[step.operand] {
                    live[step.operand] = true;
                    work.push(step.operand);
                }
            } else if step.opcode == 0xd2 {
                if (step.operand as i64) < count && !live[step.operand] {
                    live[step.operand] = true;
                    work.push(step.operand);
                }
            } else if step.opcode == wasm::OP_table_get {
                need_table_all = true;
            } else if step.opcode == wasm::OP_call_indirect || step.opcode == wasm::OP_return_call_indirect {
                let sig = step.operand as i64;
                if sig >= sig_live.len { need_table_all = true; }
                else if !sig_live[sig] {
                    sig_live[sig] = true;
                    if !table_all { seedTableSig(module, step.operand, count, live, work, need_table_all); }
                }
            }
        }
        if need_table_all && !table_all {
            table_all = true;
            for index in module.table {
                if (index as i64) < count && !live[index] {
                    live[index] = true;
                    work.push(index);
                }
            }
        }
    }
}

struct Promoted { table: u32, global: u32, is_env: bool }
root struct SyncPlan { context: u32 = 0, promoted: Promoted[>..] = [] }

fn load(out: u8[>..<]&, offset: u32) { out.push(wasm::OP_i32_load); wasm::uleb(out, 2); wasm::uleb(out, offset); }
fn indexed(out: u8[>..<]&, opcode: u8, index: u32) { out.push(opcode); wasm::uleb(out, index); }
fn findPromoted(promoted: const Promoted[:], table: u32) -> i64 {
    for p, i in promoted { if p.table == table { return i; } }
    return none;
}
fn writeOperation(module: const wasm::Module&, context: u32, target: Target, sees_context: bool,
    needs_env: bool, promoted: const Promoted[:], sync_fn: u32, out: u8[>..<]&) {
    let signature = module.functions[target.operation - module.imports.len].signature;
    let params = module.signatures[signature].params.len as! u32;
    if !sees_context && !needs_env {
        out.clear();
        wasm::uleb(out, 0);
        out.push(wasm::OP_i32_const);
        out.push(0);
        for param in 1..params { indexed(out, wasm::OP_local_get, param); }
        indexed(out, wasm::OP_call, target.called);
        out.push(wasm::OP_end);
        return;
    }
    let pi = if !sees_context { findPromoted(promoted, target.table) } else { none };
    if pi != none {
        let p = promoted[pi];
        out.clear();
        wasm::uleb(out, 0);
        indexed(out, wasm::OP_global_get, p.global);
        if !p.is_env { load(out, target.entry + 4); }
        for param in 1..params { indexed(out, wasm::OP_local_get, param); }
        indexed(out, wasm::OP_call, target.called);
        out.push(wasm::OP_end);
        return;
    }
    // The context to come back to, and the frame.
    let saved = params;
    let frame = params + 1;
    out.clear();
    wasm::uleb(out, if sees_context { 1 } else { 0 });
    if sees_context { wasm::uleb(out, 2); out.push(wasm::VT_i32); }
    indexed(out, wasm::OP_global_get, context);
    if sees_context { indexed(out, wasm::OP_local_tee, saved); }
    load(out, target.table);
    if sees_context {
        indexed(out, wasm::OP_local_tee, frame);
        load(out, target.entry + 8);
        if sync_fn != 0 { indexed(out, wasm::OP_call, sync_fn); }
        else { indexed(out, wasm::OP_global_set, context); }
        indexed(out, wasm::OP_local_get, frame);
    }
    load(out, target.entry + 4);
    // The first parameter is the environment of the operation, which has none.
    for param in 1..params { indexed(out, wasm::OP_local_get, param); }
    indexed(out, wasm::OP_call, target.called);
    if sees_context {
        indexed(out, wasm::OP_local_get, saved);
        if sync_fn != 0 { indexed(out, wasm::OP_call, sync_fn); }
        else { indexed(out, wasm::OP_global_set, context); }
    }
    out.push(wasm::OP_end);
}

fn writeSyncContext(context: u32, promoted: const Promoted[:], out: u8[>..<]&) {
    var has_env = false;
    for p in promoted { if p.is_env { has_env = true; break; } }
    out.clear();
    wasm::uleb(out, if has_env { 1 } else { 0 });
    if has_env { wasm::uleb(out, 1); out.push(wasm::VT_i32); }
    indexed(out, wasm::OP_local_get, 0);
    indexed(out, wasm::OP_global_set, context);
    indexed(out, wasm::OP_local_get, 0);
    out.push(wasm::OP_if_);
    out.push(0x40);
    for p in promoted {
        indexed(out, wasm::OP_local_get, 0);
        load(out, p.table);
        if p.is_env {
            indexed(out, wasm::OP_local_tee, 1);
            out.push(wasm::OP_if_);
            out.push(0x40);
            indexed(out, wasm::OP_local_get, 1);
            load(out, 4);
            indexed(out, wasm::OP_global_set, p.global);
            out.push(wasm::OP_else_);
            out.push(wasm::OP_i32_const);
            out.push(0);
            indexed(out, wasm::OP_global_set, p.global);
            out.push(wasm::OP_end);
        } else {
            indexed(out, wasm::OP_global_set, p.global);
        }
    }
    out.push(wasm::OP_else_);
    for p in promoted {
        out.push(wasm::OP_i32_const);
        out.push(0);
        indexed(out, wasm::OP_global_set, p.global);
    }
    out.push(wasm::OP_end);
    out.push(wasm::OP_end);
}

// The end of the part of a body that runs in the context set by the five
// instructions from `first` on, if nothing in it sees the context: the place of
// the instruction that sets the old one again. Otherwise `none`.
fn findSwitch(steps: const Step[:], first: i64, context: u32, uses: const bool[:]) -> i64 {
    if first + 5 >= steps.len || steps[first].opcode != wasm::OP_global_get || steps[first].operand != context ||
        steps[first + 1].opcode != wasm::OP_local_set || steps[first + 2].opcode != wasm::OP_local_get ||
        steps[first + 3].opcode != wasm::OP_i32_load || steps[first + 4].opcode != wasm::OP_global_set ||
        steps[first + 4].operand != context { return none; }
    let saved = steps[first + 1].operand;
    for at in first + 5..steps.len {
        let step = steps[at];
        let opcode = step.opcode;
        if (opcode == wasm::OP_global_get || opcode == wasm::OP_global_set) && step.operand == context {
            let is_back = opcode == wasm::OP_global_set && steps[at - 1].opcode == wasm::OP_local_get && steps[at - 1].operand == saved;
            return if is_back { at } else { none };
        }
        // Another way out would leave the wrong context.
        if (opcode >= wasm::OP_block && opcode <= wasm::OP_return_) || opcode == wasm::OP_unreachable_ ||
            (opcode >= wasm::OP_call_indirect && opcode <= wasm::OP_return_call_indirect) ||
            (opcode == wasm::OP_call && uses[step.operand]) ||
            ((opcode == wasm::OP_local_set || opcode == wasm::OP_local_tee) && step.operand == saved) { return none; }
    }
    return none;
}

fn run(module: wasm::Module&, context: u32, targets: const Target[:], uniform_effects: const bool[:], plan: SyncPlan&) {
    plan.context = context;
    plan.promoted.clear();
    var steps: Step[>..<] = [];
    var uses: bool[>..<] = [];
    var out: u8[>..<] = [];
    let orig_count = module.functions.len;
    findUsers(module, context, targets, uses, steps);
    // Only promote effect globals if every function body parses cleanly so every global.set context is caught.
    var all_readable = targets.len != 0;
    if all_readable {
        for i in 0..orig_count {
            if !read(wasm::text(module, module.functions[i].body), steps) { all_readable = false; break; }
        }
    }
    var needs_env: bool[>..<] = [];
    for target in targets { needs_env.push(readsEnv(module, target.called, steps)); }
    var promoted: Promoted[>..<] = [];
    var sync_fn: u32 = 0;
    if all_readable {
        var live: bool[>..<] = [];
        findLive(module, orig_count, targets, live, steps);
        for target, t in targets {
            if uses[target.called] || !needs_env[t] || !live[target.operation] || findPromoted(promoted[..], target.table) != none { continue; }
            let effect = (target.table / 4) as i64;
            let is_env = effect < uniform_effects.len && uniform_effects[effect];
            let g = wasm::addGlobal(module, wasm::VT_i32, true, 0);
            module.globals[g].effect_env = true;
            promoted.push(Promoted { table: target.table, global: g, is_env: is_env });
        }
        if promoted.len != 0 {
            let sync_sig = wasm::signature(module, [wasm::VT_i32], []);
            sync_fn = wasm::addFunction(module, sync_sig);
            module.functions[sync_fn - module.imports.len].separate = true;
            wasm::setName(module, sync_fn, "runtime.set_effect_context");
            writeSyncContext(context, promoted[..], out);
            wasm::setBody(module, sync_fn, out[..]);
            uses.push(true);
        }
    }
    let imports = module.imports.len;
    for target, t in targets {
        if (target.called as i64) >= imports { module.functions[target.called - imports].effect_handler = true; }
        if (target.operation as i64) >= imports { module.functions[target.operation - imports].effect_trampoline = true; }
        writeOperation(module, context, target, uses[target.called], needs_env[t], promoted[..], sync_fn, out);
        wasm::setBody(module, target.operation, out[..]);
    }
    var cuts: Cut[>..<] = [];
    for i in 0..orig_count {
        let body = module.functions[i].body;
        if !uses[module.imports.len + i] || !read(wasm::text(module, body), steps) { continue; }
        cuts.clear();
        for first in 0..steps.len {
            let last = findSwitch(steps[..], first, context, uses[..]);
            if last == none { continue; }
            // The old context stays in its local, where nothing reads it.
            cuts.push(Cut { from: steps[first + 2].at, to: steps[first + 5].at });
            cuts.push(Cut { from: steps[last - 1].at, to: steps[last + 1].at });
        }
        if cuts.len == 0 { continue; }
        out.clear();
        var from: i64 = 0;
        for cut in cuts {
            out.append(wasm::text(module, body)[from..cut.from]);
            from = cut.to;
        }
        out.append(wasm::text(module, body)[from..]);
        wasm::setBody(module, (module.imports.len + i) as! u32, out[..]);
    }
    if sync_fn != 0 {
        for p in promoted { plan.promoted.push(p); }
        for i in 0..orig_count {
            let body = module.functions[i].body;
            if !uses[module.imports.len + i] || !read(wasm::text(module, body), steps) { continue; }
            var found = false;
            for step in steps {
                if step.opcode == wasm::OP_global_set && step.operand == context { found = true; break; }
            }
            if !found { continue; }
            let text = wasm::text(module, body);
            out.clear();
            var from: i64 = 0;
            for step, k in steps {
                if step.opcode != wasm::OP_global_set || step.operand != context { continue; }
                out.append(text[from..step.at]);
                indexed(out, wasm::OP_call, sync_fn);
                from = if k + 1 < steps.len { steps[k + 1].at } else { text.len };
            }
            out.append(text[from..]);
            wasm::setBody(module, (module.imports.len + i) as! u32, out[..]);
        }
    }
}

// After inlining and pruning, drop any promoted globals that no remaining function reads.
// Returns true when `runtime.set_effect_context` was unlinked from all callers and can be pruned.
fn trimUnused(module: wasm::Module&, plan: const SyncPlan&) -> bool {
    if plan.promoted.len == 0 { return false; }
    let imports = module.imports.len;
    var sync_i: i64 = none;
    for item, idx in module.names {
        if idx < imports || idx >= imports + module.functions.len || !item.present { continue; }
        if wasm::text(module, item.text) == "runtime.set_effect_context" {
            sync_i = idx - imports;
            break;
        }
    }
    if sync_i == none { return false; }
    let sync_fn = (imports + sync_i) as! u32;
    var steps: Step[>..<] = [];
    var read_globals: bool[>..<] = [];
    read_globals.resize(module.globals.len, false);
    var sync_pinned = false;
    for item in module.exports {
        if item.kind == wasm::EXPORT_function && item.index == sync_fn { sync_pinned = true; }
    }
    if module.has_start && module.start == sync_fn { sync_pinned = true; }
    for index in module.table {
        if index == sync_fn { sync_pinned = true; }
    }
    for i in 0..module.functions.len {
        if i == sync_i { continue; }
        if !read(wasm::text(module, module.functions[i].body), steps) { return false; }
        for step in steps {
            if step.opcode == wasm::OP_global_get && (step.operand as i64) < read_globals.len {
                read_globals[step.operand] = true;
            } else if step.opcode == 0xd2 && step.operand == sync_fn {
                sync_pinned = true;
            }
        }
    }
    var kept: Promoted[>..<] = [];
    for p in plan.promoted {
        if (p.global as i64) < read_globals.len && read_globals[p.global] { kept.push(p); }
    }
    if kept.len == plan.promoted.len { return false; }
    var out: u8[>..<] = [];
    if kept.len != 0 {
        writeSyncContext(plan.context, kept[..], out);
        wasm::setBody(module, sync_fn, out[..]);
        return false;
    }
    if sync_pinned {
        out.clear();
        wasm::uleb(out, 0);
        indexed(out, wasm::OP_local_get, 0);
        indexed(out, wasm::OP_global_set, plan.context);
        out.push(wasm::OP_end);
        wasm::setBody(module, sync_fn, out[..]);
        return false;
    }
    for i in 0..module.functions.len {
        if i == sync_i { continue; }
        let body = module.functions[i].body;
        if !read(wasm::text(module, body), steps) { continue; }
        var found = false;
        for step in steps {
            if (step.opcode == wasm::OP_call || step.opcode == wasm::OP_return_call) && step.operand == sync_fn {
                found = true;
                break;
            }
        }
        if !found { continue; }
        let text = wasm::text(module, body);
        out.clear();
        var from: i64 = 0;
        for step, k in steps {
            if (step.opcode != wasm::OP_call && step.opcode != wasm::OP_return_call) || step.operand != sync_fn { continue; }
            out.append(text[from..step.at]);
            indexed(out, wasm::OP_global_set, plan.context);
            if step.opcode == wasm::OP_return_call { out.push(wasm::OP_return_); }
            from = if k + 1 < steps.len { steps[k + 1].at } else { text.len };
        }
        out.append(text[from..]);
        wasm::setBody(module, (imports + i) as! u32, out[..]);
    }
    return true;
}
