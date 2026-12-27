// Navigation uses the editor's open buffers first, including unsaved imports.
import std;
import os;
import json;
import source;
import project;
import parse.token;
import features;
import lsp;
namespace tok = squid_parse_token;

fn normalized(path: Text) -> u8[>..] {
    var out: u8[>..] = [];
    if starts_with(path,"/") { out.push('/'); }
    for part in split(path,'/') {
        if part.len == 0 || part == "." { continue; }
        if part == ".." {
            out.resize(max(1,rfind(out,"/")));
            continue;
        }
        if out.len > 0 && out[out.len-1] != '/' { out.push('/'); }
        out.append(part);
    }
    return out;
}

fn source_uri(server: Session, path: Text) -> u8[>..] {
    for doc in server.docs {
        let uri = get(server,doc.uri);
        if file_path(uri)[..] == path { return str(uri); }
    }
    var out = str("file://");
    if !starts_with(path,"/") { out.push('/'); }
    let hex = "0123456789ABCDEF";
    for c in path {
        if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
           c == '/' || c == ':' || c == '-' || c == '_' || c == '~' || c == '.' { out.push(c); }
        else { out.push('%'); out.push(hex[c>>4]); out.push(hex[c&15]); }
    }
    return out;
}

fn read_source(server: Session, uri: Text, data: u8[>..]&) -> bool {
    for doc in server.docs {
        if get(server,doc.uri) == uri { data.append(get(server,doc.text)); return true; }
    }
    return read_file(file_path(uri),data);
}

fn workspace(server: Session, names: u8[>..]&, uris: Text[>..]&) {
    for doc in server.docs { uris.push(get(server,doc.uri)); }
    let root = server.root[..];
    if root.len < 2 { return; }
    var paths: Text[>..] = [root];
    var storage: u8[>..] = [];
    if !discover(paths,storage,true) { return; }
    for path in paths {
        let uri = source_uri(server,path);
        var open = false;
        for doc in server.docs { if get(server,doc.uri) == uri[..] { open = true; break; } }
        if !open {
            let from = names.len;
            names.append(uri);
            uris.push(names[from..]);
        }
    }
}

fn module_uri(server: Session, uri: Text, literal: Text) -> u8[>..] {
    if literal.len < 3 || literal[0] != '"' || literal[literal.len-1] != '"' { return str(""); }
    let path = file_path(uri);
    if path.len == 0 { return str(""); }
    let name = literal[1..literal.len-1];
    if find(name,"\0") >= 0 { return str(""); }
    var file: u8[>..] = [];
    if starts_with(name,"./") || starts_with(name,"../") { format(file,parent(path),"/",name); }
    else {
        var flags: u8[>..] = [];
        for opt in server.options { format(flags,opt,"\0"); }
        project_defaults(flags,path,server.options);
        let args = split(flags,0 as u8);
        for arg,i in args {
            if i+1 == args.len { break; }
            if arg == "--std-root" && starts_with(name,"std/") { format(file,absolute(args[i+1]),"/",name[4..]); break; }
            if arg == "--alias" {
                let key,value,ok = split_once(args[i+1],'=');
                if ok && starts_with(name,key) { format(file,absolute(value),"/",name[key.len..]); break; }
            }
        }
        if file.len == 0 { return str(""); }
    }
    if !ends_with(file,".sq") { file.append(".sq"); }
    return source_uri(server,normalized(file));
}

fn row_start(w: const Word[:], i: i64) -> i64 {
    var j = i;
    while j > 0 && w[j-1].line == w[i].line { j--; }
    return j;
}

fn identifier(t: Word) -> bool { return t.tag == tok::identifier || t.tag == tok::type_identifier; }

fn valid_name(name: Text) -> bool {
    var w: Word[>..] = [];
    var layout: u32[>..] = [];
    return scan(name,w,layout) && w.len == 1 && identifier(w[0]) && w[0].text == name && name != "_" && !one_of(name,keywords);
}

// Interpolation delimiters are not record braces. Re-lex only the expression
// islands, keeping their original byte offsets, including nested templates.
fn expression_words(t: Word, out: Word[>..]&) {
    if t.tag != tok::template_string { out.push(t); return; }
    var pos = 2;
    while pos+1 < t.text.len {
        let c = t.text[pos];
        if c == '\\' || (c == '{' && t.text[pos+1] == '{') { pos += 2; continue; }
        pos++;
        if c != '{' { continue; }
        var nested: Word[>..] = [];
        var layout: u32[>..] = [];
        let _ = scan(t.text[pos..],nested,layout);
        var level = 0;
        var end = t.text.len;
        for part in nested {
            if part.text == "}" {
                if level == 0 { end = pos+part.end; break; }
                level--;
            }
            if part.text == "{" { level++; }
            let item = Word {part.text,part.tag,part.starts_statement,t.start+pos+part.start,
                             t.start+pos+part.end,t.line,t.col+pos+part.start,t.indent};
            out.push(item);
        }
        pos = end;
    }
}

fn reference_words(s: Text, out: Word[>..]&) {
    var w: Word[>..] = [];
    var layout: u32[>..] = [];
    let _ = scan(s,w,layout);
    for depth in 32 {
        var templates = false;
        for t in w {
            if t.tag == tok::template_string { templates = true; break; }
        }
        if !templates { break; }
        out.resize(0);
        for t in w { expression_words(t,out); }
        w.resize(0);
        w.append(out);
    }
    out.resize(0);
    out.append(w);
}

fn lookup(w: const Word[:], name: Text) -> i64 {
    for t,i in w {
        if t.indent == 0 && t.text == name && symbol_kind(w,i) != 0 && at(w,i-1) != "(" { return i; }
    }
    return -1;
}

fn location(uri: Text, s: Text, t: Word) -> u8[>..] {
    return str("{\"uri\":",quote(uri),",\"range\":",span(s,t.start,t.end),"}");
}

// Resolve either an explicitly imported name or a qualified namespace use.
fn imported(w: const Word[:], i: i64, ids: const i64[:]) -> Text {
    if i < 0 || !identifier(w[i]) || field_label(w,i) { return ""; }
    let decl = ids[i];
    if decl >= 0 && at(w,row_start(w,decl)) != "import" { return ""; }
    let qualified = at(w,i-1) == ".";
    for t,j in w {
        if t.text != "import" { continue; }
        let end = row_end(w,j);
        if at(w,j+1) == "*" {
            if qualified && i >= 2 && ids[i-2] == j+3 { return at(w,end-1); }
        } else if !qualified {
            for k in j+2..max(j+2,end-2) {
                if at(w,k) == w[i].text && at(w,k-1) != "as" && (at(w,k+1) != "as" || i == k) { return at(w,end-1); }
            }
        }
    }
    return "";
}

fn hover_info(s: Text, w: const Word[:], decl: i64, range: Text, ty: Text = "", module: Text = "") -> u8[>..] {
    let t = w[decl];
    let begin = row_start(w,decl);
    let finish = row_end(w,decl);
    var first = begin;
    while first > 0 && w[first-1].tag == tok::comment && w[first-1].line+1 == w[first].line && w[first-1].col == t.indent { first--; }
    var md = str("```squid\n",s[w[begin].start..w[finish-1].end],"\n```");
    if ty.len > 0 { format(md,"\n\nType `",ty,"`"); }
    if module.len > 0 { format(md,"\n\nImported from: `",module,"`"); }
    for i in first..begin { format(md,"\n",trim(w[i].text[2..])); }
    return str("{\"contents\":{\"kind\":\"markdown\",\"value\":",quote(md),"},\"range\":",range,"}");
}

fn shorthand(w: const Word[:], i: i64) -> bool {
    if !one_of(at(w,i-1),"{ ,") || !one_of(at(w,i+1),"} ,") { return false; }
    var depth = 0;
    for back in i {
        let j = i-1-back;
        if one_of(w[j].text,") ] }") { depth++; }
        if one_of(w[j].text,"( [ { #[") {
            if depth == 0 { return w[j].text == "{" && at(w,j-1) != "import"; }
            depth--;
        }
    }
    return false;
}

fn references(server: Session, method: Text, params: json::Node?, uri: Text, s: Text) -> u8[>..] {
    var w: Word[>..] = [];
    reference_words(s,w);
    let cursor = offset(s,json::member(params,"position"));
    var chosen = -1;
    for t,i in w { if identifier(t) && t.start <= cursor && t.end >= cursor { chosen = i; } }
    let rename = method == "textDocument/rename";
    let prepare = method == "textDocument/prepareRename";
    let empty = if prepare || rename { "null" } else { "[]" };
    if chosen < 0 { return str(empty); }
    let name = w[chosen].text;
    let resolved = bindings(w);
    let decl = resolved[chosen];
    let module = imported(w,chosen,resolved);
    var origin = str(uri);
    if module.len > 0 { origin = module_uri(server,uri,module); }
    else if decl < 0 { return str(empty); }
    let global = module.len > 0 || (w[decl].indent == 0 && at(w,decl-1) != "(" && at(w,decl-1) != "as");
    if prepare {
        return str("{\"range\":",span(s,w[chosen].start,w[chosen].end),",\"placeholder\":",quote(name),"}");
    }
    let new_name = string_field(params,"newName");
    if rename && !valid_name(new_name) { return str("null"); }
    let include,_ = json::as_bool(json::member(json::member(params,"context"),"includeDeclaration"));
    var paths: Text[>..] = [];
    var names: u8[>..] = [];
    if global { workspace(server,names,paths); } else { paths.push(uri); }
    var seen = false;
    for path in paths { if path == origin[..] { seen = true; } }
    if !seen {
        if rename { return str("null"); }
        paths.push(origin);
    }
    var out = str("[");
    var found = false;
    for path in paths {
        var data: u8[>..] = [];
        if !read_source(server,path,data) || find(data,name) < 0 { continue; }
        var words: Word[>..] = [];
        reference_words(data,words);
        let ids = bindings(words);
        var target = decl;
        let here = origin[..] == path;
        if global && here { target = lookup(words,name); }
        if here && target < 0 { continue; }
        if here { found = true; }
        var edits = str("[");
        for t,i in words {
            if t.text != name || !identifier(t) { continue; }
            if here {
                if ids[i] != target || (i == target && !include && !rename) { continue; }
            } else {
                let lit = imported(words,i,ids);
                if lit.len == 0 || module_uri(server,path,lit)[..] != origin[..] { continue; }
            }
            if rename {
                comma(edits);
                var value = str("");
                if shorthand(words,i) { format(value,name,": "); }
                value.append(new_name);
                format(edits,"{\"range\":",span(data,t.start,t.end),",\"newText\":",quote(value),"}");
            } else { comma(out); out.append(location(path,data,t)); }
        }
        if edits.len > 1 {
            var scope_start = target;
            var scope_end = target+1;
            if !global {
                while scope_start > 0 && words[scope_start].indent > 0 { scope_start--; }
                scope_start = row_start(words,scope_start);
                while scope_end < words.len && (words[scope_end].indent > 0 || words[scope_end].line == words[target].line) { scope_end++; }
            }
            for t,i in words {
                if t.text != new_name || t.text == name || symbol_kind(words,i) == 0 { continue; }
                if global || (i >= scope_start && i < scope_end && ids[i] == i) {
                    return str("null");
                }
            }
            comma(out);
            format(out,quote(path),":",edits,"]");
        }
    }
    if rename {
        if !found { return str("null"); }
        return str("{\"changes\":{",out[1..],"}}");
    }
    out.push(']');
    return out;
}
