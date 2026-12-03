use super::helpers::{Trace, as_f32, as_u32, assert_f32, floats, reject, run_session, words};
use squid_cli::test_harness::AbiValue::{Array, U32};
use squid_cli::wasm_abi::GuestError;
use std::fmt::Write;

fn rolling_windows(counts: &[usize]) {
    let mut guest = run_session(
        r#"
import * as rolling from "std/rolling"
const add = func (left: U32) => return func (right: U32) => return @u32.add left right
const inverse = func (value: U32) => return @u32.sub 0 value
io const sequential = func (input: Array U32) => return #[x | x <- rolling.fold add 0 (input.at 0) (@array.slice input 1 (@u32.sub (@array.length input) 1))]
io const monoid = func (input: Array U32) => return #[x | x <- rolling.monoid add 0 (input.at 0) (@array.slice input 1 (@u32.sub (@array.length input) 1))]
io const group = func (input: Array U32) => return #[x | x <- rolling.group add inverse 0 (input.at 0) (@array.slice input 1 (@u32.sub (@array.length input) 1))]
"#,
    );
    for &count in counts {
        let values = (0..count)
            .map(|i| (i as u32).wrapping_neg())
            .collect::<Vec<_>>();
        for width in [1, 2, 3, 31, 257, count.max(1), count + 1, u32::MAX as usize] {
            let expected = words(
                values
                    .windows(width)
                    .map(|window| window.iter().copied().fold(0, u32::wrapping_add)),
            );
            let input = words([width as u32].into_iter().chain(values.iter().copied()));
            for name in ["sequential", "monoid", "group"] {
                assert_eq!(
                    guest.call(name, &input).unwrap(),
                    expected,
                    "{name}:{count}:{width}"
                );
            }
        }
    }
    for name in ["sequential", "monoid", "group"] {
        guest.call_expect_trap(name, words([0, 1, 2]));
        assert_eq!(
            guest.call(name, words([2, u32::MAX, 2, 3])).unwrap(),
            words([1, 5])
        );
    }
}

#[test]
fn complete_windows_and_u32_wrapping() {
    rolling_windows(&[0, 1, 2, 3, 31, 63, 257]);
}

#[test]
#[ignore = "Direct backend does not release rolling stream storage per step at 4,096 elements"]
fn complete_windows_over_4096_values() {
    rolling_windows(&[4096]);
}

#[test]
fn cursor_forks_reference_summaries_and_noncommutative_groups() {
    let mut guest = run_session(
        r#"
import * as rolling from "std/rolling"
const add = func (left: U32) => return func (right: U32) => return @u32.add left right
const image = func (p: {a: U32, b: U32, c: U32}) => return func (index: U32) => return case index of
  0 => p.a
  1 => p.b
  _ => p.c
const combine = func (left: {a: U32, b: U32, c: U32}) => return func (right: {a: U32, b: U32, c: U32}) => return {a: image left right.a, b: image left right.b, c: image left right.c}
const inverse = func (p: {a: U32, b: U32, c: U32}) => return do:
  let a = 0
  let b = 0
  let c = 0
  for index in 0..3:
    let value = image p index
    if @u32.eq value 0:
      a := index
    if @u32.eq value 1:
      b := index
    if @u32.eq value 2:
      c := index
  break {a, b, c}
const permutation = func (index: U32) => return case @u32.rem index 6 of
  0 => {a: 0, b: 1, c: 2}
  1 => {a: 1, b: 0, c: 2}
  2 => {a: 2, b: 1, c: 0}
  3 => {a: 0, b: 2, c: 1}
  4 => {a: 1, b: 2, c: 0}
  _ => {a: 2, b: 0, c: 1}
const code = func value => return @u32.add (@u32.add (@u32.mul value.a 9) (@u32.mul value.b 3)) value.c
io const monoid = func (width: U32) => return #[code value | value <- rolling.monoid combine {a: 0, b: 1, c: 2} width (@array.generate 257 permutation)]
io const group = func (width: U32) => return #[code value | value <- rolling.group combine inverse {a: 0, b: 1, c: 2} width (@array.generate 257 permutation)]
io const forks = func (width: U32) => return do:
  let original = rolling.monoid add 0 width (@array.generate 32 (func index => return index))
  use first <- original.next
  let $Some (a, rest) = first else:
    break #[]
  let saved = rest
  use second <- rest.next
  let $Some (b, next) = second else:
    break #[]
  let pressure = @array.fill 8192 99
  use repeated <- saved.next
  let $Some (again, _) = repeated else:
    break #[]
  use third <- next.next
  let $Some (c, _) = third else:
    break #[]
  break #[a, b, again, c]
io const references = func (count: U32) => return do:
  let values = @array.generate count (func index => return #[index])
  let windows = rolling.monoid (func (left: Array U32) => return func (right: Array U32) => return @array.concat left right) #[] 3 values
  break #[@u32.add (@u32.add (window.at 0) (window.at 1)) (window.at 2) | window <- windows]
"#,
    );
    let permutations = [
        [0, 1, 2],
        [1, 0, 2],
        [2, 1, 0],
        [0, 2, 1],
        [1, 2, 0],
        [2, 0, 1],
    ];
    for width in [1, 2, 3, 31, 63, 257, 258] {
        let expected = words((0..258_usize.saturating_sub(width)).map(|start| {
            let mut value = [0, 1, 2];
            for index in start..start + width {
                value = permutations[index % 6].map(|index| value[index]);
            }
            9 * value[0] + 3 * value[1] + value[2]
        }));
        for name in ["monoid", "group"] {
            assert_eq!(
                guest.call(name, U32(width as u32)).unwrap(),
                expected,
                "{name}:{width}"
            );
        }
    }
    for width in [1, 2, 3, 7, 29] {
        let first = width * (width - 1) / 2;
        assert_eq!(
            guest.call("forks", U32(width)).unwrap(),
            words([first, first + width, first + width, first + 2 * width])
        );
    }
    for count in [0_u32, 1, 2, 3, 63, 257] {
        assert_eq!(
            guest.call("references", U32(count)).unwrap(),
            words((0..count.saturating_sub(2)).map(|i| 3 * i + 3))
        );
    }
}

#[test]
fn ordered_f32_windows_keep_scalar_rounding_and_signed_zero() {
    let mut guest = run_session(
        r#"
import * as rolling from "std/rolling"
const add = func (left: F32) => return func (right: F32) => return @f32.add left right
io const run = func (input: Array F32) => return #[x | x <- rolling.fold add (input.at 1) (@f32.to_u32 (input.at 0)) (@array.slice input 2 (@u32.sub (@array.length input) 2))]
"#,
    );
    for values in [
        &[16777216.0, 1.0, -16777216.0, 3.0][..],
        &[-0.0, 0.0, -0.0],
        &[f32::INFINITY, f32::NEG_INFINITY, f32::NAN, 1.0],
        &[1e-45, -1e-45, 2e-45],
    ] {
        for width in 1..=5 {
            let input = floats(
                [width as f32, -0.0]
                    .into_iter()
                    .chain(values.iter().copied()),
            );
            let Array(actual) = guest.call("run", input).unwrap() else {
                panic!("expected F32 array")
            };
            let expected = values
                .windows(width)
                .map(|win| win.iter().fold(-0.0, |total, &v| total + v));
            assert_eq!(actual.len(), expected.len());
            for (actual, expected) in actual.into_iter().zip(expected) {
                assert_f32(as_f32(actual), expected);
            }
        }
    }
}

#[test]
fn input_and_reducer_effects_keep_pull_order_without_prefetch() {
    let mut source = String::from(
        r#"
import * as rolling from "std/rolling"
type Input is data = $Input {index: U32, count: U32, pull: U32 -> U32 ! {Foreign}}
const Input.iter = func (cursor: Input) => return do:
  use cursor.pull 777
  break cursor
const Input.next = func (cursor: Input) => return do:
  use value <- cursor.pull cursor.index
  if @u32.eq cursor.index cursor.count:
    break $Nothing
  break $Some (value, $Input {index: @u32.add cursor.index 1, count: cursor.count, pull: cursor.pull})
const take_collect = func (limit: U32) -> values => return do:
  use cursor <- values.iter
  let out: Array U32 = #[]
  for _ in 0..limit:
    use step <- cursor.next
    let $Some (value, rest) = step else:
      break
    out := @array.append self value
    cursor := rest
  break out
const add = func (left: U32) => return func (right: U32) => return @u32.add left right
const inverse = func (value: U32) => return @u32.sub 0 value
const sequential = func (host: U32 -> U32 ! {Foreign}) => return func (width: U32) => return func (count: U32) => return func (limit: U32) => return do:
  let values = $Input {index: 0, count, pull: host}
  let step = func total => return func value => return do:
    use observed <- host (@u32.add value 100)
    break @u32.add total (@u32.sub observed 100)
  break take_collect limit (rolling.fold step 0 width values)
const monoid = func (host: U32 -> U32 ! {Foreign}) => return func (width: U32) => return func (count: U32) => return func (limit: U32) => return take_collect limit (rolling.monoid add 0 width ($Input {index: 0, count, pull: host}))
const group = func (host: U32 -> U32 ! {Foreign}) => return func (width: U32) => return func (count: U32) => return func (limit: U32) => return take_collect limit (rolling.group add inverse 0 width ($Input {index: 0, count, pull: host}))
"#,
    );
    let names = ["sequential", "monoid", "group"];
    for name in names {
        for (case, width, count, take) in [
            ("none", 3, 9, 0),
            ("short", 3, 2, 9),
            ("two", 3, 9, 2),
            ("invalid", 0, 9, 0),
        ] {
            writeln!(source, "io const {name}_{case} = func (host: U32 -> U32 ! {{Foreign}}) => return {name} host {width} {count} {take}").unwrap();
        }
    }
    let mut guest = run_session(&source);
    let seen = Trace::default();
    let trace = seen.clone();
    let host = move |value| {
        let value = as_u32(value);
        trace.push(value);
        Ok(U32(value))
    };
    for name in names {
        let two_trace: &[u32] = if name == "sequential" {
            &[777, 0, 1, 2, 100, 101, 102, 3, 101, 102, 103]
        } else {
            &[777, 0, 1, 2, 3]
        };
        for (case, output, expected) in [
            ("none", &[][..], &[777][..]),
            ("short", &[][..], &[777, 0, 1, 2]),
            ("two", &[3, 6], two_trace),
        ] {
            assert_eq!(
                guest
                    .call_with_callback(&format!("{name}_{case}"), host.clone())
                    .unwrap(),
                words(output.iter().copied())
            );
            assert_eq!(seen.take(), expected, "{name}_{case}");
        }
        assert!(matches!(
            guest.call_with_callback(&format!("{name}_invalid"), host.clone()),
            Err(GuestError::Trap { .. })
        ));
        assert!(seen.take().is_empty());
    }
}

// The JSPI duplicate used the same callback sequence, rejection and retry.
#[test]
fn reference_windows_survive_host_rejection_and_retry() {
    let mut guest = run_session(
        r#"
import * as rolling from "std/rolling"
type Input is data = $Input {index: U32, pull: U32 -> U32 ! {Foreign}}
const Input.iter = func (cursor: Input) => return cursor
const Input.next = func (cursor: Input) => return do:
  use value <- cursor.pull cursor.index
  break $Some (#[value], $Input {index: @u32.add cursor.index 1, pull: cursor.pull})
const combine = func (left: Array U32) => return func (right: Array U32) => return @array.concat left right
io const run = func (host: U32 -> U32 ! {Foreign}) => return do:
  let cursor = rolling.monoid combine #[] 3 ($Input {index: 0, pull: host})
  let out: Array U32 = #[]
  for _ in 0..2:
    use step <- cursor.next
    let $Some (window, rest) = step else:
      break
    out := @array.append self (@u32.add (@u32.add (window.at 0) (window.at 1)) (window.at 2))
    cursor := rest
  break out
"#,
    );
    let seen = Trace::default();
    for fail in [true, false] {
        let trace = seen.clone();
        let result = guest.call_with_callback("run", move |value| {
            let value = as_u32(value);
            trace.push(value);
            if fail && value == 3 {
                return Err(GuestError::Runtime("rolling pull rejected".into()));
            }
            Ok(U32(value))
        });
        if fail {
            assert!(
                matches!(result, Err(GuestError::Runtime(message)) if message.contains("rolling pull rejected"))
            );
        } else {
            assert_eq!(result.unwrap(), words([3, 6]));
        }
        assert_eq!(seen.take(), [0, 1, 2, 3]);
    }
}

#[test]
fn fast_callbacks_require_closed_pure_arrows() {
    for operation in [
        r#"rolling.monoid (func left => return func right => return host (@u32.add left right)) 0"#,
        r#"rolling.group (func left => return func right => return host (@u32.add left right)) (func value => return @u32.sub 0 value) 0"#,
        r#"rolling.group (func left => return func right => return @u32.add left right) (func value => return host value) 0"#,
    ] {
        reject(
            &format!(
                r#"
import * as rolling from "std/rolling"
io const run = func (host: U32 -> U32 ! {{Foreign}}) => return #[x | x <- {operation} 3 (@array.generate 9 (func i => return i))]
"#
            ),
            "effect_mismatch",
        );
    }
}
