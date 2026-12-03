use super::helpers::*;
use squid_cli::test_harness::{GuestInstance, HostImports};
use squid_cli::wasm_abi::{
    GuestValue, ParamType, ResultType, ScalarType, ValueType, WtimeGuest, WtimeInstance,
};
use std::sync::{Arc, Mutex};

const SOURCE: &str = include_str!("../../../../benchmarks/language/process_replay.sq");

fn process_step(guest: &WtimeGuest, instance: &mut WtimeInstance, step: &str, input: u32) -> u32 {
    let reply = instance
        .invoke_abi(guest, step, &GuestValue::U32(input))
        .unwrap();
    let GuestValue::U32(reply) = reply else {
        panic!("expected a U32 reply")
    };
    reply
}

fn apply_tick(guest: &mut GuestInstance, world: u32, frame: &[u32]) -> u32 {
    let result = guest
        .call(
            "apply_tick",
            words(std::iter::once(world).chain(frame.iter().copied())),
        )
        .unwrap();
    let U32(result) = result else {
        panic!("expected application world")
    };
    assert_eq!(
        result,
        frame.iter().fold(world, |acc, &value| acc
            .wrapping_mul(33)
            .wrapping_add(value))
    );
    result
}

#[test]
fn process_admissions_and_replies_replay_at_application_ticks() {
    let result = build(SOURCE);
    let mut app = guest(&result);
    assert_eq!(app.abi().unwrap().version, 8);
    let sections = app.custom_sections("squid:processes").unwrap();
    assert_eq!(sections.len(), 1);
    let mut manifest = Reader(sections[0]);
    assert_eq!(manifest.leb(), 1);
    let transport = manifest.leb();
    assert!(transport >= 8 && transport % 4 == 0);
    assert_eq!(manifest.leb(), 4);
    let u32_type = ValueType::Scalar(ScalarType::U32);
    let mut exports = Vec::new();
    for name in ["planner", "costly", "bad_init", "bad_step"] {
        assert_eq!(manifest.name(), name);
        let init = app.guest.function(manifest.name()).unwrap();
        let step = app.guest.function(manifest.name()).unwrap();
        for _ in 0..3 {
            assert_word_schema(&mut manifest, 1);
        }
        assert_eq!(init.parameter, ParamType::Value(u32_type));
        assert_eq!(
            init.result,
            ResultType::Value(ValueType::Scalar(ScalarType::Unit))
        );
        assert_eq!(step.parameter, ParamType::Value(u32_type));
        assert_eq!(step.result, ResultType::Value(u32_type));
        exports.push((init.name.clone(), step.name.clone()));
    }
    assert!(manifest.0.is_empty());
    let (init, step) = &exports[0];

    check(&mut app, "local", U32(4), U32(4));
    check(&mut app, "local", U32(5), U32(0));
    let admissions = Arc::new(Mutex::new(Vec::new()));
    let recorded = Arc::clone(&admissions);
    let packet = |seed| words([seed, 112, 108, 97, 110, 110, 101, 114]);
    let endpoints = app
        .call_with_callback("live", move |input| {
            let mut recorded = recorded.lock().unwrap();
            let (seed, endpoint) = [(10, 1), (100, 2), (500, 0)][recorded.len()];
            assert_eq!(input, packet(seed));
            recorded.push((input, endpoint));
            Ok(U32(endpoint))
        })
        .unwrap();
    assert_eq!(endpoints, words([1, 2, 0]));
    let admission_frame = [1, 2, 0, 0];
    let admitted_world = apply_tick(&mut app, 1000, &admission_frame);

    // Each admitted process owns a separate Wasm instance and receives its
    // scalar config and commands over the ABI.
    let mut a = app.guest.instantiate(&HostImports::default()).unwrap();
    let mut b = app.guest.instantiate(&HostImports::default()).unwrap();
    for (instance, seed) in [(&mut a, 10), (&mut b, 100)] {
        let initialized = instance
            .invoke_abi(&app.guest, init, &GuestValue::U32(seed))
            .unwrap();
        assert!(matches!(initialized, GuestValue::Unit));
    }
    let reply_a = process_step(&app.guest, &mut a, step, 1);
    let reply_b = process_step(&app.guest, &mut b, step, 7);
    assert_eq!([reply_a, reply_b], [11, 107]);
    // The second process's reply is applied first.
    let reply_frame = [0, reply_b, reply_a];
    let reply_world = apply_tick(&mut app, admitted_world, &reply_frame);
    let reply_a_next = process_step(&app.guest, &mut a, step, 2);
    assert_eq!(reply_a_next, 13);
    let next_frame = [reply_a_next];
    let next_world = apply_tick(&mut app, reply_world, &next_frame);

    let mut replay = guest(&result);
    let admissions = Arc::try_unwrap(admissions).unwrap().into_inner().unwrap();
    let count = admissions.len();
    let replay_cursor = Arc::new(Mutex::new(0));
    let cursor = Arc::clone(&replay_cursor);
    let replay_endpoints = replay
        .call_with_callback("live", move |input| {
            let mut cursor = cursor.lock().unwrap();
            let (expected, endpoint) = &admissions[*cursor];
            assert_eq!(&input, expected);
            *cursor += 1;
            Ok(U32(*endpoint))
        })
        .unwrap();
    assert_eq!(*replay_cursor.lock().unwrap(), count);
    assert_eq!(replay_endpoints, endpoints);
    let mut world = 1000;
    for (frame, expected) in [
        (admission_frame.as_slice(), admitted_world),
        (reply_frame.as_slice(), reply_world),
        (next_frame.as_slice(), next_world),
    ] {
        world = apply_tick(&mut replay, world, frame);
        assert_eq!(world, expected);
    }
}
