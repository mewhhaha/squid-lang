import std;
import json;
import project;
import source;
import features;
import insight;
import navigation;
import live;
import lsp;
import lint;
import parse.token;
namespace tok = squid_parse_token;

struct Actions {
    out: u8[>..]&, uri: Text, s: Text, start: i64, end: i64, kinds: Text,
}

fn edit(a: Actions, start: i64, end: i64, text: Text) -> u8[>..] {
    return str("{\"range\":",span(a.s,start,end),",\"newText\":",quote(text),"}");
}

fn requested(a: Actions, kind: Text) -> bool {
    if a.kinds.len == 0 { return true; }
    for filter in split(a.kinds,' ') {
        if filter == kind || starts_with(kind,str(filter,".")) { return true; }
    }
    return false;
}

fn offer(a: Actions, title: Text, kind: Text, edits: Text) {
    if edits.len == 0 || !requested(a,kind) { return; }
    comma(a.out);
    format(a.out,"{\"title\":",quote(title),",\"kind\":",quote(kind),",\"edit\":{\"changes\":{",quote(a.uri),":[",edits,"]}}}");
}

fn quick_fixes(server: Session, a: Actions, w: const Word[:]) {
    var issues: Issue[>..] = [];
    var messages: u8[>..] = [];
    lint(a.s,w,issues,messages,file_path(a.uri),standard_library_options(server));
    var fixes: u8[>..] = [];
    var last = 0;
    for d in issues {
        if d.replacement == 0 && d.code != "REDUNDANT_COPY" { continue; }
        let pos = d.msg+d.len;
        let change = edit(a,d.start,d.end,messages[pos..pos+d.replacement]);
        if d.end >= a.start && d.start <= a.end { offer(a,message(d,messages),"quickfix",change); }
        if d.start < last { continue; }
        comma(fixes);
        fixes.append(change);
        last = d.end;
    }
    offer(a,"Fix all Squid diagnostics","source.fixAll",fixes);
}

struct ImportItem { rank: i64, path: Text, star: bool, binding: Text }

fn import_before(a: ImportItem, b: ImportItem) -> bool {
    if a.rank != b.rank { return a.rank < b.rank; }
    if a.path != b.path { return compare(a.path,b.path) < 0; }
    if a.star != b.star { return a.star; }
    return compare(a.binding,b.binding) < 0;
}

// Only replace a contiguous, comment-free block. Retain the original spelling
// of aliased bindings, and never turn a commented import into a deletion.
fn organize(a: Actions, w: const Word[:]) {
    var first = 0;
    while first < w.len && w[first].tag == tok::comment { first++; }
    var stop = first;
    while at(w,stop) == "import" {
        stop = row_end(w,stop);
        if w[stop-1].tag != tok::string || at(w,stop-2) != "from" { return; }
    }
    if first == stop { return; }
    for t in w[stop..] { if t.text == "import" { return; } }
    var entries: ImportItem[>..] = [];
    var i = first;
    var unused = false;
    while i < stop {
        let end = row_end(w,i);
        let path = w[end-1].text;
        var rank = 1;
        if starts_with(path,"\"std/") { rank = 0; }
        if starts_with(path,"\".") { rank = 2; }
        let star = at(w,i+1) == "*";
        if star {
            if end != i+6 || at(w,i+2) != "as" { return; }
        } else if at(w,i+1) != "{" || at(w,end-3) != "}" { return; }
        let begin = if star { i+3 } else { i+2 };
        let limit = if star { end-2 } else { end-3 };
        var j = begin;
        while j < limit {
            let from = j;
            if at(w,j+1) == "as" { j += 2; }
            if j >= limit || !identifier(w[j]) || !identifier(w[from]) { return; }
            let name = w[j].text;
            if imported_binding_used(w[stop..],w[j]) {
                entries.push(ImportItem {rank,path,star,a.s[w[from].start..w[j].end]});
            } else {
                unused = true;
                if w[i].start <= a.end && w[end-1].end >= a.start {
                    var left = w[i].start;
                    var right = w[end-1].end;
                    if from > begin { left = w[from-1].start; right = w[j].end; }
                    else if j+2 < limit { left = w[from].start; right = w[j+2].start; }
                    offer(a,str("Remove unused import `",name,"`"),"quickfix",edit(a,left,right,""));
                }
            }
            j++;
            if j < limit {
                if at(w,j) != "," { return; }
                j++;
            }
        }
        i = end;
    }
    sort(entries) { x,y => import_before(x,y) }
    var organized: u8[>..] = [];
    var previous = -1;
    var index = 0;
    while index < entries.len {
        let item = entries[index];
        if previous >= 0 {
            organized.push('\n');
            if previous != item.rank { organized.push('\n'); }
        }
        previous = item.rank;
        index++;
        if item.star { format(organized,"import * as ",item.binding); }
        else {
            format(organized,"import { ",item.binding);
            while index < entries.len && entries[index].path == item.path && !entries[index].star {
                if entries[index].binding != entries[index-1].binding { format(organized,", ",entries[index].binding); }
                index++;
            }
            organized.append(" }");
        }
        format(organized," from ",item.path);
    }
    let left = w[first].start;
    let right = w[stop-1].end;
    if organized[..] == a.s[left..right] { return; }
    let change = edit(a,left,right,organized);
    offer(a,"Organize imports","source.organizeImports",change);
    if unused { offer(a,"Remove all unused imports","source.fixAll",change); }
}

fn extract_selection(a: Actions, w: const Word[:], row: const Word[:]) {
    if a.end <= a.start || row[0].indent == 0 || a.start <= row[0].start || a.end > row[row.len-1].end { return; }
    let selected = a.s[a.start..a.end];
    if trim(selected) != selected || find(selected,"\n") >= 0 { return; }
    var begin = false;
    var finish = false;
    for t in row {
        if t.start == a.start { begin = true; }
        if t.end == a.end { finish = true; }
        if t.start >= a.start && t.end <= a.end && (t.tag == tok::comment || one_of(t.text,"let return func = := =>")) { return; }
    }
    if !begin || !finish { return; }
    for t in w { if t.text == "extracted" { return; } }
    let pos = row[0].start;
    let indent = a.s[pos-row[0].indent..pos];
    let insert = edit(a,pos,pos,str("let extracted = ",selected,"\n",indent));
    offer(a,"Extract selection to `let extracted`","refactor.extract",str(insert,",",edit(a,a.start,a.end,"extracted")));
}

fn fill_case(a: Actions, w: const Word[:], ids: const i64[:], i: i64) {
    if at(w,i+2) != "of" { return; }
    let ty = inferred(w,a.s,ids,ids[i+1]);
    if ty.len == 0 { return; }
    var values: Text[>..] = [];
    if ty == "Bool" { values.push("true"); values.push("false"); }
    else if starts_with(ty,"\"") {
        for part in split(ty,'|') {
            if !starts_with(trim(part),"\"") || !ends_with(trim(part),"\"") { return; }
            values.push(trim(part));
        }
    } else {
        for t,j in w {
            if t.text != "type" || at(w,j+1) != ty { continue; }
            var k = j+2;
            while k+1 < w.len && (w[k].line == t.line || w[k].indent > t.indent) {
                if at(w,k) == "$" { values.push(a.s[w[k].start..w[k+1].end]); }
                k++;
            }
        }
    }
    let first = row_end(w,i);
    var stop = first;
    while stop < w.len && w[stop].indent > w[i].indent { stop++; }
    var extra: u8[>..] = [];
    var count = 0;
    for value in values {
        var present = false;
        var j = first;
        while j < stop {
            if w[j].indent == w[first].indent {
                if w[j].text == "_" { return; }
                if w[j].text == value || (w[j].text == "$" && at(w,j+1) == value[1..]) { present = true; }
            }
            j = row_end(w,j);
        }
        if !present {
            extra.push('\n');
            for n in w[i].indent+2 { extra.push(' '); }
            format(extra,value," => @hole");
            count++;
        }
    }
    let pos = w[stop-1].end;
    if count > 0 { offer(a,str("Fill ",count," missing `case` arm(s)"),"quickfix",edit(a,pos,pos,extra)); }
}

fn refactors(server: Session, a: Actions, w: const Word[:]) {
    // Computing a type annotation can ask the compiler for a completion
    // per binding. A quick fix or Fix All must never start those queries.
    let quick = requested(a,"quickfix");
    let rewrite = requested(a,"refactor.rewrite");
    let extract = requested(a,"refactor.extract");
    if !quick && !rewrite && !extract { return; }
    let ids = bindings(w);
    var i = 0;
    while i < w.len {
        let start = i;
        let end = row_end(w,i);
        let row = w[i..end];
        i = end;
        let last = w[end-1];
        if last.end < a.start || row[0].start-row[0].col > a.end { continue; }
        if extract { extract_selection(a,w,row); }
        for t,j in row {
            let idx = start+j;
            if quick && t.text == "case" { fill_case(a,w,ids,idx); }
            if rewrite && t.text == "let" && at(row,j+2) == "=" {
                let name = row[j+1];
                var ty: u8[>..] = [];
                for k in idx+3..w.len {
                    if ids[k] == idx+1 { ty = live_type(server,a.uri,w[k]); break; }
                }
                if ty.len == 0 { ty = binding_type(server,a.uri,w,a.s,ids,idx+1); }
                if ty.len > 0 && ty[0] >= 'A' && ty[0] <= 'Z' {
                    offer(a,str("Add explicit type annotation `: ",ty,"`"),"refactor.rewrite",edit(a,name.end,name.end,str(": ",ty)));
                }
            }
            if t.text == "=>" && t.indent == 0 && j+1 < row.len && last.tag != tok::comment &&
               (one_of(row[0].text,"func io") || (row[0].text == "pub" && at(row,1) == "func")) {
                if !rewrite { break; }
                var body = str("\n  ");
                if at(row,j+1) != "return" { body.append("return "); }
                body.append(a.s[row[j+1].start..last.end]);
                offer(a,"Convert to block-bodied function","refactor.rewrite",edit(a,t.end,last.end,body));
                break;
            }
            if rewrite && t.text == "if" && last.tag != tok::comment {
                var yes = j+1;
                while yes < row.len && at(row,yes) != "then" { yes++; }
                var no = yes+1;
                while no < row.len && at(row,no) != "else" { no++; }
                if yes <= j+1 || no <= yes+1 || no+1 >= row.len { continue; }
                let replacement = str("if not (",a.s[row[j+1].start..row[yes-1].end],") then ",
                    a.s[row[no+1].start..last.end]," else ",a.s[row[yes+1].start..row[no-1].end]);
                offer(a,"Invert `if` condition and swap branches","refactor.rewrite",edit(a,t.start,last.end,replacement));
            }
        }
    }
}

fn code_actions(server: Session, params: json::Node?, uri: Text, s: Text, w: const Word[:]) -> u8[>..] {
    let region = json::member(params,"range");
    let start = offset(s,json::member(region,"start"));
    let end = offset(s,json::member(region,"end"));
    var out = str("[");
    var kinds: u8[>..] = [];
    let only = json::member(json::member(params,"context"),"only");
    if only {
        var item = only.first;
        while item {
            let kind,_ = json::as_string(item);
            format(kinds,kind," ");
            item .= item.next;
        }
    }
    let actions = Actions {out,uri,s,start,end,kinds};
    let fixes = requested(actions,"quickfix") || requested(actions,"source.fixAll");
    if fixes { quick_fixes(server,actions,w); }
    if fixes || requested(actions,"source.organizeImports") { organize(actions,w); }
    refactors(server,actions,w);
    out.push(']');
    return out;
}
