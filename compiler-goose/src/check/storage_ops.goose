// Storage operations remain explicit through Core and ownership planning.
namespace squid_check_storage_ops;
namespace ops = squid_check_storage_ops;
namespace err = squid_error;
namespace opt = squid_support;
import support.error;
import support.option;
import support.structural_adapters;

import support.structural;
import std;
enum Op { ref, at, link, view, load, length, read, push, pop, truncate, copy, share, with_capacity, reserve, extend, push_front, pop_front, insert, remove, reverse, split, concat, slice, repeat, ramp, from_frozen, index, indices, with_indices, index_value, push_sized, pop_sized, zip, zip_length, zip_step, unzip, map_tuple, sequence, full_view, zeroize, suffix_view, zip_start, swap, replace_at }
fn formsView(op: Op) -> bool {
    return op == Op.view || op == Op.full_view || op == Op.suffix_view;
}
fn lookupBare(name: const u8[:]) -> opt::Option<Op> {
    if name == "zip" { return opt::some(Op.zip); }
    if name == "unzip" { return opt::some(Op.unzip); }
    if name == "map_tuple" { return opt::some(Op.map_tuple); }
    if name == "sequence" { return opt::some(Op.sequence); }
    return opt::none<Op>();
}
fn lookup(name: const u8[:]) -> opt::Option<Op> {
    if name == "@copy" { return opt::some(Op.copy); }
    if name == "@freeze" { return opt::some(Op.share); }
    if name == "@crypto.zeroize" { return opt::some(Op.zeroize); }
    if !starts_with(name, "@storage.") { return opt::Option<Op> { false, Op.ref , ..}; }
    let tail = name[9..];
    if tail == "ref" { return opt::Option<Op> { true, Op.ref , ..}; }
    if tail == "at" { return opt::Option<Op> { true, Op.at , ..}; }
    if tail == "link" { return opt::Option<Op> { true, Op.link , ..}; }
    if tail == "suffix_view" { return opt::some(Op.suffix_view); }
    if tail == "full_view" { return opt::some(Op.full_view); }
    if tail == "view" { return opt::Option<Op> { true, Op.view , ..}; }
    if tail == "load" { return opt::Option<Op> { true, Op.load , ..}; }
    if tail == "with_indices" { return opt::some(Op.with_indices); }
    if tail == "indices" { return opt::some(Op.indices); }
    if tail == "index_value" { return opt::some(Op.index_value); }
    if tail == "index" { return opt::some(Op.index); }
    if tail == "zip" { return opt::some(Op.zip); }
    if tail == "zip_length" { return opt::some(Op.zip_length); }
    if tail == "zip_start" { return opt::some(Op.zip_start); }
    if tail == "zip_step" { return opt::some(Op.zip_step); }
    if tail == "unzip" { return opt::some(Op.unzip); }
    if tail == "map_tuple" { return opt::some(Op.map_tuple); }
    if tail == "sequence" { return opt::some(Op.sequence); }
    if tail == "length" { return opt::Option<Op> { true, Op.length , ..}; }
    if tail == "read" { return opt::Option<Op> { true, Op.read , ..}; }
    if tail == "push" { return opt::Option<Op> { true, Op.push , ..}; }
    if tail == "push_sized" { return opt::Option<Op> { true, Op.push_sized , ..}; }
    if tail == "pop" { return opt::Option<Op> { true, Op.pop , ..}; }
    if tail == "pop_sized" { return opt::Option<Op> { true, Op.pop_sized , ..}; }
    if tail == "truncate" { return opt::Option<Op> { true, Op.truncate , ..}; }
    if tail == "share" { return opt::Option<Op> { true, Op.share , ..}; }
    if tail == "with_capacity" { return opt::Option<Op> { true, Op.with_capacity , ..}; }
    if tail == "reserve" { return opt::Option<Op> { true, Op.reserve , ..}; }
    if tail == "extend" { return opt::Option<Op> { true, Op.extend , ..}; }
    if tail == "push_front" { return opt::Option<Op> { true, Op.push_front , ..}; }
    if tail == "pop_front" { return opt::Option<Op> { true, Op.pop_front , ..}; }
    if tail == "insert" { return opt::Option<Op> { true, Op.insert , ..}; }
    if tail == "remove" { return opt::Option<Op> { true, Op.remove , ..}; }
    if tail == "reverse" { return opt::Option<Op> { true, Op.reverse , ..}; }
    if tail == "split" { return opt::Option<Op> { true, Op.split , ..}; }
    if tail == "concat" { return opt::Option<Op> { true, Op.concat , ..}; }
    if tail == "slice" { return opt::Option<Op> { true, Op.slice , ..}; }
    if tail == "repeat" { return opt::Option<Op> { true, Op.repeat , ..}; }
    if tail == "ramp" { return opt::Option<Op> { true, Op.ramp , ..}; }
    if tail == "from_frozen" { return opt::Option<Op> { true, Op.from_frozen , ..}; }
    if tail == "swap" { return opt::some(Op.swap); }
    if tail == "replace_at" { return opt::some(Op.replace_at); }
    return opt::Option<Op> { false, Op.ref , ..};
}
fn arity(op: Op) -> u32 {
    match op {
        zip, unzip, sequence, zip_length, zip_start, zip_step, ref, full_view, load, length, pop, pop_sized, copy, share, zeroize, with_capacity, pop_front, reverse, from_frozen, indices, index_value => { return 1; },
        suffix_view, map_tuple, at, link, read, push, push_sized, truncate, reserve, extend, push_front, remove, split, concat, repeat, index, with_indices => { return 2; },
        view, insert, slice, ramp, swap, replace_at => { return 3; },
    }
}
fn mutates(op: Op) -> bool {
    match op { push, pop, truncate, reserve, extend, push_front, pop_front, insert, remove, swap => { return true; }, _ => { return false; }, }
}
fn writes(op: Op) -> bool {
    return mutates(op) || op == Op.push_sized || op == Op.pop_sized || op == Op.share || op == Op.replace_at;
}

fn opCode(value: Op) -> u32 {
    match value {
        ref => { return 0; },
        at => { return 1; },
        link => { return 2; },
        view => { return 3; },
        load => { return 4; },
        length => { return 5; },
        read => { return 6; },
        push => { return 7; },
        pop => { return 8; },
        truncate => { return 9; },
        reserve => { return 10; },
        copy => { return 11; },
        extend => { return 12; },
        share => { return 13; },
        with_capacity => { return 14; },
        push_front => { return 15; },
        pop_front => { return 16; },
        insert => { return 17; },
        remove => { return 18; },
        reverse => { return 19; },
        split => { return 20; },
        concat => { return 21; },
        slice => { return 22; },
        repeat => { return 23; },
        ramp => { return 24; },
        from_frozen => { return 25; },
        index => { return 26; },
        indices => { return 27; },
        with_indices => { return 28; },
        index_value => { return 29; },
        push_sized => { return 30; },
        pop_sized => { return 31; },
        zip => { return 32; },
        zip_length => { return 33; },
        unzip => { return 35; },
        map_tuple => { return 36; },
        sequence => { return 38; },
        full_view => { return 39; },
        zip_step => { return 34; },
        zeroize => { return 40; },
        suffix_view => { return 41; },
        zip_start => { return 42; },
        swap => { return 43; },
        replace_at => { return 44; },
    }
}
fn opFromCode(code: u32) -> Op, err::Error {
    match code {
        0 => { return Op.ref, err::Error.none; },
        1 => { return Op.at, err::Error.none; },
        2 => { return Op.link, err::Error.none; },
        3 => { return Op.view, err::Error.none; },
        4 => { return Op.load, err::Error.none; },
        5 => { return Op.length, err::Error.none; },
        6 => { return Op.read, err::Error.none; },
        7 => { return Op.push, err::Error.none; },
        8 => { return Op.pop, err::Error.none; },
        9 => { return Op.truncate, err::Error.none; },
        10 => { return Op.reserve, err::Error.none; },
        11 => { return Op.copy, err::Error.none; },
        12 => { return Op.extend, err::Error.none; },
        13 => { return Op.share, err::Error.none; },
        14 => { return Op.with_capacity, err::Error.none; },
        15 => { return Op.push_front, err::Error.none; },
        16 => { return Op.pop_front, err::Error.none; },
        17 => { return Op.insert, err::Error.none; },
        18 => { return Op.remove, err::Error.none; },
        19 => { return Op.reverse, err::Error.none; },
        20 => { return Op.split, err::Error.none; },
        21 => { return Op.concat, err::Error.none; },
        22 => { return Op.slice, err::Error.none; },
        23 => { return Op.repeat, err::Error.none; },
        24 => { return Op.ramp, err::Error.none; },
        25 => { return Op.from_frozen, err::Error.none; },
        26 => { return Op.index, err::Error.none; },
        27 => { return Op.indices, err::Error.none; },
        28 => { return Op.with_indices, err::Error.none; },
        29 => { return Op.index_value, err::Error.none; },
        30 => { return Op.push_sized, err::Error.none; },
        31 => { return Op.pop_sized, err::Error.none; },
        32 => { return Op.zip, err::Error.none; },
        33 => { return Op.zip_length, err::Error.none; },
        35 => { return Op.unzip, err::Error.none; },
        36 => { return Op.map_tuple, err::Error.none; },
        38 => { return Op.sequence, err::Error.none; },
        39 => { return Op.full_view, err::Error.none; },
        34 => { return Op.zip_step, err::Error.none; },
        40 => { return Op.zeroize, err::Error.none; },
        41 => { return Op.suffix_view, err::Error.none; },
        42 => { return Op.zip_start, err::Error.none; },
        43 => { return Op.swap, err::Error.none; },
        44 => { return Op.replace_at, err::Error.none; },
        _ => { return Op.ref, err::Error.invalid_artifact; },
    }
}

fn squid_structural::equal(left: ops::Op, right: ops::Op) -> bool { return left == right; }
fn squid_check_storage_ops::squidStructuralHash<S>(value: ops::Op,sink: S&) { squid_structural::hash(sink, ops::opCode(value) as! u32); }
