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

// Require a unique named body with a matching typed ABI. Skip imported
// modules rather than guess the offset from function index to code index.
fn cost_of(wasm: Text, p: Probe, cost: BodyCost&) -> bool {
    var abi: Export[>..] = [];
    if !exports(wasm,abi) { return false; }
    let selected = select_function(abi,p.owner.name);
    if selected < 0 || abi[selected].stream { return false; }
    let param = type_name(abi[selected].param);
    if p.owner.storage.len == 0 {
        if param != p.owner.element { return false; }
    } else if param != str(p.owner.storage,"[",p.owner.element,"]")[..] { return false; }
    cost.result = abi[selected].result;
    var names = Cursor {data:section(wasm,"name"),..};
    var target = -1;
    var open_array = -1;
    var create = -1;
    var helpers: Helper[>..] = [];
    let prefix = str("named.",p.owner.name,"#");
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
            else if (p.kind == Pattern.FilterSize && starts_with(name,"named.filter#")) ||
                    (p.kind == Pattern.TransformSize && starts_with(name,"named.map#")) {
                helpers.push(Helper {idx,0});
            }
            if starts_with(name,prefix) {
                if target >= 0 { return false; }
                target = idx;
            }
        }
        if !done(map) { return false; }
    }
    if target < 0 || !done(names) || !body_cost(wasm,target,cost) { return false; }
    // A module can contain several specializations. Resolve the actual
    // direct call, then verify its allocation and bulk transfer counts.
    for call in cost.calls {
        if call.index == open_array || call.index == create {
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

fn body_cost(wasm: Text, target: i64, cost: BodyCost&) -> bool {
    var r = Cursor {data:wasm,pos:8,..};
    while r.ok && r.pos < wasm.len {
        let kind = byte(r);
        var sec = Cursor {data:string(r),..};
        if kind == 2 && leb(sec) != 0 { return false; }
        if kind != 10 { continue; }
        if target >= count(sec) { return false; }
        for i in target { let _ = string(sec); }
        let body = string(sec);
        var refs: Fix[>..] = [];
        return sec.ok && scan_body(body,refs,-1,-1,cost);
    }
    return false;
}

fn performance_lint(path: Text, s: Text, w: const Word[:], issues: Issue[>..]&, messages: u8[>..]&) -> bool {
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
    let entry = absolute(path);
    var args: u8[:][>..] = [];
    if !shipped_library(entry,w) { return true; }
    var cmd = str(tool("SQUIDC_BIN","squidc"),"\0serve-project\0");
    project_defaults(cmd,entry,args,"serve-project");
    let id = open_channel(cmd,1);
    if id == 0 { return false; }
    var session = OverlaySession {id,..};
    let ok = open_overlay(session,entry,args) &&
             check_probes(session,entry,s,w,probes,issues,messages);
    let _ = wait_process(id,2);
    close_process(id);
    return ok;
}

fn alternative(p: Probe) -> u8[>..] {
    let input = p.owner.input;
    if p.kind == Pattern.Pipeline { return []; }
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

fn check_probes(session: OverlaySession&, entry: Text, s: Text, w: const Word[:], probes: const Probe[:],
                issues: Issue[>..]&, messages: u8[>..]&) -> bool {
    var original: u8[>..] = [];
    if !compile_probe(session,entry,s,original) { return false; }
    if original.len == 0 { return true; }
    var group: Probe[>..] = [];
    for p,i in probes {
        var before = BodyCost {..};
        if !cost_of(original,p,before) { continue; }
        if p.kind == Pattern.Duplicate {
            if before.loads == 0 { continue; }
        } else if p.kind == Pattern.Scan {
            if before.nested_loads == 0 { continue; }
        } else if p.kind == Pattern.Count {
            if before.loops == 0 { continue; }
        } else if before.allocations == 0 { continue; }
        let name = p.owner.name;
        if (i == 0 || probes[i-1].owner.name != name) &&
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
        from = p.end;
    }
    alt.append(s[from..]);
    var changed: u8[>..] = [];
    if !compile_probe(session,entry,alt,changed) { return false; }
    if changed.len == 0 { return true; }
    for p in probes {
        var before = BodyCost {..};
        var after = BodyCost {..};
        if !cost_of(original,p,before) || !cost_of(changed,p,after) { continue; }
        let replacement = alternative(p);
        var msg: u8[>..] = [];
        let code = evidence(p,before,after,s[p.start..p.end],replacement,msg);
        if code.len == 0 { continue; }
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
