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

// A file borrows its immutable source for one lint pass. Each file has
// space for its ordinary diagnostics plus at most one hint per probe.
struct LintFile {
    path: Text, source: Text, first: i64 = 0, end: i64 = 0,
    path_start: i64 = 0, path_end: i64 = 0, local: bool = false, test_mode: bool = false,
}
root struct LintBatch {
    files: LintFile[>..] = [], paths: u8[>..] = [], probes: Probe[>..] = [],
    issues: Issue[>..] = [], messages: u8[>..] = [],
}

struct LintCompiler {
    cmd: Text, entry: Text, request: Text, cache: Text, session: OverlaySession,
}

fn start_compiler(c: LintCompiler&) -> bool {
    c.session.id = open_channel(c.cmd,1);
    if c.session.id == 0 { return false; }
    c.session.seq = 1;
    c.session.revision = 0;
    c.session.cache_miss = false;
    var args: u8[:][>..] = [];
    return open_overlay(c.session,c.entry,args,c.request,c.cache);
}

fn stop_compiler(c: LintCompiler&) {
    if c.session.id == 0 { return; }
    let _ = wait_process(c.session.id,2);
    close_process(c.session.id);
    c.session.id = 0;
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

fn matches_helper(name: Text, base: Text) -> bool {
    return starts_with(name,str("named.",base,"#")) ||
           name == str("worker.",base) ||
           starts_with(name,str("worker.",base,"."));
}

fn worker_index(wasm: Text, requested: Text) -> i64 {
    var r = Cursor {data:section(wasm,"name"),..};
    let exact = str("worker.",requested);
    let prefix = str("worker.",requested,".");
    var found = -1;
    while r.ok && r.pos < r.data.len {
        let kind = byte(r);
        var map = Cursor {data:string(r),..};
        if kind != 1 { continue; }
        for i in count(map) {
            let index = leb(map);
            let name = string(map);
            if name == exact || starts_with(name,prefix) {
                if found >= 0 { return -2; }
                found = index;
            }
        }
        if !done(map) { return -2; }
    }
    if !done(r) || r.data.len == 0 { return -2; }
    return found;
}

fn emitted_index(wasm: Text, requested: Text) -> i64 {
    let named = named_index(wasm,requested);
    if named == -2 { return -2; }
    let worker = worker_index(wasm,requested);
    if worker == -2 { return -2; }
    if worker >= 0 { return worker; }
    return named;
}

fn sig_results(sig: Text) -> Text {
    var r = Cursor {data:sig,..};
    if byte(r) != 0x60 { return ""; }
    let _ = string(r);
    if !r.ok { return ""; }
    return sig[r.pos..];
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
        if emitted_index(wasm,p.owner.name) != -1 { return false; }
        let wrapper = select_function(abi,actual);
        if wrapper < 0 || abi[wrapper].stream || abi[wrapper].constant { return false; }
        if p.owner.element.len > 0 && !input_matches(abi[wrapper],p.owner) { return false; }
    }
    let req = if actual.len > 0 { actual } else { p.owner.name };
    let named_target = named_index(wasm,req);
    if named_target == -2 { return false; }
    var target = named_target;
    var is_worker = false;
    if actual.len == 0 && p.owner.helper {
        let worker = worker_index(wasm,p.owner.name);
        if worker == -2 { return false; }
        if worker >= 0 { target = worker; is_worker = true; }
    }
    if target < 0 { return false; }
    var create = -1;
    var create_empty = -1;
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
            if name == "runtime.open_array" { cost.open_array = idx; }
            if name == "runtime.release" { cost.release = idx; }
            if name == "runtime.rewind_stack_slow" { cost.rewind = idx; }
            if name == "runtime.create" { create = idx; }
            // create_empty allocates a temporary array slot and generation.
            // Element storage is acquired only when the array grows.
            if name == "runtime.create_empty" { create_empty = idx; }
            if matches_helper(name,"Array.slice") || matches_helper(name,"View.to_array") {
                helpers.push(Helper {idx,1});
            } else if matches_helper(name,"Array.concat") { helpers.push(Helper {idx,2}); }
            else if ((check_filter && matches_helper(name,"filter")) ||
                     (check_map && matches_helper(name,"map"))) {
                helpers.push(Helper {idx,0});
            }
        }
        if !done(map) { return false; }
    }
    if !done(names) || !body_cost(wasm,target,cost,p.owner.helper || literal_loop(p)) { return false; }
    // Keep the stable named wrapper signature when it survives pruning;
    // otherwise mark the worker ABI so signature checks compare results.
    if is_worker {
        if named_target >= 0 {
            let _,wrapper_sig = lowered_body(wasm,named_target);
            if wrapper_sig.len == 0 { return false; }
            cost.signature = wrapper_sig;
        } else {
            cost.worker = true;
        }
    }
    // A module can contain several specializations. Resolve the actual
    // direct call, then verify its allocation and bulk transfer counts.
    for call in cost.calls {
        if call.index == cost.open_array || call.index == create || call.index == create_empty {
            if call.index == cost.open_array { cost.array_sites++; }
            cost.allocations++;
            if call.in_loop { cost.loop_allocations++; }
            continue;
        }
        for helper in helpers {
            if call.index != helper.index { continue; }
            var body = BodyCost {..};
            if !body_cost(wasm,call.index,body) { return false; }
            // Unwrap a checked-worker wrapper calling its matching worker once.
            if body.copies == 0 && body.loops == 0 && body.fills == 0 && body.calls.len == 1 {
                let inner_idx = body.calls[0].index;
                var unwrapped = false;
                for other in helpers {
                    if other.index == inner_idx && other.copies == helper.copies {
                        body = BodyCost {..};
                        if !body_cost(wasm,inner_idx,body) { return false; }
                        unwrapped = true;
                        break;
                    }
                }
                if unwrapped && body.copies == 0 && body.loops == 0 && body.fills == 0 { return false; }
            }
            if body.copies != helper.copies || body.fills != 0 { return false; }
            if helper.copies == 0 {
                if call.in_loop || body.loops != 1 || body.loads == 0 { return false; }
                cost.loops += body.loops;
                cost.loads += body.loads;
                cost.loop_simd = cost.loop_simd || body.loop_simd;
            } else if body.loops != 0 { return false; }
            for inner in body.calls {
                if inner.index == cost.open_array || inner.index == create || inner.index == create_empty {
                    body.allocations++;
                }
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

// Only the measured bodies may change. In a group, compare every other
// byte, including all custom sections. A single verified forwarding
// export can also lose its one helper, with the corresponding renumbering.
fn isolated_bodies(original: Text, changed: Text, group: const Probe[:], target: i64, drop: i64) -> bool {
    if drop < 0 && section(original,"name") != section(changed,"name") { return false; }
    if section(original,"squid:abi") != section(changed,"squid:abi") { return false; }
    var a = Cursor {data:original,pos:8,..};
    var b = Cursor {data:changed,pos:8,..};
    var offset = 0;
    var found = 0;
    while a.ok && b.ok && a.pos < original.len && b.pos < changed.len {
        let kind = byte(a);
        if kind != byte(b) { return false; }
        var x = Cursor {data:string(a),..};
        var y = Cursor {data:string(b),..};
        if kind == 0 && group.len == 1 { continue; }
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
                let index = i+offset-((drop >= 0 && i > drop) as i64);
                var edited = index == target;
                if group.len > 1 {
                    for p in group {
                        if p.target != index { continue; }
                        if edited || body == other { return false; }
                        edited = true;
                    }
                }
                if edited {
                    if drop >= 0 && !forwards(body,drop) { return false; }
                    found++;
                } else if !same_body(body,other,drop) { return false; }
            }
        } else {
            if x.data != y.data { return false; }
            continue;
        }
        if !done(x) || !done(y) { return false; }
    }
    return done(a) && done(b) && found == group.len;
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
    if p.caller.len > 0 || emitted_index(changed,p.owner.name) != -1 { return false; }
    var abi: Export[>..] = [];
    if !exports(original,abi) { return false; }
    var caller = -1;
    let orig_named = named_index(original,p.owner.name);
    let orig_worker = worker_index(original,p.owner.name);
    for entry,i in abi {
        if entry.constant || entry.stream { continue; }
        let index = named_index(original,entry.name);
        if index < 0 { continue; }
        let body,sig = lowered_body(original,index);
        let sig_ok = if before.worker { sig_results(sig) == sig_results(before.signature) } else { sig == before.signature };
        if !sig_ok { continue; }
        var matched = forwards(body,before.index) || (orig_named >= 0 && forwards(body,orig_named));
        if !matched && orig_worker >= 0 {
            var wrap_cost = BodyCost {..};
            if body_cost(original,index,wrap_cost) && wrap_cost.loops == 0 &&
               wrap_cost.copies == 0 && wrap_cost.fills == 0 &&
               wrap_cost.calls.len == 1 && wrap_cost.calls[0].index == orig_worker {
                matched = true;
            }
        }
        if !matched { continue; }
        if caller >= 0 { return false; }
        caller = i;
    }
    return caller >= 0 && cost_of(changed,p,after,abi[caller].name);
}

fn collect_probes(batch: LintBatch&, w: const Word[:], consumer: Text) {
    let doc = batch.files.len-1;
    var file = batch.files[doc];
    // Reject library-only files before the more expensive pattern walk.
    // An explicit consumer can still make their helpers reachable.
    if consumer.len == 0 && !select_entry(w,file.test_mode) { return; }
    var probes: Probe[>..] = [];
    var identity = -1;
    var start = 0;
    for t,i in w {
        if i > 0 && t.indent == 0 && t.starts_statement && t.tag != tok::comment {
            candidate(file.source,w,w[start..i],probes,identity);
            start = i;
        }
    }
    candidate(file.source,w,w[start..],probes,identity);
    if probes.len == 0 { return; }
    for t,i in w {
        if t.text == "Range" && one_of(at(w,i-1),"type func io const as { ,") { return; }
    }
    if disables_prelude(w) || overrides_builtins(w) { return; }
    let path = absolute(file.path);
    file.local = consumer.len == 0 || matching_paths(path,absolute(consumer));
    if file.local && consumer.len > 0 && !select_entry(w,file.test_mode) { return; }
    let first = batch.probes.len;
    for p,i in probes {
        // Only the consumer's exports have ABI entries.
        if !file.local && !p.owner.helper { continue; }
        var site = p;
        if file.local && p.owner.helper {
            let caller = forwarding_export(w,p.owner);
            if caller >= 0 { site.caller = w[caller].text; }
        }
        let name = p.owner.name;
        let unique = (i == 0 || probes[i-1].owner.name != name) &&
                     (i+1 == probes.len || probes[i+1].owner.name != name);
        if unique && !literal_loop(p) {
            if !p.owner.helper { site.independent = references(w,name,1); }
            else if site.caller.len > 0 {
                site.independent = references(w,name,2) && references(w,site.caller,1);
            }
        }
        site.doc = doc;
        batch.probes.push(site);
    }
    if batch.probes.len == first { return; }
    file.path_start = batch.paths.len;
    if file.local && consumer.len > 0 { batch.paths.append(absolute(consumer)); }
    else { batch.paths.append(path); }
    file.path_end = batch.paths.len;
    batch.files[doc] = file;
    batch.issues.resize(file.end+batch.probes.len-first,Issue {0,0,"",0,0,true,0});
}

// Use the same baseline for a batch of files with one consumer. A single
// editor pull follows this path too, including its unsaved buffer.
fn performance_lint(batch: LintBatch&, consumer: Text, cache: bool) -> bool {
    if batch.probes.len == 0 { return true; }
    var local = -1;
    for f,i in batch.files {
        if f.local { local = i; }
    }
    let entry = absolute(if consumer.len > 0 { consumer } else { batch.files[0].path });
    var test_mode = false;
    if local >= 0 { test_mode = batch.files[local].test_mode; }
    else {
        var src: u8[>..] = [];
        var words: Word[>..] = [];
        var layout: u32[>..] = [];
        if !read_file(entry,src) || !scan(src,words,layout) || disables_prelude(words) ||
           overrides_builtins(words) || !select_entry(words,test_mode) { return true; }
    }
    var cmd = str(tool("SQUIDC_BIN","squidc"),"\0serve-project\0");
    if test_mode { cmd.append("--test\0"); }
    var prepared: u8[>..] = [];
    if !lint_project(cmd,entry,consumer.len > 0,prepared) { return true; }
    let mode = if cache && !test_mode && consumer.len > 0 { "reuse" } else { "" };
    var compiler = LintCompiler {cmd[..],entry[..],prepared[..],mode,OverlaySession {0,..}};
    let ordinary = batch.messages.len;
    var ok = start_compiler(compiler) && check_probes(compiler,batch);
    stop_compiler(compiler);
    if compiler.session.cache_miss && mode.len > 0 {
        // Keep ordinary issues, including ordinary hints. Performance
        // messages are appended, but their issues are in source order.
        for file,i in batch.files {
            var end = file.first;
            for issue in batch.issues[file.first..file.end] {
                if issue.msg >= ordinary { continue; }
                batch.issues[end] = issue;
                end++;
            }
            batch.files[i].end = end;
        }
        batch.messages.resize(ordinary);
        compiler.cache = "refresh";
        ok = start_compiler(compiler) && check_probes(compiler,batch);
        stop_compiler(compiler);
    }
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
        let mem_fill = fills == 1 && loop_allocations == loop_fills &&
            (loop_fills == 0 || loop_fills == 1);
        let loop_fill = fills == 0 && loop_fills == 0 && before.loops == after.loops+1 &&
            ((loop_allocations == 0 && before.nested_loops == after.nested_loops) ||
             (loop_allocations == 1 && before.nested_loops == after.nested_loops+1));
        if allocations != 1 || copies != 0 || loop_copies != 0 || (!mem_fill && !loop_fill) { return ""; }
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

// An independent export occurs only in its declaration. A private helper
// may also occur once in its sole, checked forwarding export. Strings
// (including template expressions) conservatively disqualify either name.
fn references(w: const Word[:], name: Text, expected: i64) -> bool {
    var count = 0;
    for t in w {
        if t.text == name {
            count++;
            if count > expected { return false; }
        }
        if (t.tag == tok::template_string || t.tag == tok::string) && find(t.text,name) >= 0 { return false; }
    }
    return count == expected;
}

fn check_probes(compiler: LintCompiler&, batch: LintBatch&) -> bool {
    var original: u8[>..] = [];
    var none: Probe[>..] = [];
    if !compile_probes(compiler,batch,none,original) { return false; }
    if original.len == 0 { return true; }
    var exports: Probe[>..] = [];
    var loops: LoopProbe[>..] = [];
    var calls: i64[>..] = [];
    for p in batch.probes {
        var site = p;
        if site.caller.len > 0 && emitted_index(original,site.owner.name) != -1 { site.caller = ""; }
        var before = BodyCost {..};
        if !cost_of(original,site,before) { continue; }
        if p.kind == Pattern.Duplicate {
            if before.loads == 0 { continue; }
        } else if p.kind == Pattern.Scan {
            if before.nested_loads == 0 { continue; }
        } else if p.kind == Pattern.Count || p.kind == Pattern.Indexed || p.kind == Pattern.SkipCount {
            if before.loops == 0 { continue; }
        } else if before.allocations == 0 { continue; }
        site.target = before.index;
        if site.independent { exports.push(site); }
        else if literal_loop(site) && site.caller.len == 0 {
            let start = calls.len;
            for call in before.calls { calls.push(call.index); }
            loops.push(LoopProbe {site,start,calls.len,..});
        } else if !compare_entries(compiler,batch,original,[site]) { return false; }
    }
    if exports.len > 0 && !compare_entries(compiler,batch,original,exports) { return false; }
    // Fill each trial from the end of the pending list. Keep the affected
    // functions disjoint, including direct callers and their callees.
    while loops.len > 0 {
        var selected: i64[>..] = [];
        for k in loops.len {
            let i = loops.len-k-1;
            if loops[i].done { continue; }
            var conflict = false;
            for j in selected {
                let a = loops[i];
                let b = loops[j];
                if a.site.target == b.site.target || calls_target(calls,a,b.site.target) ||
                   calls_target(calls,b,a.site.target) { conflict = true; break; }
            }
            if conflict { continue; }
            selected.push(i);
            loops[i].done = true;
            if selected.len == 8 { break; }
        }
        // Apply replacements in source order. Remove the completed suffix
        // so the next round starts at the last remaining candidate.
        var group: Probe[>..] = [];
        for i in selected.len { group.push(loops[selected[selected.len-1-i]].site); }
        while loops.len > 0 && loops[loops.len-1].done { loops.resize(loops.len-1); }
        if !compare_entries(compiler,batch,original,group) { return false; }
    }
    return true;
}

struct LoopProbe { site: Probe, first: i64, end: i64, done: bool = false }

fn calls_target(calls: const i64[:], source: LoopProbe, target: i64) -> bool {
    for index in calls[source.first..source.end] {
        if index == target { return true; }
    }
    return false;
}

// Rebuild every overlay from its original buffer. A previously rejected
// candidate must never survive into another comparison.
fn compile_probes(compiler: LintCompiler&, batch: const LintBatch&, probes: const Probe[:],
                  wasm: u8[>..]&) -> bool {
    var overlay: Generated[>..] = [];
    var payload: u8[>..] = [];
    var next = 0;
    for file,i in batch.files {
        if file.path_start == file.path_end { continue; }
        let start = payload.len;
        let first = next;
        while next < probes.len && probes[next].doc == i { next++; }
        append_revision(payload,file.source,probes[first..next]);
        overlay.push(Generated {batch.paths[file.path_start..file.path_end],"","","",start,payload.len});
    }
    var meta: u8[>..] = [];
    if !project_exchange(compiler.session,true,overlay,payload,meta,wasm) ||
       compiler.session.cache_miss { return false; }
    // A structural replay can keep an earlier inlining decision. Such a
    // body can have different costs from a fresh build of the same edit.
    if compiler.session.replayed {
        stop_compiler(compiler);
        meta.resize(0);
        wasm.resize(0);
        if !start_compiler(compiler) ||
           !project_exchange(compiler.session,true,overlay,payload,meta,wasm) ||
           compiler.session.replayed { return false; }
    }
    return compiler.session.success == (wasm.len > 0);
}

fn append_revision(alt: u8[>..]&, s: Text, probes: const Probe[:]) {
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
}

fn same_call(a: CallSite, b: CallSite) -> bool {
    return a.index == b.index && a.in_loop == b.in_loop;
}

// Only the array allocation and its optional release sequence can vanish.
// Keep the identities, order and loop placement of all other direct calls.
fn independent_calls(before: const BodyCost&, after: const BodyCost&) -> bool {
    let removed = before.calls.len-after.calls.len;
    if removed != 1 && removed != 3 { return false; }
    var i = 0;
    while i < after.calls.len && same_call(before.calls[i],after.calls[i]) { i++; }
    if before.calls[i].index != before.open_array { return false; }
    if removed == 3 && (before.calls[i+1].index != before.release ||
                        before.calls[i+2].index != before.rewind) { return false; }
    for j in i..after.calls.len {
        if !same_call(before.calls[j+removed],after.calls[j]) { return false; }
    }
    return true;
}

// If a trial fails, retry each suspect separately. A changed call count
// can help isolate the reason for an inlining or layout change, but it
// cannot establish a finding. Rebuild the remaining group from scratch.
fn compare_entries(compiler: LintCompiler&, batch: LintBatch&, original: Text,
                   probes: const Probe[:]) -> bool {
    var pending: Probe[>..] = [];
    pending.append(probes);
    while pending.len > 0 {
        var changed: u8[>..] = [];
        if !compile_probes(compiler,batch,pending,changed) { return false; }
        if pending.len == 1 {
            if changed.len > 0 { measure_entries(batch,original,changed,pending); }
            return true;
        }
        let literal = literal_loop(pending[0]);
        let isolated = changed.len > 0 && (!literal || isolated_bodies(original,changed,pending,-1,-1));
        var retry: Probe[>..] = [];
        var rest: Probe[>..] = [];
        if literal && changed.len > 0 {
            for p in pending {
                var old = BodyCost {..};
                var new = BodyCost {..};
                if !cost_of(original,p,old) || !cost_of(changed,p,new) ||
                   old.array_sites != new.array_sites+1 || (!isolated && old.calls.len != new.calls.len+1) ||
                   (isolated && (new.index != p.target || !independent_calls(old,new))) {
                    retry.push(p);
                } else { rest.push(p); }
            }
        }
        if retry.len == 0 {
            if isolated {
                measure_entries(batch,original,changed,pending);
                return true;
            }
            retry.append(pending);
            rest.resize(0);
        }
        for p in retry {
            var single: u8[>..] = [];
            if !compile_probes(compiler,batch,[p],single) { return false; }
            if single.len > 0 { measure_entries(batch,original,single,[p]); }
        }
        pending.resize(0);
        pending.append(rest);
    }
    return true;
}

fn measure_entries(batch: LintBatch&, original: Text, changed: Text, probes: const Probe[:]) {
    let literal = literal_loop(probes[0]);
    let grouped = literal && probes.len > 1;
    for p in probes {
        var before = BodyCost {..};
        var after = BodyCost {..};
        if !cost_of(original,p,before) { continue; }
        let inlined = !cost_of(changed,p,after);
        if inlined && (!p.owner.helper || !inlined_cost(original,changed,p,before,after)) { continue; }
        let sig_mismatch = if before.worker || after.worker {
            sig_results(before.signature) != sig_results(after.signature)
        } else { before.signature != after.signature };
        if p.owner.helper && (sig_mismatch ||
           section(original,"squid:abi") != section(changed,"squid:abi")) { continue; }
        if literal && !grouped && !isolated_bodies(original,changed,probes,after.index,
                                                   if inlined { before.index } else { -1 }) { continue; }
        var grows = changed.len > original.len;
        if grouped {
            // With identical non-code sections the sign of a single edit's
            // module size delta is the sign of its body's size delta.
            let old_body,_ = lowered_body(original,p.target);
            let new_body,_ = lowered_body(changed,p.target);
            grows = new_body.len > old_body.len;
        }
        report_probe(batch,p,before,after,grows);
    }
}

fn report_probe(batch: LintBatch&, p: Probe, before: const BodyCost&, after: const BodyCost&, grows: bool) {
    let file = batch.files[p.doc];
    let replacement = alternative(p);
    var msg: u8[>..] = [];
    if p.owner.helper { format(msg,"In ",p.owner.name,", "); }
    let code = evidence(p,before,after,file.source[p.start..p.end],replacement,msg);
    if code.len == 0 { return; }
    if literal_loop(p) && grows { msg.append(". The checked Wasm module also grows in size"); }
    let extra_loads = p.kind == Pattern.GeneratedRange && after.loads > before.loads;
    let lost_simd = before.loop_simd && !after.loop_simd && after.loops > 0;
    if extra_loads { msg.append(". The range version has more in-loop load sites"); }
    if lost_simd { msg.append(". The alternative also loses SIMD instructions in the loop"); }
    if extra_loads || lost_simd { msg.append(". Benchmark both versions"); }
    let hint = Issue {p.start,p.end,code,batch.messages.len,msg.len,true,0};
    var i = file.end;
    batch.files[p.doc].end++;
    while i > file.first && batch.issues[i-1].start > p.start {
        batch.issues[i] = batch.issues[i-1];
        i--;
    }
    batch.issues[i] = hint;
    batch.messages.append(msg);
}
