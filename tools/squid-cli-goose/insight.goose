import std;
import json;
import source;
import project;
import parse.token;
import navigation;
import features;
import lsp;
import reference;
namespace tok = squid_parse_token;

fn reference_hover(name: Text, range: Text) -> u8[>..] {
    for entry in reference_entries {
        if entry.name != name { continue; }
        let md = str("```squid\n",entry.signature,"\n```\n\n",entry.description,"\n\n*",entry.section,"*");
        return str("{\"contents\":{\"kind\":\"markdown\",\"value\":",quote(md),"},\"range\":",range,"}");
    }
    return str("null");
}

fn intrinsic_completion(s: Text, pos: i64) -> u8[>..] {
    var start = pos;
    while start > 0 {
        let c = s[start-1];
        if c != '.' && c != '_' && !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') { break; }
        start--;
    }
    if start == 0 || s[start-1] != '@' { return str(""); }
    start--;
    var out = str("[");
    let range = span(s,start,pos);
    for entry in reference_entries {
        if entry.section != "Squid Intrinsics" || !starts_with(entry.name,s[start..pos]) { continue; }
        comma(out);
        format(out,"{\"label\":",quote(entry.name),",\"kind\":14,\"detail\":",quote(entry.signature),
               ",\"documentation\":",quote(entry.description),",\"textEdit\":{\"range\":",range,",\"newText\":",quote(entry.name),"}}");
    }
    out.push(']');
    return out;
}

fn signature(w: const Word[:], s: Text, idx: i64) -> Text {
    if idx < 0 { return ""; }
    let begin = row_start(w,idx);
    var end = row_end(w,idx);
    for j in idx+1..end {
        if one_of(w[j].text,"=> =") || w[j].tag == tok::comment { end = j; break; }
    }
    return s[w[begin].start..w[end-1].end];
}

fn parameters(sig: Text, labels: Text[>..]&) {
    var level = 0;
    var start = 0;
    for c,i in sig {
        if c == ':' && level == 0 { break; }
        if c == '(' {
            if level == 0 { start = i+1; }
            level++;
        }
        if c == ')' && level > 0 {
            level--;
            if level == 0 { labels.push(sig[start..i]); }
        }
    }
}

// Count completed arguments only at this call's depth. A pipeline supplies
// the first argument, and parenthesized subexpressions each count as one.
fn signature_help(server: Session, uri: Text, s: Text, w: const Word[:], cursor: i64) -> u8[>..] {
    var end = 0;
    while end < w.len && w[end].start < cursor { end++; }
    if end == 0 || find(s[min(cursor,w[end-1].end)..cursor],"\n") >= 0 { return str("null"); }
    let resolved = bindings(w);
    var level = 0;
    var active = 0;
    var label: u8[>..] = [];
    var description: Text = "";
    for back in end {
        let i = end-1-back;
        let t = w[i];
        if t.line != w[end-1].line { break; }
        if one_of(t.text,") ] }") { level++; continue; }
        if one_of(t.text,"( [ {") {
            if level == 0 { active = 0; continue; }
            level--;
            if level == 0 { active++; }
            continue;
        }
        if level > 0 || t.tag == tok::comment || t.text == "," { continue; }
        if one_of(t.text,"=> = := return let if then else |>") { break; }
        let idx = resolved[i];
        if idx >= 0 && symbol_kind(w,idx) == 12 && i != idx {
            label.append(signature(w,s,idx));
        } else if t.tag == tok::intrinsic {
            for entry in reference_entries {
                if entry.name == t.text && entry.section == "Squid Intrinsics" {
                    label.append(entry.signature);
                    description = entry.description;
                    break;
                }
            }
        } else if identifier(t) && idx < 0 {
            let literal = imported(w,i,idx);
            if literal.len > 0 {
                var data: u8[>..] = [];
                if read_source(server,module_uri(server,uri,literal),data) {
                    var other: Word[>..] = [];
                    var layout: u32[>..] = [];
                    let _ = scan(data,other,layout);
                    label.append(signature(other,data,lookup(other,t.text)));
                }
            }
        }
        if label.len > 0 {
            if at(w,i-1) == "|>" || (at(w,i-1) == "." && at(w,i-3) == "|>") { active++; }
            break;
        }
        if t.end < cursor && at(w,i-1) != "." && t.text != "." { active++; }
    }
    if label.len == 0 { return str("null"); }
    var labels: Text[>..] = [];
    parameters(label,labels);
    var out = str("{\"signatures\":[{\"label\":",quote(label),",\"documentation\":",quote(description),",\"parameters\":[");
    for param in labels { comma(out); format(out,"{\"label\":",quote(param),"}"); }
    format(out,"]}],\"activeSignature\":0,\"activeParameter\":",min(active,max(0,labels.len-1)),"}");
    return out;
}

// A parameter's annotation stops at its matching ')'. A callable's result
// starts after all of its curried parameters.
fn annotation(w: const Word[:], s: Text, idx: i64) -> Text {
    if idx < 0 { return ""; }
    let end = row_end(w,idx);
    var depth = 0;
    var first = -1;
    for j in idx+1..end {
        let tok = w[j].text;
        if depth == 0 {
            if one_of(tok,") = => ,") || w[j].tag == tok::comment {
                if first >= 0 { return trim(s[w[first].start..w[j].start]); }
                break;
            }
            if tok == ":" && j+1 < end { first = j+1; }
        }
        if one_of(tok,"( [ {") { depth++; }
        if one_of(tok,") ] }") { depth--; }
    }
    if first >= 0 { return s[w[first].start..w[end-1].end]; }
    return "";
}

fn inferred(w: const Word[:], s: Text, ids: const i64[:], idx: i64) -> Text {
    if idx < 0 { return ""; }
    let explicit = annotation(w,s,idx);
    if explicit.len > 0 { return explicit; }
    if !one_of(at(w,idx-1),"let const") || at(w,idx+1) != "=" || idx+2 >= w.len { return ""; }
    let value = w[idx+2];
    let end = row_end(w,idx);
    if idx+2 >= end { return ""; }
    if idx+3 == end {
        if one_of(value.text,"true false") { return "Bool"; }
        if value.tag == tok::string { return "Text"; }
        if value.tag == tok::integer || value.tag == tok::float {
            for ty in split(builtins,' ') {
                var suffix = str(ty);
                to_lower(suffix);
                if ends_with(value.text,suffix) { return ty; }
            }
            return value.text;
        }
    }
    let target = ids[idx+2];
    if target >= 0 && (idx+3 == end || symbol_kind(w,target) == 12) {
        return annotation(w,s,target);
    }
    return "";
}

// Use a declared return type for an imported call even before a live
// completion session has finished its initial check.
fn binding_type(server: Session, uri: Text, w: const Word[:], s: Text, ids: const i64[:], idx: i64) -> u8[>..] {
    let ty = inferred(w,s,ids,idx);
    if ty.len > 0 || idx < 0 || at(w,idx+1) != "=" || idx+2 >= w.len { return str(ty); }
    var call = idx+2;
    if at(w,call+1) == "." { call += 2; }
    if call >= w.len || !identifier(w[call]) || w[call].line != w[idx].line { return str(""); }
    let literal = imported(w,call,ids[call]);
    if literal.len == 0 { return str(""); }
    var data: u8[>..] = [];
    if !read_source(server,module_uri(server,uri,literal),data) { return str(""); }
    var other: Word[>..] = [];
    var layout: u32[>..] = [];
    let _ = scan(data,other,layout);
    let target = lookup(other,w[call].text);
    if target < 0 || symbol_kind(other,target) != 12 || call+1 >= row_end(w,call) { return str(""); }
    return str(annotation(other,data,target));
}

fn inlay_hints(server: Session, uri: Text, w: const Word[:], s: Text, params: json::Node?) -> u8[>..] {
    let ids = bindings(w);
    let region = json::member(params,"range");
    var start = 0;
    var end = s.len;
    if region {
        start = offset(s,json::member(region,"start"));
        end = offset(s,json::member(region,"end"));
    }
    var out = str("[");
    for t,i in w {
        if t.start < start || t.end > end { continue; }
        if one_of(at(w,i-1),"let const") && at(w,i+1) == "=" {
            let ty = binding_type(server,uri,w,s,ids,i);
            if ty.len > 0 {
                comma(out);
                format(out,"{\"position\":",position(s,t.end),",\"kind\":1,\"label\":",quote(str(": ",ty)),"}");
            }
        }
        let decl = ids[i];
        if decl < 0 || decl == i || symbol_kind(w,decl) != 12 { continue; }
        let piped = at(w,i-1) == "|>";
        let sig = signature(w,s,decl);
        if piped {
            let result = annotation(w,s,decl);
            if result.len > 0 {
                comma(out);
                format(out,"{\"position\":",position(s,w[row_end(w,i)-1].end),",\"kind\":1,\"paddingLeft\":true,\"label\":",quote(str("-> ",result)),"}");
            }
        }
        if find(sig,"own ") < 0 { continue; }
        var labels: Text[>..] = [];
        parameters(sig,labels);
        var arg = i+1;
        for param,j in labels {
            if piped && j == 0 { continue; }
            if arg >= w.len || w[arg].line != t.line || one_of(at(w,arg),"|> ) ,") { break; }
            if find(param,"own ") >= 0 && w[arg].end <= end {
                comma(out);
                format(out,"{\"position\":",position(s,w[arg].start),",\"kind\":2,\"paddingRight\":true,\"label\":\"own\"}");
            }
            var depth = 0;
            while arg < w.len {
                if one_of(w[arg].text,"( [ {") { depth++; }
                if one_of(w[arg].text,") ] }") { depth--; }
                arg++;
                if depth <= 0 { break; }
            }
        }
    }
    out.push(']');
    return out;
}

fn type_definition(server: Session, uri: Text, w: const Word[:], s: Text, chosen: i64) -> u8[>..] {
    if chosen < 0 { return str("null"); }
    let ids = bindings(w);
    var nominal = str(w[chosen].text);
    if w[chosen].tag != tok::type_identifier {
        let ty = inferred(w,s,ids,ids[chosen]);
        var parts: Word[>..] = [];
        var layout: u32[>..] = [];
        let _ = scan(ty,parts,layout);
        nominal.resize(0);
        for part in parts { if part.tag == tok::type_identifier { nominal.append(part.text); break; } }
    }
    let name = nominal[..];
    if name.len == 0 { return str("null"); }
    for t,i in w {
        if t.text != name { continue; }
        if at(w,i-1) == "type" { return location(uri,s,t); }
        if at(w,row_start(w,i)) != "import" { continue; }
        let path = module_uri(server,uri,at(w,row_end(w,i)-1));
        var data: u8[>..] = [];
        if !read_source(server,path,data) { continue; }
        var other: Word[>..] = [];
        var layout: u32[>..] = [];
        let _ = scan(data,other,layout);
        let idx = lookup(other,name);
        if idx >= 0 { return location(path,data,other[idx]); }
    }
    return str("null");
}

fn implementations(server: Session, name: Text, out: u8[>..]&) -> i64 {
    var paths: Text[>..] = [];
    var names: u8[>..] = [];
    var total = 0;
    if name.len == 0 { return 0; }
    workspace(server,names,paths);
    for path in paths {
        var data: u8[>..] = [];
        if !read_source(server,path,data) || find(data,name) < 0 { continue; }
        var w: Word[>..] = [];
        var layout: u32[>..] = [];
        let _ = scan(data,w,layout);
        for t,i in w {
            if t.indent > 0 || !one_of(t.text,"const implement") || i+1 >= w.len { continue; }
            var last = i+1;
            var hit = t.text == "implement" && at(w,last) == name;
            if at(w,last+1) == "." && last+2 < w.len {
                hit = at(w,last) == name || at(w,last+2) == name;
                last += 2;
            }
            if at(w,last+1) == ":" && at(w,last+2) == name { hit = true; }
            if !hit { continue; }
            comma(out);
            format(out,"{\"uri\":",quote(path),",\"range\":",span(data,w[i+1].start,w[last].end),"}");
            total++;
        }
    }
    return total;
}

fn code_lenses(server: Session, w: const Word[:], s: Text, uri: Text) -> u8[>..] {
    var out = str("[");
    for t,i in w {
        if t.indent > 0 || i+1 >= w.len { continue; }
        if t.text == "test" && w[i+1].tag == tok::string {
            let title = w[i+1].text;
            if title.len < 2 { continue; }
            comma(out);
            format(out,"{\"range\":",span(s,t.start,w[i+1].end),",\"command\":{\"title\":\"▶ Run test\",\"command\":\"squid.runTest\",\"arguments\":[",
                quote(file_path(uri)),",",quote(title[1..title.len-1]),"]}}");
        }
        if t.text == "type" {
            let name = w[i+1];
            let sig = signature(w,s,i+1);
            if find(sig,"is trait") < 0 && find(sig,"is contract") < 0 { continue; }
            var locations = str("[");
            let count = implementations(server,name.text,locations);
            var title = str(count," implementation");
            if count != 1 { title.push('s'); }
            comma(out);
            format(out,"{\"range\":",span(s,name.start,name.end),",\"command\":{\"title\":",quote(title),
                   ",\"command\":\"squid.showImplementations\",\"arguments\":[",quote(uri),",",name.line,",",name.col,"]}}");
        }
    }
    out.push(']');
    return out;
}
