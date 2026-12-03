use super::helpers::*;
use std::sync::{
    Arc,
    atomic::{AtomicU32, Ordering::Relaxed},
};

#[test]
fn scalar_work_after_consuming_branch_preserves_value() {
    let mut guest = cli_guest(
        r####"
io const heavy = func (input: U32) => return do:
  let work = @u32.add (@u32.mul (@u32.add (@u32.mul input 1664525) 1013904223) 22695477) 1
  if @u32.eq input 0:
    return 0
  return work
"####,
    );
    assert_eq!(word(&mut guest, "heavy", 0), 0);
    for input in [1_u32, 2, u32::MAX] {
        let expected = input
            .wrapping_mul(1664525)
            .wrapping_add(1013904223)
            .wrapping_mul(22695477)
            .wrapping_add(1);
        assert_eq!(word(&mut guest, "heavy", input), expected);
    }
}

#[test]
fn single_use_locals_preserve_aliases_and_loops() {
    let mut guest = cli_guest(
        r####"
io const branch = func (input: U32) => return do:
  let computed = @u32.add input 40
  if @u32.eq input 0:
    return 0
  return computed
io const alias = func (input: U32) => return do:
  let before = input
  let computed = @u32.add before 1
  before := @u32.add self 10
  return @u32.add computed before
io const repeated = func (input: U32) => return do:
  let computed = @u32.add input 1
  let total = 0
  for 0..3:
    total := @u32.add self computed
  return total
"####,
    );
    assert_eq!(word(&mut guest, "branch", 0), 0);
    assert_eq!(word(&mut guest, "branch", 2), 42);
    assert_eq!(word(&mut guest, "alias", 1), 13);
    assert_eq!(word(&mut guest, "repeated", 2), 9);
}

#[test]
fn trapping_and_effectful_initializers_remain_eager() {
    let mut guest = cli_guest(
        r####"
io const trap = func (input: U32) => return do:
  let quotient = @u32.div 7 input
  if @u32.eq input 0:
    return 0
  return quotient
io const effectful = func (callback: U32 -> U32 ! {Foreign}) => return do:
  use result <- callback 42
  if true:
    return 7
  return result
"####,
    );
    assert_eq!(word(&mut guest, "trap", 1), 7);
    guest.call_expect_trap("trap", U32(0));
    let calls = Arc::new(AtomicU32::new(0));
    let captured = Arc::clone(&calls);
    assert_eq!(
        guest
            .call_with_callback("effectful", move |value| {
                captured.fetch_add(1, Relaxed);
                Ok(value)
            })
            .unwrap(),
        U32(7)
    );
    assert_eq!(calls.load(Relaxed), 1);
}

#[test]
fn immediately_consumed_calls_preserve_eager_order() {
    let mut guest = cli_guest(
        r####"
const divide = func (input: U32) => return @u32.div 7 input
const predicate = func (input: U32) => return @u32.eq input 0
io const direct = func (input: U32) => return do:
  let value = divide input
  return value
io const choice = func (input: U32) => return do:
  let condition = predicate input
  if condition:
    return 5
  return 6
"####,
    );
    assert_eq!(word(&mut guest, "direct", 1), 7);
    guest.call_expect_trap("direct", U32(0));
    assert_eq!(word(&mut guest, "choice", 0), 5);
    assert_eq!(word(&mut guest, "choice", 1), 6);
}

#[test]
fn retained_build_preserves_safe_sinks_and_eager_traps() {
    let mut guest = overlay_guest(
        r####"
const helper = func (value: U32) => return @u32.div 7 value
io const branch = func (input: U32) => return do:
  let work = @u32.mul (@u32.add input 2) 17
  if @u32.eq input 0:
    return 0
  return work
io const snapshot = func (input: U32) => return do:
  let before = input
  let work = @u32.add before 1
  before := @u32.add self 10
  return @u32.add work before
io const repeated = func (input: U32) => return do:
  let work = @u32.add input 1
  let total = 0
  for 0..3:
    total := @u32.add self work
  return total
io const trap = func (input: U32) => return do:
  let quotient = @u32.div 7 input
  if @u32.eq input 0:
    return 0
  return quotient
io const opaque = func (input: U32) => return do:
  let quotient = helper input
  if @u32.eq input 0:
    return 0
  return quotient
io const direct = func (input: U32) => return do:
  let quotient = helper input
  return quotient
"####,
        &no_prelude(),
        30,
    );
    assert_eq!(word(&mut guest, "branch", 0), 0);
    assert_eq!(word(&mut guest, "branch", 2), 68);
    assert_eq!(word(&mut guest, "snapshot", 1), 13);
    assert_eq!(word(&mut guest, "repeated", 2), 9);
    assert_eq!(word(&mut guest, "trap", 1), 7);
    guest.call_expect_trap("trap", U32(0));
    assert_eq!(word(&mut guest, "opaque", 1), 7);
    guest.call_expect_trap("opaque", U32(0));
    assert_eq!(word(&mut guest, "direct", 1), 7);
    guest.call_expect_trap("direct", U32(0));
}
