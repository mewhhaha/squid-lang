use super::helpers::{
    assert_call, assert_read, assert_start_trap, no_prelude, reject, reject_with, run, run_with,
};
use squid_cli::test_harness::{AbiValue::*, repo_root};
use wtime_runtime::TrapCode;

#[test]
fn written_interfaces_select_results_through_aliases_contracts_and_templates() {
    run_with(
        r##"
type Box a is data = $Box a
const Box.from = func value => return $Box value
const convert: a -> b where { result "from" a b } = func value => return @type.result "from" value
const alias: a -> b where { result "from" a b } = convert
io const answer = func () => return do:
  let local: a -> b where { result "from" a b ! {} } = func value => return alias value
  let $Box first: Box U32 = local 40
  let $Box second: Box F32 = local 2.5
  break @u32.add first (@f32.to_u32 second)
"##,
        &no_prelude(),
        |guest| assert_call(guest, "answer", Unit, U32(42)),
    );
    reject_with(
        r##"
type Box a is data = $Box a
const Box.from = func value => return $Box value
const convert: a -> b where { result "from" a b } = func value => return @type.result "from" value
const alias: a -> b where { result "from" a b } = convert
io const answer = func () => return do:
  let local: a -> b where { result "from" a b ! {} } = alias
  let $Box first: Box U32 = local 40
  let $Box second: Box F32 = local 2.5
  break @u32.add first (@f32.to_u32 second)
"##,
        "type_mismatch",
        &no_prelude(),
    );
    run(
        r##"
const convert: a -> b where { result "from" a b } = func value => return @type.result "from" value
io const answer = func () => return @u32.add (convert (floor 40.5)) (convert (ceil 1.5))
"##,
        |guest| assert_call(guest, "answer", Unit, U32(42)),
    );
}

#[test]
#[ignore = "Legacy result interface effect rows pending the traits redesign"]
fn written_interfaces_propagate_selected_effects_and_reject_bad_evidence() {
    let header = r##"
type Read is effect = Unit -> U32
type Box is data = $Box U32
const Box.from: Unit -> Box ! {Read} = func () => return do:
  use value <- Read ()
  break $Box value
const convert: a -> b ! {|e} where { result "from" a b ! {|e} } = func value => return @type.result "from" value
"##;
    let options = no_prelude();
    run_with(
        &[
            header,
            r##"
io const answer = func () => return do (@effect.provider Read (func () => return 42)):
  use box: Box <- convert ()
  let $Box value = box
  break value
"##,
        ]
        .concat(),
        &options,
        |guest| assert_call(guest, "answer", Unit, U32(42)),
    );
    run_with(
        r##"
type Tick is effect = Unit -> Unit
type Box is data = $Box U32
const Box.from = func (value: U32) => return $Box value
const convert: a -> b ! {Tick} where { result "from" a b ! {} } = func value => return do:
  use Tick ()
  break @type.result "from" value
io const answer = func () => return do (@effect.provider Tick (func () => return ())):
  use box: Box <- convert 42
  let $Box value = box
  break value
"##,
        &options,
        |guest| assert_call(guest, "answer", Unit, U32(42)),
    );
    reject_with(
        r##"
type Source is data = $Source U32
type Target is data = $Target U32
const Source.from = func value => return $Target 42
const convert: a -> b where { result "from" a b } = func value => return @type.result "from" value
io const answer: Target = convert ($Source 1)
"##,
        "missing_associated",
        &options,
    );
    reject_with(
        r##"
type Target is data = $Target U32
const Target.from = func (value: F32) => return $Target 42
const convert: a -> b where { result "from" a b } = func value => return @type.result "from" value
io const answer: Target = convert 1
"##,
        "type_mismatch",
        &options,
    );
    let incompatible = header.replace("result \"from\" a b ! {|e}", "result \"from\" a b ! {}");
    reject_with(
        &[
            &incompatible,
            r##"
io const answer = func () => return do (@effect.provider Read (func () => return 42)):
  use box: Box <- convert ()
  let $Box value = box
  break value
"##,
        ]
        .concat(),
        "effect_mismatch",
        &options,
    );
}

#[test]
fn staged_nested_conversions_infer_the_destination_from_operators() {
    run(
        r##"
const count = 42
io const answer: U32 = from (ceil (sqrt (from count))) + 2
io const floating: F32 = from (ceil (sqrt (from count))) + 2.5
"##,
        |guest| {
            assert_read(guest, "answer", U32(9));
            assert_read(guest, "floating", F32(9.5));
        },
    );
}

#[test]
fn operators_supply_the_expected_type_on_either_side() {
    let source = std::fs::read_to_string(
        repo_root().join("compiler-goose/tests/fixtures/result_selected_operand.sq"),
    )
    .unwrap();
    run(&source, |guest| {
        assert_call(guest, "normalized", U32(42), F32(21.0));
        assert_call(guest, "matches", U32(21), Bool(true));
        assert_call(guest, "matches", U32(20), Bool(false));
        assert_call(guest, "scaled", U32(4), F32(171.0));
        assert_call(guest, "caller_selects", U32(38), U32(4240));
    });
}

#[test]
fn competing_conversion_needs_a_destination_constraint() {
    let overload = r##"
type Other is data = $Other U32
func Other.from (value: U32): Other => return $Other value
func Other.add ($Other value) -> (right: U32): U32 => return U32.add value (U32.mul right 2)
"##;
    reject(
        &[
            overload,
            "io answer (value: U32) => return from value + 2\n",
        ]
        .concat(),
        "entry_type",
    );
    run(
        &[
            overload,
            r##"
io answer (value: U32): U32 => return do:
  let converted: Other = from value
  return converted + 2
io floating (value: U32) => return 2.0 + from value
"##,
        ]
        .concat(),
        |guest| {
            assert_call(guest, "answer", U32(38), U32(42));
            assert_call(guest, "floating", U32(40), F32(42.0));
        },
    );
}

#[test]
fn staged_constants_keep_primitive_operators_and_saturating_conversions() {
    run(
        r##"
io const direct = U32.add 40 2
io const associated = @type.call "add" 40 2
io const float_associated = @type.call "add" 1.5 2.5
io const integer_operator = 6 * 7
io const float_operator = 1.5 * 2.0
io const infinite = 1.0 / 0.0
io const saturated: U32 = from (sqrt (-1.0))
io const divide = func (divisor: U32): U32 => return 42 / divisor
"##,
        |guest| {
            for name in ["direct", "associated", "integer_operator"] {
                assert_read(guest, name, U32(42));
            }
            assert_read(guest, "float_associated", F32(4.0));
            assert_read(guest, "float_operator", F32(3.0));
            assert_read(guest, "infinite", F32(f32::INFINITY));
            assert_read(guest, "saturated", U32(0));
            guest.call_expect_trap("divide", U32(0));
            assert_call(guest, "divide", U32(7), U32(6));
        },
    );
}

#[test]
fn constant_integer_division_by_zero_traps_at_instantiation() {
    assert_start_trap(
        r##"io const answer = @type.call "div" 42 0
"##,
        TrapCode::IntegerDivisionByZero,
    );
}

#[test]
fn ordinary_string_and_text_values_preserve_intrinsic_literal_rules() {
    run(
        r##"const name = "from"
io const answer = func () => return name
"##,
        |guest| assert_eq!(guest.call_string("answer", Unit).unwrap(), "from"),
    );
    run(
        r##"const name: Text = "from"
io const answer = func () => return name
"##,
        |guest| assert_eq!(guest.call_text("answer", Unit).unwrap(), "from"),
    );
    reject(
        r##"const name: Str = "from"
io const answer = 42
"##,
        "unsupported_type",
    );
    reject(
        r##"const name = "from"
io const answer = @type.result name 42
"##,
        "literal_required",
    );
}

#[test]
fn expected_nominal() {
    run(
        r##"type Box is data = $Box {value:U32}
const Box.from = func value => return $Box {value: @u32.add value 1}
const from = func value => return @type.result "from" value
io const answer = func () => return do:
  let box:Box = from 41
  break box.value
"##,
        |guest| {
            assert_call(guest, "answer", Unit, U32(42));
        },
    );
}

#[test]
fn distinct_destinations() {
    run(
        r##"type Integer is data = $Integer U32
type Float is data = $Float F32
const Integer.convert = func value => return $Integer (@u32.add value 1)
const Float.convert = func value => return $Float (@u32.to_f32 value)
const convert = func value => return @type.result "convert" value
const alias = convert
io const integer = func () => return do:
  let $Integer value:Integer = alias 41
  break value
io const floating = func () => return do:
  let $Float value:Float = alias 42
  break value
"##,
        |guest| {
            assert_call(guest, "integer", Unit, U32(42));
            assert_call(guest, "floating", Unit, F32(42.0));
        },
    );
}

#[test]
fn generic_destination() {
    run(
        r##"type Box value is data = $Box value
const Box.from = func value => return $Box value
const from = func value => return @type.result "from" value
io const integer = func () => return do:
  let $Box value:Box U32 = from 42
  break value
io const floating = func () => return do:
  let $Box value:Box F32 = from 1.25
  break value
"##,
        |guest| {
            assert_call(guest, "integer", Unit, U32(42));
            assert_call(guest, "floating", Unit, F32(1.25));
        },
    );
}

#[test]
fn input_owner_not_selected() {
    run(
        r##"type Source is data = $Source U32
type Target is data = $Target U32
const Source.from = func value => return @panic "input owner was selected"
const Target.from = func (source:Source) => return do:
  let $Source value=source
  break $Target (@u32.add value 1)
io const answer = func () => return do:
  let $Target value:Target = @type.result "from" ($Source 41)
  break value
"##,
        |guest| {
            assert_call(guest, "answer", Unit, U32(42));
        },
    );
}

#[test]
fn unused_missing() {
    run(
        r##"type Missing is data = $Missing U32
const unused = func (value:U32) : Missing => return @type.result "from" value
io const answer = 42
"##,
        |guest| {
            assert_read(guest, "answer", U32(42));
        },
    );
}

#[test]
fn expected_result_dispatch_rejects_bad_evidence_and_syntax() {
    reject(
        r##"type Target is data = $Target U32
const Target.from = func (value:F32) => return $Target 42
io const answer:Target = @type.result "from" 1
"##,
        "type_mismatch",
    );
    reject(
        r##"type Target is data = $Target U32
const Target.from = func value => return 42
io const answer:Target = @type.result "from" 1
"##,
        "type_mismatch",
    );
    reject(
        r##"const from = @type.result "from"
io const answer = 42
"##,
        "call_arity",
    );
    reject(
        r##"const name = 42
io const answer = @type.result name 42
"##,
        "literal_required",
    );
}

#[test]
#[ignore = "Legacy ambiguous_associated diagnostic was skipped in the Deno suite"]
fn ambiguous_result_destination() {
    reject(
        r##"const from = func value => return @type.result "from" value
io const answer = from 42
"##,
        "ambiguous_associated",
    );
}
