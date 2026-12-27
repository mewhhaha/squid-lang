// Cheap source filters for performance experiments. These patterns never
// produce a diagnostic on their own. The matching ABI and both lowered
// functions are checked in performance.goose.
import std;
import source;
import parse.token;
namespace tok = squid_parse_token;

enum Pattern {
    Copy, Slice, Window, View, Identity, Range, Fill, Count, Concat, ConcatSize, Scan, Duplicate,
    Pipeline, FilterSize, TransformSize, SliceSize, GeneratedRange,
    Indexed, SkipCount, ReverseQuery, ArrayReduction, FilterEndpoint, GeneratedSum, ZipBuffer, LiteralRange, LiteralPair
}

struct Subject {
    name: Text, input: Text, element: Text, storage: Text, helper: bool,
}
struct Probe {
    owner: Subject, kind: Pattern, start: i64, end: i64,
    argument: Text = "", limit: i64 = -1, hoist: i64 = -1, empty: bool = false,
    traversal: bool = false, alias: Text = "", operation: Text = "",
    binder: Text = "", second: Text = "", indent: i64 = 0, caller: Text = "",
    doc: i64 = 0, target: i64 = -1, independent: bool = false,
}

let numeric_elements = "U8 U16 U32 U64 I8 I16 I32 I64 F32 F64";

fn site(owner: Subject, kind: Pattern, w: const Word[:], first: i64, end: i64) -> Probe {
    return Probe {owner,kind,w[first].start,w[end-1].end,..};
}

// Check concrete borrowed inputs on both exported and ordinary functions.
// Never guess ownership or element types from how a parameter is used.
fn subject(w: const Word[:], owner: Subject&) -> i64 {
    if w.len < 7 || !one_of(at(w,0),"io func") { return -1; }
    owner.helper = at(w,0) == "func";
    var i = 2;
    if !owner.helper && at(w,1) == "const" {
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

// When a small helper is inlined in both builds, only measure a real
// export that passes its single concrete argument straight through.
// Return a token index so the reference stays in the original document.
fn forwarding_export(w: const Word[:], callee: Subject) -> i64 {
    var found = -1;
    for t,i in w {
        if t.text != "io" || t.indent != 0 || at(w,i+1) == "const" { continue; }
        var owner = Subject {"","","","",false};
        let start = subject(w[i..],owner);
        if start < 0 || owner.input.len == 0 || owner.input == callee.name ||
           owner.element != callee.element || owner.storage != callee.storage { continue; }
        var j = i+start;
        while j < w.len && w[j].text != "=>" && !w[j].starts_statement && w[j].text != "->" { j++; }
        if at(w,j) != "=>" { continue; }
        j++;
        if at(w,j) == "return" { j++; }
        if at(w,j) != callee.name || at(w,j+1) != owner.input { continue; }
        j += 2;
        while j < w.len && w[j].tag == tok::comment { j++; }
        if j < w.len && !(w[j].starts_statement && w[j].indent == 0) { continue; }
        if found >= 0 { return -1; }
        found = i+1;
    }
    return found;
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

// Expose the same standard call in "xs |> lib.op args" and "lib.op args xs".
// No arbitrary stream, binding or computed receiver can enter a probe.
fn input_call(w: const Word[:], input: Text) -> const Word[:] {
    if w.len >= 5 && w[0].text == input && w[1].text == "|>" && w[3].text == "." { return w[2..]; }
    if w.len >= 4 && w[1].text == "." && w[w.len-1].text == input { return w[..w.len-1]; }
    return w[..0];
}

// Prefer the existing namespace. When absent, only probe a new import
// if its name is completely unused in this file.
fn array_import(all: const Word[:], input: Text) -> Text {
    for t,i in all {
        if t.text == "import" && at(all,i+1) == "*" && at(all,i+2) == "as" &&
           at(all,i+4) == "from" && at(all,i+5) == "\"std/array\"" &&
           all[i+3].text != input { return all[i+3].text; }
    }
    return "";
}

fn positive_index(t: Word) -> bool {
    if t.tag != tok::integer { return false; }
    let n,ok = parse_uint(t.text,10);
    return ok && n > 0 && n <= 4294967295;
}

// Require a plain numeric array/view. In particular, nth after a filter
// refers to a different index and last after a map may observe callbacks.
fn indexed_query(all: const Word[:], w: const Word[:], p: Probe&) -> bool {
    let input = p.owner.input;
    var call = input_call(w,input);
    if w.len >= 8 && w[1].text == "." && one_of(w[2].text,"from_array from_view items") &&
       w[3].text == input && w[4].text == "|>" && w[5].text == w[0].text && w[6].text == "." {
        call = w[5..];
    }
    if call.len < 3 || !one_of(call[2].text,"last nth") || call[0].text == input ||
       !imported(all,call[0].text,"\"std/iter\"") { return false; }
    if call[2].text == "last" {
        if call.len != 3 { return false; }
        p.alias = array_import(all,input);
        if p.alias.len == 0 {
            for t in all { if t.text == "array" { return false; } }
        }
    } else {
        if call.len != 4 || !positive_index(call[3]) { return false; }
        p.argument = call[3].text;
    }
    p.kind = Pattern.Indexed;
    return true;
}

// Compare a generated U32 array with mapping the very same closed
// expression over the half-open range. Only a loop-free result qualifies.
fn generated_sum(s: Text, all: const Word[:], owner: Subject, w: const Word[:], probes: Probe[>..]&) -> bool {
    let end = w.len-4;
    if owner.element != "U32" || end < 10 || w[end].text != "|>" || w[end+2].text != "." ||
       w[end+3].text != "sum" { return false; }
    let lib = w[end+1].text;
    if lib == owner.input || !imported(all,lib,"\"std/iter\"") { return false; }
    var call = w[..end];
    if call[0].text == lib && call[1].text == "." && call[2].text == "from_array" &&
       call[3].text == "(" && call[end-1].text == ")" { call = call[4..end-1]; }
    let i = if at(call,0) == "@array.generate" { 1 } else { 3 };
    if call.len != i+9 || call[i].text != owner.input || !scalar_lambda(call,i+1,false) { return false; }
    if i == 3 && (call[1].text != "." || call[2].text != "generate" || call[0].text == owner.input ||
                  !imported(all,call[0].text,"\"std/array\"")) { return false; }
    var p = site(owner,Pattern.GeneratedSum,w,0,w.len);
    p.argument = s[call[i+1].start..call[i+8].end];
    p.alias = lib;
    probes.push(p);
    return true;
}

fn query(s: Text, all: const Word[:], owner: Subject, body: const Word[:], probes: Probe[>..]&) -> bool {
    if owner.storage.len == 0 { return generated_sum(s,all,owner,body,probes); }
    if body.len < 4 { return false; }
    // Leave the common scalar fallback outside the comparison. A computed
    // fallback could itself contain a loop, trap or consume the input.
    var end = body.len;
    if end >= 9 && body[end-5].text == "|>" && body[end-4].text == "Maybe" &&
       body[end-3].text == "." && body[end-2].text == "unwrap_or" &&
       body[end-1].tag == tok::integer { end -= 5; }
    let w = body[..end];
    let input = owner.input;
    var p = site(owner,Pattern.ReverseQuery,w,0,end);
    if indexed_query(all,w,p) { probes.push(p); return true; }
    if end >= 7 && w[0].text == "(" && w[end-3].text == ")" &&
       w[end-2].text == "." && one_of(w[end-1].text,"length is_empty") {
        let call = input_call(w[1..end-3],input);
        if call.len != 3 || call[2].text != "reversed" || call[0].text == input ||
           !imported(all,call[0].text,"\"std/array\"") { return false; }
        p.operation = w[end-1].text;
        probes.push(p);
        return true;
    }
    if end < 8 || w[end-4].text != "|>" || w[end-2].text != "." { return false; }
    let op = w[end-1].text;
    if !one_of(op,"sum count first last") { return false; }
    let call = input_call(w[..end-4],input);
    if call.len < 3 || call[0].text == input || w[end-3].text == input { return false; }
    let ns = call[0].text;
    let stage = call[2].text;
    p.alias = w[end-3].text;
    if one_of(op,"first last") {
        if ns != p.alias || !imported(all,ns,"\"std/array\"") { return false; }
        if stage == "reversed" && call.len == 3 {
            p.operation = if op == "first" { "last" } else { "first" };
        } else if stage == "filter" && call.len == 11 && scalar_lambda(call,3,true) {
            p.kind = Pattern.FilterEndpoint;
            p.operation = if op == "first" { "find" } else { "rfind" };
            p.argument = s[call[3].start..call[10].end];
        } else { return false; }
    } else if op == "count" && stage == "skip" {
        if ns != p.alias || !imported(all,ns,"\"std/iter\"") || call.len != 4 ||
           !positive_index(call[3]) { return false; }
        p.kind = Pattern.SkipCount;
        p.argument = call[3].text;
    } else {
        // Count only a cardinality-preserving map. Filter counts can be
        // slower on sparse inputs even after removing a collection.
        if (op == "count" && stage != "map") || call.len != 11 || !one_of(stage,"map filter") ||
           one_of(owner.element,"F32 F64") || !scalar_lambda(call,3,stage == "filter") ||
           !imported(all,p.alias,"\"std/iter\"") { return false; }
        if ns == p.alias {
            if op != "count" { return false; }
            p.kind = Pattern.Count;
        } else {
            if !imported(all,ns,"\"std/array\"") { return false; }
            p.kind = if op == "count" { Pattern.TransformSize } else { Pattern.ArrayReduction };
            p.operation = stage;
            p.argument = s[call[3].start..call[10].end];
        }
    }
    probes.push(p);
    return true;
}

// Only a complete, single-expression entry may use these callback patterns.
// The general matcher below continues to reject bodies containing lambdas.
fn consumer(s: Text, all: const Word[:], owner: Subject, body: const Word[:], probes: Probe[>..]&) -> bool {
    let first = if at(body,0) == "return" { 1 } else { 0 };
    if owner.input.len == 0 { return false; }
    let w = body[first..];
    if query(s,all,owner,w,probes) { return true; }
    if w.len <= 8 { return false; }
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

// A collection is a reusable snapshot. Only consider a numeric input or
// a local array generated from a closed expression, with no other uses.
fn zip_source(all: const Word[:], owner: Subject, prefix: const Word[:], name: Text,
              identity: i64&) -> bool {
    var known = name == owner.input && owner.storage.len > 0;
    for t,i in prefix {
        if t.text != name { continue; }
        if known || name == owner.input || at(prefix,i-1) != "let" || at(prefix,i+1) != "=" ||
           at(prefix,i+2) != "@array.generate" { return false; }
        let row = prefix[i..row_end(prefix,i)];
        if row.len < 5 { return false; }
        var cb = 4;
        if row[3].text == "(" {
            if row.len < 9 || row[4].text != owner.input || !one_of(row[5].text,"+ - *") ||
               row[6].tag != tok::integer || row[7].text != ")" { return false; }
            cb = 8;
        } else if row[3].tag != tok::integer && row[3].text != owner.input { return false; }
        let f = row[cb..];
        if (f.len == 1 && f[0].text == "identity") ||
           (f.len == 3 && f[0].text == "(" && f[1].text == "identity" && f[2].text == ")") {
            if identity < 0 { identity = identity_callbacks(all) as i64; }
            if identity == 0 { return false; }
        } else if !(f.len == 8 && scalar_lambda(f,0,false)) &&
                  !(f.len == 6 && f[0].text == "(" && f[1].text == "func" &&
                    f[2].tag == tok::identifier && f[3].text == "=>" &&
                    f[4].text == f[2].text && f[5].text == ")") { return false; }
        known = true;
    }
    return known;
}

fn zip_iteration(all: const Word[:], owner: Subject, w: const Word[:], probes: Probe[>..]&, identity: i64&) -> bool {
    if w.len < 21 || w[0].text != "let" { return false; }
    for token,i in w {
        if token.text != "let" || i+12 >= w.len || w[i+1].tag != tok::identifier ||
           w[i+2].text != "=" || w[i+4].text != "." || w[i+5].text != "zip" ||
           w[i+6].tag != tok::identifier || w[i+7].tag != tok::identifier ||
           w[i+8].text != "|>" || w[i+9].text != w[i+3].text || w[i+10].text != "." ||
           w[i+11].text != "collect_array" || token.indent != w[0].indent ||
           !w[i+12].starts_statement || w[i+12].indent != token.indent { continue; }
        let lib = w[i+3].text;
        let local = w[i+1].text;
        let left = w[i+6].text;
        let right = w[i+7].text;
        if lib == owner.input || local == owner.input || local == left || local == right ||
           !imported(all,lib,"\"std/iter\"") || !zip_source(all,owner,w[..i],left,identity) ||
           !zip_source(all,owner,w[..i],right,identity) { return false; }
        var j = i+12;
        // Allow a fresh scalar accumulator between the binding and loop.
        if w[j].text == "let" && j+3 < w.len && w[j+1].tag == tok::identifier &&
           w[j+2].text == "=" && w[j+3].tag == tok::integer { j += 4; }
        if j+8 >= w.len || !w[j].starts_statement || w[j].indent != token.indent ||
           w[j].text != "for" || w[j+1].text != "(" || w[j+2].tag != tok::identifier ||
           w[j+3].text != "," || w[j+4].tag != tok::identifier || w[j+5].text != ")" ||
           w[j+6].text != "in" || w[j+7].text != local || w[j+8].text != ":" { return false; }
        for t,k in w {
            if t.tag == tok::template_string || one_of(t.text,
               "own fork spark @spark @par_spark @par_reduce use handler do case @trace @panic break continue") ||
               (t.text == "#" && at(w,k+1) != "[") || (t.text == lib && at(w,k+1) != ".") ||
               (t.text == local && k != i+1 && k != j+7) ||
               (k > i+11 && (t.text == left || t.text == right || t.tag == tok::kw_func)) ||
               (k > j+8 && t.text == "return" && t.indent > token.indent) { return false; }
        }
        probes.push(site(owner,Pattern.ZipBuffer,w,i+8,i+12));
        return true;
    }
    return false;
}

// Closed numeric literals do not depend on the helper's parameter shape.
// A pair can keep both its order and its original decimal tokens. Do not
// move calls, computed values, comments, labelled loops or parallel bodies.
fn decimal_end(w: const Word[:], start: i64) -> i64 {
    let grouped = at(w,start) == "(";
    var i = start + (grouped as i64);
    if at(w,i) == "-" { i++; }
    if i >= w.len || w[i].tag != tok::float { return -1; }
    for ch in w[i].text { if ch != '.' && (ch < '0' || ch > '9') { return -1; } }
    i++;
    if !grouped { return i; }
    if at(w,i) != ")" { return -1; }
    return i+1;
}

fn literal_loops(s: Text, owner: Subject, w: const Word[:], probes: Probe[>..]&) {
    var possible = false;
    for t,i in w {
        if t.text == "for" && at(w,i+3) == "#" { possible = true; break; }
    }
    if !possible { return; }
    var body = -1;
    for t,i in w {
        if i > 0 && one_of(t.text,"func fork spark @spark @par_reduce @par_spark handler") { return; }
        if one_of(t.text,"false true") && one_of(at(w,i-1),"if while and or") { return; }
        if body < 0 && t.text == "=>" { body = i+1; }
    }
    if body < 0 { return; }
    for t,i in w {
        if i < body || t.text != "for" || !t.starts_statement || i+8 >= w.len ||
           w[i+1].tag != tok::identifier || at(w,i+2) != "in" || at(w,i+3) != "#" || at(w,i+4) != "[" { continue; }
        let first = i+5;
        if w[first].tag == tok::integer {
            let begin,ok = parse_uint(w[first].text,10);
            if !ok || begin >= 4294967295 { continue; }
            var j = first+1;
            var end = begin+1;
            while at(w,j) == "," && j+1 < w.len && w[j+1].tag == tok::integer {
                let value,valid = parse_uint(w[j+1].text,10);
                if !valid || value != end || end >= 4294967295 { break; }
                j += 2;
                end++;
            }
            if j == first+1 || at(w,j) != "]" || at(w,j+1) != ":" { continue; }
            var p = site(owner,Pattern.LiteralRange,w,i+3,j+1);
            p.argument = w[first].text;
            p.limit = end as i64;
            probes.push(p);
            continue;
        }
        let comma = decimal_end(w,first);
        if comma < 0 || at(w,comma) != "," { continue; }
        let close = decimal_end(w,comma+1);
        if close < 0 || close+2 >= w.len || at(w,close) != "]" || at(w,close+1) != ":" ||
           w[close].end != w[close+1].start || w[close+2].tag == tok::comment ||
           !w[close+2].starts_statement || w[close+2].indent <= t.indent ||
           w[close].line != t.line || find(s,"squid_lint_pair_step") >= 0 { continue; }
        var p = site(owner,Pattern.LiteralPair,w,i+3,close+1);
        p.hoist = w[i+1].start;
        p.binder = w[i+1].text;
        p.indent = w[close+2].indent;
        p.argument = s[w[first].start..w[comma-1].end];
        p.second = s[w[comma+1].start..w[close-1].end];
        if p.argument != p.second { probes.push(p); }
    }
}

fn candidate(s: Text, all: const Word[:], decl: const Word[:], probes: Probe[>..]&, identity: i64&) {
    let w = if at(decl,0) == "pub" { decl[1..] } else { decl };
    var owner = Subject {"","","","",false};
    let start = subject(w,owner);
    if at(w,0) == "func" && w.len > 2 && w[1].tag == tok::identifier {
        literal_loops(s,Subject {w[1].text,"","","",true},w,probes);
    } else if start >= 0 && !owner.helper {
        literal_loops(s,owner,w,probes);
    }
    if start < 0 || (owner.storage.len > 0 && !one_of(owner.element,numeric_elements)) { return; }
    var body = -1;
    for t,i in w {
        if i < start || t.tag == tok::comment { continue; }
        if body < 0 && t.text == "=>" {
            body = i+1;
            if consumer(s,all,owner,w[body..],probes) ||
               zip_iteration(all,owner,w[body..],probes,identity) ||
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
