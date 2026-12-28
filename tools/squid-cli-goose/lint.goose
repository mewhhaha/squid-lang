import std;
import source;
import project;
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

// A selector may invoke a method. Shortening a view of box.values
// would remove one evaluation of values, including its effects or traps.
fn view_range(row: const Word[:]) -> i64,i64 {
    if row.len < 9 || row[1].tag != tok::identifier || row[0].end != row[1].start ||
       row[2].text != "[" || row[3].text != "0" || row[4].text != ".." ||
       row[5].text != row[1].text || row[6].text != "." ||
       row[7].text != "length" || row[8].text != "]" { return 0,0; }
    return row[2].end,row[8].start;
}

struct PreludeName { name: Text, available: bool }

fn referenced(w: const Word[:], name: Text, indent: i64, writes: bool = true) -> bool {
    for t,i in w {
        if t.tag == tok::comment { continue; }
        if t.indent < indent { break; }
        if t.text == name && at(w,i-1) != "." && (writes || at(w,i+1) != ":=") { return true; }
        if t.tag == tok::template_string && find(t.text,name) >= 0 { return true; }
    }
    return false;
}

// A type import may bring a trait into scope. The compiler selects
// implementations by member, not the trait's spelling. For instance,
// quaternion * vector can require Mul even if that name never recurs.
fn imported_binding_used(w: const Word[:], binding: Word) -> bool {
    if referenced(w,binding.text,0) { return true; }
    if binding.tag != tok::type_identifier { return false; }
    var i = 0;
    while i < w.len {
        let t = w[i];
        if t.text == "import" { i = row_end(w,i); continue; }
        if t.tag == tok::template_string || one_of(t.text,
            ". + - * / % & ^ | << >> == != < > <= >= for <- |> derive") { return true; }
        i++;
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

// The caller checked the argument boundary. Parenthesize a nested
// replacement so it cannot change the surrounding application.
fn intrinsic_fix(row: const Word[:], first: i64, end: i64, replacement: Text) -> u8[>..] {
    let after = at(row,end);
    if (first == 0 || one_of(at(row,first-1),"= := => return ( [ , if then else")) &&
       (end == row.len || row[end].tag == tok::comment || one_of(after,") ] , : then else")) { return str(replacement); }
    return str("(",replacement,")");
}

// An explicit numeric primitive can be part of a strict bounds proof.
// In particular, replacing @u32.lt with a qualified call can leave a
// later storage read unproven even though both compute the same Bool.
fn uses_index_proofs(w: const Word[:]) -> bool {
    for t,i in w {
        if t.text == "[" && i > 0 && w[i-1].end == t.start && !one_of(w[i-1].text,"# & % ~ @") { return true; }
        if t.text == "." && i+1 < w.len {
            let op = w[i+1].text;
            if one_of(op,"at replace swap") || starts_with(op,"load_") || starts_with(op,"store_") { return true; }
        }
        if t.tag == tok::intrinsic &&
           (one_of(t.text,"@storage.read @storage.write @array.get @array.set") ||
            starts_with(t.text,"@bytes.") || starts_with(t.text,"@simd.")) { return true; }
    }
    return false;
}

// Only exact pub const aliases in the shipped prelude. Replacing the
// operator itself can widen an inferred value, e.g. @u8.add 255 1.
fn numeric_alias(ns: Text, op: Text) -> bool {
    if !one_of(ns,"@u8 @i8 @u16 @i16 @u32 @i32 @u64 @i64 @f32 @f64") { return false; }
    if one_of(op,"add sub mul div eq ne lt le gt ge to_u8 to_i8 to_u16 to_i16 to_i32 to_u64 to_i64 to_f64") { return true; }
    if op == "to_u32" { return ns != "@u32"; }
    if op == "to_f32" { return ns != "@f32"; }
    if one_of(ns,"@f32 @f64") {
        return one_of(op,"neg abs sqrt floor ceil trunc to_bits from_bits") ||
               (ns == "@f64" && one_of(op,"min max"));
    }
    if op == "neg" { return ns[1] == 'i'; }
    if one_of(op,"bit_not abs") { return ns != "@u32"; }
    return one_of(op,"rem bit_and bit_or bit_xor shl shr") || (ns == "@u64" && op == "mul_wide");
}

// Generic helpers infer their operand type. Require a direct, explicitly
// typed argument so F64.abs 16777217.0 cannot silently become an F32 call.
fn fixed_operand(before: const Word[:], arg: const Word[:], ns: Text) -> bool {
    if arg.len == 0 || one_of(at(arg,1),". [") { return false; }
    if scalar(arg[0]) {
        if (arg[0].tag == tok::float) != (ns[0] == 'F') { return false; }
        var suffix = str(ns);
        to_lower(suffix);
        return ends_with(arg[0].text,suffix);
    }
    return known_binding(before,arg[0],ns);
}

// A floating-point comparison with itself can be a NaN check, even
// when the initializer is a call or arithmetic with no float literal.
// An overloaded comparison need not be reflexive either.
fn known_binding(before: const Word[:], name: Word, types: Text, wrapper: Text = "") -> bool {
    if name.tag != tok::identifier { return false; }
    var typed = false;
    var scope = 0;
    var in_header = true;
    for t,i in before {
        if t.tag == tok::fat_arrow { in_header = false; }
        if typed && t.indent < scope && t.tag != tok::comment { return false; }
        if t.text != name.text || at(before,i-1) == "." { continue; }
        if typed && one_of(at(before,i-1),"if while + - * / % == != < > <= >=") { continue; }
        if typed { return false; }
        // An annotation on a nested lambda's parameter says nothing
        // about a later occurrence in its enclosing function.
        var ty = i+2;
        if wrapper.len > 0 {
            if at(before,ty) != wrapper { return false; }
            ty++;
        }
        let param = in_header && at(before,i-1) == "(" && at(before,ty+1) == ")";
        let local = at(before,i-1) == "let" && (i == 1 || before[i-2].line != t.line);
        let explicit = at(before,i+1) == ":" && one_of(at(before,ty),types) &&
                       (param || (local && at(before,ty+1) == "="));
        let literal = wrapper.len == 0 && local && one_of("Bool",types) && at(before,i+1) == "=" &&
                      one_of(at(before,i+2),"true false") && row_end(before,i) == i+3 &&
                      expression_end(before,i+3);
        if !explicit && !literal { return false; }
        typed = true;
        scope = t.indent;
    }
    return typed && name.indent >= scope;
}

// A let-bound function generalizes only when written as a lambda.
// Parentheses and comments can separate it from the equals sign.
fn assigned_lambda(before: const Word[:]) -> bool {
    for back in before.len {
        let t = before[before.len-1-back];
        if t.tag == tok::comment || t.text == "(" { continue; }
        return t.text == "=";
    }
    return false;
}

fn f32_alias(field: Text) -> bool {
    return one_of(field,"sqrt floor ceil trunc sin cos tan sin_cos wrap lerp_angle is_finite");
}

fn alias_for(before: const Word[:], row: const Word[:], i: i64) -> bool {
    let ns = row[i].text;
    let field = at(row,i+2);
    if ns == "Bool" && field == "not" {
        // The keyword is a unary operator, not a first-class function.
        return one_of(at(row,i-1),"return => = := ( [ , if then else and or") &&
               (at(row,i+3) == "(" || (i+3 < row.len && simple(row[i+3])));
    }
    if ns == "F32" && f32_alias(field) { return true; }
    if (ns == "F32" && one_of(field,"abs min max clamp square")) ||
       (ns == "F64" && one_of(field,"abs square")) ||
       (field == "abs" && one_of(ns,"U8 I8 U16 I16 U32 I32 U64 I64")) {
        return fixed_operand(before,row[i+3..],ns);
    }
    return false;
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

fn is_collection(w: const Word[:], before: const Word[:], name: Text) -> bool {
    var array = false;
    for t,i in before {
        if t.text != name { continue; }
        if at(before,i+1) == ":" && at(before,i-1) != "in" && i+2 < before.len && before[i+2].line == t.line {
            var j = i+2;
            if at(before,j) == "own" { j++; }
            let ty = at(before,j);
            array = collection_type(before,j) || collection_name(w,ty);
        }
        if at(before,i+1) == "=" && i+2 < before.len {
            let init = at(before,i+2);
            array = collection_type(before,i+2) || collection_name(w,init);
            if at(before,i+3) == "." && at(before,i+4) == "copy" {
                for prev,j in before[..i] {
                    if prev.text == init && one_of(at(before,j+1),": =") { array = collection_type(before,j+2); }
                }
            }
        }
    }
    return array;
}

// A case can transfer an owned payload where the prelude helper only
// borrows it. Restrict unwrap to scalar results. Even a division or
// remainder can trap, so keep arithmetic inside the Nothing branch.
fn scalar_fallback(w: const Word[:]) -> Text {
    if w.len == 1 && (scalar(w[0]) || w[0].tag == tok::char_literal) { return "Maybe.unwrap_or"; }
    if w.len == 3 && one_of(w[1].text,"+ - * / %") && simple(w[0]) && simple(w[2]) &&
       (w[0].tag == tok::integer || w[2].tag == tok::integer) { return "Maybe.unwrap_or_else"; }
    return "";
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

// Constructors are module bindings. A local sum or named import can use
// exactly the spellings of the prelude constructors with a different type.
fn standard_constructors(w: const Word[:]) -> bool {
    var declaration = false;
    for t,i in w {
        if i == 0 || (t.line != w[i-1].line && t.indent == 0 && t.tag != tok::comment && t.text != "|") {
            declaration = false;
        }
        if t.tag == tok::kw_type { declaration = true; }
        if t.tag == tok::type_identifier && one_of(t.text,"Just Nothing") &&
           (declaration || at(w,i-1) != "$") { return false; }
    }
    return true;
}

fn maybe_helper(s: Text, arms: const Word[:], base: i64, subject: const Word[:], replacement: u8[>..]&) -> Text,i64 {
    // A marked subject cannot become an argument like (use read n).
    if at(subject,0) == "use" { return "",0; }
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
        helper = scalar_fallback(none[3..]);
        if helper.len == 0 { return "",0; }
    } else { return "",0; }
    replacement.append(helper);
    // Evaluate a potentially trapping expression only for $Nothing.
    let fallback = s[none[3].start..none[none.len-1].end];
    if helper == "Maybe.unwrap_or" { append_argument(replacement,s,none[3..]); }
    if helper == "Maybe.unwrap_or_else" { format(replacement," (func () => ",fallback,")"); }
    append_argument(replacement,s,subject);
    return helper,last;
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
    if at(w,0) != "if" || one_of(at(w,1),"let use") || w[0].indent <= indent { return false; }
    var i = row_end(w,0);
    if at(w,i-1) != ":" || i >= w.len || w[i].indent <= w[0].indent { return false; }
    // A dedented comment can precede either clause's else.
    while i < w.len && (w[i].tag == tok::comment || w[i].indent > w[0].indent) {
        i = row_end(w,i);
    }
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

fn lint(s: Text, w: const Word[:], issues: Issue[>..]&, messages: u8[>..]&, path: Text = "",
        standard: bool = true, roots: LibraryRoots? = null) {
    let library = library_path(path);
    let prelude = ends_with(path,"/prelude.sq") && library;
    var shipped = if standard { -1 } else { 0 };
    var indexed = -1;
    var constructors = -1;
    // A replacement may bind to a declaration, import, parameter or pattern
    // anywhere in the file. Check once per helper, even on generated code
    // with thousands of identical qualified calls.
    var names: PreludeName[>..] = [];
    fn can_introduce(name: Text) -> bool {
        for entry in names { if entry.name == name { return entry.available; } }
        for t,i in w {
            if t.text == name && at(w,i-1) != "." {
                names.push(PreludeName {name,false});
                return false;
            }
        }
        names.push(PreludeName {name,true});
        return true;
    }
    fn emit(start: i64, end: i64, code: Text, msg: Text, hint: bool = false, fix: Text = "") {
        // Resolve project roots lazily, once per file with prelude advice.
        if one_of(code,"PREFER_PRELUDE WHOLE_VIEW RAW_INTRINSIC PREFER_IS_EMPTY REDUNDANT_BOOL SELF_COMPARISON") {
            if shipped < 0 { shipped = shipped_library(path,w,roots) as i64; }
            if shipped == 0 { return; }
        }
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
        if first.text == "if" && !one_of(at(row,1),"let use") && row[row.len-1].text == ":" && nested_if(w[end..],first.indent) {
            let inner = w[end..row_end(w,end)];
            if row.len >= 3 && inner.len >= 3 {
                let outer_test = s[row[1].start..row[row.len-2].end];
                let inner_test = s[inner[1].start..inner[inner.len-2].end];
                // Preserve lower-precedence expressions (or, pipelines,
                // applications) on both sides of short-circuiting and.
                emit(first.start,inner[inner.len-1].end,"COLLAPSIBLE_IF",
                     str("Nested `if` can be collapsed into `if (",outer_test,") and (",inner_test,"):`"),true);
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
                    for item in row[2..from-1] { if !one_of(item.text,"collect ,") { all = false; } }
                    if all { emit(first.start,last,"PREFER_PRELUDE","`collect` is in `std/prelude`. Remove this `std/iter` import",true); }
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
                    if !imported_binding_used(w[end..],token) {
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
                if qualified && numeric_alias(ns,op) {
                    if ns == "@u32" || op == "to_u32" {
                        if indexed < 0 { indexed = uses_index_proofs(w) as i64; }
                        if indexed != 0 { continue; }
                    }
                    var ty = str(ns[1..]);
                    to_upper(ty);
                    var repl = str(ty,".",op);
                    // Use the final alias in one pass, e.g. @f32.sqrt to sqrt.
                    if ns == "@f32" && f32_alias(op) && can_introduce(op) { repl = str(op); }
                    emit(t.start,t.end,"RAW_INTRINSIC",str("Use prelude `",repl,
                         "` to preserve the type of `",a,"`"),false,repl);
                } else if ns == "@storage" && b == "self" && one_of(op,"push truncate reserve") {
                    // The bounds prover can rely on the intrinsic's monotonicity.
                    emit(t.start,row[i+1].end,"RAW_INTRINSIC",str("Raw storage update `",a,
                         "`. Check ownership and bounds proofs before using `self.",op,"`"));
                } else if a == "@array.fill" {
                    emit(t.start,t.end,"RAW_INTRINSIC","Avoid raw intrinsic `@array.fill` in non-library code; use prelude `Array.create`",false,"Array.create");
                // @storage.length can prove the exact size of a generated array.
                } else if a == "@array.length" && i+1 < row.len && row[i+1].tag == tok::identifier &&
                          ends_argument(w,end-row.len+i+2) {
                    emit(t.start,row[i+1].end,"RAW_INTRINSIC",str("Avoid raw intrinsic `",a,"` in non-library code; use `",b,".length`"),false,intrinsic_fix(row,i,i+2,str(b,".length")));
                } else if a == "@array.get" && i+2 < row.len && simple(row[i+1]) && simple(row[i+2]) &&
                          ends_argument(w,end-row.len+i+3) {
                    emit(t.start,row[i+2].end,"RAW_INTRINSIC",str("Avoid raw intrinsic `",a,"` in non-library code; use `",b,".at ",c,"`"),false,intrinsic_fix(row,i,i+3,str(b,".at ",c)));
                }
            }
            if !prelude && t.tag == tok::type_identifier && b == "." && !one_of(prev,"func const io .") &&
               alias_for(w[decl..end-row.len+i],row,i) && can_introduce(c) {
                emit(t.start,row[i+2].end,"PREFER_PRELUDE",str("Prefer prelude `",c,"` over `",a,".",c,"`"),true,c);
            }
            if !prelude && a == "func" && c == "=>" && i+3 < row.len &&
               expression_end(w,end-row.len+i+4) && !assigned_lambda(w[..end-row.len+i]) {
                if row[i+3].text == b && b != "_" && row[i+1].tag == tok::identifier && can_introduce("identity") {
                    emit(t.start,row[i+3].end,"PREFER_PRELUDE",str("Prefer prelude `identity` over `func ",b," => ",b,"`"),true,"identity");
                } else if b == "_" && scalar(row[i+3]) && can_introduce("always") {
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
                   expression_end(w,end-row.len+then+4) {
                    let cond = s[row[i+1].start..row[then-1].end];
                    let yes = row[then+1].text;
                    let no = row[then+3].text;
                    let value = if yes == "true" { str(cond) } else { str("not (",cond,")") };
                    emit(t.start,row[then+3].end,"REDUNDANT_BOOL",str("Redundant `if ... then ",yes," else ",no,"` — simplify to `",value,"`"),false,value);
                }
            }
            if a == "let" && row.len >= i+6 && at(row,row.len-4) == "=" && row[row.len-3].text == "#" &&
               row[row.len-2].text == "[" && row[row.len-1].text == "]" {
                if !prelude && at(w,end) == "for" && at(w,end+2) == "in" && at(w,end+4) == ":" &&
                          at(w,end+5) == b && at(w,end+6) == ":=" && at(w,end+7) == "self" &&
                          at(w,end+8) == "." && at(w,end+9) == "push" && at(w,end+10) == at(w,end+1) &&
                          w[end+3].tag == tok::identifier && w[end+3].text != b &&
                          w[end].indent == t.indent && w[end+5].indent > t.indent &&
                          row_end(w,end+5) == end+11 && (end+11 == w.len || w[end+11].indent <= t.indent) &&
                          can_introduce("collect") {
                    let repl = str(s[t.start..row[row.len-4].end]," collect ",w[end+3].text);
                    emit(t.start,w[end+10].end,"PREFER_PRELUDE",str("Consider prelude `collect` (`",repl,
                         "`) after checking effects and allocation traps"),true);
                }
            }
            if a == "case" && row[row.len-1].text == "of" && prev != "use" && !prelude {
                if i+2 >= row.len { continue; }
                var replacement: u8[>..] = [];
                let subject = row[i+1..row.len-1];
                let helper,last = maybe_helper(s,w[end..],t.indent,subject,replacement);
                if helper.len > 0 {
                    if constructors < 0 { constructors = standard_constructors(w) as i64; }
                    if constructors == 0 { continue; }
                    // A case can widen a restricted number such as 0..=6 to U32.
                    // An unwrap helper requires the fallback to fit the payload.
                    if one_of(helper,"Maybe.unwrap_or Maybe.unwrap_or_else") {
                        let scalars = "Bool I8 I16 I32 I64 U8 U16 U32 U64 F32 F64";
                        if subject.len != 1 || !known_binding(w[decl..end-row.len+i],subject[0],scalars,"Maybe") { continue; }
                    }
                    emit(t.start,last,"PREFER_PRELUDE",str("Prefer prelude `",helper,"` (`",replacement,"`) over manual `case` expression"),true,replacement);
                }
            }
            if a == "if" && b != "let" {
                if c == "then" {
                    var middle = i+3;
                    while middle < row.len && !one_of(row[middle].text,"if else") { middle++; }
                    // Compare complete branches. Token equality alone loses
                    // the distinction between indexing and application.
                    let stop = middle+1+(middle-i-3);
                    if middle > i+3 && at(row,middle) == "else" && stop <= row.len &&
                       expression_end(w,end-row.len+stop) &&
                       s[row[i+3].start..row[middle-1].end] == s[row[middle+1].start..row[stop-1].end] {
                        emit(t.start,row[stop-1].end,"DUPLICATE_BRANCH","`if` and `else` branches are identical");
                    }
                }
                // Reversing the operands or relaxing the comparison changes
                // which floating-point value survives a tie or NaN.
                if one_of(c,"< >") && at(row,i+4) == "then" && at(row,i+6) == "else" &&
                   i+7 < row.len && simple(row[i+1]) && simple(row[i+3]) && row[i+5].text == b &&
                   row[i+7].text == row[i+3].text && expression_end(w,end-row.len+i+8) && !prelude {
                    let helper = if c == "<" { "min" } else { "max" };
                    if can_introduce(helper) {
                        let repl = str(helper," ",b," ",row[i+3].text);
                        emit(t.start,row[i+7].end,"PREFER_PRELUDE",str("Prefer prelude `",helper,"` (`",repl,"`) over manual comparison conditional"),true,repl);
                    }
                }
            }
            if a == "@todo" {
                emit(t.start,t.end,"UNFINISHED_TODO","Replace `@todo` with an implementation before this branch runs");
            } else if a == "if" && prev != "#" && one_of(b,"true false") && one_of(c,": then") {
                emit(row[i+1].start,row[i+1].end,"CONSTANT_CONDITION",str("Condition is always `",b,"` (dead branch)"));
            } else if a == "@copy" && i+1 < row.len && scalar(row[i+1]) &&
                      expression_end(w,end-row.len+i+2) {
                // A nested copy or array literal may allocate, trap or be moved.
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
                // On a continued line the receiver can itself be the last
                // argument of a call or the right operand of an addition.
                let start_operand = i > 0 || t.starts_statement;
                if start_operand && c == a && one_of(b,"== != <= >= < >") && boundary(prev) && boundary(at(row,i+3)) &&
                   (i+3 < row.len || expression_end(w,end)) {
                    if known_binding(w[decl..end-row.len+i],t,"Bool I8 I16 I32 I64 U8 U16 U32 U64") {
                        emit(t.start,row[i+2].end,"SELF_COMPARISON",str("Suspicious self-comparison `",a," ",b," ",a,"`"));
                    }
                }
                if start_operand && b == "." && c == "length" && one_of(at(row,i+3),"== != >") && at(row,i+4) == "0" &&
                   boundary(prev) && boundary(at(row,i+5)) && (i+5 < row.len || expression_end(w,end)) {
                    let array = is_collection(w,w[decl..end-row.len+i],a);
                    if array && !referenced(w[decl..end-row.len+i],"is_empty",0) {
                        let op = row[i+3].text;
                        let repl = if op == "==" { str(a,".is_empty") } else { str("not ",a,".is_empty") };
                        emit(t.start,row[i+4].end,"PREFER_IS_EMPTY",str("Length comparison `",a,".length ",op," 0` can be written as `",repl,"` when is_empty is available"),true);
                    }
                }
                let param = header && ((prev == "(" && b == ":") ||
                    (prev == "->" && b == "=>" && t.indent == 0 && at(row,i-2) != ")"));
                if local && !referenced(w[end..],a,t.indent,false) {
                    unused(t);
                }
                if param {
                    var limit = end;
                    // A line that closes the result type, as in `) => body`, is a part of the function.
                    while limit < w.len && (w[limit].indent > 0 || w[limit].text == ")") { limit = row_end(w,limit); }
                    if !referenced(w[end-row.len+i+1..limit],a,0,false) {
                        emit(t.start,t.end,"UNUSED_PARAMETER",str("Unused parameter `",a,"` (prefix with `_",a,"` to silence)"));
                    }
                }
                if b == ":=" && c == "self" && i+3 == row.len && expression_end(w,end) {
                    emit(t.start,row[i+2].end,"REDUNDANT_SELF_REBIND","This rebind leaves the value unchanged");
                }
                // Associated equality can take a Bool as the right operand
                // even if the left operand is a user-defined type.
                if start_operand && (b == "==" || b == "!=") && one_of(c,"true false") &&
                   (i == 0 || one_of(prev,"return if ( => = and or")) &&
                   ((i+3 == row.len && expression_end(w,end)) || one_of(at(row,i+3),": ) then and or")) &&
                   fixed_operand(w[decl..end-row.len+i],row[i..],"Bool") {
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
