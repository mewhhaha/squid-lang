import reflow;
import std;
import parse.lexer;
import parse.token;
import parse.parser;
import parse.ast;
import parse.symbols;
import support.error;
namespace tok = squid_parse_token;
namespace lex = squid_parse_lexer;
namespace tree = squid_parse_ast;
namespace names = squid_parse_symbols;

fn syntax(s: Text, ast: tree::Tree&, pool: names::Pool&) -> bool {
    var tokens: tok::Token[>..<] = [];
    var comments: tok::Token[>..<] = [];
    var errors: lex::Diagnostic[>..<] = [];
    var result = lex::init(tokens,comments,errors);
    if lex::lex(s,result) != squid_error::Error.none || errors.len != 0 { return false; }
    if squid_parse_parser::parse(s,tokens[..],pool,ast) != squid_error::Error.none ||
       ast.diagnostics.len != 0 { return false; }
    // Only clear diagnostic byte offsets stored in the extra table.
    // The parser puts two spans in each import/export and the start
    // of the entry name in each #kernel or #process declaration.
    for node in ast.nodes.items {
        if node.tag == tree::tag_import_decl || node.tag == tree::tag_export_decl {
            if node.c+6 > ast.extra.len { return false; }
            for i in 2..6 { ast.extra.items[node.c+i] = 0; }
        } else if node.tag == tree::tag_entry_kernel_decl {
            if node.c+8 > ast.extra.len { return false; }
            ast.extra.items[node.c+5] = 0;
        } else if node.tag == tree::tag_entry_process_decl {
            if node.c+5 > ast.extra.len { return false; }
            ast.extra.items[node.c+4] = 0;
        }
    }
    return true;
}

// Whitespace can change application, witness and index syntax even when
// the lexical stream agrees. Compare the parser's flat tables, excluding spans.
fn agrees(a: Text, b: Text) -> bool {
    var left,e1 = tree::initPooled();
    var right,e2 = tree::initPooled();
    var before,e3 = names::initPooled();
    var after,e4 = names::initPooled();
    let ok = e1 == squid_error::Error.none && e2 == squid_error::Error.none &&
             e3 == squid_error::Error.none && e4 == squid_error::Error.none &&
             syntax(a,left,before) && syntax(b,right,after) &&
             left.nodes.items == right.nodes.items && left.extra.items == right.extra.items &&
             left.roots.items == right.roots.items && before.entries.len == after.entries.len &&
             names::samePrefix(before,after,before.entries.len);
    left.deinit();
    right.deinit();
    before.deinit();
    after.deinit();
    return ok;
}

fn prefix(w: const Word[:], i: i64) -> bool {
    if i == 0 { return true; }
    let prev = w[i-1];
    return prev.tag == tok::symbol || one_of(prev.text, "( [ { = => : := -> <- <~ , ; .. * | ^ return yield if then else of in and or not case");
}

fn use_witness(row: const Word[:], colon: i64) -> bool {
    if at(row,colon-2) != "use" { return false; }
    for t in row[colon+1..] { if one_of(t.text,"<- <~") { return false; } }
    return true;
}

fn spaced(w: const Word[:], i: i64, tick: bool) -> bool {
    let a = w[i-1].text;
    let b = w[i].text;
    let before = at(w, i-2);
    let joined = w[i-1].end == w[i].start;
    if tick || one_of(b, ") ] , ;") || one_of(a, "( [ ...") { return false; }
    if b == ":" { return i+1 < w.len && w[i].end == w[i+1].start && (!joined || use_witness(w,i)); }
    if a == ":" { return !(joined && (prefix(w,i-1) || use_witness(w,i-1))); }
    if a == "{" && b == "}" { return false; }
    if a == "." || b == "." { return !joined; }
    // A separated assignment ends an open range type (1.. = value).
    // Only a tight equals sign introduces an inclusive upper bound.
    if a == ".." && one_of(b,"= <") { return !joined; }
    if a == ".." && one_of(b,"=> -> where") { return true; }
    if a == ".." || b == ".." { return false; }
    // A tight negative bound would merge into a single =- or <- operator.
    if before == ".." && one_of(a,"= <") { return w[i-2].end < w[i-1].start || b == "-"; }
    if a == "?" && before == "[" && at(w,i+1) == ";" { return false; }
    if joined {
        if one_of(a,"<-$ <~$ <$>$") && w[i].tag == tok::type_identifier { return false; }
        if one_of(a, "# @ $") { return false; }
        if b == "[" && one_of(a, "% ~ &") { return false; }
        if a == "*" && prefix(w,i-1) && one_of(b,"# % ~ & ( [") { return false; }
        if one_of(a, "- ~ & ^") && prefix(w,i-1) { return false; }
        if one_of(a, "& ^") && i >= 2 && w[i-2].end < w[i-1].start { return false; }
        if a == "!" && b == "{" { return false; }
        if b == "[" && one_of(a,"for while return break continue produce yield") {
            return a == "for" && (at(w,i+2) != "]" || at(w,i+3) == "in");
        }
        if b == "[" || b == "(" {
            return w[i-1].tag == tok::symbol || one_of(a,"= := => -> <- <~ , { func const let as if else return case use and or not");
        }
    }
    return true;
}

struct Block { kind: Text, multiline: bool }

fn attribute(row: const Word[:]) -> bool {
    return at(row,0) == "@" && at(row,1) == "[";
}

fn top_item(w: const Word[:], var start: i64) -> Block {
    var tagged = false;
    while start < w.len {
        let end = row_end(w,start);
        let row = w[start..end];
        if starts_with(row[0].text,"//!") { return Block {"module",false}; }
        if attribute(row) { tagged = true; }
        if row[0].tag != tok::comment && (!attribute(row) || row[row.len-1].text != "]" && row[row.len-1].tag != tok::comment) {
            var head = 0;
            while one_of(at(row,head),"pub comptime") { head++; }
            let kind = at(row,head);
            let more = end < w.len && (w[end].indent > 0 || one_of(w[end].text,") ] } else"));
            return Block {kind,tagged || more};
        }
        if end == w.len || w[end].line > row[0].line+1 { break; }
        start = end;
    }
    return Block {"comment",tagged};
}

fn blank_before(w: const Word[:], start: i64, previous: i64, depth: i64, last: Block&) -> bool {
    let first = w[start];
    let prev = w[previous..start];
    let linked = start > 0 && (prev[0].tag == tok::comment || attribute(prev)) && prev[0].indent == 0;
    var blank = start > 0 && first.line > w[start-1].line+1;
    if start > 0 && (one_of(w[start-1].text,": of => { [ (") || attribute(prev)) { blank = false; }
    if one_of(first.text,") ] } else") { return false; }
    if depth > 0 || first.indent > 0 { return blank; }
    if linked && !blank {
        if starts_with(prev[0].text,"//!") {
            if starts_with(first.text,"//!") { return false; }
        } else if prev[0].tag == tok::comment || prev[prev.len-1].text == "]" || prev[prev.len-1].tag == tok::comment { return false; }
    }
    let old = last;
    last = top_item(w,start);
    if start == 0 { return false; }
    if one_of(old.kind,"import export") || one_of(last.kind,"import export") { return old.kind != last.kind; }
    return old.kind == "module" || old.multiline || last.multiline || blank;
}

fn render(words: const Word[:]) -> u8[>..] {
    var out: u8[>..] = [];
    var start = 0;
    var previous = 0;
    var depth = 0;
    var last = Block {"",false};
    while start < words.len {
        let end = row_end(words,start);
        let row = words[start..end];
        let first = row[0];
        if blank_before(words,start,previous,depth,last) { out.push('\n'); }
        for j in first.indent { out.push(' '); }
        var tick = false;
        for t,i in row {
            if i > 0 {
                if t.tag == tok::comment { out.append("  "); }
                else if spaced(row,i,tick) { out.push(' '); }
            }
            if t.text == "`" { tick = !tick; }
            if one_of(t.text,"( [ {") { depth++; }
            if one_of(t.text,") ] }") { depth = max(0,depth-1); }
            out.append(t.text);
        }
        out.push('\n');
        previous = start;
        start = end;
    }
    return out;
}

fn verified(out: Text, words: const Word[:], layout: const u32[:]) -> bool {
    var check: Word[>..] = [];
    var tags: u32[>..] = [];
    if !scan(out,check,tags) || check.len != words.len { return false; }
    if tags[..] != layout { return false; }
    for t,i in check {
        if t.tag != words[i].tag || t.text != words[i].text { return false; }
    }
    return true;
}

fn shape(s: Text) -> u8[>..] {
    var words: Word[>..] = [];
    var layout: u32[>..] = [];
    if !scan(s,words,layout) { return str(s); }
    normalize_indent(words);
    var out: Word[>..] = [];
    for pass in 12 {
        var rows = Rows {out,0,0};
        var start = 0;
        var changed = false;
        var shifted: i64[>..] = [];
        while start < words.len {
            let end = row_end(words,start);
            let row = words[start..end];
            if start > 0 && words[start].line > words[start-1].line+1 { rows.line++; }
            let indent = row[0].indent;
            while shifted.len > 0 && indent <= shifted[shifted.len-1] {
                shifted.resize(shifted.len-1);
            }
            rows.base = indent + 2*shifted.len;
            let long = rows.base+row_width(row) > max_width;
            let plain = row[row.len-1].tag != tok::comment;
            if plain && wrap_chain(rows,row,long) {
                // A suite must begin deeper than the line with its marker.
                if one_of(row[row.len-1].text,": => of return") { shifted.push(indent); }
                changed = true;
            } else if plain && long && (wrap_arguments(rows,row) || wrap_list(rows,row)) {
                changed = true;
            } else { piece(rows,row,0); }
            start = end;
        }
        if !changed { break; }
        words.resize(0);
        words.append(out);
        out.resize(0);
        normalize_indent(words);
    }
    let result = render(words);
    if !verified(result,words,layout) { return str(s); }
    return result;
}

fn format_source(s: Text) -> u8[>..] {
    let candidate = shape(s);
    if candidate[..] == s { return str(s); }
    if !agrees(s,candidate) || shape(candidate)[..] != candidate[..] { return str(s); }
    return candidate;
}

fn valid_syntax(s: Text) -> bool {
    var ast,e1 = tree::initPooled();
    var pool,e2 = names::initPooled();
    let ok = e1 == squid_error::Error.none && e2 == squid_error::Error.none && syntax(s,ast,pool);
    ast.deinit();
    pool.deinit();
    return ok;
}
