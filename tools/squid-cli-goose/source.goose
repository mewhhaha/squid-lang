import std;
import json;
import os;
import parse.lexer;
import parse.token;
import support.error;
namespace lex = squid_parse_lexer;
namespace tok = squid_parse_token;

type Text = const u8[:];
struct Word {
    text: Text,
    tag: u32,
    starts_statement: bool,
    start: i64,
    end: i64,
    line: i64,
    col: i64,
    indent: i64,
}

fn quote(s: Text) -> u8[>..] {
    var out: u8[>..] = [];
    json::format_string(out, s);
    return out;
}

// Merge comments back into the compiler stream. Keep layout separately so
// the formatter can reject any edit that changes the compiler's grouping.
fn scan(s: Text, words: Word[>..]&, layout: u32[>..]&) -> bool {
    var tokens: tok::Token[>..<] = [];
    var comments: tok::Token[>..<] = [];
    var errors: lex::Diagnostic[>..<] = [];
    var result = lex::init(tokens, comments, errors);
    let status = lex::lex(s, result);
    var i = 0;
    var c = 0;
    var pos = 0;
    var line = 0;
    var base = 0;
    var indent = 0;
    var statement = true;
    while i < tokens.len || c < comments.len {
        var t = tok::Token {0, 0, 0};
        if c < comments.len && (i == tokens.len || comments[c].start < tokens[i].start) {
            t = comments[c];
            c++;
        } else {
            t = tokens[i];
            i++;
            layout.push(t.tag);
            // The lexer suppresses newlines inside groups and continuations.
            if t.tag == tok::newline { statement = true; }
        }
        if t.start == t.end || t.tag == tok::newline || t.tag == tok::dedent || t.tag == tok::indent { continue; }
        while pos < t.start {
            if s[pos] == '\n' { line++; base = pos + 1; }
            pos++;
        }
        if words.len == 0 || words[words.len-1].line != line { indent = pos - base; }
        words.push(Word {s[t.start..t.end],t.tag,statement,t.start as i64,t.end as i64,line,pos-base,indent});
        if t.tag != tok::comment { statement = false; }
    }
    return status == squid_error::Error.none && errors.len == 0;
}

// The test runner accepts compiler directives only in leading // lines.
fn test_directive(line: Text) -> Text,Text {
    let key,value,ok = split_once(line[2..],':');
    if !ok { return "",""; }
    return trim(key),trim(value);
}

fn disables_prelude(w: const Word[:]) -> bool {
    for t in w {
        if t.tag != tok::comment || !starts_with(t.text,"//") { break; }
        let name,value = test_directive(t.text);
        if name == "prelude" && value == "none" { return true; }
    }
    return false;
}

// A local qualified function can override the spelling of a prelude
// helper even when method syntax still resolves to the shipped version.
fn overrides_builtins(w: const Word[:]) -> bool {
    let builtin = "U8 I8 U16 I16 U32 I32 U64 I64 F32 F64 Bool Array View Packed Seq Maybe";
    var importing = false;
    for t,i in w {
        if t.tag == tok::kw_import { importing = true; }
        if importing && (t.text == "from" || t.tag == tok::string) { importing = false; }
        if importing && t.tag == tok::type_identifier && one_of(t.text,builtin) { return true; }
        if t.tag != tok::kw_func && t.tag != tok::kw_const && t.tag != tok::kw_type && t.text != "io" { continue; }
        let name = at(w,i+1);
        if name == "(" && at(w,i+3) == ")" &&
           one_of(at(w,i+2),"+ - * / % & ^ | << >> == != < > <= >= |>") { return true; }
        let member = at(w,i+2) == "." && i+3 < w.len && w[i+3].tag == tok::identifier;
        if (member || t.text == "type") &&
           one_of(name,builtin) { return true; }
    }
    return false;
}

fn at(w: const Word[:], i: i64) -> Text {
    if i < 0 || i >= w.len { return ""; }
    return w[i].text;
}

// A physical line can end halfway through a lambda or branch, even at
// the same indentation inside a group. Trust the compiler's layout tokens.
fn expression_end(w: const Word[:], end: i64, operators: Text = "") -> bool {
    if end < 0 || end > w.len { return false; }
    var next = end;
    while next < w.len && w[next].tag == tok::comment { next++; }
    return next == w.len || w[next].starts_statement ||
           one_of(w[next].text,") ] , } : then else") || one_of(w[next].text,operators);
}

// A selector, index or curried application can change the argument.
fn ends_argument(w: const Word[:], end: i64) -> bool {
    return expression_end(w,end,"+ - * / % == != < > <= >= and or |>");
}

fn row_end(w: const Word[:], i: i64) -> i64 {
    var end = i+1;
    while end < w.len && w[end].line == w[i].line { end++; }
    return end;
}

fn one_of(s: Text, options: Text) -> bool {
    if s.len == 0 { return false; }
    var start = 0;
    for c, i in options {
        if c != ' ' { continue; }
        if s == options[start..i] { return true; }
        start = i+1;
    }
    return s == options[start..];
}

fn fail(msg: Text, code: i32 = 1) -> i32 {
    write_stderr(str(msg,"\n"));
    return code;
}

extern fn path_kind(path: Text) -> i64 = "squid_path_kind";

// Tools write their output to `build` or `target` in the directory they run
// in or the project's own. Deeper directories with those names hold sources.
fn output_root(path: Text, entries: Text, workspace_only: bool) -> bool {
    for name in split(entries,'\n') {
        if one_of(name,".git squid.json squid-workspace.yaml pen.json") { return true; }
    }
    var end = path.len;
    while end > 1 && path[end-1] == '/' { end--; }
    let dir = absolute(path[..end]);
    return workspace_only || dir[..] == absolute(".")[..];
}

fn discover(paths: Text[>..]&, names: u8[>..]&, workspace_only: bool = false) -> bool {
    var count = 0;
    var index = 0;
    let given = paths.len;
    while index < paths.len {
        let path = paths[index];
        index++;
        if is_dir(path) {
            var entries: u8[>..] = [];
            if path.len > 4096 || !list_dir(path,entries) { return false; }
            let outputs = output_root(path,entries,workspace_only && index <= given);
            for name in split(entries,'\n') {
                if name.len == 0 || starts_with(name,".") || name == "node_modules" { continue; }
                if outputs && one_of(name,"build target") { continue; }
                let pos = names.len;
                format(names,path,"/",name);
                let child = names[pos..];
                if workspace_only && path_kind(str(child,"\0")) < 1 { continue; }
                if is_dir(child) || ends_with(name,".sq") { paths.push(child); }
            }
            continue;
        }
        paths[count] = path;
        count++;
    }
    paths.resize(count);
    sort(paths) { a,b => compare(a,b) < 0 }
    return true;
}

fn package_name(name: Text) -> bool {
    if name.len == 0 { return false; }
    for c,i in name {
        if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') { continue; }
        if i == 0 || !((c >= '0' && c <= '9') || c == '_' || c == '-') { return false; }
    }
    return true;
}
