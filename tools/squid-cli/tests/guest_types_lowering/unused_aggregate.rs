use super::helpers::{assert_call, assert_read, reject, run};
use squid_cli::test_harness::AbiValue::*;

#[test]
fn unused_polymorphic_aggregate_with_explicit_types() {
    run(
        r##"
type Maybe a is data = $Just a | $Nothing
const identity = func value => return value
const empty = $Nothing
const nested = $Just ($Just 42)
const reference = identity
const constructor = $Just
const closure = (func captured => return func value => return @u32.add captured value) 2
io const answer = func () => return closure 40
io const probe = func () => return do:
  let kept: (Maybe U32, Maybe (Maybe U32), U32 -> U32, U32 -> Maybe U32) = (empty, nested, reference, constructor)
  break 0
"##,
        |guest| {
            assert_call(guest, "answer", Unit, U32(42));
            assert_call(guest, "probe", Unit, U32(0));
        },
    );
}

#[test]
fn unused_tuple_of_polymorphic_constants_is_subject_to_value_restriction() {
    reject(
        r##"
type Maybe a is data = $Just a | $Nothing
const identity = func value => return value
const empty = $Nothing
const nested = $Just ($Just 42)
const reference = identity
const constructor = $Just
io const probe = func () => return do:
  let kept = (empty, nested, reference, constructor)
  break 0
"##,
        "storage_unsupported",
    );
}

#[test]
fn unused_aggregate_retains_eager_operand_order() {
    run(
        r##"type Count value is data = $Count value
const witness = func () : Count U32 => return @panic "witness ran"
const identity = func value => return value
const keep = func value => return value
const mark = func (digit: U32) => return do:
  use previous <- @state.get witness
  let $Count old = previous
  use @state.set ($Count (@u32.add (@u32.mul old 10) digit))
  break @u32.to_f32 digit
io const answer = func () => return do:
  let ($Count count, _) = @state.run ($Count 0) (func () => return do:
    let delayed = keep (func () => return mark 7)
    use ignored <- (identity, (mark 1, #[mark 2, mark 3], #[mark 4, mark 5, mark 6], delayed (), @array.fill 2 (mark 8), func () => return @panic "unused body ran"))
    break ()
  )
  break count
io const folded = answer ()
"##,
        |guest| {
            assert_read(guest, "folded", U32(12_345_678));
            for _ in 0..100 {
                assert_call(guest, "answer", Unit, U32(12_345_678));
            }
        },
    );
}

#[test]
fn unused_aggregate_analysis_counts_implicit_uses() {
    run(
        r##"type Box is data = $Box (U32, U32)
io const capture = func () => return do:
  let kept = (40, 2)
  let use_it = func () => return @u32.add (@product.get kept 0) (@product.get kept 1)
  break use_it ()
io const carry = func () => return do:
  let kept = (40, 2)
  for index in 0..2:
    kept := (@u32.add (@product.get kept 0) 1, 0)
  break @product.get kept 0
io const merged = func (flag: Bool) => return do:
  let kept = (0, 0)
  if flag:
    kept := (40, 2)
  else:
    kept := (20, 22)
  break @u32.add (@product.get kept 0) (@product.get kept 1)
io const value_pattern = func () => return do:
  let needle = 41
  let unused = (0, 0)
  break case 41 of
    needle => 42
    _ => 0
"##,
        |guest| {
            for _ in 0..100 {
                for name in ["capture", "carry", "value_pattern"] {
                    assert_call(guest, name, Unit, U32(42));
                }
                assert_call(guest, "merged", Bool(false), U32(42));
                assert_call(guest, "merged", Bool(true), U32(42));
            }
        },
    );
}

#[test]
fn unused_aggregate_retains_generator_panic_and_recovers() {
    run(
        r##"const identity = func value => return value
io const answer = func (length: U32) => return do:
  let ignored = (identity, @array.generate length (func (index: U32) : U32 => return @panic "callback ran"))
  break 42
"##,
        |guest| {
            assert_call(guest, "answer", U32(0), U32(42));
            let trap = guest.call_expect_trap("answer", U32(1));
            assert!(trap.message.contains("callback ran"), "{trap:?}");
            assert_call(guest, "answer", U32(0), U32(42));
        },
    );
}

#[test]
fn unused_aggregate_retains_runtime_operand_panic() {
    run(
        r##"const identity = func value => return value
io const answer = func (value: U32) => return do:
  let ignored = (identity, (func input => return @panic "runtime operand") value, @u32.div 1 0)
  break 0
"##,
        |guest| {
            let trap = guest.call_expect_trap("answer", U32(1));
            assert!(trap.message.contains("runtime operand"), "{trap:?}");
        },
    );
}

#[test]
fn unused_aggregate_retains_constant_operand_panic() {
    run(
        r##"type Maybe a is data = $Just a | $Nothing
const identity = func value => return value
const bad: U32 = @panic "constant operand"
io const answer = func () : U32 => return do:
  let ignored = (identity, bad)
  break 0
"##,
        |guest| {
            let trap = guest.call_expect_trap("answer", Unit);
            assert!(trap.message.contains("constant operand"), "{trap:?}");
        },
    );
}

#[test]
fn unused_aggregate_retains_constant_initializer_panic() {
    run(
        r##"const identity = func value => return value
const failing: U32 = do:
  let ignored = (1, 2)
  break @panic "constant initializer ran"
io const answer = func () : U32 => return do:
  let ignored = (identity, failing)
  break 0
"##,
        |guest| {
            let trap = guest.call_expect_trap("answer", Unit);
            assert!(
                trap.message.contains("constant initializer ran"),
                "{trap:?}"
            );
        },
    );
}

#[test]
#[ignore = "Legacy explicit associated qualifier pending the traits redesign"]
fn unused_aggregate_retains_explicit_qualifier() {
    reject(
        r##"io const answer = func () => return do:
  let ignored: (U32, U32) where { associated "missing" Bool Bool Bool } = (40, 2)
  break 0
"##,
        "missing_associated",
    );
}

#[test]
fn immediate_tuple_patterns_preserve_eager_operands() {
    run(
        r##"
func last (mode: U32): U32 =>
  if mode == 2u32:
    return @panic "late tuple field"
  return 42u32

io destructure (mode: U32): U32 =>
  let (1, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, value) = (mode, 1u32, 2u32, 3u32, 4u32, 5u32, 6u32, 7u32, 8u32, 9u32, 10u32, 11u32, 12u32, 13u32, 14u32, 15u32, last mode) else:
    return 17u32
  return value

io choose (mode: U32): U32 =>
  return case ((mode, 1u32, 2u32, 3u32, 4u32, 5u32, 6u32, 7u32, 8u32, 9u32, 10u32, 11u32, 12u32, 13u32, 14u32, 15u32, last mode)) of
    (1, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, value) => value
    _ => 17u32
"##,
        |guest| {
            for name in ["destructure", "choose"] {
                assert_call(guest, name, U32(0), U32(17));
                assert_call(guest, name, U32(1), U32(42));
                let trap = guest.call_expect_trap(name, U32(2));
                assert!(trap.message.contains("late tuple field"), "{trap:?}");
                assert_call(guest, name, U32(0), U32(17));
            }
        },
    );
}
