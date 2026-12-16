use super::helpers::{
    array, assert_call, assert_read, float_bits, floats, instantiate, reject, run, words,
};
use squid_cli::test_harness::{AbiValue::*, BuildOptions, ProjectClient, TempProject, squidc_bin};
use std::f64::consts::{FRAC_PI_2, PI};
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicU32, Ordering::Relaxed},
};

#[test]
fn scans_and_compaction_preserve_order_wrap_and_snapshots() {
    run(
        r##"
import * as array from "std/array"
io const scan = func (values: Array U32) => return array.prefix_sums values
io const filter = func (values: Array U32) => return array.filter (func x => return x % 2 == 0) values
io const filter_map = func (values: Array U32) => return
  array.filter_map (func x => return if x % 2 == 0 then $Just (x + 1) else $Nothing) values
io const indices = func (values: Array U32) => return array.indices (array.map (func x => return x % 2 == 0) values)
io const concat = func (values: Array U32) => return array.concat values values
io const flatten = func (values: Array U32) => return array.flatten
  #[{start: 0, count: 0}, {start: 0, count: values.length}, {start: values.length, count: 0},
    {start: 0, count: values.length}, {start: values.length, count: 0}] values
io const push = func (values: Array U32) => return array.push 42 values
io const staged = (array.prefix_sums (array.generate 1025 identity)).at 1024
io const staged_filter = (array.filter_map (func x => return if x == 1 then $Nothing else $Just x) #[1, 42]).at 0
io const snapshots = func () => return do:
  let input = #[1, 2, 3]
  let scan = array.prefix_sums input
  if scan.length > 0:
    scan[0] := 99
  let filtered = array.filter (func x => return true) input
  if filtered.length > 0:
    filtered[0] := 7
  break #[input[0], scan.at 0, filtered.at 0]
"##,
        |guest| {
            assert_read(guest, "staged", U32(524800));
            assert_read(guest, "staged_filter", U32(42));
            assert_call(guest, "snapshots", Unit, words([1, 99, 7]));
            for count in [0, 1, 2, 3, 31, 32, 33, 255, 256, 257, 8193] {
                let input: Vec<u32> = (0..count)
                    .map(|i| if i % 3 == 0 { u32::MAX } else { i })
                    .collect();
                let packet = words(input.iter().copied());
                let expected = input.iter().scan(0u32, |total, value| {
                    *total = total.wrapping_add(*value);
                    Some(*total)
                });
                assert_eq!(guest.call("scan", &packet).unwrap(), words(expected));
                let even = input.iter().copied().filter(|x| x % 2 == 0);
                assert_eq!(guest.call("filter", &packet).unwrap(), words(even.clone()));
                assert_eq!(
                    guest.call("filter_map", &packet).unwrap(),
                    words(even.map(|x| x + 1))
                );
                let indices = (0..count)
                    .zip(&input)
                    .filter_map(|(i, x)| (x % 2 == 0).then_some(i));
                assert_eq!(guest.call("indices", &packet).unwrap(), words(indices));
                for entry in ["concat", "flatten"] {
                    assert_eq!(
                        guest.call(entry, &packet).unwrap(),
                        words(input.iter().chain(&input).copied()),
                        "{entry}, count={count}"
                    );
                }
                assert_eq!(
                    guest.call("push", &packet).unwrap(),
                    words(input.iter().copied().chain([42]))
                );
                assert_eq!(packet, words(input));
            }
        },
    );
}

#[test]
fn array_filter_and_map_require_pure_callbacks() {
    for member in ["filter", "map"] {
        let source = r##"
import * as collection from "std/array"
io const run = func (host: U32 -> Bool ! {Foreign}) => return
  (collection.__MEMBER__ host #[1, 2]).length
"##
        .replace("__MEMBER__", member);
        reject(&source, "effect_mismatch");
    }
}

#[test]
fn pattern_branches_preserve_aliased_array_versions() {
    run(
        r##"
io const run = func (count: U32) => return do:
  let values: Array U32 = #[]
  let prior: Array U32 = #[]
  for i in 0..count:
    let before = values
    let candidate = if i % 2 == 0 then $Just i else $Nothing
    if let $Just value = candidate:
      values := #[...self, value]
    else:
      values := #[i, ...self]
    prior := before
  break prior
"##,
        |guest| {
            let mut current = Vec::new();
            let mut previous = Vec::new();
            for count in 0..40 {
                assert_call(guest, "run", U32(count), words(previous));
                previous = current.clone();
                if count % 2 == 0 {
                    current.push(count);
                } else {
                    current.insert(0, count);
                }
            }
        },
    );
}

#[test]
fn collection_wrapper_elimination_preserves_effects_and_captures() {
    run(
        r##"
const append = func item => return func items => return @array.append items item
io const order = func (host: U32 -> U32 ! {Foreign}) => return append (host 1) (do:
  use initial <- host 2
  break #[initial])
io const shared = func () => return do:
  let original = #[1, 2]
  let appended = append 3 original
  break #[original.length, appended.length, original[1]]
io const captured = func (count: U32) => return do:
  let callbacks: Array (Unit -> U32) = #[]
  for index in 0..count:
    callbacks := append (func () => return callbacks.length) callbacks
  break #[callback () | callback <- callbacks]
"##,
        |guest| {
            let calls = Arc::new(Mutex::new(Vec::new()));
            let log = calls.clone();
            let result = guest
                .call_with_callback("order", move |value| {
                    let U32(number) = value else {
                        panic!("expected U32")
                    };
                    log.lock().unwrap().push(number);
                    Ok(value)
                })
                .unwrap();
            assert_eq!(result, words([2, 1]));
            assert_eq!(*calls.lock().unwrap(), [1, 2]);
            assert_call(guest, "shared", Unit, words([2, 3, 2]));
            assert_call(guest, "captured", U32(20), words(0..20));
        },
    );
}

#[test]
fn retained_collection_wrappers_invalidate_after_append_becomes_prepend() {
    let directory = TempProject::new().unwrap();
    let declarations = r##"const append = func item => return func items => return @array.append items item
const build = func (count: U32) => return do:
  let values: Array U32 = #[]
  for index in 0..count:
    values := append index values
  break values
"##;
    let prepend = declarations.replace("@array.append", "@array.prepend");
    let entry = directory.write("main.sq", "").unwrap();
    directory.write("lib.sq", declarations).unwrap();
    let options = BuildOptions::default();
    let mut retained =
        ProjectClient::open_with_compiler(squidc_bin(), &entry, options.clone()).unwrap();
    for (source, offset, reversed) in [
        (declarations, 0, false),
        (declarations, 1, false),
        (declarations, 2, false),
        (&prepend, 0, true),
        (declarations, 0, false),
    ] {
        let main = r##"import * as lib from "./lib"
io const run = func (count: U32) => return lib.build (count + __OFFSET__)
"##
        .replace("__OFFSET__", &offset.to_string());
        retained.update("main.sq", &main);
        retained.update("lib.sq", source);
        let built = retained.build().unwrap();
        let mut guest = instantiate(&built);
        let mut expected: Vec<_> = (0..3 + offset).collect();
        if reversed {
            expected.reverse();
        }
        assert_call(&mut guest, "run", U32(3), words(expected));

        let mut fresh =
            ProjectClient::open_with_compiler(squidc_bin(), &entry, options.clone()).unwrap();
        fresh.update("main.sq", main);
        fresh.update("lib.sq", source);
        let rebuilt = fresh.build().unwrap();
        assert_eq!(built.wasm(), rebuilt.wasm());
        fresh.close().unwrap();
    }
    retained.close().unwrap();
}

#[test]
fn maybe_and_result_fallbacks_run_only_on_failure() {
    run(
        r##"
io const some = Maybe.unwrap_or_else (func () => return @panic "unused fallback") ($Just 42)
io const ok = Result.unwrap_or_else (func () => return @panic "unused fallback") ($Ok 42)
io const nothing = Maybe.unwrap_or_else (func () => return 42) $Nothing
io const error = Result.unwrap_or_else (func () => return 42) ($Err false)
io const success = func (host: Unit -> U32 ! {Foreign}) => return
  Result.unwrap_or_else (func () => return host ()) ($Ok 42)
io const failure = func (host: Unit -> U32 ! {Foreign}) => return
  Result.unwrap_or_else (func () => return host ()) ($Err false)
"##,
        |guest| {
            for name in ["some", "ok", "nothing", "error"] {
                assert_read(guest, name, U32(42));
            }
            let calls = Arc::new(AtomicU32::new(0));
            for (entry, expected, count) in [("success", 42, 0), ("failure", 21, 1)] {
                let counter = calls.clone();
                let result = guest
                    .call_with_callback(entry, move |arg| {
                        assert_eq!(arg, Unit);
                        counter.fetch_add(1, Relaxed);
                        Ok(U32(21))
                    })
                    .unwrap();
                assert_eq!(result, U32(expected));
                assert_eq!(calls.load(Relaxed), count);
            }
        },
    );
}

#[test]
fn f32_trig_boundaries_and_vector_interpolation() {
    run(
        r##"
import { Vec2, Vec3 } from "std/vector"
io const trig = func (value: F32) => return do:
  let (s, c) = sin_cos value
  break #[sin value, cos value, tan value, s, c]
io const vector = func (values: Array F32) => return do:
  if values.length >= 7:
    let a = $Vec3 { x: values[0], y: values[1], z: values[2] }
    let b = $Vec3 { x: values[3], y: values[4], z: values[5] }
    let v = lerp a b values[6]
    let w = lerp ($Vec2 { x: a.x, y: a.y }) ($Vec2 { x: b.x, y: b.y }) values[6]
    break #[v.x, v.y, v.z, w.x, w.y]
  break #[]
io const zero = func () => return do:
  let v = ($Vec3 { x: 0.0, y: 0.0, z: 0.0 }).normalized
  break #[v.x, v.y, v.z]
"##,
        |guest| {
            for input in [
                -8192.0,
                -1000.0,
                -PI,
                -1.0,
                0.0,
                1.0,
                FRAC_PI_2,
                PI,
                1000.0,
                8192.0,
                8193.0,
                -8193.0,
                1.0e20,
                -1.0e30,
                f64::from(f32::MAX),
                f64::from(f32::MIN),
            ] {
                let x = input as f32;
                let actual = array(guest.call("trig", F32(x)).unwrap());
                let [F32(sin), F32(cos), F32(tan), alias_sin, alias_cos] = actual.as_slice() else {
                    panic!("unexpected trig results: {actual:?}");
                };
                assert!((f64::from(*sin) - f64::from(x).sin()).abs() < 0.00002);
                assert!((f64::from(*cos) - f64::from(x).cos()).abs() < 0.00002);
                assert_eq!(sin.to_bits(), float_bits(alias_sin.clone()));
                assert_eq!(cos.to_bits(), float_bits(alias_cos.clone()));
                assert_eq!(tan.to_bits(), (sin / cos).to_bits());
            }
            for value in [f32::INFINITY, f32::NEG_INFINITY, f32::NAN] {
                let actual = array(guest.call("trig", F32(value)).unwrap());
                assert!(
                    actual
                        .into_iter()
                        .all(|value| matches!(value, F32(x) if x.is_nan()))
                );
            }
            for weight in [-1.0, 0.0, 0.125, 1.0, 2.0] {
                let input = [1.1, -2.2, 10000.0, 7.3, 4.4, -0.001, weight];
                let [x, y, z] = [0, 1, 2].map(|i| input[i] + (input[i + 3] - input[i]) * input[6]);
                assert_call(guest, "vector", floats(input), floats([x, y, z, x, y]));
            }
            assert_call(guest, "zero", Unit, floats([0.0; 3]));
        },
    );
}
