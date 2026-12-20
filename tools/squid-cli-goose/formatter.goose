import std;
import source;
import parse.token;
namespace tok = squid_parse_token;

fn prefix(w: const Word[:], i: i64) -> bool {
    if i == 0 { return true; }
    let prev = w[i-1];
    return prev.tag == tok::symbol || one_of(prev.text, "( [ { = => : := -> <- <~ , ; .. return yield if then else of in and or not case");
}

fn spaced(w: const Word[:], i: i64, tick: bool) -> bool {
    let a = w[i-1].text;
    let b = w[i].text;
    let before = at(w, i-2);
    let joined = w[i-1].end == w[i].start;
    if tick || one_of(b, ") ] , ;") || one_of(a, "( [ ...") { return false; }
    if b == ":" { return !joined && i+1 < w.len && w[i].end == w[i+1].start; }
    if a == ":" { return !(joined && prefix(w, i-1)); }
    if a == "{" && b == "}" { return false; }
    if a == "." || b == "." { return !joined; }
    if a == ".." || b == ".." || (before == ".." && one_of(a, "= <")) { return false; }
    if a == "?" && before == "[" && at(w,i+1) == ";" { return false; }
    if joined {
        if one_of(a, "# @ $") { return false; }
        if b == "[" && one_of(a, "% ~ &") { return false; }
        if one_of(a, "- ~ & * ^") && prefix(w,i-1) { return false; }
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

fn format_source(s: Text) -> u8[>..] {
    var words: Word[>..] = [];
    var layout: u32[>..] = [];
    if !scan(s,words,layout) { return str(s); }
    var out: u8[>..] = [];
    var columns: i64[>..<] = [];
    columns.push(0);
    var start = 0;
    while start < words.len {
        let end = row_end(words,start);
        let row = words[start..end];
        let first = row[0];
        while columns.len > 1 && first.indent < columns[columns.len-1] { columns.resize(columns.len-1); }
        if first.indent > columns[columns.len-1] { columns.push(first.indent); }
        if start > 0 && first.line > words[start-1].line+1 { out.push('\n'); }
        for j in (columns.len-1)*2 { out.push(' '); }
        var tick = false;
        for t,i in row {
            if i > 0 {
                if t.tag == tok::comment { out.append("  "); }
                else if spaced(row,i,tick) { out.push(' '); }
            }
            if t.text == "`" { tick = !tick; }
            out.append(t.text);
        }
        out.push('\n');
        start = end;
    }
    // A space can change a selector, operator, borrow or indentation token.
    // Reject the entire edit if it changes the input token stream.
    var check: Word[>..] = [];
    var tags: u32[>..] = [];
    if !scan(out,check,tags) || tags[..] != layout[..] || check.len != words.len { return str(s); }
    for t,i in check {
        if t.text != words[i].text { return str(s); }
    }
    return out;
}
