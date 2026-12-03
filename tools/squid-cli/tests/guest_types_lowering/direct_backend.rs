use super::helpers::{array, assert_call, assert_read, floats, instantiate, words};
use squid_cli::test_harness::{
    AbiValue::*, BuildOptions, GuestInstance, ProjectClient, repo_root, squidc_bin,
};
use std::sync::{
    Arc,
    atomic::{AtomicU32, Ordering::Relaxed},
};

fn build_fixture(fixture: &str) -> GuestInstance {
    let entry = repo_root()
        .join("compiler-goose/tests/fixtures/direct")
        .join(fixture);
    let mut compiler =
        ProjectClient::open_with_compiler(squidc_bin(), entry, BuildOptions::default()).unwrap();
    let built = compiler.build().unwrap();
    compiler.close().unwrap();
    instantiate(&built)
}

#[test]
fn global_array_pools_stay_readable_across_calls() {
    let mut guest = build_fixture("pools.sq");
    assert_call(&mut guest, "read", U32(0), U32(41));
    assert_call(&mut guest, "read", U32(2), U32(6));
    assert_call(&mut guest, "doubled", words([1, 2, 3]), words([2, 4, 6]));
    assert_call(&mut guest, "scaled", floats([0.5, 1.5, 2.0]), F32(4.0));
}

#[test]
fn exported_constants() {
    let mut guest = build_fixture("constants.sq");
    assert_read(&guest, "answer", U32(42));
    assert_read(&guest, "unit_match", U32(7));
    assert_read(&guest, "flag", Bool(true));
    assert_read(&guest, "half", F32(3.0));
    assert_call(&mut guest, "add", U32(2), U32(42));
}

#[test]
fn foreign_callbacks_exchange_packets() {
    let mut guest = build_fixture("host.sq");
    let calls = Arc::new(AtomicU32::new(0));
    let counter = calls.clone();
    let packet = guest
        .call_with_callback("main", move |packet| {
            counter.fetch_add(1, Relaxed);
            Ok(floats(array(packet).into_iter().map(|value| {
                let F32(value) = value else {
                    panic!("expected F32")
                };
                value * 2.0
            })))
        })
        .unwrap();
    assert_eq!(packet, floats([9.5, 3.0, 10.0]));
    assert_eq!(calls.load(Relaxed), 2);
    let result = guest
        .call_with_callback("scalar_host", |value| {
            let U32(value) = value else {
                panic!("expected U32")
            };
            Ok(U32(value + 1))
        })
        .unwrap();
    assert_eq!(result, U32(43));
}

macro_rules! fixture_tests {
    ($($test:ident: [$(($entry:literal, $arg:expr, $expected:expr)),+ $(,)?]),+ $(,)?) => {
        $(
            #[test]
            fn $test() {
                let mut guest = build_fixture(concat!(stringify!($test), ".sq"));
                for (entry, arg, expected) in [$(($entry, $arg, $expected)),+] {
                    assert_call(&mut guest, entry, arg, expected);
                }
            }
        )+
    };
}

fixture_tests! {
    calls: [
        ("answer", U32(40), U32(42)),
    ],
    data_and_control: [
        ("shape_area", U32(0), F32(12.0)),
        ("shape_area", U32(1), F32(12.0)),
        ("shape_area", U32(2), F32(0.0)),
        ("swapped", U32(3), U32(1003)),
        ("record_field", U32(4), U32(5)),
        ("maybe", U32(9), U32(18)),
        ("maybe", U32(2), U32(7)),
        ("generic", U32(3), F32(5.5)),
        ("factorial", U32(5), U32(120)),
        ("sum_to", U32(10), U32(38)),
        ("first_big", U32(20), U32(8)),
    ],
    storage: [
        ("sum_array", U32(10), U32(285)),
        ("fixed", U32(7), U32(49)),
        ("records", U32(5), U32(1002)),
        ("views", U32(1), U32(91)),
        ("copies", U32(9), U32(109)),
        ("generated", U32(5), U32(16)),
        ("returned", U32(3), U32(2003)),
    ],
    nested_updates: [
        ("run", U32(5), U32(609)),
    ],
    inferred_types: [
        ("run", U32(5), U32(7)),
        ("loopuse", U32(4), U32(9)),
    ],
    dispatch: [
        ("ids", U32(3), U32(1)),
        ("ids", U32(4), U32(0)),
        ("vec", F32(1.0), F32(79.0)),
    ],
    open_codec: [
        ("run", U32(5), U32(12)),
        ("written", U32(1), F32(3.0)),
    ],
    policy_record: [
        ("run", U32(5), U32(17)),
    ],
    boxed_records: [
        ("fields", U32(5), U32(138)),
        ("nested", U32(2), U32(69)),
        ("stored", U32(4), U32(87)),
        ("carried", U32(5), U32(105)),
        ("chosen", U32(7), U32(14)),
        ("chosen", U32(1), U32(1001)),
    ],
    view_calls: [
        ("run", U32(1), U32(25)),
        ("run", U32(0), U32(3)),
    ],
    comprehensions: [
        ("comp", U32(10), U32(45)),
        ("simple", U32(2), U32(15)),
        ("guarded", U32(2), U32(7)),
        ("from_view", U32(1), U32(9)),
        ("nested", U32(4), U32(4)),
    ],
    unused_stages: [
        ("top", U32(4), U32(5)),
        ("nested", U32(1), U32(7)),
    ],
    simd_lanes: [
        ("shuffled", F32(5.0), F32(6060.0)),
        ("swizzled", U32(9), U32(4329)),
        ("broadcast", U32(7), U32(28)),
        ("shifted", U32(65536), U32(65856)),
    ],
    generated_from_filter: [
        ("run", U32(4), U32(308)),
        ("run", U32(10), U32(508)),
    ],
    empty_literals: [
        ("empty_generic", U32(5), U32(5)),
        ("mixed", U32(3), U32(3)),
    ],
    shared_fields: [
        ("first", U32(5), U32(314)),
    ],
    generalized_values: [
        ("generalized", U32(41), U32(41)),
    ],
    captured_generalized: [
        ("captured", F32(2.5), F32(2.5)),
        ("nested_empty", U32(1), U32(3)),
    ],
    closures_in_data: [
        ("builder", U32(41), U32(42)),
        ("pair", U32(41), U32(41)),
    ],
    shared_field_update: [
        ("run", U32(0), U32(149)),
        ("run", U32(1), U32(249)),
    ],
    unused_generic_fields: [
        ("partial", U32(41), U32(2)),
    ],
    miscompiles: [
        ("lazy_and", Bool(false), Bool(false)),
        ("lazy_or", Bool(true), Bool(true)),
        ("alternatives", U32(38), U32(40)),
        ("alternatives", U32(1), U32(103)),
        ("positional", U32(7), F32(157.0)),
        ("grown", U32(7), U32(77)),
    ],
    recursive_data: [
        ("tree", U32(1), U32(100010)),
        ("chain", U32(10), U32(45)),
    ],
    nested_updates_indexed: [
        ("grid", U32(10), U32(20)),
        ("fields", U32(5), U32(22)),
    ],
    simd_conversions: [
        ("lanes", U32(9), U32(253)),
        ("signed", F32(-7.9), F32(-7170.0)),
    ],
    carried_owners: [
        ("plain", U32(10), U32(40)),
        ("callbacks", U32(0), U32(12)),
        ("stored", U32(5), U32(20)),
    ],
    providers: [
        ("nested", U32(1), U32(120)),
        ("counted", U32(1), U32(42082)),
        ("returned", U32(9), U32(799)),
        ("returned", U32(1), U32(2099)),
    ],
    generic_comprehensions: [
        ("annotated_count", U32(4), U32(3)),
        ("generic_count", U32(4), U32(3)),
        ("generic_view_count", U32(4), U32(3)),
    ],
    closures: [
        ("offset_twice", F32(2.0), F32(6.0)),
        ("partials", U32(1), U32(123)),
        ("composed", U32(4), U32(15)),
        ("counter", U32(10), U32(46)),
        ("moved", U32(7), U32(1705)),
        ("maybe_map", U32(21), U32(42)),
        ("ctor_value", U32(5), U32(5)),
    ],
}
