use super::helpers::{Trace, as_u32, reject, run_session, words};
use squid_cli::test_harness::AbiValue::{U32, Unit};

#[test]
fn trees_preserve_range_folds_updates_and_concatenation() {
    let mut guest = run_session(
        r#"
import * as summary from "std/summary"
const add = func (left: U32) => return func (right: U32) => return @u32.add left right
const range = func (start: U32) -> (end: U32) => return @array.generate (@u32.sub end start) (func i => return @u32.add start i)
io const queries = func (count: U32) => return do:
  let tree = summary.build add 0 (range 0 count)
  break #[summary.query add 0 start length tree | start <- range 0 (@u32.add count 1), length <- range 0 (@u32.add (@u32.sub count start) 1)]
io const values = func (count: U32) => return do:
  let tree = summary.build add 0 (range 0 count)
  break #[summary.get index tree | index <- range 0 count]
io const updates = func (count: U32) => return do:
  let original = summary.build add 0 (range 0 count)
  let changed = original
  for index in 0..count:
    changed := summary.set add index (@u32.add index 1000) self
  let pressure = @array.fill 8192 99
  break #[summary.query add 0 0 count original, summary.query add 0 0 count changed, summary.length changed]
io const concatenate = func (count: U32) => return do:
  let tree = summary.build add 0 #[]
  for index in 0..count:
    let leaf = summary.build add 0 #[index]
    tree := summary.concat add self leaf
  break #[summary.query add 0 0 count tree, summary.length tree]
io const bounds = func (input: Array U32) => return summary.query add 0 (input.at 0) (input.at 1) (summary.build add 0 (range 0 3))
io const get = func (index: U32) => return summary.get index (summary.build add 0 (range 0 3))
io const set = func (index: U32) => return summary.length (summary.set add index 99 (summary.build add 0 (range 0 3)))
"#,
    );
    for count in [0_u32, 1, 2, 3, 31, 63, 257] {
        let expected = (0..=count).flat_map(|start| {
            (0..=count - start)
                .map(move |length| (length * (2 * start + length).saturating_sub(1)) / 2)
        });
        assert_eq!(guest.call("queries", U32(count)).unwrap(), words(expected));
        assert_eq!(guest.call("values", U32(count)).unwrap(), words(0..count));
        let total = count * count.saturating_sub(1) / 2;
        assert_eq!(
            guest.call("updates", U32(count)).unwrap(),
            words([total, total + 1000 * count, count])
        );
        assert_eq!(
            guest.call("concatenate", U32(count)).unwrap(),
            words([total, count])
        );
    }
    for (start, count) in [(4, 0), (0, 4), (1, 3), (u32::MAX, 2), (2, u32::MAX)] {
        guest.call_expect_trap("bounds", words([start, count]));
        assert_eq!(guest.call("bounds", words([3, 0])).unwrap(), U32(0));
    }
    for index in [3, u32::MAX] {
        for name in ["get", "set"] {
            guest.call_expect_trap(name, U32(index));
        }
    }
}

#[test]
fn intervals_preserve_noncommutative_order_and_reference_snapshots() {
    let mut guest = run_session(
        r#"
import * as summary from "std/summary"
const combine = func (left: {mul: U32, add: U32}) => return func (right: {mul: U32, add: U32}) => return {mul: @u32.mul left.mul right.mul, add: @u32.add (@u32.mul left.mul right.add) left.add}
const identity = {mul: 1, add: 0}
const measure = func (index: U32) => return {mul: @u32.add index 1, add: index}
io const query = func (input: Array U32) => return do:
  let size = input.at 2
  let split = input.at 3
  let left = summary.build combine identity (@array.generate split measure)
  let right = summary.build combine identity (@array.generate (@u32.sub size split) (func i => return measure (@u32.add split i)))
  let tree = summary.concat combine left right
  let value = summary.query combine identity (input.at 0) (input.at 1) tree
  break #[value.mul, value.add]
io const references = func (count: U32) => return do:
  let combine = func (left: Array U32) => return func (right: Array U32) => return @array.concat left right
  let original = summary.build combine #[] (@array.generate count (func index => return #[index]))
  if @u32.eq count 0:
    break summary.query combine #[] 0 0 original
  let changed = summary.set combine (@u32.div count 2) #[99] original
  let pressure = @array.fill 8192 88
  break @array.concat (summary.query combine #[] 0 count original) (summary.query combine #[] 0 count changed)
"#,
    );
    for size in [0, 1, 2, 3, 31, 63, 257, 4096] {
        let middle = size / 2;
        let splits = [0, 1, middle, size]
            .into_iter()
            .collect::<std::collections::BTreeSet<_>>();
        for split in splits.into_iter().filter(|&split| split <= size) {
            for (start, count) in [
                (0, size),
                (size, 0),
                (middle, size - middle),
                (0, size.min(3)),
            ] {
                let (mut mul, mut add) = (1_u32, 0_u32);
                for i in start..start + count {
                    add = mul.wrapping_mul(i).wrapping_add(add);
                    mul = mul.wrapping_mul(i + 1);
                }
                assert_eq!(
                    guest
                        .call("query", words([start, count, size, split]))
                        .unwrap(),
                    words([mul, add])
                );
            }
        }
    }
    for count in [0, 1, 2, 3, 31, 63, 257] {
        let mut changed = (0..count).collect::<Vec<_>>();
        if count > 0 {
            changed[(count / 2) as usize] = 99;
        }
        assert_eq!(
            guest.call("references", U32(count)).unwrap(),
            words((0..count).chain(changed))
        );
    }
}

#[test]
fn build_pulls_once_and_queries_do_not_repull() {
    let mut guest = run_session(
        r#"
import * as summary from "std/summary"
type Input is data = $Input {index: U32, count: U32, host: U32 -> U32 ! {Foreign}}
const Input.iter = func (cursor: Input) => return do:
  use cursor.host 777
  break cursor
const Input.next = func (cursor: Input) => return do:
  use value <- cursor.host cursor.index
  if @u32.eq cursor.index cursor.count:
    break $Nothing
  break $Just (value, $Input {index: @u32.add cursor.index 1, count: cursor.count, host: cursor.host})
const add = func (left: U32) => return func (right: U32) => return @u32.add left right
io const run = func (host: U32 -> U32 ! {Foreign}) => return do:
  use tree <- summary.build add 0 ($Input {index: 0, count: 7, host})
  let changed = summary.set add 3 99 tree
  let joined = summary.concat add tree changed
  break #[summary.query add 0 0 7 tree, summary.query add 0 0 14 joined, summary.get 3 tree, summary.get 3 changed]
"#,
    );
    let seen = Trace::default();
    let trace = seen.clone();
    let result = guest.call_with_callback("run", move |value| {
        let value = as_u32(value);
        trace.push(value);
        Ok(U32(value))
    });
    assert_eq!(result.unwrap(), words([21, 138, 3, 99]));
    assert_eq!(seen.take(), [777, 0, 1, 2, 3, 4, 5, 6, 7]);
}

#[test]
fn bounds_trap_before_callbacks_and_fast_arrows_stay_pure() {
    let mut guest = run_session(
        r#"
import * as summary from "std/summary"
const add = func (left: U32) => return func (right: U32) => return @u32.add left right
const bad = func (left: U32) => return func (right: U32) => return @u32.div left right
io const query = func (input: Array U32) => return summary.query bad 0 (input.at 0) (input.at 1) (summary.build add 0 #[0,0,0])
io const set = func (index: U32) => return summary.length (summary.set bad index 0 (summary.build add 0 #[0,0,0]))
"#,
    );
    for input in [[4, 0], [1, 3], [1, u32::MAX]] {
        let trap = guest.call_expect_trap("query", words(input));
        assert!(trap.message.contains("unreachable"), "{trap:?}");
    }
    let bounds = guest.call_expect_trap("set", U32(3));
    assert!(bounds.message.contains("unreachable"), "{bounds:?}");
    let callback = guest.call_expect_trap("set", U32(1));
    assert!(callback.message.contains("divide by zero"), "{callback:?}");
    for operation in [
        r#"summary.build callback 0 #[1,2]"#,
        r#"summary.query callback 0 0 2 tree"#,
        r#"summary.set callback 0 9 tree"#,
        r#"summary.concat callback tree tree"#,
    ] {
        reject(
            &format!(
                r#"
import * as summary from "std/summary"
io const run = func (host: U32 -> U32 ! {{Foreign}}) => return do:
  let callback = func (left: U32) => return func (right: U32) => return host (@u32.add left right)
  let tree = summary.build (func left => return func right => return @u32.add left right) 0 #[1,2]
  break {operation}
"#
            ),
            "effect_mismatch",
        );
    }
}

#[test]
fn shared_trees_preserve_large_lengths_and_check_overflow_before_callbacks() {
    let mut guest = run_session(
        r#"
import * as summary from "std/summary"
const add = func (left: U32) => return func (right: U32) => return @u32.add left right
const doubled = func (rounds: U32) => return do:
  let tree = summary.build add 0 #[1]
  for index in 0..rounds:
    tree := summary.concat add self self
  break tree
io const huge = func () => return do:
  let original = doubled 31
  let changed = summary.set add 2147483647 7 original
  break #[summary.length original, summary.query add 0 0 2147483648 original, summary.query add 0 0 2147483648 changed, summary.query add 0 2147483646 2 changed, summary.get 2147483647 original, summary.get 2147483647 changed]
io const overflow = func () => return do:
  let tree = doubled 31
  let bad = func (left: U32) => return func (right: U32) => return @u32.div left 0
  break summary.length (summary.concat bad tree tree)
"#,
    );
    let expected = words([2147483648, 2147483648, 2147483654, 8, 1, 7]);
    assert_eq!(guest.call("huge", Unit).unwrap(), expected);
    let overflow = guest.call_expect_trap("overflow", Unit);
    assert!(overflow.message.contains("unreachable"), "{overflow:?}");
    assert_eq!(guest.call("huge", Unit).unwrap(), expected);
}

#[test]
fn static_versions_and_rolling_copies_survive_entry_resets() {
    let mut guest = run_session(
        r#"
import * as summary from "std/summary"
import * as rolling from "std/rolling"
const combine = func (left: Array U32) => return func (right: Array U32) => return @array.concat left right
const original = summary.build combine #[] (@array.generate 32 (func index => return #[index]))
const add = func (left: U32) => return func (right: U32) => return @u32.add left right
const cursor = rolling.monoid add 0 3 (@array.generate 32 (func index => return index))
io const old = func () => return summary.query combine #[] 0 32 original
io const updated = func (index: U32) => return summary.query combine #[] 0 32 (summary.set combine index #[99] original)
io const first = func () => return do:
  use step <- cursor.next
  let $Just (value, _) = step else:
    break 999
  break value
io const pressure = func (count: U32) => return @array.fill count 88
"#,
    );
    let original = (0..32).collect::<Vec<_>>();
    for index in [0, 1, 15, 16, 31] {
        let mut updated = original.clone();
        updated[index as usize] = 99;
        assert_eq!(guest.call("updated", U32(index)).unwrap(), words(updated));
        assert_eq!(guest.call("first", Unit).unwrap(), U32(3));
        guest.call("pressure", U32(8192)).unwrap();
        assert_eq!(
            guest.call("old", Unit).unwrap(),
            words(original.iter().copied())
        );
        assert_eq!(guest.call("first", Unit).unwrap(), U32(3));
    }
}
