// Reflow whole rows of compiler tokens. Keep source offsets for spacing
// decisions even when a token moves to another physical line.
import std;
import source;
import formatter;
import parse.token;
namespace tok = squid_parse_token;

let max_width = 100;

fn opening(s: Text) -> bool { return one_of(s,"( [ {"); }
fn closing(s: Text) -> bool { return one_of(s,") ] }"); }

fn row_width(row: const Word[:]) -> i64 {
    var width = 0;
    var tick = false;
    for t,i in row {
        if i > 0 && spaced(row,i,tick) { width++; }
        if t.text == "`" { tick = !tick; }
        width += t.text.len;
    }
    return width;
}

struct Rows { out: Word[>..]&, line: i64, base: i64 }

fn piece(rows: Rows&, row: const Word[:], indent: i64) {
    if row.len == 0 { return; }
    let col = rows.base+indent;
    for t in row {
        var item = t;
        item.line = rows.line;
        item.indent = col;
        rows.out.push(item);
    }
    rows.line++;
}

fn sections(rows: Rows&, row: const Word[:], cuts: const i64[:]) {
    var start = 0;
    for cut in cuts {
        piece(rows,row[start..cut],if start == 0 { 0 } else { 2 });
        start = cut;
    }
    piece(rows,row[start..],2);
}

// Pick a single kind of continuation at the outermost level. Never
// introduce a newline after a suite marker or before a receiver dot.
fn wrap_chain(rows: Rows&, row: const Word[:], long: bool) -> bool {
    var pipes: i64[>..] = [];
    var lambdas: i64[>..] = [];
    var variants: i64[>..] = [];
    var arrows: i64[>..] = [];
    var branches: i64[>..] = [];
    var logic: i64[>..] = [];
    var depth = 0;
    var signature = false;
    var conditions = 0;
    for t,i in row {
        if opening(t.text) { depth++; continue; }
        if closing(t.text) { depth--; continue; }
        if depth != 0 { continue; }
        if t.text == "`" { return false; }
        if one_of(t.text,"io func") { signature = true; }
        if t.text == "=>" { signature = false; }
        if i == 0 { continue; }
        if t.text == "=>" && at(row,i+1) == "func" { lambdas.push(i); }
        if signature && one_of(t.text,"-> where") { arrows.push(i); }
        if t.text == "|" && (at(row,0) == "type" || at(row,1) == "type") { variants.push(i); }
        if t.text == "|>" { pipes.push(i); }
        if t.text == "if" { conditions++; }
        if one_of(t.text,"then else") { branches.push(i); }
        if one_of(t.text,"and or") { logic.push(i); }
    }
    if pipes.len >= 2 || (long && pipes.len > 0) { sections(rows,row,pipes); return true; }
    if !long { return false; }
    if lambdas.len > 0 { sections(rows,row,lambdas); return true; }
    if variants.len > 0 { sections(rows,row,variants); return true; }
    if arrows.len > 0 { sections(rows,row,arrows); return true; }
    if conditions > 0 && branches.len == conditions*2 { sections(rows,row,branches); return true; }
    if logic.len > 0 { sections(rows,row,logic); return true; }
    return false;
}

struct Group { open: i64, list: bool = false, excluded: bool = false }

// Expand one complete list at a time, including records nested in
// applications. Commas belong to their elements. No synthetic tokens.
fn wrap_list(rows: Rows&, row: const Word[:]) -> bool {
    var stack: Group[>..] = [];
    var left = -1;
    var right = -1;
    for t,i in row {
        if opening(t.text) { stack.push(Group {open:i,..}); }
        else if closing(t.text) {
            if stack.len == 0 { continue; }
            let group = stack[stack.len-1];
            if group.list && !group.excluded && i-group.open > right-left {
                left = group.open;
                right = i;
            }
            stack.resize(stack.len-1);
        } else if stack.len > 0 {
            if t.text == "," && !closing(at(row,i+1)) { stack[stack.len-1].list = true; }
            if one_of(t.text,"; |") { stack[stack.len-1].excluded = true; }
        }
    }
    if left < 0 { return false; }
    piece(rows,row[..left+1],0);
    var first = left+1;
    var depth = 0;
    for i in first..right {
        if opening(row[i].text) { depth++; }
        if closing(row[i].text) { depth--; }
        if depth == 0 && row[i].text == "," {
            piece(rows,row[first..i+1],2);
            first = i+1;
        }
    }
    piece(rows,row[first..right],2);
    piece(rows,row[right..],0);
    return true;
}

// If a delimited list already spans lines, put each element on a
// separate line, keeping trailing comments with the token on their left.
fn expand_multiline(words: Word[>..]&) {
    var stack: Group[>..] = [];
    // A comprehension has one body even when its qualifiers contain commas.
    var expand: bool[>..] = [];
    var qualifiers: bool[>..] = [];
    for t,i in words {
        expand.push(false);
        qualifiers.push(false);
        if opening(t.text) { stack.push(Group {open:i,..}); }
        else if closing(t.text) && stack.len > 0 {
            let group = stack[stack.len-1];
            if (group.list || qualifiers[group.open]) && !group.excluded && words[group.open].line < t.line {
                expand[group.open] = true;
            }
            stack.resize(stack.len-1);
        } else if stack.len > 0 {
            if t.text == "," { stack[stack.len-1].list = true; }
            if t.text == "|" { qualifiers[stack[stack.len-1].open] = true; }
            if t.text == ";" { stack[stack.len-1].excluded = true; }
        }
    }
    stack.resize(0);
    var added = 0;
    for i in words.len {
        let t = words[i];
        if i > 0 && stack.len > 0 {
            let open = stack[stack.len-1].open;
            if expand[open] && t.tag != tok::comment && t.line+added == words[i-1].line &&
               (i == open+1 || (words[i-1].text == "," && !qualifiers[open]) || closing(t.text)) { added++; }
        }
        words[i].line += added;
        if opening(t.text) { stack.push(Group {open:i,..}); }
        else if closing(t.text) && stack.len > 0 { stack.resize(stack.len-1); }
    }
}

// Delimited groups align their elements with each other. A suite nested
// inside a group introduces its own indentation until the matching dedent.
struct Indent {
    original: i64, column: i64, depth: i64, delimiter: bool,
}

fn normalize_indent(w: Word[>..]&) {
    var frames: Indent[>..] = [Indent {0,0,0,false}];
    var depth = 0;
    var start = 0;
    var suite = false;
    var previous = 0;
    var previous_col = 0;
    while start < w.len {
        let end = row_end(w,start);
        let row = w[start..end];
        let original = row[0].indent;
        var col = frames[frames.len-1].column;
        var leading = 0;
        while leading < row.len && closing(row[leading].text) { leading++; }
        let comment = row[0].tag == tok::comment;
        if comment {
            if suite && original > previous { col = previous_col+2; }
            else if depth > 0 {
                if closing(at(w,end)) && original <= frames[frames.len-1].original { col = max(0,col-2); }
            } else {
                var j = frames.len-1;
                while j > 0 && frames[j].original > original { j--; }
                col = frames[j].column;
            }
        } else if leading > 0 && depth > 0 {
            col = 0;
            while frames.len > 1 && frames[frames.len-1].depth > depth-leading {
                let frame = frames[frames.len-1];
                if frame.delimiter { col = frame.column-2; }
                frames.resize(frames.len-1);
            }
        } else if suite && original > previous {
            col = previous_col+2;
            frames.push(Indent {original,col,depth,false});
        } else if !frames[frames.len-1].delimiter {
            while frames.len > 1 {
                let top = frames[frames.len-1];
                if top.depth != depth || top.delimiter || original >= top.original { break; }
                frames.resize(frames.len-1);
            }
            let top = frames[frames.len-1];
            col = top.column;
            if original > top.original {
                col += 2;
                frames.push(Indent {original,col,depth,false});
            }
        }
        let initial_depth = depth;
        for i in start..end {
            w[i].indent = col;
            if opening(w[i].text) {
                depth++;
                if depth > initial_depth { frames.push(Indent {original,col+2,depth,true}); }
            } else if closing(w[i].text) && depth > 0 {
                depth--;
                while frames.len > 1 && frames[frames.len-1].depth > depth { frames.resize(frames.len-1); }
            }
        }
        if !comment {
            var last = end-1;
            if w[last].tag == tok::comment { last--; }
            suite = one_of(w[last].text,": of =>");
            previous = original;
            previous_col = col;
        }
        start = end;
    }
}
