import std;
import os;
import json;
import source;
import project;

fn doc_comment(src: Text, pos: i64) -> u8[>..] {
    var end = max(0,rfind(src[..pos],"\n"));
    var start = end;
    while start > 0 {
        let prev = rfind(src[..start],"\n")+1;
        let line = trim(src[prev..start]);
        if !starts_with(line,"//") || starts_with(line,"//!") { break; }
        start = max(prev-1,0);
    }
    var out: u8[>..] = [];
    for line in split(trim(src[start..end]),'\n') {
        let text = trim(line);
        if starts_with(text,"///") { format(out,trim(text[3..]),"\n"); }
        else if starts_with(text,"//") { format(out,trim(text[2..]),"\n"); }
    }
    return out;
}

fn escaped_html(text: Text) -> u8[>..] {
    var out: u8[>..] = [];
    for c in text {
        if c == '&' { out.append("&amp;"); }
        else if c == '<' { out.append("&lt;"); }
        else if c == '>' { out.append("&gt;"); }
        else { out.push(c); }
    }
    return out;
}

fn module_doc(module: json::Node?, file: Text, search: Text, html: bool, out: u8[>..]&) -> i64 {
    var source: u8[>..] = [];
    let _ = read_file(string_field(module,"filename"),source);
    var hits = 0;
    if search.len == 0 {
        if html { format(out,"<h2>",escaped_html(file),"</h2>\n"); }
        else { format(out,"# ",file,"\n\n"); }
        for line in split(source,'\n') {
            if !starts_with(line,"//!") { break; }
            let doc = trim(line[3..]);
            if html { format(out,"<p>",escaped_html(doc),"</p>\n"); }
            else { format(out,doc,"\n"); }
        }
    }
    for group in split("types traits effects values",' ') {
        let items = json::member(module,group);
        if items {
            var item = items.first;
            while item {
                let name = string_field(item,"name");
                let start = max(0,min(int_field(item,"start"),source.len));
                let end = max(start,min(int_field(item,"end"),source.len));
                let doc = doc_comment(source,start);
                let decl = source[start..end];
                var sig: u8[>..] = [];
                if group == "values" {
                    let kind = string_field(item,"kind");
                    let modifier = string_field(item,"modifier");
                    if modifier.len != 0 { format(sig,modifier," "); }
                    format(sig,kind," ",name,": ",string_field(item,"type"));
                } else if string_field(item,"kind") == "opaque" {
                    format(sig,"type ",name," is opaque");
                } else { sig.append(decl); }
                if search.len > 0 {
                    var text = str(sig,"\n",doc);
                    to_lower(text);
                    if find(text,search) >= 0 {
                        format(out,file," :: ",sig,"\n",doc);
                        hits++;
                    }
                } else if html {
                    format(out,"<h3>",escaped_html(name),"</h3><pre>",escaped_html(sig),"</pre><p>",escaped_html(doc),"</p>\n");
                    hits++;
                } else {
                    format(out,"\n## `",name,"`\n\n```squid\n",sig,"\n```\n\n",doc);
                    hits++;
                }
                item .= item.next;
            }
        }
    }
    return hits;
}

fn doc_command(argv: u8[:][:]) -> i32 {
    var target: u8[>..] = [];
    var search: u8[>..] = [];
    var outdir: u8[>..] = [];
    var machine = false;
    var html = false;
    var i = 2;
    while i < argv.len {
        let a = argv[i];
        i++;
        if one_of(a,"--help -h") {
            print("Usage: squid doc [TARGET.sq|DIR] [--search QUERY] [--out DIR [--html]] [--json]");
            return 0;
        } else if a == "--json" { machine = true; }
        else if a == "--html" { html = true; }
        else if a == "--search" && i < argv.len { search.append(argv[i]); to_lower(search); i++; }
        else if a == "--out" && i < argv.len { outdir.append(argv[i]); i++; }
        else if starts_with(a,"-") || target.len > 0 { return fail(str("Invalid option ",a),2); }
        else { target.append(a); }
    }
    if target.len == 0 { format(target,home(),"/std"); }
    let directory = is_dir(target);
    if directory {
        var entries: u8[>..] = [];
        if !list_dir(target,entries) { return fail("Cannot list documentation target"); }
        var index: u8[>..] = [];
        for entry,j in split(entries,'\n') {
            if !ends_with(entry,".sq") || one_of(entry,"prelude.sq build.sq") || entry[0] == '_' || entry[0] == '.' { continue; }
            format(index,"import * as _doc_",j," from ",quote(str("./",entry[..entry.len-3])),"\n");
        }
        index.append("io _doc_entry (): U32 => return 0\n");
        format(target,"/.squid-doc-",random_seed(),".sq-tmp");
        if !write_file_atomic(target,index) { return fail("Cannot create documentation entry"); }
    }
    let id = compile_project("doc-project",target,"",argv[..0]);
    var raw: u8[>..] = [];
    var status = 1;
    if id != 0 { status = wait_process(id,1); collect(id,raw); }
    if directory { let _ = delete_file(target); }
    if status != 0 { return fail(str("Documentation query failed\n",raw)); }
    if machine { write_stdout(raw); return 0; }
    var index: u8[>..] = [];
    if outdir.len > 0 {
        if !make_dir(outdir) { return fail("Cannot create documentation directory"); }
        if html { index.append("<!doctype html><meta charset=utf-8><title>Squid Documentation</title><h1>Squid Documentation</h1>\n"); }
        else { index.append("# Squid Documentation\n\n"); }
    }
    var hits = 0;
    var count = 0;
    for line in split(raw,'\n') {
        var nodes: json::Node[>..] = [];
        var decoded: u8[>..] = [];
        let module,_ = json::parse(line,nodes,decoded);
        if string_field(module,"kind") != "doc_module" { continue; }
        let filename = string_field(module,"filename");
        let file = filename[max(rfind(filename,"/"),rfind(filename,"\\"))+1..];
        if directory && ends_with(target,file) { continue; }
        let prelude,_ = json::as_bool(json::member(module,"is_prelude"));
        if prelude && !ends_with(target,"prelude.sq") && search.len == 0 && outdir.len == 0 { continue; }
        var body: u8[>..] = [];
        hits += module_doc(module,file,search,html,body);
        if outdir.len == 0 || search.len > 0 { write_stdout(body); }
        else if html { index.append(body); }
        else {
            let slug = str(count,"-",file,".md");
            if !write_file_atomic(str(outdir,"/",slug),body) { return fail("Cannot write documentation"); }
            format(index,"- [",file,"](",slug,")\n");
        }
        count++;
    }
    if search.len > 0 { print(str(hits," match(es)")); }
    else if outdir.len > 0 {
        let name = if html { "index.html" } else { "index.md" };
        if !write_file_atomic(str(outdir,"/",name),index) { return fail("Cannot write documentation index"); }
        print(str("Wrote ",count," modules to ",outdir));
    }
    return 0;
}
