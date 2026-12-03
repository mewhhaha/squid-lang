use super::helpers::{guest, logged_callback, no_prelude, scalar, session};
use squid_cli::project_client::BuildOptions;
use squid_cli::test_harness::{AbiValue, compile_and_run, compile_expected_failure};
use wtime_runtime::{RunOutcome, Value};

#[test]
fn curried_partial_generic_and_named_calls() {
    compile_and_run(
        r###"
const combine = func (first: U32) -> (second: U32) -> (third: U32) => return @u32.add (@u32.add first second) third
const partial = combine 40
const apply = func callback -> value => return callback value
const dimensions = func (fields: { width: U32, height: U32, x: U32, y: U32 }) => return
  @u32.add (@u32.mul fields.width fields.height) (@u32.add fields.x fields.y)
io const positional = func (input: U32) => return partial input 1
io const generic = func (input: U32) => return apply (func number => return @u32.add number 1) input
io const named = func (input: U32) => return dimensions { y: 4, height: 3, x: input, width: 5 }
"###,
        &BuildOptions::default(),
        |guest, _| {
            for (name, input, expected) in
                [("positional", 1, 42), ("generic", 41, 42), ("named", 2, 21)]
            {
                assert_eq!(scalar(guest, name, input), expected);
            }
        },
    );
}

#[test]
fn arguments_evaluate_once_in_written_order() {
    compile_and_run(
        r###"
const combine = func first -> second => return @u32.add first second
const dimensions = func (fields: { width: U32, height: U32 }) => return @u32.mul fields.width fields.height
const staged = func (tick: U32 -> U32 ! {Foreign}) => return do:
  use base <- tick 3
  return func (value: U32) => return @u32.add base value
io const positional = func (tick: U32 -> U32 ! {Foreign}) => return combine (tick 1) (tick 2)
io const named = func (tick: U32 -> U32 ! {Foreign}) => return dimensions { height: tick 2, width: tick 1 }
io const later = func (tick: U32 -> U32 ! {Foreign}) => return (staged tick) 4
"###,
        &BuildOptions::default(),
        |guest, _| {
            for (name, expected, args) in [
                ("positional", 3, &[1, 2][..]),
                ("named", 2, &[2, 1]),
                ("later", 7, &[3]),
            ] {
                let (result, calls) = logged_callback(guest, name, |arg| arg);
                assert_eq!(result.unwrap(), AbiValue::U32(expected));
                assert_eq!(
                    calls,
                    args.iter().copied().map(AbiValue::U32).collect::<Vec<_>>()
                );
            }
        },
    );
}

#[test]
fn named_calls_report_duplicate_and_unknown_fields_at_source() {
    let prefix = "const area = func (fields: { width: U32, height: U32 }) => return @u32.mul fields.width fields.height\nio const answer = func () => return area ";
    for (body, code, marker, width) in [
        (
            "{ width: 1, width: 2, height: 3 }",
            "duplicate_record_field",
            "width: 2",
            0,
        ),
        (
            "{ width: 1, height: 2, depth: 3 }",
            "unknown_field",
            "depth: 3",
            "depth: 3".len(),
        ),
    ] {
        let source = format!("{prefix}{body}\n");
        let result = compile_expected_failure(&source, code);
        let issue = &result.diagnostics[0];
        let start = source.find(marker).unwrap();
        assert_eq!(issue.code, code);
        assert_eq!((issue.start, issue.end), (start, start + width));
    }
}

fn raw_answer(source: &str, input: i32, expected: i32) -> usize {
    let result = session(source, &no_prelude());
    let mut guest = guest(&result);
    assert_eq!(scalar(&mut guest, "answer", input as u32), expected as u32);
    let outcome = guest
        .runtime
        .invoke_raw("answer", &[Value::I32(input)])
        .unwrap();
    assert!(
        matches!(&outcome, RunOutcome::Returned(values) if values.as_slice() == [Value::I32(expected)]),
        "{outcome:?}"
    );
    result.wasm().len()
}

#[test]
fn parameter_list_and_explicit_currying_have_equal_size_and_results() {
    let sizes = [
        "func (first: U32) -> (second: U32) => return @u32.add first second",
        "func (first: U32) => return func (second: U32) => return @u32.add first second",
    ]
    .map(|decl| {
        raw_answer(
            &format!(
                "const sum = {decl}\nio const answer = func (input: U32) => return sum input 1\n"
            ),
            41,
            42,
        )
    });
    assert_eq!(sizes[0], sizes[1]);
}

#[test]
fn named_and_positional_calls_agree() {
    for source in [
        "const calculate = func (a: U32) -> (b: U32) -> (c: U32) -> (d: U32) => return @u32.add (@u32.mul a b) (@u32.mul c d)\nio const answer = func (input: U32) => return calculate input 2 3 4\n",
        "const calculate = func (args: { a: U32, b: U32, c: U32, d: U32 }) => return @u32.add (@u32.mul args.a args.b) (@u32.mul args.c args.d)\nio const answer = func (input: U32) => return calculate { d: 4, c: 3, b: 2, a: input }\n",
    ] {
        raw_answer(source, 5, 22);
    }
}
