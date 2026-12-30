import performance;
import actions;
import live;
import insight;
import navigation;
import lsp;
import std;
import json;
import source;
import project;
import formatter;
import lint;
import parse.token;
namespace tok = squid_parse_token;

fn units(byte: u8) -> i64 {
    if byte >= 240 { return 2; }
    if (byte & 192) == 128 { return 0; }
    return 1;
}

fn position(s: Text, stop: i64) -> u8[>..] {
    var line = 0;
    var col = 0;
    for c in s[..max(0,min(s.len,stop))] {
        if c == '\n' { line++; col = 0; }
        else { col += units(c); }
    }
    return str("{\"line\":",line,",\"character\":",col,"}");
}

fn span(s: Text, start: i64, end: i64) -> u8[>..] {
    return str("{\"start\":",position(s,start),",\"end\":",position(s,end),"}");
}

fn offset(s: Text, pos: json::Node?) -> i64 {
    var target = int_field(pos,"line");
    var col = int_field(pos,"character");
    for c,i in s {
        if target > 0 {
            if c == '\n' { target--; }
        } else {
            if c == '\n' || (col <= 0 && units(c) > 0) { return i; }
            col -= units(c);
        }
    }
    return s.len;
}

fn comma(out: u8[>..]&) {
    if out.len > 0 && out[out.len-1] != '[' { out.push(','); }
}

// An editor can override the project's library independently of squid.json.
fn standard_library_options(server: Session) -> bool {
    for opt in server.options {
        if one_of(opt,"--prelude --std-root --alias --dependencies --shared-dependencies") { return false; }
    }
    return true;
}

fn diagnostics(server: Session, s: Text, reports: Text, target: Text, uri: Text) -> u8[>..] {
    var out = str("[");
    for line in split(reports,'\n') {
        if !starts_with(line,"{") { continue; }
        var nodes: json::Node[>..] = [];
        var decoded: u8[>..] = [];
        let d,_ = json::parse(line,nodes,decoded);
        if string_field(d,"kind") != "diagnostic" || string_field(d,"code") == "no_entry" { continue; }
        let filename = string_field(d,"filename");
        if filename.len != 0 && filename != target && !ends_with(filename,target) { continue; }
        let start = int_field(d,"start");
        let end = max(start+1,int_field(d,"end"));
        comma(out);
        format(out,"{\"severity\":1,\"source\":\"squidc\",\"range\":",span(s,start,end),
               ",\"code\":",quote(string_field(d,"code")),",\"message\":",quote(string_field(d,"message")),"}");
    }
    var w: Word[>..] = [];
    var layout: u32[>..] = [];
    let _ = scan(s,w,layout);
    var issues: Issue[>..] = [];
    var messages: u8[>..] = [];
    lint(s,w,issues,messages,file_path(uri),standard_library_options(server));
    append_issues(out,s,issues,messages);
    out.push(']');
    return out;
}

fn append_issues(out: u8[>..]&, s: Text, issues: const Issue[:], messages: Text) {
    for d in issues {
        comma(out);
        let severity = if d.hint { 4 } else { 2 };
        format(out,"{\"severity\":",severity,",\"source\":\"squid\",\"range\":",span(s,d.start,d.end),
               ",\"code\":",quote(d.code),",\"message\":",quote(message(d,messages)),"}");
    }
}

// An explicit pull never populates the live editor's ordinary diagnostic cache.
fn pull_performance(server: Session, uri: Text, s: Text, entry: Text) -> u8[>..] {
    let path = file_path(uri);
    if path.len == 0 { return str("[]"); }
    // Probes use the project's defaults. Never measure a different build
    // when the live server has explicit compiler overrides.
    for opt in server.options { if opt != "--stdio" { return str("[]"); } }
    var w: Word[>..] = [];
    var layout: u32[>..] = [];
    if !scan(s,w,layout) { return str("[]"); }
    // Only the requested document is overlaid. A different entry or its
    // imports might have unsaved edits in another open document.
    if server.docs.len > 1 {
        if entry.len > 0 { return str("[]"); }
        for t in w { if one_of(t.text,"import export") { return str("[]"); } }
    }
    var batch = LintBatch {..};
    batch.files.push(LintFile {path,s,..});
    collect_probes(batch,w,entry);
    // Never persist an editor overlay that differs from its saved file.
    var disk: u8[>..] = [];
    let saved = entry.len > 0 && batch.probes.len > 0 && read_file(path,disk) && disk[..] == s;
    if !performance_lint(batch,entry,saved) { return str(""); }
    var out = str("[");
    append_issues(out,s,batch.issues[..batch.files[0].end],batch.messages);
    out.push(']');
    return out;
}

let keywords = "func const let io type is data effect trait opaque import from as pub own return if then else case of for while in ever break continue use handler try catch finally abort true false and or not self where do produce scoped yield fork region layer test";
let builtins = "Unit Bool U8 I8 U16 I16 U32 I32 U64 I64 F32 F64 Text String";

fn symbol_kind(w: const Word[:], i: i64) -> i64 {
    let a = at(w,i-1);
    if one_of(a,"func io") && !one_of(at(w,i),"const func") { return 12; }
    if a == "type" { return 5; }
    if a == "const" && at(w,i+1) != "." { return 14; }
    if a == "for" && one_of(at(w,i+1),"in :=") { return 13; }
    if a == "let" || a == "as" || (a == "(" && at(w,i+1) == ":") { return 13; }
    return 0;
}

fn symbols(out: u8[>..]&, w: const Word[:], s: Text, uri: Text, query: Text, workspace: bool) {
    for t,i in w {
        let kind = symbol_kind(w,i);
        if kind == 0 || t.indent > 0 || at(w,i-1) == "(" { continue; }
        if query.len > 0 {
            var name = str(t.text);
            to_lower(name);
            if find(name,query) < 0 { continue; }
        }
        let range = span(s,t.start,t.end);
        comma(out);
        format(out,"{\"name\":",quote(t.text),",\"kind\":",kind);
        if workspace { format(out,",\"location\":{\"uri\":",quote(uri),",\"range\":",range,"}}"); }
        else { format(out,",\"range\":",range,",\"selectionRange\":",range,"}"); }
    }
}

fn open_symbols(out: u8[>..]&, uri: Text, s: Text, query: Text) {
    var w: Word[>..] = [];
    var layout: u32[>..] = [];
    let _ = scan(s,w,layout);
    symbols(out,w,s,uri,query,true);
}

fn field_label(w: const Word[:], i: i64) -> bool {
    return at(w,i+1) == ":" && one_of(at(w,i-1),"{ ,");
}

fn mark_pattern_bindings(w: const Word[:], decl: bool[>..]&, rhs_line: bool[>..]&) {
    decl.resize(w.len,false);
    rhs_line.resize(w.len,false);
    var start = 0;
    while start < w.len {
        let end = row_end(w,start);
        let row = w[start..end];
        let first = row[0].text;
        if first == "use" || first == "let" {
            var sep = -1;
            var depth = 0;
            for t,k in row {
                if one_of(t.text,"( [ {") { depth++; }
                if one_of(t.text,") ] }") { depth--; }
                if depth == 0 && ((first == "use" && one_of(t.text,"<- <~")) || (first == "let" && t.text == "=")) {
                    sep = k;
                    break;
                }
            }
            if sep > 1 {
                var pdepth = 0;
                var annotation = -1;
                for k in 1..sep {
                    let t = row[k];
                    if one_of(t.text,"( [ {") { pdepth++; }
                    if one_of(t.text,") ] }") { pdepth--; }
                    if annotation >= 0 {
                        if pdepth < annotation || (pdepth == annotation && t.text == ",") { annotation = -1; }
                        continue;
                    }
                    if t.text == ":" && !field_label(row,k-1) { annotation = pdepth; continue; }
                    if t.tag != tok::identifier || t.text == "_" || one_of(at(row,k-1),"^ $ .") { continue; }
                    if field_label(row,k) { continue; }
                    decl[start+k] = true;
                    rhs_line[start+k] = true;
                }
            }
        }
        start = end;
    }
}

// Resolve names against visible declarations. Top-level functions can be
// called before their definition. Parameters end with their function body.
fn bindings(w: const Word[:]) -> i64[>..] {
    var globals: i64[>..] = [];
    var locals: i64[>..] = [];
    var result: i64[>..] = [];
    var pat_decl: bool[>..] = [];
    var pat_rhs_line: bool[>..] = [];
    mark_pattern_bindings(w,pat_decl,pat_rhs_line);
    for t,i in w {
        if t.indent == 0 && ((symbol_kind(w,i) != 0 && at(w,i-1) != "(") || pat_decl[i]) { globals.push(i); }
    }
    for t,i in w {
        result.push(-1);
        if t.tag == tok::comment { continue; }
        if i == 0 || w[i-1].line != t.line {
            while locals.len > 0 {
                let last = locals[locals.len-1];
                if t.indent > w[last].indent ||
                   (t.indent > 0 && t.indent == w[last].indent && at(w,last-1) != "for") { break; }
                locals.resize(locals.len-1);
            }
        }
        if t.tag != tok::identifier && t.tag != tok::type_identifier { continue; }
        if at(w,i-1) == "." || field_label(w,i) { continue; }
        if symbol_kind(w,i) != 0 || pat_decl[i] {
            if t.indent > 0 || at(w,i-1) == "(" { locals.push(i); }
            result[i] = i;
            continue;
        }
        for j in locals.len {
            let idx = locals[locals.len-1-j];
            if w[idx].text != t.text { continue; }
            // Initializers and loop iterables see the previous binding.
            if w[idx].line == t.line {
                if at(w,idx-1) == "let" || pat_rhs_line[idx] { continue; }
                if at(w,idx-1) == "for" {
                    var colon = idx+1;
                    while colon < i && w[colon].text != ":" { colon++; }
                    if colon == i { continue; }
                }
            }
            result[i] = idx;
            break;
        }
        if result[i] < 0 {
            for idx in globals { if w[idx].text == t.text { result[i] = idx; break; } }
        }
    }
    return result;
}

// Token types and modifiers use the indices in the initialize response.
fn semantic_kind(w: const Word[:], i: i64, decl: i64) -> i64,i64 {
    let t = w[i];
    if t.tag == tok::comment { return 11,0; }
    if t.tag == tok::string || t.tag == tok::template_string || t.tag == tok::char_literal || t.tag == tok::byte_string { return 12,0; }
    if t.tag == tok::integer || t.tag == tok::float { return 13,0; }
    if t.tag == tok::intrinsic { return 15,0; }
    if one_of(t.text,"pub own io comptime") { return 10,0; }
    if one_of(t.text,keywords) { return 9,0; }
    if one_of(t.text,builtins) { return 1,8; }
    var flags = 0;
    if decl == i { flags = 1; }
    if at(w,i+1) == ":=" { flags |= 4; }
    if decl >= 0 {
        let before = at(w,decl-1);
        if before == "as" { return 0,flags; }
        if one_of(before,"func io") { return 7,flags; }
        if before == "(" && at(w,decl+1) == ":" {
            if at(w,decl+2) != "own" { flags |= 2; }
            return 3,flags;
        }
        if before == "const" { flags |= 2; }
    }
    if at(w,i-1) == "$" { return 6,flags; }
    if t.tag == tok::type_identifier { return 1,flags; }
    if t.tag == tok::selector || at(w,i-1) == "." { return 5,flags; }
    if t.tag == tok::identifier { return 4,flags; }
    if one_of(t.text,"( ) [ ] { } , . : ;") { return -1,0; }
    return 14,0;
}

fn semantic_tokens(s: Text, w: const Word[:]) -> u8[>..] {
    let resolved = bindings(w);
    var out = str("{\"data\":[");
    var line = 0;
    var col = 0;
    var last_line = 0;
    var last_col = 0;
    var pos = 0;
    for t,i in w {
        let kind,flags = semantic_kind(w,i,resolved[i]);
        if kind < 0 { continue; }
        while pos < t.start {
            if s[pos] == '\n' { line++; col = 0; }
            else { col += units(s[pos]); }
            pos++;
        }
        // Split multiline tokens for clients without multilineTokenSupport.
        while pos < t.end {
            let start = col;
            while pos < t.end && s[pos] != '\n' {
                if s[pos] != '\r' { col += units(s[pos]); }
                pos++;
            }
            if col > start {
                if last_line != line { last_col = 0; }
                comma(out);
                format(out,line-last_line,",",start-last_col,",",col-start,",",kind,",",flags);
                last_col = start;
                last_line = line;
            }
            if pos < t.end { pos++; line++; col = 0; }
        }
    }
    out.append("]}");
    return out;
}

fn document_feature(server: Session, method: Text, params: json::Node?, uri: Text, s: Text) -> u8[>..] {
    if method == "textDocument/formatting" {
        let formatted = format_source(s);
        if formatted[..] == s { return str("[]"); }
        return str("[{\"range\":",span(s,0,s.len),",\"newText\":",quote(formatted),"}]");
    }
    var w: Word[>..] = [];
    var layout: u32[>..] = [];
    let _ = scan(s,w,layout);
    if method == "textDocument/semanticTokens/full" { return semantic_tokens(s,w); }
    let cursor = offset(s,json::member(params,"position"));
    if method == "textDocument/signatureHelp" { return signature_help(server,uri,s,w,cursor); }
    if method == "textDocument/inlayHint" { return inlay_hints(server,uri,w,s,params); }
    if method == "textDocument/codeLens" { return code_lenses(server,w,s,uri); }
    var chosen = -1;
    for t,i in w {
        if t.start <= cursor && t.end >= cursor {
            if t.tag == tok::identifier || t.tag == tok::type_identifier || one_of(t.text,keywords) || t.tag == tok::intrinsic {
                chosen = i;
            }
        }
    }
    var out = str("[");
    let name = at(w,chosen);
    if method == "textDocument/typeDefinition" { return type_definition(server,uri,w,s,chosen); }
    if method == "textDocument/implementation" { let _ = implementations(server,name,out); }
    else if method == "textDocument/codeAction" { return code_actions(server,params,uri,s,w); }
    else if method == "textDocument/completion" {
        for word in split(str(keywords," ",builtins),' ') {
            comma(out);
            format(out,"{\"label\":",quote(word),",\"kind\":14}");
        }
        for t,i in w {
            if symbol_kind(w,i) != 0 {
                comma(out);
                format(out,"{\"label\":",quote(t.text),",\"kind\":6}");
            }
        }
    } else if method == "textDocument/foldingRange" {
        var i = 0;
        while i < w.len {
            let end = row_end(w,i);
            var j = end;
            while j < w.len && w[j].indent > w[i].indent { j++; }
            if j > end {
                comma(out);
                format(out,"{\"startLine\":",w[i].line,",\"endLine\":",w[j-1].line,"}");
            }
            i = end;
        }
    } else if method == "textDocument/documentSymbol" {
        symbols(out,w,s,uri,"",false);
    } else if one_of(method,"textDocument/hover textDocument/definition") {
        for t,i in w {
            if t.tag != tok::string || cursor < t.start || cursor > t.end || at(w,i-1) != "from" { continue; }
            let target = module_uri(server,uri,t.text);
            if target.len > 0 && method == "textDocument/definition" {
                return str("{\"uri\":",quote(target),",\"range\":",span("",0,0),"}");
            }
        }
        if chosen < 0 {
            if method == "textDocument/hover" {
                for t in w { if cursor >= t.start && cursor < t.end { return reference_hover(t.text,span(s,t.start,t.end)); } }
            }
            return str("null");
        }
        let resolved = bindings(w);
        let decl = resolved[chosen];
        let literal = imported(w,chosen,resolved);
        if literal.len > 0 {
            let path = module_uri(server,uri,literal);
            var data: u8[>..] = [];
            if read_source(server,path,data) {
                var other: Word[>..] = [];
                let _ = scan(data,other,layout);
                let idx = lookup(other,name);
                if idx >= 0 {
                    if method == "textDocument/definition" { return location(path,data,other[idx]); }
                    return hover_info(data,other,idx,span(s,w[chosen].start,w[chosen].end),"",literal);
                }
            }
        }
        if method == "textDocument/definition" {
            if decl < 0 { return str("null"); }
            return str("{\"uri\":",quote(uri),",\"range\":",span(s,w[decl].start,w[decl].end),"}");
        }
        var md: u8[>..] = [];
        if name == "produce" { md.append("Create a single-use stream `[T]`. The body starts when a consumer requests items."); }
        else if name == "yield" { md.append("Emit one item to the current producer's consumer."); }
        else if decl >= 0 {
            var probe = chosen;
            if chosen == decl {
                for j in decl+1..w.len { if resolved[j] == decl { probe = j; break; } }
            }
            var ty: u8[>..] = [];
            if probe != decl && annotation(w,s,decl).len == 0 { ty = live_type(server,uri,w[probe]); }
            if ty.len == 0 { ty = binding_type(server,uri,w,s,resolved,decl); }
            return hover_info(s,w,decl,span(s,w[chosen].start,w[chosen].end),ty);
        } else { return reference_hover(name,span(s,w[chosen].start,w[chosen].end)); }
        return str("{\"contents\":{\"kind\":\"markdown\",\"value\":",quote(md),"},\"range\":",span(s,w[chosen].start,w[chosen].end),"}");
    } else if method == "textDocument/documentHighlight" {
        if chosen < 0 { return str("[]"); }
        let resolved = bindings(w);
        for t,i in w {
            if t.text != name || resolved[i] != resolved[chosen] { continue; }
            let decl = symbol_kind(w,i) != 0;
            comma(out);
            let kind = if decl || at(w,i+1) == ":=" { 3 } else { 2 };
            format(out,"{\"kind\":",kind,",\"range\":",span(s,t.start,t.end),"}");
        }
    } else { return str(""); }
    out.push(']');
    return out;
}
