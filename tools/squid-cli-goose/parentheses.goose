// Parentheses carry syntax in argument lists, tuple patterns, operator
// sections and types. Only normalize complete, balanced expression rows.
import std;
import source;
import reflow;
import formatter;
import parse.token;
namespace tok = squid_parse_token;

let bit_ops = "| ^ & << >>";
let expression_edges = ": => -> <- <~ = := where func io let const var case of if elif then else for while use return do produce handler .. ... , ; in";

fn precedence(row: const Word[:], i: i64) -> i64 {
    let op = at(row,i);
    if op == "or" { return 20; }
    if op == "and" { return 25; }
    if i < 0 || i >= row.len { return 0; }
    if one_of(op,"|> <|") { return 5; }
    if one_of(op,"== != < <= > >= <$>") { return 30; }
    if op == "|" { return 40; }
    if one_of(op,"<< >> <<< >>>") { return 55; }
    if op == "**" { return 75; }
    if prefix(row,i) { return 0; }
    if op == "^" { return 45; }
    if op == "&" {
        if row[i-1].end < row[i].start && i+1 < row.len && row[i].end == row[i+1].start { return 0; }
        return 50;
    }
    if one_of(op,"+ -") { return 60; }
    if one_of(op,"* / %") { return 70; }
    return 0;
}

fn expression_start(row: const Word[:]) -> i64 {
    var head = 0;
    while one_of(at(row,head),"pub comptime") { head++; }
    let kind = at(row,head);
    if one_of(kind,"| -> # import export type struct enum trait effect implement handler test extern module package open alias where derive") { return row.len; }
    var depth = 0;
    var start = head;
    if one_of(kind,"func io let const var use for") { start = row.len; }
    var lambda = false;
    for t,i in row {
        if opening(t.text) { depth++; }
        if closing(t.text) { depth--; }
        if depth < 0 { return row.len; }
        if depth > 0 { continue; }
        if t.text == "func" { lambda = true; }
        if one_of(kind,"func io") {
            if t.text == "=>" && start == row.len { start = i+1; }
        } else if kind == "for" {
            if t.text == "in" && start == row.len { start = i+1; }
        } else if one_of(t.text,"= := <- <~") && (start == row.len || start == head) {
            start = i+1;
        } else if t.text == "=>" && !lambda && start == head { start = i+1; }
    }
    if depth != 0 { return row.len; }
    return start;
}

fn simple_atom(inner: const Word[:]) -> bool {
    if inner.len == 1 {
        let t = inner[0];
        if t.tag == tok::integer || t.tag == tok::float || t.tag == tok::string || t.tag == tok::char_literal || one_of(t.text,"true false") { return true; }
    }
    if inner.len % 2 == 0 { return false; }
    for t,i in inner {
        if i > 0 && inner[i-1].end != t.start { return false; }
        if i % 2 == 0 {
            if t.tag != tok::identifier && t.tag != tok::type_identifier { return false; }
        } else if t.text != "." { return false; }
    }
    return true;
}

fn removable(row: const Word[:], left: i64, right: i64, braces: bool, continues: bool) -> bool {
    if left+1 >= right { return false; }
    let prev = at(row,left-1);
    let next = at(row,right+1);
    if one_of(prev,". .. as") || one_of(next,". .. [ as `") { return false; }
    if left > 0 && row[left-1].end == row[left].start &&
       (prev == "*" || row[left-1].tag == tok::identifier || row[left-1].tag == tok::type_identifier) { return false; }
    let inner = row[left+1..right];
    let first = inner[0];
    let last = inner[inner.len-1];
    if one_of(first.text,"* |") || one_of(last.text,"* | ^") || (first.tag == tok::symbol && !one_of(first.text,"- ~ % & ^")) || last.tag == tok::symbol ||
       one_of(first.text,"and or") || one_of(last.text,"and or") { return false; }
    if one_of(first.text,"$ & ^") && (inner.len < 2 || first.end < inner[1].start) { return false; }
    var level = 0;
    var lowest = 100;
    var bits = false;
    var nested = first.text == "(";
    for t,i in inner {
        if t.text == "`" { return false; }
        if opening(t.text) { level++; continue; }
        if closing(t.text) {
            level--;
            if level == 0 && nested {
                if i == inner.len-1 { return true; }
                nested = false;
            }
            continue;
        }
        if level != 0 { continue; }
        if one_of(t.text,expression_edges) { return false; }
        let prec = precedence(inner,i);
        if prec > 0 {
            lowest = min(lowest,prec);
            if one_of(t.text,bit_ops) { bits = true; }
        } else if t.tag == tok::symbol && i != 0 { return false; }
    }
    let begin = one_of(prev,"= := <- <~ => return if elif while case then else [ , ; in") || (braces && prev == ":");
    let end = one_of(next,": then else of ] , ; }") || (next.len == 0 && !continues);
    if first.text == "-" { return one_of(prev,"= := <- <~ => return [ , ;") && end && lowest == 100; }
    if begin && end { return true; }
    if simple_atom(inner) {
        return !(prev == "-" && prefix(row,left-1)) && !(next.len == 0 && continues);
    }
    // A strict precedence increase preserves grouping on either side.
    // Keep ties, applications, bitwise boundaries and mixed boolean groups.
    if bits || lowest == 100 || one_of(prev,bit_ops) || one_of(next,bit_ops) { return false; }
    if lowest == 25 && (prev == "or" || next == "or") { return false; }
    let before = precedence(row,left-1);
    let after = precedence(row,right+1);
    if before == 0 && !begin && prev != "(" { return false; }
    if after == 0 && !end && next != ")" { return false; }
    return max(before,after) > 0 && lowest > max(before,after);
}

fn remove_group(row: Word[>..]&, start: i64, continues: bool, stack: i64[>..]&) -> bool {
    stack.resize(0);
    var signature_depth = -1;
    for t,i in row {
        if t.text == "func" || t.text == "io" { signature_depth = stack.len; }
        if t.text == "=>" && signature_depth == stack.len { signature_depth = -1; }
        if opening(t.text) { stack.push(i); }
        if !closing(t.text) { continue; }
        if stack.len == 0 { return false; }
        let left = stack[stack.len-1];
        stack.resize(stack.len-1);
        if t.text != ")" || at(row,left) != "(" || left < start || signature_depth >= 0 { continue; }
        let braces = stack.len > 0 && row[stack[stack.len-1]].text == "{";
        if !removable(row,left,i,braces,continues) { continue; }
        for j in left..i-1 { row[j] = row[j+1]; }
        for j in i+1..row.len { row[j-2] = row[j]; }
        row.resize(row.len-2);
        return true;
    }
    return false;
}

// Find the operand on one side of a lower-precedence operator, skipping
// entire nested groups. Do not mix the separator of a comprehension into
// a bitwise expression.
fn operand(row: const Word[:], first: i64, op: i64, direction: i64, target: Text) -> i64,bool {
    let outer = precedence(row,op);
    var level = 0;
    var found = false;
    var i = op+direction;
    while i >= first && i < row.len {
        let t = row[i];
        if opening(t.text) || closing(t.text) {
            if opening(t.text) == (direction == 1) { level++; } else { level--; }
            if level < 0 { break; }
        } else if level == 0 {
            if one_of(t.text,expression_edges) { break; }
            let p = precedence(row,i);
            if p > 0 && p <= outer { break; }
            if p > outer && one_of(t.text,target) { found = true; }
        }
        i += direction;
    }
    return i,found;
}

fn clarify(row: Word[>..]&, start: i64) -> bool {
    var signature_depth = -1;
    var depth = 0;
    for t,i in row {
        if opening(t.text) { depth++; }
        if closing(t.text) { depth--; }
        if i < start { continue; }
        if t.text == "func" || t.text == "io" { signature_depth = depth; }
        if t.text == "=>" && signature_depth == depth { signature_depth = -1; }
        if signature_depth >= 0 { continue; }
        var target: Text = "";
        if t.text == "or" { target = "and"; }
        else if one_of(t.text,"<< >>") { target = "+ -"; }
        else if t.text == "^" && precedence(row,i) > 0 { target = "&"; }
        else if t.text == "|" {
            if depth > 0 {
                var qualifier = false;
                for part in row[i+1..] { if part.text == "<-" { qualifier = true; break; } }
                if qualifier { continue; }
            }
            target = "^ &";
        } else { continue; }
        for direction in [-1,1] {
            let stop,wrap = operand(row,start,i,direction,target);
            if !wrap { continue; }
            let begin = min(i,stop)+1;
            let end = max(i,stop);
            let n = row.len;
            row.resize(n+2,t);
            for j in n-end { row[n+1-j] = row[n-1-j]; }
            for j in end-begin { row[end-j] = row[end-1-j]; }
            row[begin] = Word {"(",tok::l_paren,0,0,t.line,t.col,t.indent};
            row[end+1] = Word {")",tok::r_paren,0,0,t.line,t.col,t.indent};
            return true;
        }
    }
    return false;
}

fn normalize_groups(w: Word[>..]&) {
    var out: Word[>..] = [];
    var row: Word[>..] = [];
    var stack: i64[>..] = [];
    var start = 0;
    var non_expression = -1;
    while start < w.len {
        let end = row_end(w,start);
        let first = w[start];
        if first.indent <= non_expression { non_expression = -1; }
        var head = start;
        if first.text == "pub" { head++; }
        if one_of(at(w,head),"type struct enum trait effect import export") { non_expression = first.indent; }
        var last = end;
        if w[last-1].tag == tok::comment { last--; }
        let begin = expression_start(w[start..last]);
        if non_expression < 0 && begin < last-start {
            row.resize(0);
            row.append(w[start..last]);
            let next = at(w,end);
            let continues = one_of(next,"+ - * / % ** << >> <<< >>> & ^ | == != < <= > >= and or |> <| <$> . .. [ ( ` as");
            for pass in 32 { if !remove_group(row,begin,continues,stack) { break; } }
            for pass in 32 { if !clarify(row,begin) { break; } }
            out.append(row);
            out.append(w[last..end]);
        } else { out.append(w[start..end]); }
        start = end;
    }
    w.resize(0);
    w.append(out);
}
