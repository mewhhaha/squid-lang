// Cheap source filters for performance experiments. These patterns never
// produce a diagnostic on their own. The matching ABI and both lowered
// functions are checked in performance.goose.
import std;
import source;
import parse.token;
namespace tok = squid_parse_token;

enum Pattern {
    Copy, Slice, Window, View, Identity, Range, Fill, Count, Concat, ConcatSize, Scan, Duplicate,
    Pipeline, FilterSize, TransformSize, SliceSize, GeneratedRange
}

struct Subject {
    name: Text, input: Text, element: Text, storage: Text,
}
struct Probe {
    owner: Subject, kind: Pattern, start: i64, end: i64,
    argument: Text = "", limit: i64 = -1, hoist: i64 = -1, empty: bool = false,
    traversal: bool = false, alias: Text = "",
}

let numeric_elements = "U8 U16 U32 U64 I8 I16 I32 I64 F32 F64";

fn site(owner: Subject, kind: Pattern, w: const Word[:], first: i64, end: i64) -> Probe {
    return Probe {owner,kind,w[first].start,w[end-1].end,..};
}

// Recognize the direct and explicit lambda forms of an exported function.
// Never guess ownership or element types from how a parameter is used.
fn subject(w: const Word[:], owner: Subject&) -> i64 {
    if w.len < 7 || at(w,0) != "io" { return -1; }
    var i = 2;
    if at(w,1) == "const" {
        if at(w,3) != "=" || at(w,4) != "func" { return -1; }
        i = 5;
    }
    let name = if i == 2 { w[1] } else { w[2] };
    if name.tag != tok::identifier || at(w,i) != "(" { return -1; }
    owner.name = name.text;
    if at(w,i+1) == ")" {
        owner.element = "Unit";
        return i+2;
    }
    if i+4 >= w.len || w[i+1].tag != tok::identifier || at(w,i+2) != ":" { return -1; }
    owner.input = w[i+1].text;
    i += 3;
    if at(w,i) == "U32" && at(w,i+1) == ")" { owner.element = "U32"; return i+2; }
    if one_of(at(w,i),"# &") && at(w,i+1) == "[" && at(w,i+3) == "]" && at(w,i+4) == ")" {
        owner.storage = w[i].text;
        owner.element = w[i+2].text;
        return i+5;
    }
    if one_of(at(w,i),"Array View") && at(w,i+2) == ")" {
        owner.storage = if at(w,i) == "Array" { "#" } else { "&" };
        owner.element = w[i+1].text;
        return i+3;
    }
    return -1;
}

fn imported(all: const Word[:], alias: Text, path: Text) -> bool {
    for t,i in all {
        if t.text == "import" && at(all,i+1) == "*" && at(all,i+2) == "as" &&
           at(all,i+3) == alias && at(all,i+4) == "from" && at(all,i+5) == path { return true; }
    }
    return false;
}

// A helper must have a concrete, non-owning parameter and scalar result.
// Never infer a borrow from a call name or from whether a copy compiles.
fn reader(all: const Word[:], name: Text, element: Text, traversal: bool = false) -> bool {
    for t,i in all {
        if t.text != "func" || at(all,i+1) != name || i+12 >= all.len { continue; }
        if at(all,i+2) == "(" && all[i+3].tag == tok::identifier && at(all,i+4) == ":" &&
           at(all,i+5) == "#" && at(all,i+6) == "[" && at(all,i+7) == element &&
           at(all,i+8) == "]" && at(all,i+9) == ")" && at(all,i+10) == ":" &&
           one_of(at(all,i+11),"U8 U16 U32 U64 I8 I16 I32 I64 F32 F64 Bool") &&
           at(all,i+12) == "=>" {
            let arg = all[i+3].text;
            var found = false;
            for k in i+13..all.len {
                let t = all[k];
                if t.starts_statement && t.indent == 0 { break; }
                if one_of(t.text,"@spark @par_reduce @par_spark fork func handler use do") { return false; }
                if one_of(t.text,"let for") && at(all,k+1) == arg { return false; }
                if t.text == "for" && at(all,k+2) == "in" && at(all,k+3) == arg &&
                   at(all,k+4) == ":" { found = true; }
            }
            return !traversal || found;
        }
    }
    return false;
}

// Recognize exact reductions on a concrete input, never a filter,
// iterator adapter or an arbitrary function with a familiar name.
fn reduction(all: const Word[:], w: const Word[:], i: i64, input: Text) -> i64 {
    if at(w,i+1) != "." || !one_of(at(w,i+2),"sum product") { return -1; }
    let alias = w[i].text;
    if at(w,i+3) == input && imported(all,alias,"\"std/iter\"") { return i+4; }
    if at(w,i+2) == "sum" && at(w,i+3) == "&" && at(w,i+4) == input &&
       at(w,i+5) == "[" && at(w,i+6) == ".." && at(w,i+7) == "]" &&
       imported(all,alias,"\"std/array\"") { return i+8; }
    return -1;
}

// The entire function result is two identical standard reductions joined
// by one arithmetic operator. The comparison evaluates the first once and
// reuses that scalar for the second operand.
fn duplicate_reduction(all: const Word[:], owner: Subject, w: const Word[:], body: i64,
                       probes: Probe[>..]&) {
    let first = if at(w,body) == "return" { body+1 } else { body };
    let op = reduction(all,w,first,owner.input);
    if op < 0 || !one_of(at(w,op),"+ - *") { return; }
    let end = op+1+op-first;
    if end != w.len { return; }
    for i in first..op {
        if at(w,i) != at(w,i+op+1-first) { return; }
    }
    for t in w { if t.text == "squid_lint_cached_value" { return; } }
    var p = site(owner,Pattern.Duplicate,w,op+1,end);
    p.argument = w[op].text;
    p.hoist = w[body-1].end;
    probes.push(p);
}

// Hoist a single direct call in the first statement of a traversal.
// The temporary is an experiment. A real rewrite must account for empty
// inputs, effects and the first possible trap.
fn scan_candidate(all: const Word[:], owner: Subject, w: const Word[:], i: i64, probes: Probe[>..]&) {
    let input = owner.input;
    if w[i].indent == 0 || !w[i].starts_statement || at(w,i+2) != "in" { return; }
    for t in w[..i] {
        if t.tag != tok::comment && t.indent > 0 && t.indent < w[i].indent { return; }
    }
    var j = i+3;
    if at(w,j) == input { j++; }
    else if at(w,j) == "0" && at(w,j+1) == ".." && at(w,j+2) == input &&
            at(w,j+3) == "." && at(w,j+4) == "length" { j += 5; }
    else { return; }
    if at(w,j) != ":" || j+1 >= w.len || w[j+1].indent <= w[i].indent { return; }
    let end = row_end(w,j+1);
    for k in j+1..end {
        let name = w[k].text;
        if w[k].tag != tok::identifier || !one_of(at(w,k-1),"= := + - * (") { continue; }
        var stop = reduction(all,w,k,input);
        if stop < 0 {
            if at(w,k+1) != input || owner.storage != "#" ||
               !reader(all,name,owner.element,true) { continue; }
            stop = k+2;
        }
        if stop > end || !ends_argument(w,stop) { continue; }
        for t,n in w {
            if t.text == "squid_lint_cached_value" || (t.text == name && n != k) { return; }
        }
        var p = site(owner,Pattern.Scan,w,k,stop);
        p.hoist = w[i].start;
        probes.push(p);
        return;
    }
}

// An empty scalar array, one append and no intervening aliases. Confirm
// that the concat path still copies inside the loop before suggesting push.
fn concat_candidate(owner: Subject, w: const Word[:], i: i64, probes: Probe[>..]&) {
    if at(w,i+2) != "in" || at(w,i+3) != owner.input || at(w,i+4) != ":" ||
       at(w,i-1) != "]" || at(w,i-2) != "[" || at(w,i-3) != "#" || at(w,i-4) != "=" { return; }
    let acc = at(w,i+5);
    var binding = i-6;
    if at(w,i-5) == "]" && at(w,i-6) == owner.element && at(w,i-7) == "[" &&
       at(w,i-8) == "#" && at(w,i-9) == ":" { binding = i-11; }
    if at(w,binding) != "let" || at(w,binding+1) != acc || at(w,i+6) != ":=" ||
       w[i+5].indent <= w[i].indent || w[binding].indent != w[i].indent { return; }
    let first = i+7;
    var array = first+3;
    if at(w,first) == "@array.concat" && at(w,first+1) == "self" { array = first+2; }
    else if at(w,first) != "self" || at(w,first+1) != "." || at(w,first+2) != "concat" { return; }
    if at(w,array) != "#" || at(w,array+1) != "[" || at(w,array+2) != w[i+1].text ||
       at(w,array+3) != "]" || at(w,array+4) != "return" || at(w,array+5) != acc ||
       w[array+4].indent != w[i].indent || !w[array+4].starts_statement { return; }
    var p = site(owner,Pattern.Concat,w,first,array+4);
    p.argument = w[i+1].text;
    probes.push(p);
}

// Preserve the count expression exactly. Only a scalar literal may be
// dropped, never a callback, an argument with effects or another read.
fn fill_candidate(s: Text, owner: Subject, w: const Word[:], i: i64, probes: Probe[>..]&) {
    var first = i+2;
    if at(w,i+1) == "Array" && at(w,i+2) == "." && at(w,i+3) == "create" { first = i+4; }
    else if at(w,i+1) != "@array.fill" { return; }
    if first >= w.len { return; }
    var end = first+1;
    if at(w,first) == "(" {
        var depth = 1;
        var operand = true;
        while depth > 0 && end < w.len {
            let t = w[end];
            if operand {
                if t.text == "(" { depth++; }
                else if t.tag == tok::identifier || t.tag == tok::integer { operand = false; }
                else { return; }
            } else if t.text == ")" { depth--; }
            else if one_of(t.text,"+ - * & ^ | >> <<") { operand = true; }
            else { return; }
            end++;
        }
    } else if owner.storage.len > 0 && at(w,first) == owner.input &&
              at(w,first+1) == "." && at(w,first+2) == "length" {
        end = first+3;
    } else if w[first].tag != tok::identifier && w[first].tag != tok::integer { return; }
    if at(w,end+1) != ")" || at(w,end+2) != "." || !one_of(at(w,end+3),"length is_empty") ||
       (w[end].tag != tok::integer && w[end].tag != tok::float && !one_of(w[end].text,"true false")) { return; }
    var p = site(owner,Pattern.Fill,w,i,end+4);
    p.argument = s[w[first].start..w[end-1].end];
    p.empty = w[end+3].text == "is_empty";
    probes.push(p);
}


fn scalar_index(w: const Word[:], open: i64) -> bool {
    return at(w,open) == "[" && w[open-1].end == w[open].start && at(w,open+2) == "]" &&
           (w[open+1].tag == tok::integer || w[open+1].tag == tok::identifier) && at(w,open+3) != ":=";
}

// A named temporary must be a complete statement and used solely for
// scalar reads or direct traversal. Even a single escape disqualifies it.
fn read_only(w: const Word[:], index: i64, end: i64, element: Text) -> bool {
    if at(w,index-1) != "=" || end >= w.len || !w[end].starts_statement ||
       w[end].indent != w[index].indent { return false; }
    var binding = index-3;
    if at(w,index-2) == "]" && at(w,index-3) == element && at(w,index-4) == "[" &&
       at(w,index-5) == "#" && at(w,index-6) == ":" { binding = index-8; }
    if at(w,binding) != "let" { return false; }
    let local = w[binding+1].text;
    var used = false;
    for token,j in w {
        if j < end { continue; }
        if token.text == ":=" && w[j-1].tag != tok::identifier { return false; }
        if token.text != local { continue; }
        if one_of(at(w,j-1),"let for .") || at(w,j+1) == "<-" { return false; }
        if at(w,j-1) == "in" && at(w,j+1) == ":" { used = true; continue; }
        if at(w,j+1) == "." && one_of(at(w,j+2),"length is_empty") { used = true; continue; }
        if !scalar_index(w,j+1) { return false; }
        used = true;
    }
    return used;
}

fn traversal(w: const Word[:], first: i64, end: i64) -> bool {
    return at(w,first-3) == "for" && w[first-2].tag == tok::identifier &&
           at(w,first-1) == "in" && at(w,end) == ":";
}

fn copy_candidate(s: Text, all: const Word[:], owner: Subject, w: const Word[:], index: i64, probes: Probe[>..]&) {
    let input = owner.input;
    let name = w[index].text;
    if one_of(at(w,index-1),". &") || (at(w,index-1) == "(" && at(w,index-2) == "&") { return; }
    var view = s[..0];
    var postfix = false;
    var kind = Pattern.Copy;
    var end = index+1;
    if owner.storage == "#" && at(w,index+1) == "." && at(w,index+3) == input &&
       ((name == "Array" && at(w,index+2) == "collect") ||
        (at(w,index+2) == "collect_array" && imported(all,name,"\"std/iter\""))) {
        kind = Pattern.Identity;
        end = index+4;
    } else if name == "#" && at(w,index+1) == "[" && at(w,index+3) == "|" &&
       w[index+2].tag == tok::identifier && at(w,index+4) == w[index+2].text &&
       at(w,index+5) == "<-" && at(w,index+6) == input && at(w,index+7) == "]" {
        kind = Pattern.Identity;
        postfix = true;
        end = index+8;
    } else if name == "(" && owner.storage == "#" && at(w,index+1) == "&" &&
              at(w,index+2) == input && at(w,index+3) == "[" {
        var close = index+4;
        if close < w.len && w[close].tag == tok::integer { close++; }
        if at(w,close) != ".." { return; }
        close++;
        if close < w.len && w[close].tag == tok::integer { close++; }
        if at(w,close) != "]" || at(w,close+1) != ")" ||
           at(w,close+2) != "." || at(w,close+3) != "to_array" { return; }
        if close != index+5 { view = s[w[index].start..w[close+1].end]; }
        kind = Pattern.View;
        postfix = true;
        end = close+4;
    } else if name == input || one_of(name,"Array View") {
        if at(w,index+1) != "." { return; }
        let method = at(w,index+2);
        if owner.storage == "&" && method == "to_array" { kind = Pattern.View; }
        else if owner.storage == "#" && method == "slice" { kind = Pattern.Slice; }
        else if owner.storage != "#" || !one_of(method,"copy clone") { return; }
        end = index+3;
        if name != input {
            if at(w,end) != input || (name == "View") != (kind == Pattern.View) { return; }
            end++;
        } else { postfix = kind != Pattern.Slice; }
    } else if one_of(name,"@copy @array.slice") && at(w,index+1) == input && owner.storage == "#" {
        if name == "@array.slice" { kind = Pattern.Slice; }
        end = index+2;
    } else { return; }
    var offset = -1;
    var limit = -1;
    if kind == Pattern.Slice {
        if at(w,end) == "0" && at(w,end+1) == input && at(w,end+2) == "." &&
           at(w,end+3) == "length" {
            end += 4;
        } else {
            // Fixed windows or a literal prefix with its exact complement.
            // Never duplicate expressions or synthesize wrapping arithmetic.
            if end+1 >= w.len || w[end].tag != tok::integer { return; }
            offset = end;
            let skip = w[end].text;
            let n,valid = parse_uint(skip,10);
            if !valid || n > 4294967295 { return; }
            if w[end+1].tag == tok::integer {
                let length,ok = parse_uint(w[end+1].text,10);
                if !ok || length == 0 || length > 4294967295-n { return; }
                limit = (n+length) as i64;
                end += 2;
            } else {
                if n == 0 || at(w,end+1) != "(" || at(w,end+2) != input || at(w,end+3) != "." ||
                   at(w,end+4) != "length" || at(w,end+5) != "-" ||
                   at(w,end+6) != skip || at(w,end+7) != ")" { return; }
                end += 8;
            }
        }
    }
    let scan = traversal(w,index,end);
    if offset >= 0 {
        if at(w,index-1) == "(" && at(w,end) == ")" && at(w,end+1) == "." && at(w,end+2) == "length" {
            var p = site(owner,Pattern.SliceSize,w,index-1,end+3);
            p.argument = s[w[offset+1].start..w[end-1].end];
            probes.push(p);
            return;
        }
        if !scan { return; }
        kind = Pattern.Window;
    }
    let grouped = at(w,index-1) == "(" && at(w,end) == ")";
    let next = if grouped { end+1 } else { end };
    let read = (grouped || postfix) &&
               ((at(w,next) == "." && one_of(at(w,next+1),"length is_empty")) ||
                scalar_index(w,next));
    let call = grouped && at(w,index-3) == "return" && w[index-2].tag == tok::identifier &&
               reader(all,w[index-2].text,owner.element);
    if !scan && !read && !call && !read_only(w,index,end,owner.element) { return; }
    var p = site(owner,kind,w,index,end);
    p.argument = if view.len > 0 { view } else { at(w,offset) };
    p.limit = limit;
    p.traversal = scan;
    probes.push(p);
}

// Counting a concrete packet is different from evaluating an iterator.
// Check the import and direct argument. A field projection or adapter can
// change the sequence or introduce effects even if its length is known.
fn count_candidate(all: const Word[:], owner: Subject, w: const Word[:], i: i64, probes: Probe[>..]&) {
    if at(w,i-1) == "." || at(w,i+1) != "." || at(w,i+2) != "count" ||
       !imported(all,w[i].text,"\"std/iter\"") { return; }
    for t,j in w {
        if t.text == w[i].text && at(w,j+1) != "." { return; }
    }
    let range = owner.storage.len == 0;
    var first = i;
    var end = i+3;
    if at(w,i-1) == "|>" {
        first = if range { i-6 } else { i-2 };
        if !one_of(at(w,first-1),"return => = (") { return; }
    } else { end += if range { 5 } else { 1 }; }
    let arg = if first == i { i+3 } else { first };
    if range {
        if owner.element != "U32" || at(w,arg) != "(" || at(w,arg+1) != "0" ||
           at(w,arg+2) != ".." || at(w,arg+3) != owner.input || at(w,arg+4) != ")" { return; }
    } else if at(w,arg) != owner.input { return; }
    if !ends_argument(w,end) { return; }
    probes.push(site(owner,Pattern.Count,w,first,end));
}

// The length of two copies of the same input needs no element reads.
// Require both bulk copies to disappear, even for an out-of-line concat.
fn concat_size(owner: Subject, w: const Word[:], i: i64, probes: Probe[>..]&) {
    if owner.storage != "#" { return; }
    var end = i+5;
    if at(w,i+1) == "@array.concat" && at(w,i+2) == owner.input { end = i+4; }
    else if at(w,i+1) == "Array" && at(w,i+2) == "." && at(w,i+3) == "concat" &&
            at(w,i+4) == owner.input { end = i+6; }
    else if at(w,i+1) != owner.input || at(w,i+2) != "." || at(w,i+3) != "concat" { return; }
    if at(w,end-1) != owner.input || at(w,end) != ")" || at(w,end+1) != "." ||
       at(w,end+2) != "length" { return; }
    probes.push(site(owner,Pattern.ConcatSize,w,i,end+3));
}

// Admit only a closed scalar expression on the element and a literal.
// Arbitrary callbacks may trap, capture an owner or perform an effect.
fn scalar_lambda(w: const Word[:], i: i64, filter: bool) -> bool {
    if at(w,i) != "(" || at(w,i+1) != "func" || at(w,i+3) != "=>" ||
       w[i+2].tag != tok::identifier || w[i+2].text != at(w,i+4) ||
       at(w,i+7) != ")" || w[i+6].tag != tok::integer { return false; }
    if filter { return one_of(w[i+5].text,"== != < <= > >="); }
    return one_of(w[i+5].text,"+ - * & ^ |");
}

// Only a complete, single-expression entry may use these callback patterns.
// The general matcher below continues to reject bodies containing lambdas.
fn consumer(s: Text, all: const Word[:], owner: Subject, body: const Word[:], probes: Probe[>..]&) -> bool {
    let first = if at(body,0) == "return" { 1 } else { 0 };
    if body.len <= first+8 || owner.input.len == 0 { return false; }
    let w = body[first..];
    let input = owner.input;
    if w[0].text == input && owner.storage.len > 0 && at(w,1) == "|>" {
        let lib = w[2].text;
        if !imported(all,lib,"\"std/iter\"") || w[3].text != "." { return false; }
        var collect = 1;
        if one_of(w[4].text,"map filter") {
            if !scalar_lambda(w,5,w[4].text == "filter") { return false; }
            collect = 13;
        }
        if w.len != collect+8 || w[collect].text != "|>" || w[collect+1].text != lib ||
           w[collect+2].text != "." || w[collect+3].text != "collect_array" ||
           w[collect+4].text != "|>" || w[collect+5].text != lib || w[collect+6].text != "." ||
           !one_of(w[collect+7].text,"sum product count") { return false; }
        var p = site(owner,Pattern.Pipeline,w,collect,collect+4);
        if collect != 1 { p.argument = w[4].text; }
        probes.push(p);
        return true;
    }
    let close = w.len-3;
    if w[0].text != "(" || w[close].text != ")" || w[close+1].text != "." ||
       !one_of(w[close+2].text,"length is_empty") { return false; }
    let empty = w[close+2].text == "is_empty";
    var p = site(owner,Pattern.TransformSize,w,0,w.len);
    if w[1].text == "@array.generate" {
        let callback = if owner.storage.len == 0 { 3 } else { 5 };
        if empty || w[2].text != input || (callback == 5 && (w[3].text != "." || w[4].text != "length")) ||
           close != callback+8 || !scalar_lambda(w,callback,false) { return false; }
    } else {
        if owner.storage.len == 0 || close != 13 || w[2].text != "." ||
           !one_of(w[3].text,"filter map") || w[12].text != input ||
           !imported(all,w[1].text,"\"std/array\"") || !scalar_lambda(w,4,w[3].text == "filter") { return false; }
        if w[3].text == "filter" {
            p.kind = Pattern.FilterSize;
            p.alias = w[1].text;
            p.argument = s[w[4].start..w[11].end];
            p.empty = empty;
        } else if empty { return false; }
    }
    probes.push(p);
    return true;
}

// A stream parameter fixes dispatch at the call site. A generic reader
// might choose a different operation for an array and a Range.
fn stream_reader(all: const Word[:], name: Text) -> bool {
    for t,i in all {
        if t.tag != tok::kw_func || at(all,i+1) != name || i+13 >= all.len { continue; }
        if at(all,i+2) != "(" || all[i+3].tag != tok::identifier || at(all,i+4) != ":" ||
           at(all,i+5) != "[" || at(all,i+6) != "U32" || at(all,i+7) != "]" ||
           at(all,i+8) != ")" || at(all,i+9) != ":" || at(all,i+10) != "[" ||
           at(all,i+11) != "U32" || at(all,i+12) != "]" || at(all,i+13) != "=>" { return false; }
        for k in i+14..all.len {
            if all[k].starts_statement && all[k].indent == 0 { break; }
            if one_of(all[k].text,"@par_reduce @par_spark @spark fork spark use handler own") { return false; }
        }
        return true;
    }
    return false;
}

// After Fix All, unrelated generators can also use the prelude identity
// callback. Their length may be a grouped expression such as (n + 2).
// Walk over it only to classify this reference, never to rewrite it.
fn identity_callbacks(w: const Word[:]) -> bool {
    for t,i in w {
        if t.text != "identity" { continue; }
        var length = i-1;
        if at(w,length) == "(" {
            if at(w,i+1) != ")" { return false; }
            length--;
        }
        if at(w,length) == ")" {
            var depth = 1;
            while length > 0 && depth > 0 {
                length--;
                if w[length].text == ")" { depth++; }
                if w[length].text == "(" { depth--; }
            }
            if depth != 0 { return false; }
        } else if at(w,length) == "length" && at(w,length-1) == "." { length -= 2; }
        // Abstain on any other occurrence, including imports or local bindings.
        if at(w,length-1) != "@array.generate" { return false; }
    }
    return true;
}

// A fresh list of indices serving one iteration, comprehension or
// explicitly typed stream read. Exclude views, mutation, escaping arrays,
// generic dispatch and multiply referenced bindings even if a probe builds.
fn generated_range(all: const Word[:], owner: Subject, body: const Word[:], probes: Probe[>..]&,
                   identity: i64&) -> bool {
    if owner.storage.len != 0 || owner.element != "U32" || body.len < 7 ||
       body[0].text != "let" || body[1].tag != tok::identifier || body[2].text != "=" ||
       body[3].text != "@array.generate" || body[4].text != owner.input { return false; }
    var end = 6;
    let grouped = body[5].text == "(" && at(body,6) == "identity" && at(body,7) == ")";
    if grouped || body[5].text == "identity" {
        // Also recognize the prelude spelling after an ordinary Fix All.
        if grouped { end = 8; }
        if body.len <= end { return false; }
        if identity < 0 { identity = identity_callbacks(all) as i64; }
        if identity == 0 { return false; }
    } else {
        if body.len < 12 || body[5].text != "(" || body[6].text != "func" ||
           body[7].tag != tok::identifier || body[8].text != "=>" ||
           body[9].text != body[7].text || body[10].text != ")" { return false; }
        end = 11;
    }
    let local = body[1].text;
    if local == owner.input || !body[end].starts_statement ||
       body[end].indent != body[0].indent { return false; }
    var seen = false;
    for i in end..body.len {
        let t = body[i];
        if t.tag == tok::template_string || one_of(t.text,
            "own fork spark @spark @par_spark @par_reduce use handler do case @trace @panic") ||
           (t.text == "#" && at(body,i+1) != "[") ||
           (t.tag == tok::kw_func && !scalar_lambda(body,i-1,false)) { return false; }
        if t.text != local { continue; }
        if seen { return false; }
        seen = true;
        if traversal(body,i,i+1) { continue; }
        if at(body,i-3) == "|" && body[i-2].tag == tok::identifier &&
           at(body,i-1) == "<-" && at(body,i+1) == "]" { continue; }
        if !one_of(at(body,i-2),"return (") || !one_of(at(body,i+1),") |>") ||
           !stream_reader(all,body[i-1].text) { return false; }
        for u,k in body {
            if u.text == body[i-1].text && !one_of(at(body,k-1),"return (") { return false; }
        }
    }
    if !seen { return false; }
    probes.push(site(owner,Pattern.GeneratedRange,body,3,end));
    return true;
}

fn candidate(s: Text, all: const Word[:], w: const Word[:], probes: Probe[>..]&, identity: i64&) {
    var owner = Subject {"","","",""};
    let start = subject(w,owner);
    if start < 0 || (owner.storage.len > 0 && !one_of(owner.element,numeric_elements)) { return; }
    var body = -1;
    for t,i in w {
        if i < start || t.tag == tok::comment { continue; }
        if body < 0 && t.text == "=>" {
            body = i+1;
            if consumer(s,all,owner,w[body..],probes) ||
               generated_range(all,owner,w[body..],probes,identity) { return; }
            continue;
        }
        if one_of(t.text,"true false") && one_of(at(w,i-1),"if while and or") { return; }
        if one_of(t.text,"own fork spark @spark @par_spark @par_reduce func case use handler produce do") ||
           (t.text == "#" && at(w,i+1) != "[") { return; }
        // No destructuring, shadowing, captured snapshots or parallel bodies.
        if one_of(t.text,"let for") && (i+1 >= w.len || w[i+1].tag != tok::identifier ||
            at(w,i+1) == owner.input || !one_of(at(w,i+2),"= : in")) { return; }
        if t.text == owner.input && one_of(at(w,i+1),":= => <-") { return; }
    }
    if body < 0 { return; }
    if owner.storage.len > 0 { duplicate_reduction(all,owner,w,body,probes); }
    for t,i in w {
        if i < body { continue; }
        if t.text == "(" {
            fill_candidate(s,owner,w,i,probes);
            concat_size(owner,w,i,probes);
        }
        if t.tag == tok::identifier { count_candidate(all,owner,w,i,probes); }
        if owner.storage.len == 0 {
            if owner.element == "U32" && t.text == "#" && at(w,i+1) == "[" &&
               at(w,i+3) == "|" && w[i+2].tag == tok::identifier && at(w,i+4) == w[i+2].text &&
               at(w,i+5) == "<-" && at(w,i+6) == "0" && at(w,i+7) == ".." &&
               at(w,i+8) == owner.input && at(w,i+9) == "]" && traversal(w,i,i+10) {
                probes.push(site(owner,Pattern.Range,w,i,i+10));
            }
            continue;
        }
        if t.text == owner.input || one_of(t.text,"@copy @array.slice # ( Array View") ||
           at(w,i+2) == "collect_array" {
            copy_candidate(s,all,owner,w,i,probes);
        }
        if t.text == "for" {
            scan_candidate(all,owner,w,i,probes);
            concat_candidate(owner,w,i,probes);
        }
    }
}
