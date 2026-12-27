// Confirm a candidate against two checked builds. No fixes are published:
// removing an allocation can change heap exhaustion and trap order.
import std;
import source;
import project;
import generators;
import wire;
import runtime;
import wasi_link;
import lint;
import performance_patterns;
import performance_project;
import parse.token;
namespace tok = squid_parse_token;

// Send the complete source on each request. Earlier alternatives never
// become the source for a subsequent comparison, even after a rejection.
fn compile_probe(session: OverlaySession&, path: Text, source: Text, wasm: u8[>..]&) -> bool {
    var meta: u8[>..] = [];
    let overlay = [Generated {path,"","","",0,source.len}];
    if !project_exchange(session,true,overlay,source,meta,wasm) { return false; }
    return session.success == (wasm.len > 0);
}

struct Helper { index: i64, copies: i64 }

fn literal_loop(p: Probe) -> bool {
    return p.kind == Pattern.LiteralPair || p.kind == Pattern.LiteralRange;
}

fn input_matches(entry: Export, owner: Subject) -> bool {
    if entry.stream || entry.constant { return false; }
    let param = type_name(entry.param);
    if owner.storage.len == 0 { return param == owner.element; }
    return param == str(owner.storage,"[",owner.element,"]")[..];
}

// Keep the checked export contract for io. Ordinary functions have no ABI
// entry. Require a concrete source pattern, a unique emitted instance and
// matching lowered signatures in the two builds of the real caller.
fn cost_of(wasm: Text, p: Probe, cost: BodyCost&, caller: Text = "") -> bool {
    var abi: Export[>..] = [];
    if !exports(wasm,abi) || abi.len == 0 { return false; }
    let selected = select_function(abi,p.owner.name);
    if p.owner.helper {
        if selected >= 0 { return false; }
    } else {
        if selected < 0 || !input_matches(abi[selected],p.owner) { return false; }
        cost.result = abi[selected].result;
    }
    var names = Cursor {data:section(wasm,"name"),..};
    let actual = if caller.len > 0 { caller } else { p.caller };
    if actual.len > 0 {
        if named_index(wasm,p.owner.name) != -1 { return false; }
        let wrapper = select_function(abi,actual);
        if wrapper < 0 || abi[wrapper].stream || abi[wrapper].constant { return false; }
        if p.owner.element.len > 0 && !input_matches(abi[wrapper],p.owner) { return false; }
    }
    let target = named_index(wasm,if actual.len > 0 { actual } else { p.owner.name });
    if target < 0 { return false; }
    var open_array = -1;
    var create = -1;
    var helpers: Helper[>..] = [];
    let check_filter = p.kind == Pattern.FilterSize || p.kind == Pattern.FilterEndpoint ||
                       (p.kind == Pattern.ArrayReduction && p.operation == "filter");
    let check_map = p.kind == Pattern.TransformSize || (p.kind == Pattern.ArrayReduction && p.operation == "map");
    while names.ok && names.pos < names.data.len {
        let kind = byte(names);
        var map = Cursor {data:string(names),..};
        if kind != 1 { continue; }
        let n = count(map);
        for i in n {
            let idx = leb(map);
            let name = string(map);
            if name == "runtime.open_array" { open_array = idx; }
            if name == "runtime.create" { create = idx; }
            if starts_with(name,"named.Array.slice#") || starts_with(name,"named.View.to_array#") {
                helpers.push(Helper {idx,1});
            } else if starts_with(name,"named.Array.concat#") { helpers.push(Helper {idx,2}); }
            else if ((check_filter && starts_with(name,"named.filter#")) ||
                     (check_map && starts_with(name,"named.map#"))) {
                helpers.push(Helper {idx,0});
            }
        }
        if !done(map) { return false; }
    }
    if !done(names) || !body_cost(wasm,target,cost,p.owner.helper || literal_loop(p)) { return false; }
    // A module can contain several specializations. Resolve the actual
    // direct call, then verify its allocation and bulk transfer counts.
    for call in cost.calls {
        if call.index == open_array || call.index == create {
            if call.index == open_array { cost.array_sites++; }
            cost.allocations++;
            if call.in_loop { cost.loop_allocations++; }
            continue;
        }
        for helper in helpers {
            if call.index != helper.index { continue; }
            var body = BodyCost {..};
            if !body_cost(wasm,call.index,body) || body.copies != helper.copies ||
               body.fills != 0 { return false; }
            if helper.copies == 0 {
                if call.in_loop || body.loops != 1 || body.loads == 0 { return false; }
                cost.loops += body.loops;
                cost.loads += body.loads;
                cost.loop_simd = cost.loop_simd || body.loop_simd;
            } else if body.loops != 0 { return false; }
            for inner in body.calls {
                if inner.index == open_array || inner.index == create { body.allocations++; }
            }
            if body.allocations != 1 { return false; }
            cost.helper_calls++;
            cost.allocations++;
            cost.copies += body.copies;
            if call.in_loop { cost.loop_allocations++; cost.loop_copies += body.copies; }
        }
    }
    return true;
}

// The name section indexes imports before definitions. Only accept function
// imports and the concrete numeric signatures produced by Squid.
fn lowered_body(wasm: Text, index: i64, allow_imports: bool = true) -> Text,Text {
    var r = Cursor {data:wasm,pos:8,..};
    var types_at = 0;
    var defs_at = 0;
    var target = index;
    while r.ok && r.pos < wasm.len {
        let kind = byte(r);
        let at = r.pos;
        var sec = Cursor {data:string(r),..};
        if !r.ok { break; }
        if kind == 1 { types_at = at; }
        if kind == 2 {
            let n = count(sec);
            // Existing io rules remain restricted to self-contained modules.
            if target < n || (!allow_imports && n != 0) { return "",""; }
            for i in n {
                let _ = string(sec);
                let _ = string(sec);
                if byte(sec) != 0 { return "",""; }
                let _ = leb(sec);
            }
            if !done(sec) { return "",""; }
            target -= n;
        }
        if kind == 3 { defs_at = at; }
        if kind != 10 { continue; }
        if types_at == 0 || defs_at == 0 { break; }
        var a = Cursor {data:wasm,pos:types_at,..};
        var b = Cursor {data:wasm,pos:defs_at,..};
        let types = string(a);
        var defs = Cursor {data:string(b),..};
        var table = Cursor {data:types,..};
        let n = count(sec);
        if target < 0 || target >= n || n != count(defs) { break; }
        for i in target {
            let _ = leb(defs);
            let _ = string(sec);
        }
        let sig = leb(defs);
        let body = string(sec);
        if !defs.ok || !sec.ok || sig >= count(table) { break; }
        for i in sig+1 {
            let start = table.pos;
            if byte(table) != 0x60 { return "",""; }
            for group in 2 {
                let values = string(table);
                if !table.ok { return "",""; }
                for v in values {
                    // Host imports earlier in the type section may carry an
                    // externref. Never infer a scalar helper from a reference.
                    if i != sig && (v == 0x6f || v == 0x70) { continue; }
                    if v < 0x7b || v > 0x7f { return "",""; }
                }
            }
            if i == sig { return body,types[start..table.pos]; }
        }
    }
    return "","";
}

fn body_cost(wasm: Text, target: i64, cost: BodyCost&, allow_imports: bool = true) -> bool {
    let body,sig = lowered_body(wasm,target,allow_imports);
    if body.len == 0 { return false; }
    var refs: Fix[>..] = [];
    cost.signature = sig;
    cost.index = target;
    return scan_body(body,refs,-1,-1,cost);
}

// A dropped helper renumbers later call targets. Compare the other
// functions instruction for instruction, allowing only that renumbering.
fn same_body(body: Text, changed: Text, drop: i64) -> bool {
    if drop < 0 { return body == changed; }
    var refs: Fix[>..] = [];
    if !scan_body(body,refs,-1,-1) { return false; }
    var r = Cursor {data:changed,..};
    var from = 0;
    for ref in refs {
        if ref.kind != RefKind.Function || ref.index < drop { continue; }
        if ref.index == drop || take(r,ref.start-from) != body[from..ref.start] ||
           leb(r) != ref.index-1 { return false; }
        from = ref.end;
    }
    return r.ok && changed[r.pos..] == body[from..];
}

// A literal loop can cross the inlining threshold and move unrelated
// work into another helper. Only one body may change. The exception for
// a verified forwarding export allows its one callee to disappear.
fn isolated_body(original: Text, changed: Text, target: i64, drop: i64) -> bool {
    if drop < 0 && section(original,"name") != section(changed,"name") { return false; }
    if section(original,"squid:abi") != section(changed,"squid:abi") { return false; }
    var a = Cursor {data:original,pos:8,..};
    var b = Cursor {data:changed,pos:8,..};
    var offset = 0;
    var found = false;
    while a.ok && b.ok && a.pos < original.len && b.pos < changed.len {
        let kind = byte(a);
        if kind != byte(b) { return false; }
        var x = Cursor {data:string(a),..};
        var y = Cursor {data:string(b),..};
        if kind == 0 { continue; }
        if drop >= 0 && (kind == 2 || kind == 8 || kind == 9) { return false; }
        if kind == 2 { offset = count(x); }
        if drop >= 0 && kind == 7 {
            let n = count(x);
            if n != count(y) { return false; }
            for i in n {
                if string(x) != string(y) { return false; }
                let tag = byte(x);
                if byte(y) != tag { return false; }
                let index = leb(x);
                if tag == 0 && index == drop { return false; }
                if leb(y) != index-((tag == 0 && index > drop) as i64) { return false; }
            }
        } else if kind == 10 || (kind == 3 && drop >= 0) {
            let n = count(x);
            if n != count(y)+((drop >= 0) as i64) || drop >= n { return false; }
            for i in n {
                if kind == 3 {
                    let sig = leb(x);
                    if i != drop && leb(y) != sig { return false; }
                    continue;
                }
                let body = string(x);
                if i == drop { continue; }
                let other = string(y);
                if i+offset-((drop >= 0 && i > drop) as i64) == target {
                    if drop >= 0 && !forwards(body,drop) { return false; }
                    found = true;
                } else if !same_body(body,other,drop) { return false; }
            }
        } else {
            if x.data != y.data { return false; }
            continue;
        }
        if !done(x) || !done(y) { return false; }
    }
    return done(a) && done(b) && found;
}

// A missing function is not evidence that its work vanished. A trivial
// forwarding export is the one case where its new body is a like-for-like
// comparison. Accept only the compiler's straight-line forwarding shape.
fn forwards(body: Text, target: i64) -> bool {
    var r = Cursor {data:body,..};
    let groups = count(r);
    for i in groups { let _ = leb(r); let _ = byte(r); }
    if take(r,2) != "\x02\x40" { return false; }
    var arg = 0;
    while r.pos < body.len && body[r.pos] == 0x20 {
        r.pos++;
        if leb(r) != arg { return false; }
        arg++;
    }
    if byte(r) != 0x10 || leb(r) != target || byte(r) != 0x21 { return false; }
    let result = leb(r);
    return take(r,2) == "\x0b\x20" && leb(r) == result && byte(r) == 0x0b && done(r);
}

// Distinguish an inlined binding (-1) from malformed metadata or multiple
// emitted specializations (-2). The Wasm name does not encode the module.
fn named_index(wasm: Text, requested: Text) -> i64 {
    var r = Cursor {data:section(wasm,"name"),..};
    let prefix = str("named.",requested,"#");
    var found = -1;
    while r.ok && r.pos < r.data.len {
        let kind = byte(r);
        var map = Cursor {data:string(r),..};
        if kind != 1 { continue; }
        for i in count(map) {
            let index = leb(map);
            if starts_with(string(map),prefix) {
                if found >= 0 { return -2; }
                found = index;
            }
        }
        if !done(map) { return -2; }
    }
    if !done(r) || r.data.len == 0 { return -2; }
    return found;
}

fn inlined_cost(original: Text, changed: Text, p: Probe, before: const BodyCost&, after: BodyCost&) -> bool {
    if p.caller.len > 0 || named_index(changed,p.owner.name) != -1 { return false; }
    var abi: Export[>..] = [];
    if !exports(original,abi) { return false; }
    var caller = -1;
    for entry,i in abi {
        if entry.constant || entry.stream { continue; }
        let index = named_index(original,entry.name);
        if index < 0 { continue; }
        let body,sig = lowered_body(original,index);
        if sig != before.signature || !forwards(body,before.index) { continue; }
        if caller >= 0 { return false; }
        caller = i;
    }
    return caller >= 0 && cost_of(changed,p,after,abi[caller].name);
}

fn performance_lint(path: Text, s: Text, w: const Word[:], issues: Issue[>..]&, messages: u8[>..]&, consumer: Text) -> bool {
    // Reject library-only files before the more expensive pattern walk.
    // An explicit consumer can still make their helpers reachable.
    var test_mode = false;
    if consumer.len == 0 && !select_entry(w,test_mode) { return true; }
    var probes: Probe[>..] = [];
    var identity = -1;  // Resolve unqualified generator callbacks once per file.
    var start = 0;
    for t,i in w {
        if i > 0 && t.indent == 0 && t.starts_statement && t.tag != tok::comment {
            candidate(s,w,w[start..i],probes,identity);
            start = i;
        }
    }
    candidate(s,w,w[start..],probes,identity);
    if probes.len == 0 { return true; }
    // A project may define a different iterator for Range. Check only
    // cost probes here so unrelated numeric fixes remain available.
    for t,i in w {
        if t.text == "Range" && one_of(at(w,i-1),"type func io const as { ,") { return true; }
    }
    if disables_prelude(w) || overrides_builtins(w) { return true; }
    let file = absolute(path);
    let entry = if consumer.len == 0 { str(file) } else { absolute(consumer) };
    var cmd = str(tool("SQUIDC_BIN","squidc"),"\0serve-project\0");
    let local = matching_paths(file,entry,true);
    if local {
        if consumer.len > 0 && !select_entry(w,test_mode) { return true; }
    } else {
        var src: u8[>..] = [];
        var words: Word[>..] = [];
        var layout: u32[>..] = [];
        if !read_file(entry,src) || !scan(src,words,layout) || disables_prelude(words) ||
           overrides_builtins(words) || !select_entry(words,test_mode) { return true; }
        // The ABI describes the selected consumer, not exports of its imports.
        var n = 0;
        for p in probes { if p.owner.helper { probes[n] = p; n++; } }
        probes.resize(n);
        if n == 0 { return true; }
    }
    var args: u8[:][>..] = [];
    if test_mode { cmd.append("--test\0"); }
    var prepared: u8[>..] = [];
    if !lint_project(cmd,entry,consumer.len > 0,prepared) { return true; }
    let id = open_channel(cmd,1);
    if id == 0 { return false; }
    var session = OverlaySession {id,..};
    let ok = open_overlay(session,entry,args,prepared) &&
             check_probes(session,if local { entry[..] } else { file[..] },s,w,probes,issues,messages,local);
    let _ = wait_process(id,2);
    close_process(id);
    return ok;
}

fn needs_array_import(p: Probe) -> bool {
    return p.kind == Pattern.Indexed && p.argument.len == 0 && p.alias.len == 0;
}

fn alternative(p: Probe) -> u8[>..] {
    let input = p.owner.input;
    if p.kind == Pattern.LiteralRange { return str(p.argument,"..",p.limit); }
    if p.kind == Pattern.LiteralPair {
        var result = str("squid_lint_pair_step in 0..2:\n");
        for i in p.indent { result.push(' '); }
        format(result,"let ",p.binder," = if squid_lint_pair_step == 0 then ",p.argument," else ",p.second);
        return result;
    }
    if p.kind == Pattern.GeneratedSum { return str("(0..",input,") |> ",p.alias,".map ",p.argument," |> ",p.alias,".sum"); }
    if p.kind == Pattern.Indexed {
        if needs_array_import(p) { return str("array.last ",input); }
        if p.argument.len > 0 { return str(input,".get ",p.argument); }
        return str(p.alias,".last ",input);
    }
    if p.kind == Pattern.SkipCount { return str("(",input,".slice_clamped ",p.argument," ",input,".length).length"); }
    if p.kind == Pattern.ReverseQuery {
        if p.alias.len == 0 { return str(input,".",p.operation); }
        return str(p.alias,".",p.operation," ",input);
    }
    if p.kind == Pattern.FilterEndpoint { return str(p.alias,".",p.operation," ",p.argument," ",input); }
    if p.kind == Pattern.ArrayReduction { return str(input," |> ",p.alias,".",p.operation," ",p.argument," |> ",p.alias,".sum"); }
    if p.kind == Pattern.Pipeline || p.kind == Pattern.ZipBuffer { return []; }
    if p.kind == Pattern.TransformSize && p.owner.storage.len > 0 { return str(input,".length"); }
    if p.kind == Pattern.FilterSize {
        if p.empty { return str("not (",p.alias,".any ",p.argument," ",input,")"); }
        return str(p.alias,".count ",p.argument," ",input);
    }
    if p.kind == Pattern.SliceSize { return str(p.argument); }
    if p.kind == Pattern.Window {
        var view = str("&",input,"[",p.argument,"..");
        if p.limit >= 0 { format(view,p.limit); }
        view.push(']');
        return view;
    }
    if p.kind == Pattern.View && p.argument.len > 0 { return str(p.argument); }
    if p.kind == Pattern.Fill {
        if p.empty { return str("(",p.argument," == 0)"); }
        return str(p.argument);
    }
    if p.kind == Pattern.Count && p.owner.storage.len > 0 { return str(input,".length"); }
    if p.kind == Pattern.ConcatSize { return str("(",input,".length + ",input,".length)"); }
    if p.kind == Pattern.Concat { return str("self.push ",p.argument); }
    if p.kind == Pattern.Range { return str("0..",input); }
    if p.kind == Pattern.GeneratedRange { return str("(0..",input,")"); }
    return str(input);
}

// Report an observed difference in emitted code. Never infer a heap
// allocation, a speedup, or the safety of moving or removing a trap.
fn evidence(p: Probe, before: const BodyCost&, after: const BodyCost&,
            original: Text, replacement: Text, msg: u8[>..]&) -> Text {
    // A direct traversal can vectorize into a main loop and a scalar tail.
    // Compare loop counts only for diagnostics that actually promise fewer loops.
    if before.result != after.result ||
       after.allocations > before.allocations || after.copies > before.copies ||
       after.fills > before.fills { return ""; }
    let allocations = before.allocations-after.allocations;
    let copies = before.copies-after.copies;
    let fills = before.fills-after.fills;
    let loop_allocations = before.loop_allocations-after.loop_allocations;
    let loop_copies = before.loop_copies-after.loop_copies;
    let loop_fills = before.loop_fills-after.loop_fills;
    if literal_loop(p) {
        if allocations != 1 || before.array_sites != after.array_sites+1 || copies != 0 || fills != 0 ||
           before.loads <= after.loads ||
           before.loops < after.loops || before.calls.len <= after.calls.len ||
           (before.loop_simd && !after.loop_simd) { return ""; }
        msg.append("Wasm emits an array allocation and element loads for this loop. ");
        if p.kind == Pattern.LiteralRange {
            format(msg,"The ordered range `",replacement,"` removes one allocation site");
        } else {
            msg.append("A two-step range selecting the same constants in order removes one allocation site");
        }
        msg.append(". Check allocation traps and benchmark before changing the loop");
        return "LITERAL_LOOP_ARRAY";
    }
    if p.kind == Pattern.Indexed || p.kind == Pattern.SkipCount {
        if before.loops != 1 || after.loops != 0 || before.loads == 0 ||
           before.calls.len != 0 || after.calls.len != 0 || before.copies != 0 || before.fills != 0 { return ""; }
        if p.kind == Pattern.SkipCount {
            msg.append(str("Wasm emits a loop to count the remaining elements.",
                           " Compare `",replacement,"` to clamp the offset and read the length directly"));
            return "ITER_SKIP_COUNT";
        }
        msg.append("Wasm emits a loop with element loads for this lookup.");
        if needs_array_import(p) { msg.append(" With `import * as array from \"std/array\"`,"); }
        msg.append(str(" `",replacement,"` returns Maybe without a loop"));
        return "ITER_INDEX";
    }
    if p.kind == Pattern.GeneratedSum {
        if allocations != 1 || before.loads == 0 || before.loop_allocations != 0 ||
           before.copies != 0 || before.fills != 0 || after.loops != 0 || after.calls.len != 0 { return ""; }
        msg.append(str("Wasm allocates and traverses a generated array.",
                       " The checked sum `",replacement,"` emits no loop. Check size and allocation traps"));
        return "GENERATED_SUM";
    }
    if p.kind == Pattern.ReverseQuery {
        if allocations < 1 || before.loads == 0 || after.loops != 0 || after.calls.len != 0 ||
           before.copies != 0 || before.fills != 0 { return ""; }
        msg.append(str("Wasm allocates and loops to build a reversed array.",
                       " Consider `",replacement,"` if changing allocation traps is acceptable"));
        return "REVERSE_QUERY";
    }
    if p.kind == Pattern.ArrayReduction || p.kind == Pattern.FilterEndpoint {
        if allocations != 1 || before.helper_calls != 1 || after.calls.len != 0 ||
           before.copies != 0 || before.fills != 0 || before.loads == 0 ||
           after.loads == 0 || after.loops == 0 { return ""; }
        if p.kind == Pattern.FilterEndpoint {
            if before.loops != 1 || after.loops != 1 { return ""; }
            msg.append(str("Wasm allocates an array of matches for one element.",
                           " Compare `",replacement,"` after checking search direction, early exit and allocation traps"));
            return "FILTER_ENDPOINT";
        }
        if before.loops <= after.loops { return ""; }
        msg.append(str("Wasm allocates a temporary array and emits extra loop sites before summing.",
                       " Consider `",replacement,"` after checking evaluation order and allocation traps"));
        return "ARRAY_REDUCTION";
    }
    if p.kind == Pattern.ZipBuffer {
        if allocations != 1 || loop_allocations != 0 || before.copies != 0 || before.fills != 0 ||
           before.loops <= after.loops || after.loops == 0 || before.loads <= after.loads { return ""; }
        msg.append(str("Wasm allocates a pair buffer and emits extra loop sites for this single traversal.",
                       " Consider removing `",original,"` after checking snapshot semantics and allocation traps"));
        return "ZIP_MATERIALIZATION";
    }
    if p.kind == Pattern.Pipeline {
        if allocations != 1 || after.allocations != 0 || before.fills != 0 || after.copies != 0 ||
           before.loads == 0 || before.loops < after.loops { return ""; }
        if p.argument.len == 0 {
            if copies != 1 { return ""; }
            msg.append("Wasm emits an allocation and a full copy before the reduction.");
        } else {
            if copies != 0 || before.loops == after.loops { return ""; }
            msg.append("Wasm emits an allocation and extra loops before the reduction.");
        }
        msg.append(str(" Try removing `",original,"` if changing allocation traps is acceptable"));
        return "PIPELINE_MATERIALIZATION";
    }
    if p.kind == Pattern.FilterSize || p.kind == Pattern.TransformSize {
        if allocations != 1 || after.allocations != 0 || before.copies != 0 || before.fills != 0 ||
           before.loops == 0 || loop_allocations != 0 { return ""; }
        if p.kind == Pattern.FilterSize {
            if before.loads == 0 || after.loads == 0 || after.loops == 0 { return ""; }
            msg.append(str("Wasm allocates an array of matches just to read its size.",
                           " Consider `",replacement,"` after checking short-circuiting and allocation traps"));
            return "FILTER_SIZE";
        }
        if after.loops != 0 { return ""; }
        msg.append(str("Wasm allocates an array and loops over elements just to read the length.",
                       " Consider `",replacement,"` if changing evaluation or allocation traps is acceptable"));
        return "TRANSFORM_LENGTH";
    }
    if p.kind == Pattern.Duplicate {
        if after.loads == 0 || before.loads != 2*after.loads || before.loops != 2*after.loops ||
           allocations != 0 || copies != 0 || fills != 0 { return ""; }
        msg.append(str("Wasm emits two scans for `",original,"`. Binding the result once halves the",
                       " loop and in-loop load sites. Check effects and traps before reusing the result"));
        return "DUPLICATE_ARRAY_SCAN";
    }
    if p.kind == Pattern.Scan {
        if before.nested_loads == 0 || after.nested_loops != 0 || before.loops != after.loops ||
           allocations != 0 || copies != 0 || fills != 0 { return ""; }
        msg.append(str("Wasm emits loads in a nested loop for `",original,
                       "`. Computing it once before the loop removes the nesting.",
                       " Check effects, traps and empty inputs before moving it"));
        return "REPEATED_ARRAY_SCAN";
    }
    if p.kind == Pattern.Count {
        if before.loops != after.loops+1 || allocations != 0 || copies != 0 || fills != 0 ||
           loop_allocations != 0 || loop_copies != 0 || loop_fills != 0 { return ""; }
        let source = if p.owner.storage.len == 0 { "range" } else { "input" };
        msg.append(str("Wasm emits a loop to count this ",source,". Reading `",replacement,
                       "` removes it. Check trap order before changing evaluation"));
        return "ITER_COUNT_LENGTH";
    }
    let where = if loop_allocations == 1 { " inside a loop" } else { "" };
    if p.kind == Pattern.Fill {
        if allocations != 1 || copies != 0 || fills != 1 || loop_allocations != loop_fills ||
           (loop_fills != 0 && loop_fills != 1) || loop_copies != 0 { return ""; }
        msg.append(str("Wasm allocates and fills an array",where,
                       " just to read its size. Consider `",replacement,
                       "` if changing size or allocation traps is acceptable"));
        return "ARRAY_FILL_SIZE";
    }
    if fills != 0 || loop_fills != 0 { return ""; }
    if p.kind == Pattern.Concat {
        if allocations < 1 || copies < 2 || loop_allocations < 1 || loop_copies < 2 { return ""; }
        msg.append(str("Wasm allocates and copies the growing array inside the loop.",
                       " Consider `",replacement,"` if changing allocation or size traps is acceptable"));
        return "LOOP_CONCAT_APPEND";
    }
    if allocations != 1 || (loop_allocations != 0 && loop_allocations != 1) { return ""; }
    if p.kind == Pattern.ConcatSize {
        if copies != 2 || loop_copies != 2*loop_allocations { return ""; }
        msg.append(str("Wasm allocates and copies both concat inputs",where,
                       " just to read the length. Consider `",replacement,
                       "` only if changing overflow or allocation traps is acceptable"));
        return "CONCAT_LENGTH";
    }
    if p.kind == Pattern.GeneratedRange {
        if copies != 0 || loop_copies != 0 || loop_allocations != 0 ||
           before.loops <= after.loops || before.loads == 0 ||
           before.helper_calls != after.helper_calls { return ""; }
        msg.append(str("Wasm allocates an array of indices and emits extra loop sites.",
                       " Consider binding `",replacement,"` instead if changing size or allocation traps is acceptable"));
        return "GENERATED_RANGE";
    }
    if p.kind == Pattern.Range {
        if copies != 0 || loop_copies != 0 || before.loops <= after.loops { return ""; }
        msg.append(str("Wasm allocates a temporary array and emits extra loops.",
                       " Consider iterating `",replacement,"` directly if changing size or allocation traps is acceptable"));
        return "RANGE_MATERIALIZATION";
    }
    if copies != 1 || loop_allocations != loop_copies { return ""; }
    if p.kind == Pattern.SliceSize {
        msg.append(str("Wasm allocates and copies a slice",where," just to read its length.",
                       " Consider the count `",replacement,"` if changing bounds or allocation traps is acceptable"));
        return "SLICE_LENGTH";
    }
    let use = if p.traversal { "iterating" } else { "reading" };
    let part = if p.kind == Pattern.Window { "a slice" } else if p.kind == Pattern.View || p.owner.storage == "&" {
        "the view"
    } else { "the full array" };
    let operation = if before.helper_calls > after.helper_calls {
        "Wasm calls a helper that allocates and copies "
    } else { "Wasm emits an allocation and a copy of " };
    msg.append(str(operation,part,where,
                   ". Consider ",use," `",replacement,
                   "` directly if changing allocation or bounds traps is acceptable"));
    if loop_allocations == 1 { return "LOOP_ARRAY_COPY"; }
    if p.kind == Pattern.Window { return "SLICE_TRAVERSAL"; }
    if p.kind == Pattern.Slice { return "FULL_SLICE_READ"; }
    if p.kind == Pattern.View { return "VIEW_MATERIALIZATION"; }
    if p.kind == Pattern.Identity { return "IDENTITY_ARRAY_BUILD"; }
    return "BORROWED_ARRAY_COPY";
}

// Only combine alternatives in different entries with no other references
// to their names. An entry called from another body or mentioned in a
// template gets its own comparison. Each measured body changes at one site.
fn independent(w: const Word[:], name: Text) -> bool {
    var count = 0;
    for t in w {
        if t.text == name {
            count++;
            if count > 1 { return false; }
        }
        if (t.tag == tok::template_string || t.tag == tok::string) && find(t.text,name) >= 0 { return false; }
    }
    return count == 1;
}

fn check_probes(session: OverlaySession&, entry: Text, s: Text, w: const Word[:], probes: Probe[>..]&,
                issues: Issue[>..]&, messages: u8[>..]&, local: bool) -> bool {
    var original: u8[>..] = [];
    if !compile_probe(session,entry,s,original) { return false; }
    if original.len == 0 { return true; }
    if local {
        for p,i in probes {
            if !p.owner.helper || named_index(original,p.owner.name) != -1 { continue; }
            let caller = forwarding_export(w,p.owner);
            if caller >= 0 { probes[i].caller = w[caller].text; }
        }
    }
    var group: Probe[>..] = [];
    for p,i in probes {
        var before = BodyCost {..};
        if !cost_of(original,p,before) { continue; }
        if p.kind == Pattern.Duplicate {
            if before.loads == 0 { continue; }
        } else if p.kind == Pattern.Scan {
            if before.nested_loads == 0 { continue; }
        } else if p.kind == Pattern.Count || p.kind == Pattern.Indexed || p.kind == Pattern.SkipCount {
            if before.loops == 0 { continue; }
        } else if before.allocations == 0 { continue; }
        let name = p.owner.name;
        if !p.owner.helper && !literal_loop(p) &&
           (i == 0 || probes[i-1].owner.name != name) &&
           (i+1 == probes.len || probes[i+1].owner.name != name) && independent(w,name) {
            group.push(p);
        } else if !compare_entries(session,entry,s,original,probes[i..i+1],issues,messages) { return false; }
    }
    if group.len == 0 { return true; }
    if !compare_entries(session,entry,s,original,group,issues,messages) { return false; }
    // A type, borrowing or bounds rejection must not mask other sites.
    if !session.success && group.len > 1 {
        for i in group.len {
            if !compare_entries(session,entry,s,original,group[i..i+1],issues,messages) { return false; }
        }
    }
    return true;
}

fn compare_entries(session: OverlaySession&, entry: Text, s: Text, original: Text, probes: const Probe[:],
                   issues: Issue[>..]&, messages: u8[>..]&) -> bool {
    var alt: u8[>..] = [];
    for p in probes {
        if needs_array_import(p) {
            alt.append("import * as array from \"std/array\"\n");
            break;
        }
    }
    var from = 0;
    for p in probes {
        let start = if p.hoist >= 0 { p.hoist } else { p.start };
        alt.append(s[from..start]);
        if p.kind == Pattern.Duplicate {
            format(alt,"\n  let squid_lint_cached_value = ",s[p.start..p.end],
                   "\n  return squid_lint_cached_value ",p.argument," squid_lint_cached_value");
        } else if p.kind == Pattern.Scan {
            var line = p.hoist;
            while line > 0 && s[line-1] != '\n' { line--; }
            format(alt,"let squid_lint_cached_value = ",s[p.start..p.end],"\n",
                   s[line..p.start],"squid_lint_cached_value");
        } else { alt.append(alternative(p)); }
        // A pair replacement includes the colon directly following the literal.
        from = p.end + ((p.kind == Pattern.LiteralPair) as i64);
    }
    alt.append(s[from..]);
    var changed: u8[>..] = [];
    if !compile_probe(session,entry,alt,changed) { return false; }
    if changed.len == 0 { return true; }
    for p in probes {
        var before = BodyCost {..};
        var after = BodyCost {..};
        if !cost_of(original,p,before) { continue; }
        let inlined = !cost_of(changed,p,after);
        if inlined && (!p.owner.helper || !inlined_cost(original,changed,p,before,after)) { continue; }
        if p.owner.helper && (before.signature != after.signature ||
           section(original,"squid:abi") != section(changed,"squid:abi")) { continue; }
        let literal = literal_loop(p);
        if literal && !isolated_body(original,changed,after.index,if inlined { before.index } else { -1 }) { continue; }
        let replacement = alternative(p);
        var msg: u8[>..] = [];
        if p.owner.helper { format(msg,"In ",p.owner.name,", "); }
        let code = evidence(p,before,after,s[p.start..p.end],replacement,msg);
        if code.len == 0 { continue; }
        if literal && changed.len > original.len { msg.append(". The checked Wasm module also grows in size"); }
        let extra_loads = p.kind == Pattern.GeneratedRange && after.loads > before.loads;
        let lost_simd = before.loop_simd && !after.loop_simd && after.loops > 0;
        if extra_loads { msg.append(". The range version has more in-loop load sites"); }
        if lost_simd { msg.append(". The alternative also loses SIMD instructions in the loop"); }
        if extra_loads || lost_simd { msg.append(". Benchmark both versions"); }
        let hint = Issue {p.start,p.end,code,messages.len,msg.len,true,0};
        var i = issues.len;
        issues.push(hint);
        while i > 0 && issues[i-1].start > p.start {
            issues[i] = issues[i-1];
            i--;
        }
        issues[i] = hint;
        messages.append(msg);
    }
    return true;
}
