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

fn diagnostics(s: Text, reports: Text, target: Text, uri: Text) -> u8[>..] {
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
    lint(w,issues,messages,uri);
    for d in issues {
        comma(out);
        let severity = if d.hint { 4 } else { 2 };
        format(out,"{\"severity\":",severity,",\"source\":\"squid\",\"range\":",span(s,d.start,d.end),
               ",\"code\":",quote(d.code),",\"message\":",quote(message(d,messages)),"}");
    }
    out.push(']');
    return out;
}

let keywords = "func const let io type is data effect contract opaque import from as pub own return if then else case of for while in ever break continue use handler true false and or not self where implement do produce yield fork region layer test";
let builtins = "Unit Bool U8 I8 U16 I16 U32 I32 U64 I64 F32 F64 Text String";

fn symbol_kind(w: const Word[:], i: i64) -> i64 {
    let a = at(w,i-1);
    if one_of(a,"func io") && !one_of(at(w,i),"const func") { return 12; }
    if a == "type" { return 5; }
    if a == "const" { return 14; }
    if a == "let" || a == "as" || (a == "(" && at(w,i+1) == ":") { return 13; }
    return 0;
}

fn document_feature(method: Text, params: json::Node?, uri: Text, s: Text) -> u8[>..] {
    if method == "textDocument/formatting" {
        let formatted = format_source(s);
        if formatted[..] == s { return str("[]"); }
        return str("[{\"range\":",span(s,0,s.len),",\"newText\":",quote(formatted),"}]");
    }
    var w: Word[>..] = [];
    var layout: u32[>..] = [];
    let _ = scan(s,w,layout);
    let cursor = offset(s,json::member(params,"position"));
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
    if method == "textDocument/codeAction" {
        var issues: Issue[>..] = [];
        var messages: u8[>..] = [];
        lint(w,issues,messages,uri);
        let region = json::member(params,"range");
        let start = offset(s,json::member(region,"start"));
        let end = offset(s,json::member(region,"end"));
        for d in issues {
            if (d.replacement == 0 && d.code != "REDUNDANT_COPY") || d.end < start || d.start > end { continue; }
            let pos = d.msg+d.len;
            let replacement = messages[pos..pos+d.replacement];
            comma(out);
            format(out,"{\"title\":",quote(message(d,messages)),",\"kind\":\"quickfix\",\"edit\":{\"changes\":{",quote(uri),
                ":[{\"range\":",span(s,d.start,d.end),",\"newText\":",quote(replacement),"}]}}}");
        }
    } else if method == "textDocument/completion" {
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
        for t,i in w {
            let kind = symbol_kind(w,i);
            if kind == 0 || t.indent > 0 || at(w,i-1) == "(" { continue; }
            let range = span(s,t.start,t.end);
            comma(out);
            format(out,"{\"name\":",quote(t.text),",\"kind\":",kind,",\"range\":",range,",\"selectionRange\":",range,"}");
        }
    } else if one_of(method,"textDocument/hover textDocument/definition") {
        if chosen < 0 { return str("null"); }
        var decl = -1;
        for t,i in w {
            if t.text == name && symbol_kind(w,i) != 0 && (i <= chosen || decl < 0) { decl = i; }
        }
        if method == "textDocument/definition" {
            if decl < 0 { return str("null"); }
            return str("{\"uri\":",quote(uri),",\"range\":",span(s,w[decl].start,w[decl].end),"}");
        }
        var md: u8[>..] = [];
        if name == "produce" { md.append("Create a single-use stream `[T]`. The body starts when a consumer requests items."); }
        else if name == "yield" { md.append("Emit one item to the current producer's consumer."); }
        else if decl >= 0 {
            let t = w[decl];
            format(md,"```squid\n",s[t.start-t.col+t.indent..w[row_end(w,decl)-1].end],"\n```");
        } else { return str("null"); }
        return str("{\"contents\":{\"kind\":\"markdown\",\"value\":",quote(md),"},\"range\":",span(s,w[chosen].start,w[chosen].end),"}");
    } else if one_of(method,"textDocument/references textDocument/documentHighlight") {
        let include,_ = json::as_bool(json::member(json::member(params,"context"),"includeDeclaration"));
        for t,i in w {
            if t.text != name { continue; }
            let decl = symbol_kind(w,i) != 0;
            if method == "textDocument/references" {
                if decl && !include { continue; }
                comma(out);
                format(out,"{\"uri\":",quote(uri),",\"range\":",span(s,t.start,t.end),"}");
            } else {
                comma(out);
                let kind = if decl || at(w,i+1) == ":=" { 3 } else { 2 };
                format(out,"{\"kind\":",kind,",\"range\":",span(s,t.start,t.end),"}");
            }
        }
    } else { return str(""); }
    out.push(']');
    return out;
}
