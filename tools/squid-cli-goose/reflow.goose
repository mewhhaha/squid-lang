// Reflow whole rows of compiler tokens. Keep source offsets for spacing
// decisions even when a token moves to another physical line.
import std;
import parentheses;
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

fn piece(rows: Rows&, row: const Word[:], indent: i64, prefix: Text = "", suffix: Text = "") {
    if row.len == 0 { return; }
    let col = rows.base+indent;
    if prefix.len > 0 { rows.out.push(Word {prefix,tok::pipe,0,0,rows.line,col,col}); }
    for t in row {
        var item = t;
        item.line = rows.line;
        item.indent = col;
        rows.out.push(item);
    }
    if suffix.len > 0 { rows.out.push(Word {suffix,tok::comma,0,0,rows.line,col,col}); }
    rows.line++;
}

fn sections(rows: Rows&, row: const Word[:], cuts: const i64[:], offset: i64 = 0) {
    var start = 0;
    for cut in cuts {
        piece(rows,row[start..cut],if start == 0 { offset } else { 2 });
        start = cut;
    }
    piece(rows,row[start..],2);
}

// The body of a stacked signature belongs below the last arrow. Keep
// expression introducers on that arrow so they retain their return scope.
fn stack_function(rows: Rows&, row: const Word[:], arrow: i64, clause: i64, params: const i64[:]) -> i64 {
    let tail = row[arrow+1..];
    let keep = (one_of(at(tail,0),"do produce") && row[row.len-1].text == ":") ||
               (tail.len == 1 && tail[0].text == "return");
    let header = row[..arrow+1];
    if !keep && tail.len > 0 && rows.base+row_width(header) <= max_width {
        piece(rows,header,0);
        piece(rows,tail,2);
        return 2;
    }
    let end = if keep { row.len } else { arrow+1 };
    var shift = 0;
    if clause >= 0 {
        if params.len > 0 && rows.base+row_width(row[..clause]) > max_width {
            sections(rows,row[..clause],params);
        } else { piece(rows,row[..clause],0); }
        piece(rows,row[clause..end],2);
        shift = 2;
    } else if params.len > 0 {
        sections(rows,row[..end],params);
        shift = 2;
    } else if keep || tail.len == 0 { return 0; }
    else { piece(rows,header,0); }
    if !keep && tail.len > 0 {
        shift += 2;
        piece(rows,tail,shift);
    }
    return shift;
}

// Pick the largest outer record or literal, excluding indexing, fixed
// lengths and comprehensions. Only complete elements receive commas.
fn stack_literal(rows: Rows&, row: const Word[:]) -> bool {
    var depth = 0;
    var open = -1;
    var left = -1;
    var right = -1;
    var comma_seen = false;
    for t,i in row {
        if opening(t.text) {
            if depth == 0 {
                open = -1;
                comma_seen = false;
                if t.text == "{" || (t.text == "[" && (i == 0 || row[i-1].end < t.start || one_of(at(row,i-1),"# % ~ &"))) { open = i; }
            }
            depth++;
        } else if closing(t.text) {
            depth--;
            if depth == 0 && open >= 0 && comma_seen && i-open > right-left {
                left = open;
                right = i;
            }
        } else if depth == 1 {
            if t.text == "," && !closing(at(row,i+1)) { comma_seen = true; }
            if one_of(t.text,"| ;") { open = -1; }
        }
    }
    if left < 0 { return false; }
    piece(rows,row[..left+1],0);
    var first = left+1;
    for j in first..right {
        if opening(row[j].text) { depth++; }
        if closing(row[j].text) { depth--; }
        if row[j].text == "," && depth == 0 {
            piece(rows,row[first..j+1],2);
            first = j+1;
        }
    }
    piece(rows,row[first..right],2,"",",");
    piece(rows,row[right..],0);
    return true;
}

fn split_row(rows: Rows&, row: const Word[:], next: Text) -> bool,i64 {
    let last = row[row.len-1];
    if last.tag == tok::comment { return false,0; }
    var head = 0;
    if at(row,0) == "#" && one_of(at(row,1),"kernel process") { head = 2; }
    while one_of(at(row,head),"pub comptime") { head++; }
    var opens: i64[>..] = [];
    var pipes: i64[>..] = [];
    var branches: i64[>..] = [];
    var bars: i64[>..] = [];
    var params: i64[>..] = [];
    var has_if = false;
    var balance = 0;
    var arrow = -1;
    var clause = -1;
    var data = false;
    var eq = -1;
    for t,i in row {
        if opening(t.text) { opens.push(i); continue; }
        if closing(t.text) {
            if opens.len == 0 {
                if i == 0 || t.text == ")" { return false,0; }
                piece(rows,row[..i],0);
                piece(rows,row[i..],-min(2,rows.base));
                return true,0;
            }
            opens.resize(opens.len-1);
            if opens.len == 0 && attribute(row[head..]) && i+1 < row.len {
                piece(rows,row[head..i+1],0);
                for part in row[..head] {
                    var item = part;
                    item.line = rows.line;
                    rows.out.push(item);
                }
                piece(rows,row[i+1..],0);
                return true,0;
            }
            continue;
        }
        if opens.len > 0 { continue; }
        if t.text == "=>" && arrow < 0 { arrow = i; }
        if t.text == "where" && arrow < 0 && clause < 0 { clause = i; }
        if t.text == "->" && arrow < 0 && clause < 0 { params.push(i); }
        if t.text == "|>" { pipes.push(i); }
        if t.text == "if" { has_if = true; }
        if t.text == "then" { branches.push(i); balance++; }
        if t.text == "else" { branches.push(i); balance--; }
        if t.text == "data" && at(row,i-1) == "is" { data = true; }
        if data && t.text == "=" && eq < 0 { eq = i; }
        if eq >= 0 && t.text == "|" { bars.push(i); }
    }
    if opens.len > 0 {
        let open = opens[opens.len-1];
        if row[open].text == "(" || open+1 == row.len { return false,0; }
        piece(rows,row[..open+1],0);
        piece(rows,row[open+1..],2);
        return true,if one_of(last.text,": => of") { 2 } else { 0 };
    }
    let long = rows.base+row_width(row) > max_width;
    let kind = at(row,head);
    if kind == "type" && eq >= 0 && eq+1 < row.len && (next == "|" || (long && bars.len > 0)) {
        piece(rows,row[..eq+1],0);
        var first = eq+1;
        for bar in bars {
            piece(rows,row[first..bar],2,"|");
            first = bar+1;
        }
        piece(rows,row[first..],2,"|");
        return true,0;
    }
    if long && one_of(kind,"func io") && arrow > 0 {
        let shift = stack_function(rows,row,arrow,clause,params);
        if shift > 0 { return true,shift; }
    }
    if one_of(last.text,": => of") { return false,0; }
    if pipes.len > 0 && pipes[0] > 0 && (long || pipes.len >= 2) {
        sections(rows,row,pipes);
        return true,0;
    }
    if !long { return false,0; }
    if has_if && balance == 0 && branches.len >= 2 && branches[0] > 0 {
        sections(rows,row,branches);
        return true,0;
    }
    return stack_literal(rows,row),0;
}

fn reflow(w: Word[>..]&) {
    var out: Word[>..] = [];
    for pass in 32 {
        var rows = Rows {out,0,0};
        var changed = false;
        var start = 0;
        var owner = -1;
        var extra = 0;
        var pending_return = false;
        var shifted_return = false;
        while start < w.len {
            let end = row_end(w,start);
            let row = w[start..end];
            let indent = row[0].indent;
            if start > 0 && row[0].line > w[start-1].line+1 { rows.line++; }
            // Same-column lambdas after a split "=> return" still belong
            // to that return, including successive returned functions.
            if indent == owner && pending_return {
                if !shifted_return { extra += 2; shifted_return = true; }
                pending_return = row[row.len-1].text == "return";
            } else {
                if indent <= owner { extra = 0; }
                pending_return = false;
            }
            rows.base = indent+extra;
            let split,shift = split_row(rows,row,at(w,end));
            if !split { piece(rows,row,0); }
            else {
                changed = true;
                if shift > 0 {
                    extra += shift;
                    owner = indent;
                    pending_return = row[row.len-1].text == "return";
                    shifted_return = false;
                }
            }
            start = end;
        }
        if !changed { break; }
        w.resize(0);
        w.append(out);
        normalize_indent(w);
        normalize_groups(w);
        out.resize(0);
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
