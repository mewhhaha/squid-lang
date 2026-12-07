// Storage identities belong to the compiler and never coerce ordinary arrays.
namespace squid_check_storage_types;
import check.types;
import parse.symbols;
import support.error;
import support.option;

import std;
type Kind = u32;
let ref: Kind = 22;
let view: Kind = 23;
let link: Kind = 24;
let shared: Kind = 25;
let sized_array: Kind = 26;
let packed: Kind = 27;
let seq: Kind = 28;
let bounded_index: Kind = 29;
let sized_view: Kind = 30;
let shaped_array: Kind = 31;
let int_domain: Kind = 32;
let str_domain: Kind = 33;
let domain_seg: Kind = 34;
let len_add: Kind = 35;
let len_sub: Kind = 36;
let len_mul: Kind = 37;
let len_div: Kind = 38;
let min_length_array: Kind = 39;
let zipped: Kind = 40;
let domain_word_base: u32 = 0x80000000;
let shape_binder_prefix: const u8[:] = "@storage.Shape.";
let length_literal_base: u32 = 0x10000000;
let length_literal_limit: u32 = 0x80000000;

struct Info { kind: Kind, element: squid_check_types::Id }

fn isLengthLiteral(unit: u32, declaration: u32) -> bool {
    return unit == 0xffffffff && declaration >= length_literal_base && declaration < length_literal_limit;
}
fn lengthLiteralValue(declaration: u32) -> u32 { return declaration - length_literal_base; }
fn parseLengthLiteral(spelling: const u8[:]) -> squid_support::Option<u32> {
    if !starts_with(spelling, "@storage.Len.") { return squid_support::Option<u32> { false, 0, .. }; }
    let digits = spelling[13..];
    if digits.len == 0 { return squid_support::Option<u32> { false, 0, .. }; }
    var value: u32 = 0;
    for ch in digits {
        if ch < '0' as u8 || ch > '9' as u8 { return squid_support::Option<u32> { false, 0, .. }; }
        let d = (ch - '0' as u8) as u32;
        if value > (0x6fffffff - d) / 10 { return squid_support::Option<u32> { false, 0, .. }; }
        value = value * 10 + d;
    }
    return squid_support::Option<u32> { true, value, .. };
}
fn makeLengthLiteral(store: squid_check_types::Store&, value: u32) -> squid_check_types::Id, squid_error::Error {
    return store.nominal(squid_check_types::NominalIdentity { 0xffffffff, length_literal_base + value, .. }, []);
}
// The namespace is distinct from nominal declarations and opaque-name IDs.
let scoped_length_base: u32 = 0x40000000;
fn isScopedLength(unit: u32, declaration: u32) -> bool {
    return unit != 0 && unit != 0xffffffff && (declaration & 0xc0000000) == scoped_length_base;
}
fn makeScopedLength(store: squid_check_types::Store&, unit: u32, scope: u32) -> squid_check_types::Id, squid_error::Error {
    if scope == 0 || scope >= scoped_length_base { return 0, squid_error::Error.type_limit; }
    return store.nominal(squid_check_types::NominalIdentity {unit, scoped_length_base | scope, ..}, []);
}
fn scopedLengthOccurs(store, id: squid_check_types::Id, unit: u32, scope: u32) -> bool {
    if id == 0 { return false; }
    var stack: u32[256] = [0; 256];
    var sp: i64 = 1;
    stack[0] = id;
    var steps: i64 = 0;
    while sp > 0 {
        sp--;
        let cur = stack[sp];
        if cur == 0 { continue; }
        steps++;
        if steps > 4096 { return true; }
        let node = store.node(cur);
        match node.tag {
            usage, array, forall, existential => {
                if sp >= 256 { return true; }
                stack[sp] = node.a; sp++;
            },
            function => {
                if sp + 2 > 256 { return true; }
                stack[sp] = node.a; sp++;
                stack[sp] = node.b; sp++;
            },
            product => {
                for field in store.list(squid_check_types::List {node.a, node.b, ..}) {
                    if sp >= 256 { return true; }
                    stack[sp] = field; sp++;
                }
            },
            record => {
                for index in 0..node.b {
                    if sp >= 256 { return true; }
                    stack[sp] = store.recordField(node,index).ty; sp++;
                }
            },
            nominal, projection => {
                if node.a == unit && node.b == (scoped_length_base | scope) { return true; }
                for child in store.nominalArguments(node) {
                    if sp >= 256 { return true; }
                    stack[sp] = child; sp++;
                }
            },
            _ => {},
        }
    }
    return false;
}
fn arity(kind: Kind) -> u32 {
    if hasLength(kind) || kind == shaped_array || kind == min_length_array || kind == zipped || (kind >= len_add && kind <= len_div) { return 2; }
    return 1;
}
fn isSized(kind: Kind) -> bool { return kind == sized_array; }
fn isMinArray(kind: Kind) -> bool { return kind == min_length_array; }
fn isLenOp(unit: u32, declaration: u32) -> bool { return unit == 0xffffffff && declaration >= len_add && declaration <= len_div; }
fn isFixedOrShaped(kind: Kind) -> bool { return kind == sized_array || kind == shaped_array; }
fn hasLength(kind: Kind) -> bool { return isSized(kind) || kind == sized_view; }
fn isView(kind: Kind) -> bool { return kind == view || kind == sized_view; }

fn named(spelling: const u8[:]) -> squid_support::Option<Kind> {
    var text = spelling;
    if starts_with(text, "@storage.") { text = text[9..]; }
    if text == "Ref" { return squid_support::Option<Kind> { true, ref , ..}; }
    if text == "View" { return squid_support::Option<Kind> { true, view , ..}; }
    if text == "Link" { return squid_support::Option<Kind> { true, link , ..}; }
    if text == "Shared" { return squid_support::Option<Kind> { true, shared , ..}; }
    if text == "SizedView" { return squid_support::some(sized_view); }
    if spelling == "@storage.ShapedArray" { return squid_support::some(shaped_array); }
    if text == "SizedArray" { return squid_support::Option<Kind> { true, sized_array , ..}; }
    if text == "MinArray" { return squid_support::some(min_length_array); }
    if text == "Packed" { return squid_support::Option<Kind> { true, packed , ..}; }
    if text == "Zipped" { return squid_support::some(zipped); }
    if text == "Index" { return squid_support::some(bounded_index); }
    if text == "Seq" { return squid_support::Option<Kind> { true, seq , ..}; }
    return squid_support::Option<Kind> { false, 0 , ..};
}
fn name(kind: Kind) -> const u8[:] {
    match kind {
        22 => { return "Ref"; },
        23 => { return "View"; },
        24 => { return "Link"; },
        25 => { return "Shared"; },
        26 => { return "SizedArray"; },
        27 => { return "Packed"; },
        28 => { return "Seq"; },
        29 => { return "Index"; },
        30 => { return "SizedView"; },
        31 => { return "ShapedArray"; },
        35 => { return "LenAdd"; },
        36 => { return "LenSub"; },
        37 => { return "LenMul"; },
        38 => { return "LenDiv"; },
        39 => { return "MinArray"; },
        40 => { return "Zipped"; },
        _ => { assert(false); return ""; },
    }
}
fn identity(unit: u32, declaration: u32) -> squid_support::Option<Kind> {
    if unit == 0xffffffff && ((declaration >= ref && declaration <= shaped_array) || declaration == min_length_array || declaration == zipped) {
        return squid_support::Option<Kind> { true, declaration , ..};
    }
    return squid_support::Option<Kind> { false, 0 , ..};
}
fn productMembers(store, id: squid_check_types::Id) -> squid_check_types::List {
    let node = store.node(id);
    if node.tag != squid_check_types::Tag.product { return squid_check_types::List {}; }
    return squid_check_types::List { start: node.a, len: node.b, .. };
}
fn make(store: squid_check_types::Store&, kind: Kind, element: squid_check_types::Id) -> squid_check_types::Id, squid_error::Error {
    return store.nominal(squid_check_types::NominalIdentity { 0xffffffff, kind , ..}, [element]);
}
fn makeSized(store: squid_check_types::Store&, kind: Kind, length: squid_check_types::Id, element: squid_check_types::Id) -> squid_check_types::Id, squid_error::Error {
    return store.nominal(squid_check_types::NominalIdentity { 0xffffffff, kind , ..}, [length, element]);
}
fn info(store, id: squid_check_types::Id) -> squid_support::Option<Info> {
    let node = store.node(id);
    if node.tag != squid_check_types::Tag.nominal { return squid_support::Option<Info> { false, default<Info>() , ..}; }
    let kind = identity(node.a, node.b);
    if !kind.present { return squid_support::Option<Info> { false, default<Info>() , ..}; }
    let arguments = store.nominalArguments(node);
    if arity(kind.value) == 2 {
        if arguments.len != 2 { return squid_support::Option<Info> { false, default<Info>() , ..}; }
        return squid_support::Option<Info> { true, Info { kind.value, arguments[1] , ..} , ..};
    }
    if arguments.len != 1 { return squid_support::Option<Info> { false, default<Info>() , ..}; }
    return squid_support::Option<Info> { true, Info { kind.value, arguments[0] , ..} , ..};
}
fn lengthOf(store, id: squid_check_types::Id) -> squid_support::Option<squid_check_types::Id> {
    let node = store.node(id);
    if node.tag != squid_check_types::Tag.nominal { return squid_support::Option<squid_check_types::Id> { false, 0 , ..}; }
    let kind = identity(node.a, node.b);
    if !kind.present || !hasLength(kind.value) { return squid_support::Option<squid_check_types::Id> { false, 0 , ..}; }
    let arguments = store.nominalArguments(node);
    if arguments.len != 2 { return squid_support::Option<squid_check_types::Id> { false, 0 , ..}; }
    return squid_support::Option<squid_check_types::Id> { true, arguments[0] , ..};
}
fn indexLength(store, id: squid_check_types::Id) -> squid_support::Option<squid_check_types::Id> {
    let value = info(store, id);
    if value.present && value.value.kind == bounded_index { return squid_support::some(value.value.element); }
    return squid_support::none<squid_check_types::Id>();
}
// Host inputs contain raw words and cannot mint a validated index.
fn hasIndexProof(store, id: squid_check_types::Id) -> bool {
    if id == 0 { return false; }
    var stack: u32[256] = [0; 256];
    var sp: i64 = 1;
    stack[0] = id;
    var steps: i64 = 0;
    while sp > 0 {
        sp--;
        let cur = stack[sp];
        if cur == 0 { continue; }
        steps++;
        if steps > 4096 { return true; }
        let ty = store.node(cur);
        match ty.tag {
            usage, array, forall, existential => {
                if sp >= 256 { return true; }
                stack[sp] = ty.a; sp++;
            },
            function => {
                if sp + 2 > 256 { return true; }
                stack[sp] = ty.a; sp++;
                stack[sp] = ty.b; sp++;
            },
            nominal => {
                if indexLength(store, cur).present { return true; }
                for child in store.nominalArguments(ty) {
                    if sp >= 256 { return true; }
                    stack[sp] = child; sp++;
                }
            },
            _ => {},
        }
    }
    return false;
}
fn sharedInner(store, id: squid_check_types::Id) -> squid_support::Option<squid_check_types::Id> {
    let value = info(store, id);
    if value.present && value.value.kind == shared {
        return squid_support::Option<squid_check_types::Id> { true, value.value.element , ..};
    }
    return squid_support::Option<squid_check_types::Id> { false, 0 , ..};
}
fn isShared(store, id: squid_check_types::Id) -> bool { return sharedInner(store, id).present; }
fn unwrapShared(store, id: squid_check_types::Id) -> squid_check_types::Id {
    let inner = sharedInner(store, id);
    if inner.present { return inner.value; }
    return id;
}
fn minLengthOf(store, raw_id: squid_check_types::Id) -> squid_support::Option<u32> {
    if raw_id == 0 { return squid_support::none<u32>(); }
    var id = raw_id;
    let rn = store.node(id);
    if rn.tag == squid_check_types::Tag.usage { id = rn.a; }
    id = unwrapShared(store, id);
    let node = store.node(id);
    if node.tag != squid_check_types::Tag.nominal || node.a != 0xffffffff { return squid_support::none<u32>(); }
    let args = store.nominalArguments(node);
    if args.len != 2 { return squid_support::none<u32>(); }
    if node.b == min_length_array {
        let ln = store.node(args[0]);
        if ln.tag == squid_check_types::Tag.nominal && isLengthLiteral(ln.a, ln.b) {
            return squid_support::some(lengthLiteralValue(ln.b));
        }
        return squid_support::none<u32>();
    }
    if node.b == sized_array || node.b == sized_view {
        return lengthExprMinValue(store, args[0], 0);
    }
    return squid_support::none<u32>();
}
recursive fn lengthExprMinValue(store, id: squid_check_types::Id, depth: i64) -> squid_support::Option<u32> {
    if id == 0 || depth >= 16 { return squid_support::none<u32>(); }
    let n = store.node(id);
    if n.tag != squid_check_types::Tag.nominal || n.a != 0xffffffff { return squid_support::none<u32>(); }
    if isLengthLiteral(n.a, n.b) { return squid_support::some(lengthLiteralValue(n.b)); }
    if n.b == int_domain {
        let s = intDomainSingleton(store, id);
        if s.present && s.value < ((length_literal_limit - length_literal_base) as u64) {
            return squid_support::some(s.value as u32);
        }
        return squid_support::none<u32>();
    }
    if n.b == len_add {
        let args = store.nominalArguments(n);
        if args.len == 2 {
            let la = lengthExprMinValue(store, args[0], depth + 1);
            let lb = lengthExprMinValue(store, args[1], depth + 1);
            let va: u64 = if la.present { la.value as u64 } else { 0 };
            let vb: u64 = if lb.present { lb.value as u64 } else { 0 };
            let total = va + vb;
            if total > 0 && total <= 0x6fffffff { return squid_support::some(total as u32); }
        }
    }
    return squid_support::none<u32>();
}
fn normalizeLengthArg(store: squid_check_types::Store&, id: squid_check_types::Id) -> squid_check_types::Id, squid_error::Error {
    if id == 0 { return 0, squid_error::Error.none; }
    let s = intDomainSingleton(store, id);
    if s.present && s.value < ((length_literal_limit - length_literal_base) as u64) {
        return makeLengthLiteral(store, s.value as u32);
    }
    return id, squid_error::Error.none;
}
fn makeLengthOp(store: squid_check_types::Store&, op_kind: Kind, raw_lhs: squid_check_types::Id, raw_rhs: squid_check_types::Id) -> squid_check_types::Id, squid_error::Error {
    let lhs, e1 = normalizeLengthArg(store, raw_lhs);
    if e1 != squid_error::Error.none { return 0, e1; }
    let rhs, e2 = normalizeLengthArg(store, raw_rhs);
    if e2 != squid_error::Error.none { return 0, e2; }
    return store.nominal(squid_check_types::NominalIdentity { 0xffffffff, op_kind, .. }, [lhs, rhs]);
}
fn arrayElement(store, id: squid_check_types::Id) -> squid_support::Option<squid_check_types::Id> {
    let node = store.node(id);
    if node.tag == squid_check_types::Tag.array { return squid_support::Option<squid_check_types::Id> { true, node.a , ..}; }
    let value = info(store, id);
    if value.present && (isFixedOrShaped(value.value.kind) || value.value.kind == min_length_array) {
        return squid_support::Option<squid_check_types::Id> { true, value.value.element , ..};
    }
    return squid_support::Option<squid_check_types::Id> { false, 0 , ..};
}
fn isArray(store, id: squid_check_types::Id) -> bool { return arrayElement(store, id).present; }
fn readableElement(store, id: squid_check_types::Id) -> squid_support::Option<squid_check_types::Id> {
    let element = arrayElement(store, id);
    if element.present { return element; }
    let value = info(store, id);
    if value.present && isView(value.value.kind) { return squid_support::Option<squid_check_types::Id> { true, value.value.element , ..}; }
    if value.present && value.value.kind == shared {
        let inner = arrayElement(store, value.value.element);
        if inner.present { return inner; }
    }
    return squid_support::Option<squid_check_types::Id> { false, 0 , ..};
}


fn packedElement(store, id: squid_check_types::Id) -> squid_support::Option<squid_check_types::Id> {
    let value = info(store, id);
    if value.present && value.value.kind == packed {
        return squid_support::Option<squid_check_types::Id> { true, value.value.element , ..};
    }
    if value.present && value.value.kind == shared {
        let inner = info(store, value.value.element);
        if inner.present && inner.value.kind == packed {
            return squid_support::Option<squid_check_types::Id> { true, inner.value.element , ..};
        }
    }
    return squid_support::Option<squid_check_types::Id> { false, 0 , ..};
}
fn isPacked(store, id: squid_check_types::Id) -> bool { return packedElement(store, id).present; }
fn isOwnedPacked(store, id: squid_check_types::Id) -> bool {
    let value = info(store, id);
    return value.present && value.value.kind == packed;
}
fn ownedPackedElement(store, id: squid_check_types::Id) -> squid_support::Option<squid_check_types::Id> {
    let value = info(store, id);
    if value.present && value.value.kind == packed {
        return squid_support::Option<squid_check_types::Id> { true, value.value.element , ..};
    }
    return squid_support::Option<squid_check_types::Id> { false, 0 , ..};
}
fn seqElement(store, id: squid_check_types::Id) -> squid_support::Option<squid_check_types::Id> {
    let value = info(store, id);
    if value.present && value.value.kind == seq {
        return squid_support::Option<squid_check_types::Id> { true, value.value.element , ..};
    }
    if value.present && value.value.kind == shared {
        let inner = info(store, value.value.element);
        if inner.present && inner.value.kind == seq {
            return squid_support::Option<squid_check_types::Id> { true, inner.value.element , ..};
        }
    }
    return squid_support::Option<squid_check_types::Id> { false, 0 , ..};
}
fn isSeq(store, id: squid_check_types::Id) -> bool { return seqElement(store, id).present; }
fn isOwnedSeq(store, id: squid_check_types::Id) -> bool {
    let value = info(store, id);
    return value.present && value.value.kind == seq;
}
fn ownedSeqElement(store, id: squid_check_types::Id) -> squid_support::Option<squid_check_types::Id> {
    let value = info(store, id);
    if value.present && value.value.kind == seq {
        return squid_support::Option<squid_check_types::Id> { true, value.value.element , ..};
    }
    return squid_support::Option<squid_check_types::Id> { false, 0 , ..};
}
fn indexReadableElement(store, id: squid_check_types::Id) -> squid_support::Option<squid_check_types::Id> {
    let element = readableElement(store, id);
    if element.present { return element; }
    return seqElement(store, id);
}
fn indexWritableElement(store, id: squid_check_types::Id) -> squid_support::Option<squid_check_types::Id> {
    let element = arrayElement(store, id);
    if element.present { return element; }
    return ownedSeqElement(store, id);
}
fn inPlaceLoopElement(store, id: squid_check_types::Id) -> squid_support::Option<squid_check_types::Id> {
    let element = indexWritableElement(store, id);
    if element.present { return element; }
    return ownedPackedElement(store, id);
}
fn iterableElement(store, id: squid_check_types::Id) -> squid_support::Option<squid_check_types::Id> {
    let element = readableElement(store, id);
    if element.present { return element; }
    let packed_elem = packedElement(store, id);
    if packed_elem.present { return packed_elem; }
    return seqElement(store, id);
}

fn loopElement(store, id: squid_check_types::Id) -> squid_support::Option<squid_check_types::Id> {
    let shape = info(store, id);
    if shape.present && shape.value.kind == zipped { return squid_support::some(shape.value.element); }
    return iterableElement(store, id);
}


// A collection obligation carries its access mode in the existing signature
// slot. The marker survives scheme instantiation and project transport.
let iteration: u32 = 0;       // Absent signature.
let indexed_read: u32 = 1;    // Built-in Unit type ID.
let indexed_write: u32 = 2;   // Built-in Bool type ID.

fn collectionElement(store, id: squid_check_types::Id, mode: u32) -> squid_support::Option<squid_check_types::Id> {
    if mode == indexed_write { return indexWritableElement(store, id); }
    if mode == indexed_read { return indexReadableElement(store, id); }
    return iterableElement(store, id);
}

// --- Literal union & constant integer range domains ---
// Encoded as builtin Nominals with `unit == 0xffffffff` so they survive
// scheme instantiation, Core lowering, and `.sqdep` serialization unchanged.

struct IntSeg { lo: u64, hi: u64 }

fn isDomainWord(unit: u32, declaration: u32) -> bool {
    return unit == 0xffffffff && declaration >= domain_word_base;
}
fn isIntDomain(store, id: squid_check_types::Id) -> bool {
    if id == 0 { return false; }
    let node = store.node(id);
    return node.tag == squid_check_types::Tag.nominal && node.a == 0xffffffff && node.b == int_domain;
}
fn isStrDomain(store, id: squid_check_types::Id) -> bool {
    if id == 0 { return false; }
    let node = store.node(id);
    return node.tag == squid_check_types::Tag.nominal && node.a == 0xffffffff && node.b == str_domain;
}
fn isDomain(store, id: squid_check_types::Id) -> bool {
    return isIntDomain(store, id) || isStrDomain(store, id);
}
fn isSignedScalar(ty: squid_check_types::Id) -> bool {
    return ty == squid_check_types::i8_type || ty == squid_check_types::i16_type || ty == squid_check_types::i32_type || ty == squid_check_types::i64_type;
}
fn intDomainCarrier(store, id: squid_check_types::Id) -> squid_check_types::Id {
    if !isIntDomain(store, id) { return 0; }
    let args = store.nominalArguments(store.node(id));
    if args.len < 2 { return 0; }
    return args[0];
}
fn unwrapDomainCarrier(store, id: squid_check_types::Id) -> squid_check_types::Id {
    let c = intDomainCarrier(store, id);
    if c != 0 { return c; }
    return id;
}
fn strDomainRecord(store, id: squid_check_types::Id) -> squid_check_types::Id {
    if !isStrDomain(store, id) { return 0; }
    let args = store.nominalArguments(store.node(id));
    if args.len != 1 { return 0; }
    return args[0];
}

fn valLeMixed(a: u64, a_signed: bool, b: u64, b_signed: bool) -> bool {
    if !a_signed && !b_signed { return a <= b; }
    if a_signed && b_signed { return (a as! i64) <= (b as! i64); }
    if a_signed && !b_signed { return (a as! i64) < 0 || a <= b; }
    return (b as! i64) >= 0 && a <= b;
}
fn valLtMixed(a: u64, a_signed: bool, b: u64, b_signed: bool) -> bool {
    if !a_signed && !b_signed { return a < b; }
    if a_signed && b_signed { return (a as! i64) < (b as! i64); }
    if a_signed && !b_signed { return (a as! i64) < 0 || a < b; }
    return (b as! i64) >= 0 && a < b;
}
fn segAdjacent(a_hi: u64, b_lo: u64, signed: bool) -> bool {
    if signed {
        let ah = a_hi as! i64;
        let bl = b_lo as! i64;
        if bl <= ah { return true; }
        return ah < 0x7fffffffffffffff && ah + 1 >= bl;
    }
    if b_lo <= a_hi { return true; }
    return a_hi < 0xffffffffffffffff && a_hi + 1 >= b_lo;
}

fn makeDomainWord(store: squid_check_types::Store&, word: u32) -> squid_check_types::Id, squid_error::Error {
    return store.nominal(squid_check_types::NominalIdentity { 0xffffffff, domain_word_base | (word & 0x7fffffff), .. }, []);
}
fn readDomainWord(store, id: squid_check_types::Id) -> u32 {
    let n = store.node(id);
    if n.tag == squid_check_types::Tag.nominal && n.a == 0xffffffff && n.b >= domain_word_base {
        return n.b & 0x7fffffff;
    }
    return 0;
}
fn encodeSeg(store: squid_check_types::Store&, seg: IntSeg) -> squid_check_types::Id, squid_error::Error {
    if seg.lo <= 0x3fffffff && seg.hi <= 0x3fffffff {
        let a0, e0 = makeDomainWord(store, seg.lo as u32); if e0 != squid_error::Error.none { return 0, e0; }
        let a1, e1 = makeDomainWord(store, seg.hi as u32); if e1 != squid_error::Error.none { return 0, e1; }
        return store.nominal(squid_check_types::NominalIdentity { 0xffffffff, domain_seg, .. }, [a0, a1]);
    }
    let l0, e0 = makeDomainWord(store, (seg.lo & 0x3fffffff) as u32); if e0 != squid_error::Error.none { return 0, e0; }
    let l1, e1 = makeDomainWord(store, ((seg.lo >> 30) & 0x3fffffff) as u32); if e1 != squid_error::Error.none { return 0, e1; }
    let l2, e2 = makeDomainWord(store, ((seg.lo >> 60) & 0xf) as u32); if e2 != squid_error::Error.none { return 0, e2; }
    let h0, e3 = makeDomainWord(store, (seg.hi & 0x3fffffff) as u32); if e3 != squid_error::Error.none { return 0, e3; }
    let h1, e4 = makeDomainWord(store, ((seg.hi >> 30) & 0x3fffffff) as u32); if e4 != squid_error::Error.none { return 0, e4; }
    let h2, e5 = makeDomainWord(store, ((seg.hi >> 60) & 0xf) as u32); if e5 != squid_error::Error.none { return 0, e5; }
    return store.nominal(squid_check_types::NominalIdentity { 0xffffffff, domain_seg, .. }, [l0, l1, l2, h0, h1, h2]);
}
fn decodeSeg(store, id: squid_check_types::Id) -> IntSeg, bool {
    let n = store.node(id);
    if n.tag != squid_check_types::Tag.nominal || n.a != 0xffffffff || n.b != domain_seg {
        return IntSeg { 0, 0 }, false;
    }
    let args = store.nominalArguments(n);
    if args.len == 2 {
        return IntSeg { readDomainWord(store, args[0]) as u64, readDomainWord(store, args[1]) as u64 }, true;
    }
    if args.len == 6 {
        let lo = (readDomainWord(store, args[0]) as u64) |
                 ((readDomainWord(store, args[1]) as u64) << 30) |
                 ((readDomainWord(store, args[2]) as u64) << 60);
        let hi = (readDomainWord(store, args[3]) as u64) |
                 ((readDomainWord(store, args[4]) as u64) << 30) |
                 ((readDomainWord(store, args[5]) as u64) << 60);
        return IntSeg { lo, hi }, true;
    }
    return IntSeg { 0, 0 }, false;
}
fn intDomainSingleton(store, id: squid_check_types::Id) -> squid_support::Option<u64> {
    if !isIntDomain(store, id) { return squid_support::none<u64>(); }
    let args = store.nominalArguments(store.node(id));
    if args.len != 2 { return squid_support::none<u64>(); }
    let carrier = args[0];
    let seg, ok = decodeSeg(store, args[1]);
    if !ok || seg.lo != seg.hi { return squid_support::none<u64>(); }
    if isSignedScalar(carrier) && (seg.lo as i64) < 0 { return squid_support::none<u64>(); }
    return squid_support::some(seg.lo);
}

fn makeIntDomain(store: squid_check_types::Store&, carrier: squid_check_types::Id, raw_segs: const IntSeg[:]) -> squid_check_types::Id, squid_error::Error {
    if raw_segs.len == 0 { return carrier, squid_error::Error.none; }
    let signed = isSignedScalar(carrier);
    var work: IntSeg[32] = [IntSeg { 0, 0 }; 32];
    var n: i64 = 0;
    for s in raw_segs {
        if n < 32 { work[n] = s; n++; }
        else {
            // Coalesce into bounding interval if too many segments
            if valLtMixed(s.lo, signed, work[0].lo, signed) { work[0].lo = s.lo; }
            if valLtMixed(work[n - 1].hi, signed, s.hi, signed) { work[n - 1].hi = s.hi; }
        }
    }
    // Insertion sort by lo
    for i in 1..n {
        let key = work[i];
        var j = i;
        while j > 0 && valLtMixed(key.lo, signed, work[j - 1].lo, signed) {
            work[j] = work[j - 1];
            j--;
        }
        work[j] = key;
    }
    // Merge overlapping/adjacent segments
    var merged: IntSeg[32] = [IntSeg { 0, 0 }; 32];
    var m: i64 = 0;
    for i in 0..n {
        let cur = work[i];
        if m == 0 {
            merged[0] = cur; m = 1;
        } else if segAdjacent(merged[m - 1].hi, cur.lo, signed) {
            if valLtMixed(merged[m - 1].hi, signed, cur.hi, signed) { merged[m - 1].hi = cur.hi; }
        } else {
            merged[m] = cur; m++;
        }
    }
    if m > 16 {
        // Collapse to single bounding interval to keep domain types tiny
        merged[0] = IntSeg { merged[0].lo, merged[m - 1].hi };
        m = 1;
    }
    var args: squid_check_types::Id[17] = [0; 17];
    args[0] = carrier;
    for i in 0..m {
        let sid, serr = encodeSeg(store, merged[i]);
        if serr != squid_error::Error.none { return 0, serr; }
        args[i + 1] = sid;
    }
    return store.nominal(squid_check_types::NominalIdentity { 0xffffffff, int_domain, .. }, args[..m + 1]);
}

fn readIntDomain(store, id: squid_check_types::Id, out: IntSeg[:]) -> bool, squid_check_types::Id, i64, bool {
    if !isIntDomain(store, id) { return false, 0, 0, false; }
    let args = store.nominalArguments(store.node(id));
    if args.len < 2 { return false, 0, 0, false; }
    let carrier = args[0];
    let signed = isSignedScalar(carrier);
    var count: i64 = 0;
    for i in 1..args.len {
        let seg, ok = decodeSeg(store, args[i]);
        if !ok { return false, 0, 0, false; }
        if count < out.len { out[count] = seg; count++; }
    }
    return count > 0, carrier, count, signed;
}

fn intDomainBounds(store, id: squid_check_types::Id) -> bool, squid_check_types::Id, u64, u64, bool {
    var segs: IntSeg[16] = [IntSeg { 0, 0 }; 16];
    let ok, carrier, n, signed = readIntDomain(store, id, segs[..]);
    if !ok || n == 0 { return false, 0, 0, 0, false; }
    return true, carrier, segs[0].lo, segs[n - 1].hi, signed;
}

fn intDomainContains(store, id: squid_check_types::Id, magnitude: u64, negative: bool) -> bool {
    var segs: IntSeg[16] = [IntSeg { 0, 0 }; 16];
    let ok, _, n, signed = readIntDomain(store, id, segs[..]);
    if !ok { return false; }
    if negative && !signed { return false; }
    let val_u: u64 = if negative { 0 - magnitude } else { magnitude };
    if negative && (val_u as! i64) > 0 { return false; } // magnitude > 2^63
    if !negative && signed && magnitude > 0x7fffffffffffffff { return false; }
    for i in 0..n {
        if valLeMixed(segs[i].lo, signed, val_u, signed) && valLeMixed(val_u, signed, segs[i].hi, signed) {
            return true;
        }
    }
    return false;
}

fn scalarRange(ty: squid_check_types::Id) -> bool, u64, u64, bool {
    match ty {
        squid_check_types::u8_type => { return true, 0, 255, false; },
        squid_check_types::i8_type => { return true, ((-128 as i64) as! u64), 127, true; },
        squid_check_types::u16_type => { return true, 0, 65535, false; },
        squid_check_types::i16_type => { return true, ((-32768 as i64) as! u64), 32767, true; },
        squid_check_types::u32_type => { return true, 0, 0xffffffff, false; },
        squid_check_types::i32_type => { return true, ((-2147483648 as i64) as! u64), 0x7fffffff, true; },
        squid_check_types::u64_type => { return true, 0, 0xffffffffffffffff, false; },
        squid_check_types::i64_type => { return true, 0x8000000000000000, 0x7fffffffffffffff, true; },
        _ => { return false, 0, 0, false; },
    }
}

fn intDomainFitsScalar(store, dom_id: squid_check_types::Id, target_ty: squid_check_types::Id) -> bool {
    let ok_t, t_lo, t_hi, t_signed = scalarRange(target_ty);
    if !ok_t { return false; }
    let ok_d, _, d_lo, d_hi, d_signed = intDomainBounds(store, dom_id);
    if !ok_d { return false; }
    return valLeMixed(t_lo, t_signed, d_lo, d_signed) && valLeMixed(d_hi, d_signed, t_hi, t_signed);
}

fn intDomainSubset(store, sub_id: squid_check_types::Id, sup_id: squid_check_types::Id) -> bool {
    var sub_segs: IntSeg[16] = [IntSeg { 0, 0 }; 16];
    var sup_segs: IntSeg[16] = [IntSeg { 0, 0 }; 16];
    let ok_a, _, na, sa = readIntDomain(store, sub_id, sub_segs[..]);
    let ok_b, _, nb, sb = readIntDomain(store, sup_id, sup_segs[..]);
    if !ok_a || !ok_b { return false; }
    var j: i64 = 0;
    for i in 0..na {
        while j < nb && valLtMixed(sup_segs[j].hi, sb, sub_segs[i].lo, sa) { j++; }
        if j >= nb { return false; }
        if !valLeMixed(sup_segs[j].lo, sb, sub_segs[i].lo, sa) ||
           !valLeMixed(sub_segs[i].hi, sa, sup_segs[j].hi, sb) {
            return false;
        }
    }
    return true;
}

fn unionIntDomains(store: squid_check_types::Store&, a_id: squid_check_types::Id, b_id: squid_check_types::Id) -> squid_check_types::Id, squid_error::Error {
    var sa_segs: IntSeg[16] = [IntSeg { 0, 0 }; 16];
    var sb_segs: IntSeg[16] = [IntSeg { 0, 0 }; 16];
    let oka, ca, na, sgn_a = readIntDomain(store, a_id, sa_segs[..]);
    let okb, cb, nb, sgn_b = readIntDomain(store, b_id, sb_segs[..]);
    if !oka || !okb { return 0, squid_error::Error.type_mismatch; }
    // Pick widest common carrier
    var carrier = ca;
    if ca != cb {
        if sgn_a || sgn_b {
            carrier = if ca == squid_check_types::i64_type || cb == squid_check_types::i64_type ||
                         ca == squid_check_types::u32_type || cb == squid_check_types::u32_type ||
                         ca == squid_check_types::u64_type || cb == squid_check_types::u64_type {
                squid_check_types::i64_type
            } else { squid_check_types::i32_type };
            if intDomainFitsScalar(store, a_id, squid_check_types::i32_type) && intDomainFitsScalar(store, b_id, squid_check_types::i32_type) {
                carrier = squid_check_types::i32_type;
            }
        } else {
            if ca == squid_check_types::u64_type || cb == squid_check_types::u64_type { carrier = squid_check_types::u64_type; }
            else if ca == squid_check_types::u32_type || cb == squid_check_types::u32_type { carrier = squid_check_types::u32_type; }
            else if ca == squid_check_types::u16_type || cb == squid_check_types::u16_type { carrier = squid_check_types::u16_type; }
            else { carrier = squid_check_types::u8_type; }
        }
    }
    var both: IntSeg[32] = [IntSeg { 0, 0 }; 32];
    var k: i64 = 0;
    for i in 0..na { if k < 32 { both[k] = sa_segs[i]; k++; } }
    for i in 0..nb { if k < 32 { both[k] = sb_segs[i]; k++; } }
    return makeIntDomain(store, carrier, both[..k]);
}

fn strDomainIndex(store, id: squid_check_types::Id, sym: u32) -> i64 {
    let rec_id = strDomainRecord(store, id);
    if rec_id == 0 { return -1; }
    let rec = store.node(rec_id);
    if rec.tag != squid_check_types::Tag.record { return -1; }
    for i in 0..rec.b {
        if store.recordField(rec, i).name == sym { return i as i64; }
    }
    return -1;
}

fn strDomainSubset(store, sub_id: squid_check_types::Id, sup_id: squid_check_types::Id) -> bool {
    let sub_rec_id = strDomainRecord(store, sub_id);
    if sub_rec_id == 0 || !isStrDomain(store, sup_id) { return false; }
    let sub_rec = store.node(sub_rec_id);
    if sub_rec.tag != squid_check_types::Tag.record { return false; }
    for i in 0..sub_rec.b {
        if strDomainIndex(store, sup_id, store.recordField(sub_rec, i).name) < 0 { return false; }
    }
    return true;
}

fn strLt(a: const u8[:], b: const u8[:]) -> bool {
    let n = if a.len < b.len { a.len } else { b.len };
    for i in 0..n {
        if a[i] != b[i] { return a[i] < b[i]; }
    }
    return a.len < b.len;
}

fn makeStrDomain(store: squid_check_types::Store&, pool: const squid_parse_symbols::Pool&, raw_syms: const u32[:]) -> squid_check_types::Id, squid_error::Error {
    if raw_syms.len == 0 { return 0, squid_error::Error.type_mismatch; }
    var syms: u32[>..] = [];
    for s in raw_syms {
        var dup = false;
        for prev in syms { if prev == s { dup = true; break; } }
        if !dup { syms.push(s); }
    }
    // Insertion sort lexicographically by string spelling for cross-module canonical tag order
    for i in 1..syms.len {
        let key = syms[i];
        let key_s = pool.get(key);
        var j = i;
        while j > 0 && strLt(key_s, pool.get(syms[j - 1])) {
            syms[j] = syms[j - 1];
            j--;
        }
        syms[j] = key;
    }
    var fields: squid_check_types::Field[>..] = [];
    for s in syms {
        fields.push(squid_check_types::Field { name: s, ty: squid_check_types::unit, .. });
    }
    let rec, rerr = store.record(fields);
    if rerr != squid_error::Error.none { return 0, rerr; }
    return store.nominal(squid_check_types::NominalIdentity { 0xffffffff, str_domain, .. }, [rec]);
}

fn unionStrDomains(store: squid_check_types::Store&, pool: const squid_parse_symbols::Pool&, a_id: squid_check_types::Id, b_id: squid_check_types::Id) -> squid_check_types::Id, squid_error::Error {
    let ra = strDomainRecord(store, a_id);
    let rb = strDomainRecord(store, b_id);
    if ra == 0 || rb == 0 { return 0, squid_error::Error.type_mismatch; }
    let na = store.node(ra);
    let nb = store.node(rb);
    if na.tag != squid_check_types::Tag.record || nb.tag != squid_check_types::Tag.record { return 0, squid_error::Error.type_mismatch; }
    var syms: u32[>..] = [];
    for i in 0..na.b { syms.push(store.recordField(na, i).name); }
    for i in 0..nb.b { syms.push(store.recordField(nb, i).name); }
    return makeStrDomain(store, pool, syms);
}

fn subtractIntSegs(segs: IntSeg[:], n: i64, cut_lo: u64, cut_hi: u64, signed: bool) -> i64 {
    var out: IntSeg[32] = [IntSeg { 0, 0 }; 32];
    var m: i64 = 0;
    for i in 0..n {
        let s = segs[i];
        if valLtMixed(s.hi, signed, cut_lo, signed) || valLtMixed(cut_hi, signed, s.lo, signed) {
            if m < 32 { out[m] = s; m++; }
            continue;
        }
        // Left remainder: [s.lo, cut_lo - 1] if s.lo < cut_lo
        if valLtMixed(s.lo, signed, cut_lo, signed) {
            let left_hi: u64 = if signed { ((cut_lo as! i64) - 1) as! u64 } else { cut_lo - 1 };
            if m < 32 { out[m] = IntSeg { s.lo, left_hi }; m++; }
        }
        // Right remainder: [cut_hi + 1, s.hi] if cut_hi < s.hi
        if valLtMixed(cut_hi, signed, s.hi, signed) {
            let right_lo: u64 = if signed { ((cut_hi as! i64) + 1) as! u64 } else { cut_hi + 1 };
            if m < 32 { out[m] = IntSeg { right_lo, s.hi }; m++; }
        }
    }
    let lim = if m < segs.len { m } else { segs.len };
    for i in 0..lim { segs[i] = out[i]; }
    return lim;
}

fn isTextType(store, id: squid_check_types::Id) -> bool {
    let n = store.node(id);
    return n.tag == squid_check_types::Tag.array && n.a == squid_check_types::u32_type;
}
