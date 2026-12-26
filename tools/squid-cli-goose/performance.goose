// Confirm a candidate against two checked builds. No fixes are published:
// removing an allocation can change heap exhaustion and trap order.
import std;
import json;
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
    slice: bool, scan: bool, skip: Text,
}

// Only a borrowed scalar-array parameter, never a last-use owner or
// a sequence. Restrict its consumer to a read or a direct for source.
fn candidate(w: const Word[:], probes: Probe[>..]&) {
    if w.len < 14 || at(w,0) != "io" || w[1].tag != tok::identifier ||
       at(w,2) != "(" || w[3].tag != tok::identifier || at(w,4) != ":" ||
       at(w,5) != "#" || at(w,6) != "[" || at(w,8) != "]" || at(w,9) != ")" ||
       !one_of(at(w,7),"U8 U16 U32 U64 I8 I16 I32 I64 F32 F64") { return; }
    let input = w[3].text;
    var index = -1;
    for t,i in w {
        if i < 10 || t.tag == tok::comment { continue; }
        if one_of(t.text,"true false") && one_of(at(w,i-1),"if while and or") { return; }
        if one_of(t.text,"@copy @array.slice") {
            if index >= 0 { return; }
            index = i;
        }
        if one_of(t.text,"own fork spark @spark @par_spark @par_reduce func case use handler produce do #") { return; }
        // No destructuring, shadowing, captured snapshots or parallel bodies.
        if one_of(t.text,"let for") && (i+1 >= w.len || w[i+1].tag != tok::identifier ||
            at(w,i+1) == input || !one_of(at(w,i+2),"= : in")) { return; }
        if t.text == input && one_of(at(w,i+1),":= =>") { return; }
    }
    if index < 0 || at(w,index+1) != input { return; }
    let slice = w[index].text == "@array.slice";
    var end = index+2;
    var offset = -1;
    if slice {
        if at(w,end) == "0" && at(w,end+1) == input && at(w,end+2) == "." &&
           at(w,end+3) == "length" {
            end += 4;
        } else {
            // Framed packets, as in std/codec.sq. Require the exact
            // complement of a positive literal prefix, never a repeated
            // expression, callback or user-supplied count.
            if end+7 >= w.len || w[end].tag != tok::integer ||
               at(w,end+1) != "(" || at(w,end+2) != input || at(w,end+3) != "." ||
               at(w,end+4) != "length" || at(w,end+5) != "-" ||
               at(w,end+6) != w[end].text || at(w,end+7) != ")" { return; }
            let n,valid = parse_uint(w[end].text,10);
            if !valid || n == 0 { return; }
            offset = end;
            end += 8;
        }
    }
    let scan = at(w,index-3) == "for" && w[index-2].tag == tok::identifier &&
               at(w,index-1) == "in" && at(w,end) == ":";
    let skip = at(w,offset);
    if skip.len > 0 && !scan { return; }
    let read = at(w,index-1) == "(" && at(w,end) == ")" &&
               ((at(w,end+1) == "." && at(w,end+2) == "length") ||
                (at(w,end+1) == "[" && w[end].end == w[end+1].start));
    // A named temporary must be a complete statement and used solely
    // for scalar reads or direct traversal. Even a single escape disqualifies it.
    if !scan && !read {
        if at(w,index-3) != "let" || at(w,index-1) != "=" || end >= w.len ||
           w[end].line == w[end-1].line || w[end].indent != w[index].indent { return; }
        let local = w[index-2].text;
        var used = false;
        for token,j in w {
            if j < end || token.text != local { continue; }
            if one_of(at(w,j-1),"let for .") { return; }
            if at(w,j-1) == "in" && at(w,j+1) == ":" { used = true; continue; }
            if at(w,j+1) == "." && at(w,j+2) == "length" { used = true; continue; }
            if at(w,j+1) != "[" || token.end != w[j+1].start { return; }
            used = true;
        }
        if !used { return; }
        for t in w[end..] {
            if t.text == ":=" { return; }
        }
    }
    probes.push(Probe {w[1].text,input,w[7].text,w[index].start,w[end-1].end,slice,scan,skip});
}

// Use the same overlay protocol as the CLI's virtual sources. Never run
// user generators, execute guest code or replace files to test a suggestion.
fn compile_probe(path: Text, source: Text, wasm: u8[>..]&) -> bool {
    var args: u8[:][>..] = [];
    var cmd = str(tool("SQUIDC_BIN","squidc"),"\0serve-project\0");
    project_defaults(cmd,path,args,"serve-project");
    let id = open_channel(cmd,1);
    if id == 0 { return false; }
    var meta: u8[>..] = [];
    let overlay = [Generated {path,"","","",0,source.len}];
    let ok = project_exchange(id,path,args,true,overlay,source,meta,wasm);
    let _ = wait_process(id,2);
    close_process(id);
    if !ok { return false; }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let result,_ = json::parse(meta,nodes,decoded);
    let success,valid = json::as_bool(json::member(result,"success"));
    if !valid { return false; }
    if !success { wasm.resize(0); }
    return true;
}

// Require a unique named body with a matching typed ABI. Skip imported
// modules rather than guess the offset from function index to code index.
fn cost_of(wasm: Text, p: Probe, cost: CopyCost&) -> bool {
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
            if starts_with(name,prefix) {
                if target >= 0 { return false; }
                target = idx;
            }
        }
        if !done(map) { return false; }
    }
    if target < 0 || !done(names) { return false; }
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
            candidate(w[start..i],probes);
            start = i;
        }
    }
    candidate(w[start..],probes);
    if probes.len == 0 { return true; }
    let entry = absolute(path);
    var original: u8[>..] = [];
    if !compile_probe(entry,s,original) { return false; }
    if original.len == 0 { return true; }
    for p in probes {
        var before = CopyCost {..};
        if !cost_of(original,p,before) || before.allocations != 1 || before.copies != 1 { continue; }
        // Change just this site. A second edit in an inlined callee could
        // otherwise make the caller look cheaper for the wrong reason.
        let replacement = if p.skip.len > 0 { str("&",p.input,"[",p.skip,"..]") } else { str(p.input) };
        let alt = str(s[..p.start],replacement,s[p.end..]);
        var changed: u8[>..] = [];
        if !compile_probe(entry,alt,changed) { return false; }
        var after = CopyCost {..};
        if !cost_of(changed,p,after) || after.allocations != 0 || after.copies != 0 { continue; }
        let code = if before.repeated { "LOOP_ARRAY_COPY" } else if p.skip.len > 0 { "SLICE_TRAVERSAL" } else if p.slice { "FULL_SLICE_READ" } else { "BORROWED_ARRAY_COPY" };
        let where = if before.repeated { " inside a loop" } else { "" };
        let use = if p.scan { "iterating" } else { "reading" };
        let part = if p.skip.len > 0 { "the remaining elements" } else { "the full array" };
        let msg = str("Wasm emits an allocation and a copy of ",part,where,
                      ". Consider ",use," `",replacement,
                      "` directly if removing the allocation trap is acceptable");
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
