use super::helpers::{Trace, as_u32, reject, run};
use squid_cli::test_harness::AbiValue::{U32, Unit};
use squid_cli::wasm_abi::GuestError;

#[test]
fn adjacent_calls_preserve_projections_indexes_and_spaced_controls() {
    for (case, source, calls) in [
        (
            "returned_record",
            r#"type Box is data = $Box { value: U32 }
const make = func value => return $Box { value }
io const answer = func (value: U32) => return make(value).value
"#,
            &[(U32(42), 42), (U32(1), 1)][..],
        ),
        (
            "returned_array",
            r#"const make = func (value: U32) : #[2; U32] => return #[value, @u32.add value 2]
io const answer = func (value: U32) => return make(value)[1]
"#,
            &[(U32(40), 42)][..],
        ),
        (
            "spaced_projection",
            r#"type Box is data = $Box { value: U32 }
const add = func value => return @u32.add value 2
io const answer = func () => return add ($Box { value: 40 }).value
"#,
            &[(Unit, 42)][..],
        ),
        (
            "spaced_index",
            r#"const add = func value => return @u32.add value 2
io const answer = func () => return add (#[40])[0]
"#,
            &[(Unit, 42)][..],
        ),
        (
            "curried_result",
            r#"type Box is data = $Box { value: U32 }
const factory = func () => return func value => return $Box { value: @u32.add value 2 }
io const answer = func () => return factory()(40).value
"#,
            &[(Unit, 42)][..],
        ),
        (
            "record_function",
            r#"type Action is data = $Action { run: U32 -> U32 }
io const answer = func () => return do:
  let action = $Action { run: func value => return @u32.add value 2 }
  break action.run(40)
"#,
            &[(Unit, 42)][..],
        ),
        (
            "spaced_index_field",
            r#"type Box is data = $Box { value: U32 }
const add = func left => return func right => return @u32.add left right
io const answer = func () => return do:
  let values = #[$Box { value: 40 }]
  break add values[0].value 2
"#,
            &[(Unit, 42)][..],
        ),
        (
            "call_index_call",
            r#"const make = func () : #[1; U32 -> U32] => return #[func value => return @u32.add value 2]
io const answer = func () => return make()[0](40)
"#,
            &[(Unit, 42)][..],
        ),
    ] {
        let mut guest = run(source);
        for (input, expected) in calls {
            assert_eq!(
                guest.call("answer", input).unwrap(),
                U32(*expected),
                "{case}"
            );
        }
    }

    for (case, source, expected) in [
        (
            "tuple_argument",
            r#"const add = func pair => return do:
  let (left, right) = pair
  break @u32.add left right
io const answer = add(20, 22)
"#,
            42,
        ),
        (
            "intrinsic_curried",
            r#"io const answer = @u32.add(20)(22)
"#,
            42,
        ),
        (
            "result_method",
            r#"type Box is data = $Box { value: U32 }
const Box.add = func receiver => return func amount => return $Box { value: @u32.add receiver.value amount }
const make = func value => return $Box { value }
io const answer = make(40).add(2).value
"#,
            42,
        ),
        (
            "grouped_callee",
            r#"const add = func value => return @u32.add value 2
io const answer = (add)(40)
"#,
            42,
        ),
        (
            "argument_projection_chain",
            r#"type Box is data = $Box { value: U32 }
const make = func value => return $Box { value }
io const answer = make(($Box { value: 42 }).value).value
"#,
            42,
        ),
    ] {
        assert_eq!(
            run(source).read_constant("answer").unwrap(),
            U32(expected),
            "{case}"
        );
    }
}

#[test]
fn adjacent_calls_reject_incorrect_arguments() {
    for (case, source, code) in [
        (
            "bad_tuple_arity",
            r#"const identity = func (value: U32) => return value
io const answer = identity(20, 22)
"#,
            "type_mismatch",
        ),
        (
            "bad_extra_argument",
            r#"const identity = func (value: U32) => return value
io const answer = identity(42)(1)
"#,
            "type_mismatch",
        ),
        (
            "bad_unit_argument",
            r#"type Box is data = $Box { value: U32 }
const make = func (value: U32) => return $Box { value }
io const answer = make().value
"#,
            "type_mismatch",
        ),
        (
            "bad_scalar_call",
            r#"io const answer = 42(1)
"#,
            "type_mismatch",
        ),
        (
            "bad_spaced_member",
            r#"type Box is data = $Box { value: U32 }
const make = func (value: U32) => return $Box { value }
io const answer = make (42).value
"#,
            "missing_member",
        ),
    ] {
        assert!(!reject(source, code).ok, "{case}");
    }
}

// Synchronous Foreign calls cover the order and failure/retry assertions of
// the former JSPI duplicate.
#[test]
fn foreign_receivers_and_arguments_preserve_order_and_recover() {
    let source = r#"
type Box is data = $Box { values: Array U32 }
const Box.pick = func receiver => return func index => return receiver.values.at index
const make = func (probe: U32 -> U32 ! {Foreign}) => return do:
  use probe 1
  break $Box { values: #[40, 42] }
io const run = func (probe: U32 -> U32 ! {Foreign}) => return make(probe).pick(probe(2) - 1)
"#;
    let arithmetic = source.replace(
        "make(probe).pick(probe(2) - 1)",
        "probe(5) - probe(3) + make(probe).pick(probe(2) - 1) - 2",
    );
    for (source, expected, constant) in [
        (arithmetic.as_str(), &[5, 3, 1, 2][..], 38),
        (source, &[1, 2][..], 40),
    ] {
        let mut guest = run(source);
        let trace = Trace::default();
        for identity in [true, false] {
            let calls = trace.clone();
            let result = guest.call_with_callback("run", move |value| {
                let value = as_u32(value);
                calls.push(value);
                Ok(U32(if identity { value } else { 1 }))
            });
            assert_eq!(result.unwrap(), U32(if identity { 42 } else { constant }));
            assert_eq!(trace.take(), expected);
        }
        let calls = trace.clone();
        let failure = guest.call_with_callback("run", move |value| {
            let value = as_u32(value);
            calls.push(value);
            if value == 1 {
                Err(GuestError::Runtime("receiver failed".into()))
            } else {
                Ok(U32(value))
            }
        });
        assert!(
            matches!(failure, Err(GuestError::Runtime(message)) if message.contains("receiver failed"))
        );
        let end = expected.iter().position(|&n| n == 1).unwrap();
        assert_eq!(trace.take(), &expected[..=end]);
        assert_eq!(guest.call_with_callback("run", Ok).unwrap(), U32(42));
    }
}
