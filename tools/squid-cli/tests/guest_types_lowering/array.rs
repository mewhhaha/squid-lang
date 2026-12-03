use super::helpers::{
    array, assert_call, assert_read, assert_start_trap, float_bits, floats, reject, run, words,
};
use squid_cli::test_harness::AbiValue::*;
use wtime_runtime::TrapCode;

#[test]
fn nested_spreads_select_result_directed_conversions() {
    run(
        r##"
io const prefix = func (n: U32) : F32 => return do:
  let rows: Array (Array F32) = #[#[1.0]]
  let xs: Array (Array F32) = #[#[from n], ...rows]
  break (xs.at 0).at 0
io const suffix = func (n: U32) : F32 => return do:
  let rows: Array (Array F32) = #[#[1.0]]
  let xs: Array (Array F32) = #[...rows, #[from n]]
  break (xs.at 1).at 0
"##,
        |guest| {
            for n in [0, 7, 42] {
                for name in ["prefix", "suffix"] {
                    assert_call(guest, name, U32(n), F32(n as f32));
                }
            }
        },
    );
}

#[test]
fn generators_use_captured_callbacks_in_index_order() {
    run(
        r##"
type Item is data = $Item { value: U32 }
const indices = @array.generate 3 (func index => return @u32.add index 40)
io const staged: U32 = @array.get indices 2
io const generated = func (offset: U32) : Array U32 => return @array.generate 4 (func index => return @u32.add index offset)
io const floating = func (offset: F32) : Array F32 => return @array.generate 3 (func index => return @f32.add (@u32.to_f32 index) offset)
io const nested = func (offset: U32) : U32 => return do:
  let items = @array.generate 3 (func index => return $Item { value: @u32.add index offset })
  break (@array.get items 2).value
io const empty = func () : Array U32 => return @array.generate 0 (func (index: U32) : U32 => return @panic "uncalled generator")
"##,
        |guest| {
            assert_read(guest, "staged", U32(42));
            assert_call(guest, "generated", U32(40), words([40, 41, 42, 43]));
            assert_call(guest, "floating", F32(1.5), floats([1.5, 2.5, 3.5]));
            assert_call(guest, "nested", U32(40), U32(42));
            assert_call(guest, "empty", Unit, words([]));
        },
    );
}

#[test]
fn panicking_generator_argument_traps_at_instantiation() {
    assert_start_trap(
        r##"io const value: U32 = @array.length (@array.generate 0 (@panic "generator argument"))
"##,
        TrapCode::Unreachable,
    );
}

#[test]
fn panicking_first_generator_callback_traps_at_instantiation() {
    assert_start_trap(
        r##"io const value: U32 = @array.get (@array.generate 1 (func (index: U32) : U32 => return @panic "first index")) 0
"##,
        TrapCode::Unreachable,
    );
}

#[test]
fn native_array_abi_preserves_snapshots_and_recovers_after_trap() {
    run(
        r##"
io const fill = func (count: U32) : Array U32 => return @array.fill count 7
io const empty = func () : Array U32 => return #[]
io const replace = func (values: Array U32) : Array U32 => return values.copy.replace 0 42
io const first = func (values: Array F32) : F32 => return values.at 0
io const length = func (values: Array F32) : U32 => return @array.length values
io const alias = func (value: U32) : U32 => return do:
  let before = #[value, 2]
  let after = @array.set before 0 40
  break @u32.add (before.at 0) (after.at 0)
"##,
        |guest| {
            for count in [0, 1, 32, 16_384, 32_769, 1] {
                let filled = guest.call("fill", U32(count)).unwrap();
                let original = words(std::iter::repeat_n(7, count as usize));
                assert_eq!(filled, original);
                if count > 0 {
                    let changed = array(guest.call("replace", &filled).unwrap());
                    assert_eq!(changed[0], U32(42));
                    assert_eq!(changed.len(), count as usize);
                    assert_eq!(filled, original);
                }
                assert_call(guest, "empty", Unit, words([]));
            }
            let negative_zero = guest.call("first", floats([-0.0, 1.5])).unwrap();
            assert_eq!(float_bits(negative_zero), (-0.0f32).to_bits());
            assert_call(guest, "first", floats([1.23456789]), F32(1.23456789));
            assert_call(guest, "length", floats([]), U32(0));
            assert_call(guest, "alias", U32(2), U32(42));
            guest.call_expect_trap("replace", words([]));
            assert_call(guest, "alias", U32(3), U32(43));
        },
    );
}

#[test]
#[ignore = "Legacy fixture indexes generated arrays without a bounds proof"]
fn selected_f32_locals_survive_generated_products_and_captures() {
    run(
        r##"
const scaled = func (value: U32) => return from value / 65536.0
const place = func index => return do:
  let x = scaled index + 0.5
  break (x, x, index)
const generate = func count => return func make => return @array.generate count make
io const run = func (count: U32) : Bool => return do:
  let positions = generate count place
  let flags = generate count (func index => return do:
    let (x, y, _) = positions[index]
    break @f32.eq (@f32.add x y) 1.0)
  break flags[0]
io const independent = func () => return do:
  let identity = func value => return value
  break @f32.add (@u32.to_f32 (identity 41)) (identity 1.5)
"##,
        |guest| {
            for count in [1, 2, 4, 32] {
                assert_call(guest, "run", U32(count), Bool(true));
            }
            for _ in 0..100 {
                assert_call(guest, "independent", Unit, F32(42.5));
            }
        },
    );
}

#[test]
fn selected_f32_local_cannot_acquire_a_u32_type() {
    reject(
        r##"
const scaled = func (value: U32) => return from value / 65536.0
io const wrong = func (index: U32) : U32 => return do:
  let x = scaled index + 0.5
  break @u32.add x 1
"##,
        "type_mismatch",
    );
}

#[test]
fn selected_f32_data_stays_typed_beside_callable() {
    run(
        r##"
const scaled = func (value: U32) => return from value / 65536.0
io const run = func (index: U32) => return do:
  let pair = (scaled index + 0.5, func value => return value)
  let (x, identity) = pair
  let first = identity 41
  break @f32.add x (@u32.to_f32 first)
"##,
        |guest| {
            for index in [0, 1, 65_536] {
                assert_call(guest, "run", U32(index), F32(index as f32 / 65536.0 + 41.5));
            }
        },
    );
    reject(
        r##"
const scaled = func (value: U32) => return from value / 65536.0
io const wrong = func (index: U32) : U32 => return do:
  let pair = (scaled index + 0.5, func value => return value)
  let (value, identity) = pair
  break @u32.add value (identity 41)
"##,
        "type_mismatch",
    );
}
