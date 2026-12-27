// Stage 0 generators run in a fresh import-free Goose wtime process. Only
// the compiler sees their output, through the project protocol's sources.
import std;
import os;
import json;
import binary;
import project;
import runtime;
import source;
import wire;
import parse.token;
namespace tok = squid_parse_token;

struct Generated {
    path: Text, input: Text, generator: Text, module: Text,
    start: i64, end: i64,
}

struct CompiledGenerator {
    key_start: i64, key_end: i64,
    wasm_start: i64, wasm_end: i64,
    export_start: i64, export_end: i64,
    record: bool, result: bool,
}

fn rule_path(root: Text, name: Text, virtual: bool, path: u8[>..]&) -> bool {
    if trim(name).len == 0 || starts_with(name,"/") || ends_with(name,"/") { return false; }
    for ch in name {
        if ch < 32 || ch == '\\' || ch == ':' || ch == '*' || ch == '?' || ch == '[' || ch == ']' { return false; }
    }
    path.append(root);
    let parts = split(name,'/');
    for part,i in parts {
        let last = i+1 == parts.len;
        if part == ".." || (last && part == ".") { return false; }
        if part.len == 0 || part == "." { continue; }
        format(path,"/",part);
        if last && virtual && !ends_with(path,".sq") { path.append(".sq"); }
        let kind = path_kind(str(path,"\0"));
        if last {
            if virtual { return kind == 0; }
            return kind == 1;
        }
        if kind != 2 && !(virtual && kind == 0) { return false; }
    }
    return false;
}

fn stage0_export_valid(wasm: Text, export_name: Text) -> Text {
    var abi: Export[>..] = [];
    if !exports(wasm,abi) { return "Invalid generator ABI"; }
    for f in abi {
        if f.constant || f.name != export_name { continue; }
        if f.param != 5 && f.param != 24 { return "Generator must accept Text"; }
        if f.result != 5 { return "Generator must return Text"; }
        return "";
    }
    return "Generator export missing";
}

fn diagnostics_all_entry_type(meta: Text, record_first: bool&) -> bool {
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root,_ = json::parse(meta,nodes,decoded);
    let diags = json::member(root,"diagnostics");
    if !diags || !diags.first { return false; }
    var item = diags.first;
    var first = true;
    while item {
        if string_field(item,"code") != "entry_type" { return false; }
        if first && find(string_field(item,"message"),"parameters of type record") >= 0 {
            record_first = true;
        }
        first = false;
        item .= item.next;
    }
    return true;
}

fn print_compiler_diagnostics(meta: Text) {
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let root,_ = json::parse(meta,nodes,decoded);
    let diags = json::member(root,"diagnostics");
    if !diags || !diags.first {
        if meta.len > 0 { write_stderr(str(meta,"\n")); }
        return;
    }
    var out: u8[>..] = [];
    var empty: Generated[>..] = [];
    var item = diags.first;
    while item {
        source_diagnostic(item,empty,"",out,false);
        item .= item.next;
    }
    write_stderr(out);
}

fn next_code_word(w: const Word[:], start: i64) -> i64 {
    var i = start;
    while i < w.len && w[i].tag == tok::comment { i++; }
    return i;
}

fn prev_code_word(w: const Word[:], start: i64) -> i64 {
    var i = start;
    while i >= 0 && w[i].tag == tok::comment { i--; }
    return i;
}

fn demote_generator_entry(src: Text, export_name: Text, demoted: u8[>..]&, adapter: u8[>..]&) -> bool {
    var w: Word[>..] = [];
    var layout: u32[>..] = [];
    if !scan(src,w,layout) { return false; }
    var replace_start = -1;
    var replace_end = -1;
    var replacement: Text = "";
    for t,i in w {
        if t.tag == tok::comment || t.text != "io" || t.indent != 0 { continue; }
        let prev = prev_code_word(w,i-1);
        if prev >= 0 && !t.starts_statement && w[prev].text != "private" && w[prev].text != "]" { continue; }
        let n1 = next_code_word(w,i+1);
        if n1 >= w.len { continue; }
        if w[n1].text == "const" || w[n1].text == "let" {
            let n2 = next_code_word(w,n1+1);
            if n2 < w.len && w[n2].text == export_name {
                replace_start = t.start;
                replace_end = w[n1].start;
                replacement = "";
                break;
            }
        } else if w[n1].text == export_name {
            replace_start = t.start;
            replace_end = t.end;
            replacement = "func";
            break;
        }
    }
    if replace_start < 0 { return false; }
    demoted.append(src[..replace_start]);
    demoted.append(replacement);
    demoted.append(src[replace_end..]);
    adapter.append("_squid_stage0");
    loop {
        var used = false;
        for t in w {
            if t.tag != tok::comment && t.text == adapter[..] { used = true; break; }
        }
        if !used { break; }
        adapter.push('_');
    }
    return true;
}

fn build_adapter_source(demoted: Text, export_name: Text, adapter: Text, field: Text,
                        record: bool, result: bool, out: u8[>..]&) {
    out.resize(0);
    out.append(demoted);
    if out.len > 0 && out[out.len-1] != '\n' { out.push('\n'); }
    format(out,"io ",adapter," (packet: #[U32]): #[U32] =>\n");
    let annotation = if result { ": Result [#[U32], #[U32]]" } else { "" };
    if record {
        out.append("  if packet.length == 0:\n");
        out.append("    return @panic \"missing generator path length\"\n");
        out.append("  let path_size = packet[0]\n");
        out.append("  if path_size >= packet.length:\n");
        out.append("    return @panic \"invalid generator path length\"\n");
        out.append("  let path: #[U32] = #[]\n");
        out.append("  let input_values: #[U32] = #[]\n");
        out.append("  for i in 1 .. packet.length:\n");
        out.append("    if i <= path_size:\n");
        out.append("      path := @storage.push self packet[i]\n");
        out.append("    else:\n");
        out.append("      input_values := @storage.push self packet[i]\n");
        format(out,"  let generated",annotation," = ",export_name," { path: path, ",field,": input_values }\n");
    } else {
        format(out,"  let generated",annotation," = ",export_name," packet\n");
    }
    if result {
        out.append("  return case generated of\n");
        out.append("    $Ok source => @array.concat #[0] source\n");
        out.append("    $Err message => @array.concat #[1] message\n");
    } else {
        out.append("  return generated\n");
    }
}

fn compile_generator(path: Text, export_name: Text, mode: Text, flags: u8[:][:],
                     wasm: u8[>..]&, actual_export: u8[>..]&, is_record: bool&, is_result: bool&) -> Text {
    var cmd = str(tool("SQUIDC_BIN","squidc"),"\0serve-project\0");
    var options: u8[:][>..] = [];
    for arg,i in flags {
        if one_of(arg,"--prelude --std-root --alias --inference-budget") && i+1 < flags.len {
            options.push(arg); options.push(flags[i+1]);
            if arg == "--inference-budget" { format(cmd,arg,"\0",flags[i+1],"\0"); }
        }
    }
    project_defaults(cmd,path,options,"serve-project");
    let id = open_channel(cmd);
    if id == 0 { return "Could not start generator compiler"; }
    let abs_path = absolute(path);
    var session = OverlaySession {id,..};
    if !open_overlay(session,abs_path,options) {
        let _ = wait_process(id,2);
        close_process(id);
        return "Could not compile generator";
    }
    var empty: Generated[>..] = [];
    var response_meta: u8[>..] = [];
    let ok = project_exchange(session,true,empty,"",response_meta,wasm);
    if !ok {
        let _ = wait_process(id,2);
        close_process(id);
        return "Could not compile generator";
    }
    if session.success {
        let _ = wait_process(id,2);
        close_process(id);
        let abi_err = stage0_export_valid(wasm,export_name);
        if abi_err.len > 0 { return abi_err; }
        actual_export.append(export_name);
        is_record = false;
        is_result = false;
        return "";
    }
    var record_first = false;
    if diagnostics_all_entry_type(response_meta,record_first) {
        var src: u8[>..] = [];
        var demoted: u8[>..] = [];
        var adapter: u8[>..] = [];
        if read_file(abs_path,src) && demote_generator_entry(src,export_name,demoted,adapter) {
            let field = if mode == "text" { "text" } else { "bytes" };
            var wrapped: u8[>..] = [];
            for attempt in 3 {
                var cand_record = false;
                var cand_result = true;
                if record_first {
                    cand_record = attempt < 2;
                    cand_result = attempt != 1;
                } else {
                    cand_record = attempt > 0;
                    cand_result = attempt < 2;
                }
                build_adapter_source(demoted,export_name,adapter,field,cand_record,cand_result,wrapped);
                var overlay: Generated[>..] = [Generated {abs_path,"","","",0,wrapped.len}];
                var try_meta: u8[>..] = [];
                wasm.resize(0);
                if project_exchange(session,true,overlay,wrapped,try_meta,wasm) &&
                   session.success && stage0_export_valid(wasm,adapter).len == 0 {
                    let _ = wait_process(id,2);
                    close_process(id);
                    actual_export.append(adapter);
                    is_record = cand_record;
                    is_result = cand_result;
                    return "";
                }
            }
        }
    }
    let _ = wait_process(id,2);
    close_process(id);
    print_compiler_diagnostics(response_meta);
    return "Could not compile generator";
}

fn generator_call(wasm: Text, export_name: Text, input_path: Text, data: Text, mode: Text,
                  is_record: bool, is_result: bool, payload: u8[>..]&,
                  is_err: bool&, err_message: u8[>..]&) -> Text {
    let abi_err = stage0_export_valid(wasm,export_name);
    if abi_err.len > 0 { return abi_err; }
    var values: u8[>..] = [];
    if is_record {
        var path_words: u8[>..] = [];
        each_utf8(input_path) { cp =>
            binary::write_u32le(path_words,cp as u32);
        }
        binary::write_u32le(values,(path_words.len/4) as u32);
        values.append(path_words);
    }
    if mode == "text" {
        var encoded: u8[>..] = [];
        each_utf8(data) { cp =>
            binary::write_u32le(values,cp as u32);
            push_utf8(encoded,cp);
        }
        if encoded[..] != data { return "Generator input is not valid UTF-8"; }
    } else {
        for b in data { binary::write_u32le(values,b as u32); }
    }
    let engine = Engine {limited:true,fuel:50000000,..};
    var request = header(wasm,engine);
    call(request,export_name,values);
    let child = spawn_process(str(tool("SQUID_GOOSE_HOST","squid-host-goose"),"\0generator\0",engine.profile,"\0"),request);
    if child == 0 { return no_host; }
    let status = wait_process(child,1);
    var result: u8[>..] = [];
    collect(child,result);
    var r = Cursor {data:result,..};
    let code,words = response(r);
    if code != 0 || status != 0 {
        if code == 3 { write_stderr(str(trap_detail(wasm,words),"\n")); }
        else { write_stderr(str(words,"\n")); }
        return "Generator execution failed";
    }
    if words.len % 4 != 0 { return "Truncated generator output"; }
    var start_word = 0;
    is_err = false;
    if is_result {
        if words.len < 4 { return "Generator returned an empty Result packet"; }
        let tag = binary::u32le(words,0);
        if tag != 0 && tag != 1 { return "Generator returned an invalid Result tag"; }
        is_err = tag == 1;
        start_word = 1;
    }
    let count = words.len/4;
    var out_buf: u8[>..] = [];
    for i in start_word..count {
        let cp = binary::u32le(words,i*4);
        if cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff) { return "Invalid generator Text Unicode scalar"; }
        push_utf8(out_buf,cp);
        if payload.len + out_buf.len > 67108864 { return "Generated sources exceed the compiler frame limit"; }
    }
    if is_err {
        err_message.append(out_buf);
        return "";
    }
    payload.append(out_buf);
    return "";
}

fn result_diagnostic(input_path: Text, input: Text, generator: Text, module: Text,
                     msg: Text, out: u8[>..]&, machine: bool) {
    if !machine {
        format(out,input_path,":1:1: error [ASSET_IMPORT] ",msg,"\n");
        format(out,"  from ",input," via ",generator," (stage0 result)\n");
        return;
    }
    format(out,"{\"kind\":\"diagnostic\",\"filename\":",quote(input_path),",\"stage\":\"asset\"",
        ",\"code\":\"asset_import\",\"message\":",quote(msg),",\"start\":0,\"end\":0",
        ",\"canonicalCode\":\"ASSET_IMPORT\",\"schemaVersion\":1,\"primarySpan\":{\"filename\":",quote(input_path),
        ",\"startByte\":0,\"endByte\":0,\"line\":1,\"col\":1,\"endLine\":1,\"endCol\":1}",
        ",\"provenance\":{\"stage\":\"stage0\",\"phase\":\"result\",\"module\":",quote(module),
        ",\"input\":",quote(input),",\"generator\":",quote(generator),"}}\n");
}

fn run_generator(path: Text, input: Text, rule: json::Node&, flags: u8[:][:],
                 cache: CompiledGenerator[>..]&, blobs: u8[>..]&,
                 payload: u8[>..]&, is_err: bool&, err_message: u8[>..]&) -> Text {
    let mode = string_field(rule,"inputMode");
    let raw_export = string_field(rule,"exportName");
    if json::member(rule,"inputMode") && !one_of(mode,"bytes text") { return "Generator inputMode must be bytes or text"; }
    if json::member(rule,"exportName") && raw_export.len == 0 { return "Invalid generator exportName"; }
    let export_name = if raw_export.len == 0 { "generate" } else { raw_export };
    let norm_mode = if mode == "text" { "text" } else { "bytes" };
    var data: u8[>..] = [];
    let length = read_file(input,0,524289,data);
    if length < 0 { return "Cannot read generator input"; }
    if length > 524288 { return "Generator input exceeds 524288 bytes"; }
    let key = str(path,"\0",export_name,"\0",norm_mode);
    var found = -1;
    for entry,i in cache {
        if blobs[entry.key_start..entry.key_end] == key[..] { found = i; break; }
    }
    if found < 0 {
        var wasm: u8[>..] = [];
        var actual_export: u8[>..] = [];
        var is_record = false;
        var is_result = false;
        let compile_err = compile_generator(path,export_name,norm_mode,flags,wasm,actual_export,is_record,is_result);
        if compile_err.len > 0 { return compile_err; }
        let ks = blobs.len; blobs.append(key); let ke = blobs.len;
        let ws = blobs.len; blobs.append(wasm); let we = blobs.len;
        let es = blobs.len; blobs.append(actual_export); let ee = blobs.len;
        found = cache.len;
        cache.push(CompiledGenerator {ks,ke,ws,we,es,ee,is_record,is_result});
    }
    let entry = cache[found];
    return generator_call(blobs[entry.wasm_start..entry.wasm_end],
                          blobs[entry.export_start..entry.export_end],
                          input,data,norm_mode,entry.record,entry.result,payload,is_err,err_message);
}

fn generate_sources(root: Text, rules: json::Node&, flags: u8[:][:], paths: u8[>..]&,
                    files: Generated[>..]&, payload: u8[>..]&,
                    report: u8[>..]&, machine: bool, reported: bool&) -> Text {
    match rules.val {
        Arr => {},
        _ => { return "Generators must be an array"; },
    }
    var cache: CompiledGenerator[>..] = [];
    var blobs: u8[>..] = [];
    var rule = rules.first;
    while rule {
        if files.len >= 4096 { return "Too many generator rules"; }
        match rule.val {
            Obj => {},
            _ => { return "Generator rule must be an object"; },
        }
        var field = rule.first;
        while field {
            if !one_of(field.key,"module input generator exportName inputMode") { return "Unsupported generator rule field"; }
            field .= field.next;
        }
        let module = string_field(rule,"module");
        let input = string_field(rule,"input");
        let generator = string_field(rule,"generator");
        var dest: u8[>..] = [];
        var source_path: u8[>..] = [];
        var input_path: u8[>..] = [];
        if !rule_path(root,module,true,dest) { return "Invalid or existing generated source path"; }
        if !rule_path(root,input,false,input_path) { return "Expected a project-relative generator input file"; }
        if !rule_path(root,generator,false,source_path) { return "Expected a project-relative generator source file"; }
        for item in files { if item.path == dest[..] { return "Duplicate generated source"; } }
        let start = payload.len;
        var is_err = false;
        var err_message: u8[>..] = [];
        let error = run_generator(source_path,input_path,rule,flags,cache,blobs,payload,is_err,err_message);
        if error.len > 0 { return error; }
        if is_err {
            result_diagnostic(input_path,input,generator,module,err_message,report,machine);
            reported = true;
            return "";
        }
        let at = paths.len;
        paths.append(dest);
        files.push(Generated {paths[at..],input,generator,module,start,payload.len});
        rule .= rule.next;
    }
    return "";
}

fn coordinates(s: Text, pos: i64) -> i64,i64 {
    var line = 1;
    var col = 1;
    for ch in s[..max(0,min(s.len,pos))] {
        if ch == '\n' { line++; col = 1; }
        else if (ch & 192) != 128 { col++; }
    }
    return line,col;
}

fn source_diagnostic(issue: json::Node&, files: const Generated[:], payload: Text, out: u8[>..]&, machine: bool) {
    let path = string_field(issue,"filename");
    let start = int_field(issue,"start");
    let end = int_field(issue,"end");
    let code = string_field(issue,"code");
    let msg = string_field(issue,"message");
    var canonical = str(code);
    to_upper(canonical);
    var source_bytes: u8[>..] = [];
    var from: u8[>..] = [];
    var extra: u8[>..] = [];
    for file in files {
        if file.path != path { continue; }
        source_bytes.append(payload[file.start..file.end]);
        format(from,"from ",file.input," via ",file.generator," (stage0 generated_source)");
        format(extra,",\"virtual_source\":",quote(source_bytes),",\"provenance\":{\"stage\":\"stage0\",\"phase\":\"generated_source\",",
               "\"module\":",quote(file.module),",\"input\":",quote(file.input),",\"generator\":",quote(file.generator),"}");
        break;
    }
    if from.len == 0 { let _ = read_file(path,source_bytes); }
    let line,col = coordinates(source_bytes,start);
    let last,stop = coordinates(source_bytes,end);
    if !machine {
        format(out,path,":",line,":",col,": error [",canonical,"] ",msg,"\n");
        if from.len > 0 { format(out,"  ",from,"\n"); }
        return;
    }
    format(out,"{\"kind\":\"diagnostic\",\"filename\":",quote(path),",\"stage\":",quote(string_field(issue,"stage")),
        ",\"code\":",quote(code),",\"message\":",quote(msg),",\"start\":",start,",\"end\":",end,
        ",\"canonicalCode\":",quote(canonical),",\"schemaVersion\":1,\"primarySpan\":{\"filename\":",quote(path),
        ",\"startByte\":",start,",\"endByte\":",end,",\"line\":",line,",\"col\":",col,
        ",\"endLine\":",last,",\"endCol\":",stop,"}",extra,"}\n");
}

// A build commits one revision only on success. A check or failed
// alternative leaves the previous revision live for the next overlay.
struct OverlaySession {
    id: i64, seq: i64 = 1, revision: i64 = 0, success: bool = false, replayed: bool = false,
    cache_miss: bool = false,
    epoch: u8[>..] = [],
}

fn open_overlay(session: OverlaySession&, entry: Text, args: u8[:][:], prepared: Text = "", lint_cache: Text = "") -> bool {
    let id = session.id;
    var frame: u8[>..] = [];
    if !read_frame(id,frame,5000) { return false; }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let hello,_ = json::parse(frame,nodes,decoded);
    if string_field(hello,"protocol") != "squid-project" || int_field(hello,"version") != 1 { return false; }
    var request = if prepared.len > 0 { str(prepared) } else { open_request(entry,args) };
    if lint_cache.len > 0 && request.len > 0 {
        let capabilities = json::member(hello,"capabilities");
        if capabilities {
            var item = capabilities.first;
            while item {
                let name,_ = json::as_string(item);
                if name == "lint-cache-v1" {
                    request.resize(request.len-1);
                    format(request,",\"lintCache\":",quote(lint_cache),"}");
                    break;
                }
                item .= item.next;
            }
        }
    }
    var answer: u8[>..] = [];
    if request.len == 0 || !write_frame(id,request,"") || !read_frame(id,answer,10000) { return false; }
    var tree: json::Node[>..] = [];
    var strings: u8[>..] = [];
    let opened,_ = json::parse(answer,tree,strings);
    if string_field(opened,"kind") != "open" || int_field(opened,"id") != 1 { return false; }
    let rev,valid = json::as_i64(json::member(opened,"revision"));
    session.epoch.resize(0);
    session.epoch.append(string_field(opened,"epoch"));
    return valid && rev == 0 && session.epoch.len > 0;
}

fn project_exchange(session: OverlaySession&, build: bool, files: const Generated[:],
                    payload: Text, response_meta: u8[>..]&, wasm: u8[>..]&) -> bool {
    session.seq++;
    let kind = if build { "build" } else { "check" };
    var req = str("{\"id\":",session.seq,",\"epoch\":",quote(session.epoch),",\"kind\":",quote(kind),
                  ",\"revision\":",session.revision,",\"sources\":[");
    for file,i in files {
        if i > 0 { req.push(','); }
        format(req,"{\"path\":",quote(file.path),",\"start\":",file.start,",\"length\":",file.end-file.start,",\"deleted\":false}");
    }
    req.append("]}");
    if !write_frame(session.id,req,payload) || !read_frame_data(session.id,response_meta,wasm,120000) { return false; }
    var rn: json::Node[>..] = [];
    var rd: u8[>..] = [];
    let res,_ = json::parse(response_meta,rn,rd);
    let success,valid = json::as_bool(json::member(res,"success"));
    let rev,number = json::as_i64(json::member(res,"revision"));
    if !valid || !number || string_field(res,"kind") != kind || int_field(res,"id") != session.seq ||
       string_field(res,"epoch") != session.epoch[..] { return false; }
    if build && success {
        // With native assets enabled the frame contains Wasm followed by
        // asset bytes. The compiler specifies the exact module boundary.
        let module = json::member(res,"wasmBytes");
        if module {
            let n,ok = json::as_i64(module);
            if !ok || n < 8 || n > wasm.len { return false; }
            wasm.resize(n);
        }
        session.revision++;
    }
    let analysis = json::member(json::member(res,"stats"),"analysis");
    session.replayed = success && string_field(analysis,"path") == "replay";
    if build && !success {
        let errors = json::member(res,"diagnostics");
        if errors && errors.first && string_field(errors.first,"code") == "lint_cache_miss" {
            session.cache_miss = true;
        }
    }
    session.success = success;
    return rev == session.revision;
}

// -1 leaves unconfigured projects on the ordinary CLI compiler path.
fn generated_project(action: Text, entry: Text, dest: Text, args: u8[:][:], extra: Text,
                     report: u8[>..]&, machine: bool, log: Text = "") -> i64 {
    if !one_of(action,"check-project build-project") { return -1; }
    var manifest: u8[>..] = [];
    let root = find_manifest(entry,manifest);
    if manifest.len == 0 { return -1; }
    var nodes: json::Node[>..] = [];
    var decoded: u8[>..] = [];
    let config,_ = json::parse(manifest,nodes,decoded);
    let rules = json::member(config,"generators"); guard rules else { return -1; }
    var files: Generated[>..] = [];
    var paths: u8[>..] = [];
    var payload: u8[>..] = [];
    var reported = false;
    let error = generate_sources(root,rules,args,paths,files,payload,report,machine,reported);
    if reported {
        if machine {
            format(report,"{\"kind\":\"compilation\",\"filename\":",quote(entry),",\"stage\":",quote(action),
                   ",\"success\":false,\"wasm_bytes\":0}\n");
        }
        return 1;
    }
    if error.len != 0 { return fail(error); }
    if files.len == 0 { return -1; }
    let build = action == "build-project";
    var cmd = str(tool("SQUIDC_BIN","squidc"),"\0serve-project\0");
    var i = 0;
    while i < args.len {
        let arg = args[i];
        i++;
        if one_of(arg,"--json --stdio --check-only") { continue; }
        if one_of(arg,"--prelude --std-root --alias --dependencies --input-mode") {
            if i == args.len { return fail(str("Missing value for ",arg)); }
            i++;
        } else { format(cmd,arg,"\0"); }
    }
    project_defaults(cmd,entry,args,"serve-project",extra);
    cmd.append(extra);
    let id = open_channel(cmd,(log.len > 0) as i64);
    if id == 0 { return fail("Cannot open compiler session for generated source"); }
    var response_meta: u8[>..] = [];
    var wasm: u8[>..] = [];
    var session = OverlaySession {id,..};
    let ok = open_overlay(session,absolute(entry),args) &&
             project_exchange(session,build,files,payload,response_meta,wasm);
    let _ = wait_process(id,2);
    let saved = save_log(id,log);
    close_process(id);
    if !saved { return fail("Cannot save compiler remarks"); }
    if !ok { return fail("Compiler rejected generated source request"); }
    var tree: json::Node[>..] = [];
    var strings: u8[>..] = [];
    let result,_ = json::parse(response_meta,tree,strings);
    let success = session.success;
    let diagnostics = json::member(result,"diagnostics");
    if diagnostics {
        var issue = diagnostics.first;
        while issue {
            source_diagnostic(issue,files,payload,report,machine);
            issue .= issue.next;
        }
    }
    if machine {
        format(report,"{\"kind\":\"compilation\",\"filename\":",quote(entry),",\"stage\":",quote(action),
               ",\"success\":",success,",\"wasm_bytes\":",wasm.len,"}\n");
    }
    if !success { return 1; }
    if build && (wasm.len == 0 || !write_file_atomic(dest,wasm)) { return fail("Cannot save compiled module"); }
    return 0;
}

fn save_log(child: i64, log: Text) -> bool {
    if log.len == 0 { return true; }
    var remarks: u8[>..] = [];
    drain(child,remarks,1);
    return write_file_atomic(log,remarks);
}

// Keep one replaceable record per entry. The compiler checks all inputs.
fn add_run_cache(flags: u8[>..]&, entry: Text, name: Text) {
    var cache: u8[>..] = [];
    if cache_directory(name,cache) {
        let path = absolute(entry);
        format(flags,"--run-cache\0",cache,"/",hash(path[..]),".bin\0");
    }
}

fn compile_sync(action: Text, entry: Text, dest: Text, flags: u8[:][:], report: u8[>..]&,
                machine: bool, extra: Text = "", log: Text = "", cache_run: bool = false) -> i64 {
    let code = generated_project(action,entry,dest,flags,extra,report,machine,log);
    if code >= 0 { return code; }
    var suffix = str(extra);
    if cache_run { add_run_cache(suffix,entry,"squid-run"); }
    let child = compile_project(action,entry,dest,flags,suffix,(log.len > 0) as i64);
    if child == 0 { return fail("Could not start squidc. Set SQUIDC_BIN."); }
    let status = wait_process(child,1);
    let saved = save_log(child,log);
    collect(child,report);
    if !saved { return fail("Cannot save compiler remarks"); }
    return status;
}
