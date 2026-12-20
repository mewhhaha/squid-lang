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
    replacement: i64,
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

fn referenced(w: const Word[:], name: Text, indent: i64, writes: bool = true) -> bool {
    for t,i in w {
        if t.tag == tok::comment { continue; }
        if t.indent < indent { break; }
        if t.text == name && at(w,i-1) != "." && (writes || at(w,i+1) != ":=") { return true; }
        if t.tag == tok::template_string && find(t.text,name) >= 0 { return true; }
    }
    return false;
}

fn library_path(path: Text) -> bool {
    for name in split(path,'/') { if one_of(name,"std stdlib") { return true; } }
    return false;
}

fn boundary(t: Text) -> bool {
    return t.len == 0 || one_of(t,"( ) , : = := => [ ] { } |> if then else return and or not break");
}

// Never apply a partial rewrite to an argument with a selector or index.
// Preserve a nested expression when replacing a call with an infix operator.
fn intrinsic_fix(row: const Word[:], first: i64, end: i64, replacement: Text) -> u8[>..] {
    let after = at(row,end);
    if one_of(after,". [") { return []; }
    if (first == 0 || one_of(at(row,first-1),"= := => return ( [ , if then else")) &&
       (end == row.len || row[end].tag == tok::comment || one_of(after,") ] , : then else")) { return str(replacement); }
    return str("(",replacement,")");
}

fn operator_name(op: Text) -> Text {
    let names: Text[16] = ["add","sub","mul","div","rem","bit_and","bit_or","bit_xor","shl","shr","eq","ne","lt","le","gt","ge"];
    let symbols: Text[16] = ["+","-","*","/","%","&","|","^","<<",">>","==","!=","<","<=",">",">="];
    for key,i in names { if key == op { return symbols[i]; } }
    return "";
}

fn alias_for(ns: Text, field: Text) -> bool {
    if ns == "Bool" && field == "not" { return true; }
    if ns == "F32" { return one_of(field,"abs min max clamp square sqrt floor ceil trunc sin cos tan sin_cos wrap lerp_angle is_finite"); }
    return (field == "abs" && one_of(ns,"U8 U32 I32 U64 I64 F64")) || (ns == "F64" && field == "square");
}

fn simple(t: Word) -> bool { return scalar(t) || t.tag == tok::identifier || t.tag == tok::char_literal; }

fn collection_type(w: const Word[:], i: i64) -> bool {
    let ty = at(w,i);
    return one_of(ty,"Array Seq Packed Text String") ||
           (one_of(ty,"# ~ %") && at(w,i+1) == "[" && at(w,i+3) != ";");
}

fn collection_name(w: const Word[:], name: Text) -> bool {
    for t,i in w {
        if t.indent != 0 || t.text != name { continue; }
        if at(w,i-1) == "type" && at(w,i+1) == "=" { return collection_type(w,i+2); }
        if at(w,i-1) != "func" { continue; }
        let end = row_end(w,i);
        for j in i+1..end {
            if w[j].text == "=>" { break; }
            if w[j].text == ":" && at(w,j-1) == ")" { return collection_type(w,j+1); }
        }
    }
    return false;
}

fn array_or_float(w: const Word[:], before: const Word[:], name: Text) -> bool,bool {
    var array = false;
    var floating = false;
    for t,i in before {
        if t.text != name { continue; }
        if at(before,i+1) == ":" && at(before,i-1) != "in" && i+2 < before.len && before[i+2].line == t.line {
            var j = i+2;
            if at(before,j) == "own" { j++; }
            let ty = at(before,j);
            array = collection_type(before,j) || collection_name(w,ty);
            floating = one_of(ty,"F32 F64");
        }
        if at(before,i+1) == "=" && i+2 < before.len {
            let init = at(before,i+2);
            array = collection_type(before,i+2) || collection_name(w,init);
            if at(before,i+3) == "." && at(before,i+4) == "copy" {
                for prev,j in before[..i] {
                    if prev.text == init && one_of(at(before,j+1),": =") { array = collection_type(before,j+2); }
                }
            }
            floating = one_of(init,"F32 F64") || before[i+2].tag == tok::float;
        }
    }
    return array,floating;
}

fn lazy_fallback(w: const Word[:]) -> bool {
    if w.len <= 1 { return false; }
    for t,i in w {
        if t.tag == tok::intrinsic || (one_of(t.text,"# % ~") && at(w,i+1) == "[") { return true; }
        if t.tag != tok::identifier { continue; }
        if one_of(t.text,"copy clone to_array to_packed to_seq with_capacity create concat slice collect from_text compile parse empty") { return true; }
        if i+1 == w.len { continue; }
        let next = w[i+1];
        if simple(next) || next.tag == tok::string || next.tag == tok::type_identifier || one_of(next.text,"( [ {") { return true; }
    }
    return false;
}

// A curried helper takes one argument at a time. Parenthesize calls and
// operators, including expressions such as (f x) + (g x) with two groups.
fn append_argument(out: u8[>..]&, s: Text, w: const Word[:]) {
    let arg = s[w[0].start..w[w.len-1].end];
    var single = w.len == 1;
    var depth = 0;
    for t,i in w {
        if one_of(t.text,"( [ {") { depth++; }
        if one_of(t.text,") ] }") { depth--; }
        if depth == 0 && i+1 < w.len && !(i == 0 && one_of(t.text,"# % ~")) { break; }
        if i+1 == w.len && depth == 0 { single = true; }
    }
    if single { format(out," ",arg); }
    else { format(out," (",arg,")"); }
}

fn maybe_helper(s: Text, arms: const Word[:], base: i64, subject: const Word[:], replacement: u8[>..]&) -> Text,i64 {
    if arms.len == 0 || arms[0].indent <= base { return "",0; }
    let second = row_end(arms,0);
    if second == arms.len || arms[second].indent != arms[0].indent { return "",0; }
    let end = row_end(arms,second);
    if end < arms.len && arms[end].indent >= arms[0].indent { return "",0; }
    let swap = at(arms,1) == "Nothing";
    let some = if swap { arms[second..end] } else { arms[..second] };
    let none = if swap { arms[..second] } else { arms[second..end] };
    if some.len != 5 || at(some,0) != "$" || at(some,1) != "Just" || at(some,3) != "=>" ||
       none.len < 4 || at(none,0) != "$" || at(none,1) != "Nothing" || at(none,2) != "=>" { return "",0; }
    let last = arms[end-1].end;
    if none[none.len-1].tag == tok::comment { return "",0; }
    var helper: Text = "";
    if some[4].text == "true" && none[3].text == "false" && none.len == 4 { helper = "Maybe.is_some"; }
    else if some[4].text == "false" && none[3].text == "true" && none.len == 4 { helper = "Maybe.is_none"; }
    else if some[2].text == some[4].text && some[2].text != "_" {
        helper = "Maybe.unwrap_or";
        if lazy_fallback(none[3..]) { helper = "Maybe.unwrap_or_else"; }
    } else { return "",0; }
    replacement.append(helper);
    // Keep an expensive fallback lazy so it only runs for $Nothing.
    let fallback = s[none[3].start..none[none.len-1].end];
    if helper == "Maybe.unwrap_or" { append_argument(replacement,s,none[3..]); }
    if helper == "Maybe.unwrap_or_else" { format(replacement," (func () => ",fallback,")"); }
    append_argument(replacement,s,subject);
    return helper,last;
}

fn range_push(w: const Word[:], indent: i64, name: Text) -> bool {
    var depth = -1;
    var assigned = -1;
    var start = 0;
    while start < w.len {
        let end = row_end(w,start);
        let row = w[start..end];
        start = end;
        if row[0].indent < indent { break; }
        if row[0].indent <= depth { depth = -1; }
        if assigned >= 0 && row[0].indent < assigned { assigned = -1; }
        if row[0].text == "for" {
            var nested = 0;
            for t in row {
                if one_of(t.text,"( [ {") { nested++; }
                if one_of(t.text,") ] }") { nested--; }
                if nested == 0 && t.text == ".." { depth = t.indent; break; }
            }
        }
        if row[0].text != name || at(row,1) != ":=" { continue; }
        if assigned < 0 && depth >= indent && at(row,2) == "self" && at(row,3) == "." && at(row,4) == "push" { return true; }
        if assigned < 0 { assigned = row[0].indent; }
    }
    return false;
}

fn updates_element(rest: const Word[:], name: Text, indent: i64, line: i64) -> bool {
    var shadow = -1;
    for t,i in rest {
        if t.tag == tok::comment { continue; }
        if t.line != line && t.indent <= indent { break; }
        if t.indent < shadow { shadow = -1; }
        if t.text != name { continue; }
        if at(rest,i-1) == "let" { shadow = t.indent; continue; }
        if shadow >= 0 { continue; }
        var j = i+1;
        while j < rest.len && rest[j].line == t.line {
            if rest[j].text == ":=" { return true; }
            if rest[j].text == "." { j += 2; }
            else if rest[j].text == "[" {
                j++;
                while j < rest.len && rest[j].line == t.line && rest[j].text != "]" { j++; }
                j++;
            } else { break; }
        }
    }
    return false;
}

fn same(a: const Word[:], b: const Word[:]) -> bool {
    if a.len == 0 || a.len != b.len { return false; }
    for t,i in a { if t.text != b[i].text { return false; } }
    return true;
}

// Only top-level arrows bind names. A witness such as "use value :U32"
// reads a name, and a comprehension may have arrows of its own.
fn use_pattern(row: const Word[:]) -> const Word[:] {
    var depth = 0;
    for t,i in row {
        if one_of(t.text,"( [ {") { depth++; }
        if one_of(t.text,") ] }") { depth--; }
        if depth == 0 && one_of(t.text,"<- <~") { return row[1..i]; }
    }
    return row[..0];
}

fn nested_if(w: const Word[:], indent: i64) -> bool {
    if at(w,0) != "if" || at(w,1) == "let" || w[0].indent <= indent { return false; }
    var i = row_end(w,0);
    if at(w,i-1) != ":" || i >= w.len || w[i].indent <= w[0].indent { return false; }
    while i < w.len && w[i].indent > w[0].indent { i = row_end(w,i); }
    return i == w.len || w[i].indent < indent || (w[i].indent == indent && w[i].text != "else");
}

fn follows_if(w: const Word[:], indent: i64) -> bool {
    for back in w.len {
        let i = w.len-1-back;
        if w[i].indent > indent || w[i].tag == tok::comment { continue; }
        if i > 0 && w[i-1].line == w[i].line { continue; }
        return w[i].indent == indent && w[i].text == "if";
    }
    return false;
}

fn lint(s: Text, w: const Word[:], issues: Issue[>..]&, messages: u8[>..]&, path: Text = "") {
    let library = library_path(path);
    let prelude = ends_with(path,"/prelude.sq") && library;
    fn emit(start: i64, end: i64, code: Text, msg: Text, hint: bool = false, fix: Text = "") {
        issues.push(Issue {start,end,code,messages.len,msg.len,hint,fix.len});
        messages.append(msg);
        messages.append(fix);
    }
    fn unused(t: Word) {
        emit(t.start,t.end,"UNUSED_LOCAL",str("Unused local variable `",t.text,"` (prefix with `_",t.text,"` to silence)"));
    }
    var start = 0;
    // Exported constant expressions can nest lambdas and labelled do
    // blocks. Their local lifetimes cannot be inferred from indentation.
    var stopped = -1;
    var wildcard = -1;
    var exit_indent = -1;
    var suite_body = false;
    var decl = 0;
    while start < w.len {
        let end = row_end(w,start);
        let row = w[start..end];
        let first = row[0];
        start = end;
        if first.tag == tok::comment { continue; }
        // The statement lints need a suite owned directly by the declaration.
        // A trailing do expression has its own return target.
        var header = false;
        if first.indent == 0 {
            decl = start-row.len;
            var last = row.len-1;
            if row[last].tag == tok::comment { last--; }
            suite_body = at(row,last) == "=>";
        }
        let const_export = at(w,decl) == "io" && at(w,decl+1) == "const";
        if first.indent == stopped && stopped > 0 && !one_of(first.text,"else |> . ) ] } ,") {
            emit(first.start,row[row.len-1].end,"UNREACHABLE_CODE","Unreachable code after unconditional exit");
        }
        if first.indent == wildcard && wildcard > 0 {
            for t in row {
                if t.text == "=>" {
                    emit(first.start,row[row.len-1].end,"UNREACHABLE_MATCH_ARM","An earlier catch-all pattern matches every value");
                    break;
                }
            }
        }
        if first.indent < wildcard { wildcard = -1; }
        if first.text == "_" && at(row,1) == "=>" { wildcard = first.indent; }
        if first.text == "if" && at(row,1) != "let" && row[row.len-1].text == ":" && nested_if(w[end..],first.indent) {
            let inner = w[end..row_end(w,end)];
            if row.len >= 3 && inner.len >= 3 {
                let outer_test = s[row[1].start..row[row.len-2].end];
                let inner_test = s[inner[1].start..inner[inner.len-2].end];
                emit(first.start,inner[inner.len-1].end,"COLLAPSIBLE_IF",
                     str("Nested `if` can be collapsed into `if ",outer_test," and ",inner_test,":`"),true);
            }
        }
        if suite_body && first.text == "else" && row.len == 2 && at(row,1) == ":" && stopped == first.indent+2 &&
           follows_if(w[..end-row.len],first.indent) {
            emit(first.start,row[1].end,"UNNECESSARY_ELSE_AFTER_RETURN","Unnecessary `else:` after early exit; flatten to reduce nesting",true);
            exit_indent = stopped;
        } else if first.indent < exit_indent {
            if stopped == exit_indent && first.indent == exit_indent-2 {
                emit(first.start,row[row.len-1].end,"UNREACHABLE_CODE","Both branches exit before this statement");
            }
            exit_indent = -1;
        }
        if first.indent <= stopped { stopped = -1; }
        if one_of(first.text,"return break continue") { stopped = first.indent; }
        if first.text == "import" {
            var from = 1;
            while from < row.len && row[from].text != "from" { from++; }
            if from+1 >= row.len { continue; }
            let path = row[from+1].text;
            let last = row[from+1].end;
            if at(row,1) == "*" && at(row,2) == "as" && from == 4 {
                let name = row[3].text;
                for prev,j in w[..end-row.len] {
                    if prev.text == path && at(w,j-1) == "from" && at(w,j-3) == "as" {
                        emit(first.start,last,"DUPLICATE_IMPORT",str("Module ",path," is already imported as `",at(w,j-2),"`"));
                        break;
                    }
                }
                if !referenced(w[end..],name,0) {
                    emit(first.start,last,"UNUSED_IMPORT",str("Unused import alias `",name,"` from ",path));
                }
            } else if at(row,1) == "{" && from >= 3 {
                if !prelude && from > 3 && (path == "\"std/iter\"" || path == "\"./iter\"") {
                    var all = true;
                    for item in row[2..from-1] { if !one_of(item.text,"collect FromIterator ,") { all = false; } }
                    if all { emit(first.start,last,"PREFER_PRELUDE","`collect` and `FromIterator` are in `std/prelude`; this `std/iter` import is unnecessary",true); }
                }
                if from == 3 { emit(first.start,last,"UNUSED_IMPORT",str("Empty import from ",path)); }
                for j in 2..from-1 {
                    let token = row[j];
                    if !one_of(at(row,j+1),", }") || (token.tag != tok::identifier && token.tag != tok::type_identifier) { continue; }
                    for other in row[2..j] {
                        if other.text == token.text {
                            emit(token.start,token.end,"DUPLICATE_IMPORT",str("`",token.text,"` is imported more than once from ",path));
                            break;
                        }
                    }
                    if !referenced(w[end..],token.text,0) {
                        let left = if from == 4 { first.start } else { token.start };
                        let right = if from == 4 { last } else { token.end };
                        emit(left,right,"UNUSED_IMPORT",str("Unused import `",token.text,"` from ",path));
                    }
                }
            }
            continue;
        }
        if first.text == "use" && first.indent > 0 && !const_export {
            let pattern = use_pattern(row);
            var braces = 0;
            var depth = 0;
            var annotation = -1;
            for t,i in pattern {
                if t.text == "{" { braces++; }
                if t.text == "}" { braces--; }
                if one_of(t.text,"( [ {") { depth++; }
                if one_of(t.text,") ] }") { depth--; }
                if annotation >= 0 {
                    if depth < annotation || (depth == annotation && t.text == ",") { annotation = -1; }
                    continue;
                }
                if t.text == ":" && braces == 0 { annotation = depth; }
                if t.tag != tok::identifier || starts_with(t.text,"_") || one_of(at(pattern,i-1),"^ $") { continue; }
                if braces > 0 && at(pattern,i+1) == ":" { continue; }
                if !referenced(w[end..],t.text,t.indent,false) { unused(t); }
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
            if t.tag == tok::intrinsic && !library {
                let ns,op,qualified = split_once(a,'.');
                if qualified && one_of(ns,"@u8 @u32 @i32 @u64 @i64 @f32 @f64") {
                    let sym = operator_name(op);
                    if sym.len > 0 && i+2 < row.len && simple(row[i+1]) && simple(row[i+2]) {
                        let repl = str(b," ",sym," ",c);
                        emit(t.start,row[i+2].end,"RAW_INTRINSIC",str("Avoid raw intrinsic `",a,"` in non-library code; use operator `",repl,"`"),false,intrinsic_fix(row,i,i+3,repl));
                    } else if one_of(op,"to_u8 to_u32 to_i32 to_u64 to_i64 to_f32 to_f64") && i+1 < row.len && row[i+1].tag == tok::identifier {
                        emit(t.start,row[i+1].end,"RAW_INTRINSIC",str("Avoid raw intrinsic `",a,"` in non-library code; use `",b,".",op,"` or prelude `from ",b,"`"),false,intrinsic_fix(row,i,i+2,str(b,".",op)));
                    }
                } else if ns == "@storage" && b == "self" && one_of(op,"push truncate reserve") {
                    emit(t.start,row[i+1].end,"RAW_INTRINSIC",str("Use `self.",op,"` for this storage update"),false,str("self.",op));
                } else if a == "@array.fill" {
                    emit(t.start,t.end,"RAW_INTRINSIC","Avoid raw intrinsic `@array.fill` in non-library code; use prelude `Array.create`",false,"Array.create");
                } else if one_of(a,"@array.length @storage.length") && i+1 < row.len && row[i+1].tag == tok::identifier {
                    emit(t.start,row[i+1].end,"RAW_INTRINSIC",str("Avoid raw intrinsic `",a,"` in non-library code; use `",b,".length`"),false,intrinsic_fix(row,i,i+2,str(b,".length")));
                } else if a == "@array.get" && i+2 < row.len && simple(row[i+1]) && simple(row[i+2]) {
                    emit(t.start,row[i+2].end,"RAW_INTRINSIC",str("Avoid raw intrinsic `",a,"` in non-library code; use `",b,".at ",c,"`"),false,intrinsic_fix(row,i,i+3,str(b,".at ",c)));
                }
            }
            if !prelude && b == "." && alias_for(a,c) && !one_of(prev,"func const io") {
                emit(t.start,row[i+2].end,"PREFER_PRELUDE",str("Prefer prelude `",c,"` over `",a,".",c,"`"),true,c);
            }
            if !prelude && a == "func" && c == "=>" && i+3 < row.len && (i+4 == row.len || one_of(at(row,i+4),") ] , }")) {
                if row[i+3].text == b && b != "_" && row[i+1].tag == tok::identifier {
                    emit(t.start,row[i+3].end,"PREFER_PRELUDE",str("Prefer prelude `identity` over `func ",b," => ",b,"`"),true,"identity");
                } else if b == "_" && scalar(row[i+3]) {
                    emit(t.start,row[i+3].end,"PREFER_PRELUDE",str("Prefer prelude `always ",row[i+3].text,"` over `func _ => ",row[i+3].text,"`"),true,str("always ",row[i+3].text));
                }
            }
            if a == "not" && b == "(" && c == "not" && at(row,i+4) == ")" && row[i+3].tag == tok::identifier {
                emit(t.start,row[i+4].end,"REDUNDANT_BOOL",str("Redundant double negation — simplify to `",row[i+3].text,"`"),false,row[i+3].text);
            }
            if a == "if" && i+5 < row.len {
                var then = i+2;
                if simple(row[i+1]) && simple(row[i+2]) { then++; }
                if at(row,then) == "then" && one_of(at(row,then+1),"true false") && at(row,then+2) == "else" &&
                   one_of(at(row,then+3),"true false") && row[then+1].text != row[then+3].text &&
                   (then == i+2 || boundary(at(row,then+4))) {
                    let cond = s[row[i+1].start..row[then-1].end];
                    let yes = row[then+1].text;
                    let no = row[then+3].text;
                    let value = if yes == "true" { str(cond) } else { str("not (",cond,")") };
                    emit(t.start,row[then+3].end,"REDUNDANT_BOOL",str("Redundant `if ... then ",yes," else ",no,"` — simplify to `",value,"`"),false,value);
                }
            }
            if a == "Map" && b == "[" && one_of(c,"U32 U64") && at(row,i+3) == "," && at(row,i+4) == c && at(row,i+5) == "]" {
                let key = str(c);
                to_lower(key);
                emit(t.start,row[i+5].end,"SUBOPTIMAL_BOXED_INT_MAP",
                     str("`Map [",c,", ",c,"]` boxes buckets and dispatches `Hash`/`Eq`; for hot numeric maps consider zero-boxing `",c,
                         "Map` (`",key,"_with_capacity` / `",key,"_get` / `",key,"_insert`) from `std/map`"),true);
            }
            if a == "let" && row.len >= i+6 && at(row,row.len-4) == "=" && row[row.len-3].text == "#" &&
               row[row.len-2].text == "[" && row[row.len-1].text == "]" {
                if suite_body && range_push(w[end..],t.indent,b) {
                    emit(t.start,row[row.len-1].end,"LOOP_PUSH_WITHOUT_CAPACITY",str("`",b,"` is initialized as `#[]` and pushed inside a range loop — consider `Array.with_capacity` or `.reserve`"),true);
                } else if !prelude && at(w,end) == "for" && at(w,end+2) == "in" && at(w,end+4) == ":" &&
                          at(w,end+5) == b && at(w,end+6) == ":=" && at(w,end+7) == "self" &&
                          at(w,end+8) == "." && at(w,end+9) == "push" && at(w,end+10) == at(w,end+1) &&
                          row_end(w,end+5) == end+11 && (end+11 == w.len || w[end+11].indent <= t.indent) {
                    let repl = str(s[t.start..row[row.len-4].end]," collect ",w[end+3].text);
                    emit(t.start,w[end+10].end,"PREFER_PRELUDE",str("Manual push loop can be replaced with prelude `collect` (`",repl,"`)"),true,repl);
                }
            }
            if a == "case" && row[row.len-1].text == "of" && !prelude {
                if i+2 >= row.len { continue; }
                var replacement: u8[>..] = [];
                let subject = row[i+1..row.len-1];
                let helper,last = maybe_helper(s,w[end..],t.indent,subject,replacement);
                if helper.len > 0 {
                    emit(t.start,last,"PREFER_PRELUDE",str("Prefer prelude `",helper,"` (`",replacement,"`) over manual `case` expression"),true,replacement);
                }
            }
            if a == "if" && b != "let" {
                if c == "then" {
                    var middle = i+3;
                    while middle < row.len && row[middle].text != "else" { middle++; }
                    var stop = middle+1;
                    while stop < row.len && !one_of(row[stop].text,") ] , }") { stop++; }
                    if middle < row.len && same(row[i+3..middle],row[middle+1..stop]) {
                        emit(t.start,row[stop-1].end,"DUPLICATE_BRANCH","`if` and `else` branches are identical");
                    }
                }
                // Reversing the operands or relaxing the comparison changes
                // which floating-point value survives a tie or NaN.
                if one_of(c,"< >") && at(row,i+4) == "then" && at(row,i+6) == "else" &&
                   i+7 < row.len && simple(row[i+1]) && simple(row[i+3]) && row[i+5].text == b &&
                   row[i+7].text == row[i+3].text && boundary(at(row,i+8)) && !prelude {
                    let helper = if c == "<" { "min" } else { "max" };
                    var shadowed = false;
                    for word in w { if word.text == helper { shadowed = true; break; } }
                    if !shadowed {
                        let repl = str(helper," ",b," ",row[i+3].text);
                        emit(t.start,row[i+7].end,"PREFER_PRELUDE",str("Prefer prelude `",helper,"` (`",repl,"`) over manual comparison conditional"),true,repl);
                    }
                }
            }
            if a == "@todo" {
                emit(t.start,t.end,"UNFINISHED_TODO","Replace `@todo` with an implementation before this branch runs");
            } else if a == "if" && prev != "#" && one_of(b,"true false") && one_of(c,": then") {
                emit(row[i+1].start,row[i+1].end,"CONSTANT_CONDITION",str("Condition is always `",b,"` (dead branch)"));
            } else if a == "@copy" && redundant_copy(row[i..]) {
                emit(t.start,row[i+1].start,"REDUNDANT_COPY","Remove the redundant `@copy`",true);
            } else if a == "&" && (i == 0 || row[i-1].end < t.start || one_of(prev,"( [ , = =>")) {
                let left,right = view_range(row[i..]);
                if left < right { emit(left,right,"WHOLE_VIEW","Use `[..]` for the whole view",true,".."); }
            } else if t.tag == tok::identifier && !starts_with(a,"_") {
                let local = !const_export && t.indent > 0 && i == 1 && prev == "let" && one_of(b,"= :");
                if t.indent > 0 && i > 1 && (first.text == "let" || (first.text == "for" && row[row.len-1].text == ":")) &&
                   !const_export && one_of(at(row,1),"( [") &&
                   one_of(prev,"( [ ,") && one_of(b,", ) ]") {
                    var close = 2;
                    while close < row.len && !one_of(at(row,close),") ] = in") { close++; }
                    if i < close && one_of(at(row,close+1),"= in :=") &&
                       !referenced(w[end..],a,t.indent+((first.text == "for") as i64)) {
                        unused(t);
                    }
                }
                if first.text == "(" && prev == "let" {
                    for k in i+1..row.len {
                        if row[k].text == ":=" { break; }
                        if at(row,k-1) == "let" && row[k].text == a {
                            unused(t);
                            break;
                        }
                    }
                }
                if !const_export && prev == "for" && b == "in" && row[row.len-1].text == ":" && !referenced(w[end..],a,t.indent+1) {
                    unused(t);
                }
                if prev == "for" && b == ":=" && c == "in" {
                    if !updates_element(w[end-row.len+i+3..],a,t.indent,t.line) {
                        if at(w,end) == "let" && at(w,end+1) == a && at(w,end+2) == "=" &&
                           !referenced(w[end+3..row_end(w,end)],a,t.indent+1) {
                            unused(t);
                        }
                        emit(row[i+1].start,row[i+1].end,"UNUSED_IN_PLACE_UPDATE","In-place update loop (`for ... := in ...:`) never rebinds any element binding; use `for ... in ...:` for read-only iteration");
                    }
                }
                if c == a && one_of(b,"== != <= >= < >") && boundary(prev) && boundary(at(row,i+3)) {
                    let _,floating = array_or_float(w,w[decl..end-row.len+i],a);
                    if !floating {
                        emit(t.start,row[i+2].end,"SELF_COMPARISON",str("Suspicious self-comparison `",a," ",b," ",a,"`"));
                    }
                }
                if b == "." && c == "length" && one_of(at(row,i+3),"== != >") && at(row,i+4) == "0" &&
                   boundary(prev) && boundary(at(row,i+5)) {
                    let array,_ = array_or_float(w,w[decl..end-row.len+i],a);
                    if array && !referenced(w[decl..end-row.len+i],"is_empty",0) {
                        let op = row[i+3].text;
                        let repl = if op == "==" { str(a,".is_empty") } else { str("not ",a,".is_empty") };
                        emit(t.start,row[i+4].end,"INEFFICIENT_LENGTH_CHECK",str("Length comparison `",a,".length ",op," 0` can be written as `",repl,"`"),true,repl);
                    }
                }
                let param = header && ((prev == "(" && b == ":") ||
                    (prev == "->" && b == "=>" && t.indent == 0 && at(row,i-2) != ")"));
                if local && !referenced(w[end..],a,t.indent,false) {
                    unused(t);
                }
                if param {
                    var limit = end;
                    while limit < w.len && w[limit].indent > 0 { limit++; }
                    if !referenced(w[end-row.len+i+1..limit],a,0,false) {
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
                    emit(t.start,row[i+2].end,"REDUNDANT_BOOL",str("Redundant boolean comparison `",a," ",b," ",c,"` — simplify to `",replacement,"`"),false,replacement);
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
