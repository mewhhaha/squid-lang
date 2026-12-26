import structured;
import parentheses;
import reflow;
import std;
import source;
import parse.token;
namespace tok = squid_parse_token;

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
    if a == ".." || b == ".." { return false; }
    // A tight negative bound would merge into a single =- or <- operator.
    if before == ".." && one_of(a,"= <") { return b == "-"; }
    if a == "?" && before == "[" && at(w,i+1) == ";" { return false; }
    if joined {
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
    if layout.len != 0 && tags[..] != layout { return false; }
    for t,i in check {
        if t.tag != words[i].tag || t.text != words[i].text { return false; }
    }
    return true;
}

// The lexer reads runs of operator characters as one symbol. Split a
// constructor attached to a binding arrow or map operator before spacing.
fn separate_constructors(words: Word[>..]&) {
    var i = 0;
    while i+1 < words.len {
        let t = words[i];
        i++;
        if !one_of(t.text,"<-$ <~$ <$>$") || t.end != words[i].start || words[i].tag != tok::type_identifier { continue; }
        var op = t;
        op.end--;
        op.text = t.text[..t.text.len-1];
        if op.text == "<-" { op.tag = tok::left_arrow; }
        if op.text == "<~" { op.tag = tok::left_tilde; }
        words[i-1] = op;
        words.push(t);
        var j = words.len-1;
        while j > i { words[j] = words[j-1]; j--; }
        words[i] = Word {"$",tok::hash,op.end,t.end,t.line,t.col+op.text.len,t.indent};
    }
}

fn format_source(s: Text, structured: bool) -> u8[>..] {
    if structured { return structured_source(s); }
    var words: Word[>..] = [];
    var layout: u32[>..] = [];
    if !scan(s,words,layout) { return str(s); }
    normalize_indent(words);
    let spaced = render(words);
    if !verified(spaced,words,layout) { return str(s); }
    separate_constructors(words);
    normalize_groups(words);
    reflow(words);
    let out = render(words);
    if !verified(out,words,layout[..0]) { return str(s); }
    return out;
}
