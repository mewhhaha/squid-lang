use std::time::Duration;

use super::helpers::as_words;
use squid_cli::project_client::{BuildOptions, ProjectClient};
use squid_cli::test_harness::{
    AbiValue::{F32, U32},
    GuestInstance, TempProject, squidc_bin,
};

const SOURCE: &str = r###"const make = func captured => return do:
  let saved = captured
  return func argument => return {captured: saved, argument}
const left = func captured -> argument => return (make captured) argument
const right = func captured -> argument => return (make captured) argument
const twice = func captured -> argument => return do:
  let first = left captured argument
  let second = right captured argument
  return {captured: first.captured, argument: second.argument}
const outer = func captured -> argument => return do:
  let first = twice captured argument
  let second = twice captured argument
  return {argument: first.argument, captured: second.captured}
const make_scalar = func (captured: U32) => return do:
  let saved = captured
  return func (argument: U32): U32 => return @u32.add saved argument
const invoke_left = func (callback: U32 -> U32) -> (argument: U32): U32 => return callback argument
const invoke_right = func (callback: U32 -> U32) -> (argument: U32): U32 => return callback argument
const invoke_twice = func (callback: U32 -> U32) -> (argument: U32): U32 => return @u32.add (invoke_left callback argument) (invoke_right callback argument)
io const shared_parents = func (input: U32): U32 => return do:
  let marker: Array U32 = #[input]
  let first = invoke_twice (make_scalar marker[0]) 3
  let second = invoke_twice (make_scalar (@u32.add marker[0] 11)) 7
  return @u32.add first second
io const integers = func (input: U32) => return do:
  let marker: Array U32 = #[input]
  let first = outer {value: marker[0], stamp: 3} {value: @u32.add marker[0] 7, stamp: 5}
  let second = outer {stamp: 11, value: @u32.add marker[0] 13} {stamp: 17, value: @u32.add marker[0] 19}
  return #[first.captured.value, first.captured.stamp, first.argument.value, first.argument.stamp, second.captured.value, second.captured.stamp, second.argument.value, second.argument.stamp]
io const floating = func (input: F32) => return do:
  let first = outer {value: input, stamp: 23} {value: -0.0, stamp: 29}
  let second = outer {stamp: 31, value: @f32.add input 1.5} {stamp: 37, value: input}
  return #[first.captured.value, @u32.to_f32 first.captured.stamp, first.argument.value, @u32.to_f32 first.argument.stamp, second.captured.value, @u32.to_f32 second.captured.stamp, second.argument.value, @u32.to_f32 second.argument.stamp]
type First is data = $First {value: U32}
type Second is data = $Second {value: U32}
io const nominals = func (input: U32) => return do:
  let first = outer ($First {value: input}) ($Second {value: @u32.add input 1})
  let second = outer ($Second {value: @u32.add input 2}) ($First {value: @u32.add input 3})
  return #[first.captured.value, first.argument.value, second.captured.value, second.argument.value]
const reading = func (captured: Array U32) => return do:
  let saved = captured
  return func (argument: Array U32): U32 => return if @u32.lt 0 (@array.length saved) then if @u32.lt 0 (@array.length argument) then @u32.add saved[0] argument[0] else 0 else 0
const update = func (captured: Array U32) -> (argument: own Array U32) -> (amount: U32): Array U32 => return do:
  let value = (reading captured) argument
  if @u32.lt 0 (@array.length argument):
    argument[0] := @u32.add value amount
  return argument
io const descriptors = func (input: U32) => return do:
  let first: Array U32 = #[input, 31]
  let second: Array U32 = #[@u32.add input 10, 37]
  first := update (@storage.copy first) first 1
  second := update first second 2
  let total: U32 = 0
  for index in 0 .. 3:
    second := update first second index
    total := @u32.add total ((reading second) first)
  if @u32.lt 1 (@array.length first):
    if @u32.lt 1 (@array.length second):
      return #[first[0], second[0], total, first[1], second[1]]
  return #[]
io const snapshots = func (input: U32) => return do:
  let base = input
  let bound: U32 -> U32 = func value => return @u32.add base value
  let before = bound 1
  base := @u32.add input 99
  return #[before, bound 2, base]
type Choice is data = $Whole U32 | $Fraction F32 | $Absent
const inspect = func (choice: Choice): U32 => return case choice of
  $Whole number => number
  $Fraction number => @u32.add 100 (@f32.to_u32 number)
  $Absent => 31
io const variants = func (input: U32) => return do:
  let marker: Array U32 = #[input]
  let missing = inspect $Absent
  let whole = inspect ($Whole marker[0])
  let fraction = inspect ($Fraction 3.5)
  let again = inspect ($Whole (@u32.add marker[0] 7))
  let joined = if @u32.eq input 0 then $Absent else $Whole marker[0]
  return #[missing, whole, fraction, again, inspect joined]
"###;

#[test]
fn typed_closures_preserve_captures_schemas_and_descriptors() {
    let project = TempProject::new().unwrap();
    let options = BuildOptions {
        prelude: None,
        ..BuildOptions::default()
    };
    let mut client = ProjectClient::open_with_timeout(
        squidc_bin(),
        project.path().join("main.sq"),
        options,
        Duration::from_secs(5),
    )
    .unwrap();
    client.update("main.sq", SOURCE);
    let built = client.build().unwrap();
    let mut guest = GuestInstance::new(built.wasm()).unwrap();

    for input in [0u32, 1, 41, 0xfffffffd, 3, 0] {
        let add = |amount| input.wrapping_add(amount);
        assert_eq!(
            guest.call("shared_parents", U32(input)).unwrap(),
            U32(input.wrapping_mul(4).wrapping_add(42))
        );
        let first = input.wrapping_mul(2).wrapping_add(1);
        let mut second = first.wrapping_add(add(10)).wrapping_add(2);
        let mut total = 0u32;
        for index in 0..3 {
            second = first.wrapping_add(second).wrapping_add(index);
            total = total.wrapping_add(first).wrapping_add(second);
        }
        for (name, expected) in [
            (
                "integers",
                &[input, 3, add(7), 5, add(13), 11, add(19), 17][..],
            ),
            ("nominals", &[input, add(1), add(2), add(3)][..]),
            ("descriptors", &[first, second, total, 31, 37][..]),
            ("snapshots", &[add(1), add(2), add(99)][..]),
            (
                "variants",
                &[31, input, 103, add(7), if input == 0 { 31 } else { input }][..],
            ),
        ] {
            assert_eq!(
                as_words(guest.call(name, U32(input)).unwrap()),
                expected,
                "{name}({input})"
            );
        }
    }
    for input in [-0.0, 1.25, -10.5, 3.0, -0.0] {
        let expected = [input, 23.0, -0.0, 29.0, input + 1.5, 31.0, input, 37.0].map(f32::to_bits);
        assert_eq!(
            as_words(guest.call("floating", F32(input)).unwrap()),
            expected
        );
    }
}
