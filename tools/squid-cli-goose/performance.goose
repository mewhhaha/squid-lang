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
import parse.token;
namespace tok = squid_parse_token;

struct Probe {
    name: Text, input: Text, element: Text, start: i64, end: i64,
    slice: bool = false, scan: bool = false, skip: Text = "", limit: i64 = -1,
    hoist: i64 = -1,
}

// A helper must have a concrete, non-owning parameter and scalar result.
// Never infer a borrow from a call name or from whether a copy compiles.
fn reader(all: const Word[:], name: Text, element: Text, traversal: bool = false) -> bool {
    for t,i in all {
        if t.text != "func" || at(all,i+1) != name || i+12 >= all.len { continue; }
        if at(all,i+2) == "(" && all[i+3].tag == tok::identifier && at(all,i+4) == ":" &&
           at(all,i+5) == "#" && at(all,i+6) == "[" && at(all,i+7) == element &&
           at(all,i+8) == "]" && at(all,i+9) == ")" && at(all,i+10) == ":" &&
           one_of(at(all,i+11),"U8 U16 U32 U64 I8 I16 I32 I64 F32 F64 Bool") &&
           at(all,i+12) == "=>" {
            let arg = all[i+3].text;
            var found = false;
            for k in i+13..all.len {
                let t = all[k];
                if t.line != all[k-1].line && t.indent == 0 { break; }
                if one_of(t.text,"@spark @par_reduce @par_spark fork func handler use do") { return false; }
                if one_of(t.text,"let for") && at(all,k+1) == arg { return false; }
                if t.text == "for" && at(all,k+2) == "in" && at(all,k+3) == arg &&
                   at(all,k+4) == ":" { found = true; }
            }
            return !traversal || found;
        }
    }
    return false;
}

// Only move a direct call in the first statement of a top-level traversal.
// The temporary is an experiment, never a fix (even an empty loop matters).
fn scan_candidate(all: const Word[:], w: const Word[:], i: i64, probes: Probe[>..]&) {
    let input = w[3].text;
    if w[i].indent == 0 || w[i-1].line == w[i].line || at(w,i+2) != "in" { return; }
    for t in w[10..i] {
        if t.tag != tok::comment && t.indent > 0 && t.indent < w[i].indent { return; }
    }
    var j = i+3;
    if at(w,j) == input { j++; }
    else if at(w,j) == "0" && at(w,j+1) == ".." && at(w,j+2) == input &&
            at(w,j+3) == "." && at(w,j+4) == "length" { j += 5; }
    else { return; }
    if at(w,j) != ":" || j+1 >= w.len || w[j+1].indent <= w[i].indent { return; }
    let end = row_end(w,j+1);
    for k in j+1..end {
        if w[k].tag != tok::identifier || at(w,k+1) != input || k+1 >= end ||
           !one_of(at(w,k-1),"= := + - * (") ||
           (k+2 < end && !one_of(at(w,k+2),"+ - * )") && w[k+2].tag != tok::comment) ||
           !reader(all,w[k].text,w[7].text,true) { continue; }
        for t,n in w {
            if t.text == "squid_lint_cached_value" || (t.text == w[k].text && n != k) { return; }
        }
        probes.push(Probe {w[1].text,input,w[7].text,w[k].start,w[k+1].end,false,false,"",-1,w[i].start});
        return;
    }
}

fn copy_candidate(all: const Word[:], w: const Word[:], index: i64, probes: Probe[>..]&) {
    let input = w[3].text;
    let method = w[index].text == input;
    if method {
        if at(w,index-1) == "." || at(w,index+1) != "." || !one_of(at(w,index+2),"copy slice") { return; }
    } else if at(w,index+1) != input { return; }
    let slice = if method { at(w,index+2) == "slice" } else { w[index].text == "@array.slice" };
    var end = if method { index+3 } else { index+2 };
    var offset = -1;
    var limit = -1;
    if slice {
        if at(w,end) == "0" && at(w,end+1) == input && at(w,end+2) == "." &&
           at(w,end+3) == "length" {
            end += 4;
        } else {
            // Fixed windows or a literal prefix with its exact complement.
            // Never duplicate expressions or synthesize wrapping arithmetic.
            if end+1 >= w.len || w[end].tag != tok::integer { return; }
            offset = end;
            let skip = w[end].text;
            let n,valid = parse_uint(skip,10);
            if !valid || n > 4294967295 { return; }
            if w[end+1].tag == tok::integer {
                let length,ok = parse_uint(w[end+1].text,10);
                if !ok || length == 0 || length > 4294967295-n { return; }
                limit = (n+length) as i64;
                end += 2;
            } else {
                if n == 0 || at(w,end+1) != "(" || at(w,end+2) != input || at(w,end+3) != "." ||
                   at(w,end+4) != "length" || at(w,end+5) != "-" ||
                   at(w,end+6) != skip || at(w,end+7) != ")" { return; }
                end += 8;
            }
        }
    }
    let scan = at(w,index-3) == "for" && w[index-2].tag == tok::identifier &&
               at(w,index-1) == "in" && at(w,end) == ":";
    let skip = at(w,offset);
    if skip.len > 0 && !scan { return; }
    let grouped = at(w,index-1) == "(" && at(w,end) == ")";
    let next = if grouped { end+1 } else { end };
    let read = (grouped || (method && !slice)) &&
               ((at(w,next) == "." && at(w,next+1) == "length") ||
                (at(w,next) == "[" && w[next-1].end == w[next].start));
    let call = grouped && at(w,index-3) == "return" && w[index-2].tag == tok::identifier &&
               reader(all,w[index-2].text,w[7].text);
    // A named temporary must be a complete statement and used solely
    // for scalar reads or direct traversal. Even a single escape disqualifies it.
    if !scan && !read && !call {
        if at(w,index-3) != "let" || at(w,index-1) != "=" || end >= w.len ||
           w[end].line == w[end-1].line || w[end].indent != w[index].indent { return; }
        let local = w[index-2].text;
        var used = false;
        for token,j in w {
            if j < end { continue; }
            if token.text == ":=" && w[j-1].tag != tok::identifier { return; }
            if token.text != local { continue; }
            if one_of(at(w,j-1),"let for .") { return; }
            if at(w,j-1) == "in" && at(w,j+1) == ":" { used = true; continue; }
            if at(w,j+1) == "." && at(w,j+2) == "length" { used = true; continue; }
            if at(w,j+1) != "[" || token.end != w[j+1].start { return; }
            used = true;
        }
        if !used { return; }
    }
    probes.push(Probe {w[1].text,input,w[7].text,w[index].start,w[end-1].end,slice,scan,skip,limit,..});
}

// Only a borrowed scalar-array parameter, never a last-use owner or
// a sequence. Restrict its consumer to a read or a direct for source.
fn candidate(all: const Word[:], w: const Word[:], probes: Probe[>..]&) {
    if w.len < 14 || at(w,0) != "io" || w[1].tag != tok::identifier ||
       at(w,2) != "(" || w[3].tag != tok::identifier || at(w,4) != ":" ||
       at(w,5) != "#" || at(w,6) != "[" || at(w,8) != "]" || at(w,9) != ")" ||
       !one_of(at(w,7),"U8 U16 U32 U64 I8 I16 I32 I64 F32 F64") { return; }
    let input = w[3].text;
    for t,i in w {
        if i < 10 || t.tag == tok::comment { continue; }
        if one_of(t.text,"true false") && one_of(at(w,i-1),"if while and or") { return; }
        if one_of(t.text,"own fork spark @spark @par_spark @par_reduce func case use handler produce do #") { return; }
        // No destructuring, shadowing, captured snapshots or parallel bodies.
        if one_of(t.text,"let for") && (i+1 >= w.len || w[i+1].tag != tok::identifier ||
            at(w,i+1) == input || !one_of(at(w,i+2),"= : in")) { return; }
        if t.text == input && one_of(at(w,i+1),":= =>") { return; }
    }
    for t,i in w {
        if i < 10 { continue; }
        if one_of(t.text,"@copy @array.slice") || (t.text == input && at(w,i+1) == ".") { copy_candidate(all,w,i,probes); }
        if t.text == "for" { scan_candidate(all,w,i,probes); }
    }
}

// Send the complete source on each request. Earlier alternatives never
// become the source for a subsequent comparison, even after a rejection.
fn compile_probe(session: OverlaySession&, path: Text, source: Text, wasm: u8[>..]&) -> bool {
    var meta: u8[>..] = [];
    let overlay = [Generated {path,"","","",0,source.len}];
    if !project_exchange(session,true,overlay,source,meta,wasm) { return false; }
    return session.success == (wasm.len > 0);
}

// Require a unique named body with a matching typed ABI. Skip imported
// modules rather than guess the offset from function index to code index.
fn cost_of(wasm: Text, p: Probe, cost: BodyCost&) -> bool {
    var abi: Export[>..] = [];
    if !exports(wasm,abi) { return false; }
    let selected = select_function(abi,p.name);
    if selected < 0 || type_name(abi[selected].param) != str("#[",p.element,"]")[..] { return false; }
    var names = Cursor {data:section(wasm,"name"),..};
    var target = -1;
    let prefix = str("named.",p.name,"#");
    while names.ok && names.pos < names.data.len {
        let kind = byte(names);
        var map = Cursor {data:string(names),..};
        if kind != 1 { continue; }
        let n = count(map);
        for i in n {
            let idx = leb(map);
            let name = string(map);
            if name == "runtime.open_array" { cost.allocator = idx; }
            if p.slice && starts_with(name,"named.Array.slice#") {
                if cost.slice_helper >= 0 { return false; }
                cost.slice_helper = idx;
            }
            if starts_with(name,prefix) {
                if target >= 0 { return false; }
                target = idx;
            }
        }
        if !done(map) { return false; }
    }
    if target < 0 || !done(names) { return false; }
    if !body_cost(wasm,target,cost) { return false; }
    // Array.slice can remain out of line. Charge each direct call only
    // after proving that the unique callee still materializes its result.
    if cost.slice_calls > 0 {
        var helper = BodyCost {allocator:cost.allocator,..};
        if !body_cost(wasm,cost.slice_helper,helper) || helper.allocations != 1 ||
           helper.copies != 1 || helper.loops != 0 { return false; }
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
    var start = 0;
    for t,i in w {
        if i > 0 && t.indent == 0 && t.line != w[i-1].line && t.tag != tok::comment {
            candidate(w,w[start..i],probes);
            start = i;
        }
    }
    candidate(w,w[start..],probes);
    if probes.len == 0 { return true; }
    let entry = absolute(path);
    var args: u8[:][>..] = [];
    var cmd = str(tool("SQUIDC_BIN","squidc"),"\0serve-project\0");
    project_defaults(cmd,entry,args,"serve-project");
    let id = open_channel(cmd,1);
    if id == 0 { return false; }
    var session = OverlaySession {id,..};
    let ok = open_overlay(session,entry,args) &&
             check_probes(session,entry,s,probes,issues,messages);
    let _ = wait_process(id,2);
    close_process(id);
    return ok;
}

fn check_probes(session: OverlaySession&, entry: Text, s: Text, probes: const Probe[:],
                issues: Issue[>..]&, messages: u8[>..]&) -> bool {
    var original: u8[>..] = [];
    if !compile_probe(session,entry,s,original) { return false; }
    if original.len == 0 { return true; }
    for p in probes {
        var before = BodyCost {..};
        if !cost_of(original,p,before) { continue; }
        // Every comparison changes exactly one site, including functions
        // with several copies. Require agreement in the loop counters too.
        var replacement = str(p.input);
        if p.skip.len > 0 {
            replacement = str("&",p.input,"[",p.skip,"..");
            if p.limit >= 0 { format(replacement,p.limit); }
            replacement.push(']');
        }
        var alt: u8[>..] = [];
        if p.hoist >= 0 {
            if before.nested_loads == 0 { continue; }
            var line = p.hoist;
            while line > 0 && s[line-1] != '\n' { line--; }
            alt = str(s[..p.hoist],"let squid_lint_cached_value = ",s[p.start..p.end],"\n",
                      s[line..p.start],"squid_lint_cached_value",s[p.end..]);
        } else {
            if before.allocations == 0 || before.copies == 0 { continue; }
            alt = str(s[..p.start],replacement,s[p.end..]);
        }
        var changed: u8[>..] = [];
        if !compile_probe(session,entry,alt,changed) { return false; }
        var after = BodyCost {..};
        if !cost_of(changed,p,after) { continue; }
        var code: Text = "";
        var msg: u8[>..] = [];
        if p.hoist >= 0 {
            if after.nested_loops != 0 || before.loops != after.loops ||
               before.allocations != after.allocations || before.copies != after.copies { continue; }
            code = "REPEATED_ARRAY_SCAN";
            msg = str("Wasm emits loads in a nested loop for `",s[p.start..p.end],
                      "`. Computing it once before the loop removes the nesting.",
                      " Check effects, traps and empty inputs before moving it");
        } else {
            if before.allocations != after.allocations+1 || before.copies != after.copies+1 { continue; }
            let repeated = before.loop_allocations == after.loop_allocations+1 &&
                           before.loop_copies == after.loop_copies+1;
            if !repeated && (before.loop_allocations != after.loop_allocations ||
                             before.loop_copies != after.loop_copies) { continue; }
            code = if repeated { "LOOP_ARRAY_COPY" } else if p.skip.len > 0 { "SLICE_TRAVERSAL" }
                   else if p.slice { "FULL_SLICE_READ" } else { "BORROWED_ARRAY_COPY" };
            let where = if repeated { " inside a loop" } else { "" };
            let use = if p.scan { "iterating" } else { "reading" };
            let part = if p.skip.len > 0 { "a slice" } else { "the full array" };
            let operation = if before.slice_calls > after.slice_calls {
                "Wasm calls a helper that allocates and copies "
            } else { "Wasm emits an allocation and a copy of " };
            msg = str(operation,part,where,
                      ". Consider ",use," `",replacement,
                      "` directly if changing allocation or bounds traps is acceptable");
        }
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
