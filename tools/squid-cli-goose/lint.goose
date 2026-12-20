import std;
import source;
import parse.token;
namespace tok = squid_parse_token;

struct Issue {
    start: i64,
    end: i64,
    code: Text,
    msg: i64,
    len: i64,
    hint: bool,
}

fn message(d: Issue, messages: Text) -> Text { return messages[d.msg..d.msg+d.len]; }

fn scalar(t: Word) -> bool {
    return t.tag == tok::integer || t.tag == tok::float || one_of(t.text,"true false");
}

fn redundant_copy(row: const Word[:]) -> bool {
    if row.len < 2 { return false; }
    var end = 2;
    if at(row,1) == "#" && at(row,2) == "[" {
        end = 3;
        while end < row.len && (scalar(row[end]) || row[end].text == ",") { end++; }
        if at(row,end) != "]" { return false; }
        end++;
    } else if at(row,1) == "(" && at(row,2) == "@copy" && at(row,4) == ")" && row[3].tag == tok::identifier {
        end = 5;
    } else if !scalar(row[1]) { return false; }
    return end == row.len || one_of(at(row,end),", ) ] }") || row[end].tag == tok::comment;
}

fn view_range(row: const Word[:]) -> i64,i64 {
    if row.len < 9 || row[1].tag != tok::identifier || row[0].end != row[1].start { return 0,0; }
    var open = 2;
    while at(row,open) == "." && open+1 < row.len && row[open+1].tag == tok::identifier { open += 2; }
    let repeat = open+3;
    let tail = repeat+open-1;
    if at(row,open) != "[" || at(row,open+1) != "0" || at(row,open+2) != ".." ||
       at(row,tail) != "." || at(row,tail+1) != "length" || at(row,tail+2) != "]" { return 0,0; }
    for i in open-1 {
        if row[1+i].text != row[repeat+i].text { return 0,0; }
    }
    return row[open].end,row[tail+2].start;
}

fn referenced(w: const Word[:], name: Text, indent: i64) -> bool {
    for t,i in w {
        if t.tag == tok::comment { continue; }
        if t.indent < indent { break; }
        if t.text == name && at(w,i-1) != "." && at(w,i+1) != ":" { return true; }
        if t.tag == tok::template_string && find(t.text,name) >= 0 { return true; }
    }
    return false;
}

fn lint(w: const Word[:], issues: Issue[>..]&, messages: u8[>..]&) {
    fn emit(start: i64, end: i64, code: Text, msg: Text, hint: bool = false) {
        issues.push(Issue {start,end,code,messages.len,msg.len,hint});
        messages.append(msg);
    }
    var start = 0;
    var stopped = -1;
    var header = false;
    while start < w.len {
        let end = row_end(w,start);
        let row = w[start..end];
        let first = row[0];
        start = end;
        if first.tag == tok::comment { continue; }
        if first.indent == 0 { header = false; }
        if first.indent == stopped && stopped > 0 && !one_of(first.text,"else |> .") {
            emit(first.start,row[row.len-1].end,"UNREACHABLE_CODE","Unreachable code after unconditional exit");
        }
        if first.indent <= stopped { stopped = -1; }
        if one_of(first.text,"return break continue") { stopped = first.indent; }
        if first.text == "import" && at(row,1) == "*" && at(row,2) == "as" && at(row,4) == "from" && row.len >= 6 {
            let name = row[3].text;
            let path = row[5].text;
            if !referenced(w[end..],name,0) {
                emit(first.start,row[5].end,"UNUSED_IMPORT",str("Unused import alias `",name,"` from ",path));
            }
        }
        for t,i in row {
            let a = t.text;
            let b = at(row,i+1);
            let c = at(row,i+2);
            let prev = at(row,i-1);
            if t.tag == tok::comment { break; }
            if a == "func" || (a == "io" && b != "const") { header = true; }
            if a == "=>" { header = false; }
            if a == "@todo" {
                emit(t.start,t.end,"UNFINISHED_TODO","Replace `@todo` with an implementation before this branch runs");
            } else if a == "if" && prev != "#" && one_of(b,"true false") && one_of(c,": then") {
                emit(row[i+1].start,row[i+1].end,"CONSTANT_CONDITION",str("Condition is always `",b,"` (dead branch)"));
            } else if a == "@copy" && redundant_copy(row[i..]) {
                emit(t.start,row[i+1].start,"REDUNDANT_COPY","Remove the redundant `@copy`",true);
            } else if a == "&" && (i == 0 || row[i-1].end < t.start || one_of(prev,"( [ , = =>")) {
                let left,right = view_range(row[i..]);
                if left < right { emit(left,right,"WHOLE_VIEW","Use `[..]` for the whole view",true); }
            } else if t.tag == tok::identifier && !starts_with(a,"_") {
                let local = t.indent > 0 && prev == "let" && one_of(b,"= :");
                let param = header && prev == "(" && b == ":";
                if local && !referenced(w[end..],a,t.indent) {
                    emit(t.start,t.end,"UNUSED_LOCAL",str("Unused local variable `",a,"` (prefix with `_",a,"` to silence)"));
                }
                if param {
                    var limit = end;
                    while limit < w.len && w[limit].indent > 0 { limit++; }
                    if !referenced(w[end-row.len+i+1..limit],a,0) {
                        emit(t.start,t.end,"UNUSED_PARAMETER",str("Unused parameter `",a,"` (prefix with `_",a,"` to silence)"));
                    }
                }
                if b == ":=" && c == "self" && i+3 == row.len {
                    emit(t.start,row[i+2].end,"REDUNDANT_SELF_REBIND","This rebind leaves the value unchanged");
                }
                if one_of(b,"== !=") && one_of(c,"true false") && (i == 0 || one_of(prev,"return if ( => = and or")) &&
                   (i+3 == row.len || one_of(at(row,i+3),": ) then and or")) {
                    let neg = (b == "==") != (c == "true");
                    let replacement = if neg { str("not ",a) } else { str(a) };
                    emit(t.start,row[i+2].end,"REDUNDANT_BOOL",str("Redundant boolean comparison `",a," ",b," ",c,"` — simplify to `",replacement,"`"));
                }
            }
        }
    }
}

fn simplify(s: Text, issues: const Issue[:]) -> u8[>..] {
    var out: u8[>..] = [];
    var pos = 0;
    for d in issues {
        if !one_of(d.code,"WHOLE_VIEW REDUNDANT_COPY") || d.start < pos { continue; }
        out.append(s[pos..d.start]);
        if d.code == "WHOLE_VIEW" { out.append(".."); }
        pos = d.end;
    }
    out.append(s[pos..]);
    return out;
}
